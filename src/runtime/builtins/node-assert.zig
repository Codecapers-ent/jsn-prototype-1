//
// Implements node:assert and node:assert/strict in Zig, translated function by function from
// node v26.15.0's lib/assert.js, lib/internal/assert/assertion_error.js and
// lib/internal/assert/utils.js: the Assert class and its prototype methods, the assert and
// strict functions, AssertionError with its message builders, and innerOk and innerFail.
// The module's dependencies, in the order its description in the module table lists them,
// are node:internal/errors (the coded errors, through node_errors.make_code, the
// validators node keeps in internal/validators, isErrorStackTraceLimitWritable and inspect),
// node:internal/assert/myers_diff, node:internal/util/comparisons, node:internal/util/colors,
// node:internal/util/types and node:internal/globals/process. util.format is node-util.zig's, called natively. The
// primordials node's code calls are the runtime's built-in method bodies, called natively
// so a program that changes a prototype does not change them, and every other property
// read, assignment, conversion and call happens where node's code makes it. Each function
// holds the module state in its first slot, where JavaScript code cannot reach it.
// node-modules.zig evaluates the modules by calling evaluate_assert and
// evaluate_assert_strict here. docs/node-modules.md explains how built-in modules work.
//
// Two of node's functions cannot run as node's do in a compiled program, and are noted where
// they are: getErrorSourceExpression of internal/errors/error_source, which reads the
// caller's source line from V8 and tokenizes it with acorn, finds no source (jsn's
// executables carry no source text and its runtime holds no parser), so assert(value) with
// a falsy value and no message gives what node gives when the source cannot be read; and
// ErrorCaptureStackTrace is jsn's Error.captureStackTrace.
//
const std = @import("std");
const array = @import("../array.zig");
const array_methods = @import("array.zig");
const async_function = @import("../async-function.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const error_builtins = @import("error.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const node_diff = @import("node-diff.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const node_util = @import("node-util.zig");
const object = @import("../object.zig");
const object_builtins = @import("object.zig");
const operators = @import("../operators.zig");
const primitive = @import("primitive.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const regexp = @import("regexp.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const string_methods = @import("string-methods.zig");
const symbol = @import("../symbol.zig");
const symbol_builtins = @import("symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Text = node_diff.Text;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The values node:assert takes from its dependencies, which create_assert keeps in the
// module state under the names node's modules gave them.
//
pub const Dependencies = struct {
    //
    // validateObject of internal/validators, which AssertionError calls on its options.
    //
    validate_object: Value,

    //
    // validateFunction of internal/validators, which getActual calls on fn.
    //
    validate_function: Value,

    //
    // validateOneOf of internal/validators, which Assert calls on options.diff.
    //
    validate_one_of: Value,

    //
    // isErrorStackTraceLimitWritable of internal/errors.
    //
    is_error_stack_trace_limit_writable: Value,

    //
    // inspect of internal/util/inspect.
    //
    inspect: Value,

    //
    // myersDiff of internal/assert/myers_diff.
    //
    myers_diff: Value,

    //
    // printMyersDiff of internal/assert/myers_diff.
    //
    print_myers_diff: Value,

    //
    // printSimpleMyersDiff of internal/assert/myers_diff.
    //
    print_simple_myers_diff: Value,

    //
    // isDeepEqual of internal/util/comparisons, which lazyLoadComparison loads.
    //
    is_deep_equal: Value,

    //
    // isDeepStrictEqual of internal/util/comparisons.
    //
    is_deep_strict_equal: Value,

    //
    // isPartialStrictEqual of internal/util/comparisons.
    //
    is_partial_strict_equal: Value,

    //
    // The colors object of internal/util/colors.
    //
    colors: Value,

    //
    // isPromise of internal/util/types.
    //
    is_promise: Value,

    //
    // isRegExp of internal/util/types.
    //
    is_reg_exp: Value,

    //
    // isNativeError of internal/util/types, which internal/util's isError calls.
    //
    is_native_error: Value,

    //
    // The process object, which node's internal modules receive from their loader as
    // `process`.
    //
    process: Value,
};

//
// The export names of node:assert and node:assert/strict besides the default export: the
// own properties of the assert function that node:assert's ESM wrapper exports by name.
//
//
// Labels, which name nothing, so each method is kept only when something else names it
// (kept_method, docs/tree-shaking.md).
//
pub const export_names = node_shared.labels(&.{
    "Assert", "AssertionError", "deepEqual", "deepStrictEqual", "doesNotMatch",
    "doesNotReject", "doesNotThrow", "equal", "fail", "ifError", "match",
    "notDeepEqual", "notDeepStrictEqual", "notEqual", "notStrictEqual", "ok",
    "partialDeepStrictEqual", "rejects", "strict", "strictEqual", "throws",
});

//
// Fills node:assert's exports: module.exports, the assert function, as the default export,
// and its own properties by name. The module's dependencies, in the order its description
// in the module table lists them, are node:internal/errors, node:internal/assert/myers_diff,
// node:internal/util/comparisons, node:internal/util/colors, node:internal/util/types and
// node:internal/globals/process, whose default export is the `process` node's loader gives
// its internal modules.
//
pub fn evaluate_assert(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const deps = Dependencies{
        .validate_object = try node_modules.dependency_export(rt, index, 0, "validateObject"),
        .validate_function = try node_modules.dependency_export(rt, index, 0, "validateFunction"),
        .validate_one_of = try node_modules.dependency_export(rt, index, 0, "validateOneOf"),
        .is_error_stack_trace_limit_writable = try node_modules.dependency_export(
            rt,
            index,
            0,
            "isErrorStackTraceLimitWritable",
        ),
        .inspect = try node_modules.dependency_export(rt, index, 0, "inspect"),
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
        .colors = try node_modules.dependency_export(rt, index, 3, "default"),
        .is_promise = try node_modules.dependency_export(rt, index, 4, "isPromise"),
        .is_reg_exp = try node_modules.dependency_export(rt, index, 4, "isRegExp"),
        .is_native_error = try node_modules.dependency_export(rt, index, 4, "isNativeError"),
        .process = try node_modules.dependency_export(rt, index, 5, "default"),
    };
    const state = try create_assert(rt, deps);
    const assert_function = try node_shared.state_get(rt, state, "assert");
    assert(value_module.is_object(assert_function));
    try node_modules.set_export(rt, index, "default", assert_function);
    for (export_names) |name| {
        const value = try node_shared.property(rt, assert_function, name);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Fills node:assert/strict's exports: require('assert').strict as the default export, and
// its own properties by name. The module's one dependency is node:assert.
//
pub fn evaluate_assert_strict(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const assert_function = try node_modules.dependency_export(rt, index, 0, "default");
    const strict = try node_shared.property(rt, assert_function, "strict");
    assert(value_module.is_object(strict));
    try node_modules.set_export(rt, index, "default", strict);
    for (export_names) |name| {
        const value = try node_shared.property(rt, strict, name);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Returns the value the module state holds under `name`.
//
pub fn state_value(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    return node_shared.state_get(rt, state, name);
}

//
// Returns a string value for ASCII text.
//
pub fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns a number value.
//
pub fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// target[name] for a property name, as a member expression reads it.
//
pub fn get(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    return node_shared.property(rt, target, name);
}

//
// target[key] for a key value, as a computed member expression reads it.
//
pub fn member(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    return node_diff.member(rt, target, key);
}

//
// target.name = value, as an assignment in strict code does.
//
pub fn set(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    return assign(rt, target, define.key_of(rt, name), value);
}

//
// target[key] = value, as an assignment in strict code does: a primitive target throws.
//
pub fn assign(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    const property_key = try conversions.to_property_key(rt, key);
    if (!value_module.is_object(target)) {
        if (value_module.is_nullish(target)) {
            return errors.throw_property_of_nullish(rt, target, property_key, "set");
        }
        const wrapper = try conversions.to_object(rt, target);
        if (!try object.set(rt, wrapper, property_key, value, target)) {
            return errors.throw_type_error(rt, "Cannot assign to read only property");
        }
        return;
    }
    try object.set_property(rt, target, property_key, value);
}

//
// typeof value === 'object': null, or an object that is not callable.
//
pub fn typeof_object(value: Value) bool {
    if (value == null_value) {
        return true;
    }
    return node_shared.has_object_type(value);
}

//
// typeof value === 'function'.
//
pub fn typeof_function(value: Value) bool {
    return value_module.is_object(value) and object.is_callable(value);
}

//
// typeof value === 'string'.
//
pub fn typeof_string(value: Value) bool {
    return value_module.is_string(value);
}

//
// value === 'text', for a string literal.
//
pub fn is_text(rt: *Runtime, value: Value, wanted: []const u8) bool {
    if (!value_module.is_string(value)) {
        return false;
    }
    return string.equals_latin1(rt, value, wanted);
}

//
// Calls `callee` with undefined as this.
//
pub fn call(rt: *Runtime, callee: Value, arguments: []const Value) Thrown!Value {
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Calls the function the module state holds under `name` with undefined as this.
//
pub fn call_state(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    return call(rt, try state_value(rt, state, name), arguments);
}

//
// Makes an object literal: a plain object with each name defined as an own data property, in
// order, as `{ name: value, ... }` makes it.
//
pub fn object_literal(rt: *Runtime, names: []const []const u8, values: []const Value) Thrown!Value {
    assert(names.len == values.len);
    const made = object.create_plain_object(rt);
    for (names, values) |name, value| {
        try object.create_data_property_or_throw(rt, made, define.key_of(rt, name), value);
    }
    return made;
}

//
// ObjectDefineProperty(target, key, { __proto__: null, ...fields }) for the descriptor fields
// given, the rest left out as the object literal leaves them out.
//
pub fn define_property(
    rt: *Runtime,
    target: Value,
    key: Value,
    value: Value,
    fields: u32,
) Thrown!void {
    if (!value_module.is_object(target)) {
        return errors.throw_type_error(rt, "Object.defineProperty called on non-object");
    }
    const descriptor: object.PropertyDescriptor = .{
        .value = value,
        .fields = object.descriptor_field.has_value | fields,
    };
    try object.define_property_or_throw(rt, target, key, &descriptor);
}

//
// The descriptor fields of { enumerable: false, writable: true, configurable: true }.
//
pub const fields_hidden_writable: u32 = object.descriptor_field.has_enumerable |
    object.descriptor_field.has_writable | object.descriptor_field.writable |
    object.descriptor_field.has_configurable | object.descriptor_field.configurable;

//
// The descriptor fields of { enumerable: false, configurable: false, writable: false }.
//
pub const fields_frozen: u32 = object.descriptor_field.has_enumerable |
    object.descriptor_field.has_writable | object.descriptor_field.has_configurable;

//
// The descriptor fields of { configurable: true, enumerable: true, writable: true }.
//
pub const fields_open: u32 = object.descriptor_field.has_enumerable |
    object.descriptor_field.enumerable | object.descriptor_field.has_writable |
    object.descriptor_field.writable | object.descriptor_field.has_configurable |
    object.descriptor_field.configurable;

//
// Error, the primordial: the intrinsic Error constructor.
//
pub fn error_constructor(rt: *Runtime) Value {
    return runtime_state.intrinsic(rt, .error_constructor);
}

//
// function isError(e) of internal/util: isNativeError(e) ||
// FunctionPrototypeSymbolHasInstance(Error, e).
//
pub fn is_error(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    const native = try call_state(rt, state, "isNativeError", &.{value});
    if (conversions.to_boolean(native)) {
        return true;
    }
    return operators.ordinary_has_instance(rt, error_constructor(rt), value);
}

//
// isRegExp(value) of internal/util/types.
//
pub fn is_reg_exp(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    return conversions.to_boolean(try call_state(rt, state, "isRegExp", &.{value}));
}

//
// RegExpPrototypeExec(regexp, input) !== null.
//
pub fn exec_matches(rt: *Runtime, pattern: Value, input: Value) Thrown!bool {
    const result = try node_shared.call_primordial(rt, &regexp.exec, pattern, &.{input});
    return result != null_value;
}

//
// StringPrototypeSplit(value, separator) and StringPrototypeSplit(value, separator, limit).
//
pub fn split(rt: *Runtime, value: Value, separator: []const u8, limit: ?f64) Thrown!Value {
    const separator_value = text(rt, separator);
    if (limit) |count| {
        return node_shared.call_primordial(rt, &string_methods.split, value, &.{
            separator_value,
            number(count),
        });
    }
    return node_shared.call_primordial(rt, &string_methods.split, value, &.{separator_value});
}

//
// ArrayPrototypeJoin(list, separator).
//
pub fn join(rt: *Runtime, list: Value, separator: []const u8) Thrown!Value {
    return node_shared.call_primordial(rt, &array_methods.join, list, &.{text(rt, separator)});
}

//
// StringPrototypeSlice(value, start) and StringPrototypeSlice(value, start, end).
//
pub fn slice_string(rt: *Runtime, value: Value, start: f64, end: ?f64) Thrown!Value {
    if (end) |stop| {
        return node_shared.call_primordial(rt, &string_methods.slice, value, &.{
            number(start),
            number(stop),
        });
    }
    return node_shared.call_primordial(rt, &string_methods.slice, value, &.{number(start)});
}

//
// value.length, as a member expression reads it.
//
pub fn length_of(rt: *Runtime, value: Value) Thrown!Value {
    return node_diff.length_of(rt, value);
}

//
// Compares two values with a relational operator.
//
pub fn compare(rt: *Runtime, relation: operators.Relation, left: Value, right: Value) Thrown!bool {
    return operators.compare(rt, relation, left, right);
}

//
// this?.[kOptions]?.[name]: the option of the Assert instance a method was called on, or
// undefined for a method called on anything that holds none.
//
pub fn options_member(rt: *Runtime, state: Value, this: Value, name: []const u8) Thrown!Value {
    if (value_module.is_nullish(this)) {
        return undefined_value;
    }
    const k_options = try state_value(rt, state, "kOptions");
    const options = try conversions.get_value_property(rt, this, k_options);
    if (value_module.is_nullish(options)) {
        return undefined_value;
    }
    return conversions.get_value_property(rt, options, define.key_of(rt, name));
}

//
// Error.stackTraceLimit, read from the primordial Error.
//
pub fn stack_trace_limit(rt: *Runtime) Thrown!Value {
    return get(rt, error_constructor(rt), "stackTraceLimit");
}

//
// Error.stackTraceLimit = value, on the primordial Error.
//
pub fn set_stack_trace_limit(rt: *Runtime, value: Value) Thrown!void {
    return set(rt, error_constructor(rt), "stackTraceLimit", value);
}

//
// isErrorStackTraceLimitWritable() of internal/errors.
//
pub fn stack_trace_limit_writable(rt: *Runtime, state: Value) Thrown!bool {
    const writable = try call_state(rt, state, "isErrorStackTraceLimitWritable", &.{});
    return conversions.to_boolean(writable);
}

//
// ErrorCaptureStackTrace(target, fn): Error.captureStackTrace, called natively.
//
pub fn capture_stack_trace(rt: *Runtime, target: Value, constructor_opt: Value) Thrown!void {
    _ = try node_shared.call_primordial(
        rt,
        &error_builtins.capture_stack_trace,
        undefined_value,
        &.{ target, constructor_opt },
    );
}

//
// inspect(value) and inspect(value, options) of internal/util/inspect.
//
pub fn inspect(rt: *Runtime, state: Value, value: Value, options: ?Value) Thrown!Value {
    if (options) |given| {
        return call_state(rt, state, "inspect", &.{ value, given });
    }
    return call_state(rt, state, "inspect", &.{value});
}

//
// The rest parameter of a call from argument `start` on, as an array.
//
pub fn rest_of(rt: *Runtime, call_info: *const NativeCall, start: usize) Value {
    if (call_info.arguments.len <= start) {
        return array.create_array(rt, 0);
    }
    return array.create_array_from(rt, call_info.arguments[start..]);
}

//
// Makes the module state and evaluates node:assert's module body in its order: the Assert
// class, its prototype methods, the assert function with AssertionError and the methods as
// own properties, the strict function as assert.strict, and Assert on both. Returns the
// state, which holds every function by name.
//
pub fn create_assert(rt: *Runtime, deps: Dependencies) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "validateObject", deps.validate_object);
    node_shared.state_set(rt, state, "validateFunction", deps.validate_function);
    node_shared.state_set(rt, state, "validateOneOf", deps.validate_one_of);
    node_shared.state_set(
        rt,
        state,
        "isErrorStackTraceLimitWritable",
        deps.is_error_stack_trace_limit_writable,
    );
    node_shared.state_set(rt, state, "inspect", deps.inspect);
    node_shared.state_set(rt, state, "myersDiff", deps.myers_diff);
    node_shared.state_set(rt, state, "printMyersDiff", deps.print_myers_diff);
    node_shared.state_set(rt, state, "printSimpleMyersDiff", deps.print_simple_myers_diff);
    node_shared.state_set(rt, state, "comparison.isDeepEqual", deps.is_deep_equal);
    node_shared.state_set(rt, state, "comparison.isDeepStrictEqual", deps.is_deep_strict_equal);
    node_shared.state_set(
        rt,
        state,
        "comparison.isPartialStrictEqual",
        deps.is_partial_strict_equal,
    );
    // let isDeepEqual; let isDeepStrictEqual; let isPartialStrictEqual;
    node_shared.state_set(rt, state, "isDeepEqual", undefined_value);
    node_shared.state_set(rt, state, "isDeepStrictEqual", undefined_value);
    node_shared.state_set(rt, state, "isPartialStrictEqual", undefined_value);
    node_shared.state_set(rt, state, "colors", deps.colors);
    node_shared.state_set(rt, state, "isPromise", deps.is_promise);
    node_shared.state_set(rt, state, "isRegExp", deps.is_reg_exp);
    node_shared.state_set(rt, state, "isNativeError", deps.is_native_error);
    node_shared.state_set(rt, state, "process", deps.process);

    try create_assertion_error(rt, state);

    // const kOptions = Symbol('options');
    const k_options = symbol.create_symbol(rt, text(rt, "options"));
    node_shared.state_set(rt, state, "kOptions", k_options);

    // class Comparison, declared further down in assert.js.
    const comparison_prototype = object.create_plain_object(rt);
    // Its code, which compares with regular expressions, is kept only when the methods that
    // make one, such as throws, are kept, since they name it (node_shared.create_kept_class).
    const comparison = node_shared.create_kept_class(
        rt,
        comparison_constructor,
        "Comparison",
        3,
        comparison_prototype,
        0,
        state,
        @src(),
    );
    node_shared.state_set(rt, state, runtime_state.label("Comparison"), comparison);

    const assert_class = node_shared.make_plain_function(rt, assert_constructor, "Assert", 1, state);
    node_shared.state_set(rt, state, "Assert", assert_class);
    const assert_function = node_shared.make_plain_function(rt, assert_body, "assert", 0, state);
    node_shared.state_set(rt, state, "assert", assert_function);
    const strict_function = node_shared.make_plain_function(rt, strict_body, "strict", 0, state);
    node_shared.state_set(rt, state, "strict", strict_function);

    // const NO_EXCEPTION_SENTINEL = {};
    node_shared.state_set(rt, state, "NO_EXCEPTION_SENTINEL", object.create_plain_object(rt));

    const prototype = try get(rt, assert_class, "prototype");
    try set(rt, prototype, runtime_state.label("fail"), try kept_method(rt, state, "fail", &.{"fail"}, fail_body, 1));
    // assert.AssertionError = AssertionError;
    try set(rt, assert_function, "AssertionError", try state_value(rt, state, "AssertionError"));
    try set(rt, prototype, runtime_state.label("ok"), try kept_method(rt, state, "ok", &.{"ok"}, ok_body, 0));
    try set(rt, prototype, runtime_state.label("equal"), try kept_method(rt, state, "equal", &.{"equal"}, equal_body, 2));
    try set(rt, prototype, runtime_state.label("notEqual"), try kept_method(rt, state, "notEqual", &.{"notEqual"}, not_equal_body, 2));
    try set(rt, prototype, runtime_state.label("deepEqual"), try kept_method(rt, state, "deepEqual", &.{"deepEqual"}, deep_equal_body, 2));
    try set(rt, prototype, runtime_state.label("notDeepEqual"), try kept_method(rt, state, "notDeepEqual", &.{"notDeepEqual"}, not_deep_equal_body, 2));
    try set(rt, prototype, runtime_state.label("deepStrictEqual"), try kept_method(rt, state, "deepStrictEqual", &.{ "deepStrictEqual", "deepEqual" }, deep_strict_equal_body, 2));
    try set(rt, prototype, runtime_state.label("notDeepStrictEqual"), try kept_method(rt, state, "notDeepStrictEqual", &.{ "notDeepStrictEqual", "notDeepEqual" }, not_deep_strict_equal_body, 2));
    try set(rt, prototype, runtime_state.label("strictEqual"), try kept_method(rt, state, "strictEqual", &.{ "strictEqual", "equal" }, strict_equal_body, 2));
    try set(rt, prototype, runtime_state.label("notStrictEqual"), try kept_method(rt, state, "notStrictEqual", &.{ "notStrictEqual", "notEqual" }, not_strict_equal_body, 2));
    try set(rt, prototype, runtime_state.label("partialDeepStrictEqual"), try kept_method(rt, state, "partialDeepStrictEqual", &.{"partialDeepStrictEqual"}, partial_deep_strict_equal_body, 2));
    try set(rt, prototype, runtime_state.label("throws"), try kept_method(rt, state, "throws", &.{"throws"}, throws_body, 1));
    try set(rt, prototype, runtime_state.label("rejects"), try kept_async_method(rt, state, "rejects", rejects_outer_body, rejects_body));
    try set(rt, prototype, runtime_state.label("doesNotThrow"), try kept_method(rt, state, "doesNotThrow", &.{"doesNotThrow"}, does_not_throw_body, 1));
    try set(rt, prototype, runtime_state.label("doesNotReject"), try kept_async_method(rt, state, "doesNotReject", does_not_reject_outer_body, does_not_reject_body));
    try set(rt, prototype, runtime_state.label("ifError"), try kept_method(rt, state, "ifError", &.{"ifError"}, if_error_body, 1));
    try set(rt, prototype, runtime_state.label("match"), try kept_method(rt, state, "match", &.{"match"}, match_body, 2));
    try set(rt, prototype, runtime_state.label("doesNotMatch"), try kept_method(rt, state, "doesNotMatch", &.{"doesNotMatch"}, does_not_match_body, 2));

    // async function waitForActual(promiseFn), called from rejects and doesNotReject.
    const wait = define.create_function(
        rt,
        wait_for_actual_body,
        define.key_of(rt, "waitForActual"),
        1,
    );
    define.slots_of(wait)[0] = state;
    node_shared.state_set(rt, state, "waitForActual", wait);

    // Labels, which name nothing (kept_method).
    const names = comptime node_shared.labels(&.{
        "ok",                 "fail",           "equal",                  "notEqual",
        "deepEqual",          "notDeepEqual",   "deepStrictEqual",        "notDeepStrictEqual",
        "strictEqual",        "notStrictEqual", "partialDeepStrictEqual", "match",
        "doesNotMatch",       "throws",         "rejects",                "doesNotThrow",
        "doesNotReject",      "ifError",
    });
    for (names) |name| {
        // setOwnProperty(assert, name, Assert.prototype[name]);
        const value = try get(rt, try get(rt, assert_class, "prototype"), name);
        try define_property(rt, assert_function, define.key_of(rt, name), value, fields_open);
    }

    // assert.strict = ObjectAssign(strict, assert, { equal: assert.strictEqual, ... });
    // By labels, which name nothing: each method is kept under its alias too (kept_method).
    const overrides = try object_literal(rt, &.{ runtime_state.label("equal"), runtime_state.label("deepEqual"), runtime_state.label("notEqual"), runtime_state.label("notDeepEqual") }, &.{
        try get(rt, assert_function, runtime_state.label("strictEqual")),
        try get(rt, assert_function, runtime_state.label("deepStrictEqual")),
        try get(rt, assert_function, runtime_state.label("notStrictEqual")),
        try get(rt, assert_function, runtime_state.label("notDeepStrictEqual")),
    });
    const assigned = try node_shared.call_primordial(
        rt,
        &object_builtins.assign,
        undefined_value,
        &.{ strict_function, assert_function, overrides },
    );
    try set(rt, assert_function, "strict", assigned);

    // assert.strict.Assert = Assert; assert.strict.strict = assert.strict;
    try set(rt, try get(rt, assert_function, "strict"), "Assert", assert_class);
    const strict_value = try get(rt, assert_function, "strict");
    try set(rt, try get(rt, assert_function, "strict"), "strict", strict_value);

    // assert.Assert = Assert;
    try set(rt, assert_function, "Assert", assert_class);
    return state;
}

//
// Makes one of Assert.prototype's methods, a function expression with the name and length
// node's has, and keeps it in the module state under its name for the bodies that compare a
// function with it. Its code is kept only when the program or kept runtime code names it by
// one of `names`: its own name, and for strictEqual and the others assert.strict holds under
// a second name (equal and the others), that name too (node_shared.make_kept_function,
// docs/tree-shaking.md). Defining it names nothing, so its name is a label here.
//
pub inline fn kept_method(
    rt: *Runtime,
    state: Value,
    comptime name: []const u8,
    comptime names: []const []const u8,
    comptime body: define.NativeBody,
    length: u32,
) Thrown!Value {
    const made = node_shared.make_kept_function(rt, name, names, body, length, state, @src());
    node_shared.state_set(rt, state, runtime_state.label(name), made);
    return made;
}

//
// Makes one of Assert.prototype's async methods: an async function with node's name and a
// length of 1, whose call runs `body` on a coroutine as an async function's body runs, so
// its await suspends it. The body function is kept in the outer function's second slot. Both
// functions' code is kept only when something names the method (kept_method).
//
pub inline fn kept_async_method(
    rt: *Runtime,
    state: Value,
    comptime name: []const u8,
    comptime outer: define.NativeBody,
    comptime body: define.NativeBody,
) Thrown!Value {
    const codes = define.kept_codes_of_names(&.{name}, .{ outer, body }, @src());
    const label = runtime_state.label(name);
    const made = node_shared.make_async_function_of_code(rt, codes[0], label, 1, state);
    const inner = function.create_native_function(rt, codes[1], define.key_of(rt, label), 1, .{});
    define.slots_of(inner)[0] = state;
    define.slots_of(made)[1] = inner;
    node_shared.state_set(rt, state, label, made);
    return made;
}

//
// Starts the body an async method keeps in its second slot on a coroutine with the call's
// this and arguments, and returns its promise.
//
pub fn start_async(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const inner = define.slots_of(call_info.callee)[1];
    assert(value_module.is_object(inner));
    return async_function.start_async_function(rt, inner, call_info.this, call_info.arguments);
}

// ---------------------------------------------------------------------------------------
// lib/internal/assert/assertion_error.js
// ---------------------------------------------------------------------------------------

//
// const kMaxShortStringLength = 12;
//
pub const max_short_string_length: f64 = 12;

//
// const kMaxLongStringLength = 512;
//
pub const max_long_string_length: f64 = 512;

//
// The entries of kReadableOperator, in node's order.
//
pub const readable_operators = [_][2][]const u8{
    .{ runtime_state.label("deepStrictEqual"), "Expected values to be strictly deep-equal:" },
    .{ runtime_state.label("partialDeepStrictEqual"), "Expected values to be partially and strictly deep-equal:" },
    .{ runtime_state.label("strictEqual"), "Expected values to be strictly equal:" },
    .{ "strictEqualObject", "Expected \"actual\" to be reference-equal to \"expected\":" },
    .{ runtime_state.label("deepEqual"), "Expected values to be loosely deep-equal:" },
    .{ runtime_state.label("notDeepStrictEqual"), "Expected \"actual\" not to be strictly deep-equal to:" },
    .{ runtime_state.label("notStrictEqual"), "Expected \"actual\" to be strictly unequal to:" },
    .{ "notStrictEqualObject", "Expected \"actual\" not to be reference-equal to \"expected\":" },
    .{ runtime_state.label("notDeepEqual"), "Expected \"actual\" not to be loosely deep-equal to:" },
    .{ "notIdentical", "Values have same structure but are not reference-equal:" },
    .{ "notDeepEqualUnequal", "Expected values not to be loosely deep-equal:" },
};

//
// Makes the AssertionError class, extending the primordial Error, with its toString and
// [inspect.custom] methods, and the kReadableOperator object, keeping both in the state.
//
pub fn create_assertion_error(rt: *Runtime, state: Value) Thrown!void {
    const readable = object.create_plain_object(rt);
    for (readable_operators) |entry| {
        try object.create_data_property_or_throw(
            rt,
            readable,
            define.key_of(rt, entry[0]),
            text(rt, entry[1]),
        );
    }
    node_shared.state_set(rt, state, "kReadableOperator", readable);

    const error_prototype = runtime_state.intrinsic(rt, .error_prototype);
    const prototype = object.create_object(rt, error_prototype);
    const assertion_error = node_shared.create_class(
        rt,
        assertion_error_constructor,
        "AssertionError",
        1,
        prototype,
        error_constructor(rt),
        state,
    );
    node_shared.define_kept_method(rt, prototype, "toString", assertion_error_to_string, 0, state, false, @src());
    // [inspect.custom](recurseTimes, ctx): inspect.custom is the registered symbol
    // nodejs.util.inspect.custom.
    const custom_key = symbol_builtins.registered_symbol(
        rt,
        string.string_from_latin1(rt, "nodejs.util.inspect.custom"),
    );
    const custom = define.create_function(
        rt,
        assertion_error_inspect_custom,
        runtime_state.name_value(rt, .empty),
        2,
    );
    define.slots_of(custom)[0] = state;
    try function.set_function_name(rt, custom, custom_key, 0);
    object.define_property_with_attributes(
        rt,
        prototype,
        custom_key,
        custom,
        attribute.writable | attribute.configurable,
    );
    node_shared.state_set(rt, state, "AssertionError", assertion_error);
}

//
// function copyError(source): a copy of an error with its own enumerable properties, its
// message and, when it has one of its own, its cause, copied in turn when it is an error.
//
pub fn copy_error(rt: *Runtime, state: Value, source: Value) Thrown!Value {
    const prototype = try node_shared.call_primordial(
        rt,
        &object_builtins.get_prototype_of,
        undefined_value,
        &.{source},
    );
    var start = object.create_plain_object(rt);
    if (value_module.is_object(prototype) or prototype == null_value) {
        start = object.create_object(rt, prototype);
    }
    const target = try node_shared.call_primordial(
        rt,
        &object_builtins.assign,
        undefined_value,
        &.{ start, source },
    );
    try define_property(rt, target, define.key_of(rt, "message"), try get(rt, source, "message"), 0);
    const has_cause = try node_shared.call_primordial(
        rt,
        &object_builtins.has_own_property,
        source,
        &.{text(rt, "cause")},
    );
    if (conversions.to_boolean(has_cause)) {
        var cause = try get(rt, source, "cause");

        if (try is_error(rt, state, cause)) {
            cause = try copy_error(rt, state, cause);
        }

        try define_property(rt, target, define.key_of(rt, "cause"), cause, 0);
    }
    return target;
}

//
// function inspectValue(val): inspect with the options that keep an assertion message
// complete whatever util.inspect's defaults were changed to.
//
pub fn inspect_value(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    const options = try object_literal(rt, &.{
        "compact",
        "customInspect",
        "depth",
        "maxArrayLength",
        "showHidden",
        "showProxy",
        "sorted",
        "getters",
    }, &.{
        value_module.false_value,
        value_module.false_value,
        number(1000),
        number(std.math.inf(f64)),
        value_module.false_value,
        value_module.false_value,
        value_module.true_value,
        value_module.true_value,
    });
    return inspect(rt, state, value, options);
}

//
// kReadableOperator[key].
//
pub fn readable_operator(rt: *Runtime, state: Value, key: Value) Thrown!Value {
    return member(rt, try state_value(rt, state, "kReadableOperator"), key);
}

//
// function getErrorMessage(operator, message): message || kReadableOperator[operator].
//
pub fn get_error_message(rt: *Runtime, state: Value, operator: Value, message: Value) Thrown!Value {
    if (conversions.to_boolean(message)) {
        return message;
    }
    return readable_operator(rt, state, operator);
}

//
// function checkOperator(actual, expected, operator): strictEqualObject for strictEqual of two
// objects or two functions, the operator otherwise.
//
pub fn check_operator(rt: *Runtime, actual: Value, expected: Value, operator: Value) Value {
    if (is_text(rt, operator, runtime_state.label("strictEqual")) and
        ((typeof_object(actual) and actual != null_value and
            typeof_object(expected) and expected != null_value) or
            (typeof_function(actual) and typeof_function(expected))))
    {
        return text(rt, "strictEqualObject");
    }

    return operator;
}

//
// colors[name] of internal/util/colors.
//
pub fn color(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    return get(rt, try state_value(rt, state, "colors"), name);
}

//
// function getColoredMyersDiff(actual, expected): a character diff of two strings, as
// { message, header, skipped }.
//
pub fn get_colored_myers_diff(
    rt: *Runtime,
    state: Value,
    actual: Value,
    expected: Value,
) Thrown!Value {
    var header: Text = .{};
    defer header.deinit(rt);
    try header.substitute(rt, try color(rt, state, "green"));
    try header.literal(rt, "actual");
    try header.substitute(rt, try color(rt, state, "white"));
    try header.literal(rt, " ");
    try header.substitute(rt, try color(rt, state, "red"));
    try header.literal(rt, "expected");
    try header.substitute(rt, try color(rt, state, "white"));
    const skipped = false;

    const diff = try call_state(rt, state, "myersDiff", &.{
        try split(rt, actual, "", null),
        try split(rt, expected, "", null),
    });
    var message = try call_state(rt, state, "printSimpleMyersDiff", &.{diff});

    if (skipped) {
        message = try operators.add(rt, message, text(rt, "..."));
    }

    return object_literal(rt, &.{ "message", "header", "skipped" }, &.{
        message,
        header.to_value(rt),
        value_module.from_boolean(skipped),
    });
}

//
// process.stderr.isTTY ? process.stderr.columns : 80, with the `process` node's loader gives
// its internal modules.
//
pub fn max_terminal_length(rt: *Runtime, state: Value) Thrown!Value {
    const process = try state_value(rt, state, "process");
    if (conversions.to_boolean(try get(rt, try get(rt, process, "stderr"), "isTTY"))) {
        return get(rt, try get(rt, process, "stderr"), "columns");
    }
    return number(80);
}

//
// function getStackedDiff(actual, expected): the two lines one above the other, with a caret
// under the first difference when the strings are short enough and it is past their start.
//
pub fn get_stacked_diff(rt: *Runtime, state: Value, actual: Value, expected: Value) Thrown!Value {
    const is_string_comparison = typeof_string(actual) and typeof_string(expected);

    var message: Text = .{};
    defer message.deinit(rt);
    try message.literal(rt, "\n");
    try message.substitute(rt, try color(rt, state, "green"));
    try message.literal(rt, "+");
    try message.substitute(rt, try color(rt, state, "white"));
    try message.literal(rt, " ");
    try message.substitute(rt, actual);
    try message.literal(rt, "\n");
    try message.substitute(rt, try color(rt, state, "red"));
    try message.literal(rt, "- ");
    try message.substitute(rt, try color(rt, state, "white"));
    try message.substitute(rt, expected);
    const strings_len = try operators.add(rt, try length_of(rt, actual), try length_of(rt, expected));
    const max_length = try max_terminal_length(rt, state);
    const show_indicator = is_string_comparison and
        try compare(rt, .less_equal, strings_len, max_length);

    if (show_indicator) {
        var indicator_idx: f64 = -1;

        var i: f64 = 0;
        while (try compare(rt, .less, number(i), try length_of(rt, actual))) : (i += 1) {
            const actual_unit = try member(rt, actual, number(i));
            const expected_unit = try member(rt, expected, number(i));
            if (!operators.strictly_equal(rt, actual_unit, expected_unit)) {
                // Skip the indicator for the first 2 characters because the diff is
                // immediately apparent. It is 3 instead of 2 to account for the quotes.
                if (i >= 3) {
                    indicator_idx = i;
                }
                break;
            }
        }

        if (indicator_idx != -1) {
            try message.literal(rt, "\n");
            const spaces = try node_shared.call_primordial(
                rt,
                &string_methods.repeat,
                text(rt, " "),
                &.{number(indicator_idx + 2)},
            );
            try message.substitute(rt, spaces);
            try message.literal(rt, "^");
        }
    }

    return object_literal(rt, &.{"message"}, &.{message.to_value(rt)});
}

//
// function getSimpleDiff(originalActual, actual, originalExpected, expected): the one-line
// form of two short values, a character diff of two strings when colors are on, or the
// stacked form.
//
pub fn get_simple_diff(
    rt: *Runtime,
    state: Value,
    original_actual: Value,
    actual: Value,
    original_expected: Value,
    expected: Value,
) Thrown!Value {
    var strings_len = try operators.add(rt, try length_of(rt, actual), try length_of(rt, expected));
    // Accounting for the quotes wrapping strings
    if (typeof_string(original_actual)) {
        strings_len = try node_diff.subtract(rt, strings_len, number(2));
    }
    if (typeof_string(original_expected)) {
        strings_len = try node_diff.subtract(rt, strings_len, number(2));
    }
    if (try compare(rt, .less_equal, strings_len, number(max_short_string_length)) and
        (!operators.strictly_equal(rt, original_actual, number(0)) or
            !operators.strictly_equal(rt, original_expected, number(0))))
    {
        var message: Text = .{};
        defer message.deinit(rt);
        try message.substitute(rt, actual);
        try message.literal(rt, " !== ");
        try message.substitute(rt, expected);
        return object_literal(rt, &.{ "message", "header" }, &.{ message.to_value(rt), text(rt, "") });
    }

    const is_string_comparison = typeof_string(original_actual) and
        typeof_string(original_expected);
    // colored myers diff
    if (is_string_comparison and conversions.to_boolean(try color(rt, state, "hasColors"))) {
        return get_colored_myers_diff(rt, state, actual, expected);
    }

    return get_stacked_diff(rt, state, actual, expected);
}

//
// function isSimpleDiff(actual, inspectedActual, expected, inspectedExpected): whether both
// values inspect to one line and at least one of them is not an object.
//
pub fn is_simple_diff(
    rt: *Runtime,
    actual: Value,
    inspected_actual: Value,
    expected: Value,
    inspected_expected: Value,
) Thrown!bool {
    if (try compare(rt, .greater, try length_of(rt, inspected_actual), number(1)) or
        try compare(rt, .greater, try length_of(rt, inspected_expected), number(1)))
    {
        return false;
    }

    return !typeof_object(actual) or actual == null_value or
        !typeof_object(expected) or expected == null_value;
}

//
// function createErrDiff(actual, expected, operator, customMessage, diffType = 'simple'): the
// message of a strictEqual, deepStrictEqual or partialDeepStrictEqual failure: the header,
// then a one-line, stacked or line diff of the two values inspected.
//
pub fn create_err_diff(
    rt: *Runtime,
    state: Value,
    actual: Value,
    expected: Value,
    operator_argument: Value,
    custom_message: Value,
    diff_type_argument: Value,
) Thrown!Value {
    var diff_type = diff_type_argument;
    if (diff_type == undefined_value) {
        diff_type = text(rt, "simple");
    }
    var operator = check_operator(rt, actual, expected, operator_argument);

    var skipped = false;
    var message = text(rt, "");
    const inspected_actual = try inspect_value(rt, state, actual);
    const inspected_expected = try inspect_value(rt, state, expected);
    const inspected_split_actual = try split(rt, inspected_actual, "\n", null);
    const inspected_split_expected = try split(rt, inspected_expected, "\n", null);
    const show_simple_diff = try is_simple_diff(
        rt,
        actual,
        inspected_split_actual,
        expected,
        inspected_split_expected,
    );
    var header_text: Text = .{};
    defer header_text.deinit(rt);
    try header_text.substitute(rt, try color(rt, state, "green"));
    try header_text.literal(rt, "+ actual");
    try header_text.substitute(rt, try color(rt, state, "white"));
    try header_text.literal(rt, " ");
    try header_text.substitute(rt, try color(rt, state, "red"));
    try header_text.literal(rt, "- expected");
    try header_text.substitute(rt, try color(rt, state, "white"));
    var header = header_text.to_value(rt);

    if (show_simple_diff) {
        const simple_diff = try get_simple_diff(
            rt,
            state,
            actual,
            try member(rt, inspected_split_actual, number(0)),
            expected,
            try member(rt, inspected_split_expected, number(0)),
        );
        message = try get(rt, simple_diff, "message");
        const simple_header = try get(rt, simple_diff, "header");
        if (simple_header != undefined_value) {
            header = try get(rt, simple_diff, "header");
        }
        if (conversions.to_boolean(try get(rt, simple_diff, "skipped"))) {
            skipped = true;
        }
    } else if (operators.strictly_equal(rt, inspected_actual, inspected_expected)) {
        // Handles the case where the objects are structurally the same but different
        // references
        operator = text(rt, "notIdentical");
        if (try compare(rt, .greater, try length_of(rt, inspected_split_actual), number(50)) and
            !is_text(rt, diff_type, "full"))
        {
            const first = try node_shared.call_primordial(
                rt,
                &array_methods.slice,
                inspected_split_actual,
                &.{ number(0), number(50) },
            );
            var joined: Text = .{};
            defer joined.deinit(rt);
            try joined.substitute(rt, try join(rt, first, "\n"));
            try joined.literal(rt, "\n...}");
            message = joined.to_value(rt);
            skipped = true;
        } else {
            message = try join(rt, inspected_split_actual, "\n");
        }
        header = text(rt, "");
    } else {
        const check_comma_disparity = !value_module.is_nullish(actual) and typeof_object(actual);
        const diff = try call_state(rt, state, "myersDiff", &.{
            inspected_split_actual,
            inspected_split_expected,
            value_module.from_boolean(check_comma_disparity),
        });

        const myers_diff_message = try call_state(rt, state, "printMyersDiff", &.{ diff, operator });
        message = try get(rt, myers_diff_message, "message");

        if (is_text(rt, operator, runtime_state.label("partialDeepStrictEqual"))) {
            var partial: Text = .{};
            defer partial.deinit(rt);
            try partial.substitute(rt, try color(rt, state, "gray"));
            if (conversions.to_boolean(try color(rt, state, "hasColors"))) {
                try partial.substitute(rt, text(rt, ""));
            } else {
                try partial.literal(rt, "+ ");
            }
            try partial.literal(rt, "actual");
            try partial.substitute(rt, try color(rt, state, "white"));
            try partial.literal(rt, " ");
            try partial.substitute(rt, try color(rt, state, "red"));
            try partial.literal(rt, "- expected");
            try partial.substitute(rt, try color(rt, state, "white"));
            header = partial.to_value(rt);
        }

        if (conversions.to_boolean(try get(rt, myers_diff_message, "skipped"))) {
            skipped = true;
        }
    }

    var result: Text = .{};
    defer result.deinit(rt);
    try result.substitute(rt, try get_error_message(rt, state, operator, custom_message));
    try result.literal(rt, "\n");
    try result.substitute(rt, header);
    if (skipped) {
        try result.literal(rt, "\n... Skipped lines");
    }
    try result.literal(rt, "\n");
    try result.substitute(rt, message);
    try result.literal(rt, "\n");
    return result.to_value(rt);
}

//
// function addEllipsis(string): the first ten lines and an ellipsis for a string of more
// lines, the string from kMaxLongStringLength on and an ellipsis for a longer one, as node's
// StringPrototypeSlice(string, kMaxLongStringLength) gives it, or the string itself.
//
pub fn add_ellipsis(rt: *Runtime, value: Value) Thrown!Value {
    const lines = try split(rt, value, "\n", 11);
    if (try compare(rt, .greater, try length_of(rt, lines), number(10))) {
        try set(rt, lines, "length", number(10));
        var result: Text = .{};
        defer result.deinit(rt);
        try result.substitute(rt, try join(rt, lines, "\n"));
        try result.literal(rt, "\n...");
        return result.to_value(rt);
    } else if (try compare(rt, .greater, try length_of(rt, value), number(max_long_string_length))) {
        var result: Text = .{};
        defer result.deinit(rt);
        try result.substitute(rt, try slice_string(rt, value, max_long_string_length, null));
        try result.literal(rt, "...");
        return result.to_value(rt);
    }
    return value;
}

//
// kMethodsWithCustomMessageDiff.has(operator): the SafeSet of deepStrictEqual, strictEqual
// and partialDeepStrictEqual.
//
pub fn has_custom_message_diff(rt: *Runtime, operator: Value) bool {
    return is_text(rt, operator, runtime_state.label("deepStrictEqual")) or
        is_text(rt, operator, runtime_state.label("strictEqual")) or
        is_text(rt, operator, runtime_state.label("partialDeepStrictEqual"));
}

//
// Template parts: literal text or a value converted as a substitution.
//
pub const Part = union(enum) {
    //
    // Literal text of the template.
    //
    literal: []const u8,

    //
    // A substitution, converted with ToString.
    //
    value: Value,
};

//
// Evaluates a template literal from its parts, in order.
//
pub fn template(rt: *Runtime, parts: []const Part) Thrown!Value {
    var result: Text = .{};
    defer result.deinit(rt);
    for (parts) |part| {
        switch (part) {
            .literal => |bytes| try result.literal(rt, bytes),
            .value => |held| try result.substitute(rt, held),
        }
    }
    return result.to_value(rt);
}

//
// The message the AssertionError constructor passes to super(), from its options, as the
// branches of node's constructor choose it. `actual` and `expected` are the constructor's
// let bindings, which copyError may replace.
//
pub fn assertion_message(
    rt: *Runtime,
    state: Value,
    message: Value,
    operator: Value,
    diff: Value,
    actual: *Value,
    expected: *Value,
) Thrown!Value {
    if (!value_module.is_nullish(message)) {
        if (has_custom_message_diff(rt, operator)) {
            return create_err_diff(rt, state, actual.*, expected.*, operator, message, diff);
        }
        return node_shared.call_primordial(
            rt,
            &primitive.string_constructor,
            undefined_value,
            &.{message},
        );
    }
    // Reset colors on each call to make sure we handle dynamically set environment
    // variables correct.
    _ = try node_shared.call_method(rt, try state_value(rt, state, "colors"), "refresh", &.{});
    // Prevent the error stack from being visible by duplicating the error in a very close
    // way to the original in case both sides are actually instances of Error.
    if (typeof_object(actual.*) and actual.* != null_value and
        typeof_object(expected.*) and expected.* != null_value and
        try object.has_property(rt, actual.*, define.key_of(rt, "stack")) and
        try operators.instance_of(rt, actual.*, error_constructor(rt)) and
        try object.has_property(rt, expected.*, define.key_of(rt, "stack")) and
        try operators.instance_of(rt, expected.*, error_constructor(rt)))
    {
        actual.* = try copy_error(rt, state, actual.*);
        expected.* = try copy_error(rt, state, expected.*);
    }

    if (has_custom_message_diff(rt, operator)) {
        return create_err_diff(rt, state, actual.*, expected.*, operator, message, diff);
    } else if (is_text(rt, operator, runtime_state.label("notDeepStrictEqual")) or
        is_text(rt, operator, runtime_state.label("notStrictEqual")))
    {
        // In case the objects are equal but the operator requires unequal, show the first
        // object and say A equals B
        var base = try readable_operator(rt, state, operator);
        const res = try split(rt, try inspect_value(rt, state, actual.*), "\n", null);

        // In case "actual" is an object or a function, it should not be reference equal.
        if (is_text(rt, operator, runtime_state.label("notStrictEqual")) and
            ((typeof_object(actual.*) and actual.* != null_value) or
                typeof_function(actual.*)))
        {
            base = try readable_operator(rt, state, text(rt, "notStrictEqualObject"));
        }

        // Only remove lines in case it makes sense to collapse those.
        if (try compare(rt, .greater, try length_of(rt, res), number(50)) and
            !is_text(rt, diff, "full"))
        {
            const dots = try template(rt, &.{
                .{ .value = try color(rt, state, "blue") },
                .{ .literal = "..." },
                .{ .value = try color(rt, state, "white") },
            });
            try assign(rt, res, number(46), dots);
            while (try compare(rt, .greater, try length_of(rt, res), number(47))) {
                _ = try node_shared.call_primordial(rt, &array_methods.pop, res, &.{});
            }
        }

        // Only print a single input.
        if (operators.strictly_equal(rt, try length_of(rt, res), number(1))) {
            var result: Text = .{};
            defer result.deinit(rt);
            try result.substitute(rt, base);
            const first_length = try length_of(rt, try member(rt, res, number(0)));
            if (try compare(rt, .greater, first_length, number(5))) {
                try result.literal(rt, "\n\n");
            } else {
                try result.literal(rt, " ");
            }
            try result.substitute(rt, try member(rt, res, number(0)));
            return result.to_value(rt);
        }
        return template(rt, &.{
            .{ .value = base },
            .{ .literal = "\n\n" },
            .{ .value = try join(rt, res, "\n") },
            .{ .literal = "\n" },
        });
    }
    var res = try inspect_value(rt, state, actual.*);
    var other = try inspect_value(rt, state, expected.*);
    const known_operator = try readable_operator(rt, state, operator);
    if (is_text(rt, operator, runtime_state.label("notDeepEqual")) and operators.strictly_equal(rt, res, other)) {
        res = try template(rt, &.{
            .{ .value = known_operator },
            .{ .literal = "\n\n" },
            .{ .value = res },
        });
        if (try compare(rt, .greater, try length_of(rt, res), number(1024)) and
            !is_text(rt, diff, "full"))
        {
            res = try template(rt, &.{
                .{ .value = try slice_string(rt, res, 0, 1021) },
                .{ .literal = "..." },
            });
        }
        return res;
    }
    if (try compare(rt, .greater, try length_of(rt, res), number(max_long_string_length)) and
        !is_text(rt, diff, "full"))
    {
        res = try template(rt, &.{
            .{ .value = try slice_string(rt, res, 0, 509) },
            .{ .literal = "..." },
        });
    }
    if (try compare(rt, .greater, try length_of(rt, other), number(max_long_string_length)) and
        !is_text(rt, diff, "full"))
    {
        other = try template(rt, &.{
            .{ .value = try slice_string(rt, other, 0, 509) },
            .{ .literal = "..." },
        });
    }
    if (is_text(rt, operator, runtime_state.label("deepEqual"))) {
        res = try template(rt, &.{
            .{ .value = known_operator },
            .{ .literal = "\n\n" },
            .{ .value = res },
            .{ .literal = "\n\nshould loosely deep-equal\n\n" },
        });
    } else {
        const unequal_key = try template(rt, &.{
            .{ .value = operator },
            .{ .literal = "Unequal" },
        });
        const new_op = try readable_operator(rt, state, unequal_key);
        if (conversions.to_boolean(new_op)) {
            res = try template(rt, &.{
                .{ .value = new_op },
                .{ .literal = "\n\n" },
                .{ .value = res },
                .{ .literal = "\n\nshould not loosely deep-equal\n\n" },
            });
        } else {
            other = try template(rt, &.{
                .{ .literal = " " },
                .{ .value = operator },
                .{ .literal = " " },
                .{ .value = other },
            });
        }
    }
    return template(rt, &.{ .{ .value = res }, .{ .value = other } });
}

//
// class AssertionError extends Error: constructor(options). The message is chosen before
// super() runs, with Error.stackTraceLimit set to 0 while it is, then the error gets its
// generatedMessage, a name holding the code while its stack is captured, its code, the
// compared values or the details, and its diff.
//
pub fn assertion_error_constructor(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call_info, "AssertionError");
    const state = node_shared.state_of(call_info);
    const options = argument(call_info, 0);
    _ = try call_state(rt, state, "validateObject", &.{ options, text(rt, "options") });
    // const { message, operator, stackStartFn, details, stackStartFunction, diff = 'simple' }
    const message = try get(rt, options, "message");
    const operator = try get(rt, options, "operator");
    const stack_start_fn = try get(rt, options, "stackStartFn");
    const details = try get(rt, options, "details");
    const stack_start_function = try get(rt, options, "stackStartFunction");
    var diff = try get(rt, options, "diff");
    if (diff == undefined_value) {
        diff = text(rt, "simple");
    }
    // let { actual, expected } = options;
    var actual = try get(rt, options, "actual");
    var expected = try get(rt, options, "expected");

    const limit = try stack_trace_limit(rt);
    if (try stack_trace_limit_writable(rt, state)) {
        try set_stack_trace_limit(rt, number(0));
    }

    const super_message = try assertion_message(
        rt,
        state,
        message,
        operator,
        diff,
        &actual,
        &expected,
    );
    const this = try function.construct(
        rt,
        error_constructor(rt),
        &.{super_message},
        call_info.new_target,
    );
    assert(value_module.is_object(this));

    if (try stack_trace_limit_writable(rt, state)) {
        try set_stack_trace_limit(rt, limit);
    }

    try set(rt, this, "generatedMessage", value_module.from_boolean(!conversions.to_boolean(message)));
    try define_property(
        rt,
        this,
        define.key_of(rt, "name"),
        text(rt, "AssertionError [ERR_ASSERTION]"),
        fields_hidden_writable,
    );
    try set(rt, this, "code", text(rt, "ERR_ASSERTION"));
    if (conversions.to_boolean(details)) {
        try set(rt, this, "actual", undefined_value);
        try set(rt, this, "expected", undefined_value);
        try set(rt, this, "operator", undefined_value);
        var i: f64 = 0;
        while (try compare(rt, .less, number(i), try length_of(rt, details))) : (i += 1) {
            const fields = [_][2][]const u8{
                .{ "message ", "message" },
                .{ "actual ", "actual" },
                .{ "expected ", "expected" },
                .{ "operator ", "operator" },
                .{ "stack trace ", "stack" },
            };
            for (fields) |field| {
                const key = try operators.add(rt, text(rt, field[0]), number(i));
                const detail = try member(rt, details, number(i));
                try assign(rt, this, key, try get(rt, detail, field[1]));
            }
        }
    } else {
        try set(rt, this, "actual", actual);
        try set(rt, this, "expected", expected);
        try set(rt, this, "operator", operator);
    }
    var start = stack_start_fn;
    if (!conversions.to_boolean(start)) {
        start = stack_start_function;
    }
    try capture_stack_trace(rt, this, start);
    // Create error message including the error code in the name.
    _ = try get(rt, this, "stack");
    // Reset the name.
    try set(rt, this, "name", text(rt, "AssertionError"));
    try set(rt, this, "diff", diff);
    return this;
}

//
// AssertionError.prototype.toString(): `${this.name} [${this.code}]: ${this.message}`.
//
pub fn assertion_error_to_string(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const this = call_info.this;
    return template(rt, &.{
        .{ .value = try get(rt, this, "name") },
        .{ .literal = " [" },
        .{ .value = try get(rt, this, "code") },
        .{ .literal = "]: " },
        .{ .value = try get(rt, this, "message") },
    });
}

//
// AssertionError.prototype[inspect.custom](recurseTimes, ctx): the error inspected at depth 0
// with long string values shortened by addEllipsis while it is, then put back.
//
pub fn assertion_error_inspect_custom(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call_info.callee)[0];
    const this = call_info.this;
    // Long strings should not be fully inspected.
    const tmp_actual = try get(rt, this, "actual");
    const tmp_expected = try get(rt, this, "expected");

    if (typeof_string(try get(rt, this, "actual"))) {
        try set(rt, this, "actual", try add_ellipsis(rt, try get(rt, this, "actual")));
    }
    if (typeof_string(try get(rt, this, "expected"))) {
        try set(rt, this, "expected", try add_ellipsis(rt, try get(rt, this, "expected")));
    }

    // This limits the `actual` and `expected` property default inspection to the minimum
    // depth.
    const options = object.create_plain_object(rt);
    try node_util.copy_data_properties(rt, options, argument(call_info, 1));
    try object.create_data_property_or_throw(
        rt,
        options,
        define.key_of(rt, "customInspect"),
        value_module.false_value,
    );
    try object.create_data_property_or_throw(rt, options, define.key_of(rt, "depth"), number(0));
    const result = try inspect(rt, state, this, options);

    // Reset the properties after inspection.
    try set(rt, this, "actual", tmp_actual);
    try set(rt, this, "expected", tmp_expected);

    return result;
}

// ---------------------------------------------------------------------------------------
// lib/internal/assert/utils.js
// ---------------------------------------------------------------------------------------

//
// meta[code]: the escape node writes for each control character escapeSequencesRegExp
// matches, /[\x00-\x08\x0b\x0c\x0e-\x1f]/g, keeping \n and \t.
//
pub const meta = [_][]const u8{
    "\\u0000", "\\u0001", "\\u0002", "\\u0003", "\\u0004",
    "\\u0005", "\\u0006", "\\u0007", "\\b",     "",
    "",        "\\u000b", "\\f",     "",        "\\u000e",
    "\\u000f", "\\u0010", "\\u0011", "\\u0012", "\\u0013",
    "\\u0014", "\\u0015", "\\u0016", "\\u0017", "\\u0018",
    "\\u0019", "\\u001a", "\\u001b", "\\u001c", "\\u001d",
    "\\u001e", "\\u001f",
};

//
// getErrorSourceExpression(err) of internal/errors/error_source: the expression at the
// position of the error's first stack frame, read from the frame's source line.
//
// DIFFERENCE FROM NODE, not removed: node reads the line through V8's
// getErrorSourcePositions and tokenizes it with acorn, but a jsn executable carries no
// source text and its runtime holds no parser (CLAUDE.md, "No dynamically compiled code"),
// so no expression can be read. Answering undefined, as node's code would for a missing
// line, would turn every falsy assert(value) without a message into innerFail's
// ERR_INVALID_ARG_TYPE; jsn keeps the stand-in it had before this translation instead, the
// text assert.ok(value) in place of the caller's expression, so the message's first line
// and its form are node's and only the quoted expression differs.
//
pub fn get_error_source_expression(rt: *Runtime, err: Value) Value {
    assert(value_module.is_object(err));
    return text(rt, "assert.ok(value)");
}

//
// StringPrototypeReplace(source, escapeSequencesRegExp, escapeFn): each control character
// the pattern matches replaced with its meta entry.
//
pub fn escape_source(rt: *Runtime, source: Value) Thrown!Value {
    const units = string_methods.copy_units(rt, try conversions.to_string(rt, source));
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(units);
    var result: Text = .{};
    defer result.deinit(rt);
    for (units) |unit| {
        const escaped = unit <= 0x08 or unit == 0x0b or unit == 0x0c or
            (unit >= 0x0e and unit <= 0x1f);
        if (escaped) {
            if (meta[unit].len > 0) {
                try result.literal(rt, meta[unit]);
            }
        } else {
            string_methods.append_units(rt, &result.units, &.{unit});
        }
    }
    return result.to_value(rt);
}

//
// function getErrMessage(fn): the generated message of a falsy assert(value): the source
// expression of the call, captured with Error.stackTraceLimit at 1, or undefined when there
// is none.
//
pub fn get_err_message(rt: *Runtime, state: Value, fn_value: Value) Thrown!Value {
    const tmp_limit = try stack_trace_limit(rt);
    const error_stack_trace_limit_is_writable = try stack_trace_limit_writable(rt, state);
    // Make sure the limit is set to 1. Otherwise it could fail (<= 0) or it does to much
    // work.
    if (error_stack_trace_limit_is_writable) {
        try set_stack_trace_limit(rt, number(1));
    }
    // We only need the stack trace. To minimize the overhead use an object instead of an
    // error.
    const err = object.create_plain_object(rt);
    try capture_stack_trace(rt, err, fn_value);
    if (error_stack_trace_limit_is_writable) {
        try set_stack_trace_limit(rt, tmp_limit);
    }

    var source = get_error_source_expression(rt, err);
    if (conversions.to_boolean(source)) {
        source = try escape_source(rt, source);
        return template(rt, &.{
            .{ .literal = "The expression evaluated to a falsy value:\n\n  " },
            .{ .value = source },
            .{ .literal = "\n" },
        });
    }
    return undefined_value;
}

//
// function innerFail(obj): turns the message tuple of obj into the AssertionError's message,
// a string, a formatted string or a message function's string result, throws an Error given
// as the message and refuses any other message, then throws the AssertionError.
//
pub fn inner_fail(rt: *Runtime, state: Value, obj: Value) Thrown {
    const tuple = try get(rt, obj, "message");
    if (operators.strictly_equal(rt, try length_of(rt, tuple), number(0))) {
        try set(rt, obj, "message", undefined_value);
    } else if (typeof_string(try member(rt, try get(rt, obj, "message"), number(0)))) {
        const held = try get(rt, obj, "message");
        if (try compare(rt, .greater, try length_of(rt, held), number(1))) {
            try set(rt, obj, "message", try format_tuple(rt, held));
        } else {
            try set(rt, obj, "message", try member(rt, held, number(0)));
        }
    } else if (try is_error(rt, state, try member(rt, try get(rt, obj, "message"), number(0)))) {
        const held = try get(rt, obj, "message");
        if (try compare(rt, .greater, try length_of(rt, held), number(1))) {
            const shown = try node_shared.call_primordial(
                rt,
                &error_builtins.to_string,
                try member(rt, held, number(0)),
                &.{},
            );
            return node_errors.throw_code(rt, "ERR_AMBIGUOUS_ARGUMENT", &.{
                text(rt, "message"),
                try template(rt, &.{
                    .{ .literal = "The error message was passed as error object \"" },
                    .{ .value = shown },
                    .{ .literal = "\" has trailing arguments that would be ignored." },
                }),
            });
        }
        return runtime_state.throw_value(rt, try member(rt, held, number(0)));
    } else if (typeof_function(try member(rt, try get(rt, obj, "message"), number(0)))) {
        const held = try get(rt, obj, "message");
        if (try compare(rt, .greater, try length_of(rt, held), number(1))) {
            var name = try get(rt, try member(rt, held, number(0)), "name");
            if (!conversions.to_boolean(name)) {
                name = text(rt, "anonymous");
            }
            return node_errors.throw_code(rt, "ERR_AMBIGUOUS_ARGUMENT", &.{
                text(rt, "message"),
                try template(rt, &.{
                    .{ .literal = "The error message with function \"" },
                    .{ .value = name },
                    .{ .literal = "\" has trailing arguments that would be ignored." },
                }),
            });
        }
        if (call_message_function(rt, obj)) |result| {
            try set(rt, obj, "message", result);
            if (!typeof_string(try get(rt, obj, "message"))) {
                try set(rt, obj, "message", undefined_value);
            }
        } else |_| {
            // Ignore and use default message instead
            _ = promise.take_exception(rt);
            try set(rt, obj, "message", undefined_value);
        }
    } else {
        const wanted = array.create_array_from(rt, &.{ text(rt, "string"), text(rt, "function") });
        return node_errors.throw_code(rt, "ERR_INVALID_ARG_TYPE", &.{
            text(rt, "message"),
            wanted,
            try member(rt, try get(rt, obj, "message"), number(0)),
        });
    }

    const assertion_error = try state_value(rt, state, "AssertionError");
    const made = try function.construct(rt, assertion_error, &.{obj}, assertion_error);
    const generated = try get(rt, obj, "generatedMessage");
    if (generated != undefined_value) {
        try set(rt, made, "generatedMessage", try get(rt, obj, "generatedMessage"));
    }
    return runtime_state.throw_value(rt, made);
}

//
// obj.message = obj.message[0](obj.actual, obj.expected): the message function called as a
// method of the message tuple, with the values read after it.
//
pub fn call_message_function(rt: *Runtime, obj: Value) Thrown!Value {
    const held = try get(rt, obj, "message");
    const callee = try member(rt, held, number(0));
    const actual = try get(rt, obj, "actual");
    const expected = try get(rt, obj, "expected");
    return function.call(rt, callee, held, &.{ actual, expected });
}

//
// format(...obj.message): util.format of the tuple's elements, read through its iterator as
// a spread reads them.
//
pub fn format_tuple(rt: *Runtime, tuple: Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var values: std.ArrayList(Value) = .empty;
    defer values.deinit(gpa);
    const record = try iteration.get_iterator(rt, tuple, false);
    while (true) {
        const next = try iteration.step(rt, record);
        if (next == value_module.empty_value) {
            break;
        }
        values.append(gpa, next) catch {
            string_methods.out_of_memory(rt);
        };
    }
    // The values stay reachable from the tuple, which the caller holds, while format runs.
    return node_util.format_arguments_value(rt, values.items);
}

//
// function innerOk(fn, ...args): throws through innerFail when args[0] is falsy, with node's
// message for a missing value, the generated message of getErrMessage, or the caller's
// message arguments.
//
pub fn inner_ok(rt: *Runtime, state: Value, fn_value: Value, args: Value) Thrown!void {
    if (!conversions.to_boolean(try member(rt, args, number(0)))) {
        var generated_message = false;
        var message_args: Value = undefined;

        if (operators.strictly_equal(rt, try length_of(rt, args), number(0))) {
            generated_message = true;
            message_args = array.create_array_from(rt, &.{
                text(rt, "No value argument passed to `assert.ok()`"),
            });
        } else if (operators.strictly_equal(rt, try length_of(rt, args), number(1)) or
            value_module.is_nullish(try member(rt, args, number(1))))
        {
            generated_message = true;
            message_args = array.create_array_from(rt, &.{try get_err_message(rt, state, fn_value)});
        } else {
            message_args = try node_shared.call_method(rt, args, "slice", &.{number(1)});
        }

        return inner_fail(rt, state, try object_literal(rt, &.{
            "actual",
            "expected",
            "message",
            "operator",
            "stackStartFn",
            "generatedMessage",
        }, &.{
            try member(rt, args, number(0)),
            value_module.true_value,
            message_args,
            text(rt, "=="),
            fn_value,
            value_module.from_boolean(generated_message),
        }));
    }
}

//
// The innerFail object most methods build: { actual, expected, message, operator,
// stackStartFn, diff }.
//
pub fn fail_object(
    rt: *Runtime,
    actual: Value,
    expected: Value,
    message: Value,
    operator: Value,
    stack_start_fn: Value,
    diff: Value,
) Thrown!Value {
    return object_literal(rt, &.{
        "actual",
        "expected",
        "message",
        "operator",
        "stackStartFn",
        "diff",
    }, &.{ actual, expected, message, operator, stack_start_fn, diff });
}

// ---------------------------------------------------------------------------------------
// lib/assert.js
// ---------------------------------------------------------------------------------------

//
// function lazyLoadComparison(): copies isDeepEqual, isDeepStrictEqual and
// isPartialStrictEqual from internal/util/comparisons into the module's bindings.
//
pub fn lazy_load_comparison(rt: *Runtime, state: Value) Thrown!void {
    node_shared.state_set(rt, state, "isDeepEqual", try state_value(rt, state, "comparison.isDeepEqual"));
    node_shared.state_set(
        rt,
        state,
        "isDeepStrictEqual",
        try state_value(rt, state, "comparison.isDeepStrictEqual"),
    );
    node_shared.state_set(
        rt,
        state,
        "isPartialStrictEqual",
        try state_value(rt, state, "comparison.isPartialStrictEqual"),
    );
}

//
// if (isDeepEqual === undefined) lazyLoadComparison();
//
pub fn ensure_comparison(rt: *Runtime, state: Value) Thrown!void {
    if (try state_value(rt, state, "isDeepEqual") == undefined_value) {
        try lazy_load_comparison(rt, state);
    }
}

//
// function Assert(options): requires new, merges the options over { strict: true,
// skipPrototype: false } with a null prototype, validates options.diff, and keeps the
// options under kOptions; strict instances take the strict methods for the loose ones.
//
pub fn assert_constructor(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const this = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    if (call_info.new_target == undefined_value) {
        return node_errors.throw_code(rt, "ERR_CONSTRUCT_CALL_REQUIRED", &.{text(rt, "Assert")});
    }

    const start = object.create_object(rt, null_value);
    try object.create_data_property_or_throw(rt, start, define.key_of(rt, "strict"), value_module.true_value);
    try object.create_data_property_or_throw(
        rt,
        start,
        define.key_of(rt, "skipPrototype"),
        value_module.false_value,
    );
    const options = try node_shared.call_primordial(
        rt,
        &object_builtins.assign,
        undefined_value,
        &.{ start, argument(call_info, 0) },
    );

    const allowed_diffs = array.create_array_from(rt, &.{ text(rt, "simple"), text(rt, "full") });
    if (try get(rt, options, "diff") != undefined_value) {
        _ = try call_state(rt, state, "validateOneOf", &.{
            try get(rt, options, "diff"),
            text(rt, "options.diff"),
            allowed_diffs,
        });
    }

    try set(rt, this, "AssertionError", try state_value(rt, state, "AssertionError"));
    try define_property(rt, this, try state_value(rt, state, "kOptions"), options, fields_frozen);

    if (conversions.to_boolean(try get(rt, options, "strict"))) {
        // By labels, which name nothing: each method is kept under its alias too (kept_method).
        try set(rt, this, runtime_state.label("equal"), try get(rt, this, runtime_state.label("strictEqual")));
        try set(rt, this, runtime_state.label("deepEqual"), try get(rt, this, runtime_state.label("deepStrictEqual")));
        try set(rt, this, runtime_state.label("notEqual"), try get(rt, this, runtime_state.label("notStrictEqual")));
        try set(rt, this, runtime_state.label("notDeepEqual"), try get(rt, this, runtime_state.label("notDeepStrictEqual")));
    }
    return node_shared.finish_construct(this, undefined_value);
}

//
// Assert.prototype.fail = function fail(message): throws an Error given as the message, and
// otherwise an AssertionError with the message, or 'Failed' marked as generated.
//
pub fn fail_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    var message = argument(call_info, 0);
    if (try is_error(rt, state, message)) {
        return runtime_state.throw_value(rt, message);
    }

    var internal_message = false;
    if (message == undefined_value) {
        message = text(rt, "Failed");
        internal_message = true;
    }

    const err_args = try object_literal(rt, &.{ "operator", "stackStartFn", "message", "diff" }, &.{
        text(rt, "fail"),
        try state_value(rt, state, "fail"),
        message,
        try options_member(rt, state, call_info.this, "diff"),
    });
    const assertion_error = try state_value(rt, state, "AssertionError");
    const err = try function.construct(rt, assertion_error, &.{err_args}, assertion_error);
    if (internal_message) {
        try set(rt, err, "generatedMessage", value_module.true_value);
    }
    return runtime_state.throw_value(rt, err);
}

//
// function assert(...args): innerOk(assert, ...args).
//
pub fn assert_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try inner_ok(rt, state, try state_value(rt, state, "assert"), rest_of(rt, call_info, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assert.prototype.ok = function ok(...args): innerOk(ok, ...args).
//
pub fn ok_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try inner_ok(rt, state, try state_value(rt, state, "ok"), rest_of(rt, call_info, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// function strict(...args): innerOk(strict, ...args).
//
pub fn strict_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try inner_ok(rt, state, try state_value(rt, state, "strict"), rest_of(rt, call_info, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// if (arguments.length < 2) throw new ERR_MISSING_ARGS('actual', 'expected');
//
pub fn require_two(rt: *Runtime, call_info: *const NativeCall) Thrown!void {
    if (call_info.arguments.len < 2) {
        return node_errors.throw_code(rt, "ERR_MISSING_ARGS", &.{
            text(rt, "actual"),
            text(rt, "expected"),
        });
    }
}

//
// NumberIsNaN(value): a number that is NaN.
//
pub fn number_is_nan(value: Value) bool {
    return value_module.is_number(value) and std.math.isNan(value_module.to_number_unchecked(value));
}

//
// The innerFail call every two-value method makes when its check fails: { actual,
// expected, message, operator, stackStartFn, diff: this?.[kOptions]?.diff }.
//
pub fn fail_compare(
    rt: *Runtime,
    state: Value,
    call_info: *const NativeCall,
    operator: []const u8,
    name: []const u8,
) Thrown {
    const actual = argument(call_info, 0);
    const expected = argument(call_info, 1);
    const message = rest_of(rt, call_info, 2);
    const stack_start_fn = try state_value(rt, state, name);
    const diff = try options_member(rt, state, call_info.this, "diff");
    return inner_fail(
        rt,
        state,
        try fail_object(rt, actual, expected, message, text(rt, operator), stack_start_fn, diff),
    );
}

//
// Assert.prototype.equal = function equal(actual, expected, ...message): actual == expected,
// or both NaN.
//
pub fn equal_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try require_two(rt, call_info);
    const actual = argument(call_info, 0);
    const expected = argument(call_info, 1);
    if (!try operators.loosely_equal(rt, actual, expected) and
        (!number_is_nan(actual) or !number_is_nan(expected)))
    {
        return fail_compare(rt, state, call_info, "==", "equal");
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assert.prototype.notEqual = function notEqual(actual, expected, ...message).
//
pub fn not_equal_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try require_two(rt, call_info);
    const actual = argument(call_info, 0);
    const expected = argument(call_info, 1);
    if (try operators.loosely_equal(rt, actual, expected) or
        (number_is_nan(actual) and number_is_nan(expected)))
    {
        return fail_compare(rt, state, call_info, "!=", "notEqual");
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Calls the comparison binding `name` (isDeepEqual and the others) with the arguments.
//
pub fn compare_deep(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!bool {
    return conversions.to_boolean(try call_state(rt, state, name, arguments));
}

//
// Assert.prototype.deepEqual = function deepEqual(actual, expected, ...message).
//
pub fn deep_equal_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try require_two(rt, call_info);
    try ensure_comparison(rt, state);
    const actual = argument(call_info, 0);
    const expected = argument(call_info, 1);
    if (!try compare_deep(rt, state, "isDeepEqual", &.{ actual, expected })) {
        return fail_compare(rt, state, call_info, "deepEqual", "deepEqual");
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assert.prototype.notDeepEqual = function notDeepEqual(actual, expected, ...message).
//
pub fn not_deep_equal_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try require_two(rt, call_info);
    try ensure_comparison(rt, state);
    const actual = argument(call_info, 0);
    const expected = argument(call_info, 1);
    if (try compare_deep(rt, state, "isDeepEqual", &.{ actual, expected })) {
        return fail_compare(rt, state, call_info, "notDeepEqual", "notDeepEqual");
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assert.prototype.deepStrictEqual = function deepStrictEqual(actual, expected, ...message),
// passing this?.[kOptions]?.skipPrototype to isDeepStrictEqual.
//
pub fn deep_strict_equal_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try require_two(rt, call_info);
    try ensure_comparison(rt, state);
    const actual = argument(call_info, 0);
    const expected = argument(call_info, 1);
    const skip = try options_member(rt, state, call_info.this, "skipPrototype");
    if (!try compare_deep(rt, state, "isDeepStrictEqual", &.{ actual, expected, skip })) {
        return fail_compare(rt, state, call_info, "deepStrictEqual", "deepStrictEqual");
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// function notDeepStrictEqual(actual, expected, ...message).
//
pub fn not_deep_strict_equal_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try require_two(rt, call_info);
    try ensure_comparison(rt, state);
    const actual = argument(call_info, 0);
    const expected = argument(call_info, 1);
    const skip = try options_member(rt, state, call_info.this, "skipPrototype");
    if (try compare_deep(rt, state, "isDeepStrictEqual", &.{ actual, expected, skip })) {
        return fail_compare(rt, state, call_info, "notDeepStrictEqual", "notDeepStrictEqual");
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assert.prototype.strictEqual = function strictEqual(actual, expected, ...message):
// ObjectIs(actual, expected).
//
pub fn strict_equal_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try require_two(rt, call_info);
    if (!conversions.same_value(rt, argument(call_info, 0), argument(call_info, 1))) {
        return fail_compare(rt, state, call_info, "strictEqual", "strictEqual");
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assert.prototype.notStrictEqual = function notStrictEqual(actual, expected, ...message).
//
pub fn not_strict_equal_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try require_two(rt, call_info);
    if (conversions.same_value(rt, argument(call_info, 0), argument(call_info, 1))) {
        return fail_compare(rt, state, call_info, "notStrictEqual", "notStrictEqual");
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assert.prototype.partialDeepStrictEqual = function partialDeepStrictEqual(actual,
// expected, ...message).
//
pub fn partial_deep_strict_equal_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try require_two(rt, call_info);
    try ensure_comparison(rt, state);
    const actual = argument(call_info, 0);
    const expected = argument(call_info, 1);
    if (!try compare_deep(rt, state, "isPartialStrictEqual", &.{ actual, expected })) {
        return fail_compare(
            rt,
            state,
            call_info,
            "partialDeepStrictEqual",
            "partialDeepStrictEqual",
        );
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// class Comparison: constructor(obj, keys, actual): copies each key obj has, taking actual's
// string where obj's value is a RegExp that matches it.
//
pub fn comparison_constructor(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call_info, "Comparison");
    const state = node_shared.state_of(call_info);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = try node_shared.prototype_from_new_target(rt, call_info, object_prototype);
    const this = object.create_object(rt, prototype);
    const obj = argument(call_info, 0);
    const keys = argument(call_info, 1);
    const actual = argument(call_info, 2);
    const record = try iteration.get_iterator(rt, keys, false);
    while (true) {
        const key = try iteration.step(rt, record);
        if (key == value_module.empty_value) {
            break;
        }
        comparison_key(rt, state, this, obj, key, actual) catch |thrown| {
            iteration.close_on_throw(rt, record);
            return thrown;
        };
    }
    return this;
}

//
// One key of the Comparison constructor's loop.
//
pub fn comparison_key(
    rt: *Runtime,
    state: Value,
    this: Value,
    obj: Value,
    key: Value,
    actual: Value,
) Thrown!void {
    if (try operators.has_property_operator(rt, try conversions.to_property_key(rt, key), obj)) {
        if (actual != undefined_value and
            typeof_string(try member(rt, actual, key)) and
            try is_reg_exp(rt, state, try member(rt, obj, key)) and
            try exec_matches(rt, try member(rt, obj, key), try member(rt, actual, key)))
        {
            try assign(rt, this, key, try member(rt, actual, key));
        } else {
            try assign(rt, this, key, try member(rt, obj, key));
        }
    }
}

//
// fn.name.
//
pub fn name_of(rt: *Runtime, fn_value: Value) Thrown!Value {
    return get(rt, fn_value, "name");
}

//
// new AssertionError(options).
//
pub fn new_assertion_error(rt: *Runtime, state: Value, options: Value) Thrown!Value {
    const assertion_error = try state_value(rt, state, "AssertionError");
    return function.construct(rt, assertion_error, &.{options}, assertion_error);
}

//
// function compareExceptionKey(actual, expected, key, message, keys, fn): throws when actual
// lacks the key or its value is not deep-strict-equal to expected's, with Comparison objects
// of both for a generated message. node calls it as a plain function, so its
// this?.[kOptions]?.diff reads undefined, and `this` is passed as undefined.
//
pub fn compare_exception_key(
    rt: *Runtime,
    state: Value,
    this: Value,
    actual: Value,
    expected: Value,
    key: Value,
    message: Value,
    keys: Value,
    fn_value: Value,
) Thrown!void {
    if (!try operators.has_property_operator(rt, try conversions.to_property_key(rt, key), actual) or
        !try compare_deep(rt, state, "isDeepStrictEqual", &.{
            try member(rt, actual, key),
            try member(rt, expected, key),
        }))
    {
        if (!conversions.to_boolean(message)) {
            // Create placeholder objects to create a nice output.
            const comparison = try state_value(rt, state, "Comparison");
            const a = try function.construct(rt, comparison, &.{ actual, keys }, comparison);
            const b = try function.construct(rt, comparison, &.{ expected, keys, actual }, comparison);

            const err = try new_assertion_error(rt, state, try object_literal(rt, &.{
                "actual",
                "expected",
                "operator",
                "stackStartFn",
                "diff",
            }, &.{
                a,
                b,
                text(rt, "deepStrictEqual"),
                fn_value,
                try options_member(rt, state, this, "diff"),
            }));
            try set(rt, err, "actual", actual);
            try set(rt, err, "expected", expected);
            try set(rt, err, "operator", try name_of(rt, fn_value));
            return runtime_state.throw_value(rt, err);
        }
        return inner_fail(rt, state, try fail_object(
            rt,
            actual,
            expected,
            array.create_array_from(rt, &.{message}),
            try name_of(rt, fn_value),
            fn_value,
            try options_member(rt, state, this, "diff"),
        ));
    }
}

//
// function expectedException(actual, expected, message, fn), called with this: checks a
// thrown value against a RegExp, a validation object, an Error class or a validation
// function, and throws an AssertionError when it does not match.
//
pub fn expected_exception(
    rt: *Runtime,
    state: Value,
    this: Value,
    actual: Value,
    expected: Value,
    message_argument: Value,
    fn_value: Value,
) Thrown!void {
    var message = message_argument;
    var generated_message = false;
    var throw_error = false;

    if (!typeof_function(expected)) {
        // Handle regular expressions.
        if (try is_reg_exp(rt, state, expected)) {
            const str = try node_shared.call_primordial(
                rt,
                &primitive.string_constructor,
                undefined_value,
                &.{actual},
            );
            if (try exec_matches(rt, expected, str)) {
                return;
            }

            if (!conversions.to_boolean(message)) {
                generated_message = true;
                message = try template(rt, &.{
                    .{ .literal = "The input did not match the regular expression " },
                    .{ .value = try inspect(rt, state, expected, null) },
                    .{ .literal = ". Input:\n\n" },
                    .{ .value = try inspect(rt, state, str, null) },
                    .{ .literal = "\n" },
                });
            }
            throw_error = true;
            // Handle primitives properly.
        } else if (!typeof_object(actual) or actual == null_value) {
            const err = try new_assertion_error(rt, state, try object_literal(rt, &.{
                "actual",
                "expected",
                "message",
                "operator",
                "stackStartFn",
                "diff",
            }, &.{
                actual,
                expected,
                message,
                text(rt, "deepStrictEqual"),
                fn_value,
                try options_member(rt, state, this, "diff"),
            }));
            try set(rt, err, "operator", try name_of(rt, fn_value));
            return runtime_state.throw_value(rt, err);
        } else {
            // Handle validation objects.
            const keys = try node_shared.call_primordial(
                rt,
                &object_builtins.keys,
                undefined_value,
                &.{expected},
            );
            // Special handle errors to make sure the name and the message are compared as
            // well.
            if (try operators.instance_of(rt, expected, error_constructor(rt))) {
                _ = try node_shared.call_primordial(rt, &array_methods.push, keys, &.{
                    text(rt, "name"),
                    text(rt, "message"),
                });
            } else if (operators.strictly_equal(rt, try length_of(rt, keys), number(0))) {
                return node_errors.throw_code(rt, "ERR_INVALID_ARG_VALUE", &.{
                    text(rt, "error"),
                    expected,
                    text(rt, "may not be an empty object"),
                });
            }
            try ensure_comparison(rt, state);
            const record = try iteration.get_iterator(rt, keys, false);
            while (true) {
                const key = try iteration.step(rt, record);
                if (key == value_module.empty_value) {
                    break;
                }
                expected_exception_key(
                    rt,
                    state,
                    actual,
                    expected,
                    key,
                    message,
                    keys,
                    fn_value,
                ) catch |thrown| {
                    iteration.close_on_throw(rt, record);
                    return thrown;
                };
            }
            return;
        }
        // Guard instanceof against arrow functions as they don't have a prototype.
        // Check for matching Error classes.
    } else if (try get(rt, expected, "prototype") != undefined_value and
        try operators.instance_of(rt, actual, expected))
    {
        return;
    } else if (conversions.to_boolean(try node_shared.call_primordial(
        rt,
        &object_builtins.is_prototype_of,
        error_constructor(rt),
        &.{expected},
    ))) {
        if (!conversions.to_boolean(message)) {
            generated_message = true;
            var built: Text = .{};
            defer built.deinit(rt);
            try built.literal(rt, "The error is expected to be an instance of \"");
            try built.substitute(rt, try get(rt, expected, "name"));
            try built.literal(rt, "\". Received ");
            if (try is_error(rt, state, actual)) {
                const constructor = try get(rt, actual, "constructor");
                var name = undefined_value;
                if (!value_module.is_nullish(constructor)) {
                    name = try get(rt, constructor, "name");
                }
                if (!conversions.to_boolean(name)) {
                    name = try get(rt, actual, "name");
                }
                if (operators.strictly_equal(rt, try get(rt, expected, "name"), name)) {
                    try built.literal(rt, "an error with identical name but a different prototype.");
                } else {
                    try built.literal(rt, "\"");
                    try built.substitute(rt, name);
                    try built.literal(rt, "\"");
                }
                if (conversions.to_boolean(try get(rt, actual, "message"))) {
                    try built.literal(rt, "\n\nError message:\n\n");
                    try built.substitute(rt, try get(rt, actual, "message"));
                }
            } else {
                try built.literal(rt, "\"");
                const options = try object_literal(rt, &.{"depth"}, &.{number(-1)});
                try built.substitute(rt, try inspect(rt, state, actual, options));
                try built.literal(rt, "\"");
            }
            message = built.to_value(rt);
        }
        throw_error = true;
    } else {
        // Check validation functions return value.
        const res = try function.call(rt, expected, object.create_plain_object(rt), &.{actual});
        if (res != value_module.true_value) {
            if (!conversions.to_boolean(message)) {
                generated_message = true;
                var name = text(rt, "");
                if (conversions.to_boolean(try get(rt, expected, "name"))) {
                    name = try template(rt, &.{
                        .{ .literal = "\"" },
                        .{ .value = try get(rt, expected, "name") },
                        .{ .literal = "\" " },
                    });
                }
                var built: Text = .{};
                defer built.deinit(rt);
                try built.literal(rt, "The ");
                try built.substitute(rt, name);
                try built.literal(rt, "validation function is expected to return");
                try built.literal(rt, " \"true\". Received ");
                try built.substitute(rt, try inspect(rt, state, res, null));

                if (try is_error(rt, state, actual)) {
                    try built.literal(rt, "\n\nCaught error:\n\n");
                    try built.substitute(rt, actual);
                }
                message = built.to_value(rt);
            }
            throw_error = true;
        }
    }

    if (throw_error) {
        const err = try new_assertion_error(rt, state, try object_literal(rt, &.{
            "actual",
            "expected",
            "message",
            "operator",
            "stackStartFn",
            "diff",
        }, &.{
            actual,
            expected,
            message,
            try name_of(rt, fn_value),
            fn_value,
            try options_member(rt, state, this, "diff"),
        }));
        try set(rt, err, "generatedMessage", value_module.from_boolean(generated_message));
        return runtime_state.throw_value(rt, err);
    }
}

//
// One key of expectedException's loop over a validation object's keys: skipped when
// actual's value is a string the expected RegExp matches, else compareExceptionKey.
//
pub fn expected_exception_key(
    rt: *Runtime,
    state: Value,
    actual: Value,
    expected: Value,
    key: Value,
    message: Value,
    keys: Value,
    fn_value: Value,
) Thrown!void {
    if (typeof_string(try member(rt, actual, key)) and
        try is_reg_exp(rt, state, try member(rt, expected, key)) and
        try exec_matches(rt, try member(rt, expected, key), try member(rt, actual, key)))
    {
        return;
    }
    try compare_exception_key(
        rt,
        state,
        undefined_value,
        actual,
        expected,
        key,
        message,
        keys,
        fn_value,
    );
}

//
// function getActual(fn): what fn throws, or NO_EXCEPTION_SENTINEL when it returns.
//
pub fn get_actual(rt: *Runtime, state: Value, fn_value: Value) Thrown!Value {
    _ = try call_state(rt, state, "validateFunction", &.{ fn_value, text(rt, "fn") });
    if (function.call(rt, fn_value, undefined_value, &.{})) |_| {} else |_| {
        return promise.take_exception(rt);
    }
    return state_value(rt, state, "NO_EXCEPTION_SENTINEL");
}

//
// function checkIsPromise(obj): a native promise, or an object with then and catch
// functions.
//
pub fn check_is_promise(rt: *Runtime, state: Value, obj: Value) Thrown!bool {
    // Accept native ES6 promises and promises that are implemented in a similar way. Do not
    // accept thenables that use a function as `obj` and that have no `catch` handler.
    if (conversions.to_boolean(try call_state(rt, state, "isPromise", &.{obj}))) {
        return true;
    }
    return obj != null_value and typeof_object(obj) and
        typeof_function(try get(rt, obj, "then")) and
        typeof_function(try get(rt, obj, "catch"));
}

//
// async function waitForActual(promiseFn): the rejection of the promise promiseFn returns or
// is, or NO_EXCEPTION_SENTINEL when it fulfills. Runs on a coroutine as an async function's
// body does.
//
pub fn wait_for_actual_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call_info.callee)[0];
    const promise_fn = argument(call_info, 0);
    var result_promise: Value = undefined;
    if (typeof_function(promise_fn)) {
        // Return a rejected promise if `promiseFn` throws synchronously.
        result_promise = try call(rt, promise_fn, &.{});
        // Fail in case no promise is returned.
        if (!try check_is_promise(rt, state, result_promise)) {
            return node_errors.throw_code(rt, "ERR_INVALID_RETURN_VALUE", &.{
                text(rt, "instance of Promise"),
                text(rt, "promiseFn"),
                result_promise,
            });
        }
    } else if (try check_is_promise(rt, state, promise_fn)) {
        result_promise = promise_fn;
    } else {
        const wanted = array.create_array_from(rt, &.{ text(rt, "Function"), text(rt, "Promise") });
        return node_errors.throw_code(rt, "ERR_INVALID_ARG_TYPE", &.{
            text(rt, "promiseFn"),
            wanted,
            promise_fn,
        });
    }

    if (async_function.await_value(rt, result_promise)) |_| {} else |_| {
        return promise.take_exception(rt);
    }
    return state_value(rt, state, "NO_EXCEPTION_SENTINEL");
}

//
// await waitForActual(promiseFn), from inside an async method's coroutine.
//
pub fn await_actual(rt: *Runtime, state: Value, promise_fn: Value) Thrown!Value {
    const wait = try state_value(rt, state, "waitForActual");
    const pending = try async_function.start_async_function(rt, wait, undefined_value, &.{promise_fn});
    return async_function.await_value(rt, pending);
}

//
// The error message tuple kinds of expectsError's argument check.
//
pub fn throw_error_arg_type(rt: *Runtime, error_value: Value) Thrown {
    const wanted = array.create_array_from(rt, &.{
        text(rt, "Object"),
        text(rt, "Error"),
        text(rt, "Function"),
        text(rt, "RegExp"),
    });
    return node_errors.throw_code(rt, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "error"), wanted, error_value });
}

//
// function expectsError(stackStartFn, actual, error, message): the check of throws and
// rejects. `argument_count` is arguments.length, which the call's spread of the method's
// rest arguments set. node calls it as a plain function, so its this is undefined.
//
pub fn expects_error(
    rt: *Runtime,
    state: Value,
    stack_start_fn: Value,
    actual: Value,
    error_argument: Value,
    message_argument: Value,
    argument_count: usize,
) Thrown!void {
    const this = undefined_value;
    var error_value = error_argument;
    var message = message_argument;
    if (typeof_string(error_value)) {
        if (argument_count == 4) {
            return throw_error_arg_type(rt, error_value);
        }
        if (typeof_object(actual) and actual != null_value) {
            if (operators.strictly_equal(rt, try get(rt, actual, "message"), error_value)) {
                return node_errors.throw_code(rt, "ERR_AMBIGUOUS_ARGUMENT", &.{
                    text(rt, "error/message"),
                    try template(rt, &.{
                        .{ .literal = "The error message \"" },
                        .{ .value = try get(rt, actual, "message") },
                        .{ .literal = "\" is identical to the message." },
                    }),
                });
            }
        } else if (operators.strictly_equal(rt, actual, error_value)) {
            return node_errors.throw_code(rt, "ERR_AMBIGUOUS_ARGUMENT", &.{
                text(rt, "error/message"),
                try template(rt, &.{
                    .{ .literal = "The error \"" },
                    .{ .value = actual },
                    .{ .literal = "\" is identical to the message." },
                }),
            });
        }
        message = error_value;
        error_value = undefined_value;
    } else if (!value_module.is_nullish(error_value) and
        !typeof_object(error_value) and
        !typeof_function(error_value))
    {
        return throw_error_arg_type(rt, error_value);
    }

    if (actual == try state_value(rt, state, "NO_EXCEPTION_SENTINEL")) {
        var details: Text = .{};
        defer details.deinit(rt);
        if (!value_module.is_nullish(error_value) and
            conversions.to_boolean(try get(rt, error_value, "name")))
        {
            try details.literal(rt, " (");
            try details.substitute(rt, try get(rt, error_value, "name"));
            try details.literal(rt, ")");
        }
        if (conversions.to_boolean(message)) {
            try details.literal(rt, ": ");
            try details.substitute(rt, message);
        } else {
            try details.literal(rt, ".");
        }
        const rejects = try get(rt, try get(rt, try state_value(rt, state, "Assert"), "prototype"), "rejects");
        const fn_type = if (stack_start_fn == rejects) "rejection" else "exception";
        var missing: Text = .{};
        defer missing.deinit(rt);
        try missing.literal(rt, "Missing expected ");
        try missing.literal(rt, fn_type);
        try missing.append_text(rt, &details);
        const name = try name_of(rt, stack_start_fn);
        return inner_fail(rt, state, try object_literal(rt, &.{
            "actual",
            "expected",
            "operator",
            "message",
            "stackStartFn",
            "diff",
        }, &.{
            undefined_value,
            error_value,
            name,
            array.create_array_from(rt, &.{missing.to_value(rt)}),
            stack_start_fn,
            try options_member(rt, state, this, "diff"),
        }));
    }

    if (!conversions.to_boolean(error_value)) {
        return;
    }

    try expected_exception(rt, state, this, actual, error_value, message, stack_start_fn);
}

//
// function hasMatchingError(actual, expected): whether a thrown value matches a RegExp, an
// Error class or a validation function, for doesNotThrow and doesNotReject.
//
pub fn has_matching_error(rt: *Runtime, state: Value, actual: Value, expected: Value) Thrown!bool {
    if (!typeof_function(expected)) {
        if (try is_reg_exp(rt, state, expected)) {
            const str = try node_shared.call_primordial(
                rt,
                &primitive.string_constructor,
                undefined_value,
                &.{actual},
            );
            return exec_matches(rt, expected, str);
        }
        const wanted = array.create_array_from(rt, &.{ text(rt, "Function"), text(rt, "RegExp") });
        return node_errors.throw_code(rt, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "expected"), wanted, expected });
    }
    // Guard instanceof against arrow functions as they don't have a prototype.
    if (try get(rt, expected, "prototype") != undefined_value and
        try operators.instance_of(rt, actual, expected))
    {
        return true;
    }
    if (conversions.to_boolean(try node_shared.call_primordial(
        rt,
        &object_builtins.is_prototype_of,
        error_constructor(rt),
        &.{expected},
    ))) {
        return false;
    }
    const result = try function.call(rt, expected, object.create_plain_object(rt), &.{actual});
    return result == value_module.true_value;
}

//
// function expectsNoError(stackStartFn, actual, error, message): the check of doesNotThrow
// and doesNotReject, which throws actual again when it does not match. node calls it as a
// plain function, so its this is undefined.
//
pub fn expects_no_error(
    rt: *Runtime,
    state: Value,
    stack_start_fn: Value,
    actual: Value,
    error_argument: Value,
    message_argument: Value,
) Thrown!void {
    const this = undefined_value;
    if (actual == try state_value(rt, state, "NO_EXCEPTION_SENTINEL")) {
        return;
    }

    var error_value = error_argument;
    var message = message_argument;
    if (typeof_string(error_value)) {
        message = error_value;
        error_value = undefined_value;
    }

    if (!conversions.to_boolean(error_value) or
        try has_matching_error(rt, state, actual, error_value))
    {
        const details = if (conversions.to_boolean(message))
            try template(rt, &.{ .{ .literal = ": " }, .{ .value = message } })
        else
            text(rt, ".");
        const does_not_reject = try get(
            rt,
            try get(rt, try state_value(rt, state, "Assert"), "prototype"),
            "doesNotReject",
        );
        const fn_type = if (stack_start_fn == does_not_reject) "rejection" else "exception";
        var actual_message = undefined_value;
        if (!value_module.is_nullish(actual)) {
            actual_message = try get(rt, actual, "message");
        }
        var unwanted: Text = .{};
        defer unwanted.deinit(rt);
        try unwanted.literal(rt, "Got unwanted ");
        try unwanted.literal(rt, fn_type);
        try unwanted.substitute(rt, details);
        try unwanted.literal(rt, "\n");
        try unwanted.literal(rt, "Actual message: \"");
        try unwanted.substitute(rt, actual_message);
        try unwanted.literal(rt, "\"");
        const name = try name_of(rt, stack_start_fn);
        return inner_fail(rt, state, try object_literal(rt, &.{
            "actual",
            "expected",
            "operator",
            "message",
            "stackStartFn",
            "diff",
        }, &.{
            actual,
            error_value,
            name,
            array.create_array_from(rt, &.{unwanted.to_value(rt)}),
            stack_start_fn,
            try options_member(rt, state, this, "diff"),
        }));
    }
    return runtime_state.throw_value(rt, actual);
}

//
// The error and message arguments of a spread `...args` after the method's first argument:
// args[0] and args[1], and the argument count expectsError sees, 2 + args.length.
//
pub const SpreadArguments = struct {
    //
    // args[0], the error argument.
    //
    error_value: Value,

    //
    // args[1], the message argument.
    //
    message: Value,

    //
    // arguments.length of the call to expectsError or expectsNoError.
    //
    count: usize,
};

//
// Reads the rest arguments of throws, rejects, doesNotThrow and doesNotReject as the spread
// into expectsError passes them on.
//
pub fn spread_arguments(call_info: *const NativeCall) SpreadArguments {
    var rest_count: usize = 0;
    if (call_info.arguments.len > 1) {
        rest_count = call_info.arguments.len - 1;
    }
    return .{
        .error_value = argument(call_info, 1),
        .message = argument(call_info, 2),
        .count = 2 + rest_count,
    };
}

//
// Assert.prototype.throws = function throws(promiseFn, ...args):
// expectsError(throws, getActual(promiseFn), ...args).
//
pub fn throws_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    const throws = try state_value(rt, state, "throws");
    const actual = try get_actual(rt, state, argument(call_info, 0));
    const spread = spread_arguments(call_info);
    try expects_error(rt, state, throws, actual, spread.error_value, spread.message, spread.count);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assert.prototype.rejects = async function rejects(promiseFn, ...args): starts the body on a
// coroutine and returns its promise.
//
pub fn rejects_outer_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return start_async(rt, call_info);
}

//
// The body of rejects: expectsError(rejects, await waitForActual(promiseFn), ...args).
//
pub fn rejects_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call_info.callee)[0];
    const rejects = try state_value(rt, state, "rejects");
    const actual = try await_actual(rt, state, argument(call_info, 0));
    const spread = spread_arguments(call_info);
    try expects_error(rt, state, rejects, actual, spread.error_value, spread.message, spread.count);
    return undefined_value;
}

//
// Assert.prototype.doesNotThrow = function doesNotThrow(fn, ...args):
// expectsNoError(doesNotThrow, getActual(fn), ...args).
//
pub fn does_not_throw_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    const does_not_throw = try state_value(rt, state, "doesNotThrow");
    const actual = try get_actual(rt, state, argument(call_info, 0));
    const spread = spread_arguments(call_info);
    try expects_no_error(rt, state, does_not_throw, actual, spread.error_value, spread.message);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assert.prototype.doesNotReject = async function doesNotReject(fn, ...args).
//
pub fn does_not_reject_outer_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return start_async(rt, call_info);
}

//
// The body of doesNotReject: expectsNoError(doesNotReject, await waitForActual(fn), ...args).
//
pub fn does_not_reject_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call_info.callee)[0];
    const does_not_reject = try state_value(rt, state, "doesNotReject");
    const actual = try await_actual(rt, state, argument(call_info, 0));
    const spread = spread_arguments(call_info);
    try expects_no_error(rt, state, does_not_reject, actual, spread.error_value, spread.message);
    return undefined_value;
}

//
// Assert.prototype.ifError = function ifError(err): throws an AssertionError for a value that
// is not null or undefined, with the original error's frames joined to the new error's.
//
pub fn if_error_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    const err = argument(call_info, 0);
    if (!value_module.is_nullish(err)) {
        var message: Text = .{};
        defer message.deinit(rt);
        try message.literal(rt, "ifError got unwanted exception: ");
        if (typeof_object(err) and typeof_string(try get(rt, err, "message"))) {
            if (operators.strictly_equal(rt, try length_of(rt, try get(rt, err, "message")), number(0)) and
                conversions.to_boolean(try get(rt, err, "constructor")))
            {
                try message.substitute(rt, try get(rt, try get(rt, err, "constructor"), "name"));
            } else {
                try message.substitute(rt, try get(rt, err, "message"));
            }
        } else {
            try message.substitute(rt, try inspect(rt, state, err, null));
        }

        const new_err = try new_assertion_error(rt, state, try object_literal(rt, &.{
            "actual",
            "expected",
            "operator",
            "message",
            "stackStartFn",
            "diff",
        }, &.{
            err,
            null_value,
            text(rt, "ifError"),
            message.to_value(rt),
            try state_value(rt, state, "ifError"),
            try options_member(rt, state, call_info.this, "diff"),
        }));

        // Make sure we actually have a stack trace!
        const orig_stack = try get(rt, err, "stack");

        if (typeof_string(orig_stack)) {
            try join_frames(rt, new_err, orig_stack);
        }

        return runtime_state.throw_value(rt, new_err);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// The stack splice of ifError: removes from the new error's frames those that the original
// error's frames repeat, and puts the original frames after them.
//
pub fn join_frames(rt: *Runtime, new_err: Value, orig_stack: Value) Thrown!void {
    // This will remove any duplicated frames from the error frames taken from within
    // `ifError` and add the original error frames to the newly created ones.
    const orig_stack_start = try node_shared.call_primordial(
        rt,
        &string_methods.index_of,
        orig_stack,
        &.{text(rt, "\n    at")},
    );
    if (!operators.strictly_equal(rt, orig_stack_start, number(-1))) {
        const start = value_module.to_number_unchecked(orig_stack_start) + 1;
        const original_frames = try split(rt, try slice_string(rt, orig_stack, start, null), "\n", null);
        // Filter all frames existing in err.stack.
        var new_frames = try split(rt, try get(rt, new_err, "stack"), "\n", null);
        const record = try iteration.get_iterator(rt, original_frames, false);
        while (true) {
            const err_frame = try iteration.step(rt, record);
            if (err_frame == value_module.empty_value) {
                break;
            }
            // Find the first occurrence of the frame.
            const pos = node_shared.call_primordial(
                rt,
                &array_methods.index_of,
                new_frames,
                &.{err_frame},
            ) catch |thrown| {
                iteration.close_on_throw(rt, record);
                return thrown;
            };
            if (!operators.strictly_equal(rt, pos, number(-1))) {
                // Only keep new frames.
                new_frames = node_shared.call_primordial(
                    rt,
                    &array_methods.slice,
                    new_frames,
                    &.{ number(0), pos },
                ) catch |thrown| {
                    iteration.close_on_throw(rt, record);
                    return thrown;
                };
                iteration.close_on_throw(rt, record);
                break;
            }
        }
        const stack_start = try join(rt, new_frames, "\n");
        const stack_end = try join(rt, original_frames, "\n");
        try set(rt, new_err, "stack", try template(rt, &.{
            .{ .value = stack_start },
            .{ .literal = "\n" },
            .{ .value = stack_end },
        }));
    }
}

//
// function internalMatch(string, regexp, message, fn): the check of match and doesNotMatch.
// node calls it as a plain function, so its this?.[kOptions]?.diff reads undefined.
//
pub fn internal_match(
    rt: *Runtime,
    state: Value,
    string_value: Value,
    pattern: Value,
    message: Value,
    fn_value: Value,
) Thrown!void {
    const this = undefined_value;
    if (!try is_reg_exp(rt, state, pattern)) {
        return node_errors.throw_code(rt, "ERR_INVALID_ARG_TYPE", &.{
            text(rt, "regexp"),
            text(rt, "RegExp"),
            pattern,
        });
    }
    const match_method = try get(rt, try get(rt, try state_value(rt, state, "Assert"), "prototype"), "match");
    const match = fn_value == match_method;
    if (!typeof_string(string_value) or
        (try exec_matches(rt, pattern, string_value)) != match)
    {
        const generated_message = operators.strictly_equal(rt, try length_of(rt, message), number(0));

        // message[0] ||= ...
        if (!conversions.to_boolean(try member(rt, message, number(0)))) {
            var built: Text = .{};
            defer built.deinit(rt);
            if (!typeof_string(string_value)) {
                try built.literal(rt, "The \"string\" argument must be of type string. Received type ");
                try built.literal(rt, typeof_name(string_value));
                try built.literal(rt, " (");
                try built.substitute(rt, try inspect(rt, state, string_value, null));
                try built.literal(rt, ")");
            } else {
                if (match) {
                    try built.literal(rt, "The input did not match the regular expression ");
                } else {
                    try built.literal(rt, "The input was expected to not match the regular expression ");
                }
                try built.substitute(rt, try inspect(rt, state, pattern, null));
                try built.literal(rt, ". Input:\n\n");
                try built.substitute(rt, try inspect(rt, state, string_value, null));
                try built.literal(rt, "\n");
            }
            try assign(rt, message, number(0), built.to_value(rt));
        }
        return inner_fail(rt, state, try object_literal(rt, &.{
            "actual",
            "expected",
            "message",
            "operator",
            "stackStartFn",
            "diff",
            "generatedMessage",
        }, &.{
            string_value,
            pattern,
            message,
            try name_of(rt, fn_value),
            fn_value,
            try options_member(rt, state, this, "diff"),
            value_module.from_boolean(generated_message),
        }));
    }
}

//
// typeof value, for a value that is not a string.
//
pub fn typeof_name(value: Value) []const u8 {
    if (value == undefined_value) {
        return "undefined";
    }
    if (value == null_value) {
        return "object";
    }
    if (value_module.is_boolean(value)) {
        return "boolean";
    }
    if (value_module.is_number(value)) {
        return "number";
    }
    if (value_module.is_bigint(value)) {
        return "bigint";
    }
    if (value_module.is_symbol(value)) {
        return "symbol";
    }
    if (value_module.is_string(value)) {
        return "string";
    }
    if (object.is_callable(value)) {
        return "function";
    }
    return "object";
}

//
// Assert.prototype.match = function match(string, regexp, ...message).
//
pub fn match_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try internal_match(
        rt,
        state,
        argument(call_info, 0),
        argument(call_info, 1),
        rest_of(rt, call_info, 2),
        try state_value(rt, state, "match"),
    );
    return node_shared.finish_construct(made, undefined_value);
}

//
// Assert.prototype.doesNotMatch = function doesNotMatch(string, regexp, ...message).
//
pub fn does_not_match_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call_info);
    const state = node_shared.state_of(call_info);
    try internal_match(
        rt,
        state,
        argument(call_info, 0),
        argument(call_info, 1),
        rest_of(rt, call_info, 2),
        try state_value(rt, state, "doesNotMatch"),
    );
    return node_shared.finish_construct(made, undefined_value);
}

test {
    _ = @import("node-assert.test.zig");
}
