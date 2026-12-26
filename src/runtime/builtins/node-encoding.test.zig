//
// Tests node-encoding.zig, node:internal/encoding, through the native module harness, as
// a compiled program reaches TextEncoder and TextDecoder: the label map, the classes'
// shape, encode and encodeInto with their checks, and decode on its UTF-8, single-byte
// and UTF-16 paths, streamed and flushed, with the checks encoding.js makes.
//

const std = @import("std");
const function = @import("../function.zig");
const node_encoding = @import("node-encoding.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_encoding_util_test = @import("node-encoding-util.test.zig");
const node_modules_test = @import("node-modules.test.zig");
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
const text = test_runtime.text;

//
// The harness and the two classes.
//
const Fixture = struct {
    host: test_runtime.TestRuntime,
    modules: node_modules_test.NativeModules,
    encoder_class: Value,
    decoder_class: Value,

    //
    // Sets the fixture up.
    //
    fn init(self: *Fixture) !void {
        self.host.init();
        try self.modules.init(self.host.rt);
        self.encoder_class = self.modules.export_of("node:internal/encoding", "TextEncoder");
        self.decoder_class = self.modules.export_of("node:internal/encoding", "TextDecoder");
    }

    //
    // Tears the fixture down.
    //
    fn deinit(self: *Fixture) void {
        self.modules.deinit(self.host.rt);
        self.host.deinit();
    }

    //
    // Makes a TextDecoder with `arguments`.
    //
    fn decoder(self: *Fixture, arguments: []const Value) !Value {
        return function.construct(self.host.rt, self.decoder_class, arguments, self.decoder_class);
    }
};

//
// Returns the text of a string value, which the caller frees.
//
fn text_of(rt: *Runtime, value: Value) ![]u8 {
    try testing.expect(value_module.is_string(value));
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(testing.allocator);
    try string.append_utf8(rt, &out, testing.allocator, value, false);
    return out.toOwnedSlice(testing.allocator);
}

//
// Checks that `value` is the string whose UTF-8 is `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    const bytes = try text_of(rt, value);
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings(expected, bytes);
}

//
// Checks that `outcome` threw an error whose code is `code`, or a plain TypeError when
// `code` is empty, with `message`.
//
fn expect_thrown(rt: *Runtime, outcome: test_runtime.Outcome, code: []const u8, message: []const u8) !void {
    try testing.expect(outcome == .thrown);
    if (code.len > 0) {
        try expect_text(rt, try node_shared.property(rt, outcome.thrown, "code"), code);
    }
    try expect_text(rt, try node_shared.property(rt, outcome.thrown, "message"), message);
}

//
// Calls `decoder.decode(bytes, options)`.
//
fn decode(rt: *Runtime, decoder: Value, bytes: []const u8, options: Value) !Value {
    const input = try node_encoding_util_test.uint8_array_of(rt, bytes);
    return node_shared.call_method(rt, decoder, "decode", &.{ input, options });
}

//
// Makes `{ name: value }`.
//
fn options_of(rt: *Runtime, name: []const u8, value: Value) Value {
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, name, value, 0b111);
    return made;
}

test "getEncodingFromLabel reads the label map, lower-cased and trimmed of ASCII whitespace" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    try testing.expectEqual(@as(usize, 228), node_encoding.encodings.len);
    const from_label = fixture.modules.export_of("node:internal/encoding", "getEncodingFromLabel");
    const cases = [_][2][]const u8{
        .{ "utf8", "utf-8" },
        .{ " UTF-8\t", "utf-8" },
        .{ "latin1", "windows-1252" },
        .{ "UTF-16", "utf-16le" },
        .{ "csisolatin2", "iso-8859-2" },
        .{ "x-user-defined", "x-user-defined" },
    };
    for (cases) |case| {
        try expect_text(rt, try function.call(rt, from_label, undefined_value, &.{text(rt, case[0])}), case[1]);
    }
    try testing.expectEqual(undefined_value, try function.call(rt, from_label, undefined_value, &.{text(rt, "nope")}));
    // String.prototype.trim's other spaces are not trimmed.
    const no_break = string.string_from_utf16(rt, &.{ 'u', 't', 'f', '8', 0xa0 });
    try testing.expectEqual(undefined_value, try function.call(rt, from_label, undefined_value, &.{no_break}));
    try testing.expect(node_encoding.is_ascii_whitespace(0x0c));
    try testing.expect(!node_encoding.is_ascii_whitespace(0x0b));
}

test "TextEncoder encodes, writes into a view as node's encodeInto does, and checks its receiver" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const encoder = try function.construct(rt, fixture.encoder_class, &.{}, fixture.encoder_class);
    try expect_text(rt, try node_shared.property(rt, encoder, "encoding"), "utf-8");
    const bytes = try node_shared.call_method(rt, encoder, "encode", &.{string.string_from_wtf8(rt, "h\xc3\xa9")});
    try testing.expectEqualSlices(u8, "h\xc3\xa9", node_encoding_util.view_bytes(bytes));
    const nothing = try node_shared.call_method(rt, encoder, "encode", &.{});
    try testing.expectEqual(@as(usize, 0), node_encoding_util.view_bytes(nothing).len);
    const long = try node_shared.call_method(rt, encoder, "encode", &.{text(rt, "a" ** 40 ++ "\xe9")});
    try testing.expectEqual(@as(usize, 42), node_encoding_util.view_bytes(long).len);
    const destination = try node_encoding_util_test.uint8_array_of(rt, "\x00\x00\x00");
    const result = try node_shared.call_method(rt, encoder, "encodeInto", &.{ string.string_from_wtf8(rt, "h\xc3\xa9\xc3\xa9"), destination });
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(try node_shared.property(rt, result, "read")));
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(try node_shared.property(rt, result, "written")));
    const not_string = test_runtime.outcome_of(rt, node_shared.call_method(rt, encoder, "encodeInto", &.{ value_module.from_number(1), destination }));
    try expect_thrown(rt, not_string, "ERR_INVALID_ARG_TYPE", "The \"src\" argument must be of type string. Received type number (1)");
    const no_view = test_runtime.outcome_of(rt, node_shared.call_method(rt, encoder, "encodeInto", &.{ text(rt, "a"), value_module.null_value }));
    try expect_thrown(rt, no_view, "ERR_INVALID_ARG_TYPE", "The \"dest\" argument must be an instance of Uint8Array. Received null");
    const plain = object.create_plain_object(rt);
    const encode = try node_shared.property(rt, encoder, "encode");
    const wrong = test_runtime.outcome_of(rt, function.call(rt, encode, plain, &.{}));
    try expect_thrown(rt, wrong, "", "Receiver must be an instance of class TextEncoder");
    const prototype = try node_shared.property(rt, fixture.encoder_class, "prototype");
    const getter = try node_shared.call_method(rt, try node_shared.read_global(rt, "Object"), "getOwnPropertyDescriptor", &.{ prototype, text(rt, "encoding") });
    const read = test_runtime.outcome_of(rt, function.call(rt, try node_shared.property(rt, getter, "get"), plain, &.{}));
    try expect_thrown(rt, read, "", "Cannot read private member #encoding from an object whose class did not declare it");
    const called = test_runtime.outcome_of(rt, function.call(rt, fixture.encoder_class, undefined_value, &.{}));
    try expect_thrown(rt, called, "", "Class constructor TextEncoder cannot be invoked without 'new'");
}

test "TextDecoder takes its options and state as encoding.js does" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const decoder = try fixture.decoder(&.{ text(rt, "latin1"), options_of(rt, "fatal", value_module.true_value) });
    try expect_text(rt, try node_shared.property(rt, decoder, "encoding"), "windows-1252");
    try testing.expectEqual(value_module.true_value, try node_shared.property(rt, decoder, "fatal"));
    try testing.expectEqual(value_module.false_value, try node_shared.property(rt, decoder, "ignoreBOM"));
    const symbols = try node_shared.call_method(rt, try node_shared.read_global(rt, "Object"), "getOwnPropertySymbols", &.{decoder});
    try testing.expectEqual(@as(u64, 9), try node_shared.array_length(rt, symbols));
    const utf8 = try fixture.decoder(&.{});
    const utf8_symbols = try node_shared.call_method(rt, try node_shared.read_global(rt, "Object"), "getOwnPropertySymbols", &.{utf8});
    try testing.expectEqual(@as(u64, 10), try node_shared.array_length(rt, utf8_symbols));
    const bad_options = test_runtime.outcome_of(rt, fixture.decoder(&.{ text(rt, "utf-8"), value_module.from_number(5) }));
    try expect_thrown(rt, bad_options, "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object. Received type number (5)");
    const unknown = test_runtime.outcome_of(rt, fixture.decoder(&.{text(rt, "nope")}));
    try expect_thrown(rt, unknown, "ERR_ENCODING_NOT_SUPPORTED", "The \"nope\" encoding is not supported");
    const no_icu = test_runtime.outcome_of(rt, fixture.decoder(&.{text(rt, "shift_jis")}));
    try expect_thrown(rt, no_icu, "ERR_ENCODING_NOT_SUPPORTED", "The \"shift_jis\" encoding is not supported");
    const null_options = try fixture.decoder(&.{ text(rt, "utf-8"), value_module.null_value });
    try testing.expectEqual(value_module.false_value, try node_shared.property(rt, null_options, "fatal"));
    const decode_fn = try node_shared.property(rt, decoder, "decode");
    const wrong = test_runtime.outcome_of(rt, function.call(rt, decode_fn, object.create_plain_object(rt), &.{}));
    try expect_thrown(rt, wrong, "ERR_INVALID_THIS", "Value of \"this\" must be of type TextDecoder");
    const get_utf8 = fixture.modules.export_of("node:internal/encoding", "getUtf8Decoder");
    const shared = try function.call(rt, get_utf8, undefined_value, &.{});
    try testing.expectEqual(shared, try function.call(rt, get_utf8, undefined_value, &.{}));
}

test "TextDecoder's UTF-8 path drops a BOM, streams a split character and checks fatal input" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const decoder = try fixture.decoder(&.{});
    const none = object.create_plain_object(rt);
    try expect_text(rt, try decode(rt, decoder, "\xef\xbb\xbfA\xff", none), "A\xef\xbf\xbd");
    const streaming = options_of(rt, "stream", value_module.true_value);
    try expect_text(rt, try decode(rt, decoder, "\xe2\x82", streaming), "");
    try expect_text(rt, try decode(rt, decoder, "\xacB", streaming), "\xe2\x82\xacB");
    try expect_text(rt, try decode(rt, decoder, "\xe2", none), "\xef\xbf\xbd");
    const fatal = try fixture.decoder(&.{ text(rt, "utf-8"), options_of(rt, "fatal", value_module.true_value) });
    const bad = test_runtime.outcome_of(rt, decode(rt, fatal, "\xff", none));
    try expect_thrown(rt, bad, "ERR_ENCODING_INVALID_ENCODED_DATA", "The encoded data was not valid for encoding utf-8");
    const not_bytes = test_runtime.outcome_of(rt, node_shared.call_method(rt, decoder, "decode", &.{text(rt, "x")}));
    try expect_thrown(rt, not_bytes, "ERR_INVALID_ARG_TYPE", "The \"list\" argument must be an instance of SharedArrayBuffer, ArrayBuffer or ArrayBufferView.");
    const streamed_bad = test_runtime.outcome_of(rt, node_shared.call_method(rt, decoder, "decode", &.{ text(rt, "x"), streaming }));
    try testing.expect(streamed_bad == .thrown);
    try expect_text(rt, try node_shared.call_method(rt, decoder, "decode", &.{}), "");
}

test "TextDecoder's single-byte and UTF-16 paths decode as node's do" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const rt = fixture.host.rt;
    const none = object.create_plain_object(rt);
    const windows = try fixture.decoder(&.{text(rt, "windows-1252")});
    try expect_text(rt, try decode(rt, windows, "\x80\x81", none), "\xe2\x82\xac\xc2\x81");
    const utf16 = try fixture.decoder(&.{text(rt, "utf-16le")});
    try expect_text(rt, try decode(rt, utf16, "\xff\xfeA\x00\x00\xd8", none), "A\xef\xbf\xbd");
    const streaming = options_of(rt, "stream", value_module.true_value);
    try expect_text(rt, try decode(rt, utf16, "A", streaming), "");
    try expect_text(rt, try decode(rt, utf16, "\x00", none), "A");
    const big = try fixture.decoder(&.{ text(rt, "utf-16be"), options_of(rt, "fatal", value_module.true_value) });
    try expect_text(rt, try decode(rt, big, "\x00A", none), "A");
    const bad = test_runtime.outcome_of(rt, decode(rt, big, "\x00A\xd8", none));
    try expect_thrown(rt, bad, "ERR_ENCODING_INVALID_ENCODED_DATA", "The encoded data was not valid for encoding utf-16be");
    const kept = try fixture.decoder(&.{ text(rt, "utf-16le"), options_of(rt, "ignoreBOM", value_module.true_value) });
    try expect_text(rt, try decode(rt, kept, "\xff\xfeA\x00", none), "\xef\xbb\xbfA");
    try testing.expectEqual(value_module.true_value, try node_shared.property(rt, kept, "ignoreBOM"));
}
