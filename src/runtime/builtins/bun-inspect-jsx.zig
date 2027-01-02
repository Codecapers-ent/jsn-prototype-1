//
// Prints React elements for Bun.inspect as JSX: the type, key, props and children, ported from
// print_jsx in Bun 1.4.5's src/jsc/ConsoleObject.rs. bun-inspect.zig prints every other value.
//

const std = @import("std");
const bun_inspect = @import("bun-inspect.zig");
const conversions = @import("../conversions.zig");
const inspect_module = @import("../inspect.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const Formatter = bun_inspect.Formatter;
const Runtime = runtime_state.Runtime;
const Text = std.ArrayList(u8);
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const append_bytes = inspect_module.append_bytes;
const mark = bun_inspect.mark;
const undefined_value = value_module.undefined_value;

//
// The longest string child that prints on the line of its element.
//
pub const inline_child_max: u32 = 127;

//
// Appends an element as `<type key="k" prop=value>children</type>`.
//
pub fn print_jsx(rt: *Runtime, formatter: *Formatter, text: *Text, value: Value) Thrown!void {
    const kind = try node_shared.property(rt, value, "type");
    const is_text = value_module.is_string(kind);
    const name = try name_of_type(rt, kind);
    mark(rt, formatter, text, "<r>");
    append_bytes(rt, text, "<");
    print_name(rt, formatter, text, name, is_text);
    const quote_strings = formatter.quote_strings;
    defer formatter.quote_strings = quote_strings;
    formatter.quote_strings = true;
    const key = try node_shared.property(rt, value, "key");
    if (!value_module.is_nullish(key)) {
        append_bytes(rt, text, " key=");
        const result = try bun_inspect.nested_tag(rt, formatter, key);
        try bun_inspect.format(rt, formatter, text, result, key);
    }
    const props = try node_shared.property(rt, value, "props");
    if (!value_module.is_object(props)) {
        append_bytes(rt, text, " />");
        return;
    }
    const keys = try inspect_module.own_enumerable_keys(rt, props, .ordinary);
    if (keys.count == 0) {
        append_bytes(rt, text, " />");
        return;
    }
    const children = try node_shared.property(rt, props, "children");
    try print_props(rt, formatter, text, props, keys, children != undefined_value);
    if (children != undefined_value and !formatter.single_line) {
        const result = try bun_inspect.tag_of(rt, children, false, false);
        switch (result.tag) {
            .string, .jsx, .array => {
                if (!try print_children(rt, formatter, text, children, result)) {
                    return;
                }
                append_bytes(rt, text, "</");
                mark(rt, formatter, text, "<r>");
                print_name(rt, formatter, text, name, is_text);
                append_bytes(rt, text, ">");
                return;
            },
            else => {},
        }
    }
    append_bytes(rt, text, " />");
}

//
// Returns the name of an element's type: a string itself, a component's name or NoName, and
// nothing for a symbol, as a fragment's.
//
pub fn name_of_type(rt: *Runtime, kind: Value) Thrown!Value {
    if (value_module.is_symbol(kind)) {
        return string.string_from_latin1(rt, "");
    }
    if (kind == undefined_value) {
        return string.string_from_latin1(rt, "unknown");
    }
    if (!value_module.is_object(kind)) {
        return conversions.to_string(rt, kind);
    }
    const name = try bun_inspect.name_of(rt, kind);
    if (string.length_of(name) == 0) {
        return string.string_from_latin1(rt, "NoName");
    }
    return name;
}

//
// Appends an element's name, green for a string type and cyan for a component.
//
pub fn print_name(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    name: Value,
    is_text: bool,
) void {
    if (is_text) {
        mark(rt, formatter, text, "<green>");
    } else {
        mark(rt, formatter, text, "<cyan>");
    }
    bun_inspect.append_text(rt, text, name);
    mark(rt, formatter, text, "<r>");
}

//
// Appends an element's props but its children, each on a line of its own after the fifth.
//
pub fn print_props(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    props: Value,
    keys: object.KeyList,
    has_children: bool,
) Thrown!void {
    formatter.indent += 1;
    defer formatter.indent -= 1;
    const shown = keys.count - @intFromBool(has_children);
    var needs_space = true;
    for (0..keys.count) |position| {
        const key = object.keys_of(keys)[position];
        if (value_module.is_symbol(key)) {
            continue;
        }
        const name = object.key_to_value(rt, key);
        if (string.length_of(name) == 0 or string.equals_latin1(rt, name, "children")) {
            continue;
        }
        const property = try object.get_property(rt, props, key);
        const result = try bun_inspect.nested_tag(rt, formatter, property);
        if (needs_space) {
            bun_inspect.space(rt, formatter, text);
        }
        needs_space = false;
        mark(rt, formatter, text, "<r><blue>");
        const length = @min(string.length_of(name), 128);
        bun_inspect.append_text(rt, text, string.substring(rt, name, 0, length));
        mark(rt, formatter, text, "<d>=<r>");
        if (result.string_like) {
            mark(rt, formatter, text, "<r><green>");
        }
        try bun_inspect.print_element(rt, formatter, text, result, property);
        if (!formatter.single_line and position + 1 < shown and position > 3) {
            append_bytes(rt, text, "\n");
            bun_inspect.write_indent(rt, formatter, text);
        } else if (position + 1 < shown) {
            bun_inspect.space(rt, formatter, text);
        }
    }
}

//
// Appends an element's children after its opening tag. Returns false, with nothing written, for
// an empty string or array, which ends the element there, as in Bun.
//
pub fn print_children(
    rt: *Runtime,
    formatter: *Formatter,
    text: *Text,
    children: Value,
    result: bun_inspect.TagResult,
) Thrown!bool {
    if (result.tag == .string) {
        const shown = try conversions.to_string(rt, children);
        const length = string.length_of(shown);
        if (length == 0) {
            return false;
        }
        mark(rt, formatter, text, "<r>");
        append_bytes(rt, text, ">");
        if (length <= inline_child_max) {
            bun_inspect.append_text(rt, text, shown);
            return true;
        }
        formatter.indent += 1;
        append_bytes(rt, text, "\n");
        bun_inspect.write_indent(rt, formatter, text);
        formatter.indent -= 1;
        bun_inspect.append_text(rt, text, shown);
        append_bytes(rt, text, "\n");
        bun_inspect.write_indent(rt, formatter, text);
        return true;
    }
    var length: u64 = 1;
    if (result.tag == .array) {
        length = @intFromFloat(try conversions.length_of_array_like(rt, children));
        if (length == 0) {
            return false;
        }
    }
    append_bytes(rt, text, ">\n");
    formatter.indent += 1;
    bun_inspect.write_indent(rt, formatter, text);
    if (result.tag == .jsx) {
        try bun_inspect.format(rt, formatter, text, result, children);
    } else {
        const quote_strings = formatter.quote_strings;
        formatter.quote_strings = false;
        for (0..length) |index| {
            const child_key = object.key_from_number(rt, @floatFromInt(index));
            const child = try object.get_property(rt, children, child_key);
            const child_result = try bun_inspect.nested_tag(rt, formatter, child);
            try bun_inspect.format(rt, formatter, text, child_result, child);
            if (index + 1 < length) {
                append_bytes(rt, text, "\n");
                bun_inspect.write_indent(rt, formatter, text);
            }
        }
        formatter.quote_strings = quote_strings;
    }
    formatter.indent -= 1;
    append_bytes(rt, text, "\n");
    bun_inspect.write_indent(rt, formatter, text);
    return true;
}
