//
// Built-in area: Intl (ECMA-402). The Intl namespace object with getCanonicalLocales and
// supportedValuesOf, and the abstract operations its services share: reading a list of locales,
// matching it against the locales jsn has data for, resolving the Unicode extension keywords a
// service reads, and reading options.
//
// jsn has locale data for English only (CLAUDE.md records the choice): the available locales are
// "en" and "en-US", and any other requested locale falls back to the default, "en-US", as ECMA-402
// lets an implementation do. Language tags are still checked and canonicalized in full
// (intl-locale-tag.zig), so code that passes other locales behaves as specified, only in English.
// docs/intl.md describes the services.
//

const std = @import("std");
const array = @import("../array.zig");
const collator = @import("intl-collator.zig");
const conversions = @import("../conversions.zig");
const currency_table = @import("intl-currency-table.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const global_object = @import("global-object.zig");
const list_format = @import("intl-list-format.zig");
const locale_service = @import("intl-locale.zig");
const locale_tag = @import("intl-locale-tag.zig");
const date_time_format = @import("intl-date-time-format.zig");
const number_format = @import("intl-number-format.zig");
const time_zone = @import("intl-time-zone.zig");
const plural_rules = @import("intl-plural-rules.zig");
const display_names = @import("intl-display-names.zig");
const duration_format = @import("intl-duration-format.zig");
const segmenter = @import("intl-segmenter.zig");
const relative_time_format = @import("intl-relative-time-format.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const ObjectClass = object_layout.ObjectClass;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// The locales jsn has data for, in canonical form.
//
pub const available_locales = [_][]const u8{ "en", "en-US" };

//
// The locale a service uses when no requested locale is available.
//
pub const default_locale = "en-US";

//
// An object of an Intl service: its internal slots, kept as values in an internal array whose
// layout each service defines.
//
pub const IntlObject = extern struct {
    object: object_layout.Object,
    fields: Value,
};

pub fn install(rt: *Runtime) void {
    const intl = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    define.method(rt, intl, "getCanonicalLocales", get_canonical_locales, 1, @src());
    define.method(rt, intl, "supportedValuesOf", supported_values_of, 1, @src());
    // In node's order.
    define_service(rt, intl, "DateTimeFormat", date_time_format.install(rt), @src());
    define_service(rt, intl, "NumberFormat", number_format.install(rt), @src());
    define_service(rt, intl, "Collator", collator.install(rt), @src());
    define_service(rt, intl, "PluralRules", plural_rules.install(rt), @src());
    define_service(rt, intl, "RelativeTimeFormat", relative_time_format.install(rt), @src());
    define_service(rt, intl, "ListFormat", list_format.install(rt), @src());
    define_service(rt, intl, "Locale", locale_service.install(rt), @src());
    define_service(rt, intl, "DisplayNames", display_names.install(rt), @src());
    define_service(rt, intl, "Segmenter", segmenter.install(rt), @src());
    define_service(rt, intl, "DurationFormat", duration_format.install(rt), @src());
    define.define_string_tag(rt, intl, "Intl");
    global_object.define_global(rt, "Intl", intl);
}

//
// Defines the service constructor `constructor` on Intl under `name`, when the executable holds
// it: only when the program or kept runtime code names it (define.member_value). Its install runs
// either way, since other built-ins reach the service through its intrinsics.
//
inline fn define_service(rt: *Runtime, intl: Value, comptime name: []const u8, constructor: Value, comptime place: std.builtin.SourceLocation) void {
    const attributes = property_table.attribute.writable | property_table.attribute.configurable;
    define.member_value(rt, intl, name, constructor, attributes, place);
}

fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Makes a new object of a service with `count` fields, all undefined, its prototype taken from
// new.target (or the intrinsic default when the service was called as a function).
//
pub fn create_service_object(
    rt: *Runtime,
    class: ObjectClass,
    new_target: Value,
    comptime default_prototype: runtime_state.Intrinsic,
    count: usize,
) Thrown!Value {
    var prototype = runtime_state.intrinsic(rt, default_prototype);
    if (new_target != undefined_value) {
        prototype = try @import("../function.zig").prototype_from_constructor(rt, new_target, default_prototype);
    }
    const fields = array.create_array(rt, count);
    for (0..count) |_| {
        array.append(rt, fields, undefined_value);
    }
    const made = object.allocate_object(rt, IntlObject, class, prototype);
    made.fields = fields;
    return object_layout.value_of_object(&made.object);
}

//
// The fields of a service object.
//
pub fn fields_of(value: Value) []Value {
    return array.dense_elements_of(object_layout.layout_of(IntlObject, value).fields);
}

//
// Returns `value` when it is an object of `class`, else throws the TypeError V8 gives a method
// called on another receiver.
//
pub fn require_service(rt: *Runtime, value: Value, class: ObjectClass, comptime method: []const u8) Thrown!Value {
    if (object_layout.is_class(value, class)) {
        return value;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Method " ++ method ++ " called on incompatible receiver ");
    errors.append_plain_value(rt, &message, value);
    return errors.throw_built(rt, .type_error, &message);
}

//
// Throws the TypeError of a service constructor called without new.
//
pub fn throw_requires_new(rt: *Runtime, comptime name: []const u8) Thrown {
    return errors.throw_type_error(rt, "Constructor Intl." ++ name ++ " requires 'new'");
}

//
// Copies a string value as UTF-8 (lone surrogates as U+FFFD), owned by the caller.
//
pub fn utf8_of(rt: *Runtime, text: Value) []u8 {
    const gpa = runtime_state.system_allocator(rt);
    var output: std.ArrayList(u8) = .empty;
    string.append_utf8(rt, &output, gpa, text, true) catch out_of_memory(rt);
    return output.toOwnedSlice(gpa) catch out_of_memory(rt);
}

//
// A list of canonical locale tags, owned by the runtime's system allocator.
//
pub const LocaleList = struct {
    items: std.ArrayList([]u8) = .empty,

    pub fn deinit(list: *LocaleList, gpa: Allocator) void {
        for (list.items.items) |item| {
            gpa.free(item);
        }
        list.items.deinit(gpa);
    }

    fn contains(list: *const LocaleList, tag: []const u8) bool {
        for (list.items.items) |item| {
            if (std.mem.eql(u8, item, tag)) return true;
        }
        return false;
    }
};

//
// Returns the canonical form of a language tag, owned by the caller, or throws the RangeError V8
// gives an invalid one: "Invalid language tag: " and the tag, in lowercase when only its
// extensions, variants or a trailing hyphen are wrong, as V8 14 does.
//
pub fn canonicalize_tag(rt: *Runtime, text: Value) Thrown![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    const bytes = utf8_of(rt, text);
    defer gpa.free(bytes);
    return locale_tag.canonicalize(gpa, bytes) catch |failure| switch (failure) {
        error.OutOfMemory => out_of_memory(rt),
        error.Unsupported => {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Invalid language tag: ");
            errors.append_string(rt, &message, text);
            return errors.throw_built(rt, .range_error, &message);
        },
        error.InvalidTag => {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Invalid language tag: ");
            var lowered: [locale_tag.max_length]u8 = undefined;
            errors.append_text(rt, &message, std.ascii.lowerString(&lowered, bytes[0..@min(bytes.len, lowered.len)]));
            return errors.throw_built(rt, .range_error, &message);
        },
    };
}

//
// CanonicalizeLocaleList(locales).
//
pub fn canonicalize_locale_list(rt: *Runtime, locales: Value) Thrown!LocaleList {
    const gpa = runtime_state.system_allocator(rt);
    var list: LocaleList = .{};
    errdefer list.deinit(gpa);
    if (locales == undefined_value) {
        return list;
    }
    if (value_module.is_string(locales) or tag_of_locale_object(locales) != null) {
        try append_locale(rt, &list, locales);
        return list;
    }
    const target = try conversions.to_object(rt, locales);
    const length = try conversions.length_of_array_like(rt, target);
    var index: f64 = 0;
    while (index < length) : (index += 1) {
        const key = object.key_from_number(rt, index);
        if (!try object.has_property(rt, target, key)) {
            continue;
        }
        const element = try object.get(rt, target, key, target);
        if (!value_module.is_string(element) and !value_module.is_object(element)) {
            return errors.throw_type_error(rt, "Language ID should be string or object.");
        }
        try append_locale(rt, &list, element);
    }
    return list;
}

//
// The locale tag of an Intl.Locale object, or null for any other value: Intl.Locale objects
// count as their tag wherever a locale is read.
//
fn tag_of_locale_object(value: Value) ?Value {
    return locale_service.tag_of(value);
}

fn append_locale(rt: *Runtime, list: *LocaleList, element: Value) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    const text = tag_of_locale_object(element) orelse try conversions.to_string(rt, element);
    const canonical = try canonicalize_tag(rt, text);
    if (list.contains(canonical)) {
        gpa.free(canonical);
        return;
    }
    list.items.append(gpa, canonical) catch out_of_memory(rt);
}

//
// Makes an array of strings from a locale list.
//
pub fn array_of_list(rt: *Runtime, list: *const LocaleList) Value {
    const result = array.create_array(rt, list.items.items.len);
    for (list.items.items) |item| {
        array.append(rt, result, string.string_from_wtf8(rt, item));
    }
    return result;
}

//
// BestAvailableLocale: the available locale `tag` falls back to, by dropping subtags from its
// end, or null.
//
pub fn best_available_locale(tag: []const u8) ?[]const u8 {
    return best_available_locale_in(&available_locales, tag);
}

//
// The best match for `tag` among `available`, by the BestAvailableLocale fallback of ECMA-402
// 9.2.2: the tag itself, then the tag with its last subtag removed, and so on. A service with
// data for more locales than jsn's English, such as Intl.PluralRules, passes its own list.
//
pub fn best_available_locale_in(available_list: []const []const u8, tag: []const u8) ?[]const u8 {
    std.debug.assert(available_list.len > 0);
    std.debug.assert(tag.len > 0);
    var candidate = tag;
    while (true) {
        for (available_list) |available| {
            if (std.mem.eql(u8, available, candidate)) return available;
        }
        var position = std.mem.lastIndexOfScalar(u8, candidate, '-') orelse return null;
        if (position >= 2 and candidate[position - 2] == '-') position -= 2;
        candidate = candidate[0..position];
    }
}

//
// A tag without its Unicode extension, written into `buffer`.
//
pub fn without_unicode_extension(buffer: []u8, tag: []const u8) []const u8 {
    const private = std.mem.indexOf(u8, tag, "-x-") orelse tag.len;
    const marker = std.mem.indexOf(u8, tag[0..private], "-u-") orelse return tag;
    var end = tag.len;
    var position = marker + 3;
    var iterator = std.mem.splitScalar(u8, tag[marker + 3 ..], '-');
    while (iterator.next()) |part| {
        if (part.len == 1) {
            end = position - 1;
            break;
        }
        position += part.len + 1;
    }
    const rest = tag[end..];
    @memcpy(buffer[0..marker], tag[0..marker]);
    @memcpy(buffer[marker..][0..rest.len], rest);
    return buffer[0 .. marker + rest.len];
}

//
// A Unicode extension keyword a service reads: its key, the values jsn supports (the first is the
// default), and the value an option gave, if any.
//
pub const KeySpec = struct {
    key: []const u8,
    supported: []const []const u8,
    option: ?[]const u8 = null,
};

//
// What ResolveLocale found: the locale (an available locale and the keywords it kept) and the
// value of each key, in the order the keys were given.
//
pub const Resolved = struct {
    buffer: [128]u8 = undefined,
    length: usize = 0,
    values: [4][]const u8 = undefined,

    pub fn locale(resolved: *const Resolved) []const u8 {
        return resolved.buffer[0..resolved.length];
    }
};

fn find_supported(supported: []const []const u8, value: []const u8) ?[]const u8 {
    for (supported) |entry| {
        if (std.mem.eql(u8, entry, value)) return entry;
    }
    return null;
}

//
// ResolveLocale with the lookup matcher (best fit matches the same way for the two available
// locales): the first requested locale that falls back to an available one, else the default,
// and the keywords of its Unicode extension that the service supports, unless an option chose
// another value.
//
pub fn resolve_locale(requested: *const LocaleList, keys: []const KeySpec) Resolved {
    var result: Resolved = .{};
    var found: []const u8 = default_locale;
    var extension_source: []const u8 = "";
    for (requested.items.items) |tag| {
        var buffer: [locale_tag.max_length]u8 = undefined;
        const plain = without_unicode_extension(&buffer, tag);
        if (best_available_locale(plain)) |available| {
            found = available;
            extension_source = tag;
            break;
        }
    }
    var writer: std.Io.Writer = .fixed(&result.buffer);
    writer.writeAll(found) catch unreachable;
    var wrote_extension = false;
    for (keys, 0..) |spec, index| {
        var value = spec.supported[0];
        var keyword: ?[]const u8 = null;
        if (locale_tag.unicode_keyword(extension_source, spec.key)) |requested_value| {
            const effective = if (requested_value.len == 0) "true" else requested_value;
            if (find_supported(spec.supported, effective)) |supported| {
                value = supported;
                keyword = requested_value;
            }
        }
        if (spec.option) |option| {
            if (find_supported(spec.supported, option)) |supported| {
                if (!std.mem.eql(u8, supported, value)) {
                    value = supported;
                    keyword = null;
                }
            }
        }
        result.values[index] = value;
        if (keyword) |kept| {
            writer.writeAll(if (wrote_extension) "-" else "-u-") catch unreachable;
            writer.writeAll(spec.key) catch unreachable;
            if (kept.len > 0 and !std.mem.eql(u8, kept, "true")) {
                writer.writeByte('-') catch unreachable;
                writer.writeAll(kept) catch unreachable;
            }
            wrote_extension = true;
        }
    }
    result.length = writer.buffered().len;
    return result;
}

//
// CoerceOptionsToObject: undefined as an empty object, else ToObject (which throws for null).
//
pub fn coerce_options(rt: *Runtime, options: Value) Thrown!Value {
    if (options == undefined_value) {
        return object.create_object(rt, value_module.null_value);
    }
    return conversions.to_object(rt, options);
}

//
// GetOptionsObject: undefined as an empty object, an object as itself, else V8's TypeError.
//
pub fn get_options_object(rt: *Runtime, options: Value) Thrown!Value {
    if (options == undefined_value) {
        return object.create_object(rt, value_module.null_value);
    }
    if (value_module.is_object(options)) {
        return options;
    }
    return errors.throw_type_error(rt, "invalid_argument");
}

//
// GetOption for a string option with a list of allowed values: the index of the value read, or
// null when the option is undefined. `owner` names the service in the RangeError.
//
pub fn get_string_option(
    rt: *Runtime,
    options: Value,
    comptime name: []const u8,
    allowed: []const []const u8,
    comptime owner: []const u8,
) Thrown!?usize {
    const raw = try object.get(rt, options, define.key_of(rt, name), options);
    if (raw == undefined_value) {
        return null;
    }
    const text = try conversions.to_string(rt, raw);
    for (allowed, 0..) |entry, index| {
        if (string.equals_latin1(rt, text, entry)) return index;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Value ");
    errors.append_string(rt, &message, text);
    errors.append_text(rt, &message, " out of range for " ++ owner ++ " options property " ++ name);
    return errors.throw_built(rt, .range_error, &message);
}

//
// GetOption for a string option with any value: the string, or undefined.
//
pub fn get_text_option(rt: *Runtime, options: Value, comptime name: []const u8) Thrown!Value {
    const raw = try object.get(rt, options, define.key_of(rt, name), options);
    if (raw == undefined_value) {
        return undefined_value;
    }
    return conversions.to_string(rt, raw);
}

//
// GetOption for a boolean option: null when it is undefined.
//
pub fn get_boolean_option(rt: *Runtime, options: Value, comptime name: []const u8) Thrown!?bool {
    const raw = try object.get(rt, options, define.key_of(rt, name), options);
    if (raw == undefined_value) {
        return null;
    }
    return conversions.to_boolean(raw);
}

//
// The localeMatcher option every service reads: checked, then unused, since both matchers find
// the same locale among jsn's two.
//
pub fn read_locale_matcher(rt: *Runtime, options: Value, comptime owner: []const u8) Thrown!void {
    _ = try get_string_option(rt, options, "localeMatcher", &.{ "lookup", "best fit" }, owner);
}

//
// SupportedLocales(available, requested, options): the requested locales that fall back to an
// available one, as an array.
//
pub fn supported_locales_of(rt: *Runtime, call: *const NativeCall, comptime owner: []const u8) Thrown!Value {
    return supported_locales_of_in(rt, call, owner, &available_locales);
}

//
// SupportedLocales (ECMA-402 9.2.10) against `available_list`: the requested tags, in order,
// that have a match among the locales a service has data for.
//
pub fn supported_locales_of_in(
    rt: *Runtime,
    call: *const NativeCall,
    comptime owner: []const u8,
    available_list: []const []const u8,
) Thrown!Value {
    std.debug.assert(available_list.len > 0);
    std.debug.assert(owner.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var requested = try canonicalize_locale_list(rt, argument(call, 0));
    defer requested.deinit(gpa);
    const options = argument(call, 1);
    if (options != undefined_value) {
        if (options == value_module.null_value) {
            return errors.throw_type_error(rt, owner ++ " called on null or undefined");
        }
        const target = try conversions.to_object(rt, options);
        try read_locale_matcher(rt, target, owner);
    }
    const result = array.create_array(rt, requested.items.items.len);
    for (requested.items.items) |tag| {
        var buffer: [locale_tag.max_length]u8 = undefined;
        if (best_available_locale_in(available_list, without_unicode_extension(&buffer, tag)) != null) {
            array.append(rt, result, string.string_from_wtf8(rt, tag));
        }
    }
    return result;
}

//
// Intl.getCanonicalLocales(locales).
//
pub fn get_canonical_locales(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var list = try canonicalize_locale_list(rt, argument(call, 0));
    defer list.deinit(gpa);
    return array_of_list(rt, &list);
}

//
// The units Intl.NumberFormat formats (ECMA-402's sanctioned simple units).
//
pub const sanctioned_units = [_][]const u8{
    "acre",        "bit",         "byte",              "celsius",     "centimeter",  "day",
    "degree",      "fahrenheit",  "fluid-ounce",       "foot",        "gallon",      "gigabit",
    "gigabyte",    "gram",        "hectare",           "hour",        "inch",        "kilobit",
    "kilobyte",    "kilogram",    "kilometer",         "liter",       "megabit",     "megabyte",
    "meter",       "microsecond", "mile",              "mile-scandinavian", "milliliter", "millimeter",
    "millisecond", "minute",      "month",             "nanosecond",  "ounce",       "percent",
    "petabyte",    "pound",       "second",            "stone",       "terabit",     "terabyte",
    "week",        "yard",        "year",
};

//
// The calendars, collations and numbering systems jsn's services support (the time zones are
// intl-time-zone.zig's).
//
pub const supported_calendars = [_][]const u8{ "gregory", "iso8601" };
pub const supported_collations = [_][]const u8{};
pub const supported_numbering_systems = [_][]const u8{"latn"};

fn array_of_texts(rt: *Runtime, texts: []const []const u8) Value {
    const result = array.create_array(rt, texts.len);
    for (texts) |text| {
        array.append(rt, result, string.string_from_latin1(rt, text));
    }
    return result;
}

//
// Intl.supportedValuesOf(key): the values jsn supports for a key, sorted.
//
pub fn supported_values_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const key = try conversions.to_string(rt, argument(call, 0));
    if (string.equals_latin1(rt, key, "calendar")) return array_of_texts(rt, &supported_calendars);
    if (string.equals_latin1(rt, key, "collation")) return array_of_texts(rt, &supported_collations);
    if (string.equals_latin1(rt, key, "numberingSystem")) return array_of_texts(rt, &supported_numbering_systems);
    if (string.equals_latin1(rt, key, "timeZone")) {
        const result = array.create_array(rt, time_zone.supported_count());
        for (0..time_zone.supported_count()) |position| {
            array.append(rt, result, string.string_from_latin1(rt, time_zone.supported_at(position)));
        }
        return result;
    }
    if (string.equals_latin1(rt, key, "unit")) return array_of_texts(rt, &sanctioned_units);
    if (string.equals_latin1(rt, key, "currency")) {
        const result = array.create_array(rt, currency_table.currencies.len);
        for (currency_table.currencies) |entry| {
            array.append(rt, result, string.string_from_latin1(rt, &entry.code));
        }
        return result;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Invalid key : ");
    errors.append_string(rt, &message, key);
    return errors.throw_built(rt, .range_error, &message);
}

test {
    _ = @import("intl.test.zig");
    _ = @import("intl-locale-tag.zig");
    _ = @import("intl-locale.zig");
    _ = @import("intl-locale-data.zig");
    _ = @import("intl-decimal.zig");
    _ = @import("intl-number-pattern.zig");
    _ = @import("intl-number-format.zig");
    _ = @import("intl-plural-rules.zig");
    _ = @import("intl-relative-time-format.zig");
    _ = @import("intl-duration-format.zig");
    _ = @import("intl-display-names.zig");
    _ = @import("intl-segmenter.zig");
    _ = @import("duration-record.zig");
    _ = @import("intl-time-zone.zig");
    _ = @import("intl-date-pattern.zig");
    _ = @import("intl-date-format.zig");
    _ = @import("intl-date-interval.zig");
    _ = @import("intl-date-time-format.zig");
}
