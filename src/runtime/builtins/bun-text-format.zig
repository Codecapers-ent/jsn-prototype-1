//
// What Bun.TOML (bun-toml.zig) and Bun.XML (bun-xml.zig) share: reading the input text or bytes,
// the errors both throw, taking a primitive out of its wrapper object, listing the properties to
// write and finding cycles, following src/runtime/api.rs and src/jsc of Bun 1.4.5.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const errors = @import("../errors.zig");
const json = @import("json.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const ArrayList = std.ArrayList;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// The document a parse function was given.
//
pub const Input = struct {
    //
    // The document's bytes, UTF-8 for a string, owned by the caller.
    //
    bytes: []u8,

    //
    // Whether the argument was a string, whose text is decoded already.
    //
    is_text: bool,
};

//
// Reads a parse function's input: the bytes of an ArrayBuffer or a view of one, or the text any
// other value converts to. No value or null is a TypeError.
//
pub fn read_input(rt: *Runtime, value: Value) Thrown!Input {
    if (value_module.is_nullish(value)) {
        return node_url.throw_coded(
            rt,
            "ERR_INVALID_ARG_TYPE",
            "input must be a string, ArrayBuffer, ArrayBufferView or Blob",
            null,
        );
    }
    if (node_encoding_util.buffer_bytes(value)) |bytes| {
        const copy = node_url.allocator_of(rt).dupe(u8, bytes) catch node_url.out_of_memory(rt);
        return .{
            .bytes = copy,
            .is_text = false,
        };
    }
    return .{
        .bytes = try node_url.text_argument(rt, value),
        .is_text = true,
    };
}

//
// Throws the SyntaxError a parse function gives: the format's prefix, then the library's message.
//
pub fn throw_parse_error(rt: *Runtime, prefix: []const u8, message: []const u8) Thrown {
    var text: errors.MessageText = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &text, prefix);
    errors.append_text(rt, &text, std.mem.trim(u8, message, " \r\n"));
    return errors.throw_built(rt, .syntax_error, &text);
}

//
// Throws an Error with `message`, as Bun's global.throw does.
//
pub fn throw_plain(rt: *Runtime, message: []const u8) Thrown {
    return errors.throw_error(rt, .@"error", message);
}

//
// Throws an Error whose message holds the text of `name`, a string value, between two parts.
//
pub fn throw_named(rt: *Runtime, before: []const u8, name: Value, after: []const u8) Thrown {
    var text: errors.MessageText = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &text, before);
    errors.append_string(rt, &text, name);
    errors.append_text(rt, &text, after);
    return errors.throw_built(rt, .@"error", &text);
}

//
// JSC__JSValue__unwrapBoxedPrimitive: the primitive of a Number, String, Boolean or BigInt
// object, converted as JavaScript converts the first two, and any other value as it is.
//
pub fn unwrap_boxed_primitive(rt: *Runtime, value: Value) Thrown!Value {
    if (!value_module.is_object(value)) {
        return value;
    }
    return switch (object_layout.class_of(value)) {
        .number_wrapper => value_module.from_number(try conversions.to_number(rt, value)),
        .string_wrapper => try conversions.to_string(rt, value),
        .boolean_wrapper, .bigint_wrapper => object_layout.layout_of(
            object_layout.WrapperObject,
            value,
        ).primitive,
        else => value,
    };
}

//
// Returns whether a stringify function leaves a value out, as JSON.stringify does.
//
pub fn is_skipped(value: Value) bool {
    return value == value_module.undefined_value or
        value_module.is_symbol(value) or
        object.is_callable(value);
}

//
// Returns the next own enumerable property of `target` with a string key at or after `position`
// in `keys`, as a string, and moves `position` past it, or null after the last one.
//
pub fn next_key(
    rt: *Runtime,
    target: Value,
    keys: object.KeyList,
    position: *u64,
) Thrown!?Value {
    while (position.* < keys.count) {
        const key = object.keys_of(keys)[position.*];
        position.* += 1;
        if (value_module.is_symbol(key)) {
            continue;
        }
        if (try json.is_enumerable_own(rt, target, key)) {
            return key;
        }
    }
    return null;
}

//
// The objects being written, innermost last. Every one is held by a frame of the recursion that
// writes it too, where the collector finds it.
//
pub const Visiting = ArrayList(Value);

//
// Adds an object to those being written, or throws an Error with `message` when it is there
// already.
//
pub fn mark_visiting(
    rt: *Runtime,
    visiting: *Visiting,
    value: Value,
    message: []const u8,
) Thrown!void {
    if (std.mem.findScalar(Value, visiting.items, value) != null) {
        return throw_plain(rt, message);
    }
    visiting.append(node_url.allocator_of(rt), value) catch node_url.out_of_memory(rt);
}

//
// A code point of a string and how many units it takes.
//
pub const CodePoint = struct {
    //
    // The code point, or the lone surrogate.
    //
    value: u21,

    //
    // One unit, or two for a surrogate pair.
    //
    width: usize,
};

//
// code_point_at: the code point at `index`, a lone surrogate as it is.
//
pub fn code_point_at(units: string.Units, index: usize) CodePoint {
    const lead = string.unit_at(units, index);
    if (lead >= 0xd800 and lead <= 0xdbff and index + 1 < string.units_length(units)) {
        const trail = string.unit_at(units, index + 1);
        if (trail >= 0xdc00 and trail <= 0xdfff) {
            return .{
                .value = 0x10000 + ((@as(u21, lead) - 0xd800) << 10) + (trail - 0xdc00),
                .width = 2,
            };
        }
    }
    return .{
        .value = lead,
        .width = 1,
    };
}
