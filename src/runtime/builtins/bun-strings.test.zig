//
// Tests bun-strings.zig: the functions on the Bun object, how they read their arguments and
// options, and the errors they throw, against results of Bun 1.4.5.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const bun_strings = @import("bun-strings.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = value_module.from_number;
const text = node_shared.text_value;

//
// Makes an object with the text functions on it.
//
fn make_bun(rt: *Runtime) !Value {
    const bun = object.create_plain_object(rt);
    try bun_strings.define_strings(rt, bun, node_shared.make_state(rt));
    return bun;
}

//
// Checks that a call returns a string with the Latin-1 text `expected`.
//
fn expect_text(
    rt: *Runtime,
    bun: Value,
    name: []const u8,
    arguments: []const Value,
    expected: []const u8,
) !void {
    const result = try node_shared.call_method(rt, bun, name, arguments);
    try testing.expect(value_module.is_string(result));
    try testing.expect(string.equals_latin1(rt, result, expected));
}

//
// Checks that a call returns the number `expected`.
//
fn expect_number(
    rt: *Runtime,
    bun: Value,
    name: []const u8,
    arguments: []const Value,
    expected: f64,
) !void {
    const result = try node_shared.call_method(rt, bun, name, arguments);
    try testing.expectEqual(number(expected), result);
}

//
// Makes an object with one property.
//
fn make_options(rt: *Runtime, name: []const u8, value: Value) Value {
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, name, value, property_table.attribute.default_data);
    return options;
}

test "measures and strips text with its options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try make_bun(rt);
    const red = text(rt, "\x1b[31mred\x1b[39m");
    try expect_number(rt, bun, "stringWidth", &.{}, 0);
    try expect_number(rt, bun, "stringWidth", &.{red}, 3);
    try expect_number(rt, bun, "stringWidth", &.{value_module.null_value}, 4);
    const counted = make_options(rt, "countAnsiEscapeCodes", value_module.true_value);
    try expect_number(rt, bun, "stringWidth", &.{ red, counted }, 11);
    const sign = text(rt, "\xa7");
    const empty = make_options(rt, "ambiguousIsNarrow", text(rt, ""));
    try expect_number(rt, bun, "stringWidth", &.{ sign, empty }, 1);
    const wide = make_options(rt, "ambiguousIsNarrow", number(0));
    try expect_number(rt, bun, "stringWidth", &.{ sign, wide }, 2);
    try expect_text(rt, bun, "stripANSI", &.{red}, "red");
    try expect_text(rt, bun, "stripANSI", &.{}, "undefined");
}

test "an option comes from a prototype but not from Object.prototype" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try make_bun(rt);
    const sign = text(rt, "\xa7");
    const name = "ambiguousIsNarrow";
    const inherited = object.create_object(rt, make_options(rt, name, number(0)));
    try expect_number(rt, bun, "stringWidth", &.{ sign, inherited }, 2);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const attributes = property_table.attribute.default_data;
    node_shared.define_data(rt, object_prototype, name, number(0), attributes);
    const plain = object.create_plain_object(rt);
    try expect_number(rt, bun, "stringWidth", &.{ sign, plain }, 1);
}

test "slices and wraps with every form of the options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try make_bun(rt);
    const hello = text(rt, "hello world");
    const dots = text(rt, "..");
    const sliced = [_]Value{ hello, number(0), number(6) };
    try expect_text(rt, bun, "sliceAnsi", &sliced, "hello ");
    try expect_text(rt, bun, "sliceAnsi", &(sliced ++ .{dots}), "hell..");
    const options = make_options(rt, "ellipsis", dots);
    try expect_text(rt, bun, "sliceAnsi", &(sliced ++ .{options}), "hell..");
    try expect_text(rt, bun, "sliceAnsi", &.{ hello, number(-5) }, "world");
    try expect_text(rt, bun, "wrapAnsi", &.{ hello, number(5) }, "hello\nworld");
    try expect_text(rt, bun, "wrapAnsi", &.{hello}, "hello world");
    const hard = make_options(rt, "hard", value_module.true_value);
    try expect_text(rt, bun, "wrapAnsi", &.{ hello, number(4), hard }, "hell\no wo\nrld");
}

test "escapes HTML" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try make_bun(rt);
    const markup = text(rt, "<a href=\"x\">'&'</a>");
    const escaped = "&lt;a href=&quot;x&quot;&gt;&#x27;&amp;&#x27;&lt;/a&gt;";
    try expect_text(rt, bun, "escapeHTML", &.{markup}, escaped);
    try expect_text(rt, bun, "escapeHTML", &.{number(5)}, "5");
}

test "finds the next line in bytes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try make_bun(rt);
    const constructor = try node_shared.read_global(rt, "Uint8Array");
    const bytes = try function.construct(rt, constructor, &.{number(5)}, constructor);
    try object.set_property(rt, bytes, object.index_key(1), number('\n'));
    try object.set_property(rt, bytes, object.index_key(3), number('\n'));
    try expect_number(rt, bun, "indexOfLine", &.{bytes}, 1);
    try expect_number(rt, bun, "indexOfLine", &.{ bytes, number(2) }, 3);
    try expect_number(rt, bun, "indexOfLine", &.{ bytes, bigint.from_number(rt, 2) }, 3);
    try expect_number(rt, bun, "indexOfLine", &.{ bytes, number(-5) }, 1);
    try expect_number(rt, bun, "indexOfLine", &.{ bytes, number(9) }, -1);
    const thrown = node_shared.call_method(rt, bun, "indexOfLine", &.{text(rt, "a\n")});
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, thrown), "TypeError");
}
