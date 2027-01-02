//
// Makes the Bun global's text functions: stringWidth, stripANSI, sliceAnsi, wrapAnsi, escapeHTML
// and indexOfLine. Reads their arguments and options as Bun does; the bun-ansi files hold the
// work on ANSI codes and widths, and the escaping of HTML and the search for a line are here.
// Ports the host functions of Bun's stringWidth.cpp, stripANSI.cpp, sliceAnsi.cpp, wrapAnsi.cpp
// and escapeHTML.cpp, and index_of_line of BunObject.rs.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const bun_ansi = @import("bun-ansi.zig");
const bun_ansi_slice = @import("bun-ansi-slice.zig");
const bun_ansi_width = @import("bun-ansi-width.zig");
const bun_ansi_wrap = @import("bun-ansi-wrap.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_buffer = @import("node-buffer.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const assert = std.debug.assert;
const attribute = property_table.attribute;

//
// Defines the text functions on the Bun object, writable and enumerable and not configurable.
//
pub fn define_strings(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    define_function(rt, bun, "stringWidth", string_width_body, 2, state);
    define_function(rt, bun, "stripANSI", strip_ansi_body, 1, state);
    define_function(rt, bun, "sliceAnsi", slice_ansi_body, 5, state);
    define_function(rt, bun, "wrapAnsi", wrap_ansi_body, 3, state);
    define_function(rt, bun, "escapeHTML", escape_html_body, 2, state);
    define_function(rt, bun, "indexOfLine", index_of_line_body, 1, state);
}

//
// Defines one function on the Bun object as Bun's property table does: writable, enumerable and
// not configurable.
//
pub fn define_function(
    rt: *Runtime,
    bun: Value,
    comptime name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) void {
    assert(value_module.is_object(bun));
    assert(value_module.is_object(state));
    const key = define.key_of(rt, name);
    const made = define.create_function(rt, body, key, length);
    define.slots_of(made)[0] = state;
    const attributes = attribute.writable | attribute.enumerable;
    object.define_property_with_attributes(rt, bun, key, made, attributes);
}

//
// Reads an option by name from the options object and its prototypes short of Object.prototype,
// so that a changed Object.prototype sets no option. Returns undefined when there is none.
//
pub fn option_value(rt: *Runtime, options: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(options));
    const key = define.key_of(rt, name);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    var holder = options;
    while (value_module.is_object(holder)) {
        if (object_layout.class_of(holder) == .proxy) {
            return object.get(rt, holder, key, options);
        }
        var descriptor: object.PropertyDescriptor = .{};
        if (try object.get_own_property(rt, holder, key, &descriptor)) {
            return object.get(rt, holder, key, options);
        }
        holder = try object.get_prototype_of(rt, holder);
        if (holder == object_prototype) {
            break;
        }
    }
    return value_module.undefined_value;
}

//
// Reads a true or false option of Bun.stringWidth: undefined, null and the empty string leave
// the default.
//
pub fn truthy_option(
    rt: *Runtime,
    options: Value,
    name: []const u8,
    default: bool,
) Thrown!bool {
    const value = try option_value(rt, options, name);
    if (value_module.is_nullish(value)) {
        return default;
    }
    if (value_module.is_string(value) and !conversions.to_boolean(value)) {
        return default;
    }
    return conversions.to_boolean(value);
}

//
// Throws the RangeError Bun throws for text that has no room in memory.
//
pub fn throw_out_of_memory(rt: *Runtime) Thrown {
    return errors.throw_range_error(rt, "Out of memory");
}

//
// Makes the string of Latin-1 bytes or UTF-16 units, or throws when they are too many.
//
pub fn string_of(rt: *Runtime, comptime Unit: type, units: []const Unit) Thrown!Value {
    if (units.len > string.length_max) {
        return throw_out_of_memory(rt);
    }
    if (Unit == u8) {
        return string.string_from_latin1(rt, units);
    }
    return string.string_from_utf16(rt, units);
}

//
// Returns the UTF-16 units of a string, a copy owned by the caller.
//
pub fn wide_units(rt: *Runtime, gpa: Allocator, text: Value) Allocator.Error![]u16 {
    const units = string.units_of(rt, text);
    const copy = try gpa.alloc(u16, string.units_length(units));
    for (copy, 0..) |*unit, index| {
        unit.* = string.unit_at(units, index);
    }
    return copy;
}

//
// Bun.stringWidth(input, options): how many terminal columns the text takes.
//
pub fn string_width_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const input = argument(call, 0);
    if (input == value_module.undefined_value) {
        return value_module.from_number(0);
    }
    const text = try conversions.to_string(rt, input);
    if (string.length_of(text) == 0) {
        return value_module.from_number(0);
    }
    var count_escapes = false;
    var ambiguous_is_narrow = true;
    var per_code_point = false;
    const options = argument(call, 1);
    if (value_module.is_object(options)) {
        count_escapes = try truthy_option(rt, options, "countAnsiEscapeCodes", false);
        ambiguous_is_narrow = try truthy_option(rt, options, "ambiguousIsNarrow", true);
        per_code_point = try truthy_option(rt, options, "perCodePoint", false);
    }
    const units = string.units_of(rt, text);
    const exclude = !count_escapes;
    const wide = !ambiguous_is_narrow;
    var width: usize = 0;
    if (units.latin1) |bytes| {
        if (per_code_point) {
            width = bun_ansi_width.per_code_point_text_width(u8, bytes, exclude, wide);
        } else {
            width = bun_ansi_width.latin1_width(bytes, exclude, wide);
        }
    } else if (per_code_point) {
        width = bun_ansi_width.per_code_point_text_width(u16, units.utf16.?, exclude, wide);
    } else {
        width = bun_ansi_width.utf16_width(units.utf16.?, exclude, wide);
    }
    return value_module.from_number(@floatFromInt(width));
}

//
// Bun.stripANSI(input): the text without its escape sequences.
//
pub fn strip_ansi_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try conversions.to_string(rt, argument(call, 0));
    const units = string.units_of(rt, text);
    if (units.latin1) |bytes| {
        return replaced_text(rt, u8, text, bytes, bun_ansi.strip_ansi);
    }
    return replaced_text(rt, u16, text, units.utf16.?, bun_ansi.strip_ansi);
}

//
// Returns the string that `replace` makes of the text's units, or the text itself when it makes
// none.
//
pub fn replaced_text(
    rt: *Runtime,
    comptime Unit: type,
    text: Value,
    units: []const Unit,
    comptime replace: anytype,
) Thrown!Value {
    const gpa = node_url.allocator_of(rt);
    const replaced = replace(Unit, gpa, units) catch {
        return throw_out_of_memory(rt);
    };
    const made = replaced orelse return text;
    defer gpa.free(made);
    return string_of(rt, Unit, made);
}

//
// Bun.sliceAnsi(input, start, end, ellipsis or options, ambiguousIsNarrow): the columns of the
// text from start to end. The fourth argument is the ellipsis, ambiguousIsNarrow itself or an
// object with both, and the fifth is read only beside an ellipsis or undefined.
//
pub fn slice_ansi_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try conversions.to_string(rt, argument(call, 0));
    if (string.length_of(text) == 0) {
        return text;
    }
    var start: f64 = 0;
    if (argument(call, 1) != value_module.undefined_value) {
        start = try conversions.to_integer_or_infinity(rt, argument(call, 1));
    }
    var end = std.math.inf(f64);
    if (argument(call, 2) != value_module.undefined_value) {
        end = try conversions.to_integer_or_infinity(rt, argument(call, 2));
    }
    var ellipsis = node_shared.text_value(rt, "");
    var ambiguous_is_narrow = true;
    const choice = argument(call, 3);
    if (value_module.is_string(choice) or choice == value_module.undefined_value) {
        if (value_module.is_string(choice)) {
            ellipsis = choice;
        }
        if (value_module.is_boolean(argument(call, 4))) {
            ambiguous_is_narrow = conversions.to_boolean(argument(call, 4));
        }
    } else if (value_module.is_boolean(choice)) {
        ambiguous_is_narrow = conversions.to_boolean(choice);
    } else if (value_module.is_object(choice)) {
        const held = try node_shared.property(rt, choice, "ellipsis");
        if (value_module.is_string(held)) {
            ellipsis = held;
        }
        const narrow = try node_shared.property(rt, choice, "ambiguousIsNarrow");
        if (narrow != value_module.undefined_value) {
            ambiguous_is_narrow = conversions.to_boolean(narrow);
        }
    }
    const gpa = node_url.allocator_of(rt);
    const input_units = wide_units(rt, gpa, text) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(input_units);
    const ellipsis_units = wide_units(rt, gpa, ellipsis) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(ellipsis_units);
    const result = bun_ansi_slice.slice_ansi(
        gpa,
        input_units,
        start,
        end,
        ellipsis_units,
        !ambiguous_is_narrow,
    ) catch {
        return throw_out_of_memory(rt);
    };
    switch (result) {
        .unchanged => return text,
        .ellipsis => return ellipsis,
        .empty => return node_shared.text_value(rt, ""),
        .units => |units| {
            defer gpa.free(units);
            return string_of(rt, u16, units);
        },
    }
}

//
// Bun.wrapAnsi(input, columns, options): the text wrapped to rows of that many columns. Columns
// that are not a positive number leave it as it is.
//
pub fn wrap_ansi_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try conversions.to_string(rt, argument(call, 0));
    if (string.length_of(text) == 0) {
        return text;
    }
    var columns: usize = 0;
    if (argument(call, 1) != value_module.undefined_value) {
        const number = try conversions.to_integer_or_infinity(rt, argument(call, 1));
        if (number > 0 and std.math.isFinite(number)) {
            columns = columns_of(number);
        }
    }
    var options: bun_ansi_wrap.WrapOptions = .{};
    const given = argument(call, 2);
    if (value_module.is_object(given)) {
        options.hard = conversions.to_boolean(try node_shared.property(rt, given, "hard"));
        const word_wrap = try node_shared.property(rt, given, "wordWrap");
        options.word_wrap = word_wrap != value_module.false_value;
        const trim = try node_shared.property(rt, given, "trim");
        options.trim = trim != value_module.false_value;
        const narrow = try node_shared.property(rt, given, "ambiguousIsNarrow");
        if (narrow != value_module.undefined_value) {
            options.ambiguous_is_narrow = conversions.to_boolean(narrow);
        }
    }
    if (columns == 0) {
        return text;
    }
    const gpa = node_url.allocator_of(rt);
    const input_units = wide_units(rt, gpa, text) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(input_units);
    const wrapped = bun_ansi_wrap.wrap_ansi(gpa, input_units, columns, &options) catch {
        return throw_out_of_memory(rt);
    };
    defer gpa.free(wrapped);
    return string_of(rt, u16, wrapped);
}

//
// Returns a positive, finite number of columns as an integer, the largest one for a number that
// has no room in 64 bits.
//
pub fn columns_of(number: f64) usize {
    assert(number > 0);
    return std.math.lossyCast(usize, number);
}

//
// Returns the entity that stands for a unit in HTML, or null for a unit that stands for itself.
//
pub fn html_entity(unit: u16) ?[]const u8 {
    return switch (unit) {
        '&' => "&amp;",
        '<' => "&lt;",
        '>' => "&gt;",
        '"' => "&quot;",
        '\'' => "&#x27;",
        else => null,
    };
}

//
// Returns the text with the five HTML metacharacters as entities, owned by the caller, or null
// when it has none of them.
//
pub fn escape_html(
    comptime Unit: type,
    gpa: Allocator,
    input: []const Unit,
) Allocator.Error!?[]Unit {
    var length = input.len;
    for (input) |unit| {
        if (html_entity(unit)) |entity| {
            length += entity.len - 1;
        }
    }
    if (length == input.len) {
        return null;
    }
    const output = try gpa.alloc(Unit, length);
    var written: usize = 0;
    for (input) |unit| {
        if (html_entity(unit)) |entity| {
            for (entity) |byte| {
                output[written] = byte;
                written += 1;
            }
        } else {
            output[written] = unit;
            written += 1;
        }
    }
    assert(written == length);
    return output;
}

//
// Bun.escapeHTML(input): the input as text with its HTML metacharacters escaped.
//
pub fn escape_html_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try conversions.to_string(rt, argument(call, 0));
    const units = string.units_of(rt, text);
    if (units.latin1) |bytes| {
        return replaced_text(rt, u8, text, bytes, escape_html);
    }
    return replaced_text(rt, u16, text, units.utf16.?, escape_html);
}

//
// Returns the index of the first line feed at or after `offset`, or -1. A negative offset and NaN
// are 0.
//
pub fn index_of_line(bytes: []const u8, offset: f64) f64 {
    var start: usize = 0;
    if (offset > 0) {
        if (offset >= @as(f64, @floatFromInt(bytes.len))) {
            return -1;
        }
        start = @intFromFloat(offset);
    }
    const found = std.mem.indexOfScalarPos(u8, bytes, start, '\n') orelse return -1;
    return @floatFromInt(found);
}

//
// Bun.indexOfLine(buffer, offset): the index of the next line feed in the bytes, or -1.
//
pub fn index_of_line_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const buffer = argument(call, 0);
    if (!has_bytes(buffer)) {
        return node_url.throw_coded(
            rt,
            "ERR_INVALID_ARG_TYPE",
            "buffer must be an ArrayBuffer or ArrayBufferView",
            null,
        );
    }
    var offset: f64 = 0;
    if (argument(call, 1) != value_module.undefined_value) {
        const number = try conversions.to_numeric(rt, argument(call, 1));
        if (value_module.is_bigint(number)) {
            offset = bigint.to_number(number);
        } else {
            offset = try conversions.to_number(rt, number);
        }
    }
    const bytes = try node_buffer.bytes_argument(rt, buffer);
    return value_module.from_number(index_of_line(bytes, offset));
}

//
// True for an ArrayBuffer, a SharedArrayBuffer or a view of one.
//
pub fn has_bytes(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    return switch (object_layout.class_of(value)) {
        .typed_array, .data_view, .array_buffer => true,
        else => false,
    };
}

test {
    _ = @import("bun-strings.test.zig");
}
