//
// Tests bun-inspect.zig and the files it prints errors, elements and tables with: values built in
// a full runtime print as Bun 1.4.5 prints them, which each expected text was taken from.
//

const std = @import("std");
const bun_inspect = @import("bun-inspect.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns a number value.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Returns an object with the names and values given, in their order.
//
fn object_of(rt: *Runtime, entries: []const struct { []const u8, Value }) !Value {
    const made = object.create_plain_object(rt);
    for (entries) |entry| {
        try node_shared.set_property(rt, made, entry[0], entry[1]);
    }
    return made;
}

//
// Returns an array of the values given.
//
fn array_of(rt: *Runtime, values: []const Value) !Value {
    const made = node_shared.make_array(rt);
    for (values) |value| {
        _ = try node_shared.array_push(rt, made, value);
    }
    return made;
}

//
// Calls `Global(...arguments)` with new.
//
fn construct(rt: *Runtime, name: []const u8, arguments: []const Value) !Value {
    const constructor = try node_shared.read_global(rt, name);
    return function.construct(rt, constructor, arguments, constructor);
}

//
// Checks the text Bun.inspect, or its function `name`, gives for the arguments.
//
fn expect_call(
    rt: *Runtime,
    bun: Value,
    name: ?[]const u8,
    arguments: []const Value,
    expected: []const u8,
) !void {
    var called = try node_shared.property(rt, bun, "inspect");
    if (name) |found| {
        called = try node_shared.property(rt, called, found);
    }
    const shown = try function.call(rt, called, undefined_value, arguments);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try string.append_utf8(rt, &text, testing.allocator, shown, true);
    try testing.expectEqualStrings(expected, text.items);
}

//
// Returns an object that holds Bun.inspect.
//
fn bun_of(rt: *Runtime) !Value {
    const bun = object.create_plain_object(rt);
    try bun_inspect.define_inspect(rt, bun, node_shared.make_state(rt));
    return bun;
}

test "objects, arrays and primitives print as Bun prints them" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try bun_of(rt);
    const text = node_shared.text_value(rt, "two");
    const list = try array_of(rt, &.{ number(1), number(2), number(3) });
    const inner = try object_of(rt, &.{.{ "f", object.create_plain_object(rt) }});
    const outer = try object_of(rt, &.{ .{ "a", number(1) }, .{ "b", text }, .{ "c", list } });
    try node_shared.set_property(rt, outer, "d-e", inner);
    const expected = "{\n  a: 1,\n  b: \"two\",\n  c: [ 1, 2, 3 ],\n  \"d-e\": {\n    f: {},\n  },\n}";
    try expect_call(rt, bun, null, &.{outer}, expected);
    const compact = try object_of(rt, &.{.{ "compact", value_module.true_value }});
    const one_line = "{ a: 1, b: \"two\", c: [ 1, 2, 3 ], \"d-e\": { f: {} } }";
    try expect_call(rt, bun, null, &.{ outer, compact }, one_line);
    try expect_call(rt, bun, null, &.{ inner, number(0) }, "{\n  f: [Object ...],\n}");
    const sorted = try object_of(rt, &.{.{ "sorted", value_module.true_value }});
    const mixed = try object_of(rt, &.{ .{ "b", number(1) }, .{ "a", number(-0.0) } });
    try expect_call(rt, bun, null, &.{ mixed, sorted }, "{\n  a: -0,\n  b: 1,\n}");
    try node_shared.set_property(rt, mixed, "self", mixed);
    const circular = "{\n  b: 1,\n  a: -0,\n  self: [Circular],\n}";
    try expect_call(rt, bun, null, &.{mixed}, circular);
    try expect_call(rt, bun, null, &.{try array_of(rt, &.{undefined_value})}, "[ undefined ]");
    try expect_call(rt, bun, null, &.{}, "");
}

test "sparse and long arrays count holes and break lines" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try bun_of(rt);
    const sparse = node_shared.make_array(rt);
    try node_shared.array_set(rt, sparse, 0, number(1));
    try node_shared.array_set(rt, sparse, 3, number(2));
    try node_shared.set_property(rt, sparse, "length", number(5));
    try expect_call(rt, bun, null, &.{sparse}, "[ 1, 2 x empty items, 2, empty item ]");
    const long = node_shared.make_array(rt);
    for (1..12) |index| {
        _ = try node_shared.array_push(rt, long, number(@floatFromInt(index)));
    }
    const expected = "[\n  1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11\n]";
    try expect_call(rt, bun, null, &.{long}, expected);
}

test "built-in objects print by their kind" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try bun_of(rt);
    const pair = try array_of(rt, &.{ node_shared.text_value(rt, "a"), number(1) });
    const map = try construct(rt, "Map", &.{try array_of(rt, &.{pair})});
    try expect_call(rt, bun, null, &.{map}, "Map(1) {\n  \"a\": 1,\n}");
    const keys = try node_shared.call_method(rt, map, "keys", &.{});
    try expect_call(rt, bun, null, &.{keys}, "MapIterator { \n  \"a\",\n}");
    try expect_call(rt, bun, null, &.{try construct(rt, "Set", &.{})}, "Set {}");
    const date = try construct(rt, "Date", &.{number(0)});
    try expect_call(rt, bun, null, &.{date}, "1970-01-01T00:00:00.000Z");
    const numbers = try array_of(rt, &.{ number(1.5), number(-0.0) });
    const floats = try construct(rt, "Float32Array", &.{numbers});
    try expect_call(rt, bun, null, &.{floats}, "Float32Array(2) [ 1.5, 0 ]");
    const buffer = try construct(rt, "ArrayBuffer", &.{number(3)});
    try expect_call(rt, bun, null, &.{buffer}, "ArrayBuffer(3) [ 0, 0, 0 ]");
    const boxed = try construct(rt, "Number", &.{number(3)});
    try expect_call(rt, bun, null, &.{boxed}, "[Number: 3]");
    try expect_call(rt, bun, null, &.{try node_shared.read_global(rt, "Map")}, "[class Map]");
    const math = try node_shared.read_global(rt, "Math");
    const max = try node_shared.property(rt, math, "max");
    try expect_call(rt, bun, null, &.{max}, "[Function: max]");
}

test "an error prints its message, properties, frames and cause" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try bun_of(rt);
    const failure = errors.create_error(rt, .type_error, "m2");
    const stack = node_shared.text_value(rt, "TypeError: m2\n    at f (a.js:1:2)");
    try node_shared.set_property(rt, failure, "stack", stack);
    try node_shared.set_property(rt, failure, "code", node_shared.text_value(rt, "CODE"));
    const nested = try object_of(rt, &.{.{ "a", object.create_plain_object(rt) }});
    try node_shared.set_property(rt, failure, "obj", nested);
    const shown = "TypeError: m2\n  obj: {\n  a: [Object ...],\n},\n code: \"CODE\"\n\n" ++
        "      at f (a.js:1:2)\n";
    try expect_call(rt, bun, null, &.{failure}, shown);
    const outer = errors.create_error(rt, .@"error", "outer");
    try node_shared.set_property(rt, outer, "stack", stack);
    node_shared.define_data(rt, outer, "cause", failure, 0);
    const chained = "error: outer\n      at f (a.js:1:2)\n\n" ++ shown;
    try expect_call(rt, bun, null, &.{outer}, chained);
}

test "a table has a column for each property" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try bun_of(rt);
    const row = try object_of(rt, &.{
        .{ "a", number(1) },
        .{ "b", node_shared.text_value(rt, "x") },
    });
    const rows = try array_of(rt, &.{ row, number(5) });
    const expected = "┌───┬───┬───┬────────┐\n│   │ a │ b │ Values │\n├───┼───┼───┼────────┤\n" ++
        "│ 0 │ 1 │ x │        │\n│ 1 │   │   │ 5      │\n└───┴───┴───┴────────┘\n";
    try expect_call(rt, bun, "table", &.{rows}, expected);
    const names = try array_of(rt, &.{node_shared.text_value(rt, "b")});
    const named = "┌───┬───┐\n│   │ b │\n├───┼───┤\n│ 0 │ x │\n└───┴───┘\n";
    try expect_call(rt, bun, "table", &.{ try array_of(rt, &.{row}), names }, named);
}

test "a React element prints as JSX" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const bun = try bun_of(rt);
    const kind_name = string.string_from_latin1(rt, "react.element");
    const kind = symbol_builtins.registered_symbol(rt, kind_name);
    const props = try object_of(rt, &.{
        .{ "id", node_shared.text_value(rt, "a") },
        .{ "n", number(1) },
        .{ "children", node_shared.text_value(rt, "hi") },
    });
    const element = try object_of(rt, &.{
        .{ "$$typeof", kind },
        .{ "type", node_shared.text_value(rt, "div") },
        .{ "props", props },
    });
    try expect_call(rt, bun, null, &.{element}, "<div id=\"a\" n=1>hi</div>");
}
