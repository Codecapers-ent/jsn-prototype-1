//
// Unit tests for node:test: the module surface, validation, mock, mock
// timers, run, the context and its assertions and snapshot, driven through
// the NativeModules harness the way a compiled program drives them, and the
// runner's record helpers. Reporter output and whole programs are covered
// by the examples and smoke tests against node.
//
// programs are covered by the examples and smoke tests against node.
//


const std = @import("std");
const node_test = @import("node-test.zig");
const test_runtime = @import("../test-runtime.zig");

const testing = std.testing;

test "escape_xml escapes the five xml characters" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const escaped = try node_test.escape_xml(rt, "<a & \"b\" 'c'>");
    defer node_test.free_bytes(rt, escaped);
    try testing.expectEqualStrings(
        "&lt;a &amp; &quot;b&quot; &apos;c&apos;&gt;",
        escaped,
    );
}

test "timer_apis holds the apis node can fake" {
    try testing.expectEqual(@as(usize, 4), node_test.timer_apis.len);
    try testing.expectEqualStrings("setTimeout", node_test.timer_apis[0]);
    try testing.expectEqualStrings("Date", node_test.timer_apis[3]);
}

test "export_names holds node's exports in order" {
    try testing.expectEqual(@as(usize, 17), node_test.export_names.len);
    try testing.expectEqualStrings("expectFailure", node_test.export_names[0]);
    try testing.expectEqualStrings("assert", node_test.export_names[16]);
}

const node_shared = @import("node-shared.zig");
const value_module = @import("../value.zig");

test "indent_lines indents every line" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const indented = try node_test.indent_lines(rt, "one\ntwo", "  ");
    defer node_test.free_bytes(rt, indented);
    try testing.expectEqualStrings("  one\n  two", indented);
}

test "indent_text gives two spaces a level" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const indent = try node_test.indent_text(rt, 3);
    defer node_test.free_bytes(rt, indent);
    try testing.expectEqualStrings("      ", indent);
}

test "make_record makes a pending record with hook lists" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "nextId", value_module.from_number(1));
    const record = try node_test.make_record(
        rt,
        state,
        "test",
        node_test.text(rt, "example"),
        value_module.undefined_value,
    );
    const status = try node_test.field(rt, record, "status");
    const status_bytes = try node_test.string_bytes(rt, status);
    defer node_test.free_bytes(rt, status_bytes);
    try testing.expectEqualStrings("pending", status_bytes);
    const hooks = try node_test.field(rt, record, "beforeEach");
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, hooks));
}

test "count_records counts tests suites and outcomes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "nextId", value_module.from_number(1));
    const root = try node_test.make_record(
        rt,
        state,
        "suite",
        node_test.text(rt, ""),
        value_module.undefined_value,
    );
    const passed = try node_test.make_record(
        rt,
        state,
        "test",
        node_test.text(rt, "passes"),
        root,
    );
    try node_test.set_field(rt, passed, "status", node_test.text(rt, "passed"));
    const skipped = try node_test.make_record(
        rt,
        state,
        "test",
        node_test.text(rt, "skips"),
        root,
    );
    try node_test.set_field(rt, skipped, "status", node_test.text(rt, "skipped"));
    const children = try node_test.field(rt, root, "children");
    _ = try node_shared.array_push(rt, children, passed);
    _ = try node_shared.array_push(rt, children, skipped);
    const counts = try node_test.count_records(rt, root);
    const tests = try node_test.field(rt, counts, "tests");
    const pass = try node_test.field(rt, counts, "pass");
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(tests));
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(pass));
}

test "child_is_filtered drops siblings of an only test" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "nextId", value_module.from_number(1));
    const root = try node_test.make_record(
        rt,
        state,
        "suite",
        node_test.text(rt, ""),
        value_module.undefined_value,
    );
    const only = try node_test.make_record(
        rt,
        state,
        "test",
        node_test.text(rt, "only"),
        root,
    );
    try node_test.set_field(rt, only, "only", value_module.true_value);
    const other = try node_test.make_record(
        rt,
        state,
        "test",
        node_test.text(rt, "other"),
        root,
    );
    try node_test.set_field(rt, other, "only", value_module.false_value);
    node_shared.state_set(rt, state, "root", root);
    const children = try node_test.field(rt, root, "children");
    _ = try node_shared.array_push(rt, children, only);
    _ = try node_shared.array_push(rt, children, other);
    try testing.expect(!try node_test.child_is_filtered(rt, state, root, only));
    try testing.expect(try node_test.child_is_filtered(rt, state, root, other));
}

test "settle_status fails a plan mismatch and passes a clean test" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "nextId", value_module.from_number(1));
    const record = try node_test.make_record(
        rt,
        state,
        "test",
        node_test.text(rt, "planned"),
        value_module.undefined_value,
    );
    try node_test.set_field(rt, record, "status", node_test.text(rt, "running"));
    try node_test.set_field(rt, record, "planExpected", value_module.from_number(2));
    try node_test.set_field(rt, record, "planCount", value_module.from_number(1));
    try node_test.settle_status(rt, state, record);
    const status = try node_test.field(rt, record, "status");
    const status_bytes = try node_test.string_bytes(rt, status);
    defer node_test.free_bytes(rt, status_bytes);
    try testing.expectEqualStrings("failed", status_bytes);
}

const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const promise_module = @import("../promise.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`.
//
fn prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Calls `callee` with `arguments` and returns the outcome.
//
fn call_value(
    rt: *Runtime,
    callee: Value,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(
        rt,
        function.call(rt, callee, undefined_value, arguments),
    );
}

//
// Calls method `name` of `target` with `arguments` and returns the outcome.
//
fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) test_runtime.Outcome {
    const method = prop(rt, target, name) catch unreachable;
    return test_runtime.outcome_of(
        rt,
        function.call(rt, method, target, arguments),
    );
}

//
// Returns the text of a Latin-1 string value.
//
fn text_of(rt: *Runtime, value: Value) ![]const u8 {
    try testing.expect(value_module.is_string(value));
    const units = string.units_of(rt, value);
    try testing.expect(units.latin1 != null);
    return units.latin1.?;
}

//
// Returns a string value for ASCII text.
//
fn txt(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Checks the outcome threw an error with `code` and a message holding
// `part`.
//
fn expect_coded_throw(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    code: []const u8,
    part: []const u8,
) !void {
    if (outcome == .value) {
        return error.TestExpectedThrow;
    }
    try testing.expect(outcome.thrown != undefined_value);
    const thrown_code = try prop(rt, outcome.thrown, "code");
    try testing.expectEqualStrings(code, try text_of(rt, thrown_code));
    const message = try text_of(rt, try prop(rt, outcome.thrown, "message"));
    try testing.expect(std.mem.indexOf(u8, message, part) != null);
}

//
// Builds a node:test state from the real dependency modules and creates
// the module in it, for tests that drive the runner's internals.
//
fn make_module_state(
    rt: *Runtime,
    modules: *node_modules_test.NativeModules,
) !Value {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "ERR_INVALID_STATE",
        "ERR_INVALID_THIS",     "ERR_OUT_OF_RANGE",     "validateAbortSignal",
    };
    for (error_names) |name| {
        const value = modules.export_of("node:internal/errors", name);
        node_shared.state_set(rt, state, name, value);
    }
    node_shared.state_set(
        rt,
        state,
        "strictAssert",
        modules.export_of("node:assert/strict", "default"),
    );
    node_shared.state_set(
        rt,
        state,
        "process",
        modules.export_of("node:internal/globals/process", "default"),
    );
    node_shared.state_set(
        rt,
        state,
        "inspect",
        modules.export_of("node:util", "inspect"),
    );
    node_shared.state_set(
        rt,
        state,
        "fs",
        modules.export_of("node:fs", "default"),
    );
    node_shared.state_set(
        rt,
        state,
        "Readable",
        modules.export_of("node:stream", "Readable"),
    );
    node_shared.state_set(
        rt,
        state,
        "AsyncLocalStorage",
        modules.export_of("node:async_hooks", "AsyncLocalStorage"),
    );
    node_shared.state_set(
        rt,
        state,
        "os",
        modules.export_of("node:os", "default"),
    );
    try node_test.create_test_module(rt, state);
    return state;
}

test "node:test surface has node's names, lengths, identities and order" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const test_function = modules.export_of("node:test", "default");
    try testing.expectEqual(test_function, modules.export_of("node:test", "test"));
    try testing.expectEqual(test_function, modules.export_of("node:test", "it"));
    const describe = modules.export_of("node:test", "describe");
    try testing.expectEqual(describe, modules.export_of("node:test", "suite"));
    try testing.expectEqualStrings(
        "test",
        try text_of(rt, try prop(rt, test_function, "name")),
    );
    const length = try prop(rt, test_function, "length");
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(length));
    try testing.expectEqual(
        undefined_value,
        try prop(rt, test_function, "prototype"),
    );
    const variants = [_][]const u8{ "expectFailure", "skip", "todo", "only" };
    for (variants) |name| {
        const variant = try prop(rt, test_function, name);
        try testing.expectEqualStrings("", try text_of(rt, try prop(rt, variant, "name")));
        const variant_length = try prop(rt, variant, "length");
        try testing.expectEqual(
            @as(f64, 3),
            value_module.to_number_unchecked(variant_length),
        );
        const describe_variant = try prop(rt, describe, name);
        try testing.expect(variant != describe_variant);
    }
    const hooks = [_][]const u8{ "before", "after", "beforeEach", "afterEach" };
    for (hooks) |name| {
        const hook = modules.export_of("node:test", name);
        try testing.expectEqualStrings("", try text_of(rt, try prop(rt, hook, "name")));
        const hook_length = try prop(rt, hook, "length");
        try testing.expectEqual(
            @as(f64, 2),
            value_module.to_number_unchecked(hook_length),
        );
    }
    const object_global = test_runtime.lookup(rt, "Object");
    const keys = call_method(rt, object_global, "keys", &.{test_function}).value;
    try testing.expectEqual(@as(u64, 17), try node_shared.array_length(rt, keys));
    const first_key = try node_shared.array_at(rt, keys, 0);
    try testing.expectEqualStrings("expectFailure", try text_of(rt, first_key));
    const mock = modules.export_of("node:test", "mock");
    try testing.expectEqual(mock, try prop(rt, test_function, "mock"));
    const snapshot = modules.export_of("node:test", "snapshot");
    try testing.expectEqual(snapshot, try prop(rt, test_function, "snapshot"));
    const assert_object = modules.export_of("node:test", "assert");
    try testing.expectEqual(assert_object, try prop(rt, test_function, "assert"));
    const get_context = modules.export_of("node:test", "getTestContext");
    try testing.expectEqual(
        undefined_value,
        call_value(rt, get_context, &.{}).value,
    );
    const run_function = modules.export_of("node:test", "run");
    try testing.expectEqualStrings(
        "run",
        try text_of(rt, try prop(rt, run_function, "name")),
    );
}

test "registration validation throws node's errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const test_function = modules.export_of("node:test", "test");
    const bad_timeout = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad_timeout, "timeout", txt(rt, "1"));
    try expect_coded_throw(
        rt,
        call_value(rt, test_function, &.{ txt(rt, "x"), bad_timeout }),
        "ERR_INVALID_ARG_TYPE",
        "\"options.timeout\" property must be of type number",
    );
    const negative = object.create_plain_object(rt);
    try node_shared.set_property(
        rt,
        negative,
        "timeout",
        value_module.from_number(-1),
    );
    try expect_coded_throw(
        rt,
        call_value(rt, test_function, &.{ txt(rt, "x"), negative }),
        "ERR_OUT_OF_RANGE",
        "\"options.timeout\" is out of range",
    );
    const bad_concurrency = object.create_plain_object(rt);
    try node_shared.set_property(
        rt,
        bad_concurrency,
        "concurrency",
        txt(rt, "2"),
    );
    try expect_coded_throw(
        rt,
        call_value(rt, test_function, &.{ txt(rt, "x"), bad_concurrency }),
        "ERR_INVALID_ARG_TYPE",
        "one of type boolean or number",
    );
    const bad_signal = object.create_plain_object(rt);
    const signal_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, signal_options, "signal", bad_signal);
    try expect_coded_throw(
        rt,
        call_value(rt, test_function, &.{ txt(rt, "x"), signal_options }),
        "ERR_INVALID_ARG_TYPE",
        "instance of AbortSignal",
    );
    const bad_tags = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad_tags, "tags", txt(rt, "a"));
    try expect_coded_throw(
        rt,
        call_value(rt, test_function, &.{ txt(rt, "x"), bad_tags }),
        "ERR_INVALID_ARG_TYPE",
        "\"options.tags\" property must be an instance of Array",
    );
    const before = modules.export_of("node:test", "before");
    const hook_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, hook_options, "signal", bad_signal);
    const recorder = node_shared.make_plain_function(
        rt,
        nothing_for_test,
        "recorder",
        0,
        node_shared.make_state(rt),
    );
    try expect_coded_throw(
        rt,
        call_value(rt, before, &.{ recorder, hook_options }),
        "ERR_INVALID_ARG_TYPE",
        "instance of AbortSignal",
    );
}

//
// A function that does nothing, for registration tests.
//
fn nothing_for_test(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// A function that adds its two arguments, for mock tests.
//
fn add_for_test(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = rt;
    const first = value_module.to_number_unchecked(define.argument(call, 0));
    const second = value_module.to_number_unchecked(define.argument(call, 1));
    return value_module.from_number(first + second);
}

//
// A function that throws an error with the message "boom".
//
fn throw_for_test(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = call;
    const constructor = runtime_state.intrinsic(rt, .error_constructor);
    const made = try function.construct(
        rt,
        constructor,
        &.{txt(rt, "boom")},
        constructor,
    );
    return runtime_state.throw_value(rt, made);
}

test "mock.fn records calls and honours implementations and return values" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const mock = modules.export_of("node:test", "mock");
    try expect_coded_throw(
        rt,
        call_method(rt, mock, "fn", &.{value_module.from_number(123)}),
        "ERR_INVALID_ARG_TYPE",
        "\"original\" argument must be of type function",
    );
    const add = node_shared.make_plain_function(
        rt,
        add_for_test,
        "add",
        2,
        node_shared.make_state(rt),
    );
    const made = call_method(rt, mock, "fn", &.{add}).value;
    try testing.expectEqualStrings("add", try text_of(rt, try prop(rt, made, "name")));
    const made_length = try prop(rt, made, "length");
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(made_length));
    const sum = call_value(
        rt,
        made,
        &.{ value_module.from_number(1), value_module.from_number(2) },
    ).value;
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(sum));
    const mock_object = try prop(rt, made, "mock");
    const calls = try prop(rt, mock_object, "calls");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, calls));
    const entry = try node_shared.array_at(rt, calls, 0);
    const result = try prop(rt, entry, "result");
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(result));
    try testing.expectEqual(undefined_value, try prop(rt, entry, "target"));
    const stack = try prop(rt, entry, "stack");
    try testing.expect(value_module.is_object(stack));
    const count = call_method(rt, mock_object, "callCount", &.{}).value;
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(count));
    _ = call_method(
        rt,
        mock_object,
        "mockReturnValue",
        &.{value_module.from_number(99)},
    ).value;
    const returned = call_value(rt, made, &.{}).value;
    try testing.expectEqual(
        @as(f64, 99),
        value_module.to_number_unchecked(returned),
    );
    const once = node_shared.make_plain_function(
        rt,
        add_for_test,
        "once",
        2,
        node_shared.make_state(rt),
    );
    _ = call_method(rt, mock_object, "mockImplementationOnce", &.{once}).value;
    const once_result = call_value(
        rt,
        made,
        &.{ value_module.from_number(4), value_module.from_number(5) },
    ).value;
    try testing.expectEqual(
        @as(f64, 9),
        value_module.to_number_unchecked(once_result),
    );
    try expect_coded_throw(
        rt,
        call_method(
            rt,
            mock_object,
            "mockImplementation",
            &.{value_module.from_number(1)},
        ),
        "ERR_INVALID_ARG_TYPE",
        "\"implementation\" argument must be of type function",
    );
    _ = call_method(rt, mock_object, "resetCalls", &.{}).value;
    const cleared = try prop(rt, mock_object, "calls");
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, cleared));
    const thrower = node_shared.make_plain_function(
        rt,
        throw_for_test,
        "thrower",
        0,
        node_shared.make_state(rt),
    );
    const throwing = call_method(rt, mock, "fn", &.{thrower}).value;
    const outcome = call_value(rt, throwing, &.{});
    try testing.expect(outcome.thrown != undefined_value);
    const throwing_calls = try prop(rt, try prop(rt, throwing, "mock"), "calls");
    const throwing_entry = try node_shared.array_at(rt, throwing_calls, 0);
    const recorded_error = try prop(rt, throwing_entry, "error");
    try testing.expectEqualStrings(
        "boom",
        try text_of(rt, try prop(rt, recorded_error, "message")),
    );
    const bare = call_method(rt, mock, "fn", &.{}).value;
    try testing.expectEqualStrings(
        "original",
        try text_of(rt, try prop(rt, bare, "name")),
    );
    try testing.expectEqual(undefined_value, call_value(rt, bare, &.{}).value);
}

test "mock method, getter, setter and property replace and restore" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const mock = modules.export_of("node:test", "mock");
    const target = object.create_plain_object(rt);
    const greet = node_shared.make_plain_function(
        rt,
        greet_for_test,
        "greet",
        0,
        node_shared.make_state(rt),
    );
    try node_shared.set_property(rt, target, "greet", greet);
    try node_shared.set_property(rt, target, "label", txt(rt, "original"));
    try expect_coded_throw(
        rt,
        call_method(rt, mock, "method", &.{ target, txt(rt, "missing") }),
        "ERR_INVALID_ARG_VALUE",
        "'methodName' must be a method. Received undefined",
    );
    try expect_coded_throw(
        rt,
        call_method(
            rt,
            mock,
            "method",
            &.{ target, value_module.from_number(123) },
        ),
        "ERR_INVALID_ARG_TYPE",
        "one of type string or symbol",
    );
    try expect_coded_throw(
        rt,
        call_method(rt, mock, "method", &.{ value_module.null_value, txt(rt, "x") }),
        "ERR_INVALID_ARG_TYPE",
        "\"object\" argument must be of type object. Received null",
    );
    const replacement = node_shared.make_plain_function(
        rt,
        mocked_for_test,
        "replacement",
        0,
        node_shared.make_state(rt),
    );
    const method_mock = call_method(
        rt,
        mock,
        "method",
        &.{ target, txt(rt, "greet"), replacement },
    ).value;
    try testing.expectEqualStrings(
        "greet",
        try text_of(rt, try prop(rt, method_mock, "name")),
    );
    const greeted = call_method(rt, target, "greet", &.{}).value;
    try testing.expectEqualStrings("mocked", try text_of(rt, greeted));
    _ = call_method(rt, try prop(rt, method_mock, "mock"), "restore", &.{}).value;
    const restored = call_method(rt, target, "greet", &.{}).value;
    try testing.expectEqualStrings("hello", try text_of(rt, restored));
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "times", value_module.from_number(1));
    _ = call_method(
        rt,
        mock,
        "method",
        &.{ target, txt(rt, "greet"), replacement, options },
    ).value;
    const first = call_method(rt, target, "greet", &.{}).value;
    const second = call_method(rt, target, "greet", &.{}).value;
    try testing.expectEqualStrings("mocked", try text_of(rt, first));
    try testing.expectEqualStrings("hello", try text_of(rt, second));
    _ = call_method(rt, mock, "restoreAll", &.{}).value;
    const bad_times = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad_times, "times", value_module.from_number(0));
    try expect_coded_throw(
        rt,
        call_method(
            rt,
            mock,
            "method",
            &.{ target, txt(rt, "greet"), replacement, bad_times },
        ),
        "ERR_OUT_OF_RANGE",
        "\"options.times\" is out of range",
    );
    try expect_coded_throw(
        rt,
        call_method(rt, mock, "getter", &.{ target, txt(rt, "label") }),
        "ERR_INVALID_ARG_VALUE",
        "'methodName' must be a method",
    );
    try expect_coded_throw(
        rt,
        call_method(
            rt,
            mock,
            "property",
            &.{ target, txt(rt, "missing"), value_module.from_number(1) },
        ),
        "ERR_INVALID_ARG_VALUE",
        "'propertyName' is not a property of the object",
    );
    const proxy = call_method(
        rt,
        mock,
        "property",
        &.{ target, txt(rt, "label"), txt(rt, "mocked label") },
    ).value;
    try testing.expect(proxy != target);
    try testing.expectEqualStrings(
        "mocked label",
        try text_of(rt, try prop(rt, target, "label")),
    );
    _ = call_method(rt, mock, "restoreAll", &.{}).value;
    try testing.expectEqualStrings(
        "original",
        try text_of(rt, try prop(rt, target, "label")),
    );
    const tracker_prototype = try object.get_prototype_of(rt, mock);
    const constructor = try prop(rt, tracker_prototype, "constructor");
    try testing.expectEqualStrings(
        "MockTracker",
        try text_of(rt, try prop(rt, constructor, "name")),
    );
    const made_tracker = try function.construct(rt, constructor, &.{}, constructor);
    try testing.expectEqual(
        tracker_prototype,
        try object.get_prototype_of(rt, made_tracker),
    );
    const no_new = call_value(rt, constructor, &.{});
    try testing.expect(no_new.thrown != undefined_value);
}

//
// A function that gives "hello", for mock method tests.
//
fn greet_for_test(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = call;
    return txt(rt, "hello");
}

//
// A function that gives "mocked", for mock method tests.
//
fn mocked_for_test(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = call;
    return txt(rt, "mocked");
}

test "mock timers fake the clock and validate as node does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const mock = modules.export_of("node:test", "mock");
    const timers = try prop(rt, mock, "timers");
    try expect_coded_throw(
        rt,
        call_method(rt, timers, "tick", &.{value_module.from_number(1)}),
        "ERR_INVALID_STATE",
        "You should enable MockTimers first",
    );
    const bad_apis = object.create_plain_object(rt);
    const apis = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, apis, txt(rt, "bogus"));
    try node_shared.set_property(rt, bad_apis, "apis", apis);
    try expect_coded_throw(
        rt,
        call_method(rt, timers, "enable", &.{bad_apis}),
        "ERR_INVALID_ARG_VALUE",
        "option bogus is not supported",
    );
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "now", value_module.from_number(1000));
    _ = call_method(rt, timers, "enable", &.{options}).value;
    defer _ = call_method(rt, timers, "reset", &.{}).value;
    try expect_coded_throw(
        rt,
        call_method(rt, timers, "enable", &.{}),
        "ERR_INVALID_STATE",
        "MockTimers is already enabled!",
    );
    const date_global = test_runtime.lookup(rt, "Date");
    const now = call_method(rt, date_global, "now", &.{}).value;
    try testing.expectEqual(@as(f64, 1000), value_module.to_number_unchecked(now));
    const log = node_shared.make_array(rt);
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "log", log);
    const callback = node_shared.make_plain_function(
        rt,
        record_for_test,
        "callback",
        0,
        state,
    );
    const set_timeout = test_runtime.lookup(rt, "setTimeout");
    const handle = call_value(
        rt,
        set_timeout,
        &.{ callback, value_module.from_number(500) },
    ).value;
    const run_at = try prop(rt, handle, "runAt");
    try testing.expectEqual(
        @as(f64, 1500),
        value_module.to_number_unchecked(run_at),
    );
    try testing.expectEqual(
        value_module.true_value,
        call_method(rt, handle, "hasRef", &.{}).value,
    );
    _ = call_method(rt, timers, "tick", &.{value_module.from_number(499)}).value;
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, log));
    _ = call_method(rt, timers, "tick", &.{value_module.from_number(1)}).value;
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, log));
    try expect_coded_throw(
        rt,
        call_method(rt, timers, "tick", &.{value_module.from_number(-1)}),
        "ERR_INVALID_ARG_VALUE",
        "'time' -1. Received 'positive integer'",
    );
    try expect_coded_throw(
        rt,
        call_method(rt, timers, "setTime", &.{txt(rt, "x")}),
        "ERR_INVALID_ARG_TYPE",
        "\"time\" argument must be of type number",
    );
    _ = call_method(rt, timers, "setTime", &.{value_module.from_number(5000)}).value;
    const set_time_now = call_method(rt, date_global, "now", &.{}).value;
    try testing.expectEqual(
        @as(f64, 5000),
        value_module.to_number_unchecked(set_time_now),
    );
    _ = call_method(rt, timers, "reset", &.{}).value;
    try expect_coded_throw(
        rt,
        call_method(rt, timers, "runAll", &.{}),
        "ERR_INVALID_STATE",
        "You should enable MockTimers first",
    );
}

//
// Records a call in the log array the function's state holds.
//
fn record_for_test(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, value_module.true_value);
    return undefined_value;
}

test "run validates its options and gives a TestsStream" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const run_function = modules.export_of("node:test", "run");
    try expect_coded_throw(
        rt,
        call_value(rt, run_function, &.{value_module.from_number(123)}),
        "ERR_INVALID_ARG_TYPE",
        "\"options\" argument must be of type object",
    );
    const bad_files = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad_files, "files", txt(rt, "x"));
    try expect_coded_throw(
        rt,
        call_value(rt, run_function, &.{bad_files}),
        "ERR_INVALID_ARG_TYPE",
        "\"options.files\" property must be an instance of Array",
    );
    const bad_timeout = object.create_plain_object(rt);
    try node_shared.set_property(
        rt,
        bad_timeout,
        "timeout",
        value_module.from_number(-1),
    );
    try expect_coded_throw(
        rt,
        call_value(rt, run_function, &.{bad_timeout}),
        "ERR_OUT_OF_RANGE",
        "\"options.timeout\" is out of range",
    );
    const bad_isolation = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad_isolation, "isolation", txt(rt, "bogus"));
    try expect_coded_throw(
        rt,
        call_value(rt, run_function, &.{bad_isolation}),
        "ERR_INVALID_ARG_VALUE",
        "must be one of: 'process', 'none'",
    );
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "files", node_shared.make_array(rt));
    const stream = call_value(rt, run_function, &.{options}).value;
    const constructor = try prop(rt, stream, "constructor");
    try testing.expectEqualStrings(
        "TestsStream",
        try text_of(rt, try prop(rt, constructor, "name")),
    );
    _ = call_method(rt, stream, "destroy", &.{}).value;
}

test "context getters, plan and assert object follow node" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const state = try make_module_state(rt, &modules);
    const root = try node_shared.state_get(rt, state, "root");
    const record = try node_test.make_record(
        rt,
        state,
        "test",
        txt(rt, "example"),
        root,
    );
    const context = try node_test.make_context(rt, state, record);
    try testing.expectEqualStrings(
        "example",
        try text_of(rt, try prop(rt, context, "name")),
    );
    try testing.expectEqualStrings(
        "example",
        try text_of(rt, try prop(rt, context, "fullName")),
    );
    try testing.expectEqual(value_module.false_value, try prop(rt, context, "passed"));
    try testing.expectEqual(value_module.null_value, try prop(rt, context, "error"));
    try testing.expectEqual(undefined_value, try prop(rt, context, "workerId"));
    const attempt = try prop(rt, context, "attempt");
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(attempt));
    const tags = try prop(rt, context, "tags");
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, tags));
    _ = call_method(rt, context, "diagnostic", &.{txt(rt, "note")}).value;
    const diagnostics = try node_test.field(rt, record, "diagnostics");
    try testing.expectEqual(
        @as(u64, 1),
        try node_shared.array_length(rt, diagnostics),
    );
    _ = call_method(rt, context, "plan", &.{value_module.from_number(1)}).value;
    try expect_coded_throw(
        rt,
        call_method(rt, context, "plan", &.{value_module.from_number(1)}),
        "ERR_TEST_FAILURE",
        "cannot set plan more than once",
    );
    const assert_object = try prop(rt, context, "assert");
    _ = call_method(rt, assert_object, "ok", &.{value_module.true_value}).value;
    const plan_count = try node_test.field(rt, record, "planCount");
    try testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(plan_count),
    );
    const mock = modules.export_of("node:test", "mock");
    const spy = call_method(rt, mock, "fn", &.{}).value;
    _ = call_value(rt, spy, &.{txt(rt, "a")}).value;
    _ = call_method(rt, assert_object, "called", &.{spy}).value;
    _ = call_method(
        rt,
        assert_object,
        "callCount",
        &.{ spy, value_module.from_number(1) },
    ).value;
    _ = call_method(
        rt,
        assert_object,
        "lastCalledWith",
        &.{ spy, txt(rt, "a") },
    ).value;
    try expect_coded_throw(
        rt,
        call_method(
            rt,
            assert_object,
            "callCount",
            &.{ spy, value_module.from_number(2) },
        ),
        "ERR_ASSERTION",
        "to have been called 2 times, but it was called 1 times",
    );
    const suite_record = try node_test.make_record(
        rt,
        state,
        "suite",
        txt(rt, "group"),
        root,
    );
    const suite_context = try node_test.make_context(rt, state, suite_record);
    try testing.expectEqualStrings(
        "group",
        try text_of(rt, try prop(rt, suite_context, "name")),
    );
    try testing.expectEqual(undefined_value, try prop(rt, suite_context, "assert"));
    const prototype = try object.get_prototype_of(rt, context);
    const constructor = try prop(rt, prototype, "constructor");
    try testing.expectEqualStrings(
        "TestContext",
        try text_of(rt, try prop(rt, constructor, "name")),
    );
}

test "snapshot serialising, escaping and validation follow node" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const state = try make_module_state(rt, &modules);
    const escaped = try node_test.escape_snapshot(rt, "a`b${c}\\d");
    defer node_test.free_bytes(rt, escaped);
    try testing.expectEqualStrings("a\\`b\\${c}\\\\d", escaped);
    const unescaped = try node_test.unescape_snapshot(rt, escaped);
    defer node_test.free_bytes(rt, unescaped);
    try testing.expectEqualStrings("a`b${c}\\d", unescaped);
    const serializers = node_shared.make_array(rt);
    const value = object.create_plain_object(rt);
    try node_shared.set_property(rt, value, "a", value_module.from_number(1));
    const serialized = try node_test.serialize_snapshot(
        rt,
        state,
        serializers,
        value,
    );
    try testing.expectEqualStrings(
        "{\n  \"a\": 1\n}",
        try text_of(rt, serialized),
    );
    const undefined_serialized = try node_test.serialize_snapshot(
        rt,
        state,
        serializers,
        undefined_value,
    );
    try testing.expectEqualStrings(
        "undefined",
        try text_of(rt, undefined_serialized),
    );
    const snapshot = modules.export_of("node:test", "snapshot");
    try expect_coded_throw(
        rt,
        call_method(
            rt,
            snapshot,
            "setDefaultSnapshotSerializers",
            &.{txt(rt, "x")},
        ),
        "ERR_INVALID_ARG_TYPE",
        "serializers",
    );
    try expect_coded_throw(
        rt,
        call_method(rt, snapshot, "setResolveSnapshotPath", &.{txt(rt, "x")}),
        "ERR_INVALID_ARG_TYPE",
        "fn",
    );
    const assert_object = modules.export_of("node:test", "assert");
    try expect_coded_throw(
        rt,
        call_method(
            rt,
            assert_object,
            "register",
            &.{ value_module.from_number(1), txt(rt, "x") },
        ),
        "ERR_INVALID_ARG_TYPE",
        "name",
    );
}

test "record helpers settle, count and note as node does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const state = try make_module_state(rt, &modules);
    const root = try node_shared.state_get(rt, state, "root");
    const skipped = try node_test.make_record(
        rt,
        state,
        "test",
        txt(rt, "skips"),
        root,
    );
    try node_test.set_field(rt, skipped, "isSkip", value_module.true_value);
    try node_test.settle_status(rt, state, skipped);
    try testing.expect(try node_test.field_equals(rt, skipped, "status", "skipped"));
    const note = try node_test.record_note(rt, skipped);
    try testing.expectEqualStrings(" # SKIP", try text_of(rt, note));
    const mark = try node_test.record_mark(rt, skipped);
    try testing.expectEqualStrings("﹣ ", mark);
    const todo = try node_test.make_record(rt, state, "test", txt(rt, "later"), root);
    try node_test.set_field(rt, todo, "isTodo", value_module.true_value);
    try node_test.set_field(rt, todo, "error", txt(rt, "not yet"));
    try node_test.settle_status(rt, state, todo);
    try testing.expect(try node_test.field_equals(rt, todo, "status", "todo"));
    try testing.expect(try node_test.field_is_true(rt, todo, "todoFailed"));
    const expected = try node_test.make_record(
        rt,
        state,
        "test",
        txt(rt, "expected"),
        root,
    );
    try node_test.set_field(rt, expected, "expectFailure", value_module.true_value);
    try node_test.settle_status(rt, state, expected);
    try testing.expect(try node_test.field_equals(rt, expected, "status", "failed"));
    const children = try node_test.field(rt, root, "children");
    _ = try node_shared.array_push(rt, children, skipped);
    _ = try node_shared.array_push(rt, children, todo);
    _ = try node_shared.array_push(rt, children, expected);
    const counts = try node_test.count_records(rt, root);
    const tests = try node_test.field(rt, counts, "tests");
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(tests));
    const fail = try node_test.field(rt, counts, "fail");
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(fail));
    const full = try node_test.full_name(rt, skipped);
    try testing.expectEqualStrings("skips", try text_of(rt, full));
    try testing.expect(try node_test.is_failing(rt, expected));
    try testing.expect(!try node_test.is_failing(rt, skipped));
}

//
// Records a written chunk in the lines array the function's state holds.
//
fn capture_write(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const lines = try node_shared.state_get(rt, state, "lines");
    _ = try node_shared.array_push(rt, lines, define.argument(call, 0));
    return value_module.true_value;
}

//
// Makes a fake process for reporter tests: an env naming the reporter
// and a stdout recording each written line in `lines`.
//
fn fake_process(rt: *Runtime, reporter: []const u8, lines: Value) !Value {
    const capture_state = node_shared.make_state(rt);
    node_shared.state_set(rt, capture_state, "lines", lines);
    const process = object.create_plain_object(rt);
    const env = object.create_plain_object(rt);
    try node_shared.set_property(rt, env, "NODE_TEST_REPORTER", txt(rt, reporter));
    try node_shared.set_property(rt, process, "env", env);
    const stdout = object.create_plain_object(rt);
    const write = node_shared.make_plain_function(
        rt,
        capture_write,
        "write",
        1,
        capture_state,
    );
    try node_shared.set_property(rt, stdout, "write", write);
    try node_shared.set_property(rt, process, "stdout", stdout);
    return process;
}

//
// Adds a record of `kind` and `status` under `parent` and returns it.
//
fn add_record(
    rt: *Runtime,
    state: Value,
    parent: Value,
    kind: []const u8,
    name: []const u8,
    status: []const u8,
) !Value {
    const record = try node_test.make_record(rt, state, kind, txt(rt, name), parent);
    try node_test.set_field(rt, record, "status", txt(rt, status));
    try node_test.set_field(
        rt,
        record,
        "durationMs",
        value_module.from_number(1.5),
    );
    const children = try node_test.field(rt, parent, "children");
    _ = try node_shared.array_push(rt, children, record);
    return record;
}

//
// Builds a record tree holding every outcome a reporter prints.
//
fn reporter_tree(rt: *Runtime, state: Value, root: Value) !void {
    const suite = try add_record(rt, state, root, "suite", "group <one>", "failed");
    _ = try add_record(rt, state, suite, "test", "passes", "passed");
    const failed = try add_record(rt, state, suite, "test", "fails & breaks", "failed");
    const error_global = test_runtime.lookup(rt, "Error");
    const failure = try function.construct(
        rt,
        error_global,
        &.{txt(rt, "boom")},
        error_global,
    );
    try node_test.set_field(rt, failed, "error", failure);
    const diagnostics = try node_test.field(rt, failed, "diagnostics");
    _ = try node_shared.array_push(rt, diagnostics, txt(rt, "a note"));
    const skipped = try add_record(rt, state, root, "test", "skips", "skipped");
    try node_test.set_field(rt, skipped, "isSkip", value_module.true_value);
    try node_test.set_field(rt, skipped, "skipMessage", txt(rt, "not now"));
    const todo = try add_record(rt, state, root, "test", "later", "todo");
    try node_test.set_field(rt, todo, "isTodo", value_module.true_value);
    try node_test.set_field(rt, todo, "todoMessage", txt(rt, "write it"));
    const todo_failed = try add_record(rt, state, root, "test", "todo fails", "todo");
    try node_test.set_field(rt, todo_failed, "isTodo", value_module.true_value);
    try node_test.set_field(rt, todo_failed, "todoFailed", value_module.true_value);
    try node_test.set_field(rt, todo_failed, "error", txt(rt, "not yet"));
    _ = try add_record(rt, state, root, "test", "cancelled one", "cancelled");
    _ = try add_record(rt, state, root, "test", "filtered one", "filtered");
    const expected = try add_record(rt, state, root, "test", "expected", "passed");
    try node_test.set_field(rt, expected, "expectFailure", value_module.true_value);
}

test "reporters print every outcome in their form" {
    //
    // Spec, tap, dot and junit each print the same record tree and
    // summary to the fake stdout, a log event prints in each form, and
    // an unknown reporter name falls back to spec.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const reporters = [_][]const u8{ "spec", "tap", "dot", "junit", "bogus" };
    for (reporters) |reporter| {
        const state = try make_module_state(rt, &modules);
        const lines = node_shared.make_array(rt);
        node_shared.state_set(rt, state, "process", try fake_process(rt, reporter, lines));
        const root = try node_shared.state_get(rt, state, "root");
        try reporter_tree(rt, state, root);
        const children = try node_test.field(rt, root, "children");
        const count = try node_shared.array_length(rt, children);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const child = try node_shared.array_at(rt, children, index);
            try node_test.queue_report(rt, state, child);
        }
        try node_test.queue_log(rt, state, root, txt(rt, "hello log"));
        try node_test.flush_reporter(rt, state);
        const counts = try node_test.count_records(rt, root);
        try node_test.print_summary(rt, state, root, counts);
        const written = try node_shared.array_length(rt, lines);
        try testing.expect(written > 3);
        var joined: std.ArrayList(u8) = .empty;
        defer joined.deinit(testing.allocator);
        var line_index: u64 = 0;
        while (line_index < written) : (line_index += 1) {
            const line = try node_shared.array_at(rt, lines, line_index);
            const bytes = try node_test.string_bytes(rt, line);
            defer node_test.free_bytes(rt, bytes);
            try joined.appendSlice(testing.allocator, bytes);
        }
        if (std.mem.eql(u8, reporter, "tap")) {
            try testing.expect(std.mem.indexOf(u8, joined.items, "TAP version 13") != null);
            try testing.expect(std.mem.indexOf(u8, joined.items, "not ok") != null);
            try testing.expect(std.mem.indexOf(u8, joined.items, "# SKIP") != null);
        } else if (std.mem.eql(u8, reporter, "junit")) {
            try testing.expect(std.mem.indexOf(u8, joined.items, "<testsuites") != null);
            try testing.expect(std.mem.indexOf(u8, joined.items, "</testsuites>") != null);
            try testing.expect(std.mem.indexOf(u8, joined.items, "&lt;one&gt;") != null);
        } else if (std.mem.eql(u8, reporter, "dot")) {
            try testing.expect(std.mem.indexOf(u8, joined.items, "Failed tests:") != null);
            try testing.expect(std.mem.indexOf(u8, joined.items, "X") != null);
        } else {
            try testing.expect(std.mem.indexOf(u8, joined.items, "passes") != null);
            try testing.expect(std.mem.indexOf(u8, joined.items, "hello log") != null);
            try testing.expect(std.mem.indexOf(u8, joined.items, "failing tests") != null);
        }
    }
}

test "context methods follow node's edges" {
    //
    // Skip, todo, runOnly, log, signal, filePath and the mock getter
    // work on a test context, plan validates its count, and waitFor
    // resolves when its function stops throwing.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const state = try make_module_state(rt, &modules);
    const lines = node_shared.make_array(rt);
    node_shared.state_set(rt, state, "process", try fake_process(rt, "spec", lines));
    const root = try node_shared.state_get(rt, state, "root");
    const record = try node_test.make_record(rt, state, "test", txt(rt, "example"), root);
    const context = try node_test.make_context(rt, state, record);
    const signal = try prop(rt, context, "signal");
    try testing.expect(value_module.is_object(signal));
    const file_path = try prop(rt, context, "filePath");
    try testing.expect(
        value_module.is_string(file_path) or file_path == undefined_value,
    );
    const mock = try prop(rt, context, "mock");
    try testing.expect(value_module.is_object(mock));
    _ = call_method(rt, context, "log", &.{txt(rt, "a log line")}).value;
    _ = call_method(rt, context, "diagnostic", &.{txt(rt, "a diagnostic")}).value;
    try expect_coded_throw(
        rt,
        call_method(rt, context, "plan", &.{value_module.from_number(-1)}),
        "ERR_OUT_OF_RANGE",
        "count",
    );
    try expect_coded_throw(
        rt,
        call_method(rt, context, "plan", &.{txt(rt, "x")}),
        "ERR_INVALID_ARG_TYPE",
        "count",
    );
    try expect_coded_throw(
        rt,
        call_method(rt, context, "plan", &.{value_module.from_number(1.5)}),
        "ERR_OUT_OF_RANGE",
        "an integer",
    );
    try expect_coded_throw(
        rt,
        call_method(rt, context, "plan", &.{value_module.from_number(4294967296)}),
        "ERR_OUT_OF_RANGE",
        "4294967295",
    );
    const planned = call_method(rt, context, "plan", &.{value_module.from_number(0)});
    try testing.expect(planned == .value);
    try expect_coded_throw(
        rt,
        call_method(rt, context, "plan", &.{txt(rt, "x")}),
        "ERR_TEST_FAILURE",
        "cannot set plan more than once",
    );
    const waiting = call_method(
        rt,
        context,
        "waitFor",
        &.{node_shared.make_plain_function(
            rt,
            nothing_for_test,
            "ready",
            0,
            node_shared.make_state(rt),
        )},
    ).value;
    try testing.expect(value_module.is_object(waiting));
    const skipped = try node_test.make_record(rt, state, "test", txt(rt, "skip me"), root);
    const skip_context = try node_test.make_context(rt, state, skipped);
    _ = call_method(rt, skip_context, "skip", &.{txt(rt, "because")}).value;
    try testing.expect(try node_test.field_is_true(rt, skipped, "isSkip"));
    const todo_record = try node_test.make_record(rt, state, "test", txt(rt, "todo me"), root);
    const todo_context = try node_test.make_context(rt, state, todo_record);
    _ = call_method(rt, todo_context, "todo", &.{txt(rt, "later")}).value;
    try testing.expect(try node_test.field_is_true(rt, todo_record, "isTodo"));
    _ = call_method(rt, context, "runOnly", &.{value_module.true_value}).value;
    try testing.expect(try node_test.field_is_true(rt, record, "runOnly"));
    const hooks = [_][]const u8{ "before", "after", "beforeEach", "afterEach" };
    for (hooks) |name| {
        const hook = try prop(rt, context, name);
        try testing.expect(object.is_callable(hook));
    }
    const suite = try node_test.make_record(rt, state, "suite", txt(rt, "group"), root);
    const suite_context = try node_test.make_context(rt, state, suite);
    try testing.expectEqual(undefined_value, try prop(rt, suite_context, "runOnly"));
    for (hooks) |name| {
        try testing.expectEqual(undefined_value, try prop(rt, suite_context, name));
    }
}

test "assert object registration and call assertions" {
    //
    // A registered assertion joins the assert object, the call
    // assertions pass and fail as node's do, and bad targets throw.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const state = try make_module_state(rt, &modules);
    const root = try node_shared.state_get(rt, state, "root");
    const record = try node_test.make_record(rt, state, "test", txt(rt, "example"), root);
    const context = try node_test.make_context(rt, state, record);
    const custom = node_shared.make_plain_function(
        rt,
        nothing_for_test,
        "isFine",
        1,
        node_shared.make_state(rt),
    );
    const global_assert = try node_shared.state_get(rt, state, "assertObject");
    _ = call_method(rt, global_assert, "register", &.{ txt(rt, "isFine"), custom }).value;
    try testing.expectEqual(undefined_value, try prop(rt, global_assert, "isFine"));
    const assert_object = try prop(rt, context, "assert");
    const registered = try prop(rt, assert_object, "isFine");
    try testing.expect(object.is_callable(registered));
    const mock = modules.export_of("node:test", "mock");
    const spy = call_method(rt, mock, "fn", &.{}).value;
    _ = call_value(rt, spy, &.{txt(rt, "a")}).value;
    _ = call_value(rt, spy, &.{txt(rt, "b")}).value;
    _ = call_method(rt, assert_object, "called", &.{spy}).value;
    _ = call_method(
        rt,
        assert_object,
        "callCount",
        &.{ spy, value_module.from_number(2) },
    ).value;
    _ = call_method(
        rt,
        assert_object,
        "nthCalledWith",
        &.{ spy, value_module.from_number(1), txt(rt, "a") },
    ).value;
    _ = call_method(rt, assert_object, "lastCalledWith", &.{ spy, txt(rt, "b") }).value;
    const wrong_nth = call_method(
        rt,
        assert_object,
        "nthCalledWith",
        &.{ spy, value_module.from_number(1), txt(rt, "z") },
    );
    try expect_coded_throw(rt, wrong_nth, "ERR_ASSERTION", "Expected call 1");
    const wrong_last = call_method(
        rt,
        assert_object,
        "lastCalledWith",
        &.{ spy, txt(rt, "a") },
    );
    try expect_coded_throw(rt, wrong_last, "ERR_ASSERTION", "Expected call 2");
    const not_mock = call_method(rt, assert_object, "called", &.{txt(rt, "x")});
    try expect_coded_throw(rt, not_mock, "ERR_INVALID_ARG_TYPE", "fn");
    const uncalled = call_method(rt, mock, "fn", &.{}).value;
    const never = call_method(rt, assert_object, "called", &.{uncalled});
    try expect_coded_throw(rt, never, "ERR_ASSERTION", "to have been called");
}

test "mock return forms, getter, setter and reset" {
    //
    // Resolved, rejected and thrown return forms, a mocked getter and
    // setter, and reset clearing calls and implementations.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const mock = modules.export_of("node:test", "mock");
    const made = call_method(rt, mock, "fn", &.{}).value;
    const mock_object = try prop(rt, made, "mock");
    _ = call_method(
        rt,
        mock_object,
        "mockResolvedValue",
        &.{value_module.from_number(7)},
    ).value;
    const resolved = call_value(rt, made, &.{}).value;
    try testing.expect(value_module.is_object(resolved));
    _ = call_method(
        rt,
        mock_object,
        "mockRejectedValue",
        &.{txt(rt, "no")},
    ).value;
    const rejected = call_value(rt, made, &.{}).value;
    try testing.expect(value_module.is_object(rejected));
    _ = call_method(rt, mock_object, "mockThrownValue", &.{txt(rt, "bang")}).value;
    const thrown = call_value(rt, made, &.{});
    try testing.expect(thrown.thrown != undefined_value);
    const implementation = node_shared.make_plain_function(
        rt,
        greet_for_test,
        "impl",
        0,
        node_shared.make_state(rt),
    );
    _ = call_method(rt, mock_object, "mockImplementation", &.{implementation}).value;
    try testing.expectEqualStrings(
        "hello",
        try text_of(rt, call_value(rt, made, &.{}).value),
    );
    _ = call_method(rt, mock, "reset", &.{}).value;
    const calls = try prop(rt, mock_object, "calls");
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, calls));
    try testing.expectEqual(undefined_value, call_value(rt, made, &.{}).value);
    _ = call_method(rt, mock_object, "resetCalls", &.{}).value;
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, calls));
    const target = object.create_plain_object(rt);
    const getter = node_shared.make_plain_function(
        rt,
        greet_for_test,
        "get label",
        0,
        node_shared.make_state(rt),
    );
    const setter = node_shared.make_plain_function(
        rt,
        nothing_for_test,
        "set label",
        1,
        node_shared.make_state(rt),
    );
    const object_global = test_runtime.lookup(rt, "Object");
    const descriptor = object.create_plain_object(rt);
    try node_shared.set_property(rt, descriptor, "get", getter);
    try node_shared.set_property(rt, descriptor, "set", setter);
    try node_shared.set_property(rt, descriptor, "configurable", value_module.true_value);
    _ = call_method(
        rt,
        object_global,
        "defineProperty",
        &.{ target, txt(rt, "label"), descriptor },
    ).value;
    const replacement = node_shared.make_plain_function(
        rt,
        mocked_for_test,
        "replacement",
        0,
        node_shared.make_state(rt),
    );
    const getter_mock = call_method(
        rt,
        mock,
        "getter",
        &.{ target, txt(rt, "label"), replacement },
    ).value;
    try testing.expect(object.is_callable(getter_mock));
    try testing.expectEqualStrings(
        "mocked",
        try text_of(rt, try prop(rt, target, "label")),
    );
    _ = call_method(rt, mock, "restoreAll", &.{}).value;
    try testing.expectEqualStrings(
        "hello",
        try text_of(rt, try prop(rt, target, "label")),
    );
    const setter_mock = call_method(
        rt,
        mock,
        "setter",
        &.{ target, txt(rt, "label"), replacement },
    ).value;
    try testing.expect(object.is_callable(setter_mock));
    try node_shared.set_property(rt, target, "label", txt(rt, "x"));
    const setter_calls = try prop(rt, try prop(rt, setter_mock, "mock"), "calls");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, setter_calls));
    _ = call_method(rt, mock, "restoreAll", &.{}).value;
}

test "mock timers interval, runAll and fake Date" {
    //
    // An interval fires on tick and runAll, clearTimeout stops a timer,
    // and the fake Date gives the faked time.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const mock = modules.export_of("node:test", "mock");
    const timers = try prop(rt, mock, "timers");
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "now", value_module.from_number(10000));
    _ = call_method(rt, timers, "enable", &.{options}).value;
    defer _ = call_method(rt, timers, "reset", &.{}).value;
    const log = node_shared.make_array(rt);
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "log", log);
    const callback = node_shared.make_plain_function(
        rt,
        record_for_test,
        "callback",
        0,
        state,
    );
    const set_interval = test_runtime.lookup(rt, "setInterval");
    const interval = call_value(
        rt,
        set_interval,
        &.{ callback, value_module.from_number(100) },
    ).value;
    _ = call_method(rt, timers, "tick", &.{value_module.from_number(250)}).value;
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, log));
    const clear_interval = test_runtime.lookup(rt, "clearInterval");
    _ = call_value(rt, clear_interval, &.{interval}).value;
    _ = call_method(rt, timers, "tick", &.{value_module.from_number(500)}).value;
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, log));
    const set_timeout = test_runtime.lookup(rt, "setTimeout");
    const handle = call_value(
        rt,
        set_timeout,
        &.{ callback, value_module.from_number(1000) },
    ).value;
    _ = call_method(rt, handle, "unref", &.{}).value;
    try testing.expectEqual(
        value_module.true_value,
        call_method(rt, handle, "hasRef", &.{}).value,
    );
    _ = call_method(rt, handle, "ref", &.{}).value;
    _ = call_method(rt, timers, "runAll", &.{}).value;
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, log));
    const date_global = test_runtime.lookup(rt, "Date");
    const made = try function.construct(rt, date_global, &.{}, date_global);
    const time = call_method(rt, made, "getTime", &.{}).value;
    try testing.expect(value_module.to_number_unchecked(time) >= 10000);
    const cleared = call_value(
        rt,
        set_timeout,
        &.{ callback, value_module.from_number(10) },
    ).value;
    const clear_timeout = test_runtime.lookup(rt, "clearTimeout");
    _ = call_value(rt, clear_timeout, &.{cleared}).value;
    _ = call_method(rt, timers, "tick", &.{value_module.from_number(100)}).value;
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, log));
    _ = call_method(rt, timers, "reset", &.{}).value;
}

test "run validates more options" {
    //
    // Glob patterns, execArgv, concurrency, cwd, env and shard options
    // validate as node's do, and a valid set gives a TestsStream.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const run_function = modules.export_of("node:test", "run");
    const cases = [_]struct { name: []const u8, value: Value, code: []const u8 }{
        .{ .name = "globPatterns", .value = txt(rt, "x"), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "execArgv", .value = txt(rt, "x"), .code = "ERR_INVALID_ARG_TYPE" },
        .{
            .name = "concurrency",
            .value = txt(rt, "x"),
            .code = "ERR_INVALID_ARG_TYPE",
        },
        .{ .name = "cwd", .value = value_module.from_number(1), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "env", .value = txt(rt, "x"), .code = "ERR_INVALID_ARG_TYPE" },
    };
    for (cases) |case| {
        const options = object.create_plain_object(rt);
        try node_shared.set_property(rt, options, case.name, case.value);
        try expect_coded_throw(
            rt,
            call_value(rt, run_function, &.{options}),
            case.code,
            case.name,
        );
    }
    const shard = object.create_plain_object(rt);
    try node_shared.set_property(rt, shard, "index", value_module.from_number(5));
    try node_shared.set_property(rt, shard, "total", value_module.from_number(2));
    const shard_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, shard_options, "shard", shard);
    const shard_outcome = call_value(rt, run_function, &.{shard_options});
    try expect_coded_throw(
        rt,
        shard_outcome,
        "ERR_OUT_OF_RANGE",
        "options.shard.index",
    );
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "files", node_shared.make_array(rt));
    try node_shared.set_property(rt, options, "concurrency", value_module.true_value);
    try node_shared.set_property(rt, options, "isolation", txt(rt, "none"));
    const stream = call_value(rt, run_function, &.{options}).value;
    try testing.expect(value_module.is_object(stream));
    _ = call_method(rt, stream, "destroy", &.{}).value;
}

//
// Checks the text helpers directly: xml escaping of each character and of
// text with none, line indenting with empty and trailing lines, indent
// and tab text at several depths, number text, string length and the
// stack frame tail reading.
//
test "text helpers cover escaping indenting and stack tails" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const escape_cases = [_][2][]const u8{
        .{ "", "" },
        .{ "some text", "some text" },
        .{ "&", "&amp;" },
        .{ "<", "&lt;" },
        .{ ">", "&gt;" },
        .{ "\"", "&quot;" },
        .{ "'", "&apos;" },
        .{ "a & b < c", "a &amp; b &lt; c" },
        .{ "&amp;", "&amp;amp;" },
        .{ "<tag a=\"b\">'c'</tag>", "&lt;tag a=&quot;b&quot;&gt;&apos;c&apos;&lt;/tag&gt;" },
    };
    for (escape_cases) |case| {
        const escaped = try node_test.escape_xml(rt, case[0]);
        defer node_test.free_bytes(rt, escaped);
        try testing.expectEqualStrings(case[1], escaped);
    }
    const indent_cases = [_]struct {
        bytes: []const u8,
        prefix: []const u8,
        expected: []const u8,
    }{
        .{ .bytes = "", .prefix = "  ", .expected = "  " },
        .{ .bytes = "one", .prefix = "  ", .expected = "  one" },
        .{ .bytes = "one\ntwo", .prefix = "> ", .expected = "> one\n> two" },
        .{ .bytes = "one\n", .prefix = "  ", .expected = "  one\n  " },
        .{ .bytes = "\n", .prefix = "x", .expected = "x\nx" },
        .{ .bytes = "one\n\nthree", .prefix = "-", .expected = "-one\n-\n-three" },
    };
    for (indent_cases) |case| {
        const indented = try node_test.indent_lines(rt, case.bytes, case.prefix);
        defer node_test.free_bytes(rt, indented);
        try testing.expectEqualStrings(case.expected, indented);
    }
    const depth_cases = [_]struct { depth: u64, spaces: []const u8, tabs: []const u8 }{
        .{ .depth = 0, .spaces = "", .tabs = "" },
        .{ .depth = 1, .spaces = "  ", .tabs = "\t" },
        .{ .depth = 2, .spaces = "    ", .tabs = "\t\t" },
        .{ .depth = 5, .spaces = "          ", .tabs = "\t\t\t\t\t" },
    };
    for (depth_cases) |case| {
        const indent = try node_test.indent_text(rt, case.depth);
        defer node_test.free_bytes(rt, indent);
        try testing.expectEqualStrings(case.spaces, indent);
        const tabs = try node_test.tab_text(rt, case.depth);
        defer node_test.free_bytes(rt, tabs);
        try testing.expectEqualStrings(case.tabs, tabs);
    }
    try testing.expectEqualStrings("0", try text_of(rt, try node_test.number_text(rt, 0)));
    try testing.expectEqualStrings(
        "42",
        try text_of(rt, try node_test.number_text(rt, 42)),
    );
    try testing.expectEqualStrings(
        "-1.5",
        try text_of(rt, try node_test.number_text(rt, -1.5)),
    );
    try testing.expectEqualStrings(
        "Infinity",
        try text_of(rt, try node_test.number_text(rt, std.math.inf(f64))),
    );
    try testing.expectEqual(
        @as(u64, 0),
        try node_test.string_length(rt, node_test.text(rt, "")),
    );
    try testing.expectEqual(
        @as(u64, 5),
        try node_test.string_length(rt, node_test.text(rt, "hello")),
    );
    try testing.expectEqualStrings("", node_test.stack_frames(""));
    try testing.expectEqualStrings("", node_test.stack_frames("no newline"));
    try testing.expectEqualStrings("at f", node_test.stack_frames("Error: x\nat f"));
    try testing.expectEqualStrings("at f", node_test.stack_frames("Error: x\n    at f"));
    try testing.expectEqualStrings(
        "at f\n    at g",
        node_test.stack_frames("Error: x\n  at f\n    at g"),
    );
    try testing.expectEqualStrings("", node_test.stack_frames("Error: x\n"));
    try testing.expect(node_test.now_ms(rt) >= 0);
}

//
// Checks record helpers over a small tree: field reading and writing,
// status reading, full names, notes and marks for each outcome, failure
// types, printed children, subtree only reading, concurrency limits and
// counting every outcome, with filtered records left out.
//
test "record helpers cover names notes marks and counting" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "nextId", value_module.from_number(1));
    const root = try node_test.make_record(
        rt,
        state,
        "suite",
        node_test.text(rt, ""),
        undefined_value,
    );
    const suite = try node_test.make_record(
        rt,
        state,
        "suite",
        node_test.text(rt, "outer"),
        root,
    );
    const inner = try node_test.make_record(
        rt,
        state,
        "test",
        node_test.text(rt, "inner"),
        suite,
    );
    try testing.expectEqualStrings(
        "outer > inner",
        try text_of(rt, try node_test.full_name(rt, inner)),
    );
    try testing.expectEqualStrings(
        "outer",
        try text_of(rt, try node_test.full_name(rt, suite)),
    );
    try testing.expectEqualStrings("", try text_of(rt, try node_test.full_name(rt, root)));
    try testing.expect(try node_test.field_equals(rt, inner, "kind", "test"));
    try testing.expect(!try node_test.field_equals(rt, inner, "kind", "suite"));
    try testing.expect(!try node_test.field_equals(rt, inner, "attempt", "0"));
    try testing.expect(!try node_test.field_is_true(rt, inner, "only"));
    try node_test.set_field(rt, inner, "only", value_module.true_value);
    try testing.expect(try node_test.field_is_true(rt, inner, "only"));
    try testing.expect(!try node_test.subtree_has_only(rt, root));
    const root_children = try node_test.field(rt, root, "children");
    _ = try node_shared.array_push(rt, root_children, suite);
    const suite_children = try node_test.field(rt, suite, "children");
    _ = try node_shared.array_push(rt, suite_children, inner);
    try testing.expect(try node_test.subtree_has_only(rt, root));
    try testing.expect(try node_test.subtree_has_only(rt, suite));
    try testing.expect(try node_test.subtree_has_only(rt, inner));
    try node_test.set_status(rt, inner, "passed");
    const status = try node_test.status_bytes(rt, inner);
    defer node_test.free_bytes(rt, status);
    try testing.expectEqualStrings("passed", status);
    try testing.expectEqualStrings("✔ ", try node_test.record_mark(rt, inner));
    try testing.expectEqualStrings(
        "",
        try text_of(rt, try node_test.record_note(rt, inner)),
    );
    try testing.expectEqualStrings(
        "",
        try text_of(rt, try node_test.tap_note(rt, inner)),
    );
    const mark_cases = [_]struct { status: []const u8, mark: []const u8 }{
        .{ .status = "failed", .mark = "✖ " },
        .{ .status = "cancelled", .mark = "✖ " },
        .{ .status = "skipped", .mark = "﹣ " },
        .{ .status = "todo", .mark = "✔ " },
        .{ .status = "pending", .mark = "✔ " },
    };
    for (mark_cases) |case| {
        try node_test.set_status(rt, inner, case.status);
        try testing.expectEqualStrings(case.mark, try node_test.record_mark(rt, inner));
    }
    try node_test.set_field(rt, inner, "todoFailed", value_module.true_value);
    try node_test.set_status(rt, inner, "todo");
    try testing.expectEqualStrings("⚠ ", try node_test.record_mark(rt, inner));
    try node_test.set_field(rt, inner, "todoFailed", value_module.false_value);
    try node_test.set_field(rt, inner, "isSkip", value_module.true_value);
    try testing.expectEqualStrings(
        " # SKIP",
        try text_of(rt, try node_test.record_note(rt, inner)),
    );
    try testing.expectEqualStrings(
        " # SKIP",
        try text_of(rt, try node_test.tap_note(rt, inner)),
    );
    try node_test.set_field(rt, inner, "skipMessage", node_test.text(rt, "later"));
    try testing.expectEqualStrings(
        " # later",
        try text_of(rt, try node_test.record_note(rt, inner)),
    );
    try testing.expectEqualStrings(
        " # SKIP later",
        try text_of(rt, try node_test.tap_note(rt, inner)),
    );
    try node_test.set_field(rt, inner, "isSkip", value_module.false_value);
    try node_test.set_field(rt, inner, "isTodo", value_module.true_value);
    try testing.expectEqualStrings(
        " # TODO",
        try text_of(rt, try node_test.record_note(rt, inner)),
    );
    try node_test.set_field(rt, inner, "todoMessage", node_test.text(rt, "soon"));
    try testing.expectEqualStrings(
        " # soon",
        try text_of(rt, try node_test.record_note(rt, inner)),
    );
    try testing.expectEqualStrings(
        " # TODO soon",
        try text_of(rt, try node_test.tap_note(rt, inner)),
    );
    try node_test.set_field(rt, inner, "isTodo", value_module.false_value);
    try node_test.set_field(rt, inner, "expectFailure", value_module.true_value);
    try testing.expectEqualStrings(
        " # EXPECTED FAILURE",
        try text_of(rt, try node_test.record_note(rt, inner)),
    );
    try testing.expectEqualStrings(
        " # EXPECTED FAILURE",
        try text_of(rt, try node_test.tap_note(rt, inner)),
    );
    try node_test.set_field(rt, inner, "expectFailure", value_module.false_value);
    const failure_types = [_][]const u8{
        "testCodeFailure", "subtestsFailed", "cancelledByParent",
        "expectedFailure", "hookFailed",     "testTimeoutFailure",
        "testAborted",
    };
    for (failure_types) |name| {
        try node_test.set_field(rt, inner, "failureType", node_test.text(rt, name));
        try testing.expectEqualStrings(name, try node_test.record_failure_type(rt, inner));
    }
    try node_test.set_field(rt, inner, "failureType", node_test.text(rt, "bogus"));
    try testing.expectEqualStrings(
        "testCodeFailure",
        try node_test.record_failure_type(rt, inner),
    );
    try node_test.set_field(rt, inner, "childFailed", value_module.true_value);
    try testing.expectEqualStrings(
        "subtestsFailed",
        try node_test.record_failure_type(rt, inner),
    );
    try testing.expect(try node_test.has_printed_children(rt, suite));
    try testing.expect(!try node_test.has_printed_children(rt, inner));
    try node_test.set_status(rt, inner, "filtered");
    try testing.expect(!try node_test.has_printed_children(rt, suite));
    try testing.expectEqual(@as(f64, 1), try node_test.concurrency_limit(rt, suite));
    try node_test.set_field(rt, suite, "concurrency", value_module.true_value);
    try testing.expectEqual(
        std.math.inf(f64),
        try node_test.concurrency_limit(rt, suite),
    );
    try node_test.set_field(rt, suite, "concurrency", value_module.false_value);
    try testing.expectEqual(@as(f64, 1), try node_test.concurrency_limit(rt, suite));
    try node_test.set_field(
        rt,
        suite,
        "concurrency",
        value_module.from_number(4),
    );
    try testing.expectEqual(@as(f64, 4), try node_test.concurrency_limit(rt, suite));
    const outcomes = [_][]const u8{
        "passed", "failed", "cancelled", "skipped", "todo", "filtered",
    };
    for (outcomes) |outcome| {
        const record = try node_test.make_record(
            rt,
            state,
            "test",
            node_test.text(rt, outcome),
            root,
        );
        try node_test.set_status(rt, record, outcome);
        _ = try node_shared.array_push(rt, root_children, record);
    }
    const counts = try node_test.count_records(rt, root);
    const count_cases = [_]struct { name: []const u8, value: f64 }{
        .{ .name = "tests", .value = 5 },
        .{ .name = "suites", .value = 1 },
        .{ .name = "pass", .value = 1 },
        .{ .name = "fail", .value = 1 },
        .{ .name = "cancelled", .value = 1 },
        .{ .name = "skipped", .value = 1 },
        .{ .name = "todo", .value = 1 },
    };
    for (count_cases) |case| {
        const held = try node_test.field(rt, counts, case.name);
        try testing.expectEqual(case.value, value_module.to_number_unchecked(held));
    }
    try testing.expect(!try node_test.is_thenable(rt, undefined_value));
    try testing.expect(!try node_test.is_thenable(rt, value_module.from_number(1)));
    try testing.expect(!try node_test.is_thenable(rt, object.create_plain_object(rt)));
    const thenable = object.create_plain_object(rt);
    const then_function = node_shared.make_plain_function(
        rt,
        nothing_for_test,
        "then",
        2,
        state,
    );
    try node_test.set_field(rt, thenable, "then", then_function);
    try testing.expect(try node_test.is_thenable(rt, thenable));
    const not_thenable = object.create_plain_object(rt);
    try node_test.set_field(rt, not_thenable, "then", value_module.from_number(1));
    try testing.expect(!try node_test.is_thenable(rt, not_thenable));
}

//
// Checks option validation directly over its edges: timeout bounds and
// kinds, concurrency bounds, fractions and kinds, tags of each kind, and
// whole options objects for tests and hooks.
//
test "option validation covers timeout concurrency and tags edges" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const state = try make_module_state(rt, &modules);
    node_shared.state_set(rt, state, "tagsWarned", value_module.true_value);
    const good_timeouts = [_]f64{ 0, 1, 1000, 2147483647, std.math.inf(f64) };
    for (good_timeouts) |timeout| {
        try node_test.validate_timeout(
            rt,
            state,
            "options.timeout",
            value_module.from_number(timeout),
        );
    }
    const bad_timeouts = [_]f64{ -1, 2147483648, -std.math.inf(f64) };
    for (bad_timeouts) |timeout| {
        try testing.expectError(
            error.Thrown,
            node_test.validate_timeout(
                rt,
                state,
                "options.timeout",
                value_module.from_number(timeout),
            ),
        );
        rt.pending_exception = undefined_value;
    }
    try testing.expectError(
        error.Thrown,
        node_test.validate_timeout(rt, state, "options.timeout", txt(rt, "1")),
    );
    rt.pending_exception = undefined_value;
    try testing.expectError(
        error.Thrown,
        node_test.validate_timeout(rt, state, "options.timeout", undefined_value),
    );
    rt.pending_exception = undefined_value;
    try node_test.validate_concurrency(
        rt,
        state,
        "options.concurrency",
        value_module.true_value,
    );
    try node_test.validate_concurrency(
        rt,
        state,
        "options.concurrency",
        value_module.false_value,
    );
    const good_concurrency = [_]f64{ 1, 2, 4294967295 };
    for (good_concurrency) |concurrency| {
        try node_test.validate_concurrency(
            rt,
            state,
            "options.concurrency",
            value_module.from_number(concurrency),
        );
    }
    const bad_concurrency = [_]f64{ 0, -1, 1.5, 4294967296 };
    for (bad_concurrency) |concurrency| {
        try testing.expectError(
            error.Thrown,
            node_test.validate_concurrency(
                rt,
                state,
                "options.concurrency",
                value_module.from_number(concurrency),
            ),
        );
        rt.pending_exception = undefined_value;
    }
    try testing.expectError(
        error.Thrown,
        node_test.validate_concurrency(rt, state, "options.concurrency", txt(rt, "2")),
    );
    rt.pending_exception = undefined_value;
    const empty_tags = node_shared.make_array(rt);
    try node_test.validate_tags(rt, state, empty_tags);
    const tags = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, tags, txt(rt, "fast"));
    _ = try node_shared.array_push(rt, tags, txt(rt, "slow"));
    try node_test.validate_tags(rt, state, tags);
    try testing.expectError(
        error.Thrown,
        node_test.validate_tags(rt, state, txt(rt, "fast")),
    );
    rt.pending_exception = undefined_value;
    const mixed_tags = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, mixed_tags, txt(rt, "fast"));
    _ = try node_shared.array_push(rt, mixed_tags, value_module.from_number(1));
    try testing.expectError(error.Thrown, node_test.validate_tags(rt, state, mixed_tags));
    rt.pending_exception = undefined_value;
    const options = object.create_plain_object(rt);
    try node_test.validate_options(rt, state, options, false);
    try node_test.validate_options(rt, state, options, true);
    try node_shared.set_property(
        rt,
        options,
        "timeout",
        value_module.from_number(100),
    );
    try node_shared.set_property(
        rt,
        options,
        "concurrency",
        value_module.from_number(2),
    );
    try node_shared.set_property(rt, options, "tags", tags);
    try node_test.validate_options(rt, state, options, false);
    try node_test.validate_options(rt, state, options, true);
    const bad_options = object.create_plain_object(rt);
    try node_shared.set_property(
        rt,
        bad_options,
        "concurrency",
        value_module.from_number(0),
    );
    try testing.expectError(
        error.Thrown,
        node_test.validate_options(rt, state, bad_options, false),
    );
    rt.pending_exception = undefined_value;
    try node_test.validate_options(rt, state, bad_options, true);
    const bad_tag_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad_tag_options, "tags", mixed_tags);
    try testing.expectError(
        error.Thrown,
        node_test.validate_options(rt, state, bad_tag_options, false),
    );
    rt.pending_exception = undefined_value;
    try node_test.validate_options(rt, state, bad_tag_options, true);
}

//
// The module state the runner bodies below register through, set by the test that runs
// them, since a native body reaches no other state but its own slot.
//
var runner_state: Value = undefined_value;

//
// Reads a function of the test module: test itself, or one of its properties.
//
fn runner_function(rt: *Runtime, name: []const u8) !Value {
    const test_function = try node_shared.state_get(rt, runner_state, "test");
    if (std.mem.eql(u8, name, "test")) {
        return test_function;
    }
    return prop(rt, test_function, name);
}

//
// Registers one item through the test module's function `name`, with a native body.
//
fn register_runner(
    rt: *Runtime,
    name: []const u8,
    label: []const u8,
    options: ?Value,
    comptime body: define.NativeBody,
) runtime_state.Thrown!void {
    const registrar = runner_function(rt, name) catch unreachable;
    const callback = node_shared.make_plain_function(rt, body, "body", 0, runner_state);
    if (options) |given| {
        _ = try function.call(rt, registrar, undefined_value, &.{ txt(rt, label), given, callback });
    } else if (label.len > 0) {
        _ = try function.call(rt, registrar, undefined_value, &.{ txt(rt, label), callback });
    } else {
        _ = try function.call(rt, registrar, undefined_value, &.{callback});
    }
}

//
// A suite body: two tests, one failing, and every kind of hook.
//
fn runner_suite_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    try register_runner(rt, "before", "", null, nothing_for_test);
    try register_runner(rt, "beforeEach", "", null, nothing_for_test);
    try register_runner(rt, "afterEach", "", null, nothing_for_test);
    try register_runner(rt, "after", "", null, nothing_for_test);
    try register_runner(rt, "it", "inner passes", null, nothing_for_test);
    try register_runner(rt, "it", "inner throws", null, throw_for_test);
    const nested = node_shared.make_plain_function(rt, runner_nested_suite_body, "nested", 0, runner_state);
    const describe = runner_function(rt, "describe") catch unreachable;
    _ = try function.call(rt, describe, undefined_value, &.{ txt(rt, "nested suite"), nested });
    return undefined_value;
}

//
// A nested suite body with a skipped and a todo test.
//
fn runner_nested_suite_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    try register_runner(rt, "skip", "skipped inner", null, nothing_for_test);
    try register_runner(rt, "todo", "todo inner", null, throw_for_test);
    return undefined_value;
}

//
// A test body that runs two subtests through its context, one of them failing, and
// writes a diagnostic.
//
fn runner_subtests_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const context = define.argument(call, 0);
    const subtest = try prop(rt, context, "test");
    const pass = node_shared.make_plain_function(rt, nothing_for_test, "pass", 0, runner_state);
    const fail = node_shared.make_plain_function(rt, throw_for_test, "fail", 0, runner_state);
    _ = try function.call(rt, subtest, context, &.{ txt(rt, "sub passes"), pass });
    _ = try function.call(rt, subtest, context, &.{ txt(rt, "sub throws"), fail });
    const diagnostic = try prop(rt, context, "diagnostic");
    _ = try function.call(rt, diagnostic, context, &.{txt(rt, "a diagnostic")});
    return undefined_value;
}

//
// A test body that takes a done callback and calls it with no error.
//
fn runner_done_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const done = define.argument(call, 1);
    _ = try function.call(rt, done, undefined_value, &.{});
    return undefined_value;
}

//
// A test body that returns a promise that never settles, which its timeout cancels.
//
fn runner_pending_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return promise_module.create_promise(rt, runtime_state.intrinsic(rt, .promise_prototype));
}

//
// The on method of the runner's fake process: keeps the beforeExit listener in the
// runner state, for the test to call once the event loop drains, as a program's process
// emits beforeExit.
//
fn runner_process_on(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    node_shared.state_set(rt, runner_state, "fakeBeforeExit", define.argument(call, 1));
    return call.this;
}

//
// Runs a whole program's tests through the runner and the event loop: a suite with hooks,
// a nested suite with skip and todo, subtests, a done callback, a timeout and an
// expected failure, reported by the tap reporter to a fake stdout, and checks the lines
// and the exit code the failures set.
//
test "the runner runs suites, hooks, subtests, callbacks and timeouts to the end" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    for ([_][]const u8{ "tap", "spec", "dot", "junit" }) |reporter| {
        const state = try make_module_state(rt, &modules);
        runner_state = state;
        const lines = node_shared.make_array(rt);
        const process = try fake_process(rt, reporter, lines);
        const on = node_shared.make_plain_function(rt, runner_process_on, "on", 2, state);
        try node_shared.set_property(rt, process, "on", on);
        node_shared.state_set(rt, state, "process", process);
        const suite = node_shared.make_plain_function(rt, runner_suite_body, "suite", 0, state);
        const describe = try runner_function(rt, "describe");
        _ = try function.call(rt, describe, undefined_value, &.{ txt(rt, "outer suite"), suite });
        try register_runner(rt, "test", "top passes", null, nothing_for_test);
        try register_runner(rt, "test", "with subtests", null, runner_subtests_body);
        const done = node_shared.make_plain_function(rt, runner_done_body, "done", 2, state);
        const test_function = try runner_function(rt, "test");
        _ = try function.call(rt, test_function, undefined_value, &.{ txt(rt, "done callback"), done });
        const timeout = object.create_plain_object(rt);
        try node_shared.set_property(rt, timeout, "timeout", value_module.from_number(5));
        try register_runner(rt, "test", "times out", timeout, runner_pending_body);
        try register_runner(rt, "expectFailure", "expected to fail", null, throw_for_test);
        _ = event_loop.run_event_loop(rt);
        const before_exit = try node_shared.state_get(rt, state, "fakeBeforeExit");
        try testing.expect(value_module.is_object(before_exit));
        _ = try function.call(rt, before_exit, process, &.{});
        _ = event_loop.run_event_loop(rt);
        const written = try node_shared.array_length(rt, lines);
        try testing.expect(written > 3);
        var joined: std.ArrayList(u8) = .empty;
        defer joined.deinit(testing.allocator);
        var line_index: u64 = 0;
        while (line_index < written) : (line_index += 1) {
            const line = try node_shared.array_at(rt, lines, line_index);
            const bytes = try node_test.string_bytes(rt, line);
            defer node_test.free_bytes(rt, bytes);
            try joined.appendSlice(testing.allocator, bytes);
        }
        if (std.mem.eql(u8, reporter, "tap")) {
            const expected = [_][]const u8{
                "TAP version 13",
                "# Subtest: outer suite",
                "ok 1 - inner passes",
                "not ok 2 - inner throws",
                "# SKIP",
                "# TODO",
                "ok 2 - top passes",
                "ok 1 - sub passes",
                "'1 subtest failed'",
                "# a diagnostic",
                "done callback",
                "'test timed out after 5ms'",
                "expected to fail",
                "# pass 5",
                "# fail 3",
                "# cancelled 1",
                "# skipped 1",
            };
            for (expected) |piece| {
                if (std.mem.indexOf(u8, joined.items, piece) == null) {
                    std.debug.print("missing {s} in\n{s}\n", .{ piece, joined.items });
                    return error.TestExpectedText;
                }
            }
        }
        try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(try prop(rt, process, "exitCode")));
    }
}

test "a run stream reports each file as failed, then the plan, diagnostics and summary" {
    //
    // A compiled program cannot run test files in child processes, so run() reports each
    // file enqueued, dequeued, started, failed and completed with ERR_TEST_FAILURE, then
    // the plan, the diagnostics in node's order and a failed summary, then ends; reading
    // again pushes nothing more.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const run_function = modules.export_of("node:test", "run");
    const options = object.create_plain_object(rt);
    const files = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, files, txt(rt, "one.test.js"));
    _ = try node_shared.array_push(rt, files, txt(rt, "two.test.js"));
    try node_shared.set_property(rt, options, "files", files);
    const stream = call_value(rt, run_function, &.{options}).value;
    const expected = [_][]const u8{
        "test:enqueue",    "test:dequeue",    "test:start",      "test:fail",       "test:complete",
        "test:enqueue",    "test:dequeue",    "test:start",      "test:fail",       "test:complete",
        "test:plan",       "test:diagnostic", "test:diagnostic", "test:diagnostic", "test:diagnostic",
        "test:diagnostic", "test:diagnostic", "test:diagnostic", "test:diagnostic", "test:summary",
    };
    const messages = [_][]const u8{ "tests 2", "suites 0", "pass 0", "fail 2", "cancelled 0", "skipped 0", "todo 0" };
    var events: [expected.len]Value = undefined;
    for (&events, expected) |*slot, type_name| {
        const event = call_method(rt, stream, "read", &.{}).value;
        try testing.expect(value_module.is_object(event));
        try testing.expectEqualStrings(type_name, try text_of(rt, try prop(rt, event, "type")));
        slot.* = try prop(rt, event, "data");
    }
    try testing.expectEqual(value_module.null_value, call_method(rt, stream, "read", &.{}).value);

    const second_start = events[7];
    try testing.expectEqualStrings("two.test.js", try text_of(rt, try prop(rt, second_start, "name")));
    try testing.expectEqualStrings("two.test.js", try text_of(rt, try prop(rt, second_start, "file")));
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(try prop(rt, second_start, "testId")));
    try testing.expectEqual(undefined_value, try prop(rt, try prop(rt, second_start, "details"), "error"));
    const failure = try prop(rt, try prop(rt, events[3], "details"), "error");
    try testing.expectEqualStrings("ERR_TEST_FAILURE", try text_of(rt, try prop(rt, failure, "code")));
    try testing.expectEqualStrings("testCodeFailure", try text_of(rt, try prop(rt, failure, "failureType")));
    try testing.expectEqualStrings(
        "run() cannot run test files in a compiled program",
        try text_of(rt, try prop(rt, try prop(rt, failure, "cause"), "message")),
    );
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(try prop(rt, events[10], "count")));
    for (messages, 0..) |message, index| {
        const data = events[11 + index];
        try testing.expectEqualStrings(message, try text_of(rt, try prop(rt, data, "message")));
        try testing.expectEqualStrings("info", try text_of(rt, try prop(rt, data, "level")));
    }
    const duration = try text_of(rt, try prop(rt, events[18], "message"));
    try testing.expect(std.mem.startsWith(u8, duration, "duration_ms "));
    const summary = events[19];
    try testing.expectEqual(value_module.false_value, try prop(rt, summary, "success"));
    const counts = try prop(rt, summary, "counts");
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(try prop(rt, counts, "failed")));
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(try prop(rt, counts, "passed")));
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(try prop(rt, counts, "topLevel")));
}
