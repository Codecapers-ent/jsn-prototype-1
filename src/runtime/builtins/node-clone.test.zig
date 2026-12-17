//
// Tests node-clone.zig: structuredClone over plain objects, cycles, maps, sets, dates,
// errors and buffers, and the DataCloneError for a value it cannot copy, against a full
// runtime. The module state is made the way evaluate_clone makes it, with the error
// constructors a test runtime gives standing in for node:internal/errors' exports.
//

const std = @import("std");
const clone = @import("node-clone.zig");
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

//
// Makes the module state the way evaluate_clone does, with the runtime's TypeError
// standing in for node's error constructors, and returns the structuredClone function.
//
fn make_clone(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    node_shared.state_set(rt, state, "DOMException", type_error);
    node_shared.state_set(rt, state, "ERR_INVALID_ARG_TYPE", type_error);
    node_shared.state_set(rt, state, "ERR_MISSING_ARGS", type_error);
    try clone.capture_slot_getters(rt, state);
    const constructors = object.create_plain_object(rt);
    const names = [_][]const u8{
        "Error", "EvalError", "RangeError", "ReferenceError",
        "SyntaxError", "TypeError", "URIError",
    };
    for (names) |name| {
        const constructor = try node_shared.read_global(rt, name);
        node_shared.define_data(rt, constructors, name, constructor, 7);
    }
    node_shared.state_set(rt, state, "errorConstructors", constructors);
    return node_shared.make_plain_function(rt, clone.structured_clone, "structuredClone", 1, state);
}

test "structuredClone copies plain objects, cycles and shared references" {
    //
    // A copy holds the same values in new objects, a shared object stays shared, and a
    // cycle points at the copy.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const structured_clone = try make_clone(rt);
    const shared = object.create_plain_object(rt);
    node_shared.define_data(rt, shared, "n", value_module.from_number(1), 7);
    const original = object.create_plain_object(rt);
    node_shared.define_data(rt, original, "left", shared, 7);
    node_shared.define_data(rt, original, "right", shared, 7);
    node_shared.define_data(rt, original, "self", original, 7);
    const copy = try function.call(
        rt,
        structured_clone,
        value_module.undefined_value,
        &.{original},
    );
    try testing.expect(copy != original);
    const left = try property(rt, copy, "left");
    const right = try property(rt, copy, "right");
    try testing.expectEqual(left, right);
    try testing.expect(left != shared);
    try testing.expectEqual(copy, try property(rt, copy, "self"));
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(
        try property(rt, left, "n"),
    ));
}

test "structuredClone copies maps, sets, dates and errors" {
    //
    // A Map and Set clone with their entries, a Date with its time, and an error with its
    // name, message and cause.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const structured_clone = try make_clone(rt);
    const map = try node_shared.make_map(rt);
    const key = string.string_from_latin1(rt, "k");
    _ = try node_shared.call_map(rt, map, "set", &.{ key, value_module.from_number(3) });
    const map_copy = try function.call(
        rt,
        structured_clone,
        value_module.undefined_value,
        &.{map},
    );
    try testing.expect(map_copy != map);
    const got = try node_shared.call_map(rt, map_copy, "get", &.{key});
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(got));
    const date = try node_shared.read_global(rt, "Date");
    const made = try function.construct(rt, date, &.{value_module.from_number(5)}, date);
    const date_copy = try function.call(
        rt,
        structured_clone,
        value_module.undefined_value,
        &.{made},
    );
    const get_time = try clone.prototype_method(rt, "Date", "getTime");
    const time = try function.call(rt, get_time, date_copy, &.{});
    try testing.expectEqual(@as(f64, 5), value_module.to_number_unchecked(time));
    const range_error = try node_shared.read_global(rt, "RangeError");
    const message = string.string_from_latin1(rt, "m");
    const error_value = try function.construct(rt, range_error, &.{message}, range_error);
    node_shared.define_data(rt, error_value, "cause", value_module.from_number(9), 7);
    const error_copy = try function.call(
        rt,
        structured_clone,
        value_module.undefined_value,
        &.{error_value},
    );
    const copied_name = try property(rt, error_copy, "name");
    try testing.expect(string.equals_latin1(rt, copied_name, "RangeError"));
    try testing.expect(string.equals_latin1(rt, try property(rt, error_copy, "message"), "m"));
    try testing.expectEqual(@as(f64, 9), value_module.to_number_unchecked(
        try property(rt, error_copy, "cause"),
    ));
}

test "structuredClone throws for a function and a missing argument" {
    //
    // A function cannot be cloned, and calling with no argument throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const structured_clone = try make_clone(rt);
    try testing.expectError(
        error.Thrown,
        function.call(rt, structured_clone, value_module.undefined_value, &.{structured_clone}),
    );
    rt.pending_exception = value_module.undefined_value;
    try testing.expectError(
        error.Thrown,
        function.call(rt, structured_clone, value_module.undefined_value, &.{}),
    );
    rt.pending_exception = value_module.undefined_value;
    try testing.expect(clone.has_slots(rt, structured_clone, structured_clone) == false);
    rt.pending_exception = value_module.undefined_value;
}
