//
// Built-in area: Intl.Collator (ECMA-402 10) and the comparison String.prototype.localeCompare
// shares with it.
//
// A collator compares strings the way ICU's root collation does for English: each string is
// brought to its canonical decomposition (NFD), each code point becomes collation elements from
// intl-collation-table.zig (a primary weight for the letter, a secondary one for the accent, a
// tertiary one for the case), and the strings compare by their primaries first, then their
// secondaries, then their tertiaries. Code points outside the table sort after it by code point,
// with Han ideographs last. The options pick how many levels count (sensitivity), whether
// punctuation counts (ignorePunctuation), whether runs of digits compare as numbers (numeric) and
// whether upper case sorts first (caseFirst).
//

const std = @import("std");
const collation_table = @import("intl-collation-table.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const string_methods = @import("string-methods.zig");
const value_module = @import("../value.zig");

const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// The fields of a Collator.
//
pub const field = struct {
    pub const locale = 0;
    pub const usage = 1;
    pub const sensitivity = 2;
    pub const ignore_punctuation = 3;
    pub const collation = 4;
    pub const numeric = 5;
    pub const case_first = 6;
    pub const bound_compare = 7;
    pub const count = 8;
};

pub const Sensitivity = enum { base, accent, case, variant };
pub const CaseFirst = enum { upper, lower, false };

const usage_names = [_][]const u8{ "sort", "search" };
const sensitivity_names = [_][]const u8{ "base", "accent", "case", "variant" };
const case_first_names = [_][]const u8{ "upper", "lower", "false" };

//
// How a collator compares.
//
pub const Settings = struct {
    sensitivity: Sensitivity = .variant,
    ignore_punctuation: bool = false,
    numeric: bool = false,
    case_first: CaseFirst = .false,
};

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "Collator", 0, prototype, 0);
    _ = define.define_method(rt, constructor, "supportedLocalesOf", supported_locales_of, 1);
    _ = define.define_method(rt, prototype, "resolvedOptions", resolved_options, 0);
    define.define_getter(rt, prototype, define.key_of(rt, "compare"), compare_getter, null);
    define.define_string_tag(rt, prototype, "Intl.Collator");
    define.set_intrinsic(rt, .intl_collator_prototype, prototype);
    return constructor;
}

//
// Intl.Collator(locales, options), with or without new.
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try intl.create_service_object(rt, .intl_collator, call.new_target, .intl_collator_prototype, field.count);
    try initialize(rt, made, argument(call, 0), argument(call, 1));
    return made;
}

//
// InitializeCollator(collator, locales, options).
//
pub fn initialize(rt: *Runtime, collator: Value, locales: Value, options_argument: Value) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    var requested = try intl.canonicalize_locale_list(rt, locales);
    defer requested.deinit(gpa);
    if (options_argument == value_module.null_value) {
        return errors.throw_type_error(rt, "Intl.Collator called on null or undefined");
    }
    const options = try intl.coerce_options(rt, options_argument);
    const usage = try intl.get_string_option(rt, options, "usage", &usage_names, "Intl.Collator") orelse 0;
    try intl.read_locale_matcher(rt, options, "Intl.Collator");
    const collation = try intl.get_text_option(rt, options, "collation");
    if (collation != undefined_value and !is_type_sequence(rt, collation)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Invalid collation : ");
        errors.append_string(rt, &message, collation);
        return errors.throw_built(rt, .range_error, &message);
    }
    const numeric = try intl.get_boolean_option(rt, options, "numeric");
    const case_first = try intl.get_string_option(rt, options, "caseFirst", &case_first_names, "Intl.Collator");
    const resolved = intl.resolve_locale(&requested, &.{
        .{ .key = "co", .supported = &.{"default"} },
        .{ .key = "kf", .supported = &.{ "false", "lower", "upper" }, .option = if (case_first) |index| case_first_names[index] else null },
        .{ .key = "kn", .supported = &.{ "false", "true" }, .option = if (numeric) |flag| (if (flag) "true" else "false") else null },
    });
    const sensitivity = try intl.get_string_option(rt, options, "sensitivity", &sensitivity_names, "Intl.Collator") orelse 3;
    const ignore_punctuation = try intl.get_boolean_option(rt, options, "ignorePunctuation") orelse false;
    const fields = intl.fields_of(collator);
    fields[field.locale] = string.string_from_latin1(rt, resolved.locale());
    fields[field.usage] = value_module.from_number(@floatFromInt(usage));
    fields[field.sensitivity] = value_module.from_number(@floatFromInt(sensitivity));
    fields[field.ignore_punctuation] = value_module.from_boolean(ignore_punctuation);
    fields[field.collation] = string.string_from_latin1(rt, resolved.values[0]);
    fields[field.numeric] = value_module.from_boolean(std.mem.eql(u8, resolved.values[2], "true"));
    const case_first_index: usize = for (case_first_names, 0..) |name, index| {
        if (std.mem.eql(u8, name, resolved.values[1])) break index;
    } else 2;
    fields[field.case_first] = value_module.from_number(@floatFromInt(case_first_index));
}

//
// Whether a string is a Unicode extension type: one or more subtags of 3 to 8 letters or
// digits, joined by "-".
//
pub fn is_type_sequence(rt: *Runtime, text: Value) bool {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var run: usize = 0;
    for (0..length) |index| {
        const unit = string.unit_at(units, index);
        if (unit == '-') {
            if (run < 3 or run > 8) return false;
            run = 0;
        } else if (unit < 0x80 and std.ascii.isAlphanumeric(@intCast(unit))) {
            run += 1;
        } else {
            return false;
        }
    }
    return run >= 3 and run <= 8;
}

//
// The settings a Collator compares with.
//
pub fn settings_of(collator: Value) Settings {
    const fields = intl.fields_of(collator);
    return .{
        .sensitivity = @enumFromInt(@as(u8, @intFromFloat(value_module.to_number_unchecked(fields[field.sensitivity])))),
        .ignore_punctuation = fields[field.ignore_punctuation] == value_module.true_value,
        .numeric = fields[field.numeric] == value_module.true_value,
        .case_first = @enumFromInt(@as(u8, @intFromFloat(value_module.to_number_unchecked(fields[field.case_first])))),
    };
}

//
// Intl.Collator.supportedLocalesOf(locales, options).
//
pub fn supported_locales_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return intl.supported_locales_of(rt, call, "Intl.Collator.supportedLocalesOf");
}

//
// Intl.Collator.prototype.resolvedOptions().
//
pub fn resolved_options(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const collator = try intl.require_service(rt, call.this, .intl_collator, "Intl.Collator.prototype.resolvedOptions");
    const fields = intl.fields_of(collator);
    const settings = settings_of(collator);
    const result = object.create_plain_object(rt);
    const usage: usize = @intFromFloat(value_module.to_number_unchecked(fields[field.usage]));
    try put(rt, result, "locale", fields[field.locale]);
    try put(rt, result, "usage", string.string_from_latin1(rt, usage_names[usage]));
    try put(rt, result, "sensitivity", string.string_from_latin1(rt, sensitivity_names[@intFromEnum(settings.sensitivity)]));
    try put(rt, result, "ignorePunctuation", fields[field.ignore_punctuation]);
    try put(rt, result, "collation", fields[field.collation]);
    try put(rt, result, "numeric", fields[field.numeric]);
    try put(rt, result, "caseFirst", string.string_from_latin1(rt, case_first_names[@intFromEnum(settings.case_first)]));
    return result;
}

fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    try object.create_data_property_or_throw(rt, target, define.key_of(rt, name), value);
}

//
// get Intl.Collator.prototype.compare: a function bound to the collator, made once.
//
pub fn compare_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const collator = try intl.require_service(rt, call.this, .intl_collator, "get Intl.Collator.prototype.compare");
    const fields = intl.fields_of(collator);
    if (fields[field.bound_compare] == undefined_value) {
        const bound = define.create_function(rt, bound_compare, string.string_from_latin1(rt, ""), 2);
        define.slots_of(bound)[0] = collator;
        intl.fields_of(collator)[field.bound_compare] = bound;
    }
    return intl.fields_of(collator)[field.bound_compare];
}

fn bound_compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const collator = define.slots_of(call.callee)[0];
    const left = try conversions.to_string(rt, argument(call, 0));
    const right = try conversions.to_string(rt, argument(call, 1));
    return compare_values(rt, settings_of(collator), left, right);
}

//
// Compares two strings with `settings`, as -1, 0 or 1.
//
pub fn compare_values(rt: *Runtime, settings: Settings, left: Value, right: Value) Value {
    const gpa = runtime_state.system_allocator(rt);
    const left_units = string_methods.copy_units(rt, left);
    defer gpa.free(left_units);
    const right_units = string_methods.copy_units(rt, right);
    defer gpa.free(right_units);
    const order = compare_units(gpa, settings, left_units, right_units) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return value_module.from_number(switch (order) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    });
}

//
// A collation element as the comparison reads it.
//
pub const Element = struct {
    primary: u32,
    secondary: u16,
    tertiary: u16,
};

const ElementList = std.ArrayList(Element);

//
// The primary the first digit of a number gets with numeric, and the base of the primary that
// gives its length.
//
const number_length_base: u32 = 0x8000;

//
// Compares two strings of UTF-16 units with `settings`.
//
pub fn compare_units(gpa: Allocator, settings: Settings, left: []const u16, right: []const u16) Allocator.Error!std.math.Order {
    var left_elements: ElementList = .empty;
    defer left_elements.deinit(gpa);
    var right_elements: ElementList = .empty;
    defer right_elements.deinit(gpa);
    try elements_of(gpa, settings, left, &left_elements);
    try elements_of(gpa, settings, right, &right_elements);
    const first = compare_level(left_elements.items, right_elements.items, .primary, settings);
    if (first != .eq or settings.sensitivity == .base) return first;
    if (settings.sensitivity != .case) {
        const second = compare_level(left_elements.items, right_elements.items, .secondary, settings);
        if (second != .eq or settings.sensitivity == .accent) return second;
    }
    return compare_level(left_elements.items, right_elements.items, .tertiary, settings);
}

const Level = enum { primary, secondary, tertiary };

//
// The weight of an element at a level, or null when the level skips it.
//
fn weight_at(element: Element, level: Level, settings: Settings) ?u32 {
    switch (level) {
        .primary => return if (element.primary == 0) null else element.primary,
        .secondary => return if (element.secondary == 0) null else element.secondary,
        .tertiary => {
            if (element.primary == 0) return null;
            var tertiary = element.tertiary;
            if (settings.case_first == .upper and tertiary <= 1) tertiary = 1 - tertiary;
            return tertiary;
        },
    }
}

fn compare_level(left: []const Element, right: []const Element, level: Level, settings: Settings) std.math.Order {
    var left_index: usize = 0;
    var right_index: usize = 0;
    while (true) {
        while (left_index < left.len and weight_at(left[left_index], level, settings) == null) left_index += 1;
        while (right_index < right.len and weight_at(right[right_index], level, settings) == null) right_index += 1;
        if (left_index == left.len or right_index == right.len) {
            return std.math.order(left.len - left_index, right.len - right_index);
        }
        const order = std.math.order(weight_at(left[left_index], level, settings).?, weight_at(right[right_index], level, settings).?);
        if (order != .eq) return order;
        left_index += 1;
        right_index += 1;
    }
}

//
// Appends the collation elements of a string to `output`.
//
pub fn elements_of(gpa: Allocator, settings: Settings, units: []const u16, output: *ElementList) Allocator.Error!void {
    const decomposed = try string_methods.normalize_units(gpa, units, false, false);
    defer gpa.free(decomposed);
    var points: std.ArrayList(u21) = .empty;
    defer points.deinit(gpa);
    var position: usize = 0;
    while (position < decomposed.len) {
        const found = string_methods.code_point_of(decomposed, position);
        position += found.count;
        try points.append(gpa, found.code_point);
    }
    var index: usize = 0;
    while (index < points.items.len) {
        const code_point = points.items[index];
        if (settings.numeric and code_point >= '0' and code_point <= '9') {
            const start = index;
            while (index < points.items.len and points.items[index] >= '0' and points.items[index] <= '9') index += 1;
            try append_number(gpa, points.items[start..index], output);
            continue;
        }
        index += 1;
        try append_code_point(gpa, settings, code_point, output);
    }
}

fn append_number(gpa: Allocator, digits: []const u21, output: *ElementList) Allocator.Error!void {
    var significant = digits;
    while (significant.len > 1 and significant[0] == '0') significant = significant[1..];
    const zero = collation_table.elements[find_entry('0').?.first];
    try output.append(gpa, .{ .primary = zero[0], .secondary = zero[1], .tertiary = zero[2] });
    try output.append(gpa, .{ .primary = number_length_base + @as(u32, @intCast(@min(significant.len, 0x7000))), .secondary = 5, .tertiary = 0 });
    for (significant) |digit| {
        const element = collation_table.elements[find_entry(digit).?.first];
        try output.append(gpa, .{ .primary = element[0], .secondary = element[1], .tertiary = element[2] });
    }
}

fn append_code_point(gpa: Allocator, settings: Settings, code_point: u21, output: *ElementList) Allocator.Error!void {
    if (find_entry(code_point)) |entry| {
        if (entry.variable and settings.ignore_punctuation) return;
        for (collation_table.elements[entry.first..][0..entry.count]) |element| {
            try output.append(gpa, .{ .primary = element[0], .secondary = element[1], .tertiary = element[2] });
        }
        return;
    }
    if (code_point >= 0x300 and code_point <= 0x36F) {
        const mark = collation_table.marks[code_point - 0x300];
        try output.append(gpa, .{ .primary = 0, .secondary = mark.secondary, .tertiary = 0 });
        return;
    }
    try output.append(gpa, .{ .primary = implicit_primary(code_point), .secondary = 5, .tertiary = 0 });
}

//
// The primary of a code point the table does not have: after the table, by code point, with the
// Han ideographs after everything else, as ICU's implicit weights put them.
//
fn implicit_primary(code_point: u21) u32 {
    const han = (code_point >= 0x4E00 and code_point <= 0x9FFF) or (code_point >= 0x3400 and code_point <= 0x4DBF) or
        (code_point >= 0x20000 and code_point <= 0x3FFFF) or (code_point >= 0xF900 and code_point <= 0xFAFF);
    const base: u32 = if (han) 0x400000 else 0x10000;
    return base + code_point;
}

fn find_entry(code_point: u21) ?*const collation_table.Entry {
    var low: usize = 0;
    var high: usize = collation_table.entries.len;
    while (low < high) {
        const middle = (low + high) / 2;
        const entry = &collation_table.entries[middle];
        if (entry.code_point == code_point) return entry;
        if (entry.code_point < code_point) low = middle + 1 else high = middle;
    }
    return null;
}

//
// String.prototype.localeCompare(that, locales, options): a Collator's compare.
//
pub fn locale_compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (value_module.is_nullish(call.this)) {
        return errors.throw_type_error(rt, "String.prototype.localeCompare called on null or undefined");
    }
    const text = try conversions.to_string(rt, call.this);
    const that = try conversions.to_string(rt, argument(call, 0));
    const locales = argument(call, 1);
    const options = argument(call, 2);
    if (locales == undefined_value and options == undefined_value) {
        return compare_values(rt, .{}, text, that);
    }
    const collator = try intl.create_service_object(rt, .intl_collator, undefined_value, .intl_collator_prototype, field.count);
    try initialize(rt, collator, locales, options);
    return compare_values(rt, settings_of(collator), text, that);
}

test {
    _ = @import("intl-collator.test.zig");
}
