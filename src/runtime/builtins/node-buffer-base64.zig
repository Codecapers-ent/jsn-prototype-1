//
// Implements atob and btoa as node gives them: lib/buffer.js's atob and btoa, which check
// for an argument, convert it with a template string and turn the binding's error codes
// into DOMExceptions, over the binding's _atob and _btoa of src/node_buffer.cc, which
// return the result or a negative code. node:internal/buffer-binding exports the two
// wrappers, node:buffer re-exports them and node:internal/globals/buffer defines the
// globals.
//
// _atob and _btoa call simdutf's base64_to_binary and binary_to_base64. They are written
// here to give what simdutf gives, the WHATWG forgiving-base64 decode and the standard
// encode, and porting simdutf's own code is still to do, as docs/faithful-port-audit.md
// lists.
//
// docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const define = @import("define.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;

//
// The base64 alphabet btoa writes and atob reads.
//
pub const base64_alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

//
// What _atob and _btoa return: the string, or one of node's negative codes, -1 for a
// single character left over (atob) or a character above U+00FF (btoa), -2 for an invalid
// character.
//
pub const BindingResult = union(enum) {
    text: Value,
    code: i32,
};

//
// _btoa(input): the base64 of the string `input`, whose units are bytes, or -1 when a unit
// is above U+00FF, as convert_utf16_to_latin1 then fails.
//
pub fn binding_btoa(rt: *Runtime, input: Value) BindingResult {
    assert(value_module.is_string(input));
    const units = string.units_of(rt, input);
    const length = string.units_length(units);
    const gpa = runtime_state.system_allocator(rt);
    var bytes = gpa.alloc(u8, length) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(bytes);
    for (0..length) |at| {
        const unit = string.unit_at(units, at);
        if (unit > 0xff) {
            return .{ .code = -1 };
        }
        bytes[at] = @intCast(unit);
    }
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(gpa);
    var index: usize = 0;
    while (index < length) : (index += 3) {
        const count = @min(@as(usize, 3), length - index);
        var word: u32 = @as(u32, bytes[index]) << 16;
        if (count > 1) {
            word |= @as(u32, bytes[index + 1]) << 8;
        }
        if (count > 2) {
            word |= bytes[index + 2];
        }
        append_base64_group(&result, gpa, word, count) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    return .{ .text = string.string_from_latin1(rt, result.items) };
}

//
// Appends one group of four base64 characters for `word` to `result`, padding with `=`
// for the bytes a final short group of `count` bytes does not hold.
//
pub fn append_base64_group(result: *std.ArrayList(u8), gpa: std.mem.Allocator, word: u32, count: usize) std.mem.Allocator.Error!void {
    assert(count >= 1 and count <= 3);
    assert(word <= 0xffffff);
    try result.append(gpa, base64_alphabet[(word >> 18) & 63]);
    try result.append(gpa, base64_alphabet[(word >> 12) & 63]);
    try result.append(gpa, if (count > 1) base64_alphabet[(word >> 6) & 63] else '=');
    try result.append(gpa, if (count > 2) base64_alphabet[word & 63] else '=');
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
// Returns the value of a base64 character, or null when `unit` is outside the alphabet.
//
pub fn base64_value(unit: u16) ?u32 {
    if (unit > 0x7f) {
        return null;
    }
    const byte: u8 = @intCast(unit);
    if (std.mem.indexOfScalar(u8, base64_alphabet, byte)) |at| {
        return @intCast(at);
    }
    return null;
}

//
// _atob(input): the string of bytes the forgiving-base64 string `input` holds, leaving out
// ASCII whitespace, or -2 for a character outside the alphabet or padding in the wrong
// place, and -1 for a single character left over at the end.
//
pub fn binding_atob(rt: *Runtime, input: Value) BindingResult {
    assert(value_module.is_string(input));
    const units = string.units_of(rt, input);
    const length = string.units_length(units);
    const gpa = runtime_state.system_allocator(rt);
    var values: std.ArrayList(u32) = .empty;
    defer values.deinit(gpa);
    var count: usize = 0;
    var equals: usize = 0;
    for (0..length) |index| {
        const unit = string.unit_at(units, index);
        if (is_ascii_whitespace(unit)) {
            continue;
        }
        count += 1;
        if (unit == '=') {
            equals += 1;
            if (equals > 2) {
                return .{ .code = -2 };
            }
            continue;
        }
        const value = base64_value(unit);
        if (value == null or equals > 0) {
            return .{ .code = -2 };
        }
        values.append(gpa, value.?) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    var remainder = count % 4;
    if (remainder == 0) {
        remainder = (count - equals) % 4;
    } else if (equals > 0) {
        return .{ .code = -2 };
    }
    if (remainder == 1) {
        return .{ .code = -1 };
    }
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(gpa);
    var index: usize = 0;
    while (index < values.items.len) : (index += 4) {
        const group = @min(@as(usize, 4), values.items.len - index);
        append_decoded_group(&result, gpa, values.items, index, group) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    return .{ .text = string.string_from_latin1(rt, result.items) };
}

//
// Appends the bytes one group of `count` base64 values at `index` of `values` holds to
// `result`: three bytes for four values, fewer for a final short group.
//
pub fn append_decoded_group(result: *std.ArrayList(u8), gpa: std.mem.Allocator, values: []const u32, index: usize, count: usize) std.mem.Allocator.Error!void {
    assert(count >= 2 and count <= 4);
    assert(index + count <= values.len);
    var word: u32 = values[index] << 18;
    word |= values[index + 1] << 12;
    if (count > 2) {
        word |= values[index + 2] << 6;
    }
    if (count > 3) {
        word |= values[index + 3];
    }
    try result.append(gpa, @intCast((word >> 16) & 0xff));
    if (count > 2) {
        try result.append(gpa, @intCast((word >> 8) & 0xff));
    }
    if (count > 3) {
        try result.append(gpa, @intCast(word & 0xff));
    }
}

//
// Throws lazyDOMException(message, 'InvalidCharacterError'), with the lazyDOMException
// the shared state holds.
//
pub fn throw_invalid_character(rt: *Runtime, state: Value, message: []const u8) Thrown {
    const lazy = try node_shared.state_get(rt, state, "lazyDOMException");
    const made = try @import("../function.zig").call(rt, lazy, value_module.undefined_value, &.{
        node_shared.text_value(rt, message),
        node_shared.text_value(rt, "InvalidCharacterError"),
    });
    return runtime_state.throw_value(rt, made);
}

//
// Throws ERR_MISSING_ARGS('input'), with the constructor the shared state holds.
//
pub fn throw_missing_input(rt: *Runtime, state: Value) Thrown {
    const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
    return node_shared.throw_node_error(rt, constructor, &.{node_shared.text_value(rt, "input")});
}

//
// btoa(input): ERR_MISSING_ARGS with no argument, and otherwise _btoa(`${input}`), with an
// InvalidCharacterError for -1.
//
pub fn btoa_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        return throw_missing_input(rt, state);
    }
    const text = try node_shared.to_string_value(rt, argument(call, 0));
    switch (binding_btoa(rt, text)) {
        .text => |result| return node_shared.finish_construct(made, result),
        .code => |code| {
            assert(code == -1);
            return throw_invalid_character(rt, state, "Invalid character");
        },
    }
}

//
// atob(input): ERR_MISSING_ARGS with no argument, and otherwise _atob(`${input}`), with an
// InvalidCharacterError for -2, 'Invalid character', and for -1, 'The string to be decoded
// is not correctly encoded.'.
//
pub fn atob_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        return throw_missing_input(rt, state);
    }
    const text = try node_shared.to_string_value(rt, argument(call, 0));
    switch (binding_atob(rt, text)) {
        .text => |result| return node_shared.finish_construct(made, result),
        .code => |code| {
            if (code == -2) {
                return throw_invalid_character(rt, state, "Invalid character");
            }
            assert(code == -1);
            return throw_invalid_character(rt, state, "The string to be decoded is not correctly encoded.");
        },
    }
}

test {
    _ = @import("node-buffer-base64.test.zig");
}
