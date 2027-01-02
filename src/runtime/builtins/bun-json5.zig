//
// Implements Bun.JSON5: parse, which reads the text with bun-json5-core.zig and makes JavaScript
// values of it, and stringify, a port of src/runtime/api/JSON5Object.rs of Bun 1.4.5.
//

const std = @import("std");
const core = @import("bun-json5-core.zig");
const conversions = @import("../conversions.zig");
const data_tree = @import("bun-data-tree.zig");
const data_values = @import("bun-data-values.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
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
const Value = value_module.Value;
const Writer = text_writer.Writer;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// What the message of a syntax error starts with.
//
pub const parse_prefix = "JSON5 Parse error: ";

//
// Defines Bun.JSON5, an object with parse and stringify, on `bun`.
//
pub fn define_json5(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const json5 = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, json5, "parse", parse, 1, state, true);
    _ = node_shared.define_method_on(rt, json5, "stringify", stringify, 3, state, true);
    node_modules.define_enumerable(rt, bun, "JSON5", json5);
}

//
// Bun.JSON5.parse(input): the value of a JSON5 document.
//
pub fn parse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = node_url.allocator_of(rt);
    const input = try text_format.read_input(rt, argument(call, 0));
    defer gpa.free(input.bytes);
    if (input.bytes.len > std.math.maxInt(i32)) {
        return errors.throw_range_error(rt, "input.byteLength is too large");
    }
    var tree: data_tree.Tree = .{};
    defer data_tree.free_tree(gpa, &tree);
    var message: []const u8 = "";
    const floor = stack_limit.stack_limit_of(rt);
    const root = core.parse(gpa, &tree, input.bytes, floor, &message) catch |err| switch (err) {
        error.OutOfMemory => node_url.out_of_memory(rt),
        error.StackOverflow => return stack_limit.throw_stack_overflow(rt),
        error.SyntaxError => {
            return text_format.throw_parse_error(rt, parse_prefix, message);
        },
    };
    return data_values.value_of_tree(rt, &tree, root);
}

//
// Bun.JSON5.stringify(value, replacer, space): the JSON5 text of a value, or undefined for one that
// has none. A replacer is refused.
//
pub fn stringify(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    if (text_format.is_skipped(value)) {
        return undefined_value;
    }
    if (!value_module.is_nullish(argument(call, 1))) {
        const message = "JSON5.stringify does not support the replacer argument";
        return text_format.throw_plain(rt, message);
    }
    var writer: Writer = .{ .rt = rt };
    defer text_writer.free_writer(&writer);
    try text_writer.read_space(&writer, argument(call, 2));
    var visiting: text_format.Visiting = .empty;
    defer visiting.deinit(node_url.allocator_of(rt));
    try write_value(&writer, &visiting, value);
    return text_writer.finish(&writer);
}

//
// Writes a value (Stringifier::stringify_value).
//
pub fn write_value(
    writer: *Writer,
    visiting: *text_format.Visiting,
    given: Value,
) Thrown!void {
    const rt = writer.rt;
    try object.enter_native(rt);
    defer object.leave_native(rt);
    const value = try text_format.unwrap_boxed_primitive(rt, given);
    if (value == value_module.null_value) {
        text_writer.add_text(writer, "null");
    } else if (value_module.is_number(value)) {
        text_writer.add_number(writer, value_module.to_number_unchecked(value));
    } else if (value_module.is_bigint(value)) {
        return text_format.throw_plain(rt, "JSON5.stringify cannot serialize BigInt");
    } else if (value == value_module.true_value) {
        text_writer.add_text(writer, "true");
    } else if (value == value_module.false_value) {
        text_writer.add_text(writer, "false");
    } else if (value_module.is_string(value)) {
        write_quoted(writer, value);
    } else {
        const message = "Converting circular structure to JSON5";
        try text_format.mark_visiting(rt, visiting, value, message);
        if (try object.is_array_or_throw(rt, value)) {
            try write_array(writer, visiting, value);
        } else {
            try write_object(writer, visiting, value);
        }
        _ = visiting.pop();
    }
}

//
// Writes an array, where a value without a text is null (Stringifier::stringify_array).
//
pub fn write_array(
    writer: *Writer,
    visiting: *text_format.Visiting,
    value: Value,
) Thrown!void {
    const rt = writer.rt;
    const length = try conversions.length_of_array_like(rt, value);
    if (length == 0) {
        text_writer.add_text(writer, "[]");
        return;
    }
    text_writer.add_unit(writer, '[');
    writer.indent += 1;
    var index: f64 = 0;
    while (index < length) {
        if (index > 0) {
            text_writer.add_unit(writer, ',');
        }
        text_writer.add_line(writer);
        const item = try object.get_property(rt, value, object.key_from_number(rt, index));
        if (text_format.is_skipped(item)) {
            text_writer.add_text(writer, "null");
        } else {
            try write_value(writer, visiting, item);
        }
        index += 1;
    }
    writer.indent -= 1;
    finish_lines(writer);
    text_writer.add_unit(writer, ']');
}

//
// Ends the lines of a collection with the trailing comma Bun gives an indented one.
//
pub fn finish_lines(writer: *Writer) void {
    if (!text_writer.is_minified(writer)) {
        text_writer.add_unit(writer, ',');
        text_writer.add_line(writer);
    }
}

//
// Writes an object's own enumerable properties (Stringifier::stringify_object).
//
pub fn write_object(
    writer: *Writer,
    visiting: *text_format.Visiting,
    value: Value,
) Thrown!void {
    const rt = writer.rt;
    const keys = try object.own_property_keys(rt, value);
    var position: u64 = 0;
    var is_first = true;
    text_writer.add_unit(writer, '{');
    writer.indent += 1;
    while (try text_writer.next_property(rt, value, keys, &position)) |property| {
        if (!is_first) {
            text_writer.add_unit(writer, ',');
        }
        is_first = false;
        text_writer.add_line(writer);
        write_key(writer, property.name);
        text_writer.add_unit(writer, ':');
        if (!text_writer.is_minified(writer)) {
            text_writer.add_unit(writer, ' ');
        }
        try write_value(writer, visiting, property.value);
    }
    writer.indent -= 1;
    if (!is_first) {
        finish_lines(writer);
    }
    text_writer.add_unit(writer, '}');
}

//
// Writes a property's name, without quotes when it is an identifier (Stringifier::append_key).
//
pub fn write_key(writer: *Writer, name: Value) void {
    const units = string.units_of(writer.rt, name);
    const length = string.units_length(units);
    var is_identifier = length > 0 and core.is_identifier_start(string.unit_at(units, 0));
    for (1..@max(length, 1)) |index| {
        is_identifier = is_identifier and core.is_identifier_part(string.unit_at(units, index));
    }
    if (is_identifier) {
        text_writer.add_string(writer, name);
    } else {
        write_quoted(writer, name);
    }
}

//
// Writes a string in single quotes (Stringifier::append_quoted_string).
//
pub fn write_quoted(writer: *Writer, text: Value) void {
    const units = string.units_of(writer.rt, text);
    text_writer.add_unit(writer, '\'');
    for (0..string.units_length(units)) |index| {
        const unit = string.unit_at(units, index);
        switch (unit) {
            0x00 => text_writer.add_text(writer, "\\0"),
            0x08 => text_writer.add_text(writer, "\\b"),
            0x09 => text_writer.add_text(writer, "\\t"),
            0x0a => text_writer.add_text(writer, "\\n"),
            0x0b => text_writer.add_text(writer, "\\v"),
            0x0c => text_writer.add_text(writer, "\\f"),
            0x0d => text_writer.add_text(writer, "\\r"),
            '\'' => text_writer.add_text(writer, "\\'"),
            '\\' => text_writer.add_text(writer, "\\\\"),
            0x2028 => text_writer.add_text(writer, "\\u2028"),
            0x2029 => text_writer.add_text(writer, "\\u2029"),
            0x01...0x07, 0x0e...0x1f, 0x7f => {
                text_writer.add_text(writer, "\\x");
                text_writer.add_unit(writer, std.fmt.digitToChar(@intCast(unit >> 4), .lower));
                text_writer.add_unit(writer, std.fmt.digitToChar(@intCast(unit & 15), .lower));
            },
            else => text_writer.add_unit(writer, unit),
        }
    }
    text_writer.add_unit(writer, '\'');
}

test {
    _ = @import("bun-json5.test.zig");
}
