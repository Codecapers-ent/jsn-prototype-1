//
// Implements node:assert in Zig: AssertionError and fail, which the other assertion
// functions throw through, and the assert function itself, which throws an Error naming
// the missing check, as the JavaScript module did. Calling assert and the other methods,
// such as equal and deepStrictEqual, are not here yet, as docs/scope.md lists. The
// behaviour follows node's lib/assert.js and lib/internal/assert/assertion_error.js from
// v26.15.0. node-modules.zig evaluates the module by calling evaluate_assert here.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const inspect = @import("../inspect.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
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
// Fills node:assert's exports: the assert function as the default export, with
// AssertionError and fail as named exports and as properties of assert. The module's
// dependencies, in the order its description in the module table lists them, are
// node:internal/errors first, for validateObject, and
// node:internal/assert/myers_diff second, for the diff a generated message prints.
//
pub fn evaluate_assert(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const validate_object = try node_modules.dependency_export(rt, index, 0, "validateObject");
    const myers_diff = try node_modules.dependency_export(rt, index, 1, "myersDiff");
    const print_myers_diff = try node_modules.dependency_export(rt, index, 1, "printMyersDiff");
    assert(value_module.is_object(validate_object));
    assert(value_module.is_object(myers_diff));
    assert(value_module.is_object(print_myers_diff));
    const state = try create_assert(rt, validate_object, myers_diff, print_myers_diff);
    const assert_function = try node_shared.state_get(rt, state, "assert");
    const assertion_error = try node_shared.state_get(rt, state, "AssertionError");
    const fail = try node_shared.state_get(rt, state, "fail");
    assert(value_module.is_object(assert_function));
    assert(value_module.is_object(assertion_error));
    assert(value_module.is_object(fail));
    try node_modules.set_export(rt, index, "default", assert_function);
    try node_modules.set_export(rt, index, "AssertionError", assertion_error);
    try node_modules.set_export(rt, index, "fail", fail);
}

//
// Makes the assert function, AssertionError and fail, sharing one state object holding
// validateObject, myersDiff and printMyersDiff from the module's dependencies and the
// three functions themselves, and returns the state. AssertionError and fail are
// properties of assert, enumerable as the assignments in the JavaScript module made
// them, in that order.
//
pub fn create_assert(
    rt: *Runtime,
    validate_object: Value,
    myers_diff: Value,
    print_myers_diff: Value,
) Thrown!Value {
    assert(value_module.is_object(validate_object));
    assert(value_module.is_object(myers_diff));
    assert(value_module.is_object(print_myers_diff));
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "validateObject", validate_object);
    node_shared.state_set(rt, state, "myersDiff", myers_diff);
    node_shared.state_set(rt, state, "printMyersDiff", print_myers_diff);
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
    const fail = node_shared.make_plain_function(rt, fail_body, "fail", 1, state);
    const assert_function = node_shared.make_plain_function(rt, assert_body, "assert", 0, state);
    node_shared.state_set(rt, state, "AssertionError", assertion_error);
    node_shared.state_set(rt, state, "fail", fail);
    node_shared.state_set(rt, state, "assert", assert_function);
    try node_shared.set_property(rt, assert_function, "AssertionError", assertion_error);
    try node_shared.set_property(rt, assert_function, "fail", fail);
    assert(value_module.is_object(assert_function));
    return state;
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
) Thrown!Value {
    assert(value_module.is_object(state));
    if (value_module.is_string(operator)) {
        if (string.equals_latin1(rt, operator, "deepEqual") or
            string.equals_latin1(rt, operator, "notDeepEqual"))
        {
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
            return join_pieces(rt, &.{
                node_shared.text_value(
                    rt,
                    "Expected \"actual\" not to be strictly deep-equal to: ",
                ),
                try inspect_value(rt, actual),
            });
        }
        if (string.equals_latin1(rt, operator, "notStrictEqual")) {
            return join_pieces(rt, &.{
                node_shared.text_value(rt, "Expected \"actual\" to be strictly unequal to: "),
                try inspect_value(rt, actual),
            });
        }
    }
    const header = try header_for_operator(rt, operator);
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
    const diff = try function.call(
        rt,
        myers_diff,
        undefined_value,
        &.{ actual_lines, expected_lines, value_module.true_value },
    );
    const print_myers_diff = try node_shared.state_get(rt, state, "printMyersDiff");
    const printed = try function.call(rt, print_myers_diff, undefined_value, &.{ diff, operator });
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
        message = try create_message(rt, state, actual, expected, operator);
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
// The assert function itself, which node gives as an alias of assert.ok. That check is
// not in jsn yet, so calling this throws an Error that names the missing piece, rather
// than passing a check it did not run.
//
pub fn assert_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const error_global = try node_shared.read_global(rt, "Error");
    const message = node_shared.text_value(rt, "assert() is not implemented in jsn yet");
    const made = try function.construct(rt, error_global, &.{message}, error_global);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

test {
    _ = @import("node-assert.test.zig");
}
