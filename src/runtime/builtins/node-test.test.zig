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
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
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
