//
// Tests of node-serdes.zig: the version header, a round trip of every kind of value the
// format holds, shared and circular references, and bytes that are not a serialized
// value.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const serdes = @import("node-serdes.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

fn number(value: f64) Value {
    return value_module.from_number(value);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

fn construct(rt: *Runtime, name: []const u8, arguments: []const Value) !Value {
    const constructor = try node_shared.read_global(rt, name);
    return function.construct(rt, constructor, arguments, constructor);
}

fn call_global(rt: *Runtime, name: []const u8, arguments: []const Value) !Value {
    return function.call(rt, try node_shared.read_global(rt, name), undefined_value, arguments);
}

//
// Serializes `value` and reads it back.
//
fn round_trip(rt: *Runtime, value: Value) !Value {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    try serdes.serialize(rt, value, &bytes);
    try testing.expectEqual(serdes.version_tag, bytes.items[0]);
    try testing.expectEqual(serdes.version, bytes.items[1]);
    return serdes.deserialize(rt, bytes.items);
}

test "the version header is V8's tag and version 15" {
    try testing.expectEqual(@as(u8, 0xFF), serdes.version_tag);
    try testing.expectEqual(@as(u8, 15), serdes.version);
}

test "primitives come back as themselves" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    for ([_]Value{ undefined_value, null_value, true_value, false_value }) |held| {
        try testing.expectEqual(held, try round_trip(rt, held));
    }
    for ([_]f64{ 0, 1, -1, 2147483647, -2147483648, 2147483648, 0.5, -0.0, std.math.inf(f64) }) |held| {
        const back = try round_trip(rt, number(held));
        const read = value_module.to_number_unchecked(back);
        try testing.expectEqual(held, read);
        try testing.expectEqual(std.math.signbit(held), std.math.signbit(read));
    }
    const nan = value_module.to_number_unchecked(try round_trip(rt, number(std.math.nan(f64))));
    try testing.expect(std.math.isNan(nan));
    try expect_text(rt, try round_trip(rt, text(rt, "plain")), "plain");
    const wide = string.string_from_utf16(rt, &.{ 'h', 0x20AC, 'i' });
    try testing.expect(string.equals(rt, wide, try round_trip(rt, wide)));
    for ([_]f64{ 0, 255, -4096, 1e20 }) |held| {
        const big = bigint.from_number(rt, held);
        const back = try round_trip(rt, big);
        try testing.expect(value_module.is_bigint(back));
        try testing.expect(bigint.compare_with_number(back, held) == .eq);
    }
    // A symbol was refused by the clone before the writer, so it is written as undefined.
    const symbol = try call_global(rt, "Symbol", &.{});
    try testing.expectEqual(undefined_value, try round_trip(rt, symbol));
}

test "objects, arrays, maps, sets, dates, regular expressions and wrappers come back" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const root = object.create_plain_object(rt);
    try node_shared.set_property(rt, root, "name", text(rt, "root"));
    try node_shared.set_property(rt, root, "7", number(7));

    const list = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, list, number(1));
    try node_shared.array_set(rt, list, 3, number(4));
    try node_shared.set_property(rt, list, "extra", true_value);
    try node_shared.set_property(rt, root, "list", list);

    const map = try construct(rt, "Map", &.{});
    _ = try node_shared.call_method(rt, map, "set", &.{ text(rt, "k"), number(2) });
    try node_shared.set_property(rt, root, "map", map);
    const set = try construct(rt, "Set", &.{});
    _ = try node_shared.call_method(rt, set, "add", &.{text(rt, "member")});
    try node_shared.set_property(rt, root, "set", set);
    try node_shared.set_property(rt, root, "date", try construct(rt, "Date", &.{number(86400000)}));
    try node_shared.set_property(rt, root, "pattern", try construct(rt, "RegExp", &.{ text(rt, "a+b"), text(rt, "dgimsuy") }));
    try node_shared.set_property(rt, root, "yes", try call_global(rt, "Object", &.{true_value}));
    try node_shared.set_property(rt, root, "no", try call_global(rt, "Object", &.{false_value}));
    try node_shared.set_property(rt, root, "count", try call_global(rt, "Object", &.{number(3.5)}));
    try node_shared.set_property(rt, root, "word", try call_global(rt, "Object", &.{text(rt, "boxed")}));
    try node_shared.set_property(rt, root, "huge", try call_global(rt, "Object", &.{bigint.from_number(rt, -9)}));
    // The same object twice is one object when read back, and a cycle stays a cycle.
    const shared = object.create_plain_object(rt);
    try node_shared.set_property(rt, root, "first", shared);
    try node_shared.set_property(rt, root, "second", shared);
    try node_shared.set_property(rt, root, "self", root);

    const back = try round_trip(rt, root);
    try expect_text(rt, try get(rt, back, "name"), "root");
    try testing.expectEqual(number(7), try get(rt, back, "7"));
    const list_back = try get(rt, back, "list");
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, list_back));
    try testing.expectEqual(number(1), try node_shared.array_at(rt, list_back, 0));
    try testing.expect(!try object.has_property(rt, list_back, object.index_key(1)));
    try testing.expectEqual(number(4), try node_shared.array_at(rt, list_back, 3));
    try testing.expectEqual(true_value, try get(rt, list_back, "extra"));
    const map_back = try get(rt, back, "map");
    try testing.expectEqual(number(2), try node_shared.call_method(rt, map_back, "get", &.{text(rt, "k")}));
    try testing.expectEqual(true_value, try node_shared.call_method(rt, try get(rt, back, "set"), "has", &.{text(rt, "member")}));
    try testing.expectEqual(number(86400000), try node_shared.call_method(rt, try get(rt, back, "date"), "getTime", &.{}));
    const pattern = try get(rt, back, "pattern");
    try expect_text(rt, try get(rt, pattern, "source"), "a+b");
    try expect_text(rt, try get(rt, pattern, "flags"), "dgimsuy");
    try testing.expectEqual(true_value, try node_shared.call_method(rt, try get(rt, back, "yes"), "valueOf", &.{}));
    try testing.expectEqual(false_value, try node_shared.call_method(rt, try get(rt, back, "no"), "valueOf", &.{}));
    try testing.expectEqual(number(3.5), try node_shared.call_method(rt, try get(rt, back, "count"), "valueOf", &.{}));
    try expect_text(rt, try node_shared.call_method(rt, try get(rt, back, "word"), "valueOf", &.{}), "boxed");
    const huge = try node_shared.call_method(rt, try get(rt, back, "huge"), "valueOf", &.{});
    try testing.expect(bigint.compare_with_number(huge, -9) == .eq);
    try testing.expectEqual(try get(rt, back, "first"), try get(rt, back, "second"));
    try testing.expect(try get(rt, back, "first") != shared);
    try testing.expectEqual(back, try get(rt, back, "self"));
}

test "buffers and views keep their bytes, and views share a buffer read once" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const buffer = try construct(rt, "ArrayBuffer", &.{number(8)});
    const bytes = try construct(rt, "Uint8Array", &.{buffer});
    for (0..8) |index| {
        try node_shared.array_set(rt, bytes, index, number(@floatFromInt(index * 3)));
    }
    const words = try construct(rt, "Uint16Array", &.{ buffer, number(2), number(2) });
    const view = try construct(rt, "DataView", &.{ buffer, number(4) });
    const floats = try construct(rt, "Float64Array", &.{number(1)});
    const holder = node_shared.make_array(rt);
    for ([_]Value{ buffer, bytes, words, view, floats, bytes }) |item| {
        _ = try node_shared.array_push(rt, holder, item);
    }
    const back = try round_trip(rt, holder);
    const buffer_back = try node_shared.array_at(rt, back, 0);
    const bytes_back = try node_shared.array_at(rt, back, 1);
    const words_back = try node_shared.array_at(rt, back, 2);
    const view_back = try node_shared.array_at(rt, back, 3);
    try testing.expectEqual(number(8), try get(rt, buffer_back, "byteLength"));
    try testing.expectEqual(buffer_back, try get(rt, bytes_back, "buffer"));
    try testing.expectEqual(buffer_back, try get(rt, words_back, "buffer"));
    try testing.expectEqual(buffer_back, try get(rt, view_back, "buffer"));
    try testing.expectEqual(number(21), try node_shared.array_at(rt, bytes_back, 7));
    try testing.expectEqual(number(2), try get(rt, words_back, "byteOffset"));
    try testing.expectEqual(number(2), try get(rt, words_back, "length"));
    try testing.expectEqual(number(4), try get(rt, view_back, "byteOffset"));
    try testing.expectEqual(number(12), try node_shared.call_method(rt, view_back, "getUint8", &.{number(0)}));
    try testing.expectEqual(number(8), try get(rt, try node_shared.array_at(rt, back, 4), "byteLength"));
    try testing.expectEqual(bytes_back, try node_shared.array_at(rt, back, 5));
}

test "errors keep their kind, message, stack and cause" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const names = [_][]const u8{ "Error", "EvalError", "RangeError", "ReferenceError", "SyntaxError", "TypeError", "URIError" };
    for (names) |name| {
        const made = try construct(rt, name, &.{text(rt, "went wrong")});
        const back = try round_trip(rt, made);
        try expect_text(rt, try get(rt, back, "name"), name);
        try expect_text(rt, try get(rt, back, "message"), "went wrong");
        try testing.expect(value_module.is_string(try get(rt, back, "stack")));
    }
    // A cause, here the error itself, and no message.
    const bare = try construct(rt, "Error", &.{});
    try node_shared.set_property(rt, bare, "cause", bare);
    const back = try round_trip(rt, bare);
    try testing.expectEqual(back, try get(rt, back, "cause"));
    var descriptor: object.PropertyDescriptor = undefined;
    try testing.expect(!try object.get_own_property(rt, back, define.key_of(rt, "message"), &descriptor));
}

test "bytes that are not a serialized value throw node's error" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const cases = [_][]const u8{
        "",
        "\x01\x0f",
        "\xff\x0e_",
        "\xff\x0f",
        "\xff\x0fQ",
        "\xff\x0f\"\x05ab",
        "\xff\x0fr?",
        "\xff\x0f^\x09",
        "\xff\x0fI\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff",
    };
    for (cases) |bytes| {
        const outcome = test_runtime.outcome_of(rt, serdes.deserialize(rt, bytes));
        try testing.expect(outcome == .thrown);
        try expect_text(rt, try get(rt, outcome.thrown, "message"), "Unable to deserialize cloned data.");
    }
    // Padding bytes before a tag are skipped, as V8 skips them.
    try testing.expectEqual(null_value, try serdes.deserialize(rt, "\xff\x0f\x00\x00\x30"));
}
