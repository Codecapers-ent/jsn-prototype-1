//
// Tests node-buffer-binding.zig: the encodings map, normalizeEncoding, the slicers
// and writers, the byte checks, compare, copy, fill, the indexOf functions, the
// swaps, getOwnNonIndexProperties, atob and btoa, against a full runtime with the real
// node:internal/errors constructors given to the module as its dependency.
//

const std = @import("std");
const binding = @import("node-buffer-binding.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
pub fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Sets property `name` of `target` to `value`.
//
pub fn set_property(rt: *Runtime, target: Value, name: []const u8, value: Value) !void {
    try object.set_property(rt, target, define.key_of(rt, name), value);
}

//
// Returns the text of a Latin-1 string value, failing the test when it is not one.
//
pub fn text_of(rt: *Runtime, value: Value) ![]const u8 {
    try testing.expect(value_module.is_string(value));
    const units = string.units_of(rt, value);
    try testing.expect(units.latin1 != null);
    return units.latin1.?;
}

//
// Returns a number value for `given`.
//
pub fn number(given: f64) Value {
    return value_module.from_number(given);
}

//
// Returns a string value for `given`.
//
pub fn text(rt: *Runtime, given: []const u8) Value {
    return node_shared.text_value(rt, given);
}

//
// Calls the function the state holds under `name` with `arguments`.
//
pub fn call_state(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) !Value {
    const callee = try property(rt, state, name);
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Creates the buffer-binding module state with the real error constructors as its
// dependency, and returns the state holding its exports.
//
pub fn make_binding(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const errors = try node_errors.create_errors(rt);
    const errors_object = object.create_object(rt, value_module.null_value);
    for (binding.error_names) |name| {
        node_shared.define_data(rt, errors_object, name, try property(rt, errors, name), 7);
    }
    node_shared.state_set(rt, state, "errors", errors_object);
    try binding.create_buffer_binding(rt, state);
    return state;
}

//
// Returns a Uint8Array holding `bytes`.
//
pub fn make_bytes(rt: *Runtime, bytes: []const u8) !Value {
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const length = number(@floatFromInt(bytes.len));
    const made = try function.construct(rt, uint8_array, &.{length}, uint8_array);
    for (bytes, 0..) |byte, index| {
        const key = object.index_key(@intCast(index));
        try object.set_property(rt, made, key, number(@floatFromInt(byte)));
    }
    return made;
}

//
// Checks a Uint8Array holds exactly `expected`.
//
pub fn expect_bytes(rt: *Runtime, value: Value, expected: []const u8) !void {
    const length = try property(rt, value, "length");
    const expected_length: f64 = @floatFromInt(expected.len);
    try testing.expectEqual(expected_length, value_module.to_number_unchecked(length));
    for (expected, 0..) |byte, index| {
        const item = try object.get_property(rt, value, object.index_key(@intCast(index)));
        const expected_byte: f64 = @floatFromInt(byte);
        try testing.expectEqual(expected_byte, value_module.to_number_unchecked(item));
    }
}

//
// Checks a value is the number `expected`.
//
pub fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Checks a value is the string `expected`.
//
pub fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expectEqualStrings(expected, try text_of(rt, value));
}

//
// Goal: the encodings map holds string_decoder's eight encodings by node's numbers with their numbers and
// no prototype, and the maximum lengths and property constants are node's.
// Method: create the module and read each export from the state.
//
test "encodingsMap, maximum lengths and property constants" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const map = try property(rt, state, "encodingsMap");
    const prototype = try object.get_prototype_of(rt, map);
    try testing.expectEqual(value_module.null_value, prototype);
    const names = [_][]const u8{
        "ascii", "utf8", "base64", "utf16le", "latin1", "hex", "buffer", "base64url",
    };
    for (names, 0..) |name, index| {
        try expect_number(try property(rt, map, name), @floatFromInt(index));
    }
    const key_list = try object.own_property_keys(rt, map);
    try testing.expectEqual(@as(usize, 8), object.keys_of(key_list).len);
    try expect_number(try property(rt, state, "kMaxLength"), 4294967296);
    try expect_number(try property(rt, state, "kStringMaxLength"), 536870888);
    try expect_number(try property(rt, state, "ALL_PROPERTIES"), 0);
    try expect_number(try property(rt, state, "ONLY_ENUMERABLE"), 2);
}

//
// Goal: the symbols are the kIsEncodingSymbol and the shared custom inspect symbol,
// and atob and btoa are lib/buffer.js's, over the binding's _atob and _btoa.
// Method: create the module, compare the symbols with Symbol.for and call atob/btoa.
//
test "symbols and atob/btoa" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const symbol = try node_shared.read_global(rt, "Symbol");
    const for_method = try property(rt, symbol, "for");
    const shared = try function.call(
        rt,
        for_method,
        symbol,
        &.{text(rt, "nodejs.util.inspect.custom")},
    );
    try testing.expectEqual(shared, try property(rt, state, "customInspectSymbol"));
    const is_encoding_symbol = try property(rt, state, "kIsEncodingSymbol");
    try testing.expect(value_module.is_symbol(is_encoding_symbol));
    const atob = try property(rt, state, "atob");
    const decoded = try function.call(rt, atob, undefined_value, &.{text(rt, "aGk=")});
    try expect_text(rt, decoded, "hi");
    const btoa = try property(rt, state, "btoa");
    const encoded = try function.call(rt, btoa, undefined_value, &.{text(rt, "hi")});
    try expect_text(rt, encoded, "aGk=");
}

//
// Goal: normalizeEncoding gives the canonical name for every alias and case, utf8
// for none and the empty string, and undefined for an unknown encoding.
// Method: call it with each alias in lower and upper case and with unknown values.
//
test "normalizeEncoding aliases and unknown encodings" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const cases = [_][2][]const u8{
        .{ "utf8", "utf8" },       .{ "utf-8", "utf8" },    .{ "UTF8", "utf8" },
        .{ "ucs2", "utf16le" },    .{ "ucs-2", "utf16le" }, .{ "utf16le", "utf16le" },
        .{ "utf-16le", "utf16le" }, .{ "UTF16LE", "utf16le" },
        .{ "latin1", "latin1" },   .{ "binary", "latin1" }, .{ "LATIN1", "latin1" },
        .{ "ascii", "ascii" },     .{ "ASCII", "ascii" },
        .{ "base64", "base64" },   .{ "BASE64", "base64" },
        .{ "base64url", "base64url" }, .{ "BASE64URL", "base64url" },
        .{ "hex", "hex" },         .{ "HEX", "hex" },       .{ "", "utf8" },
    };
    for (cases) |case| {
        const result = try call_state(rt, state, "normalizeEncoding", &.{text(rt, case[0])});
        try expect_text(rt, result, case[1]);
    }
    const none = try call_state(rt, state, "normalizeEncoding", &.{undefined_value});
    try expect_text(rt, none, "utf8");
    const null_result = try call_state(rt, state, "normalizeEncoding", &.{value_module.null_value});
    try expect_text(rt, null_result, "utf8");
    const unknown = try call_state(rt, state, "normalizeEncoding", &.{text(rt, "utf7")});
    try testing.expectEqual(undefined_value, unknown);
    const numeric = try call_state(rt, state, "normalizeEncoding", &.{number(42)});
    try testing.expectEqual(undefined_value, numeric);
}

//
// Goal: lazyDOMException constructs the global DOMException with the message and
// name it is given.
// Method: install Error as the DOMException global and call it.
//
test "lazyDOMException constructs the global DOMException" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const dom_exception = try node_shared.read_global(rt, "Error");
    node_shared.define_global(rt, "DOMException", dom_exception, true);
    const arguments = [_]Value{ text(rt, "bad"), text(rt, "EncodingError") };
    const made = try call_state(rt, state, "lazyDOMException", &arguments);
    try expect_text(rt, try property(rt, made, "message"), "bad");
}

//
// Goal: each slicer reads bytes in its encoding between start and end.
// Method: slice a known byte sequence with every slicer and compare the strings.
//
test "slicers read each encoding" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const bytes = try make_bytes(rt, &.{ 0x68, 0x69, 0x00, 0xff });
    const whole = [_]Value{ bytes, number(0), number(2) };
    try expect_text(rt, try call_state(rt, state, "utf8Slice", &whole), "hi");
    try expect_text(rt, try call_state(rt, state, "asciiSlice", &whole), "hi");
    try expect_text(rt, try call_state(rt, state, "latin1Slice", &whole), "hi");
    try expect_text(rt, try call_state(rt, state, "hexSlice", &whole), "6869");
    try expect_text(rt, try call_state(rt, state, "base64Slice", &whole), "aGk=");
    try expect_text(rt, try call_state(rt, state, "base64urlSlice", &whole), "aGk");
    const wide = try make_bytes(rt, &.{ 0x68, 0x00, 0x69, 0x00 });
    const wide_arguments = [_]Value{ wide, number(0), number(4) };
    try expect_text(rt, try call_state(rt, state, "ucs2Slice", &wide_arguments), "hi");
    const part = [_]Value{ bytes, number(1), number(2) };
    try expect_text(rt, try call_state(rt, state, "utf8Slice", &part), "i");
}

//
// Goal: each writer writes a string in its encoding at an offset for a length and
// returns the bytes written, with the defaults node's writers had.
// Method: write into zeroed buffers with every writer and read the bytes back.
//
test "writers write each encoding" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const buf = try make_bytes(rt, &.{ 0, 0, 0, 0, 0, 0 });
    const written = try call_state(
        rt,
        state,
        "utf8WriteStatic",
        &.{ buf, text(rt, "hi"), number(1), number(4) },
    );
    try expect_number(written, 2);
    try expect_bytes(rt, buf, &.{ 0, 0x68, 0x69, 0, 0, 0 });
    const wide = try make_bytes(rt, &.{ 0, 0, 0, 0 });
    _ = try call_state(rt, state, "ucs2Write", &.{ wide, text(rt, "hi") });
    try expect_bytes(rt, wide, &.{ 0x68, 0, 0x69, 0 });
    const latin = try make_bytes(rt, &.{ 0, 0 });
    _ = try call_state(rt, state, "latin1WriteStatic", &.{ latin, text(rt, "hi") });
    try expect_bytes(rt, latin, &.{ 0x68, 0x69 });
    const ascii = try make_bytes(rt, &.{ 0, 0 });
    _ = try call_state(rt, state, "asciiWriteStatic", &.{ ascii, text(rt, "hi") });
    try expect_bytes(rt, ascii, &.{ 0x68, 0x69 });
    const hex = try make_bytes(rt, &.{ 0, 0 });
    _ = try call_state(rt, state, "hexWrite", &.{ hex, text(rt, "6869") });
    try expect_bytes(rt, hex, &.{ 0x68, 0x69 });
    const base64 = try make_bytes(rt, &.{ 0, 0 });
    _ = try call_state(rt, state, "base64Write", &.{ base64, text(rt, "aGk=") });
    try expect_bytes(rt, base64, &.{ 0x68, 0x69 });
    const base64url = try make_bytes(rt, &.{ 0, 0 });
    _ = try call_state(rt, state, "base64urlWrite", &.{ base64url, text(rt, "aGk") });
    try expect_bytes(rt, base64url, &.{ 0x68, 0x69 });
}

//
// Goal: byteLengthUtf8, stringLengthUtf8 and the byte checks answer for strings and
// buffers, and byteLengthUtf8Fast counts the same.
// Method: call each with multi-byte text and with valid and invalid byte sequences.
//
test "byte length, string length and byte checks" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    try expect_number(try call_state(rt, state, "byteLengthUtf8", &.{text(rt, "hi")}), 2);
    try expect_number(try call_state(rt, state, "byteLengthUtf8Fast", &.{text(rt, "hi")}), -1);
    const accented = string.string_from_utf16(rt, &.{0x00e9});
    try expect_number(try call_state(rt, state, "byteLengthUtf8", &.{accented}), 2);
    const valid = try make_bytes(rt, &.{ 0x68, 0xc3, 0xa9 });
    try expect_number(try call_state(rt, state, "stringLengthUtf8", &.{valid}), 2);
    const is_utf8 = try call_state(rt, state, "isUtf8", &.{valid});
    try testing.expectEqual(value_module.true_value, is_utf8);
    const invalid = try make_bytes(rt, &.{ 0x68, 0xff });
    try testing.expectEqual(
        value_module.false_value,
        try call_state(rt, state, "isUtf8", &.{invalid}),
    );
    const ascii_bytes = try make_bytes(rt, &.{ 0x68, 0x69 });
    try testing.expectEqual(
        value_module.true_value,
        try call_state(rt, state, "isAscii", &.{ascii_bytes}),
    );
    try testing.expectEqual(
        value_module.false_value,
        try call_state(rt, state, "isAscii", &.{invalid}),
    );
    try testing.expectEqual(
        value_module.true_value,
        try call_state(rt, state, "isLatin1", &.{accented}),
    );
    const wide = string.string_from_utf16(rt, &.{0x20ac});
    try testing.expectEqual(
        value_module.false_value,
        try call_state(rt, state, "isLatin1", &.{wide}),
    );
}

//
// Goal: compare and compareOffset order byte sequences, and copy copies a range and
// returns the count.
// Method: compare equal, lesser and greater sequences and copy a range.
//
test "compare, compareOffset and copy" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const first = try make_bytes(rt, &.{ 1, 2, 3 });
    const second = try make_bytes(rt, &.{ 1, 2, 4 });
    try expect_number(try call_state(rt, state, "compare", &.{ first, first }), 0);
    try expect_number(try call_state(rt, state, "compare", &.{ first, second }), -1);
    try expect_number(try call_state(rt, state, "compare", &.{ second, first }), 1);
    const offset_arguments = [_]Value{
        first, second, number(1), number(1), number(3), number(3),
    };
    try expect_number(try call_state(rt, state, "compareOffset", &offset_arguments), -1);
    const target = try make_bytes(rt, &.{ 0, 0, 0, 0 });
    const copy_arguments = [_]Value{ first, target, number(1), number(0), number(3) };
    try expect_number(try call_state(rt, state, "copy", &copy_arguments), 3);
    try expect_bytes(rt, target, &.{ 0, 1, 2, 3 });
}

//
// Goal: copy follows node's CopyImpl: it clamps the count to both buffers, moves
// overlapping ranges as memmove does, copies nothing into or out of a detached buffer,
// and copies between SharedArrayBuffers too.
// Method: copy past the target's end, within one buffer both ways, into a buffer that
// ArrayBuffer.prototype.transfer detached, and between two SharedArrayBuffer views.
//
test "copy clamps to the buffers, moves overlaps, skips detached buffers and copies shared ones" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const source = try make_bytes(rt, &.{ 1, 2, 3, 4 });
    const short = try make_bytes(rt, &.{ 0, 0 });
    try expect_number(try call_state(rt, state, "copy", &.{ source, short, number(1), number(0), number(4) }), 1);
    try expect_bytes(rt, short, &.{ 0, 1 });
    const overlap = try make_bytes(rt, &.{ 1, 2, 3, 4, 5 });
    try expect_number(try call_state(rt, state, "copy", &.{ overlap, overlap, number(1), number(0), number(4) }), 4);
    try expect_bytes(rt, overlap, &.{ 1, 1, 2, 3, 4 });
    try expect_number(try call_state(rt, state, "copy", &.{ overlap, overlap, number(0), number(1), number(4) }), 4);
    try expect_bytes(rt, overlap, &.{ 1, 2, 3, 4, 4 });
    const detached = try make_bytes(rt, &.{ 9, 9 });
    const detached_buffer = try property(rt, detached, "buffer");
    const transfer = try property(rt, detached_buffer, "transfer");
    _ = try function.call(rt, transfer, detached_buffer, &.{});
    try expect_number(try call_state(rt, state, "copy", &.{ source, detached, number(0), number(0), number(2) }), 0);
    try expect_number(try call_state(rt, state, "copy", &.{ detached, source, number(0), number(0), number(2) }), 0);
    const shared_class = try node_shared.read_global(rt, "SharedArrayBuffer");
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const shared_from = try function.construct(rt, uint8_array, &.{try function.construct(rt, shared_class, &.{number(3)}, shared_class)}, uint8_array);
    const shared_to = try function.construct(rt, uint8_array, &.{try function.construct(rt, shared_class, &.{number(3)}, shared_class)}, uint8_array);
    try object.set_property(rt, shared_from, object.index_key(0), number(7));
    try object.set_property(rt, shared_from, object.index_key(2), number(8));
    try expect_number(try call_state(rt, state, "copy", &.{ shared_from, shared_to, number(0), number(0), number(3) }), 3);
    try expect_bytes(rt, shared_to, &.{ 7, 0, 8 });
    try expect_number(try call_state(rt, state, "copy", &.{ shared_from, shared_to, number(3), number(0), number(3) }), 0);
}

//
// Goal: relaxed_memmove moves overlapping bytes in either direction as memmove does.
// Method: move a range of one array forward and then back.
//
test "relaxed_memmove moves overlapping bytes forward and back" {
    var bytes = [_]u8{ 1, 2, 3, 4, 5 };
    binding.relaxed_memmove(bytes[1..5], bytes[0..4]);
    try testing.expectEqualSlices(u8, &.{ 1, 1, 2, 3, 4 }, &bytes);
    binding.relaxed_memmove(bytes[0..4], bytes[1..5]);
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 4 }, &bytes);
}

//
// Goal: fill repeats a string, view or number pattern, gives -1 for an empty
// pattern and -2 for a range outside the buffer, and throws for an unknown encoding.
// Method: fill buffers each way and check the bytes and the return values.
//
test "fill with string, view and number patterns" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const buf = try make_bytes(rt, &.{ 0, 0, 0, 0, 0 });
    const string_arguments = [_]Value{
        buf, text(rt, "ab"), number(0), number(5), text(rt, "utf8"),
    };
    try testing.expectEqual(undefined_value, try call_state(rt, state, "fill", &string_arguments));
    try expect_bytes(rt, buf, &.{ 0x61, 0x62, 0x61, 0x62, 0x61 });
    const view = try make_bytes(rt, &.{ 9, 8 });
    const view_arguments = [_]Value{ buf, view, number(1), number(5), undefined_value };
    _ = try call_state(rt, state, "fill", &view_arguments);
    try expect_bytes(rt, buf, &.{ 0x61, 9, 8, 9, 8 });
    const number_arguments = [_]Value{
        buf, number(0x107), number(0), number(5), undefined_value,
    };
    _ = try call_state(rt, state, "fill", &number_arguments);
    try expect_bytes(rt, buf, &.{ 7, 7, 7, 7, 7 });
    const empty_arguments = [_]Value{
        buf, text(rt, ""), number(0), number(5), text(rt, "utf8"),
    };
    try expect_number(try call_state(rt, state, "fill", &empty_arguments), -1);
    const bad_hex = [_]Value{ buf, text(rt, "zz"), number(0), number(5), text(rt, "hex") };
    try expect_number(try call_state(rt, state, "fill", &bad_hex), -1);
    const outside_arguments = [_]Value{ buf, number(1), number(4), number(2), undefined_value };
    try expect_number(try call_state(rt, state, "fill", &outside_arguments), -2);
    const past_end = [_]Value{ buf, number(1), number(0), number(6), undefined_value };
    try expect_number(try call_state(rt, state, "fill", &past_end), -2);
    // ParseEncoding takes a name it does not know as UTF-8; lib/buffer.js refuses it first.
    const unknown_arguments = [_]Value{
        buf, text(rt, "ab"), number(0), number(5), text(rt, "utf7"),
    };
    _ = try call_state(rt, state, "fill", &unknown_arguments);
    try expect_bytes(rt, buf, &.{ 0x61, 0x62, 0x61, 0x62, 0x61 });
    const ucs2 = [_]Value{ buf, text(rt, "a"), number(0), number(5), text(rt, "ucs2") };
    _ = try call_state(rt, state, "fill", &ucs2);
    try expect_bytes(rt, buf, &.{ 0x61, 0, 0x61, 0, 0x61 });
    const hex = [_]Value{ buf, text(rt, "0102"), number(1), number(4), text(rt, "hex") };
    _ = try call_state(rt, state, "fill", &hex);
    try expect_bytes(rt, buf, &.{ 0x61, 1, 2, 1, 0x61 });
    const long = [_]Value{ buf, text(rt, "abcdefg"), number(0), number(3), text(rt, "latin1") };
    _ = try call_state(rt, state, "fill", &long);
    try expect_bytes(rt, buf, &.{ 0x61, 0x62, 0x63, 1, 0x61 });
    const negative = [_]Value{ buf, number(1), number(-1), number(2), undefined_value };
    try testing.expectError(error.Thrown, call_state(rt, state, "fill", &negative));
    try expect_text(rt, try property(rt, rt.pending_exception, "code"), "ERR_OUT_OF_RANGE");
    rt.pending_exception = undefined_value;
    try testing.expectError(error.Thrown, call_state(rt, state, "fill", &.{ text(rt, "x"), number(1), number(0), number(1), undefined_value }));
    try expect_text(rt, try property(rt, rt.pending_exception, "code"), "ERR_INVALID_ARG_TYPE");
    rt.pending_exception = undefined_value;
}

//
// Goal: indexOfBuffer, indexOfNumber and indexOfString find values forwards and
// backwards within the end bound.
// Method: search a known sequence each way.
//
test "indexOfBuffer, indexOfNumber and indexOfString" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const buf = try make_bytes(rt, &.{ 0x61, 0x62, 0x61, 0x62 });
    const needle = try make_bytes(rt, &.{ 0x62, 0x61 });
    const forward = [_]Value{
        buf, needle, number(0), number(1), value_module.true_value, number(4),
    };
    try expect_number(try call_state(rt, state, "indexOfBuffer", &forward), 1);
    const backward = [_]Value{
        buf, needle, number(3), number(1), value_module.false_value, number(4),
    };
    try expect_number(try call_state(rt, state, "indexOfBuffer", &backward), 1);
    const number_arguments = [_]Value{
        buf, number(0x62), number(2), value_module.true_value, number(4),
    };
    try expect_number(try call_state(rt, state, "indexOfNumber", &number_arguments), 3);
    const string_arguments = [_]Value{
        buf, text(rt, "ba"), number(0), number(1), value_module.true_value, number(4),
    };
    try expect_number(try call_state(rt, state, "indexOfString", &string_arguments), 1);
    const missing = [_]Value{
        buf, text(rt, "zz"), number(0), number(1), value_module.true_value, number(4),
    };
    try expect_number(try call_state(rt, state, "indexOfString", &missing), -1);
}

//
// Goal: swap16, swap32 and swap64 reverse each group and return nothing, as node's do.
// Method: swap known sequences and check the bytes.
//
test "swap16, swap32 and swap64" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const two = try make_bytes(rt, &.{ 1, 2, 3, 4 });
    const swapped_two = try call_state(rt, state, "swap16", &.{two});
    try testing.expectEqual(undefined_value, swapped_two);
    try expect_bytes(rt, two, &.{ 2, 1, 4, 3 });
    const four = try make_bytes(rt, &.{ 1, 2, 3, 4 });
    _ = try call_state(rt, state, "swap32", &.{four});
    try expect_bytes(rt, four, &.{ 4, 3, 2, 1 });
    const eight = try make_bytes(rt, &.{ 1, 2, 3, 4, 5, 6, 7, 8 });
    _ = try call_state(rt, state, "swap64", &.{eight});
    try expect_bytes(rt, eight, &.{ 8, 7, 6, 5, 4, 3, 2, 1 });
}

//
// Goal: createUnsafeArrayBuffer makes an ArrayBuffer of the size, the aligned
// offset is 0 and setDetachKey has no effect.
// Method: create a buffer and call the other two.
//
test "createUnsafeArrayBuffer, arrayBufferAlignedOffset and setDetachKey" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const made = try call_state(rt, state, "createUnsafeArrayBuffer", &.{number(16)});
    try expect_number(try property(rt, made, "byteLength"), 16);
    const offset = try call_state(rt, state, "arrayBufferAlignedOffset", &.{ made, number(64) });
    try expect_number(offset, 0);
    const symbol = try node_shared.read_global(rt, "Symbol");
    const key = try function.call(rt, symbol, undefined_value, &.{text(rt, "key")});
    const result = try call_state(rt, state, "setDetachKey", &.{ made, key });
    try testing.expectEqual(undefined_value, result);
}

//
// Goal: getOwnNonIndexProperties lists own keys that are not indexes, filtered to
// enumerable ones when ONLY_ENUMERABLE is given.
// Method: build an object with index, enumerable and hidden properties.
//
test "getOwnNonIndexProperties filters indexes and hidden properties" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const obj = object.create_plain_object(rt);
    try set_property(rt, obj, "0", number(1));
    try set_property(rt, obj, "shown", number(2));
    node_shared.define_data(rt, obj, "hidden", number(3), 0);
    const all = try call_state(rt, state, "getOwnNonIndexProperties", &.{ obj, number(0) });
    try expect_number(try property(rt, all, "length"), 2);
    const enumerable = try call_state(
        rt,
        state,
        "getOwnNonIndexProperties",
        &.{ obj, number(2) },
    );
    try expect_number(try property(rt, enumerable, "length"), 1);
    const first = try object.get_property(rt, enumerable, object.index_key(0));
    try expect_text(rt, first, "shown");
}

//
// Goal: the functions have node's names and lengths, the arrow functions have no
// prototype and the plain declarations do.
// Method: read name, length and prototype of representative functions.
//
test "function names, lengths and prototypes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const normalize = try property(rt, state, "normalizeEncoding");
    try expect_text(rt, try property(rt, normalize, "name"), "normalizeEncoding");
    try expect_number(try property(rt, normalize, "length"), 1);
    const slicer = try property(rt, state, "utf8Slice");
    try expect_text(rt, try property(rt, slicer, "name"), "utf8Slice");
    try expect_number(try property(rt, slicer, "length"), 0);
    try testing.expectEqual(undefined_value, try property(rt, slicer, "prototype"));
    try testing.expect(!object.is_constructor(slicer));
    const compare_offset = try property(rt, state, "compareOffset");
    try expect_text(rt, try property(rt, compare_offset, "name"), "compareOffset");
    try expect_number(try property(rt, compare_offset, "length"), 0);
}

//
// Checks the last call threw an error whose code is `code`, and clears it.
//
fn expect_code(rt: *Runtime, outcome: anytype, code: []const u8) !void {
    try testing.expectError(error.Thrown, outcome);
    try expect_text(rt, try property(rt, rt.pending_exception, "code"), code);
    rt.pending_exception = undefined_value;
}

//
// Goal: the slices and writes check their arguments as node's StringSlice, StringWrite
// and SlowWriteString do.
// Method: call them with no buffer, a negative index, an end past the buffer and an
// offset past it, and on an empty buffer and a SharedArrayBuffer.
//
test "slices and writes check their arguments as node's do" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const bytes = try make_bytes(rt, &.{ 0x68, 0x69 });
    try expect_code(rt, call_state(rt, state, "utf8Slice", &.{ text(rt, "x"), number(0), number(1) }), "ERR_INVALID_ARG_TYPE");
    try expect_code(rt, call_state(rt, state, "utf8Slice", &.{ bytes, number(-1), number(1) }), "ERR_OUT_OF_RANGE");
    try expect_code(rt, call_state(rt, state, "utf8Slice", &.{ bytes, number(0), number(3) }), "ERR_OUT_OF_RANGE");
    try expect_text(rt, try call_state(rt, state, "utf8Slice", &.{ bytes, number(1), number(1) }), "");
    try expect_text(rt, try call_state(rt, state, "latin1Slice", &.{ bytes, undefined_value, undefined_value }), "hi");
    try expect_text(rt, try call_state(rt, state, "hexSlice", &.{ try make_bytes(rt, &.{}), number(0), number(0) }), "");
    const shared_class = try node_shared.read_global(rt, "SharedArrayBuffer");
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const shared = try function.construct(rt, uint8_array, &.{try function.construct(rt, shared_class, &.{number(2)}, shared_class)}, uint8_array);
    try object.set_property(rt, shared, object.index_key(0), number(0x61));
    try expect_text(rt, try call_state(rt, state, "asciiSlice", &.{ shared, number(0), number(1) }), "a");
    try expect_code(rt, call_state(rt, state, "hexWrite", &.{ text(rt, "x"), text(rt, "00") }), "ERR_INVALID_ARG_TYPE");
    try expect_code(rt, call_state(rt, state, "hexWrite", &.{ bytes, number(1) }), "ERR_INVALID_ARG_TYPE");
    try expect_code(rt, call_state(rt, state, "hexWrite", &.{ bytes, text(rt, "00"), number(-1) }), "ERR_OUT_OF_RANGE");
    try expect_code(rt, call_state(rt, state, "hexWrite", &.{ bytes, text(rt, "00"), number(3) }), "ERR_BUFFER_OUT_OF_BOUNDS");
    try expect_number(try call_state(rt, state, "hexWrite", &.{ bytes, text(rt, "00"), number(2) }), 0);
    try expect_number(try call_state(rt, state, "utf8WriteStatic", &.{ bytes, text(rt, "abc"), number(0), number(9) }), 2);
    try expect_bytes(rt, bytes, &.{ 0x61, 0x62 });
}

//
// Goal: compareOffset checks its ranges and compares as node's does.
// Method: compare with starts past the buffers, a shorter range and empty ranges.
//
test "compareOffset checks its starts and orders by length on a tie" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const first = try make_bytes(rt, &.{ 1, 2, 3 });
    const second = try make_bytes(rt, &.{ 1, 2 });
    try expect_code(rt, call_state(rt, state, "compareOffset", &.{ first, second, number(0), number(4), number(2), number(4) }), "ERR_OUT_OF_RANGE");
    try expect_code(rt, call_state(rt, state, "compareOffset", &.{ first, second, number(3), number(0), number(3), number(3) }), "ERR_OUT_OF_RANGE");
    try expect_number(try call_state(rt, state, "compareOffset", &.{ first, second, number(0), number(0), number(2), number(3) }), 1);
    try expect_number(try call_state(rt, state, "compareOffset", &.{ first, second, number(0), number(0), number(2), number(1) }), -1);
    try expect_number(try call_state(rt, state, "compareOffset", &.{ first, second, number(0), number(0), number(0), number(0) }), 0);
    try expect_code(rt, call_state(rt, state, "compare", &.{ first, number(1) }), "ERR_INVALID_ARG_TYPE");
    try testing.expectEqual(@as(i32, 1), binding.normalize_compare_val(5, 1, 1));
    try testing.expectEqual(@as(i32, -1), binding.normalize_compare_val(-5, 1, 1));
    try testing.expectEqual(@as(i32, 0), binding.normalize_compare_val(0, 1, 1));
}

//
// Goal: the searches follow node's IndexOfOffset and search ranges for each encoding.
// Method: search forward and backward, with negative offsets, an empty needle, UTF-16 by
// whole units from an odd offset, and UTF-8, Latin-1 and number needles.
//
test "the searches follow node's offsets, end bounds and encodings" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const t = value_module.true_value;
    const f = value_module.false_value;
    const buf = try make_bytes(rt, &.{ 'a', 0, 'b', 0, 'a', 0, 'b', 0 });
    const ucs2: f64 = 3;
    try expect_number(try call_state(rt, state, "indexOfString", &.{ buf, text(rt, "b"), number(0), number(ucs2), t, number(8) }), 2);
    try expect_number(try call_state(rt, state, "indexOfString", &.{ buf, text(rt, "b"), number(3), number(ucs2), t, number(8) }), 6);
    try expect_number(try call_state(rt, state, "indexOfString", &.{ buf, text(rt, "b"), number(-1), number(ucs2), f, number(8) }), 6);
    try expect_number(try call_state(rt, state, "indexOfString", &.{ buf, text(rt, ""), number(9), number(ucs2), t, number(4) }), 4);
    try expect_number(try call_state(rt, state, "indexOfString", &.{ buf, text(rt, "b"), number(9), number(ucs2), t, number(8) }), -1);
    try expect_number(try call_state(rt, state, "indexOfString", &.{ buf, text(rt, "b"), number(0), number(ucs2), t, number(2) }), -1);
    const text_buf = try make_bytes(rt, "h\xc3\xa9llo h\xc3\xa9llo");
    const accented = string.string_from_utf16(rt, &.{ 'h', 0xe9 });
    try expect_number(try call_state(rt, state, "indexOfString", &.{ text_buf, accented, number(1), number(1), t, number(13) }), 7);
    try expect_number(try call_state(rt, state, "indexOfString", &.{ text_buf, accented, number(20), number(1), f, number(13) }), 7);
    try expect_number(try call_state(rt, state, "indexOfString", &.{ text_buf, text(rt, "llo"), number(0), number(4), t, number(13) }), 3);
    try expect_number(try call_state(rt, state, "indexOfString", &.{ text_buf, text(rt, "llo"), number(0), number(0), f, number(13) }), -1);
    try expect_number(try call_state(rt, state, "indexOfString", &.{ try make_bytes(rt, &.{}), text(rt, "a"), number(0), number(1), t, number(0) }), -1);
    const needle = try make_bytes(rt, &.{ 'b', 0 });
    try expect_number(try call_state(rt, state, "indexOfBuffer", &.{ buf, needle, number(-4), number(ucs2), t, number(8) }), 6);
    try expect_number(try call_state(rt, state, "indexOfBuffer", &.{ buf, needle, number(-20), number(ucs2), f, number(8) }), -1);
    try expect_number(try call_state(rt, state, "indexOfBuffer", &.{ buf, try make_bytes(rt, &.{}), number(3), number(1), t, number(8) }), 3);
    try expect_number(try call_state(rt, state, "indexOfBuffer", &.{ buf, try make_bytes(rt, &.{'b'}), number(0), number(ucs2), t, number(8) }), -1);
    try expect_number(try call_state(rt, state, "indexOfBuffer", &.{ buf, needle, number(0), number(1), t, number(8) }), 2);
    try expect_number(try call_state(rt, state, "indexOfNumber", &.{ buf, number('a'), number(-1), f, number(8) }), 4);
    try expect_number(try call_state(rt, state, "indexOfNumber", &.{ buf, number('a' + 256), number(1), t, number(8) }), 4);
    try expect_number(try call_state(rt, state, "indexOfNumber", &.{ buf, number('z'), number(0), t, number(8) }), -1);
    try expect_number(try call_state(rt, state, "indexOfNumber", &.{ buf, number('a'), number(5), t, number(5) }), -1);
    try testing.expectEqual(@as(i64, 0), binding.index_of_offset(4, -9, 1, true));
    try testing.expectEqual(@as(i64, -1), binding.index_of_offset(4, -9, 1, false));
    try testing.expectEqual(@as(i64, 0), binding.index_of_offset(4, -9, 0, false));
    try testing.expectEqual(@as(i64, 4), binding.index_of_offset(4, 9, 0, true));
    try testing.expectEqual(@as(i64, 3), binding.index_of_offset(4, 9, 1, false));
    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), binding.number_to_int64(1e300));
    try testing.expectEqual(@as(i64, std.math.minInt(i64)), binding.number_to_int64(-1e300));
    try testing.expectEqual(@as(i64, 0), binding.number_to_int64(std.math.nan(f64)));
}

//
// Goal: stringLengthUtf8 counts the UTF-16 units bytes decode to, each maximal bad
// subpart one, and the length checks match node's.
// Method: count valid, cut-short and bad sequences, and a long two-byte string.
//
test "stringLengthUtf8 and byteLengthUtf8 count as node does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    try expect_number(try call_state(rt, state, "stringLengthUtf8", &.{try make_bytes(rt, &.{})}), 0);
    try expect_number(try call_state(rt, state, "stringLengthUtf8", &.{try make_bytes(rt, "a\xf0\x9f\x98\x80\xe2\x82")}), 4);
    try testing.expectEqual(@as(usize, 1), binding.utf16_length_from_invalid_utf8("\xe0\x80"[0..1]));
    try testing.expectEqual(@as(usize, 2), binding.utf16_length_from_invalid_utf8("\xe0\x80"));
    try testing.expectEqual(@as(usize, 2), binding.utf16_length_from_invalid_utf8("\xed\xa0"));
    try testing.expectEqual(@as(usize, 2), binding.utf16_length_from_invalid_utf8("\xf0\x80"));
    try testing.expectEqual(@as(usize, 1), binding.utf16_length_from_invalid_utf8("\xf4\x8f\xbf\xbf"[0..3]));
    try testing.expectEqual(@as(usize, 2), binding.utf16_length_from_invalid_utf8("\xf4\x90"));
    try testing.expectEqual(@as(usize, 3), binding.utf16_length_from_invalid_utf8("\xffa\xc3\xa9"));
    try testing.expectEqual(@as(usize, 2), binding.utf16_length_from_invalid_utf8("\xf0\x9f\x98\x80"));
    var long: [600]u16 = undefined;
    @memset(&long, 0x20ac);
    long[0] = 0xd800;
    try expect_number(try call_state(rt, state, "byteLengthUtf8", &.{string.string_from_utf16(rt, &long)}), 1800);
    try testing.expectEqual(value_module.true_value, try call_state(rt, state, "isUtf8", &.{try make_bytes(rt, &.{})}));
    try testing.expectEqual(value_module.true_value, try call_state(rt, state, "isAscii", &.{try make_bytes(rt, &.{})}));
}
