//
// Implements node:internal/encoding/util in Zig, a translation of node's
// lib/internal/encoding/util.js, which node took from the npm package @exodus/bytes:
// unfinishedBytesUtf8 and mergePrefixUtf8, which TextDecoder's UTF-8 path uses to carry
// a character split between two streamed chunks. The module takes Uint8Array as
// util.js took it from primordials, captured when the module is evaluated.
// node-modules.zig evaluates the module by calling evaluate_encoding_util here.
// docs/node-modules.md explains how native modules work, and docs/encoding.md how
// TextEncoder and TextDecoder are built.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_v8_serdes = @import("node-v8-serdes.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;

//
// Fills the module's exports, unfinishedBytesUtf8 and mergePrefixUtf8, in the order
// util.js exported them, with the Uint8Array constructor captured in the shared state
// as util.js captured it from primordials. The module has no dependencies.
//
pub fn evaluate_encoding_util(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_util_state(rt);
    const unfinished = node_shared.make_plain_function(rt, unfinished_bytes_utf8_body, "unfinishedBytesUtf8", 2, state);
    const merge = node_shared.make_plain_function(rt, merge_prefix_utf8_body, "mergePrefixUtf8", 2, state);
    try node_modules.set_export(rt, index, "unfinishedBytesUtf8", unfinished);
    try node_modules.set_export(rt, index, "mergePrefixUtf8", merge);
}

//
// Makes the module's shared state: Uint8Array, read from its prototype's constructor as
// primordials read it when node starts.
//
pub fn make_util_state(rt: *Runtime) Thrown!Value {
    const state = node_shared.make_state(rt);
    const prototype = runtime_state.intrinsic(rt, .uint8_array_prototype);
    const constructor = try node_shared.property(rt, prototype, "constructor");
    node_shared.state_set(rt, state, "Uint8Array", constructor);
    assert(value_module.is_object(constructor));
    return state;
}

//
// Returns the bytes a Uint8Array value sees, empty when its buffer is detached or the
// view is out of bounds, as an element read of such a view reads nothing.
//
pub fn view_bytes(value: Value) []u8 {
    const typed_array = typed_array_object.typed_array_of(value);
    if (typed_array_object.is_out_of_bounds(typed_array)) {
        return &.{};
    }
    const buffer = typed_array_object.viewed_buffer(typed_array);
    const all = typed_array_buffer.bytes_of(buffer);
    const offset = typed_array_object.byte_offset_of(typed_array);
    const length = typed_array_object.byte_length_of(typed_array);
    if (length == 0) {
        return &.{};
    }
    assert(offset + length <= all.len);
    return all[offset .. offset + length];
}

//
// Returns the bytes of an ArrayBuffer, a SharedArrayBuffer or an ArrayBufferView, as node's
// C++ reads them through ArrayBufferViewContents, or null for any other value. This and
// view_bytes are jsn's reading of a buffer's memory, not part of util.js.
//
pub fn buffer_bytes(value: Value) ?[]const u8 {
    if (!value_module.is_object(value)) {
        return null;
    }
    if (object_layout.class_of(value) == .array_buffer) {
        return typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(value));
    }
    if (!node_v8_serdes.is_array_buffer_view(value)) {
        return null;
    }
    const parts = node_v8_serdes.view_parts(value);
    if (parts.byte_length == 0) {
        return &.{};
    }
    const all = typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(parts.buffer));
    return all[parts.byte_offset .. parts.byte_offset + parts.byte_length];
}

//
// Returns whether `value` is a TypedArray, whose bytes view_bytes can read.
//
pub fn is_typed_array(value: Value) bool {
    return value_module.is_object(value) and object_layout.class_of(value) == .typed_array;
}

//
// unfinishedBytesUtf8(data, len): how many of the last bytes of `data` before `len` do
// not form a code point yet but could start one more bytes finish, from 0 to 3, as
// util.js counts them: up to two trailing continuation bytes back to a lead byte, which
// must be one that can start a sequence of that many bytes, and whose second byte must be
// in the range that lead allows.
//
pub fn unfinished_bytes_utf8(data: []const u8, len: u64) u64 {
    assert(len <= data.len);
    var pos: u64 = 0;
    while (pos < 2 and pos < len and (data[@intCast(len - pos - 1)] & 0xc0) == 0x80) {
        pos += 1;
    }
    if (pos == len) {
        return 0;
    }
    const lead = data[@intCast(len - pos - 1)];
    if (lead < 0xc2 or lead > 0xf4) {
        return 0;
    }
    if (pos == 0) {
        return 1;
    }
    if (lead < 0xe0 or (lead < 0xf0 and pos >= 2)) {
        return 0;
    }
    const lower: u8 = if (lead == 0xf0) 0x90 else if (lead == 0xe0) 0xa0 else 0x80;
    const upper: u8 = if (lead == 0xf4) 0x8f else if (lead == 0xed) 0x9f else 0xbf;
    const next = data[@intCast(len - pos)];
    if (next >= lower and next <= upper) {
        return pos + 1;
    }
    return 0;
}

//
// The unfinishedBytesUtf8 export: unfinished_bytes_utf8 of the Uint8Array `data` and the
// position `len`, which the decoder gives as whole numbers within the array.
//
pub fn unfinished_bytes_utf8_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const data = argument(call, 0);
    assert(is_typed_array(data));
    const len = value_module.to_number_unchecked(argument(call, 1));
    assert(len >= 0);
    const bytes = view_bytes(data);
    const count = unfinished_bytes_utf8(bytes, @intFromFloat(len));
    return value_module.from_number(@floatFromInt(count));
}

//
// Makes a Uint8Array of `length` bytes with the Uint8Array the module captured, as
// util.js made one with `new Uint8Array(length)`.
//
pub fn new_uint8_array(rt: *Runtime, state: Value, length: u64) Thrown!Value {
    const constructor = try node_shared.state_get(rt, state, "Uint8Array");
    const count = value_module.from_number(@floatFromInt(length));
    const made = try function.construct(rt, constructor, &.{count}, constructor);
    assert(is_typed_array(made));
    return made;
}

//
// Calls method `name` of `target` with the numbers in `numbers`, as util.js called
// `data.subarray(start, end)`.
//
pub fn call_with_numbers(rt: *Runtime, target: Value, name: []const u8, numbers: []const f64) Thrown!Value {
    assert(numbers.len <= 2);
    var arguments: [2]Value = undefined;
    for (numbers, 0..) |number, at| {
        arguments[at] = value_module.from_number(number);
    }
    return node_shared.call_method(rt, target, name, arguments[0..numbers.len]);
}

//
// mergePrefixUtf8(data, chunk): the prefix `chunk` joined with as many bytes of `data` as
// finish the code point `chunk` started, as util.js merges them: all of `data` when it
// holds fewer than three bytes, which may still not finish it, and otherwise the shortest
// prefix of the first three bytes after which no bytes are left unfinished.
//
pub fn merge_prefix_utf8_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const data = argument(call, 0);
    const chunk = argument(call, 1);
    assert(is_typed_array(data));
    assert(is_typed_array(chunk));
    const data_length = typed_array_object.length_of(typed_array_object.typed_array_of(data));
    const chunk_length = typed_array_object.length_of(typed_array_object.typed_array_of(chunk));
    if (data_length == 0) {
        return chunk;
    }
    if (data_length < 3) {
        const res = try new_uint8_array(rt, state, data_length + chunk_length);
        _ = try node_shared.call_method(rt, res, "set", &.{chunk});
        _ = try node_shared.call_method(rt, res, "set", &.{ data, value_module.from_number(@floatFromInt(chunk_length)) });
        return res;
    }
    const temp = try new_uint8_array(rt, state, chunk_length + 3);
    _ = try node_shared.call_method(rt, temp, "set", &.{chunk});
    const head = try call_with_numbers(rt, data, "subarray", &.{ 0, 3 });
    _ = try node_shared.call_method(rt, temp, "set", &.{ head, value_module.from_number(@floatFromInt(chunk_length)) });
    var i: u64 = 1;
    while (i <= 3) : (i += 1) {
        const unfinished = unfinished_bytes_utf8(view_bytes(temp), chunk_length + i);
        if (unfinished <= i) {
            const add = i - unfinished;
            if (add > 0) {
                return call_with_numbers(rt, temp, "subarray", &.{ 0, @floatFromInt(chunk_length + add) });
            }
            return chunk;
        }
    }
    return value_module.null_value;
}

test {
    _ = @import("node-encoding-util.test.zig");
}
