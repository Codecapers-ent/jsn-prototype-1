//
// Implements node:internal/util/throttle in Zig: node's util.throttle, following
// lib/internal/util/throttle.js from v26.15.0. Each throttled function keeps its state in
// an object only this file reaches, held in the first slot of the throttled function and of
// every helper function defined on it, as the closure variables of the JavaScript module
// held it. Promises are the intrinsic %Promise%'s, as the primordials the JavaScript module
// used made them, so replacing the global Promise or Promise.prototype.then after this
// module evaluates changes only what the JavaScript module left unprotected: the then call
// that marks a dropped call's promise as handled. The clock is the system's monotonic
// clock in whole milliseconds, as libuv's loop time that node reads is, taken from the
// platform layer the way import.meta.jsn.monotonicMilliseconds gave it to the JavaScript
// module. node-modules.zig evaluates the module by calling evaluate_throttle here.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const array_module = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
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
// Fills node:internal/util/throttle's exports: the throttle function as the default
// export. The dependencies are node:internal/errors for ERR_THROTTLED, AbortError and the
// validators, node:events for addAbortListener and node:timers for setTimeout and
// clearTimeout, in that order, and their exports are kept in the shared state the
// function holds.
//
pub fn evaluate_throttle(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_THROTTLED",       "AbortError",          "validateAbortSignal",
        "validateBoolean",     "validateFunction",    "validateInteger",
        "validateObject",      "validateOneOf",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    const add_abort_listener = try node_modules.dependency_export(rt, index, 1, "addAbortListener");
    node_shared.state_set(rt, state, "addAbortListener", add_abort_listener);
    const timer_names = [_][]const u8{ "setTimeout", "clearTimeout" };
    for (timer_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 2, name);
        node_shared.state_set(rt, state, name, value);
    }
    const throttle = create_throttle(rt, state);
    assert(object.is_callable(throttle));
    try node_modules.set_export(rt, index, "default", throttle);
}

//
// Makes the throttle function, holding the shared state in its first slot. It is a plain
// function of length 3, as the function declaration in the JavaScript module was: the
// options parameter has a default, so it does not count towards the length.
//
pub fn create_throttle(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const made = node_shared.make_plain_function(rt, throttle_body, "throttle", 3, state);
    assert(object.is_callable(made));
    assert(object.is_constructor(made));
    return made;
}

//
// Returns the value the shared module state holds under `name`.
//
pub fn module_value(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    return node_shared.state_get(rt, state, name);
}

//
// Returns the value one throttled function's state holds under `name`.
//
pub fn instance_value(rt: *Runtime, held: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(held));
    assert(name.len > 0);
    return node_shared.state_get(rt, held, name);
}

//
// Stores `value` in one throttled function's state under `name`.
//
pub fn set_instance_value(rt: *Runtime, held: Value, name: []const u8, value: Value) void {
    assert(value_module.is_object(held));
    assert(name.len > 0);
    node_shared.state_set(rt, held, name, value);
}

//
// Returns the number one throttled function's state holds under `name`, for the counts
// and limits the state keeps as numbers, as the JavaScript module kept them.
//
pub fn instance_number(rt: *Runtime, held: Value, name: []const u8) Thrown!f64 {
    assert(value_module.is_object(held));
    assert(name.len > 0);
    const value = try instance_value(rt, held, name);
    assert(value_module.is_number(value));
    return value_module.to_number_unchecked(value);
}

//
// Stores the number `value` in one throttled function's state under `name`.
//
pub fn set_instance_number(rt: *Runtime, held: Value, name: []const u8, value: f64) void {
    assert(value_module.is_object(held));
    assert(name.len > 0);
    set_instance_value(rt, held, name, value_module.from_number(value));
}

//
// Returns the boolean value of `held`, for storing a flag in a state object.
//
pub fn value_of_bool(held: bool) Value {
    if (held) {
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// Calls the function the shared state holds under `name`, from a dependency, with
// `arguments` and undefined as `this`, as the JavaScript module called its imports, and
// returns what it returns.
//
pub fn call_module_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const callee = try module_value(rt, state, name);
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Returns whole milliseconds of the system's monotonic clock, as libuv's loop time is:
// the milliseconds monotonicMilliseconds gave the JavaScript module, floored, from the
// same platform clock and with the same division, so the epoch and scale match.
//
pub fn monotonic_milliseconds(rt: *Runtime) f64 {
    const nanoseconds = platform_module.monotonic_nanoseconds(&rt.platform);
    const milliseconds = @as(f64, @floatFromInt(nanoseconds)) / 1_000_000.0;
    const floored = @floor(milliseconds);
    assert(floored >= 0);
    assert(floored <= milliseconds);
    return floored;
}

//
// Makes an AbortError with node's constructor from the shared state: with no argument
// when `with_cause` is not set, and with an undefined message and a null-prototype
// options object holding `cause` when it is, as the constructions in the JavaScript
// module did. Returns the error without throwing it.
//
pub fn make_abort_error(
    rt: *Runtime,
    state: Value,
    cause: Value,
    with_cause: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    const constructor = try module_value(rt, state, "AbortError");
    assert(object.is_constructor(constructor));
    if (with_cause) {
        const options = object.create_object(rt, value_module.null_value);
        node_shared.define_data(rt, options, "cause", cause, attribute.default_data);
        const made = try function.construct(
            rt,
            constructor,
            &.{ undefined_value, options },
            constructor,
        );
        assert(value_module.is_object(made));
        return made;
    }
    const made = try function.construct(rt, constructor, &.{}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes the AbortError for a cancellation reason: a plain AbortError when the reason is
// undefined, and one holding the reason as its cause otherwise, as cancel and abort in
// the JavaScript module made theirs.
//
pub fn make_abort_error_with_reason(
    rt: *Runtime,
    state: Value,
    reason: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (reason == undefined_value) {
        return make_abort_error(rt, state, undefined_value, false);
    }
    return make_abort_error(rt, state, reason, true);
}

//
// Returns a promise of the intrinsic %Promise% rejected with `reason`, as the bound
// PromiseReject primordial the JavaScript module used made it.
//
pub fn rejected_promise(rt: *Runtime, reason: Value) Value {
    assert(reason != value_module.empty_value);
    assert(reason != value_module.exception_value);
    const made = promise.create_intrinsic_promise(rt);
    promise.reject_promise(rt, made, reason);
    assert(promise.is_promise(made));
    return made;
}

//
// Makes the record of one call of a throttled function: a pending promise of the
// intrinsic %Promise%, whether it has been settled and the call's arguments, as a
// PromiseWithResolvers record with its args property held them. Only the promise reaches
// a program.
//
pub fn make_call(rt: *Runtime, call_args: Value) Value {
    assert(value_module.is_object(call_args));
    const made = node_shared.make_state(rt);
    const call_promise = promise.create_intrinsic_promise(rt);
    node_shared.state_set(rt, made, "promise", call_promise);
    node_shared.state_set(rt, made, "settled", value_module.false_value);
    node_shared.state_set(rt, made, "args", call_args);
    assert(promise.is_promise(call_promise));
    assert(value_module.is_object(made));
    return made;
}

//
// Claims the settling of one call, returning whether this claim is the first, as the
// shared already-resolved flag of a promise's resolving functions did. The claim comes
// before the promise is settled, so code a thenable's `then` getter runs cannot settle
// the call a second way.
//
pub fn claim_call(rt: *Runtime, call: Value) Thrown!bool {
    assert(value_module.is_object(call));
    const settled = try instance_value(rt, call, "settled");
    if (conversions.to_boolean(settled)) {
        return false;
    }
    set_instance_value(rt, call, "settled", value_module.true_value);
    assert(conversions.to_boolean(try instance_value(rt, call, "settled")));
    return true;
}

//
// Resolves one call's promise with `result`, as its resolve function did, doing nothing
// when the call has already been settled.
//
pub fn resolve_call(rt: *Runtime, call: Value, result: Value) Thrown!void {
    assert(value_module.is_object(call));
    assert(result != value_module.exception_value);
    if (!try claim_call(rt, call)) {
        return;
    }
    const call_promise = try instance_value(rt, call, "promise");
    assert(promise.is_promise(call_promise));
    promise.resolve_promise(rt, call_promise, result);
}

//
// Rejects one call's promise with `error_value`, as its reject function did, doing
// nothing when the call has already been settled.
//
pub fn reject_call(rt: *Runtime, call: Value, error_value: Value) Thrown!void {
    assert(value_module.is_object(call));
    assert(error_value != value_module.exception_value);
    if (!try claim_call(rt, call)) {
        return;
    }
    const call_promise = try instance_value(rt, call, "promise");
    assert(promise.is_promise(call_promise));
    promise.reject_promise(rt, call_promise, error_value);
}

//
// The empty handler that marks a promise as handled: it takes the rejection reason and
// returns undefined, as the arrow function in the JavaScript module did.
//
pub fn handled_rejection_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// Marks `call_promise` as handled, so it rejecting does not end the program, by calling
// its `then` with an empty rejection handler, as the JavaScript module did. The `then`
// is read from the promise, so a program that replaced Promise.prototype.then changes
// this call, as it changed the JavaScript module's.
//
pub fn mark_promise_as_handled(rt: *Runtime, call_promise: Value) Thrown!void {
    assert(promise.is_promise(call_promise));
    const handler = define.create_function(
        rt,
        handled_rejection_body,
        node_shared.text_value(rt, ""),
        0,
    );
    assert(object.is_callable(handler));
    assert(!object.is_constructor(handler));
    _ = try node_shared.call_method(rt, call_promise, "then", &.{ undefined_value, handler });
}

//
// Returns whether `signal` is given and its `aborted` property reads as true, as
// `signal?.aborted` did, reading the property each time it is asked.
//
pub fn signal_aborted(rt: *Runtime, signal: Value) Thrown!bool {
    if (signal == undefined_value) {
        return false;
    }
    assert(value_module.is_object(signal));
    const aborted = try node_shared.property(rt, signal, "aborted");
    return conversions.to_boolean(aborted);
}

//
// throttle(fn, limit, interval, options): validates fn, limit, interval and the options
// in node's order, with the validators from node:internal/errors, throws an AbortError
// holding the signal's reason as its cause when the signal has already aborted, and
// otherwise makes the throttled function. An options argument of undefined takes the
// frozen empty object of the JavaScript module, whose reads all give the defaults, so
// the defaults are taken directly and validateObject, which the empty object passes, is
// not called for it. A concurrency or maxPending of Infinity is not validated, as the
// JavaScript module skipped its validator for it.
//
pub fn throttle_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const fn_value = argument(call, 0);
    const limit = argument(call, 1);
    const interval = argument(call, 2);
    const options = argument(call, 3);
    _ = try call_module_value(
        rt,
        state,
        "validateFunction",
        &.{ fn_value, node_shared.text_value(rt, "fn") },
    );
    _ = try call_module_value(
        rt,
        state,
        "validateInteger",
        &.{ limit, node_shared.text_value(rt, "limit"), value_module.from_number(1) },
    );
    const timeout_max = value_module.from_number(2147483647);
    _ = try call_module_value(
        rt,
        state,
        "validateInteger",
        &.{
            interval,
            node_shared.text_value(rt, "interval"),
            value_module.from_number(0),
            timeout_max,
        },
    );
    var concurrency = value_module.from_number(std.math.inf(f64));
    var max_pending = value_module.from_number(std.math.inf(f64));
    var overflow = node_shared.text_value(rt, "queue");
    var signal = undefined_value;
    var strict = value_module.false_value;
    if (options != undefined_value) {
        _ = try call_module_value(
            rt,
            state,
            "validateObject",
            &.{ options, node_shared.text_value(rt, "options") },
        );
        concurrency = try node_shared.property(rt, options, "concurrency");
        if (concurrency == undefined_value) {
            concurrency = value_module.from_number(std.math.inf(f64));
        }
        max_pending = try node_shared.property(rt, options, "maxPending");
        if (max_pending == undefined_value) {
            max_pending = value_module.from_number(std.math.inf(f64));
        }
        overflow = try node_shared.property(rt, options, "overflow");
        if (overflow == undefined_value) {
            overflow = node_shared.text_value(rt, "queue");
        }
        signal = try node_shared.property(rt, options, "signal");
        strict = try node_shared.property(rt, options, "strict");
        if (strict == undefined_value) {
            strict = value_module.false_value;
        }
    }
    if (!is_infinity(concurrency)) {
        _ = try call_module_value(
            rt,
            state,
            "validateInteger",
            &.{
                concurrency,
                node_shared.text_value(rt, "options.concurrency"),
                value_module.from_number(1),
            },
        );
    }
    if (!is_infinity(max_pending)) {
        _ = try call_module_value(
            rt,
            state,
            "validateInteger",
            &.{
                max_pending,
                node_shared.text_value(rt, "options.maxPending"),
                value_module.from_number(0),
            },
        );
    }
    const overflow_choices = array_module.create_array_from(rt, &.{
        node_shared.text_value(rt, "queue"),
        node_shared.text_value(rt, "drop"),
    });
    _ = try call_module_value(
        rt,
        state,
        "validateOneOf",
        &.{ overflow, node_shared.text_value(rt, "options.overflow"), overflow_choices },
    );
    _ = try call_module_value(
        rt,
        state,
        "validateAbortSignal",
        &.{ signal, node_shared.text_value(rt, "options.signal") },
    );
    _ = try call_module_value(
        rt,
        state,
        "validateBoolean",
        &.{ strict, node_shared.text_value(rt, "options.strict") },
    );
    if (try signal_aborted(rt, signal)) {
        const reason = try node_shared.property(rt, signal, "reason");
        const error_value = try make_abort_error(rt, state, reason, true);
        return runtime_state.throw_value(rt, error_value);
    }
    const overflow_drop = string.equals_latin1(rt, overflow, "drop");
    const throttled = try make_throttled(
        rt,
        state,
        fn_value,
        limit,
        interval,
        concurrency,
        max_pending,
        overflow_drop,
        conversions.to_boolean(strict),
        signal,
    );
    assert(object.is_callable(throttled));
    return node_shared.finish_construct(made, throttled);
}

//
// Returns whether `value` is the number Infinity, which the concurrency and maxPending
// options take to mean no bound and which their validators are skipped for.
//
pub fn is_infinity(value: Value) bool {
    if (!value_module.is_number(value)) {
        return false;
    }
    return value_module.to_number_unchecked(value) == std.math.inf(f64);
}

//
// Makes one throttled function and its state: the state object holding fn, limit,
// interval, the options and the closure variables of the JavaScript module, the
// throttled function and its helper functions holding that state in their first slots,
// the properties ObjectDefineProperties defined in the JavaScript module, and the abort
// listener registered with addAbortListener when a signal was given. The length and
// name of fn are read before any property is defined, as the descriptor object in the
// JavaScript module read them before ObjectDefineProperties ran. The pendingCount
// getter is the pendingCount function itself, as the descriptor gave it, so it is a
// plain function named pendingCount where the other getters are methods named get.
//
pub fn make_throttled(
    rt: *Runtime,
    state: Value,
    fn_value: Value,
    limit: Value,
    interval: Value,
    concurrency: Value,
    max_pending: Value,
    overflow_drop: bool,
    strict: bool,
    signal: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(object.is_callable(fn_value));
    const held = node_shared.make_state(rt);
    set_instance_value(rt, held, "moduleState", state);
    set_instance_value(rt, held, "fn", fn_value);
    set_instance_value(rt, held, "limit", limit);
    set_instance_value(rt, held, "interval", interval);
    set_instance_value(rt, held, "concurrency", concurrency);
    set_instance_value(rt, held, "maxPending", max_pending);
    set_instance_value(rt, held, "overflowDrop", value_of_bool(overflow_drop));
    set_instance_value(rt, held, "strict", value_of_bool(strict));
    set_instance_value(rt, held, "signal", signal);
    set_instance_value(rt, held, "abortError", undefined_value);
    set_instance_number(rt, held, "activeCount", 0);
    set_instance_value(rt, held, "pendingCalls", node_shared.make_array(rt));
    set_instance_number(rt, held, "pendingIndex", 0);
    set_instance_value(rt, held, "refed", value_module.true_value);
    set_instance_number(rt, held, "strictIndex", 0);
    set_instance_value(rt, held, "strictTicks", node_shared.make_array(rt));
    set_instance_value(rt, held, "timeout", undefined_value);
    set_instance_number(rt, held, "windowCount", 0);
    set_instance_value(rt, held, "windowStart", undefined_value);
    const throttled = node_shared.make_plain_function(rt, throttled_body, "throttled", 0, held);
    set_instance_value(rt, held, "throttled", throttled);
    const cancel = node_shared.make_plain_function(rt, cancel_body, "cancel", 1, held);
    const capacity_function = node_shared.make_plain_function(
        rt,
        has_immediate_capacity_body,
        "hasImmediateCapacity",
        0,
        held,
    );
    const ref = node_shared.make_plain_function(rt, ref_body, "ref", 0, held);
    const unref = node_shared.make_plain_function(rt, unref_body, "unref", 0, held);
    const pending_count_function = node_shared.make_plain_function(
        rt,
        pending_count_body,
        "pendingCount",
        0,
        held,
    );
    const abort = node_shared.make_plain_function(rt, abort_body, "abort", 0, held);
    set_instance_value(rt, held, "abortFunction", abort);
    const on_timeout = node_shared.make_plain_function(rt, on_timeout_body, "onTimeout", 0, held);
    set_instance_value(rt, held, "onTimeoutFunction", on_timeout);
    const on_settled = node_shared.make_plain_function(rt, on_settled_body, "onSettled", 0, held);
    set_instance_value(rt, held, "onSettledFunction", on_settled);
    const fn_length = try node_shared.property(rt, fn_value, "length");
    const fn_name = try node_shared.property(rt, fn_value, "name");
    node_shared.define_data(rt, throttled, "cancel", cancel, attribute.default_data);
    node_shared.define_data(
        rt,
        throttled,
        "hasImmediateCapacity",
        capacity_function,
        attribute.default_data,
    );
    node_shared.define_data(rt, throttled, "ref", ref, attribute.default_data);
    node_shared.define_data(rt, throttled, "unref", unref, attribute.default_data);
    define_getter(rt, throttled, "pending", pending_getter, held);
    object.define_accessor_with_attributes(
        rt,
        throttled,
        define.key_of(rt, "pendingCount"),
        pending_count_function,
        undefined_value,
        0,
    );
    define_getter(rt, throttled, "activeCount", active_count_getter, held);
    node_shared.define_data(rt, throttled, "length", fn_length, attribute.configurable);
    node_shared.define_data(rt, throttled, "name", fn_name, attribute.configurable);
    if (signal != undefined_value) {
        _ = try call_module_value(rt, state, "addAbortListener", &.{ signal, abort });
    }
    assert(object.is_callable(throttled));
    return throttled;
}

//
// Defines an accessor named `name` on a throttled function, not enumerable and not
// configurable, with a getter named "get" of length 0 holding the instance state in its
// first slot, as the descriptor objects in the JavaScript module defined theirs: the
// getter was a method named get, and no configurable field was given.
//
pub fn define_getter(
    rt: *Runtime,
    throttled: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    held: Value,
) void {
    assert(object.is_callable(throttled));
    assert(name.len > 0);
    assert(value_module.is_object(held));
    const getter = define.create_function(rt, body, define.key_of(rt, "get"), 0);
    define.slots_of(getter)[0] = held;
    object.define_accessor_with_attributes(
        rt,
        throttled,
        define.key_of(rt, name),
        getter,
        undefined_value,
        0,
    );
    assert(define.slots_of(getter)[0] == held);
}

//
// Returns how many calls are queued, as pendingCount in the JavaScript module counted
// them: the pending list's length less the index of its first queued call.
//
pub fn pending_count(rt: *Runtime, held: Value) Thrown!f64 {
    assert(value_module.is_object(held));
    const calls = try instance_value(rt, held, "pendingCalls");
    const index = try instance_number(rt, held, "pendingIndex");
    const count = @as(f64, @floatFromInt(array_module.length_of(calls))) - index;
    assert(count >= 0);
    return count;
}

//
// The pendingCount function, which is also the pendingCount getter: how many calls are
// queued. It is a plain function, so calling it with new gives the object new made, as
// the function declaration in the JavaScript module did.
//
pub fn pending_count_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    const count = try pending_count(rt, held);
    assert(count >= 0);
    return node_shared.finish_construct(made, value_module.from_number(count));
}

//
// Takes the first queued call off the pending list and returns it, clearing its place
// and compacting the list at the same points dequeue in the JavaScript module did: a
// fresh list once the last queued call is taken, and a sliced list once more than 1024
// places have been cleared and they are at least half the list.
//
pub fn dequeue(rt: *Runtime, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    const calls = try instance_value(rt, held, "pendingCalls");
    const index = try instance_number(rt, held, "pendingIndex");
    const length = array_module.length_of(calls);
    assert(index < @as(f64, @floatFromInt(length)));
    const position: u64 = @intFromFloat(index);
    const call = array_module.dense_elements_of(calls)[position];
    array_module.dense_elements_of(calls)[position] = undefined_value;
    const next_index = index + 1;
    set_instance_number(rt, held, "pendingIndex", next_index);
    if (next_index == @as(f64, @floatFromInt(length))) {
        set_instance_value(rt, held, "pendingCalls", node_shared.make_array(rt));
        set_instance_number(rt, held, "pendingIndex", 0);
    } else if (next_index > 1024 and next_index * 2 >= @as(f64, @floatFromInt(length))) {
        const rest = array_module.dense_elements_of(calls)[@intCast(position + 1)..];
        const sliced = array_module.create_array_from(rt, rest);
        set_instance_value(rt, held, "pendingCalls", sliced);
        set_instance_number(rt, held, "pendingIndex", 0);
    }
    assert(value_module.is_object(call));
    return call;
}

//
// Rejects every queued call with `error_value`, taking the pending list first so calls
// made while the rejections settle queue afresh, as rejectPending did.
//
pub fn reject_pending(rt: *Runtime, held: Value, error_value: Value) Thrown!void {
    assert(value_module.is_object(held));
    assert(error_value != value_module.exception_value);
    const calls = try instance_value(rt, held, "pendingCalls");
    const start = try instance_number(rt, held, "pendingIndex");
    set_instance_value(rt, held, "pendingCalls", node_shared.make_array(rt));
    set_instance_number(rt, held, "pendingIndex", 0);
    const count = array_module.length_of(calls);
    var index: u64 = @intFromFloat(start);
    while (index < count) : (index += 1) {
        const call = array_module.dense_elements_of(calls)[index];
        try reject_call(rt, call, error_value);
    }
}

//
// Forgets the limiter's window and strict ticks, as resetLimiter did, so the next call
// starts a fresh window.
//
pub fn reset_limiter(rt: *Runtime, held: Value) void {
    assert(value_module.is_object(held));
    set_instance_number(rt, held, "strictIndex", 0);
    set_instance_value(rt, held, "strictTicks", node_shared.make_array(rt));
    set_instance_number(rt, held, "windowCount", 0);
    set_instance_value(rt, held, "windowStart", undefined_value);
}

//
// Cancels the queued calls with `error_value`: clears the timeout when one is running,
// resets the limiter and rejects the queued calls, as cancelWithError did. Active calls
// are left to settle on their own.
//
pub fn cancel_with_error(rt: *Runtime, held: Value, error_value: Value) Thrown!void {
    assert(value_module.is_object(held));
    assert(error_value != value_module.exception_value);
    const timeout = try instance_value(rt, held, "timeout");
    if (timeout != undefined_value) {
        const state = try instance_value(rt, held, "moduleState");
        _ = try call_module_value(rt, state, "clearTimeout", &.{timeout});
        set_instance_value(rt, held, "timeout", undefined_value);
    }
    reset_limiter(rt, held);
    try reject_pending(rt, held, error_value);
}

//
// Cancels the queued calls for a cancel call, with an AbortError holding `reason` as
// its cause, or a plain AbortError when `reason` is undefined, as cancel did. The error
// is made whether or not any call is queued.
//
pub fn cancel_instance(rt: *Runtime, held: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(held));
    const state = try instance_value(rt, held, "moduleState");
    const error_value = try make_abort_error_with_reason(rt, state, reason);
    assert(value_module.is_object(error_value));
    try cancel_with_error(rt, held, error_value);
}

//
// Aborts the throttled function: makes the AbortError the signal's reason gives, once,
// and keeps it for every later call, then cancels the queued calls with it, as abort
// did. The reason is read twice when it is not undefined, once to tell and once for the
// cause, as the conditional expression in the JavaScript module read it.
//
pub fn abort_instance(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    var abort_error = try instance_value(rt, held, "abortError");
    if (abort_error == undefined_value) {
        const signal = try instance_value(rt, held, "signal");
        assert(signal != undefined_value);
        const reason = try node_shared.property(rt, signal, "reason");
        const state = try instance_value(rt, held, "moduleState");
        if (reason == undefined_value) {
            abort_error = try make_abort_error(rt, state, undefined_value, false);
        } else {
            const cause = try node_shared.property(rt, signal, "reason");
            abort_error = try make_abort_error(rt, state, cause, true);
        }
        set_instance_value(rt, held, "abortError", abort_error);
    }
    assert(abort_error != undefined_value);
    try cancel_with_error(rt, held, abort_error);
}

//
// The abort listener registered with addAbortListener: aborts the throttled function, as
// the abort function declaration in the JavaScript module did when the signal aborted.
//
pub fn abort_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    try abort_instance(rt, held);
    return node_shared.finish_construct(made, undefined_value);
}

//
// cancel(reason): cancels the queued calls, rejecting them with an AbortError holding
// `reason` as its cause, or a plain AbortError when no reason was given, and resets the
// limiter. Active calls are left to settle on their own.
//
pub fn cancel_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    try cancel_instance(rt, held, argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// ref(): keeps the timeout, and any later one, holding the program open, by calling the
// timeout's own ref method when one is running, and returns the throttled function.
//
pub fn ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    set_instance_value(rt, held, "refed", value_module.true_value);
    const timeout = try instance_value(rt, held, "timeout");
    if (timeout != undefined_value) {
        _ = try node_shared.call_method(rt, timeout, "ref", &.{});
    }
    const throttled = try instance_value(rt, held, "throttled");
    assert(object.is_callable(throttled));
    return node_shared.finish_construct(made, throttled);
}

//
// unref(): lets the timeout, and any later one, stop holding the program open, by
// calling the timeout's own unref method when one is running, and returns the throttled
// function.
//
pub fn unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    set_instance_value(rt, held, "refed", value_module.false_value);
    const timeout = try instance_value(rt, held, "timeout");
    if (timeout != undefined_value) {
        _ = try node_shared.call_method(rt, timeout, "unref", &.{});
    }
    const throttled = try instance_value(rt, held, "throttled");
    assert(object.is_callable(throttled));
    return node_shared.finish_construct(made, throttled);
}

//
// Returns whether a call made now would invoke fn at once, without changing the
// limiter: false when the signal has aborted, a call is queued or the concurrency bound
// is reached, and otherwise whether the strict ticks or the window leave room under the
// limit, as hasImmediateCapacity counted them.
//
pub fn has_immediate_capacity(rt: *Runtime, held: Value) Thrown!bool {
    assert(value_module.is_object(held));
    const signal = try instance_value(rt, held, "signal");
    if (try signal_aborted(rt, signal)) {
        return false;
    }
    if (try pending_count(rt, held) != 0) {
        return false;
    }
    const active_count = try instance_number(rt, held, "activeCount");
    const concurrency = try instance_number(rt, held, "concurrency");
    if (active_count >= concurrency) {
        return false;
    }
    const now = monotonic_milliseconds(rt);
    const limit = try instance_number(rt, held, "limit");
    const interval = try instance_number(rt, held, "interval");
    const strict = try instance_value(rt, held, "strict");
    if (conversions.to_boolean(strict)) {
        const ticks = try instance_value(rt, held, "strictTicks");
        var index = try instance_number(rt, held, "strictIndex");
        const count = array_module.length_of(ticks);
        while (index < @as(f64, @floatFromInt(count))) {
            const tick = tick_at(rt, ticks, index);
            if (now - tick < interval) {
                break;
            }
            index += 1;
        }
        return @as(f64, @floatFromInt(count)) - index < limit;
    }
    const window_start = try instance_value(rt, held, "windowStart");
    if (window_start == undefined_value) {
        return true;
    }
    assert(value_module.is_number(window_start));
    if (now - value_module.to_number_unchecked(window_start) >= interval) {
        return true;
    }
    const window_count = try instance_number(rt, held, "windowCount");
    return window_count < limit;
}

//
// hasImmediateCapacity(): whether a call made now would invoke fn at once.
//
pub fn has_immediate_capacity_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    const capacity = try has_immediate_capacity(rt, held);
    return node_shared.finish_construct(made, value_of_bool(capacity));
}

//
// Returns the strict tick at `index` of the tick list, a whole millisecond of the
// monotonic clock.
//
pub fn tick_at(rt: *Runtime, ticks: Value, index: f64) f64 {
    _ = rt;
    assert(value_module.is_object(ticks));
    assert(index >= 0);
    const position: u64 = @intFromFloat(index);
    assert(position < array_module.length_of(ticks));
    const tick = array_module.dense_elements_of(ticks)[position];
    assert(value_module.is_number(tick));
    return value_module.to_number_unchecked(tick);
}

//
// Drops the strict ticks that are at least interval milliseconds old at `now`,
// compacting the tick list at the same points pruneStrictTicks in the JavaScript module
// did: a fresh list once every tick is dropped, and a sliced list once more than 1024
// ticks have been dropped and they are at least half the list.
//
pub fn prune_strict_ticks(rt: *Runtime, held: Value, now: f64) Thrown!void {
    assert(value_module.is_object(held));
    assert(now >= 0);
    const interval = try instance_number(rt, held, "interval");
    const ticks = try instance_value(rt, held, "strictTicks");
    var index = try instance_number(rt, held, "strictIndex");
    const count = array_module.length_of(ticks);
    while (index < @as(f64, @floatFromInt(count))) {
        if (now - tick_at(rt, ticks, index) < interval) {
            break;
        }
        index += 1;
    }
    set_instance_number(rt, held, "strictIndex", index);
    if (index == @as(f64, @floatFromInt(count))) {
        set_instance_number(rt, held, "strictIndex", 0);
        set_instance_value(rt, held, "strictTicks", node_shared.make_array(rt));
    } else if (index > 1024 and index * 2 >= @as(f64, @floatFromInt(count))) {
        const position: u64 = @intFromFloat(index);
        const rest = array_module.dense_elements_of(ticks)[@intCast(position)..];
        const sliced = array_module.create_array_from(rt, rest);
        set_instance_value(rt, held, "strictTicks", sliced);
        set_instance_number(rt, held, "strictIndex", 0);
    }
}

//
// Returns whether the limiter leaves room for an invocation at `now`, bringing the
// limiter up to date first: pruning the strict ticks, or starting a fresh window when
// none is running or the running one has ended, as hasCapacity did.
//
pub fn has_capacity(rt: *Runtime, held: Value, now: f64) Thrown!bool {
    assert(value_module.is_object(held));
    assert(now >= 0);
    const limit = try instance_number(rt, held, "limit");
    const strict = try instance_value(rt, held, "strict");
    if (conversions.to_boolean(strict)) {
        try prune_strict_ticks(rt, held, now);
        const ticks = try instance_value(rt, held, "strictTicks");
        const index = try instance_number(rt, held, "strictIndex");
        const remaining = @as(f64, @floatFromInt(array_module.length_of(ticks))) - index;
        return remaining < limit;
    }
    const interval = try instance_number(rt, held, "interval");
    const window_start = try instance_value(rt, held, "windowStart");
    var window_ended = false;
    if (window_start == undefined_value) {
        window_ended = true;
    } else {
        assert(value_module.is_number(window_start));
        if (now - value_module.to_number_unchecked(window_start) >= interval) {
            window_ended = true;
        }
    }
    if (window_ended) {
        set_instance_number(rt, held, "windowCount", 0);
        set_instance_number(rt, held, "windowStart", now);
    }
    const window_count = try instance_number(rt, held, "windowCount");
    return window_count < limit;
}

//
// Records an invocation at `now` against the limiter: a strict tick, or one more in the
// window's count, as reserve did.
//
pub fn reserve(rt: *Runtime, held: Value, now: f64) Thrown!void {
    assert(value_module.is_object(held));
    assert(now >= 0);
    const strict = try instance_value(rt, held, "strict");
    if (conversions.to_boolean(strict)) {
        const ticks = try instance_value(rt, held, "strictTicks");
        array_module.append(rt, ticks, value_module.from_number(now));
        return;
    }
    const window_count = try instance_number(rt, held, "windowCount");
    set_instance_number(rt, held, "windowCount", window_count + 1);
}

//
// Invokes fn for one call, with the throttled function as `this`, resolving the call's
// promise with a promise of fn's result, or rejecting it with what fn threw, and
// counting the call active until that promise settles, as invoke did. The result is
// taken through PromiseResolve of the intrinsic %Promise%, as the primordial did, and
// the settling handler is added with the intrinsic then, so a result promise's own then
// property is not read for it.
//
pub fn invoke(rt: *Runtime, held: Value, call: Value) Thrown!void {
    assert(value_module.is_object(held));
    assert(value_module.is_object(call));
    const active_count = try instance_number(rt, held, "activeCount");
    set_instance_number(rt, held, "activeCount", active_count + 1);
    var result_promise = undefined_value;
    if (invoke_result(rt, held, call)) |value| {
        result_promise = value;
    } else |_| {
        const thrown = promise.take_exception(rt);
        result_promise = rejected_promise(rt, thrown);
    }
    assert(promise.is_promise(result_promise));
    try resolve_call(rt, call, result_promise);
    const on_settled = try instance_value(rt, held, "onSettledFunction");
    promise.perform_then(rt, result_promise, on_settled, on_settled, null, undefined_value);
}

//
// Calls fn for one call and returns a promise of its result through PromiseResolve of
// the intrinsic %Promise%, throwing what fn threw or what reading a returned promise's
// constructor threw, for invoke to reject with, as the try block in the JavaScript
// module caught both.
//
pub fn invoke_result(rt: *Runtime, held: Value, call: Value) Thrown!Value {
    assert(value_module.is_object(held));
    assert(value_module.is_object(call));
    const fn_value = try instance_value(rt, held, "fn");
    const throttled = try instance_value(rt, held, "throttled");
    const call_args = try instance_value(rt, call, "args");
    assert(value_module.is_object(call_args));
    const arguments = array_module.dense_elements_of(call_args);
    const result = try function.call(rt, fn_value, throttled, arguments);
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const made = try promise.promise_resolve(rt, constructor, result);
    assert(promise.is_promise(made));
    return made;
}

//
// The settling handler of an active call: counts it no longer active and drains the
// queue, as onSettled did for both fulfilment and rejection.
//
pub fn on_settled_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    const active_count = try instance_number(rt, held, "activeCount");
    set_instance_number(rt, held, "activeCount", active_count - 1);
    try drain(rt, held);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Gives the promise of a dropped call: rejected with an ERR_THROTTLED error and marked
// as handled, as drop did.
//
pub fn drop_call(rt: *Runtime, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    const state = try instance_value(rt, held, "moduleState");
    const constructor = try module_value(rt, state, "ERR_THROTTLED");
    assert(object.is_constructor(constructor));
    const error_value = try function.construct(rt, constructor, &.{}, constructor);
    const made = rejected_promise(rt, error_value);
    try mark_promise_as_handled(rt, made);
    assert(promise.is_promise(made));
    return made;
}

//
// Arranges for the queue to be drained when the limiter next leaves room, as schedule
// did: nothing when a timeout is already running, no call is queued or the concurrency
// bound is reached, a drain at once when there is room now, and otherwise a timeout for
// when the oldest strict tick or the window ends, unrefed when the throttled function
// was unrefed.
//
pub fn schedule(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    const timeout = try instance_value(rt, held, "timeout");
    if (timeout != undefined_value) {
        return;
    }
    if (try pending_count(rt, held) == 0) {
        return;
    }
    const active_count = try instance_number(rt, held, "activeCount");
    const concurrency = try instance_number(rt, held, "concurrency");
    if (active_count >= concurrency) {
        return;
    }
    const now = monotonic_milliseconds(rt);
    if (try has_capacity(rt, held, now)) {
        try drain(rt, held);
        return;
    }
    const interval = try instance_number(rt, held, "interval");
    const strict = try instance_value(rt, held, "strict");
    var delay: f64 = 0;
    if (conversions.to_boolean(strict)) {
        const ticks = try instance_value(rt, held, "strictTicks");
        const index = try instance_number(rt, held, "strictIndex");
        delay = tick_at(rt, ticks, index) + interval - now;
    } else {
        const window_start = try instance_number(rt, held, "windowStart");
        delay = window_start + interval - now;
    }
    assert(delay > 0);
    const state = try instance_value(rt, held, "moduleState");
    const on_timeout = try instance_value(rt, held, "onTimeoutFunction");
    const made = try call_module_value(
        rt,
        state,
        "setTimeout",
        &.{ on_timeout, value_module.from_number(delay) },
    );
    set_instance_value(rt, held, "timeout", made);
    const refed = try instance_value(rt, held, "refed");
    if (!conversions.to_boolean(refed)) {
        _ = try node_shared.call_method(rt, made, "unref", &.{});
    }
}

//
// Invokes fn for queued calls while the concurrency bound and the limiter leave room,
// then schedules what is left, as drain did. When the signal has aborted the throttled
// function is aborted instead. The state is read afresh for every call, so a call fn
// makes of the throttled function, or a cancel, while it runs is taken into account.
//
pub fn drain(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    const signal = try instance_value(rt, held, "signal");
    if (try signal_aborted(rt, signal)) {
        try abort_instance(rt, held);
        return;
    }
    while (true) {
        if (try pending_count(rt, held) == 0) {
            break;
        }
        const active_count = try instance_number(rt, held, "activeCount");
        const concurrency = try instance_number(rt, held, "concurrency");
        if (active_count >= concurrency) {
            break;
        }
        const now = monotonic_milliseconds(rt);
        if (!try has_capacity(rt, held, now)) {
            break;
        }
        const call = try dequeue(rt, held);
        try reserve(rt, held, now);
        try invoke(rt, held, call);
    }
    try schedule(rt, held);
}

//
// The timeout callback given to setTimeout: forgets the timeout and drains the queue,
// as onTimeout did.
//
pub fn on_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    set_instance_value(rt, held, "timeout", undefined_value);
    try drain(rt, held);
    return node_shared.finish_construct(made, undefined_value);
}

//
// The pending getter: the promise of the most recent queued call, or null when no call
// is queued.
//
pub fn pending_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    if (try pending_count(rt, held) == 0) {
        return value_module.null_value;
    }
    const calls = try instance_value(rt, held, "pendingCalls");
    const count = array_module.length_of(calls);
    assert(count > 0);
    const last = array_module.dense_elements_of(calls)[count - 1];
    const call_promise = try instance_value(rt, last, "promise");
    assert(promise.is_promise(call_promise));
    return call_promise;
}

//
// The activeCount getter: how many invocations of fn have not settled yet.
//
pub fn active_count_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const active_count = try instance_number(rt, held, "activeCount");
    assert(active_count >= 0);
    return value_module.from_number(active_count);
}

//
// One call of a throttled function: gives a promise of fn's result, invoking fn at once
// when no call is queued, the concurrency bound leaves room and the limiter does too,
// and otherwise queueing the call, or dropping it with an ERR_THROTTLED rejection when
// the overflow option is drop or the queue is already at maxPending, as the throttled
// function in the JavaScript module did. Once the signal has aborted, every call gives
// a promise rejected with the one AbortError abort made, and fn is not called again.
//
pub fn throttled_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    const signal = try instance_value(rt, held, "signal");
    if (try signal_aborted(rt, signal)) {
        try abort_instance(rt, held);
    }
    const abort_error = try instance_value(rt, held, "abortError");
    if (abort_error != undefined_value) {
        return node_shared.finish_construct(made, rejected_promise(rt, abort_error));
    }
    const now = monotonic_milliseconds(rt);
    var can_invoke = false;
    if (try pending_count(rt, held) == 0) {
        const active_count = try instance_number(rt, held, "activeCount");
        const concurrency = try instance_number(rt, held, "concurrency");
        if (active_count < concurrency) {
            can_invoke = try has_capacity(rt, held, now);
        }
    }
    if (!can_invoke) {
        const overflow_drop = try instance_value(rt, held, "overflowDrop");
        var dropped = conversions.to_boolean(overflow_drop);
        if (!dropped) {
            const max_pending = try instance_number(rt, held, "maxPending");
            if (try pending_count(rt, held) >= max_pending) {
                dropped = true;
            }
        }
        if (dropped) {
            const promise_value = try drop_call(rt, held);
            return node_shared.finish_construct(made, promise_value);
        }
    }
    const call_args = array_module.create_array_from(rt, call.arguments);
    const call_record = make_call(rt, call_args);
    if (can_invoke) {
        try reserve(rt, held, now);
        try invoke(rt, held, call_record);
    } else {
        const calls = try instance_value(rt, held, "pendingCalls");
        array_module.append(rt, calls, call_record);
        try schedule(rt, held);
    }
    const call_promise = try instance_value(rt, call_record, "promise");
    assert(promise.is_promise(call_promise));
    return node_shared.finish_construct(made, call_promise);
}

test {
    _ = @import("node-throttle.test.zig");
}
