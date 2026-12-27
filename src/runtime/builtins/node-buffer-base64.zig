//
// Implements atob and btoa as node gives them: lib/buffer.js's atob and btoa, which check
// for an argument, convert it with a template string and turn the binding's error codes
// into DOMExceptions, over the binding's _atob and _btoa of src/node_buffer.cc, which
// return the result or a negative code. node:internal/buffer-binding exports the two
// wrappers, node:buffer re-exports them and node:internal/globals/buffer defines the
// globals.
//
// _atob and _btoa are ports of node's Atob and Btoa in src/node_buffer.cc, over the
// simdutf port in simdutf.zig: maximal_binary_length_from_base64 and base64_to_binary for
// atob, convert_utf16_to_latin1, base64_length_from_binary and binary_to_base64 for btoa.
//
// docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const define = @import("define.zig");
const node_i18n = @import("node-i18n.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const simdutf = @import("simdutf.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;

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
// Btoa(input): the base64 of the string `input`, a one-byte string's bytes as they are and
// a two-byte string's by simdutf's convert_utf16_to_latin1, which gives 0, and so -1 here,
// when a unit is above 0xFF. node's first branch, for an external one-byte string, reads
// the bytes where the string keeps them; jsn has no external strings, and the second
// branch gives the same.
//
pub fn binding_btoa(rt: *Runtime, input: Value) BindingResult {
    assert(value_module.is_string(input));
    const units = string.units_of(rt, input);
    const gpa = runtime_state.system_allocator(rt);
    var stack_buf: []u8 = undefined;
    if (units.latin1) |narrow| {
        stack_buf = gpa.dupe(u8, narrow) catch out_of_memory(rt);
    } else {
        const value = units.utf16.?;
        stack_buf = gpa.alloc(u8, value.len) catch out_of_memory(rt);
        const out_len = simdutf.utf16_to_latin1_convert(value, stack_buf);
        if (out_len == 0) {
            gpa.free(stack_buf);
            return .{ .code = -1 };
        }
        stack_buf = stack_buf[0..out_len];
    }
    defer gpa.free(stack_buf);
    const expected_length = simdutf.base64_length_from_binary(stack_buf.len, simdutf.base64_default);
    const buffer = gpa.alloc(u8, expected_length) catch out_of_memory(rt);
    defer gpa.free(buffer);
    const written = simdutf.binary_to_base64(stack_buf, buffer, simdutf.base64_default);
    return .{ .text = string.string_from_latin1(rt, buffer[0..written]) };
}

//
// Atob(input): the bytes the forgiving-base64 string `input` holds, as a one-byte string,
// or -2 for an invalid character, -1 for a single character left over and -3 for any other
// simdutf error. As for btoa, an external one-byte string takes the same path as any other.
//
pub fn binding_atob(rt: *Runtime, input: Value) BindingResult {
    assert(value_module.is_string(input));
    const units = string.units_of(rt, input);
    const gpa = runtime_state.system_allocator(rt);
    var buffer: []u8 = undefined;
    var result: simdutf.Result = undefined;
    if (units.latin1) |data| {
        const expected_length = simdutf.maximal_binary_length_from_base64(u8, data);
        buffer = gpa.alloc(u8, expected_length) catch out_of_memory(rt);
        result = simdutf.base64_to_binary(u8, data, buffer, simdutf.base64_default, .loose);
    } else {
        const data = units.utf16.?;
        const expected_length = simdutf.maximal_binary_length_from_base64(u16, data);
        buffer = gpa.alloc(u8, expected_length) catch out_of_memory(rt);
        result = simdutf.base64_to_binary(u16, data, buffer, simdutf.base64_default, .loose);
    }
    defer gpa.free(buffer);
    if (result.error_code == .success) {
        return .{ .text = string.string_from_latin1(rt, buffer[0..result.count]) };
    }
    var error_code: i32 = -3;
    if (result.error_code == .invalid_base64_character) {
        error_code = -2;
    } else if (result.error_code == .base64_input_remainder) {
        error_code = -1;
    }
    return .{ .code = error_code };
}

//
// A MaybeStackBuffer that cannot grow ends node; so does running out of memory here.
//
fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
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
// is not correctly encoded.', and assert.fail for -3.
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
            if (code == -1) {
                return throw_invalid_character(rt, state, "The string to be decoded is not correctly encoded.");
            }
            assert(code == -3);
            // assert.fail('Unrecognized simdutf error') of internal/assert, which throws
            // ERR_INTERNAL_ASSERTION; node-errors.zig does not have that error yet, so it is
            // made here with errors.js's message.
            return node_i18n.throw_coded(rt, .@"error", "ERR_INTERNAL_ASSERTION", "Unrecognized simdutf error\nThis is caused by either a bug in Node.js or incorrect usage of Node.js internals.\nPlease open an issue with this stack trace at https://github.com/nodejs/node/issues\n");
        },
    }
}

test {
    _ = @import("node-buffer-base64.test.zig");
}
