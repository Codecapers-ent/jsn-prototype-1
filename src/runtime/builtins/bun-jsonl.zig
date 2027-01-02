//
// Implements Bun.JSONL: parse and parseChunk, a port of jsFunctionJSONLParse and
// jsFunctionJSONLParseChunk in src/jsc/bindings/BunObject.cpp of Bun 1.4.5 and of the loop that
// reads one value from each line, LiteralParser::tryStreamingParse, in the WebKit it is built with.
// The values themselves are read by the runtime's JSON parser (json.zig).
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const json = @import("json.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;

//
// How reading the values ended: at the end of the text, in the middle of a value that more text may
// complete, or at an error.
//
pub const Status = enum { complete, need_more_data, failed };

//
// How much of the text the values read take, and how reading ended.
//
pub const Result = struct {
    consumed: usize,
    status: Status,
};

//
// The message of the error for a malformed line.
//
pub const parse_message = "Failed to parse JSONL";

//
// Defines Bun.JSONL, an object with parse and parseChunk, on `bun`.
//
pub fn define_jsonl(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const jsonl = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, jsonl, "parse", parse, 1, state, true);
    _ = node_shared.define_method_on(rt, jsonl, "parseChunk", parse_chunk, 1, state, true);
    define.define_string_tag(rt, jsonl, "JSONL");
    node_modules.define_enumerable(rt, bun, "JSONL", jsonl);
}

//
// Reads one JSON value from each line of `text` into the array `values`
// (LiteralParser::tryStreamingParse). Only an error that is not a syntax error is thrown.
//
pub fn read_values(rt: *Runtime, text: Value, values: Value) Thrown!Result {
    const units = string.units_of(rt, text);
    var parser: json.Parser = .{
        .rt = rt,
        .units = units,
        .length = string.units_length(units),
        .position = 0,
        .buffer = .empty,
        .text = text,
    };
    defer parser.buffer.deinit(runtime_state.system_allocator(rt));
    var consumed: usize = 0;
    json.skip_white_space(&parser);
    while (parser.position < parser.length) {
        const value = json.parse_value(&parser) catch |thrown| {
            if (!take_syntax_error(rt)) {
                return thrown;
            }
            var status: Status = .failed;
            if (parser.position >= parser.length) {
                status = .need_more_data;
            }
            return .{ .consumed = consumed, .status = status };
        };
        array.append(rt, values, value);
        consumed = parser.position;
        const line_start = end_of_line(&parser) orelse {
            return .{ .consumed = consumed, .status = .failed };
        };
        parser.position = line_start;
        json.skip_white_space(&parser);
    }
    return .{ .consumed = consumed, .status = .complete };
}

//
// Returns where the line after the value just read starts, or the end of the text, or null when
// something other than white space follows the value on its line.
//
pub fn end_of_line(parser: *const json.Parser) ?usize {
    for (parser.position..parser.length) |index| {
        const unit = string.unit_at(parser.units, index);
        if (unit == '\n') {
            return index + 1;
        }
        if (!json.is_json_white_space(unit)) {
            return null;
        }
    }
    return parser.length;
}

//
// Takes the exception being thrown when it is a SyntaxError, and returns whether it was.
//
pub fn take_syntax_error(rt: *Runtime) bool {
    const thrown = rt.pending_exception;
    if (!value_module.is_object(thrown)) {
        return false;
    }
    const prototype = object.get_prototype_of(rt, thrown) catch return false;
    if (prototype != runtime_state.intrinsic(rt, .syntax_error_prototype)) {
        return false;
    }
    rt.pending_exception = value_module.undefined_value;
    return true;
}

//
// Returns the bytes of a TypedArray argument, throwing when its buffer is detached, or null for
// any other value.
//
pub fn bytes_argument(rt: *Runtime, value: Value) Thrown!?[]const u8 {
    if (!node_encoding_util.is_typed_array(value)) {
        return null;
    }
    const buffer = try node_shared.property(rt, value, "buffer");
    if (try is_property_true(rt, buffer, "detached")) {
        return errors.throw_type_error(rt, "ArrayBuffer is detached");
    }
    return node_encoding_util.view_bytes(value);
}

//
// Returns whether the property `name` of `target` is true.
//
pub fn is_property_true(rt: *Runtime, target: Value, name: []const u8) Thrown!bool {
    return conversions.to_boolean(try node_shared.property(rt, target, name));
}

//
// Returns how many bytes the byte order mark at the start of `bytes` takes.
//
pub fn byte_order_mark_length(bytes: []const u8) usize {
    if (std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) {
        return 3;
    }
    return 0;
}

//
// Bun.JSONL.parse(input): an array of the value of each line. Values before an error are returned
// without it, and an error before the first value is a SyntaxError.
//
pub fn parse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const input = argument(call, 0);
    if (value_module.is_nullish(input)) {
        return errors.throw_type_error(rt, "JSONL.parse requires a string argument");
    }
    var text = input;
    if (try bytes_argument(rt, input)) |bytes| {
        text = string.string_from_wtf8(rt, bytes[byte_order_mark_length(bytes)..]);
    } else {
        text = try conversions.to_string(rt, input);
    }
    const values = array.create_array(rt, 0);
    const result = try read_values(rt, text, values);
    if (result.status == .failed and array.length_of(values) == 0) {
        return errors.throw_syntax_error(rt, parse_message);
    }
    return values;
}

//
// The part of the input parseChunk reads, from `start` to `end`.
//
pub const Offsets = struct {
    start: usize,
    end: usize,
};

//
// Reads the start and end arguments of parseChunk, held to the length of the input.
//
pub fn read_offsets(call: *const NativeCall, length: usize) Offsets {
    const limit: f64 = @floatFromInt(length);
    var start: usize = 0;
    var end = length;
    const start_argument = argument(call, 1);
    if (value_module.is_number(start_argument)) {
        const number = value_module.to_number_unchecked(start_argument);
        if (number > 0) {
            start = @intFromFloat(@min(number, limit));
        }
    }
    const end_argument = argument(call, 2);
    if (value_module.is_number(end_argument)) {
        const number = value_module.to_number_unchecked(end_argument);
        if (number >= 0) {
            end = @intFromFloat(@min(number, limit));
        }
    }
    return .{ .start = @min(start, end), .end = end };
}

//
// Returns how many UTF-8 bytes the first `count` units of a string take.
//
pub fn utf8_length(rt: *Runtime, text: Value, count: usize) usize {
    std.debug.assert(count <= string.length_of(text));
    const gpa = node_url.allocator_of(rt);
    const prefix = string.substring(rt, text, 0, @intCast(count));
    const bytes = node_url.utf8_of_string(rt, prefix);
    defer gpa.free(bytes);
    return bytes.len;
}

//
// Bun.JSONL.parseChunk(input, start, end): the values of the lines that are complete, how far they
// reach in the input, in bytes for a TypedArray and in units for a string, whether the input is
// done and the error that stopped it.
//
pub fn parse_chunk(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const input = argument(call, 0);
    if (value_module.is_nullish(input)) {
        return errors.throw_type_error(rt, "JSONL.parseChunk requires a string argument");
    }
    const values = array.create_array(rt, 0);
    var result: Result = .{ .consumed = 0, .status = .complete };
    var read: usize = 0;
    if (try bytes_argument(rt, input)) |bytes| {
        const offsets = read_offsets(call, bytes.len);
        var start = offsets.start;
        if (start == 0) {
            start = byte_order_mark_length(bytes[0..offsets.end]);
        }
        const text = string.string_from_wtf8(rt, bytes[start..offsets.end]);
        result = try read_values(rt, text, values);
        read = start + utf8_length(rt, text, result.consumed);
    } else {
        const whole = try conversions.to_string(rt, input);
        const offsets = read_offsets(call, string.length_of(whole));
        const text = string.substring(rt, whole, @intCast(offsets.start), @intCast(offsets.end));
        result = try read_values(rt, text, values);
        read = offsets.start + result.consumed;
    }
    var failure = value_module.null_value;
    if (result.status == .failed) {
        failure = errors.create_error(rt, .syntax_error, parse_message);
    }
    const made = object.create_plain_object(rt);
    const read_value = value_module.from_number(@floatFromInt(read));
    const is_done = value_module.from_boolean(result.status == .complete);
    node_modules.define_enumerable(rt, made, "values", values);
    node_modules.define_enumerable(rt, made, "read", read_value);
    node_modules.define_enumerable(rt, made, "done", is_done);
    node_modules.define_enumerable(rt, made, "error", failure);
    return made;
}

test {
    _ = @import("bun-jsonl.test.zig");
}
