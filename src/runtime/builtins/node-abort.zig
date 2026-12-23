//
// Implements node:internal/globals/abort in Zig: the AbortController and AbortSignal
// globals, as node gives them. Each AbortSignal keeps its state in a WeakMap and each
// AbortController its signal in another, both only this file reaches, so a getter or
// method on another object throws node's ERR_INVALID_THIS, and only this file can make an
// AbortSignal, through a token the program cannot hold. AbortSignal.timeout's timer does
// not keep the program running, as node's does not. node-modules.zig evaluates the module
// by calling evaluate_abort here. docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = @import("../property-table.zig").attribute;
const undefined_value = value_module.undefined_value;

//
// Defines the AbortController and AbortSignal globals, writable, not enumerable and
// configurable, as node gives them, and fills the module's exports. The dependencies are
// node:internal/globals/dom-exception, node:internal/globals/event-target and
// node:internal/errors, in that order.
//
pub fn evaluate_abort(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const signal = try create_abort_signal_class(rt, state);
    node_shared.state_set(rt, state, "AbortSignal", signal);
    const controller = try create_abort_controller_class(rt, state);
    node_shared.state_set(rt, state, "AbortController", controller);
    node_shared.define_global(rt, "AbortController", controller, false);
    node_shared.define_global(rt, "AbortSignal", signal, false);
    try node_modules.set_export(rt, index, "AbortSignal", signal);
    try node_modules.set_export(rt, index, "AbortController", controller);
    assert(value_module.is_object(signal));
    assert(value_module.is_object(controller));
}

//
// Makes the shared state of the module: the WeakMaps of signal state and controller
// signals, the token that lets this file make an AbortSignal, and the DOMException,
// Event, EventTarget and error values the module took from its dependencies, and
// abort_controller.js's kTrustedEventInit, ObjectFreeze({ [kTrustEvent]: true }).
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "signals", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "controllers", try node_shared.make_weak_map(rt));
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const description = node_shared.text_value(rt, "kCreate");
    const token = try function.call(rt, symbol_constructor, undefined_value, &.{description});
    node_shared.state_set(rt, state, "kCreate", token);
    const dom_exception = try node_modules.dependency_export(rt, index, 0, "DOMException");
    node_shared.state_set(rt, state, "DOMException", dom_exception);
    const event_names = [_][]const u8{ "Event", "EventTarget" };
    for (event_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 1, name);
        node_shared.state_set(rt, state, name, value);
    }
    try set_trusted_event_init(rt, state, try node_modules.dependency_export(rt, index, 1, "kTrustEvent"));
    const error_names = [_][]const u8{
        "ERR_ILLEGAL_CONSTRUCTOR", "ERR_INVALID_ARG_TYPE",
        "ERR_INVALID_THIS",        "validateInteger",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 2, name);
        node_shared.state_set(rt, state, name, value);
    }
    assert(value_module.is_object(state));
    return state;
}

//
// Keeps kTrustedEventInit, ObjectFreeze({ [kTrustEvent]: true }), the options every abort
// event is made with, in the state.
//
pub fn set_trusted_event_init(rt: *Runtime, state: Value, trust_key: Value) Thrown!void {
    const init = object.create_plain_object(rt);
    _ = try object.create_data_property(rt, init, trust_key, value_module.true_value);
    _ = try object.set_integrity_level(rt, init, true);
    node_shared.state_set(rt, state, "kTrustedEventInit", init);
}

//
// Makes the AbortSignal class, extending EventTarget: its prototype with the enumerable
// aborted and onabort accessors, the reason getter and throwIfAborted method not
// enumerable, and its Symbol.toStringTag, and the abort, timeout and any static methods,
// as the JavaScript class defined them.
//
pub fn create_abort_signal_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const event_target = try node_shared.state_get(rt, state, "EventTarget");
    const target_prototype = try node_shared.property(rt, event_target, "prototype");
    const prototype = object.create_object(rt, target_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_abort_signal,
        "AbortSignal",
        0,
        prototype,
        event_target,
        state,
    );
    node_shared.define_accessor_on(rt, prototype, "aborted", aborted_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "reason", reason_getter, null, state, false);
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "throwIfAborted",
        throw_if_aborted,
        0,
        state,
        false,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "onabort",
        onabort_getter,
        onabort_setter,
        state,
        true,
    );
    node_shared.define_tag(rt, prototype, "AbortSignal");
    _ = node_shared.define_static_method(rt, constructor, "abort", abort_static, 0, state);
    _ = node_shared.define_static_method(rt, constructor, "timeout", timeout_static, 1, state);
    _ = node_shared.define_static_method(rt, constructor, "any", any_static, 1, state);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the AbortController class: its prototype with the enumerable signal getter and
// abort method and its Symbol.toStringTag, as the JavaScript class defined them.
//
pub fn create_abort_controller_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_abort_controller,
        "AbortController",
        0,
        prototype,
        0,
        state,
    );
    node_shared.define_accessor_on(rt, prototype, "signal", signal_getter, null, state, true);
    _ = node_shared.define_method_on(rt, prototype, "abort", controller_abort, 0, state, true);
    node_shared.define_tag(rt, prototype, "AbortController");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Returns the state object of the AbortSignal `this` is, or throws ERR_INVALID_THIS when
// `this` is no AbortSignal this module made.
//
pub fn signal_state_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    return node_shared.instance_state(rt, state, "signals", this, "AbortSignal");
}

//
// Returns the signal of the AbortController `this` is, or throws ERR_INVALID_THIS when
// `this` is no AbortController this module made.
//
pub fn controller_signal_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const held = try node_shared.instance_state(rt, state, "controllers", this, "AbortController");
    return node_shared.property(rt, held, "signal");
}

//
// Makes an AbortSignal, which only this file can do: the constructor throws node's
// ERR_ILLEGAL_CONSTRUCTOR unless its argument is the token only this file holds, as the
// JavaScript constructor did.
//
pub fn construct_abort_signal(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "AbortSignal");
    const state = node_shared.state_of(call);
    const token = try node_shared.state_get(rt, state, "kCreate");
    if (argument(call, 0) != token) {
        const constructor = try node_shared.state_get(rt, state, "ERR_ILLEGAL_CONSTRUCTOR");
        return node_shared.throw_node_error(rt, constructor, &.{});
    }
    const event_target = try node_shared.state_get(rt, state, "EventTarget");
    const made = try function.construct(rt, event_target, &.{}, call.new_target);
    const held = object.create_plain_object(rt);
    node_shared.define_data(rt, held, "aborted", value_module.false_value, attribute.default_data);
    node_shared.define_data(rt, held, "reason", undefined_value, attribute.default_data);
    node_shared.define_data(rt, held, "onabort", value_module.null_value, attribute.default_data);
    node_shared.define_data(
        rt,
        held,
        "handlerAdded",
        value_module.false_value,
        attribute.default_data,
    );
    const dependents = node_shared.make_array(rt);
    node_shared.define_data(rt, held, "dependents", dependents, attribute.default_data);
    const signals = try node_shared.state_get(rt, state, "signals");
    _ = try node_shared.call_weak_map(rt, signals, "set", &.{ made, held });
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a new AbortSignal with the token only this file holds, for AbortController and
// the static methods.
//
pub fn create_signal(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "AbortSignal");
    const token = try node_shared.state_get(rt, state, "kCreate");
    const made = try function.construct(rt, constructor, &.{token}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes an AbortController with a new signal.
//
pub fn construct_abort_controller(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "AbortController");
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "AbortController");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const held = object.create_plain_object(rt);
    const signal = try create_signal(rt, state);
    node_shared.define_data(rt, held, "signal", signal, attribute.default_data);
    const controllers = try node_shared.state_get(rt, state, "controllers");
    _ = try node_shared.call_weak_map(rt, controllers, "set", &.{ made, held });
    assert(value_module.is_object(made));
    return made;
}

//
// Aborts `signal` with `reason`, fires its "abort" event, then aborts every signal
// AbortSignal.any made from it, as the DOM's "signal abort" does. A signal already
// aborted keeps its first reason.
//
pub fn abort_signal(rt: *Runtime, state: Value, signal: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(signal));
    const held = try signal_state_of(rt, state, signal);
    const aborted = try node_shared.property(rt, held, "aborted");
    if (conversions.to_boolean(aborted)) {
        return;
    }
    try node_shared.set_property(rt, held, "aborted", value_module.true_value);
    try node_shared.set_property(rt, held, "reason", reason);
    const dependents = try node_shared.property(rt, held, "dependents");
    try node_shared.set_property(rt, held, "dependents", node_shared.make_array(rt));
    const event_constructor = try node_shared.state_get(rt, state, "Event");
    const type_text = node_shared.text_value(rt, "abort");
    const trusted_init = try node_shared.state_get(rt, state, "kTrustedEventInit");
    const event = try function.construct(rt, event_constructor, &.{ type_text, trusted_init }, event_constructor);
    _ = try node_shared.call_method(rt, signal, "dispatchEvent", &.{event});
    const length = try node_shared.array_length(rt, dependents);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const dependent = try node_shared.array_at(rt, dependents, index);
        try abort_signal(rt, state, dependent, reason);
    }
}

//
// Returns the reason an abort gives when the program gave none: a DOMException named
// AbortError with node's message.
//
pub fn default_abort_reason(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const dom_exception = try node_shared.state_get(rt, state, "DOMException");
    const message = node_shared.text_value(rt, "This operation was aborted");
    const name = node_shared.text_value(rt, "AbortError");
    const made = try node_shared.make_node_error(rt, dom_exception, &.{ message, name });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the reason argument of an abort call: the argument given, or the default
// AbortError when it is undefined, as the JavaScript default parameter gave.
//
pub fn reason_argument(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    const given = argument(call, 0);
    if (given != undefined_value) {
        return given;
    }
    return default_abort_reason(rt, state);
}

//
// Returns whether the AbortSignal `this` is has aborted.
//
pub fn aborted_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try signal_state_of(rt, state, call.this);
    return node_shared.property(rt, held, "aborted");
}

//
// Returns the reason the AbortSignal `this` is aborted with, or undefined while it has
// not aborted.
//
pub fn reason_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try signal_state_of(rt, state, call.this);
    return node_shared.property(rt, held, "reason");
}

//
// throwIfAborted(): throws the reason the AbortSignal `this` is aborted with, and
// returns undefined while it has not aborted.
//
pub fn throw_if_aborted(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try signal_state_of(rt, state, call.this);
    const aborted = try node_shared.property(rt, held, "aborted");
    if (conversions.to_boolean(aborted)) {
        const reason = try node_shared.property(rt, held, "reason");
        return runtime_state.throw_value(rt, reason);
    }
    return undefined_value;
}

//
// Returns the onabort handler of the AbortSignal `this` is, or null when none is set.
//
pub fn onabort_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try signal_state_of(rt, state, call.this);
    return node_shared.property(rt, held, "onabort");
}

//
// Sets the onabort handler of the AbortSignal `this` is: a function or an object is
// kept, anything else becomes null. The handler takes its place among the listeners when
// it is first set, as an event handler attribute does, and keeps it when it changes.
//
pub fn onabort_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try signal_state_of(rt, state, call.this);
    const handler = argument(call, 0);
    var kept = value_module.null_value;
    if (node_shared.is_function_value(rt, handler) or node_shared.has_object_type(handler)) {
        kept = handler;
    }
    try node_shared.set_property(rt, held, "onabort", kept);
    const added = try node_shared.property(rt, held, "handlerAdded");
    if (kept != value_module.null_value and !conversions.to_boolean(added)) {
        try node_shared.set_property(rt, held, "handlerAdded", value_module.true_value);
        const listener = define.create_function(
            rt,
            run_onabort,
            node_shared.text_value(rt, ""),
            1,
        );
        define.slots_of(listener)[0] = state;
        define.slots_of(listener)[1] = call.this;
        const type_text = node_shared.text_value(rt, "abort");
        _ = try node_shared.call_method(
            rt,
            call.this,
            "addEventListener",
            &.{ type_text, listener },
        );
    }
    return undefined_value;
}

//
// Runs the current onabort handler of the signal in the closure's second slot, with the
// signal as `this` and the abort event as its argument, when the handler is a function.
//
pub fn run_onabort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const signal = define.slots_of(call.callee)[1];
    assert(value_module.is_object(signal));
    const held = try signal_state_of(rt, state, signal);
    const current = try node_shared.property(rt, held, "onabort");
    if (node_shared.is_function_value(rt, current)) {
        return function.call(rt, current, signal, &.{argument(call, 0)});
    }
    return undefined_value;
}

//
// AbortSignal.abort(reason): a signal already aborted with `reason`, or the default
// AbortError when none is given.
//
pub fn abort_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const reason = try reason_argument(rt, state, call);
    const signal = try create_signal(rt, state);
    const held = try signal_state_of(rt, state, signal);
    try node_shared.set_property(rt, held, "aborted", value_module.true_value);
    try node_shared.set_property(rt, held, "reason", reason);
    assert(value_module.is_object(signal));
    return signal;
}

//
// AbortSignal.timeout(delay): a signal that aborts with a TimeoutError after `delay`
// milliseconds, on a timer that does not keep the program running. The delay is
// validated as node validates it, through node:internal/errors' validateInteger.
//
pub fn timeout_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const validate = try node_shared.state_get(rt, state, "validateInteger");
    const name = node_shared.text_value(rt, "delay");
    const lowest = value_module.from_number(0);
    const highest = value_module.from_number(4294967295);
    _ = try function.call(
        rt,
        validate,
        undefined_value,
        &.{ argument(call, 0), name, lowest, highest },
    );
    const signal = try create_signal(rt, state);
    const callback = define.create_function(
        rt,
        abort_on_timeout,
        node_shared.text_value(rt, ""),
        0,
    );
    define.slots_of(callback)[0] = state;
    define.slots_of(callback)[1] = signal;
    const set_timeout = try node_shared.read_global(rt, "setTimeout");
    const timer = try function.call(
        rt,
        set_timeout,
        undefined_value,
        &.{ callback, argument(call, 0) },
    );
    _ = try node_shared.call_method(rt, timer, "unref", &.{});
    assert(value_module.is_object(signal));
    return signal;
}

//
// Aborts the signal in the closure's second slot with a TimeoutError, when its
// AbortSignal.timeout timer fires.
//
pub fn abort_on_timeout(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const signal = define.slots_of(call.callee)[1];
    assert(value_module.is_object(signal));
    const dom_exception = try node_shared.state_get(rt, state, "DOMException");
    const message = node_shared.text_value(rt, "The operation was aborted due to timeout");
    const name = node_shared.text_value(rt, "TimeoutError");
    const reason = try node_shared.make_node_error(rt, dom_exception, &.{ message, name });
    try abort_signal(rt, state, signal, reason);
    return undefined_value;
}

//
// AbortSignal.any(sources): a signal that aborts when any of `sources` aborts, with that
// signal's reason, or already aborted when one of them has. A source that is no
// AbortSignal throws node's ERR_INVALID_ARG_TYPE with node's message.
//
pub fn any_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const sources = try collect_sources(rt, argument(call, 0));
    try check_sources(rt, state, sources);
    const signal = try create_signal(rt, state);
    const length = try node_shared.array_length(rt, sources);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const source = try node_shared.array_at(rt, sources, index);
        const held = try signal_state_of(rt, state, source);
        const aborted = try node_shared.property(rt, held, "aborted");
        if (conversions.to_boolean(aborted)) {
            const own = try signal_state_of(rt, state, signal);
            try node_shared.set_property(rt, own, "aborted", value_module.true_value);
            const reason = try node_shared.property(rt, held, "reason");
            try node_shared.set_property(rt, own, "reason", reason);
            return signal;
        }
    }
    index = 0;
    while (index < length) : (index += 1) {
        const source = try node_shared.array_at(rt, sources, index);
        const held = try signal_state_of(rt, state, source);
        const dependents = try node_shared.property(rt, held, "dependents");
        _ = try node_shared.array_push(rt, dependents, signal);
    }
    assert(value_module.is_object(signal));
    return signal;
}

//
// Collects the sources of AbortSignal.any into an array, as spreading them into one did,
// so a source that is not iterable throws as the spread threw.
//
pub fn collect_sources(rt: *Runtime, sources: Value) Thrown!Value {
    const list = node_shared.make_array(rt);
    const record = try iteration.get_iterator(rt, sources, false);
    while (true) {
        const source = try iteration.step(rt, record);
        if (source == value_module.empty_value) {
            break;
        }
        _ = try node_shared.array_push(rt, list, source);
    }
    assert(value_module.is_object(list));
    return list;
}

//
// Checks each source of AbortSignal.any is an AbortSignal this module made, throwing
// node's ERR_INVALID_ARG_TYPE with node's message for the first that is not.
//
pub fn check_sources(rt: *Runtime, state: Value, sources: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(sources));
    const signals = try node_shared.state_get(rt, state, "signals");
    const length = try node_shared.array_length(rt, sources);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const source = try node_shared.array_at(rt, sources, index);
        var known = value_module.false_value;
        if (value_module.is_object(source)) {
            known = try node_shared.call_weak_map(rt, signals, "has", &.{source});
        }
        if (!conversions.to_boolean(known)) {
            return throw_source_type_error(rt, state, source, index);
        }
    }
}

//
// Throws the ERR_INVALID_ARG_TYPE for a source of AbortSignal.any that is no AbortSignal,
// with the message the JavaScript put on the error.
//
pub fn throw_source_type_error(
    rt: *Runtime,
    state: Value,
    source: Value,
    index: u64,
) Thrown {
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const name = try index_name(rt, "signals[", index, "]");
    const kind = node_shared.text_value(rt, "AbortSignal");
    const error_value = try node_shared.make_node_error(
        rt,
        constructor,
        &.{ name, kind, source },
    );
    const tail = node_shared.text_value(rt, " is not of type AbortSignal.");
    const message = try string.concat(rt, name, tail);
    try node_shared.set_property(rt, error_value, "message", message);
    return runtime_state.throw_value(rt, error_value);
}

//
// Returns the text `head` then `index` then `tail`, for naming an element in an error
// message as a template literal named it.
//
pub fn index_name(
    rt: *Runtime,
    head: []const u8,
    index: u64,
    tail: []const u8,
) Thrown!Value {
    assert(head.len > 0);
    var buffer: [24]u8 = undefined;
    const number = std.fmt.bufPrint(&buffer, "{d}", .{index}) catch unreachable;
    const joined = try string.concat(
        rt,
        node_shared.text_value(rt, head),
        node_shared.text_value(rt, number),
    );
    const full = try string.concat(rt, joined, node_shared.text_value(rt, tail));
    assert(value_module.is_string(full));
    return full;
}

//
// Returns the signal of the AbortController `this` is.
//
pub fn signal_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return controller_signal_of(rt, state, call.this);
}

//
// abort(reason): aborts the signal of the AbortController `this` is with `reason`, or
// the default AbortError when none is given.
//
pub fn controller_abort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const reason = try reason_argument(rt, state, call);
    const signal = try controller_signal_of(rt, state, call.this);
    try abort_signal(rt, state, signal, reason);
    return undefined_value;
}

test {
    _ = @import("node-abort.test.zig");
}
