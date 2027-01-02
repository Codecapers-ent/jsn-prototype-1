//
// The text that Bun.YAML.stringify and Bun.JSON5.stringify build and the indentation of its lines,
// as the Space type and the StringBuilder calls of Bun 1.4.5's src/runtime/api/YAMLObject.rs and
// JSON5Object.rs have them.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const node_url = @import("node-url.zig");
const number_format = @import("../number-format.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const text_format = @import("bun-text-format.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// The text written so far and how its lines are indented.
//
pub const Writer = struct {
    rt: *Runtime,
    output: std.ArrayList(u16) = .empty,

    //
    // What each level of indentation adds. With none the text is on one line.
    //
    gap: [10]u16 = @splat(0),
    gap_length: usize = 0,
    indent: usize = 0,

    //
    // Spaces after the indentation: YAML counts the columns of the `- ` of the sequence items a
    // line is in.
    //
    item_offset: usize = 0,
};

//
// Frees the text.
//
pub fn free_writer(writer: *Writer) void {
    writer.output.deinit(node_url.allocator_of(writer.rt));
}

//
// Returns the text as a string value.
//
pub fn finish(writer: *const Writer) Value {
    return string.string_from_utf16(writer.rt, writer.output.items);
}

//
// Reads the space argument: a number of spaces or a text, each at most ten units long. Any other
// value, a number below one and an empty text leave everything on one line (Space::init).
//
pub fn read_space(writer: *Writer, argument: Value) Thrown!void {
    const rt = writer.rt;
    const space = try text_format.unwrap_boxed_primitive(rt, argument);
    if (value_module.is_number(space)) {
        const number = value_module.to_number_unchecked(space);
        if (number >= 1) {
            writer.gap_length = @intFromFloat(@min(number, 10));
            @memset(writer.gap[0..writer.gap_length], ' ');
        }
    } else if (value_module.is_string(space)) {
        const units = string.units_of(rt, space);
        writer.gap_length = @min(string.units_length(units), 10);
        for (writer.gap[0..writer.gap_length], 0..) |*unit, index| {
            unit.* = string.unit_at(units, index);
        }
    }
}

//
// Returns whether everything goes on one line.
//
pub fn is_minified(writer: *const Writer) bool {
    return writer.gap_length == 0;
}

//
// Adds one unit.
//
pub fn add_unit(writer: *Writer, unit: u16) void {
    writer.output.append(node_url.allocator_of(writer.rt), unit) catch {
        node_url.out_of_memory(writer.rt);
    };
}

//
// Adds ASCII text.
//
pub fn add_text(writer: *Writer, text: []const u8) void {
    for (text) |byte| {
        add_unit(writer, byte);
    }
}

//
// Adds a string value as it is.
//
pub fn add_string(writer: *Writer, text: Value) void {
    const units = string.units_of(writer.rt, text);
    for (0..string.units_length(units)) |index| {
        add_unit(writer, string.unit_at(units, index));
    }
}

//
// Adds a number as JavaScript converts it to a string.
//
pub fn add_number(writer: *Writer, number: f64) void {
    var buffer: [number_format.decimal_buffer_length]u8 = undefined;
    add_text(writer, number_format.format_number(&buffer, number));
}

//
// Starts a line at the current indentation, unless everything goes on one line.
//
pub fn add_line(writer: *Writer) void {
    if (is_minified(writer)) {
        return;
    }
    add_unit(writer, '\n');
    for (0..writer.indent) |_| {
        for (writer.gap[0..writer.gap_length]) |unit| {
            add_unit(writer, unit);
        }
    }
    for (0..writer.item_offset) |_| {
        add_unit(writer, ' ');
    }
}

//
// Returns the next property of `target` that a stringify function writes, with its name as a
// string, moving `position` past it, or null after the last one.
//
pub fn next_property(
    rt: *Runtime,
    target: Value,
    keys: object.KeyList,
    position: *u64,
) Thrown!?Property {
    while (try text_format.next_key(rt, target, keys, position)) |key| {
        const value = try object.get_property(rt, target, key);
        if (!text_format.is_skipped(value)) {
            const name = try conversions.to_string(rt, object.key_to_value(rt, key));
            return .{ .name = name, .value = value };
        }
    }
    return null;
}

//
// A property's name, as a string, and its value.
//
pub const Property = struct {
    name: Value,
    value: Value,
};
