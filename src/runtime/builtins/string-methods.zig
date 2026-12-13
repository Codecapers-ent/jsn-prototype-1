//
// The methods of String and String.prototype that primitive.zig does not install (ECMA-262
// clause 22.1 and the HTML methods of Annex B.2.2). Strings are worked on as copies of their
// UTF-16 code units.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const unicode_normalization = @import("../unicode-normalization.zig");
const value_module = @import("../value.zig");

const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// Installs this area's built-ins on String and String.prototype.
//
pub fn install(rt: *Runtime) void {
    const constructor = runtime_state.intrinsic(rt, .string_constructor);
    _ = define.define_method(rt, constructor, "fromCodePoint", from_code_point, 1);
    _ = define.define_method(rt, constructor, "raw", raw, 1);
    const prototype = runtime_state.intrinsic(rt, .string_prototype);
    _ = define.define_method(rt, prototype, "at", at, 1);
    _ = define.define_method(rt, prototype, "charAt", char_at, 1);
    _ = define.define_method(rt, prototype, "charCodeAt", char_code_at, 1);
    _ = define.define_method(rt, prototype, "codePointAt", code_point_at, 1);
    _ = define.define_method(rt, prototype, "concat", concat, 1);
    _ = define.define_method(rt, prototype, "endsWith", ends_with, 1);
    _ = define.define_method(rt, prototype, "includes", includes, 1);
    _ = define.define_method(rt, prototype, "indexOf", index_of, 1);
    _ = define.define_method(rt, prototype, "isWellFormed", is_well_formed, 0);
    _ = define.define_method(rt, prototype, "lastIndexOf", last_index_of, 1);
    _ = define.define_method(rt, prototype, "localeCompare", locale_compare, 1);
    _ = define.define_method(rt, prototype, "match", match, 1);
    _ = define.define_method(rt, prototype, "matchAll", match_all, 1);
    _ = define.define_method(rt, prototype, "normalize", normalize, 0);
    _ = define.define_method(rt, prototype, "padEnd", pad_end, 1);
    _ = define.define_method(rt, prototype, "padStart", pad_start, 1);
    _ = define.define_method(rt, prototype, "repeat", repeat, 1);
    _ = define.define_method(rt, prototype, "replace", replace, 2);
    _ = define.define_method(rt, prototype, "replaceAll", replace_all, 2);
    _ = define.define_method(rt, prototype, "search", search, 1);
    _ = define.define_method(rt, prototype, "slice", slice, 2);
    _ = define.define_method(rt, prototype, "split", split, 2);
    _ = define.define_method(rt, prototype, "startsWith", starts_with, 1);
    _ = define.define_method(rt, prototype, "substr", substr, 2);
    _ = define.define_method(rt, prototype, "substring", substring, 2);
    _ = define.define_method(rt, prototype, "toLocaleLowerCase", to_lower_case, 0);
    _ = define.define_method(rt, prototype, "toLocaleUpperCase", to_upper_case, 0);
    _ = define.define_method(rt, prototype, "toLowerCase", to_lower_case, 0);
    _ = define.define_method(rt, prototype, "toUpperCase", to_upper_case, 0);
    _ = define.define_method(rt, prototype, "toWellFormed", to_well_formed, 0);
    _ = define.define_method(rt, prototype, "trim", trim, 0);
    const trim_start_function = define.define_method(rt, prototype, "trimStart", trim_start, 0);
    const trim_end_function = define.define_method(rt, prototype, "trimEnd", trim_end, 0);
    define.define_value(rt, prototype, "trimLeft", trim_start_function, writable_configurable);
    define.define_value(rt, prototype, "trimRight", trim_end_function, writable_configurable);
    install_html_methods(rt, prototype);
}

const writable_configurable = @import("../property-table.zig").attribute.writable |
    @import("../property-table.zig").attribute.configurable;

//
// Installs the HTML methods of Annex B.2.2.
//
pub fn install_html_methods(rt: *Runtime, prototype: Value) void {
    _ = define.define_method(rt, prototype, "anchor", html_anchor, 1);
    _ = define.define_method(rt, prototype, "big", html_big, 0);
    _ = define.define_method(rt, prototype, "blink", html_blink, 0);
    _ = define.define_method(rt, prototype, "bold", html_bold, 0);
    _ = define.define_method(rt, prototype, "fixed", html_fixed, 0);
    _ = define.define_method(rt, prototype, "fontcolor", html_fontcolor, 1);
    _ = define.define_method(rt, prototype, "fontsize", html_fontsize, 1);
    _ = define.define_method(rt, prototype, "italics", html_italics, 0);
    _ = define.define_method(rt, prototype, "link", html_link, 1);
    _ = define.define_method(rt, prototype, "small", html_small, 0);
    _ = define.define_method(rt, prototype, "strike", html_strike, 0);
    _ = define.define_method(rt, prototype, "sub", html_sub, 0);
    _ = define.define_method(rt, prototype, "sup", html_sup, 0);
}

//
// A growable list of UTF-16 code units on the system allocator.
//
pub const UnitList = std.ArrayList(u16);

//
// Stops the program when the system allocator fails.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Returns a copy of a string value's code units; the caller frees it with the system allocator.
//
pub fn copy_units(rt: *Runtime, text: Value) []u16 {
    const gpa = runtime_state.system_allocator(rt);
    const units = string.units_of(rt, text);
    const count = string.units_length(units);
    const copy = gpa.alloc(u16, count) catch out_of_memory(rt);
    for (copy, 0..) |*unit, index| {
        unit.* = string.unit_at(units, index);
    }
    return copy;
}

//
// Appends units to a list.
//
pub fn append_units(rt: *Runtime, list: *UnitList, units: []const u16) void {
    list.appendSlice(runtime_state.system_allocator(rt), units) catch out_of_memory(rt);
}

//
// Appends the WTF-8 or ASCII bytes of a literal to a list as units.
//
pub fn append_ascii(rt: *Runtime, list: *UnitList, text: []const u8) void {
    for (text) |byte| {
        list.append(runtime_state.system_allocator(rt), byte) catch out_of_memory(rt);
    }
}

//
// Appends a code point as one or two units.
//
pub fn append_code_point(rt: *Runtime, list: *UnitList, code_point: u21) void {
    const gpa = runtime_state.system_allocator(rt);
    if (code_point < 0x10000) {
        list.append(gpa, @intCast(code_point)) catch out_of_memory(rt);
        return;
    }
    const offset = code_point - 0x10000;
    list.append(gpa, @intCast(0xD800 + (offset >> 10))) catch out_of_memory(rt);
    list.append(gpa, @intCast(0xDC00 + (offset & 0x3FF))) catch out_of_memory(rt);
}

//
// Makes a string from a list's units and frees the list.
//
pub fn finish(rt: *Runtime, list: *UnitList) Value {
    const made = string.string_from_utf16(rt, list.items);
    list.deinit(runtime_state.system_allocator(rt));
    return made;
}

//
// RequireObjectCoercible(this) then ToString, with V8's message naming the method.
//
pub fn this_string(rt: *Runtime, call: *const NativeCall, method: []const u8) Thrown!Value {
    if (value_module.is_nullish(call.this)) {
        var message: errors.MessageText = .empty;
        errors.append_text(rt, &message, "String.prototype.");
        errors.append_text(rt, &message, method);
        errors.append_text(rt, &message, " called on null or undefined");
        return errors.throw_built(rt, .type_error, &message);
    }
    return conversions.to_string(rt, call.this);
}

//
// Returns the code point at a position and how many units it takes (CodePointAt).
//
pub fn code_point_of(units: []const u16, position: usize) struct { code_point: u21, count: u2, unpaired: bool } {
    const first = units[position];
    if (first < 0xD800 or first > 0xDFFF) {
        return .{ .code_point = first, .count = 1, .unpaired = false };
    }
    if (first >= 0xDC00 or position + 1 == units.len) {
        return .{ .code_point = first, .count = 1, .unpaired = true };
    }
    const second = units[position + 1];
    if (second < 0xDC00 or second > 0xDFFF) {
        return .{ .code_point = first, .count = 1, .unpaired = true };
    }
    const code_point = 0x10000 + ((@as(u21, first) - 0xD800) << 10) + (second - 0xDC00);
    return .{ .code_point = @intCast(code_point), .count = 2, .unpaired = false };
}

//
// Clamps a relative index (negative counts from the end) to 0..length.
//
pub fn relative_index(relative: f64, length: usize) usize {
    const size: f64 = @floatFromInt(length);
    if (relative < 0) {
        return @intFromFloat(@max(size + relative, 0));
    }
    return @intFromFloat(@min(relative, size));
}

//
// Clamps an integer to 0..length.
//
pub fn clamp_index(number: f64, length: usize) usize {
    const size: f64 = @floatFromInt(length);
    return @intFromFloat(@min(@max(number, 0), size));
}

//
// Returns the first index at or after `from` where `needle` is in `haystack` (StringIndexOf).
//
pub fn index_of_units(haystack: []const u16, needle: []const u16, from: usize) ?usize {
    if (from > haystack.len) {
        if (needle.len == 0) {
            return null;
        }
        return null;
    }
    const found = std.mem.indexOfPos(u16, haystack, from, needle) orelse return null;
    return found;
}

//
// IsRegExp: whether a value has a truthy @@match, or is a RegExp object when it has none.
//
pub fn is_regexp(rt: *Runtime, value: Value) Thrown!bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const matcher = try object.get_property(rt, value, runtime_state.well_known_symbol(rt, .match));
    if (matcher != undefined_value) {
        return conversions.to_boolean(matcher);
    }
    return object_layout.class_of(value) == .regexp;
}

//
// Throws the TypeError for a regular expression passed where a string must be.
//
pub fn throw_regexp_argument(rt: *Runtime, method: []const u8) Thrown {
    var message: errors.MessageText = .empty;
    errors.append_text(rt, &message, "First argument to String.prototype.");
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " must not be a regular expression");
    return errors.throw_built(rt, .type_error, &message);
}

//
// String.fromCodePoint(...codePoints).
//
pub fn from_code_point(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var list: UnitList = .empty;
    errdefer list.deinit(runtime_state.system_allocator(rt));
    for (call.arguments) |value| {
        const number = try conversions.to_number(rt, value);
        if (number != @trunc(number) or number < 0 or number > 0x10FFFF or std.math.isNan(number)) {
            var message: errors.MessageText = .empty;
            errors.append_text(rt, &message, "Invalid code point ");
            errors.append_value(rt, &message, try conversions.to_string(rt, value));
            return errors.throw_built(rt, .range_error, &message);
        }
        append_code_point(rt, &list, @intFromFloat(number));
    }
    return finish(rt, &list);
}

//
// String.raw(template, ...substitutions).
//
pub fn raw(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const cooked = try conversions.to_object(rt, argument(call, 0));
    const raw_key = define.key_of(rt, "raw");
    const literals = try conversions.to_object(rt, try object.get_property(rt, cooked, raw_key));
    const count = try conversions.length_of_array_like(rt, literals);
    var result = runtime_state.name_value(rt, .empty);
    var index: f64 = 0;
    while (index < count) : (index += 1) {
        const segment = try object.get_property(rt, literals, value_module.from_number(index));
        result = try string.concat(rt, result, try conversions.to_string(rt, segment));
        if (index + 1 == count) {
            break;
        }
        const position: usize = @intFromFloat(index + 1);
        if (position < call.arguments.len) {
            result = try string.concat(rt, result, try conversions.to_string(rt, call.arguments[position]));
        }
    }
    return result;
}

//
// String.prototype.at(index).
//
pub fn at(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "at");
    const length: f64 = @floatFromInt(string.length_of(text));
    var relative = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    if (relative < 0) {
        relative += length;
    }
    if (relative < 0 or relative >= length) {
        return undefined_value;
    }
    const position: u32 = @intFromFloat(relative);
    return string.substring(rt, text, position, position + 1);
}

//
// String.prototype.charAt(pos).
//
pub fn char_at(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "charAt");
    const position = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    const length: f64 = @floatFromInt(string.length_of(text));
    if (position < 0 or position >= length) {
        return runtime_state.name_value(rt, .empty);
    }
    const index: u32 = @intFromFloat(position);
    return string.substring(rt, text, index, index + 1);
}

//
// String.prototype.charCodeAt(pos).
//
pub fn char_code_at(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "charCodeAt");
    const position = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    const length: f64 = @floatFromInt(string.length_of(text));
    if (position < 0 or position >= length) {
        return value_module.from_number(std.math.nan(f64));
    }
    const units = string.units_of(rt, text);
    return value_module.from_number(@floatFromInt(string.unit_at(units, @intFromFloat(position))));
}

//
// String.prototype.codePointAt(pos).
//
pub fn code_point_at(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "codePointAt");
    const position = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    const length: f64 = @floatFromInt(string.length_of(text));
    if (position < 0 or position >= length) {
        return undefined_value;
    }
    const units = copy_units(rt, text);
    defer runtime_state.system_allocator(rt).free(units);
    const found = code_point_of(units, @intFromFloat(position));
    return value_module.from_number(@floatFromInt(found.code_point));
}

//
// String.prototype.concat(...strings).
//
pub fn concat(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var result = try this_string(rt, call, "concat");
    for (call.arguments) |value| {
        result = try string.concat(rt, result, try conversions.to_string(rt, value));
    }
    return result;
}

//
// The search string of startsWith, endsWith and includes: a TypeError for a regular expression.
//
pub fn search_string(rt: *Runtime, call: *const NativeCall, method: []const u8) Thrown!Value {
    const value = argument(call, 0);
    if (try is_regexp(rt, value)) {
        return throw_regexp_argument(rt, method);
    }
    return conversions.to_string(rt, value);
}

//
// String.prototype.endsWith(searchString, endPosition).
//
pub fn ends_with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "endsWith");
    const needle_value = try search_string(rt, call, "endsWith");
    const gpa = runtime_state.system_allocator(rt);
    const units = copy_units(rt, text);
    defer gpa.free(units);
    const needle = copy_units(rt, needle_value);
    defer gpa.free(needle);
    var end = units.len;
    if (argument(call, 1) != undefined_value) {
        end = clamp_index(try conversions.to_integer_or_infinity(rt, argument(call, 1)), units.len);
    }
    if (needle.len > end) {
        return value_module.from_boolean(false);
    }
    return value_module.from_boolean(std.mem.eql(u16, units[end - needle.len .. end], needle));
}

//
// String.prototype.startsWith(searchString, position).
//
pub fn starts_with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "startsWith");
    const needle_value = try search_string(rt, call, "startsWith");
    const gpa = runtime_state.system_allocator(rt);
    const units = copy_units(rt, text);
    defer gpa.free(units);
    const needle = copy_units(rt, needle_value);
    defer gpa.free(needle);
    const start = clamp_index(try conversions.to_integer_or_infinity(rt, argument(call, 1)), units.len);
    if (start + needle.len > units.len) {
        return value_module.from_boolean(false);
    }
    return value_module.from_boolean(std.mem.eql(u16, units[start .. start + needle.len], needle));
}

//
// String.prototype.includes(searchString, position).
//
pub fn includes(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "includes");
    const needle_value = try search_string(rt, call, "includes");
    const gpa = runtime_state.system_allocator(rt);
    const units = copy_units(rt, text);
    defer gpa.free(units);
    const needle = copy_units(rt, needle_value);
    defer gpa.free(needle);
    const start = clamp_index(try conversions.to_integer_or_infinity(rt, argument(call, 1)), units.len);
    return value_module.from_boolean(index_of_units(units, needle, start) != null);
}

//
// String.prototype.indexOf(searchString, position).
//
pub fn index_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "indexOf");
    const needle_value = try conversions.to_string(rt, argument(call, 0));
    const gpa = runtime_state.system_allocator(rt);
    const units = copy_units(rt, text);
    defer gpa.free(units);
    const needle = copy_units(rt, needle_value);
    defer gpa.free(needle);
    const start = clamp_index(try conversions.to_integer_or_infinity(rt, argument(call, 1)), units.len);
    const found = index_of_units(units, needle, start) orelse return value_module.from_number(-1);
    return value_module.from_number(@floatFromInt(found));
}

//
// String.prototype.lastIndexOf(searchString, position).
//
pub fn last_index_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "lastIndexOf");
    const needle_value = try conversions.to_string(rt, argument(call, 0));
    const position_number = try conversions.to_number(rt, argument(call, 1));
    const gpa = runtime_state.system_allocator(rt);
    const units = copy_units(rt, text);
    defer gpa.free(units);
    const needle = copy_units(rt, needle_value);
    defer gpa.free(needle);
    var position: f64 = std.math.inf(f64);
    if (!std.math.isNan(position_number)) {
        position = conversions.integer_or_infinity(position_number);
    }
    if (needle.len > units.len) {
        return value_module.from_number(-1);
    }
    var start = clamp_index(position, units.len - needle.len);
    while (true) {
        if (std.mem.eql(u16, units[start .. start + needle.len], needle)) {
            return value_module.from_number(@floatFromInt(start));
        }
        if (start == 0) {
            return value_module.from_number(-1);
        }
        start -= 1;
    }
}

//
// String.prototype.isWellFormed().
//
pub fn is_well_formed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "isWellFormed");
    const units = copy_units(rt, text);
    defer runtime_state.system_allocator(rt).free(units);
    var position: usize = 0;
    while (position < units.len) {
        const found = code_point_of(units, position);
        if (found.unpaired) {
            return value_module.from_boolean(false);
        }
        position += found.count;
    }
    return value_module.from_boolean(true);
}

//
// String.prototype.toWellFormed(): each lone surrogate becomes U+FFFD.
//
pub fn to_well_formed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "toWellFormed");
    const units = copy_units(rt, text);
    defer runtime_state.system_allocator(rt).free(units);
    var position: usize = 0;
    while (position < units.len) {
        const found = code_point_of(units, position);
        if (found.unpaired) {
            units[position] = 0xFFFD;
        }
        position += found.count;
    }
    return string.string_from_utf16(rt, units);
}

//
// String.prototype.localeCompare(that): code unit order (no locale data).
//
pub fn locale_compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "localeCompare");
    const that = try conversions.to_string(rt, argument(call, 0));
    return switch (string.compare(rt, text, that)) {
        .lt => value_module.from_number(-1),
        .eq => value_module.from_number(0),
        .gt => value_module.from_number(1),
    };
}

//
// Calls `value[symbol](this_value, extra)` when value is not nullish and has that method;
// returns null when it has none.
//
pub fn delegate(rt: *Runtime, value: Value, which: runtime_state.WellKnownSymbol, arguments: []const Value) Thrown!?Value {
    if (value_module.is_nullish(value)) {
        return null;
    }
    const method = try conversions.get_method(rt, value, runtime_state.well_known_symbol(rt, which));
    if (method == undefined_value) {
        return null;
    }
    return try function.call(rt, method, value, arguments);
}

//
// RegExpCreate(pattern, flags) then Invoke(rx, symbol, [text]).
//
pub fn invoke_on_new_regexp(rt: *Runtime, pattern: Value, flags: Value, which: runtime_state.WellKnownSymbol, text: Value) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .regexp_constructor);
    var pattern_text = undefined_value;
    if (pattern != undefined_value) {
        pattern_text = try conversions.to_string(rt, pattern);
    }
    const created = try function.construct(rt, constructor, &.{ pattern_text, flags }, constructor);
    const method = try conversions.get_method(rt, created, runtime_state.well_known_symbol(rt, which));
    if (method == undefined_value) {
        return errors.throw_type_error(rt, "RegExp method is not a function");
    }
    return function.call(rt, method, created, &.{text});
}

//
// String.prototype.match(regexp).
//
pub fn match(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (value_module.is_nullish(call.this)) {
        _ = try this_string(rt, call, "match");
    }
    const regexp = argument(call, 0);
    if (try delegate(rt, regexp, .match, &.{call.this})) |result| {
        return result;
    }
    const text = try this_string(rt, call, "match");
    return invoke_on_new_regexp(rt, regexp, undefined_value, .match, text);
}

//
// String.prototype.matchAll(regexp).
//
pub fn match_all(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (value_module.is_nullish(call.this)) {
        _ = try this_string(rt, call, "matchAll");
    }
    const regexp = argument(call, 0);
    if (!value_module.is_nullish(regexp) and try is_regexp(rt, regexp)) {
        const flags = try object.get_property(rt, regexp, define.key_of(rt, "flags"));
        if (value_module.is_nullish(flags)) {
            return errors.throw_type_error(rt, "String.prototype.matchAll called with a non-global RegExp argument");
        }
        const flag_units = copy_units(rt, try conversions.to_string(rt, flags));
        defer runtime_state.system_allocator(rt).free(flag_units);
        if (std.mem.indexOfScalar(u16, flag_units, 'g') == null) {
            return errors.throw_type_error(rt, "String.prototype.matchAll called with a non-global RegExp argument");
        }
    }
    if (try delegate(rt, regexp, .match_all, &.{call.this})) |result| {
        return result;
    }
    const text = try this_string(rt, call, "matchAll");
    return invoke_on_new_regexp(rt, regexp, define.key_of(rt, "g"), .match_all, text);
}

//
// String.prototype.search(regexp).
//
pub fn search(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (value_module.is_nullish(call.this)) {
        _ = try this_string(rt, call, "search");
    }
    const regexp = argument(call, 0);
    if (try delegate(rt, regexp, .search, &.{call.this})) |result| {
        return result;
    }
    const text = try this_string(rt, call, "search");
    return invoke_on_new_regexp(rt, regexp, undefined_value, .search, text);
}

//
// GetSubstitution for a string match (no captures): appends `replacement` with $$, $&, $` and $'
// expanded.
//
pub fn append_substitution(rt: *Runtime, list: *UnitList, matched: []const u16, units: []const u16, position: usize, replacement: []const u16) void {
    var index: usize = 0;
    while (index < replacement.len) : (index += 1) {
        const unit = replacement[index];
        if (unit != '$' or index + 1 == replacement.len) {
            append_units(rt, list, &.{unit});
            continue;
        }
        const next = replacement[index + 1];
        switch (next) {
            '$' => append_units(rt, list, &.{'$'}),
            '&' => append_units(rt, list, matched),
            '`' => append_units(rt, list, units[0..position]),
            '\'' => append_units(rt, list, units[@min(position + matched.len, units.len)..]),
            else => {
                append_units(rt, list, &.{unit});
                continue;
            },
        }
        index += 1;
    }
}

//
// The shared body of replace and replaceAll for a string search value.
//
pub fn replace_string(rt: *Runtime, call: *const NativeCall, text: Value, all: bool) Thrown!Value {
    const search_value = try conversions.to_string(rt, argument(call, 0));
    var replace_value = argument(call, 1);
    const functional = object.is_callable(replace_value);
    if (!functional) {
        replace_value = try conversions.to_string(rt, replace_value);
    }
    const gpa = runtime_state.system_allocator(rt);
    const units = copy_units(rt, text);
    defer gpa.free(units);
    const needle = copy_units(rt, search_value);
    defer gpa.free(needle);
    var positions: std.ArrayList(usize) = .empty;
    defer positions.deinit(gpa);
    const advance = @max(needle.len, 1);
    var found = index_of_units(units, needle, 0);
    while (found) |position| {
        positions.append(gpa, position) catch out_of_memory(rt);
        if (!all) {
            break;
        }
        found = index_of_units(units, needle, position + advance);
    }
    if (positions.items.len == 0) {
        return text;
    }
    var replacement: []u16 = &.{};
    defer gpa.free(replacement);
    if (!functional) {
        replacement = copy_units(rt, replace_value);
    }
    var list: UnitList = .empty;
    errdefer list.deinit(gpa);
    var end_of_last: usize = 0;
    for (positions.items) |position| {
        append_units(rt, &list, units[end_of_last..position]);
        if (functional) {
            const arguments = [_]Value{ search_value, value_module.from_number(@floatFromInt(position)), text };
            const result = try conversions.to_string(rt, try function.call(rt, replace_value, undefined_value, &arguments));
            const result_units = copy_units(rt, result);
            defer gpa.free(result_units);
            append_units(rt, &list, result_units);
        } else {
            append_substitution(rt, &list, needle, units, position, replacement);
        }
        end_of_last = position + needle.len;
    }
    append_units(rt, &list, units[end_of_last..]);
    return finish(rt, &list);
}

//
// String.prototype.replace(searchValue, replaceValue).
//
pub fn replace(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (value_module.is_nullish(call.this)) {
        _ = try this_string(rt, call, "replace");
    }
    if (try delegate(rt, argument(call, 0), .replace, &.{ call.this, argument(call, 1) })) |result| {
        return result;
    }
    const text = try this_string(rt, call, "replace");
    return replace_string(rt, call, text, false);
}

//
// String.prototype.replaceAll(searchValue, replaceValue).
//
pub fn replace_all(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (value_module.is_nullish(call.this)) {
        _ = try this_string(rt, call, "replaceAll");
    }
    const search_value = argument(call, 0);
    if (!value_module.is_nullish(search_value) and try is_regexp(rt, search_value)) {
        const flags = try object.get_property(rt, search_value, define.key_of(rt, "flags"));
        if (value_module.is_nullish(flags)) {
            return errors.throw_type_error(rt, "replaceAll must be called with a global RegExp");
        }
        const flag_units = copy_units(rt, try conversions.to_string(rt, flags));
        defer runtime_state.system_allocator(rt).free(flag_units);
        if (std.mem.indexOfScalar(u16, flag_units, 'g') == null) {
            return errors.throw_type_error(rt, "replaceAll must be called with a global RegExp");
        }
    }
    if (try delegate(rt, search_value, .replace, &.{ call.this, argument(call, 1) })) |result| {
        return result;
    }
    const text = try this_string(rt, call, "replaceAll");
    return replace_string(rt, call, text, true);
}

//
// String.prototype.split(separator, limit).
//
pub fn split(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (value_module.is_nullish(call.this)) {
        _ = try this_string(rt, call, "split");
    }
    if (try delegate(rt, argument(call, 0), .split, &.{ call.this, argument(call, 1) })) |result| {
        return result;
    }
    const text = try this_string(rt, call, "split");
    var limit: u32 = std.math.maxInt(u32);
    if (argument(call, 1) != undefined_value) {
        limit = try conversions.to_uint32(rt, argument(call, 1));
    }
    const separator = try conversions.to_string(rt, argument(call, 0));
    const result = array.create_array(rt, 0);
    if (limit == 0) {
        return result;
    }
    if (argument(call, 0) == undefined_value) {
        array.append(rt, result, text);
        return result;
    }
    const gpa = runtime_state.system_allocator(rt);
    const units = copy_units(rt, text);
    defer gpa.free(units);
    const needle = copy_units(rt, separator);
    defer gpa.free(needle);
    if (needle.len == 0) {
        const count = @min(units.len, limit);
        for (0..count) |index| {
            array.append(rt, result, string.substring(rt, text, @intCast(index), @intCast(index + 1)));
        }
        return result;
    }
    if (units.len == 0) {
        array.append(rt, result, text);
        return result;
    }
    var start: usize = 0;
    var count: u32 = 0;
    while (index_of_units(units, needle, start)) |position| {
        array.append(rt, result, string.substring(rt, text, @intCast(start), @intCast(position)));
        count += 1;
        if (count == limit) {
            return result;
        }
        start = position + needle.len;
    }
    array.append(rt, result, string.substring(rt, text, @intCast(start), @intCast(units.len)));
    return result;
}

//
// String.prototype.normalize(form): the Unicode normalization forms NFC, NFD, NFKC and NFKD.
//
pub fn normalize(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "normalize");
    const form = argument(call, 0);
    var compatibility = false;
    var compose = true;
    if (form != undefined_value) {
        const form_text = try conversions.to_string(rt, form);
        if (string.equals_latin1(rt, form_text, "NFD")) {
            compose = false;
        } else if (string.equals_latin1(rt, form_text, "NFKC")) {
            compatibility = true;
        } else if (string.equals_latin1(rt, form_text, "NFKD")) {
            compatibility = true;
            compose = false;
        } else if (!string.equals_latin1(rt, form_text, "NFC")) {
            var message: errors.MessageText = .empty;
            errors.append_text(rt, &message, "The normalization form should be one of NFC, NFD, NFKC, NFKD.");
            return errors.throw_built(rt, .range_error, &message);
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    const units = copy_units(rt, text);
    defer gpa.free(units);
    const normalized = normalize_units(gpa, units, compatibility, compose) catch out_of_memory(rt);
    defer gpa.free(normalized);
    if (std.mem.eql(u16, units, normalized)) {
        return text;
    }
    return string.string_from_utf16(rt, normalized);
}

pub const hangul_syllable_base = 0xAC00;
pub const hangul_leading_base = 0x1100;
pub const hangul_vowel_base = 0x1161;
pub const hangul_trailing_base = 0x11A7;
pub const hangul_vowel_count = 21;
pub const hangul_trailing_count = 28;
pub const hangul_syllable_count = 11172;

//
// Normalizes UTF-16 units: full decomposition (canonical or compatibility), canonical ordering
// and, when compose is set, canonical composition. Lone surrogates pass through as starters. The
// caller frees the result.
//
pub fn normalize_units(gpa: Allocator, units: []const u16, compatibility: bool, compose: bool) Allocator.Error![]u16 {
    var points: std.ArrayList(u21) = .empty;
    defer points.deinit(gpa);
    var position: usize = 0;
    while (position < units.len) {
        const found = code_point_of(units, position);
        position += found.count;
        try decompose(gpa, &points, found.code_point, compatibility);
    }
    order_canonically(points.items);
    var count = points.items.len;
    if (compose) {
        count = compose_canonically(points.items);
    }
    var result: UnitList = .empty;
    errdefer result.deinit(gpa);
    for (points.items[0..count]) |code_point| {
        if (code_point < 0x10000) {
            try result.append(gpa, @intCast(code_point));
        } else {
            const offset = code_point - 0x10000;
            try result.append(gpa, @intCast(0xD800 + (offset >> 10)));
            try result.append(gpa, @intCast(0xDC00 + (offset & 0x3FF)));
        }
    }
    return result.toOwnedSlice(gpa);
}

//
// Appends the full decomposition of one code point.
//
pub fn decompose(gpa: Allocator, points: *std.ArrayList(u21), code_point: u21, compatibility: bool) Allocator.Error!void {
    if (code_point >= hangul_syllable_base and code_point < hangul_syllable_base + hangul_syllable_count) {
        const index = code_point - hangul_syllable_base;
        const per_leading = hangul_vowel_count * hangul_trailing_count;
        try points.append(gpa, hangul_leading_base + index / per_leading);
        try points.append(gpa, hangul_vowel_base + (index % per_leading) / hangul_trailing_count);
        const trailing = index % hangul_trailing_count;
        if (trailing != 0) {
            try points.append(gpa, hangul_trailing_base + trailing);
        }
        return;
    }
    var mapping: ?[]const u16 = null;
    if (compatibility) {
        mapping = find_decomposition(&unicode_normalization.compatibility_entries, &unicode_normalization.compatibility_data, code_point);
    }
    if (mapping == null) {
        mapping = find_decomposition(&unicode_normalization.canonical_entries, &unicode_normalization.canonical_data, code_point);
    }
    const units = mapping orelse {
        try points.append(gpa, code_point);
        return;
    };
    var position: usize = 0;
    while (position < units.len) {
        const found = code_point_of(units, position);
        position += found.count;
        try points.append(gpa, found.code_point);
    }
}

//
// Looks a code point up in a decomposition table; returns its UTF-16 units.
//
pub fn find_decomposition(entries: []const u64, data: []const u16, code_point: u21) ?[]const u16 {
    var low: usize = 0;
    var high: usize = entries.len;
    while (low < high) {
        const middle = (low + high) / 2;
        const key: u21 = @intCast(entries[middle] >> 32);
        if (key == code_point) {
            const offset: usize = @intCast((entries[middle] >> 8) & 0xFFFFFF);
            const length: usize = @intCast(entries[middle] & 0xFF);
            return data[offset .. offset + length];
        }
        if (key < code_point) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return null;
}

//
// The combining class rank of a code point (0 for starters); ranks keep the order of the classes.
//
pub fn combining_class(code_point: u21) u8 {
    const ranges = &unicode_normalization.class_ranges;
    var low: usize = 0;
    var high: usize = ranges.len;
    while (low < high) {
        const middle = (low + high) / 2;
        if (code_point < ranges[middle].first) {
            high = middle;
        } else if (code_point > ranges[middle].last) {
            low = middle + 1;
        } else {
            return ranges[middle].rank;
        }
    }
    return 0;
}

//
// The canonical ordering algorithm: a stable sort of each run of non-starters by class.
//
pub fn order_canonically(points: []u21) void {
    var index: usize = 1;
    while (index < points.len) : (index += 1) {
        const moving = points[index];
        const class = combining_class(moving);
        if (class == 0) {
            continue;
        }
        var place = index;
        while (place > 0 and combining_class(points[place - 1]) > class) {
            points[place] = points[place - 1];
            place -= 1;
        }
        points[place] = moving;
    }
}

//
// The primary composite of a pair, Hangul included, or null.
//
pub fn compose_pair(first: u21, second: u21) ?u21 {
    if (first >= hangul_leading_base and first < hangul_leading_base + 19 and
        second >= hangul_vowel_base and second < hangul_vowel_base + hangul_vowel_count)
    {
        const leading = first - hangul_leading_base;
        const vowel = second - hangul_vowel_base;
        return hangul_syllable_base + (leading * hangul_vowel_count + vowel) * hangul_trailing_count;
    }
    if (first >= hangul_syllable_base and first < hangul_syllable_base + hangul_syllable_count and
        (first - hangul_syllable_base) % hangul_trailing_count == 0 and
        second > hangul_trailing_base and second < hangul_trailing_base + hangul_trailing_count)
    {
        return first + (second - hangul_trailing_base);
    }
    const key = (@as(u64, first) << 21) | second;
    const keys = &unicode_normalization.composition_keys;
    var low: usize = 0;
    var high: usize = keys.len;
    while (low < high) {
        const middle = (low + high) / 2;
        if (keys[middle] == key) {
            return unicode_normalization.composition_values[middle];
        }
        if (keys[middle] < key) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return null;
}

//
// The canonical composition algorithm, in place; returns the new length.
//
pub fn compose_canonically(points: []u21) usize {
    if (points.len == 0) {
        return 0;
    }
    var starter: ?usize = null;
    var count: usize = 0;
    var last_class: u8 = 0;
    for (points) |code_point| {
        const class = combining_class(code_point);
        if (starter) |starter_index| {
            const blocked = count > starter_index + 1 and (last_class == 0 or last_class >= class);
            if (!blocked) {
                if (compose_pair(points[starter_index], code_point)) |composite| {
                    points[starter_index] = composite;
                    continue;
                }
            }
        }
        if (class == 0) {
            starter = count;
        }
        last_class = class;
        points[count] = code_point;
        count += 1;
    }
    return count;
}

//
// The shared body of padStart and padEnd (StringPad).
//
pub fn pad(rt: *Runtime, call: *const NativeCall, method: []const u8, at_start: bool) Thrown!Value {
    const text = try this_string(rt, call, method);
    const max_length = try conversions.to_length(rt, argument(call, 0));
    const length = string.length_of(text);
    if (max_length <= @as(f64, @floatFromInt(length))) {
        return text;
    }
    var filler = define.key_of(rt, " ");
    if (argument(call, 1) != undefined_value) {
        filler = try conversions.to_string(rt, argument(call, 1));
    }
    if (string.length_of(filler) == 0) {
        return text;
    }
    if (max_length > @as(f64, @floatFromInt(string.length_max))) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
    const gpa = runtime_state.system_allocator(rt);
    const filler_units = copy_units(rt, filler);
    defer gpa.free(filler_units);
    const fill_length = @as(usize, @intFromFloat(max_length)) - length;
    var list: UnitList = .empty;
    errdefer list.deinit(gpa);
    var filled: usize = 0;
    while (filled < fill_length) {
        const take = @min(filler_units.len, fill_length - filled);
        append_units(rt, &list, filler_units[0..take]);
        filled += take;
    }
    const padding = finish(rt, &list);
    if (at_start) {
        return string.concat(rt, padding, text);
    }
    return string.concat(rt, text, padding);
}

//
// String.prototype.padEnd(maxLength, fillString).
//
pub fn pad_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return pad(rt, call, "padEnd", false);
}

//
// String.prototype.padStart(maxLength, fillString).
//
pub fn pad_start(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return pad(rt, call, "padStart", true);
}

//
// String.prototype.repeat(count).
//
pub fn repeat(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "repeat");
    const count = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    if (count < 0 or std.math.isInf(count)) {
        var message: errors.MessageText = .empty;
        errors.append_text(rt, &message, "Invalid count value: ");
        errors.append_value(rt, &message, try conversions.to_string(rt, value_module.from_number(count)));
        return errors.throw_built(rt, .range_error, &message);
    }
    const length = string.length_of(text);
    if (count == 0 or length == 0) {
        return runtime_state.name_value(rt, .empty);
    }
    if (count * @as(f64, @floatFromInt(length)) > @as(f64, @floatFromInt(string.length_max))) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
    var result = runtime_state.name_value(rt, .empty);
    var power = text;
    var remaining: u64 = @intFromFloat(count);
    while (remaining > 0) {
        if (remaining & 1 != 0) {
            result = try string.concat(rt, result, power);
        }
        remaining >>= 1;
        if (remaining > 0) {
            power = try string.concat(rt, power, power);
        }
    }
    return result;
}

//
// String.prototype.slice(start, end).
//
pub fn slice(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "slice");
    const length = string.length_of(text);
    const start = relative_index(try conversions.to_integer_or_infinity(rt, argument(call, 0)), length);
    var end: usize = length;
    if (argument(call, 1) != undefined_value) {
        end = relative_index(try conversions.to_integer_or_infinity(rt, argument(call, 1)), length);
    }
    if (start >= end) {
        return runtime_state.name_value(rt, .empty);
    }
    return string.substring(rt, text, @intCast(start), @intCast(end));
}

//
// String.prototype.substring(start, end).
//
pub fn substring(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "substring");
    const length = string.length_of(text);
    const start = clamp_index(try conversions.to_integer_or_infinity(rt, argument(call, 0)), length);
    var end: usize = length;
    if (argument(call, 1) != undefined_value) {
        end = clamp_index(try conversions.to_integer_or_infinity(rt, argument(call, 1)), length);
    }
    return string.substring(rt, text, @intCast(@min(start, end)), @intCast(@max(start, end)));
}

//
// String.prototype.substr(start, length) (Annex B).
//
pub fn substr(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "substr");
    const size = string.length_of(text);
    const start = relative_index(try conversions.to_integer_or_infinity(rt, argument(call, 0)), size);
    var count: f64 = @floatFromInt(size);
    if (argument(call, 1) != undefined_value) {
        count = try conversions.to_integer_or_infinity(rt, argument(call, 1));
    }
    const end = clamp_index(@as(f64, @floatFromInt(start)) + count, size);
    if (start >= end) {
        return runtime_state.name_value(rt, .empty);
    }
    return string.substring(rt, text, @intCast(start), @intCast(end));
}

//
// Appends the lower-case mapping of a code point. Covers ASCII, Latin-1, Latin Extended-A,
// Greek and Cyrillic; other code points are kept.
//
pub fn append_lower(rt: *Runtime, list: *UnitList, code_point: u21) void {
    const mapped: u21 = switch (code_point) {
        'A'...'Z', 0xC0...0xD6, 0xD8...0xDE => code_point + 0x20,
        0x100...0x12F, 0x132...0x137, 0x14A...0x177 => code_point | 1,
        0x139...0x148, 0x179...0x17E => if (code_point & 1 == 1) code_point + 1 else code_point,
        0x130 => {
            append_code_point(rt, list, 'i');
            append_code_point(rt, list, 0x307);
            return;
        },
        0x178 => 0xFF,
        0x1C4, 0x1C7, 0x1CA => code_point + 2,
        0x1C5, 0x1C8, 0x1CB => code_point + 1,
        0x386 => 0x3AC,
        0x388...0x38A => code_point + 37,
        0x38C => 0x3CC,
        0x38E, 0x38F => code_point + 63,
        0x391...0x3A1, 0x3A3...0x3AB => code_point + 32,
        0x400...0x40F => code_point + 80,
        0x410...0x42F => code_point + 32,
        0x460...0x481, 0x48A...0x4BF, 0x4D0...0x52F => code_point | 1,
        0x1E00...0x1E95, 0x1EA0...0x1EFF => code_point | 1,
        0x531...0x556 => code_point + 48,
        0xFF21...0xFF3A => code_point + 32,
        else => code_point,
    };
    append_code_point(rt, list, mapped);
}

//
// Appends the upper-case mapping of a code point (the inverse ranges of append_lower, with
// ß becoming SS).
//
pub fn append_upper(rt: *Runtime, list: *UnitList, code_point: u21) void {
    const mapped: u21 = switch (code_point) {
        'a'...'z', 0xE0...0xF6, 0xF8...0xFE => code_point - 0x20,
        0xDF => {
            append_code_point(rt, list, 'S');
            append_code_point(rt, list, 'S');
            return;
        },
        0xB5 => 0x39C,
        0xFF => 0x178,
        0x101...0x12F, 0x133...0x137, 0x14B...0x177 => if (code_point & 1 == 1) code_point - 1 else code_point,
        0x13A...0x148, 0x17A...0x17E => if (code_point & 1 == 0) code_point - 1 else code_point,
        0x131 => 'I',
        0x1C6, 0x1C9, 0x1CC => code_point - 2,
        0x1C5, 0x1C8, 0x1CB => code_point - 1,
        0x3AC => 0x386,
        0x3AD...0x3AF => code_point - 37,
        0x3CC => 0x38C,
        0x3CD, 0x3CE => code_point - 63,
        0x3C2 => 0x3A3,
        0x3B1...0x3C1, 0x3C3...0x3CB => code_point - 32,
        0x430...0x44F => code_point - 32,
        0x450...0x45F => code_point - 80,
        0x461...0x481, 0x48B...0x4BF, 0x4D1...0x52F => if (code_point & 1 == 1) code_point - 1 else code_point,
        0x1E01...0x1E95, 0x1EA1...0x1EFF => if (code_point & 1 == 1) code_point - 1 else code_point,
        0x561...0x586 => code_point - 48,
        0xFF41...0xFF5A => code_point - 32,
        else => code_point,
    };
    append_code_point(rt, list, mapped);
}

//
// Maps every code point of a string through a case mapping.
//
pub fn map_case(rt: *Runtime, text: Value, upper: bool) Value {
    const gpa = runtime_state.system_allocator(rt);
    const units = copy_units(rt, text);
    defer gpa.free(units);
    var list: UnitList = .empty;
    list.ensureTotalCapacity(gpa, units.len) catch out_of_memory(rt);
    var position: usize = 0;
    while (position < units.len) {
        const found = code_point_of(units, position);
        if (upper) {
            append_upper(rt, &list, found.code_point);
        } else if (found.code_point == 0x3A3) {
            append_code_point(rt, &list, final_sigma(units, position));
        } else {
            append_lower(rt, &list, found.code_point);
        }
        position += found.count;
    }
    return finish(rt, &list);
}

//
// The lower case of a capital sigma: ς at the end of a word (a letter before it and none
// after), else σ.
//
pub fn final_sigma(units: []const u16, position: usize) u21 {
    const before_is_letter = position > 0 and is_cased_letter(units[position - 1]);
    const after_is_letter = position + 1 < units.len and is_cased_letter(units[position + 1]);
    if (before_is_letter and !after_is_letter) {
        return 0x3C2;
    }
    return 0x3C3;
}

//
// Whether a unit is a cased letter of the ranges append_lower knows.
//
pub fn is_cased_letter(unit: u16) bool {
    return switch (unit) {
        'A'...'Z', 'a'...'z', 0xC0...0x24F, 0x370...0x3FF, 0x400...0x52F => true,
        else => false,
    };
}

//
// String.prototype.toLowerCase() and toLocaleLowerCase().
//
pub fn to_lower_case(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "toLowerCase");
    return map_case(rt, text, false);
}

//
// String.prototype.toUpperCase() and toLocaleUpperCase().
//
pub fn to_upper_case(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try this_string(rt, call, "toUpperCase");
    return map_case(rt, text, true);
}

//
// Whether a unit is WhiteSpace or a LineTerminator.
//
pub fn is_trimmed(unit: u16) bool {
    return switch (unit) {
        0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF => true,
        else => false,
    };
}

//
// TrimString: removes white space from the start, the end or both.
//
pub fn trim_string(rt: *Runtime, call: *const NativeCall, method: []const u8, start: bool, end: bool) Thrown!Value {
    const text = try this_string(rt, call, method);
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var first: usize = 0;
    var last: usize = length;
    if (start) {
        while (first < length and is_trimmed(string.unit_at(units, first))) {
            first += 1;
        }
    }
    if (end) {
        while (last > first and is_trimmed(string.unit_at(units, last - 1))) {
            last -= 1;
        }
    }
    return string.substring(rt, text, @intCast(first), @intCast(last));
}

//
// String.prototype.trim().
//
pub fn trim(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return trim_string(rt, call, "trim", true, true);
}

//
// String.prototype.trimStart().
//
pub fn trim_start(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return trim_string(rt, call, "trimStart", true, false);
}

//
// String.prototype.trimEnd().
//
pub fn trim_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return trim_string(rt, call, "trimEnd", false, true);
}

//
// CreateHTML(string, tag, attribute, value) of Annex B.2.2.2.
//
pub fn create_html(rt: *Runtime, call: *const NativeCall, method: []const u8, tag: []const u8, attribute_name: []const u8) Thrown!Value {
    const text = try this_string(rt, call, method);
    const gpa = runtime_state.system_allocator(rt);
    var list: UnitList = .empty;
    errdefer list.deinit(gpa);
    append_ascii(rt, &list, "<");
    append_ascii(rt, &list, tag);
    if (attribute_name.len > 0) {
        const value = copy_units(rt, try conversions.to_string(rt, argument(call, 0)));
        defer gpa.free(value);
        append_ascii(rt, &list, " ");
        append_ascii(rt, &list, attribute_name);
        append_ascii(rt, &list, "=\"");
        for (value) |unit| {
            if (unit == '"') {
                append_ascii(rt, &list, "&quot;");
            } else {
                append_units(rt, &list, &.{unit});
            }
        }
        append_ascii(rt, &list, "\"");
    }
    append_ascii(rt, &list, ">");
    const body = copy_units(rt, text);
    defer gpa.free(body);
    append_units(rt, &list, body);
    append_ascii(rt, &list, "</");
    append_ascii(rt, &list, tag);
    append_ascii(rt, &list, ">");
    return finish(rt, &list);
}

pub fn html_anchor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "anchor", "a", "name");
}

pub fn html_big(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "big", "big", "");
}

pub fn html_blink(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "blink", "blink", "");
}

pub fn html_bold(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "bold", "b", "");
}

pub fn html_fixed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "fixed", "tt", "");
}

pub fn html_fontcolor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "fontcolor", "font", "color");
}

pub fn html_fontsize(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "fontsize", "font", "size");
}

pub fn html_italics(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "italics", "i", "");
}

pub fn html_link(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "link", "a", "href");
}

pub fn html_small(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "small", "small", "");
}

pub fn html_strike(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "strike", "strike", "");
}

pub fn html_sub(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "sub", "sub", "");
}

pub fn html_sup(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_html(rt, call, "sup", "sup", "");
}

test {
    _ = @import("string-methods.test.zig");
}
