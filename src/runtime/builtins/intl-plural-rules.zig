//
// Built-in area: Intl.PluralRules (ECMA-402 17). Picks the plural category of a number after
// rounding it the way Intl.NumberFormat would. It knows the rules of English, German and
// Indonesian from CLDR. English: cardinal "one" for exactly 1 with no fraction digits shown, else
// "other"; ordinal "one", "two" and "few" for integers ending in 1, 2 and 3 (but not 11, 12 and
// 13), else "other". German: the English cardinal rule and an ordinal of "other" alone.
// Indonesian: "other" for every number. Any other locale falls back to the default, en-US, as
// the rest of jsn's Intl does (intl.zig).
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const locale_tag = @import("intl-locale-tag.zig");
const number_format = @import("intl-number-format.zig");
const object = @import("../object.zig");
const pattern = @import("intl-number-pattern.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

const owner = "Intl.PluralRules";

//
// The fields of a PluralRules.
//
pub const field = struct {
    pub const locale = 0;
    pub const kind = 1;
    pub const notation = 2;
    pub const compact_display = 3;
    pub const digits = 4; // the ten fields of pattern.Digits
    pub const rules = 14; // a Rules
    pub const count = 15;
};

pub const Kind = enum { cardinal, ordinal };
const kind_names = [_][]const u8{ "cardinal", "ordinal" };

//
// The plural rules of the languages jsn has CLDR plural data for.
//
pub const Rules = enum { english, german, indonesian };

//
// The locales Intl.PluralRules has data for, as ICU names them: a language alone, so "de-ID"
// resolves to "de". English tags resolve to "en"; the default locale stays "en-US".
//
pub const plural_locales = [_][]const u8{ "de", "en", "en-US", "id" };

//
// The locale a list of requested tags resolves to and the rules it uses: the first tag with a
// match in plural_locales, by its language, or the default "en-US" with the English rules.
//
pub const Resolution = struct { locale: []const u8, rules: Rules };

pub fn resolve_plural_locale(requested: []const []const u8) Resolution {
    for (requested) |tag| {
        std.debug.assert(tag.len > 0);
        var buffer: [locale_tag.max_length]u8 = undefined;
        const plain = intl.without_unicode_extension(&buffer, tag);
        const found = intl.best_available_locale_in(&plural_locales, plain) orelse continue;
        if (std.mem.startsWith(u8, found, "de")) return .{ .locale = "de", .rules = .german };
        if (std.mem.startsWith(u8, found, "id")) return .{ .locale = "id", .rules = .indonesian };
        return .{ .locale = "en", .rules = .english };
    }
    const result: Resolution = .{ .locale = intl.default_locale, .rules = .english };
    std.debug.assert(result.locale.len > 0);
    return result;
}

//
// The categories `rules` gives for `kind`, in CLDR's order, as resolvedOptions lists them.
//
pub fn categories_of(rules: Rules, kind: Kind) []const []const u8 {
    const result: []const []const u8 = switch (rules) {
        .english => switch (kind) {
            .cardinal => &.{ "one", "other" },
            .ordinal => &.{ "one", "two", "few", "other" },
        },
        .german => switch (kind) {
            .cardinal => &.{ "one", "other" },
            .ordinal => &.{"other"},
        },
        .indonesian => &.{"other"},
    };
    std.debug.assert(result.len > 0);
    std.debug.assert(std.mem.eql(u8, result[result.len - 1], "other"));
    return result;
}

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "PluralRules", 0, prototype, 0);
    _ = define.define_method(rt, constructor, "supportedLocalesOf", supported_locales_of, 1);
    _ = define.define_method(rt, prototype, "resolvedOptions", resolved_options, 0);
    _ = define.define_method(rt, prototype, "select", select, 1);
    _ = define.define_method(rt, prototype, "selectRange", select_range, 2);
    define.define_string_tag(rt, prototype, "Intl.PluralRules");
    define.set_intrinsic(rt, .intl_plural_rules_prototype, prototype);
    return constructor;
}

//
// new Intl.PluralRules(locales, options).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) return intl.throw_requires_new(rt, "PluralRules");
    const made = try intl.create_service_object(rt, .intl_plural_rules, call.new_target, .intl_plural_rules_prototype, field.count);
    const gpa = runtime_state.system_allocator(rt);
    var requested = try intl.canonicalize_locale_list(rt, argument(call, 0));
    defer requested.deinit(gpa);
    const options_argument = argument(call, 1);
    if (options_argument == value_module.null_value) {
        return errors.throw_type_error(rt, "Intl.PluralRules called on null or undefined");
    }
    const options = try intl.coerce_options(rt, options_argument);
    try intl.read_locale_matcher(rt, options, owner);
    const kind = try intl.get_string_option(rt, options, "type", &kind_names, owner) orelse 0;
    const notation: pattern.Notation = @enumFromInt(try intl.get_string_option(rt, options, "notation", &pattern.notation_names, owner) orelse 0);
    // V8 reads compactDisplay before the digit options here, unlike NumberFormat.
    const compact_display = try intl.get_string_option(rt, options, "compactDisplay", &pattern.compact_display_names, owner) orelse 0;
    const digits = try number_format.set_digit_options(rt, options, 0, 3, notation, owner);
    const resolution = resolve_plural_locale(requested.items.items);
    const fields = intl.fields_of(made);
    fields[field.locale] = string.string_from_latin1(rt, resolution.locale);
    fields[field.rules] = value_module.from_number(@floatFromInt(@intFromEnum(resolution.rules)));
    fields[field.kind] = value_module.from_number(@floatFromInt(kind));
    fields[field.notation] = value_module.from_number(@floatFromInt(@intFromEnum(notation)));
    fields[field.compact_display] = value_module.from_number(@floatFromInt(compact_display));
    number_format.store_digits(fields, field.digits, digits);
    return made;
}

fn index_at(fields: []const Value, index: usize) u8 {
    return @intFromFloat(value_module.to_number_unchecked(fields[index]));
}

//
// The category of a Number with a PluralRules' options.
//
pub fn category_of(rt: *Runtime, plural_rules: Value, number: f64) pattern.PluralCategory {
    const fields = intl.fields_of(plural_rules);
    const rules: Rules = @enumFromInt(index_at(fields, field.rules));
    const kind: Kind = @enumFromInt(index_at(fields, field.kind));
    if (rules == .indonesian) return .other;
    if (rules == .german and kind == .ordinal) return .other;
    const settings: pattern.Settings = .{
        .notation = @enumFromInt(index_at(fields, field.notation)),
        .digits = number_format.digits_at(fields, field.digits),
    };
    var arena_state = std.heap.ArenaAllocator.init(runtime_state.system_allocator(rt));
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // ICU rounds the Number as NumberFormat's format does, fast digits included.
    const value = number_format.number_value(rt, arena, number, settings.digits.increment);
    const formatted = pattern.format(arena, &settings, &value) catch
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    if (index_at(fields, field.kind) == @intFromEnum(Kind.ordinal)) return pattern.ordinal_category(&formatted);
    return if (formatted.one) .one else .other;
}

//
// Intl.PluralRules.prototype.select(value).
//
pub fn select(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const plural_rules = try intl.require_service(rt, call.this, .intl_plural_rules, "Intl.PluralRules.prototype.select");
    const number = try conversions.to_number(rt, argument(call, 0));
    return string.string_from_latin1(rt, category_of(rt, plural_rules, number).name());
}

fn throw_invalid_bound(rt: *Runtime, kind: errors.ErrorKind, comptime which: []const u8, value: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Invalid " ++ which ++ " : ");
    errors.append_plain_value(rt, &message, value);
    return errors.throw_built(rt, kind, &message);
}

//
// Intl.PluralRules.prototype.selectRange(start, end): English ranges are always "other".
//
pub fn select_range(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try intl.require_service(rt, call.this, .intl_plural_rules, "Intl.PluralRules.prototype.selectRange");
    const start = argument(call, 0);
    const end = argument(call, 1);
    if (start == undefined_value) return throw_invalid_bound(rt, .type_error, "startRange", start);
    if (end == undefined_value) return throw_invalid_bound(rt, .type_error, "endRange", end);
    const first = try conversions.to_number(rt, start);
    const second = try conversions.to_number(rt, end);
    if (std.math.isNan(first)) return throw_invalid_bound(rt, .range_error, "startRange", start);
    if (std.math.isNan(second)) return throw_invalid_bound(rt, .range_error, "endRange", end);
    return string.string_from_latin1(rt, "other");
}

//
// Intl.PluralRules.supportedLocalesOf(locales, options).
//
pub fn supported_locales_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return intl.supported_locales_of_in(rt, call, "Intl.PluralRules.supportedLocalesOf", &plural_locales);
}

fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    try object.create_data_property_or_throw(rt, target, define.key_of(rt, name), value);
}

//
// Intl.PluralRules.prototype.resolvedOptions(). V8 reports the fraction digits only when it
// rounds by them alone, and the significant digits otherwise.
//
pub fn resolved_options(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const plural_rules = try intl.require_service(rt, call.this, .intl_plural_rules, "Intl.PluralRules.prototype.resolvedOptions");
    const fields = intl.fields_of(plural_rules);
    const kind: Kind = @enumFromInt(index_at(fields, field.kind));
    const notation: pattern.Notation = @enumFromInt(index_at(fields, field.notation));
    const digits = number_format.digits_at(fields, field.digits);
    const result = object.create_plain_object(rt);
    try put(rt, result, "locale", fields[field.locale]);
    try put(rt, result, "type", string.string_from_latin1(rt, kind_names[@intFromEnum(kind)]));
    try put(rt, result, "notation", string.string_from_latin1(rt, pattern.notation_names[@intFromEnum(notation)]));
    if (notation == .compact) {
        try put(rt, result, "compactDisplay", string.string_from_latin1(rt, pattern.compact_display_names[index_at(fields, field.compact_display)]));
    }
    try put(rt, result, "minimumIntegerDigits", value_module.from_number(@floatFromInt(digits.minimum_integer)));
    if (digits.rounding_type == .fraction_digits) {
        try number_format.put_fraction_digits(rt, result, digits);
    } else {
        try number_format.put_significant_digits(rt, result, digits);
    }
    const categories = categories_of(@enumFromInt(index_at(fields, field.rules)), kind);
    const list = array.create_array(rt, categories.len);
    for (categories) |category| array.append(rt, list, string.string_from_latin1(rt, category));
    try put(rt, result, "pluralCategories", list);
    try number_format.put_rounding_options(rt, result, digits);
    return result;
}

test {
    _ = @import("intl-plural-rules.test.zig");
}
