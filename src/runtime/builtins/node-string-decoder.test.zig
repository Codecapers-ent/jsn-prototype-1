//
// Tests node-string-decoder.zig: StringDecoder over split UTF-8, UTF-16LE and base64
// chunks, the state getters and the errors, against a full runtime with Buffer,
// normalizeEncoding, the slices and the error constructors standing in for
// node:buffer, node:internal/buffer-binding and node:internal/errors. The slice
// standing in writes each byte as its Latin-1 character, so a test reads the bytes
// a decode gave from the string it returns.
//

const std = @import("std");
const node_string_decoder = @import("node-string-decoder.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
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
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns the text of a Latin-1 string value, failing the test when it is not one.
//
fn text_of(rt: *Runtime, value: Value) ![]const u8 {
    try testing.expect(value_module.is_string(value));
    const units = string.units_of(rt, value);
    try testing.expect(units.latin1 != null);
    return units.latin1.?;
}

//
// Buffer.alloc standing in for node:buffer's: a zeroed Uint8Array of the size given.
//
fn buffer_alloc(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    return function.construct(rt, uint8_array, &.{define.argument(call, 0)}, uint8_array);
}

//
// normalizeEncoding standing in for node:internal/buffer-binding's: the canonical
// names the tests use, utf8 for none, and undefined for anything else.
//
fn normalize_encoding(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const given = define.argument(call, 0);
    if (given == undefined_value or given == value_module.null_value) {
        return node_shared.text_value(rt, "utf8");
    }
    const names = [_][]const u8{
        "utf8", "utf16le", "latin1", "ascii", "base64", "base64url", "hex",
    };
    for (names) |name| {
        if (value_module.is_string(given) and string.equals_latin1(rt, given, name)) {
            return given;
        }
    }
    if (value_module.is_string(given) and string.equals_latin1(rt, given, "ucs2")) {
        return node_shared.text_value(rt, "utf16le");
    }
    return undefined_value;
}

//
// A slice standing in for node:internal/buffer-binding's: the bytes from start to
// end, each as its Latin-1 character.
//
fn slice_bytes(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const data = define.argument(call, 0);
    const start: i64 = @intFromFloat(value_module.to_number_unchecked(define.argument(call, 1)));
    const end: i64 = @intFromFloat(value_module.to_number_unchecked(define.argument(call, 2)));
    var bytes: [64]u8 = undefined;
    var count: usize = 0;
    var index = start;
    while (index < end) : (index += 1) {
        const byte = try node_string_decoder.byte_at(rt, data, index);
        bytes[count] = @intCast(byte);
        count += 1;
    }
    return string.string_from_latin1(rt, bytes[0..count]);
}

//
// Makes the module state the way evaluate_string_decoder does, with the stand-ins
// above, and returns the StringDecoder constructor.
//
fn make_decoder(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const buffer = object.create_plain_object(rt);
    const alloc = node_shared.make_plain_function(rt, buffer_alloc, "alloc", 1, state);
    node_shared.define_data(rt, buffer, "alloc", alloc, 7);
    node_shared.state_set(rt, state, "Buffer", buffer);
    const encodings = object.create_object(rt, value_module.null_value);
    const names = [_][]const u8{
        "utf8", "utf16le", "latin1", "ascii", "base64", "base64url", "hex",
    };
    for (names, 0..) |name, index| {
        node_shared.define_data(
            rt,
            encodings,
            name,
            value_module.from_number(@floatFromInt(index)),
            7,
        );
    }
    node_shared.state_set(rt, state, "encodingsMap", encodings);
    const normalize = node_shared.make_plain_function(
        rt,
        normalize_encoding,
        "normalizeEncoding",
        1,
        state,
    );
    node_shared.state_set(rt, state, "normalizeEncoding", normalize);
    const slice_names = [_][]const u8{
        "utf8Slice", "ucs2Slice", "latin1Slice", "asciiSlice",
        "base64Slice", "base64urlSlice", "hexSlice",
    };
    for (slice_names) |name| {
        const slice = node_shared.make_plain_function(rt, slice_bytes, name, 3, state);
        node_shared.state_set(rt, state, name, slice);
    }
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_THIS", "ERR_UNKNOWN_ENCODING",
    };
    for (error_names) |name| {
        node_shared.state_set(rt, state, name, type_error);
    }
    try node_string_decoder.capture_module_values(rt, state);
    return node_string_decoder.make_string_decoder(rt, state);
}

//
// Makes a Uint8Array holding `bytes`.
//
fn bytes_value(rt: *Runtime, bytes: []const u8) !Value {
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const size = value_module.from_number(@floatFromInt(bytes.len));
    const made = try function.construct(rt, uint8_array, &.{size}, uint8_array);
    for (bytes, 0..) |byte, index| {
        try node_string_decoder.set_byte(rt, made, index, byte);
    }
    return made;
}

//
// Calls method `name` of a decoder with one argument and returns its text.
//
fn call_text(rt: *Runtime, decoder: Value, name: []const u8, argument_value: Value) ![]const u8 {
    const made = try node_shared.call_method(rt, decoder, name, &.{argument_value});
    return text_of(rt, made);
}

test "StringDecoder holds back a split UTF-8 character" {
    //
    // The euro sign in three chunks gives nothing until its last byte, lastNeed and
    // lastTotal count the bytes held, and end gives nothing back once it is whole.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = try make_decoder(rt);
    const decoder = try function.construct(rt, constructor, &.{}, constructor);
    try testing.expectEqualStrings("utf8", try text_of(rt, try property(rt, decoder, "encoding")));
    const first = try bytes_value(rt, &.{0xe2});
    try testing.expectEqualStrings("", try call_text(rt, decoder, "write", first));
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(
        try property(rt, decoder, "lastNeed"),
    ));
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(
        try property(rt, decoder, "lastTotal"),
    ));
    const second = try bytes_value(rt, &.{0x82});
    try testing.expectEqualStrings("", try call_text(rt, decoder, "write", second));
    const whole = try call_text(rt, decoder, "write", try bytes_value(rt, &.{0xac}));
    try testing.expectEqualSlices(u8, &.{ 0xe2, 0x82, 0xac }, whole);
    try testing.expectEqualStrings("", try call_text(rt, decoder, "end", undefined_value));
}

test "StringDecoder ends a character cut short and flushes the rest" {
    //
    // A byte that does not continue a character ends it there, and end gives back
    // what an unfinished character holds.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = try make_decoder(rt);
    const decoder = try function.construct(rt, constructor, &.{}, constructor);
    _ = try call_text(rt, decoder, "write", try bytes_value(rt, &.{ 0xe2, 0x82 }));
    const cut = try call_text(rt, decoder, "write", try bytes_value(rt, &.{ 0x41, 0xf0, 0x9f }));
    try testing.expectEqualSlices(u8, &.{ 0xe2, 0x82, 0x41 }, cut);
    const rest = try call_text(rt, decoder, "end", undefined_value);
    try testing.expectEqualSlices(u8, &.{ 0xf0, 0x9f }, rest);
}

test "StringDecoder holds back UTF-16LE and base64 tails" {
    //
    // A split code unit and a split surrogate pair wait, a single trailing byte is
    // dropped by end, and base64 waits for a group of three bytes.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = try make_decoder(rt);
    const ucs2 = node_shared.text_value(rt, "ucs2");
    const decoder = try function.construct(rt, constructor, &.{ucs2}, constructor);
    try testing.expectEqualStrings(
        "utf16le",
        try text_of(rt, try property(rt, decoder, "encoding")),
    );
    const first = try bytes_value(rt, &.{0x61});
    try testing.expectEqualStrings("", try call_text(rt, decoder, "write", first));
    const pair = try call_text(rt, decoder, "write", try bytes_value(rt, &.{ 0x00, 0x3d, 0xd8 }));
    try testing.expectEqualSlices(u8, &.{ 0x61, 0x00 }, pair);
    const rest = try call_text(rt, decoder, "end", undefined_value);
    try testing.expectEqualSlices(u8, &.{ 0x3d, 0xd8 }, rest);
    const base64 = node_shared.text_value(rt, "base64");
    const grouped = try function.construct(rt, constructor, &.{base64}, constructor);
    const group_first = try bytes_value(rt, &.{0x61});
    try testing.expectEqualStrings("", try call_text(rt, grouped, "write", group_first));
    const group = try call_text(rt, grouped, "write", try bytes_value(rt, &.{ 0x62, 0x63, 0x64 }));
    try testing.expectEqualSlices(u8, &.{ 0x61, 0x62, 0x63 }, group);
    const tail = try call_text(rt, grouped, "end", undefined_value);
    try testing.expectEqualSlices(u8, &.{0x64}, tail);
}

test "StringDecoder passes strings through and throws node's errors" {
    //
    // A string write gives the string, an unknown encoding and a write of a number
    // throw, and write on an object the constructor did not make throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = try make_decoder(rt);
    const decoder = try function.construct(rt, constructor, &.{}, constructor);
    const passed = try call_text(rt, decoder, "write", node_shared.text_value(rt, "as is"));
    try testing.expectEqualStrings("as is", passed);
    var outcome = test_runtime.outcome_of(rt, function.construct(
        rt,
        constructor,
        &.{node_shared.text_value(rt, "utf-9")},
        constructor,
    ));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const write = try property(rt, try property(rt, constructor, "prototype"), "write");
    outcome = test_runtime.outcome_of(rt, function.call(
        rt,
        write,
        decoder,
        &.{value_module.from_number(42)},
    ));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const other = object.create_plain_object(rt);
    outcome = test_runtime.outcome_of(rt, function.call(
        rt,
        write,
        other,
        &.{try bytes_value(rt, &.{0x61})},
    ));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
}
