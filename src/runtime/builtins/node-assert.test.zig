//
// Tests node-assert.zig: AssertionError, fail and the assert function against a full
// runtime, with a validateObject and diff functions standing in for
// node:internal/errors and node:internal/assert/myers_diff, and generated messages
// for the operators node writes them for.
//

const std = @import("std");
const node_assert = @import("node-assert.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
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
// validateObject standing in for node:internal/errors': throws a TypeError for a
// value that is not an object, arrays included, as node's does with no options.
//
fn validate_object(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const value = define.argument(call, 0);
    if (!node_shared.has_object_type(value)) {
        return errors.throw_type_error(rt, "The \"options\" argument must be of type object");
    }
    return undefined_value;
}

//
// myersDiff standing in for node:internal/assert/myers_diff's: gives an empty array.
//
fn myers_diff(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return node_shared.make_array(rt);
}

//
// printMyersDiff standing in for node:internal/assert/myers_diff's: gives an object
// whose message is a fixed diff text.
//
fn print_myers_diff(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "message", node_shared.text_value(rt, "+ 1\n- 2"), 7);
    return made;
}

//
// Makes the module state the way evaluate_assert does and returns it.
//
fn make_assert(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const validate = node_shared.make_plain_function(
        rt,
        validate_object,
        "validateObject",
        2,
        state,
    );
    const diff = node_shared.make_plain_function(rt, myers_diff, "myersDiff", 2, state);
    const print = node_shared.make_plain_function(rt, print_myers_diff, "printMyersDiff", 2, state);
    return node_assert.create_assert(rt, validate, diff, print);
}

//
// Makes an options object holding `values` under `names`, in order.
//
fn options_with(rt: *Runtime, names: []const []const u8, values: []const Value) Value {
    const made = object.create_plain_object(rt);
    for (names, values) |name, value| {
        node_shared.define_data(rt, made, name, value, 7);
    }
    return made;
}

test "AssertionError keeps its message, code and values" {
    //
    // A message of its own is kept, generatedMessage is false, and name, code,
    // actual, expected, operator and diff read as node gives them. toString gives
    // the one-line form.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const constructor = try node_shared.state_get(rt, state, "AssertionError");
    const options = options_with(rt, &.{ "message", "actual", "expected", "operator" }, &.{
        node_shared.text_value(rt, "my message"),
        value_module.from_number(1),
        value_module.from_number(2),
        node_shared.text_value(rt, "=="),
    });
    const made = try function.construct(rt, constructor, &.{options}, constructor);
    try testing.expectEqualStrings(
        "my message",
        try text_of(rt, try property(rt, made, "message")),
    );
    try testing.expectEqualStrings(
        "AssertionError",
        try text_of(rt, try property(rt, made, "name")),
    );
    try testing.expectEqualStrings(
        "ERR_ASSERTION",
        try text_of(rt, try property(rt, made, "code")),
    );
    try testing.expectEqual(value_module.false_value, try property(rt, made, "generatedMessage"));
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(
        try property(rt, made, "actual"),
    ));
    try testing.expectEqualStrings("simple", try text_of(rt, try property(rt, made, "diff")));
    const prototype = try property(rt, constructor, "prototype");
    const to_string = try property(rt, prototype, "toString");
    const line = try function.call(rt, to_string, made, &.{});
    try testing.expectEqualStrings(
        "AssertionError [ERR_ASSERTION]: my message",
        try text_of(rt, line),
    );
}

test "AssertionError generates messages for the operators" {
    //
    // The loose deep, strict and other operators give node's message forms, a falsy
    // message is kept with generatedMessage true, and options that are not an object
    // throw.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const one = value_module.from_number(1);
    const two = value_module.from_number(2);
    const cases = [_][2][]const u8{
        .{ "==", "1 == 2" },
        .{
            "deepEqual",
            "Expected values to be loosely deep-equal:\n\n1\n\nshould loosely deep-equal\n\n2",
        },
        .{ "notStrictEqual", "Expected \"actual\" to be strictly unequal to: 1" },
        .{ "strictEqual", "Expected values to be strictly equal:\n\n1 !== 2\n" },
    };
    for (cases) |case| {
        const operator = node_shared.text_value(rt, case[0]);
        const message = try node_assert.create_message(rt, state, one, two, operator);
        try testing.expectEqualStrings(case[1], try text_of(rt, message));
    }
    const constructor = try node_shared.state_get(rt, state, "AssertionError");
    const falsy = options_with(rt, &.{"message"}, &.{value_module.from_number(0)});
    const made = try function.construct(rt, constructor, &.{falsy}, constructor);
    try testing.expectEqualStrings("0", try text_of(rt, try property(rt, made, "message")));
    try testing.expectEqual(value_module.true_value, try property(rt, made, "generatedMessage"));
    const outcome = test_runtime.outcome_of(rt, 
        function.construct(rt, constructor, &.{undefined_value}, constructor),
    );
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
}

test "fail throws an AssertionError and assert throws its missing check" {
    //
    // fail() gives "Failed", an Error is thrown as it is, and assert itself throws
    // the not-implemented Error. AssertionError and fail hang off assert.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const fail = try node_shared.state_get(rt, state, "fail");
    const assert_function = try node_shared.state_get(rt, state, "assert");
    const constructor = try node_shared.state_get(rt, state, "AssertionError");
    try testing.expectEqual(constructor, try property(rt, assert_function, "AssertionError"));
    try testing.expectEqual(fail, try property(rt, assert_function, "fail"));
    var outcome = test_runtime.outcome_of(rt, function.call(rt, fail, undefined_value, &.{}));
    try testing.expect(outcome == .thrown);
    try testing.expectEqualStrings(
        "Failed",
        try text_of(rt, try property(rt, outcome.thrown, "message")),
    );
    try testing.expectEqualStrings(
        "fail",
        try text_of(rt, try property(rt, outcome.thrown, "operator")),
    );
    const boom = errors.create_error(rt, .type_error, "boom");
    outcome = test_runtime.outcome_of(rt, function.call(rt, fail, undefined_value, &.{boom}));
    try testing.expect(outcome == .thrown);
    try testing.expectEqual(boom, outcome.thrown);
    outcome = test_runtime.outcome_of(rt, function.call(rt, assert_function, undefined_value, &.{}));
    try testing.expect(outcome == .thrown);
    try testing.expectEqualStrings(
        "assert() is not implemented in jsn yet",
        try text_of(rt, try property(rt, outcome.thrown, "message")),
    );
}

test "inspect, headers and primitives read as the messages need" {
    //
    // inspect_value writes a value, header_for_operator gives the strict headers and
    // undefined for the rest, and is_primitive_value tells null and primitives from
    // objects and functions.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const shown = try node_assert.inspect_value(rt, value_module.from_number(42));
    try testing.expectEqualStrings("42", try text_of(rt, shown));
    const header = try node_assert.header_for_operator(
        rt,
        node_shared.text_value(rt, "deepStrictEqual"),
    );
    try testing.expectEqualStrings(
        "Expected values to be strictly deep-equal:",
        try text_of(rt, header),
    );
    const none = try node_assert.header_for_operator(rt, node_shared.text_value(rt, "=="));
    try testing.expectEqual(undefined_value, none);
    try testing.expect(node_assert.is_primitive_value(value_module.null_value));
    try testing.expect(node_assert.is_primitive_value(value_module.from_number(1)));
    try testing.expect(!node_assert.is_primitive_value(object.create_plain_object(rt)));
    const fail = try node_shared.state_get(rt, state, "fail");
    try testing.expect(!node_assert.is_primitive_value(fail));
    const joined = try node_assert.join_pieces(rt, &.{
        node_shared.text_value(rt, "a"),
        node_shared.text_value(rt, "b"),
    });
    try testing.expectEqualStrings("ab", try text_of(rt, joined));
}
