//
// Tests node-assert.zig: AssertionError, fail, the assert and strict functions,
// every assertion method, throws and rejects with their matchers, and the Assert
// class, against a full runtime. The dependencies are the real
// node:internal/errors and node:internal/util/comparisons states and diff
// functions giving fixed text, as evaluate_assert receives them.
//

const std = @import("std");
const node_assert = @import("node-assert.zig");
const node_comparisons = @import("node-comparisons.zig");
const node_errors = @import("node-errors.zig");
const node_primordials = @import("node-primordials.zig");
const node_util_types = @import("node-util-types.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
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
// validateObject for the tests: throws a TypeError for a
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
// myersDiff for the tests: gives an empty array.
//
fn myers_diff(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return node_shared.make_array(rt);
}

//
// printMyersDiff for the tests: gives an object
// whose message is a fixed diff text.
//
fn print_myers_diff(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "message", node_shared.text_value(rt, "+ 1\n- 2"), 7);
    return made;
}

//
// Makes the module state the way evaluate_assert does and returns it: the real
// errors and comparisons states give the validators, coded errors and deep
// equality checks, and the diff functions give fixed text.
//
fn make_assert(rt: *Runtime) !Value {
    const errors_state = try node_errors.create_errors(rt);
    const primordials = try node_primordials.__make_primordials(rt);
    const types_state = try node_util_types.create_util_types(rt);
    const types = try node_shared.state_get(rt, types_state, "types");
    const comparisons = try node_comparisons.create_comparisons(rt, primordials, types);
    const state = node_shared.make_state(rt);
    const diff = node_shared.make_plain_function(rt, myers_diff, "myersDiff", 2, state);
    const print = node_shared.make_plain_function(rt, print_myers_diff, "printMyersDiff", 2, state);
    const deps = node_assert.Dependencies{
        .validate_object = try node_shared.state_get(rt, errors_state, "validateObject"),
        .validate_function = try node_shared.state_get(rt, errors_state, "validateFunction"),
        .invalid_arg_type = try node_shared.state_get(rt, errors_state, "ERR_INVALID_ARG_TYPE"),
        .invalid_arg_value = try node_shared.state_get(rt, errors_state, "ERR_INVALID_ARG_VALUE"),
        .invalid_return_value = try node_shared.state_get(
            rt,
            errors_state,
            "ERR_INVALID_RETURN_VALUE",
        ),
        .construct_call_required = try node_shared.state_get(
            rt,
            errors_state,
            "ERR_CONSTRUCT_CALL_REQUIRED",
        ),
        .ambiguous_argument = try node_shared.state_get(rt, errors_state, "ERR_AMBIGUOUS_ARGUMENT"),
        .missing_args = try node_shared.state_get(rt, errors_state, "ERR_MISSING_ARGS"),
        .myers_diff = diff,
        .print_myers_diff = print,
        .print_simple_myers_diff = print,
        .is_deep_equal = try node_shared.state_get(rt, comparisons, "isDeepEqual"),
        .is_deep_strict_equal = try node_shared.state_get(rt, comparisons, "isDeepStrictEqual"),
        .is_partial_strict_equal = try node_shared.state_get(
            rt,
            comparisons,
            "isPartialStrictEqual",
        ),
    };
    return node_assert.create_assert(rt, deps);
}

//
// Calls the method `name` from the module state with `args` and returns the
// outcome, for the method tests below.
//
fn call_method(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    args: []const Value,
) !test_runtime.Outcome {
    const made = try node_shared.state_get(rt, state, name);
    return test_runtime.outcome_of(rt, function.call(rt, made, undefined_value, args));
}

//
// Returns the message of a thrown outcome, failing the test when it did not throw.
//
fn thrown_message(rt: *Runtime, outcome: test_runtime.Outcome) ![]const u8 {
    try testing.expect(outcome == .thrown);
    return text_of(rt, try property(rt, outcome.thrown, "message"));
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
        const simple = node_shared.text_value(rt, "simple");
        const message = try node_assert.create_message(rt, state, one, two, operator, simple);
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

test "fail throws an AssertionError and assert is ok" {
    //
    // fail() gives "Failed", an Error is thrown as it is, and assert itself is
    // node's alias of ok: a truthy value passes and no value fails with the
    // no-value message. AssertionError and fail hang off assert.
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
    outcome = test_runtime.outcome_of(rt, function.call(
        rt,
        assert_function,
        undefined_value,
        &.{value_module.true_value},
    ));
    try testing.expect(outcome == .value);
    const no_args = function.call(rt, assert_function, undefined_value, &.{});
    outcome = test_runtime.outcome_of(rt, no_args);
    try testing.expectEqualStrings(
        "No value argument passed to `assert.ok()`",
        try thrown_message(rt, outcome),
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

test "ok, equal and the strict and deep comparisons" {
    //
    // ok passes a truthy value and fails a falsy one with operator ==, equal is
    // loose with NaN equal to itself, strictEqual is Object.is, the deep methods
    // use the comparisons module, partialDeepStrictEqual takes a subset, and a
    // message argument is kept, called, thrown as an Error, or refused by type.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const one = value_module.from_number(1);
    const two = value_module.from_number(2);
    const one_text = node_shared.text_value(rt, "1");
    var outcome = try call_method(rt, state, "ok", &.{one});
    try testing.expect(outcome == .value);
    outcome = try call_method(rt, state, "ok", &.{value_module.false_value});
    try testing.expect(outcome == .thrown);
    try testing.expectEqualStrings(
        "==",
        try text_of(rt, try property(rt, outcome.thrown, "operator")),
    );
    outcome = try call_method(rt, state, "equal", &.{ one, one_text });
    try testing.expect(outcome == .value);
    outcome = try call_method(rt, state, "equal", &.{ one, two });
    try testing.expectEqualStrings("1 == 2", try thrown_message(rt, outcome));
    outcome = try call_method(rt, state, "notEqual", &.{ one, one_text });
    try testing.expectEqualStrings("1 != '1'", try thrown_message(rt, outcome));
    const nan = value_module.from_number(std.math.nan(f64));
    outcome = try call_method(rt, state, "strictEqual", &.{ nan, nan });
    try testing.expect(outcome == .value);
    outcome = try call_method(rt, state, "strictEqual", &.{
        value_module.from_number(0),
        value_module.from_number(-0.0),
    });
    try testing.expect(outcome == .thrown);
    outcome = try call_method(rt, state, "notStrictEqual", &.{ one, one });
    try testing.expectEqualStrings(
        "Expected \"actual\" to be strictly unequal to: 1",
        try thrown_message(rt, outcome),
    );
    const first = options_with(rt, &.{"a"}, &.{one});
    const second = options_with(rt, &.{"a"}, &.{one_text});
    outcome = try call_method(rt, state, "deepEqual", &.{ first, second });
    try testing.expect(outcome == .value);
    outcome = try call_method(rt, state, "deepStrictEqual", &.{ first, second });
    try testing.expect(outcome == .thrown);
    outcome = try call_method(rt, state, "notDeepEqual", &.{ first, first });
    try testing.expect(outcome == .thrown);
    outcome = try call_method(rt, state, "notDeepStrictEqual", &.{ first, second });
    try testing.expect(outcome == .value);
    const subset = options_with(rt, &.{"a"}, &.{one});
    const whole = options_with(rt, &.{ "a", "b" }, &.{ one, two });
    outcome = try call_method(rt, state, "partialDeepStrictEqual", &.{ whole, subset });
    try testing.expect(outcome == .value);
    outcome = try call_method(
        rt,
        state,
        "equal",
        &.{ one,
        two,
        node_shared.text_value(rt,
        "mine") },
    );
    try testing.expectEqualStrings("mine", try thrown_message(rt, outcome));
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, outcome.thrown, "generatedMessage"),
    );
    const boom = errors.create_error(rt, .type_error, "boom");
    outcome = try call_method(rt, state, "equal", &.{ one, two, boom });
    try testing.expect(outcome == .thrown);
    try testing.expectEqual(boom, outcome.thrown);
    outcome = try call_method(rt, state, "equal", &.{ one, two, value_module.from_number(42) });
    try testing.expectEqualStrings(
        "ERR_INVALID_ARG_TYPE",
        try text_of(rt, try property(rt, outcome.thrown, "code")),
    );
    outcome = try call_method(rt, state, "equal", &.{ one, one, value_module.from_number(42) });
    try testing.expect(outcome == .value);
}

test "match, doesNotMatch and ifError" {
    //
    // match and doesNotMatch test a string against a RegExp and refuse the other
    // kinds as node does, and ifError passes null and undefined and fails every
    // other value with the unwanted-exception message.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const regexp_global = try node_shared.read_global(rt, "RegExp");
    const pattern = try function.construct(
        rt,
        regexp_global,
        &.{node_shared.text_value(rt, "b")},
        regexp_global,
    );
    const input = node_shared.text_value(rt, "abc");
    var outcome = try call_method(rt, state, "match", &.{ input, pattern });
    try testing.expect(outcome == .value);
    outcome = try call_method(rt, state, "doesNotMatch", &.{ input, pattern });
    try testing.expectEqualStrings(
        "The input was expected to not match the regular expression /b/. Input:\n\n'abc'\n",
        try thrown_message(rt, outcome),
    );
    outcome = try call_method(rt, state, "match", &.{ value_module.from_number(1), pattern });
    try testing.expectEqualStrings(
        "The \"string\" argument must be of type string. Received type number (1)",
        try thrown_message(rt, outcome),
    );
    outcome = try call_method(rt, state, "match", &.{ input, node_shared.text_value(rt, "b") });
    try testing.expectEqualStrings(
        "ERR_INVALID_ARG_TYPE",
        try text_of(rt, try property(rt, outcome.thrown, "code")),
    );
    outcome = try call_method(rt, state, "ifError", &.{value_module.null_value});
    try testing.expect(outcome == .value);
    outcome = try call_method(rt, state, "ifError", &.{undefined_value});
    try testing.expect(outcome == .value);
    const boom = errors.create_error(rt, .type_error, "boom");
    outcome = try call_method(rt, state, "ifError", &.{boom});
    try testing.expectEqualStrings(
        "ifError got unwanted exception: boom",
        try thrown_message(rt, outcome),
    );
    outcome = try call_method(rt, state, "ifError", &.{value_module.from_number(0)});
    try testing.expectEqualStrings(
        "ifError got unwanted exception: 0",
        try thrown_message(rt, outcome),
    );
}

test "the strict function and the Assert class" {
    //
    // strict.equal is strictEqual and strict.strict is strict itself, the Assert
    // prototype holds the same methods, an instance in strict mode holds the
    // strict aliases as its own properties, a loose instance does not, the diff
    // option is checked, and Assert without new is refused with its code.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const strict = try node_shared.state_get(rt, state, "strict");
    const strict_equal = try node_shared.state_get(rt, state, "strictEqual");
    try testing.expectEqual(strict_equal, try property(rt, strict, "equal"));
    try testing.expectEqual(strict, try property(rt, strict, "strict"));
    const assert_class = try node_shared.state_get(rt, state, "Assert");
    const prototype = try property(rt, assert_class, "prototype");
    const equal = try node_shared.state_get(rt, state, "equal");
    try testing.expectEqual(equal, try property(rt, prototype, "equal"));
    const instance = try function.construct(rt, assert_class, &.{}, assert_class);
    try testing.expectEqual(strict_equal, try property(rt, instance, "equal"));
    const loose_options = options_with(rt, &.{"strict"}, &.{value_module.false_value});
    const loose = try function.construct(rt, assert_class, &.{loose_options}, assert_class);
    try testing.expectEqual(equal, try property(rt, loose, "equal"));
    const bad_options = options_with(rt, &.{"diff"}, &.{node_shared.text_value(rt, "x")});
    var outcome = test_runtime.outcome_of(
        rt,
        function.construct(rt, assert_class, &.{bad_options}, assert_class),
    );
    try testing.expectEqualStrings(
        "ERR_INVALID_ARG_VALUE",
        try text_of(rt, try property(rt, outcome.thrown, "code")),
    );
    outcome = test_runtime.outcome_of(rt, function.call(rt, assert_class, undefined_value, &.{}));
    try testing.expectEqualStrings(
        "ERR_CONSTRUCT_CALL_REQUIRED",
        try text_of(rt, try property(rt, outcome.thrown, "code")),
    );
    try testing.expectEqualStrings(
        "Class constructor Assert cannot be invoked without `new`",
        try thrown_message(rt, outcome),
    );
}

//
// A block for the throws tests: throws a TypeError with the message "boom".
//
fn throw_boom(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return errors.throw_type_error(rt, "boom");
}

//
// A block for the throws tests: returns without throwing.
//
fn return_quietly(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// A validation function for the throws tests: gives true.
//
fn validate_true(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.true_value;
}

//
// A validation function for the throws tests: gives 1, which is not true.
//
fn validate_one(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(1);
}

test "throws and doesNotThrow with every matcher kind" {
    //
    // throws passes a matching constructor, RegExp, validation function and
    // object, fails a missing throw and each mismatch with node's messages,
    // refuses an ambiguous string and an invalid matcher, and doesNotThrow
    // fails a matching throw and throws a non-matching one on.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const holder = node_shared.make_state(rt);
    const boom_block = node_shared.make_plain_function(rt, throw_boom, "boomBlock", 0, holder);
    const quiet_block = node_shared.make_plain_function(
        rt,
        return_quietly,
        "quietBlock",
        0,
        holder,
    );
    const type_error = try node_shared.read_global(rt, "TypeError");
    const range_error = try node_shared.read_global(rt, "RangeError");
    var outcome = try call_method(rt, state, "throws", &.{ boom_block, type_error });
    try testing.expect(outcome == .value);
    outcome = try call_method(rt, state, "throws", &.{quiet_block});
    try testing.expectEqualStrings("Missing expected exception.", try thrown_message(rt, outcome));
    outcome = try call_method(rt, state, "throws", &.{ quiet_block, type_error });
    try testing.expectEqualStrings(
        "Missing expected exception (TypeError).",
        try thrown_message(rt, outcome),
    );
    outcome = try call_method(rt, state, "throws", &.{ boom_block, range_error });
    try testing.expectEqualStrings(
        "The error is expected to be an instance of \"RangeError\". " ++
            "Received \"TypeError\"\n\nError message:\n\nboom",
        try thrown_message(rt, outcome),
    );
    const regexp_global = try node_shared.read_global(rt, "RegExp");
    const pattern = try function.construct(
        rt,
        regexp_global,
        &.{node_shared.text_value(rt, "TypeError: boom")},
        regexp_global,
    );
    outcome = try call_method(rt, state, "throws", &.{ boom_block, pattern });
    try testing.expect(outcome == .value);
    const validator = node_shared.make_plain_function(rt, validate_true, "checkIt", 1, holder);
    outcome = try call_method(rt, state, "throws", &.{ boom_block, validator });
    try testing.expect(outcome == .value);
    const bad_validator = node_shared.make_plain_function(rt, validate_one, "checkIt", 1, holder);
    outcome = try call_method(rt, state, "throws", &.{ boom_block, bad_validator });
    try testing.expectEqualStrings(
        "The \"checkIt\" validation function is expected to return \"true\". " ++
            "Received 1\n\nCaught error:\n\nTypeError: boom",
        try thrown_message(rt, outcome),
    );
    const spec = options_with(rt, &.{"message"}, &.{node_shared.text_value(rt, "boom")});
    outcome = try call_method(rt, state, "throws", &.{ boom_block, spec });
    try testing.expect(outcome == .value);
    const wrong_spec = options_with(rt, &.{"code"}, &.{node_shared.text_value(rt, "E_X")});
    outcome = try call_method(rt, state, "throws", &.{ boom_block, wrong_spec });
    try testing.expect(outcome == .thrown);
    try testing.expectEqualStrings(
        "throws",
        try text_of(rt, try property(rt, outcome.thrown, "operator")),
    );
    const empty_spec = object.create_plain_object(rt);
    outcome = try call_method(rt, state, "throws", &.{ boom_block, empty_spec });
    try testing.expectEqualStrings(
        "ERR_INVALID_ARG_VALUE",
        try text_of(rt, try property(rt, outcome.thrown, "code")),
    );
    outcome = try call_method(rt, state, "throws", &.{
        boom_block,
        node_shared.text_value(rt, "boom"),
    });
    try testing.expectEqualStrings(
        "ERR_AMBIGUOUS_ARGUMENT",
        try text_of(rt, try property(rt, outcome.thrown, "code")),
    );
    outcome = try call_method(rt, state, "throws", &.{ boom_block, value_module.from_number(1) });
    try testing.expectEqualStrings(
        "ERR_INVALID_ARG_TYPE",
        try text_of(rt, try property(rt, outcome.thrown, "code")),
    );
    outcome = try call_method(rt, state, "throws", &.{value_module.from_number(1)});
    try testing.expectEqualStrings(
        "The \"fn\" argument must be of type function. Received type number (1)",
        try thrown_message(rt, outcome),
    );
    outcome = try call_method(rt, state, "doesNotThrow", &.{quiet_block});
    try testing.expect(outcome == .value);
    outcome = try call_method(rt, state, "doesNotThrow", &.{boom_block});
    try testing.expectEqualStrings(
        "Got unwanted exception.\nActual message: \"boom\"",
        try thrown_message(rt, outcome),
    );
    outcome = try call_method(rt, state, "doesNotThrow", &.{ boom_block, range_error });
    try testing.expectEqualStrings("boom", try thrown_message(rt, outcome));
    try testing.expectEqualStrings(
        "TypeError",
        try text_of(rt, try property(rt, outcome.thrown, "name")),
    );
    outcome = try call_method(rt, state, "doesNotThrow", &.{ boom_block, spec });
    try testing.expectEqualStrings(
        "ERR_INVALID_ARG_TYPE",
        try text_of(rt, try property(rt, outcome.thrown, "code")),
    );
    outcome = try call_method(rt, state, "doesNotThrow", &.{ quiet_block, spec });
    try testing.expect(outcome == .value);
}

test "rejects and doesNotReject give promises for every outcome" {
    //
    // rejects passes a matching rejection, fails a fulfilment with the missing
    // message, and refuses a non-promise input and a function giving a
    // non-promise, each as a rejection; doesNotReject fails a matching
    // rejection and passes a fulfilment. The outcomes are read by attaching
    // reactions and running the job queue.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const boom = errors.create_error(rt, .type_error, "boom");
    const rejected = try node_shared.call_method(rt, promise_global, "reject", &.{boom});
    const type_error = try node_shared.read_global(rt, "TypeError");
    var outcome = try call_method(rt, state, "rejects", &.{ rejected, type_error });
    try testing.expect(outcome == .value);
    const settled = try await_outcome(rt, outcome.value);
    try testing.expect(settled == .value);
    const resolved = try node_shared.call_method(
        rt,
        promise_global,
        "resolve",
        &.{undefined_value},
    );
    outcome = try call_method(rt, state, "rejects", &.{resolved});
    const missing = try await_outcome(rt, outcome.value);
    try testing.expectEqualStrings("Missing expected rejection.", try thrown_message(rt, missing));
    outcome = try call_method(rt, state, "rejects", &.{value_module.from_number(1)});
    const refused = try await_outcome(rt, outcome.value);
    try testing.expectEqualStrings(
        "ERR_INVALID_ARG_TYPE",
        try text_of(rt, try property(rt, refused.thrown, "code")),
    );
    outcome = try call_method(rt, state, "doesNotReject", &.{resolved});
    const passed = try await_outcome(rt, outcome.value);
    try testing.expect(passed == .value);
    const rejected_again = try node_shared.call_method(rt, promise_global, "reject", &.{boom});
    outcome = try call_method(rt, state, "doesNotReject", &.{rejected_again});
    const unwanted = try await_outcome(rt, outcome.value);
    try testing.expectEqualStrings(
        "Got unwanted rejection.\nActual message: \"boom\"",
        try thrown_message(rt, unwanted),
    );
}

//
// The held outcome of a promise a test waits on: whether it fulfilled, and the
// value or reason it settled with, in a state object the reactions write.
//
fn record_fulfilled(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    node_shared.state_set(rt, held, "settled", node_shared.text_value(rt, "fulfilled"));
    node_shared.state_set(rt, held, "value", define.argument(call, 0));
    return undefined_value;
}

//
// Records a rejection in the held state, as record_fulfilled records a fulfilment.
//
fn record_rejected(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    node_shared.state_set(rt, held, "settled", node_shared.text_value(rt, "rejected"));
    node_shared.state_set(rt, held, "value", define.argument(call, 0));
    return undefined_value;
}

//
// Waits for `promise_value` by attaching reactions and running the job queue
// until it settles, and returns its outcome.
//
fn await_outcome(rt: *Runtime, promise_value: Value) !test_runtime.Outcome {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "settled", node_shared.text_value(rt, "pending"));
    const on_fulfilled = node_shared.make_plain_function(rt, record_fulfilled, "", 1, held);
    const on_rejected = node_shared.make_plain_function(rt, record_rejected, "", 1, held);
    _ = try node_shared.call_method(rt, promise_value, "then", &.{ on_fulfilled, on_rejected });
    var rounds: u32 = 0;
    while (rounds < 100) : (rounds += 1) {
        const settled = try node_shared.property(rt, held, "settled");
        if (!std.mem.eql(u8, try text_of(rt, settled), "pending")) {
            const value = try node_shared.property(rt, held, "value");
            if (std.mem.eql(u8, try text_of(rt, settled), "fulfilled")) {
                return .{ .value = value };
            }
            return .{ .thrown = value };
        }
        _ = promise.run_jobs(rt);
    }
    return error.TestUnexpectedResult;
}

//
// The tests below drive node:assert and node:assert/strict through the native
// module harness, as a compiled program importing the modules does.
//
const node_modules_test = @import("node-modules.test.zig");

//
// Returns property `name` of `target` for the module tests.
//
fn mod_prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns a string value for Latin-1 text for the module tests.
//
fn mod_text(rt: *Runtime, bytes: []const u8) Value {
    return test_runtime.text(rt, bytes);
}

//
// Returns a number value for the module tests.
//
fn mod_num(value: f64) Value {
    return test_runtime.number(value);
}

//
// Returns the value JSON.parse gives for `bytes`.
//
fn mod_json(rt: *Runtime, bytes: []const u8) !Value {
    return test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{mod_text(rt, bytes)});
}


//
// Checks that property `name` of `target` is the Latin-1 text `expected`.
//
fn mod_expect_prop_text(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    expected: []const u8,
) !void {
    try testing.expectEqualStrings(expected, try text_of(rt, try mod_prop(rt, target, name)));
}

//
// Calls method `name` of `target` and returns its outcome.
//
fn mod_call(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, node_shared.call_method(rt, target, name, arguments));
}

//
// Checks that `outcome` returned undefined, as a passing assertion does.
//
fn mod_expect_pass(outcome: test_runtime.Outcome) !void {
    try testing.expect(outcome == .value);
    try testing.expectEqual(undefined_value, outcome.value);
}

//
// Checks that `outcome` threw an AssertionError with operator `operator`, code
// ERR_ASSERTION and a message holding `part`.
//
fn mod_expect_failure(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    operator: []const u8,
    part: []const u8,
) !void {
    try testing.expect(outcome == .thrown);
    const thrown = outcome.thrown;
    try mod_expect_prop_text(rt, thrown, "name", "AssertionError");
    try mod_expect_prop_text(rt, thrown, "code", "ERR_ASSERTION");
    try mod_expect_prop_text(rt, thrown, "operator", operator);
    const message = try text_of(rt, try mod_prop(rt, thrown, "message"));
    try testing.expect(std.mem.indexOf(u8, message, part) != null);
}

//
// A function for the module tests that throws a TypeError with message "typed".
//
fn mod_throw_type(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    const made = errors.create_error(rt, .type_error, "typed");
    rt.pending_exception = made;
    return error.Thrown;
}

//
// A function for the module tests that throws a RangeError with message "ranged".
//
fn mod_throw_range(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    const made = errors.create_error(rt, .range_error, "ranged");
    rt.pending_exception = made;
    return error.Thrown;
}

//
// A function for the module tests that returns 7 without throwing.
//
fn mod_return_seven(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return mod_num(7);
}

//
// A validation function for the module tests that accepts every error it is given.
//
fn mod_accept_error(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.true_value;
}

//
// A validation function for the module tests that refuses every error it is given.
//
fn mod_refuse_error(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.false_value;
}

//
// Makes a plain function of `body` for the module tests, holding an empty state.
//
fn mod_function(rt: *Runtime, comptime body: define.NativeBody) Value {
    return node_shared.make_plain_function(rt, body, "", 0, node_shared.make_state(rt));
}

test "node:assert default export and node:assert/strict through the harness" {
    //
    // The default export is the assert function itself, holding every method, the
    // strict function and the Assert class, each the same value as its named
    // export, with node's names and lengths. node:assert/strict gives the strict
    // function as its default, and assert.strict is that same function.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const assert_function = modules.export_of("node:assert", "default");
    try testing.expect(object.is_callable(assert_function));
    try testing.expectEqualStrings(
        "assert",
        try text_of(rt, try mod_prop(rt, assert_function, "name")),
    );
    try testing.expectEqual(
        @as(f64, 0),
        value_module.to_number_unchecked(try mod_prop(rt, assert_function, "length")),
    );
    const entries = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "AssertionError", .length = 1 },
        .{ .name = "ok", .length = 0 },
        .{ .name = "fail", .length = 1 },
        .{ .name = "equal", .length = 2 },
        .{ .name = "notEqual", .length = 2 },
        .{ .name = "deepEqual", .length = 2 },
        .{ .name = "notDeepEqual", .length = 2 },
        .{ .name = "deepStrictEqual", .length = 2 },
        .{ .name = "notDeepStrictEqual", .length = 2 },
        .{ .name = "strictEqual", .length = 2 },
        .{ .name = "notStrictEqual", .length = 2 },
        .{ .name = "partialDeepStrictEqual", .length = 2 },
        .{ .name = "match", .length = 2 },
        .{ .name = "doesNotMatch", .length = 2 },
        .{ .name = "throws", .length = 1 },
        .{ .name = "rejects", .length = 1 },
        .{ .name = "doesNotThrow", .length = 1 },
        .{ .name = "doesNotReject", .length = 1 },
        .{ .name = "ifError", .length = 1 },
        .{ .name = "strict", .length = 0 },
        .{ .name = "Assert", .length = 1 },
    };
    for (entries) |entry| {
        const held = try mod_prop(rt, assert_function, entry.name);
        try testing.expectEqual(modules.export_of("node:assert", entry.name), held);
        try testing.expect(object.is_callable(held));
        const length = try mod_prop(rt, held, "length");
        try testing.expectEqual(entry.length, value_module.to_number_unchecked(length));
    }
    const strict = modules.export_of("node:assert/strict", "default");
    try testing.expectEqual(try mod_prop(rt, assert_function, "strict"), strict);
    try testing.expectEqual(strict, try mod_prop(rt, strict, "strict"));
    try testing.expectEqual(
        modules.export_of("node:assert", "AssertionError"),
        modules.export_of("node:assert/strict", "AssertionError"),
    );
    try testing.expectEqual(
        modules.export_of("node:assert", "Assert"),
        modules.export_of("node:assert/strict", "Assert"),
    );
    const strict_equal = modules.export_of("node:assert", "strictEqual");
    try testing.expectEqual(strict_equal, try mod_prop(rt, strict, "equal"));
    try testing.expectEqual(
        modules.export_of("node:assert", "deepStrictEqual"),
        try mod_prop(rt, strict, "deepEqual"),
    );
}

test "ok, equal and the comparisons pass and fail through node:assert" {
    //
    // Every comparison passes the values node passes and fails the values node
    // fails, with node's operator, code and message, a message argument replaces
    // the generated message, and the strict module compares strictly where the
    // loose module compares loosely.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const assert_function = modules.export_of("node:assert", "default");
    const strict = modules.export_of("node:assert/strict", "default");
    const one = mod_num(1);
    const two = mod_num(2);
    const one_text = mod_text(rt, "1");
    try mod_expect_pass(mod_call(rt, assert_function, "ok", &.{value_module.true_value}));
    try mod_expect_pass(mod_call(rt, assert_function, "ok", &.{mod_text(rt, "x")}));
    try mod_expect_failure(rt, mod_call(rt, assert_function, "ok", &.{mod_num(0)}), "==", "falsy");
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "ok", &.{ value_module.false_value, mod_text(rt, "custom") }),
        "==",
        "custom",
    );
    const called = test_runtime.outcome_of(
        rt,
        function.call(rt, assert_function, undefined_value, &.{one}),
    );
    try mod_expect_pass(called);
    const called_fail = test_runtime.outcome_of(
        rt,
        function.call(rt, assert_function, undefined_value, &.{mod_num(0)}),
    );
    try mod_expect_failure(rt, called_fail, "==", "falsy");
    try mod_expect_pass(mod_call(rt, assert_function, "equal", &.{ one, one_text }));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "equal", &.{ one, two }),
        "==",
        "1 == 2",
    );
    try mod_expect_pass(mod_call(rt, assert_function, "notEqual", &.{ one, two }));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "notEqual", &.{ one, one_text }),
        "!=",
        "1 != '1'",
    );
    try mod_expect_pass(mod_call(rt, assert_function, "strictEqual", &.{ one, one }));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "strictEqual", &.{ one, one_text }),
        "strictEqual",
        "strictly equal",
    );
    try mod_expect_pass(mod_call(rt, assert_function, "notStrictEqual", &.{ one, one_text }));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "notStrictEqual", &.{ one, one }),
        "notStrictEqual",
        "strictly unequal",
    );
    const nan = mod_num(std.math.nan(f64));
    try mod_expect_pass(mod_call(rt, assert_function, "strictEqual", &.{ nan, nan }));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "strictEqual", &.{ mod_num(0), mod_num(-0.0) }),
        "strictEqual",
        "strictly equal",
    );
    const loose_first = try mod_json(rt, "{\"x\":1,\"list\":[1,2]}");
    const loose_second = try mod_json(rt, "{\"x\":\"1\",\"list\":[1,2]}");
    const same = try mod_json(rt, "{\"x\":1,\"list\":[1,2]}");
    const other = try mod_json(rt, "{\"x\":2}");
    const deep_loose = mod_call(rt, assert_function, "deepEqual", &.{ loose_first, loose_second });
    try mod_expect_pass(deep_loose);
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "deepEqual", &.{ loose_first, other }),
        "deepEqual",
        "loosely deep-equal",
    );
    try mod_expect_pass(mod_call(rt, assert_function, "deepStrictEqual", &.{ loose_first, same }));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "deepStrictEqual", &.{ loose_first, loose_second }),
        "deepStrictEqual",
        "strictly deep-equal",
    );
    try mod_expect_pass(
        mod_call(rt, assert_function, "notDeepEqual", &.{ loose_first, other }),
    );
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "notDeepEqual", &.{ loose_first, same }),
        "notDeepEqual",
        "loosely deep-equal",
    );
    try mod_expect_pass(
        mod_call(rt, assert_function, "notDeepStrictEqual", &.{ loose_first, loose_second }),
    );
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "notDeepStrictEqual", &.{ loose_first, same }),
        "notDeepStrictEqual",
        "strictly deep-equal",
    );
    const whole = try mod_json(rt, "{\"x\":1,\"y\":2}");
    const part = try mod_json(rt, "{\"x\":1}");
    try mod_expect_pass(
        mod_call(rt, assert_function, "partialDeepStrictEqual", &.{ whole, part }),
    );
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "partialDeepStrictEqual", &.{ part, other }),
        "partialDeepStrictEqual",
        "partially and strictly deep-equal",
    );
    try mod_expect_failure(
        rt,
        mod_call(rt, strict, "equal", &.{ one, one_text }),
        "strictEqual",
        "strictly equal",
    );
    try mod_expect_pass(mod_call(rt, strict, "equal", &.{ one, one }));
    try mod_expect_failure(
        rt,
        mod_call(rt, strict, "deepEqual", &.{ loose_first, loose_second }),
        "deepStrictEqual",
        "strictly deep-equal",
    );
    try mod_expect_pass(mod_call(rt, strict, "ok", &.{one}));
    const custom = mod_call(rt, assert_function, "equal", &.{ one, two, mod_text(rt, "mine") });
    try mod_expect_failure(rt, custom, "==", "mine");
    try testing.expectEqual(
        value_module.false_value,
        try mod_prop(rt, custom.thrown, "generatedMessage"),
    );
    try testing.expectEqual(one, try mod_prop(rt, custom.thrown, "actual"));
    try testing.expectEqual(two, try mod_prop(rt, custom.thrown, "expected"));
}

test "fail, ifError, match and doesNotMatch through node:assert" {
    //
    // fail throws "Failed", a given message, or a given Error as it is. ifError
    // passes null and undefined and fails every other value. match and
    // doesNotMatch pass and fail against a RegExp and refuse a string that is not
    // a string and a pattern that is not a RegExp.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const assert_function = modules.export_of("node:assert", "default");
    try mod_expect_failure(rt, mod_call(rt, assert_function, "fail", &.{}), "fail", "Failed");
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "fail", &.{mod_text(rt, "nope")}),
        "fail",
        "nope",
    );
    const boom = errors.create_error(rt, .type_error, "te");
    const rethrown = mod_call(rt, assert_function, "fail", &.{boom});
    try testing.expect(rethrown == .thrown);
    try testing.expectEqual(boom, rethrown.thrown);
    try mod_expect_pass(mod_call(rt, assert_function, "ifError", &.{value_module.null_value}));
    try mod_expect_pass(mod_call(rt, assert_function, "ifError", &.{undefined_value}));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "ifError", &.{boom}),
        "ifError",
        "ifError got unwanted exception: te",
    );
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "ifError", &.{mod_text(rt, "x")}),
        "ifError",
        "ifError got unwanted exception: 'x'",
    );
    const regexp_class = test_runtime.lookup(rt, "RegExp");
    const ell = try function.construct(rt, regexp_class, &.{mod_text(rt, "ell")}, regexp_class);
    const zed = try function.construct(rt, regexp_class, &.{mod_text(rt, "z")}, regexp_class);
    const hello = mod_text(rt, "hello");
    try mod_expect_pass(mod_call(rt, assert_function, "match", &.{ hello, ell }));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "match", &.{ hello, zed }),
        "match",
        "did not match the regular expression /z/",
    );
    try mod_expect_pass(mod_call(rt, assert_function, "doesNotMatch", &.{ hello, zed }));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "doesNotMatch", &.{ hello, ell }),
        "doesNotMatch",
        "expected to not match the regular expression /ell/",
    );
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "match", &.{ mod_num(5), ell }),
        "match",
        "must be of type string",
    );
    const bad_pattern = mod_call(rt, assert_function, "match", &.{ hello, mod_text(rt, "ell") });
    try testing.expect(bad_pattern == .thrown);
    try testing.expectEqualStrings(
        "TypeError",
        try text_of(rt, try mod_prop(rt, bad_pattern.thrown, "name")),
    );
    try testing.expectEqualStrings(
        "ERR_INVALID_ARG_TYPE",
        try text_of(rt, try mod_prop(rt, bad_pattern.thrown, "code")),
    );
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "match", &.{ hello, zed, mod_text(rt, "why") }),
        "match",
        "why",
    );
}

test "throws and doesNotThrow through node:assert" {
    //
    // throws passes with no matcher, a constructor, a RegExp, an object of
    // properties and a validation function, and fails when nothing throws or the
    // matcher refuses the error. doesNotThrow passes a quiet function, passes an
    // error of another kind through, and fails an error it was told to watch for.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const assert_function = modules.export_of("node:assert", "default");
    const throw_type = mod_function(rt, mod_throw_type);
    const quiet = mod_function(rt, mod_return_seven);
    try mod_expect_pass(mod_call(rt, assert_function, "throws", &.{throw_type}));
    const type_error = test_runtime.lookup(rt, "TypeError");
    const range_error = test_runtime.lookup(rt, "RangeError");
    try mod_expect_pass(mod_call(rt, assert_function, "throws", &.{ throw_type, type_error }));
    const regexp_class = test_runtime.lookup(rt, "RegExp");
    const typed = try function.construct(rt, regexp_class, &.{mod_text(rt, "typ")}, regexp_class);
    try mod_expect_pass(mod_call(rt, assert_function, "throws", &.{ throw_type, typed }));
    const by_name = try mod_json(rt, "{\"name\":\"TypeError\",\"message\":\"typed\"}");
    try mod_expect_pass(mod_call(rt, assert_function, "throws", &.{ throw_type, by_name }));
    const accept = mod_function(rt, mod_accept_error);
    try mod_expect_pass(mod_call(rt, assert_function, "throws", &.{ throw_type, accept }));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "throws", &.{quiet}),
        "throws",
        "Missing expected exception",
    );
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "throws", &.{ throw_type, range_error }),
        "throws",
        "instance of \"RangeError\"",
    );
    const refuse = mod_function(rt, mod_refuse_error);
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "throws", &.{ throw_type, refuse }),
        "throws",
        "validation function",
    );
    try mod_expect_pass(mod_call(rt, assert_function, "doesNotThrow", &.{quiet}));
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "doesNotThrow", &.{throw_type}),
        "doesNotThrow",
        "Got unwanted exception",
    );
    const other = mod_call(rt, assert_function, "doesNotThrow", &.{ throw_type, range_error });
    try testing.expect(other == .thrown);
    try testing.expectEqualStrings(
        "TypeError",
        try text_of(rt, try mod_prop(rt, other.thrown, "name")),
    );
    try mod_expect_failure(
        rt,
        mod_call(rt, assert_function, "doesNotThrow", &.{ throw_type, type_error }),
        "doesNotThrow",
        "Got unwanted exception",
    );
}

test "rejects and doesNotReject through node:assert" {
    //
    // rejects passes a rejected promise and a function returning one, with a
    // constructor matcher, and fails a promise that fulfils. doesNotReject passes
    // a fulfilled promise and fails a rejected one. Both give promises.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const assert_function = modules.export_of("node:assert", "default");
    const promise_class = test_runtime.lookup(rt, "Promise");
    const boom = errors.create_error(rt, .type_error, "rejected");
    const rejected = try node_shared.call_method(rt, promise_class, "reject", &.{boom});
    const fulfilled = try node_shared.call_method(rt, promise_class, "resolve", &.{mod_num(1)});
    var outcome = mod_call(rt, assert_function, "rejects", &.{rejected});
    try testing.expect(outcome == .value);
    try testing.expect(value_module.is_object(outcome.value));
    var awaited = try await_outcome(rt, outcome.value);
    try testing.expect(awaited == .value);
    const type_error = test_runtime.lookup(rt, "TypeError");
    const rejected_again = try node_shared.call_method(rt, promise_class, "reject", &.{boom});
    outcome = mod_call(rt, assert_function, "rejects", &.{ rejected_again, type_error });
    awaited = try await_outcome(rt, outcome.value);
    try testing.expect(awaited == .value);
    outcome = mod_call(rt, assert_function, "rejects", &.{fulfilled});
    awaited = try await_outcome(rt, outcome.value);
    try mod_expect_failure(rt, awaited, "rejects", "Missing expected rejection");
    const fulfilled_again = try node_shared.call_method(
        rt,
        promise_class,
        "resolve",
        &.{mod_num(2)},
    );
    outcome = mod_call(rt, assert_function, "doesNotReject", &.{fulfilled_again});
    awaited = try await_outcome(rt, outcome.value);
    try testing.expect(awaited == .value);
    const rejected_third = try node_shared.call_method(rt, promise_class, "reject", &.{boom});
    outcome = mod_call(rt, assert_function, "doesNotReject", &.{rejected_third});
    awaited = try await_outcome(rt, outcome.value);
    try mod_expect_failure(rt, awaited, "doesNotReject", "Got unwanted rejection");
    const throw_type = mod_function(rt, mod_throw_type);
    outcome = mod_call(rt, assert_function, "rejects", &.{throw_type});
    try testing.expect(outcome == .value);
    awaited = try await_outcome(rt, outcome.value);
    try testing.expect(awaited == .thrown);
    try mod_expect_prop_text(rt, awaited.thrown, "name", "TypeError");
    try mod_expect_prop_text(rt, awaited.thrown, "message", "typed");
    const quiet = mod_function(rt, mod_return_seven);
    outcome = mod_call(rt, assert_function, "doesNotReject", &.{quiet});
    try testing.expect(outcome == .value);
    awaited = try await_outcome(rt, outcome.value);
    try testing.expect(awaited == .thrown);
    const quiet_message = try text_of(rt, try mod_prop(rt, awaited.thrown, "message"));
    try testing.expect(
        std.mem.indexOf(u8, quiet_message, "Expected instance of Promise") != null,
    );
}

test "AssertionError and the Assert class through node:assert" {
    //
    // AssertionError keeps its message, actual, expected, operator and code, is an
    // Error, and generates node's message when none is given. An Assert instance
    // compares as its options direct, and its methods pass and fail as the
    // module's do.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const constructor = modules.export_of("node:assert", "AssertionError");
    const options = try mod_json(rt, "{\"message\":\"m\",\"operator\":\"===\"}");
    try node_shared.set_property(rt, options, "actual", mod_num(1));
    try node_shared.set_property(rt, options, "expected", mod_num(2));
    const made = try function.construct(rt, constructor, &.{options}, constructor);
    try mod_expect_prop_text(rt, made, "name", "AssertionError");
    try mod_expect_prop_text(rt, made, "code", "ERR_ASSERTION");
    try mod_expect_prop_text(rt, made, "message", "m");
    try mod_expect_prop_text(rt, made, "operator", "===");
    try testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(try mod_prop(rt, made, "actual")),
    );
    try testing.expectEqual(
        @as(f64, 2),
        value_module.to_number_unchecked(try mod_prop(rt, made, "expected")),
    );
    try testing.expectEqual(
        value_module.false_value,
        try mod_prop(rt, made, "generatedMessage"),
    );
    const error_class = test_runtime.lookup(rt, "Error");
    const error_prototype = try mod_prop(rt, error_class, "prototype");
    const made_prototype = try object.get_prototype_of(rt, made);
    const made_grandparent = try object.get_prototype_of(rt, made_prototype);
    try testing.expectEqual(error_prototype, made_grandparent);
    const generated_options = try mod_json(rt, "{\"operator\":\"strictEqual\"}");
    try node_shared.set_property(rt, generated_options, "actual", mod_num(1));
    try node_shared.set_property(rt, generated_options, "expected", mod_num(2));
    const generated = try function.construct(rt, constructor, &.{generated_options}, constructor);
    try testing.expectEqual(
        value_module.true_value,
        try mod_prop(rt, generated, "generatedMessage"),
    );
    const generated_message = try text_of(rt, try mod_prop(rt, generated, "message"));
    try testing.expect(std.mem.indexOf(u8, generated_message, "1 !== 2") != null);
    const assert_class = modules.export_of("node:assert", "Assert");
    const strict_options = try mod_json(rt, "{\"strict\":true}");
    const strict_instance = try function.construct(
        rt,
        assert_class,
        &.{strict_options},
        assert_class,
    );
    try testing.expect(value_module.is_object(strict_instance));
    try mod_expect_pass(mod_call(rt, strict_instance, "ok", &.{value_module.true_value}));
    try mod_expect_failure(
        rt,
        mod_call(rt, strict_instance, "equal", &.{ mod_num(1), mod_text(rt, "1") }),
        "strictEqual",
        "strictly equal",
    );
    try mod_expect_pass(mod_call(rt, strict_instance, "equal", &.{ mod_num(1), mod_num(1) }));
    const loose_options = try mod_json(rt, "{\"strict\":false}");
    const loose_instance = try function.construct(
        rt,
        assert_class,
        &.{loose_options},
        assert_class,
    );
    try mod_expect_pass(mod_call(rt, loose_instance, "equal", &.{ mod_num(1), mod_text(rt, "1") }));
    try mod_expect_failure(
        rt,
        mod_call(rt, loose_instance, "equal", &.{ mod_num(1), mod_num(2) }),
        "==",
        "1 == 2",
    );
    const bare = try function.construct(rt, assert_class, &.{}, assert_class);
    try mod_expect_pass(mod_call(rt, bare, "ok", &.{mod_num(1)}));
    try mod_expect_failure(rt, mod_call(rt, bare, "fail", &.{}), "fail", "Failed");
}
