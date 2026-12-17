//
// Implements node:internal/util/debounce in Zig: node's util.debounce, following
// lib/internal/util/debounce.js from v26.15.0. Each debounced function keeps its state in
// an object only this file reaches, held in the first slot of the debounced function and of
// every helper function defined on it, as the closure variables of the JavaScript module
// held it. Promises are the intrinsic %Promise%'s, as the primordials the JavaScript module
// used made them, so replacing the global Promise or Promise.prototype.then after this
// module evaluates changes only what the JavaScript module left unprotected: the then call
// that marks a superseded promise as handled. node-modules.zig evaluates the module by
// calling evaluate_debounce here. docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const array_module = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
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
// Fills node:internal/util/debounce's exports: the debounce function as the default
// export. The dependencies are node:internal/errors for AbortError and the validators,
// node:events for addAbortListener and node:timers for setTimeout and clearTimeout, in
// that order, and their exports are kept in the shared state the function holds.
//
pub fn evaluate_debounce(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "AbortError",          "validateAbortSignal", "validateBoolean",
        "validateFunction",    "validateInteger",     "validateObject",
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
    const debounce = create_debounce(rt, state);
    assert(object.is_callable(debounce));
    try node_modules.set_export(rt, index, "default", debounce);
}

//
// Makes the debounce function, holding the shared state in its first slot. It is a plain
// function of length 2, as the function declaration in the JavaScript module was: the
// options parameter has a default, so it does not count towards the length.
//
pub fn create_debounce(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const made = node_shared.make_plain_function(rt, debounce_body, "debounce", 2, state);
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
// Returns the value one debounced function's state holds under `name`.
//
pub fn instance_value(rt: *Runtime, held: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(held));
    assert(name.len > 0);
    return node_shared.state_get(rt, held, name);
}

//
// Stores `value` in one debounced function's state under `name`.
//
pub fn set_instance_value(rt: *Runtime, held: Value, name: []const u8, value: Value) void {
    assert(value_module.is_object(held));
    assert(name.len > 0);
    node_shared.state_set(rt, held, name, value);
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
// Makes an AbortError with node's constructor from the shared state: with no argument
// when `message` is undefined and `with_cause` is not set, with `message` alone when
// there is one, and with an undefined message and a null-prototype options object holding
// `cause` when `with_cause` is set, as the constructions in the JavaScript module did.
// Returns the error without throwing it.
//
pub fn make_abort_error(
    rt: *Runtime,
    state: Value,
    message: Value,
    cause: Value,
    with_cause: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    const constructor = try module_value(rt, state, "AbortError");
    assert(object.is_constructor(constructor));
    if (with_cause) {
        assert(message == undefined_value);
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
    if (message == undefined_value) {
        const made = try function.construct(rt, constructor, &.{}, constructor);
        assert(value_module.is_object(made));
        return made;
    }
    const made = try function.construct(rt, constructor, &.{message}, constructor);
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
        return make_abort_error(rt, state, undefined_value, undefined_value, false);
    }
    return make_abort_error(rt, state, undefined_value, reason, true);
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
// Makes the record of one call of a debounced function: a pending promise of the
// intrinsic %Promise% and whether it has been settled, as a PromiseWithResolvers record
// held the promise and its resolving functions. Only the promise reaches a program.
//
pub fn make_call(rt: *Runtime) Value {
    const made = node_shared.make_state(rt);
    const call_promise = promise.create_intrinsic_promise(rt);
    node_shared.state_set(rt, made, "promise", call_promise);
    node_shared.state_set(rt, made, "settled", value_module.false_value);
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
// Rejects one call's promise with `error`, as its reject function did, doing nothing
// when the call has already been settled.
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
// debounce(fn, wait, options): validates fn, wait and the options in node's order, with
// the validators from node:internal/errors, throws an AbortError holding the signal's
// reason as its cause when the signal has already aborted, and otherwise makes the
// debounced function. An options argument of undefined takes the frozen empty object of
// the JavaScript module, whose reads all give the defaults, so the defaults are taken
// directly and validateObject, which the empty object passes, is not called for it.
//
pub fn debounce_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const fn_value = argument(call, 0);
    const wait = argument(call, 1);
    const options = argument(call, 2);
    _ = try call_module_value(
        rt,
        state,
        "validateFunction",
        &.{ fn_value, node_shared.text_value(rt, "fn") },
    );
    const timeout_max = value_module.from_number(2147483647);
    _ = try call_module_value(
        rt,
        state,
        "validateInteger",
        &.{ wait, node_shared.text_value(rt, "wait"), value_module.from_number(0), timeout_max },
    );
    var leading = value_module.false_value;
    var reject_on_cancel = value_module.false_value;
    var signal = undefined_value;
    if (options != undefined_value) {
        _ = try call_module_value(
            rt,
            state,
            "validateObject",
            &.{ options, node_shared.text_value(rt, "options") },
        );
        leading = try node_shared.property(rt, options, "leading");
        if (leading == undefined_value) {
            leading = value_module.false_value;
        }
        reject_on_cancel = try node_shared.property(rt, options, "rejectOnCancel");
        if (reject_on_cancel == undefined_value) {
            reject_on_cancel = value_module.false_value;
        }
        signal = try node_shared.property(rt, options, "signal");
    }
    _ = try call_module_value(
        rt,
        state,
        "validateBoolean",
        &.{ leading, node_shared.text_value(rt, "options.leading") },
    );
    _ = try call_module_value(
        rt,
        state,
        "validateBoolean",
        &.{ reject_on_cancel, node_shared.text_value(rt, "options.rejectOnCancel") },
    );
    _ = try call_module_value(
        rt,
        state,
        "validateAbortSignal",
        &.{ signal, node_shared.text_value(rt, "options.signal") },
    );
    if (try signal_aborted(rt, signal)) {
        const reason = try node_shared.property(rt, signal, "reason");
        const error_value = try make_abort_error(rt, state, undefined_value, reason, true);
        return runtime_state.throw_value(rt, error_value);
    }
    const debounced = try make_debounced(
        rt,
        state,
        fn_value,
        wait,
        conversions.to_boolean(leading),
        conversions.to_boolean(reject_on_cancel),
        signal,
    );
    assert(object.is_callable(debounced));
    return node_shared.finish_construct(made, debounced);
}

//
// Makes one debounced function and its state: the state object holding fn, wait, the
// options and the closure variables of the JavaScript module, the debounced function and
// its helper functions holding that state in their first slots, the properties
// ObjectDefineProperties defined in the JavaScript module, and the abort listener
// registered with addAbortListener when a signal was given. The length and name of fn
// are read before any property is defined, as the descriptor object in the JavaScript
// module read them before ObjectDefineProperties ran.
//
pub fn make_debounced(
    rt: *Runtime,
    state: Value,
    fn_value: Value,
    wait: Value,
    leading: bool,
    reject_on_cancel: bool,
    signal: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(object.is_callable(fn_value));
    const held = node_shared.make_state(rt);
    set_instance_value(rt, held, "moduleState", state);
    set_instance_value(rt, held, "fn", fn_value);
    set_instance_value(rt, held, "wait", wait);
    set_instance_value(rt, held, "leading", value_of_bool(leading));
    set_instance_value(rt, held, "rejectOnCancel", value_of_bool(reject_on_cancel));
    set_instance_value(rt, held, "signal", signal);
    set_instance_value(rt, held, "args", undefined_value);
    set_instance_value(rt, held, "abortError", undefined_value);
    set_instance_value(rt, held, "pendingCalls", node_shared.make_array(rt));
    set_instance_value(rt, held, "refed", value_module.true_value);
    set_instance_value(rt, held, "timeout", undefined_value);
    const debounced = node_shared.make_plain_function(rt, debounced_body, "debounced", 0, held);
    set_instance_value(rt, held, "debounced", debounced);
    const cancel = node_shared.make_plain_function(rt, cancel_body, "cancel", 1, held);
    const flush = node_shared.make_plain_function(rt, flush_body, "flush", 0, held);
    const ref = node_shared.make_plain_function(rt, ref_body, "ref", 0, held);
    const unref = node_shared.make_plain_function(rt, unref_body, "unref", 0, held);
    const abort = node_shared.make_plain_function(rt, abort_body, "abort", 0, held);
    set_instance_value(rt, held, "abortFunction", abort);
    const on_timeout = node_shared.make_plain_function(rt, on_timeout_body, "onTimeout", 0, held);
    set_instance_value(rt, held, "onTimeoutFunction", on_timeout);
    const fn_length = try node_shared.property(rt, fn_value, "length");
    const fn_name = try node_shared.property(rt, fn_value, "name");
    node_shared.define_data(rt, debounced, "cancel", cancel, attribute.default_data);
    node_shared.define_data(rt, debounced, "flush", flush, attribute.default_data);
    node_shared.define_data(rt, debounced, "ref", ref, attribute.default_data);
    node_shared.define_data(rt, debounced, "unref", unref, attribute.default_data);
    define_getter(rt, debounced, "pending", pending_getter, held);
    define_getter(rt, debounced, "pendingCount", pending_count_getter, held);
    node_shared.define_data(rt, debounced, "length", fn_length, attribute.configurable);
    node_shared.define_data(rt, debounced, "name", fn_name, attribute.configurable);
    if (signal != undefined_value) {
        _ = try call_module_value(rt, state, "addAbortListener", &.{ signal, abort });
    }
    assert(object.is_callable(debounced));
    return debounced;
}

//
// Defines an accessor named `name` on a debounced function, not enumerable and not
// configurable, with a getter named "get" of length 0 holding the instance state in its
// first slot, as the descriptor objects in the JavaScript module defined theirs: the
// getter was a method named get, and no configurable field was given.
//
pub fn define_getter(
    rt: *Runtime,
    debounced: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    held: Value,
) void {
    assert(object.is_callable(debounced));
    assert(name.len > 0);
    assert(value_module.is_object(held));
    const getter = define.create_function(rt, body, define.key_of(rt, "get"), 0);
    define.slots_of(getter)[0] = held;
    object.define_accessor_with_attributes(
        rt,
        debounced,
        define.key_of(rt, name),
        getter,
        undefined_value,
        0,
    );
    assert(define.slots_of(getter)[0] == held);
}

//
// Rejects every pending call with `error_value`, taking the list of pending calls first
// so calls made while the rejections settle queue afresh, as rejectPending did.
//
pub fn reject_pending(rt: *Runtime, held: Value, error_value: Value) Thrown!void {
    assert(value_module.is_object(held));
    assert(error_value != value_module.exception_value);
    const calls = try instance_value(rt, held, "pendingCalls");
    set_instance_value(rt, held, "pendingCalls", node_shared.make_array(rt));
    const count = array_module.length_of(calls);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const call = array_module.dense_elements_of(calls)[index];
        try reject_call(rt, call, error_value);
    }
}

//
// Cancels the pending invocation with `error_value`: clears the timeout, drops the
// stored arguments and rejects the pending calls, doing nothing when no timeout is
// running, as cancelWithError did. The timeout is cleared before it is forgotten, so a
// clearTimeout that throws leaves the state as it was.
//
pub fn cancel_with_error(rt: *Runtime, held: Value, error_value: Value) Thrown!void {
    assert(value_module.is_object(held));
    assert(error_value != value_module.exception_value);
    const timeout = try instance_value(rt, held, "timeout");
    if (timeout == undefined_value) {
        return;
    }
    const state = try instance_value(rt, held, "moduleState");
    _ = try call_module_value(rt, state, "clearTimeout", &.{timeout});
    set_instance_value(rt, held, "timeout", undefined_value);
    set_instance_value(rt, held, "args", undefined_value);
    try reject_pending(rt, held, error_value);
}

//
// Cancels the pending invocation for a cancel call: nothing when no timeout is running,
// and otherwise a cancellation with an AbortError holding `reason` as its cause, or a
// plain AbortError when `reason` is undefined, as cancel did. The error is made only
// once a timeout is known to be running.
//
pub fn cancel_instance(rt: *Runtime, held: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(held));
    const timeout = try instance_value(rt, held, "timeout");
    if (timeout == undefined_value) {
        return;
    }
    const state = try instance_value(rt, held, "moduleState");
    const error_value = try make_abort_error_with_reason(rt, state, reason);
    assert(value_module.is_object(error_value));
    try cancel_with_error(rt, held, error_value);
}

//
// Aborts the debounced function: makes the AbortError the signal's reason gives, once,
// and keeps it for every later call, then cancels the pending invocation with it, as
// abort did. The reason is read twice when it is not undefined, once to tell and once
// for the cause, as the conditional expression in the JavaScript module read it.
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
            abort_error = try make_abort_error(rt, state, undefined_value, undefined_value, false);
        } else {
            const cause = try node_shared.property(rt, signal, "reason");
            abort_error = try make_abort_error(rt, state, undefined_value, cause, true);
        }
        set_instance_value(rt, held, "abortError", abort_error);
    }
    assert(abort_error != undefined_value);
    try cancel_with_error(rt, held, abort_error);
}

//
// The abort listener registered with addAbortListener: aborts the debounced function, as
// the abort function declaration in the JavaScript module did when the signal aborted.
//
pub fn abort_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    try abort_instance(rt, held);
    return node_shared.finish_construct(made, undefined_value);
}

//
// cancel(reason): cancels the pending invocation, rejecting its calls with an
// AbortError holding `reason` as its cause, or a plain AbortError when no reason was
// given. With no timeout running it does nothing.
//
pub fn cancel_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    try cancel_instance(rt, held, argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// ref(): keeps the timeout, and any later one, holding the program open, by calling the
// timeout's own ref method when one is running, and returns the debounced function.
//
pub fn ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    set_instance_value(rt, held, "refed", value_module.true_value);
    const timeout = try instance_value(rt, held, "timeout");
    if (timeout != undefined_value) {
        _ = try node_shared.call_method(rt, timeout, "ref", &.{});
    }
    const debounced = try instance_value(rt, held, "debounced");
    assert(object.is_callable(debounced));
    return node_shared.finish_construct(made, debounced);
}

//
// unref(): lets the timeout, and any later one, stop holding the program open, by
// calling the timeout's own unref method when one is running, and returns the debounced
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
    const debounced = try instance_value(rt, held, "debounced");
    assert(object.is_callable(debounced));
    return node_shared.finish_construct(made, debounced);
}

//
// Invokes fn with `call_args` and the debounced function as `this`, settling every call
// in `calls` with its result or with what it threw, as invoke did. When the signal has
// aborted, the debounced function is aborted and the calls reject with its AbortError
// instead, and fn is not called.
//
pub fn invoke(rt: *Runtime, held: Value, call_args: Value, calls: Value) Thrown!void {
    assert(value_module.is_object(held));
    assert(value_module.is_object(call_args));
    assert(value_module.is_object(calls));
    const signal = try instance_value(rt, held, "signal");
    if (try signal_aborted(rt, signal)) {
        try abort_instance(rt, held);
        const abort_error = try instance_value(rt, held, "abortError");
        const count = array_module.length_of(calls);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            try reject_call(rt, array_module.dense_elements_of(calls)[index], abort_error);
        }
        return;
    }
    const fn_value = try instance_value(rt, held, "fn");
    const debounced = try instance_value(rt, held, "debounced");
    var result = undefined_value;
    var thrown = undefined_value;
    var did_throw = false;
    const arguments = array_module.dense_elements_of(call_args);
    if (function.call(rt, fn_value, debounced, arguments)) |value| {
        result = value;
    } else |_| {
        thrown = promise.take_exception(rt);
        did_throw = true;
    }
    const count = array_module.length_of(calls);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const call = array_module.dense_elements_of(calls)[index];
        if (did_throw) {
            try reject_call(rt, call, thrown);
        } else {
            try resolve_call(rt, call, result);
        }
    }
}

//
// Invokes fn for the pending calls with the stored arguments, taking both first so a
// call fn makes of the debounced function queues afresh, as invokePending did. With no
// pending calls fn is not called, which is the leading edge's cooldown ending.
//
pub fn invoke_pending(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    const call_args = try instance_value(rt, held, "args");
    set_instance_value(rt, held, "args", undefined_value);
    const calls = try instance_value(rt, held, "pendingCalls");
    set_instance_value(rt, held, "pendingCalls", node_shared.make_array(rt));
    if (array_module.length_of(calls) != 0) {
        assert(value_module.is_object(call_args));
        try invoke(rt, held, call_args, calls);
    }
}

//
// The timeout callback given to setTimeout: forgets the timeout and invokes fn for the
// pending calls, as onTimeout did.
//
pub fn on_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    set_instance_value(rt, held, "timeout", undefined_value);
    try invoke_pending(rt, held);
    return node_shared.finish_construct(made, undefined_value);
}

//
// flush(): invokes fn now for the pending calls, clearing the timeout first, and does
// nothing when no call is pending, even while a leading edge cooldown is running.
//
pub fn flush_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    const calls = try instance_value(rt, held, "pendingCalls");
    if (array_module.length_of(calls) == 0) {
        return node_shared.finish_construct(made, undefined_value);
    }
    const timeout = try instance_value(rt, held, "timeout");
    const state = try instance_value(rt, held, "moduleState");
    _ = try call_module_value(rt, state, "clearTimeout", &.{timeout});
    set_instance_value(rt, held, "timeout", undefined_value);
    try invoke_pending(rt, held);
    return node_shared.finish_construct(made, undefined_value);
}

//
// The pending getter: the promise of the most recent pending call, or null when no call
// is pending.
//
pub fn pending_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const calls = try instance_value(rt, held, "pendingCalls");
    const count = array_module.length_of(calls);
    if (count == 0) {
        return value_module.null_value;
    }
    const last = array_module.dense_elements_of(calls)[count - 1];
    const call_promise = try instance_value(rt, last, "promise");
    assert(promise.is_promise(call_promise));
    return call_promise;
}

//
// The pendingCount getter: how many calls are waiting for fn to be invoked.
//
pub fn pending_count_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const calls = try instance_value(rt, held, "pendingCalls");
    const count = array_module.length_of(calls);
    assert(count <= 0xffff_ffff);
    return value_module.from_number(@floatFromInt(count));
}

//
// One call of a debounced function: gives a promise of fn's result once wait
// milliseconds have passed since the most recent call, invoking fn at once on the
// leading edge when asked and no timeout is running. A call that supersedes pending
// calls marks the most recent of them as handled and, when rejectOnCancel is set,
// rejects them with an AbortError for the superseded call, then refreshes the timeout.
// Once the signal has aborted, every call gives a promise rejected with the one
// AbortError abort made, and fn is not called again.
//
pub fn debounced_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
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
    const leading = try instance_value(rt, held, "leading");
    var timeout = try instance_value(rt, held, "timeout");
    var invoke_now = false;
    if (conversions.to_boolean(leading)) {
        if (timeout == undefined_value) {
            invoke_now = true;
        }
    }
    if (timeout != undefined_value) {
        const calls = try instance_value(rt, held, "pendingCalls");
        if (array_module.length_of(calls) != 0) {
            const last = array_module.dense_elements_of(calls)[array_module.length_of(calls) - 1];
            const last_promise = try instance_value(rt, last, "promise");
            try mark_promise_as_handled(rt, last_promise);
            const reject_on_cancel = try instance_value(rt, held, "rejectOnCancel");
            if (conversions.to_boolean(reject_on_cancel)) {
                const state = try instance_value(rt, held, "moduleState");
                const message = node_shared.text_value(rt, "The debounced call was superseded");
                const superseded = try make_abort_error(
                    rt,
                    state,
                    message,
                    undefined_value,
                    false,
                );
                try reject_pending(rt, held, superseded);
            }
        }
        _ = try node_shared.call_method(rt, timeout, "refresh", &.{});
    } else {
        const state = try instance_value(rt, held, "moduleState");
        const on_timeout = try instance_value(rt, held, "onTimeoutFunction");
        const wait = try instance_value(rt, held, "wait");
        timeout = try call_module_value(rt, state, "setTimeout", &.{ on_timeout, wait });
        set_instance_value(rt, held, "timeout", timeout);
        const refed = try instance_value(rt, held, "refed");
        if (!conversions.to_boolean(refed)) {
            _ = try node_shared.call_method(rt, timeout, "unref", &.{});
        }
    }
    if (try signal_aborted(rt, signal)) {
        try abort_instance(rt, held);
        const error_value = try instance_value(rt, held, "abortError");
        assert(error_value != undefined_value);
        return node_shared.finish_construct(made, rejected_promise(rt, error_value));
    }
    const call_record = make_call(rt);
    const call_args = array_module.create_array_from(rt, call.arguments);
    if (invoke_now) {
        const calls = array_module.create_array_from(rt, &.{call_record});
        try invoke(rt, held, call_args, calls);
    } else {
        const calls = try instance_value(rt, held, "pendingCalls");
        array_module.append(rt, calls, call_record);
        set_instance_value(rt, held, "args", call_args);
    }
    const call_promise = try instance_value(rt, call_record, "promise");
    assert(promise.is_promise(call_promise));
    return node_shared.finish_construct(made, call_promise);
}

test {
    _ = @import("node-debounce.test.zig");
}
