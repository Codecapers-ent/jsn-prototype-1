//
// Tests node-diagnostics-channel.zig through the NativeModules harness, driving every
// export the way a compiled program does: channel identity and validation, subscribe
// and publish, bound stores and scopes, BoundedChannel, and TracingChannel in its
// synchronous, promise and callback forms, with node's names, lengths and errors.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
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
// Returns property `name` of `target`.
//
fn prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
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
    return test_runtime.outcome_of(rt, function.call(rt, method, target, arguments));
}

//
// Calls `callee` with `arguments` and returns the outcome.
//
fn call_value(rt: *Runtime, callee: Value, arguments: []const Value) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, function.call(rt, callee, undefined_value, arguments));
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
// Records a call in the log array the function's state holds: the first argument,
// then the second when there is one. Returns the first argument.
//
fn record(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const log = try node_shared.state_get(rt, state, "log");
    _ = try node_shared.array_push(rt, log, define.argument(call, 0));
    if (call.arguments.len > 1) {
        _ = try node_shared.array_push(rt, log, define.argument(call, 1));
    }
    return define.argument(call, 0);
}

//
// Throws an error with the message "boom", for subscriber and trace error paths.
//
fn throw_boom(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return runtime_state.throw_value(rt, try make_error(rt, "boom"));
}

//
// Makes an Error with `message`.
//
fn make_error(rt: *Runtime, message: []const u8) !Value {
    const constructor = runtime_state.intrinsic(rt, .error_constructor);
    const text = node_shared.text_value(rt, message);
    return function.construct(rt, constructor, &.{text}, constructor);
}

//
// Makes a recording function sharing `log` as its record list.
//
fn recorder(rt: *Runtime, log: Value) Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "log", log);
    return node_shared.make_plain_function(rt, record, "record", 2, state);
}

//
// Returns how many entries `log` holds.
//
fn log_count(rt: *Runtime, log: Value) !u64 {
    return node_shared.array_length(rt, log);
}

//
// Checks the outcome threw a TypeError with `code` and a message holding `part`.
//
fn expect_coded_throw(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    code: []const u8,
    part: []const u8,
) !void {
    try testing.expect(outcome.thrown != undefined_value);
    try testing.expectEqualStrings(code, try text_of(rt, try prop(rt, outcome.thrown, "code")));
    const message = try text_of(rt, try prop(rt, outcome.thrown, "message"));
    try testing.expect(std.mem.indexOf(u8, message, part) != null);
}

test "diagnostics_channel exports have node's names, lengths and order" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const entries = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "channel", .length = 1 },
        .{ .name = "hasSubscribers", .length = 1 },
        .{ .name = "subscribe", .length = 2 },
        .{ .name = "tracingChannel", .length = 1 },
        .{ .name = "unsubscribe", .length = 2 },
        .{ .name = "boundedChannel", .length = 1 },
        .{ .name = "Channel", .length = 1 },
        .{ .name = "BoundedChannel", .length = 1 },
    };
    const made = modules.export_of("node:diagnostics_channel", "default");
    for (entries) |entry| {
        const held = modules.export_of("node:diagnostics_channel", entry.name);
        try testing.expect(object.is_callable(held));
        try testing.expectEqual(held, try prop(rt, made, entry.name));
        try testing.expectEqualStrings(entry.name, try text_of(rt, try prop(rt, held, "name")));
        const length = try prop(rt, held, "length");
        try testing.expectEqual(entry.length, value_module.to_number_unchecked(length));
    }
    const channel_class = modules.export_of("node:diagnostics_channel", "Channel");
    const prototype = try prop(rt, channel_class, "prototype");
    const methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "subscribe", .length = 1 },
        .{ .name = "unsubscribe", .length = 0 },
        .{ .name = "bindStore", .length = 2 },
        .{ .name = "unbindStore", .length = 0 },
        .{ .name = "publish", .length = 0 },
        .{ .name = "runStores", .length = 3 },
        .{ .name = "withStoreScope", .length = 0 },
    };
    for (methods) |method| {
        const held = try prop(rt, prototype, method.name);
        try testing.expectEqualStrings(method.name, try text_of(rt, try prop(rt, held, "name")));
        const length = try prop(rt, held, "length");
        try testing.expectEqual(method.length, value_module.to_number_unchecked(length));
    }
}

test "channel identity, names and validation" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const channel_fn = modules.export_of("node:diagnostics_channel", "channel");
    const has_fn = modules.export_of("node:diagnostics_channel", "hasSubscribers");
    const name = node_shared.text_value(rt, "app:event");
    const first = call_value(rt, channel_fn, &.{name}).value;
    const second = call_value(rt, channel_fn, &.{name}).value;
    try testing.expectEqual(first, second);
    try testing.expectEqualStrings("app:event", try text_of(rt, try prop(rt, first, "name")));
    try testing.expectEqual(value_module.false_value, try prop(rt, first, "hasSubscribers"));
    try testing.expectEqual(
        value_module.false_value,
        call_value(rt, has_fn, &.{name}).value,
    );
    try testing.expectEqual(
        value_module.false_value,
        call_value(rt, has_fn, &.{value_module.from_number(1)}).value,
    );
    const bad = call_value(rt, channel_fn, &.{value_module.from_number(1)});
    try expect_coded_throw(rt, bad, "ERR_INVALID_ARG_TYPE", "\"channel\" argument");
    const bad_null = call_value(rt, channel_fn, &.{value_module.null_value});
    try expect_coded_throw(rt, bad_null, "ERR_INVALID_ARG_TYPE", "Received null");
    const channel_class = modules.export_of("node:diagnostics_channel", "Channel");
    const prototype = try prop(rt, channel_class, "prototype");
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, first));
    const made = try function.construct(rt, channel_class, &.{name}, channel_class);
    try testing.expectEqual(made, call_value(rt, channel_fn, &.{name}).value);
    try testing.expect(made != first);
    const no_new = call_value(rt, channel_class, &.{name});
    try testing.expect(no_new.thrown != undefined_value);
    const message = try text_of(rt, try prop(rt, no_new.thrown, "message"));
    try testing.expect(std.mem.indexOf(u8, message, "cannot be invoked without 'new'") != null);
}

test "subscribe, publish and unsubscribe through channel and module" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const channel_fn = modules.export_of("node:diagnostics_channel", "channel");
    const subscribe_fn = modules.export_of("node:diagnostics_channel", "subscribe");
    const unsubscribe_fn = modules.export_of("node:diagnostics_channel", "unsubscribe");
    const name = node_shared.text_value(rt, "app:work");
    const channel = call_value(rt, channel_fn, &.{name}).value;
    const log = node_shared.make_array(rt);
    const handler = recorder(rt, log);
    const bad = call_method(rt, channel, "subscribe", &.{value_module.from_number(1)});
    try expect_coded_throw(rt, bad, "ERR_INVALID_ARG_TYPE", "\"subscription\" argument");
    _ = call_method(rt, channel, "subscribe", &.{handler}).value;
    try testing.expectEqual(value_module.true_value, try prop(rt, channel, "hasSubscribers"));
    const channel_class = modules.export_of("node:diagnostics_channel", "Channel");
    const prototype = try prop(rt, channel_class, "prototype");
    try testing.expect(try object.get_prototype_of(rt, channel) != prototype);
    _ = call_method(rt, channel, "publish", &.{value_module.from_number(42)}).value;
    try testing.expectEqual(@as(u64, 2), try log_count(rt, log));
    try testing.expectEqual(
        @as(f64, 42),
        value_module.to_number_unchecked(try node_shared.array_at(rt, log, 0)),
    );
    try testing.expectEqualStrings(
        "app:work",
        try text_of(rt, try node_shared.array_at(rt, log, 1)),
    );
    const removed = call_value(rt, unsubscribe_fn, &.{ name, handler }).value;
    try testing.expectEqual(value_module.true_value, removed);
    try testing.expectEqual(value_module.false_value, try prop(rt, channel, "hasSubscribers"));
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, channel));
    const removed_again = call_method(rt, channel, "unsubscribe", &.{handler}).value;
    try testing.expectEqual(value_module.false_value, removed_again);
    _ = call_value(rt, subscribe_fn, &.{ name, handler }).value;
    try testing.expectEqual(value_module.true_value, try prop(rt, channel, "hasSubscribers"));
    _ = call_method(rt, channel, "unsubscribe", &.{handler}).value;
    _ = call_method(rt, channel, "publish", &.{value_module.from_number(1)}).value;
    try testing.expectEqual(@as(u64, 2), try log_count(rt, log));
}

//
// A store's withScope: records the context as current and returns a disposable that
// restores undefined, as an AsyncLocalStorage-shaped store does for these tests.
//
fn store_with_scope(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const store = try node_shared.state_get(rt, state, "store");
    try node_shared.set_property(rt, store, "current", define.argument(call, 0));
    const scope = object.create_plain_object(rt);
    const dispose = node_shared.make_plain_function(rt, store_dispose, "", 0, state);
    const key = runtime_state.well_known_symbol(rt, .dispose);
    const descriptor = object.data_descriptor(dispose, 5);
    try object.define_property_or_throw(rt, scope, key, &descriptor);
    return scope;
}

//
// Restores the store's current value to undefined on disposal.
//
fn store_dispose(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const store = try node_shared.state_get(rt, state, "store");
    try node_shared.set_property(rt, store, "current", undefined_value);
    return undefined_value;
}

//
// Makes a store object with withScope and a current property.
//
fn make_store(rt: *Runtime) Value {
    const store = object.create_plain_object(rt);
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "store", store);
    const with_scope = node_shared.make_plain_function(rt, store_with_scope, "withScope", 1, state);
    node_shared.define_data(rt, store, "withScope", with_scope, 7);
    node_shared.define_data(rt, store, "current", undefined_value, 7);
    return store;
}

//
// Reads the store's current value, for runStores callbacks.
//
fn read_current(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const store = try node_shared.state_get(rt, state, "store");
    return prop(rt, store, "current");
}

//
// Returns a function reading the store's current value.
//
fn current_reader(rt: *Runtime, store: Value) Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "store", store);
    return node_shared.make_plain_function(rt, read_current, "read", 0, state);
}

//
// Transforms a context object to its v property.
//
fn transform_v(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = node_shared.state_of(call);
    return prop(rt, define.argument(call, 0), "v");
}

test "bindStore, runStores, withStoreScope and unbindStore" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const channel_fn = modules.export_of("node:diagnostics_channel", "channel");
    const name = node_shared.text_value(rt, "app:store");
    const channel = call_value(rt, channel_fn, &.{name}).value;
    const store = make_store(rt);
    const reader = current_reader(rt, store);
    const context = object.create_plain_object(rt);
    node_shared.define_data(rt, context, "v", value_module.from_number(7), 7);
    const inactive = call_method(rt, channel, "runStores", &.{ context, reader }).value;
    try testing.expectEqual(undefined_value, inactive);
    const scope = call_method(rt, channel, "withStoreScope", &.{context}).value;
    const dispose_key = runtime_state.well_known_symbol(rt, .dispose);
    const dispose = try object.get_property(rt, scope, dispose_key);
    _ = try function.call(rt, dispose, scope, &.{});
    const transform = node_shared.make_plain_function(
        rt,
        transform_v,
        "transform",
        1,
        node_shared.make_state(rt),
    );
    _ = call_method(rt, channel, "bindStore", &.{ store, transform }).value;
    try testing.expectEqual(value_module.true_value, try prop(rt, channel, "hasSubscribers"));
    const inside = call_method(rt, channel, "runStores", &.{ context, reader }).value;
    try testing.expectEqual(@as(f64, 7), value_module.to_number_unchecked(inside));
    try testing.expectEqual(undefined_value, try prop(rt, store, "current"));
    const held_scope = call_method(rt, channel, "withStoreScope", &.{context}).value;
    try testing.expectEqual(@as(f64, 7), value_module.to_number_unchecked(
        try prop(rt, store, "current"),
    ));
    const held_dispose = try object.get_property(rt, held_scope, dispose_key);
    _ = try function.call(rt, held_dispose, held_scope, &.{});
    _ = try function.call(rt, held_dispose, held_scope, &.{});
    try testing.expectEqual(undefined_value, try prop(rt, store, "current"));
    const unbound = call_method(rt, channel, "unbindStore", &.{store}).value;
    try testing.expectEqual(value_module.true_value, unbound);
    try testing.expectEqual(value_module.false_value, try prop(rt, channel, "hasSubscribers"));
    const unbound_again = call_method(rt, channel, "unbindStore", &.{store}).value;
    try testing.expectEqual(value_module.false_value, unbound_again);
}

test "BoundedChannel subscribe, run, withScope and validation" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const bounded_fn = modules.export_of("node:diagnostics_channel", "boundedChannel");
    const name = node_shared.text_value(rt, "app:bounded");
    const bounded = call_value(rt, bounded_fn, &.{name}).value;
    const start = try prop(rt, bounded, "start");
    try testing.expectEqualStrings(
        "tracing:app:bounded:start",
        try text_of(rt, try prop(rt, start, "name")),
    );
    const end = try prop(rt, bounded, "end");
    try testing.expectEqualStrings(
        "tracing:app:bounded:end",
        try text_of(rt, try prop(rt, end, "name")),
    );
    try testing.expectEqual(value_module.false_value, try prop(rt, bounded, "hasSubscribers"));
    const log = node_shared.make_array(rt);
    const handler = recorder(rt, log);
    const handlers = object.create_plain_object(rt);
    node_shared.define_data(rt, handlers, "start", handler, 7);
    node_shared.define_data(rt, handlers, "end", handler, 7);
    _ = call_method(rt, bounded, "subscribe", &.{handlers}).value;
    try testing.expectEqual(value_module.true_value, try prop(rt, bounded, "hasSubscribers"));
    const context = object.create_plain_object(rt);
    const reader = recorder(rt, log);
    const run_args = &.{ context, reader, undefined_value, context };
    const result = call_method(rt, bounded, "run", run_args).value;
    try testing.expectEqual(context, result);
    try testing.expectEqual(@as(u64, 5), try log_count(rt, log));
    const scope = call_method(rt, bounded, "withScope", &.{context}).value;
    const dispose_key = runtime_state.well_known_symbol(rt, .dispose);
    const dispose = try object.get_property(rt, scope, dispose_key);
    _ = try function.call(rt, dispose, scope, &.{});
    try testing.expectEqual(@as(u64, 9), try log_count(rt, log));
    const removed = call_method(rt, bounded, "unsubscribe", &.{handlers}).value;
    try testing.expectEqual(value_module.true_value, removed);
    const removed_again = call_method(rt, bounded, "unsubscribe", &.{handlers}).value;
    try testing.expectEqual(value_module.false_value, removed_again);
    const bad = call_value(rt, bounded_fn, &.{value_module.from_number(1)});
    try expect_coded_throw(rt, bad, "ERR_INVALID_ARG_TYPE", "\"nameOrChannels\" argument");
    const empty = object.create_plain_object(rt);
    const bad_empty = call_value(rt, bounded_fn, &.{empty});
    try testing.expect(bad_empty.thrown != undefined_value);
    const from_channels = object.create_plain_object(rt);
    node_shared.define_data(rt, from_channels, "start", start, 7);
    node_shared.define_data(rt, from_channels, "end", end, 7);
    const second = call_value(rt, bounded_fn, &.{from_channels}).value;
    try testing.expectEqual(start, try prop(rt, second, "start"));
    const bounded_class = modules.export_of("node:diagnostics_channel", "BoundedChannel");
    const no_new = call_value(rt, bounded_class, &.{name});
    try testing.expect(no_new.thrown != undefined_value);
}

test "tracingChannel traceSync publishes start, end and error" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const tracing_fn = modules.export_of("node:diagnostics_channel", "tracingChannel");
    const name = node_shared.text_value(rt, "app:trace");
    const tracing = call_value(rt, tracing_fn, &.{name}).value;
    try testing.expectEqualStrings(
        "tracing:app:trace:start",
        try text_of(rt, try prop(rt, try prop(rt, tracing, "start"), "name")),
    );
    try testing.expectEqualStrings(
        "tracing:app:trace:asyncEnd",
        try text_of(rt, try prop(rt, try prop(rt, tracing, "asyncEnd"), "name")),
    );
    try testing.expectEqualStrings(
        "tracing:app:trace:error",
        try text_of(rt, try prop(rt, try prop(rt, tracing, "error"), "name")),
    );
    try testing.expectEqual(value_module.false_value, try prop(rt, tracing, "hasSubscribers"));
    const log = node_shared.make_array(rt);
    const handler = recorder(rt, log);
    const reader = recorder(rt, log);
    const context = object.create_plain_object(rt);
    const plain = call_method(
        rt,
        tracing,
        "traceSync",
        &.{ reader, context, undefined_value, value_module.from_number(3) },
    ).value;
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(plain));
    const handlers = object.create_plain_object(rt);
    node_shared.define_data(rt, handlers, "start", handler, 7);
    node_shared.define_data(rt, handlers, "end", handler, 7);
    node_shared.define_data(rt, handlers, "error", handler, 7);
    _ = call_method(rt, tracing, "subscribe", &.{handlers}).value;
    try testing.expectEqual(value_module.true_value, try prop(rt, tracing, "hasSubscribers"));
    const traced = call_method(
        rt,
        tracing,
        "traceSync",
        &.{ reader, context, undefined_value, value_module.from_number(4) },
    ).value;
    try testing.expectEqual(@as(f64, 4), value_module.to_number_unchecked(traced));
    try testing.expectEqual(@as(f64, 4), value_module.to_number_unchecked(
        try prop(rt, context, "result"),
    ));
    const thrower = node_shared.make_plain_function(
        rt,
        throw_boom,
        "thrower",
        0,
        node_shared.make_state(rt),
    );
    const failed = call_method(rt, tracing, "traceSync", &.{ thrower, context });
    try testing.expect(failed.thrown != undefined_value);
    try testing.expectEqualStrings(
        "boom",
        try text_of(rt, try prop(rt, try prop(rt, context, "error"), "message")),
    );
    const removed = call_method(rt, tracing, "unsubscribe", &.{handlers}).value;
    try testing.expectEqual(value_module.true_value, removed);
    const bad = call_value(rt, tracing_fn, &.{value_module.from_number(1)});
    try expect_coded_throw(rt, bad, "ERR_INVALID_ARG_TYPE", "TracingChannel");
    const bad_null = call_value(rt, tracing_fn, &.{value_module.null_value});
    try testing.expect(bad_null.thrown != undefined_value);
}

//
// Returns a resolved native promise holding the first argument, or 9 with none.
//
fn resolved_promise(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = node_shared.state_of(call);
    const promise_class = runtime_state.intrinsic(rt, .promise_constructor);
    const resolve = try prop(rt, promise_class, "resolve");
    var held = define.argument(call, 0);
    if (held == undefined_value) {
        held = value_module.from_number(9);
    }
    return function.call(rt, resolve, promise_class, &.{held});
}

//
// Returns a rejected native promise holding an error with the message "boom".
//
fn rejected_promise(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = node_shared.state_of(call);
    const promise_class = runtime_state.intrinsic(rt, .promise_constructor);
    const reject = try prop(rt, promise_class, "reject");
    const error_value = try make_error(rt, "boom");
    return function.call(rt, reject, promise_class, &.{error_value});
}

//
// Calls the callback argument with no error and the value 5, as an async function
// completing would, and returns 6.
//
fn call_callback(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = node_shared.state_of(call);
    const callback = define.argument(call, 0);
    _ = try function.call(
        rt,
        callback,
        undefined_value,
        &.{ value_module.null_value, value_module.from_number(5) },
    );
    return value_module.from_number(6);
}

test "tracePromise and traceCallback publish their events" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const tracing_fn = modules.export_of("node:diagnostics_channel", "tracingChannel");
    const tracing = call_value(rt, tracing_fn, &.{node_shared.text_value(rt, "app:async")}).value;
    const log = node_shared.make_array(rt);
    const handler = recorder(rt, log);
    const handlers = object.create_plain_object(rt);
    const events = [_][]const u8{ "start", "end", "asyncStart", "asyncEnd", "error" };
    for (events) |event| {
        node_shared.define_data(rt, handlers, event, handler, 7);
    }
    _ = call_method(rt, tracing, "subscribe", &.{handlers}).value;
    const context = object.create_plain_object(rt);
    const resolve_fn = node_shared.make_plain_function(
        rt,
        resolved_promise,
        "resolveFn",
        0,
        node_shared.make_state(rt),
    );
    const promised = call_method(rt, tracing, "tracePromise", &.{ resolve_fn, context }).value;
    try testing.expect(value_module.is_object(promised));
    const then = try prop(rt, promised, "then");
    const seen = recorder(rt, log);
    _ = try function.call(rt, then, promised, &.{seen});
    const reject_context = object.create_plain_object(rt);
    const reject_fn = node_shared.make_plain_function(
        rt,
        rejected_promise,
        "rejectFn",
        0,
        node_shared.make_state(rt),
    );
    const rejected = call_method(
        rt,
        tracing,
        "tracePromise",
        &.{ reject_fn, reject_context },
    ).value;
    const rejected_then = try prop(rt, rejected, "then");
    _ = try function.call(rt, rejected_then, rejected, &.{ undefined_value, seen });
    const callback_context = object.create_plain_object(rt);
    const callback_fn = node_shared.make_plain_function(
        rt,
        call_callback,
        "callbackFn",
        1,
        node_shared.make_state(rt),
    );
    const callback = recorder(rt, log);
    const callback_result = call_method(
        rt,
        tracing,
        "traceCallback",
        &.{ callback_fn, value_module.from_number(-1), callback_context,
            undefined_value, callback },
    ).value;
    try testing.expectEqual(@as(f64, 6), value_module.to_number_unchecked(callback_result));
    try testing.expectEqual(@as(f64, 5), value_module.to_number_unchecked(
        try prop(rt, callback_context, "result"),
    ));
    const bad_callback = call_method(
        rt,
        tracing,
        "traceCallback",
        &.{ callback_fn, value_module.from_number(-1), callback_context,
            undefined_value, value_module.from_number(1) },
    );
    try expect_coded_throw(rt, bad_callback, "ERR_INVALID_ARG_TYPE", "\"callback\" argument");
    const removed = call_method(rt, tracing, "unsubscribe", &.{handlers}).value;
    try testing.expectEqual(value_module.true_value, removed);
    const plain_context = object.create_plain_object(rt);
    const plain = call_method(
        rt,
        tracing,
        "traceCallback",
        &.{ callback_fn, value_module.from_number(-1), plain_context, undefined_value, callback },
    ).value;
    try testing.expectEqual(@as(f64, 6), value_module.to_number_unchecked(plain));
}
