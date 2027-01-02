//
// Implements Bun.YAML: parse, which composes libyaml's events with bun-yaml-core.zig and makes
// JavaScript values of them, and stringify, a port of src/runtime/api/YAMLObject.rs of Bun 1.4.5.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const core = @import("bun-yaml-core.zig");
const data_tree = @import("bun-data-tree.zig");
const data_values = @import("bun-data-values.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const stack_limit = @import("../stack-limit.zig");
const string = @import("../string.zig");
const text_format = @import("bun-text-format.zig");
const text_writer = @import("bun-text-writer.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Units = string.Units;
const Value = value_module.Value;
const Writer = text_writer.Writer;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// What the message of a syntax error starts with.
//
pub const parse_prefix = "YAML Parse error: ";

//
// Defines Bun.YAML, an object with parse and stringify, on `bun`.
//
pub fn define_yaml(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const yaml = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, yaml, "parse", parse, 1, state, true);
    _ = node_shared.define_method_on(rt, yaml, "stringify", stringify, 3, state, true);
    node_modules.define_enumerable(rt, bun, "YAML", yaml);
}

//
// Bun.YAML.parse(input): the value of a YAML document, or an array of them for a stream of more
// than one. The input is the bytes of an ArrayBuffer or a view, or the text anything else converts
// to, undefined and null included.
//
pub fn parse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = node_url.allocator_of(rt);
    const input = try read_bytes(rt, argument(call, 0));
    defer gpa.free(input);
    if (input.len > std.math.maxInt(i32)) {
        return errors.throw_range_error(rt, "input.byteLength is too large");
    }
    var tree: data_tree.Tree = .{};
    defer data_tree.free_tree(gpa, &tree);
    const floor = stack_limit.stack_limit_of(rt);
    var message: []const u8 = "";
    const root = core.parse(gpa, &tree, input, floor, &message) catch |err| switch (err) {
        error.OutOfMemory => node_url.out_of_memory(rt),
        error.StackOverflow => return stack_limit.throw_stack_overflow(rt),
        error.SyntaxError => {
            return text_format.throw_parse_error(rt, parse_prefix, message);
        },
    };
    return data_values.value_of_tree(rt, &tree, root);
}

//
// Returns the document's bytes, which the caller frees.
//
pub fn read_bytes(rt: *Runtime, input: Value) Thrown![]u8 {
    if (node_encoding_util.buffer_bytes(input)) |bytes| {
        return node_url.allocator_of(rt).dupe(u8, bytes) catch node_url.out_of_memory(rt);
    }
    return node_url.text_argument(rt, input);
}

//
// Where an object was met first, which its anchor is named after (AnchorAliasName).
//
pub const Origin = enum { root, item, property };

//
// What is known of an object that is written: whether it is met again, and so has an anchor,
// whether its anchor is written already, and what the anchor is named after (AnchorAlias).
//
pub const Anchor = struct {
    is_anchored: bool = false,
    is_used: bool = false,
    origin: Origin,
    counter: u32 = 0,
};

//
// The state of one stringify call. `objects` has the objects met and `names` the property each was
// met at, or undefined, and both are roots of the collector; `anchors` says what is known of each.
//
pub const Stringifier = struct {
    writer: Writer,
    objects: std.ArrayList(Value) = .empty,
    names: std.ArrayList(Value) = .empty,
    anchors: std.ArrayList(Anchor) = .empty,
    positions: std.AutoHashMapUnmanaged(Value, u32) = .empty,
    item_counter: u32 = 0,

    //
    // The number given last to an anchor of each name. The names are owned by the map.
    //
    name_counters: std.StringHashMapUnmanaged(u32) = .empty,
};

//
// Bun.YAML.stringify(value, replacer, space): the YAML text of a value, or undefined for one that
// has none. A replacer is refused.
//
pub fn stringify(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    if (text_format.is_skipped(value)) {
        return undefined_value;
    }
    if (!value_module.is_nullish(argument(call, 1))) {
        const message = "YAML.stringify does not support the replacer argument";
        return text_format.throw_plain(rt, message);
    }
    var stringifier: Stringifier = .{ .writer = .{ .rt = rt } };
    defer free_stringifier(&stringifier);
    try text_writer.read_space(&stringifier.writer, argument(call, 2));
    runtime_state.root_values(rt, &stringifier.objects.items);
    defer runtime_state.unroot_values(rt, &stringifier.objects.items);
    runtime_state.root_values(rt, &stringifier.names.items);
    defer runtime_state.unroot_values(rt, &stringifier.names.items);

    // An anchor of a property named root is numbered, as the root's own anchor has that name.
    _ = count_name(&stringifier, "root");
    try find_anchors(&stringifier, value, .root, undefined_value);
    try write_value(&stringifier, try text_format.unwrap_boxed_primitive(rt, value), false);
    return text_writer.finish(&stringifier.writer);
}

//
// Frees what a stringify call holds.
//
pub fn free_stringifier(stringifier: *Stringifier) void {
    const gpa = node_url.allocator_of(stringifier.writer.rt);
    stringifier.objects.deinit(gpa);
    stringifier.names.deinit(gpa);
    stringifier.anchors.deinit(gpa);
    stringifier.positions.deinit(gpa);
    var names = stringifier.name_counters.keyIterator();
    while (names.next()) |name| {
        gpa.free(name.*);
    }
    stringifier.name_counters.deinit(gpa);
    text_writer.free_writer(&stringifier.writer);
}

//
// Returns the number of the next anchor named `name`, from 0.
//
pub fn count_name(stringifier: *Stringifier, name: []const u8) u32 {
    const rt = stringifier.writer.rt;
    const gpa = node_url.allocator_of(rt);
    if (stringifier.name_counters.getPtr(name)) |counter| {
        counter.* += 1;
        return counter.*;
    }
    const copy = gpa.dupe(u8, name) catch node_url.out_of_memory(rt);
    stringifier.name_counters.put(gpa, copy, 0) catch node_url.out_of_memory(rt);
    return 0;
}

//
// Gives an object that is met again its anchor's number, which is counted only now that the anchor
// is known to be used.
//
pub fn use_anchor(stringifier: *Stringifier, position: u32) void {
    const anchor = &stringifier.anchors.items[position];
    if (anchor.is_used) {
        return;
    }
    anchor.is_used = true;
    switch (anchor.origin) {
        .root => {},
        .item => {
            anchor.counter = stringifier.item_counter;
            stringifier.item_counter += 1;
        },
        .property => {
            const rt = stringifier.writer.rt;
            const name = stringifier.names.items[position];
            if (can_name_anchor(string.units_of(rt, name))) {
                const text = node_url.utf8_of_string(rt, name);
                defer node_url.allocator_of(rt).free(text);
                anchor.counter = count_name(stringifier, text);
            } else {
                anchor.counter = count_name(stringifier, "value");
            }
        },
    }
}

//
// Visits every object under a value, to know which are met more than once
// (Stringifier::find_anchors_and_aliases). `name` is the property a value of origin `.property`
// has.
//
pub fn find_anchors(
    stringifier: *Stringifier,
    given: Value,
    origin: Origin,
    name: Value,
) Thrown!void {
    const rt = stringifier.writer.rt;
    const gpa = node_url.allocator_of(rt);
    try object.enter_native(rt);
    defer object.leave_native(rt);
    const value = try text_format.unwrap_boxed_primitive(rt, given);
    if (value_module.is_bigint(value)) {
        return text_format.throw_plain(rt, "YAML.stringify cannot serialize BigInt");
    }
    if (!value_module.is_object(value)) {
        return;
    }
    if (stringifier.positions.get(value)) |position| {
        use_anchor(stringifier, position);
        return;
    }
    const position: u32 = @intCast(stringifier.objects.items.len);
    stringifier.positions.put(gpa, value, position) catch node_url.out_of_memory(rt);
    stringifier.objects.append(gpa, value) catch node_url.out_of_memory(rt);
    stringifier.names.append(gpa, name) catch node_url.out_of_memory(rt);
    stringifier.anchors.append(gpa, .{ .origin = origin }) catch node_url.out_of_memory(rt);
    if (try object.is_array_or_throw(rt, value)) {
        const length = try conversions.length_of_array_like(rt, value);
        var index: f64 = 0;
        while (index < length) {
            const item = try object.get_property(rt, value, object.key_from_number(rt, index));
            if (!text_format.is_skipped(item)) {
                try find_anchors(stringifier, item, .item, undefined_value);
            }
            index += 1;
        }
        return;
    }
    const keys = try object.own_property_keys(rt, value);
    var key_position: u64 = 0;
    while (try text_writer.next_property(rt, value, keys, &key_position)) |property| {
        try find_anchors(stringifier, property.value, .property, property.name);
    }
}

//
// Writes a value that is out of its wrapper object. With `after_key` it follows a key of a block
// mapping and writes what separates it from the colon (Stringifier::stringify_unwrapped).
//
pub fn write_value(stringifier: *Stringifier, value: Value, after_key: bool) Thrown!void {
    const writer = &stringifier.writer;
    const rt = writer.rt;
    try object.enter_native(rt);
    defer object.leave_native(rt);
    if (after_key and !value_module.is_object(value)) {
        text_writer.add_unit(writer, ' ');
    }
    if (value == value_module.null_value) {
        text_writer.add_text(writer, "null");
    } else if (value_module.is_number(value)) {
        write_number(writer, value_module.to_number_unchecked(value));
    } else if (value_module.is_bigint(value)) {
        return text_format.throw_plain(rt, "YAML.stringify cannot serialize BigInt");
    } else if (value == value_module.true_value) {
        text_writer.add_text(writer, "true");
    } else if (value == value_module.false_value) {
        text_writer.add_text(writer, "false");
    } else if (value_module.is_string(value)) {
        write_string(writer, value);
    } else {
        var is_after_key = after_key;
        if (!write_anchor(stringifier, value, &is_after_key)) {
            return;
        }
        if (try object.is_array_or_throw(rt, value)) {
            try write_array(stringifier, value, is_after_key);
        } else {
            try write_object(stringifier, value, is_after_key);
        }
    }
}

//
// Writes a number as YAML has it.
//
pub fn write_number(writer: *Writer, number: f64) void {
    if (std.math.isNan(number)) {
        text_writer.add_text(writer, ".nan");
    } else if (std.math.isPositiveInf(number)) {
        text_writer.add_text(writer, ".inf");
    } else if (std.math.isNegativeInf(number)) {
        text_writer.add_text(writer, "-.inf");
    } else if (std.math.isNegativeZero(number)) {
        text_writer.add_text(writer, "-0");
    } else {
        text_writer.add_number(writer, number);
    }
}

//
// Writes the anchor or the alias of an object that is met more than once, on the line after its
// key. Returns whether the object itself is to be written, which an alias stands for.
//
pub fn write_anchor(stringifier: *Stringifier, value: Value, after_key: *bool) bool {
    const writer = &stringifier.writer;
    const position = stringifier.positions.get(value) orelse return true;
    const anchor = &stringifier.anchors.items[position];
    if (!anchor.is_used) {
        return true;
    }
    if (after_key.*) {
        after_key.* = false;
        text_writer.add_line(writer);
    }
    if (anchor.is_anchored) {
        text_writer.add_unit(writer, '*');
    } else {
        text_writer.add_unit(writer, '&');
    }
    write_anchor_name(writer, anchor.*, stringifier.names.items[position]);
    if (anchor.is_anchored) {
        return false;
    }
    anchor.is_anchored = true;
    if (text_writer.is_minified(writer)) {
        text_writer.add_unit(writer, ' ');
    } else {
        text_writer.add_line(writer);
    }
    return true;
}

//
// Writes the name of an anchor.
//
pub fn write_anchor_name(writer: *Writer, anchor: Anchor, name: Value) void {
    switch (anchor.origin) {
        .root => text_writer.add_text(writer, "root"),
        .item => {
            text_writer.add_text(writer, "item");
            text_writer.add_number(writer, @floatFromInt(anchor.counter));
        },
        .property => {
            const is_named = can_name_anchor(string.units_of(writer.rt, name));
            if (is_named) {
                text_writer.add_string(writer, name);
            } else {
                text_writer.add_text(writer, "value");
            }
            if (!is_named or anchor.counter != 0) {
                text_writer.add_number(writer, @floatFromInt(anchor.counter));
            }
        },
    }
}

//
// Writes an array: on one line in brackets, or an item on each line. Values without a text are left
// out.
//
pub fn write_array(stringifier: *Stringifier, value: Value, after_key: bool) Thrown!void {
    const writer = &stringifier.writer;
    const rt = writer.rt;
    const is_minified = text_writer.is_minified(writer);
    if (is_minified) {
        text_writer.add_unit(writer, '[');
    }
    const length = try conversions.length_of_array_like(rt, value);
    var is_first = true;
    var index: f64 = 0;
    while (index < length) {
        const item = try object.get_property(rt, value, object.key_from_number(rt, index));
        index += 1;
        if (text_format.is_skipped(item)) {
            continue;
        }
        write_separator(writer, is_first, after_key);
        is_first = false;
        if (!is_minified) {
            text_writer.add_text(writer, "- ");
            writer.item_offset += 2;
        }
        try write_value(stringifier, try text_format.unwrap_boxed_primitive(rt, item), false);
        if (!is_minified) {
            writer.item_offset -= 2;
        }
    }
    if (is_minified) {
        text_writer.add_unit(writer, ']');
    } else if (is_first) {
        write_empty(writer, "[]", after_key);
    }
}

//
// Writes what comes before an entry of a collection: a comma on one line, or a new line.
//
pub fn write_separator(writer: *Writer, is_first: bool, after_key: bool) void {
    if (text_writer.is_minified(writer)) {
        if (!is_first) {
            text_writer.add_unit(writer, ',');
        }
    } else if (!is_first or after_key) {
        text_writer.add_line(writer);
    }
}

//
// Writes a collection without entries.
//
pub fn write_empty(writer: *Writer, brackets: []const u8, after_key: bool) void {
    if (after_key) {
        text_writer.add_unit(writer, ' ');
    }
    text_writer.add_text(writer, brackets);
}

//
// Writes an object: on one line in braces, or a property on each line.
//
pub fn write_object(stringifier: *Stringifier, value: Value, after_key: bool) Thrown!void {
    const writer = &stringifier.writer;
    const rt = writer.rt;
    const is_minified = text_writer.is_minified(writer);
    if (is_minified) {
        text_writer.add_unit(writer, '{');
    }
    const keys = try object.own_property_keys(rt, value);
    var position: u64 = 0;
    var is_first = true;
    while (try text_writer.next_property(rt, value, keys, &position)) |property| {
        write_separator(writer, is_first, after_key);
        is_first = false;
        write_string(writer, property.name);
        text_writer.add_unit(writer, ':');
        const held = try text_format.unwrap_boxed_primitive(rt, property.value);
        if (is_minified) {
            text_writer.add_unit(writer, ' ');
            try write_value(stringifier, held, false);
        } else {
            writer.indent += 1;
            try write_value(stringifier, held, true);
            writer.indent -= 1;
        }
    }
    if (is_minified) {
        text_writer.add_unit(writer, '}');
    } else if (is_first) {
        write_empty(writer, "{}", after_key);
    }
}

//
// Writes a string, in double quotes when it would not be read back as itself
// (Stringifier::append_string).
//
pub fn write_string(writer: *Writer, text: Value) void {
    if (needs_quotes(string.units_of(writer.rt, text))) {
        write_quoted(writer, text);
    } else {
        text_writer.add_string(writer, text);
    }
}

//
// Writes a string in double quotes (Stringifier::append_double_quoted_string).
//
pub fn write_quoted(writer: *Writer, text: Value) void {
    const units = string.units_of(writer.rt, text);
    text_writer.add_unit(writer, '"');
    for (0..string.units_length(units)) |index| {
        const unit = string.unit_at(units, index);
        switch (unit) {
            0x00 => text_writer.add_text(writer, "\\0"),
            0x07 => text_writer.add_text(writer, "\\a"),
            0x08 => text_writer.add_text(writer, "\\b"),
            0x09 => text_writer.add_text(writer, "\\t"),
            0x0a => text_writer.add_text(writer, "\\n"),
            0x0b => text_writer.add_text(writer, "\\v"),
            0x0c => text_writer.add_text(writer, "\\f"),
            0x0d => text_writer.add_text(writer, "\\r"),
            0x1b => text_writer.add_text(writer, "\\e"),
            '"' => text_writer.add_text(writer, "\\\""),
            '\\' => text_writer.add_text(writer, "\\\\"),
            0x85 => text_writer.add_text(writer, "\\N"),
            0xa0 => text_writer.add_text(writer, "\\_"),
            0x2028 => text_writer.add_text(writer, "\\L"),
            0x2029 => text_writer.add_text(writer, "\\P"),
            0x01...0x06, 0x0e...0x1a, 0x1c...0x1f, 0x7f => {
                text_writer.add_text(writer, "\\x");
                text_writer.add_unit(writer, std.fmt.digitToChar(@intCast(unit >> 4), .lower));
                text_writer.add_unit(writer, std.fmt.digitToChar(@intCast(unit & 15), .lower));
            },
            else => text_writer.add_unit(writer, unit),
        }
    }
    text_writer.add_unit(writer, '"');
}

//
// Returns whether the unit is an ASCII digit.
//
pub fn is_digit(unit: u16) bool {
    return unit >= '0' and unit <= '9';
}

//
// Returns whether a property's name can be an anchor's: it has only letters, digits, `-`, `.` and
// `_`, and is not a name that is generated (can_use_prop_name_as_anchor).
//
pub fn can_name_anchor(units: Units) bool {
    const length = string.units_length(units);
    if (length == 0) {
        return false;
    }
    for (0..length) |index| {
        switch (string.unit_at(units, index)) {
            '0'...'9', 'A'...'Z', 'a'...'z', '-', '.', '_' => {},
            else => return false,
        }
    }
    const prefixes = [_][]const u8{ "value", "item", "root" };
    for (prefixes) |prefix| {
        if (is_numbered(units, prefix)) {
            return false;
        }
    }
    return true;
}

//
// Returns whether the text at `start` is `expected`.
//
pub fn has_text(units: Units, start: usize, expected: []const u8) bool {
    if (string.units_length(units) < start + expected.len) {
        return false;
    }
    for (expected, start..) |byte, index| {
        if (string.unit_at(units, index) != byte) {
            return false;
        }
    }
    return true;
}

//
// Returns whether a name is `prefix` and then only digits (matches_generated_anchor_name).
//
pub fn is_numbered(units: Units, prefix: []const u8) bool {
    const length = string.units_length(units);
    if (length <= prefix.len or !has_text(units, 0, prefix)) {
        return false;
    }
    for (prefix.len..length) |index| {
        if (!is_digit(string.unit_at(units, index))) {
            return false;
        }
    }
    return true;
}

//
// The words that are quoted because a YAML reader gives them another meaning.
//
pub const keywords = [_][]const u8{
    "true", "True", "TRUE", "false", "False", "FALSE", "yes",  "Yes",  "YES",  "no",   "No",
    "NO",   "on",   "On",   "ON",    "off",   "Off",   "OFF",  "n",    "N",    "y",    "Y",
    "null", "Null", "NULL", "~",     ".inf",  ".Inf",  ".INF", ".nan", ".NaN", ".NAN",
};

//
// Returns whether the unit is a space, a tab or a line break.
//
pub fn is_blank(unit: u16) bool {
    return unit == ' ' or unit == '\t' or unit == '\n' or unit == '\r';
}

//
// Returns whether the unit is a bracket, a brace or a comma, which end a scalar in a flow
// collection.
//
pub fn is_flow_indicator(unit: u16) bool {
    return switch (unit) {
        '{', '}', '[', ']', ',' => true,
        else => false,
    };
}

//
// Returns whether a document marker, three of one character, is at `index`.
//
pub fn is_document_marker(units: Units, index: usize, marker: []const u8) bool {
    if (!has_text(units, index, marker)) {
        return false;
    }
    if (index + marker.len >= string.units_length(units)) {
        return true;
    }
    const next = string.unit_at(units, index + marker.len);
    return is_blank(next) or is_flow_indicator(next);
}

//
// Returns whether a string has to be quoted to be read back as itself (string_needs_quotes).
//
pub fn needs_quotes(units: Units) bool {
    const length = string.units_length(units);
    if (length == 0) {
        return true;
    }
    const last = string.unit_at(units, length - 1);
    if (is_blank(last) or last == ':') {
        return true;
    }
    switch (string.unit_at(units, 0)) {
        '&', '*', '?', '|', '-', '<', '>', '!', '%', '@', ':', '#', '\'', '"', '`', 0xfeff => {
            return true;
        },
        else => |first| {
            if (is_blank(first)) {
                return true;
            }
        },
    }
    for (keywords) |keyword| {
        if (length == keyword.len and has_text(units, 0, keyword)) {
            return true;
        }
    }
    if (is_number(units)) {
        return true;
    }
    for (0..length) |index| {
        const unit = string.unit_at(units, index);
        if (is_flow_indicator(unit)) {
            return true;
        }
        switch (unit) {
            ':' => {
                if (index + 1 < length and is_blank(string.unit_at(units, index + 1))) {
                    return true;
                }
            },
            '#', '`', '\'', '"', 0x00...0x1f, 0x7f, 0x85, 0xa0, 0x2028, 0x2029 => return true,
            '-' => {
                if (is_document_marker(units, index, "---")) {
                    return true;
                }
            },
            '.' => {
                if (is_document_marker(units, index, "...")) {
                    return true;
                }
            },
            else => {},
        }
    }
    return false;
}

//
// Returns whether a string looks enough like a number that it has to be quoted (string_is_number).
// It starts with a sign, a dot or a digit, which are the starts Bun tests.
//
pub fn is_number(units: Units) bool {
    const length = string.units_length(units);
    const first = string.unit_at(units, 0);
    const is_signed = first == '+' or first == '-';
    if (!is_signed and first != '.' and !is_digit(first)) {
        return false;
    }
    var index: usize = @intFromBool(is_signed);
    if (index >= length) {
        return false;
    }
    if (is_signed) {
        for ([_][]const u8{ ".inf", ".Inf", ".INF" }) |name| {
            if (has_text(units, index, name)) {
                return true;
            }
        }
    }
    const is_hex = has_text(units, index, "0x") or has_text(units, index, "0X");
    const is_octal = has_text(units, index, "0o") or has_text(units, index, "0O");
    if (is_hex or is_octal) {
        index += 2;
        if (index >= length) {
            return false;
        }
    }
    const is_decimal = !is_hex and !is_octal;
    var has_dot = false;
    var has_exponent = false;
    var has_minus = false;
    while (index < length) {
        switch (string.unit_at(units, index)) {
            '0'...'9' => {},
            'a'...'d', 'f', 'A'...'D', 'F' => {
                if (!is_hex) {
                    return false;
                }
            },
            'e', 'E' => {
                if (is_decimal and has_exponent) {
                    return false;
                }
                has_exponent = true;
            },
            '.' => {
                if (has_dot or !is_decimal) {
                    return false;
                }
                has_dot = true;
            },
            '+' => {
                if (is_hex) {
                    return false;
                }
            },
            '-' => {
                if (has_minus) {
                    return false;
                }
                has_minus = true;
            },
            else => return false,
        }
        index += 1;
    }
    return true;
}

test {
    _ = @import("bun-yaml.test.zig");
}
