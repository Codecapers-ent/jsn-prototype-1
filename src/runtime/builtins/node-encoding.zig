//
// Implements node:internal/globals/encoding in Zig: the TextEncoder, TextDecoder, atob
// and btoa globals, as node gives them. TextDecoder reads UTF-8, UTF-16LE and
// windows-1252, which node also gives under the names latin1, ascii and iso-8859-1;
// docs/scope.md lists the encodings it leaves out. Each TextEncoder and TextDecoder keeps
// its state in a WeakMap only this file reaches, so a method or getter on another object
// throws node's ERR_INVALID_THIS. node-modules.zig evaluates the module by calling
// evaluate_encoding here. docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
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
// The labels of one encoding TextDecoder reads, as the WHATWG Encoding Standard names
// them, with the encoding's own name.
//
const EncodingLabels = struct {
    name: []const u8,
    labels: []const []const u8,
};

//
// Every encoding TextDecoder reads and its labels, in the order the JavaScript module
// put them in its map.
//
const encodings = [_]EncodingLabels{
    .{
        .name = "utf-8",
        .labels = &.{
            "unicode-1-1-utf-8", "unicode11utf8", "unicode20utf8",
            "utf-8",             "utf8",          "x-unicode20utf8",
        },
    },
    .{
        .name = "utf-16le",
        .labels = &.{
            "csunicode", "iso-10646-ucs-2", "ucs-2", "unicode",
            "unicodefeff", "utf-16",        "utf-16le",
        },
    },
    .{
        .name = "windows-1252",
        .labels = &.{
            "ansi_x3.4-1968", "ascii",       "cp1252",      "cp819",
            "csisolatin1",    "ibm819",      "iso-8859-1",  "iso-ir-100",
            "iso8859-1",      "iso88591",    "iso_8859-1",  "iso_8859-1:1987",
            "l1",             "latin1",      "us-ascii",    "windows-1252",
            "x-cp1252",
        },
    },
};

//
// The characters windows-1252 gives bytes 0x80 to 0x9f, which latin1 leaves as controls.
//
const windows_1252_high = [_]u21{
    0x20ac, 0x81,   0x201a, 0x192,  0x201e, 0x2026, 0x2020, 0x2021,
    0x2c6,  0x2030, 0x160,  0x2039, 0x152,  0x8d,   0x17d,  0x8f,
    0x90,   0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014,
    0x2dc,  0x2122, 0x161,  0x203a, 0x153,  0x9d,   0x17e,  0x178,
};

//
// The base64 alphabet btoa writes and atob reads.
//
const base64_alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

//
// Defines the TextEncoder and TextDecoder globals, writable, not enumerable and
// configurable, and the atob and btoa globals, enumerable as well, as node gives them,
// and fills the module's exports in the order the JavaScript module exported them. The
// dependencies are node:internal/globals/dom-exception and node:internal/errors, in that
// order.
//
pub fn evaluate_encoding(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const encoder = try create_text_encoder_class(rt, state);
    node_shared.state_set(rt, state, "TextEncoder", encoder);
    const decoder = try create_text_decoder_class(rt, state);
    node_shared.state_set(rt, state, "TextDecoder", decoder);
    const btoa_function = node_shared.make_plain_function(rt, btoa, "btoa", 1, state);
    const atob_function = node_shared.make_plain_function(rt, atob, "atob", 1, state);
    node_shared.define_global(rt, "TextEncoder", encoder, false);
    node_shared.define_global(rt, "TextDecoder", decoder, false);
    node_shared.define_global(rt, "atob", atob_function, true);
    node_shared.define_global(rt, "btoa", btoa_function, true);
    try node_modules.set_export(rt, index, "TextEncoder", encoder);
    try node_modules.set_export(rt, index, "TextDecoder", decoder);
    try node_modules.set_export(rt, index, "btoa", btoa_function);
    try node_modules.set_export(rt, index, "atob", atob_function);
    assert(value_module.is_object(encoder));
    assert(value_module.is_object(decoder));
}

//
// Makes the shared state of the module: the WeakMaps of encoder and decoder state, and
// the DOMException and error constructors the module took from its dependencies.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "encoders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "decoders", try node_shared.make_weak_map(rt));
    const dom_exception = try node_modules.dependency_export(rt, index, 0, "DOMException");
    node_shared.state_set(rt, state, "DOMException", dom_exception);
    const error_names = [_][]const u8{
        "ERR_ENCODING_INVALID_ENCODED_DATA", "ERR_ENCODING_NOT_SUPPORTED",
        "ERR_INVALID_ARG_TYPE",              "ERR_INVALID_THIS",
        "ERR_MISSING_ARGS",
    };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 1, name);
        node_shared.state_set(rt, state, name, constructor);
    }
    assert(value_module.is_object(state));
    return state;
}

//
// Makes the TextEncoder class: its prototype with the enumerable encoding getter, encode
// and encodeInto methods and its Symbol.toStringTag, as WebIDL defines them.
//
pub fn create_text_encoder_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_text_encoder,
        "TextEncoder",
        0,
        prototype,
        0,
        state,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "encoding",
        encoder_encoding_getter,
        null,
        state,
        true,
    );
    _ = node_shared.define_method_on(rt, prototype, "encode", encode, 0, state, true);
    _ = node_shared.define_method_on(rt, prototype, "encodeInto", encode_into, 2, state, true);
    node_shared.define_tag(rt, prototype, "TextEncoder");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the TextDecoder class: its prototype with the enumerable decode method, the
// encoding, fatal and ignoreBOM getters and its Symbol.toStringTag, as WebIDL defines
// them.
//
pub fn create_text_decoder_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_text_decoder,
        "TextDecoder",
        0,
        prototype,
        0,
        state,
    );
    _ = node_shared.define_method_on(rt, prototype, "decode", decode, 0, state, true);
    node_shared.define_accessor_on(
        rt,
        prototype,
        "encoding",
        decoder_encoding_getter,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "fatal", fatal_getter, null, state, true);
    node_shared.define_accessor_on(
        rt,
        prototype,
        "ignoreBOM",
        ignore_bom_getter,
        null,
        state,
        true,
    );
    node_shared.define_tag(rt, prototype, "TextDecoder");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Returns the state object of the TextDecoder `this` is, or throws ERR_INVALID_THIS when
// `this` is no TextDecoder this module made.
//
pub fn decoder_state_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    return node_shared.instance_state(rt, state, "decoders", this, "TextDecoder");
}

//
// Checks that `this` is a TextEncoder this module made, throwing ERR_INVALID_THIS when it
// is not, as the JavaScript check did.
//
pub fn check_encoder(rt: *Runtime, state: Value, this: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (!value_module.is_object(this)) {
        return node_shared.throw_invalid_this(rt, state, "TextEncoder");
    }
    const encoders = try node_shared.state_get(rt, state, "encoders");
    const known = try node_shared.call_weak_map(rt, encoders, "has", &.{this});
    if (!conversions.to_boolean(known)) {
        return node_shared.throw_invalid_this(rt, state, "TextEncoder");
    }
}

//
// Makes a TextEncoder: new TextEncoder().
//
pub fn construct_text_encoder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "TextEncoder");
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "TextEncoder");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const encoders = try node_shared.state_get(rt, state, "encoders");
    _ = try node_shared.call_weak_map(rt, encoders, "set", &.{ made, value_module.true_value });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the encoding of the TextEncoder `this` is, "utf-8".
//
pub fn encoder_encoding_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_encoder(rt, state, call.this);
    return node_shared.text_value(rt, "utf-8");
}

//
// One step of encoding a string as UTF-8: how many UTF-16 units were read and how many
// bytes written.
//
pub const EncodeStep = struct {
    units: u64,
    size: u64,
};

//
// Writes the UTF-8 of the code point at `index` of `units` into the byte array
// `destination` at `offset`, a lone surrogate as U+FFFD, and returns how many UTF-16
// units it read and bytes it wrote, or null when it does not fit in `limit` bytes.
//
pub fn encode_code_point(
    rt: *Runtime,
    units: string.Units,
    index: u64,
    destination: Value,
    offset: u64,
    limit: u64,
) Thrown!?EncodeStep {
    assert(index < string.units_length(units));
    assert(value_module.is_object(destination));
    var point: u32 = string.unit_at(units, @intCast(index));
    var read: u64 = 1;
    if (point >= 0xd800 and point <= 0xdbff and index + 1 < string.units_length(units)) {
        const next: u32 = string.unit_at(units, @intCast(index + 1));
        if (next >= 0xdc00 and next <= 0xdfff) {
            point = 0x10000 + ((point - 0xd800) << 10) + (next - 0xdc00);
            read = 2;
        }
    }
    if (point >= 0xd800 and point <= 0xdfff) {
        point = 0xfffd;
    }
    const size: u64 = utf8_size(point);
    if (offset + size > limit) {
        return null;
    }
    var bytes: [4]u8 = undefined;
    _ = write_utf8(point, &bytes);
    var at: u64 = 0;
    while (at < size) : (at += 1) {
        const byte = value_module.from_number(@floatFromInt(bytes[@intCast(at)]));
        try node_shared.array_set(rt, destination, offset + at, byte);
    }
    assert(size >= 1 and size <= 4);
    return .{ .units = read, .size = size };
}

//
// Returns how many bytes the UTF-8 of code point `point` takes.
//
pub fn utf8_size(point: u32) u64 {
    assert(point <= 0x10ffff);
    if (point < 0x80) {
        return 1;
    }
    if (point < 0x800) {
        return 2;
    }
    if (point < 0x10000) {
        return 3;
    }
    return 4;
}

//
// Writes the UTF-8 of code point `point` into `bytes`, which holds at least four bytes,
// and returns how many bytes it wrote.
//
pub fn write_utf8(point: u32, bytes: *[4]u8) u64 {
    assert(point <= 0x10ffff);
    const size = utf8_size(point);
    if (size == 1) {
        bytes[0] = @intCast(point);
    } else if (size == 2) {
        bytes[0] = @intCast(0xc0 | (point >> 6));
        bytes[1] = @intCast(0x80 | (point & 0x3f));
    } else if (size == 3) {
        bytes[0] = @intCast(0xe0 | (point >> 12));
        bytes[1] = @intCast(0x80 | ((point >> 6) & 0x3f));
        bytes[2] = @intCast(0x80 | (point & 0x3f));
    } else {
        bytes[0] = @intCast(0xf0 | (point >> 18));
        bytes[1] = @intCast(0x80 | ((point >> 12) & 0x3f));
        bytes[2] = @intCast(0x80 | ((point >> 6) & 0x3f));
        bytes[3] = @intCast(0x80 | (point & 0x3f));
    }
    assert(size >= 1);
    return size;
}

//
// Makes a Uint8Array of `length` bytes through the global Uint8Array, as the JavaScript
// module made one with `new Uint8Array(length)`.
//
pub fn make_uint8_array(rt: *Runtime, length: u64) Thrown!Value {
    const constructor = try node_shared.read_global(rt, "Uint8Array");
    const count = value_module.from_number(@floatFromInt(length));
    const made = try function.construct(rt, constructor, &.{count}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// encode(input): the UTF-8 bytes of `input` as a Uint8Array, a lone surrogate as U+FFFD.
// With no argument the input is the empty string.
//
pub fn encode(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_encoder(rt, state, call.this);
    var input = argument(call, 0);
    if (input == undefined_value) {
        input = node_shared.text_value(rt, "");
    }
    const text = try node_shared.to_string_value(rt, input);
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    const bytes = try make_uint8_array(rt, length * 3);
    var index: u64 = 0;
    var offset: u64 = 0;
    while (index < length) {
        const step = try encode_code_point(rt, units, index, bytes, offset, length * 3);
        assert(step != null);
        index += step.?.units;
        offset += step.?.size;
    }
    const start = value_module.from_number(0);
    const end = value_module.from_number(@floatFromInt(offset));
    return node_shared.call_method(rt, bytes, "slice", &.{ start, end });
}

//
// encodeInto(source, destination): writes the UTF-8 of `source` into the Uint8Array
// `destination` as far as it fits whole, and returns how many UTF-16 units were read and
// bytes written, as an object with read and written.
//
pub fn encode_into(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try check_encoder(rt, state, call.this);
    const destination = argument(call, 1);
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    if (!try operators.instance_of(rt, destination, uint8_array)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "dest");
        const kind = node_shared.text_value(rt, "Uint8Array");
        return node_shared.throw_node_error(rt, constructor, &.{ name, kind, destination });
    }
    const text = try node_shared.to_string_value(rt, argument(call, 0));
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    const limit = try node_shared.array_length(rt, destination);
    var read: u64 = 0;
    var written: u64 = 0;
    while (read < length) {
        const step = try encode_code_point(rt, units, read, destination, written, limit);
        if (step == null) {
            break;
        }
        read += step.?.units;
        written += step.?.size;
    }
    const result = object.create_plain_object(rt);
    const read_value = value_module.from_number(@floatFromInt(read));
    node_shared.define_data(rt, result, "read", read_value, attribute.default_data);
    const written_value = value_module.from_number(@floatFromInt(written));
    node_shared.define_data(rt, result, "written", written_value, attribute.default_data);
    assert(value_module.is_object(result));
    return result;
}

//
// Returns the encoding name for `label`, trimmed and lower-cased as the JavaScript read
// it, or null when no encoding has that label. The label is the string value the
// constructor converted its argument to.
//
pub fn encoding_of_label(rt: *Runtime, label: Value) Thrown!?[]const u8 {
    assert(value_module.is_string(label));
    const units = string.units_of(rt, label);
    const length = string.units_length(units);
    var start: u64 = 0;
    var end: u64 = length;
    while (start < end and is_trim_space(string.unit_at(units, @intCast(start)))) {
        start += 1;
    }
    while (end > start and is_trim_space(string.unit_at(units, @intCast(end - 1)))) {
        end -= 1;
    }
    var buffer: [64]u8 = undefined;
    if (end - start > buffer.len) {
        return null;
    }
    var at: u64 = 0;
    while (start + at < end) : (at += 1) {
        var unit = string.unit_at(units, @intCast(start + at));
        if (unit >= 'A' and unit <= 'Z') {
            unit += 'a' - 'A';
        }
        if (unit > 0x7f) {
            return null;
        }
        buffer[@intCast(at)] = @intCast(unit);
    }
    const name = buffer[0..@intCast(end - start)];
    for (encodings) |encoding| {
        for (encoding.labels) |known| {
            if (std.mem.eql(u8, name, known)) {
                return encoding.name;
            }
        }
    }
    return null;
}

//
// Returns whether `unit` is a space String.prototype.trim removes, for the label a
// TextDecoder is made with.
//
pub fn is_trim_space(unit: u16) bool {
    return switch (unit) {
        0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029,
        0x202f, 0x205f, 0x3000, 0xfeff => true,
        else => false,
    };
}

//
// Makes a TextDecoder: new TextDecoder(label, options), where label names the encoding
// and options holds fatal and ignoreBOM. A label no encoding has throws node's
// ERR_ENCODING_NOT_SUPPORTED.
//
pub fn construct_text_decoder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "TextDecoder");
    const state = node_shared.state_of(call);
    var label = argument(call, 0);
    if (label == undefined_value) {
        label = node_shared.text_value(rt, "utf-8");
    }
    const label_text = try node_shared.to_string_value(rt, label);
    const encoding = try encoding_of_label(rt, label_text);
    if (encoding == null) {
        const constructor = try node_shared.state_get(rt, state, "ERR_ENCODING_NOT_SUPPORTED");
        const given = try node_shared.to_string_value(rt, label);
        return node_shared.throw_node_error(rt, constructor, &.{given});
    }
    const options = argument(call, 1);
    if (options != undefined_value and options != value_module.null_value) {
        if (!node_shared.has_object_type(options)) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
            const name = node_shared.text_value(rt, "options");
            const kind = node_shared.text_value(rt, "object");
            return node_shared.throw_node_error(rt, constructor, &.{ name, kind, options });
        }
    }
    const constructor = try node_shared.state_get(rt, state, "TextDecoder");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const held = object.create_plain_object(rt);
    const encoding_value = node_shared.text_value(rt, encoding.?);
    node_shared.define_data(rt, held, "encoding", encoding_value, attribute.default_data);
    try define_decoder_flag(rt, held, options, "fatal");
    try define_decoder_flag(rt, held, options, "ignoreBOM");
    const pending = try make_uint8_array(rt, 0);
    node_shared.define_data(rt, held, "pending", pending, attribute.default_data);
    node_shared.define_data(rt, held, "bomSeen", value_module.false_value, attribute.default_data);
    const decoders = try node_shared.state_get(rt, state, "decoders");
    _ = try node_shared.call_weak_map(rt, decoders, "set", &.{ made, held });
    assert(value_module.is_object(made));
    return made;
}

//
// Defines flag `name` of a decoder's state from its options: Boolean(options[name]),
// false when options is undefined or null, as the JavaScript read it with `?.`.
//
pub fn define_decoder_flag(
    rt: *Runtime,
    held: Value,
    options: Value,
    name: []const u8,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(held));
    var flag = value_module.false_value;
    if (options != undefined_value and options != value_module.null_value) {
        const given = try node_shared.property(rt, options, name);
        flag = value_module.from_boolean(conversions.to_boolean(given));
    }
    node_shared.define_data(rt, held, name, flag, attribute.default_data);
}

//
// Returns the bytes of `input`, an ArrayBuffer, a SharedArrayBuffer or a view of one, as
// a Uint8Array over the same bytes, or throws node's ERR_INVALID_ARG_TYPE for anything
// else, with the message the JavaScript put on the error.
//
pub fn bytes_of(rt: *Runtime, state: Value, input: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const is_view = try node_shared.call_method(rt, array_buffer, "isView", &.{input});
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    if (conversions.to_boolean(is_view)) {
        const buffer = try node_shared.property(rt, input, "buffer");
        const offset = try node_shared.property(rt, input, "byteOffset");
        const length = try node_shared.property(rt, input, "byteLength");
        const made = try function.construct(
            rt,
            uint8_array,
            &.{ buffer, offset, length },
            uint8_array,
        );
        assert(value_module.is_object(made));
        return made;
    }
    const is_buffer = try operators.instance_of(rt, input, array_buffer);
    var is_shared = false;
    const shared = node_shared.read_global(rt, "SharedArrayBuffer") catch blk: {
        rt.pending_exception = undefined_value;
        break :blk undefined_value;
    };
    if (shared != undefined_value and node_shared.is_function_value(rt, shared)) {
        is_shared = try operators.instance_of(rt, input, shared);
    }
    if (is_buffer or is_shared) {
        const made = try function.construct(rt, uint8_array, &.{input}, uint8_array);
        assert(value_module.is_object(made));
        return made;
    }
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const name = node_shared.text_value(rt, "list");
    const kinds = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "SharedArrayBuffer"));
    _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "ArrayBuffer"));
    _ = try node_shared.array_push(rt, kinds, node_shared.text_value(rt, "ArrayBufferView"));
    const error_value = try node_shared.make_node_error(rt, constructor, &.{ name, kinds, input });
    const message = node_shared.text_value(
        rt,
        "The \"list\" argument must be an instance of SharedArrayBuffer, ArrayBuffer or " ++
            "ArrayBufferView.",
    );
    try node_shared.set_property(rt, error_value, "message", message);
    return runtime_state.throw_value(rt, error_value);
}

//
// Joins the code points in `points`, an array of numbers the decoders made, into a
// string, in pieces small enough to pass as arguments, as the JavaScript joined them
// through String.fromCodePoint.
//
pub fn string_of_points(rt: *Runtime, points: Value) Thrown!Value {
    assert(value_module.is_object(points));
    const length = try node_shared.array_length(rt, points);
    var text = node_shared.text_value(rt, "");
    var start: u64 = 0;
    while (start < length) {
        var end = start + 8192;
        if (end > length) {
            end = length;
        }
        const piece = try string_of_piece(rt, points, start, end);
        text = try string.concat(rt, text, piece);
        start = end;
    }
    assert(value_module.is_string(text));
    return text;
}

//
// Returns the string of the code points in `points` from `start` to `end`, through
// String.fromCodePoint read from the global String, as the JavaScript called it.
//
pub fn string_of_piece(rt: *Runtime, points: Value, start: u64, end: u64) Thrown!Value {
    assert(start <= end);
    assert(value_module.is_object(points));
    const gpa = runtime_state.system_allocator(rt);
    var arguments: std.ArrayList(Value) = .empty;
    defer arguments.deinit(gpa);
    var index = start;
    while (index < end) : (index += 1) {
        const point = try node_shared.array_at(rt, points, index);
        arguments.append(gpa, point) catch {
            return throw_out_of_memory(rt);
        };
    }
    const string_constructor = try node_shared.read_global(rt, "String");
    const from_code_point = try node_shared.property(rt, string_constructor, "fromCodePoint");
    const made = try function.call(rt, from_code_point, string_constructor, arguments.items);
    assert(value_module.is_string(made));
    return made;
}

//
// Throws a RangeError for an allocation the runtime could not make, as a JavaScript
// operation that runs out of memory throws.
//
pub fn throw_out_of_memory(rt: *Runtime) Thrown {
    const constructor = runtime_state.intrinsic(rt, .range_error_constructor);
    assert(value_module.is_object(constructor));
    const message = node_shared.text_value(rt, "Out of memory");
    const made = function.construct(rt, constructor, &.{message}, constructor) catch {
        return error.Thrown;
    };
    return runtime_state.throw_value(rt, made);
}

//
// The code points a decoder made and how many bytes at the end start a character more
// bytes may finish, when the decode is streamed.
//
pub const Decoded = struct {
    points: Value,
    pending: u64,
};

//
// Reads byte `index` of the Uint8Array `bytes` as a number.
//
pub fn byte_at(rt: *Runtime, bytes: Value, index: u64) Thrown!u32 {
    assert(value_module.is_object(bytes));
    const byte = try node_shared.array_at(rt, bytes, index);
    const number = value_module.to_number_unchecked(byte);
    assert(number >= 0 and number <= 255);
    return @intFromFloat(number);
}

//
// Decodes UTF-8 `bytes` into code points, each ill-formed sequence as U+FFFD as the
// Encoding Standard says, and returns them with how many bytes at the end start a
// character that more bytes may finish, when `stream` is set. Throws node's
// ERR_ENCODING_INVALID_ENCODED_DATA for an ill-formed sequence when `fatal` is set.
//
pub fn decode_utf8(
    rt: *Runtime,
    state: Value,
    bytes: Value,
    stream: bool,
    fatal: bool,
) Thrown!Decoded {
    assert(value_module.is_object(bytes));
    const points = node_shared.make_array(rt);
    const length = try node_shared.array_length(rt, bytes);
    var index: u64 = 0;
    while (index < length) {
        const lead = try byte_at(rt, bytes, index);
        if (lead < 0x80) {
            const lead_value = value_module.from_number(@floatFromInt(lead));
            _ = try node_shared.array_push(rt, points, lead_value);
            index += 1;
            continue;
        }
        const sequence = utf8_sequence(lead);
        if (sequence.needed == 0) {
            if (fatal) {
                return throw_invalid_encoded_data(rt, state, "utf-8");
            }
            _ = try node_shared.array_push(rt, points, value_module.from_number(0xfffd));
            index += 1;
            continue;
        }
        const read = try read_utf8_continuation(rt, bytes, index, sequence, stream);
        if (read.pending > 0) {
            return .{ .points = points, .pending = read.pending };
        }
        if (!read.valid) {
            if (fatal) {
                return throw_invalid_encoded_data(rt, state, "utf-8");
            }
            _ = try node_shared.array_push(rt, points, value_module.from_number(0xfffd));
            index += 1 + read.seen;
            continue;
        }
        const point = value_module.from_number(@floatFromInt(read.point));
        _ = try node_shared.array_push(rt, points, point);
        index += 1 + sequence.needed;
    }
    return .{ .points = points, .pending = 0 };
}

//
// What a UTF-8 lead byte starts: how many continuation bytes follow, the code point bits
// the lead holds, and the range the first continuation byte must fall in. A needed count
// of 0 means the byte starts no sequence.
//
pub const Utf8Sequence = struct {
    needed: u64,
    point: u32,
    lower: u32,
    upper: u32,
};

//
// Returns the sequence lead byte `lead` starts, or a needed count of 0 when it starts
// none, as the Encoding Standard's UTF-8 decoder reads it.
//
pub fn utf8_sequence(lead: u32) Utf8Sequence {
    assert(lead >= 0x80 and lead <= 0xff);
    if (lead >= 0xc2 and lead <= 0xdf) {
        return .{ .needed = 1, .point = lead & 0x1f, .lower = 0x80, .upper = 0xbf };
    }
    if (lead >= 0xe0 and lead <= 0xef) {
        var lower: u32 = 0x80;
        var upper: u32 = 0xbf;
        if (lead == 0xe0) {
            lower = 0xa0;
        }
        if (lead == 0xed) {
            upper = 0x9f;
        }
        return .{ .needed = 2, .point = lead & 0x0f, .lower = lower, .upper = upper };
    }
    if (lead >= 0xf0 and lead <= 0xf4) {
        var lower: u32 = 0x80;
        var upper: u32 = 0xbf;
        if (lead == 0xf0) {
            lower = 0x90;
        }
        if (lead == 0xf4) {
            upper = 0x8f;
        }
        return .{ .needed = 3, .point = lead & 0x07, .lower = lower, .upper = upper };
    }
    return .{ .needed = 0, .point = 0, .lower = 0x80, .upper = 0xbf };
}

//
// What reading the continuation bytes of a UTF-8 sequence gave: whether they were all
// there and in range, the code point they make, how many were read before one was
// missing or out of range, and how many bytes a streamed decode keeps for more bytes.
//
pub const Continuation = struct {
    valid: bool,
    point: u32,
    seen: u64,
    pending: u64,
};

//
// Reads the continuation bytes of the sequence at `index` of `bytes`, as the Encoding
// Standard's decoder does: a byte out of its range ends the sequence ill-formed, and
// running out of bytes keeps the whole sequence pending when `stream` is set.
//
pub fn read_utf8_continuation(
    rt: *Runtime,
    bytes: Value,
    index: u64,
    sequence: Utf8Sequence,
    stream: bool,
) Thrown!Continuation {
    assert(sequence.needed >= 1 and sequence.needed <= 3);
    assert(value_module.is_object(bytes));
    const length = try node_shared.array_length(rt, bytes);
    var point = sequence.point;
    var lower = sequence.lower;
    var upper = sequence.upper;
    var seen: u64 = 0;
    while (seen < sequence.needed) {
        const at = index + 1 + seen;
        if (at >= length) {
            if (stream) {
                return .{
                    .valid = false,
                    .point = point,
                    .seen = seen,
                    .pending = length - index,
                };
            }
            return .{ .valid = false, .point = point, .seen = seen, .pending = 0 };
        }
        const byte = try byte_at(rt, bytes, at);
        if (byte < lower or byte > upper) {
            return .{ .valid = false, .point = point, .seen = seen, .pending = 0 };
        }
        lower = 0x80;
        upper = 0xbf;
        point = (point << 6) | (byte & 0x3f);
        seen += 1;
    }
    return .{ .valid = true, .point = point, .seen = seen, .pending = 0 };
}

//
// Decodes UTF-16LE `bytes` into code points, a lone surrogate as U+FFFD, keeping an odd
// byte or a high surrogate at the end for more bytes when `stream` is set. Throws node's
// ERR_ENCODING_INVALID_ENCODED_DATA for a lone surrogate or an odd byte when `fatal` is
// set.
//
pub fn decode_utf16(
    rt: *Runtime,
    state: Value,
    bytes: Value,
    stream: bool,
    fatal: bool,
) Thrown!Decoded {
    assert(value_module.is_object(bytes));
    const points = node_shared.make_array(rt);
    const length = try node_shared.array_length(rt, bytes);
    var index: u64 = 0;
    while (index + 1 < length) {
        const unit = try utf16_unit_at(rt, bytes, index);
        if (unit >= 0xd800 and unit <= 0xdbff) {
            if (index + 3 < length) {
                const next = try utf16_unit_at(rt, bytes, index + 2);
                if (next >= 0xdc00 and next <= 0xdfff) {
                    const point = 0x10000 + ((unit - 0xd800) << 10) + (next - 0xdc00);
                    const value = value_module.from_number(@floatFromInt(point));
                    _ = try node_shared.array_push(rt, points, value);
                    index += 4;
                    continue;
                }
            } else if (stream) {
                return .{ .points = points, .pending = length - index };
            }
        }
        if (unit >= 0xd800 and unit <= 0xdfff) {
            if (fatal) {
                return throw_invalid_encoded_data(rt, state, "utf-16le");
            }
            _ = try node_shared.array_push(rt, points, value_module.from_number(0xfffd));
        } else {
            const value = value_module.from_number(@floatFromInt(unit));
            _ = try node_shared.array_push(rt, points, value);
        }
        index += 2;
    }
    if (index < length) {
        if (stream) {
            return .{ .points = points, .pending = length - index };
        }
        if (fatal) {
            return throw_invalid_encoded_data(rt, state, "utf-16le");
        }
        _ = try node_shared.array_push(rt, points, value_module.from_number(0xfffd));
    }
    return .{ .points = points, .pending = 0 };
}

//
// Reads the UTF-16LE unit at byte `index` of `bytes`.
//
pub fn utf16_unit_at(rt: *Runtime, bytes: Value, index: u64) Thrown!u32 {
    assert(value_module.is_object(bytes));
    const low = try byte_at(rt, bytes, index);
    const high = try byte_at(rt, bytes, index + 1);
    const unit = low | (high << 8);
    assert(unit <= 0xffff);
    return unit;
}

//
// Decodes windows-1252 `bytes` into code points, bytes 0x80 to 0x9f as the characters
// windows-1252 gives them.
//
pub fn decode_windows_1252(rt: *Runtime, bytes: Value) Thrown!Value {
    assert(value_module.is_object(bytes));
    const points = node_shared.make_array(rt);
    const length = try node_shared.array_length(rt, bytes);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const byte = try byte_at(rt, bytes, index);
        var point: u32 = byte;
        if (byte >= 0x80 and byte <= 0x9f) {
            point = windows_1252_high[byte - 0x80];
        }
        _ = try node_shared.array_push(rt, points, value_module.from_number(@floatFromInt(point)));
    }
    assert(value_module.is_object(points));
    return points;
}

//
// Throws node's ERR_ENCODING_INVALID_ENCODED_DATA for `encoding`, as a fatal decode does
// for ill-formed data.
//
pub fn throw_invalid_encoded_data(rt: *Runtime, state: Value, encoding: []const u8) Thrown {
    assert(encoding.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_ENCODING_INVALID_ENCODED_DATA");
    const name = node_shared.text_value(rt, encoding);
    return node_shared.throw_node_error(rt, constructor, &.{name});
}

//
// decode(input, options): the string of the bytes in `input` in the decoder's encoding,
// keeping an unfinished character for the next call when options.stream is set, and
// leaving out a leading byte order mark unless ignoreBOM is set. With no input it decodes
// no bytes, which ends a streamed decode.
//
pub fn decode(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try decoder_state_of(rt, state, call.this);
    const options = argument(call, 1);
    var stream = false;
    if (options != undefined_value and options != value_module.null_value) {
        const given = try node_shared.property(rt, options, "stream");
        stream = conversions.to_boolean(given);
    }
    const input = argument(call, 0);
    var bytes = try make_uint8_array(rt, 0);
    if (input != undefined_value) {
        bytes = try bytes_of(rt, state, input);
    }
    const pending = try node_shared.property(rt, held, "pending");
    const pending_length = try node_shared.array_length(rt, pending);
    if (pending_length > 0) {
        bytes = try join_bytes(rt, pending, bytes);
    }
    const encoding = try node_shared.property(rt, held, "encoding");
    const fatal_value = try node_shared.property(rt, held, "fatal");
    const fatal = conversions.to_boolean(fatal_value);
    var decoded: Decoded = undefined;
    if (string.equals_latin1(rt, encoding, "windows-1252")) {
        decoded = .{ .points = try decode_windows_1252(rt, bytes), .pending = 0 };
    } else if (string.equals_latin1(rt, encoding, "utf-8")) {
        decoded = try decode_utf8(rt, state, bytes, stream, fatal);
    } else {
        decoded = try decode_utf16(rt, state, bytes, stream, fatal);
    }
    const byte_length = try node_shared.array_length(rt, bytes);
    const kept = try slice_bytes(rt, bytes, byte_length - decoded.pending);
    try node_shared.set_property(rt, held, "pending", kept);
    try drop_byte_order_mark(rt, held, encoding, decoded.points);
    if (!stream) {
        try node_shared.set_property(rt, held, "bomSeen", value_module.false_value);
        try node_shared.set_property(rt, held, "pending", try make_uint8_array(rt, 0));
    }
    return string_of_points(rt, decoded.points);
}

//
// Joins two Uint8Arrays into one holding the bytes of both, as the JavaScript joined a
// streamed decode's pending bytes to the new input's.
//
pub fn join_bytes(rt: *Runtime, first: Value, second: Value) Thrown!Value {
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const first_length = try node_shared.array_length(rt, first);
    const second_length = try node_shared.array_length(rt, second);
    const joined = try make_uint8_array(rt, first_length + second_length);
    _ = try node_shared.call_method(rt, joined, "set", &.{first});
    const offset = value_module.from_number(@floatFromInt(first_length));
    _ = try node_shared.call_method(rt, joined, "set", &.{ second, offset });
    assert(value_module.is_object(joined));
    return joined;
}

//
// Returns the bytes of `bytes` from `start` to its end, as slice(start) gives, for the
// bytes a streamed decode keeps pending.
//
pub fn slice_bytes(rt: *Runtime, bytes: Value, start: u64) Thrown!Value {
    assert(value_module.is_object(bytes));
    const length = try node_shared.array_length(rt, bytes);
    assert(start <= length);
    const from = value_module.from_number(@floatFromInt(start));
    return node_shared.call_method(rt, bytes, "slice", &.{from});
}

//
// Leaves out a leading byte order mark from the code points a decode made, once per
// streamed decode and never for windows-1252 or when ignoreBOM is set, as the JavaScript
// did with its bomSeen flag.
//
pub fn drop_byte_order_mark(
    rt: *Runtime,
    held: Value,
    encoding: Value,
    points: Value,
) Thrown!void {
    assert(value_module.is_object(held));
    assert(value_module.is_object(points));
    const ignore = try node_shared.property(rt, held, "ignoreBOM");
    const seen = try node_shared.property(rt, held, "bomSeen");
    if (conversions.to_boolean(ignore) or conversions.to_boolean(seen)) {
        return;
    }
    if (try node_shared.array_length(rt, points) == 0) {
        return;
    }
    const first = try node_shared.array_at(rt, points, 0);
    const is_mark = value_module.to_number_unchecked(first) == 0xfeff;
    const is_windows = string.equals_latin1(rt, encoding, "windows-1252");
    if (is_mark and !is_windows) {
        _ = try node_shared.array_remove_at(rt, points, 0);
    }
    try node_shared.set_property(rt, held, "bomSeen", value_module.true_value);
}

//
// Returns the encoding of the TextDecoder `this` is.
//
pub fn decoder_encoding_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return decoder_field(rt, call, "encoding");
}

//
// Returns whether the TextDecoder `this` is throws on ill-formed data.
//
pub fn fatal_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return decoder_field(rt, call, "fatal");
}

//
// Returns whether the TextDecoder `this` is keeps a leading byte order mark.
//
pub fn ignore_bom_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return decoder_field(rt, call, "ignoreBOM");
}

//
// Returns field `name` of the state of the TextDecoder `this` is, for the getters that
// read one field each.
//
pub fn decoder_field(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const state = node_shared.state_of(call);
    const held = try decoder_state_of(rt, state, call.this);
    return node_shared.property(rt, held, name);
}

//
// Returns whether `unit` is ASCII whitespace, which a forgiving-base64 string may hold
// besides the alphabet.
//
pub fn is_ascii_whitespace(unit: u16) bool {
    return switch (unit) {
        0x09, 0x0a, 0x0c, 0x0d, 0x20 => true,
        else => false,
    };
}

//
// Makes the DOMException atob and btoa throw for a character they cannot take, an
// InvalidCharacterError with node's message.
//
pub fn invalid_character_error(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const dom_exception = try node_shared.state_get(rt, state, "DOMException");
    const message = node_shared.text_value(rt, "Invalid character");
    const name = node_shared.text_value(rt, "InvalidCharacterError");
    return node_shared.make_node_error(rt, dom_exception, &.{ message, name });
}

//
// btoa(input): the base64 of `input`, a string of bytes, as node's forgiving btoa gives
// it. A character above U+00FF throws an InvalidCharacterError, and no argument throws
// node's ERR_MISSING_ARGS.
//
pub fn btoa(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const name = node_shared.text_value(rt, "input");
        return node_shared.throw_node_error(rt, constructor, &.{name});
    }
    const text = try node_shared.to_string_value(rt, argument(call, 0));
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    const gpa = runtime_state.system_allocator(rt);
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(gpa);
    var index: u64 = 0;
    while (index < length) : (index += 3) {
        const word = try base64_word(rt, state, units, index, length);
        const count = @min(@as(u64, 3), length - index);
        append_base64_group(&result, gpa, word, count) catch {
            return throw_out_of_memory(rt);
        };
    }
    const encoded = string.string_from_latin1(rt, result.items);
    assert(value_module.is_string(encoded));
    return node_shared.finish_construct(made, encoded);
}

//
// Returns the three bytes at `index` of `units` as one word for btoa, the bytes past the
// end of the string as 0, throwing an InvalidCharacterError for a character above
// U+00FF, as the JavaScript checked each of the three codes.
//
pub fn base64_word(
    rt: *Runtime,
    state: Value,
    units: string.Units,
    index: u64,
    length: u64,
) Thrown!u32 {
    assert(index < length);
    assert(value_module.is_object(state));
    var codes = [_]u32{ 0, 0, 0 };
    var at: u64 = 0;
    while (at < 3) : (at += 1) {
        if (index + at < length) {
            codes[@intCast(at)] = string.unit_at(units, @intCast(index + at));
        } else if (index + at == length) {
            codes[@intCast(at)] = 0;
        }
        if (index + at < length and codes[@intCast(at)] > 0xff) {
            const error_value = try invalid_character_error(rt, state);
            return runtime_state.throw_value(rt, error_value);
        }
    }
    const count = @min(@as(u64, 3), length - index);
    var word: u32 = codes[0] << 16;
    if (count > 1) {
        word |= codes[1] << 8;
    }
    if (count > 2) {
        word |= codes[2];
    }
    assert(word <= 0xffffff);
    return word;
}

//
// Appends one group of four base64 characters for `word` to `result`, padding with `=`
// for the bytes a final short group of `count` bytes does not hold.
//
pub fn append_base64_group(
    result: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    word: u32,
    count: u64,
) std.mem.Allocator.Error!void {
    assert(count >= 1 and count <= 3);
    assert(word <= 0xffffff);
    try result.append(gpa, base64_alphabet[(word >> 18) & 63]);
    try result.append(gpa, base64_alphabet[(word >> 12) & 63]);
    if (count > 1) {
        try result.append(gpa, base64_alphabet[(word >> 6) & 63]);
    } else {
        try result.append(gpa, '=');
    }
    if (count > 2) {
        try result.append(gpa, base64_alphabet[word & 63]);
    } else {
        try result.append(gpa, '=');
    }
}

//
// atob(input): the string of bytes the base64 `input` holds, as node's forgiving atob
// reads it: ASCII whitespace is left out, padding may be missing, and anything else
// throws an InvalidCharacterError. No argument throws node's ERR_MISSING_ARGS.
//
pub fn atob(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const name = node_shared.text_value(rt, "input");
        return node_shared.throw_node_error(rt, constructor, &.{name});
    }
    const text = try node_shared.to_string_value(rt, argument(call, 0));
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    const gpa = runtime_state.system_allocator(rt);
    var values: std.ArrayList(u32) = .empty;
    defer values.deinit(gpa);
    const counts = try read_base64_values(rt, state, units, length, &values, gpa);
    try check_base64_counts(rt, state, counts);
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(gpa);
    var index: u64 = 0;
    while (index < values.items.len) : (index += 4) {
        const count = @min(@as(u64, 4), values.items.len - index);
        append_decoded_group(&result, gpa, values.items, index, count) catch {
            return throw_out_of_memory(rt);
        };
    }
    const decoded = string.string_from_latin1(rt, result.items);
    assert(value_module.is_string(decoded));
    return node_shared.finish_construct(made, decoded);
}

//
// How many characters a forgiving-base64 string held besides whitespace, and how many of
// them were padding.
//
pub const Base64Counts = struct {
    count: u64,
    equals: u64,
};

//
// Reads the base64 values of `units` into `values`, leaving out ASCII whitespace and
// padding, and returns the counts check_base64_counts judges. A character outside the
// alphabet, padding before the end, or a third padding character throws an
// InvalidCharacterError, as the JavaScript threw it while reading.
//
pub fn read_base64_values(
    rt: *Runtime,
    state: Value,
    units: string.Units,
    length: u64,
    values: *std.ArrayList(u32),
    gpa: std.mem.Allocator,
) Thrown!Base64Counts {
    assert(value_module.is_object(state));
    var count: u64 = 0;
    var equals: u64 = 0;
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, @intCast(index));
        if (is_ascii_whitespace(unit)) {
            continue;
        }
        count += 1;
        if (unit == '=') {
            equals += 1;
            if (equals > 2) {
                const error_value = try invalid_character_error(rt, state);
                return runtime_state.throw_value(rt, error_value);
            }
            continue;
        }
        const value = base64_value(unit);
        if (value == null or equals > 0) {
            const error_value = try invalid_character_error(rt, state);
            return runtime_state.throw_value(rt, error_value);
        }
        values.append(gpa, value.?) catch {
            return throw_out_of_memory(rt);
        };
    }
    assert(count >= equals);
    return .{ .count = count, .equals = equals };
}

//
// Returns the value of a base64 character, or null when `unit` is outside the alphabet.
//
pub fn base64_value(unit: u16) ?u32 {
    if (unit > 0x7f) {
        return null;
    }
    const byte: u8 = @intCast(unit);
    for (base64_alphabet, 0..) |known, index| {
        if (known == byte) {
            assert(index < 64);
            return @intCast(index);
        }
    }
    return null;
}

//
// Checks the counts of a forgiving-base64 string as the JavaScript did after reading it:
// padding in a final group of the wrong length throws an InvalidCharacterError, and a
// lone final character throws one with node's longer message.
//
pub fn check_base64_counts(rt: *Runtime, state: Value, counts: Base64Counts) Thrown!void {
    assert(counts.count >= counts.equals);
    assert(value_module.is_object(state));
    var remainder = counts.count % 4;
    if (remainder == 0) {
        remainder = (counts.count - counts.equals) % 4;
    } else if (counts.equals > 0) {
        const error_value = try invalid_character_error(rt, state);
        return runtime_state.throw_value(rt, error_value);
    }
    if (remainder == 1) {
        const dom_exception = try node_shared.state_get(rt, state, "DOMException");
        const message = node_shared.text_value(
            rt,
            "The string to be decoded is not correctly encoded.",
        );
        const name = node_shared.text_value(rt, "InvalidCharacterError");
        return node_shared.throw_node_error(rt, dom_exception, &.{ message, name });
    }
}

//
// Appends the bytes one group of `count` base64 values at `index` of `values` holds to
// `result`: three bytes for four values, fewer for a final short group.
//
pub fn append_decoded_group(
    result: *std.ArrayList(u8),
    gpa: std.mem.Allocator,
    values: []const u32,
    index: u64,
    count: u64,
) std.mem.Allocator.Error!void {
    assert(count >= 2 and count <= 4);
    assert(index + count <= values.len);
    var word: u32 = values[@intCast(index)] << 18;
    word |= values[@intCast(index + 1)] << 12;
    if (count > 2) {
        word |= values[@intCast(index + 2)] << 6;
    }
    if (count > 3) {
        word |= values[@intCast(index + 3)];
    }
    try result.append(gpa, @intCast((word >> 16) & 0xff));
    if (count > 2) {
        try result.append(gpa, @intCast((word >> 8) & 0xff));
    }
    if (count > 3) {
        try result.append(gpa, @intCast(word & 0xff));
    }
}

test {
    _ = @import("node-encoding.test.zig");
}
