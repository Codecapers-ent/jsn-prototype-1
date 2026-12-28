//
// Implements node:string_decoder in Zig: node's StringDecoder, which turns a series of
// buffers into strings without breaking a character whose bytes fall across two of
// them. It follows lib/string_decoder.js; decode and flush, which node writes in C++
// in src/string_decoder.cc, are written here over node:buffer's slices, with the same
// state in the same byte layout, so lastChar, lastNeed and lastTotal read as they do
// in node. node-modules.zig evaluates the module by calling
// evaluate_string_decoder here. docs/node-modules.md explains how built-in modules
// work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// The layout of a decoder's state, as src/string_decoder.h gives it: up to four bytes
// of an unfinished character, how many bytes it still needs, how many it has, and the
// encoding.
//
const incomplete_start: u64 = 0;
const incomplete_end: u64 = 4;
const missing_bytes: u64 = 4;
const buffered_bytes: u64 = 5;
const encoding_field: u64 = 6;
const state_size: u64 = 7;

//
// Fills node:string_decoder's exports: StringDecoder as a named export and in the
// default export object. The module's dependencies, in the order its description in
// the module table lists them, are node:buffer first, node:internal/buffer-binding
// second and node:internal/errors third, which are the imports the JavaScript module
// had.
//
pub fn evaluate_string_decoder(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const buffer = try node_modules.dependency_export(rt, index, 0, "Buffer");
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "Buffer", buffer);
    const binding_names = [_][]const u8{
        "encodingsMap",   "normalizeEncoding", "utf8Slice",   "ucs2Slice",
        "latin1Slice",    "asciiSlice",        "base64Slice", "base64urlSlice",
        "hexSlice",
    };
    for (binding_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 1, name);
        node_shared.state_set(rt, state, name, value);
    }
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_THIS", "ERR_UNKNOWN_ENCODING",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 2, name);
        node_shared.state_set(rt, state, name, value);
    }
    try capture_module_values(rt, state);
    const decoder = make_string_decoder(rt, state);
    assert(value_module.is_object(decoder));
    const made = object.create_plain_object(rt);
    try node_modules.set_export(rt, index, "default", made);
    node_shared.define_data(rt, made, "StringDecoder", decoder, attribute.default_data);
    try node_modules.set_export(rt, index, "StringDecoder", decoder);
}

//
// Captures the values the JavaScript module captured when it evaluated: the encoding
// numbers, the slice for each encoding number, the TypedArray subarray function and
// the symbol each decoder keeps its state under, all in the shared state.
//
pub fn capture_module_values(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const encodings_map = try node_shared.state_get(rt, state, "encodingsMap");
    const slices = node_shared.make_array(rt);
    const slice_names = [_][2][]const u8{
        .{ "utf8", "utf8Slice" },
        .{ "utf16le", "ucs2Slice" },
        .{ "latin1", "latin1Slice" },
        .{ "ascii", "asciiSlice" },
        .{ "base64", "base64Slice" },
        .{ "base64url", "base64urlSlice" },
        .{ "hex", "hexSlice" },
    };
    for (slice_names) |pair| {
        const number = try node_shared.property(rt, encodings_map, pair[0]);
        const slice = try node_shared.state_get(rt, state, pair[1]);
        try set_index(rt, slices, number, slice);
    }
    node_shared.state_set(rt, state, "slices", slices);
    const captured = [_][2][]const u8{
        .{ "utf8", "UTF8" },
        .{ "utf16le", "UCS2" },
        .{ "base64", "BASE64" },
        .{ "base64url", "BASE64URL" },
    };
    for (captured) |pair| {
        const number = try node_shared.property(rt, encodings_map, pair[0]);
        node_shared.state_set(rt, state, pair[1], number);
    }
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const prototype = try node_shared.property(rt, uint8_array, "prototype");
    const typed_array_prototype = try object.get_prototype_of(rt, prototype);
    const subarray = try node_shared.property(rt, typed_array_prototype, "subarray");
    node_shared.state_set(rt, state, "subarray", subarray);
    const native_decoder = symbol.create_symbol(rt, node_shared.text_value(rt, "kNativeDecoder"));
    node_shared.state_set(rt, state, "kNativeDecoder", native_decoder);
    assert(value_module.is_object(slices));
}

//
// Makes the StringDecoder constructor, a plain function as the JavaScript module's
// function declaration was, with write, end and text and the lastChar, lastNeed and
// lastTotal accessors on its prototype, enumerable as assignments and the
// defineProperties call in the JavaScript module made them, in that order.
//
pub fn make_string_decoder(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const decoder = node_shared.make_plain_function(
        rt,
        decoder_constructor,
        "StringDecoder",
        1,
        state,
    );
    const prototype = node_shared.property(rt, decoder, "prototype") catch unreachable;
    assert(value_module.is_object(prototype));
    node_shared.define_kept_method(rt, prototype, "write", decoder_write, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "end", decoder_end, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "text", decoder_text, 2, state, true, @src());
    node_shared.define_accessor_on(rt, prototype, "lastChar", last_char_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "lastNeed", last_need_getter, null, state, true);
    node_shared.define_accessor_on(
        rt,
        prototype,
        "lastTotal",
        last_total_getter,
        null,
        state,
        true,
    );
    assert(value_module.is_object(decoder));
    return decoder;
}

//
// Assigns `value` to element `index` of `target`, the index as a number value, as an
// assignment in JavaScript does.
//
pub fn set_index(rt: *Runtime, target: Value, index: Value, value: Value) Thrown!void {
    assert(value_module.is_object(target));
    const key = try conversions.to_property_key(rt, index);
    try object.set_property(rt, target, key, value);
}

//
// Returns element `index` of `target` as a number, as reading a byte of a typed array
// gives, or throws what reading it throws.
//
pub fn byte_at(rt: *Runtime, target: Value, index: i64) Thrown!i64 {
    assert(index >= 0);
    if (!value_module.is_object(target)) {
        // Node reads this[kNativeDecoder][index], which throws on a receiver that is no
        // StringDecoder, whose native decoder is undefined.
        var message_buffer: [96]u8 = undefined;
        const message = std.fmt.bufPrint(
            &message_buffer,
            "Cannot read properties of undefined (reading '{d}')",
            .{index},
        ) catch unreachable;
        return errors.throw_type_error(rt, message);
    }
    const value = try object.get_property(rt, target, object.index_key(@intCast(index)));
    const number = try conversions.to_number(rt, value);
    assert(!std.math.isNan(number));
    return @intFromFloat(number);
}

//
// Assigns byte `value` to element `index` of `target`, as an assignment to a typed
// array element does.
//
pub fn set_byte(rt: *Runtime, target: Value, index: u64, value: i64) Thrown!void {
    assert(index < state_size);
    if (!value_module.is_object(target)) {
        // As byte_at: node's assignment to this[kNativeDecoder][index] throws on a
        // receiver that is no StringDecoder.
        var message_buffer: [96]u8 = undefined;
        const message = std.fmt.bufPrint(
            &message_buffer,
            "Cannot set properties of undefined (setting '{d}')",
            .{index},
        ) catch unreachable;
        return errors.throw_type_error(rt, message);
    }
    const number = value_module.from_number(@floatFromInt(value));
    try object.set_property(rt, target, object.index_key(@intCast(index)), number);
}

//
// Returns the length of a typed array or array `target`, from its length property.
//
pub fn length_of(rt: *Runtime, target: Value) Thrown!i64 {
    assert(value_module.is_object(target));
    const length = try node_shared.array_length(rt, target);
    assert(length <= std.math.maxInt(i64));
    return @intCast(length);
}

//
// Returns the state buffer `this` holds under the module's symbol, as reading
// this[kNativeDecoder] in the JavaScript module did, throwing a TypeError when `this`
// is undefined or null as that read does.
//
pub fn native_decoder_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (this == undefined_value or this == value_module.null_value) {
        return errors.throw_type_error(
            rt,
            "Cannot read properties of undefined (reading 'Symbol(kNativeDecoder)')",
        );
    }
    const key = try node_shared.state_get(rt, state, "kNativeDecoder");
    return object.get_property(rt, this, key);
}

//
// The StringDecoder constructor: records the normalized encoding, throws
// ERR_UNKNOWN_ENCODING for one node does not know, and makes the state buffer with
// the encoding's number in it.
//
pub fn decoder_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var target = made;
    if (target == undefined_value) {
        target = call.this;
    }
    if (!value_module.is_object(target)) {
        return errors.throw_type_error(
            rt,
            "Cannot set properties of undefined (setting 'encoding')",
        );
    }
    const encoding = argument(call, 0);
    const normalize = try node_shared.state_get(rt, state, "normalizeEncoding");
    const normalized = try function.call(rt, normalize, undefined_value, &.{encoding});
    try node_shared.set_property(rt, target, "encoding", normalized);
    if (normalized == undefined_value) {
        const constructor = try node_shared.state_get(rt, state, "ERR_UNKNOWN_ENCODING");
        return node_shared.throw_node_error(rt, constructor, &.{encoding});
    }
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const size = value_module.from_number(@floatFromInt(state_size));
    const decoder_state = try node_shared.call_method(rt, buffer, "alloc", &.{size});
    const encodings_map = try node_shared.state_get(rt, state, "encodingsMap");
    const given = try node_shared.property(rt, target, "encoding");
    const number = try object.get_property(
        rt,
        encodings_map,
        try conversions.to_property_key(rt, given),
    );
    try set_index(rt, decoder_state, value_module.from_number(encoding_field), number);
    const key = try node_shared.state_get(rt, state, "kNativeDecoder");
    try object.set_property(rt, target, key, decoder_state);
    return node_shared.finish_construct(made, undefined_value);
}

//
// StringDecoder.prototype.write(buf): a decoded string, omitting any incomplete
// multi-byte characters at the end of the Buffer, TypedArray or DataView. A string
// passes through as it is.
//
pub fn decoder_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const buf = argument(call, 0);
    if (value_module.is_string(buf)) {
        return buf;
    }
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const is_view = try node_shared.call_method(rt, array_buffer, "isView", &.{buf});
    if (!conversions.to_boolean(is_view)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const kinds = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "Buffer"));
        _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "TypedArray"));
        _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "DataView"));
        return node_shared.throw_node_error(
            rt,
            constructor,
            &.{ node_shared.text_value(rt, "buf"), kinds, buf },
        );
    }
    const decoder_state = try native_decoder_of(rt, state, call.this);
    if (!conversions.to_boolean(decoder_state)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_THIS");
        return node_shared.throw_node_error(
            rt,
            constructor,
            &.{node_shared.text_value(rt, "StringDecoder")},
        );
    }
    return decode(rt, state, decoder_state, buf);
}

//
// StringDecoder.prototype.end(buf): any remaining input stored in the internal
// buffer as a string, after writing `buf` when one is given. After end() is called,
// the decoder can be reused for new input.
//
pub fn decoder_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const buf = argument(call, 0);
    var ret = node_shared.text_value(rt, "");
    if (buf != undefined_value) {
        ret = try node_shared.call_method(rt, call.this, "write", &.{buf});
    }
    const decoder_state = try native_decoder_of(rt, state, call.this);
    if (try byte_at(rt, decoder_state, buffered_bytes) > 0) {
        const rest = try flush(rt, state, decoder_state);
        return string.concat(
            rt,
            try node_shared.to_string_value(rt, ret),
            try node_shared.to_string_value(rt, rest),
        );
    }
    return ret;
}

//
// StringDecoder.prototype.text(buf, offset): the undocumented legacy method, which
// decodes buf from offset on, forgetting an unfinished character.
//
pub fn decoder_text(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const decoder_state = try native_decoder_of(rt, state, call.this);
    try set_byte(rt, decoder_state, missing_bytes, 0);
    try set_byte(rt, decoder_state, buffered_bytes, 0);
    const subarray = try node_shared.state_get(rt, state, "subarray");
    const rest = try function.call(rt, subarray, argument(call, 0), &.{argument(call, 1)});
    return node_shared.call_method(rt, call.this, "write", &.{rest});
}

//
// The lastChar getter: the four state bytes an unfinished character sits in, as a
// view of the state buffer.
//
pub fn last_char_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const decoder_state = try native_decoder_of(rt, state, call.this);
    const subarray = try node_shared.state_get(rt, state, "subarray");
    const start = value_module.from_number(incomplete_start);
    const end = value_module.from_number(incomplete_end);
    return function.call(rt, subarray, decoder_state, &.{ start, end });
}

//
// The lastNeed getter: how many bytes the unfinished character still needs.
//
pub fn last_need_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const decoder_state = try native_decoder_of(rt, state, call.this);
    const need = try byte_at(rt, decoder_state, missing_bytes);
    assert(need >= 0);
    return value_module.from_number(@floatFromInt(need));
}

//
// The lastTotal getter: how many bytes the unfinished character has and needs
// together.
//
pub fn last_total_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const decoder_state = try native_decoder_of(rt, state, call.this);
    const buffered = try byte_at(rt, decoder_state, buffered_bytes);
    const missing = try byte_at(rt, decoder_state, missing_bytes);
    assert(buffered >= 0);
    assert(missing >= 0);
    return value_module.from_number(@floatFromInt(buffered + missing));
}

//
// Returns the bytes of a Buffer, TypedArray or DataView as a Uint8Array over the same
// memory, reading the global Uint8Array as the JavaScript module did.
//
pub fn bytes_of(rt: *Runtime, view: Value) Thrown!Value {
    assert(value_module.is_object(view));
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const buffer = try node_shared.property(rt, view, "buffer");
    const offset = try node_shared.property(rt, view, "byteOffset");
    const length = try node_shared.property(rt, view, "byteLength");
    const made = try function.construct(rt, uint8_array, &.{ buffer, offset, length }, uint8_array);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the string of the bytes data[start, end) in the encoding, by the slice the
// module captured for the encoding's number, or the empty string for no bytes.
//
pub fn make_string(
    rt: *Runtime,
    state: Value,
    data: Value,
    start: i64,
    end: i64,
    encoding: i64,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(data));
    if (start >= end) {
        return node_shared.text_value(rt, "");
    }
    const slices = try node_shared.state_get(rt, state, "slices");
    const slice = try object.get_property(rt, slices, object.index_key(@intCast(encoding)));
    const start_value = value_module.from_number(@floatFromInt(start));
    const end_value = value_module.from_number(@floatFromInt(end));
    return function.call(rt, slice, undefined_value, &.{ data, start_value, end_value });
}

//
// Returns whether the encoding number is one whose characters can fall across two
// chunks: UTF-8, UTF-16LE, base64 or base64url, by the numbers the module captured.
//
pub fn holds_back(rt: *Runtime, state: Value, encoding: i64) Thrown!bool {
    assert(value_module.is_object(state));
    const names = [_][]const u8{ "UTF8", "UCS2", "BASE64", "BASE64URL" };
    for (names) |name| {
        const number = try node_shared.state_get(rt, state, name);
        const held = try conversions.to_number(rt, number);
        if (@as(i64, @intFromFloat(held)) == encoding) {
            return true;
        }
    }
    return false;
}

//
// Copies data[start, start + count) into the state buffer at `offset`, as the typed
// array set call in the JavaScript module did, reading the subarray function the
// module captured and the set method of the state buffer.
//
pub fn copy_into_state(
    rt: *Runtime,
    state: Value,
    decoder_state: Value,
    data: Value,
    start: i64,
    count: i64,
    offset: i64,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(count >= 0);
    const subarray = try node_shared.state_get(rt, state, "subarray");
    const from = value_module.from_number(@floatFromInt(start));
    const to = value_module.from_number(@floatFromInt(start + count));
    const part = try function.call(rt, subarray, data, &.{ from, to });
    const at = value_module.from_number(@floatFromInt(offset));
    _ = try node_shared.call_method(rt, decoder_state, "set", &.{ part, at });
}

//
// node's DecodeData: the string of a chunk, finishing the character the last chunk
// left unfinished and keeping back the start of one this chunk leaves unfinished.
//
pub fn decode(rt: *Runtime, state: Value, decoder_state: Value, view: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(decoder_state));
    const encoding = try byte_at(rt, decoder_state, encoding_field);
    const data = try bytes_of(rt, view);
    if (!try holds_back(rt, state, encoding)) {
        return make_string(rt, state, data, 0, try length_of(rt, data), encoding);
    }
    const utf8 = try encoding_number(rt, state, "UTF8");
    const ucs2 = try encoding_number(rt, state, "UCS2");
    var start: i64 = 0;
    var nread = try length_of(rt, data);
    var prepend = undefined_value;
    if (try byte_at(rt, decoder_state, missing_bytes) > 0) {
        if (encoding == utf8) {
            prepend = try finish_utf8(rt, state, decoder_state, data, &start, &nread);
        }
        const missing = try byte_at(rt, decoder_state, missing_bytes);
        const found = @min(nread, missing);
        const buffered = try byte_at(rt, decoder_state, buffered_bytes);
        try copy_into_state(rt, state, decoder_state, data, start, found, buffered);
        start += found;
        nread -= found;
        try set_byte(rt, decoder_state, missing_bytes, missing - found);
        try set_byte(rt, decoder_state, buffered_bytes, buffered + found);
        if (try byte_at(rt, decoder_state, missing_bytes) == 0) {
            const held = try byte_at(rt, decoder_state, buffered_bytes);
            prepend = try make_string(rt, state, decoder_state, 0, held, encoding);
            try set_byte(rt, decoder_state, buffered_bytes, 0);
        }
    }
    if (nread == 0) {
        if (prepend == undefined_value) {
            return node_shared.text_value(rt, "");
        }
        return prepend;
    }
    try hold_back_tail(rt, state, decoder_state, data, start, &nread, encoding, utf8, ucs2);
    const body = try make_string(rt, state, data, start, start + nread, encoding);
    if (prepend == undefined_value) {
        return body;
    }
    return string.concat(
        rt,
        try node_shared.to_string_value(rt, prepend),
        try node_shared.to_string_value(rt, body),
    );
}

//
// Returns the encoding number the module captured under `name`, such as UTF8.
//
pub fn encoding_number(rt: *Runtime, state: Value, name: []const u8) Thrown!i64 {
    assert(name.len > 0);
    const number = try node_shared.state_get(rt, state, name);
    const held = try conversions.to_number(rt, number);
    assert(!std.math.isNan(held));
    return @intFromFloat(held);
}

//
// Ends an unfinished UTF-8 character early when a byte that should continue it does
// not, as V8's decoder would see it: the bytes before that byte join the character,
// which is then complete, and the rest of the chunk starts a new one. Returns
// undefined, as the prepend is made by decode from the completed character.
//
pub fn finish_utf8(
    rt: *Runtime,
    state: Value,
    decoder_state: Value,
    data: Value,
    start: *i64,
    nread: *i64,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(start.* >= 0);
    assert(nread.* >= 0);
    const missing = try byte_at(rt, decoder_state, missing_bytes);
    var index: i64 = 0;
    while (index < nread.* and index < missing) : (index += 1) {
        const byte = try byte_at(rt, data, start.* + index);
        if (byte & 0xc0 != 0x80) {
            try set_byte(rt, decoder_state, missing_bytes, 0);
            const buffered = try byte_at(rt, decoder_state, buffered_bytes);
            try copy_into_state(rt, state, decoder_state, data, start.*, index, buffered);
            try set_byte(rt, decoder_state, buffered_bytes, buffered + index);
            start.* += index;
            nread.* -= index;
            break;
        }
    }
    return undefined_value;
}

//
// Keeps back the start of a character this chunk leaves unfinished: counts its bytes
// in the state, copies them there and shortens `nread` past them, for UTF-8, UTF-16LE
// and the base64 encodings as node's DecodeData does.
//
pub fn hold_back_tail(
    rt: *Runtime,
    state: Value,
    decoder_state: Value,
    data: Value,
    start: i64,
    nread: *i64,
    encoding: i64,
    utf8: i64,
    ucs2: i64,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(nread.* > 0);
    const last = start + nread.* - 1;
    if (encoding == utf8 and try byte_at(rt, data, last) & 0x80 != 0) {
        try hold_back_utf8_tail(rt, decoder_state, data, start, last);
    } else if (encoding == ucs2) {
        if (@mod(nread.*, 2) == 1) {
            try set_byte(rt, decoder_state, buffered_bytes, 1);
            try set_byte(rt, decoder_state, missing_bytes, 1);
        } else if (try byte_at(rt, data, last) & 0xfc == 0xd8) {
            try set_byte(rt, decoder_state, buffered_bytes, 2);
            try set_byte(rt, decoder_state, missing_bytes, 2);
        }
    } else if (encoding != utf8 and encoding != ucs2) {
        const buffered = @mod(nread.*, 3);
        try set_byte(rt, decoder_state, buffered_bytes, buffered);
        if (buffered > 0) {
            try set_byte(rt, decoder_state, missing_bytes, 3 - buffered);
        }
    }
    const buffered = try byte_at(rt, decoder_state, buffered_bytes);
    if (buffered > 0) {
        nread.* -= buffered;
        try copy_into_state(rt, state, decoder_state, data, start + nread.*, buffered, 0);
    }
}

//
// Counts the bytes of the unfinished UTF-8 character at the end of the chunk in the
// state, and how many it still needs, as node's DecodeData does walking back from
// the last byte to the character's first.
//
pub fn hold_back_utf8_tail(
    rt: *Runtime,
    decoder_state: Value,
    data: Value,
    start: i64,
    last: i64,
) Thrown!void {
    assert(value_module.is_object(decoder_state));
    assert(last >= start);
    var index = last;
    while (true) : (index -= 1) {
        const buffered = try byte_at(rt, decoder_state, buffered_bytes) + 1;
        try set_byte(rt, decoder_state, buffered_bytes, buffered);
        const byte = try byte_at(rt, data, index);
        if (byte & 0xc0 == 0x80) {
            if (buffered >= 4 or index == start) {
                try set_byte(rt, decoder_state, buffered_bytes, 0);
                break;
            }
        } else {
            var missing: i64 = 0;
            if (byte & 0xe0 == 0xc0) {
                missing = 2;
            } else if (byte & 0xf0 == 0xe0) {
                missing = 3;
            } else if (byte & 0xf8 == 0xf0) {
                missing = 4;
            } else {
                try set_byte(rt, decoder_state, buffered_bytes, 0);
                break;
            }
            try set_byte(rt, decoder_state, missing_bytes, missing);
            if (buffered >= missing) {
                try set_byte(rt, decoder_state, missing_bytes, 0);
                try set_byte(rt, decoder_state, buffered_bytes, 0);
            }
            const held = try byte_at(rt, decoder_state, missing_bytes);
            const counted = try byte_at(rt, decoder_state, buffered_bytes);
            try set_byte(rt, decoder_state, missing_bytes, held - counted);
            break;
        }
    }
}

//
// node's FlushData: the string of what is left of an unfinished character, which
// then empties. A single trailing UTF-16LE byte is dropped, as node's decoder does.
//
pub fn flush(rt: *Runtime, state: Value, decoder_state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(decoder_state));
    const encoding = try byte_at(rt, decoder_state, encoding_field);
    const ucs2 = try encoding_number(rt, state, "UCS2");
    if (encoding == ucs2 and @mod(try byte_at(rt, decoder_state, buffered_bytes), 2) == 1) {
        const missing = try byte_at(rt, decoder_state, missing_bytes);
        const buffered = try byte_at(rt, decoder_state, buffered_bytes);
        try set_byte(rt, decoder_state, missing_bytes, missing - 1);
        try set_byte(rt, decoder_state, buffered_bytes, buffered - 1);
    }
    const buffered = try byte_at(rt, decoder_state, buffered_bytes);
    if (buffered == 0) {
        return node_shared.text_value(rt, "");
    }
    const made = try make_string(rt, state, decoder_state, 0, buffered, encoding);
    try set_byte(rt, decoder_state, missing_bytes, 0);
    try set_byte(rt, decoder_state, buffered_bytes, 0);
    return made;
}

test {
    _ = @import("node-string-decoder.test.zig");
}
