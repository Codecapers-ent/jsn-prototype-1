//
// Tests node-assert.zig against node v26.15.0's results for the same calls: AssertionError
// and its messages, innerOk and innerFail, every assertion method, throws and rejects with
// their matchers, ifError, match, and the Assert class. The dependencies are the real
// node:internal/errors, node:internal/util/comparisons and node:internal/util/types states
// and node-diff.zig's functions, with a colors object holding no colors, as jsn's
// node:internal/util/colors does.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_assert = @import("node-assert.zig");
const node_comparisons = @import("node-comparisons.zig");
const node_diff = @import("node-diff.zig");
const node_errors = @import("node-errors.zig");
const node_primordials = @import("node-primordials.zig");
const node_shared = @import("node-shared.zig");
const node_util_types = @import("node-util-types.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Outcome = test_runtime.Outcome;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns the text of a string value as UTF-8, owned by the testing allocator.
//
fn text_of(rt: *Runtime, value: Value) ![]u8 {
    try testing.expect(value_module.is_string(value));
    const units = string.units_of(rt, value);
    var out: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < string.units_length(units)) : (index += 1) {
        try out.append(testing.allocator, @intCast(string.unit_at(units, index)));
    }
    return out.toOwnedSlice(testing.allocator);
}

//
// Checks that a string value holds the expected text.
//
fn expect_text(rt: *Runtime, expected: []const u8, value: Value) !void {
    const got = try text_of(rt, value);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

//
// Returns a string value.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return test_runtime.text(rt, bytes);
}

//
// Returns a number value.
//
fn number(value: f64) Value {
    return test_runtime.number(value);
}

//
// The no-op colors.refresh for the tests' colors object.
//
fn refresh_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// Makes a colors object as jsn's node:internal/util/colors has it: every color empty,
// hasColors false and a refresh method.
//
pub fn make_colors(rt: *Runtime) Value {
    const colors = object.create_plain_object(rt);
    const names = [_][]const u8{ "blue", "green", "white", "yellow", "red", "gray", "clear", "reset" };
    for (names) |name| {
        node_shared.define_data(rt, colors, name, text(rt, ""), 7);
    }
    node_shared.define_data(rt, colors, "hasColors", value_module.false_value, 7);
    const refresh = define.create_function(rt, refresh_body, define.key_of(rt, "refresh"), 0);
    node_shared.define_data(rt, colors, "refresh", refresh, 7);
    return colors;
}

//
// Makes the module state as evaluate_assert does, from the real dependency states, with
// `inspect` as internal/util/inspect's inspect when given, and returns it.
//
pub fn make_assert_with(rt: *Runtime, inspect: ?Value) !Value {
    const errors_state = try node_errors.create_errors(rt);
    rt.node_errors_state = errors_state;
    // The process node's getStackedDiff reads, with a standard error that is not a
    // terminal.
    const stderr = object.create_plain_object(rt);
    node_shared.define_data(rt, stderr, "isTTY", value_module.false_value, 7);
    const process = object.create_plain_object(rt);
    node_shared.define_data(rt, process, "stderr", stderr, 7);
    const primordials = try node_primordials.__make_primordials(rt);
    const types_state = try node_util_types.create_util_types(rt);
    const types = try node_shared.state_get(rt, types_state, "types");
    const comparisons = try node_comparisons.create_comparisons(rt, primordials, types);
    const colors = make_colors(rt);
    const deps = node_assert.Dependencies{
        .validate_object = try node_shared.state_get(rt, errors_state, "validateObject"),
        .validate_function = try node_shared.state_get(rt, errors_state, "validateFunction"),
        .validate_one_of = try node_shared.state_get(rt, errors_state, "validateOneOf"),
        .is_error_stack_trace_limit_writable = try node_shared.state_get(
            rt,
            errors_state,
            "isErrorStackTraceLimitWritable",
        ),
        .inspect = inspect orelse try node_shared.state_get(rt, errors_state, "inspect"),
        .myers_diff = node_diff.make_function(rt, node_diff.myers_diff_body, "myersDiff", 2, colors),
        .print_myers_diff = node_diff.make_function(
            rt,
            node_diff.print_myers_diff_body,
            "printMyersDiff",
            2,
            colors,
        ),
        .print_simple_myers_diff = node_diff.make_function(
            rt,
            node_diff.print_simple_myers_diff_body,
            "printSimpleMyersDiff",
            1,
            colors,
        ),
        .is_deep_equal = try node_shared.state_get(rt, comparisons, "isDeepEqual"),
        .is_deep_strict_equal = try node_shared.state_get(rt, comparisons, "isDeepStrictEqual"),
        .is_partial_strict_equal = try node_shared.state_get(rt, comparisons, "isPartialStrictEqual"),
        .colors = colors,
        .is_promise = try node_shared.state_get(rt, types_state, "isPromise"),
        .is_reg_exp = try node_shared.state_get(rt, types_state, "isRegExp"),
        .is_native_error = try node_shared.state_get(rt, types_state, "isNativeError"),
        .process = process,
    };
    return node_assert.create_assert(rt, deps);
}

//
// Makes the module state with the real inspect.
//
pub fn make_assert(rt: *Runtime) !Value {
    return make_assert_with(rt, null);
}

//
// An inspect for the diff tests: an object's `shown` property, or the value as String()
// gives it, so a test sets the lines createErrDiff sees.
//
fn shown_inspect_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const value = define.argument(call, 0);
    if (value_module.is_object(value)) {
        const shown_text = try property(rt, value, "shown");
        if (value_module.is_string(shown_text)) {
            return shown_text;
        }
    }
    if (value_module.is_string(value)) {
        return node_assert.template(rt, &.{ .{ .literal = "'" }, .{ .value = value }, .{ .literal = "'" } });
    }
    return @import("../conversions.zig").to_string(rt, value);
}

//
// Makes an object whose shown inspection is `shown`.
//
fn shown(rt: *Runtime, lines: []const u8) Value {
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "shown", text(rt, lines), 7);
    return made;
}

//
// Calls the assert function's method `name` with `args`.
//
fn call_assert(rt: *Runtime, state: Value, name: []const u8, args: []const Value) !Outcome {
    const assert_function = try node_shared.state_get(rt, state, "assert");
    const method = try property(rt, assert_function, name);
    return test_runtime.outcome_of(rt, function.call(rt, method, assert_function, args));
}

//
// Checks a thrown outcome's name, code and message.
//
fn expect_thrown(
    rt: *Runtime,
    outcome: Outcome,
    name: []const u8,
    code: ?[]const u8,
    message: []const u8,
) !void {
    try testing.expect(outcome == .thrown);
    const thrown = outcome.thrown;
    try expect_text(rt, name, try property(rt, thrown, "name"));
    if (code) |wanted| {
        try expect_text(rt, wanted, try property(rt, thrown, "code"));
    }
    try expect_text(rt, message, try property(rt, thrown, "message"));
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

//
// Checks that the own enumerable keys of `target` are `names`, in order.
//
fn expect_keys(rt: *Runtime, target: Value, names: []const []const u8) !void {
    const keys = try object.own_property_keys(rt, target);
    var listed: std.ArrayList([]u8) = .empty;
    defer {
        for (listed.items) |item| testing.allocator.free(item);
        listed.deinit(testing.allocator);
    }
    for (object.keys_of(keys)) |key| {
        if (!value_module.is_string(key)) continue;
        var descriptor: object.PropertyDescriptor = .{};
        _ = try object.get_own_property(rt, target, key, &descriptor);
        if (descriptor.fields & object.descriptor_field.enumerable == 0) continue;
        try listed.append(testing.allocator, try text_of(rt, key));
    }
    try testing.expectEqual(names.len, listed.items.len);
    for (names, listed.items) |wanted, got| {
        try testing.expectEqualStrings(wanted, got);
    }
}

test "AssertionError keeps its message, code, values and node's key order" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const constructor = try node_shared.state_get(rt, state, "AssertionError");
    const options = options_with(rt, &.{ "message", "actual", "expected", "operator" }, &.{
        text(rt, "hi"),
        number(1),
        number(2),
        text(rt, "foo"),
    });
    const made = try function.construct(rt, constructor, &.{options}, constructor);
    try expect_text(rt, "hi", try property(rt, made, "message"));
    try expect_text(rt, "AssertionError", try property(rt, made, "name"));
    try expect_text(rt, "ERR_ASSERTION", try property(rt, made, "code"));
    try expect_text(rt, "simple", try property(rt, made, "diff"));
    try testing.expectEqual(value_module.false_value, try property(rt, made, "generatedMessage"));
    try expect_keys(rt, made, &.{ "generatedMessage", "code", "actual", "expected", "operator", "diff" });
    const prototype = try property(rt, constructor, "prototype");
    const to_string = try property(rt, prototype, "toString");
    try expect_text(rt, "AssertionError [ERR_ASSERTION]: hi", try function.call(rt, to_string, made, &.{}));

    // No message: "1 foo 2" for an operator with no readable form.
    const generated = try function.construct(rt, constructor, &.{options_with(
        rt,
        &.{ "actual", "expected", "operator" },
        &.{ number(1), number(2), text(rt, "foo") },
    )}, constructor);
    try expect_text(rt, "1 foo 2", try property(rt, generated, "message"));
    try testing.expectEqual(value_module.true_value, try property(rt, generated, "generatedMessage"));

    // A Symbol message goes through String().
    const symbol = @import("../symbol.zig").create_symbol(rt, text(rt, "s"));
    const symbolic = try function.construct(rt, constructor, &.{options_with(
        rt,
        &.{"message"},
        &.{symbol},
    )}, constructor);
    try expect_text(rt, "Symbol(s)", try property(rt, symbolic, "message"));

    // Options that are not an object throw validateObject's error.
    const refused = test_runtime.outcome_of(rt, function.construct(rt, constructor, &.{number(5)}, constructor));
    try expect_thrown(
        rt,
        refused,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options\" argument must be of type object. Received type number (5)",
    );

    // Called without new.
    const plain = test_runtime.outcome_of(rt, function.call(rt, constructor, undefined_value, &.{options}));
    try testing.expect(plain == .thrown);
}

test "AssertionError details put each detail under numbered keys" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const constructor = try node_shared.state_get(rt, state, "AssertionError");
    const detail = options_with(rt, &.{ "message", "actual", "expected", "operator", "stack" }, &.{
        text(rt, "m"),
        number(1),
        number(2),
        text(rt, "op"),
        text(rt, "s"),
    });
    const details = array.create_array_from(rt, &.{detail});
    const made = try function.construct(rt, constructor, &.{options_with(rt, &.{"details"}, &.{details})}, constructor);
    try expect_keys(rt, made, &.{
        "generatedMessage", "code",        "actual",       "expected",
        "operator",         "message 0",   "actual 0",     "expected 0",
        "operator 0",       "stack trace 0", "diff",
    });
    try expect_text(rt, "undefined undefined undefined", try property(rt, made, "message"));
}

test "strictEqual messages follow createErrDiff" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    try expect_thrown(
        rt,
        try call_assert(rt, state, "strictEqual", &.{ number(1), number(2) }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected values to be strictly equal:\n\n1 !== 2\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "strictEqual", &.{ number(1), number(2), text(rt, "custom msg") }),
        "AssertionError",
        "ERR_ASSERTION",
        "custom msg\n\n1 !== 2\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "strictEqual", &.{
            number(1),
            number(2),
            text(rt, "fmt %s %d"),
            text(rt, "x"),
            number(5),
        }),
        "AssertionError",
        "ERR_ASSERTION",
        "fmt x 5\n\n1 !== 2\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "strictEqual", &.{ number(1), number(2), number(5) }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"message\" argument must be one of type string or function. Received type number (5)",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "strictEqual", &.{number(1)}),
        "TypeError",
        "ERR_MISSING_ARGS",
        "The \"actual\" and \"expected\" arguments must be specified",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "strictEqual", &.{ number(std.math.nan(f64)), number(1) }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected values to be strictly equal:\n\nNaN !== 1\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "strictEqual", &.{ number(0), number(-0.0) }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected values to be strictly equal:\n+ actual - expected\n\n+ 0\n- -0\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "strictEqual", &.{ text(rt, "hello world"), text(rt, "hello there") }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected values to be strictly equal:\n+ actual - expected\n\n+ 'hello world'\n- 'hello there'\n         ^\n",
    );
    const passed = try call_assert(rt, state, "strictEqual", &.{ number(std.math.nan(f64)), number(std.math.nan(f64)) });
    try testing.expect(passed == .value);
}

test "createErrDiff prints a line diff, collapses long runs and marks identical structures" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const inspect = define.create_function(rt, shown_inspect_body, define.key_of(rt, "inspect"), 2);
    const state = try make_assert_with(rt, inspect);
    try expect_thrown(
        rt,
        try call_assert(rt, state, "deepStrictEqual", &.{
            shown(rt, "{\n  a: 1,\n  b: [\n    1,\n    2\n  ]\n}"),
            shown(rt, "{\n  a: 1,\n  b: [\n    1,\n    3\n  ]\n}"),
        }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected values to be strictly deep-equal:\n+ actual - expected\n\n  {\n    a: 1,\n    b: [\n      1,\n+     2\n-     3\n    ]\n  }\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "strictEqual", &.{ shown(rt, "{\n  a: 1\n}"), shown(rt, "{\n  a: 1\n}") }),
        "AssertionError",
        "ERR_ASSERTION",
        "Values have same structure but are not reference-equal:\n\n{\n  a: 1\n}\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "strictEqual", &.{ shown(rt, "{\n  a: 1\n}"), shown(rt, "{\n  a: 2\n}") }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected \"actual\" to be reference-equal to \"expected\":\n+ actual - expected\n\n  {\n+   a: 1\n-   a: 2\n  }\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "deepStrictEqual", &.{
            shown(rt, "{\n  a: 1\n}"),
            shown(rt, "{\n  a: 1,\n  b: 2\n}"),
            text(rt, "custom"),
        }),
        "AssertionError",
        "ERR_ASSERTION",
        "custom\n+ actual - expected\n\n  {\n    a: 1,\n-   b: 2\n  }\n",
    );
    // Sixteen lines, the ninth differing: the run of eight before it is collapsed.
    try expect_thrown(
        rt,
        try call_assert(rt, state, "deepStrictEqual", &.{
            shown(rt, "[\n  1,\n  2,\n  3,\n  4,\n  5,\n  6,\n  7,\n  8,\n  9,\n  10,\n  11,\n  12,\n  13,\n  14,\n  15\n]"),
            shown(rt, "[\n  1,\n  2,\n  3,\n  4,\n  5,\n  6,\n  7,\n  8,\n  0,\n  10,\n  11,\n  12,\n  13,\n  14,\n  15\n]"),
        }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected values to be strictly deep-equal:\n+ actual - expected\n... Skipped lines\n\n  [\n    1,\n    2,\n    3,\n    4,\n...\n    8,\n+   9,\n-   0,\n    10,\n    11,\n    12,\n    13,\n    14,\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "partialDeepStrictEqual", &.{
            shown(rt, "{\n  a: 1,\n  b: 2\n}"),
            shown(rt, "{\n  a: 2\n}"),
        }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected values to be partially and strictly deep-equal:\n+ actual - expected\n\n  {\n+   a: 1,\n+   b: 2\n-   a: 2\n  }\n",
    );
}

test "the not and loose methods write node's messages" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const inspect = define.create_function(rt, shown_inspect_body, define.key_of(rt, "inspect"), 2);
    const state = try make_assert_with(rt, inspect);
    try expect_thrown(
        rt,
        try call_assert(rt, state, "notStrictEqual", &.{ number(1), number(1) }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected \"actual\" to be strictly unequal to: 1",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "notStrictEqual", &.{ text(rt, "abcdef"), text(rt, "abcdef") }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected \"actual\" to be strictly unequal to:\n\n'abcdef'",
    );
    const same = shown(rt, "{\n  a: 1\n}");
    try expect_thrown(
        rt,
        try call_assert(rt, state, "notStrictEqual", &.{ same, same }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected \"actual\" not to be reference-equal to \"expected\":\n\n{\n  a: 1\n}\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "deepEqual", &.{ shown(rt, "{\n  a: 1\n}"), shown(rt, "{\n  a: 2\n}") }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected values to be loosely deep-equal:\n\n{\n  a: 1\n}\n\nshould loosely deep-equal\n\n{\n  a: 2\n}",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "notDeepEqual", &.{ shown(rt, "{\n  a: 1\n}"), shown(rt, "{\n  a: 1\n}") }),
        "AssertionError",
        "ERR_ASSERTION",
        "Expected \"actual\" not to be loosely deep-equal to:\n\n{\n  a: 1\n}",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "equal", &.{ number(1), number(2) }),
        "AssertionError",
        "ERR_ASSERTION",
        "1 == 2",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "notEqual", &.{ number(std.math.nan(f64)), number(std.math.nan(f64)) }),
        "AssertionError",
        "ERR_ASSERTION",
        "NaN != NaN",
    );
    const nan_equal = try call_assert(rt, state, "equal", &.{ number(std.math.nan(f64)), number(std.math.nan(f64)) });
    try testing.expect(nan_equal == .value);
}

test "ok and fail follow innerOk and fail" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    var outcome = try call_assert(rt, state, "ok", &.{ number(0), text(rt, "zero") });
    try expect_thrown(rt, outcome, "AssertionError", "ERR_ASSERTION", "zero");
    try testing.expectEqual(value_module.false_value, try property(rt, outcome.thrown, "generatedMessage"));
    outcome = try call_assert(rt, state, "ok", &.{});
    try expect_thrown(rt, outcome, "AssertionError", "ERR_ASSERTION", "No value argument passed to `assert.ok()`");
    try testing.expectEqual(value_module.true_value, try property(rt, outcome.thrown, "generatedMessage"));
    outcome = try call_assert(rt, state, "ok", &.{ value_module.false_value, text(rt, "msg %s"), text(rt, "x") });
    try expect_thrown(rt, outcome, "AssertionError", "ERR_ASSERTION", "msg x");
    try testing.expect(try call_assert(rt, state, "ok", &.{value_module.true_value}) == .value);
    // With no message, getErrMessage quotes the stand-in expression jsn has for the source
    // node reads.
    outcome = try call_assert(rt, state, "ok", &.{number(0)});
    try expect_thrown(
        rt,
        outcome,
        "AssertionError",
        "ERR_ASSERTION",
        "The expression evaluated to a falsy value:\n\n  assert.ok(value)\n",
    );
    try testing.expectEqual(value_module.true_value, try property(rt, outcome.thrown, "generatedMessage"));

    outcome = try call_assert(rt, state, "fail", &.{});
    try expect_thrown(rt, outcome, "AssertionError", "ERR_ASSERTION", "Failed");
    try testing.expectEqual(value_module.true_value, try property(rt, outcome.thrown, "generatedMessage"));
    outcome = try call_assert(rt, state, "fail", &.{number(5)});
    try expect_thrown(rt, outcome, "AssertionError", "ERR_ASSERTION", "5");
    try testing.expectEqual(value_module.false_value, try property(rt, outcome.thrown, "generatedMessage"));
}

//
// A function that throws a TypeError with the message "bad".
//
fn throw_type_error_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return @import("../errors.zig").throw_type_error(rt, "bad");
}

//
// A function that returns undefined.
//
fn return_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// A function that returns false.
//
fn false_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.false_value;
}

test "throws checks Error classes, validation objects and functions as expectedException" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const thrower = define.create_function(rt, throw_type_error_body, runtime_state.name_value(rt, .empty), 0);
    const quiet = define.create_function(rt, return_body, runtime_state.name_value(rt, .empty), 0);
    const type_error = test_runtime.lookup(rt, "TypeError");
    const range_error = test_runtime.lookup(rt, "RangeError");

    try testing.expect(try call_assert(rt, state, "throws", &.{ thrower, type_error }) == .value);
    try expect_thrown(
        rt,
        try call_assert(rt, state, "throws", &.{ thrower, range_error }),
        "AssertionError",
        "ERR_ASSERTION",
        "The error is expected to be an instance of \"RangeError\". Received \"TypeError\"\n\nError message:\n\nbad",
    );
    const outcome = try call_assert(rt, state, "throws", &.{quiet});
    try expect_thrown(rt, outcome, "AssertionError", "ERR_ASSERTION", "Missing expected exception.");
    try expect_text(rt, "throws", try property(rt, outcome.thrown, "operator"));
    try expect_thrown(
        rt,
        try call_assert(rt, state, "throws", &.{ quiet, text(rt, "my message") }),
        "AssertionError",
        "ERR_ASSERTION",
        "Missing expected exception: my message",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "throws", &.{ quiet, type_error, text(rt, "msg") }),
        "AssertionError",
        "ERR_ASSERTION",
        "Missing expected exception (TypeError): msg",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "throws", &.{ thrower, object.create_plain_object(rt) }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The argument 'error' may not be an empty object. Received {}",
    );
    const validator = define.create_function(rt, false_body, runtime_state.name_value(rt, .empty), 1);
    try expect_thrown(
        rt,
        try call_assert(rt, state, "throws", &.{ thrower, validator }),
        "AssertionError",
        "ERR_ASSERTION",
        "The validation function is expected to return \"true\". Received false\n\nCaught error:\n\nTypeError: bad",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "throws", &.{ thrower, text(rt, "bad") }),
        "TypeError",
        "ERR_AMBIGUOUS_ARGUMENT",
        "The \"error/message\" argument is ambiguous. The error message \"bad\" is identical to the message.",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "throws", &.{ thrower, number(5) }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"error\" argument must be of type function or an instance of Error, RegExp, or Object. Received type number (5)",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "throws", &.{ thrower, text(rt, "a"), text(rt, "b") }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"error\" argument must be of type function or an instance of Error, RegExp, or Object. Received type string ('a')",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "throws", &.{number(5)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"fn\" argument must be of type function. Received type number (5)",
    );
    const message_object = options_with(rt, &.{"message"}, &.{text(rt, "bad")});
    try testing.expect(try call_assert(rt, state, "throws", &.{ thrower, message_object }) == .value);
}

test "doesNotThrow follows expectsNoError" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const thrower = define.create_function(rt, throw_type_error_body, runtime_state.name_value(rt, .empty), 0);
    const quiet = define.create_function(rt, return_body, runtime_state.name_value(rt, .empty), 0);
    const type_error = test_runtime.lookup(rt, "TypeError");
    const range_error = test_runtime.lookup(rt, "RangeError");
    try testing.expect(try call_assert(rt, state, "doesNotThrow", &.{quiet}) == .value);
    try expect_thrown(
        rt,
        try call_assert(rt, state, "doesNotThrow", &.{thrower}),
        "AssertionError",
        "ERR_ASSERTION",
        "Got unwanted exception.\nActual message: \"bad\"",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "doesNotThrow", &.{ thrower, text(rt, "msg") }),
        "AssertionError",
        "ERR_ASSERTION",
        "Got unwanted exception: msg\nActual message: \"bad\"",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "doesNotThrow", &.{ thrower, type_error, text(rt, "mm") }),
        "AssertionError",
        "ERR_ASSERTION",
        "Got unwanted exception: mm\nActual message: \"bad\"",
    );
    try expect_thrown(rt, try call_assert(rt, state, "doesNotThrow", &.{ thrower, range_error }), "TypeError", null, "bad");
    try expect_thrown(
        rt,
        try call_assert(rt, state, "doesNotThrow", &.{ thrower, number(5) }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"expected\" argument must be of type function or an instance of RegExp. Received type number (5)",
    );
}

test "ifError and match write node's messages" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    try testing.expect(try call_assert(rt, state, "ifError", &.{value_module.null_value}) == .value);
    try expect_thrown(
        rt,
        try call_assert(rt, state, "ifError", &.{text(rt, "str")}),
        "AssertionError",
        "ERR_ASSERTION",
        "ifError got unwanted exception: 'str'",
    );
    const regexp_constructor = test_runtime.lookup(rt, "RegExp");
    const x = try function.construct(rt, regexp_constructor, &.{text(rt, "x")}, regexp_constructor);
    const b = try function.construct(rt, regexp_constructor, &.{text(rt, "b")}, regexp_constructor);
    var outcome = try call_assert(rt, state, "match", &.{ text(rt, "abc"), x });
    try expect_thrown(
        rt,
        outcome,
        "AssertionError",
        "ERR_ASSERTION",
        "The input did not match the regular expression /x/. Input:\n\n'abc'\n",
    );
    try testing.expectEqual(value_module.true_value, try property(rt, outcome.thrown, "generatedMessage"));
    try expect_thrown(
        rt,
        try call_assert(rt, state, "match", &.{ number(5), x }),
        "AssertionError",
        "ERR_ASSERTION",
        "The \"string\" argument must be of type string. Received type number (5)",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "doesNotMatch", &.{ text(rt, "abc"), b }),
        "AssertionError",
        "ERR_ASSERTION",
        "The input was expected to not match the regular expression /b/. Input:\n\n'abc'\n",
    );
    try expect_thrown(
        rt,
        try call_assert(rt, state, "match", &.{ text(rt, "abc"), text(rt, "x") }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"regexp\" argument must be an instance of RegExp. Received type string ('x')",
    );
    outcome = try call_assert(rt, state, "match", &.{ text(rt, "abc"), x, text(rt, "mine") });
    try expect_thrown(rt, outcome, "AssertionError", "ERR_ASSERTION", "mine");
    try testing.expectEqual(value_module.false_value, try property(rt, outcome.thrown, "generatedMessage"));
}

test "assert, strict and Assert hold node's properties in node's order" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const assert_function = try node_shared.state_get(rt, state, "assert");
    try expect_keys(rt, assert_function, &.{
        "AssertionError",     "ok",             "fail",                   "equal",
        "notEqual",           "deepEqual",      "notDeepEqual",           "deepStrictEqual",
        "notDeepStrictEqual", "strictEqual",    "notStrictEqual",         "partialDeepStrictEqual",
        "match",              "doesNotMatch",   "throws",                 "rejects",
        "doesNotThrow",       "doesNotReject",  "ifError",                "strict",
        "Assert",
    });
    const strict = try property(rt, assert_function, "strict");
    try expect_keys(rt, strict, &.{
        "AssertionError",     "ok",             "fail",                   "equal",
        "notEqual",           "deepEqual",      "notDeepEqual",           "deepStrictEqual",
        "notDeepStrictEqual", "strictEqual",    "notStrictEqual",         "partialDeepStrictEqual",
        "match",              "doesNotMatch",   "throws",                 "rejects",
        "doesNotThrow",       "doesNotReject",  "ifError",                "Assert",
        "strict",
    });
    try testing.expectEqual(try property(rt, assert_function, "strictEqual"), try property(rt, strict, "equal"));
    try testing.expectEqual(strict, try property(rt, strict, "strict"));
    const assert_class = try property(rt, assert_function, "Assert");
    try expect_keys(rt, try property(rt, assert_class, "prototype"), &.{
        "fail",           "ok",                     "equal",        "notEqual",
        "deepEqual",      "notDeepEqual",           "deepStrictEqual", "notDeepStrictEqual",
        "strictEqual",    "notStrictEqual",         "partialDeepStrictEqual", "throws",
        "rejects",        "doesNotThrow",           "doesNotReject", "ifError",
        "match",          "doesNotMatch",
    });

    // Assert() without new, a bad diff option, and the strict and loose instances.
    var outcome = test_runtime.outcome_of(rt, function.call(rt, assert_class, undefined_value, &.{}));
    try expect_thrown(
        rt,
        outcome,
        "TypeError",
        "ERR_CONSTRUCT_CALL_REQUIRED",
        "Class constructor Assert cannot be invoked without `new`",
    );
    outcome = test_runtime.outcome_of(rt, function.construct(rt, assert_class, &.{options_with(
        rt,
        &.{"diff"},
        &.{text(rt, "x")},
    )}, assert_class));
    try expect_thrown(
        rt,
        outcome,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The property 'options.diff' must be one of: 'simple', 'full'. Received 'x'",
    );
    const strict_instance = try function.construct(rt, assert_class, &.{}, assert_class);
    try expect_keys(rt, strict_instance, &.{ "AssertionError", "equal", "deepEqual", "notEqual", "notDeepEqual" });
    const loose_instance = try function.construct(rt, assert_class, &.{options_with(
        rt,
        &.{"strict"},
        &.{value_module.false_value},
    )}, assert_class);
    try expect_keys(rt, loose_instance, &.{"AssertionError"});
}

test "rejects and doesNotReject settle as node's async functions do" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_assert(rt);
    const resolved = try promise.promise_resolve(rt, runtime_state.intrinsic(rt, .promise_constructor), number(1));
    var outcome = try call_assert(rt, state, "rejects", &.{resolved});
    try testing.expect(outcome == .value);
    const pending = outcome.value;
    try testing.expect(promise.is_promise(pending));
    _ = promise.run_jobs(rt);
    const settled = promise.promise_of(pending);
    try testing.expect(settled.state == @import("../object-layout.zig").promise_state.rejected);
    try expect_text(rt, "Missing expected rejection.", try property(rt, settled.result, "message"));

    outcome = try call_assert(rt, state, "rejects", &.{number(5)});
    try testing.expect(outcome == .value);
    _ = promise.run_jobs(rt);
    const refused = promise.promise_of(outcome.value);
    try testing.expect(refused.state == @import("../object-layout.zig").promise_state.rejected);
    try expect_text(
        rt,
        "The \"promiseFn\" argument must be of type function or an instance of Promise. Received type number (5)",
        try property(rt, refused.result, "message"),
    );

    outcome = try call_assert(rt, state, "doesNotReject", &.{resolved});
    try testing.expect(outcome == .value);
    _ = promise.run_jobs(rt);
    try testing.expect(promise.promise_of(outcome.value).state == @import("../object-layout.zig").promise_state.fulfilled);
}

test "addEllipsis and the helpers translate node's" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_text(rt, "a\nb", try node_assert.add_ellipsis(rt, text(rt, "a\nb")));
    try expect_text(
        rt,
        "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n...",
        try node_assert.add_ellipsis(rt, text(rt, "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12")),
    );
    try testing.expect(node_assert.typeof_object(value_module.null_value));
    try testing.expect(!node_assert.typeof_object(number(1)));
    try testing.expectEqualStrings("number", node_assert.typeof_name(number(1)));
    try testing.expectEqualStrings("undefined", node_assert.typeof_name(undefined_value));
    try testing.expect(node_assert.number_is_nan(number(std.math.nan(f64))));
    try testing.expect(!node_assert.number_is_nan(text(rt, "x")));
    try testing.expect(node_assert.has_custom_message_diff(rt, text(rt, "strictEqual")));
    try testing.expect(!node_assert.has_custom_message_diff(rt, text(rt, "deepEqual")));
    try expect_text(rt, "a\\u0001b\\fc\n", try node_assert.escape_source(rt, text(rt, "a\x01b\x0cc\n")));
    try expect_text(rt, "strictEqualObject", node_assert.check_operator(
        rt,
        object.create_plain_object(rt),
        object.create_plain_object(rt),
        text(rt, "strictEqual"),
    ));
    try expect_text(rt, "strictEqual", node_assert.check_operator(rt, number(1), number(2), text(rt, "strictEqual")));
}
