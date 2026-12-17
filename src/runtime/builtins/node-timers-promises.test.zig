//
// Tests node-timers-promises.zig: validation, the AbortError a signal gives, the
// scheduler, and the interval iterator's queue over a fake global interval, against
// a full runtime with validators standing in for node:internal/errors'. Promise
// settlement is read from the promise itself, so no test waits on a real timer.
//

const std = @import("std");
const node_timers_promises = @import("node-timers-promises.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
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
// validateObject standing in for node:internal/errors': throws for a value that is
// not an object, arrays included.
//
fn validate_object(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    if (!node_shared.has_object_type(define.argument(call, 0))) {
        return errors.throw_type_error(rt, "The \"options\" argument must be of type object");
    }
    return undefined_value;
}

//
// validateNumber standing in for node:internal/errors': throws for a value that is
// not a number.
//
fn validate_number(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    if (!value_module.is_number(define.argument(call, 0))) {
        return errors.throw_type_error(rt, "The \"delay\" argument must be of type number");
    }
    return undefined_value;
}

//
// validateBoolean standing in for node:internal/errors': throws for a value that is
// not a boolean.
//
fn validate_boolean(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    if (!value_module.is_boolean(define.argument(call, 0))) {
        return errors.throw_type_error(rt, "The \"options.ref\" argument must be of type boolean");
    }
    return undefined_value;
}

//
// validateAbortSignal standing in for node:internal/errors': accepts every value
// the tests give, which are signal-shaped objects.
//
fn validate_abort_signal(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// A fake global timer function: records its callback in the shared state and gives
// a handle object with an unref method.
//
fn fake_timer(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "callback", define.argument(call, 0));
    node_shared.state_set(rt, state, "delay", define.argument(call, 1));
    const handle = object.create_plain_object(rt);
    const unref = node_shared.make_plain_function(rt, fake_unref, "unref", 0, state);
    node_shared.define_data(rt, handle, "unref", unref, 7);
    node_shared.state_set(rt, state, "handle", handle);
    return handle;
}

//
// The fake handle's unref: records that it ran.
//
fn fake_unref(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "unrefed", value_module.true_value);
    return undefined_value;
}

//
// A fake clear function: records the handle it was given.
//
fn fake_clear(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "cleared", define.argument(call, 0));
    return undefined_value;
}

//
// Makes the module state the way evaluate_timers_promises does, with the stand-ins
// above and fake global timers, and returns it. The recording state for the fake
// timers is kept in the module state under "recorded".
//
fn make_timers(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const error_constructor = runtime_state.intrinsic(rt, .error_constructor);
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    node_shared.state_set(rt, state, "AbortError", error_constructor);
    node_shared.state_set(rt, state, "ERR_ILLEGAL_CONSTRUCTOR", type_error);
    node_shared.state_set(rt, state, "ERR_INVALID_THIS", type_error);
    const validators = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "validateAbortSignal", .body = validate_abort_signal },
        .{ .name = "validateBoolean", .body = validate_boolean },
        .{ .name = "validateNumber", .body = validate_number },
        .{ .name = "validateObject", .body = validate_object },
    };
    inline for (validators) |validator| {
        const made = node_shared.make_plain_function(rt, validator.body, validator.name, 2, state);
        node_shared.state_set(rt, state, validator.name, made);
    }
    try node_timers_promises.capture_module_values(rt, state);
    const recorded = node_shared.make_state(rt);
    node_shared.state_set(rt, recorded, "unrefed", value_module.false_value);
    const timers = object.create_plain_object(rt);
    const timer_names = [_][]const u8{ "setTimeout", "setInterval", "setImmediate" };
    for (timer_names) |name| {
        const made = node_shared.make_plain_function(rt, fake_timer, name, 2, recorded);
        node_shared.define_data(rt, timers, name, made, 7);
    }
    const clear_names = [_][]const u8{ "clearTimeout", "clearInterval", "clearImmediate" };
    for (clear_names) |name| {
        const made = node_shared.make_plain_function(rt, fake_clear, name, 1, recorded);
        node_shared.define_data(rt, timers, name, made, 7);
    }
    node_shared.state_set(rt, state, "globalTimers", timers);
    node_shared.state_set(rt, state, "recorded", recorded);
    _ = try node_timers_promises.create_timers_promises(rt, state);
    return state;
}

test "validate_options and the empty options read as node's do" {
    //
    // No options gives the frozen empty object, a ref that is not a boolean throws,
    // and a signal and ref are read with ref defaulting to true.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_timers(rt);
    const empty = try node_timers_promises.options_or_empty(rt, state, undefined_value);
    try testing.expect(value_module.is_object(empty));
    const bad = object.create_plain_object(rt);
    node_shared.define_data(rt, bad, "ref", value_module.from_number(1), 7);
    try testing.expectError(
        error.Thrown,
        node_timers_promises.validate_options(rt, state, bad),
    );
    const read = try node_timers_promises.read_signal_and_ref(rt, empty);
    try testing.expectEqual(value_module.true_value, try node_shared.state_get(rt, read, "ref"));
    try testing.expectEqual(undefined_value, try node_shared.state_get(rt, read, "signal"));
}

test "setTimeout rejects a bad delay and resolves through the timer" {
    //
    // A delay that is not a number gives a rejected promise, and a good one starts
    // the global timer with the resolve function, the delay and the value, unrefing
    // when options.ref is false.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_timers(rt);
    const set_timeout = try node_shared.state_get(rt, state, "setTimeout");
    const bad = try function.call(rt, set_timeout, undefined_value, &.{
        node_shared.text_value(rt, "soon"),
    });
    try testing.expectEqual(
        object_layout.promise_state.rejected,
        promise.promise_of(bad).state,
    );
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "ref", value_module.false_value, 7);
    const made = try function.call(rt, set_timeout, undefined_value, &.{
        value_module.from_number(5),
        node_shared.text_value(rt, "value"),
        options,
    });
    try testing.expectEqual(
        object_layout.promise_state.pending,
        promise.promise_of(made).state,
    );
    const recorded = try node_shared.state_get(rt, state, "recorded");
    const unrefed = try node_shared.state_get(rt, recorded, "unrefed");
    try testing.expectEqual(value_module.true_value, unrefed);
    const callback = try node_shared.state_get(rt, recorded, "callback");
    _ = try function.call(rt, callback, undefined_value, &.{node_shared.text_value(rt, "value")});
    try testing.expectEqual(
        object_layout.promise_state.fulfilled,
        promise.promise_of(made).state,
    );
}

test "the interval iterator gives ticks and finishes on return" {
    //
    // next() starts the interval and waits, a tick settles it with the value, and
    // return() clears the interval and finishes the iterator.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_timers(rt);
    const set_interval = try node_shared.state_get(rt, state, "setInterval");
    const iterator = try function.call(rt, set_interval, undefined_value, &.{
        value_module.from_number(1),
        node_shared.text_value(rt, "tick"),
    });
    const first = try node_shared.call_method(rt, iterator, "next", &.{});
    try testing.expectEqual(
        object_layout.promise_state.pending,
        promise.promise_of(first).state,
    );
    const recorded = try node_shared.state_get(rt, state, "recorded");
    const tick = try node_shared.state_get(rt, recorded, "callback");
    _ = try function.call(rt, tick, undefined_value, &.{});
    try testing.expectEqual(
        object_layout.promise_state.fulfilled,
        promise.promise_of(first).state,
    );
    const result = promise.promise_of(first).result;
    try testing.expectEqual(value_module.false_value, try property(rt, result, "done"));
    const returned = try node_shared.call_method(
        rt,
        iterator,
        "return",
        &.{value_module.from_number(9)},
    );
    try testing.expectEqual(
        object_layout.promise_state.fulfilled,
        promise.promise_of(returned).state,
    );
    const returned_result = promise.promise_of(returned).result;
    try testing.expectEqual(value_module.true_value, try property(rt, returned_result, "done"));
    const handle = try node_shared.state_get(rt, recorded, "handle");
    try testing.expectEqual(handle, try node_shared.state_get(rt, recorded, "cleared"));
    const after = try node_shared.call_method(rt, iterator, "next", &.{});
    const after_result = promise.promise_of(after).result;
    try testing.expectEqual(value_module.true_value, try property(rt, after_result, "done"));
}

test "the scheduler waits and yields, and its constructor throws" {
    //
    // scheduler.wait starts a timeout, scheduler.yield an immediate, a method on
    // another object throws, and constructing Scheduler throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_timers(rt);
    const scheduler = try node_shared.state_get(rt, state, "scheduler");
    const waited = try node_shared.call_method(
        rt,
        scheduler,
        "wait",
        &.{value_module.from_number(1)},
    );
    try testing.expectEqual(
        object_layout.promise_state.pending,
        promise.promise_of(waited).state,
    );
    const yielded = try node_shared.call_method(rt, scheduler, "yield", &.{});
    try testing.expectEqual(
        object_layout.promise_state.pending,
        promise.promise_of(yielded).state,
    );
    const wait = try property(rt, try object.get_prototype_of(rt, scheduler), "wait");
    var outcome = test_runtime.outcome_of(rt, function.call(
        rt,
        wait,
        object.create_plain_object(rt),
        &.{value_module.from_number(1)},
    ));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const constructor = try node_shared.state_get(rt, state, "Scheduler");
    outcome = test_runtime.outcome_of(rt, function.construct(rt, constructor, &.{}, constructor));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const abort = try node_timers_promises.make_abort_error(rt, state, undefined_value);
    try testing.expect(value_module.is_object(abort));
}
