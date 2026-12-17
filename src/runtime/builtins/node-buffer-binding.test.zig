//
// Tests node-buffer-binding.zig: the encodings map, normalizeEncoding, the slicers
// and writers, the byte checks, compare, copy, fill, the indexOf functions, the
// swaps and getOwnNonIndexProperties, against a full runtime with the real
// node:internal/errors constructors and atob/btoa functions given to the module as
// its dependencies.
//

const std = @import("std");
const binding = @import("node-buffer-binding.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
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
// Joins string values into one string value for the atob and btoa test functions.
//
pub fn join_text(rt: *Runtime, parts: []const Value) runtime_state.Thrown!Value {
    var joined = node_shared.text_value(rt, "");
    for (parts) |part| {
        joined = try operators.add(rt, joined, part);
    }
    return joined;
}

//
// atob given to the module in tests: returns its argument with atob: in front.
//
pub fn test_atob(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const given = define.argument(call, 0);
    const parts = [_]Value{ node_shared.text_value(rt, "atob:"), given };
    return join_text(rt, &parts);
}

//
// btoa given to the module in tests: returns its argument with btoa: in front.
//
pub fn test_btoa(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const given = define.argument(call, 0);
    const parts = [_]Value{ node_shared.text_value(rt, "btoa:"), given };
    return join_text(rt, &parts);
}

//
// Creates the buffer-binding module state with the real error constructors and the
// test atob and btoa as its dependencies, and returns the state holding its exports.
//
pub fn make_binding(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const errors = try node_errors.create_errors(rt);
    const errors_object = object.create_object(rt, value_module.null_value);
    const unknown = try property(rt, errors, "ERR_UNKNOWN_ENCODING");
    node_shared.define_data(rt, errors_object, "ERR_UNKNOWN_ENCODING", unknown, 7);
    node_shared.state_set(rt, state, "errors", errors_object);
    const encoding = object.create_object(rt, value_module.null_value);
    const atob = define.create_function(rt, test_atob, text(rt, "atob"), 1);
    const btoa = define.create_function(rt, test_btoa, text(rt, "btoa"), 1);
    node_shared.define_data(rt, encoding, "atob", atob, 7);
    node_shared.define_data(rt, encoding, "btoa", btoa, 7);
    node_shared.state_set(rt, state, "encoding", encoding);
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
// Goal: the encodings map holds the seven encodings in order with their numbers and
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
        "utf8", "utf16le", "latin1", "ascii", "base64", "base64url", "hex",
    };
    for (names, 0..) |name, index| {
        try expect_number(try property(rt, map, name), @floatFromInt(index));
    }
    const key_list = try object.own_property_keys(rt, map);
    try testing.expectEqual(@as(usize, 7), object.keys_of(key_list).len);
    try expect_number(try property(rt, state, "kMaxLength"), 4294967296);
    try expect_number(try property(rt, state, "kStringMaxLength"), 536870888);
    try expect_number(try property(rt, state, "ALL_PROPERTIES"), 0);
    try expect_number(try property(rt, state, "ONLY_ENUMERABLE"), 2);
}

//
// Goal: the symbols are the kIsEncodingSymbol and the shared custom inspect symbol,
// and atob and btoa are the dependency functions themselves.
// Method: create the module, compare the symbols with Symbol.for and call atob/btoa.
//
test "symbols and atob/btoa identity" {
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
    try expect_text(rt, decoded, "atob:aGk=");
    const btoa = try property(rt, state, "btoa");
    const encoded = try function.call(rt, btoa, undefined_value, &.{text(rt, "hi")});
    try expect_text(rt, encoded, "btoa:hi");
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
    try expect_number(try call_state(rt, state, "byteLengthUtf8Fast", &.{text(rt, "hi")}), 2);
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
    try expect_number(try call_state(rt, state, "fill", &string_arguments), 0);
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
    const outside_arguments = [_]Value{ buf, number(1), number(4), number(2), undefined_value };
    try expect_number(try call_state(rt, state, "fill", &outside_arguments), -2);
    const unknown_arguments = [_]Value{
        buf, text(rt, "ab"), number(0), number(5), text(rt, "utf7"),
    };
    try testing.expectError(error.Thrown, call_state(rt, state, "fill", &unknown_arguments));
    const code = try property(rt, rt.pending_exception, "code");
    try expect_text(rt, code, "ERR_UNKNOWN_ENCODING");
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
        buf, needle, number(0), value_module.false_value, value_module.true_value, number(4),
    };
    try expect_number(try call_state(rt, state, "indexOfBuffer", &forward), 1);
    const backward = [_]Value{
        buf, needle, number(3), value_module.false_value, value_module.false_value, number(4),
    };
    try expect_number(try call_state(rt, state, "indexOfBuffer", &backward), 1);
    const number_arguments = [_]Value{
        buf, number(0x62), number(2), value_module.true_value, number(4),
    };
    try expect_number(try call_state(rt, state, "indexOfNumber", &number_arguments), 3);
    const string_arguments = [_]Value{
        buf, text(rt, "ba"), number(0), number(0), value_module.true_value, number(4),
    };
    try expect_number(try call_state(rt, state, "indexOfString", &string_arguments), 1);
    const missing = [_]Value{
        buf, text(rt, "zz"), number(0), number(0), value_module.true_value, number(4),
    };
    try expect_number(try call_state(rt, state, "indexOfString", &missing), -1);
}

//
// Goal: swap16, swap32 and swap64 reverse each group and return the buffer.
// Method: swap known sequences and check the bytes and the returned identity.
//
test "swap16, swap32 and swap64" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_binding(rt);
    const two = try make_bytes(rt, &.{ 1, 2, 3, 4 });
    const swapped_two = try call_state(rt, state, "swap16", &.{two});
    try testing.expectEqual(two, swapped_two);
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
    try expect_text(rt, try property(rt, slicer, "name"), "");
    try expect_number(try property(rt, slicer, "length"), 3);
    try testing.expectEqual(undefined_value, try property(rt, slicer, "prototype"));
    const writer = try property(rt, state, "utf8WriteStatic");
    try expect_number(try property(rt, writer, "length"), 2);
    const compare_offset = try property(rt, state, "compareOffset");
    try expect_number(try property(rt, compare_offset, "length"), 6);
    const prototype = try property(rt, compare_offset, "prototype");
    try testing.expect(value_module.is_object(prototype));
}
