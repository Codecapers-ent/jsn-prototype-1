//
// Tests node-shared.zig: the state object, globals, classes and array helpers the native
// globals modules share, against a full runtime.
//

const std = @import("std");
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

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

test "state holds values and globals are defined with their attributes" {
    //
    // The state object stores and gives back a value, a defined global reads back from
    // the global object, and reading a missing global throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "answer", value_module.from_number(42));
    const answer = try node_shared.state_get(rt, state, "answer");
    try testing.expectEqual(@as(f64, 42), value_module.to_number_unchecked(answer));
    node_shared.state_set(rt, state, "answer", value_module.from_number(43));
    const replaced = try node_shared.state_get(rt, state, "answer");
    try testing.expectEqual(@as(f64, 43), value_module.to_number_unchecked(replaced));
    const held = object.create_plain_object(rt);
    node_shared.define_global(rt, "sharedTestGlobal", held, true);
    try testing.expectEqual(held, try node_shared.read_global(rt, "sharedTestGlobal"));
    try testing.expectError(error.Thrown, node_shared.read_global(rt, "sharedMissingGlobal"));
    rt.pending_exception = value_module.undefined_value;
}

test "weak maps, maps and array helpers" {
    //
    // A weak map and a map store and give back values, and the array helpers push, copy
    // and remove elements as the JavaScript operations did.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const weak = try node_shared.make_weak_map(rt);
    const key = object.create_plain_object(rt);
    _ = try node_shared.call_weak_map(rt, weak, "set", &.{ key, value_module.from_number(1) });
    const got = try node_shared.call_weak_map(rt, weak, "get", &.{key});
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(got));
    const map = try node_shared.make_map(rt);
    const name = string.string_from_latin1(rt, "x");
    _ = try node_shared.call_map(rt, map, "set", &.{ name, value_module.from_number(2) });
    const mapped = try node_shared.call_map(rt, map, "get", &.{name});
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(mapped));
    const list = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, list, value_module.from_number(1));
    _ = try node_shared.array_push(rt, list, value_module.from_number(2));
    _ = try node_shared.array_push(rt, list, value_module.from_number(3));
    const copy = try node_shared.array_copy(rt, list);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, copy));
    const removed = try node_shared.array_remove_at(rt, list, 0);
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(removed));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, list));
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(
        try node_shared.array_at(rt, list, 0),
    ));
}

test "has_object_type and to_string_value" {
    //
    // An object has the object type, a function and null do not, and converting a number
    // to a string gives its text.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const held = object.create_plain_object(rt);
    try testing.expect(node_shared.has_object_type(held));
    try testing.expect(!node_shared.has_object_type(value_module.null_value));
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    try testing.expect(!node_shared.has_object_type(type_error));
    try testing.expect(node_shared.is_function_value(rt, type_error));
    const text = try node_shared.to_string_value(rt, value_module.from_number(7));
    try testing.expect(string.equals_latin1(rt, text, "7"));
    _ = function.construct;
    _ = property;
}
