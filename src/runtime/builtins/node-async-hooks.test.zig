//
// Tests node-async-hooks.zig: AsyncLocalStorage, AsyncResource, createHook,
// the execution id functions and asyncWrapProviders, against a full runtime
// with the real validators of node:internal/errors. Every export and every
// function of the module is driven here; the examples in
// examples/node/async-hooks check the same behaviour against node live.
//

const std = @import("std");
const async_context = @import("../async-context.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_async_hooks = @import("node-async-hooks.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// Makes the module state and classes as evaluate_async_hooks does, with the
// real error constructors and validators, and returns the state. The classes
// and functions are in it under their export names.
//
fn make_module(rt: *Runtime) !Value {
    const errors_state = try node_errors.create_errors(rt);
    const state = try node_async_hooks.make_empty_module_state(rt);
    const names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_THIS", "validateFunction",
        "validateObject",       "validateString",
    };
    for (names) |name| {
        const value = try node_shared.state_get(rt, errors_state, name);
        node_shared.state_set(rt, state, name, value);
    }
    const storage_class = node_async_hooks.create_storage_class(rt, state);
    const resource_class = node_async_hooks.create_resource_class(rt, state);
    const hook_class = node_async_hooks.create_hook_class(rt, state);
    const scope_class = node_async_hooks.create_scope_class(rt, state);
    node_shared.state_set(rt, state, "AsyncLocalStorage", storage_class);
    node_shared.state_set(rt, state, "AsyncResource", resource_class);
    node_shared.state_set(rt, state, "AsyncHook", hook_class);
    node_shared.state_set(rt, state, "RunScope", scope_class);
    rt.async_resource_class = resource_class;
    const create_hook = node_shared.make_plain_function(
        rt,
        node_async_hooks.create_hook_body,
        "createHook",
        1,
        state,
    );
    node_shared.state_set(rt, state, "createHook", create_hook);
    const execution_id = node_shared.make_plain_function(
        rt,
        node_async_hooks.execution_async_id_body,
        "executionAsyncId",
        0,
        state,
    );
    node_shared.state_set(rt, state, "executionAsyncId", execution_id);
    const trigger_id = node_shared.make_plain_function(
        rt,
        node_async_hooks.trigger_async_id_body,
        "triggerAsyncId",
        0,
        state,
    );
    node_shared.state_set(rt, state, "triggerAsyncId", trigger_id);
    const execution_resource = node_shared.make_plain_function(
        rt,
        node_async_hooks.execution_async_resource_body,
        "executionAsyncResource",
        0,
        state,
    );
    node_shared.state_set(rt, state, "executionAsyncResource", execution_resource);
    return state;
}

//
// Returns a module value by name from the state make_module made.
//
fn module_value(rt: *Runtime, state: Value, name: []const u8) !Value {
    return node_shared.state_get(rt, state, name);
}

//
// Returns property `name` of `target`.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns the prototype of a class.
//
fn prototype_of(rt: *Runtime, class: Value) !Value {
    return property(rt, class, "prototype");
}

//
// Returns the string value of `text`.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns the number value of `value`.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Checks that `value` is the string `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that a call threw and returns the thrown value, clearing it.
//
fn thrown_value(rt: *Runtime, result: anytype) !Value {
    if (result) |_| {
        return error.TestExpectedThrow;
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        rt.pending_is_return = 0;
        return thrown;
    }
}


//
// Returns the thrown value of a call that returns only the Thrown error.
//
fn thrown_error(rt: *Runtime, result: runtime_state.Thrown) Value {
    _ = result catch {};
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    rt.pending_is_return = 0;
    return thrown;
}

//
// Returns the thrown value of a validate_async_id call that must throw.
//
fn thrown_id(rt: *Runtime, result: runtime_state.Thrown!i64) !Value {
    if (result) |_| {
        return error.TestExpectedThrow;
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        rt.pending_is_return = 0;
        return thrown;
    }
}

//
// Returns the thrown value of a void call that must throw.
//
fn thrown_void(rt: *Runtime, result: runtime_state.Thrown!void) !Value {
    if (result) |_| {
        return error.TestExpectedThrow;
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        rt.pending_is_return = 0;
        return thrown;
    }
}

//
// Checks that a thrown error holds the code and message given, either of
// which may be null to leave it unchecked.
//
fn expect_error(
    rt: *Runtime,
    thrown: Value,
    code: ?[]const u8,
    message: ?[]const u8,
) !void {
    if (code) |expected| {
        try expect_text(rt, try property(rt, thrown, "code"), expected);
    }
    if (message) |expected| {
        try expect_text(rt, try property(rt, thrown, "message"), expected);
    }
}

//
// Makes an object holding the given name and value pairs.
//
fn object_with(rt: *Runtime, pairs: []const struct { name: []const u8, value: Value }) Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        node_shared.define_data(rt, made, pair.name, pair.value, attribute.default_data);
    }
    return made;
}

//
// What the recording callbacks saw, in order, as text values in an array the
// state holds under "events".
//
fn record_event(rt: *Runtime, state: Value, event: []const u8) !void {
    const events = try node_shared.state_get(rt, state, "events");
    _ = try node_shared.array_push(rt, events, text(rt, event));
}

//
// Joins the recorded events with commas for one comparison.
//
fn joined_events(rt: *Runtime, state: Value) !Value {
    const events = try node_shared.state_get(rt, state, "events");
    const array_global = try node_shared.read_global(rt, "Array");
    _ = array_global;
    return node_shared.call_method(rt, events, "join", &.{text(rt, ",")});
}

//
// A callback that records the store of the storage in its state and the
// execution id, and returns its first argument.
//
fn record_store_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const storage = try node_shared.state_get(rt, state, "storage");
    const store = try node_shared.call_method(rt, storage, "getStore", &.{});
    node_shared.state_set(rt, state, "seenStore", store);
    node_shared.state_set(rt, state, "seenThis", call.this);
    node_shared.state_set(
        rt,
        state,
        "seenId",
        number(@floatFromInt(rt.async_execution_id)),
    );
    node_shared.state_set(
        rt,
        state,
        "seenTrigger",
        number(@floatFromInt(rt.async_trigger_id)),
    );
    node_shared.state_set(rt, state, "seenResource", rt.async_execution_resource);
    return define.argument(call, 0);
}

//
// Makes the recording callback holding `state`.
//
fn make_recorder(rt: *Runtime, state: Value) Value {
    node_shared.state_set(rt, state, "events", node_shared.make_array(rt));
    return node_shared.make_plain_function(rt, record_store_body, "record", 1, state);
}

//
// A callback that throws the value in its state under "throwValue".
//
fn throw_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const thrown = try node_shared.state_get(rt, state, "throwValue");
    return runtime_state.throw_value(rt, thrown);
}

test "providers hold node's numbers in order and are frozen" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const providers = node_async_hooks.make_providers(rt);
    try testing.expectEqual(number(0), try property(rt, providers, "NONE"));
    try testing.expectEqual(number(28), try property(rt, providers, "PROMISE"));
    try testing.expectEqual(number(68), try property(rt, providers, "VERIFYREQUEST"));
    try testing.expectEqual(undefined_value, try property(rt, providers, "TIMEOUT"));
    try testing.expectEqual(
        value_module.null_value,
        try object.get_prototype_of(rt, providers),
    );
    const object_global = try node_shared.read_global(rt, "Object");
    const frozen = try node_shared.call_method(rt, object_global, "isFrozen", &.{providers});
    try testing.expectEqual(value_module.true_value, frozen);
    const descriptor = try node_shared.call_method(
        rt,
        object_global,
        "getOwnPropertyDescriptor",
        &.{ providers, text(rt, "PROMISE") },
    );
    try testing.expectEqual(value_module.true_value, try property(rt, descriptor, "enumerable"));
    try testing.expectEqual(value_module.false_value, try property(rt, descriptor, "writable"));
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, descriptor, "configurable"),
    );
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{providers});
    try testing.expectEqual(@as(u64, 69), try node_shared.array_length(rt, keys));
}

test "classes and functions have node's names, lengths and prototype order" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    const storage_class = try module_value(rt, state, "AsyncLocalStorage");
    const resource_class = try module_value(rt, state, "AsyncResource");
    const hook_class = try module_value(rt, state, "AsyncHook");
    const scope_class = try module_value(rt, state, "RunScope");
    const classes = [_]struct { class: Value, name: []const u8, length: f64 }{
        .{ .class = storage_class, .name = "AsyncLocalStorage", .length = 0 },
        .{ .class = resource_class, .name = "AsyncResource", .length = 1 },
        .{ .class = hook_class, .name = "AsyncHook", .length = 1 },
        .{ .class = scope_class, .name = "RunScope", .length = 2 },
    };
    for (classes) |entry| {
        try expect_text(rt, try property(rt, entry.class, "name"), entry.name);
        try testing.expectEqual(number(entry.length), try property(rt, entry.class, "length"));
    }
    const storage_prototype = try prototype_of(rt, storage_class);
    const storage_methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "disable", .length = 0 },
        .{ .name = "enterWith", .length = 1 },
        .{ .name = "run", .length = 2 },
        .{ .name = "exit", .length = 1 },
        .{ .name = "getStore", .length = 0 },
        .{ .name = "withScope", .length = 1 },
    };
    for (storage_methods) |entry| {
        const method = try property(rt, storage_prototype, entry.name);
        try expect_text(rt, try property(rt, method, "name"), entry.name);
        try testing.expectEqual(number(entry.length), try property(rt, method, "length"));
    }
    const storage_bind = try property(rt, storage_class, "bind");
    try testing.expectEqual(number(1), try property(rt, storage_bind, "length"));
    try testing.expectEqual(
        number(0),
        try property(rt, try property(rt, storage_class, "snapshot"), "length"),
    );
    const resource_prototype = try prototype_of(rt, resource_class);
    const resource_methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "runInAsyncScope", .length = 2 },
        .{ .name = "emitDestroy", .length = 0 },
        .{ .name = "asyncId", .length = 0 },
        .{ .name = "triggerAsyncId", .length = 0 },
        .{ .name = "bind", .length = 2 },
    };
    for (resource_methods) |entry| {
        const method = try property(rt, resource_prototype, entry.name);
        try expect_text(rt, try property(rt, method, "name"), entry.name);
        try testing.expectEqual(number(entry.length), try property(rt, method, "length"));
    }
    try testing.expectEqual(
        number(3),
        try property(rt, try property(rt, resource_class, "bind"), "length"),
    );
    const hook_prototype = try prototype_of(rt, hook_class);
    for ([_][]const u8{ "enable", "disable" }) |name| {
        const method = try property(rt, hook_prototype, name);
        try expect_text(rt, try property(rt, method, "name"), name);
        try testing.expectEqual(number(0), try property(rt, method, "length"));
    }
    const scope_prototype = try prototype_of(rt, scope_class);
    const dispose = try property(rt, scope_prototype, "dispose");
    try expect_text(rt, try property(rt, dispose, "name"), "dispose");
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const dispose_symbol = try property(rt, symbol_global, "dispose");
    const symbol_dispose = try object.get_property(rt, scope_prototype, dispose_symbol);
    try testing.expect(symbol_dispose != dispose);
    try expect_text(rt, try property(rt, symbol_dispose, "name"), "[Symbol.dispose]");
    const function_names = [_][]const u8{
        "createHook", "executionAsyncId", "triggerAsyncId", "executionAsyncResource",
    };
    for (function_names) |name| {
        const made = try module_value(rt, state, name);
        try expect_text(rt, try property(rt, made, "name"), name);
    }
    try testing.expectEqual(
        number(1),
        try property(rt, try module_value(rt, state, "createHook"), "length"),
    );
}

test "AsyncLocalStorage constructor options, name and default value" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    const class = try module_value(rt, state, "AsyncLocalStorage");
    const plain = try function.construct(rt, class, &.{}, class);
    try expect_text(rt, try property(rt, plain, "name"), "");
    try testing.expectEqual(
        undefined_value,
        try node_shared.call_method(rt, plain, "getStore", &.{}),
    );
    const options = object_with(rt, &.{
        .{ .name = "name", .value = text(rt, "request") },
        .{ .name = "defaultValue", .value = number(7) },
    });
    const named = try function.construct(rt, class, &.{options}, class);
    try expect_text(rt, try property(rt, named, "name"), "request");
    try testing.expectEqual(
        number(7),
        try node_shared.call_method(rt, named, "getStore", &.{}),
    );
    const numeric_name = object_with(rt, &.{.{ .name = "name", .value = number(5) }});
    const numeric = try function.construct(rt, class, &.{numeric_name}, class);
    try testing.expectEqual(number(5), try property(rt, numeric, "name"));
    const falsy_name = object_with(rt, &.{.{ .name = "name", .value = number(0) }});
    const falsy = try function.construct(rt, class, &.{falsy_name}, class);
    try expect_text(rt, try property(rt, falsy, "name"), "");
    const bad_options = [_]Value{
        value_module.null_value, number(5), text(rt, "x"), value_module.true_value,
    };
    for (bad_options) |bad| {
        const thrown = try thrown_value(rt, function.construct(rt, class, &.{bad}, class));
        try expect_error(rt, thrown, "ERR_INVALID_ARG_TYPE", null);
    }
    const array_global = try node_shared.read_global(rt, "Array");
    const array_value = try function.construct(rt, array_global, &.{}, array_global);
    const array_thrown = try thrown_value(
        rt,
        function.construct(rt, class, &.{array_value}, class),
    );
    try expect_error(rt, array_thrown, "ERR_INVALID_ARG_TYPE", null);
    const no_new = try thrown_value(rt, function.call(rt, class, undefined_value, &.{}));
    try expect_error(
        rt,
        no_new,
        null,
        "Class constructor AsyncLocalStorage cannot be invoked without 'new'",
    );
    const prototype = try prototype_of(rt, class);
    const name_descriptor = try node_shared.call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "getOwnPropertyDescriptor",
        &.{ prototype, text(rt, "name") },
    );
    const getter = try property(rt, name_descriptor, "get");
    try expect_text(rt, try property(rt, getter, "name"), "get name");
    const bad_name = try thrown_value(
        rt,
        function.call(rt, getter, object.create_plain_object(rt), &.{}),
    );
    try expect_error(
        rt,
        bad_name,
        null,
        "Cannot read private member #name from an object whose class did not declare it",
    );
    const undefined_name = try thrown_value(rt, function.call(rt, getter, undefined_value, &.{}));
    try expect_error(
        rt,
        undefined_name,
        null,
        "Cannot read properties of undefined (reading '#name')",
    );
}

test "AsyncLocalStorage run, exit, enterWith, disable and withScope" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    const class = try module_value(rt, state, "AsyncLocalStorage");
    const options = object_with(rt, &.{.{ .name = "defaultValue", .value = text(rt, "def") }});
    const storage = try function.construct(rt, class, &.{options}, class);
    node_shared.state_set(rt, state, "storage", storage);
    const record = make_recorder(rt, state);
    const run = try property(rt, try prototype_of(rt, class), "run");
    const result = try function.call(rt, run, storage, &.{ text(rt, "one"), record, number(3) });
    try testing.expectEqual(number(3), result);
    try expect_text(rt, try node_shared.state_get(rt, state, "seenStore"), "one");
    try testing.expectEqual(undefined_value, try node_shared.state_get(rt, state, "seenThis"));
    try expect_text(
        rt,
        try node_shared.call_method(rt, storage, "getStore", &.{}),
        "def",
    );
    _ = try function.call(rt, run, storage, &.{
        text(rt, "outer"),
        try make_nested_caller(rt, state, record),
    });
    try expect_text(rt, try node_shared.state_get(rt, state, "seenStore"), "outer");
    const exit = try property(rt, try prototype_of(rt, class), "exit");
    _ = try function.call(rt, run, storage, &.{
        text(rt, "in"),
        try make_exit_caller(rt, state, exit, record),
    });
    try testing.expectEqual(undefined_value, try node_shared.state_get(rt, state, "seenStore"));
    const enter_with = try property(rt, try prototype_of(rt, class), "enterWith");
    _ = try function.call(rt, enter_with, storage, &.{text(rt, "entered")});
    try expect_text(rt, try node_shared.call_method(rt, storage, "getStore", &.{}), "entered");
    const disable = try property(rt, try prototype_of(rt, class), "disable");
    _ = try function.call(rt, disable, storage, &.{});
    try expect_text(rt, try node_shared.call_method(rt, storage, "getStore", &.{}), "def");
    _ = try function.call(rt, enter_with, storage, &.{text(rt, "again")});
    const with_scope = try property(rt, try prototype_of(rt, class), "withScope");
    const scope = try function.call(rt, with_scope, storage, &.{text(rt, "scoped")});
    try expect_text(rt, try node_shared.call_method(rt, storage, "getStore", &.{}), "scoped");
    _ = try node_shared.call_method(rt, scope, "dispose", &.{});
    try expect_text(rt, try node_shared.call_method(rt, storage, "getStore", &.{}), "again");
    _ = try function.call(rt, enter_with, storage, &.{text(rt, "changed")});
    _ = try node_shared.call_method(rt, scope, "dispose", &.{});
    try expect_text(rt, try node_shared.call_method(rt, storage, "getStore", &.{}), "changed");
    const scope_two = try function.call(rt, with_scope, storage, &.{text(rt, "two")});
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const dispose_symbol = try property(rt, symbol_global, "dispose");
    const symbol_dispose = try object.get_property(
        rt,
        try prototype_of(rt, try property(rt, scope_two, "constructor")),
        dispose_symbol,
    );
    _ = try function.call(rt, symbol_dispose, scope_two, &.{});
    try expect_text(rt, try node_shared.call_method(rt, storage, "getStore", &.{}), "changed");
    const bad_callback = try thrown_value(
        rt,
        function.call(rt, run, storage, &.{ text(rt, "x"), number(5) }),
    );
    try expect_error(
        rt,
        bad_callback,
        null,
        "Function.prototype.apply was called on 5, which is a number and not a function",
    );
    try expect_text(rt, try node_shared.call_method(rt, storage, "getStore", &.{}), "changed");
    node_shared.state_set(rt, state, "throwValue", text(rt, "boom"));
    const throwing = node_shared.make_plain_function(rt, throw_body, "thrower", 0, state);
    const thrown = try thrown_value(
        rt,
        function.call(rt, run, storage, &.{ text(rt, "x"), throwing }),
    );
    try expect_text(rt, thrown, "boom");
    try expect_text(rt, try node_shared.call_method(rt, storage, "getStore", &.{}), "changed");
    const bad_this = try thrown_value(
        rt,
        function.call(rt, run, object.create_plain_object(rt), &.{ text(rt, "x"), record }),
    );
    try expect_error(rt, bad_this, null, "this.getStore is not a function");
    const exit_bad = try thrown_value(
        rt,
        function.call(rt, exit, object.create_plain_object(rt), &.{record}),
    );
    try expect_error(rt, exit_bad, null, "this.run is not a function");
    const get_store = try property(rt, try prototype_of(rt, class), "getStore");
    const bad_store = try thrown_value(
        rt,
        function.call(rt, get_store, object.create_plain_object(rt), &.{}),
    );
    try expect_error(
        rt,
        bad_store,
        null,
        "Cannot read private member #defaultValue from an object whose class did not declare it",
    );
    const scope_bad = try thrown_value(
        rt,
        function.call(rt, with_scope, object.create_plain_object(rt), &.{text(rt, "x")}),
    );
    try expect_error(rt, scope_bad, null, "storage.getStore is not a function");
    const dispose = try property(
        rt,
        try prototype_of(rt, try module_value(rt, state, "RunScope")),
        "dispose",
    );
    const dispose_bad = try thrown_value(
        rt,
        function.call(rt, dispose, object.create_plain_object(rt), &.{}),
    );
    try expect_error(
        rt,
        dispose_bad,
        null,
        "Cannot read private member #disposed from an object whose class did not declare it",
    );
}

//
// Makes a callback that runs the recorder in a nested run, then records the
// store after the nested run returns.
//
fn make_nested_caller(rt: *Runtime, state: Value, record: Value) !Value {
    node_shared.state_set(rt, state, "recordFn", record);
    return node_shared.make_plain_function(rt, nested_caller_body, "nestedCaller", 0, state);
}

//
// Runs a nested run of the storage in its state, then records the store.
//
fn nested_caller_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const storage = try node_shared.state_get(rt, state, "storage");
    const record = try node_shared.state_get(rt, state, "recordFn");
    _ = try node_shared.call_method(rt, storage, "run", &.{ text(rt, "inner"), record });
    const store = try node_shared.call_method(rt, storage, "getStore", &.{});
    node_shared.state_set(rt, state, "seenStore", store);
    return undefined_value;
}

//
// Makes a callback that calls exit(record) on the storage in its state.
//
fn make_exit_caller(rt: *Runtime, state: Value, exit: Value, record: Value) !Value {
    node_shared.state_set(rt, state, "exitFn", exit);
    node_shared.state_set(rt, state, "recordFn", record);
    return node_shared.make_plain_function(rt, exit_caller_body, "exitCaller", 0, state);
}

//
// Calls exit with the recording callback.
//
fn exit_caller_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const storage = try node_shared.state_get(rt, state, "storage");
    const exit = try node_shared.state_get(rt, state, "exitFn");
    const record = try node_shared.state_get(rt, state, "recordFn");
    return function.call(rt, exit, storage, &.{record});
}

test "disable mutates the context it runs in and enterWith clones it" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    const class = try module_value(rt, state, "AsyncLocalStorage");
    const options = object_with(rt, &.{.{ .name = "defaultValue", .value = text(rt, "def") }});
    const storage = try function.construct(rt, class, &.{options}, class);
    node_shared.state_set(rt, state, "storage", storage);
    const record = make_recorder(rt, state);
    const snapshot_fn = try property(rt, class, "snapshot");
    const run = try property(rt, try prototype_of(rt, class), "run");
    const snapped = try function.call(rt, run, storage, &.{
        text(rt, "snap"),
        try make_snapshot_caller(rt, state, snapshot_fn),
    });
    _ = try node_shared.call_method(rt, storage, "disable", &.{});
    _ = try function.call(rt, snapped, undefined_value, &.{record});
    try expect_text(rt, try node_shared.state_get(rt, state, "seenStore"), "snap");
    const snapped_two = try function.call(rt, run, storage, &.{
        text(rt, "snap-two"),
        try make_disable_snapshot_caller(rt, state, snapshot_fn),
    });
    _ = try function.call(rt, snapped_two, undefined_value, &.{record});
    try expect_text(rt, try node_shared.state_get(rt, state, "seenStore"), "def");
    const bound = try function.call(rt, run, storage, &.{
        text(rt, "bound"),
        try make_bind_caller(rt, state, record),
    });
    _ = try function.call(rt, bound, undefined_value, &.{});
    try expect_text(rt, try node_shared.state_get(rt, state, "seenStore"), "bound");
    try expect_text(rt, try property(rt, bound, "name"), "bound");
    try testing.expectEqual(number(1), try property(rt, bound, "length"));
    const this_value = object.create_plain_object(rt);
    _ = try function.call(rt, bound, this_value, &.{});
    try testing.expectEqual(this_value, try node_shared.state_get(rt, state, "seenThis"));
}

//
// Makes a callback that returns AsyncLocalStorage.snapshot().
//
fn make_snapshot_caller(rt: *Runtime, state: Value, snapshot: Value) !Value {
    node_shared.state_set(rt, state, "snapshotFn", snapshot);
    return node_shared.make_plain_function(rt, snapshot_caller_body, "snapshotCaller", 0, state);
}

//
// Returns a snapshot of the context running now.
//
fn snapshot_caller_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const snapshot = try node_shared.state_get(rt, state, "snapshotFn");
    const class = try node_shared.state_get(rt, state, "AsyncLocalStorage");
    return function.call(rt, snapshot, class, &.{});
}

//
// Makes a callback that snapshots, then disables the storage in the same
// context, and returns the snapshot.
//
fn make_disable_snapshot_caller(rt: *Runtime, state: Value, snapshot: Value) !Value {
    node_shared.state_set(rt, state, "snapshotFn", snapshot);
    return node_shared.make_plain_function(
        rt,
        disable_snapshot_caller_body,
        "disableSnapshotCaller",
        0,
        state,
    );
}

//
// Snapshots the context, disables the storage in it and returns the snapshot.
//
fn disable_snapshot_caller_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const snapped = try snapshot_caller_body(rt, call);
    const storage = try node_shared.state_get(rt, state, "storage");
    _ = try node_shared.call_method(rt, storage, "disable", &.{});
    return snapped;
}

//
// Makes a callback that returns AsyncLocalStorage.bind(record).
//
fn make_bind_caller(rt: *Runtime, state: Value, record: Value) !Value {
    node_shared.state_set(rt, state, "recordFn", record);
    return node_shared.make_plain_function(rt, bind_caller_body, "bindCaller", 0, state);
}

//
// Returns the recording callback bound to the context running now.
//
fn bind_caller_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try node_shared.state_get(rt, state, "recordFn");
    const class = try node_shared.state_get(rt, state, "AsyncLocalStorage");
    const bind = try property(rt, class, "bind");
    return function.call(rt, bind, class, &.{record});
}

test "AsyncLocalStorage.bind and snapshot validation and scope" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    const class = try module_value(rt, state, "AsyncLocalStorage");
    const storage = try function.construct(rt, class, &.{}, class);
    node_shared.state_set(rt, state, "storage", storage);
    const record = make_recorder(rt, state);
    const bind = try property(rt, class, "bind");
    const undefined_thrown = try thrown_value(
        rt,
        function.call(rt, bind, class, &.{undefined_value}),
    );
    try expect_error(
        rt,
        undefined_thrown,
        null,
        "Cannot read properties of undefined (reading 'name')",
    );
    const number_thrown = try thrown_value(rt, function.call(rt, bind, class, &.{number(5)}));
    try expect_error(rt, number_thrown, "ERR_INVALID_ARG_TYPE", null);
    const bound = try function.call(rt, bind, class, &.{record});
    _ = try function.call(rt, bound, undefined_value, &.{});
    const seen_id = try node_shared.state_get(rt, state, "seenId");
    try testing.expect(value_module.to_number_unchecked(seen_id) > 1);
    const snapshot_fn = try property(rt, class, "snapshot");
    const snapped = try function.call(rt, snapshot_fn, class, &.{});
    try expect_text(rt, try property(rt, snapped, "name"), "bound");
    try testing.expectEqual(number(1), try property(rt, snapped, "length"));
    const bad_snapshot = try thrown_value(
        rt,
        function.call(rt, snapped, undefined_value, &.{number(5)}),
    );
    try expect_error(rt, bad_snapshot, null, "cb is not a function");
    _ = try function.call(rt, snapped, object.create_plain_object(rt), &.{record});
    try testing.expectEqual(undefined_value, try node_shared.state_get(rt, state, "seenThis"));
}

test "AsyncResource constructor, ids, symbols and validation" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    const class = try module_value(rt, state, "AsyncResource");
    const resource = try function.construct(rt, class, &.{text(rt, "TEST")}, class);
    const async_id = try node_shared.call_method(rt, resource, "asyncId", &.{});
    try testing.expect(value_module.to_number_unchecked(async_id) > 1);
    try testing.expectEqual(
        number(1),
        try node_shared.call_method(rt, resource, "triggerAsyncId", &.{}),
    );
    const object_global = try node_shared.read_global(rt, "Object");
    const symbols = try node_shared.call_method(
        rt,
        object_global,
        "getOwnPropertySymbols",
        &.{resource},
    );
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, symbols));
    const descriptions = [_][]const u8{
        "Symbol(context_frame)", "Symbol(async_id_symbol)", "Symbol(trigger_async_id_symbol)",
    };
    for (descriptions, 0..) |expected, index| {
        const symbol_value = try node_shared.array_at(rt, symbols, index);
        const string_global = try node_shared.read_global(rt, "String");
        const shown = try function.call(rt, string_global, undefined_value, &.{symbol_value});
        try expect_text(rt, shown, expected);
    }
    const triggered_options = object_with(rt, &.{
        .{ .name = "triggerAsyncId", .value = number(7) },
        .{ .name = "requireManualDestroy", .value = value_module.true_value },
    });
    const triggered = try function.construct(
        rt,
        class,
        &.{ text(rt, "T"), triggered_options },
        class,
    );
    try testing.expectEqual(
        number(7),
        try node_shared.call_method(rt, triggered, "triggerAsyncId", &.{}),
    );
    const numeric = try function.construct(rt, class, &.{ text(rt, "T"), number(9) }, class);
    try testing.expectEqual(
        number(9),
        try node_shared.call_method(rt, numeric, "triggerAsyncId", &.{}),
    );
    const minus_one_options = object_with(
        rt,
        &.{.{ .name = "triggerAsyncId", .value = number(-1) }},
    );
    const minus_one = try function.construct(
        rt,
        class,
        &.{ text(rt, "T"), minus_one_options },
        class,
    );
    try testing.expectEqual(
        number(-1),
        try node_shared.call_method(rt, minus_one, "triggerAsyncId", &.{}),
    );
    const bad_type = try thrown_value(rt, function.construct(rt, class, &.{number(5)}, class));
    try expect_error(rt, bad_type, "ERR_INVALID_ARG_TYPE", null);
    const bad_triggers = [_]Value{
        number(-5), number(1.5), text(rt, "5"), value_module.true_value, value_module.null_value,
    };
    for (bad_triggers) |bad| {
        const options = object_with(rt, &.{.{ .name = "triggerAsyncId", .value = bad }});
        const thrown = try thrown_value(
            rt,
            function.construct(rt, class, &.{ text(rt, "T"), options }, class),
        );
        try expect_error(rt, thrown, "ERR_INVALID_ASYNC_ID", null);
    }
    const null_options = try thrown_value(
        rt,
        function.construct(rt, class, &.{ text(rt, "T"), value_module.null_value }, class),
    );
    try expect_error(
        rt,
        null_options,
        null,
        "Cannot read properties of null (reading 'triggerAsyncId')",
    );
    const no_new = try thrown_value(
        rt,
        function.call(rt, class, undefined_value, &.{text(rt, "T")}),
    );
    try expect_error(
        rt,
        no_new,
        null,
        "Class constructor AsyncResource cannot be invoked without 'new'",
    );
    const prototype = try prototype_of(rt, class);
    const async_id_fn = try property(rt, prototype, "asyncId");
    try testing.expectEqual(
        undefined_value,
        try function.call(rt, async_id_fn, object.create_plain_object(rt), &.{}),
    );
    const trigger_fn = try property(rt, prototype, "triggerAsyncId");
    try testing.expectEqual(
        undefined_value,
        try function.call(rt, trigger_fn, undefined_value, &.{}),
    );
    const emit_destroy = try property(rt, prototype, "emitDestroy");
    const fake = object.create_plain_object(rt);
    try testing.expectEqual(fake, try function.call(rt, emit_destroy, fake, &.{}));
}

test "AsyncResource runInAsyncScope, bind and emitDestroy" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    const storage_class = try module_value(rt, state, "AsyncLocalStorage");
    const storage = try function.construct(rt, storage_class, &.{}, storage_class);
    node_shared.state_set(rt, state, "storage", storage);
    const record = make_recorder(rt, state);
    const class = try module_value(rt, state, "AsyncResource");
    const resource = try function.construct(rt, class, &.{text(rt, "TEST")}, class);
    const async_id = try node_shared.call_method(rt, resource, "asyncId", &.{});
    const this_value = object.create_plain_object(rt);
    const result = try node_shared.call_method(
        rt,
        resource,
        "runInAsyncScope",
        &.{ record, this_value, number(4) },
    );
    try testing.expectEqual(number(4), result);
    try testing.expectEqual(async_id, try node_shared.state_get(rt, state, "seenId"));
    try testing.expectEqual(number(1), try node_shared.state_get(rt, state, "seenTrigger"));
    try testing.expectEqual(resource, try node_shared.state_get(rt, state, "seenResource"));
    try testing.expectEqual(this_value, try node_shared.state_get(rt, state, "seenThis"));
    const bad_fn = try thrown_value(
        rt,
        node_shared.call_method(rt, resource, "runInAsyncScope", &.{number(5)}),
    );
    try expect_error(
        rt,
        bad_fn,
        null,
        "Function.prototype.apply was called on 5, which is a number and not a function",
    );
    const prototype = try prototype_of(rt, class);
    const run_in_scope = try property(rt, prototype, "runInAsyncScope");
    const bad_this = try thrown_value(
        rt,
        function.call(
            rt,
            run_in_scope,
            object.create_plain_object(rt),
            &.{record},
        ),
    );
    try expect_error(rt, bad_this, "ERR_INVALID_THIS", null);
    node_shared.state_set(rt, state, "throwValue", text(rt, "scope boom"));
    const throwing = node_shared.make_plain_function(rt, throw_body, "thrower", 0, state);
    const thrown = try thrown_value(
        rt,
        node_shared.call_method(rt, resource, "runInAsyncScope", &.{throwing}),
    );
    try expect_text(rt, thrown, "scope boom");
    try testing.expectEqual(@as(i64, 1), rt.async_execution_id);
    const bound = try node_shared.call_method(rt, resource, "bind", &.{record});
    try expect_text(rt, try property(rt, bound, "name"), "bound");
    _ = try function.call(rt, bound, this_value, &.{});
    try testing.expectEqual(async_id, try node_shared.state_get(rt, state, "seenId"));
    try testing.expectEqual(this_value, try node_shared.state_get(rt, state, "seenThis"));
    const bound_fixed = try node_shared.call_method(
        rt,
        resource,
        "bind",
        &.{ record, this_value },
    );
    try expect_text(rt, try property(rt, bound_fixed, "name"), "bound runInAsyncScope");
    _ = try function.call(rt, bound_fixed, object.create_plain_object(rt), &.{});
    try testing.expectEqual(this_value, try node_shared.state_get(rt, state, "seenThis"));
    const bad_bind = try thrown_value(
        rt,
        node_shared.call_method(rt, resource, "bind", &.{number(5)}),
    );
    try expect_error(rt, bad_bind, "ERR_INVALID_ARG_TYPE", null);
    const bind_static = try property(rt, class, "bind");
    const static_bound = try function.call(rt, bind_static, class, &.{record});
    try expect_text(rt, try property(rt, static_bound, "name"), "bound");
    _ = try function.call(rt, static_bound, undefined_value, &.{});
    const static_id = try node_shared.state_get(rt, state, "seenId");
    try testing.expect(value_module.to_number_unchecked(static_id) > 1);
    const static_typed = try function.call(
        rt,
        bind_static,
        class,
        &.{ record, text(rt, "STATIC"), this_value },
    );
    try expect_text(rt, try property(rt, static_typed, "name"), "bound runInAsyncScope");
    const bad_static = try thrown_value(
        rt,
        function.call(rt, bind_static, class, &.{undefined_value}),
    );
    try expect_error(
        rt,
        bad_static,
        null,
        "Cannot read properties of undefined (reading 'name')",
    );
    const bad_type = try thrown_value(
        rt,
        function.call(rt, bind_static, class, &.{ record, number(5) }),
    );
    try expect_error(rt, bad_type, "ERR_INVALID_ARG_TYPE", null);
    try testing.expectEqual(
        resource,
        try node_shared.call_method(rt, resource, "emitDestroy", &.{}),
    );
    try testing.expect(async_context.destroy_queued(rt));
    try testing.expectEqual(
        resource,
        try node_shared.call_method(rt, resource, "emitDestroy", &.{}),
    );
    _ = async_context.drain_destroy(rt);
    try testing.expect(!async_context.destroy_queued(rt));
}

//
// A hook callback that records its name and the type or id it was given.
//
fn hook_callback_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const name = try node_shared.state_get(rt, state, "hookName");
    const events = try node_shared.state_get(rt, state, "events");
    _ = try node_shared.array_push(rt, events, name);
    if (call.arguments.len > 1) {
        _ = try node_shared.array_push(rt, events, define.argument(call, 1));
    }
    return undefined_value;
}

//
// Makes a hook callback named `name` recording into the state's events.
//
fn make_hook_callback(rt: *Runtime, state: Value, name: []const u8) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "hookName", text(rt, name));
    const events = node_shared.state_get(rt, state, "events") catch undefined_value;
    node_shared.state_set(rt, held, "events", events);
    return node_shared.make_plain_function(rt, hook_callback_body, name, 1, held);
}

test "createHook validation, symbols, enable, disable and dispatch" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    node_shared.state_set(rt, state, "events", node_shared.make_array(rt));
    const create_hook = try module_value(rt, state, "createHook");
    const callbacks = object_with(rt, &.{
        .{ .name = "init", .value = make_hook_callback(rt, state, "init") },
        .{ .name = "before", .value = make_hook_callback(rt, state, "before") },
        .{ .name = "after", .value = make_hook_callback(rt, state, "after") },
        .{ .name = "destroy", .value = make_hook_callback(rt, state, "destroy") },
        .{ .name = "promiseResolve", .value = make_hook_callback(rt, state, "promiseResolve") },
    });
    const hook = try function.call(rt, create_hook, undefined_value, &.{callbacks});
    const object_global = try node_shared.read_global(rt, "Object");
    const symbols = try node_shared.call_method(
        rt,
        object_global,
        "getOwnPropertySymbols",
        &.{hook},
    );
    try testing.expectEqual(@as(u64, 6), try node_shared.array_length(rt, symbols));
    try testing.expectEqual(@as(u64, 0), rt.async_hooks_enabled);
    try testing.expectEqual(hook, try node_shared.call_method(rt, hook, "enable", &.{}));
    try testing.expectEqual(@as(u64, 1), rt.async_hooks_enabled);
    try testing.expectEqual(hook, try node_shared.call_method(rt, hook, "enable", &.{}));
    try testing.expectEqual(@as(u64, 1), rt.async_hooks_enabled);
    const resource_class = try module_value(rt, state, "AsyncResource");
    const resource = try function.construct(
        rt,
        resource_class,
        &.{text(rt, "HOOKED")},
        resource_class,
    );
    const storage_class = try module_value(rt, state, "AsyncLocalStorage");
    const storage = try function.construct(rt, storage_class, &.{}, storage_class);
    node_shared.state_set(rt, state, "storage", storage);
    const record = node_shared.make_plain_function(rt, record_store_body, "record", 1, state);
    _ = try node_shared.call_method(rt, resource, "runInAsyncScope", &.{record});
    _ = try node_shared.call_method(rt, resource, "emitDestroy", &.{});
    _ = async_context.drain_destroy(rt);
    try expect_text(
        rt,
        try joined_events(rt, state),
        "init,HOOKED,before,after,destroy",
    );
    try testing.expectEqual(hook, try node_shared.call_method(rt, hook, "disable", &.{}));
    try testing.expectEqual(@as(u64, 0), rt.async_hooks_enabled);
    try testing.expectEqual(hook, try node_shared.call_method(rt, hook, "disable", &.{}));
    const hook_prototype = try prototype_of(rt, try module_value(rt, state, "AsyncHook"));
    const enable = try property(rt, hook_prototype, "enable");
    const fake = object.create_plain_object(rt);
    try testing.expectEqual(fake, try function.call(rt, enable, fake, &.{}));
    const undefined_thrown = try thrown_value(
        rt,
        function.call(rt, create_hook, undefined_value, &.{undefined_value}),
    );
    try expect_error(
        rt,
        undefined_thrown,
        null,
        "Cannot destructure property 'init' of 'undefined' as it is undefined.",
    );
    const null_thrown = try thrown_value(
        rt,
        function.call(rt, create_hook, undefined_value, &.{value_module.null_value}),
    );
    try expect_error(
        rt,
        null_thrown,
        null,
        "Cannot destructure property 'init' of 'object null' as it is null.",
    );
    const bad_callbacks = object_with(rt, &.{.{ .name = "init", .value = number(5) }});
    const bad_thrown = try thrown_value(
        rt,
        function.call(rt, create_hook, undefined_value, &.{bad_callbacks}),
    );
    try expect_error(rt, bad_thrown, "ERR_ASYNC_CALLBACK", "hook.init must be a function");
    const primitive_hook = try function.call(rt, create_hook, undefined_value, &.{number(5)});
    try testing.expect(value_module.is_object(primitive_hook));
    const hook_class = try module_value(rt, state, "AsyncHook");
    const direct = try function.construct(
        rt,
        hook_class,
        &.{object.create_plain_object(rt)},
        hook_class,
    );
    try testing.expect(value_module.is_object(direct));
    const no_new = try thrown_value(
        rt,
        function.call(rt, hook_class, undefined_value, &.{object.create_plain_object(rt)}),
    );
    try expect_error(
        rt,
        no_new,
        null,
        "Class constructor AsyncHook cannot be invoked without 'new'",
    );
}

test "execution id, trigger id and resource functions" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    const execution_id = try module_value(rt, state, "executionAsyncId");
    const trigger_id = try module_value(rt, state, "triggerAsyncId");
    const execution_resource = try module_value(rt, state, "executionAsyncResource");
    try testing.expectEqual(
        number(1),
        try function.call(rt, execution_id, undefined_value, &.{}),
    );
    try testing.expectEqual(
        number(0),
        try function.call(rt, trigger_id, undefined_value, &.{}),
    );
    const main_resource = try function.call(rt, execution_resource, undefined_value, &.{});
    try testing.expect(value_module.is_object(main_resource));
    try testing.expectEqual(
        main_resource,
        try function.call(rt, execution_resource, undefined_value, &.{}),
    );
    const resource_class = try module_value(rt, state, "AsyncResource");
    const resource = try function.construct(
        rt,
        resource_class,
        &.{text(rt, "EXEC")},
        resource_class,
    );
    const storage_class = try module_value(rt, state, "AsyncLocalStorage");
    const storage = try function.construct(rt, storage_class, &.{}, storage_class);
    node_shared.state_set(rt, state, "storage", storage);
    const record = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, resource, "runInAsyncScope", &.{record});
    try testing.expectEqual(resource, try node_shared.state_get(rt, state, "seenResource"));
}

test "error helpers give node's messages for every kind of value" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    const values = [_]struct { value: Value, message: []const u8 }{
        .{
            .value = undefined_value,
            .message = "Function.prototype.apply was called on undefined, which is " ++
                "undefined and not a function",
        },
        .{
            .value = value_module.null_value,
            .message = "Function.prototype.apply was called on null, which is " ++
                "null and not a function",
        },
        .{
            .value = text(rt, "x"),
            .message = "Function.prototype.apply was called on x, which is " ++
                "a string and not a function",
        },
        .{
            .value = value_module.true_value,
            .message = "Function.prototype.apply was called on true, which is " ++
                "a boolean and not a function",
        },
        .{
            .value = object.create_plain_object(rt),
            .message = "Function.prototype.apply was called on #<Object>, which is " ++
                "an object and not a function",
        },
    };
    for (values) |entry| {
        const thrown = thrown_error(
            rt,
            node_async_hooks.throw_apply_not_function(rt, entry.value),
        );
        try expect_error(rt, thrown, null, entry.message);
    }
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const symbol_value = try function.call(rt, symbol_global, undefined_value, &.{text(rt, "s")});
    const symbol_thrown = thrown_error(
        rt,
        node_async_hooks.throw_apply_not_function(rt, symbol_value),
    );
    try expect_error(
        rt,
        symbol_thrown,
        null,
        "Function.prototype.apply was called on Symbol(s), which is a symbol and not a function",
    );
    const bigint_global = try node_shared.read_global(rt, "BigInt");
    const bigint_value = try function.call(rt, bigint_global, undefined_value, &.{number(10)});
    const bigint_thrown = thrown_error(
        rt,
        node_async_hooks.throw_apply_not_function(rt, bigint_value),
    );
    try expect_error(
        rt,
        bigint_thrown,
        null,
        "Function.prototype.apply was called on 10, which is a bigint and not a function",
    );
    const invalid_id = try thrown_id(
        rt,
        node_async_hooks.validate_async_id(rt, text(rt, "5")),
    );
    try expect_error(rt, invalid_id, "ERR_INVALID_ASYNC_ID", "Invalid triggerAsyncId value: 5");
    try testing.expectEqual(@as(i64, -1), try node_async_hooks.validate_async_id(rt, number(-1)));
    try testing.expectEqual(@as(i64, 0), try node_async_hooks.validate_async_id(rt, number(0)));
    const destructure = thrown_error(
        rt,
        node_async_hooks.throw_destructure(rt, value_module.null_value),
    );
    try expect_error(
        rt,
        destructure,
        null,
        "Cannot destructure property 'init' of 'object null' as it is null.",
    );
    const async_callback = thrown_error(
        rt,
        node_async_hooks.throw_async_callback(rt, "before"),
    );
    try expect_error(rt, async_callback, "ERR_ASYNC_CALLBACK", "hook.before must be a function");
    const private_thrown = thrown_error(
        rt,
        node_async_hooks.throw_private_member(rt, value_module.null_value, "#name"),
    );
    try expect_error(
        rt,
        private_thrown,
        null,
        "Cannot read properties of null (reading '#name')",
    );
    const read_thrown = try thrown_value(
        rt,
        node_async_hooks.read_property(rt, undefined_value, "name"),
    );
    try expect_error(
        rt,
        read_thrown,
        null,
        "Cannot read properties of undefined (reading 'name')",
    );
    try testing.expectEqual(
        undefined_value,
        try node_async_hooks.read_property(rt, number(3), "name"),
    );
    _ = state;
}

test "module helpers: symbols, getters, state lookups and bound functions" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const state = try make_module(rt);
    const names = [_][]const u8{ "init", "before", "after", "destroy", "promiseResolve" };
    const state_names = [_][]const u8{
        "hookInitSymbol", "hookBeforeSymbol", "hookAfterSymbol",
        "hookDestroySymbol", "hookPromiseResolveSymbol",
    };
    for (names, state_names) |name, state_name| {
        try testing.expectEqualStrings(
            state_name,
            node_async_hooks.hook_symbol_state_name(name),
        );
    }
    const made_symbol = node_async_hooks.make_symbol(rt, "mine");
    try testing.expect(value_module.is_symbol(made_symbol));
    const target = object.create_plain_object(rt);
    node_async_hooks.define_storage_getter(rt, target, state);
    const storage_class = try module_value(rt, state, "AsyncLocalStorage");
    try testing.expectEqual(storage_class, try property(rt, target, "AsyncLocalStorage"));
    const storage = try function.construct(rt, storage_class, &.{}, storage_class);
    const held = try node_async_hooks.storage_state_or_null(rt, state, storage);
    try testing.expect(held != null);
    try testing.expectEqual(
        @as(?Value, null),
        try node_async_hooks.storage_state_or_null(rt, state, object.create_plain_object(rt)),
    );
    try testing.expectEqual(
        @as(?Value, null),
        try node_async_hooks.resource_state_or_null(rt, state, number(5)),
    );
    try testing.expectEqual(
        @as(?Value, null),
        try node_async_hooks.hook_state_or_null(rt, state, undefined_value),
    );
    try testing.expectEqual(
        @as(?Value, null),
        try node_async_hooks.instance_state_or_null(rt, state, "hookStates", text(rt, "x")),
    );
    const resource = try node_async_hooks.make_resource(rt, state, text(rt, "HELPER"));
    try testing.expect(value_module.is_object(resource));
    node_shared.state_set(rt, state, "storage", storage);
    const record = make_recorder(rt, state);
    const bound = try node_async_hooks.make_bound(rt, state, resource, record, undefined_value);
    _ = try function.call(rt, bound, undefined_value, &.{});
    const seen_id = try node_shared.state_get(rt, state, "seenId");
    try testing.expect(value_module.to_number_unchecked(seen_id) > 1);
    const map = try node_shared.make_map(rt);
    const map_held = node_async_hooks.map_state(rt, map);
    try testing.expectEqual(map, try node_shared.state_get(rt, map_held, "map"));
    const cloned = try node_async_hooks.clone_context(rt);
    try testing.expect(value_module.is_object(cloned));
    try node_async_hooks.validate_function(rt, state, record, "fn");
    const validate_thrown = try thrown_void(
        rt,
        node_async_hooks.validate_function(rt, state, number(5), "fn"),
    );
    try expect_error(rt, validate_thrown, "ERR_INVALID_ARG_TYPE", null);
    const create_hook = try module_value(rt, state, "createHook");
    const hook = try function.call(
        rt,
        create_hook,
        undefined_value,
        &.{object.create_plain_object(rt)},
    );
    const hook_held = (try node_async_hooks.hook_state_or_null(rt, state, hook)).?;
    const record_object = try node_shared.state_get(rt, hook_held, "record");
    try node_async_hooks.sync_hook_record(rt, state, hook, record_object);
    try testing.expectEqual(
        undefined_value,
        try property(rt, record_object, "init"),
    );
}
