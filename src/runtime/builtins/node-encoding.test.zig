//
// Tests node-encoding.zig: the TextEncoder and TextDecoder classes, atob and btoa, and
// the UTF-8, UTF-16LE and windows-1252 decoders, against a full runtime. The module
// state is made the way evaluate_encoding makes it, with the error constructors a test
// runtime gives standing in for node:internal/errors' exports.
//

const std = @import("std");
const define = @import("define.zig");
const encoding = @import("node-encoding.zig");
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

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns whether the string `value` holds `text`.
//
fn holds(rt: *Runtime, value: Value, text: []const u8) bool {
    return string.equals_latin1(rt, value, text);
}

//
// Makes the module state and the two classes the way evaluate_encoding does, with the
// runtime's TypeError standing in for node's error constructors, and returns the state.
//
fn make_classes(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "encoders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "decoders", try node_shared.make_weak_map(rt));
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    node_shared.state_set(rt, state, "DOMException", type_error);
    const names = [_][]const u8{
        "ERR_ENCODING_INVALID_ENCODED_DATA", "ERR_ENCODING_NOT_SUPPORTED",
        "ERR_INVALID_ARG_TYPE",              "ERR_INVALID_THIS",
        "ERR_MISSING_ARGS",
    };
    for (names) |name| {
        node_shared.state_set(rt, state, name, type_error);
    }
    const encoder = try encoding.create_text_encoder_class(rt, state);
    node_shared.state_set(rt, state, "TextEncoder", encoder);
    const decoder = try encoding.create_text_decoder_class(rt, state);
    node_shared.state_set(rt, state, "TextDecoder", decoder);
    return state;
}

//
// Makes a Uint8Array holding `bytes` through the global constructor.
//
fn bytes_array(rt: *Runtime, bytes: []const u8) !Value {
    const made = try encoding.make_uint8_array(rt, bytes.len);
    for (bytes, 0..) |byte, index| {
        try node_shared.array_set(rt, made, index, value_module.from_number(@floatFromInt(byte)));
    }
    return made;
}

test "TextEncoder encodes UTF-8 and encodeInto stops at the destination's end" {
    //
    // encode gives the UTF-8 bytes of a string with a multi-byte character, and
    // encodeInto writes what fits whole and counts the units read.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const encoder_class = try node_shared.state_get(rt, state, "TextEncoder");
    const encoder = try function.construct(rt, encoder_class, &.{}, encoder_class);
    try testing.expect(holds(rt, try property(rt, encoder, "encoding"), "utf-8"));
    const encode = try property(rt, encoder, "encode");
    const text = string.string_from_wtf8(rt, "héllo");
    const bytes = try function.call(rt, encode, encoder, &.{text});
    try testing.expectEqual(@as(u64, 6), try node_shared.array_length(rt, bytes));
    try testing.expectEqual(@as(f64, 0xc3), value_module.to_number_unchecked(
        try node_shared.array_at(rt, bytes, 1),
    ));
    const destination = try encoding.make_uint8_array(rt, 3);
    const encode_into = try property(rt, encoder, "encodeInto");
    const result = try function.call(rt, encode_into, encoder, &.{ text, destination });
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(
        try property(rt, result, "read"),
    ));
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(
        try property(rt, result, "written"),
    ));
}

test "TextDecoder reads UTF-8, UTF-16LE and windows-1252, with labels and a BOM" {
    //
    // Each encoding decodes its bytes, a label names its encoding, a leading byte order
    // mark is left out, and an unknown label throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const decoder_class = try node_shared.state_get(rt, state, "TextDecoder");
    const decoder = try function.construct(rt, decoder_class, &.{}, decoder_class);
    try testing.expect(holds(rt, try property(rt, decoder, "encoding"), "utf-8"));
    const decode = try property(rt, decoder, "decode");
    const marked = try bytes_array(rt, &.{ 0xef, 0xbb, 0xbf, 0x68, 0xff, 0x69 });
    const text = try function.call(rt, decode, decoder, &.{marked});
    try testing.expectEqual(@as(u32, 3), string.length_of(text));
    const latin = string.string_from_latin1(rt, "latin1");
    const windows = try function.construct(rt, decoder_class, &.{latin}, decoder_class);
    try testing.expect(holds(rt, try property(rt, windows, "encoding"), "windows-1252"));
    const windows_decode = try property(rt, windows, "decode");
    const high = try bytes_array(rt, &.{0x80});
    const euro = try function.call(rt, windows_decode, windows, &.{high});
    try testing.expectEqual(@as(u16, 0x20ac), string.unit_at(string.units_of(rt, euro), 0));
    const utf16_label = string.string_from_latin1(rt, "utf-16le");
    const utf16 = try function.construct(rt, decoder_class, &.{utf16_label}, decoder_class);
    const utf16_decode = try property(rt, utf16, "decode");
    const pair = try bytes_array(rt, &.{ 0x68, 0, 0x69, 0 });
    const hi = try function.call(rt, utf16_decode, utf16, &.{pair});
    try testing.expect(holds(rt, hi, "hi"));
    const unknown = string.string_from_latin1(rt, "nope");
    try testing.expectError(
        error.Thrown,
        function.construct(rt, decoder_class, &.{unknown}, decoder_class),
    );
    rt.pending_exception = value_module.undefined_value;
}

test "utf8_sequence, write_utf8 and encoding_of_label" {
    //
    // A lead byte gives its sequence or none, write_utf8 writes each size, and a label
    // with spaces and capitals names its encoding.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(@as(u64, 1), encoding.utf8_sequence(0xc3).needed);
    try testing.expectEqual(@as(u64, 0), encoding.utf8_sequence(0xff).needed);
    try testing.expectEqual(@as(u32, 0xa0), encoding.utf8_sequence(0xe0).lower);
    var bytes: [4]u8 = undefined;
    try testing.expectEqual(@as(u64, 3), encoding.write_utf8(0x20ac, &bytes));
    try testing.expectEqual(@as(u8, 0xe2), bytes[0]);
    try testing.expectEqual(@as(u64, 4), encoding.write_utf8(0x1f600, &bytes));
    try testing.expectEqual(@as(u8, 0xf0), bytes[0]);
    const label = string.string_from_latin1(rt, " UTF8 ");
    const found = try encoding.encoding_of_label(rt, label);
    try testing.expectEqualStrings("utf-8", found.?);
    const missing = string.string_from_latin1(rt, "utf-7");
    try testing.expect((try encoding.encoding_of_label(rt, missing)) == null);
}

test "atob and btoa round-trip and throw for bad characters" {
    //
    // btoa encodes, atob decodes with whitespace and missing padding forgiven, and a
    // character outside the alphabet throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const btoa_function = node_shared.make_plain_function(rt, encoding.btoa, "btoa", 1, state);
    const atob_function = node_shared.make_plain_function(rt, encoding.atob, "atob", 1, state);
    const plain = string.string_from_latin1(rt, "hello");
    const encoded = try function.call(
        rt,
        btoa_function,
        value_module.undefined_value,
        &.{plain},
    );
    try testing.expect(holds(rt, encoded, "aGVsbG8="));
    const spaced = string.string_from_latin1(rt, " aGV sbG8 ");
    const decoded = try function.call(
        rt,
        atob_function,
        value_module.undefined_value,
        &.{spaced},
    );
    try testing.expect(holds(rt, decoded, "hello"));
    const bad = string.string_from_latin1(rt, "ab=c");
    try testing.expectError(
        error.Thrown,
        function.call(rt, atob_function, value_module.undefined_value, &.{bad}),
    );
    rt.pending_exception = value_module.undefined_value;
    try testing.expectEqual(@as(?u32, 0), encoding.base64_value('A'));
    try testing.expect(encoding.base64_value('!') == null);
    try testing.expect(encoding.is_ascii_whitespace(' '));
    try testing.expect(!encoding.is_ascii_whitespace('a'));
}
