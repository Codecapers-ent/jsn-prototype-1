//
// Tests bun-deep-equals.zig: the results Bun 1.4.5 gives for pairs of values of each class, and
// deepMatch's.
//

const std = @import("std");
const bun_deep_equals = @import("bun-deep-equals.zig");
const errors = @import("../errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns a plain object with one property.
//
fn object_with(rt: *Runtime, name: []const u8, value: Value) !Value {
    const made = object.create_plain_object(rt);
    try node_shared.set_property(rt, made, name, value);
    return made;
}

//
// Checks what Bun.deepEquals gives for two values loosely and strictly, in both orders.
//
fn expect_equals(
    rt: *Runtime,
    bun: Value,
    first: Value,
    second: Value,
    loose: bool,
    strict: bool,
) !void {
    const plain = try node_shared.call_method(rt, bun, "deepEquals", &.{ first, second });
    try testing.expectEqual(value_module.from_boolean(loose), plain);
    const strict_arguments = [_]Value{ first, second, value_module.true_value };
    const strictly = try node_shared.call_method(rt, bun, "deepEquals", &strict_arguments);
    try testing.expectEqual(value_module.from_boolean(strict), strictly);
}

//
// Constructs a built-in class with arguments.
//
fn make(rt: *Runtime, name: []const u8, arguments: []const Value) !Value {
    const outcome = test_runtime.construct(rt, name, arguments);
    return outcome.value;
}

//
// Defines the two functions on a plain object that stands for Bun.
//
fn make_bun(rt: *Runtime) !Value {
    const bun = object.create_plain_object(rt);
    try bun_deep_equals.define_deep_equals(rt, bun, node_shared.make_state(rt));
    return bun;
}

test "deepEquals gives Bun's results" {
    var held: test_runtime.TestRuntime = undefined;
    held.init();
    defer held.deinit();
    const rt = held.rt;
    const bun = try make_bun(rt);
    const one = value_module.from_number(1);
    const two = value_module.from_number(2);
    const empty = object.create_plain_object(rt);
    const a = try object_with(rt, "a", one);
    try expect_equals(rt, bun, a, try object_with(rt, "a", one), true, true);
    try expect_equals(rt, bun, a, try object_with(rt, "a", two), false, false);
    try expect_equals(rt, bun, try object_with(rt, "a", undefined_value), empty, true, false);
    try expect_equals(rt, bun, empty, try object_with(rt, "a", undefined_value), true, false);
    const left_array = node_shared.make_array(rt);
    const right_array = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, left_array, a);
    _ = try node_shared.array_push(rt, right_array, try object_with(rt, "a", one));
    try expect_equals(rt, bun, left_array, right_array, true, true);
    _ = try node_shared.array_push(rt, right_array, undefined_value);
    try expect_equals(rt, bun, left_array, right_array, true, false);
    const left_set = try make(rt, "Set", &.{left_array});
    _ = try node_shared.array_remove_at(rt, right_array, 1);
    try expect_equals(rt, bun, left_set, try make(rt, "Set", &.{right_array}), true, true);
    try expect_equals(rt, bun, left_set, try make(rt, "Map", &.{}), false, false);
    const date = try make(rt, "Date", &.{one});
    try expect_equals(rt, bun, date, try make(rt, "Date", &.{one}), true, true);
    try expect_equals(rt, bun, date, try make(rt, "Date", &.{two}), false, false);
    const text = test_runtime.text(rt, "a");
    const flags = test_runtime.text(rt, "g");
    const expression = try make(rt, "RegExp", &.{ text, flags });
    try expect_equals(rt, bun, expression, try make(rt, "RegExp", &.{text}), false, false);
    const failure = try make(rt, "Error", &.{text});
    try expect_equals(rt, bun, failure, try make(rt, "Error", &.{text}), true, true);
    try expect_equals(rt, bun, failure, try make(rt, "TypeError", &.{text}), false, false);
    const bytes = try make(rt, "Uint8Array", &.{two});
    try expect_equals(rt, bun, bytes, try make(rt, "Uint8Array", &.{two}), true, true);
    try expect_equals(rt, bun, bytes, try make(rt, "Int8Array", &.{two}), false, false);
    const weak_map = try make(rt, "WeakMap", &.{});
    try expect_equals(rt, bun, weak_map, try make(rt, "WeakSet", &.{}), true, false);
    const cycle = object.create_plain_object(rt);
    try node_shared.set_property(rt, cycle, "self", cycle);
    const other_cycle = object.create_plain_object(rt);
    try node_shared.set_property(rt, other_cycle, "self", other_cycle);
    try expect_equals(rt, bun, cycle, other_cycle, true, true);
}

test "deepMatch gives Bun's results" {
    var held: test_runtime.TestRuntime = undefined;
    held.init();
    defer held.deinit();
    const rt = held.rt;
    const bun = try make_bun(rt);
    const one = value_module.from_number(1);
    const subset = try object_with(rt, "a", try object_with(rt, "b", one));
    const inner = try object_with(rt, "b", one);
    try node_shared.set_property(rt, inner, "c", one);
    const target = try object_with(rt, "a", inner);
    const yes = try node_shared.call_method(rt, bun, "deepMatch", &.{ subset, target });
    try testing.expectEqual(value_module.true_value, yes);
    const no = try node_shared.call_method(rt, bun, "deepMatch", &.{ target, subset });
    try testing.expectEqual(value_module.false_value, no);
    try testing.expectError(
        error.Thrown,
        node_shared.call_method(rt, bun, "deepMatch", &.{ one, target }),
    );
}
