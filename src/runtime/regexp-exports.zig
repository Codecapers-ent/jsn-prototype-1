//
// The runtime ABI functions for regular expressions (docs: runtime-abi.md): jsn_regexp_create
// makes the RegExp object of a regular expression literal.
//

const std = @import("std");
const exports = @import("exports.zig");
const regexp_builtins = @import("builtins/regexp.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

const result_of = runtime_state.result_of;

//
// The pattern and flags of a `/pattern/flags` literal's text.
//
pub const LiteralParts = struct {
    pattern: []const u8,
    flags: []const u8,
};

//
// Splits a literal's text at its last slash: the flags never hold one, the pattern may.
//
pub fn split_literal(text: []const u8) LiteralParts {
    assert(text.len >= 2 and text[0] == '/');
    const closing = std.mem.lastIndexOfScalar(u8, text, '/').?;
    assert(closing > 0);
    return .{ .pattern = text[1..closing], .flags = text[closing + 1 ..] };
}

pub export fn jsn_regexp_create(rt: *Runtime, source: u64, length: u64) callconv(.c) Value {
    return result_of(__regexp_create(rt, exports.bytes_of(source, length)));
}

//
// Makes the RegExp object of a literal's text (UTF-8), with RegExp.prototype as its prototype.
//
pub fn __regexp_create(rt: *Runtime, text: []const u8) Thrown!Value {
    const parts = split_literal(text);
    const pattern = string.string_from_wtf8(rt, parts.pattern);
    const flags = string.string_from_wtf8(rt, parts.flags);
    const prototype = runtime_state.intrinsic(rt, .regexp_prototype);
    return regexp_builtins.create_regexp(rt, prototype, pattern, flags);
}

test {
    _ = @import("regexp-exports.test.zig");
}
