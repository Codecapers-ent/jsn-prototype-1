//
// Built-in area: uint8-base64 (the ES2026 Uint8Array to and from base64 and hex proposal, as
// shipped in Node 26). Uint8Array.fromBase64, Uint8Array.fromHex and the Uint8Array.prototype
// methods toBase64, setFromBase64, toHex and setFromHex. typed-arrays.zig calls install while it
// makes the Uint8Array constructor, so the properties come after BYTES_PER_ELEMENT as in V8.
//
// The decoders are the spec's FromBase64 and FromHex over a string's UTF-16 or Latin-1 units,
// with a maximum output length for the setFrom forms. The error messages are V8's.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const intl = @import("intl.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_object = @import("../typed-array-object.zig");
const buffer_module = @import("../typed-array-buffer.zig");
const value_module = @import("../value.zig");
const typed_arrays = @import("typed-arrays.zig");

const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const TypedArrayObject = typed_array_object.TypedArrayObject;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// Defines the two statics on the Uint8Array constructor and the four methods on its prototype.
//
pub fn install(rt: *Runtime, constructor: Value, prototype: Value) void {
    _ = define.define_method(rt, constructor, "fromBase64", from_base64, 1);
    _ = define.define_method(rt, constructor, "fromHex", from_hex, 1);
    _ = define.define_method(rt, prototype, "toBase64", to_base64, 0);
    _ = define.define_method(rt, prototype, "setFromBase64", set_from_base64, 1);
    _ = define.define_method(rt, prototype, "toHex", to_hex, 0);
    _ = define.define_method(rt, prototype, "setFromHex", set_from_hex, 1);
}

//
// The alphabet option: the standard alphabet or the URL-safe one.
//
pub const Alphabet = enum { base64, base64url };

//
// The lastChunkHandling option of the decoders.
//
pub const LastChunk = enum { loose, strict, stop_before_partial };

//
// Why a decode stopped early. Each maps to one of V8's SyntaxError messages.
//
pub const DecodeError = enum { bad_character, single_character, nonzero_bits, bad_hex };

//
// What a decode read: the units consumed, the bytes made and the error that stopped it, if any.
//
pub const Decoded = struct {
    read: usize,
    error_kind: ?DecodeError,
};

const base64_digits = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const base64url_digits = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

//
// Appends the base64 text of `bytes` to `output`, with `=` padding unless `omit_padding`.
//
pub fn encode_base64(gpa: Allocator, output: *std.ArrayList(u8), bytes: []const u8, alphabet: Alphabet, omit_padding: bool) Allocator.Error!void {
    const digits = if (alphabet == .base64) base64_digits else base64url_digits;
    var index: usize = 0;
    while (index + 3 <= bytes.len) : (index += 3) {
        const triple = (@as(u32, bytes[index]) << 16) | (@as(u32, bytes[index + 1]) << 8) | bytes[index + 2];
        try output.appendSlice(gpa, &.{
            digits[(triple >> 18) & 63],
            digits[(triple >> 12) & 63],
            digits[(triple >> 6) & 63],
            digits[triple & 63],
        });
    }
    const rest = bytes.len - index;
    if (rest == 1) {
        const triple = @as(u32, bytes[index]) << 16;
        try output.appendSlice(gpa, &.{ digits[(triple >> 18) & 63], digits[(triple >> 12) & 63] });
        if (!omit_padding) try output.appendSlice(gpa, "==");
    } else if (rest == 2) {
        const triple = (@as(u32, bytes[index]) << 16) | (@as(u32, bytes[index + 1]) << 8);
        try output.appendSlice(gpa, &.{ digits[(triple >> 18) & 63], digits[(triple >> 12) & 63], digits[(triple >> 6) & 63] });
        if (!omit_padding) try output.append(gpa, '=');
    }
}

//
// Appends the lowercase hex text of `bytes` to `output`.
//
pub fn encode_hex(gpa: Allocator, output: *std.ArrayList(u8), bytes: []const u8) Allocator.Error!void {
    const digits = "0123456789abcdef";
    for (bytes) |byte| {
        try output.appendSlice(gpa, &.{ digits[byte >> 4], digits[byte & 15] });
    }
}

fn is_ascii_whitespace(unit: u16) bool {
    return unit == 0x09 or unit == 0x0A or unit == 0x0C or unit == 0x0D or unit == 0x20;
}

fn skip_whitespace(units: anytype, start: usize) usize {
    var index = start;
    while (index < units.len and is_ascii_whitespace(units[index])) index += 1;
    return index;
}

//
// The 6-bit value of a standard-alphabet digit, or null.
//
fn digit_value(unit: u16) ?u8 {
    return switch (unit) {
        'A'...'Z' => @intCast(unit - 'A'),
        'a'...'z' => @intCast(unit - 'a' + 26),
        '0'...'9' => @intCast(unit - '0' + 52),
        '+' => 62,
        '/' => 63,
        else => null,
    };
}

//
// DecodeBase64Chunk: the 1 to 3 bytes of a chunk of 2 to 4 digits in `bytes`, and how many there
// are, or null when `check_bits` is set and the unused low bits are not zero.
//
fn decode_chunk(chunk: []const u8, check_bits: bool, bytes: *[3]u8) ?usize {
    var bits: u32 = 0;
    for (0..4) |index| {
        bits = (bits << 6) | (if (index < chunk.len) chunk[index] else 0);
    }
    bytes.* = .{ @truncate(bits >> 16), @truncate(bits >> 8), @truncate(bits) };
    const count = chunk.len - 1;
    if (check_bits and bytes[count] != 0) return null;
    return count;
}

//
// FromBase64 as V8 runs it: decodes `units` (a slice of u8 or u16) into `output`, at most
// `max_length` bytes. Where the spec stops as soon as the output is full, V8 goes on reading:
// a chunk that does not fit ends the decode at the last whole chunk that did, but a bad
// character or a bad last chunk before that point is still an error. A decode that stops on an
// error keeps the bytes of the whole chunks before it.
//
pub fn decode_base64(
    gpa: Allocator,
    output: *std.ArrayList(u8),
    units: anytype,
    alphabet: Alphabet,
    last_chunk: LastChunk,
    max_length: usize,
) Allocator.Error!Decoded {
    if (max_length == 0) return .{ .read = 0, .error_kind = null };
    var read: usize = 0;
    var chunk: [4]u8 = undefined;
    var chunk_length: usize = 0;
    var index: usize = 0;
    var bytes: [3]u8 = undefined;
    const length = units.len;
    while (true) {
        index = skip_whitespace(units, index);
        if (index == length) {
            if (chunk_length > 0) {
                if (last_chunk == .stop_before_partial) return .{ .read = read, .error_kind = null };
                if (last_chunk == .strict or chunk_length == 1) return .{ .read = read, .error_kind = .single_character };
                const count = decode_chunk(chunk[0..chunk_length], false, &bytes).?;
                if (max_length - output.items.len < count) return .{ .read = read, .error_kind = null };
                try output.appendSlice(gpa, bytes[0..count]);
            }
            return .{ .read = length, .error_kind = null };
        }
        var unit = units[index];
        index += 1;
        if (unit == '=') {
            if (chunk_length < 2) return .{ .read = read, .error_kind = .bad_character };
            index = skip_whitespace(units, index);
            if (chunk_length == 2) {
                if (index == length) {
                    return switch (last_chunk) {
                        .stop_before_partial => .{ .read = read, .error_kind = null },
                        .strict => .{ .read = read, .error_kind = .single_character },
                        .loose => .{ .read = read, .error_kind = .bad_character },
                    };
                }
                if (units[index] == '=') index = skip_whitespace(units, index + 1);
            }
            if (index < length) return .{ .read = read, .error_kind = .bad_character };
            const count = decode_chunk(chunk[0..chunk_length], last_chunk == .strict, &bytes) orelse
                return .{ .read = read, .error_kind = .nonzero_bits };
            if (max_length - output.items.len < count) return .{ .read = read, .error_kind = null };
            try output.appendSlice(gpa, bytes[0..count]);
            return .{ .read = length, .error_kind = null };
        }
        if (alphabet == .base64url) {
            if (unit == '+' or unit == '/') return .{ .read = read, .error_kind = .bad_character };
            if (unit == '-') unit = '+';
            if (unit == '_') unit = '/';
        }
        chunk[chunk_length] = digit_value(unit) orelse return .{ .read = read, .error_kind = .bad_character };
        chunk_length += 1;
        if (chunk_length == 4) {
            if (max_length - output.items.len < 3) return .{ .read = read, .error_kind = null };
            _ = decode_chunk(chunk[0..4], false, &bytes);
            try output.appendSlice(gpa, &bytes);
            chunk_length = 0;
            read = index;
        }
    }
}

fn hex_value(unit: u16) ?u8 {
    return switch (unit) {
        '0'...'9' => @intCast(unit - '0'),
        'a'...'f' => @intCast(unit - 'a' + 10),
        'A'...'F' => @intCast(unit - 'A' + 10),
        else => null,
    };
}

//
// FromHex: decodes `units` into `output`, at most `max_length` bytes. An odd length is an error
// before anything is read.
//
pub fn decode_hex(gpa: Allocator, output: *std.ArrayList(u8), units: anytype, max_length: usize) Allocator.Error!Decoded {
    if (units.len % 2 != 0) return .{ .read = 0, .error_kind = .bad_hex };
    var read: usize = 0;
    while (read < units.len and output.items.len < max_length) {
        const high = hex_value(units[read]) orelse return .{ .read = read, .error_kind = .bad_hex };
        const low = hex_value(units[read + 1]) orelse return .{ .read = read, .error_kind = .bad_hex };
        try output.append(gpa, (high << 4) | low);
        read += 2;
    }
    return .{ .read = read, .error_kind = null };
}

//
// ValidateUint8Array: `this` as a Uint8Array, else V8's TypeError naming `method`.
//
fn validate_uint8_array(rt: *Runtime, this: Value, comptime method: []const u8) Thrown!*TypedArrayObject {
    if (value_module.is_object(this) and object_layout.class_of(this) == .typed_array) {
        const typed_array = typed_array_object.typed_array_of(this);
        if (typed_array_object.element_type_of(typed_array) == .uint8) return typed_array;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Method Uint8Array.prototype." ++ method ++ " called on incompatible receiver ");
    if (value_module.is_object(this) and object_layout.class_of(this) == .typed_array) {
        // V8 names a typed array of another element type "undefined" here.
        errors.append_text(rt, &message, "undefined");
    } else {
        errors.append_plain_value(rt, &message, this);
    }
    return errors.throw_built(rt, .type_error, &message);
}

//
// The bytes a Uint8Array views, else V8's TypeError when it is detached or out of bounds.
//
fn bytes_of_view(rt: *Runtime, typed_array: *TypedArrayObject, comptime method: []const u8) Thrown![]u8 {
    if (typed_array_object.is_out_of_bounds(typed_array)) {
        return errors.throw_type_error(rt, "Cannot perform Uint8Array.prototype." ++ method ++ " on a detached or out-of-bounds ArrayBuffer");
    }
    const all = buffer_module.bytes_of(typed_array_object.viewed_buffer(typed_array));
    const offset: usize = @intCast(typed_array_object.byte_offset_of(typed_array));
    const length: usize = @intCast(typed_array_object.byte_length_of(typed_array));
    return all[offset .. offset + length];
}

//
// Reads a string option with two or three allowed values; undefined gives the first. Anything
// else is V8's TypeError "invalid option <value>".
//
fn get_enum_option(rt: *Runtime, options: Value, comptime name: []const u8, comptime E: type, comptime names: []const []const u8) Thrown!E {
    const raw = try object.get(rt, options, define.key_of(rt, name), options);
    if (raw == undefined_value) return @enumFromInt(0);
    if (value_module.is_string(raw)) {
        for (names, 0..) |entry, index| {
            if (string.equals_latin1(rt, raw, entry)) return @enumFromInt(index);
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "invalid option ");
    errors.append_plain_value(rt, &message, raw);
    return errors.throw_built(rt, .type_error, &message);
}

fn get_alphabet(rt: *Runtime, options: Value) Thrown!Alphabet {
    return get_enum_option(rt, options, "alphabet", Alphabet, &.{ "base64", "base64url" });
}

fn get_last_chunk(rt: *Runtime, options: Value) Thrown!LastChunk {
    return get_enum_option(rt, options, "lastChunkHandling", LastChunk, &.{ "loose", "strict", "stop-before-partial" });
}

fn require_string(rt: *Runtime, input: Value) Thrown!void {
    if (!value_module.is_string(input)) {
        return errors.throw_type_error(rt, "input argument must be a string");
    }
}

fn throw_decode_error(rt: *Runtime, kind: DecodeError) Thrown {
    const message = switch (kind) {
        .bad_character => "Found a character that cannot be part of a valid base64 string.",
        .single_character => "The base64 input terminates with a single character, excluding padding (=).",
        .nonzero_bits => "The base64 input terminates with non-zero padding bits.",
        .bad_hex => "Input string must contain hex characters in even length",
    };
    return errors.throw_syntax_error(rt, message);
}

fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Decodes a string value as hex, or else as base64, into `output`.
//
fn decode_value(
    rt: *Runtime,
    output: *std.ArrayList(u8),
    input: Value,
    hex: bool,
    alphabet: Alphabet,
    last_chunk: LastChunk,
    max_length: usize,
) Decoded {
    const gpa = runtime_state.system_allocator(rt);
    const units = string.units_of(rt, input);
    const result = if (units.latin1) |bytes|
        (if (hex) decode_hex(gpa, output, bytes, max_length) else decode_base64(gpa, output, bytes, alphabet, last_chunk, max_length))
    else
        (if (hex) decode_hex(gpa, output, units.utf16.?, max_length) else decode_base64(gpa, output, units.utf16.?, alphabet, last_chunk, max_length));
    return result catch out_of_memory(rt);
}

//
// A new Uint8Array (never a subclass) holding `bytes`.
//
fn uint8_array_of(rt: *Runtime, bytes: []const u8) Thrown!Value {
    const prototype = runtime_state.intrinsic(rt, typed_arrays.prototype_intrinsic(.uint8));
    const made = try typed_arrays.allocate_typed_array(rt, prototype, .uint8, bytes.len);
    const typed_array = typed_array_object.typed_array_of(made);
    @memcpy(buffer_module.bytes_of(typed_array_object.viewed_buffer(typed_array))[0..bytes.len], bytes);
    return made;
}

//
// The { read, written } result of the setFrom methods.
//
fn read_written(rt: *Runtime, read: usize, written: usize) Thrown!Value {
    const result = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "read"), value_module.from_number(@floatFromInt(read)));
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "written"), value_module.from_number(@floatFromInt(written)));
    return result;
}

//
// Uint8Array.fromBase64(string, options).
//
pub fn from_base64(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const input = argument(call, 0);
    try require_string(rt, input);
    const options = try intl.get_options_object(rt, argument(call, 1));
    const alphabet = try get_alphabet(rt, options);
    const last_chunk = try get_last_chunk(rt, options);
    const gpa = runtime_state.system_allocator(rt);
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(gpa);
    const result = decode_value(rt, &output, input, false, alphabet, last_chunk, std.math.maxInt(usize));
    if (result.error_kind) |kind| return throw_decode_error(rt, kind);
    return uint8_array_of(rt, output.items);
}

//
// Uint8Array.fromHex(string).
//
pub fn from_hex(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const input = argument(call, 0);
    try require_string(rt, input);
    const gpa = runtime_state.system_allocator(rt);
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(gpa);
    const result = decode_value(rt, &output, input, true, .base64, .loose, std.math.maxInt(usize));
    if (result.error_kind) |kind| return throw_decode_error(rt, kind);
    return uint8_array_of(rt, output.items);
}

//
// Uint8Array.prototype.toBase64(options).
//
pub fn to_base64(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate_uint8_array(rt, call.this, "toBase64");
    const options = try intl.get_options_object(rt, argument(call, 0));
    const alphabet = try get_alphabet(rt, options);
    const omit_padding = conversions.to_boolean(try object.get(rt, options, define.key_of(rt, "omitPadding"), options));
    const bytes = try bytes_of_view(rt, typed_array, "toBase64");
    const gpa = runtime_state.system_allocator(rt);
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(gpa);
    encode_base64(gpa, &output, bytes, alphabet, omit_padding) catch out_of_memory(rt);
    return string.string_from_latin1(rt, output.items);
}

//
// Uint8Array.prototype.toHex().
//
pub fn to_hex(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate_uint8_array(rt, call.this, "toHex");
    const bytes = try bytes_of_view(rt, typed_array, "toHex");
    const gpa = runtime_state.system_allocator(rt);
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(gpa);
    encode_hex(gpa, &output, bytes) catch out_of_memory(rt);
    return string.string_from_latin1(rt, output.items);
}

//
// Uint8Array.prototype.setFromBase64(string, options): writes the bytes it decodes, even those
// before an error, and returns { read, written }.
//
pub fn set_from_base64(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate_uint8_array(rt, call.this, "setFromBase64");
    const input = argument(call, 0);
    try require_string(rt, input);
    const options = try intl.get_options_object(rt, argument(call, 1));
    const alphabet = try get_alphabet(rt, options);
    const last_chunk = try get_last_chunk(rt, options);
    const target = try bytes_of_view(rt, typed_array, "setFromBase64");
    const gpa = runtime_state.system_allocator(rt);
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(gpa);
    const result = decode_value(rt, &output, input, false, alphabet, last_chunk, target.len);
    @memcpy(target[0..output.items.len], output.items);
    if (result.error_kind) |kind| return throw_decode_error(rt, kind);
    return read_written(rt, result.read, output.items.len);
}

//
// Uint8Array.prototype.setFromHex(string): as setFromBase64, for hex.
//
pub fn set_from_hex(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const typed_array = try validate_uint8_array(rt, call.this, "setFromHex");
    const input = argument(call, 0);
    try require_string(rt, input);
    const target = try bytes_of_view(rt, typed_array, "setFromHex");
    const gpa = runtime_state.system_allocator(rt);
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(gpa);
    const result = decode_value(rt, &output, input, true, .base64, .loose, target.len);
    @memcpy(target[0..output.items.len], output.items);
    if (result.error_kind) |kind| return throw_decode_error(rt, kind);
    return read_written(rt, result.read, output.items.len);
}

test {
    _ = @import("uint8-base64.test.zig");
}
