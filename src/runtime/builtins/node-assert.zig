//
// Implements node:assert and node:assert/strict in Zig: the assert function and its
// methods, AssertionError, the Assert class and the strict function, following
// node's lib/assert.js and lib/internal/assert/assertion_error.js from v26.15.0.
// Deep equality comes from node:internal/util/comparisons, the diff in a generated
// message from node:internal/assert/myers_diff, and the coded errors and validators
// from node:internal/errors, the module's three dependencies in that order. Each
// function holds the shared state in its first slot, where JavaScript code cannot
// reach it. node-modules.zig evaluates the modules by calling evaluate_assert and
// evaluate_assert_strict here. docs/node-modules.md explains how built-in modules
// work.
//
const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const inspect = @import("../inspect.zig");
const node_shared = @import("node-shared.zig");
const node_util = @import("node-util.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// The values node:assert takes from its dependencies, in dependency order:
// node:internal/errors, node:internal/assert/myers_diff and
// node:internal/util/comparisons.
//
pub const Dependencies = struct {
    validate_object: Value,
    validate_function: Value,
    invalid_arg_type: Value,
    invalid_arg_value: Value,
    invalid_return_value: Value,
    construct_call_required: Value,
    ambiguous_argument: Value,
    missing_args: Value,
    myers_diff: Value,
    print_myers_diff: Value,
    print_simple_myers_diff: Value,
    is_deep_equal: Value,
    is_deep_strict_equal: Value,
    is_partial_strict_equal: Value,
};

//
// The export names of node:assert and node:assert/strict, in the order their
// cells are filled: the assert function as the default export and each method
// and class under its own name.
//
pub const export_names = [_][]const u8{
    "Assert", "AssertionError", "deepEqual", "deepStrictEqual", "doesNotMatch",
    "doesNotReject", "doesNotThrow", "equal", "fail", "ifError", "match",
    "notDeepEqual", "notDeepStrictEqual", "notEqual", "notStrictEqual", "ok",
    "partialDeepStrictEqual", "rejects", "strict", "strictEqual", "throws",
};

//
// Fills node:assert's exports from the shared state create_assert makes. The
// module's dependencies, in the order its description in the module table lists
// them, are node:internal/errors, node:internal/assert/myers_diff and
// node:internal/util/comparisons.
//
pub fn evaluate_assert(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const deps = Dependencies{
        .validate_object = try node_modules.dependency_export(rt, index, 0, "validateObject"),
        .validate_function = try node_modules.dependency_export(rt, index, 0, "validateFunction"),
        .invalid_arg_type = try node_modules.dependency_export(
            rt,
            index,
            0,
            "ERR_INVALID_ARG_TYPE",
        ),
        .invalid_arg_value = try node_modules.dependency_export(
            rt,
            index,
            0,
            "ERR_INVALID_ARG_VALUE",
        ),
        .invalid_return_value = try node_modules.dependency_export(
            rt,
            index,
            0,
            "ERR_INVALID_RETURN_VALUE",
        ),
        .construct_call_required = try node_modules.dependency_export(
            rt,
            index,
            0,
            "ERR_CONSTRUCT_CALL_REQUIRED",
        ),
        .ambiguous_argument = try node_modules.dependency_export(
            rt,
            index,
            0,
            "ERR_AMBIGUOUS_ARGUMENT",
        ),
        .missing_args = try node_modules.dependency_export(rt, index, 0, "ERR_MISSING_ARGS"),
        .myers_diff = try node_modules.dependency_export(rt, index, 1, "myersDiff"),
        .print_myers_diff = try node_modules.dependency_export(rt, index, 1, "printMyersDiff"),
        .print_simple_myers_diff = try node_modules.dependency_export(
            rt,
            index,
            1,
            "printSimpleMyersDiff",
        ),
        .is_deep_equal = try node_modules.dependency_export(rt, index, 2, "isDeepEqual"),
        .is_deep_strict_equal = try node_modules.dependency_export(
            rt,
            index,
            2,
            "isDeepStrictEqual",
        ),
        .is_partial_strict_equal = try node_modules.dependency_export(
            rt,
            index,
            2,
            "isPartialStrictEqual",
        ),
    };
    const state = try create_assert(rt, deps);
    const assert_function = try node_shared.state_get(rt, state, "assert");
    assert(value_module.is_object(assert_function));
    try node_modules.set_export(rt, index, "default", assert_function);
    for (export_names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Fills node:assert/strict's exports: the strict function node:assert gives as
// its strict property, as the default export, and its methods and classes as
// named exports, the same function objects node:assert gives. The module's one
// dependency is node:assert.
//
pub fn evaluate_assert_strict(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const assert_function = try node_modules.dependency_export(rt, index, 0, "default");
    const strict = try node_shared.property(rt, assert_function, "strict");
    assert(value_module.is_object(strict));
    try node_modules.set_export(rt, index, "default", strict);
    for (export_names) |name| {
        const value = try node_shared.property(rt, strict, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Makes the assert and strict functions, their methods, AssertionError and the
// Assert class, sharing one state object holding the dependency values and every
// function by name, and returns the state. The methods are the same function
// objects on assert, on strict where node reuses them, and on Assert.prototype,
// enumerable as the assignments in node's module made them, in node's order.
//
pub fn create_assert(rt: *Runtime, deps: Dependencies) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "validateObject", deps.validate_object);
    node_shared.state_set(rt, state, "validateFunction", deps.validate_function);
    node_shared.state_set(rt, state, "ERR_INVALID_ARG_TYPE", deps.invalid_arg_type);
    node_shared.state_set(rt, state, "ERR_INVALID_ARG_VALUE", deps.invalid_arg_value);
    node_shared.state_set(rt, state, "ERR_INVALID_RETURN_VALUE", deps.invalid_return_value);
    node_shared.state_set(
        rt,
        state,
        "ERR_CONSTRUCT_CALL_REQUIRED",
        deps.construct_call_required,
    );
    node_shared.state_set(rt, state, "ERR_AMBIGUOUS_ARGUMENT", deps.ambiguous_argument);
    node_shared.state_set(rt, state, "ERR_MISSING_ARGS", deps.missing_args);
    node_shared.state_set(rt, state, "myersDiff", deps.myers_diff);
    node_shared.state_set(rt, state, "printMyersDiff", deps.print_myers_diff);
    node_shared.state_set(rt, state, "printSimpleMyersDiff", deps.print_simple_myers_diff);
    node_shared.state_set(rt, state, "isDeepEqual", deps.is_deep_equal);
    node_shared.state_set(rt, state, "isDeepStrictEqual", deps.is_deep_strict_equal);
    node_shared.state_set(rt, state, "isPartialStrictEqual", deps.is_partial_strict_equal);
    const configs = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "configs", configs);
    const error_prototype = runtime_state.intrinsic(rt, .error_prototype);
    const prototype = object.create_object(rt, error_prototype);
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const assertion_error = node_shared.create_class(
        rt,
        assertion_error_constructor,
        "AssertionError",
        1,
        prototype,
        error_constructor,
        state,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "toString",
        assertion_error_to_string,
        0,
        state,
        false,
    );
    node_shared.state_set(rt, state, "AssertionError", assertion_error);
    const comparison = node_shared.make_plain_function(rt, comparison_body, "Comparison", 0, state);
    node_shared.state_set(rt, state, "Comparison", comparison);
    try make_methods(rt, state);
    const assert_function = node_shared.make_plain_function(rt, ok_body, "assert", 0, state);
    const strict_function = node_shared.make_plain_function(rt, ok_body, "strict", 0, state);
    node_shared.state_set(rt, state, "assert", assert_function);
    const assert_class = node_shared.make_plain_function(
        rt,
        assert_class_constructor,
        "Assert",
        1,
        state,
    );
    node_shared.state_set(rt, state, "Assert", assert_class);
    try fill_assert_function(rt, state, assert_function, strict_function, assert_class, false);
    try fill_assert_function(rt, state, strict_function, strict_function, assert_class, true);
    try fill_assert_prototype(rt, state, assert_class);
    const assert_prototype = try node_shared.property(rt, assert_class, "prototype");
    _ = try object.set_prototype_of(rt, assert_prototype, value_module.null_value);
    assert(value_module.is_object(assert_function));
    assert(value_module.is_object(strict_function));
    return state;
}

//
// Makes every assertion method once and keeps each in the shared state under its
// name, so assert, strict and Assert.prototype hold the same function objects.
//
pub fn make_methods(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const ok = node_shared.make_plain_function(rt, ok_body, "ok", 0, state);
    node_shared.state_set(rt, state, "ok", ok);
    const fail = node_shared.make_plain_function(rt, fail_body, "fail", 1, state);
    node_shared.state_set(rt, state, "fail", fail);
    const equal = node_shared.make_plain_function(rt, equal_body, "equal", 2, state);
    node_shared.state_set(rt, state, "equal", equal);
    const not_equal = node_shared.make_plain_function(rt, not_equal_body, "notEqual", 2, state);
    node_shared.state_set(rt, state, "notEqual", not_equal);
    const deep_equal = node_shared.make_plain_function(rt, deep_equal_body, "deepEqual", 2, state);
    node_shared.state_set(rt, state, "deepEqual", deep_equal);
    const not_deep = node_shared.make_plain_function(
        rt,
        not_deep_equal_body,
        "notDeepEqual",
        2,
        state,
    );
    node_shared.state_set(rt, state, "notDeepEqual", not_deep);
    const deep_strict = node_shared.make_plain_function(
        rt,
        deep_strict_equal_body,
        "deepStrictEqual",
        2,
        state,
    );
    node_shared.state_set(rt, state, "deepStrictEqual", deep_strict);
    const not_deep_strict = node_shared.make_plain_function(
        rt,
        not_deep_strict_equal_body,
        "notDeepStrictEqual",
        2,
        state,
    );
    node_shared.state_set(rt, state, "notDeepStrictEqual", not_deep_strict);
    const strict_equal = node_shared.make_plain_function(
        rt,
        strict_equal_body,
        "strictEqual",
        2,
        state,
    );
    node_shared.state_set(rt, state, "strictEqual", strict_equal);
    const not_strict = node_shared.make_plain_function(
        rt,
        not_strict_equal_body,
        "notStrictEqual",
        2,
        state,
    );
    node_shared.state_set(rt, state, "notStrictEqual", not_strict);
    const partial = node_shared.make_plain_function(
        rt,
        partial_deep_strict_equal_body,
        "partialDeepStrictEqual",
        2,
        state,
    );
    node_shared.state_set(rt, state, "partialDeepStrictEqual", partial);
    const match = node_shared.make_plain_function(rt, match_assert_body, "match", 2, state);
    node_shared.state_set(rt, state, "match", match);
    const does_not_match = node_shared.make_plain_function(
        rt,
        does_not_match_body,
        "doesNotMatch",
        2,
        state,
    );
    node_shared.state_set(rt, state, "doesNotMatch", does_not_match);
    const throws = node_shared.make_plain_function(rt, throws_body, "throws", 1, state);
    node_shared.state_set(rt, state, "throws", throws);
    const rejects = make_async_method(rt, rejects_assert_body, "rejects", 1, state);
    node_shared.state_set(rt, state, "rejects", rejects);
    const does_not_throw = node_shared.make_plain_function(
        rt,
        does_not_throw_body,
        "doesNotThrow",
        1,
        state,
    );
    node_shared.state_set(rt, state, "doesNotThrow", does_not_throw);
    const does_not_reject = make_async_method(rt, does_not_reject_body, "doesNotReject", 1, state);
    node_shared.state_set(rt, state, "doesNotReject", does_not_reject);
    const if_error = node_shared.make_plain_function(rt, if_error_body, "ifError", 1, state);
    node_shared.state_set(rt, state, "ifError", if_error);
}

//
// Puts the methods and classes on the assert or strict function as enumerable
// properties in node's order. The strict function's equal, notEqual, deepEqual
// and notDeepEqual are the strict methods, and its Assert comes before its
// strict property, where the assert function's strict comes before Assert.
//
pub fn fill_assert_function(
    rt: *Runtime,
    state: Value,
    target: Value,
    strict_function: Value,
    assert_class: Value,
    strict_mode: bool,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(target));
    const assertion_error = try node_shared.state_get(rt, state, "AssertionError");
    try node_shared.set_property(rt, target, "AssertionError", assertion_error);
    const order = [_][]const u8{
        "ok", "fail", "equal", "notEqual", "deepEqual", "notDeepEqual",
        "deepStrictEqual", "notDeepStrictEqual", "strictEqual", "notStrictEqual",
        "partialDeepStrictEqual", "match", "doesNotMatch", "throws", "rejects",
        "doesNotThrow", "doesNotReject", "ifError",
    };
    for (order) |name| {
        var value = try node_shared.state_get(rt, state, name);
        if (strict_mode) {
            if (std.mem.eql(u8, name, "equal")) {
                value = try node_shared.state_get(rt, state, "strictEqual");
            } else if (std.mem.eql(u8, name, "notEqual")) {
                value = try node_shared.state_get(rt, state, "notStrictEqual");
            } else if (std.mem.eql(u8, name, "deepEqual")) {
                value = try node_shared.state_get(rt, state, "deepStrictEqual");
            } else if (std.mem.eql(u8, name, "notDeepEqual")) {
                value = try node_shared.state_get(rt, state, "notDeepStrictEqual");
            }
        }
        try node_shared.set_property(rt, target, name, value);
        if (!strict_mode) {
            node_shared.state_set(rt, state, name, value);
        }
    }
    if (strict_mode) {
        try node_shared.set_property(rt, target, "Assert", assert_class);
        try node_shared.set_property(rt, target, "strict", strict_function);
    } else {
        try node_shared.set_property(rt, target, "strict", strict_function);
        try node_shared.set_property(rt, target, "Assert", assert_class);
    }
    node_shared.state_set(rt, state, "strict", strict_function);
}

//
// Puts the methods on Assert.prototype as enumerable properties in node's
// order, the same function objects the assert function holds.
//
pub fn fill_assert_prototype(rt: *Runtime, state: Value, assert_class: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(assert_class));
    const prototype = try node_shared.property(rt, assert_class, "prototype");
    const order = [_][]const u8{
        "fail", "ok", "equal", "notEqual", "deepEqual", "notDeepEqual",
        "deepStrictEqual", "notDeepStrictEqual", "strictEqual", "notStrictEqual",
        "partialDeepStrictEqual", "throws", "rejects", "doesNotThrow",
        "doesNotReject", "ifError", "match", "doesNotMatch",
    };
    for (order) |name| {
        const value = try node_shared.state_get(rt, state, name);
        try node_shared.set_property(rt, prototype, name, value);
    }
}

//
// The Comparison constructor a throws object mismatch prints its comparison
// objects with. It is never called; its name is what inspect writes before the
// object's properties, as node's comparison objects read.
//
pub fn comparison_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    return undefined_value;
}

//
// Returns a value as node's assertion messages write it: every level of it, without
// calling a custom inspect method the value carries. jsn's inspect writes an object in
// its compact form and in key order, where node writes it over several lines with its
// keys sorted, as docs/node-modules.md explains.
//
pub fn inspect_value(rt: *Runtime, value: Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var text: inspect.Text = .empty;
    defer text.deinit(gpa);
    try inspect.inspect_without_custom(rt, &text, value, std.math.maxInt(u64));
    const made = string.string_from_wtf8(rt, text.items);
    assert(value_module.is_string(made));
    return made;
}

//
// Joins the string pieces into one string, as a template literal with those pieces and
// substitutions converted to strings gives. Each piece is a string value already.
//
pub fn join_pieces(rt: *Runtime, pieces: []const Value) Thrown!Value {
    assert(pieces.len > 0);
    var joined = pieces[0];
    assert(value_module.is_string(joined));
    for (pieces[1..]) |piece| {
        assert(value_module.is_string(piece));
        joined = try string.concat(rt, joined, piece);
    }
    assert(value_module.is_string(joined));
    return joined;
}

//
// Returns whether `value` is a primitive for a generated message: null, or a value
// whose type is neither object nor function.
//
pub fn is_primitive_value(value: Value) bool {
    if (value == value_module.null_value) {
        return true;
    }
    if (node_shared.has_object_type(value)) {
        return false;
    }
    return !object.is_callable(value);
}

//
// Returns the header a generated message starts with for `operator`, or undefined when
// the operator has none. The lookup converts the operator to a property key, as
// indexing the headers object in the JavaScript module did.
//
pub fn header_for_operator(rt: *Runtime, operator: Value) Thrown!Value {
    const key = try conversions.to_property_key(rt, operator);
    const headers = [_][2][]const u8{
        .{ "deepStrictEqual", "Expected values to be strictly deep-equal:" },
        .{ "strictEqual", "Expected values to be strictly equal:" },
        .{
            "partialDeepStrictEqual",
            "Expected values to be partially and strictly deep-equal:",
        },
    };
    for (headers) |header| {
        if (value_module.is_string(key) and string.equals_latin1(rt, key, header[0])) {
            return node_shared.text_value(rt, header[1]);
        }
    }
    return undefined_value;
}

//
// Returns the message an AssertionError with no message of its own carries, from the
// actual and expected values and the operator that compared them, as node writes it: a
// diff of the two values for the strict operators, the two values for the loose deep
// operators, and "<actual> <operator> <expected>" for every other operator, fail among
// them. The diff comes from myersDiff and printMyersDiff in the shared state.
//
pub fn create_message(
    rt: *Runtime,
    state: Value,
    actual: Value,
    expected: Value,
    operator: Value,
    diff: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (value_module.is_string(operator)) {
        if (string.equals_latin1(rt, operator, "deepEqual") or
            string.equals_latin1(rt, operator, "notDeepEqual"))
        {
            if (string.equals_latin1(rt, operator, "notDeepEqual")) {
                const actual_text = try inspect_value(rt, actual);
                const expected_text = try inspect_value(rt, expected);
                if (operators.strictly_equal(rt, actual_text, expected_text)) {
                    return join_pieces(rt, &.{
                        node_shared.text_value(
                            rt,
                            "Expected \"actual\" not to be loosely deep-equal to:\n\n",
                        ),
                        actual_text,
                    });
                }
            }
            var not = node_shared.text_value(rt, "");
            if (string.equals_latin1(rt, operator, "notDeepEqual")) {
                not = node_shared.text_value(rt, "not ");
            }
            return join_pieces(rt, &.{
                node_shared.text_value(rt, "Expected values "),
                not,
                node_shared.text_value(rt, "to be loosely deep-equal:\n\n"),
                try inspect_value(rt, actual),
                node_shared.text_value(rt, "\n\nshould "),
                not,
                node_shared.text_value(rt, "loosely deep-equal\n\n"),
                try inspect_value(rt, expected),
            });
        }
        if (string.equals_latin1(rt, operator, "notDeepStrictEqual")) {
            const actual_text = try inspect_value(rt, actual);
            const newline = node_shared.text_value(rt, "\n");
            const lines = try node_shared.call_method(rt, actual_text, "split", &.{newline});
            const count = try node_shared.array_length(rt, lines);
            if (count > 1) {
                return join_pieces(rt, &.{
                    node_shared.text_value(
                        rt,
                        "Expected \"actual\" not to be strictly deep-equal to:\n\n",
                    ),
                    actual_text,
                    newline,
                });
            }
            return join_pieces(rt, &.{
                node_shared.text_value(
                    rt,
                    "Expected \"actual\" not to be strictly deep-equal to: ",
                ),
                actual_text,
            });
        }
        if (string.equals_latin1(rt, operator, "notStrictEqual")) {
            const actual_text = try inspect_value(rt, actual);
            if (value_module.is_object(actual) and actual == expected) {
                const newline = node_shared.text_value(rt, "\n");
                const lines = try node_shared.call_method(rt, actual_text, "split", &.{newline});
                const count = try node_shared.array_length(rt, lines);
                if (count > 1) {
                    return join_pieces(rt, &.{
                        node_shared.text_value(
                            rt,
                            "Expected \"actual\" not to be reference-equal " ++
                                "to \"expected\":\n\n",
                        ),
                        actual_text,
                        newline,
                    });
                }
                return join_pieces(rt, &.{
                    node_shared.text_value(
                        rt,
                        "Expected \"actual\" not to be reference-equal to \"expected\": ",
                    ),
                    actual_text,
                });
            }
            return join_pieces(rt, &.{
                node_shared.text_value(rt, "Expected \"actual\" to be strictly unequal to: "),
                actual_text,
            });
        }
    }
    var header = try header_for_operator(rt, operator);
    if (value_module.is_string(operator) and
        string.equals_latin1(rt, operator, "strictEqual") and
        value_module.is_object(actual) and value_module.is_object(expected))
    {
        const check = try node_shared.state_get(rt, state, "isDeepStrictEqual");
        const outcome = try function.call(rt, check, undefined_value, &.{ actual, expected });
        if (conversions.to_boolean(outcome)) {
            return join_pieces(rt, &.{
                node_shared.text_value(
                    rt,
                    "Values have same structure but are not reference-equal:\n\n",
                ),
                try inspect_value(rt, actual),
                node_shared.text_value(rt, "\n"),
            });
        }
        header = node_shared.text_value(
            rt,
            "Expected \"actual\" to be reference-equal to \"expected\":",
        );
    }
    if (header == undefined_value) {
        return join_pieces(rt, &.{
            try inspect_value(rt, actual),
            node_shared.text_value(rt, " "),
            try node_shared.to_string_value(rt, operator),
            node_shared.text_value(rt, " "),
            try inspect_value(rt, expected),
        });
    }
    const actual_text = try inspect_value(rt, actual);
    const expected_text = try inspect_value(rt, expected);
    if (is_primitive_value(actual) and is_primitive_value(expected)) {
        if (!operators.strictly_equal(rt, actual_text, expected_text)) {
            return join_pieces(rt, &.{
                header,
                node_shared.text_value(rt, "\n\n"),
                actual_text,
                node_shared.text_value(rt, " !== "),
                expected_text,
                node_shared.text_value(rt, "\n"),
            });
        }
    }
    const newline = node_shared.text_value(rt, "\n");
    const actual_lines = try node_shared.call_method(rt, actual_text, "split", &.{newline});
    const expected_lines = try node_shared.call_method(rt, expected_text, "split", &.{newline});
    const myers_diff = try node_shared.state_get(rt, state, "myersDiff");
    const diff_lines = try function.call(
        rt,
        myers_diff,
        undefined_value,
        &.{ actual_lines, expected_lines, value_module.true_value },
    );
    var printer_name: []const u8 = "printSimpleMyersDiff";
    if (value_module.is_string(diff) and string.equals_latin1(rt, diff, "full")) {
        printer_name = "printMyersDiff";
    }
    const print_myers_diff = try node_shared.state_get(rt, state, printer_name);
    const printed = try function.call(
        rt,
        print_myers_diff,
        undefined_value,
        &.{ diff_lines, operator },
    );
    const printed_message = try node_shared.property(rt, printed, "message");
    return join_pieces(rt, &.{
        header,
        node_shared.text_value(rt, "\n+ actual - expected\n"),
        try node_shared.to_string_value(rt, printed_message),
        newline,
    });
}

//
// The AssertionError constructor: the error every assertion function throws when its
// check fails. The options carry the actual and expected values, the operator that
// compared them, a message of the caller's own or none for a generated one, the diff
// form, and the function the stack starts below. Its code is ERR_ASSERTION, and
// generatedMessage records whether the message was generated: it is true when the
// message given is falsy, also when a falsy message such as 0 or "" is kept as it is.
//
pub fn assertion_error_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "AssertionError");
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    const validate_object = try node_shared.state_get(rt, state, "validateObject");
    _ = try function.call(
        rt,
        validate_object,
        undefined_value,
        &.{ options, node_shared.text_value(rt, "options") },
    );
    var message = try node_shared.property(rt, options, "message");
    if (message == undefined_value or message == value_module.null_value) {
        const actual = try node_shared.property(rt, options, "actual");
        const expected = try node_shared.property(rt, options, "expected");
        const operator = try node_shared.property(rt, options, "operator");
        const diff = try node_shared.property(rt, options, "diff");
        message = try create_message(rt, state, actual, expected, operator, diff);
    }
    if (value_module.is_symbol(message)) {
        const string_constructor = try node_shared.read_global(rt, "String");
        message = try function.call(rt, string_constructor, undefined_value, &.{message});
    }
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const made = try function.construct(rt, error_constructor, &.{message}, call.new_target);
    assert(value_module.is_object(made));
    const given_message = try node_shared.property(rt, options, "message");
    var generated = value_module.false_value;
    if (!conversions.to_boolean(given_message)) {
        generated = value_module.true_value;
    }
    try node_shared.set_property(rt, made, "generatedMessage", generated);
    try node_shared.set_property(rt, made, "code", node_shared.text_value(rt, "ERR_ASSERTION"));
    const actual = try node_shared.property(rt, options, "actual");
    try node_shared.set_property(rt, made, "actual", actual);
    try node_shared.set_property(
        rt,
        made,
        "expected",
        try node_shared.property(rt, options, "expected"),
    );
    try node_shared.set_property(
        rt,
        made,
        "operator",
        try node_shared.property(rt, options, "operator"),
    );
    var diff = try node_shared.property(rt, options, "diff");
    if (diff == undefined_value) {
        diff = node_shared.text_value(rt, "simple");
    }
    try node_shared.set_property(rt, made, "diff", diff);
    node_shared.define_data(
        rt,
        made,
        "name",
        node_shared.text_value(rt, "AssertionError"),
        attribute.writable | attribute.configurable,
    );
    const stack_start = try node_shared.property(rt, options, "stackStartFn");
    if (object.is_callable(stack_start)) {
        const error_global = try node_shared.read_global(rt, "Error");
        const args = &.{ made, stack_start };
        _ = try node_shared.call_method(rt, error_global, "captureStackTrace", args);
    }
    return made;
}

//
// AssertionError.prototype.toString: the error as one line,
// "AssertionError [ERR_ASSERTION]: <message>", as node's is, reading name, code and
// message from `this`.
//
pub fn assertion_error_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const name = try node_shared.property(rt, call.this, "name");
    const code = try node_shared.property(rt, call.this, "code");
    const message = try node_shared.property(rt, call.this, "message");
    return join_pieces(rt, &.{
        try node_shared.to_string_value(rt, name),
        node_shared.text_value(rt, " ["),
        try node_shared.to_string_value(rt, code),
        node_shared.text_value(rt, "]: "),
        try node_shared.to_string_value(rt, message),
    });
}

//
// fail(message): throws an AssertionError with the given message, or "Failed" with no
// message, and with the operator "fail" and no actual or expected value. An Error
// given as the message is thrown as it is. Arguments after the message are ignored, as
// node ignores them.
//
pub fn fail_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const message = argument(call, 0);
    const error_global = try node_shared.read_global(rt, "Error");
    if (try operators.instance_of(rt, message, error_global)) {
        return runtime_state.throw_value(rt, message);
    }
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "message", message, attribute.default_data);
    node_shared.define_data(
        rt,
        options,
        "operator",
        node_shared.text_value(rt, "fail"),
        attribute.default_data,
    );
    node_shared.define_data(rt, options, "stackStartFn", call.callee, attribute.default_data);
    const assertion_error = try node_shared.state_get(rt, state, "AssertionError");
    const made = try function.construct(rt, assertion_error, &.{options}, assertion_error);
    assert(value_module.is_object(made));
    if (message == undefined_value) {
        try node_shared.set_property(rt, made, "message", node_shared.text_value(rt, "Failed"));
        try node_shared.set_property(rt, made, "generatedMessage", value_module.true_value);
    }
    return runtime_state.throw_value(rt, made);
}


//
// The configuration an assertion method runs with: the diff form its generated
// messages use and whether deep equality skips the prototype check, from the Assert
// instance the method was called on, or node's defaults when it was called on
// anything else, as a destructured method is.
//
pub const Config = struct {
    diff: Value,
    skip_prototype: bool,
};

//
// Returns the configuration for a method called with `this`: the Assert instance's
// own when `this` is one, and the defaults, a simple diff and the prototype check,
// otherwise.
//
pub fn config_of(rt: *Runtime, state: Value, this: Value) Thrown!Config {
    assert(value_module.is_object(state));
    if (value_module.is_object(this)) {
        const configs = try node_shared.state_get(rt, state, "configs");
        const held = try node_shared.call_weak_map(rt, configs, "get", &.{this});
        if (value_module.is_object(held)) {
            const diff = try node_shared.property(rt, held, "diff");
            const skip = try node_shared.property(rt, held, "skipPrototype");
            assert(value_module.is_string(diff));
            return .{ .diff = diff, .skip_prototype = conversions.to_boolean(skip) };
        }
    }
    return .{ .diff = node_shared.text_value(rt, "simple"), .skip_prototype = false };
}

//
// Returns node's default configuration, a simple diff and the prototype check,
// for the methods the Assert configuration does not reach.
//
pub fn default_config(rt: *Runtime) Config {
    return .{ .diff = node_shared.text_value(rt, "simple"), .skip_prototype = false };
}

//
// Throws an AssertionError built from the options object, after setting its
// generatedMessage to `generated` when that is given, as node's own throw of a
// made AssertionError does.
//
pub fn throw_assertion_error(
    rt: *Runtime,
    state: Value,
    options: Value,
    generated: ?bool,
) Thrown {
    assert(value_module.is_object(state));
    assert(value_module.is_object(options));
    const assertion_error = try node_shared.state_get(rt, state, "AssertionError");
    const made = try function.construct(rt, assertion_error, &.{options}, assertion_error);
    assert(value_module.is_object(made));
    if (generated) |flag| {
        try node_shared.set_property(
            rt,
            made,
            "generatedMessage",
            value_module.from_boolean(flag),
        );
    }
    return runtime_state.throw_value(rt, made);
}

//
// Makes an AssertionError options object holding the actual and expected values, the
// operator, the diff form and the function the stack starts below, with the message
// when one is given.
//
pub fn assertion_options(
    rt: *Runtime,
    config: Config,
    actual: Value,
    expected: Value,
    operator: []const u8,
    message: Value,
    stack_start: Value,
) Value {
    assert(operator.len > 0);
    assert(object.is_callable(stack_start));
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "actual", actual, attribute.default_data);
    node_shared.define_data(rt, options, "expected", expected, attribute.default_data);
    node_shared.define_data(
        rt,
        options,
        "operator",
        node_shared.text_value(rt, operator),
        attribute.default_data,
    );
    if (message != undefined_value) {
        node_shared.define_data(rt, options, "message", message, attribute.default_data);
    }
    node_shared.define_data(rt, options, "diff", config.diff, attribute.default_data);
    node_shared.define_data(rt, options, "stackStartFn", stack_start, attribute.default_data);
    assert(value_module.is_object(options));
    return options;
}

//
// Returns whether a custom message for `operator` keeps the comparison suffix
// node appends for strictEqual, deepStrictEqual and partialDeepStrictEqual.
//
pub fn appends_suffix(operator: []const u8) bool {
    return std.mem.eql(u8, operator, "strictEqual") or
        std.mem.eql(u8, operator, "deepStrictEqual") or
        std.mem.eql(u8, operator, "partialDeepStrictEqual");
}

//
// Formats a message string with the trailing arguments after it, as node
// formats them with util.format.
//
pub fn format_message(rt: *Runtime, message: Value, extra: []const Value) Thrown!Value {
    assert(value_module.is_string(message));
    assert(extra.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    const held = gpa.alloc(Value, extra.len + 1) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(held);
    @memset(held, value_module.undefined_value);
    runtime_state.root_values(rt, &held);
    defer runtime_state.unroot_values(rt, &held);
    held[0] = message;
    for (extra, 0..) |value, index| {
        held[index + 1] = value;
    }
    return node_util.format_arguments_value(rt, held);
}

//
// Throws the AssertionError a failed check gives, with the caller's message when one
// was passed: an Error is thrown as it is, a string is the message, a function is
// called with the actual and expected values and its string result is the message,
// and anything else is refused as node's message argument is. With no message, or a
// message function that gives no string, the message is generated from the values
// and the operator.
//
pub fn fail_check(
    rt: *Runtime,
    state: Value,
    config: Config,
    actual: Value,
    expected: Value,
    operator: []const u8,
    message: Value,
    message_given: bool,
    extra: []const Value,
    stack_start: Value,
) Thrown {
    assert(value_module.is_object(state));
    assert(operator.len > 0);
    var chosen = undefined_value;
    if (message_given) {
        const error_global = try node_shared.read_global(rt, "Error");
        if (try operators.instance_of(rt, message, error_global)) {
            if (extra.len > 0) {
                const constructor = try node_shared.state_get(rt, state, "ERR_AMBIGUOUS_ARGUMENT");
                const text = try join_pieces(rt, &.{
                    node_shared.text_value(
                        rt,
                        "The \"message\" argument is ambiguous. " ++
                            "The error message was passed as error object \"",
                    ),
                    try node_shared.to_string_value(rt, message),
                    node_shared.text_value(
                        rt,
                        "\" has trailing arguments that would be ignored.",
                    ),
                });
                return node_shared.throw_node_error(rt, constructor, &.{text});
            }
            return runtime_state.throw_value(rt, message);
        }
        if (value_module.is_string(message)) {
            chosen = message;
            if (extra.len > 0) {
                chosen = try format_message(rt, message, extra);
            }
        } else if (object.is_callable(message)) {
            if (extra.len > 0) {
                const constructor = try node_shared.state_get(rt, state, "ERR_AMBIGUOUS_ARGUMENT");
                var name = try node_shared.property(rt, message, "name");
                if (!value_module.is_string(name) or
                    operators.strictly_equal(rt, name, node_shared.text_value(rt, "")))
                {
                    name = node_shared.text_value(rt, "anonymous");
                }
                const text = try join_pieces(rt, &.{
                    node_shared.text_value(
                        rt,
                        "The \"message\" argument is ambiguous. " ++
                            "The error message with function \"",
                    ),
                    name,
                    node_shared.text_value(
                        rt,
                        "\" has trailing arguments that would be ignored.",
                    ),
                });
                return node_shared.throw_node_error(rt, constructor, &.{text});
            }
            const outcome = function.call(rt, message, message, &.{ actual, expected });
            if (outcome) |result| {
                if (value_module.is_string(result)) {
                    chosen = result;
                }
            } else |_| {
                rt.pending_exception = undefined_value;
                rt.pending_is_return = 0;
            }
        } else {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
            const wanted = node_shared.make_array(rt);
            _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "string"));
            _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "function"));
            const name = node_shared.text_value(rt, "message");
            return node_shared.throw_node_error(rt, constructor, &.{ name, wanted, message });
        }
    }
    if (value_module.is_string(chosen) and appends_suffix(operator)) {
        if (operators.strictly_equal(rt, chosen, node_shared.text_value(rt, ""))) {
            chosen = undefined_value;
        } else {
            const generated = try create_message(
                rt,
                state,
                actual,
                expected,
                node_shared.text_value(rt, operator),
                config.diff,
            );
            const header = try header_for_operator(rt, node_shared.text_value(rt, operator));
            const suffix = string.substring(
                rt,
                generated,
                string.length_of(header),
                string.length_of(generated),
            );
            chosen = try join_pieces(rt, &.{ chosen, suffix });
        }
    }
    const options = assertion_options(rt, config, actual, expected, operator, chosen, stack_start);
    return throw_assertion_error(rt, state, options, null);
}

//
// Throws an AssertionError with the message text given and generatedMessage set to
// `generated`, for the checks whose message node writes itself rather than
// generating it from the values, such as match and throws.
//
pub fn fail_with_text(
    rt: *Runtime,
    state: Value,
    config: Config,
    actual: Value,
    expected: Value,
    operator: []const u8,
    message: Value,
    generated: bool,
    stack_start: Value,
) Thrown {
    assert(value_module.is_object(state));
    assert(value_module.is_string(message));
    const options = assertion_options(rt, config, actual, expected, operator, message, stack_start);
    return throw_assertion_error(rt, state, options, generated);
}

//
// assert(value[, message]) and assert.ok(value[, message]): throws when the value
// is falsy, with the caller's message or node's generated one. No value at all is
// its own failure. The generated message names the call as assert.ok(value): jsn
// keeps no source positions, so it cannot quote the caller's expression as node
// does from the source file.
//
pub fn ok_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const config = default_config(rt);
    if (call.arguments.len == 0) {
        const message = node_shared.text_value(rt, "No value argument passed to `assert.ok()`");
        return fail_with_text(
            rt,
            state,
            config,
            undefined_value,
            value_module.true_value,
            "==",
            message,
            true,
            call.callee,
        );
    }
    const value = argument(call, 0);
    if (conversions.to_boolean(value)) {
        return node_shared.finish_construct(made, undefined_value);
    }
    if (call.arguments.len > 1) {
        const message = argument(call, 1);
        if (message != undefined_value and message != value_module.null_value) {
            return fail_check(
                rt,
                state,
                config,
                value,
                value_module.true_value,
                "==",
                message,
                true,
                call.arguments[2..],
                call.callee,
            );
        }
    }
    const message = node_shared.text_value(
        rt,
        "The expression evaluated to a falsy value:\n\n  assert.ok(value)\n",
    );
    return fail_with_text(
        rt,
        state,
        config,
        value,
        value_module.true_value,
        "==",
        message,
        true,
        call.callee,
    );
}

//
// Which comparison a two-value assertion method makes, one for each of equal,
// notEqual, deepEqual, notDeepEqual, deepStrictEqual, notDeepStrictEqual,
// strictEqual, notStrictEqual and partialDeepStrictEqual.
//
pub const CompareKind = enum {
    equal,
    not_equal,
    deep_equal,
    not_deep_equal,
    deep_strict_equal,
    not_deep_strict_equal,
    strict_equal,
    not_strict_equal,
    partial_deep_strict_equal,
};

//
// Returns the operator an AssertionError for `kind` carries, as node names it.
//
pub fn operator_of(kind: CompareKind) []const u8 {
    return switch (kind) {
        .equal => "==",
        .not_equal => "!=",
        .deep_equal => "deepEqual",
        .not_deep_equal => "notDeepEqual",
        .deep_strict_equal => "deepStrictEqual",
        .not_deep_strict_equal => "notDeepStrictEqual",
        .strict_equal => "strictEqual",
        .not_strict_equal => "notStrictEqual",
        .partial_deep_strict_equal => "partialDeepStrictEqual",
    };
}

//
// Returns whether both values are NaN, which equal and notEqual treat as equal as
// node does, beyond what the loose equality operator gives.
//
pub fn both_nan(actual: Value, expected: Value) bool {
    if (!value_module.is_number(actual)) {
        return false;
    }
    if (!value_module.is_number(expected)) {
        return false;
    }
    const left = value_module.to_number_unchecked(actual);
    const right = value_module.to_number_unchecked(expected);
    return left != left and right != right;
}

//
// Returns whether the comparison `kind` makes passes for the two values, through
// the comparisons module for the deep kinds, with the configuration's
// skipPrototype for the strict deep kind.
//
pub fn compare_passes(
    rt: *Runtime,
    state: Value,
    config: Config,
    kind: CompareKind,
    actual: Value,
    expected: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    switch (kind) {
        .equal, .not_equal => {
            var equal = try operators.loosely_equal(rt, actual, expected);
            if (both_nan(actual, expected)) {
                equal = true;
            }
            if (kind == .not_equal) {
                return !equal;
            }
            return equal;
        },
        .strict_equal, .not_strict_equal => {
            const equal = conversions.same_value(rt, actual, expected);
            if (kind == .not_strict_equal) {
                return !equal;
            }
            return equal;
        },
        .deep_equal, .not_deep_equal => {
            const check = try node_shared.state_get(rt, state, "isDeepEqual");
            const outcome = try function.call(rt, check, undefined_value, &.{ actual, expected });
            const equal = conversions.to_boolean(outcome);
            if (kind == .not_deep_equal) {
                return !equal;
            }
            return equal;
        },
        .deep_strict_equal, .not_deep_strict_equal => {
            const check = try node_shared.state_get(rt, state, "isDeepStrictEqual");
            const skip = value_module.from_boolean(config.skip_prototype);
            const outcome = try function.call(
                rt,
                check,
                undefined_value,
                &.{ actual, expected, skip },
            );
            const equal = conversions.to_boolean(outcome);
            if (kind == .not_deep_strict_equal) {
                return !equal;
            }
            return equal;
        },
        .partial_deep_strict_equal => {
            const check = try node_shared.state_get(rt, state, "isPartialStrictEqual");
            const outcome = try function.call(rt, check, undefined_value, &.{ actual, expected });
            return conversions.to_boolean(outcome);
        },
    }
}

//
// Runs a two-value assertion method of `kind`: returns undefined when the
// comparison passes, and throws the AssertionError for it when it does not, with
// the message argument when one was passed.
//
pub fn compare_body(rt: *Runtime, call: *const NativeCall, kind: CompareKind) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const config = try config_of(rt, state, call.this);
    if (call.arguments.len < 2) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        return node_shared.throw_node_error(rt, constructor, &.{
            node_shared.text_value(rt, "actual"),
            node_shared.text_value(rt, "expected"),
        });
    }
    const actual = argument(call, 0);
    const expected = argument(call, 1);
    if (try compare_passes(rt, state, config, kind, actual, expected)) {
        return node_shared.finish_construct(made, undefined_value);
    }
    return fail_check(
        rt,
        state,
        config,
        actual,
        expected,
        operator_of(kind),
        argument(call, 2),
        call.arguments.len > 2,
        if (call.arguments.len > 3) call.arguments[3..] else &.{},
        call.callee,
    );
}

//
// assert.equal(actual, expected[, message]): loose equality, with NaN equal to
// NaN.
//
pub fn equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compare_body(rt, call, .equal);
}

//
// assert.notEqual(actual, expected[, message]): loose inequality.
//
pub fn not_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compare_body(rt, call, .not_equal);
}

//
// assert.deepEqual(actual, expected[, message]): loose deep equality.
//
pub fn deep_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compare_body(rt, call, .deep_equal);
}

//
// assert.notDeepEqual(actual, expected[, message]): loose deep inequality.
//
pub fn not_deep_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compare_body(rt, call, .not_deep_equal);
}

//
// assert.deepStrictEqual(actual, expected[, message]): strict deep equality.
//
pub fn deep_strict_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compare_body(rt, call, .deep_strict_equal);
}

//
// assert.notDeepStrictEqual(actual, expected[, message]): strict deep inequality.
//
pub fn not_deep_strict_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compare_body(rt, call, .not_deep_strict_equal);
}

//
// assert.strictEqual(actual, expected[, message]): Object.is equality.
//
pub fn strict_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compare_body(rt, call, .strict_equal);
}

//
// assert.notStrictEqual(actual, expected[, message]): Object.is inequality.
//
pub fn not_strict_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compare_body(rt, call, .not_strict_equal);
}

//
// assert.partialDeepStrictEqual(actual, expected[, message]): the expected value
// is a partial strict deep match of the actual value.
//
pub fn partial_deep_strict_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compare_body(rt, call, .partial_deep_strict_equal);
}

//
// assert.match(string, regexp[, message]) and assert.doesNotMatch: the string
// must match, or must not match, the regular expression. A regexp that is not a
// RegExp is refused before the string is checked, as node refuses it, and a string
// that is not a string fails the assertion with the invalid-argument message.
//
pub fn match_body(rt: *Runtime, call: *const NativeCall, want_match: bool) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const config = default_config(rt);
    const input = argument(call, 0);
    const regexp = argument(call, 1);
    const regexp_global = try node_shared.read_global(rt, "RegExp");
    if (!try operators.instance_of(rt, regexp, regexp_global)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "regexp");
        const wanted = node_shared.text_value(rt, "RegExp");
        return node_shared.throw_node_error(rt, constructor, &.{ name, wanted, regexp });
    }
    var operator: []const u8 = "match";
    if (!want_match) {
        operator = "doesNotMatch";
    }
    if (!value_module.is_string(input)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "string");
        const wanted = node_shared.text_value(rt, "string");
        const made_error = try node_shared.make_node_error(
            rt,
            constructor,
            &.{ name, wanted, input },
        );
        const message = try node_shared.property(rt, made_error, "message");
        return fail_match(rt, state, config, input, regexp, operator, message, call);
    }
    const outcome = try node_shared.call_method(rt, regexp, "test", &.{input});
    const matched = conversions.to_boolean(outcome);
    if (matched == want_match) {
        return node_shared.finish_construct(made, undefined_value);
    }
    var head = node_shared.text_value(rt, "The input did not match the regular expression ");
    if (!want_match) {
        head = node_shared.text_value(
            rt,
            "The input was expected to not match the regular expression ",
        );
    }
    const message = try join_pieces(rt, &.{
        head,
        try node_shared.to_string_value(rt, regexp),
        node_shared.text_value(rt, ". Input:\n\n"),
        try inspect_value(rt, input),
        node_shared.text_value(rt, "\n"),
    });
    return fail_match(rt, state, config, input, regexp, operator, message, call);
}

//
// Throws the AssertionError for a match failure: the caller's message when one
// was passed, an Error thrown as it is and a function called for its text, and
// the generated message otherwise, with generatedMessage false when a message
// argument was passed at all, as node gives it.
//
pub fn fail_match(
    rt: *Runtime,
    state: Value,
    config: Config,
    input: Value,
    regexp: Value,
    operator: []const u8,
    generated: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(operator.len > 0);
    if (call.arguments.len > 2) {
        const message = argument(call, 2);
        const extra = if (call.arguments.len > 3) call.arguments[3..] else &.{};
        if (value_module.is_string(message) and
            !operators.strictly_equal(rt, message, node_shared.text_value(rt, "")))
        {
            var chosen = message;
            if (extra.len > 0) {
                chosen = try format_message(rt, message, extra);
            }
            return fail_with_text(
                rt,
                state,
                config,
                input,
                regexp,
                operator,
                chosen,
                false,
                call.callee,
            );
        }
        if (message == undefined_value or message == value_module.null_value or
            value_module.is_string(message))
        {
            var chosen = generated;
            if (extra.len > 0) {
                chosen = try format_message(rt, generated, extra);
            }
            return fail_with_text(
                rt,
                state,
                config,
                input,
                regexp,
                operator,
                chosen,
                false,
                call.callee,
            );
        }
        return fail_check(
            rt,
            state,
            config,
            input,
            regexp,
            operator,
            message,
            true,
            extra,
            call.callee,
        );
    }
    return fail_with_text(rt, state, config, input, regexp, operator, generated, true, call.callee);
}

//
// assert.match(string, regexp[, message]).
//
pub fn match_assert_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return match_body(rt, call, true);
}

//
// assert.doesNotMatch(string, regexp[, message]).
//
pub fn does_not_match_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return match_body(rt, call, false);
}

//
// assert.ifError(value): throws when the value is neither null nor undefined, with
// the value in the message, an Error by its message and anything else inspected.
//
pub fn if_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const config = try config_of(rt, state, call.this);
    const value = argument(call, 0);
    if (value_module.is_nullish(value)) {
        return node_shared.finish_construct(made, undefined_value);
    }
    var shown = try inspect_value(rt, value);
    if (value_module.is_object(value)) {
        const held = try node_shared.property(rt, value, "message");
        if (value_module.is_string(held) and
            !operators.strictly_equal(rt, held, node_shared.text_value(rt, "")))
        {
            shown = held;
        } else if (value_module.is_string(held)) {
            shown = try thrown_name(rt, value);
        }
    }
    const message = try join_pieces(rt, &.{
        node_shared.text_value(rt, "ifError got unwanted exception: "),
        shown,
    });
    return fail_with_text(
        rt,
        state,
        config,
        value,
        value_module.null_value,
        "ifError",
        message,
        false,
        call.callee,
    );
}

//
// The outcome of running a block for throws or doesNotThrow: whether it threw, and
// the value it threw or returned.
//
pub const BlockOutcome = struct {
    threw: bool,
    value: Value,
};

//
// Runs `block` with no arguments and gives its outcome, catching what it throws as
// node's getActual does.
//
pub fn run_block(rt: *Runtime, block: Value) Thrown!BlockOutcome {
    assert(object.is_callable(block));
    const outcome = function.call(rt, block, undefined_value, &.{});
    if (outcome) |value| {
        return .{ .threw = false, .value = value };
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        rt.pending_is_return = 0;
        assert(thrown != value_module.exception_value);
        return .{ .threw = true, .value = thrown };
    }
}

//
// Returns the message text of a thrown value for the throws messages: an Error by
// its message, and anything else inspected, as node writes the actual message.
//
pub fn thrown_message_text(rt: *Runtime, thrown: Value) Thrown!Value {
    const error_global = try node_shared.read_global(rt, "Error");
    if (try operators.instance_of(rt, thrown, error_global)) {
        return node_shared.to_string_value(rt, try node_shared.property(rt, thrown, "message"));
    }
    return inspect_value(rt, thrown);
}

//
// Returns the name a thrown value's constructor gives, for the instance mismatch
// message, or the inspected value when it has no constructor name.
//
pub fn thrown_name(rt: *Runtime, thrown: Value) Thrown!Value {
    if (value_module.is_object(thrown)) {
        const constructor = try node_shared.property(rt, thrown, "constructor");
        if (object.is_callable(constructor)) {
            const name = try node_shared.property(rt, constructor, "name");
            if (value_module.is_string(name)) {
                return name;
            }
        }
        const name = try node_shared.property(rt, thrown, "name");
        if (value_module.is_string(name)) {
            return name;
        }
    }
    return inspect_value(rt, thrown);
}

//
// Returns whether `expected` is an error constructor: the Error constructor or a
// class extending it, told by its prototype chain, as node tells a constructor
// from a validation function.
//
pub fn is_error_constructor(rt: *Runtime, expected: Value) Thrown!bool {
    assert(object.is_callable(expected));
    const error_global = try node_shared.read_global(rt, "Error");
    if (expected == error_global) {
        return false;
    }
    const prototype = try node_shared.property(rt, expected, "prototype");
    if (!value_module.is_object(prototype)) {
        return false;
    }
    const error_prototype = runtime_state.intrinsic(rt, .error_prototype);
    var current = try object.get_prototype_of(rt, prototype);
    while (current != value_module.null_value) {
        if (current == error_prototype) {
            return true;
        }
        if (!value_module.is_object(current)) {
            return false;
        }
        current = try object.get_prototype_of(rt, current);
    }
    return false;
}

//
// Returns whether `thrown` is an instance of the expected function, reading its
// prototype first: a function with no object prototype, an arrow function among
// them, has no instances and is a validation function, where the instanceof
// operator itself would throw.
//
pub fn is_instance_of_expected(rt: *Runtime, thrown: Value, expected: Value) Thrown!bool {
    assert(object.is_callable(expected));
    const prototype = try node_shared.property(rt, expected, "prototype");
    if (!value_module.is_object(prototype)) {
        return false;
    }
    return operators.instance_of(rt, thrown, expected);
}

//
// Checks a thrown value against the expected argument of throws or rejects, as
// node's expectedException does, and returns normally when it matches. When it
// does not match, it throws the AssertionError for the mismatch, with `operator`
// naming the method. The expected argument is a RegExp the message must match, an
// error constructor the value must be an instance of, a validation function that
// must return true, or an object whose properties the value must match.
//
pub fn check_expected(
    rt: *Runtime,
    state: Value,
    config: Config,
    thrown: Value,
    expected: Value,
    operator: []const u8,
    message: Value,
    stack_start: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(operator.len > 0);
    const regexp_global = try node_shared.read_global(rt, "RegExp");
    if (try operators.instance_of(rt, expected, regexp_global)) {
        const text = try node_shared.to_string_value(rt, thrown);
        const outcome = try node_shared.call_method(rt, expected, "test", &.{text});
        if (conversions.to_boolean(outcome)) {
            return;
        }
        const generated = try join_pieces(rt, &.{
            node_shared.text_value(rt, "The input did not match the regular expression "),
            try node_shared.to_string_value(rt, expected),
            node_shared.text_value(rt, ". Input:\n\n"),
            try inspect_value(rt, text),
            node_shared.text_value(rt, "\n"),
        });
        _ = try fail_mismatch(
            rt,
            state,
            config,
            thrown,
            expected,
            operator,
            generated,
            message,
            stack_start,
        );
        return;
    }
    if (object.is_callable(expected)) {
        if (try is_instance_of_expected(rt, thrown, expected)) {
            return;
        }
        if (try is_error_constructor(rt, expected)) {
            const expected_name = try node_shared.property(rt, expected, "name");
            var generated = try join_pieces(rt, &.{
                node_shared.text_value(rt, "The error is expected to be an instance of \""),
                try node_shared.to_string_value(rt, expected_name),
                node_shared.text_value(rt, "\". Received \""),
                try thrown_name(rt, thrown),
                node_shared.text_value(rt, "\""),
            });
            const error_global = try node_shared.read_global(rt, "Error");
            if (try operators.instance_of(rt, thrown, error_global)) {
                const text = try thrown_message_text(rt, thrown);
                if (!operators.strictly_equal(rt, text, node_shared.text_value(rt, ""))) {
                    generated = try join_pieces(rt, &.{
                        generated,
                        node_shared.text_value(rt, "\n\nError message:\n\n"),
                        text,
                    });
                }
            }
            _ = try fail_mismatch(
                rt,
                state,
                config,
                thrown,
                expected,
                operator,
                generated,
                message,
                stack_start,
            );
            return;
        }
        const outcome = try function.call(rt, expected, undefined_value, &.{thrown});
        if (outcome == value_module.true_value) {
            return;
        }
        const expected_name = try node_shared.property(rt, expected, "name");
        var opening = node_shared.text_value(
            rt,
            "The validation function is expected to return \"true\". Received ",
        );
        if (value_module.is_string(expected_name) and
            !operators.strictly_equal(rt, expected_name, node_shared.text_value(rt, "")))
        {
            opening = try join_pieces(rt, &.{
                node_shared.text_value(rt, "The \""),
                expected_name,
                node_shared.text_value(
                    rt,
                    "\" validation function is expected to return \"true\". Received ",
                ),
            });
        }
        var generated = try join_pieces(rt, &.{
            opening,
            try inspect_value(rt, outcome),
        });
        const error_global = try node_shared.read_global(rt, "Error");
        if (try operators.instance_of(rt, thrown, error_global)) {
            generated = try join_pieces(rt, &.{
                generated,
                node_shared.text_value(rt, "\n\nCaught error:\n\n"),
                try node_shared.to_string_value(rt, thrown),
            });
        }
        _ = try fail_mismatch(
            rt,
            state,
            config,
            thrown,
            expected,
            operator,
            generated,
            message,
            stack_start,
        );
        return;
    }
    if (value_module.is_object(expected)) {
        return check_expected_object(
            rt,
            state,
            config,
            thrown,
            expected,
            operator,
            message,
            stack_start,
        );
    }
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const wanted = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "function"));
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "Error"));
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "RegExp"));
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "Object"));
    const name = node_shared.text_value(rt, "error");
    return node_shared.throw_node_error(rt, constructor, &.{ name, wanted, expected });
}

//
// Checks a thrown value against an expected object: each property of the object
// must match the thrown value's, a RegExp by matching and anything else by strict
// deep equality, with name and message read from the thrown value when the object
// is an Error. A mismatch throws the deep-equality AssertionError over the
// comparison object node builds, holding the matched properties of both sides.
//
pub fn check_expected_object(
    rt: *Runtime,
    state: Value,
    config: Config,
    thrown: Value,
    expected: Value,
    operator: []const u8,
    message: Value,
    stack_start: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(expected));
    const keys = try own_keys(rt, expected);
    defer runtime_state.system_allocator(rt).free(keys);
    runtime_state.root_values(rt, &keys);
    defer runtime_state.unroot_values(rt, &keys);
    const error_global = try node_shared.read_global(rt, "Error");
    const expected_is_error = try operators.instance_of(rt, expected, error_global);
    if (keys.len == 0 and !expected_is_error) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        const name = node_shared.text_value(rt, "error");
        const reason = node_shared.text_value(rt, "may not be an empty object");
        return node_shared.throw_node_error(rt, constructor, &.{ name, expected, reason });
    }
    var matched = true;
    for (keys) |key| {
        const wanted = try conversions.get_value_property(rt, expected, key);
        var actual_value = undefined_value;
        if (value_module.is_object(thrown)) {
            actual_value = try conversions.get_value_property(rt, thrown, key);
        }
        if (!try expected_property_matches(rt, state, actual_value, wanted)) {
            matched = false;
        }
    }
    if (expected_is_error) {
        const name_key = node_shared.text_value(rt, "name");
        const message_key = node_shared.text_value(rt, "message");
        if (!try has_key(keys, rt, name_key)) {
            const wanted = try node_shared.property(rt, expected, "name");
            var actual_value = undefined_value;
            if (value_module.is_object(thrown)) {
                actual_value = try node_shared.property(rt, thrown, "name");
            }
            if (!try expected_property_matches(rt, state, actual_value, wanted)) {
                matched = false;
            }
        }
        if (!try has_key(keys, rt, message_key)) {
            const wanted = try node_shared.property(rt, expected, "message");
            var actual_value = undefined_value;
            if (value_module.is_object(thrown)) {
                actual_value = try node_shared.property(rt, thrown, "message");
            }
            if (!try expected_property_matches(rt, state, actual_value, wanted)) {
                matched = false;
            }
        }
    }
    if (matched) {
        return;
    }
    const actual_comparison = try comparison_object(
        rt,
        state,
        thrown,
        expected,
        keys,
        expected_is_error,
    );
    const expected_comparison = try comparison_object(
        rt,
        state,
        expected,
        expected,
        keys,
        expected_is_error,
    );
    var message_text = undefined_value;
    if (conversions.to_boolean(message)) {
        message_text = try resolve_object_message(
            rt,
            state,
            message,
            actual_comparison,
            expected_comparison,
        );
    }
    const options = assertion_options(
        rt,
        config,
        actual_comparison,
        expected_comparison,
        "deepStrictEqual",
        message_text,
        stack_start,
    );
    const assertion_error = try node_shared.state_get(rt, state, "AssertionError");
    const made = try function.construct(rt, assertion_error, &.{options}, assertion_error);
    try node_shared.set_property(rt, made, "actual", thrown);
    try node_shared.set_property(rt, made, "expected", expected);
    try node_shared.set_property(rt, made, "operator", node_shared.text_value(rt, operator));
    return runtime_state.throw_value(rt, made);
}

//
// Resolves the message argument of a throws object mismatch, which node hands
// to deepStrictEqual: a string is the message, an Error is thrown as itself, a
// function is called with the comparison objects, and anything else truthy is
// refused as node refuses a message argument.
//
pub fn resolve_object_message(
    rt: *Runtime,
    state: Value,
    message: Value,
    actual: Value,
    expected: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (value_module.is_string(message)) {
        return message;
    }
    const error_global = try node_shared.read_global(rt, "Error");
    if (try operators.instance_of(rt, message, error_global)) {
        return runtime_state.throw_value(rt, message);
    }
    if (object.is_callable(message)) {
        const outcome = try function.call(rt, message, message, &.{ actual, expected });
        if (value_module.is_string(outcome)) {
            return outcome;
        }
        return undefined_value;
    }
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const wanted = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "string"));
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "function"));
    const name = node_shared.text_value(rt, "message");
    return node_shared.throw_node_error(rt, constructor, &.{ name, wanted, message });
}

//
// Returns whether `keys` holds `key`, by strict equality.
//
pub fn has_key(keys: []const Value, rt: *Runtime, key: Value) Thrown!bool {
    assert(value_module.is_string(key));
    for (keys) |held| {
        if (operators.strictly_equal(rt, held, key)) {
            return true;
        }
    }
    return false;
}

//
// Returns the own enumerable keys of `target` in own-key order, as Object.keys
// gives them, in a slice the caller frees with the system allocator. The keys are in
// system memory, which the collector does not scan, so the caller makes the slice a root
// with runtime_state.root_values for as long as it uses it.
//
pub fn own_keys(rt: *Runtime, target: Value) Thrown![]Value {
    assert(value_module.is_object(target));
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{target});
    const length = try node_shared.array_length(rt, keys);
    const gpa = runtime_state.system_allocator(rt);
    const held = gpa.alloc(Value, @intCast(length)) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    errdefer gpa.free(held);
    @memset(held, value_module.undefined_value);
    runtime_state.root_values(rt, &held);
    defer runtime_state.unroot_values(rt, &held);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        held[@intCast(index)] = try node_shared.array_at(rt, keys, index);
    }
    return held;
}

//
// Returns whether one property of a thrown value matches the expected property: a
// RegExp by testing the value's text, and anything else by strict deep equality.
//
pub fn expected_property_matches(
    rt: *Runtime,
    state: Value,
    actual: Value,
    wanted: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    const regexp_global = try node_shared.read_global(rt, "RegExp");
    if (value_module.is_string(actual) and
        try operators.instance_of(rt, wanted, regexp_global))
    {
        const text = actual;
        const outcome = try node_shared.call_method(rt, wanted, "test", &.{text});
        return conversions.to_boolean(outcome);
    }
    const check = try node_shared.state_get(rt, state, "isDeepStrictEqual");
    const outcome = try function.call(rt, check, undefined_value, &.{ actual, wanted });
    return conversions.to_boolean(outcome);
}

//
// Makes the comparison object a throws object mismatch prints: an object named
// Comparison holding `source`'s values for the expected keys, and name and message
// too when the expected object is an Error, in key order.
//
pub fn comparison_object(
    rt: *Runtime,
    state: Value,
    source: Value,
    expected: Value,
    keys: []const Value,
    expected_is_error: bool,
) Thrown!Value {
    assert(value_module.is_object(expected));
    const comparison = try node_shared.state_get(rt, state, "Comparison");
    const prototype = try node_shared.property(rt, comparison, "prototype");
    const made = object.create_object(rt, prototype);
    const name_key = node_shared.text_value(rt, "name");
    const message_key = node_shared.text_value(rt, "message");
    if (expected_is_error and !try has_key(keys, rt, message_key)) {
        var value = undefined_value;
        if (value_module.is_object(source)) {
            value = try node_shared.property(rt, source, "message");
        }
        node_shared.define_data(rt, made, "message", value, attribute.default_data);
    }
    for (keys) |key| {
        var value = undefined_value;
        if (value_module.is_object(source)) {
            value = try conversions.get_value_property(rt, source, key);
        }
        const key_text = try node_shared.to_string_value(rt, key);
        const units = string.units_of(rt, key_text);
        if (units.latin1) |latin1| {
            node_shared.define_data(rt, made, latin1, value, attribute.default_data);
        } else {
            try object.set_property(rt, made, key, value);
        }
    }
    if (expected_is_error and !try has_key(keys, rt, name_key)) {
        var value = undefined_value;
        if (value_module.is_object(source)) {
            value = try node_shared.property(rt, source, "name");
        }
        node_shared.define_data(rt, made, "name", value, attribute.default_data);
    }
    return made;
}

//
// The expected and message arguments of throws, doesNotThrow, rejects and
// doesNotReject, after node's argument reading. For throws and rejects a string
// second argument is the message only when no third argument follows. For
// doesNotThrow and doesNotReject a string second argument is always the message
// and a third argument is left aside.
//
pub const ThrowsArguments = struct {
    expected: Value,
    message: Value,
    message_given: bool,
    message_from_expected: bool = false,
};

//
// Reads the expected and message arguments at positions one and two of `call`, as
// node reads them for throws and rejects, or for doesNotThrow and doesNotReject
// when `unwanted` is true.
//
pub fn throws_arguments(call: *const NativeCall, unwanted: bool) ThrowsArguments {
    var expected = argument(call, 1);
    var message = argument(call, 2);
    var message_given = call.arguments.len > 2;
    var message_from_expected = false;
    if (value_module.is_string(expected) and (unwanted or call.arguments.len < 3)) {
        message = expected;
        message_given = true;
        message_from_expected = true;
        expected = undefined_value;
    }
    return .{
        .expected = expected,
        .message = message,
        .message_given = message_given,
        .message_from_expected = message_from_expected,
    };
}

//
// Returns whether a message argument counts as given: node treats a falsy
// message as no message in throws and its relatives.
//
pub fn message_counts(args: ThrowsArguments) bool {
    return args.message_given and conversions.to_boolean(args.message);
}

//
// Returns the text a throws message argument adds after a colon, or empty text
// when no message counts, converting the message to a string as node does. A
// symbol message throws here, as node's concatenation throws.
//
pub fn throws_message_suffix(rt: *Runtime, args: ThrowsArguments) Thrown!Value {
    if (!message_counts(args)) {
        return node_shared.text_value(rt, "");
    }
    return join_pieces(rt, &.{
        node_shared.text_value(rt, ": "),
        try node_shared.to_string_value(rt, args.message),
    });
}

//
// Returns the name node puts in a missing-exception message for the expected
// argument: a named function's name, an Error instance's name, or empty text.
//
pub fn expected_name_text(rt: *Runtime, expected: Value) Thrown!Value {
    if (object.is_callable(expected)) {
        const name = try node_shared.property(rt, expected, "name");
        if (value_module.is_string(name) and
            !operators.strictly_equal(rt, name, node_shared.text_value(rt, "")))
        {
            return join_pieces(rt, &.{
                node_shared.text_value(rt, " ("),
                name,
                node_shared.text_value(rt, ")"),
            });
        }
        return node_shared.text_value(rt, "");
    }
    if (value_module.is_object(expected)) {
        const error_global = try node_shared.read_global(rt, "Error");
        if (try operators.instance_of(rt, expected, error_global)) {
            const name = try node_shared.property(rt, expected, "name");
            return join_pieces(rt, &.{
                node_shared.text_value(rt, " ("),
                try node_shared.to_string_value(rt, name),
                node_shared.text_value(rt, ")"),
            });
        }
    }
    return node_shared.text_value(rt, "");
}

//
// Returns the missing-exception or missing-rejection message for `opening`, the
// expected argument and the caller's message, with node's punctuation: a full
// stop at the end, dropped when a message follows the colon.
//
pub fn missing_message(
    rt: *Runtime,
    opening: []const u8,
    args: ThrowsArguments,
) Thrown!Value {
    var ending = node_shared.text_value(rt, ".");
    if (message_counts(args)) {
        ending = node_shared.text_value(rt, "");
    }
    return join_pieces(rt, &.{
        node_shared.text_value(rt, opening),
        try expected_name_text(rt, args.expected),
        try throws_message_suffix(rt, args),
        ending,
    });
}

//
// Returns the unwanted-exception or unwanted-rejection message for `opening`,
// the thrown value and the caller's message: the actual message in quotes on
// the next line, the thrown value's message property as a string, or the text
// undefined when it has none.
//
pub fn unwanted_message(
    rt: *Runtime,
    opening: []const u8,
    thrown: Value,
    args: ThrowsArguments,
) Thrown!Value {
    var actual = undefined_value;
    if (value_module.is_object(thrown)) {
        actual = try node_shared.property(rt, thrown, "message");
    }
    var ending = node_shared.text_value(rt, ".");
    if (message_counts(args)) {
        ending = node_shared.text_value(rt, "");
    }
    return join_pieces(rt, &.{
        node_shared.text_value(rt, opening),
        try throws_message_suffix(rt, args),
        ending,
        node_shared.text_value(rt, "\nActual message: \""),
        try node_shared.to_string_value(rt, actual),
        node_shared.text_value(rt, "\""),
    });
}

//
// Throws the AssertionError for a throws mismatch: the caller's message as a
// string when one counts, with generatedMessage false, and the generated
// message otherwise.
//
pub fn fail_mismatch(
    rt: *Runtime,
    state: Value,
    config: Config,
    thrown: Value,
    expected: Value,
    operator: []const u8,
    generated: Value,
    message: Value,
    stack_start: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(operator.len > 0);
    if (conversions.to_boolean(message)) {
        const text = try node_shared.to_string_value(rt, message);
        return fail_with_text(
            rt,
            state,
            config,
            thrown,
            expected,
            operator,
            text,
            false,
            stack_start,
        );
    }
    return fail_with_text(
        rt,
        state,
        config,
        thrown,
        expected,
        operator,
        generated,
        true,
        stack_start,
    );
}

//
// Refuses an expected argument of a kind throws and rejects do not take, as node
// refuses it after the block has run, and returns normally for the kinds they
// take and for no expected argument.
//
pub fn validate_expected(rt: *Runtime, state: Value, expected: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (expected == undefined_value or expected == value_module.null_value) {
        return;
    }
    if (object.is_callable(expected) or value_module.is_object(expected)) {
        return;
    }
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const wanted = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "function"));
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "Error"));
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "RegExp"));
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "Object"));
    const name = node_shared.text_value(rt, "error");
    return node_shared.throw_node_error(rt, constructor, &.{ name, wanted, expected });
}

//
// Refuses a string message identical to what was thrown, which node cannot tell
// from an expected string, with ERR_AMBIGUOUS_ARGUMENT. `args` holds the message
// in its message field and no expected argument when the string came second.
//
pub fn check_ambiguous(
    rt: *Runtime,
    state: Value,
    thrown: Value,
    args: ThrowsArguments,
) Thrown!void {
    assert(value_module.is_object(state));
    if (args.expected != undefined_value or !value_module.is_string(args.message)) {
        return;
    }
    if (!args.message_from_expected) {
        return;
    }
    var wording: ?Value = null;
    if (operators.strictly_equal(rt, thrown, args.message)) {
        wording = try join_pieces(rt, &.{
            node_shared.text_value(rt, "The \"error/message\" argument is ambiguous. The error \""),
            args.message,
            node_shared.text_value(rt, "\" is identical to the message."),
        });
    } else if (value_module.is_object(thrown)) {
        const held = try node_shared.property(rt, thrown, "message");
        if (operators.strictly_equal(rt, held, args.message)) {
            wording = try join_pieces(rt, &.{
                node_shared.text_value(
                    rt,
                    "The \"error/message\" argument is ambiguous. The error message \"",
                ),
                args.message,
                node_shared.text_value(rt, "\" is identical to the message."),
            });
        }
    }
    if (wording) |text| {
        const constructor = try node_shared.state_get(rt, state, "ERR_AMBIGUOUS_ARGUMENT");
        return node_shared.throw_node_error(rt, constructor, &.{text});
    }
}

//
// Returns whether a thrown value matches the expected argument of doesNotThrow
// or doesNotReject, a constructor, a RegExp or a validation function, refusing
// any other kind as node refuses it when a value was thrown.
//
pub fn expected_matches(rt: *Runtime, state: Value, thrown: Value, expected: Value) Thrown!bool {
    assert(value_module.is_object(state));
    const regexp_global = try node_shared.read_global(rt, "RegExp");
    if (try operators.instance_of(rt, expected, regexp_global)) {
        const text = try node_shared.to_string_value(rt, thrown);
        const outcome = try node_shared.call_method(rt, expected, "test", &.{text});
        return conversions.to_boolean(outcome);
    }
    if (object.is_callable(expected)) {
        if (try is_instance_of_expected(rt, thrown, expected)) {
            return true;
        }
        if (try is_error_constructor(rt, expected)) {
            return false;
        }
        const outcome = try function.call(rt, expected, undefined_value, &.{thrown});
        return outcome == value_module.true_value;
    }
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const wanted = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "function"));
    _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "RegExp"));
    const name = node_shared.text_value(rt, "expected");
    return node_shared.throw_node_error(rt, constructor, &.{ name, wanted, expected });
}

//
// assert.throws(block[, error][, message]): the block must throw, and what it
// throws must match the expected argument when one is given. A string second
// argument identical to what was thrown is ambiguous and refused, as node
// refuses it. The Assert configuration does not reach this method, as node's
// instance method is this same function.
//
pub fn throws_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const config = default_config(rt);
    const block = argument(call, 0);
    const validate_function = try node_shared.state_get(rt, state, "validateFunction");
    _ = try function.call(
        rt,
        validate_function,
        undefined_value,
        &.{ block, node_shared.text_value(rt, "fn") },
    );
    const args = throws_arguments(call, false);
    const outcome = try run_block(rt, block);
    try validate_expected(rt, state, args.expected);
    if (!outcome.threw) {
        const message = try missing_message(rt, "Missing expected exception", args);
        return fail_with_text(
            rt,
            state,
            config,
            undefined_value,
            args.expected,
            "throws",
            message,
            false,
            call.callee,
        );
    }
    try check_ambiguous(rt, state, outcome.value, args);
    if (args.expected == undefined_value or args.expected == value_module.null_value) {
        return node_shared.finish_construct(made, undefined_value);
    }
    try check_expected(
        rt,
        state,
        config,
        outcome.value,
        args.expected,
        "throws",
        args.message,
        call.callee,
    );
    return node_shared.finish_construct(made, undefined_value);
}

//
// assert.doesNotThrow(block[, error][, message]): the block must not throw what
// the expected argument names, a constructor or a RegExp, and with no expected
// argument it must not throw at all. A throw that does not match is thrown on,
// and the expected argument is read only when the block throws.
//
pub fn does_not_throw_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const config = default_config(rt);
    const block = argument(call, 0);
    const validate_function = try node_shared.state_get(rt, state, "validateFunction");
    _ = try function.call(
        rt,
        validate_function,
        undefined_value,
        &.{ block, node_shared.text_value(rt, "fn") },
    );
    const args = throws_arguments(call, true);
    const outcome = try run_block(rt, block);
    if (!outcome.threw) {
        return node_shared.finish_construct(made, undefined_value);
    }
    if (args.expected != undefined_value and args.expected != value_module.null_value) {
        const matched = try expected_matches(rt, state, outcome.value, args.expected);
        if (!matched) {
            return runtime_state.throw_value(rt, outcome.value);
        }
    }
    const message = try unwanted_message(rt, "Got unwanted exception", outcome.value, args);
    return fail_with_text(
        rt,
        state,
        config,
        outcome.value,
        args.expected,
        "doesNotThrow",
        message,
        false,
        call.callee,
    );
}


//
// Makes a function with an async function's prototype, name and length and no
// prototype of its own, holding the shared state in its first slot, for rejects
// and doesNotReject, which node declares async. Their bodies give a promise for
// every outcome, as an async function's body does.
//
pub fn make_async_method(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const prototype = runtime_state.intrinsic(rt, .async_function_prototype);
    const options: function.NativeOptions = .{ .prototype = prototype };
    const made = function.create_native_function(
        rt,
        define.native_code(body),
        define.key_of(rt, name),
        length,
        options,
    );
    define.slots_of(made)[0] = state;
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Returns a promise rejected with `reason`, through the global Promise read at
// call time as an async function's rejection is made.
//
pub fn rejected_promise(rt: *Runtime, reason: Value) Thrown!Value {
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try node_shared.call_method(rt, promise_global, "reject", &.{reason});
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a promise resolved with `value`, through the global Promise.
//
pub fn resolved_promise(rt: *Runtime, value: Value) Thrown!Value {
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try node_shared.call_method(rt, promise_global, "resolve", &.{value});
    assert(value_module.is_object(made));
    return made;
}

//
// The held state of one rejects or doesNotReject call, kept in the first slot of
// the reaction functions: the shared state, the configuration, the expected and
// message arguments, the operator, the method function for the stack, and whether
// a rejection is wanted.
//
pub fn make_reaction_state(
    rt: *Runtime,
    state: Value,
    config: Config,
    args: ThrowsArguments,
    operator: []const u8,
    stack_start: Value,
    want_rejection: bool,
) Value {
    assert(value_module.is_object(state));
    assert(operator.len > 0);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "state", state);
    node_shared.state_set(rt, held, "diff", config.diff);
    node_shared.state_set(
        rt,
        held,
        "skipPrototype",
        value_module.from_boolean(config.skip_prototype),
    );
    node_shared.state_set(rt, held, "expected", args.expected);
    node_shared.state_set(rt, held, "message", args.message);
    node_shared.state_set(
        rt,
        held,
        "messageGiven",
        value_module.from_boolean(args.message_given),
    );
    node_shared.state_set(
        rt,
        held,
        "messageFromExpected",
        value_module.from_boolean(args.message_from_expected),
    );
    node_shared.state_set(rt, held, "operator", node_shared.text_value(rt, operator));
    node_shared.state_set(rt, held, "stackStartFn", stack_start);
    node_shared.state_set(rt, held, "wantRejection", value_module.from_boolean(want_rejection));
    assert(value_module.is_object(held));
    return held;
}

//
// Reads the held state of a rejects or doesNotReject reaction back into its parts.
//
pub fn reaction_parts(rt: *Runtime, held: Value) Thrown!ReactionParts {
    assert(value_module.is_object(held));
    const diff = try node_shared.property(rt, held, "diff");
    const skip = try node_shared.property(rt, held, "skipPrototype");
    const message_given = try node_shared.property(rt, held, "messageGiven");
    const from_expected = try node_shared.property(rt, held, "messageFromExpected");
    const operator = try node_shared.property(rt, held, "operator");
    const want = try node_shared.property(rt, held, "wantRejection");
    assert(value_module.is_string(diff));
    assert(value_module.is_string(operator));
    return .{
        .state = try node_shared.property(rt, held, "state"),
        .config = .{ .diff = diff, .skip_prototype = conversions.to_boolean(skip) },
        .args = .{
            .expected = try node_shared.property(rt, held, "expected"),
            .message = try node_shared.property(rt, held, "message"),
            .message_given = conversions.to_boolean(message_given),
            .message_from_expected = conversions.to_boolean(from_expected),
        },
        .operator = operator,
        .stack_start = try node_shared.property(rt, held, "stackStartFn"),
        .want_rejection = conversions.to_boolean(want),
    };
}

//
// The parts of one rejects or doesNotReject call, read back from its held state.
//
pub const ReactionParts = struct {
    state: Value,
    config: Config,
    args: ThrowsArguments,
    operator: Value,
    stack_start: Value,
    want_rejection: bool,
};

//
// The fulfilment reaction of rejects and doesNotReject: a fulfilment passes
// doesNotReject and fails rejects with the missing-rejection AssertionError.
//
pub fn reaction_fulfilled_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const parts = try reaction_parts(rt, held);
    if (!parts.want_rejection) {
        return undefined_value;
    }
    try validate_expected(rt, parts.state, parts.args.expected);
    const message = try missing_message(rt, "Missing expected rejection", parts.args);
    return fail_with_text(
        rt,
        parts.state,
        parts.config,
        undefined_value,
        parts.args.expected,
        "rejects",
        message,
        false,
        parts.stack_start,
    );
}

//
// The rejection reaction of rejects and doesNotReject: a rejection is checked
// against the expected argument for rejects, and fails doesNotReject when it
// matches the expected argument or when none was given, and is thrown on when it
// does not match.
//
pub fn reaction_rejected_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const parts = try reaction_parts(rt, held);
    const thrown = argument(call, 0);
    if (parts.want_rejection) {
        try validate_expected(rt, parts.state, parts.args.expected);
        try check_ambiguous(rt, parts.state, thrown, parts.args);
        if (parts.args.expected == undefined_value or
            parts.args.expected == value_module.null_value)
        {
            return undefined_value;
        }
        try check_expected(
            rt,
            parts.state,
            parts.config,
            thrown,
            parts.args.expected,
            "rejects",
            parts.args.message,
            parts.stack_start,
        );
        return undefined_value;
    }
    if (parts.args.expected != undefined_value and
        parts.args.expected != value_module.null_value)
    {
        const matched = try expected_matches(rt, parts.state, thrown, parts.args.expected);
        if (!matched) {
            return runtime_state.throw_value(rt, thrown);
        }
    }
    const message = try unwanted_message(rt, "Got unwanted rejection", thrown, parts.args);
    return fail_with_text(
        rt,
        parts.state,
        parts.config,
        thrown,
        parts.args.expected,
        "doesNotReject",
        message,
        false,
        parts.stack_start,
    );
}

//
// Runs rejects or doesNotReject: reads the promise or calls the function for one,
// refusing anything else as node refuses it, and gives a promise for the check of
// its outcome. Every failure is a rejection of that promise, as an async
// function's failures are, including a synchronous throw from the function.
//
pub fn rejects_body(
    rt: *Runtime,
    call: *const NativeCall,
    want_rejection: bool,
) Thrown!Value {
    const state = node_shared.state_of(call);
    const config = default_config(rt);
    const args = throws_arguments(call, !want_rejection);
    var operator: []const u8 = "rejects";
    if (!want_rejection) {
        operator = "doesNotReject";
    }
    const input = argument(call, 0);
    const promise_global = try node_shared.read_global(rt, "Promise");
    var promise_value = input;
    if (object.is_callable(input)) {
        const outcome = function.call(rt, input, undefined_value, &.{});
        if (outcome) |value| {
            promise_value = value;
        } else |_| {
            const thrown = rt.pending_exception;
            rt.pending_exception = undefined_value;
            rt.pending_is_return = 0;
            return rejected_promise(rt, thrown);
        }
        if (!try operators.instance_of(rt, promise_value, promise_global)) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_RETURN_VALUE");
            const made = try node_shared.make_node_error(rt, constructor, &.{
                node_shared.text_value(rt, "Promise"),
                node_shared.text_value(rt, "promiseFn"),
                promise_value,
            });
            return rejected_promise(rt, made);
        }
    } else if (!try operators.instance_of(rt, input, promise_global)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const wanted = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "function"));
        _ = try node_shared.array_push(rt, wanted, node_shared.text_value(rt, "Promise"));
        const name = node_shared.text_value(rt, "promiseFn");
        const made = try node_shared.make_node_error(rt, constructor, &.{ name, wanted, input });
        return rejected_promise(rt, made);
    }
    const held = make_reaction_state(
        rt,
        state,
        config,
        args,
        operator,
        call.callee,
        want_rejection,
    );
    const on_fulfilled = define.create_function(
        rt,
        reaction_fulfilled_body,
        node_shared.text_value(rt, ""),
        1,
    );
    define.slots_of(on_fulfilled)[0] = held;
    const on_rejected = define.create_function(
        rt,
        reaction_rejected_body,
        node_shared.text_value(rt, ""),
        1,
    );
    define.slots_of(on_rejected)[0] = held;
    return node_shared.call_method(rt, promise_value, "then", &.{ on_fulfilled, on_rejected });
}

//
// assert.rejects(asyncFn[, error][, message]) and assert.rejects(promise[, error]
// [, message]).
//
pub fn rejects_assert_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return rejects_body(rt, call, true);
}

//
// assert.doesNotReject(asyncFn[, error][, message]) and
// assert.doesNotReject(promise[, error][, message]).
//
pub fn does_not_reject_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return rejects_body(rt, call, false);
}

//
// The Assert constructor: an assertion instance with its own diff form, strict
// aliases and prototype skipping, as node's Assert class makes one. The options
// are read as node reads them: diff must be "simple" or "full" when given, strict
// defaults to true, and skipPrototype defaults to false. The instance holds
// AssertionError and, in strict mode, the strict aliases as its own properties,
// and the other methods come from Assert.prototype.
//
pub fn assert_class_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (call.new_target == undefined_value) {
        const constructor = try node_shared.state_get(rt, state, "ERR_CONSTRUCT_CALL_REQUIRED");
        return node_shared.throw_node_error(
            rt,
            constructor,
            &.{node_shared.text_value(rt, "Assert")},
        );
    }
    const options = argument(call, 0);
    var diff = node_shared.text_value(rt, "simple");
    var strict = true;
    var skip_prototype = false;
    if (value_module.is_object(options)) {
        const given_diff = try node_shared.property(rt, options, "diff");
        if (given_diff != undefined_value) {
            const is_simple = value_module.is_string(given_diff) and
                string.equals_latin1(rt, given_diff, "simple");
            const is_full = value_module.is_string(given_diff) and
                string.equals_latin1(rt, given_diff, "full");
            if (!is_simple and !is_full) {
                const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
                const name = node_shared.text_value(rt, "options.diff");
                const reason = node_shared.text_value(rt, "must be one of: 'simple', 'full'");
                return node_shared.throw_node_error(
                    rt,
                    constructor,
                    &.{ name, given_diff, reason },
                );
            }
            diff = given_diff;
        }
        const keys = try own_keys(rt, options);
        defer runtime_state.system_allocator(rt).free(keys);
        runtime_state.root_values(rt, &keys);
        defer runtime_state.unroot_values(rt, &keys);
        if (try has_key(keys, rt, node_shared.text_value(rt, "strict"))) {
            const given_strict = try node_shared.property(rt, options, "strict");
            strict = conversions.to_boolean(given_strict);
        }
        const given_skip = try node_shared.property(rt, options, "skipPrototype");
        skip_prototype = conversions.to_boolean(given_skip);
    }
    const assert_class = try node_shared.state_get(rt, state, "Assert");
    const prototype = try node_shared.property(rt, assert_class, "prototype");
    const instance_prototype = try node_shared.prototype_from_new_target(rt, call, prototype);
    const instance = object.create_object(rt, instance_prototype);
    const config = node_shared.make_state(rt);
    node_shared.state_set(rt, config, "diff", diff);
    node_shared.state_set(rt, config, "skipPrototype", value_module.from_boolean(skip_prototype));
    const configs = try node_shared.state_get(rt, state, "configs");
    _ = try node_shared.call_weak_map(rt, configs, "set", &.{ instance, config });
    const assertion_error = try node_shared.state_get(rt, state, "AssertionError");
    try node_shared.set_property(rt, instance, "AssertionError", assertion_error);
    if (strict) {
        try node_shared.set_property(
            rt,
            instance,
            "equal",
            try node_shared.state_get(rt, state, "strictEqual"),
        );
        try node_shared.set_property(
            rt,
            instance,
            "deepEqual",
            try node_shared.state_get(rt, state, "deepStrictEqual"),
        );
        try node_shared.set_property(
            rt,
            instance,
            "notEqual",
            try node_shared.state_get(rt, state, "notStrictEqual"),
        );
        try node_shared.set_property(
            rt,
            instance,
            "notDeepEqual",
            try node_shared.state_get(rt, state, "notDeepStrictEqual"),
        );
    }
    assert(value_module.is_object(instance));
    return instance;
}

test {
    _ = @import("node-assert.test.zig");
}
