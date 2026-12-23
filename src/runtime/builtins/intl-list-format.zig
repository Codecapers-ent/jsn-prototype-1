//
// Built-in area: Intl.ListFormat (ECMA-402 13). Joins a list of strings the way English does:
// "a, b, and c" for a conjunction, "a, b, or c" for a disjunction and "a, b, c" for a list of
// units, with the shorter separators of the short and narrow styles. jsn has English data only
// (intl.zig), so every locale gets these patterns.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const iteration = @import("../iteration.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const empty_value = value_module.empty_value;
const undefined_value = value_module.undefined_value;

//
// The fields of a ListFormat.
//
pub const field = struct {
    pub const locale = 0;
    pub const kind = 1;
    pub const style = 2;
    pub const count = 3;
};

const type_names = [_][]const u8{ "conjunction", "disjunction", "unit" };
const style_names = [_][]const u8{ "long", "short", "narrow" };

//
// The separators English uses for one type and style: between two items, between the items of a
// longer list, and before the last one.
//
pub const Patterns = struct {
    pair: []const u8,
    middle: []const u8,
    end: []const u8,
};

//
// The English patterns, by type then style.
//
pub const patterns = [3][3]Patterns{
    .{
        .{ .pair = " and ", .middle = ", ", .end = ", and " },
        .{ .pair = " & ", .middle = ", ", .end = ", & " },
        .{ .pair = ", ", .middle = ", ", .end = ", " },
    },
    .{
        .{ .pair = " or ", .middle = ", ", .end = ", or " },
        .{ .pair = " or ", .middle = ", ", .end = ", or " },
        .{ .pair = " or ", .middle = ", ", .end = ", or " },
    },
    .{
        .{ .pair = ", ", .middle = ", ", .end = ", " },
        .{ .pair = ", ", .middle = ", ", .end = ", " },
        .{ .pair = " ", .middle = " ", .end = " " },
    },
};

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "ListFormat", 0, prototype, 0);
    _ = define.define_method(rt, constructor, "supportedLocalesOf", supported_locales_of, 1);
    _ = define.define_method(rt, prototype, "resolvedOptions", resolved_options, 0);
    _ = define.define_method(rt, prototype, "format", format, 1);
    _ = define.define_method(rt, prototype, "formatToParts", format_to_parts, 1);
    define.define_string_tag(rt, prototype, "Intl.ListFormat");
    define.set_intrinsic(rt, .intl_list_format_prototype, prototype);
    return constructor;
}

//
// new Intl.ListFormat(locales, options).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return intl.throw_requires_new(rt, "ListFormat");
    }
    const made = try intl.create_service_object(rt, .intl_list_format, call.new_target, .intl_list_format_prototype, field.count);
    const gpa = runtime_state.system_allocator(rt);
    var requested = try intl.canonicalize_locale_list(rt, argument(call, 0));
    defer requested.deinit(gpa);
    const options = try intl.get_options_object(rt, argument(call, 1));
    try intl.read_locale_matcher(rt, options, "Intl.ListFormat");
    const resolved = intl.resolve_locale(&requested, &.{});
    const kind = try intl.get_string_option(rt, options, "type", &type_names, "Intl.ListFormat") orelse 0;
    const style = try intl.get_string_option(rt, options, "style", &style_names, "Intl.ListFormat") orelse 0;
    const fields = intl.fields_of(made);
    fields[field.locale] = string.string_from_latin1(rt, resolved.locale());
    fields[field.kind] = value_module.from_number(@floatFromInt(kind));
    fields[field.style] = value_module.from_number(@floatFromInt(style));
    return made;
}

//
// Intl.ListFormat.supportedLocalesOf(locales, options).
//
pub fn supported_locales_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return intl.supported_locales_of(rt, call, "Intl.ListFormat.supportedLocalesOf");
}

fn index_field(fields: []const Value, index: usize) usize {
    return @intFromFloat(value_module.to_number_unchecked(fields[index]));
}

//
// Intl.ListFormat.prototype.resolvedOptions().
//
pub fn resolved_options(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const format_object = try intl.require_service(rt, call.this, .intl_list_format, "Intl.ListFormat.prototype.resolvedOptions");
    const fields = intl.fields_of(format_object);
    const result = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "locale"), fields[field.locale]);
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "type"), string.string_from_latin1(rt, type_names[index_field(fields, field.kind)]));
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "style"), string.string_from_latin1(rt, style_names[index_field(fields, field.style)]));
    return result;
}

//
// StringListFromIterable(iterable): the strings an iterable yields, in an internal array.
//
pub fn string_list_from_iterable(rt: *Runtime, iterable: Value) Thrown!Value {
    const list = array.create_array(rt, 0);
    if (iterable == undefined_value) {
        return list;
    }
    if (!value_module.is_object(iterable)) {
        const method = if (value_module.is_nullish(iterable)) undefined_value else try @import("../conversions.zig").get_method(rt, iterable, runtime_state.well_known_symbol(rt, .iterator));
        if (method == undefined_value) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, if (iterable == value_module.null_value) "object" else errors.type_name_of(iterable));
            errors.append_text(rt, &message, " ");
            errors.append_plain_value(rt, &message, iterable);
            errors.append_text(rt, &message, " is not iterable (cannot read property Symbol(Symbol.iterator))");
            return errors.throw_built(rt, .type_error, &message);
        }
    }
    const record = try iteration.get_iterator(rt, iterable, false);
    while (true) {
        const next = try iteration.step(rt, record);
        if (next == empty_value) {
            break;
        }
        if (!value_module.is_string(next)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Iterable yielded ");
            errors.append_plain_value(rt, &message, next);
            errors.append_text(rt, &message, " which is not a string");
            iteration.close_on_throw(rt, record);
            return errors.throw_built(rt, .type_error, &message);
        }
        array.append(rt, list, next);
    }
    return list;
}

fn patterns_of(format_object: Value) Patterns {
    const fields = intl.fields_of(format_object);
    return patterns[index_field(fields, field.kind)][index_field(fields, field.style)];
}

//
// The separator before item `index` of a list of `count` items.
//
pub fn separator_before(chosen: Patterns, index: usize, count: usize) []const u8 {
    if (count == 2) return chosen.pair;
    if (index == count - 1) return chosen.end;
    return chosen.middle;
}

//
// Intl.ListFormat.prototype.format(list).
//
pub fn format(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const format_object = try intl.require_service(rt, call.this, .intl_list_format, "Intl.ListFormat.prototype.format");
    const list = try string_list_from_iterable(rt, argument(call, 0));
    const items = array.dense_elements_of(list);
    const chosen = patterns_of(format_object);
    var result = string.string_from_latin1(rt, "");
    for (items, 0..) |item, index| {
        if (index > 0) {
            result = try string.concat(rt, result, string.string_from_latin1(rt, separator_before(chosen, index, items.len)));
        }
        result = try string.concat(rt, result, item);
    }
    return result;
}

//
// Makes a { type, value } part.
//
pub fn make_part(rt: *Runtime, kind: []const u8, value: Value) Thrown!Value {
    const part = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, part, define.key_of(rt, "type"), string.string_from_latin1(rt, kind));
    try object.create_data_property_or_throw(rt, part, define.key_of(rt, "value"), value);
    return part;
}

//
// Intl.ListFormat.prototype.formatToParts(list).
//
pub fn format_to_parts(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const format_object = try intl.require_service(rt, call.this, .intl_list_format, "Intl.ListFormat.prototype.formatToParts");
    const list = try string_list_from_iterable(rt, argument(call, 0));
    const items = array.dense_elements_of(list);
    const chosen = patterns_of(format_object);
    const result = array.create_array(rt, items.len * 2);
    for (items, 0..) |item, index| {
        if (index > 0) {
            const separator = string.string_from_latin1(rt, separator_before(chosen, index, items.len));
            array.append(rt, result, try make_part(rt, "literal", separator));
        }
        array.append(rt, result, try make_part(rt, "element", item));
    }
    return result;
}

test {
    _ = @import("intl-list-format.test.zig");
}
