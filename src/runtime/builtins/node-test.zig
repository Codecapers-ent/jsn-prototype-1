//
// Implements node:test in Zig, following lib/test.js and lib/internal/test_runner/
// from Node.js v26.15.0: test, it, describe and suite registration with hooks, the
// TestContext given to each test, the mock and snapshot objects, the assert object
// with register, run, and the spec, tap, dot and junit reporters. Tests registered
// at the top level run after the program's own code, in registration order, and a
// failure sets the process exit code to 1, as node does. Departures forced by jsn
// are noted where they happen and in docs/test.md: a compiled program holds no
// source file or line for a test, and run() cannot run test files, because the
// generated binary holds no compiler and runs no code from a string.
// node-modules.zig evaluates the module by calling evaluate_test here.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const promise_module = @import("../promise.zig");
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
// The names node:test exports, in the order the default export holds them, after
// the default export itself.
//
pub const export_names = [_][]const u8{
    "expectFailure", "skip",   "todo",     "only",   "after",  "afterEach",
    "before",        "beforeEach", "describe", "getTestContext", "it", "run",
    "suite",         "test",   "mock",     "snapshot", "assert",
};

//
// Fills node:test's exports: the test function as the default export, holding every
// other export as a property in node's order, and each as a named export. The
// dependencies are node:internal/errors, node:assert/strict (the assert object
// t.assert builds on), node:internal/globals/process, node:util (inspect, for
// snapshot serialising), node:fs (snapshot files), node:stream (the TestsStream
// run gives), node:async_hooks (the AsyncLocalStorage tracking the current suite
// and context) and node:os (the junit hostname), in that order.
//
pub fn evaluate_test(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "ERR_INVALID_STATE",
        "ERR_INVALID_THIS",     "ERR_OUT_OF_RANGE",     "validateAbortSignal",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    const strict_assert = try node_modules.dependency_export(rt, index, 1, "default");
    node_shared.state_set(rt, state, "strictAssert", strict_assert);
    const process = try node_modules.dependency_export(rt, index, 2, "default");
    node_shared.state_set(rt, state, "process", process);
    const inspect = try node_modules.dependency_export(rt, index, 3, "inspect");
    node_shared.state_set(rt, state, "inspect", inspect);
    const fs = try node_modules.dependency_export(rt, index, 4, "default");
    node_shared.state_set(rt, state, "fs", fs);
    const readable = try node_modules.dependency_export(rt, index, 5, "Readable");
    node_shared.state_set(rt, state, "Readable", readable);
    const storage = try node_modules.dependency_export(
        rt,
        index,
        6,
        "AsyncLocalStorage",
    );
    node_shared.state_set(rt, state, "AsyncLocalStorage", storage);
    const os = try node_modules.dependency_export(rt, index, 7, "default");
    node_shared.state_set(rt, state, "os", os);
    try create_test_module(rt, state);
    const test_function = try node_shared.state_get(rt, state, "test");
    try node_modules.set_export(rt, index, "default", test_function);
    for (export_names) |name| {
        const value = try node_shared.property(rt, test_function, name);
        try node_modules.set_export(rt, index, name, value);
    }
    assert(value_module.is_object(test_function));
}

//
// Makes the test function and everything it holds, the root suite the top-level
// tests register into, and the mock, snapshot and assert objects, keeping them in
// the shared state.
//
pub fn create_test_module(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, "nextId", value_module.from_number(1));
    const root = try make_record(rt, state, "suite", text(rt, ""), undefined_value);
    node_shared.state_set(rt, state, "root", root);
    node_shared.state_set(rt, state, "currentSuite", root);
    node_shared.state_set(rt, state, "currentContext", undefined_value);
    node_shared.state_set(rt, state, "started", value_module.false_value);
    node_shared.state_set(rt, state, "finished", value_module.false_value);
    node_shared.state_set(rt, state, "mockRestores", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "assertRegistry", object.create_plain_object(rt));
    node_shared.state_set(rt, state, "contextAsserts", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "snapshotSerializers", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "resolveSnapshotPath", undefined_value);
    node_shared.state_set(rt, state, "snapshotCounts", object.create_plain_object(rt));
    node_shared.state_set(rt, state, "contextStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "mockStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "timerStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "runStartedAt", value_module.from_number(now_ms(rt)));
    node_shared.state_set(rt, state, "reporterQueue", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "reporterScheduled", value_module.false_value);
    node_shared.state_set(rt, state, "rootBeforePending", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "rootBeforeError", undefined_value);
    node_shared.state_set(rt, state, "lateAfterHooks", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "hasFailure", value_module.false_value);
    node_shared.state_set(rt, state, "summaryQueued", value_module.false_value);
    node_shared.state_set(rt, state, "tagsWarned", value_module.false_value);
    const storage_class = try node_shared.state_get(rt, state, "AsyncLocalStorage");
    if (storage_class != undefined_value) {
        const storage = try function.construct(
            rt,
            storage_class,
            &.{},
            storage_class,
        );
        node_shared.state_set(rt, state, "asyncStorage", storage);
    } else {
        node_shared.state_set(rt, state, "asyncStorage", undefined_value);
    }
    const test_function = make_closure(rt, test_body, "test", 3, state);
    node_shared.state_set(rt, state, "test", test_function);
    const describe = make_closure(rt, describe_body, "test", 3, state);
    const variants = [_][]const u8{ "expectFailure", "skip", "todo", "only" };
    for (variants) |variant| {
        const made = make_variant(rt, state, variant, false);
        define_enumerable(rt, test_function, variant, made);
    }
    const hooks = [_][]const u8{ "after", "afterEach", "before", "beforeEach" };
    for (hooks) |name| {
        const made = make_hook_function(rt, state, name);
        define_enumerable(rt, test_function, name, made);
    }
    define_enumerable(rt, test_function, "describe", describe);
    const get_context = node_shared.make_plain_function(
        rt,
        get_test_context_body,
        "getTestContext",
        0,
        state,
    );
    define_enumerable(rt, test_function, "getTestContext", get_context);
    define_enumerable(rt, test_function, "it", test_function);
    const run_function = node_shared.make_plain_function(rt, run_body, "run", 0, state);
    define_enumerable(rt, test_function, "run", run_function);
    define_enumerable(rt, test_function, "suite", describe);
    define_enumerable(rt, test_function, "test", test_function);
    for (variants) |variant| {
        const made = make_variant(rt, state, variant, true);
        define_enumerable(rt, describe, variant, made);
    }
    const mock = try create_mock(rt, state);
    node_shared.state_set(rt, state, "mock", mock);
    const snapshot = create_snapshot(rt, state);
    node_shared.state_set(rt, state, "snapshot", snapshot);
    const assert_object = create_assert_object(rt, state);
    node_shared.state_set(rt, state, "assertObject", assert_object);
    define_module_getter(rt, state, test_function, "mock");
    define_module_getter(rt, state, test_function, "snapshot");
    define_module_getter(rt, state, test_function, "assert");
    assert(value_module.is_object(describe));
    assert(value_module.is_object(test_function));
}

//
// Defines one of the test function's mock, snapshot and assert getters, which
// node defines as enumerable, configurable accessors whose getter is named
// "get" and gives the object the state holds.
//
pub fn define_module_getter(
    rt: *Runtime,
    state: Value,
    target: Value,
    name: []const u8,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const holder = object.create_plain_object(rt);
    node_shared.state_set(rt, holder, "state", state);
    node_shared.state_set(rt, holder, "name", text(rt, name));
    const getter = make_closure(rt, module_getter_body, "get", 0, holder);
    const attributes = attribute.enumerable | attribute.configurable;
    object.define_accessor_with_attributes(
        rt,
        target,
        define.key_of(rt, name),
        getter,
        undefined_value,
        attributes,
    );
    assert(value_module.is_object(getter));
}

//
// One of the test function's mock, snapshot and assert getters.
//
pub fn module_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const name_value = try field(rt, holder, "name");
    const name = try string_bytes(rt, name_value);
    defer free_bytes(rt, name);
    if (std.mem.eql(u8, name, "assert")) {
        return node_shared.state_get(rt, state, "assertObject");
    }
    return node_shared.state_get(rt, state, name);
}

//
// Returns a string value for ASCII text.
//
pub fn text(rt: *Runtime, bytes: []const u8) Value {
    for (bytes) |byte| {
        if (byte >= 128) {
            return string.string_from_wtf8(rt, bytes);
        }
    }
    return node_shared.text_value(rt, bytes);
}

//
// Returns a number as JavaScript prints it, for reporter durations.
//
pub fn number_text(rt: *Runtime, number: f64) Thrown!Value {
    const string_global = try node_shared.read_global(rt, "String");
    const made = try function.call_function(
        rt,
        string_global,
        undefined_value,
        &.{value_module.from_number(number)},
    );
    assert(value_module.is_string(made));
    return made;
}

//
// Defines an enumerable, writable, configurable data property, as an object literal
// in node's JavaScript did.
//
pub fn define_enumerable(rt: *Runtime, target: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    node_shared.define_data(rt, target, name, value, attribute.default_data);
}

//
// Reads a field of a record or state object.
//
pub fn field(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    return node_shared.property(rt, target, name);
}

//
// Writes a field of a record or state object.
//
pub fn set_field(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    try node_shared.set_property(rt, target, name, value);
}

//
// Returns whether a field holds a truthy value.
//
pub fn field_is_true(rt: *Runtime, target: Value, name: []const u8) Thrown!bool {
    const value = try field(rt, target, name);
    return conversions.to_boolean(value);
}

//
// Makes one test or suite record: the fields node's Test and Suite classes keep,
// held in a plain object the runner reads and writes. `kind` is "test" or "suite".
//
pub fn make_record(
    rt: *Runtime,
    state: Value,
    kind: []const u8,
    name: Value,
    parent: Value,
) Thrown!Value {
    assert(kind.len > 0);
    assert(value_module.is_string(name));
    const record = object.create_plain_object(rt);
    const id = try node_shared.state_get(rt, state, "nextId");
    try node_shared.set_property(
        rt,
        state,
        "nextId",
        value_module.from_number(value_module.to_number_unchecked(id) + 1),
    );
    try set_field(rt, record, "id", id);
    try set_field(rt, record, "kind", text(rt, kind));
    try set_field(rt, record, "name", name);
    try set_field(rt, record, "parent", parent);
    try set_field(rt, record, "fn", undefined_value);
    try set_field(rt, record, "options", object.create_plain_object(rt));
    try set_field(rt, record, "children", node_shared.make_array(rt));
    try set_field(rt, record, "diagnostics", node_shared.make_array(rt));
    try set_field(rt, record, "status", text(rt, "pending"));
    try set_field(rt, record, "error", undefined_value);
    try set_field(rt, record, "durationMs", value_module.from_number(0));
    try set_field(rt, record, "startMs", undefined_value);
    try set_field(rt, record, "context", undefined_value);
    try set_field(rt, record, "planExpected", undefined_value);
    try set_field(rt, record, "planCount", value_module.from_number(0));
    try set_field(rt, record, "skipMessage", undefined_value);
    try set_field(rt, record, "todoMessage", undefined_value);
    try set_field(rt, record, "only", value_module.false_value);
    try set_field(rt, record, "expectFailure", value_module.false_value);
    try set_field(rt, record, "isSkip", value_module.false_value);
    try set_field(rt, record, "isTodo", value_module.false_value);
    try set_field(rt, record, "runOnly", value_module.false_value);
    try set_field(rt, record, "tags", node_shared.make_array(rt));
    try set_field(rt, record, "timeout", undefined_value);
    try set_field(rt, record, "concurrency", undefined_value);
    try set_field(rt, record, "signal", undefined_value);
    try set_field(rt, record, "attempt", value_module.from_number(0));
    try set_field(rt, record, "snapshotCount", value_module.from_number(0));
    try set_field(rt, record, "resolvePromise", undefined_value);
    try set_field(rt, record, "finished", value_module.false_value);
    try set_field(rt, record, "started", value_module.false_value);
    try set_field(rt, record, "childFailed", value_module.false_value);
    try set_field(rt, record, "todoFailed", value_module.false_value);
    try set_field(rt, record, "buildPromise", undefined_value);
    try set_field(rt, record, "lateError", undefined_value);
    const hook_names = [_][]const u8{ "before", "after", "beforeEach", "afterEach" };
    for (hook_names) |hook_name| {
        try set_field(rt, record, hook_name, node_shared.make_array(rt));
    }
    assert(value_module.is_object(record));
    return record;
}

//
// Returns whether a record field holds the text `expected`.
//
pub fn field_equals(
    rt: *Runtime,
    record: Value,
    name: []const u8,
    expected: []const u8,
) Thrown!bool {
    assert(name.len > 0);
    const value = try field(rt, record, name);
    if (!value_module.is_string(value)) {
        return false;
    }
    const bytes = try string_bytes(rt, value);
    defer free_bytes(rt, bytes);
    return std.mem.eql(u8, bytes, expected);
}

//
// Returns a record's status text as a slice the caller frees.
//
pub fn status_bytes(rt: *Runtime, record: Value) Thrown![]u8 {
    const status = try field(rt, record, "status");
    assert(value_module.is_string(status));
    return string_bytes(rt, status);
}

//
// Sets a record's status text.
//
pub fn set_status(rt: *Runtime, record: Value, status: []const u8) Thrown!void {
    assert(status.len > 0);
    try set_field(rt, record, "status", text(rt, status));
    assert(try field_equals(rt, record, "status", status));
}

//
// Parses the arguments of test, it, describe and suite as node's parseTestArgs in
// lib/internal/test_runner/test.js does: (name, options, fn) in the forms node
// accepts, with values of other types in those places left out, and the name
// defaulting to the function's name or "<anonymous>". Returns an object holding
// name, options and fn.
//
pub fn parse_test_args(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(state));
    const parsed = object.create_plain_object(rt);
    var name = undefined_value;
    var options = undefined_value;
    var test_function = undefined_value;
    const first = argument(call, 0);
    if (value_module.is_string(first)) {
        name = first;
    } else if (node_shared.is_function_value(rt, first)) {
        test_function = first;
    } else if (node_shared.is_object_value(first)) {
        options = first;
    }
    const second = argument(call, 1);
    if (test_function == undefined_value and node_shared.is_function_value(rt, second)) {
        test_function = second;
    } else if (options == undefined_value and node_shared.is_object_value(second)) {
        options = second;
    }
    const third = argument(call, 2);
    if (test_function == undefined_value and node_shared.is_function_value(rt, third)) {
        test_function = third;
    }
    if (name == undefined_value) {
        if (test_function != undefined_value) {
            const function_name = try field(rt, test_function, "name");
            if (value_module.is_string(function_name)) {
                const length = try string_length(rt, function_name);
                if (length > 0) {
                    name = function_name;
                }
            }
        }
        if (name == undefined_value) {
            name = text(rt, "<anonymous>");
        }
    }
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    try validate_options(rt, state, options, false);
    try set_field(rt, parsed, "name", name);
    try set_field(rt, parsed, "options", options);
    try set_field(rt, parsed, "fn", test_function);
    assert(value_module.is_object(parsed));
    return parsed;
}

//
// Returns the length of a string value in code units.
//
pub fn string_length(rt: *Runtime, value: Value) Thrown!u64 {
    assert(value_module.is_string(value));
    const length = try field(rt, value, "length");
    assert(value_module.is_number(length));
    return @intFromFloat(value_module.to_number_unchecked(length));
}

//
// Validates an options object as node's Test and TestHook constructors do:
// timeout is a number from 0 to 2147483647 or Infinity, concurrency (for a
// test or suite) is a boolean or an integer from 1 to 4294967295, signal is an
// AbortSignal, and tags (for a test or suite) is an array of strings, whose
// first use writes node's experimental warning.
//
pub fn validate_options(
    rt: *Runtime,
    state: Value,
    options: Value,
    is_hook: bool,
) Thrown!void {
    assert(value_module.is_object(options));
    assert(value_module.is_object(state));
    const timeout = try field(rt, options, "timeout");
    if (timeout != undefined_value) {
        try validate_timeout(rt, state, "options.timeout", timeout);
    }
    if (!is_hook) {
        const concurrency = try field(rt, options, "concurrency");
        if (concurrency != undefined_value) {
            try validate_concurrency(rt, state, "options.concurrency", concurrency);
        }
        const tags = try field(rt, options, "tags");
        if (tags != undefined_value) {
            try validate_tags(rt, state, tags);
        }
    }
    const signal = try field(rt, options, "signal");
    if (signal != undefined_value) {
        const validate = try node_shared.state_get(rt, state, "validateAbortSignal");
        _ = try function.call_function(
            rt,
            validate,
            undefined_value,
            &.{ signal, text(rt, "options.signal") },
        );
    }
}

//
// Validates a timeout value under the name `name`.
//
pub fn validate_timeout(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    timeout: Value,
) Thrown!void {
    assert(name.len > 0);
    if (!value_module.is_number(timeout)) {
        return throw_invalid_arg_type(rt, state, name, "number", timeout);
    }
    const number = value_module.to_number_unchecked(timeout);
    if (number == std.math.inf(f64)) {
        return;
    }
    if (!(number >= 0 and number <= 2147483647)) {
        return throw_out_of_range(
            rt,
            state,
            name,
            ">= 0 && <= 2147483647",
            timeout,
        );
    }
    assert(number >= 0);
}

//
// Validates a concurrency value under the name `name`.
//
pub fn validate_concurrency(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    concurrency: Value,
) Thrown!void {
    assert(name.len > 0);
    if (value_module.is_boolean(concurrency)) {
        return;
    }
    if (!value_module.is_number(concurrency)) {
        const expected = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, expected, text(rt, "boolean"));
        _ = try node_shared.array_push(rt, expected, text(rt, "number"));
        return throw_invalid_arg_type_value(rt, state, name, expected, concurrency);
    }
    const number = value_module.to_number_unchecked(concurrency);
    if (number != @trunc(number)) {
        return throw_out_of_range(rt, state, name, "an integer", concurrency);
    }
    if (!(number >= 1 and number <= 4294967295)) {
        return throw_out_of_range(
            rt,
            state,
            name,
            ">= 1 && <= 4294967295",
            concurrency,
        );
    }
    assert(number >= 1);
}

//
// Validates the tags option and writes node's experimental warning once.
//
pub fn validate_tags(rt: *Runtime, state: Value, tags: Value) Thrown!void {
    assert(value_module.is_object(state));
    const array_global = try node_shared.read_global(rt, "Array");
    const is_array = try node_shared.call_method(rt, array_global, "isArray", &.{tags});
    if (!conversions.to_boolean(is_array)) {
        return throw_invalid_arg_type(rt, state, "options.tags", "Array", tags);
    }
    const length = try node_shared.array_length(rt, tags);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const tag = try node_shared.array_at(rt, tags, index);
        if (!value_module.is_string(tag)) {
            const printed = std.fmt.allocPrint(
                runtime_state.system_allocator(rt),
                "options.tags[{d}]",
                .{index},
            ) catch unreachable;
            defer runtime_state.system_allocator(rt).free(printed);
            return throw_invalid_arg_type(rt, state, printed, "string", tag);
        }
    }
    const warned = try node_shared.state_get(rt, state, "tagsWarned");
    if (!conversions.to_boolean(warned)) {
        node_shared.state_set(rt, state, "tagsWarned", value_module.true_value);
        const process = try node_shared.state_get(rt, state, "process");
        const message = text(
            rt,
            "Test tags is an experimental feature and might change at any time",
        );
        _ = try node_shared.call_method(
            rt,
            process,
            "emitWarning",
            &.{ message, text(rt, "ExperimentalWarning") },
        );
    }
    assert(value_module.is_object(tags));
}

//
// Throws ERR_INVALID_ARG_TYPE for `name`, which must be of type `expected`.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: []const u8,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(expected.len > 0);
    return throw_invalid_arg_type_value(rt, state, name, text(rt, expected), received);
}

//
// Throws ERR_INVALID_ARG_TYPE for `name` with the expected type or types held
// in the value `expected`, a string or an array of strings.
//
pub fn throw_invalid_arg_type_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: Value,
    received: Value,
) Thrown {
    assert(name.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    return node_shared.throw_node_error(rt, constructor, &.{
        text(rt, name),
        expected,
        received,
    });
}

//
// Throws ERR_OUT_OF_RANGE for `name`, which must be in the range `range`.
//
pub fn throw_out_of_range(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    range: []const u8,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(range.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
    return node_shared.throw_node_error(rt, constructor, &.{
        text(rt, name),
        text(rt, range),
        received,
    });
}

//
// Throws ERR_INVALID_ARG_VALUE for `name` with node's message text.
//
pub fn throw_invalid_arg_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    received: Value,
    reason: []const u8,
) Thrown {
    assert(name.len > 0);
    assert(reason.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
    return node_shared.throw_node_error(rt, constructor, &.{
        text(rt, name),
        received,
        text(rt, reason),
    });
}

//
// Returns the suite a registration belongs to: the suite the async context
// holds, as node's harness tracks it, or the suite being described.
//
pub fn current_suite(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const store = try async_store(rt, state);
    if (store != undefined_value) {
        const suite = try field(rt, store, "suite");
        if (suite != undefined_value) {
            return suite;
        }
    }
    return node_shared.state_get(rt, state, "currentSuite");
}

//
// Returns the async context store, or undefined when there is none.
//
pub fn async_store(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const storage = try node_shared.state_get(rt, state, "asyncStorage");
    if (storage == undefined_value) {
        return undefined_value;
    }
    return node_shared.call_method(rt, storage, "getStore", &.{});
}

//
// Runs `body` with the async context holding `suite` and `context`, through
// the AsyncLocalStorage the module made, as node's harness runs a test or a
// suite function in its async scope. The holder carries the values.
//
pub fn run_in_context(
    rt: *Runtime,
    state: Value,
    suite: Value,
    hook_suite: Value,
    context: Value,
    body: Value,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(node_shared.is_function_value(rt, body));
    const storage = try node_shared.state_get(rt, state, "asyncStorage");
    if (storage == undefined_value) {
        return function.call_function(rt, body, context, arguments);
    }
    const store = object.create_plain_object(rt);
    try set_field(rt, store, "suite", suite);
    try set_field(rt, store, "hookSuite", hook_suite);
    try set_field(rt, store, "context", context);
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "body", body);
    try set_field(rt, holder, "context", context);
    const args = node_shared.make_array(rt);
    for (arguments) |item| {
        _ = try node_shared.array_push(rt, args, item);
    }
    try set_field(rt, holder, "arguments", args);
    const runner = make_closure(rt, context_runner_body, "runInContext", 0, holder);
    return node_shared.call_method(rt, storage, "run", &.{ store, runner });
}

//
// The callback run_in_context hands to AsyncLocalStorage.run.
//
pub fn context_runner_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const body = try field(rt, holder, "body");
    const context = try field(rt, holder, "context");
    const args = try field(rt, holder, "arguments");
    const length = try node_shared.array_length(rt, args);
    var list: std.ArrayList(Value) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer list.deinit(gpa);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        list.append(gpa, try node_shared.array_at(rt, args, index)) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    return function.call_function(rt, body, context, list.items);
}

//
// Registers one test or suite under the current suite, applying the variant
// (`variant` is "test", "suite", "skip", "todo", "only" or "expectFailure") and
// the options, inheriting todo, expectFailure and tags from the parent, and
// schedules the run when the first top-level test registers. A suite's function
// runs at registration, with the suite current, so the tests it registers belong
// to it, as node's describe does; a skipped suite's function does not run, and a
// suite function that throws is recorded on the suite. Returns a promise that
// resolves when the test or suite finishes, as node does.
//
pub fn register_test(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
    variant: []const u8,
    is_suite: bool,
) Thrown!Value {
    assert(variant.len > 0);
    assert(value_module.is_object(state));
    const parsed = try parse_test_args(rt, state, call);
    const parent = try current_suite(rt, state);
    var kind: []const u8 = "test";
    if (is_suite) {
        kind = "suite";
    }
    const record = try make_record(
        rt,
        state,
        kind,
        try field(rt, parsed, "name"),
        parent,
    );
    try set_field(rt, record, "fn", try field(rt, parsed, "fn"));
    const options = try field(rt, parsed, "options");
    try set_field(rt, record, "options", options);
    try apply_options(rt, state, record, parent, options, variant);
    const children = try field(rt, parent, "children");
    _ = try node_shared.array_push(rt, children, record);
    const promise = try make_record_promise(rt, state, record);
    const parent_finished = try field_is_true(rt, parent, "finished");
    const root = try node_shared.state_get(rt, state, "root");
    if (parent_finished) {
        if (parent != root) {
            try set_field(
                rt,
                record,
                "lateError",
                text(rt, "test could not be started because its parent finished"),
            );
        }
        if (is_suite and !try field_is_true(rt, record, "isSkip")) {
            try build_suite(rt, state, record);
        }
        try schedule_late_record(rt, state, record);
        return promise;
    }
    if (is_suite and !try field_is_true(rt, record, "isSkip")) {
        try build_suite(rt, state, record);
    }
    try schedule_run(rt, state);
    if (try field_is_true(rt, parent, "started")) {
        const pump = try field(rt, parent, "childPump");
        if (pump != undefined_value) {
            try pump_children(rt, pump);
        }
    }
    assert(value_module.is_object(promise));
    return promise;
}

//
// Applies the options and the variant to a record, with the parent's todo,
// expectFailure and tags inherited, as node's Test constructor does.
//
pub fn apply_options(
    rt: *Runtime,
    state: Value,
    record: Value,
    parent: Value,
    options: Value,
    variant: []const u8,
) Thrown!void {
    assert(variant.len > 0);
    _ = state;
    const skip_option = try field(rt, options, "skip");
    const parent_skip = try field_is_true(rt, parent, "isSkip");
    if (std.mem.eql(u8, variant, "skip") or conversions.to_boolean(skip_option) or
        parent_skip)
    {
        try set_field(rt, record, "isSkip", value_module.true_value);
        if (value_module.is_string(skip_option)) {
            try set_field(rt, record, "skipMessage", skip_option);
        }
    }
    const todo_option = try field(rt, options, "todo");
    const parent_todo = try field_is_true(rt, parent, "isTodo");
    if (std.mem.eql(u8, variant, "todo") or conversions.to_boolean(todo_option) or
        parent_todo)
    {
        try set_field(rt, record, "isTodo", value_module.true_value);
        if (value_module.is_string(todo_option)) {
            try set_field(rt, record, "todoMessage", todo_option);
        }
    }
    const only_option = try field(rt, options, "only");
    if (std.mem.eql(u8, variant, "only") or conversions.to_boolean(only_option)) {
        try set_field(rt, record, "only", value_module.true_value);
    }
    const expect_option = try field(rt, options, "expectFailure");
    const parent_expect = try field_is_true(rt, parent, "expectFailure");
    if (std.mem.eql(u8, variant, "expectFailure") or
        conversions.to_boolean(expect_option) or parent_expect)
    {
        try set_field(rt, record, "expectFailure", value_module.true_value);
    }
    const timeout = try field(rt, options, "timeout");
    if (timeout != undefined_value) {
        try set_field(rt, record, "timeout", timeout);
    }
    const concurrency = try field(rt, options, "concurrency");
    if (concurrency != undefined_value) {
        try set_field(rt, record, "concurrency", concurrency);
    }
    const signal = try field(rt, options, "signal");
    if (signal != undefined_value) {
        try set_field(rt, record, "signal", signal);
    }
    const tags = node_shared.make_array(rt);
    const parent_tags = try field(rt, parent, "tags");
    if (node_shared.is_object_value(parent_tags)) {
        const length = try node_shared.array_length(rt, parent_tags);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            _ = try node_shared.array_push(
                rt,
                tags,
                try node_shared.array_at(rt, parent_tags, index),
            );
        }
    }
    const own_tags = try field(rt, options, "tags");
    if (node_shared.is_object_value(own_tags)) {
        const length = try node_shared.array_length(rt, own_tags);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            _ = try node_shared.array_push(
                rt,
                tags,
                try node_shared.array_at(rt, own_tags, index),
            );
        }
    }
    try set_field(rt, record, "tags", tags);
    assert(value_module.is_object(tags));
}

//
// Runs a suite's function at registration with its SuiteContext, recording a
// throw on the suite and keeping a promise it returns for the suite's
// execution to wait for, as node's Suite build does.
//
pub fn build_suite(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const suite_function = try field(rt, record, "fn");
    if (suite_function == undefined_value) {
        return;
    }
    const context = try make_context(rt, state, record);
    try set_field(rt, record, "context", context);
    const previous = try node_shared.state_get(rt, state, "currentSuite");
    node_shared.state_set(rt, state, "currentSuite", record);
    const outcome = run_in_context(
        rt,
        state,
        record,
        record,
        context,
        suite_function,
        &.{context},
    );
    node_shared.state_set(rt, state, "currentSuite", previous);
    if (outcome) |value| {
        if (try is_thenable(rt, value)) {
            try set_field(rt, record, "buildPromise", value);
            try set_field(rt, record, "asyncFlag", value_module.true_value);
        }
    } else |err| {
        if (err != error.Thrown) {
            return err;
        }
        try record_error(rt, record, promise_module.take_exception(rt));
    }
    assert(value_module.is_object(context));
}

//
// Returns whether a value is a thenable.
//
pub fn is_thenable(rt: *Runtime, value: Value) Thrown!bool {
    if (!node_shared.is_object_value(value)) {
        return false;
    }
    const then = try field(rt, value, "then");
    return node_shared.is_function_value(rt, then);
}

//
// Makes the promise a test registration returns, resolved when the test
// finishes, and keeps its resolve function on the record.
//
pub fn make_record_promise(rt: *Runtime, state: Value, record: Value) Thrown!Value {
    _ = state;
    assert(value_module.is_object(record));
    const promise_global = try node_shared.read_global(rt, "Promise");
    const holder = object.create_plain_object(rt);
    const executor = make_closure(rt, promise_executor_body, "executor", 2, holder);
    const promise = try function.construct(rt, promise_global, &.{executor}, promise_global);
    const resolve = try field(rt, holder, "resolve");
    try set_field(rt, record, "resolvePromise", resolve);
    assert(value_module.is_object(promise));
    return promise;
}

//
// The executor of a record promise: keeps the resolve function on the holder
// the closure carries.
//
pub fn promise_executor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    try set_field(rt, holder, "resolve", argument(call, 0));
    try set_field(rt, holder, "reject", argument(call, 1));
    return undefined_value;
}

//
// Makes a native function carrying `carried` in its first slot, for callbacks
// the runner queues. The function has no prototype, as an arrow function has
// none.
//
pub fn make_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    carried: Value,
) Value {
    assert(value_module.is_object(carried));
    const made = define.create_function(rt, body, text(rt, name), length);
    define.slots_of(made)[0] = carried;
    assert(define.slots_of(made)[0] == carried);
    return made;
}

//
// Schedules the run on a microtask when the first test or hook registers, so
// the program's own code and its nextTick and promise jobs run first, as
// node's bootstrap does, and registers the beforeExit listener that prints
// the summary when the event loop drains, as node's harness does.
//
pub fn schedule_run(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const started = try node_shared.state_get(rt, state, "started");
    if (conversions.to_boolean(started)) {
        return;
    }
    node_shared.state_set(rt, state, "started", value_module.true_value);
    const process = try node_shared.state_get(rt, state, "process");
    const on_before_exit = make_closure(rt, before_exit_body, "beforeExit", 0, state);
    _ = try node_shared.call_method(
        rt,
        process,
        "on",
        &.{ text(rt, "beforeExit"), on_before_exit },
    );
    const promise_global = try node_shared.read_global(rt, "Promise");
    const resolved = try node_shared.call_method(
        rt,
        promise_global,
        "resolve",
        &.{undefined_value},
    );
    const start = make_closure(rt, start_run_body, "startRun", 0, state);
    _ = try node_shared.call_method(rt, resolved, "then", &.{start});
    assert(value_module.is_object(resolved));
}

//
// Starts the run: executes the root suite's children, then the root after
// hooks. The summary waits for beforeExit.
//
pub fn start_run_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    const pending = try node_shared.state_get(rt, state, "rootBeforePending");
    const pending_length = try node_shared.array_length(rt, pending);
    if (pending_length > 0) {
        node_shared.state_set(rt, state, "rootBeforePending", node_shared.make_array(rt));
        const promise_global = try node_shared.read_global(rt, "Promise");
        const settled = try node_shared.call_method(
            rt,
            promise_global,
            "allSettled",
            &.{pending},
        );
        const next = make_closure(rt, root_before_done_body, "rootBeforeDone", 1, state);
        _ = try node_shared.call_method(rt, settled, "then", &.{next});
        return undefined_value;
    }
    try start_root_children(rt, state);
    return undefined_value;
}

//
// After the root before hooks settle: records the first rejection for the
// top-level records to fail with, as node's does, then starts the children.
// A root before hook registered while earlier ones were pending is waited
// for by going through start_run_body again.
//
pub fn root_before_done_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    const results = argument(call, 0);
    const length = try node_shared.array_length(rt, results);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const result = try node_shared.array_at(rt, results, index);
        const status = try field(rt, result, "status");
        const status_text = try string_bytes(rt, status);
        defer free_bytes(rt, status_text);
        if (std.mem.eql(u8, status_text, "rejected")) {
            const existing = try node_shared.state_get(rt, state, "rootBeforeError");
            if (existing == undefined_value) {
                const reason = try field(rt, result, "reason");
                node_shared.state_set(rt, state, "rootBeforeError", reason);
            }
        }
    }
    const pending = try node_shared.state_get(rt, state, "rootBeforePending");
    if (try node_shared.array_length(rt, pending) > 0) {
        const again = make_closure(rt, start_run_body, "startRun", 0, state);
        _ = try function.call_function(rt, again, undefined_value, &.{});
        return undefined_value;
    }
    try start_root_children(rt, state);
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// Starts executing the root suite's children, with the root after hooks as
// the continuation.
//
pub fn start_root_children(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const root = try node_shared.state_get(rt, state, "root");
    try set_field(rt, root, "started", value_module.true_value);
    const done = make_closure(rt, root_after_body, "rootAfter", 0, state);
    try execute_children(rt, state, root, done);
    assert(value_module.is_object(root));
}

//
// After the root children: runs the root after hooks, then marks the root
// finished. Tests registered later still run, as node's do, because the
// summary waits for the event loop to drain.
//
pub fn root_after_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    const root = try node_shared.state_get(rt, state, "root");
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "record", root);
    const finish = make_closure(rt, root_finish_body, "rootFinish", 0, holder);
    try run_hooks(rt, state, root, "after", finish);
    return undefined_value;
}

//
// Marks the root finished after its after hooks.
//
pub fn root_finish_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const record = try field(rt, holder, "record");
    try set_field(rt, record, "finished", value_module.true_value);
    return undefined_value;
}

//
// The beforeExit listener: when every registered record has finished, queues
// the summary on an immediate, so the program's own beforeExit listeners run
// first and work they start is waited for, as node's reporter stream does.
//
pub fn before_exit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    const finished = try node_shared.state_get(rt, state, "finished");
    if (conversions.to_boolean(finished)) {
        return undefined_value;
    }
    const root = try node_shared.state_get(rt, state, "root");
    if (!try all_finished(rt, state, root)) {
        const queued = try node_shared.state_get(rt, state, "summaryQueued");
        if (!conversions.to_boolean(queued)) {
            node_shared.state_set(rt, state, "summaryQueued", value_module.true_value);
            try queue_immediate(rt, state, summary_check_body);
        }
        return undefined_value;
    }
    node_shared.state_set(rt, state, "finished", value_module.true_value);
    try queue_immediate(rt, state, finish_run_body);
    return undefined_value;
}

//
// Queues a body on setImmediate with the state in its slot.
//
pub fn queue_immediate(
    rt: *Runtime,
    state: Value,
    comptime body: define.NativeBody,
) Thrown!void {
    assert(value_module.is_object(state));
    const global = runtime_state.intrinsic(rt, .global_object);
    const set_immediate = try field(rt, global, "setImmediate");
    const callback = make_closure(rt, body, "immediate", 0, state);
    _ = try function.call_function(rt, set_immediate, undefined_value, &.{callback});
    assert(value_module.is_object(callback));
}

//
// The immediate queued from beforeExit while records are still running:
// waits by queueing itself again until they finish, then queues the summary.
// A record that never finishes and holds no handle would keep the program
// alive here, as node's harness keeps it alive for a pending test.
//
pub fn summary_check_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, "summaryQueued", value_module.false_value);
    const finished = try node_shared.state_get(rt, state, "finished");
    if (conversions.to_boolean(finished)) {
        return undefined_value;
    }
    const root = try node_shared.state_get(rt, state, "root");
    if (try all_finished(rt, state, root)) {
        node_shared.state_set(rt, state, "finished", value_module.true_value);
        try finish_run(rt, state);
        return undefined_value;
    }
    node_shared.state_set(rt, state, "summaryQueued", value_module.true_value);
    try queue_immediate(rt, state, summary_check_body);
    return undefined_value;
}

//
// Returns whether every record under `record` has finished or been filtered
// out, and the root's own run has finished.
//
pub fn all_finished(rt: *Runtime, state: Value, record: Value) Thrown!bool {
    assert(value_module.is_object(record));
    const root = try node_shared.state_get(rt, state, "root");
    if (record == root and !try field_is_true(rt, record, "finished")) {
        return false;
    }
    const children = try field(rt, record, "children");
    const length = try node_shared.array_length(rt, children);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const child = try node_shared.array_at(rt, children, index);
        const status = try status_bytes(rt, child);
        defer free_bytes(rt, status);
        if (std.mem.eql(u8, status, "pending") or std.mem.eql(u8, status, "running")) {
            return false;
        }
        if (!try all_finished(rt, state, child)) {
            return false;
        }
    }
    return true;
}

//
// Schedules a subtest registered after its parent finished: it runs on a
// microtask and fails with the late error, as node's does.
//
pub fn schedule_late_record(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "record", record);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const resolved = try node_shared.call_method(
        rt,
        promise_global,
        "resolve",
        &.{undefined_value},
    );
    const start = make_closure(rt, late_record_body, "lateRecord", 0, holder);
    _ = try node_shared.call_method(rt, resolved, "then", &.{start});
    assert(value_module.is_object(start));
}

//
// Runs a late subtest with a done continuation that does nothing more.
//
pub fn late_record_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    const done = make_closure(rt, nothing_body, "nothing", 0, holder);
    try execute_record(rt, state, record, done);
    return undefined_value;
}

//
// A continuation that does nothing.
//
pub fn nothing_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// The test function itself: registers a test.
//
pub fn test_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    return register_test(rt, state, call, "test", false);
}

//
// The describe and suite functions: register a suite.
//
pub fn describe_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    return register_test(rt, state, call, "suite", true);
}

//
// Makes one of the skip, todo, only and expectFailure variants of test or
// describe: a function with no name and length 3, as node's variants are,
// holding the variant name and whether it registers a suite in a holder.
//
pub fn make_variant(
    rt: *Runtime,
    state: Value,
    variant: []const u8,
    is_suite: bool,
) Value {
    assert(variant.len > 0);
    assert(value_module.is_object(state));
    const holder = object.create_plain_object(rt);
    node_shared.state_set(rt, holder, "state", state);
    node_shared.state_set(rt, holder, "variant", text(rt, variant));
    var suite_value = value_module.false_value;
    if (is_suite) {
        suite_value = value_module.true_value;
    }
    node_shared.state_set(rt, holder, "isSuite", suite_value);
    const made = make_closure(rt, variant_body, "", 3, holder);
    assert(value_module.is_object(made));
    return made;
}

//
// One of the skip, todo, only and expectFailure variants: registers a test or
// a suite with the variant applied, as node's variant functions do.
//
pub fn variant_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const variant_value = try field(rt, holder, "variant");
    const variant = try string_bytes(rt, variant_value);
    defer free_bytes(rt, variant);
    const is_suite = try field_is_true(rt, holder, "isSuite");
    assert(variant.len > 0);
    return register_test(rt, state, call, variant, is_suite);
}

//
// Returns the UTF-8 bytes of a string value, allocated from the system
// allocator. The caller frees them with free_bytes.
//
pub fn string_bytes(rt: *Runtime, value: Value) Thrown![]u8 {
    assert(value_module.is_string(value));
    var list: std.ArrayList(u8) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    string.append_utf8(rt, &list, gpa, value, false) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return list.toOwnedSlice(gpa) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Frees bytes string_bytes allocated.
//
pub fn free_bytes(rt: *Runtime, bytes: []u8) void {
    const gpa = runtime_state.system_allocator(rt);
    gpa.free(bytes);
    assert(bytes.len >= 0);
}

//
// Makes one of before, after, beforeEach and afterEach: registers a hook on
// the current suite, as node's do through the current context.
//
pub fn make_hook_function(rt: *Runtime, state: Value, name: []const u8) Value {
    assert(name.len > 0);
    const holder = object.create_plain_object(rt);
    node_shared.state_set(rt, holder, "state", state);
    node_shared.state_set(rt, holder, "name", text(rt, name));
    const made = make_closure(rt, hook_body, "", 2, holder);
    assert(value_module.is_object(made));
    return made;
}

//
// Registers a hook: (fn, options) as node's hook functions accept, with a
// value that is not a function in the function place left out. A before hook
// on the root suite runs at once, as node's does because the root suite is
// already running, and the run waits for it. Returns undefined.
//
pub fn hook_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const name_value = try field(rt, holder, "name");
    const name = try string_bytes(rt, name_value);
    defer free_bytes(rt, name);
    const hook_function = argument(call, 0);
    var options = argument(call, 1);
    if (!node_shared.is_object_value(options)) {
        options = object.create_plain_object(rt);
    }
    try validate_options(rt, state, options, true);
    try schedule_run(rt, state);
    if (!node_shared.is_function_value(rt, hook_function)) {
        return undefined_value;
    }
    const suite = try current_suite_for_hook(rt, state);
    const hook = object.create_plain_object(rt);
    try set_field(rt, hook, "fn", hook_function);
    try set_field(rt, hook, "options", options);
    const root = try node_shared.state_get(rt, state, "root");
    if (suite == root and std.mem.eql(u8, name, "before")) {
        try run_root_before(rt, state, hook);
        return undefined_value;
    }
    if (suite == root and std.mem.eql(u8, name, "after") and
        try field_is_true(rt, root, "finished"))
    {
        const late = try node_shared.state_get(rt, state, "lateAfterHooks");
        _ = try node_shared.array_push(rt, late, hook);
        return undefined_value;
    }
    const hooks = try field(rt, suite, name);
    _ = try node_shared.array_push(rt, hooks, hook);
    return undefined_value;
}

//
// Runs a root before hook at once and records its promise, or its error, for
// the run to wait for and to fail the top-level tests with, as node's does.
//
pub fn run_root_before(rt: *Runtime, state: Value, hook: Value) Thrown!void {
    assert(value_module.is_object(hook));
    const root = try node_shared.state_get(rt, state, "root");
    var context = try field(rt, root, "context");
    if (context == undefined_value) {
        context = try make_context(rt, state, root);
        try set_field(rt, root, "context", context);
    }
    const hook_function = try field(rt, hook, "fn");
    const outcome = run_in_context(rt, state, root, root, context, hook_function, &.{context});
    if (outcome) |value| {
        if (try is_thenable(rt, value)) {
            const pending = try node_shared.state_get(rt, state, "rootBeforePending");
            _ = try node_shared.array_push(rt, pending, value);
        }
    } else |err| {
        if (err != error.Thrown) {
            return err;
        }
        const reason = promise_module.take_exception(rt);
        const existing = try node_shared.state_get(rt, state, "rootBeforeError");
        if (existing == undefined_value) {
            node_shared.state_set(rt, state, "rootBeforeError", reason);
        }
    }
    assert(value_module.is_object(context));
}

//
// Returns the suite a hook registers on: the suite the async context holds,
// or the suite being described. A hook registered inside a test belongs to
// the test's parent suite, as node's does, which the async context gives
// because a test function runs with its parent as the context suite.
//
pub fn current_suite_for_hook(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const store = try async_store(rt, state);
    if (store != undefined_value) {
        const suite = try field(rt, store, "hookSuite");
        if (suite != undefined_value) {
            return suite;
        }
    }
    return current_suite(rt, state);
}

//
// Returns the context of the running test, or undefined outside one, as
// getTestContext does.
//
pub fn get_test_context_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const store = try async_store(rt, state);
    if (store != undefined_value) {
        const context = try field(rt, store, "context");
        if (context != undefined_value) {
            return context;
        }
    }
    return node_shared.state_get(rt, state, "currentContext");
}

//
// Makes the context for a record: node's TestContext for a test and
// SuiteContext for a suite, with the record, the mock and the assert object
// kept in a WeakMap only the module reaches, so the context itself holds no
// properties of its own, as node's holds none.
//
pub fn make_context(rt: *Runtime, state: Value, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    const kind = try field(rt, record, "kind");
    const kind_bytes = try string_bytes(rt, kind);
    defer free_bytes(rt, kind_bytes);
    const is_suite = std.mem.eql(u8, kind_bytes, "suite");
    const prototype = try context_prototype(rt, state, is_suite);
    const context = object.create_object(rt, prototype);
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "record", record);
    if (!is_suite) {
        const mock = try create_mock(rt, state);
        try set_field(rt, holder, "mockValue", mock);
        const assert_value = try make_context_assert(rt, state, record);
        try set_field(rt, holder, "assertValue", assert_value);
    }
    const map = try node_shared.state_get(rt, state, "contextStates");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ context, holder });
    assert(value_module.is_object(context));
    return context;
}

//
// Returns the holder a context keeps in the WeakMap, or throws
// ERR_INVALID_THIS when the value is not a context this module made.
//
pub fn context_holder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.this != value_module.empty_value);
    const state = node_shared.state_of(call);
    if (!value_module.is_object(call.this)) {
        return throw_invalid_this(rt, state, "TestContext");
    }
    const map = try node_shared.state_get(rt, state, "contextStates");
    const holder = try node_shared.call_weak_map(rt, map, "get", &.{call.this});
    if (holder == undefined_value) {
        return throw_invalid_this(rt, state, "TestContext");
    }
    assert(value_module.is_object(holder));
    return holder;
}

//
// Throws ERR_INVALID_THIS for `type_name`.
//
pub fn throw_invalid_this(rt: *Runtime, state: Value, type_name: []const u8) Thrown {
    assert(type_name.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_THIS");
    return node_shared.throw_node_error(rt, constructor, &.{text(rt, type_name)});
}

//
// Returns the TestContext or SuiteContext prototype, made once and kept in
// the state, with node's methods and accessors in node's order. The
// constructor is a class constructor of length 1, as node's is.
//
pub fn context_prototype(rt: *Runtime, state: Value, is_suite: bool) Thrown!Value {
    assert(value_module.is_object(state));
    var state_name: []const u8 = "contextPrototype";
    var class_name: []const u8 = "TestContext";
    if (is_suite) {
        state_name = "suiteContextPrototype";
        class_name = "SuiteContext";
    }
    const existing = try node_shared.state_get(rt, state, state_name);
    if (existing != undefined_value) {
        return existing;
    }
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        context_constructor_body,
        class_name,
        1,
        prototype,
        0,
        state,
    );
    node_shared.state_set(rt, state, state_name, prototype);
    const getters = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "signal", .body = context_signal_body },
        .{ .name = "name", .body = context_name_body },
        .{ .name = "filePath", .body = context_file_path_body },
        .{ .name = "fullName", .body = context_full_name_body },
    };
    inline for (getters) |getter| {
        _ = node_shared.define_accessor_on(
            rt,
            prototype,
            getter.name,
            getter.body,
            null,
            state,
            false,
        );
    }
    if (!is_suite) {
        const extra_getters = [_]struct { name: []const u8, body: define.NativeBody }{
            .{ .name = "error", .body = context_error_body },
            .{ .name = "passed", .body = context_passed_body },
            .{ .name = "attempt", .body = context_attempt_body },
            .{ .name = "tags", .body = context_tags_body },
            .{ .name = "workerId", .body = context_worker_id_body },
        };
        inline for (extra_getters) |getter| {
            _ = node_shared.define_accessor_on(
                rt,
                prototype,
                getter.name,
                getter.body,
                null,
                state,
                false,
            );
        }
    } else {
        const suite_getters = [_]struct { name: []const u8, body: define.NativeBody }{
            .{ .name = "passed", .body = context_passed_body },
            .{ .name = "attempt", .body = context_attempt_body },
        };
        inline for (suite_getters) |getter| {
            _ = node_shared.define_accessor_on(
                rt,
                prototype,
                getter.name,
                getter.body,
                null,
                state,
                false,
            );
        }
    }
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "diagnostic",
        context_diagnostic_body,
        1,
        state,
        false,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "log",
        context_log_body,
        2,
        state,
        false,
    );
    if (!is_suite) {
        _ = node_shared.define_method_on(
            rt,
            prototype,
            "plan",
            context_plan_body,
            1,
            state,
            false,
        );
        _ = node_shared.define_accessor_on(
            rt,
            prototype,
            "assert",
            context_assert_body,
            null,
            state,
            false,
        );
        _ = node_shared.define_accessor_on(
            rt,
            prototype,
            "mock",
            context_mock_body,
            null,
            state,
            false,
        );
        _ = node_shared.define_method_on(
            rt,
            prototype,
            "runOnly",
            context_run_only_body,
            1,
            state,
            false,
        );
        _ = node_shared.define_method_on(
            rt,
            prototype,
            "skip",
            context_skip_body,
            1,
            state,
            false,
        );
        _ = node_shared.define_method_on(
            rt,
            prototype,
            "todo",
            context_todo_body,
            1,
            state,
            false,
        );
        _ = node_shared.define_method_on(
            rt,
            prototype,
            "test",
            context_test_body,
            3,
            state,
            false,
        );
        const hook_names = [_][]const u8{ "before", "after", "beforeEach", "afterEach" };
        inline for (hook_names) |hook_name| {
            _ = node_shared.define_method_on(
                rt,
                prototype,
                hook_name,
                context_hook_body,
                2,
                state,
                false,
            );
        }
        _ = node_shared.define_method_on(
            rt,
            prototype,
            "waitFor",
            context_wait_for_body,
            1,
            state,
            false,
        );
    }
    assert(value_module.is_object(constructor));
    return prototype;
}

//
// The TestContext and SuiteContext constructor, which node does not let a
// program call usefully: with new it makes an empty object with the
// prototype, and without new it throws as a class constructor does.
//
pub fn context_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.callee != value_module.empty_value);
    const state = node_shared.state_of(call);
    const name = try field(rt, call.callee, "name");
    const name_bytes = try string_bytes(rt, name);
    defer free_bytes(rt, name_bytes);
    try node_shared.require_new(rt, call, name_bytes);
    _ = state;
    const made = try node_shared.begin_construct(rt, call);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the record a context belongs to.
//
pub fn context_record(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try context_holder(rt, call);
    return field(rt, holder, "record");
}

//
// Returns the state a context belongs to.
//
pub fn context_state(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try context_holder(rt, call);
    return field(rt, holder, "state");
}

//
// t.signal: the AbortSignal of the test, from its options or a fresh
// controller the runner aborts on timeout.
//
pub fn context_signal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    return record_signal(rt, record);
}

//
// Returns a record's AbortSignal, making its controller when it has none and
// the options gave none.
//
pub fn record_signal(rt: *Runtime, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    const existing = try field(rt, record, "signalValue");
    if (existing != undefined_value) {
        return existing;
    }
    const option_signal = try field(rt, record, "signal");
    if (option_signal != undefined_value) {
        try set_field(rt, record, "signalValue", option_signal);
        return option_signal;
    }
    const controller_global = try node_shared.read_global(rt, "AbortController");
    const controller = try function.construct(rt, controller_global, &.{}, controller_global);
    try set_field(rt, record, "abortController", controller);
    const made = try field(rt, controller, "signal");
    try set_field(rt, record, "signalValue", made);
    assert(value_module.is_object(made));
    return made;
}

//
// t.name: the test's name.
//
pub fn context_name_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    return field(rt, record, "name");
}

//
// t.filePath: the file the test was defined in. A compiled program holds no
// source path for a registration, so this is the process's first argument
// when there is one, and otherwise undefined. Documented in docs/test.md.
//
pub fn context_file_path_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try context_state(rt, call);
    return entry_file_path(rt, state);
}

//
// Returns the entry file path the runner reports: process.argv[1] when the
// program was given one.
//
pub fn entry_file_path(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const process = try node_shared.state_get(rt, state, "process");
    const argv = try field(rt, process, "argv");
    if (value_module.is_object(argv)) {
        const length = try node_shared.array_length(rt, argv);
        if (length > 1) {
            const first = try node_shared.array_at(rt, argv, 1);
            if (value_module.is_string(first)) {
                return first;
            }
        }
    }
    return undefined_value;
}

//
// t.fullName: the names of the enclosing suites and the test, joined with
// " > ", as node gives.
//
pub fn context_full_name_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    return full_name(rt, record);
}

//
// Returns a record's full name.
//
pub fn full_name(rt: *Runtime, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    var names: std.ArrayList(Value) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer names.deinit(gpa);
    var current = record;
    while (current != undefined_value) {
        const name = try field(rt, current, "name");
        const length = try string_length(rt, name);
        if (length > 0) {
            names.append(gpa, name) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        }
        current = try field(rt, current, "parent");
    }
    var result = text(rt, "");
    var index = names.items.len;
    while (index > 0) {
        index -= 1;
        const result_length = try string_length(rt, result);
        if (result_length > 0) {
            result = try string.concat(rt, result, text(rt, " > "));
        }
        result = try string.concat(rt, result, names.items[index]);
    }
    assert(value_module.is_string(result));
    return result;
}

//
// t.error: the error the test failed with, or null while it has none.
//
pub fn context_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    const reason = try field(rt, record, "error");
    if (reason == undefined_value) {
        return value_module.null_value;
    }
    return reason;
}

//
// t.passed: whether the test has passed. It is false while the test runs,
// as node gives.
//
pub fn context_passed_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    const passed = try field_equals(rt, record, "status", "passed");
    return value_module.from_boolean(passed);
}

//
// t.attempt: which attempt this is, counting from 0, as node gives.
//
pub fn context_attempt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    return field(rt, record, "attempt");
}

//
// t.tags: the tags of the test, its own and its enclosing suites'.
//
pub fn context_tags_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    return field(rt, record, "tags");
}

//
// t.workerId: undefined outside a worker, as node gives in the main process.
//
pub fn context_worker_id_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try context_record(rt, call);
    return undefined_value;
}

//
// t.assert: the assert object bound to this test, counting assertions for
// plan.
//
pub fn context_assert_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try context_holder(rt, call);
    return field(rt, holder, "assertValue");
}

//
// t.mock: a mock object whose mocks restore when the test finishes.
//
pub fn context_mock_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try context_holder(rt, call);
    return field(rt, holder, "mockValue");
}

//
// t.diagnostic(message): records a diagnostic the reporter prints with the
// test. The message is turned into a string, as node does.
//
pub fn context_diagnostic_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    const message = try conversions.to_string(rt, argument(call, 0));
    const diagnostics = try field(rt, record, "diagnostics");
    _ = try node_shared.array_push(rt, diagnostics, message);
    return undefined_value;
}

//
// t.log(message, level): writes a diagnostic through the reporter at once,
// as node does. The message must be a string.
//
pub fn context_log_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try context_state(rt, call);
    const record = try context_record(rt, call);
    const message = argument(call, 0);
    if (!value_module.is_string(message)) {
        return throw_invalid_arg_type(rt, state, "message", "string", message);
    }
    const level = argument(call, 1);
    if (level != undefined_value and !value_module.is_string(level)) {
        return throw_invalid_arg_type(rt, state, "level", "string", level);
    }
    try queue_log(rt, state, record, message);
    return undefined_value;
}

//
// t.plan(count): declares how many assertions the test will run. A plan
// already set throws before the count is validated, as node's does; the
// count itself must be an integer from 0 to 4294967295.
//
pub fn context_plan_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    const state = try context_state(rt, call);
    const existing = try field(rt, record, "planExpected");
    if (existing != undefined_value) {
        return throw_test_failure(rt, "cannot set plan more than once");
    }
    const count = argument(call, 0);
    if (!value_module.is_number(count)) {
        return throw_invalid_arg_type(rt, state, "count", "number", count);
    }
    const number = value_module.to_number_unchecked(count);
    if (number != @trunc(number) or std.math.isInf(number)) {
        return throw_out_of_range(rt, state, "count", "an integer", count);
    }
    if (!(number >= 0 and number <= 4294967295)) {
        return throw_out_of_range(
            rt,
            state,
            "count",
            ">= 0 && <= 4294967295",
            count,
        );
    }
    try set_field(rt, record, "planExpected", count);
    return undefined_value;
}

//
// Throws an error with code ERR_TEST_FAILURE and the message, as node's
// TestContext plan does.
//
pub fn throw_test_failure(rt: *Runtime, message: []const u8) Thrown {
    assert(message.len > 0);
    const error_global = try node_shared.read_global(rt, "Error");
    const made = try function.construct(rt, error_global, &.{text(rt, message)}, error_global);
    try set_field(rt, made, "code", text(rt, "ERR_TEST_FAILURE"));
    return runtime_state.throw_value(rt, made);
}

//
// t.runOnly(value): marks the test's subtests to run only the ones marked
// only when the value is truthy, as node gives.
//
pub fn context_run_only_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    const value = conversions.to_boolean(argument(call, 0));
    try set_field(rt, record, "runOnly", value_module.from_boolean(value));
    return undefined_value;
}

//
// t.skip(message): skips the rest of the test. The function keeps running,
// as node lets it, and the test settles as skipped.
//
pub fn context_skip_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    try set_field(rt, record, "isSkip", value_module.true_value);
    const message = argument(call, 0);
    if (value_module.is_string(message)) {
        try set_field(rt, record, "skipMessage", message);
    }
    return undefined_value;
}

//
// t.todo(message): marks the test todo.
//
pub fn context_todo_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try context_record(rt, call);
    try set_field(rt, record, "isTodo", value_module.true_value);
    const message = argument(call, 0);
    if (value_module.is_string(message)) {
        try set_field(rt, record, "todoMessage", message);
    }
    return undefined_value;
}

//
// t.test(name, options, fn): registers a subtest of the running test and
// gives a promise for its completion.
//
pub fn context_test_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try context_state(rt, call);
    const record = try context_record(rt, call);
    const previous = try node_shared.state_get(rt, state, "currentSuite");
    node_shared.state_set(rt, state, "currentSuite", record);
    const result = register_test(rt, state, call, "test", false);
    node_shared.state_set(rt, state, "currentSuite", previous);
    return result;
}

//
// t.before, t.after, t.beforeEach and t.afterEach: register a hook on the
// test's parent suite. The method name is read from the callee.
//
pub fn context_hook_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try context_state(rt, call);
    const record = try context_record(rt, call);
    const name = try field(rt, call.callee, "name");
    const holder = object.create_plain_object(rt);
    node_shared.state_set(rt, holder, "state", state);
    node_shared.state_set(rt, holder, "name", name);
    const hook = make_closure(rt, hook_body, "hook", 2, holder);
    const parent = try field(rt, record, "parent");
    const previous = try node_shared.state_get(rt, state, "currentSuite");
    node_shared.state_set(rt, state, "currentSuite", parent);
    const result = function.call_function(rt, hook, undefined_value, call.arguments);
    node_shared.state_set(rt, state, "currentSuite", previous);
    return result;
}

//
// t.waitFor(fn, options): calls fn until it returns without throwing, or the
// timeout passes, giving a promise for its value, as node does. The options
// are interval and timeout in milliseconds.
//
pub fn context_wait_for_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = try context_state(rt, call);
    const wait_function = argument(call, 0);
    if (!node_shared.is_function_value(rt, wait_function)) {
        return throw_invalid_arg_type(rt, state, "fn", "function", wait_function);
    }
    var interval: f64 = 100;
    var timeout: f64 = 1000;
    const options = argument(call, 1);
    if (options != undefined_value) {
        if (!node_shared.is_object_value(options)) {
            return throw_invalid_arg_type(rt, state, "options", "object", options);
        }
        const interval_value = try field(rt, options, "interval");
        if (interval_value != undefined_value) {
            if (!value_module.is_number(interval_value)) {
                return throw_invalid_arg_type(
                    rt,
                    state,
                    "options.interval",
                    "number",
                    interval_value,
                );
            }
            interval = value_module.to_number_unchecked(interval_value);
            if (!(interval >= 0)) {
                return throw_out_of_range(
                    rt,
                    state,
                    "options.interval",
                    ">= 0",
                    interval_value,
                );
            }
        }
        const timeout_value = try field(rt, options, "timeout");
        if (timeout_value != undefined_value) {
            try validate_timeout(rt, state, "options.timeout", timeout_value);
            timeout = value_module.to_number_unchecked(timeout_value);
        }
    }
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "fn", wait_function);
    try set_field(rt, holder, "interval", value_module.from_number(interval));
    try set_field(rt, holder, "deadline", value_module.from_number(now_ms(rt) + timeout));
    try set_field(rt, holder, "lastError", undefined_value);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const executor = make_closure(rt, wait_for_executor_body, "executor", 2, holder);
    const promise = try function.construct(
        rt,
        promise_global,
        &.{executor},
        promise_global,
    );
    assert(value_module.is_object(promise));
    return promise;
}

//
// The executor of a waitFor promise: keeps resolve and reject, then tries.
//
pub fn wait_for_executor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    try set_field(rt, holder, "resolve", argument(call, 0));
    try set_field(rt, holder, "reject", argument(call, 1));
    try wait_for_try(rt, holder);
    return undefined_value;
}

//
// One waitFor attempt: resolves with fn's value when it returns, awaiting it
// when it is a promise, or schedules the next attempt, or rejects with a
// timeout error holding the last error as its cause past the deadline.
//
pub fn wait_for_try(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const wait_function = try field(rt, holder, "fn");
    const outcome = function.call_function(rt, wait_function, undefined_value, &.{});
    if (outcome) |value| {
        if (try is_thenable(rt, value)) {
            const on_fulfilled = make_closure(
                rt,
                wait_for_fulfilled_body,
                "waitForFulfilled",
                1,
                holder,
            );
            const on_rejected = make_closure(
                rt,
                wait_for_rejected_body,
                "waitForRejected",
                1,
                holder,
            );
            const then = try field(rt, value, "then");
            _ = try function.call_function(
                rt,
                then,
                value,
                &.{ on_fulfilled, on_rejected },
            );
            return;
        }
        const resolve = try field(rt, holder, "resolve");
        _ = try function.call_function(rt, resolve, undefined_value, &.{value});
        return;
    } else |err| {
        if (err != error.Thrown) {
            return err;
        }
        const reason = promise_module.take_exception(rt);
        try wait_for_retry(rt, holder, reason);
    }
}

//
// A waitFor attempt's promise fulfilled: resolves the waitFor promise.
//
pub fn wait_for_fulfilled_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const resolve = try field(rt, holder, "resolve");
    _ = try function.call_function(rt, resolve, undefined_value, &.{argument(call, 0)});
    return undefined_value;
}

//
// A waitFor attempt's promise rejected: retries or times out.
//
pub fn wait_for_rejected_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    try wait_for_retry(rt, holder, argument(call, 0));
    return undefined_value;
}

//
// After a failed waitFor attempt: schedules the next attempt after the
// interval, or rejects past the deadline.
//
pub fn wait_for_retry(rt: *Runtime, holder: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(holder));
    try set_field(rt, holder, "lastError", reason);
    const deadline = value_module.to_number_unchecked(try field(rt, holder, "deadline"));
    if (now_ms(rt) >= deadline) {
        const reject = try field(rt, holder, "reject");
        const error_global = try node_shared.read_global(rt, "Error");
        const timeout_error = try function.construct(
            rt,
            error_global,
            &.{text(rt, "waitFor() timed out")},
            error_global,
        );
        try set_field(rt, timeout_error, "cause", reason);
        _ = try function.call_function(rt, reject, undefined_value, &.{timeout_error});
        return;
    }
    const interval = try field(rt, holder, "interval");
    const global = runtime_state.intrinsic(rt, .global_object);
    const set_timeout = try field(rt, global, "setTimeout");
    const retry = make_closure(rt, wait_for_retry_body, "retry", 0, holder);
    _ = try function.call_function(rt, set_timeout, undefined_value, &.{ retry, interval });
    assert(value_module.is_object(retry));
}

//
// The timer callback of a waitFor retry.
//
pub fn wait_for_retry_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    try wait_for_try(rt, holder);
    return undefined_value;
}

//
// Returns the current time in milliseconds, from performance.now, so the
// durations carry the fraction node's do and mock timers faking Date do
// not fake the runner's own timing.
//
pub fn now_ms(rt: *Runtime) f64 {
    const performance = node_shared.read_global(rt, "performance") catch {
        return 0;
    };
    const now = node_shared.call_method(rt, performance, "now", &.{}) catch {
        return 0;
    };
    if (value_module.is_number(now)) {
        return value_module.to_number_unchecked(now);
    }
    return 0;
}

//
// Executes a record's children, calling `done` when they are finished. The
// parent's concurrency option says how many run at once: a number, true for
// as many as there are children, and otherwise one at a time, in
// registration order. Children registered while the others run are picked up,
// as node's are.
//
pub fn execute_children(
    rt: *Runtime,
    state: Value,
    parent: Value,
    done: Value,
) Thrown!void {
    return execute_children_waiting(rt, state, parent, done, false);
}

//
// Executes a record's children as execute_children does, and when
// `wait_for_function` is set the done continuation also waits until
// test_children marks the parent's own function finished, so subtests run
// as they register while the test function is still running, as node's do,
// and the afterEach hooks run after both.
//
pub fn execute_children_waiting(
    rt: *Runtime,
    state: Value,
    parent: Value,
    done: Value,
    wait_for_function: bool,
) Thrown!void {
    assert(value_module.is_object(parent));
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "parent", parent);
    try set_field(rt, holder, "done", done);
    try set_field(rt, holder, "index", value_module.from_number(0));
    try set_field(rt, holder, "running", value_module.from_number(0));
    try set_field(rt, holder, "doneCalled", value_module.false_value);
    try set_field(rt, holder, "lastAsync", value_module.false_value);
    try set_field(rt, holder, "asyncPending", value_module.false_value);
    try set_field(
        rt,
        holder,
        "functionDone",
        value_module.from_boolean(!wait_for_function),
    );
    try set_field(rt, parent, "childPump", holder);
    try pump_children(rt, holder);
    assert(value_module.is_object(holder));
}

//
// Starts children until the concurrency limit is reached or none are left,
// and calls the done continuation when every child has finished.
//
pub fn pump_children(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const parent = try field(rt, holder, "parent");
    const limit = try concurrency_limit(rt, parent);
    while (true) {
        const running = value_module.to_number_unchecked(try field(rt, holder, "running"));
        if (running >= limit) {
            return;
        }
        const children = try field(rt, parent, "children");
        const length = try node_shared.array_length(rt, children);
        const index_value = try field(rt, holder, "index");
        const index: u64 = @intFromFloat(value_module.to_number_unchecked(index_value));
        if (index >= length) {
            if (running == 0 and try field_is_true(rt, holder, "functionDone") and
                !try field_is_true(rt, holder, "doneCalled"))
            {
                try set_field(rt, holder, "doneCalled", value_module.true_value);
                const done = try field(rt, holder, "done");
                _ = try function.call_function(rt, done, undefined_value, &.{});
            }
            return;
        }
        const child = try node_shared.array_at(rt, children, index);
        try set_field(
            rt,
            holder,
            "index",
            value_module.from_number(@floatFromInt(index + 1)),
        );
        if (try field_is_true(rt, child, "finished")) {
            continue;
        }
        if (try child_is_filtered(rt, state, parent, child)) {
            try set_status(rt, child, "filtered");
            try set_field(rt, child, "finished", value_module.true_value);
            const resolve = try field(rt, child, "resolvePromise");
            if (resolve != undefined_value) {
                _ = try function.call_function(
                    rt,
                    resolve,
                    undefined_value,
                    &.{undefined_value},
                );
            }
            continue;
        }
        try set_field(rt, holder, "running", value_module.from_number(running + 1));
        const next = make_closure(rt, child_done_body, "childDone", 0, holder);
        try execute_record(rt, state, child, next);
        if (!try field_is_true(rt, child, "finished")) {
            try set_field(rt, holder, "asyncPending", value_module.true_value);
        }
        const after_running = value_module.to_number_unchecked(
            try field(rt, holder, "running"),
        );
        const after_index = value_module.to_number_unchecked(
            try field(rt, holder, "index"),
        );
        if (after_running == running + 1 and after_index == @as(f64, @floatFromInt(index + 1))) {
            if (limit == 1) {
                return;
            }
        }
    }
}

//
// The continuation after one child: pumps the next children. When the child
// that finished was asynchronous, the next child starts on an immediate, so
// the reporter prints the finished record first, as node's stream does.
//
pub fn child_done_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const running = value_module.to_number_unchecked(try field(rt, holder, "running"));
    try set_field(rt, holder, "running", value_module.from_number(running - 1));
    const state = try field(rt, holder, "state");
    const parent = try field(rt, holder, "parent");
    const limit = try concurrency_limit(rt, parent);
    var was_async = try field_is_true(rt, holder, "lastAsync");
    if (try field_is_true(rt, holder, "asyncPending")) {
        was_async = true;
        try set_field(rt, holder, "asyncPending", value_module.false_value);
    }
    if (limit == 1 and was_async) {
        try set_field(rt, holder, "lastAsync", value_module.false_value);
        const global = runtime_state.intrinsic(rt, .global_object);
        const set_immediate = try field(rt, global, "setImmediate");
        const pump = make_closure(rt, pump_children_body, "pumpChildren", 0, holder);
        _ = try function.call_function(rt, set_immediate, undefined_value, &.{pump});
        return undefined_value;
    }
    _ = state;
    try pump_children(rt, holder);
    return undefined_value;
}

//
// The immediate that pumps children after an asynchronous child.
//
pub fn pump_children_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    try pump_children(rt, holder);
    return undefined_value;
}

//
// Returns how many of a record's children run at once.
//
pub fn concurrency_limit(rt: *Runtime, parent: Value) Thrown!f64 {
    assert(value_module.is_object(parent));
    const concurrency = try field(rt, parent, "concurrency");
    if (value_module.is_boolean(concurrency)) {
        if (conversions.to_boolean(concurrency)) {
            return std.math.inf(f64);
        }
        return 1;
    }
    if (value_module.is_number(concurrency)) {
        return value_module.to_number_unchecked(concurrency);
    }
    return 1;
}

//
// Returns whether the only filter drops this child: some record in the tree
// is marked only, this child is not marked, no ancestor of it is marked, and
// its subtree holds no marked record; or its parent runs only and it is not
// marked. A child that has already started is never dropped.
//
pub fn child_is_filtered(
    rt: *Runtime,
    state: Value,
    parent: Value,
    child: Value,
) Thrown!bool {
    assert(value_module.is_object(child));
    if (try field_is_true(rt, child, "only")) {
        return false;
    }
    var ancestor = parent;
    while (ancestor != undefined_value) {
        if (try field_is_true(rt, ancestor, "only")) {
            return false;
        }
        ancestor = try field(rt, ancestor, "parent");
    }
    if (try field_is_true(rt, parent, "runOnly")) {
        return true;
    }
    const root = try node_shared.state_get(rt, state, "root");
    if (!try subtree_has_only(rt, root)) {
        return false;
    }
    if (try subtree_has_only(rt, child)) {
        return false;
    }
    return true;
}

//
// Returns whether a record or any record under it is marked only and has not
// finished.
//
pub fn subtree_has_only(rt: *Runtime, record: Value) Thrown!bool {
    assert(value_module.is_object(record));
    if (try field_is_true(rt, record, "only")) {
        return true;
    }
    const children = try field(rt, record, "children");
    const length = try node_shared.array_length(rt, children);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const child = try node_shared.array_at(rt, children, index);
        if (try subtree_has_only(rt, child)) {
            return true;
        }
    }
    return false;
}

//
// Executes one record: a suite waits for its build, runs its before hooks,
// its children and its after hooks; a test runs the beforeEach hooks of its
// enclosing suites, its function, its subtests and the afterEach hooks. A
// skipped record finishes at once. A timeout or an aborted signal cancels
// the record and lets the run go on, as node's does.
//
pub fn execute_record(rt: *Runtime, state: Value, record: Value, done: Value) Thrown!void {
    assert(value_module.is_object(record));
    assert(value_module.is_object(state));
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "record", record);
    try set_field(rt, holder, "done", done);
    try set_field(rt, holder, "settled", value_module.false_value);
    try set_field(rt, record, "execHolder", holder);
    try set_field(rt, record, "started", value_module.true_value);
    try set_status(rt, record, "running");
    try set_field(rt, record, "startMs", value_module.from_number(now_ms(rt)));
    const parent = try field(rt, record, "parent");
    const root = try node_shared.state_get(rt, state, "root");
    if (parent == root) {
        const root_error = try node_shared.state_get(rt, state, "rootBeforeError");
        if (root_error != undefined_value) {
            try record_error(rt, record, root_error);
            try finish_record(rt, state, record, holder);
            return;
        }
    }
    if (try field_is_true(rt, record, "isSkip")) {
        try finish_record(rt, state, record, holder);
        return;
    }
    const signal = try field(rt, record, "signal");
    if (signal != undefined_value) {
        const aborted = try field(rt, signal, "aborted");
        if (conversions.to_boolean(aborted)) {
            const reason = try field(rt, signal, "reason");
            try cancel_record(rt, state, record, holder, reason, true);
            return;
        }
        const abort = make_closure(rt, record_abort_body, "abort", 0, holder);
        const options = object.create_plain_object(rt);
        try set_field(rt, options, "once", value_module.true_value);
        _ = try node_shared.call_method(
            rt,
            signal,
            "addEventListener",
            &.{ text(rt, "abort"), abort, options },
        );
    }
    try arm_timeout(rt, state, record, holder);
    if (try field_equals(rt, record, "kind", "suite")) {
        const build = try field(rt, record, "buildPromise");
        if (build != undefined_value) {
            try await_value(rt, holder, build, suite_before_body);
            return;
        }
        try suite_before(rt, state, record, holder);
        return;
    }
    try run_test_body(rt, state, record, holder);
}

//
// Arms a record's timeout timer when it has a finite timeout.
//
pub fn arm_timeout(
    rt: *Runtime,
    state: Value,
    record: Value,
    holder: Value,
) Thrown!void {
    _ = state;
    assert(value_module.is_object(record));
    const timeout = try field(rt, record, "timeout");
    if (!value_module.is_number(timeout)) {
        return;
    }
    const number = value_module.to_number_unchecked(timeout);
    if (number == std.math.inf(f64)) {
        return;
    }
    const global = runtime_state.intrinsic(rt, .global_object);
    const set_timeout = try field(rt, global, "setTimeout");
    const callback = make_closure(rt, record_timeout_body, "timeout", 0, holder);
    const timer = try function.call_function(
        rt,
        set_timeout,
        undefined_value,
        &.{ callback, timeout },
    );
    try set_field(rt, holder, "timer", timer);
    assert(value_module.is_object(callback));
}

//
// A record's timeout fired: aborts its signal, cancels its unfinished
// children, runs its after hooks and finishes it as cancelled with node's
// timeout message.
//
pub fn record_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "settled")) {
        return undefined_value;
    }
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    const controller = try field(rt, record, "abortController");
    if (controller != undefined_value) {
        _ = try node_shared.call_method(rt, controller, "abort", &.{});
    } else {
        _ = try record_signal(rt, record);
        const made = try field(rt, record, "abortController");
        if (made != undefined_value) {
            _ = try node_shared.call_method(rt, made, "abort", &.{});
        }
    }
    const timeout = try field(rt, record, "timeout");
    const number = value_module.to_number_unchecked(timeout);
    const message = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "test timed out after {d}ms",
        .{@as(i64, @intFromFloat(number))},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(message);
    try set_field(rt, record, "timedOut", value_module.true_value);
    try set_field(rt, record, "failureType", text(rt, "testTimeoutFailure"));
    try cancel_record(rt, state, record, holder, text(rt, message), false);
    return undefined_value;
}

//
// A record's signal aborted: cancels it with the abort reason.
//
pub fn record_abort_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "settled")) {
        return undefined_value;
    }
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    const signal = try field(rt, record, "signal");
    var reason = undefined_value;
    if (signal != undefined_value) {
        reason = try field(rt, signal, "reason");
    }
    try set_field(rt, record, "failureType", text(rt, "testAborted"));
    try cancel_record(rt, state, record, holder, reason, true);
    return undefined_value;
}

//
// Cancels a record: records the error, cancels its unfinished children with
// node's parent message, runs its after or afterEach hooks and finishes it.
//
pub fn cancel_record(
    rt: *Runtime,
    state: Value,
    record: Value,
    holder: Value,
    reason: Value,
    aborted: bool,
) Thrown!void {
    assert(value_module.is_object(record));
    if (aborted and value_module.is_object(reason)) {
        const existing = try field(rt, reason, "failureType");
        if (existing == undefined_value) {
            try set_field(rt, reason, "failureType", text(rt, "testAborted"));
        }
    }
    try set_field(rt, record, "cancelled", value_module.true_value);
    try record_error(rt, record, reason);
    try cancel_children(rt, state, record);
    if (try field_equals(rt, record, "kind", "suite")) {
        const finish = make_closure(rt, record_finish_body, "recordFinish", 0, holder);
        try run_hooks(rt, state, record, "after", finish);
        return;
    }
    const finish = make_closure(rt, record_finish_body, "recordFinish", 0, holder);
    try run_each_hooks(rt, state, record, "afterEach", true, finish);
}

//
// Cancels every unfinished child of a record, recursively, with node's
// message for a test that did not finish before its parent.
//
pub fn cancel_children(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const children = try field(rt, record, "children");
    const length = try node_shared.array_length(rt, children);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const child = try node_shared.array_at(rt, children, index);
        if (try field_is_true(rt, child, "finished")) {
            continue;
        }
        const status = try status_bytes(rt, child);
        defer free_bytes(rt, status);
        if (std.mem.eql(u8, status, "filtered")) {
            continue;
        }
        const child_holder = try field(rt, child, "execHolder");
        if (child_holder != undefined_value) {
            try set_field(rt, child_holder, "settled", value_module.true_value);
            const timer = try field(rt, child_holder, "timer");
            if (timer != undefined_value) {
                const global = runtime_state.intrinsic(rt, .global_object);
                const clear_timeout = try field(rt, global, "clearTimeout");
                _ = try function.call_function(
                    rt,
                    clear_timeout,
                    undefined_value,
                    &.{timer},
                );
            }
        }
        try cancel_children(rt, state, child);
        try set_field(rt, child, "cancelled", value_module.true_value);
        try set_field(rt, child, "cancelledByParent", value_module.true_value);
        try set_field(rt, child, "failureType", text(rt, "cancelledByParent"));
        try record_error(
            rt,
            child,
            text(rt, "test did not finish before its parent and was cancelled"),
        );
        try set_status(rt, child, "cancelled");
        try set_field(rt, child, "finished", value_module.true_value);
        try restore_context_mocks(rt, state, child);
        const resolve = try field(rt, child, "resolvePromise");
        if (resolve != undefined_value) {
            _ = try function.call_function(rt, resolve, undefined_value, &.{undefined_value});
        }
    }
    assert(value_module.is_object(children));
}

//
// After a suite's build promise settles: runs its before hooks. A build
// rejection is recorded on the suite by await_value.
//
pub fn suite_before_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "settled")) {
        return undefined_value;
    }
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    try suite_before(rt, state, record, holder);
    return undefined_value;
}

//
// Runs a suite's before hooks, then its children, then its after hooks. When
// the suite already holds an error, from its function or a before hook, its
// children are cancelled and its after hooks still run, as node's do.
//
pub fn suite_before(
    rt: *Runtime,
    state: Value,
    record: Value,
    holder: Value,
) Thrown!void {
    assert(value_module.is_object(record));
    var context = try field(rt, record, "context");
    if (context == undefined_value) {
        context = try make_context(rt, state, record);
        try set_field(rt, record, "context", context);
    }
    const after_before = make_closure(rt, suite_children_body, "suiteChildren", 0, holder);
    try run_hooks(rt, state, record, "before", after_before);
    assert(value_module.is_object(context));
}

//
// After a suite's before hooks: executes its children, or cancels them when
// the suite holds an error, then runs its after hooks.
//
pub fn suite_children_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "settled")) {
        return undefined_value;
    }
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    const reason = try field(rt, record, "error");
    if (reason != undefined_value) {
        try cancel_children(rt, state, record);
        const finish = make_closure(rt, record_finish_body, "recordFinish", 0, holder);
        try run_hooks(rt, state, record, "after", finish);
        return undefined_value;
    }
    const after_children = make_closure(rt, suite_after_body, "suiteAfter", 0, holder);
    try execute_children(rt, state, record, after_children);
    return undefined_value;
}

//
// After a suite's children: runs its after hooks, then finishes it.
//
pub fn suite_after_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "settled")) {
        return undefined_value;
    }
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    const finish = make_closure(rt, record_finish_body, "recordFinish", 0, holder);
    try run_hooks(rt, state, record, "after", finish);
    return undefined_value;
}

//
// Finishes the record the holder carries.
//
pub fn record_finish_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "settled")) {
        return undefined_value;
    }
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    try finish_record(rt, state, record, holder);
    return undefined_value;
}

//
// Runs a test: beforeEach hooks from the outermost suite in, the test
// function with its context, any subtests it registered, then afterEach
// hooks from the innermost suite out.
//
pub fn run_test_body(
    rt: *Runtime,
    state: Value,
    record: Value,
    holder: Value,
) Thrown!void {
    assert(value_module.is_object(record));
    const context = try make_context(rt, state, record);
    try set_field(rt, record, "context", context);
    const after_children = make_closure(
        rt,
        test_after_each_body,
        "testAfterEach",
        0,
        holder,
    );
    try execute_children_waiting(rt, state, record, after_children, true);
    const call_function = make_closure(rt, test_call_body, "testCall", 0, holder);
    try run_each_hooks(rt, state, record, "beforeEach", false, call_function);
    assert(value_module.is_object(context));
}

//
// Calls the test function, awaiting a promise it returns or the done
// callback it is given when it takes two arguments, and records a throw or
// rejection as the test's error. A function that takes a callback and also
// returns a promise fails, as node's does.
//
pub fn test_call_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "settled")) {
        return undefined_value;
    }
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    const reason = try field(rt, record, "error");
    if (reason != undefined_value) {
        try test_children(rt, state, record, holder);
        return undefined_value;
    }
    const context = try field(rt, record, "context");
    const parent = try field(rt, record, "parent");
    const test_function = try field(rt, record, "fn");
    if (test_function == undefined_value) {
        try test_children(rt, state, record, holder);
        return undefined_value;
    }
    const function_length = try field(rt, test_function, "length");
    var takes_callback = false;
    if (value_module.is_number(function_length)) {
        takes_callback = value_module.to_number_unchecked(function_length) >= 2;
    }
    var arguments: []const Value = &.{context};
    var done_callback = undefined_value;
    if (takes_callback) {
        done_callback = make_closure(rt, test_done_body, "done", 1, holder);
        arguments = &.{ context, done_callback };
    }
    const previous = try node_shared.state_get(rt, state, "currentContext");
    node_shared.state_set(rt, state, "currentContext", context);
    const outcome = run_in_context(
        rt,
        state,
        record,
        parent,
        context,
        test_function,
        arguments,
    );
    node_shared.state_set(rt, state, "currentContext", previous);
    if (outcome) |value| {
        if (try is_thenable(rt, value)) {
            try set_field(rt, record, "asyncFlag", value_module.true_value);
            if (takes_callback) {
                try record_error(
                    rt,
                    record,
                    text(rt, "passed a callback but also returned a Promise"),
                );
                try resettle_if_finished(rt, state, record);
                try await_value(rt, holder, value, test_children_body);
                return undefined_value;
            }
            try await_value(rt, holder, value, test_children_body);
            return undefined_value;
        }
        if (takes_callback and !try field_is_true(rt, holder, "doneCalled")) {
            return undefined_value;
        }
        try test_children(rt, state, record, holder);
        return undefined_value;
    } else |err| {
        if (err != error.Thrown) {
            return err;
        }
        try record_error(rt, record, promise_module.take_exception(rt));
        try resettle_if_finished(rt, state, record);
        if (takes_callback and !try field_is_true(rt, holder, "doneCalled")) {
            try set_field(rt, holder, "doneCalled", value_module.true_value);
        }
        try test_children(rt, state, record, holder);
        return undefined_value;
    }
}

//
// The done callback a callback-style test is given: an error argument fails
// the test, and calling it more than once fails it, as node's does.
//
pub fn test_done_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    if (try field_is_true(rt, holder, "doneCalled")) {
        try record_error(rt, record, text(rt, "callback invoked multiple times"));
        try resettle_if_finished(rt, state, record);
        return undefined_value;
    }
    try set_field(rt, holder, "doneCalled", value_module.true_value);
    try set_field(rt, record, "asyncFlag", value_module.true_value);
    const reason = argument(call, 0);
    if (reason != undefined_value and reason != value_module.null_value) {
        try record_error(rt, record, reason);
    }
    if (try field_is_true(rt, holder, "settled")) {
        return undefined_value;
    }
    try test_children(rt, state, record, holder);
    return undefined_value;
}

//
// Awaits a value that may be a promise: calls the continuation body when it
// settles, recording a rejection on the holder's record.
//
pub fn await_value(
    rt: *Runtime,
    holder: Value,
    result: Value,
    comptime continuation: define.NativeBody,
) Thrown!void {
    assert(value_module.is_object(holder));
    if (!try is_thenable(rt, result)) {
        const next = make_closure(rt, continuation, "continuation", 0, holder);
        _ = try function.call_function(rt, next, undefined_value, &.{});
        return;
    }
    const record = try field(rt, holder, "record");
    try set_field(rt, record, "asyncFlag", value_module.true_value);
    const on_fulfilled = make_closure(rt, continuation, "continuation", 1, holder);
    try set_field(rt, holder, "onFulfilled", on_fulfilled);
    const on_rejected = make_closure(rt, await_rejected_body, "awaitRejected", 1, holder);
    const then = try field(rt, result, "then");
    _ = try function.call_function(rt, then, result, &.{ on_fulfilled, on_rejected });
    assert(value_module.is_object(on_fulfilled));
}

//
// A rejection of an awaited test, suite build or hook promise: records the
// error, then runs the continuation the holder carries.
//
pub fn await_rejected_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const record = try field(rt, holder, "record");
    const failure_type = try field(rt, holder, "failureType");
    if (failure_type != undefined_value) {
        try set_field(rt, record, "failureType", failure_type);
    }
    try record_error(rt, record, argument(call, 0));
    const on_fulfilled = try field(rt, holder, "onFulfilled");
    _ = try function.call_function(rt, on_fulfilled, undefined_value, &.{});
    return undefined_value;
}

//
// Records an error on a record, keeping the first one, as node keeps the
// first failure.
//
pub fn record_error(rt: *Runtime, record: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(record));
    const existing = try field(rt, record, "error");
    if (existing == undefined_value) {
        try set_field(rt, record, "error", reason);
    }
    assert(try field(rt, record, "error") != undefined_value);
}

//
// Settles a record again when an error arrives after it finished, as a throw
// after a synchronous done call or a second done call does: the reporter has
// not printed it yet, so the settled status is what node reports.
//
pub fn resettle_if_finished(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    assert(value_module.is_object(state));
    if (!try field_is_true(rt, record, "finished")) {
        return;
    }
    try settle_status(rt, state, record);
    assert(try field_is_true(rt, record, "finished"));
}

//
// After the test function: executes its subtests, then the afterEach hooks.
//
pub fn test_children_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "settled")) {
        return undefined_value;
    }
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    try test_children(rt, state, record, holder);
    return undefined_value;
}

//
// Executes a test's subtests, then its afterEach hooks.
//
pub fn test_children(
    rt: *Runtime,
    state: Value,
    record: Value,
    holder: Value,
) Thrown!void {
    assert(value_module.is_object(record));
    if (try field_is_true(rt, holder, "childrenStarted")) {
        return;
    }
    try set_field(rt, holder, "childrenStarted", value_module.true_value);
    const pump = try field(rt, record, "childPump");
    if (pump != undefined_value) {
        try set_field(rt, pump, "functionDone", value_module.true_value);
        try pump_children(rt, pump);
        return;
    }
    const after_children = make_closure(rt, test_after_each_body, "testAfterEach", 0, holder);
    try execute_children(rt, state, record, after_children);
    assert(value_module.is_object(after_children));
}

//
// After the subtests: runs the afterEach hooks, then finishes the test.
//
pub fn test_after_each_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "settled")) {
        return undefined_value;
    }
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    const finish = make_closure(rt, record_finish_body, "recordFinish", 0, holder);
    try run_each_hooks(rt, state, record, "afterEach", true, finish);
    return undefined_value;
}

//
// Runs the hooks named `name` on one suite in order, awaiting each, then
// calls done. A hook error is recorded on the suite and the remaining hooks
// still run, as node's do. The hook is given the suite's context.
//
pub fn run_hooks(
    rt: *Runtime,
    state: Value,
    suite: Value,
    name: []const u8,
    done: Value,
) Thrown!void {
    assert(name.len > 0);
    const hooks = try field(rt, suite, name);
    var context = try field(rt, suite, "context");
    if (context == undefined_value) {
        context = try make_context(rt, state, suite);
        try set_field(rt, suite, "context", context);
    }
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "record", suite);
    try set_field(rt, holder, "suite", suite);
    try set_field(rt, holder, "context", context);
    try set_field(rt, holder, "hooks", hooks);
    try set_field(rt, holder, "index", value_module.from_number(0));
    try set_field(rt, holder, "done", done);
    try run_hook_list(rt, holder);
    assert(value_module.is_object(holder));
}

//
// Runs hooks from the holder's index in one list.
//
pub fn run_hook_list(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    const suite = try field(rt, holder, "suite");
    const context = try field(rt, holder, "context");
    const hooks = try field(rt, holder, "hooks");
    const length = try node_shared.array_length(rt, hooks);
    const index_value = try field(rt, holder, "index");
    const index: u64 = @intFromFloat(value_module.to_number_unchecked(index_value));
    if (index >= length) {
        const done = try field(rt, holder, "done");
        _ = try function.call_function(rt, done, undefined_value, &.{});
        return;
    }
    const hook = try node_shared.array_at(rt, hooks, index);
    try set_field(rt, holder, "index", value_module.from_number(@floatFromInt(index + 1)));
    const hook_function = try field(rt, hook, "fn");
    const hook_holder = object.create_plain_object(rt);
    try set_field(rt, hook_holder, "state", state);
    try set_field(rt, hook_holder, "record", record);
    try set_field(rt, hook_holder, "listHolder", holder);
    try set_field(rt, hook_holder, "failureType", text(rt, "hookFailed"));
    const outcome = run_in_context(
        rt,
        state,
        suite,
        suite,
        context,
        hook_function,
        &.{context},
    );
    if (outcome) |value| {
        try await_value(rt, hook_holder, value, next_hook_body);
    } else |err| {
        if (err != error.Thrown) {
            return err;
        }
        try set_field(rt, record, "failureType", text(rt, "hookFailed"));
        try record_error(rt, record, promise_module.take_exception(rt));
        try run_hook_list(rt, holder);
    }
    assert(value_module.is_object(hook_holder));
}

//
// The continuation after one hook: runs the next.
//
pub fn next_hook_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const list_holder = try field(rt, holder, "listHolder");
    try run_hook_list(rt, list_holder);
    return undefined_value;
}

//
// Runs the beforeEach or afterEach hooks of every enclosing record of a
// test, outermost first for beforeEach and innermost first for afterEach, as
// node does. Each hook is given the test's context, and an error is recorded
// on the test.
//
pub fn run_each_hooks(
    rt: *Runtime,
    state: Value,
    record: Value,
    name: []const u8,
    innermost_first: bool,
    done: Value,
) Thrown!void {
    assert(name.len > 0);
    var suites: std.ArrayList(Value) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer suites.deinit(gpa);
    var current = try field(rt, record, "parent");
    while (current != undefined_value) {
        suites.append(gpa, current) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        current = try field(rt, current, "parent");
    }
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "record", record);
    try set_field(rt, holder, "name", text(rt, name));
    try set_field(rt, holder, "done", done);
    const list = node_shared.make_array(rt);
    if (innermost_first) {
        for (suites.items) |suite| {
            _ = try node_shared.array_push(rt, list, suite);
        }
    } else {
        var index = suites.items.len;
        while (index > 0) {
            index -= 1;
            _ = try node_shared.array_push(rt, list, suites.items[index]);
        }
    }
    try set_field(rt, holder, "suites", list);
    try set_field(rt, holder, "index", value_module.from_number(0));
    try run_each_suite_hooks(rt, holder);
    assert(value_module.is_object(holder));
}

//
// Runs one enclosing record's each-hooks in the holder's list, then moves to
// the next.
//
pub fn run_each_suite_hooks(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const suites = try field(rt, holder, "suites");
    const index_value = try field(rt, holder, "index");
    const index: u64 = @intFromFloat(value_module.to_number_unchecked(index_value));
    const length = try node_shared.array_length(rt, suites);
    if (index >= length) {
        const done = try field(rt, holder, "done");
        _ = try function.call_function(rt, done, undefined_value, &.{});
        return;
    }
    const suite = try node_shared.array_at(rt, suites, index);
    const name_value = try field(rt, holder, "name");
    const name = try string_bytes(rt, name_value);
    defer free_bytes(rt, name);
    const hooks = try field(rt, suite, name);
    try set_field(rt, holder, "index", value_module.from_number(@floatFromInt(index + 1)));
    const record = try field(rt, holder, "record");
    var context = try field(rt, record, "context");
    if (context == undefined_value) {
        context = try make_context(rt, state, record);
        try set_field(rt, record, "context", context);
    }
    const list_holder = object.create_plain_object(rt);
    try set_field(rt, list_holder, "state", state);
    try set_field(rt, list_holder, "record", record);
    try set_field(rt, list_holder, "suite", suite);
    try set_field(rt, list_holder, "context", context);
    try set_field(rt, list_holder, "hooks", hooks);
    try set_field(rt, list_holder, "index", value_module.from_number(0));
    const next = make_closure(rt, next_each_suite_body, "nextEachSuite", 0, holder);
    try set_field(rt, list_holder, "done", next);
    try run_hook_list(rt, list_holder);
    assert(value_module.is_object(list_holder));
}

//
// The continuation after one enclosing record's each-hooks.
//
pub fn next_each_suite_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    try run_each_suite_hooks(rt, holder);
    return undefined_value;
}

//
// Restores the mocks a record's context made, when it has a context.
//
pub fn restore_context_mocks(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const context = try field(rt, record, "context");
    if (context == undefined_value) {
        return;
    }
    if (try field_equals(rt, record, "kind", "suite")) {
        return;
    }
    const map = try node_shared.state_get(rt, state, "contextStates");
    const holder = try node_shared.call_weak_map(rt, map, "get", &.{context});
    if (holder == undefined_value) {
        return;
    }
    const mock = try field(rt, holder, "mockValue");
    if (mock != undefined_value) {
        try restore_mocks_of(rt, state, mock);
    }
    assert(value_module.is_object(holder));
}

//
// Finishes a record: settles its status, restores its mocks, queues it for
// the reporter when it is top-level, resolves its promise and calls the done
// continuation its execution holder carries.
//
pub fn finish_record(
    rt: *Runtime,
    state: Value,
    record: Value,
    holder: Value,
) Thrown!void {
    assert(value_module.is_object(record));
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "settled")) {
        return;
    }
    try set_field(rt, holder, "settled", value_module.true_value);
    const timer = try field(rt, holder, "timer");
    if (timer != undefined_value) {
        const global = runtime_state.intrinsic(rt, .global_object);
        const clear_timeout = try field(rt, global, "clearTimeout");
        _ = try function.call_function(rt, clear_timeout, undefined_value, &.{timer});
    }
    const start = try field(rt, record, "startMs");
    if (value_module.is_number(start)) {
        const duration = now_ms(rt) - value_module.to_number_unchecked(start);
        var settled_duration = duration;
        if (settled_duration < 0) {
            settled_duration = 0;
        }
        try set_field(rt, record, "durationMs", value_module.from_number(settled_duration));
    }
    try settle_status(rt, state, record);
    try set_field(rt, record, "finished", value_module.true_value);
    try restore_context_mocks(rt, state, record);
    const parent = try field(rt, record, "parent");
    const root = try node_shared.state_get(rt, state, "root");
    const late = try field(rt, record, "lateError");
    if (parent == root or late != undefined_value) {
        try queue_report(rt, state, record);
    }
    const resolve = try field(rt, record, "resolvePromise");
    if (resolve != undefined_value) {
        _ = try function.call_function(rt, resolve, undefined_value, &.{undefined_value});
    }
    const done = try field(rt, holder, "done");
    _ = try function.call_function(rt, done, undefined_value, &.{});
    assert(try field_is_true(rt, record, "finished"));
}

//
// Settles a record's status: skipped stays skipped; a cancelled record stays
// cancelled; a todo record settles as todo, holding its error when it
// failed; an error fails, unless the test expected failure; a failed child
// fails its parent; a plan mismatch fails with node's message.
//
pub fn settle_status(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const late = try field(rt, record, "lateError");
    if (late != undefined_value) {
        try record_error(rt, record, late);
    }
    if (try field_is_true(rt, record, "isSkip")) {
        try set_status(rt, record, "skipped");
        return;
    }
    const plan_expected = try field(rt, record, "planExpected");
    if (plan_expected != undefined_value) {
        const plan_count = try field(rt, record, "planCount");
        const expected = value_module.to_number_unchecked(plan_expected);
        const counted = value_module.to_number_unchecked(plan_count);
        if (expected != counted) {
            const message = std.fmt.allocPrint(
                runtime_state.system_allocator(rt),
                "plan expected {d} assertions but received {d}",
                .{ @as(i64, @intFromFloat(expected)), @as(i64, @intFromFloat(counted)) },
            ) catch unreachable;
            defer runtime_state.system_allocator(rt).free(message);
            try record_error(rt, record, text(rt, message));
        }
    }
    var failed = (try field(rt, record, "error")) != undefined_value;
    const children = try field(rt, record, "children");
    const length = try node_shared.array_length(rt, children);
    var index: u64 = 0;
    var failed_children: u64 = 0;
    while (index < length) : (index += 1) {
        const child = try node_shared.array_at(rt, children, index);
        const child_status = try status_bytes(rt, child);
        defer free_bytes(rt, child_status);
        if (std.mem.eql(u8, child_status, "failed") or
            std.mem.eql(u8, child_status, "cancelled"))
        {
            failed_children += 1;
        }
        if (try field_is_true(rt, child, "todoFailed")) {
            failed_children += 0;
        }
    }
    if (failed_children > 0) {
        failed = true;
        try set_field(rt, record, "childFailed", value_module.true_value);
        try set_field(
            rt,
            record,
            "failedChildren",
            value_module.from_number(@floatFromInt(failed_children)),
        );
    }
    if (try field_is_true(rt, record, "cancelled")) {
        try set_status(rt, record, "cancelled");
        try note_failure(rt, state, record);
        return;
    }
    if (try field_is_true(rt, record, "expectFailure")) {
        if (failed) {
            if (try field_is_true(rt, record, "isTodo")) {
                try set_status(rt, record, "todo");
                return;
            }
            try set_status(rt, record, "passed");
            return;
        }
        try set_field(rt, record, "failureType", text(rt, "expectedFailure"));
        try record_error(rt, record, text(rt, "test was expected to fail but passed"));
        if (try field_is_true(rt, record, "isTodo")) {
            try set_field(rt, record, "todoFailed", value_module.true_value);
            try set_status(rt, record, "todo");
            return;
        }
        try set_status(rt, record, "failed");
        try note_failure(rt, state, record);
        return;
    }
    if (try field_is_true(rt, record, "isTodo")) {
        if (failed) {
            try set_field(rt, record, "todoFailed", value_module.true_value);
        }
        try set_status(rt, record, "todo");
        return;
    }
    if (failed) {
        try set_status(rt, record, "failed");
        try note_failure(rt, state, record);
    } else {
        try set_status(rt, record, "passed");
    }
    assert(try field(rt, record, "status") != undefined_value);
}

//
// Notes that the run has a failure the exit code must report: a failed or
// cancelled record that is not a suite failing only through its children,
// whose children report it themselves.
//
pub fn note_failure(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const reason = try field(rt, record, "error");
    const child_failed = try field_is_true(rt, record, "childFailed");
    if (reason == undefined_value and child_failed) {
        return;
    }
    if (try field_equals(rt, record, "kind", "suite") and reason == undefined_value) {
        return;
    }
    node_shared.state_set(rt, state, "hasFailure", value_module.true_value);
    assert(value_module.is_object(state));
}

//
// Finishes the whole run on the immediate queued from beforeExit.
//
pub fn finish_run_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    try finish_run(rt, state);
    return undefined_value;
}

//
// Finishes the whole run: runs any late root after hooks, prints the
// reporter summary and the failing tests, and sets the process exit code to
// 1 when anything failed, as node does.
//
pub fn finish_run(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const late = try node_shared.state_get(rt, state, "lateAfterHooks");
    const late_length = try node_shared.array_length(rt, late);
    if (late_length > 0) {
        const root = try node_shared.state_get(rt, state, "root");
        const holder = object.create_plain_object(rt);
        try set_field(rt, holder, "state", state);
        try set_field(rt, holder, "record", root);
        try set_field(rt, holder, "suite", root);
        var context = try field(rt, root, "context");
        if (context == undefined_value) {
            context = try make_context(rt, state, root);
            try set_field(rt, root, "context", context);
        }
        try set_field(rt, holder, "context", context);
        try set_field(rt, holder, "hooks", late);
        try set_field(rt, holder, "index", value_module.from_number(0));
        const done = make_closure(rt, finish_run_body, "finishRun", 0, state);
        try set_field(rt, holder, "done", done);
        node_shared.state_set(rt, state, "lateAfterHooks", node_shared.make_array(rt));
        try run_hook_list(rt, holder);
        return;
    }
    try write_snapshot_files(rt, state);
    try flush_reporter(rt, state);
    const root = try node_shared.state_get(rt, state, "root");
    const counts = try count_records(rt, root);
    try print_summary(rt, state, root, counts);
    const has_failure = try node_shared.state_get(rt, state, "hasFailure");
    if (conversions.to_boolean(has_failure)) {
        const process = try node_shared.state_get(rt, state, "process");
        try set_field(rt, process, "exitCode", value_module.from_number(1));
    }
    assert(value_module.is_object(counts));
}

//
// Counts tests, suites, passes, failures, cancellations, skips and todos
// under a record, as the reporter's summary does: a suite counts as a suite,
// and pass, fail and cancelled count tests, with a skipped or todo suite
// counting in skipped or todo as well as in suites.
//
pub fn count_records(rt: *Runtime, root: Value) Thrown!Value {
    assert(value_module.is_object(root));
    const counts = object.create_plain_object(rt);
    const names = [_][]const u8{
        "tests", "suites", "pass", "fail", "cancelled", "skipped", "todo",
    };
    for (names) |name| {
        try set_field(rt, counts, name, value_module.from_number(0));
    }
    try count_into(rt, root, counts);
    assert(value_module.is_object(counts));
    return counts;
}

//
// Adds one record's children into the counts, recursively.
//
pub fn count_into(rt: *Runtime, record: Value, counts: Value) Thrown!void {
    assert(value_module.is_object(record));
    const children = try field(rt, record, "children");
    const length = try node_shared.array_length(rt, children);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const child = try node_shared.array_at(rt, children, index);
        const status = try status_bytes(rt, child);
        defer free_bytes(rt, status);
        if (std.mem.eql(u8, status, "filtered")) {
            continue;
        }
        if (try field_equals(rt, child, "kind", "suite")) {
            try bump_count(rt, counts, "suites");
            if (std.mem.eql(u8, status, "skipped")) {
                try bump_count(rt, counts, "skipped");
            }
            if (std.mem.eql(u8, status, "todo")) {
                try bump_count(rt, counts, "todo");
            }
        } else {
            try bump_count(rt, counts, "tests");
            if (std.mem.eql(u8, status, "passed")) {
                try bump_count(rt, counts, "pass");
            } else if (std.mem.eql(u8, status, "failed")) {
                try bump_count(rt, counts, "fail");
            } else if (std.mem.eql(u8, status, "cancelled")) {
                try bump_count(rt, counts, "cancelled");
            } else if (std.mem.eql(u8, status, "skipped")) {
                try bump_count(rt, counts, "skipped");
            } else if (std.mem.eql(u8, status, "todo")) {
                try bump_count(rt, counts, "todo");
            }
        }
        try count_into(rt, child, counts);
    }
    assert(value_module.is_object(children));
}

//
// Adds one to a count field.
//
pub fn bump_count(rt: *Runtime, counts: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    const current = try field(rt, counts, name);
    const next = value_module.to_number_unchecked(current) + 1;
    try set_field(rt, counts, name, value_module.from_number(next));
    assert(next > 0);
}

//
// Writes one line to standard output through the process stream, as the
// reporter does.
//
pub fn write_line(rt: *Runtime, state: Value, line: []const u8) Thrown!void {
    assert(value_module.is_object(state));
    const process = try node_shared.state_get(rt, state, "process");
    const stdout = try field(rt, process, "stdout");
    const with_newline = std.mem.concat(
        runtime_state.system_allocator(rt),
        u8,
        &.{ line, "\n" },
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(with_newline);
    _ = try node_shared.call_method(rt, stdout, "write", &.{text(rt, with_newline)});
    assert(value_module.is_object(stdout));
}

//
// Writes a line built from parts, for reporter lines holding a test name.
//
pub fn write_parts(rt: *Runtime, state: Value, parts: []const Value) Thrown!void {
    assert(parts.len > 0);
    var line = text(rt, "");
    for (parts) |part| {
        line = try string.concat(rt, line, part);
    }
    const bytes = try string_bytes(rt, line);
    defer free_bytes(rt, bytes);
    try write_line(rt, state, bytes);
    assert(value_module.is_string(line));
}

//
// Returns the reporter name: the NODE_TEST_REPORTER environment variable
// when it names one node gives, otherwise spec, node's default. A compiled
// program cannot receive node's --test-reporter flag, so the environment
// variable stands in its place, as docs/test.md explains.
//
pub fn reporter_name(rt: *Runtime, state: Value) Thrown![]u8 {
    assert(value_module.is_object(state));
    const process = try node_shared.state_get(rt, state, "process");
    const env = try field(rt, process, "env");
    if (value_module.is_object(env)) {
        const value = try field(rt, env, "NODE_TEST_REPORTER");
        if (value_module.is_string(value)) {
            const bytes = try string_bytes(rt, value);
            const known = [_][]const u8{ "spec", "tap", "dot", "junit" };
            for (known) |name| {
                if (std.mem.eql(u8, bytes, name)) {
                    return bytes;
                }
            }
            free_bytes(rt, bytes);
        }
    }
    return string_bytes(rt, text(rt, "spec"));
}

//
// Queues a finished top-level record for the reporter, which prints it on an
// immediate, as node's reporter stream lags behind the tests it reports.
//
pub fn queue_report(rt: *Runtime, state: Value, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const event = object.create_plain_object(rt);
    try set_field(rt, event, "kind", text(rt, "record"));
    try set_field(rt, event, "record", record);
    try queue_reporter_event(rt, state, event);
    assert(value_module.is_object(event));
}

//
// Queues a t.log message for the reporter.
//
pub fn queue_log(
    rt: *Runtime,
    state: Value,
    record: Value,
    message: Value,
) Thrown!void {
    assert(value_module.is_string(message));
    const event = object.create_plain_object(rt);
    try set_field(rt, event, "kind", text(rt, "log"));
    try set_field(rt, event, "record", record);
    try set_field(rt, event, "message", message);
    try queue_reporter_event(rt, state, event);
    assert(value_module.is_object(event));
}

//
// Adds an event to the reporter queue and schedules its printing.
//
pub fn queue_reporter_event(rt: *Runtime, state: Value, event: Value) Thrown!void {
    assert(value_module.is_object(event));
    const queue = try node_shared.state_get(rt, state, "reporterQueue");
    _ = try node_shared.array_push(rt, queue, event);
    const scheduled = try node_shared.state_get(rt, state, "reporterScheduled");
    if (!conversions.to_boolean(scheduled)) {
        node_shared.state_set(rt, state, "reporterScheduled", value_module.true_value);
        try queue_immediate(rt, state, reporter_body);
    }
    assert(value_module.is_object(queue));
}

//
// The immediate that prints the queued reporter events.
//
pub fn reporter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, "reporterScheduled", value_module.false_value);
    try flush_reporter(rt, state);
    return undefined_value;
}

//
// Prints every queued reporter event in order.
//
pub fn flush_reporter(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const queue = try node_shared.state_get(rt, state, "reporterQueue");
    const length = try node_shared.array_length(rt, queue);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const event = try node_shared.array_at(rt, queue, index);
        try print_reporter_event(rt, state, event);
    }
    try set_field(rt, queue, "length", value_module.from_number(0));
    assert(value_module.is_object(queue));
}

//
// Prints one reporter event in the chosen reporter's form. The dot reporter
// prints at the end of the run instead, from print_summary.
//
pub fn print_reporter_event(rt: *Runtime, state: Value, event: Value) Thrown!void {
    assert(value_module.is_object(event));
    const reporter = try reporter_name(rt, state);
    defer free_bytes(rt, reporter);
    if (std.mem.eql(u8, reporter, "dot")) {
        return;
    }
    const kind = try field(rt, event, "kind");
    const kind_bytes = try string_bytes(rt, kind);
    defer free_bytes(rt, kind_bytes);
    if (std.mem.eql(u8, reporter, "tap")) {
        try print_tap_header(rt, state);
    }
    if (std.mem.eql(u8, reporter, "junit")) {
        try print_junit_header(rt, state);
    }
    if (std.mem.eql(u8, kind_bytes, "log")) {
        const message = try field(rt, event, "message");
        if (std.mem.eql(u8, reporter, "tap")) {
            try write_parts(rt, state, &.{ text(rt, "# "), message });
        } else if (std.mem.eql(u8, reporter, "junit")) {
            try write_parts(rt, state, &.{ text(rt, "\t<!-- "), message, text(rt, " -->") });
        } else {
            try write_parts(rt, state, &.{ text(rt, "ℹ "), message });
        }
        return;
    }
    const record = try field(rt, event, "record");
    if (std.mem.eql(u8, reporter, "tap")) {
        const number = try next_tap_number(rt, state);
        try print_tap_record(rt, state, record, 0, number);
    } else if (std.mem.eql(u8, reporter, "junit")) {
        try print_junit_record(rt, state, record, 1);
    } else {
        try print_spec_record(rt, state, record, 0);
    }
    assert(value_module.is_object(record));
}

//
// Returns the next top-level tap number, counting from 1.
//
pub fn next_tap_number(rt: *Runtime, state: Value) Thrown!u64 {
    assert(value_module.is_object(state));
    const current = try node_shared.state_get(rt, state, "tapNumber");
    var number: u64 = 1;
    if (value_module.is_number(current)) {
        number = @as(u64, @intFromFloat(value_module.to_number_unchecked(current))) + 1;
    }
    node_shared.state_set(rt, state, "tapNumber", value_module.from_number(@floatFromInt(number)));
    assert(number >= 1);
    return number;
}

//
// Returns the note a record's reporter line carries: its skip or todo
// message, # SKIP or # TODO, or # EXPECTED FAILURE, in the form the spec
// reporter writes. The tap form writes the message after the word, which
// tap_note gives.
//
pub fn record_note(rt: *Runtime, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    if (try field_is_true(rt, record, "isSkip")) {
        const message = try field(rt, record, "skipMessage");
        if (value_module.is_string(message)) {
            return string.concat(rt, text(rt, " # "), message);
        }
        return text(rt, " # SKIP");
    }
    if (try field_is_true(rt, record, "isTodo")) {
        const message = try field(rt, record, "todoMessage");
        if (value_module.is_string(message)) {
            return string.concat(rt, text(rt, " # "), message);
        }
        return text(rt, " # TODO");
    }
    if (try field_is_true(rt, record, "expectFailure")) {
        return text(rt, " # EXPECTED FAILURE");
    }
    return text(rt, "");
}

//
// Returns the note in tap form, with the word before any message.
//
pub fn tap_note(rt: *Runtime, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    if (try field_is_true(rt, record, "isSkip")) {
        const message = try field(rt, record, "skipMessage");
        if (value_module.is_string(message)) {
            return string.concat(rt, text(rt, " # SKIP "), message);
        }
        return text(rt, " # SKIP");
    }
    if (try field_is_true(rt, record, "isTodo")) {
        const message = try field(rt, record, "todoMessage");
        if (value_module.is_string(message)) {
            return string.concat(rt, text(rt, " # TODO "), message);
        }
        return text(rt, " # TODO");
    }
    if (try field_is_true(rt, record, "expectFailure")) {
        return text(rt, " # EXPECTED FAILURE");
    }
    return text(rt, "");
}

//
// Returns the mark a record's spec line carries.
//
pub fn record_mark(rt: *Runtime, record: Value) Thrown![]const u8 {
    assert(value_module.is_object(record));
    const status = try status_bytes(rt, record);
    defer free_bytes(rt, status);
    if (std.mem.eql(u8, status, "failed") or std.mem.eql(u8, status, "cancelled")) {
        return "✖ ";
    }
    if (std.mem.eql(u8, status, "skipped")) {
        return "﹣ ";
    }
    if (try field_is_true(rt, record, "todoFailed")) {
        return "⚠ ";
    }
    return "✔ ";
}

//
// Returns whether a record has children the reporter prints.
//
pub fn has_printed_children(rt: *Runtime, record: Value) Thrown!bool {
    assert(value_module.is_object(record));
    const children = try field(rt, record, "children");
    const length = try node_shared.array_length(rt, children);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const child = try node_shared.array_at(rt, children, index);
        if (!try field_equals(rt, child, "status", "filtered")) {
            return true;
        }
    }
    return false;
}

//
// Prints a record in spec form: a suite, or a test with subtests, as a
// heading with its children indented and a closing line, and a test with its
// mark, name, duration and note, and its diagnostics under it, as node's
// spec reporter does.
//
pub fn print_spec_record(
    rt: *Runtime,
    state: Value,
    record: Value,
    depth: u64,
) Thrown!void {
    assert(value_module.is_object(record));
    if (try field_equals(rt, record, "status", "filtered")) {
        return;
    }
    const indent = try indent_text(rt, depth);
    defer free_bytes(rt, indent);
    const name = try field(rt, record, "name");
    if (try has_printed_children(rt, record)) {
        try write_parts(rt, state, &.{ text(rt, indent), text(rt, "▶ "), name });
        const children = try field(rt, record, "children");
        const length = try node_shared.array_length(rt, children);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const child = try node_shared.array_at(rt, children, index);
            try print_spec_record(rt, state, child, depth + 1);
        }
        const mark = try record_mark(rt, record);
        try write_parts(rt, state, &.{
            text(rt, indent),
            text(rt, mark),
            name,
            try duration_part(rt, record),
            try record_note(rt, record),
        });
        try print_spec_diagnostics(rt, state, record, indent);
        return;
    }
    const mark = try record_mark(rt, record);
    try write_parts(rt, state, &.{
        text(rt, indent),
        text(rt, mark),
        name,
        try duration_part(rt, record),
        try record_note(rt, record),
    });
    try print_spec_diagnostics(rt, state, record, indent);
    assert(value_module.is_string(name));
}

//
// Prints a record's diagnostics in spec form, under its line.
//
pub fn print_spec_diagnostics(
    rt: *Runtime,
    state: Value,
    record: Value,
    indent: []const u8,
) Thrown!void {
    assert(value_module.is_object(record));
    const diagnostics = try field(rt, record, "diagnostics");
    const length = try node_shared.array_length(rt, diagnostics);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const message = try node_shared.array_at(rt, diagnostics, index);
        try write_parts(rt, state, &.{ text(rt, indent), text(rt, "ℹ "), message });
    }
    assert(value_module.is_object(diagnostics));
}

//
// Returns the indentation for a nesting depth: two spaces a level.
//
pub fn indent_text(rt: *Runtime, depth: u64) Thrown![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    const made = gpa.alloc(u8, @intCast(depth * 2)) catch unreachable;
    @memset(made, ' ');
    assert(made.len == depth * 2);
    return made;
}

//
// Returns the duration part of a spec line, " (1.23ms)", or nothing for a
// test cancelled by its parent, which node gives no duration.
//
pub fn duration_part(rt: *Runtime, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    if (try field_is_true(rt, record, "cancelledByParent")) {
        return text(rt, "");
    }
    const duration = try field(rt, record, "durationMs");
    const number = value_module.to_number_unchecked(duration);
    const printed = try number_text(rt, number);
    const with_open = try string.concat(rt, text(rt, " ("), printed);
    return string.concat(rt, with_open, text(rt, "ms)"));
}

//
// Prints the end-of-run summary in the chosen reporter's form, with the
// failing tests listed for spec and dot.
//
pub fn print_summary(
    rt: *Runtime,
    state: Value,
    root: Value,
    counts: Value,
) Thrown!void {
    assert(value_module.is_object(root));
    const reporter = try reporter_name(rt, state);
    defer free_bytes(rt, reporter);
    if (std.mem.eql(u8, reporter, "tap")) {
        try print_tap_summary(rt, state, root, counts);
        return;
    }
    if (std.mem.eql(u8, reporter, "dot")) {
        try print_dot_summary(rt, state, root, counts);
        return;
    }
    if (std.mem.eql(u8, reporter, "junit")) {
        try print_junit_summary(rt, state, root, counts);
        return;
    }
    const lines = [_][]const u8{
        "tests", "suites", "pass", "fail", "cancelled", "skipped", "todo",
    };
    for (lines) |name| {
        const count = try field(rt, counts, name);
        const printed = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "ℹ {s} {d}",
            .{ name, @as(i64, @intFromFloat(value_module.to_number_unchecked(count))) },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(printed);
        try write_line(rt, state, printed);
    }
    const duration = try run_duration_ms(rt, state);
    const printed = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "ℹ duration_ms {d}",
        .{duration},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(printed);
    try write_line(rt, state, printed);
    if (try has_failing(rt, root)) {
        try write_line(rt, state, "");
        try write_line(rt, state, "✖ failing tests:");
        try print_failing(rt, state, root, false);
    }
    assert(value_module.is_object(counts));
}

//
// Returns how long the run took, from the module's creation to now, as
// node's duration_ms measures the run.
//
pub fn run_duration_ms(rt: *Runtime, state: Value) Thrown!f64 {
    assert(value_module.is_object(state));
    const started = try node_shared.state_get(rt, state, "runStartedAt");
    if (value_module.is_number(started)) {
        const duration = now_ms(rt) - value_module.to_number_unchecked(started);
        if (duration > 0) {
            return duration;
        }
    }
    return 0;
}

//
// Returns whether any record under `record` belongs in the failing list.
//
pub fn has_failing(rt: *Runtime, record: Value) Thrown!bool {
    assert(value_module.is_object(record));
    const children = try field(rt, record, "children");
    const length = try node_shared.array_length(rt, children);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const child = try node_shared.array_at(rt, children, index);
        if (try is_failing(rt, child)) {
            return true;
        }
        if (try has_failing(rt, child)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether a record belongs in the failing list: a failed or
// cancelled test, a todo test that failed, or a suite that holds an error of
// its own.
//
pub fn is_failing(rt: *Runtime, record: Value) Thrown!bool {
    assert(value_module.is_object(record));
    if (try field_equals(rt, record, "status", "filtered")) {
        return false;
    }
    if (try field_is_true(rt, record, "todoFailed")) {
        return true;
    }
    const status = try status_bytes(rt, record);
    defer free_bytes(rt, status);
    if (std.mem.eql(u8, status, "cancelled")) {
        return true;
    }
    if (!std.mem.eql(u8, status, "failed")) {
        return false;
    }
    if (try field_equals(rt, record, "kind", "test")) {
        return true;
    }
    const reason = try field(rt, record, "error");
    return reason != undefined_value;
}

//
// Prints each failing record with its error, as spec's failing list does,
// children before their suite. The dot form lists a suite that failed
// through its children too, which `include_suites` says. A compiled program
// holds no source file or line for a registration, so the "test at" line
// node prints is left out, as docs/test.md explains.
//
pub fn print_failing(
    rt: *Runtime,
    state: Value,
    record: Value,
    include_suites: bool,
) Thrown!void {
    assert(value_module.is_object(record));
    const children = try field(rt, record, "children");
    const length = try node_shared.array_length(rt, children);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const child = try node_shared.array_at(rt, children, index);
        try print_failing(rt, state, child, include_suites);
        var listed = try is_failing(rt, child);
        if (include_suites and try field_equals(rt, child, "status", "failed")) {
            listed = true;
        }
        if (listed) {
            try write_line(rt, state, "");
            const name = try field(rt, child, "name");
            const mark = try record_mark(rt, child);
            try write_parts(rt, state, &.{
                text(rt, mark),
                name,
                try duration_part(rt, child),
                try record_note(rt, child),
            });
            const printed = try error_text(rt, state, child);
            defer free_bytes(rt, printed);
            try write_line(rt, state, printed);
        }
    }
    assert(value_module.is_object(children));
}

//
// Returns a record's error in printed form: its stack when it has one,
// indented as spec indents it, otherwise its inspected value, and for a
// suite that failed through its children the subtests-failed message.
//
pub fn error_text(rt: *Runtime, state: Value, record: Value) Thrown![]u8 {
    assert(value_module.is_object(record));
    const reason = try field(rt, record, "error");
    if (reason == undefined_value) {
        const message = try subtests_failed_message(rt, record);
        const bytes = try string_bytes(rt, message);
        defer free_bytes(rt, bytes);
        return indent_lines(rt, bytes, "  ");
    }
    return reason_text(rt, state, reason);
}

//
// Returns a thrown value in printed form, indented by two spaces.
//
pub fn reason_text(rt: *Runtime, state: Value, reason: Value) Thrown![]u8 {
    assert(value_module.is_object(state));
    if (value_module.is_object(reason)) {
        const stack = try field(rt, reason, "stack");
        if (value_module.is_string(stack)) {
            const bytes = try string_bytes(rt, stack);
            defer free_bytes(rt, bytes);
            return indent_lines(rt, bytes, "  ");
        }
    }
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const printed = try function.call_function(rt, inspect, undefined_value, &.{reason});
    if (value_module.is_string(printed)) {
        const bytes = try string_bytes(rt, printed);
        defer free_bytes(rt, bytes);
        return indent_lines(rt, bytes, "  ");
    }
    return indent_lines(rt, "unknown error", "  ");
}

//
// Returns the message for a record that failed through its children:
// "1 subtest failed" or "2 subtests failed", as node gives.
//
pub fn subtests_failed_message(rt: *Runtime, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    const failed = try field(rt, record, "failedChildren");
    var count: f64 = 1;
    if (value_module.is_number(failed)) {
        count = value_module.to_number_unchecked(failed);
    }
    if (count == 1) {
        return text(rt, "'1 subtest failed'");
    }
    const printed = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "'{d} subtests failed'",
        .{@as(i64, @intFromFloat(count))},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(printed);
    return text(rt, printed);
}

//
// Indents every line of text with the prefix. The caller frees the result.
//
pub fn indent_lines(rt: *Runtime, bytes: []const u8, prefix: []const u8) Thrown![]u8 {
    assert(prefix.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var list: std.ArrayList(u8) = .empty;
    var start: usize = 0;
    while (start <= bytes.len) {
        const end = std.mem.indexOfScalarPos(u8, bytes, start, '\n') orelse bytes.len;
        list.appendSlice(gpa, prefix) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        list.appendSlice(gpa, bytes[start..end]) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        if (end == bytes.len) {
            break;
        }
        list.append(gpa, '\n') catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        start = end + 1;
    }
    assert(list.items.len >= bytes.len);
    return list.toOwnedSlice(gpa) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Prints the tap header once, before the first tap event.
//
pub fn print_tap_header(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const started = try node_shared.state_get(rt, state, "tapStarted");
    if (conversions.to_boolean(started)) {
        return;
    }
    node_shared.state_set(rt, state, "tapStarted", value_module.true_value);
    try write_line(rt, state, "TAP version 13");
    assert(value_module.is_object(state));
}

//
// Prints one record in tap form, as node's tap reporter does: a Subtest
// line, its children indented with their plan, the ok or not ok line with
// its note, the yaml details block, and its diagnostics.
//
pub fn print_tap_record(
    rt: *Runtime,
    state: Value,
    record: Value,
    depth: u64,
    number: u64,
) Thrown!void {
    assert(value_module.is_object(record));
    assert(number >= 1);
    const indent = try indent_text(rt, depth * 2);
    defer free_bytes(rt, indent);
    const name = try field(rt, record, "name");
    try write_parts(rt, state, &.{ text(rt, indent), text(rt, "# Subtest: "), name });
    if (try has_printed_children(rt, record)) {
        const printed = try print_tap_children(rt, state, record, depth + 1);
        const inner_indent = try indent_text(rt, (depth + 1) * 2);
        defer free_bytes(rt, inner_indent);
        const plan = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "{s}1..{d}",
            .{ inner_indent, printed },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(plan);
        try write_line(rt, state, plan);
    }
    var verdict: []const u8 = "ok";
    const status = try status_bytes(rt, record);
    defer free_bytes(rt, status);
    if (std.mem.eql(u8, status, "failed") or std.mem.eql(u8, status, "cancelled") or
        try field_is_true(rt, record, "todoFailed"))
    {
        verdict = "not ok";
    }
    const head = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "{s}{s} {d} - ",
        .{ indent, verdict, number },
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(head);
    try write_parts(rt, state, &.{ text(rt, head), name, try tap_note(rt, record) });
    try print_tap_details(rt, state, record, indent);
    const diagnostics = try field(rt, record, "diagnostics");
    const length = try node_shared.array_length(rt, diagnostics);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const message = try node_shared.array_at(rt, diagnostics, index);
        try write_parts(rt, state, &.{ text(rt, indent), text(rt, "# "), message });
    }
    assert(value_module.is_string(name));
}

//
// Prints tap lines for a record's children, giving how many it printed.
//
pub fn print_tap_children(
    rt: *Runtime,
    state: Value,
    record: Value,
    depth: u64,
) Thrown!u64 {
    assert(value_module.is_object(record));
    const children = try field(rt, record, "children");
    const length = try node_shared.array_length(rt, children);
    var printed: u64 = 0;
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const child = try node_shared.array_at(rt, children, index);
        if (try field_equals(rt, child, "status", "filtered")) {
            continue;
        }
        printed += 1;
        try print_tap_record(rt, state, child, depth, printed);
    }
    assert(printed <= length);
    return printed;
}

//
// Prints the yaml details block tap gives under each result. A compiled
// program holds no source file or line for a registration, so the location
// line node prints is left out, as docs/test.md explains.
//
pub fn print_tap_details(
    rt: *Runtime,
    state: Value,
    record: Value,
    indent: []const u8,
) Thrown!void {
    assert(value_module.is_object(record));
    const duration = try field(rt, record, "durationMs");
    var duration_number = value_module.to_number_unchecked(duration);
    if (try field_is_true(rt, record, "cancelledByParent")) {
        duration_number = 0;
    }
    const kind = try field(rt, record, "kind");
    const kind_bytes = try string_bytes(rt, kind);
    defer free_bytes(rt, kind_bytes);
    const head = std.mem.concat(
        runtime_state.system_allocator(rt),
        u8,
        &.{ indent, "  ---" },
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(head);
    try write_line(rt, state, head);
    const duration_line = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "{s}  duration_ms: {d}",
        .{ indent, duration_number },
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(duration_line);
    try write_line(rt, state, duration_line);
    const type_line = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "{s}  type: '{s}'",
        .{ indent, kind_bytes },
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(type_line);
    try write_line(rt, state, type_line);
    if (try is_failing(rt, record) or
        (try field_equals(rt, record, "status", "failed")))
    {
        try write_tap_error(rt, state, record, indent);
    }
    const tail = std.mem.concat(
        runtime_state.system_allocator(rt),
        u8,
        &.{ indent, "  ..." },
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(tail);
    try write_line(rt, state, tail);
    assert(value_module.is_string(kind));
}

//
// Prints the error fields of a tap details block: failureType, error, code
// and, when the error holds a stack, the stack frames.
//
pub fn write_tap_error(
    rt: *Runtime,
    state: Value,
    record: Value,
    indent: []const u8,
) Thrown!void {
    assert(value_module.is_object(record));
    const failure_type = try record_failure_type(rt, record);
    const type_line = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "{s}  failureType: '{s}'",
        .{ indent, failure_type },
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(type_line);
    try write_line(rt, state, type_line);
    const message = try record_error_message(rt, state, record);
    try write_parts(rt, state, &.{
        text(rt, indent),
        text(rt, "  error: '"),
        message,
        text(rt, "'"),
    });
    const code_line = std.mem.concat(
        runtime_state.system_allocator(rt),
        u8,
        &.{ indent, "  code: 'ERR_TEST_FAILURE'" },
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(code_line);
    try write_line(rt, state, code_line);
    const reason = try field(rt, record, "error");
    if (value_module.is_object(reason)) {
        const stack = try field(rt, reason, "stack");
        if (value_module.is_string(stack)) {
            const stack_head = std.mem.concat(
                runtime_state.system_allocator(rt),
                u8,
                &.{ indent, "  stack: |-" },
            ) catch unreachable;
            defer runtime_state.system_allocator(rt).free(stack_head);
            try write_line(rt, state, stack_head);
            const bytes = try string_bytes(rt, stack);
            defer free_bytes(rt, bytes);
            const frames = stack_frames(bytes);
            const frame_indent = std.mem.concat(
                runtime_state.system_allocator(rt),
                u8,
                &.{ indent, "    " },
            ) catch unreachable;
            defer runtime_state.system_allocator(rt).free(frame_indent);
            const indented = try indent_lines(rt, frames, frame_indent);
            defer free_bytes(rt, indented);
            try write_line(rt, state, indented);
        }
    }
    assert(value_module.is_string(message));
}

//
// Returns the stack frames of a stack text: every line after the first,
// with its leading spaces taken off, as tap prints them.
//
pub fn stack_frames(bytes: []const u8) []const u8 {
    const newline = std.mem.indexOfScalar(u8, bytes, '\n') orelse return "";
    var rest = bytes[newline + 1 ..];
    while (rest.len > 0 and rest[0] == ' ') {
        rest = rest[1..];
    }
    return rest;
}

//
// Returns a record's failure type, as tap and junit name it.
//
pub fn record_failure_type(rt: *Runtime, record: Value) Thrown![]const u8 {
    assert(value_module.is_object(record));
    const given = try field(rt, record, "failureType");
    if (value_module.is_string(given)) {
        const bytes = try string_bytes(rt, given);
        defer free_bytes(rt, bytes);
        const known = [_][]const u8{
            "testCodeFailure",    "subtestsFailed", "cancelledByParent",
            "expectedFailure",    "hookFailed",     "testTimeoutFailure",
            "testAborted",
        };
        for (known) |name| {
            if (std.mem.eql(u8, bytes, name)) {
                return name;
            }
        }
    }
    const reason = try field(rt, record, "error");
    if (reason == undefined_value and try field_is_true(rt, record, "childFailed")) {
        return "subtestsFailed";
    }
    return "testCodeFailure";
}

//
// Returns a record's error message for tap and junit.
//
pub fn record_error_message(rt: *Runtime, state: Value, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    assert(value_module.is_object(state));
    const reason = try field(rt, record, "error");
    if (reason == undefined_value) {
        const message = try subtests_failed_message(rt, record);
        const bytes = try string_bytes(rt, message);
        defer free_bytes(rt, bytes);
        if (bytes.len >= 2) {
            return text(rt, bytes[1 .. bytes.len - 1]);
        }
        return message;
    }
    if (value_module.is_string(reason)) {
        return reason;
    }
    if (value_module.is_object(reason)) {
        const message = try field(rt, reason, "message");
        if (value_module.is_string(message)) {
            return message;
        }
    }
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const printed = try function.call_function(rt, inspect, undefined_value, &.{reason});
    if (value_module.is_string(printed)) {
        return printed;
    }
    return text(rt, "unknown error");
}

//
// Prints the tap summary: the plan, the counts and the duration.
//
pub fn print_tap_summary(
    rt: *Runtime,
    state: Value,
    root: Value,
    counts: Value,
) Thrown!void {
    assert(value_module.is_object(root));
    try print_tap_header(rt, state);
    const number = try node_shared.state_get(rt, state, "tapNumber");
    var top: u64 = 0;
    if (value_module.is_number(number)) {
        top = @intFromFloat(value_module.to_number_unchecked(number));
    }
    const plan = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "1..{d}",
        .{top},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(plan);
    try write_line(rt, state, plan);
    const lines = [_][]const u8{
        "tests", "suites", "pass", "fail", "cancelled", "skipped", "todo",
    };
    for (lines) |name| {
        const count = try field(rt, counts, name);
        const printed = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "# {s} {d}",
            .{ name, @as(i64, @intFromFloat(value_module.to_number_unchecked(count))) },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(printed);
        try write_line(rt, state, printed);
    }
    const duration = try run_duration_ms(rt, state);
    const printed = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "# duration_ms {d}",
        .{duration},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(printed);
    try write_line(rt, state, printed);
    assert(value_module.is_object(counts));
}

//
// Prints the dot summary: one character a record, children before their
// parent, then the failed tests, as node's dot reporter does.
//
pub fn print_dot_summary(
    rt: *Runtime,
    state: Value,
    root: Value,
    counts: Value,
) Thrown!void {
    assert(value_module.is_object(root));
    _ = counts;
    var dots: std.ArrayList(u8) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer dots.deinit(gpa);
    try collect_dots(rt, root, &dots);
    try write_line(rt, state, dots.items);
    if (try has_failing(rt, root)) {
        try write_line(rt, state, "");
        try write_line(rt, state, "Failed tests:");
        try print_failing(rt, state, root, true);
    }
    assert(dots.items.len >= 0);
}

//
// Collects the dot character of every record under `record`, children first.
//
pub fn collect_dots(rt: *Runtime, record: Value, dots: *std.ArrayList(u8)) Thrown!void {
    assert(value_module.is_object(record));
    const children = try field(rt, record, "children");
    const length = try node_shared.array_length(rt, children);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const child = try node_shared.array_at(rt, children, index);
        if (try field_equals(rt, child, "status", "filtered")) {
            continue;
        }
        try collect_dots(rt, child, dots);
        const status = try status_bytes(rt, child);
        defer free_bytes(rt, status);
        var mark: u8 = '.';
        if (std.mem.eql(u8, status, "failed") or std.mem.eql(u8, status, "cancelled") or
            try field_is_true(rt, child, "todoFailed"))
        {
            mark = 'X';
        }
        dots.append(runtime_state.system_allocator(rt), mark) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    assert(value_module.is_object(children));
}

//
// Prints the junit header once, before the first junit event.
//
pub fn print_junit_header(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const started = try node_shared.state_get(rt, state, "junitStarted");
    if (conversions.to_boolean(started)) {
        return;
    }
    node_shared.state_set(rt, state, "junitStarted", value_module.true_value);
    try write_line(rt, state, "<?xml version=\"1.0\" encoding=\"utf-8\"?>");
    try write_line(rt, state, "<testsuites>");
    assert(value_module.is_object(state));
}

//
// Prints one record in junit form: a suite as a testsuite element holding
// its children, and a test as a testcase element, as node's junit reporter
// does. `depth` is the tab depth.
//
pub fn print_junit_record(
    rt: *Runtime,
    state: Value,
    record: Value,
    depth: u64,
) Thrown!void {
    assert(value_module.is_object(record));
    if (try field_equals(rt, record, "status", "filtered")) {
        return;
    }
    const tabs = try tab_text(rt, depth);
    defer free_bytes(rt, tabs);
    const name = try field(rt, record, "name");
    const name_bytes = try string_bytes(rt, name);
    defer free_bytes(rt, name_bytes);
    const escaped_name = try escape_xml(rt, name_bytes);
    defer free_bytes(rt, escaped_name);
    const duration = try field(rt, record, "durationMs");
    const seconds = value_module.to_number_unchecked(duration) / 1000;
    if (try field_equals(rt, record, "kind", "suite") or
        try has_printed_children(rt, record))
    {
        const direct = try field(rt, record, "children");
        const direct_length = try node_shared.array_length(rt, direct);
        var tests: f64 = 0;
        var failures: f64 = 0;
        var skipped_count: f64 = 0;
        var direct_index: u64 = 0;
        while (direct_index < direct_length) : (direct_index += 1) {
            const child = try node_shared.array_at(rt, direct, direct_index);
            if (try field_equals(rt, child, "status", "filtered")) {
                continue;
            }
            tests += 1;
            if (try field_equals(rt, child, "status", "failed") or
                try field_equals(rt, child, "status", "cancelled"))
            {
                failures += 1;
            }
            if (try field_equals(rt, child, "status", "skipped") or
                try field_equals(rt, child, "status", "todo"))
            {
                skipped_count += 1;
            }
        }
        const todo_count: f64 = 0;
        const timestamp = try junit_timestamp(rt, state);
        const timestamp_bytes = try string_bytes(rt, timestamp);
        defer free_bytes(rt, timestamp_bytes);
        const hostname = try junit_hostname(rt, state);
        const hostname_bytes = try string_bytes(rt, hostname);
        defer free_bytes(rt, hostname_bytes);
        const header = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "{s}<testsuite name=\"{s}\" time=\"{d}\" disabled=\"0\" errors=\"0\" " ++
                "tests=\"{d}\" failures=\"{d}\" skipped=\"{d}\" timestamp=\"{s}\" " ++
                "hostname=\"{s}\">",
            .{
                tabs,
                escaped_name,
                seconds,
                @as(i64, @intFromFloat(tests)),
                @as(i64, @intFromFloat(failures)),
                @as(i64, @intFromFloat(skipped_count + todo_count)),
                timestamp_bytes,
                hostname_bytes,
            },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(header);
        try write_line(rt, state, header);
        const children = try field(rt, record, "children");
        const length = try node_shared.array_length(rt, children);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const child = try node_shared.array_at(rt, children, index);
            try print_junit_record(rt, state, child, depth + 1);
        }
        const closing = std.mem.concat(
            runtime_state.system_allocator(rt),
            u8,
            &.{ tabs, "</testsuite>" },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(closing);
        try write_line(rt, state, closing);
        try print_junit_diagnostics(rt, state, record, tabs);
        return;
    }
    const parent_name_bytes = try junit_classname(rt, record);
    defer free_bytes(rt, parent_name_bytes);
    const classname: []const u8 = parent_name_bytes;
    const escaped_class = try escape_xml(rt, classname);
    defer free_bytes(rt, escaped_class);
    const file_path = try entry_file_path(rt, state);
    var file_bytes: []u8 = &.{};
    if (value_module.is_string(file_path)) {
        file_bytes = try string_bytes(rt, file_path);
    }
    defer free_bytes(rt, file_bytes);
    const escaped_file = try escape_xml(rt, file_bytes);
    defer free_bytes(rt, escaped_file);
    const status = try status_bytes(rt, record);
    defer free_bytes(rt, status);
    if (std.mem.eql(u8, status, "passed")) {
        const line = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "{s}<testcase name=\"{s}\" time=\"{d}\" classname=\"{s}\" file=\"{s}\"/>",
            .{ tabs, escaped_name, seconds, escaped_class, escaped_file },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(line);
        try write_line(rt, state, line);
    } else if (std.mem.eql(u8, status, "skipped") or std.mem.eql(u8, status, "todo")) {
        var skip_type: []const u8 = "skipped";
        if (std.mem.eql(u8, status, "todo")) {
            skip_type = "todo";
        }
        const open = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "{s}<testcase name=\"{s}\" time=\"{d}\" classname=\"{s}\" file=\"{s}\">",
            .{ tabs, escaped_name, seconds, escaped_class, escaped_file },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(open);
        try write_line(rt, state, open);
        const skipped_line = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "{s}\t<skipped type=\"{s}\" message=\"true\"/>",
            .{ tabs, skip_type },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(skipped_line);
        try write_line(rt, state, skipped_line);
        const closing = std.mem.concat(
            runtime_state.system_allocator(rt),
            u8,
            &.{ tabs, "</testcase>" },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(closing);
        try write_line(rt, state, closing);
    } else {
        const message = try record_error_message(rt, state, record);
        const message_bytes = try string_bytes(rt, message);
        defer free_bytes(rt, message_bytes);
        const escaped_message = try escape_xml(rt, message_bytes);
        defer free_bytes(rt, escaped_message);
        const open = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "{s}<testcase name=\"{s}\" time=\"{d}\" classname=\"{s}\" file=\"{s}\" " ++
                "failure=\"{s}\">",
            .{ tabs, escaped_name, seconds, escaped_class, escaped_file, escaped_message },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(open);
        try write_line(rt, state, open);
        const failure_type = try record_failure_type(rt, record);
        const failure_open = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "{s}\t<failure type=\"{s}\" message=\"{s}\">",
            .{ tabs, failure_type, escaped_message },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(failure_open);
        try write_line(rt, state, failure_open);
        const printed = try error_text(rt, state, record);
        defer free_bytes(rt, printed);
        const escaped_error = try escape_xml(rt, printed);
        defer free_bytes(rt, escaped_error);
        try write_line(rt, state, escaped_error);
        const failure_close = std.mem.concat(
            runtime_state.system_allocator(rt),
            u8,
            &.{ tabs, "\t</failure>" },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(failure_close);
        try write_line(rt, state, failure_close);
        const closing = std.mem.concat(
            runtime_state.system_allocator(rt),
            u8,
            &.{ tabs, "</testcase>" },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(closing);
        try write_line(rt, state, closing);
    }
    try print_junit_diagnostics(rt, state, record, tabs);
    assert(value_module.is_string(name));
}

//
// Returns a junit testcase's classname: the enclosing suite and test names
// joined with ".", or "test" at the top level, as node's junit reporter
// gives. The caller frees the bytes.
//
pub fn junit_classname(rt: *Runtime, record: Value) Thrown![]u8 {
    assert(value_module.is_object(record));
    var names: std.ArrayList([]u8) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer names.deinit(gpa);
    var current = try field(rt, record, "parent");
    while (current != undefined_value) {
        const name = try field(rt, current, "name");
        if (value_module.is_string(name)) {
            const length = try string_length(rt, name);
            if (length > 0) {
                const bytes = try string_bytes(rt, name);
                names.append(gpa, bytes) catch {
                    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
                };
            }
        }
        current = try field(rt, current, "parent");
    }
    if (names.items.len == 0) {
        return string_bytes(rt, text(rt, "test"));
    }
    var result: std.ArrayList(u8) = .empty;
    var index = names.items.len;
    while (index > 0) {
        index -= 1;
        if (result.items.len > 0) {
            result.append(gpa, '.') catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        }
        result.appendSlice(gpa, names.items[index]) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        free_bytes(rt, names.items[index]);
    }
    assert(result.items.len > 0);
    return result.toOwnedSlice(gpa) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Prints a record's diagnostics as junit comments.
//
pub fn print_junit_diagnostics(
    rt: *Runtime,
    state: Value,
    record: Value,
    tabs: []const u8,
) Thrown!void {
    assert(value_module.is_object(record));
    const diagnostics = try field(rt, record, "diagnostics");
    const length = try node_shared.array_length(rt, diagnostics);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const message = try node_shared.array_at(rt, diagnostics, index);
        try write_parts(rt, state, &.{
            text(rt, tabs),
            text(rt, "<!-- "),
            message,
            text(rt, " -->"),
        });
    }
    assert(value_module.is_object(diagnostics));
}

//
// Returns the tab indentation for a junit depth. The caller frees it.
//
pub fn tab_text(rt: *Runtime, depth: u64) Thrown![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    const made = gpa.alloc(u8, @intCast(depth)) catch unreachable;
    @memset(made, '\t');
    assert(made.len == depth);
    return made;
}

//
// Returns the junit timestamp: the current time as an ISO string.
//
pub fn junit_timestamp(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const date_global = try node_shared.read_global(rt, "Date");
    const made = try function.construct(rt, date_global, &.{}, date_global);
    return node_shared.call_method(rt, made, "toISOString", &.{});
}

//
// Returns the junit hostname, from node:os when the state holds it.
//
pub fn junit_hostname(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const os = try node_shared.state_get(rt, state, "os");
    if (os != undefined_value) {
        const hostname = try node_shared.call_method(rt, os, "hostname", &.{});
        if (value_module.is_string(hostname)) {
            return hostname;
        }
    }
    return text(rt, "localhost");
}

//
// Prints the junit summary: the counts as comments and the closing element.
//
pub fn print_junit_summary(
    rt: *Runtime,
    state: Value,
    root: Value,
    counts: Value,
) Thrown!void {
    assert(value_module.is_object(root));
    try print_junit_header(rt, state);
    const lines = [_][]const u8{
        "tests", "suites", "pass", "fail", "cancelled", "skipped", "todo",
    };
    for (lines) |name| {
        const count = try field(rt, counts, name);
        const printed = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "\t<!-- {s} {d} -->",
            .{ name, @as(i64, @intFromFloat(value_module.to_number_unchecked(count))) },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(printed);
        try write_line(rt, state, printed);
    }
    const duration = try run_duration_ms(rt, state);
    const printed = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "\t<!-- duration_ms {d} -->",
        .{duration},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(printed);
    try write_line(rt, state, printed);
    try write_line(rt, state, "</testsuites>");
    assert(value_module.is_object(counts));
}

//
// Escapes text for an XML attribute or element. The caller frees the result.
//
pub fn escape_xml(rt: *Runtime, bytes: []const u8) Thrown![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    var list: std.ArrayList(u8) = .empty;
    for (bytes) |byte| {
        const replacement: ?[]const u8 = switch (byte) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => "&quot;",
            '\'' => "&apos;",
            else => null,
        };
        if (replacement) |escaped| {
            list.appendSlice(gpa, escaped) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        } else {
            list.append(gpa, byte) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        }
    }
    assert(list.items.len >= bytes.len);
    return list.toOwnedSlice(gpa) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Makes the assert object node:test exports: register, which adds an
// assertion every test context's assert then holds.
//
pub fn create_assert_object(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    const register = node_shared.make_plain_function(
        rt,
        assert_register_body,
        "register",
        2,
        state,
    );
    define_enumerable(rt, made, "register", register);
    assert(value_module.is_object(made));
    return made;
}

//
// assert.register(name, fn): adds a named assertion to the registry and to
// every context assert made so far, in node's order before snapshot,
// fileSnapshot and ok.
//
pub fn assert_register_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const name = argument(call, 0);
    if (!value_module.is_string(name)) {
        return throw_invalid_arg_type(rt, state, "name", "string", name);
    }
    const assertion = argument(call, 1);
    if (!node_shared.is_function_value(rt, assertion)) {
        return throw_invalid_arg_type(rt, state, "fn", "function", assertion);
    }
    const registry = try node_shared.state_get(rt, state, "assertRegistry");
    const name_bytes = try string_bytes(rt, name);
    defer free_bytes(rt, name_bytes);
    try set_field(rt, registry, name_bytes, assertion);
    const contexts = try node_shared.state_get(rt, state, "contextAsserts");
    const length = try node_shared.array_length(rt, contexts);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const entry = try node_shared.array_at(rt, contexts, index);
        const assert_object = try field(rt, entry, "assertObject");
        const record = try field(rt, entry, "record");
        const reflect = try node_shared.read_global(rt, "Reflect");
        const tail = [_][]const u8{ "snapshot", "fileSnapshot", "ok" };
        for (tail) |tail_name| {
            _ = try node_shared.call_method(
                rt,
                reflect,
                "deleteProperty",
                &.{ assert_object, text(rt, tail_name) },
            );
        }
        const wrapped = make_assert_wrapper(rt, state, record, assertion);
        define_enumerable(rt, assert_object, name_bytes, wrapped);
        try add_assert_tail(rt, state, record, assert_object);
    }
    assert(value_module.is_object(registry));
    return undefined_value;
}

//
// Adds snapshot, fileSnapshot and ok to a context assert, in node's order
// after the registered assertions.
//
pub fn add_assert_tail(
    rt: *Runtime,
    state: Value,
    record: Value,
    assert_object: Value,
) Thrown!void {
    assert(value_module.is_object(assert_object));
    const extra = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "snapshot", .body = assert_snapshot_body },
        .{ .name = "fileSnapshot", .body = assert_file_snapshot_body },
    };
    inline for (extra) |item| {
        const holder = object.create_plain_object(rt);
        try set_field(rt, holder, "state", state);
        try set_field(rt, holder, "record", record);
        const made = make_closure(rt, item.body, "", 0, holder);
        define_enumerable(rt, assert_object, item.name, made);
    }
    const strict_assert = try node_shared.state_get(rt, state, "strictAssert");
    const ok_method = try field(rt, strict_assert, "ok");
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "record", record);
    try set_field(rt, holder, "method", ok_method);
    const ok_wrapped = make_closure(rt, assert_wrapper_body, "ok", 0, holder);
    define_enumerable(rt, assert_object, "ok", ok_wrapped);
    assert(value_module.is_object(ok_wrapped));
}

//
// Makes a test context's assert: a null-prototype object holding the strict
// assert methods, counting each call for plan, with called, callCount,
// lastCalledWith and nthCalledWith, any registered assertions, snapshot and
// fileSnapshot, and ok, in node's order. Every method has no name and length
// 0, as node's do, except ok.
//
pub fn make_context_assert(rt: *Runtime, state: Value, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    const strict_assert = try node_shared.state_get(rt, state, "strictAssert");
    const made = object.create_object(rt, value_module.null_value);
    const names = [_][]const u8{
        "deepEqual", "deepStrictEqual", "doesNotMatch", "doesNotReject",
        "doesNotThrow", "equal", "fail", "ifError", "match", "notDeepEqual",
        "notDeepStrictEqual", "notEqual", "notStrictEqual", "partialDeepStrictEqual",
        "rejects", "strictEqual", "throws",
    };
    for (names) |name| {
        const method = try field(rt, strict_assert, name);
        const wrapped = make_assert_wrapper(rt, state, record, method);
        define_enumerable(rt, made, name, wrapped);
    }
    const extra = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "called", .body = assert_called_body },
        .{ .name = "callCount", .body = assert_call_count_body },
        .{ .name = "lastCalledWith", .body = assert_last_called_body },
        .{ .name = "nthCalledWith", .body = assert_nth_called_body },
    };
    inline for (extra) |item| {
        const holder = object.create_plain_object(rt);
        try set_field(rt, holder, "state", state);
        try set_field(rt, holder, "record", record);
        const made_function = make_closure(rt, item.body, "", 0, holder);
        define_enumerable(rt, made, item.name, made_function);
    }
    const registry = try node_shared.state_get(rt, state, "assertRegistry");
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{registry});
    const key_length = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < key_length) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        const key_bytes = try string_bytes(rt, key);
        defer free_bytes(rt, key_bytes);
        const assertion = try field(rt, registry, key_bytes);
        const wrapped = make_assert_wrapper(rt, state, record, assertion);
        define_enumerable(rt, made, key_bytes, wrapped);
    }
    try add_assert_tail(rt, state, record, made);
    const entry = object.create_plain_object(rt);
    try set_field(rt, entry, "assertObject", made);
    try set_field(rt, entry, "record", record);
    const contexts = try node_shared.state_get(rt, state, "contextAsserts");
    _ = try node_shared.array_push(rt, contexts, entry);
    assert(value_module.is_object(made));
    return made;
}

//
// Wraps one assertion so each call counts toward the test's plan and runs
// with the test context as this, as node's registered assertions do.
//
pub fn make_assert_wrapper(rt: *Runtime, state: Value, record: Value, method: Value) Value {
    assert(value_module.is_object(record));
    const holder = object.create_plain_object(rt);
    node_shared.state_set(rt, holder, "state", state);
    node_shared.state_set(rt, holder, "record", record);
    node_shared.state_set(rt, holder, "method", method);
    const made = make_closure(rt, assert_wrapper_body, "", 0, holder);
    assert(value_module.is_object(made));
    return made;
}

//
// One counted assertion call.
//
pub fn assert_wrapper_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const record = try field(rt, holder, "record");
    try count_assertion(rt, record);
    const method = try field(rt, holder, "method");
    var context = try field(rt, record, "context");
    if (context == undefined_value) {
        context = call.this;
    }
    return function.call_function(rt, method, context, call.arguments);
}

//
// Counts one assertion toward the plan, for the assert methods made here.
//
pub fn count_assertion(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const counted = try field(rt, record, "planCount");
    try set_field(
        rt,
        record,
        "planCount",
        value_module.from_number(value_module.to_number_unchecked(counted) + 1),
    );
    assert(value_module.is_number(counted));
}

//
// Throws an AssertionError with the message, actual, expected and operator,
// through node:assert's AssertionError class, as node's mock assertions do.
//
pub fn throw_assertion_error(
    rt: *Runtime,
    state: Value,
    message: []const u8,
    actual: Value,
    expected: Value,
    operator: []const u8,
) Thrown {
    assert(message.len > 0);
    assert(operator.len > 0);
    const strict_assert = try node_shared.state_get(rt, state, "strictAssert");
    const assertion_error = try field(rt, strict_assert, "AssertionError");
    if (!node_shared.is_function_value(rt, assertion_error)) {
        return throw_assertion(rt, message);
    }
    const options = object.create_plain_object(rt);
    try set_field(rt, options, "message", text(rt, message));
    try set_field(rt, options, "actual", actual);
    try set_field(rt, options, "expected", expected);
    try set_field(rt, options, "operator", text(rt, operator));
    const made = try function.construct(
        rt,
        assertion_error,
        &.{options},
        assertion_error,
    );
    return runtime_state.throw_value(rt, made);
}

//
// Throws an AssertionError with the message only.
//
pub fn throw_assertion(rt: *Runtime, message: []const u8) Thrown {
    assert(message.len > 0);
    const error_global = try node_shared.read_global(rt, "Error");
    const made = try function.construct(rt, error_global, &.{text(rt, message)}, error_global);
    try set_field(rt, made, "name", text(rt, "AssertionError"));
    try set_field(rt, made, "code", text(rt, "ERR_ASSERTION"));
    return runtime_state.throw_value(rt, made);
}

//
// Returns the calls array of a mock function, or throws node's
// ERR_INVALID_ARG_TYPE when the value is not one. A mock function holds its
// calls behind its mock property, which is how node's assertions tell one.
//
pub fn mock_calls(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (node_shared.is_object_value(target)) {
        const mock = try field(rt, target, "mock");
        if (node_shared.is_object_value(mock)) {
            const calls = try field(rt, mock, "calls");
            const array_global = try node_shared.read_global(rt, "Array");
            const is_array = try node_shared.call_method(
                rt,
                array_global,
                "isArray",
                &.{calls},
            );
            if (conversions.to_boolean(is_array)) {
                return calls;
            }
        }
    }
    const expected = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, expected, text(rt, "mock function"));
    return throw_invalid_arg_type_value(rt, state, "fn", expected, target);
}

//
// t.assert.called(fn): the mock was called at least once.
//
pub fn assert_called_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    try count_assertion(rt, record);
    const calls = try mock_calls(rt, state, argument(call, 0));
    const length = try node_shared.array_length(rt, calls);
    if (length == 0) {
        return throw_assertion_error(
            rt,
            state,
            "Expected mock function to have been called",
            value_module.from_number(0),
            undefined_value,
            "called",
        );
    }
    return undefined_value;
}

//
// t.assert.callCount(fn, times): the mock was called times times.
//
pub fn assert_call_count_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    try count_assertion(rt, record);
    const calls = try mock_calls(rt, state, argument(call, 0));
    const times = argument(call, 1);
    if (!value_module.is_number(times)) {
        return throw_invalid_arg_type(rt, state, "times", "number", times);
    }
    const length = try node_shared.array_length(rt, calls);
    if (value_module.to_number_unchecked(times) != @as(f64, @floatFromInt(length))) {
        const message = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "Expected mock function to have been called {d} times, but it was " ++
                "called {d} times",
            .{ @as(i64, @intFromFloat(value_module.to_number_unchecked(times))), length },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(message);
        return throw_assertion_error(
            rt,
            state,
            message,
            value_module.from_number(@floatFromInt(length)),
            times,
            "callCount",
        );
    }
    return undefined_value;
}

//
// t.assert.lastCalledWith(fn, ...args): the last call's arguments
// deep-equal args, with node's message naming the call.
//
pub fn assert_last_called_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    try count_assertion(rt, record);
    const calls = try mock_calls(rt, state, argument(call, 0));
    const length = try node_shared.array_length(rt, calls);
    if (length == 0) {
        return throw_assertion_error(
            rt,
            state,
            "Expected mock function to have been called",
            value_module.from_number(0),
            undefined_value,
            "lastCalledWith",
        );
    }
    const last = try node_shared.array_at(rt, calls, length - 1);
    const actual = try field(rt, last, "arguments");
    const expected = node_shared.make_array(rt);
    for (call.arguments[1..]) |item| {
        _ = try node_shared.array_push(rt, expected, item);
    }
    try assert_call_arguments(rt, state, actual, expected, length);
    return undefined_value;
}

//
// t.assert.nthCalledWith(fn, n, ...args): the nth call's arguments
// deep-equal args, counting from 1.
//
pub fn assert_nth_called_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    try count_assertion(rt, record);
    const calls = try mock_calls(rt, state, argument(call, 0));
    const nth = argument(call, 1);
    if (!value_module.is_number(nth)) {
        return throw_invalid_arg_type(rt, state, "n", "number", nth);
    }
    const position = value_module.to_number_unchecked(nth);
    if (!(position >= 1 and position <= 9007199254740991)) {
        return throw_out_of_range(
            rt,
            state,
            "n",
            ">= 1 && <= 9007199254740991",
            nth,
        );
    }
    const length = try node_shared.array_length(rt, calls);
    if (position > @as(f64, @floatFromInt(length))) {
        const message = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "Expected mock function to have been called at least {d} times, but " ++
                "it was called {d} times",
            .{ @as(i64, @intFromFloat(position)), length },
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(message);
        return throw_assertion_error(
            rt,
            state,
            message,
            value_module.from_number(@floatFromInt(length)),
            nth,
            "nthCalledWith",
        );
    }
    const entry = try node_shared.array_at(rt, calls, @intFromFloat(position - 1));
    const actual = try field(rt, entry, "arguments");
    const expected = node_shared.make_array(rt);
    for (call.arguments[2..]) |item| {
        _ = try node_shared.array_push(rt, expected, item);
    }
    try assert_call_arguments(rt, state, actual, expected, @intFromFloat(position));
    return undefined_value;
}

//
// Checks a mock call's arguments against the expected ones with
// deepStrictEqual, giving the error node's message for the call when they
// differ.
//
pub fn assert_call_arguments(
    rt: *Runtime,
    state: Value,
    actual: Value,
    expected: Value,
    call_number: u64,
) Thrown!void {
    assert(call_number >= 1);
    const strict_assert = try node_shared.state_get(rt, state, "strictAssert");
    const deep = try field(rt, strict_assert, "deepStrictEqual");
    const outcome = function.call_function(
        rt,
        deep,
        undefined_value,
        &.{ actual, expected },
    );
    if (outcome) |_| {
        return;
    } else |err| {
        if (err != error.Thrown) {
            return err;
        }
        const reason = promise_module.take_exception(rt);
        const head = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "Expected call {d} of mock function to have been called with:\n",
            .{call_number},
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(head);
        var message = text(rt, head);
        if (value_module.is_object(reason)) {
            const reason_message = try field(rt, reason, "message");
            if (value_module.is_string(reason_message)) {
                const bytes = try string_bytes(rt, reason_message);
                defer free_bytes(rt, bytes);
                const marker = "Expected values to be strictly deep-equal:\n";
                var rest: []const u8 = bytes;
                if (std.mem.startsWith(u8, bytes, marker)) {
                    rest = bytes[marker.len..];
                }
                message = try string.concat(rt, message, text(rt, rest));
            }
            try set_field(rt, reason, "message", message);
        }
        return runtime_state.throw_value(rt, reason);
    }
}

//
// Makes the snapshot object: setDefaultSnapshotSerializers and
// setResolveSnapshotPath, in node's order.
//
pub fn create_snapshot(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    const serializers = node_shared.make_plain_function(
        rt,
        snapshot_serializers_body,
        "setDefaultSnapshotSerializers",
        1,
        state,
    );
    define_enumerable(rt, made, "setDefaultSnapshotSerializers", serializers);
    const resolve_path = node_shared.make_plain_function(
        rt,
        snapshot_resolve_path_body,
        "setResolveSnapshotPath",
        1,
        state,
    );
    define_enumerable(rt, made, "setResolveSnapshotPath", resolve_path);
    assert(value_module.is_object(made));
    return made;
}

//
// Validates a serializers array under the name `name`.
//
pub fn validate_serializers(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    serializers: Value,
) Thrown!void {
    assert(name.len > 0);
    const array_global = try node_shared.read_global(rt, "Array");
    const is_array = try node_shared.call_method(rt, array_global, "isArray", &.{serializers});
    if (!conversions.to_boolean(is_array)) {
        return throw_invalid_arg_type(rt, state, name, "Array", serializers);
    }
    const length = try node_shared.array_length(rt, serializers);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const serializer = try node_shared.array_at(rt, serializers, index);
        if (!node_shared.is_function_value(rt, serializer)) {
            const printed = std.fmt.allocPrint(
                runtime_state.system_allocator(rt),
                "{s}[{d}]",
                .{ name, index },
            ) catch unreachable;
            defer runtime_state.system_allocator(rt).free(printed);
            return throw_invalid_arg_type(rt, state, printed, "function", serializer);
        }
    }
    assert(value_module.is_object(serializers));
}

//
// snapshot.setDefaultSnapshotSerializers(serializers): sets the functions
// that turn a value into its snapshot text, tried in order.
//
pub fn snapshot_serializers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const serializers = argument(call, 0);
    try validate_serializers(rt, state, "serializers", serializers);
    node_shared.state_set(rt, state, "snapshotSerializers", serializers);
    return undefined_value;
}

//
// snapshot.setResolveSnapshotPath(fn): sets the function that gives the
// snapshot file path for a test file.
//
pub fn snapshot_resolve_path_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const resolver = argument(call, 0);
    if (!node_shared.is_function_value(rt, resolver)) {
        return throw_invalid_arg_type(rt, state, "fn", "function", resolver);
    }
    node_shared.state_set(rt, state, "resolveSnapshotPath", resolver);
    return undefined_value;
}

//
// Reads the serializers option of a snapshot assertion, validating the
// options object, and gives the serializers to use: the option's, or the
// default ones.
//
pub fn snapshot_options_serializers(
    rt: *Runtime,
    state: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (options == undefined_value) {
        return node_shared.state_get(rt, state, "snapshotSerializers");
    }
    if (!node_shared.is_object_value(options)) {
        return throw_invalid_arg_type(rt, state, "options", "object", options);
    }
    const serializers = try field(rt, options, "serializers");
    if (serializers == undefined_value) {
        return node_shared.state_get(rt, state, "snapshotSerializers");
    }
    try validate_serializers(rt, state, "options.serializers", serializers);
    return serializers;
}

//
// Serialises a value for a snapshot: the serializers first, each giving a
// string or undefined to pass to the next, then node's default, which is
// JSON.stringify with two-space indent, or "undefined" when that gives
// undefined.
//
pub fn serialize_snapshot(
    rt: *Runtime,
    state: Value,
    serializers: Value,
    value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const length = try node_shared.array_length(rt, serializers);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const serializer = try node_shared.array_at(rt, serializers, index);
        const printed = try function.call_function(rt, serializer, undefined_value, &.{value});
        if (value_module.is_string(printed)) {
            return printed;
        }
    }
    const json = try node_shared.read_global(rt, "JSON");
    const printed = try node_shared.call_method(
        rt,
        json,
        "stringify",
        &.{ value, undefined_value, value_module.from_number(2) },
    );
    if (value_module.is_string(printed)) {
        return printed;
    }
    return text(rt, "undefined");
}

//
// t.assert.snapshot(value, options): compares the serialised value, wrapped
// in newlines as node wraps it, with the stored snapshot under the test's
// full name and a counter. Setting NODE_TEST_UPDATE_SNAPSHOTS in the
// environment writes snapshots at the end of the run, replacing node's
// --test-update-snapshots flag, which a compiled program cannot receive.
//
pub fn assert_snapshot_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    try count_assertion(rt, record);
    const serializers = try snapshot_options_serializers(rt, state, argument(call, 1));
    const serialized = try serialize_snapshot(rt, state, serializers, argument(call, 0));
    const wrapped = try wrap_snapshot(rt, serialized);
    const key = try snapshot_key(rt, record);
    const path = try snapshot_file_path(rt, state);
    const file = try snapshot_file(rt, state, path);
    if (try update_snapshots(rt, state)) {
        const entries = try field(rt, file, "updated");
        const key_bytes = try string_bytes(rt, key);
        defer free_bytes(rt, key_bytes);
        try set_field(rt, entries, key_bytes, wrapped);
        const order = try field(rt, file, "order");
        if (!try array_holds_text(rt, order, key)) {
            _ = try node_shared.array_push(rt, order, key);
        }
        return undefined_value;
    }
    const read_error = try field(rt, file, "readError");
    if (read_error != undefined_value) {
        return throw_snapshot_read_error(rt, state, path, read_error);
    }
    const stored = try field(rt, file, "stored");
    const key_bytes = try string_bytes(rt, key);
    defer free_bytes(rt, key_bytes);
    const existing = try field(rt, stored, key_bytes);
    if (existing == undefined_value) {
        return throw_snapshot_not_found(rt, state, path, key);
    }
    try assert_snapshot_equal(rt, state, wrapped, existing);
    return undefined_value;
}

//
// Returns whether an array of strings holds `value`.
//
pub fn array_holds_text(rt: *Runtime, list: Value, value: Value) Thrown!bool {
    assert(value_module.is_string(value));
    const length = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const item = try node_shared.array_at(rt, list, index);
        if (try values_equal_text(rt, item, value)) {
            return true;
        }
    }
    return false;
}

//
// Wraps serialised snapshot text in newlines, as node stores it.
//
pub fn wrap_snapshot(rt: *Runtime, serialized: Value) Thrown!Value {
    assert(value_module.is_string(serialized));
    const head = try string.concat(rt, text(rt, "\n"), serialized);
    return string.concat(rt, head, text(rt, "\n"));
}

//
// Compares snapshot text with strictEqual, so a mismatch gives node's
// AssertionError with its diff.
//
pub fn assert_snapshot_equal(
    rt: *Runtime,
    state: Value,
    actual: Value,
    expected: Value,
) Thrown!void {
    assert(value_module.is_string(actual));
    const strict_assert = try node_shared.state_get(rt, state, "strictAssert");
    const strict_equal = try field(rt, strict_assert, "strictEqual");
    _ = try function.call_function(
        rt,
        strict_equal,
        undefined_value,
        &.{ actual, expected },
    );
    assert(value_module.is_string(expected));
}

//
// Returns whether two string values hold the same text.
//
pub fn values_equal_text(rt: *Runtime, left: Value, right: Value) Thrown!bool {
    if (!value_module.is_string(left) or !value_module.is_string(right)) {
        return false;
    }
    const left_bytes = try string_bytes(rt, left);
    defer free_bytes(rt, left_bytes);
    const right_bytes = try string_bytes(rt, right);
    defer free_bytes(rt, right_bytes);
    return std.mem.eql(u8, left_bytes, right_bytes);
}

//
// The snapshot key for a test: its full name and a counter for its snapshot
// assertions, counting from 1, as node keys them.
//
pub fn snapshot_key(rt: *Runtime, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    const full = try full_name(rt, record);
    const counted = try field(rt, record, "snapshotCount");
    var count: f64 = 1;
    if (value_module.is_number(counted)) {
        count = value_module.to_number_unchecked(counted) + 1;
    }
    try set_field(rt, record, "snapshotCount", value_module.from_number(count));
    const suffix = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        " {d}",
        .{@as(i64, @intFromFloat(count))},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(suffix);
    return string.concat(rt, full, text(rt, suffix));
}

//
// Returns the snapshot file path: the resolver's answer for the entry file,
// or the entry file with .snapshot added, or test.snapshot in the working
// directory when the program was given no entry file.
//
pub fn snapshot_file_path(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const resolver = try node_shared.state_get(rt, state, "resolveSnapshotPath");
    const entry = try entry_file_path(rt, state);
    if (resolver != undefined_value) {
        const resolved = try function.call_function(rt, resolver, undefined_value, &.{entry});
        if (value_module.is_string(resolved)) {
            return resolved;
        }
        return throw_invalid_arg_type(rt, state, "path", "string", resolved);
    }
    if (entry != undefined_value) {
        return string.concat(rt, entry, text(rt, ".snapshot"));
    }
    return text(rt, "test.snapshot");
}

//
// Returns whether snapshots update: NODE_TEST_UPDATE_SNAPSHOTS in the
// environment, replacing node's --test-update-snapshots flag, which a
// compiled program cannot receive. Documented in docs/test.md.
//
pub fn update_snapshots(rt: *Runtime, state: Value) Thrown!bool {
    assert(value_module.is_object(state));
    const process = try node_shared.state_get(rt, state, "process");
    const env = try field(rt, process, "env");
    if (value_module.is_object(env)) {
        const value = try field(rt, env, "NODE_TEST_UPDATE_SNAPSHOTS");
        if (value_module.is_string(value)) {
            return true;
        }
    }
    return false;
}

//
// Returns the snapshot file record for a path, reading and parsing it once:
// the stored entries, the entries written in update mode in order, and the
// read error when the file cannot be read.
//
pub fn snapshot_file(rt: *Runtime, state: Value, path: Value) Thrown!Value {
    assert(value_module.is_string(path));
    var files = try node_shared.state_get(rt, state, "snapshotFiles");
    if (files == undefined_value) {
        files = object.create_plain_object(rt);
        node_shared.state_set(rt, state, "snapshotFiles", files);
    }
    const path_bytes = try string_bytes(rt, path);
    defer free_bytes(rt, path_bytes);
    const existing = try field(rt, files, path_bytes);
    if (existing != undefined_value) {
        return existing;
    }
    const file = object.create_plain_object(rt);
    try set_field(rt, file, "path", path);
    try set_field(rt, file, "stored", object.create_plain_object(rt));
    try set_field(rt, file, "updated", object.create_plain_object(rt));
    try set_field(rt, file, "order", node_shared.make_array(rt));
    try set_field(rt, file, "readError", undefined_value);
    const fs = try node_shared.state_get(rt, state, "fs");
    const outcome = node_shared.call_method(
        rt,
        fs,
        "readFileSync",
        &.{ path, text(rt, "utf8") },
    );
    if (outcome) |content| {
        if (value_module.is_string(content)) {
            const stored = try field(rt, file, "stored");
            try parse_snapshot_content(rt, stored, content);
        }
    } else |err| {
        if (err != error.Thrown) {
            return err;
        }
        const reason = promise_module.take_exception(rt);
        try set_field(rt, file, "readError", reason);
    }
    try set_field(rt, files, path_bytes, file);
    assert(value_module.is_object(file));
    return file;
}

//
// Parses exports[`key`] = `value`; entries from snapshot file text, taking
// the escapes node writes off the key and the value.
//
pub fn parse_snapshot_content(rt: *Runtime, stored: Value, content: Value) Thrown!void {
    assert(value_module.is_object(stored));
    const bytes = try string_bytes(rt, content);
    defer free_bytes(rt, bytes);
    var rest = bytes;
    while (std.mem.indexOf(u8, rest, "exports[`")) |start| {
        rest = rest[start + 9 ..];
        const key_end = snapshot_entry_end(rest) orelse break;
        const key = try unescape_snapshot(rt, rest[0..key_end]);
        defer free_bytes(rt, key);
        rest = rest[key_end..];
        const value_start = std.mem.indexOf(u8, rest, "= `") orelse break;
        rest = rest[value_start + 3 ..];
        const value_end = snapshot_entry_end(rest) orelse break;
        const value = try unescape_snapshot(rt, rest[0..value_end]);
        defer free_bytes(rt, value);
        try set_field(rt, stored, key, text(rt, value));
        rest = rest[value_end..];
    }
    assert(value_module.is_string(content));
}

//
// Returns where a snapshot entry's backtick-quoted text ends: the first
// backtick that is not escaped, or null when there is none.
//
pub fn snapshot_entry_end(bytes: []const u8) ?usize {
    var index: usize = 0;
    while (index < bytes.len) : (index += 1) {
        if (bytes[index] == '\\') {
            index += 1;
            continue;
        }
        if (bytes[index] == '`') {
            return index;
        }
    }
    return null;
}

//
// Takes the escapes node writes in snapshot text off: a backslash before a
// backtick, a dollar-brace or a backslash gives that text. The caller frees
// the result.
//
pub fn unescape_snapshot(rt: *Runtime, bytes: []const u8) Thrown![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    var list: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < bytes.len) : (index += 1) {
        if (bytes[index] == '\\' and index + 1 < bytes.len) {
            const next = bytes[index + 1];
            if (next == '`' or next == '\\' or next == '$') {
                list.append(gpa, next) catch {
                    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
                };
                index += 1;
                continue;
            }
        }
        list.append(gpa, bytes[index]) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    assert(list.items.len <= bytes.len);
    return list.toOwnedSlice(gpa) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Escapes snapshot text as node writes it: a backslash before each backtick,
// dollar-brace and backslash. The caller frees the result.
//
pub fn escape_snapshot(rt: *Runtime, bytes: []const u8) Thrown![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    var list: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < bytes.len) : (index += 1) {
        const byte = bytes[index];
        var escape = byte == '`' or byte == '\\';
        if (byte == '$' and index + 1 < bytes.len and bytes[index + 1] == '{') {
            escape = true;
        }
        if (escape) {
            list.append(gpa, '\\') catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        }
        list.append(gpa, byte) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    assert(list.items.len >= bytes.len);
    return list.toOwnedSlice(gpa) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Writes every snapshot file the run updated, with only the entries the run
// wrote, in order, as node's --test-update-snapshots does at the end.
//
pub fn write_snapshot_files(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (!try update_snapshots(rt, state)) {
        return;
    }
    const files = try node_shared.state_get(rt, state, "snapshotFiles");
    if (files == undefined_value) {
        return;
    }
    const object_global = try node_shared.read_global(rt, "Object");
    const paths = try node_shared.call_method(rt, object_global, "keys", &.{files});
    const path_length = try node_shared.array_length(rt, paths);
    var path_index: u64 = 0;
    while (path_index < path_length) : (path_index += 1) {
        const path = try node_shared.array_at(rt, paths, path_index);
        const path_bytes = try string_bytes(rt, path);
        defer free_bytes(rt, path_bytes);
        const file = try field(rt, files, path_bytes);
        const order = try field(rt, file, "order");
        const order_length = try node_shared.array_length(rt, order);
        if (order_length == 0) {
            continue;
        }
        const updated = try field(rt, file, "updated");
        var content = text(rt, "");
        var index: u64 = 0;
        while (index < order_length) : (index += 1) {
            const key = try node_shared.array_at(rt, order, index);
            const key_bytes = try string_bytes(rt, key);
            defer free_bytes(rt, key_bytes);
            const escaped_key = try escape_snapshot(rt, key_bytes);
            defer free_bytes(rt, escaped_key);
            const value = try field(rt, updated, key_bytes);
            const value_bytes = try string_bytes(rt, value);
            defer free_bytes(rt, value_bytes);
            const escaped_value = try escape_snapshot(rt, value_bytes);
            defer free_bytes(rt, escaped_value);
            if (index > 0) {
                content = try string.concat(rt, content, text(rt, "\n"));
            }
            content = try string.concat(rt, content, text(rt, "exports[`"));
            content = try string.concat(rt, content, text(rt, escaped_key));
            content = try string.concat(rt, content, text(rt, "`] = `"));
            content = try string.concat(rt, content, text(rt, escaped_value));
            content = try string.concat(rt, content, text(rt, "`;\n"));
        }
        const fs = try node_shared.state_get(rt, state, "fs");
        _ = try node_shared.call_method(rt, fs, "writeFileSync", &.{ path, content });
    }
    assert(value_module.is_object(files));
}

//
// Throws ERR_INVALID_STATE for a snapshot file that cannot be read, with
// node's message, cause and filename.
//
pub fn throw_snapshot_read_error(
    rt: *Runtime,
    state: Value,
    path: Value,
    cause: Value,
) Thrown {
    assert(value_module.is_string(path));
    const path_bytes = try string_bytes(rt, path);
    defer free_bytes(rt, path_bytes);
    const message = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "Cannot read snapshot file '{s}.' Missing snapshots can be generated by " ++
            "rerunning the command with the --test-update-snapshots flag.",
        .{path_bytes},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(message);
    const made = try make_invalid_state(rt, state, message);
    try set_field(rt, made, "cause", cause);
    try set_field(rt, made, "filename", path);
    return runtime_state.throw_value(rt, made);
}

//
// Throws ERR_INVALID_STATE for a snapshot that is not in its file, with
// node's message, snapshot and filename.
//
pub fn throw_snapshot_not_found(
    rt: *Runtime,
    state: Value,
    path: Value,
    key: Value,
) Thrown {
    assert(value_module.is_string(path));
    assert(value_module.is_string(key));
    const path_bytes = try string_bytes(rt, path);
    defer free_bytes(rt, path_bytes);
    const key_bytes = try string_bytes(rt, key);
    defer free_bytes(rt, key_bytes);
    const message = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "Snapshot '{s}' not found in '{s}.' Missing snapshots can be generated " ++
            "by rerunning the command with the --test-update-snapshots flag.",
        .{ key_bytes, path_bytes },
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(message);
    const made = try make_invalid_state(rt, state, message);
    try set_field(rt, made, "snapshot", key);
    try set_field(rt, made, "filename", path);
    return runtime_state.throw_value(rt, made);
}

//
// Makes an ERR_INVALID_STATE error with the message, without throwing it.
//
pub fn make_invalid_state(rt: *Runtime, state: Value, message: []const u8) Thrown!Value {
    assert(message.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_STATE");
    const made = try node_shared.make_node_error(rt, constructor, &.{text(rt, message)});
    assert(value_module.is_object(made));
    return made;
}

//
// Throws ERR_INVALID_STATE with node's message form.
//
pub fn throw_invalid_state(rt: *Runtime, state: Value, message: []const u8) Thrown {
    assert(message.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_STATE");
    return node_shared.throw_node_error(rt, constructor, &.{text(rt, message)});
}

//
// t.assert.fileSnapshot(value, path, options): compares the serialised value
// with the file at path, writing it when snapshots update.
//
pub fn assert_file_snapshot_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const record = try field(rt, holder, "record");
    try count_assertion(rt, record);
    const path = argument(call, 1);
    if (!value_module.is_string(path)) {
        return throw_invalid_arg_type(rt, state, "path", "string", path);
    }
    const serializers = try snapshot_options_serializers(rt, state, argument(call, 2));
    const serialized = try serialize_snapshot(rt, state, serializers, argument(call, 0));
    const fs = try node_shared.state_get(rt, state, "fs");
    if (try update_snapshots(rt, state)) {
        _ = try node_shared.call_method(rt, fs, "writeFileSync", &.{ path, serialized });
        return undefined_value;
    }
    const outcome = node_shared.call_method(
        rt,
        fs,
        "readFileSync",
        &.{ path, text(rt, "utf8") },
    );
    if (outcome) |content| {
        try assert_snapshot_equal(rt, state, serialized, content);
        return undefined_value;
    } else |err| {
        if (err != error.Thrown) {
            return err;
        }
        const reason = promise_module.take_exception(rt);
        return throw_snapshot_read_error(rt, state, path, reason);
    }
}

//
// Throws a TypeError with the message, as node's class constructors and
// detached mock methods do.
//
pub fn throw_type_error(rt: *Runtime, message: []const u8) Thrown {
    assert(message.len > 0);
    const constructor = try node_shared.read_global(rt, "TypeError");
    const made = try function.construct(
        rt,
        constructor,
        &.{text(rt, message)},
        constructor,
    );
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Registers the holder holding an instance's state in the mock WeakMap, so
// the instance itself holds no properties of its own, as node's mock
// instances hold none.
//
pub fn register_mock_holder(
    rt: *Runtime,
    state: Value,
    instance: Value,
    holder: Value,
) Thrown!void {
    assert(value_module.is_object(instance));
    assert(value_module.is_object(holder));
    const map = try node_shared.state_get(rt, state, "mockStates");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, holder });
    assert(value_module.is_object(map));
}

//
// Returns the holder of a mock instance, or throws the TypeError node throws
// for a detached mock method, naming the class it was read from.
//
pub fn mock_holder(
    rt: *Runtime,
    state: Value,
    instance: Value,
    class_name: []const u8,
) Thrown!Value {
    assert(class_name.len > 0);
    if (value_module.is_object(instance)) {
        const map = try node_shared.state_get(rt, state, "mockStates");
        const holder = try node_shared.call_weak_map(rt, map, "get", &.{instance});
        if (holder != undefined_value) {
            assert(value_module.is_object(holder));
            return holder;
        }
    }
    const message = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "Cannot read properties of undefined (reading '{s}')",
        .{class_name},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(message);
    return throw_type_error(rt, message);
}

//
// Returns the MockTracker prototype, made once and kept in the state, with
// node's timers getter and methods in node's order.
//
pub fn mock_tracker_prototype(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const existing = try node_shared.state_get(rt, state, "mockPrototype");
    if (existing != undefined_value) {
        return existing;
    }
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        mock_constructor_body,
        "MockTracker",
        0,
        prototype,
        0,
        state,
    );
    node_shared.state_set(rt, state, "mockPrototype", prototype);
    _ = node_shared.define_accessor_on(
        rt,
        prototype,
        "timers",
        mock_timers_body,
        null,
        state,
        false,
    );
    const methods = [_]struct {
        name: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{ .name = "fn", .body = mock_fn_body, .length = 0 },
        .{ .name = "method", .body = mock_method_body, .length = 2 },
        .{ .name = "getter", .body = mock_getter_body, .length = 2 },
        .{ .name = "setter", .body = mock_setter_body, .length = 2 },
        .{ .name = "property", .body = mock_property_body, .length = 3 },
        .{ .name = "reset", .body = mock_reset_body, .length = 0 },
        .{ .name = "restoreAll", .body = mock_restore_all_body, .length = 0 },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(
            rt,
            prototype,
            method.name,
            method.body,
            method.length,
            state,
            false,
        );
    }
    assert(value_module.is_object(constructor));
    return prototype;
}

//
// Makes a mock object: node's MockTracker, whose restores are its own, so a
// test context's mock restores apart from the top-level one.
//
pub fn create_mock(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const prototype = try mock_tracker_prototype(rt, state);
    const mock = object.create_object(rt, prototype);
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "restores", node_shared.make_array(rt));
    try set_field(rt, holder, "mockFunctions", node_shared.make_array(rt));
    const timers = try create_mock_timers(rt, state);
    try set_field(rt, holder, "timersValue", timers);
    try register_mock_holder(rt, state, mock, holder);
    assert(value_module.is_object(mock));
    return mock;
}

//
// The MockTracker constructor: with new it makes a tracker, and without new
// it throws as a class constructor does, as node's does.
//
pub fn mock_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    try node_shared.require_new(rt, call, "MockTracker");
    return create_mock(rt, state);
}

//
// mock.timers: the timers object of this tracker.
//
pub fn mock_timers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try mock_holder(rt, state, call.this, "MockTracker");
    return field(rt, holder, "timersValue");
}

//
// Returns the MockFunctionContext prototype, made once and kept in the
// state, with node's calls getter and methods in node's order.
//
pub fn mock_context_prototype(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const existing = try node_shared.state_get(rt, state, "mockContextPrototype");
    if (existing != undefined_value) {
        return existing;
    }
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        mock_context_constructor_body,
        "MockFunctionContext",
        3,
        prototype,
        0,
        state,
    );
    node_shared.state_set(rt, state, "mockContextPrototype", prototype);
    _ = node_shared.define_accessor_on(
        rt,
        prototype,
        "calls",
        mock_calls_body,
        null,
        state,
        false,
    );
    const methods = [_]struct {
        name: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{ .name = "callCount", .body = mock_call_count_body, .length = 0 },
        .{
            .name = "mockImplementation",
            .body = mock_implementation_body,
            .length = 1,
        },
        .{
            .name = "mockImplementationOnce",
            .body = mock_implementation_once_body,
            .length = 2,
        },
        .{ .name = "mockReturnValue", .body = mock_return_value_body, .length = 1 },
        .{
            .name = "mockResolvedValue",
            .body = mock_resolved_value_body,
            .length = 1,
        },
        .{
            .name = "mockRejectedValue",
            .body = mock_rejected_value_body,
            .length = 1,
        },
        .{ .name = "mockThrownValue", .body = mock_thrown_value_body, .length = 1 },
        .{ .name = "restore", .body = mock_restore_body, .length = 0 },
        .{ .name = "resetCalls", .body = mock_reset_calls_body, .length = 0 },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(
            rt,
            prototype,
            method.name,
            method.body,
            method.length,
            state,
            false,
        );
    }
    assert(value_module.is_object(constructor));
    return prototype;
}

//
// The MockFunctionContext constructor: with new it makes a context with no
// calls, and without new it throws as a class constructor does.
//
pub fn mock_context_constructor_body(
    rt: *Runtime,
    call: *const NativeCall,
) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    try node_shared.require_new(rt, call, "MockFunctionContext");
    const made = try node_shared.begin_construct(rt, call);
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "calls", node_shared.make_array(rt));
    try set_field(rt, holder, "onceQueue", node_shared.make_array(rt));
    try register_mock_holder(rt, state, made, holder);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the holder of the mock context a method was called on.
//
pub fn mock_context_holder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    return mock_holder(rt, state, call.this, "MockFunctionContext");
}

//
// mock.calls: the recorded calls.
//
pub fn mock_calls_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try mock_context_holder(rt, call);
    return field(rt, holder, "calls");
}

//
// Makes a native function carrying `holder`, with the given name and length,
// constructable with a prototype property when `constructable` is set, as a
// mock function made by mock.fn is, and not otherwise, as a method mock is.
//
pub fn make_mock_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: Value,
    length: u32,
    holder: Value,
    constructable: bool,
) Value {
    assert(value_module.is_string(name));
    assert(value_module.is_object(holder));
    const made = function.create_native_function(
        rt,
        define.native_code(body),
        name,
        length,
        .{ .constructor = constructable },
    );
    define.slots_of(made)[0] = holder;
    if (constructable) {
        const prototype = object.create_plain_object(rt);
        object.define_builtin_property(
            rt,
            prototype,
            runtime_state.name_value(rt, .constructor),
            made,
        );
        object.define_property_with_attributes(
            rt,
            made,
            runtime_state.name_value(rt, .prototype),
            prototype,
            attribute.writable,
        );
    }
    assert(define.slots_of(made)[0] == holder);
    return made;
}

//
// Returns a function's name and length as node copies them onto a mock
// function: the name of the original, or "original" when there is none.
//
pub fn function_name_length(
    rt: *Runtime,
    original: Value,
    fallback_name: []const u8,
) Thrown!Value {
    assert(fallback_name.len > 0);
    const made = object.create_plain_object(rt);
    var name = text(rt, fallback_name);
    var length: f64 = 0;
    if (node_shared.is_function_value(rt, original)) {
        const original_name = try field(rt, original, "name");
        if (value_module.is_string(original_name)) {
            name = original_name;
        }
        const original_length = try field(rt, original, "length");
        if (value_module.is_number(original_length)) {
            length = value_module.to_number_unchecked(original_length);
        }
    }
    try set_field(rt, made, "name", name);
    try set_field(rt, made, "length", value_module.from_number(length));
    assert(value_module.is_object(made));
    return made;
}

//
// Makes one mock function: it records each call in its mock.calls and gives
// the implementation's result, as node's does. The name and length are the
// ones node gives it, `times` limits how many calls are mocked before the
// original takes over, and the mock object is a MockFunctionContext held in
// the mock property of a Proxy around it, as node holds it, so its own
// property names do not list mock.
//
pub fn make_mock_function(
    rt: *Runtime,
    state: Value,
    tracker_holder: Value,
    original: Value,
    implementation: Value,
    restore: Value,
    name: Value,
    length: u32,
    constructable: bool,
    times: Value,
) Thrown!Value {
    assert(value_module.is_string(name));
    assert(value_module.is_object(state));
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "original", original);
    try set_field(rt, holder, "implementation", implementation);
    try set_field(rt, holder, "onceQueue", node_shared.make_array(rt));
    try set_field(rt, holder, "calls", node_shared.make_array(rt));
    try set_field(rt, holder, "restore", restore);
    try set_field(rt, holder, "timesRemaining", times);
    const made = make_mock_closure(
        rt,
        mock_function_body,
        name,
        length,
        holder,
        constructable,
    );
    const prototype = try mock_context_prototype(rt, state);
    const mock_object = object.create_object(rt, prototype);
    try set_field(rt, holder, "mockObject", mock_object);
    try set_field(rt, holder, "mockFunction", made);
    try register_mock_holder(rt, state, mock_object, holder);
    const handler = object.create_plain_object(rt);
    const get_trap = make_closure(rt, mock_get_trap_body, "get", 3, holder);
    define_enumerable(rt, handler, "get", get_trap);
    const proxy_global = try node_shared.read_global(rt, "Proxy");
    const proxy = try function.construct(
        rt,
        proxy_global,
        &.{ made, handler },
        proxy_global,
    );
    try set_field(rt, holder, "mockProxy", proxy);
    const tracked = try field(rt, tracker_holder, "mockFunctions");
    _ = try node_shared.array_push(rt, tracked, holder);
    assert(value_module.is_object(proxy));
    return proxy;
}

//
// The get trap of a mock function's Proxy: gives the mock object for the
// mock property and forwards every other property to the function, as
// node's Proxy does.
//
pub fn mock_get_trap_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const property = argument(call, 1);
    if (value_module.is_string(property)) {
        const bytes = try string_bytes(rt, property);
        defer free_bytes(rt, bytes);
        if (std.mem.eql(u8, bytes, "mock")) {
            return field(rt, holder, "mockObject");
        }
    }
    const reflect = try node_shared.read_global(rt, "Reflect");
    return node_shared.call_method(
        rt,
        reflect,
        "get",
        &.{ argument(call, 0), property, argument(call, 2) },
    );
}

//
// One mock call: records arguments, this, target, result or error and a
// stack Error in a null-prototype entry, then gives the result, as node
// records it. A one-time implementation wins over a set return value, which
// wins over the implementation. When the times limit is spent the original
// runs unrecorded, as node's does. With new, the original is constructed
// and is the entry's target.
//
pub fn mock_function_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const state = try field(rt, holder, "state");
    const times = try field(rt, holder, "timesRemaining");
    if (value_module.is_number(times)) {
        const remaining = value_module.to_number_unchecked(times);
        if (remaining <= 0) {
            const original = try field(rt, holder, "original");
            if (node_shared.is_function_value(rt, original)) {
                return function.call_function(rt, original, call.this, call.arguments);
            }
            return undefined_value;
        }
        try set_field(
            rt,
            holder,
            "timesRemaining",
            value_module.from_number(remaining - 1),
        );
    }
    const entry = object.create_object(rt, value_module.null_value);
    const arguments = node_shared.make_array(rt);
    for (call.arguments) |item| {
        _ = try node_shared.array_push(rt, arguments, item);
    }
    try set_field(rt, entry, "arguments", arguments);
    try set_field(rt, entry, "error", undefined_value);
    try set_field(rt, entry, "result", undefined_value);
    const error_global = try node_shared.read_global(rt, "Error");
    const stack = try function.construct(rt, error_global, &.{}, error_global);
    try set_field(rt, entry, "stack", stack);
    const original = try field(rt, holder, "original");
    var target = undefined_value;
    if (call.new_target != undefined_value) {
        target = original;
        if (target == undefined_value) {
            target = call.callee;
        }
    }
    try set_field(rt, entry, "target", target);
    try set_field(rt, entry, "this", call.this);
    const calls = try field(rt, holder, "calls");
    const call_index = try node_shared.array_length(rt, calls);
    _ = try node_shared.array_push(rt, calls, entry);
    assert(value_module.is_object(state));
    const once = try take_once_implementation(rt, holder, call_index);
    if (once != undefined_value) {
        return call_mock_implementation(rt, holder, entry, once, call);
    }
    const return_kind = try field(rt, holder, "returnKind");
    if (value_module.is_string(return_kind)) {
        return mock_set_return(rt, holder, entry, return_kind);
    }
    var implementation = try field(rt, holder, "implementation");
    if (implementation == undefined_value) {
        implementation = original;
    }
    if (implementation == undefined_value) {
        if (call.new_target != undefined_value) {
            const made = try node_shared.begin_construct(rt, call);
            try set_field(rt, entry, "this", made);
            try set_field(rt, entry, "result", made);
            return made;
        }
        return undefined_value;
    }
    return call_mock_implementation(rt, holder, entry, implementation, call);
}

//
// Takes the one-time implementation for call `call_index` out of the queue:
// the first queued with no call number, or the one queued for this call.
//
pub fn take_once_implementation(
    rt: *Runtime,
    holder: Value,
    call_index: u64,
) Thrown!Value {
    assert(value_module.is_object(holder));
    const queue = try field(rt, holder, "onceQueue");
    const length = try node_shared.array_length(rt, queue);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const queued = try node_shared.array_at(rt, queue, index);
        const on_call = try field(rt, queued, "onCall");
        var takes = false;
        if (on_call == undefined_value) {
            takes = true;
        } else if (value_module.is_number(on_call)) {
            const wanted = value_module.to_number_unchecked(on_call);
            if (wanted == @as(f64, @floatFromInt(call_index))) {
                takes = true;
            }
        }
        if (takes) {
            _ = try node_shared.array_remove_at(rt, queue, index);
            return field(rt, queued, "fn");
        }
    }
    assert(value_module.is_object(queue));
    return undefined_value;
}

//
// Gives the return value mockReturnValue, mockResolvedValue,
// mockRejectedValue or mockThrownValue set, recording it on the entry.
//
pub fn mock_set_return(
    rt: *Runtime,
    holder: Value,
    entry: Value,
    return_kind: Value,
) Thrown!Value {
    assert(value_module.is_string(return_kind));
    const kind_bytes = try string_bytes(rt, return_kind);
    defer free_bytes(rt, kind_bytes);
    const return_value = try field(rt, holder, "returnValue");
    if (std.mem.eql(u8, kind_bytes, "value")) {
        try set_field(rt, entry, "result", return_value);
        return return_value;
    }
    if (std.mem.eql(u8, kind_bytes, "thrown")) {
        try set_field(rt, entry, "error", return_value);
        return runtime_state.throw_value(rt, return_value);
    }
    var method_name: []const u8 = "reject";
    if (std.mem.eql(u8, kind_bytes, "resolved")) {
        method_name = "resolve";
    }
    const promise_global = try node_shared.read_global(rt, "Promise");
    const promised = try node_shared.call_method(
        rt,
        promise_global,
        method_name,
        &.{return_value},
    );
    try set_field(rt, entry, "result", promised);
    assert(value_module.is_object(promised));
    return promised;
}

//
// Calls a mock implementation, or constructs it with new, recording the
// result or error on the entry and giving or throwing it, as node does.
//
pub fn call_mock_implementation(
    rt: *Runtime,
    holder: Value,
    entry: Value,
    implementation: Value,
    call: *const NativeCall,
) Thrown!Value {
    assert(value_module.is_object(entry));
    assert(node_shared.is_function_value(rt, implementation));
    _ = holder;
    var outcome: Thrown!Value = undefined;
    if (call.new_target != undefined_value) {
        outcome = function.construct(
            rt,
            implementation,
            call.arguments,
            implementation,
        );
    } else {
        outcome = function.call_function(
            rt,
            implementation,
            call.this,
            call.arguments,
        );
    }
    if (outcome) |value| {
        try set_field(rt, entry, "result", value);
        if (call.new_target != undefined_value) {
            try set_field(rt, entry, "this", value);
        }
        return value;
    } else |err| {
        if (err != error.Thrown) {
            return err;
        }
        const reason = promise_module.take_exception(rt);
        try set_field(rt, entry, "error", reason);
        return runtime_state.throw_value(rt, reason);
    }
}

//
// Validates an implementation argument, as node's mock functions do.
//
pub fn validate_implementation(
    rt: *Runtime,
    state: Value,
    implementation: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    if (!node_shared.is_function_value(rt, implementation)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "implementation",
            "function",
            implementation,
        );
    }
    assert(node_shared.is_function_value(rt, implementation));
}

//
// mock.mockImplementation(fn): sets the implementation, clearing any set
// return value, as node does.
//
pub fn mock_implementation_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try mock_context_holder(rt, call);
    const state = try field(rt, holder, "state");
    const implementation = argument(call, 0);
    try validate_implementation(rt, state, implementation);
    try set_field(rt, holder, "implementation", implementation);
    try set_field(rt, holder, "returnKind", undefined_value);
    return undefined_value;
}

//
// mock.mockImplementationOnce(fn, onCall): queues a one-time implementation
// for the next call, or for the zero-based call onCall names, which must not
// be a call that already happened, as node checks.
//
pub fn mock_implementation_once_body(
    rt: *Runtime,
    call: *const NativeCall,
) Thrown!Value {
    const holder = try mock_context_holder(rt, call);
    const state = try field(rt, holder, "state");
    const implementation = argument(call, 0);
    try validate_implementation(rt, state, implementation);
    const on_call = argument(call, 1);
    if (on_call != undefined_value) {
        if (!value_module.is_number(on_call)) {
            return throw_invalid_arg_type(rt, state, "onCall", "number", on_call);
        }
        const calls = try field(rt, holder, "calls");
        const made = try node_shared.array_length(rt, calls);
        const wanted = value_module.to_number_unchecked(on_call);
        if (!(wanted >= @as(f64, @floatFromInt(made)) and
            wanted <= 9007199254740991))
        {
            const range = std.fmt.allocPrint(
                runtime_state.system_allocator(rt),
                ">= {d} && <= 9007199254740991",
                .{made},
            ) catch unreachable;
            defer runtime_state.system_allocator(rt).free(range);
            return throw_out_of_range(rt, state, "onCall", range, on_call);
        }
    }
    const queued = object.create_plain_object(rt);
    try set_field(rt, queued, "fn", implementation);
    try set_field(rt, queued, "onCall", on_call);
    const queue = try field(rt, holder, "onceQueue");
    _ = try node_shared.array_push(rt, queue, queued);
    assert(value_module.is_object(queued));
    return undefined_value;
}

//
// mock.resetCalls(): clears the recorded calls.
//
pub fn mock_reset_calls_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try mock_context_holder(rt, call);
    const calls = try field(rt, holder, "calls");
    try set_field(rt, calls, "length", value_module.from_number(0));
    assert(value_module.is_object(calls));
    return undefined_value;
}

//
// mock.restore(): runs the restore the mock was made with, when it has one.
//
pub fn mock_restore_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try mock_context_holder(rt, call);
    const restore = try field(rt, holder, "restore");
    if (restore != undefined_value) {
        _ = try function.call_function(rt, restore, undefined_value, &.{});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// mock.callCount(): how many calls were recorded.
//
pub fn mock_call_count_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try mock_context_holder(rt, call);
    const calls = try field(rt, holder, "calls");
    const length = try node_shared.array_length(rt, calls);
    assert(value_module.is_object(calls));
    return value_module.from_number(@floatFromInt(length));
}

//
// Sets the return value one of mockReturnValue, mockResolvedValue,
// mockRejectedValue and mockThrownValue names.
//
pub fn set_mock_return(
    rt: *Runtime,
    call: *const NativeCall,
    kind: []const u8,
) Thrown!Value {
    assert(kind.len > 0);
    const holder = try mock_context_holder(rt, call);
    try set_field(rt, holder, "returnValue", argument(call, 0));
    try set_field(rt, holder, "returnKind", text(rt, kind));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// mock.mockReturnValue(value): the mock returns value from now on.
//
pub fn mock_return_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_mock_return(rt, call, "value");
}

//
// mock.mockResolvedValue(value): the mock gives a promise resolved with
// value.
//
pub fn mock_resolved_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_mock_return(rt, call, "resolved");
}

//
// mock.mockRejectedValue(value): the mock gives a promise rejected with
// value.
//
pub fn mock_rejected_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_mock_return(rt, call, "rejected");
}

//
// mock.mockThrownValue(value): the mock throws value from now on.
//
pub fn mock_thrown_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return set_mock_return(rt, call, "thrown");
}

//
// mock.fn(original, implementation): a mock function named and lengthed as
// the original, calling the implementation when one is given and the
// original otherwise, as node's does.
//
pub fn mock_fn_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const tracker_holder = try mock_holder(rt, state, call.this, "MockTracker");
    var original = argument(call, 0);
    if (original != undefined_value and
        !node_shared.is_function_value(rt, original))
    {
        return throw_invalid_arg_type(rt, state, "original", "function", original);
    }
    var implementation = argument(call, 1);
    if (implementation != undefined_value) {
        try validate_implementation(rt, state, implementation);
    } else {
        implementation = original;
    }
    const named = try function_name_length(rt, original, "original");
    const name = try field(rt, named, "name");
    const length_value = try field(rt, named, "length");
    const length_number = value_module.to_number_unchecked(length_value);
    const length: u32 = @intFromFloat(length_number);
    if (original == undefined_value) {
        original = undefined_value;
    }
    return make_mock_function(
        rt,
        state,
        tracker_holder,
        original,
        implementation,
        undefined_value,
        name,
        length,
        true,
        undefined_value,
    );
}

//
// Registers a restore function on a tracker holder, so restoreAll runs it.
//
pub fn register_restore(rt: *Runtime, holder: Value, restore: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const restores = try field(rt, holder, "restores");
    _ = try node_shared.array_push(rt, restores, restore);
    assert(value_module.is_object(restores));
}

//
// Makes a restore closure that puts a property back as it was: the
// descriptor it had, or deletes it when it had none of its own and none was
// found on its prototype chain.
//
pub fn make_property_restore(
    rt: *Runtime,
    target: Value,
    name: Value,
    descriptor: Value,
    had: bool,
) Thrown!Value {
    assert(value_module.is_object(target));
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "target", target);
    try set_field(rt, holder, "name", name);
    try set_field(rt, holder, "descriptor", descriptor);
    try set_field(rt, holder, "had", value_module.from_boolean(had));
    const made = make_closure(rt, property_restore_body, "restore", 0, holder);
    assert(value_module.is_object(made));
    return made;
}

//
// Puts a mocked property back.
//
pub fn property_restore_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    const target = try field(rt, holder, "target");
    const name = try field(rt, holder, "name");
    const had = try field_is_true(rt, holder, "had");
    if (had) {
        const descriptor = try field(rt, holder, "descriptor");
        const object_global = try node_shared.read_global(rt, "Object");
        _ = try node_shared.call_method(
            rt,
            object_global,
            "defineProperty",
            &.{ target, name, descriptor },
        );
    } else {
        const reflect = try node_shared.read_global(rt, "Reflect");
        _ = try node_shared.call_method(
            rt,
            reflect,
            "deleteProperty",
            &.{ target, name },
        );
    }
    assert(value_module.is_object(target));
    return undefined_value;
}

//
// Reads an own property descriptor through Object.getOwnPropertyDescriptor.
//
pub fn own_descriptor(rt: *Runtime, target: Value, name: Value) Thrown!Value {
    assert(value_module.is_object(target));
    const object_global = try node_shared.read_global(rt, "Object");
    return node_shared.call_method(
        rt,
        object_global,
        "getOwnPropertyDescriptor",
        &.{ target, name },
    );
}

//
// Finds a property descriptor on an object or its prototype chain, as node
// finds the method, getter or setter to mock. Gives undefined when no
// object in the chain holds the property.
//
pub fn find_descriptor(rt: *Runtime, target: Value, name: Value) Thrown!Value {
    assert(value_module.is_object(target));
    const object_global = try node_shared.read_global(rt, "Object");
    var current = target;
    while (current != value_module.null_value and current != undefined_value) {
        const descriptor = try own_descriptor(rt, current, name);
        if (descriptor != undefined_value) {
            return descriptor;
        }
        current = try node_shared.call_method(
            rt,
            object_global,
            "getPrototypeOf",
            &.{current},
        );
    }
    assert(current == value_module.null_value or current == undefined_value);
    return undefined_value;
}

//
// Validates a property name argument under `argument_name`, which must be a
// string or a symbol, as node validates methodName and propertyName.
//
pub fn validate_property_name(
    rt: *Runtime,
    state: Value,
    argument_name: []const u8,
    name: Value,
) Thrown!void {
    assert(argument_name.len > 0);
    if (value_module.is_string(name) or value_module.is_symbol(name)) {
        return;
    }
    const expected = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, expected, text(rt, "string"));
    _ = try node_shared.array_push(rt, expected, text(rt, "symbol"));
    return throw_invalid_arg_type_value(rt, state, argument_name, expected, name);
}

//
// Returns the text of a property name: the string itself, or a symbol's
// description in brackets, as node names a mock of a symbol method. The
// caller frees the bytes.
//
pub fn property_name_text(rt: *Runtime, name: Value) Thrown![]u8 {
    if (value_module.is_string(name)) {
        return string_bytes(rt, name);
    }
    assert(value_module.is_symbol(name));
    const string_global = try node_shared.read_global(rt, "String");
    const printed = try function.call_function(
        rt,
        string_global,
        undefined_value,
        &.{name},
    );
    const printed_bytes = try string_bytes(rt, printed);
    defer free_bytes(rt, printed_bytes);
    var inner: []const u8 = "";
    if (printed_bytes.len > 8) {
        inner = printed_bytes[7 .. printed_bytes.len - 1];
    }
    const made = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "[{s}]",
        .{inner},
    ) catch unreachable;
    assert(made.len >= 2);
    return made;
}

//
// Validates the options of mock.method, mock.getter and mock.setter and
// returns an object holding times, getter and setter as node reads them.
//
pub fn mock_replace_options(
    rt: *Runtime,
    state: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    try set_field(rt, made, "times", undefined_value);
    try set_field(rt, made, "getter", value_module.false_value);
    try set_field(rt, made, "setter", value_module.false_value);
    if (options == undefined_value) {
        return made;
    }
    if (!node_shared.is_object_value(options)) {
        return throw_invalid_arg_type(rt, state, "options", "object", options);
    }
    const times = try field(rt, options, "times");
    if (times != undefined_value) {
        if (!value_module.is_number(times)) {
            return throw_invalid_arg_type(
                rt,
                state,
                "options.times",
                "number",
                times,
            );
        }
        const number = value_module.to_number_unchecked(times);
        if (!(number >= 1 and number <= 9007199254740991)) {
            return throw_out_of_range(
                rt,
                state,
                "options.times",
                ">= 1 && <= 9007199254740991",
                times,
            );
        }
        try set_field(rt, made, "times", times);
    }
    const getter = try field(rt, options, "getter");
    const setter = try field(rt, options, "setter");
    if (conversions.to_boolean(getter) and conversions.to_boolean(setter)) {
        return throw_invalid_arg_value(
            rt,
            state,
            "options.setter",
            setter,
            "cannot be used with 'options.getter'",
        );
    }
    try set_field(rt, made, "getter", value_module.from_boolean(
        conversions.to_boolean(getter),
    ));
    try set_field(rt, made, "setter", value_module.from_boolean(
        conversions.to_boolean(setter),
    ));
    assert(value_module.is_object(made));
    return made;
}

//
// mock.method(object, name, implementation, options): replaces a method
// with a mock, giving the mock.
//
pub fn mock_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return mock_replace(rt, call, "method");
}

//
// mock.getter(object, name, implementation, options): replaces a getter
// with a mock, giving the mock.
//
pub fn mock_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return mock_replace(rt, call, "getter");
}

//
// mock.setter(object, name, implementation, options): replaces a setter
// with a mock, giving the mock.
//
pub fn mock_setter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return mock_replace(rt, call, "setter");
}

//
// Replaces a method, getter or setter with a mock function, keeping the old
// descriptor for restore, as node's MockTracker does. The options of
// mock.method can name the getter or setter instead. A missing or
// non-function method, getter or setter throws node's ERR_INVALID_ARG_VALUE.
//
pub fn mock_replace(rt: *Runtime, call: *const NativeCall, kind: []const u8) Thrown!Value {
    assert(kind.len > 0);
    const state = node_shared.state_of(call);
    const holder = try mock_holder(rt, state, call.this, "MockTracker");
    const target = argument(call, 0);
    if (!node_shared.is_object_value(target)) {
        return throw_invalid_arg_type(rt, state, "object", "object", target);
    }
    const name = argument(call, 1);
    try validate_property_name(rt, state, "methodName", name);
    var implementation = argument(call, 2);
    if (implementation != undefined_value) {
        try validate_implementation(rt, state, implementation);
    }
    const options = try mock_replace_options(rt, state, argument(call, 3));
    var effective_kind: []const u8 = kind;
    if (std.mem.eql(u8, kind, "method")) {
        if (try field_is_true(rt, options, "getter")) {
            effective_kind = "getter";
        } else if (try field_is_true(rt, options, "setter")) {
            effective_kind = "setter";
        }
    }
    const descriptor = try find_descriptor(rt, target, name);
    var original = undefined_value;
    if (descriptor != undefined_value) {
        if (std.mem.eql(u8, effective_kind, "method")) {
            original = try field(rt, descriptor, "value");
        } else if (std.mem.eql(u8, effective_kind, "getter")) {
            original = try field(rt, descriptor, "get");
        } else {
            original = try field(rt, descriptor, "set");
        }
    }
    if (!node_shared.is_function_value(rt, original)) {
        var received = original;
        if (std.mem.eql(u8, effective_kind, "method") and
            descriptor == undefined_value)
        {
            received = undefined_value;
        }
        return throw_invalid_arg_value(
            rt,
            state,
            "methodName",
            received,
            "must be a method",
        );
    }
    if (implementation == undefined_value) {
        implementation = original;
    }
    const name_bytes = try property_name_text(rt, name);
    defer free_bytes(rt, name_bytes);
    var mock_name: []u8 = undefined;
    var length: u32 = 0;
    if (std.mem.eql(u8, effective_kind, "getter")) {
        mock_name = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "get {s}",
            .{name_bytes},
        ) catch unreachable;
    } else if (std.mem.eql(u8, effective_kind, "setter")) {
        mock_name = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "set {s}",
            .{name_bytes},
        ) catch unreachable;
        length = 1;
    } else {
        mock_name = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "{s}",
            .{name_bytes},
        ) catch unreachable;
        const named = try function_name_length(rt, original, name_bytes);
        const length_value = try field(rt, named, "length");
        length = @intFromFloat(value_module.to_number_unchecked(length_value));
    }
    defer free_bytes(rt, mock_name);
    const restore = try make_property_restore(rt, target, name, descriptor, true);
    const times = try field(rt, options, "times");
    const made = try make_mock_function(
        rt,
        state,
        holder,
        original,
        implementation,
        restore,
        text(rt, mock_name),
        length,
        false,
        times,
    );
    const new_descriptor = object.create_plain_object(rt);
    const enumerable = try field(rt, descriptor, "enumerable");
    const configurable = try field(rt, descriptor, "configurable");
    try set_field(rt, new_descriptor, "enumerable", enumerable);
    try set_field(rt, new_descriptor, "configurable", configurable);
    if (std.mem.eql(u8, effective_kind, "method")) {
        try set_field(rt, new_descriptor, "value", made);
        try set_field(rt, new_descriptor, "writable", value_module.true_value);
    } else if (std.mem.eql(u8, effective_kind, "getter")) {
        try set_field(rt, new_descriptor, "get", made);
        const old_set = try field(rt, descriptor, "set");
        if (old_set != undefined_value) {
            try set_field(rt, new_descriptor, "set", old_set);
        }
    } else {
        try set_field(rt, new_descriptor, "set", made);
        const old_get = try field(rt, descriptor, "get");
        if (old_get != undefined_value) {
            try set_field(rt, new_descriptor, "get", old_get);
        }
    }
    const object_global = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(
        rt,
        object_global,
        "defineProperty",
        &.{ target, name, new_descriptor },
    );
    try register_restore(rt, holder, restore);
    assert(value_module.is_object(made));
    return made;
}

//
// mock.property(object, name, value): replaces an own property's value,
// restoring it later, and gives a Proxy of the object, as node does. A
// property the object does not hold of its own throws node's
// ERR_INVALID_ARG_VALUE.
//
pub fn mock_property_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try mock_holder(rt, state, call.this, "MockTracker");
    const target = argument(call, 0);
    if (!node_shared.is_object_value(target)) {
        return throw_invalid_arg_type(rt, state, "object", "object", target);
    }
    const name = argument(call, 1);
    try validate_property_name(rt, state, "propertyName", name);
    const descriptor = try own_descriptor(rt, target, name);
    if (descriptor == undefined_value) {
        return throw_invalid_arg_value(
            rt,
            state,
            "propertyName",
            name,
            "is not a property of the object",
        );
    }
    const restore = try make_property_restore(rt, target, name, descriptor, true);
    const new_descriptor = object.create_plain_object(rt);
    try set_field(rt, new_descriptor, "value", argument(call, 2));
    try set_field(rt, new_descriptor, "writable", value_module.true_value);
    const enumerable = try field(rt, descriptor, "enumerable");
    const configurable = try field(rt, descriptor, "configurable");
    try set_field(rt, new_descriptor, "enumerable", enumerable);
    try set_field(rt, new_descriptor, "configurable", configurable);
    const object_global = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(
        rt,
        object_global,
        "defineProperty",
        &.{ target, name, new_descriptor },
    );
    try register_restore(rt, holder, restore);
    const proxy_global = try node_shared.read_global(rt, "Proxy");
    const handler = object.create_plain_object(rt);
    const made = try function.construct(
        rt,
        proxy_global,
        &.{ target, handler },
        proxy_global,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// mock.reset(): restores everything, puts each mock function's
// implementation back to its original and clears any set return value,
// keeping the recorded calls and one-time implementations, and resets
// the timers, as node does.
//
pub fn mock_reset_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try mock_holder(rt, state, call.this, "MockTracker");
    try restore_mocks_of(rt, state, call.this);
    const tracked = try field(rt, holder, "mockFunctions");
    const length = try node_shared.array_length(rt, tracked);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const mock_holder_value = try node_shared.array_at(rt, tracked, index);
        const original = try field(rt, mock_holder_value, "original");
        try set_field(rt, mock_holder_value, "implementation", original);
        try set_field(rt, mock_holder_value, "returnKind", undefined_value);
        try set_field(rt, mock_holder_value, "returnValue", undefined_value);
    }
    const timers = try field(rt, holder, "timersValue");
    const reset = try field(rt, timers, "reset");
    _ = try function.call_function(rt, reset, timers, &.{});
    assert(value_module.is_object(timers));
    return undefined_value;
}

//
// mock.restoreAll(): restores every mock this tracker made.
//
pub fn mock_restore_all_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try mock_holder(rt, state, call.this, "MockTracker");
    try restore_mocks_of(rt, state, call.this);
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// Runs and clears a tracker's restores, last registered first.
//
pub fn restore_mocks_of(rt: *Runtime, state: Value, tracker: Value) Thrown!void {
    assert(value_module.is_object(tracker));
    const holder = try mock_holder(rt, state, tracker, "MockTracker");
    const restores = try field(rt, holder, "restores");
    var length = try node_shared.array_length(rt, restores);
    while (length > 0) {
        length -= 1;
        const restore = try node_shared.array_at(rt, restores, length);
        const outcome = function.call_function(rt, restore, undefined_value, &.{});
        if (outcome) |_| {} else |err| {
            if (err != error.Thrown) {
                return err;
            }
            _ = promise_module.take_exception(rt);
        }
    }
    try set_field(rt, restores, "length", value_module.from_number(0));
    assert(value_module.is_object(restores));
}

//
// Returns the MockTimers prototype, made once and kept in the state, with
// node's methods in node's order and node's lengths.
//
pub fn mock_timers_prototype(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const existing = try node_shared.state_get(rt, state, "timersPrototype");
    if (existing != undefined_value) {
        return existing;
    }
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        timers_constructor_body,
        "MockTimers",
        0,
        prototype,
        0,
        state,
    );
    node_shared.state_set(rt, state, "timersPrototype", prototype);
    const methods = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "tick", .body = timers_tick_body },
        .{ .name = "enable", .body = timers_enable_body },
        .{ .name = "setTime", .body = timers_set_time_body },
        .{ .name = "reset", .body = timers_reset_body },
        .{ .name = "runAll", .body = timers_run_all_body },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(
            rt,
            prototype,
            method.name,
            method.body,
            0,
            state,
            false,
        );
    }
    assert(value_module.is_object(constructor));
    return prototype;
}

//
// Makes the mock timers object of a tracker. Enabling replaces the global
// timer functions and Date with fakes the tick drives, as node's
// MockTimers does.
//
pub fn create_mock_timers(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const prototype = try mock_timers_prototype(rt, state);
    const timers = object.create_object(rt, prototype);
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "enabled", value_module.false_value);
    try set_field(rt, holder, "queue", node_shared.make_array(rt));
    try set_field(rt, holder, "now", value_module.from_number(0));
    try set_field(rt, holder, "nextId", value_module.from_number(1));
    try register_mock_holder(rt, state, timers, holder);
    assert(value_module.is_object(timers));
    return timers;
}

//
// The MockTimers constructor: with new it makes a timers object, and
// without new it throws as a class constructor does.
//
pub fn timers_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    try node_shared.require_new(rt, call, "MockTimers");
    return create_mock_timers(rt, state);
}

//
// Returns the holder of the timers object a method was called on, checking
// it is enabled when `must_be_enabled` is set, with node's message.
//
pub fn timers_holder(
    rt: *Runtime,
    call: *const NativeCall,
    must_be_enabled: bool,
) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try mock_holder(rt, state, call.this, "MockTimers");
    if (must_be_enabled and !try field_is_true(rt, holder, "enabled")) {
        return throw_invalid_state(
            rt,
            state,
            "You should enable MockTimers first by calling the .enable function",
        );
    }
    assert(value_module.is_object(holder));
    return holder;
}

//
// The timer APIs mock.timers can fake, as node lists them.
//
pub const timer_apis = [_][]const u8{
    "setTimeout", "setInterval", "setImmediate", "Date",
};

//
// mock.timers.enable(options): fakes the named APIs (setTimeout,
// setInterval, setImmediate and Date by default, with their clear
// functions) starting at options.now, which defaults to 0, as node's does.
// An API node cannot fake throws node's ERR_INVALID_ARG_VALUE.
//
pub fn timers_enable_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try timers_holder(rt, call, false);
    if (try field_is_true(rt, holder, "enabled")) {
        return throw_invalid_state(rt, state, "MockTimers is already enabled!");
    }
    var apis = node_shared.make_array(rt);
    for (timer_apis) |name| {
        _ = try node_shared.array_push(rt, apis, text(rt, name));
    }
    var now: f64 = 0;
    const options = argument(call, 0);
    if (node_shared.is_object_value(options)) {
        const apis_option = try field(rt, options, "apis");
        if (apis_option != undefined_value) {
            const array_global = try node_shared.read_global(rt, "Array");
            const is_array = try node_shared.call_method(
                rt,
                array_global,
                "isArray",
                &.{apis_option},
            );
            if (!conversions.to_boolean(is_array)) {
                return throw_invalid_arg_type(
                    rt,
                    state,
                    "options.apis",
                    "Array",
                    apis_option,
                );
            }
            apis = apis_option;
            const length = try node_shared.array_length(rt, apis);
            var index: u64 = 0;
            while (index < length) : (index += 1) {
                const api = try node_shared.array_at(rt, apis, index);
                if (!try is_timer_api(rt, api)) {
                    const api_bytes = try string_bytes(rt, api);
                    defer free_bytes(rt, api_bytes);
                    const reason = std.fmt.allocPrint(
                        runtime_state.system_allocator(rt),
                        "option {s} is not supported",
                        .{api_bytes},
                    ) catch unreachable;
                    defer runtime_state.system_allocator(rt).free(reason);
                    return throw_invalid_arg_value(
                        rt,
                        state,
                        "options.apis",
                        api,
                        reason,
                    );
                }
            }
        }
        const now_option = try field(rt, options, "now");
        if (now_option != undefined_value) {
            now = try initial_time(rt, state, now_option);
        }
    }
    try set_field(rt, holder, "now", value_module.from_number(now));
    try set_field(rt, holder, "queue", node_shared.make_array(rt));
    try set_field(rt, holder, "nextId", value_module.from_number(1));
    const global = runtime_state.intrinsic(rt, .global_object);
    const saved = object.create_plain_object(rt);
    const length = try node_shared.array_length(rt, apis);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const api = try node_shared.array_at(rt, apis, index);
        const api_bytes = try string_bytes(rt, api);
        defer free_bytes(rt, api_bytes);
        try install_fake_timer(rt, holder, global, saved, api_bytes);
        var clear_name: ?[]const u8 = null;
        if (std.mem.eql(u8, api_bytes, "setTimeout")) {
            clear_name = "clearTimeout";
        } else if (std.mem.eql(u8, api_bytes, "setInterval")) {
            clear_name = "clearInterval";
        } else if (std.mem.eql(u8, api_bytes, "setImmediate")) {
            clear_name = "clearImmediate";
        }
        if (clear_name) |name| {
            try install_fake_timer(rt, holder, global, saved, name);
        }
    }
    try set_field(rt, holder, "saved", saved);
    try set_field(rt, holder, "enabled", value_module.true_value);
    assert(value_module.is_object(saved));
    return undefined_value;
}

//
// Reads options.now of mock.timers.enable: a number, or a Date whose time
// is used, as node accepts. Anything else throws for "initialTime".
//
pub fn initial_time(rt: *Runtime, state: Value, now_option: Value) Thrown!f64 {
    assert(value_module.is_object(state));
    if (value_module.is_number(now_option)) {
        return value_module.to_number_unchecked(now_option);
    }
    if (node_shared.is_object_value(now_option)) {
        const get_time = try field(rt, now_option, "getTime");
        if (node_shared.is_function_value(rt, get_time)) {
            const made = try function.call_function(
                rt,
                get_time,
                now_option,
                &.{},
            );
            if (value_module.is_number(made)) {
                return value_module.to_number_unchecked(made);
            }
        }
    }
    return throw_invalid_arg_type(rt, state, "initialTime", "number", now_option);
}

//
// Installs the fake for one timer API on the global object, saving the
// original for reset.
//
pub fn install_fake_timer(
    rt: *Runtime,
    holder: Value,
    global: Value,
    saved: Value,
    api: []const u8,
) Thrown!void {
    assert(api.len > 0);
    const existing = try field(rt, saved, api);
    if (existing != undefined_value) {
        return;
    }
    const original = try field(rt, global, api);
    try set_field(rt, saved, api, original);
    const fake = try make_fake_timer_api(rt, holder, api);
    if (fake != undefined_value) {
        try set_field(rt, global, api, fake);
    }
    assert(value_module.is_object(saved));
}

//
// Returns whether a value names a timer API node can fake.
//
pub fn is_timer_api(rt: *Runtime, api: Value) Thrown!bool {
    if (!value_module.is_string(api)) {
        return false;
    }
    const bytes = try string_bytes(rt, api);
    defer free_bytes(rt, bytes);
    for (timer_apis) |name| {
        if (std.mem.eql(u8, bytes, name)) {
            return true;
        }
    }
    assert(bytes.len > 0);
    return false;
}

//
// Makes the fake for one timer API.
//
pub fn make_fake_timer_api(rt: *Runtime, holder: Value, api: []const u8) Thrown!Value {
    assert(api.len > 0);
    const carried = object.create_plain_object(rt);
    try set_field(rt, carried, "timers", holder);
    try set_field(rt, carried, "api", text(rt, api));
    if (std.mem.eql(u8, api, "setTimeout") or
        std.mem.eql(u8, api, "setInterval") or
        std.mem.eql(u8, api, "setImmediate"))
    {
        var length: u32 = 2;
        if (std.mem.eql(u8, api, "setImmediate")) {
            length = 1;
        }
        return make_closure(rt, fake_set_timer_body, api, length, carried);
    }
    if (std.mem.eql(u8, api, "clearTimeout") or
        std.mem.eql(u8, api, "clearInterval") or
        std.mem.eql(u8, api, "clearImmediate"))
    {
        return make_closure(rt, fake_clear_timer_body, api, 1, carried);
    }
    if (std.mem.eql(u8, api, "Date")) {
        return make_fake_date(rt, holder);
    }
    assert(api.len > 0);
    return undefined_value;
}

//
// Makes the fake Date: a constructor holding the mock time with no
// arguments, with now, parse, UTC, toString and isMock as node gives it,
// and a prototype inheriting the real Date prototype.
//
pub fn make_fake_date(rt: *Runtime, holder: Value) Thrown!Value {
    assert(value_module.is_object(holder));
    const carried = object.create_plain_object(rt);
    try set_field(rt, carried, "timers", holder);
    const real_date = try node_shared.read_global(rt, "Date");
    try set_field(rt, carried, "realDate", real_date);
    const fake = make_mock_closure(
        rt,
        fake_date_body,
        text(rt, "Date"),
        7,
        carried,
        true,
    );
    const real_prototype = try field(rt, real_date, "prototype");
    const prototype = try field(rt, fake, "prototype");
    const object_global = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(
        rt,
        object_global,
        "setPrototypeOf",
        &.{ prototype, real_prototype },
    );
    const now_function = make_closure(rt, fake_date_now_body, "now", 0, carried);
    object.define_property_with_attributes(
        rt,
        fake,
        define.key_of(rt, "now"),
        now_function,
        attribute.writable | attribute.configurable,
    );
    const statics = [_][]const u8{ "parse", "UTC" };
    for (statics) |name| {
        const value = try field(rt, real_date, name);
        object.define_property_with_attributes(
            rt,
            fake,
            define.key_of(rt, name),
            value,
            attribute.writable | attribute.configurable,
        );
    }
    const to_string = make_closure(rt, fake_date_to_string_body, "toString", 0, carried);
    object.define_property_with_attributes(
        rt,
        fake,
        define.key_of(rt, "toString"),
        to_string,
        attribute.writable | attribute.configurable,
    );
    object.define_property_with_attributes(
        rt,
        fake,
        define.key_of(rt, "isMock"),
        value_module.true_value,
        attribute.writable | attribute.configurable,
    );
    assert(value_module.is_object(fake));
    return fake;
}

//
// The fake Date constructor: with new and no arguments it holds the mock
// time; called without new it gives the mock time's date string, as Date
// does.
//
pub fn fake_date_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const carried = define.slots_of(call.callee)[0];
    assert(value_module.is_object(carried));
    const holder = try field(rt, carried, "timers");
    const real_date = try field(rt, carried, "realDate");
    var made: Value = undefined;
    if (call.arguments.len == 0) {
        const now = try field(rt, holder, "now");
        var new_target = real_date;
        if (call.new_target != undefined_value) {
            new_target = call.new_target;
        }
        made = try function.construct(rt, real_date, &.{now}, new_target);
    } else {
        var new_target = real_date;
        if (call.new_target != undefined_value) {
            new_target = call.new_target;
        }
        made = try function.construct(rt, real_date, call.arguments, new_target);
    }
    if (call.new_target == undefined_value) {
        return node_shared.call_method(rt, made, "toString", &.{});
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Date.now under mock timers: the mock time.
//
pub fn fake_date_now_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const carried = define.slots_of(call.callee)[0];
    assert(value_module.is_object(carried));
    const holder = try field(rt, carried, "timers");
    return field(rt, holder, "now");
}

//
// The fake Date's toString, as node gives it.
//
pub fn fake_date_to_string_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(call.callee != value_module.empty_value);
    return text(rt, "function Date() { [native code] }");
}

//
// A fake setTimeout, setInterval or setImmediate: queues the callback at
// the mock time plus its delay and gives a handle with id, callback,
// runAt, interval, args and priorityQueuePosition, as node's fake timers
// do, with ref, unref, hasRef and refresh held non-enumerably.
//
pub fn fake_set_timer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const carried = define.slots_of(call.callee)[0];
    assert(value_module.is_object(carried));
    const holder = try field(rt, carried, "timers");
    const api_value = try field(rt, carried, "api");
    const api = try string_bytes(rt, api_value);
    defer free_bytes(rt, api);
    const callback = argument(call, 0);
    var delay: f64 = 0;
    var first_argument: usize = 1;
    if (!std.mem.eql(u8, api, "setImmediate")) {
        first_argument = 2;
        const delay_value = argument(call, 1);
        if (value_module.is_number(delay_value)) {
            delay = value_module.to_number_unchecked(delay_value);
        }
        if (!(delay >= 0)) {
            delay = 0;
        }
    }
    const now = value_module.to_number_unchecked(try field(rt, holder, "now"));
    const id = try field(rt, holder, "nextId");
    try set_field(
        rt,
        holder,
        "nextId",
        value_module.from_number(value_module.to_number_unchecked(id) + 1),
    );
    const arguments = node_shared.make_array(rt);
    if (call.arguments.len > first_argument) {
        for (call.arguments[first_argument..]) |item| {
            _ = try node_shared.array_push(rt, arguments, item);
        }
    }
    const entry = object.create_plain_object(rt);
    try set_field(rt, entry, "id", id);
    try set_field(rt, entry, "callback", callback);
    try set_field(rt, entry, "time", value_module.from_number(now + delay));
    try set_field(rt, entry, "interval", value_module.from_number(delay));
    try set_field(
        rt,
        entry,
        "repeat",
        value_module.from_boolean(std.mem.eql(u8, api, "setInterval")),
    );
    try set_field(rt, entry, "args", arguments);
    const queue = try field(rt, holder, "queue");
    _ = try node_shared.array_push(rt, queue, entry);
    const handle = object.create_plain_object(rt);
    try set_field(rt, handle, "id", id);
    try set_field(rt, handle, "callback", callback);
    var run_at = now + delay;
    if (std.mem.eql(u8, api, "setImmediate")) {
        run_at = now - 1;
    }
    try set_field(rt, handle, "runAt", value_module.from_number(run_at));
    var interval_value = undefined_value;
    if (std.mem.eql(u8, api, "setInterval")) {
        interval_value = value_module.from_number(delay);
    }
    try set_field(rt, handle, "interval", interval_value);
    try set_field(rt, handle, "args", arguments);
    try set_field(
        rt,
        handle,
        "priorityQueuePosition",
        value_module.from_number(0),
    );
    const handle_holder = object.create_plain_object(rt);
    try set_field(rt, handle_holder, "handle", handle);
    const ref = make_closure(rt, timer_handle_ref_body, "ref", 0, handle_holder);
    const unref = make_closure(rt, timer_handle_ref_body, "unref", 0, handle_holder);
    const has_ref = make_closure(
        rt,
        timer_handle_has_ref_body,
        "hasRef",
        0,
        handle_holder,
    );
    const refresh = make_closure(
        rt,
        timer_handle_ref_body,
        "refresh",
        0,
        handle_holder,
    );
    const attributes = attribute.writable | attribute.configurable;
    object.define_property_with_attributes(
        rt,
        handle,
        define.key_of(rt, "ref"),
        ref,
        attributes,
    );
    object.define_property_with_attributes(
        rt,
        handle,
        define.key_of(rt, "unref"),
        unref,
        attributes,
    );
    object.define_property_with_attributes(
        rt,
        handle,
        define.key_of(rt, "hasRef"),
        has_ref,
        attributes,
    );
    object.define_property_with_attributes(
        rt,
        handle,
        define.key_of(rt, "refresh"),
        refresh,
        attributes,
    );
    assert(value_module.is_object(handle));
    return handle;
}

//
// A fake timer handle's ref, unref and refresh: give the handle back.
//
pub fn timer_handle_ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    return field(rt, holder, "handle");
}

//
// A fake timer handle's hasRef: true.
//
pub fn timer_handle_has_ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    assert(true);
    return value_module.true_value;
}

//
// A fake clearTimeout, clearInterval or clearImmediate: drops the queued
// timer the handle names.
//
pub fn fake_clear_timer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const carried = define.slots_of(call.callee)[0];
    assert(value_module.is_object(carried));
    const holder = try field(rt, carried, "timers");
    const handle = argument(call, 0);
    var id = handle;
    if (node_shared.is_object_value(handle)) {
        id = try field(rt, handle, "id");
    }
    const queue = try field(rt, holder, "queue");
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, queue)) {
        const entry = try node_shared.array_at(rt, queue, index);
        const entry_id = try field(rt, entry, "id");
        var matches = false;
        if (value_module.is_number(entry_id) and value_module.is_number(id)) {
            if (value_module.to_number_unchecked(entry_id) ==
                value_module.to_number_unchecked(id))
            {
                matches = true;
            }
        }
        if (matches) {
            _ = try node_shared.array_remove_at(rt, queue, index);
        } else {
            index += 1;
        }
    }
    assert(value_module.is_object(queue));
    return undefined_value;
}

//
// mock.timers.tick(ms): advances the mock time, running every timer that
// comes due, in time order. A negative time throws node's
// ERR_INVALID_ARG_VALUE.
//
pub fn timers_tick_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try timers_holder(rt, call, true);
    var advance: f64 = 0;
    const amount = argument(call, 0);
    if (value_module.is_number(amount)) {
        advance = value_module.to_number_unchecked(amount);
    }
    if (advance < 0) {
        const reason = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "{d}",
            .{advance},
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(reason);
        return throw_invalid_arg_value(
            rt,
            state,
            "time",
            text(rt, "positive integer"),
            reason,
        );
    }
    const now = value_module.to_number_unchecked(try field(rt, holder, "now"));
    try run_due_timers(rt, holder, now + advance);
    try set_field(rt, holder, "now", value_module.from_number(now + advance));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// mock.timers.runAll(): runs every queued timer, advancing time to each.
//
pub fn timers_run_all_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try timers_holder(rt, call, true);
    try run_due_timers(rt, holder, std.math.inf(f64));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Runs queued timers due by `until`, earliest first, rescheduling
// intervals. The guard keeps a timer that reschedules itself for ever from
// holding the program here; node runs such a queue without end too, so the
// bound is far past any test's queue.
//
pub fn run_due_timers(rt: *Runtime, holder: Value, until: f64) Thrown!void {
    assert(value_module.is_object(holder));
    var guard: u64 = 0;
    while (guard < 100000) : (guard += 1) {
        const queue = try field(rt, holder, "queue");
        const length = try node_shared.array_length(rt, queue);
        var best: ?u64 = null;
        var best_time: f64 = std.math.inf(f64);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const entry = try node_shared.array_at(rt, queue, index);
            const time = value_module.to_number_unchecked(
                try field(rt, entry, "time"),
            );
            if (time <= until and time < best_time) {
                best = index;
                best_time = time;
            }
        }
        const chosen = best orelse break;
        const entry = try node_shared.array_at(rt, queue, chosen);
        _ = try node_shared.array_remove_at(rt, queue, chosen);
        try set_field(rt, holder, "now", value_module.from_number(best_time));
        if (try field_is_true(rt, entry, "repeat")) {
            const interval = value_module.to_number_unchecked(
                try field(rt, entry, "interval"),
            );
            var step = interval;
            if (!(step > 0)) {
                step = 1;
            }
            try set_field(
                rt,
                entry,
                "time",
                value_module.from_number(best_time + step),
            );
            const current_queue = try field(rt, holder, "queue");
            _ = try node_shared.array_push(rt, current_queue, entry);
        }
        const callback = try field(rt, entry, "callback");
        const arguments = try field(rt, entry, "args");
        const argument_length = try node_shared.array_length(rt, arguments);
        var call_arguments: std.ArrayList(Value) = .empty;
        const gpa = runtime_state.system_allocator(rt);
        defer call_arguments.deinit(gpa);
        var argument_index: u64 = 0;
        while (argument_index < argument_length) : (argument_index += 1) {
            const item = try node_shared.array_at(rt, arguments, argument_index);
            call_arguments.append(gpa, item) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        }
        if (node_shared.is_function_value(rt, callback)) {
            _ = try function.call_function(
                rt,
                callback,
                undefined_value,
                call_arguments.items,
            );
        }
    }
    assert(guard <= 100000);
}

//
// mock.timers.setTime(now): sets the mock time without running timers.
//
pub fn timers_set_time_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try timers_holder(rt, call, true);
    const value = argument(call, 0);
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, "time", "number", value);
    }
    try set_field(rt, holder, "now", value);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// mock.timers.reset(): puts the real timer functions and Date back. It
// does nothing when the timers are not enabled, as node's does.
//
pub fn timers_reset_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try timers_holder(rt, call, false);
    if (!try field_is_true(rt, holder, "enabled")) {
        return undefined_value;
    }
    const saved = try field(rt, holder, "saved");
    const global = runtime_state.intrinsic(rt, .global_object);
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{saved});
    const length = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        const key_bytes = try string_bytes(rt, key);
        defer free_bytes(rt, key_bytes);
        const original = try field(rt, saved, key_bytes);
        try set_field(rt, global, key_bytes, original);
    }
    try set_field(rt, holder, "enabled", value_module.false_value);
    try set_field(rt, holder, "queue", node_shared.make_array(rt));
    assert(value_module.is_object(saved));
    return undefined_value;
}

//
// Returns the TestsStream prototype, made once and kept in the state: it
// inherits the Readable prototype and its constructor is named
// TestsStream, as node's is.
//
pub fn tests_stream_prototype(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const existing = try node_shared.state_get(rt, state, "testsStreamPrototype");
    if (existing != undefined_value) {
        return existing;
    }
    const readable = try node_shared.state_get(rt, state, "Readable");
    const readable_prototype = try field(rt, readable, "prototype");
    const prototype = object.create_object(rt, readable_prototype);
    const constructor = node_shared.create_class(
        rt,
        tests_stream_constructor_body,
        "TestsStream",
        0,
        prototype,
        0,
        state,
    );
    node_shared.state_set(rt, state, "testsStreamPrototype", prototype);
    assert(value_module.is_object(constructor));
    return prototype;
}

//
// The TestsStream constructor, which node does not let a program call
// usefully: with new it makes an empty object with the prototype, and
// without new it throws as a class constructor does.
//
pub fn tests_stream_constructor_body(
    rt: *Runtime,
    call: *const NativeCall,
) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    try node_shared.require_new(rt, call, "TestsStream");
    const made = try node_shared.begin_construct(rt, call);
    assert(value_module.is_object(made));
    return made;
}

//
// Validates one array option of run, as node validates files,
// globPatterns and execArgv.
//
pub fn validate_run_array(
    rt: *Runtime,
    state: Value,
    options: Value,
    name: []const u8,
) Thrown!Value {
    assert(name.len > 0);
    const value = try field(rt, options, name);
    if (value == undefined_value) {
        return value;
    }
    const array_global = try node_shared.read_global(rt, "Array");
    const is_array = try node_shared.call_method(
        rt,
        array_global,
        "isArray",
        &.{value},
    );
    if (!conversions.to_boolean(is_array)) {
        const printed = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            "options.{s}",
            .{name},
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(printed);
        return throw_invalid_arg_type(rt, state, printed, "Array", value);
    }
    assert(value_module.is_object(value));
    return value;
}

//
// Validates one shard value, total or index, as node's run does: it must
// be a number, an integer, and from 1 to `maximum`, which for the index
// is the total. The number is given back. A null total reads as Infinity
// and a null index as NaN in node's messages, so those values are
// checked in their place.
//
pub fn validate_shard_value(
    rt: *Runtime,
    state: Value,
    shard: Value,
    name: []const u8,
    maximum: f64,
) Thrown!f64 {
    assert(name.len > 0);
    assert(maximum >= 1);
    const printed = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "options.shard.{s}",
        .{name},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(printed);
    var value = try field(rt, shard, name);
    if (value == value_module.null_value) {
        if (std.mem.eql(u8, name, "total")) {
            value = value_module.from_number(std.math.inf(f64));
        } else {
            value = value_module.from_number(std.math.nan(f64));
        }
    }
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, printed, "number", value);
    }
    const number = value_module.to_number_unchecked(value);
    if (number != @trunc(number) or std.math.isInf(number)) {
        return throw_out_of_range(rt, state, printed, "an integer", value);
    }
    if (!(number >= 1 and number <= maximum)) {
        const range = std.fmt.allocPrint(
            runtime_state.system_allocator(rt),
            ">= 1 && <= {d}",
            .{@as(i64, @intFromFloat(maximum))},
        ) catch unreachable;
        defer runtime_state.system_allocator(rt).free(range);
        return throw_out_of_range(rt, state, printed, range, value);
    }
    assert(number >= 1);
    return number;
}

//
// run(options): node's programmatic runner, giving a TestsStream of
// events. A compiled program holds no compiler and runs no code from a
// string, so it cannot run test files the way node spawns them; the stream
// reports each file as failed with that reason instead of passing it
// silently, and without files it reports an empty, successful run rather
// than searching the working directory. Documented in docs/test.md.
//
pub fn run_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const options = argument(call, 0);
    var files = node_shared.make_array(rt);
    if (options != undefined_value) {
        if (!node_shared.is_object_value(options)) {
            return throw_invalid_arg_type(rt, state, "options", "object", options);
        }
        const files_option = try validate_run_array(rt, state, options, "files");
        if (files_option != undefined_value) {
            files = files_option;
        }
        _ = try validate_run_array(rt, state, options, "globPatterns");
        _ = try validate_run_array(rt, state, options, "execArgv");
        const concurrency = try field(rt, options, "concurrency");
        if (concurrency != undefined_value) {
            try validate_concurrency(rt, state, "options.concurrency", concurrency);
        }
        const timeout = try field(rt, options, "timeout");
        if (timeout != undefined_value) {
            try validate_timeout(rt, state, "options.timeout", timeout);
        }
        const signal = try field(rt, options, "signal");
        if (signal != undefined_value) {
            const validate = try node_shared.state_get(
                rt,
                state,
                "validateAbortSignal",
            );
            _ = try function.call_function(
                rt,
                validate,
                undefined_value,
                &.{ signal, text(rt, "options.signal") },
            );
        }
        const cwd = try field(rt, options, "cwd");
        if (cwd != undefined_value and !value_module.is_string(cwd)) {
            return throw_invalid_arg_type(rt, state, "options.cwd", "string", cwd);
        }
        const env = try field(rt, options, "env");
        if (env != undefined_value and !node_shared.is_object_value(env)) {
            return throw_invalid_arg_type(rt, state, "options.env", "object", env);
        }
        const isolation = try field(rt, options, "isolation");
        if (isolation != undefined_value) {
            var valid = false;
            if (value_module.is_string(isolation)) {
                const bytes = try string_bytes(rt, isolation);
                defer free_bytes(rt, bytes);
                if (std.mem.eql(u8, bytes, "process") or
                    std.mem.eql(u8, bytes, "none"))
                {
                    valid = true;
                }
            }
            if (!valid) {
                return throw_invalid_arg_value(
                    rt,
                    state,
                    "options.isolation",
                    isolation,
                    "must be one of: 'process', 'none'",
                );
            }
        }
        const shard = try field(rt, options, "shard");
        if (shard != undefined_value and shard != value_module.null_value) {
            if (!node_shared.is_object_value(shard)) {
                return throw_invalid_arg_type(
                    rt,
                    state,
                    "options.shard",
                    "object",
                    shard,
                );
            }
            const total = try validate_shard_value(
                rt,
                state,
                shard,
                "total",
                9007199254740991,
            );
            _ = try validate_shard_value(rt, state, shard, "index", total);
        }
    }
    const readable_constructor = try node_shared.state_get(rt, state, "Readable");
    const stream_options = object.create_plain_object(rt);
    try set_field(rt, stream_options, "objectMode", value_module.true_value);
    const holder = object.create_plain_object(rt);
    try set_field(rt, holder, "state", state);
    try set_field(rt, holder, "files", files);
    try set_field(rt, holder, "startedAt", value_module.from_number(now_ms(rt)));
    const read_function = make_closure(rt, run_read_body, "read", 0, holder);
    try set_field(rt, stream_options, "read", read_function);
    const stream = try function.construct(
        rt,
        readable_constructor,
        &.{stream_options},
        readable_constructor,
    );
    const prototype = try tests_stream_prototype(rt, state);
    const object_global = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(
        rt,
        object_global,
        "setPrototypeOf",
        &.{ stream, prototype },
    );
    try set_field(rt, holder, "stream", stream);
    assert(value_module.is_object(stream));
    return stream;
}

//
// Pushes one run event with the given type and data on the stream.
//
pub fn push_run_plain_event(
    rt: *Runtime,
    stream: Value,
    event_type: []const u8,
    data: Value,
) Thrown!void {
    assert(event_type.len > 0);
    const event = object.create_plain_object(rt);
    try set_field(rt, event, "type", text(rt, event_type));
    try set_field(rt, event, "data", data);
    _ = try node_shared.call_method(rt, stream, "push", &.{event});
    assert(value_module.is_object(event));
}

//
// The read of a run stream: pushes the events for each file once, then the
// plan, diagnostics and summary, then ends the stream, as node's
// TestsStream does for the run it reports.
//
pub fn run_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = define.slots_of(call.callee)[0];
    assert(value_module.is_object(holder));
    if (try field_is_true(rt, holder, "pushed")) {
        return undefined_value;
    }
    try set_field(rt, holder, "pushed", value_module.true_value);
    const stream = call.this;
    const files = try field(rt, holder, "files");
    const length = try node_shared.array_length(rt, files);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const file = try node_shared.array_at(rt, files, index);
        try push_run_event(rt, stream, "test:enqueue", file, index + 1);
        try push_run_event(rt, stream, "test:dequeue", file, index + 1);
        try push_run_event(rt, stream, "test:start", file, index + 1);
        try push_run_event(rt, stream, "test:fail", file, index + 1);
        try push_run_event(rt, stream, "test:complete", file, index + 1);
    }
    const started = try field(rt, holder, "startedAt");
    var duration: f64 = 0;
    if (value_module.is_number(started)) {
        duration = now_ms(rt) - value_module.to_number_unchecked(started);
        if (duration < 0) {
            duration = 0;
        }
    }
    const plan_data = object.create_plain_object(rt);
    try set_field(rt, plan_data, "nesting", value_module.from_number(0));
    try set_field(
        rt,
        plan_data,
        "count",
        value_module.from_number(@floatFromInt(length)),
    );
    try push_run_plain_event(rt, stream, "test:plan", plan_data);
    const duration_text = std.fmt.allocPrint(
        runtime_state.system_allocator(rt),
        "duration_ms {d}",
        .{duration},
    ) catch unreachable;
    defer runtime_state.system_allocator(rt).free(duration_text);
    const diagnostics = [_][]const u8{
        "tests", "suites 0", "pass 0", "fail", "cancelled 0", "skipped 0",
        "todo 0",
    };
    for (diagnostics) |name| {
        var message: []u8 = undefined;
        if (std.mem.eql(u8, name, "tests") or std.mem.eql(u8, name, "fail")) {
            message = std.fmt.allocPrint(
                runtime_state.system_allocator(rt),
                "{s} {d}",
                .{ name, length },
            ) catch unreachable;
        } else {
            message = std.fmt.allocPrint(
                runtime_state.system_allocator(rt),
                "{s}",
                .{name},
            ) catch unreachable;
        }
        defer runtime_state.system_allocator(rt).free(message);
        const data = object.create_plain_object(rt);
        try set_field(rt, data, "nesting", value_module.from_number(0));
        try set_field(rt, data, "message", text(rt, message));
        try set_field(rt, data, "level", text(rt, "info"));
        try push_run_plain_event(rt, stream, "test:diagnostic", data);
    }
    const duration_data = object.create_plain_object(rt);
    try set_field(rt, duration_data, "nesting", value_module.from_number(0));
    try set_field(rt, duration_data, "message", text(rt, duration_text));
    try set_field(rt, duration_data, "level", text(rt, "info"));
    try push_run_plain_event(rt, stream, "test:diagnostic", duration_data);
    const data = object.create_plain_object(rt);
    try set_field(rt, data, "success", value_module.from_boolean(length == 0));
    const counts = object.create_plain_object(rt);
    const count_value = value_module.from_number(@floatFromInt(length));
    try set_field(rt, counts, "tests", count_value);
    try set_field(rt, counts, "failed", count_value);
    try set_field(rt, counts, "passed", value_module.from_number(0));
    try set_field(rt, counts, "cancelled", value_module.from_number(0));
    try set_field(rt, counts, "skipped", value_module.from_number(0));
    try set_field(rt, counts, "todo", value_module.from_number(0));
    try set_field(rt, counts, "topLevel", count_value);
    try set_field(rt, counts, "suites", value_module.from_number(0));
    try set_field(rt, data, "counts", counts);
    try set_field(rt, data, "duration_ms", value_module.from_number(duration));
    try push_run_plain_event(rt, stream, "test:summary", data);
    _ = try node_shared.call_method(rt, stream, "push", &.{value_module.null_value});
    assert(value_module.is_object(stream));
    return undefined_value;
}

//
// Pushes one run event for a file, with the failure reason in its details.
//
pub fn push_run_event(
    rt: *Runtime,
    stream: Value,
    event_type: []const u8,
    file: Value,
    number: u64,
) Thrown!void {
    assert(event_type.len > 0);
    const data = object.create_plain_object(rt);
    try set_field(rt, data, "name", file);
    try set_field(rt, data, "nesting", value_module.from_number(0));
    try set_field(
        rt,
        data,
        "testId",
        value_module.from_number(@floatFromInt(number)),
    );
    try set_field(rt, data, "parentId", value_module.from_number(0));
    try set_field(rt, data, "file", file);
    try set_field(rt, data, "entryFile", file);
    const details = object.create_plain_object(rt);
    try set_field(rt, details, "duration_ms", value_module.from_number(0));
    try set_field(rt, details, "type", text(rt, "test"));
    if (std.mem.eql(u8, event_type, "test:fail") or
        std.mem.eql(u8, event_type, "test:complete"))
    {
        const reason = object.create_plain_object(rt);
        try set_field(rt, reason, "code", text(rt, "ERR_TEST_FAILURE"));
        try set_field(rt, reason, "failureType", text(rt, "testCodeFailure"));
        const cause = object.create_plain_object(rt);
        try set_field(
            rt,
            cause,
            "message",
            text(rt, "run() cannot run test files in a compiled program"),
        );
        try set_field(rt, reason, "cause", cause);
        try set_field(rt, details, "error", reason);
    }
    try set_field(rt, data, "details", details);
    try push_run_plain_event(rt, stream, event_type, data);
    assert(value_module.is_object(data));
}

test {
    _ = @import("node-test.test.zig");
}
