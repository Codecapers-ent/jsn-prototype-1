//
// Implements node:timers/promises in Zig: node's timers that give promises, following
// lib/timers/promises.js from v26.15.0, with the global setTimeout, setInterval and
// setImmediate that jsn's runtime gives natively. It also gives setTimeout and
// setImmediate the util.promisify.custom function node gives them, these timers.
// setInterval gives an async iterator that keeps one interval timer and hands each
// tick to the next next() call, as the async generator in the JavaScript module did.
// node-modules.zig evaluates the module by calling evaluate_timers_promises here.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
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
// Fills node:timers/promises' exports: setTimeout, setImmediate, setInterval and
// scheduler as named exports and in the default export object, in that order. The
// module's one dependency is node:internal/errors, for the error constructors and
// validators the JavaScript module imported.
//
pub fn evaluate_timers_promises(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "AbortError",          "ERR_ILLEGAL_CONSTRUCTOR", "ERR_INVALID_THIS",
        "validateAbortSignal", "validateBoolean",         "validateNumber",
        "validateObject",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    try capture_module_values(rt, state);
    const made = try create_timers_promises(rt, state);
    const names = [_][]const u8{ "setTimeout", "setImmediate", "setInterval", "scheduler" };
    for (names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        assert(value_module.is_object(value));
        node_shared.define_data(rt, made, name, value, attribute.default_data);
        try node_modules.set_export(rt, index, name, value);
    }
    try node_modules.set_export(rt, index, "default", made);
}

//
// Captures the values the JavaScript module captured when it evaluated: the global
// timer functions, the scheduler symbol and the frozen empty options object, in the
// shared state.
//
pub fn capture_module_values(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const global = runtime_state.intrinsic(rt, .global_object);
    const timers = object.create_plain_object(rt);
    const names = [_][]const u8{
        "setTimeout",    "setInterval",   "setImmediate",
        "clearTimeout",  "clearInterval", "clearImmediate",
    };
    for (names) |name| {
        const timer = try node_shared.property(rt, global, name);
        node_shared.define_data(rt, timers, name, timer, attribute.default_data);
    }
    node_shared.state_set(rt, state, "globalTimers", timers);
    const scheduler_symbol = symbol.create_symbol(rt, node_shared.text_value(rt, "kScheduler"));
    node_shared.state_set(rt, state, "kScheduler", scheduler_symbol);
    const empty = object.create_object(rt, value_module.null_value);
    const object_global = try node_shared.read_global(rt, "Object");
    const frozen = try node_shared.call_method(rt, object_global, "freeze", &.{empty});
    node_shared.state_set(rt, state, "kEmptyObject", frozen);
    assert(value_module.is_object(timers));
}

//
// Makes setTimeout, setImmediate, setInterval and the scheduler, keeps them in the
// shared state, gives the global setTimeout and setImmediate their
// util.promisify.custom getter, and returns the default export object, still empty
// for the caller to fill in export order.
//
pub fn create_timers_promises(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const set_timeout = node_shared.make_plain_function(rt, timeout_body, "setTimeout", 2, state);
    const set_immediate = node_shared.make_plain_function(
        rt,
        immediate_body,
        "setImmediate",
        1,
        state,
    );
    const set_interval = make_interval_function(rt, state);
    const scheduler = try make_scheduler(rt, state);
    node_shared.state_set(rt, state, "setTimeout", set_timeout);
    node_shared.state_set(rt, state, "setImmediate", set_immediate);
    node_shared.state_set(rt, state, "setInterval", set_interval);
    node_shared.state_set(rt, state, "scheduler", scheduler);
    try define_promisify_custom(rt, state, "setTimeout", set_timeout);
    try define_promisify_custom(rt, state, "setImmediate", set_immediate);
    const made = object.create_plain_object(rt);
    assert(value_module.is_object(made));
    return made;
}

//
// Gives the global timer named `name` a util.promisify.custom getter returning
// `custom`, enumerable and not configurable as the defineProperty call in the
// JavaScript module made it, when the timer has no such property of its own.
//
pub fn define_promisify_custom(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    custom: Value,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(custom));
    const timers = try node_shared.state_get(rt, state, "globalTimers");
    const timer = try node_shared.property(rt, timers, name);
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const key = try node_shared.call_method(
        rt,
        symbol_global,
        "for",
        &.{node_shared.text_value(rt, "nodejs.util.promisify.custom")},
    );
    const object_global = try node_shared.read_global(rt, "Object");
    const has_own = try node_shared.call_method(rt, object_global, "hasOwn", &.{ timer, key });
    if (conversions.to_boolean(has_own)) {
        return;
    }
    const getter = define.create_function(rt, promisify_custom_getter, define.key_of(rt, "get"), 0);
    define.slots_of(getter)[0] = custom;
    const descriptor = object.create_plain_object(rt);
    const enumerable = value_module.true_value;
    node_shared.define_data(rt, descriptor, "enumerable", enumerable, attribute.default_data);
    node_shared.define_data(rt, descriptor, "get", getter, attribute.default_data);
    _ = try node_shared.call_method(
        rt,
        object_global,
        "defineProperty",
        &.{ timer, key, descriptor },
    );
}

//
// The util.promisify.custom getter: the timers/promises function it was made with,
// from its first slot.
//
pub fn promisify_custom_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const custom = define.slots_of(call.callee)[0];
    assert(value_module.is_object(custom));
    return custom;
}

//
// Validates an options argument as node's validateOptions does: an object, whose
// signal, when given, is an AbortSignal and whose ref, when given, is a boolean,
// through the validators in the shared state.
//
pub fn validate_options(rt: *Runtime, state: Value, options: Value) Thrown!void {
    assert(value_module.is_object(state));
    const validate_object = try node_shared.state_get(rt, state, "validateObject");
    _ = try function.call(
        rt,
        validate_object,
        undefined_value,
        &.{ options, node_shared.text_value(rt, "options") },
    );
    const signal = try optional_property(rt, options, "signal");
    if (signal != undefined_value) {
        const validate = try node_shared.state_get(rt, state, "validateAbortSignal");
        _ = try function.call(
            rt,
            validate,
            undefined_value,
            &.{ signal, node_shared.text_value(rt, "options.signal") },
        );
    }
    const ref = try optional_property(rt, options, "ref");
    if (ref != undefined_value) {
        const validate = try node_shared.state_get(rt, state, "validateBoolean");
        _ = try function.call(
            rt,
            validate,
            undefined_value,
            &.{ ref, node_shared.text_value(rt, "options.ref") },
        );
    }
}

//
// Returns property `name` of `options`, or undefined when options is null or
// undefined, as an optional chain read does.
//
pub fn optional_property(rt: *Runtime, options: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (options == undefined_value or options == value_module.null_value) {
        return undefined_value;
    }
    return node_shared.property(rt, options, name);
}

//
// Returns the options argument a timer was given, or the frozen empty object when it
// was given none, as the default parameter in the JavaScript module did.
//
pub fn options_or_empty(rt: *Runtime, state: Value, options: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (options != undefined_value) {
        return options;
    }
    return node_shared.state_get(rt, state, "kEmptyObject");
}

//
// Makes an AbortError with the signal's reason as its cause, as node's timers reject
// with when a signal aborts. A missing signal gives an undefined cause.
//
pub fn make_abort_error(rt: *Runtime, state: Value, signal: Value) Thrown!Value {
    assert(value_module.is_object(state));
    var cause = undefined_value;
    if (conversions.to_boolean(signal)) {
        cause = try node_shared.property(rt, signal, "reason");
    }
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "cause", cause, attribute.default_data);
    const constructor = try node_shared.state_get(rt, state, "AbortError");
    const made = try function.construct(
        rt,
        constructor,
        &.{ undefined_value, options },
        constructor,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a promise rejected with `reason`, as Promise.reject does, reading the
// global Promise as the JavaScript module did.
//
pub fn rejected_promise(rt: *Runtime, reason: Value) Thrown!Value {
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try node_shared.call_method(rt, promise_global, "reject", &.{reason});
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a promise with its resolve and reject functions, as Promise.withResolvers
// does, and returns the record it gives.
//
pub fn promise_with_resolvers(rt: *Runtime) Thrown!Value {
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try node_shared.call_method(rt, promise_global, "withResolvers", &.{});
    assert(value_module.is_object(made));
    return made;
}

//
// Validates a delay argument when one was given, through validateNumber in the
// shared state, as the timers do.
//
pub fn validate_delay(rt: *Runtime, state: Value, after: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (after == undefined_value) {
        return;
    }
    const validate = try node_shared.state_get(rt, state, "validateNumber");
    _ = try function.call(
        rt,
        validate,
        undefined_value,
        &.{ after, node_shared.text_value(rt, "delay") },
    );
}

//
// Reads the signal and ref an options object carries, ref defaulting to true, as the
// destructuring in the JavaScript module did. Returns them in a state object.
//
pub fn read_signal_and_ref(rt: *Runtime, options: Value) Thrown!Value {
    const made = node_shared.make_state(rt);
    const signal = try node_shared.property(rt, options, "signal");
    var ref = try node_shared.property(rt, options, "ref");
    if (ref == undefined_value) {
        ref = value_module.true_value;
    }
    node_shared.state_set(rt, made, "signal", signal);
    node_shared.state_set(rt, made, "ref", ref);
    assert(value_module.is_object(made));
    return made;
}

//
// setTimeout(after, value, options): a promise of `value` once the delay has passed,
// rejected with an AbortError when the signal aborts first, and rejected with the
// validation error when the delay or options are wrong. The timer is unrefed when
// options.ref is false.
//
pub fn timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return timer_promise(rt, state, call, "setTimeout", "clearTimeout", true);
}

//
// setImmediate(value, options): a promise of `value` once the immediate runs,
// rejected with an AbortError when the signal aborts first, and rejected with the
// validation error when the options are wrong. The immediate is unrefed when
// options.ref is false.
//
pub fn immediate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return timer_promise(rt, state, call, "setImmediate", "clearImmediate", false);
}

//
// Runs one promise timer: validates, gives an already-rejected promise for an
// aborted signal, and otherwise starts the global timer named `timer_name` resolving
// the promise with the value, unrefing it when asked and settling it through
// when_abortable. A timeout takes its delay first; an immediate takes only the
// value. Validation errors throw here for the caller to turn into a rejection, as
// the try block in the JavaScript module did; errors after validation throw as they
// did there.
//
pub fn timer_promise(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
    timer_name: []const u8,
    clear_name: []const u8,
    is_timeout: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(timer_name.len > 0);
    assert(clear_name.len > 0);
    var after = undefined_value;
    var value = argument(call, 0);
    var options = argument(call, 1);
    if (is_timeout) {
        after = argument(call, 0);
        value = argument(call, 1);
        options = argument(call, 2);
    }
    options = try options_or_empty(rt, state, options);
    const checked = check_timer_arguments(rt, state, after, options, is_timeout);
    if (checked) |_| {} else |_| {
        return rejected_promise(rt, promise.take_exception(rt));
    }
    const read = try read_signal_and_ref(rt, options);
    const signal = try node_shared.state_get(rt, read, "signal");
    const ref = try node_shared.state_get(rt, read, "ref");
    if (conversions.to_boolean(signal)) {
        const aborted = try node_shared.property(rt, signal, "aborted");
        if (conversions.to_boolean(aborted)) {
            return rejected_promise(rt, try make_abort_error(rt, state, signal));
        }
    }
    const resolvers = try promise_with_resolvers(rt);
    const made = try node_shared.property(rt, resolvers, "promise");
    const resolve = try node_shared.property(rt, resolvers, "resolve");
    const reject = try node_shared.property(rt, resolvers, "reject");
    const timers = try node_shared.state_get(rt, state, "globalTimers");
    var timer = undefined_value;
    if (is_timeout) {
        timer = try node_shared.call_method(rt, timers, timer_name, &.{ resolve, after, value });
    } else {
        timer = try node_shared.call_method(rt, timers, timer_name, &.{ resolve, value });
    }
    if (!conversions.to_boolean(ref)) {
        _ = try node_shared.call_method(rt, timer, "unref", &.{});
    }
    return when_abortable(rt, state, timer, clear_name, signal, made, reject);
}

//
// Validates a timer's delay and options, throwing the validation error for the
// caller to reject with.
//
pub fn check_timer_arguments(
    rt: *Runtime,
    state: Value,
    after: Value,
    options: Value,
    is_timeout: bool,
) Thrown!void {
    assert(value_module.is_object(state));
    if (is_timeout) {
        try validate_delay(rt, state, after);
    }
    try validate_options(rt, state, options);
}

//
// Settles `made` once the timer runs, or rejects it with an AbortError once `signal`
// aborts first, clearing the timer with the global clear function named `clear_name`,
// the way node's cancelListenerHandler does. Without a signal the promise is given
// as it is.
//
pub fn when_abortable(
    rt: *Runtime,
    state: Value,
    timer: Value,
    clear_name: []const u8,
    signal: Value,
    made: Value,
    reject: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(clear_name.len > 0);
    if (!conversions.to_boolean(signal)) {
        return made;
    }
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "timer", timer);
    node_shared.state_set(rt, held, "clearName", node_shared.text_value(rt, clear_name));
    node_shared.state_set(rt, held, "signal", signal);
    node_shared.state_set(rt, held, "reject", reject);
    node_shared.state_set(rt, held, "fired", value_module.false_value);
    const on_cancel = make_state_function(rt, abort_timer, "oncancel", 0, held);
    node_shared.state_set(rt, held, "onCancel", on_cancel);
    _ = try node_shared.call_method(
        rt,
        signal,
        "addEventListener",
        &.{ node_shared.text_value(rt, "abort"), on_cancel },
    );
    const finish = make_state_function(rt, finish_abortable, "", 0, held);
    return node_shared.call_method(rt, made, "finally", &.{finish});
}

//
// Makes a function holding `held` in its first slot, as a closure in the JavaScript
// module held its variables.
//
pub fn make_state_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(value_module.is_object(held));
    var name_value = runtime_state.name_value(rt, .empty);
    if (name.len > 0) {
        name_value = define.key_of(rt, name);
    }
    const made = define.create_function(rt, body, name_value, length);
    define.slots_of(made)[0] = held;
    assert(define.slots_of(made)[0] == held);
    return made;
}

//
// The abort listener of a promise timer: clears the timer and rejects the promise
// with an AbortError, unless the timer already ran.
//
pub fn abort_timer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const fired = try node_shared.state_get(rt, held, "fired");
    if (conversions.to_boolean(fired)) {
        return undefined_value;
    }
    const state = try node_shared.state_get(rt, held, "moduleState");
    const timers = try node_shared.state_get(rt, state, "globalTimers");
    const timer = try node_shared.state_get(rt, held, "timer");
    const clear_name = try node_shared.state_get(rt, held, "clearName");
    for ([_][]const u8{ "clearTimeout", "clearImmediate" }) |candidate| {
        if (string.equals_latin1(rt, clear_name, candidate)) {
            _ = try node_shared.call_method(rt, timers, candidate, &.{timer});
        }
    }
    const signal = try node_shared.state_get(rt, held, "signal");
    const reject = try node_shared.state_get(rt, held, "reject");
    const error_value = try make_abort_error(rt, state, signal);
    return function.call(rt, reject, undefined_value, &.{error_value});
}

//
// The finally callback of a promise timer: marks the timer as run and takes the
// abort listener off the signal.
//
pub fn finish_abortable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    node_shared.state_set(rt, held, "fired", value_module.true_value);
    const signal = try node_shared.state_get(rt, held, "signal");
    const on_cancel = try node_shared.state_get(rt, held, "onCancel");
    _ = try node_shared.call_method(
        rt,
        signal,
        "removeEventListener",
        &.{ node_shared.text_value(rt, "abort"), on_cancel },
    );
    return undefined_value;
}

//
// Makes the setInterval function: an async generator function in name, length and
// prototype chain, whose call gives the async iterator interval_iterator makes. Its
// prototype object inherits from AsyncGenerator.prototype, as an async generator
// function's does, and holds the iterator's next, return and throw.
//
pub fn make_interval_function(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const function_prototype = runtime_state.intrinsic(rt, .async_generator_function_prototype);
    const made = function.create_native_function(
        rt,
        define.native_code(interval_body),
        define.key_of(rt, "setInterval"),
        2,
        .{ .prototype = function_prototype },
    );
    const async_generator_prototype = runtime_state.intrinsic(rt, .async_generator_prototype);
    const prototype = object.create_object(rt, async_generator_prototype);
    object.define_property_with_attributes(
        rt,
        made,
        runtime_state.name_value(rt, .prototype),
        prototype,
        attribute.writable,
    );
    define.slots_of(made)[0] = state;
    node_shared.define_kept_method(rt, prototype, "next", interval_next, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "return", interval_return, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "throw", interval_throw, 1, state, false, @src());
    node_shared.state_set(rt, state, "intervalPrototype", prototype);
    assert(value_module.is_object(made));
    return made;
}

//
// setInterval(after, value, options): an async iterator giving `value` on every
// tick, as the async generator in the JavaScript module did. Nothing runs until the
// first next() call, as a generator body waits.
//
pub fn interval_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "moduleState", state);
    node_shared.state_set(rt, held, "after", argument(call, 0));
    node_shared.state_set(rt, held, "value", argument(call, 1));
    node_shared.state_set(rt, held, "options", argument(call, 2));
    node_shared.state_set(rt, held, "started", value_module.false_value);
    node_shared.state_set(rt, held, "done", value_module.false_value);
    node_shared.state_set(rt, held, "aborted", value_module.false_value);
    node_shared.state_set(rt, held, "notYielded", value_module.from_number(0));
    node_shared.state_set(rt, held, "interval", undefined_value);
    node_shared.state_set(rt, held, "signal", undefined_value);
    node_shared.state_set(rt, held, "onCancel", undefined_value);
    node_shared.state_set(rt, held, "queue", node_shared.make_array(rt));
    const prototype = try node_shared.state_get(rt, state, "intervalPrototype");
    const iterator = object.create_object(rt, prototype);
    const iterators = try interval_iterators(rt, state);
    _ = try node_shared.call_weak_map(rt, iterators, "set", &.{ iterator, held });
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// Returns the WeakMap holding each interval iterator's state, making it on first
// use and keeping it in the shared state.
//
pub fn interval_iterators(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const held = node_shared.state_get(rt, state, "intervalIterators") catch undefined_value;
    if (value_module.is_object(held)) {
        return held;
    }
    const made = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "intervalIterators", made);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the state of the interval iterator `this`, or throws the TypeError
// AsyncGenerator.prototype.next throws for an incompatible receiver when `this` is
// not one of this module's iterators.
//
pub fn interval_state(rt: *Runtime, state: Value, this: Value, method: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    assert(method.len > 0);
    if (value_module.is_object(this)) {
        const iterators = try interval_iterators(rt, state);
        const held = try node_shared.call_weak_map(rt, iterators, "get", &.{this});
        if (value_module.is_object(held)) {
            return held;
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Method [AsyncGenerator].prototype.");
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " called on incompatible receiver ");
    errors.append_string(rt, &message, try conversions.to_string(rt, this));
    return errors.throw_built(rt, .type_error, &message);
}

//
// The interval iterator's next(): a promise of the next tick's value, starting the
// interval on the first call. Requests queue in order, as an async generator queues
// them.
//
pub fn interval_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try interval_state(rt, state, call.this, "next");
    return queue_interval_request(rt, held, "next", argument(call, 0));
}

//
// The interval iterator's return(value): finishes the iterator, clearing the
// interval, and gives a promise of { value, done: true } once earlier requests have
// settled, as an async generator's return does.
//
pub fn interval_return(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try interval_state(rt, state, call.this, "return");
    return queue_interval_request(rt, held, "return", argument(call, 0));
}

//
// The interval iterator's throw(error): finishes the iterator, clearing the
// interval, and gives a promise rejected with the error once earlier requests have
// settled, as an async generator's throw does.
//
pub fn interval_throw(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try interval_state(rt, state, call.this, "throw");
    return queue_interval_request(rt, held, "throw", argument(call, 0));
}

//
// Queues one next, return or throw request on an interval iterator and gives its
// promise, then serves the queue as far as it can go.
//
pub fn queue_interval_request(
    rt: *Runtime,
    held: Value,
    kind: []const u8,
    value: Value,
) Thrown!Value {
    assert(value_module.is_object(held));
    assert(kind.len > 0);
    const resolvers = try promise_with_resolvers(rt);
    const request = node_shared.make_state(rt);
    node_shared.state_set(rt, request, "kind", node_shared.text_value(rt, kind));
    node_shared.state_set(rt, request, "value", value);
    const resolve = try node_shared.property(rt, resolvers, "resolve");
    const reject = try node_shared.property(rt, resolvers, "reject");
    node_shared.state_set(rt, request, "resolve", resolve);
    node_shared.state_set(rt, request, "reject", reject);
    const queue = try node_shared.state_get(rt, held, "queue");
    _ = try node_shared.array_push(rt, queue, request);
    try serve_interval_queue(rt, held);
    return node_shared.property(rt, resolvers, "promise");
}

//
// Serves queued interval requests in order while they can settle: starting the
// interval for the first, giving ticks that have arrived, and finishing on return,
// throw, abort or a start error. A next request with no tick yet waits at the head
// of the queue for the interval or the abort listener.
//
pub fn serve_interval_queue(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    while (true) {
        const queue = try node_shared.state_get(rt, held, "queue");
        if (try node_shared.array_length(rt, queue) == 0) {
            return;
        }
        const request = try node_shared.array_at(rt, queue, 0);
        const kind = try node_shared.state_get(rt, request, "kind");
        const done = try node_shared.state_get(rt, held, "done");
        if (conversions.to_boolean(done)) {
            _ = try node_shared.array_remove_at(rt, queue, 0);
            try settle_finished_request(rt, request);
            continue;
        }
        const started = try node_shared.state_get(rt, held, "started");
        if (!conversions.to_boolean(started)) {
            if (string.equals_latin1(rt, kind, "return")) {
                _ = try node_shared.array_remove_at(rt, queue, 0);
                node_shared.state_set(rt, held, "done", value_module.true_value);
                try settle_finished_request(rt, request);
                continue;
            }
            if (string.equals_latin1(rt, kind, "throw")) {
                _ = try node_shared.array_remove_at(rt, queue, 0);
                node_shared.state_set(rt, held, "done", value_module.true_value);
                try settle_finished_request(rt, request);
                continue;
            }
            start_interval(rt, held) catch {
                const reason = promise.take_exception(rt);
                _ = try node_shared.array_remove_at(rt, queue, 0);
                try finish_interval(rt, held);
                try reject_request(rt, request, reason);
                continue;
            };
            continue;
        }
        if (string.equals_latin1(rt, kind, "next")) {
            const aborted = try node_shared.state_get(rt, held, "aborted");
            if (conversions.to_boolean(aborted)) {
                _ = try node_shared.array_remove_at(rt, queue, 0);
                const state = try node_shared.state_get(rt, held, "moduleState");
                const signal = try node_shared.state_get(rt, held, "signal");
                const reason = try make_abort_error(rt, state, signal);
                try finish_interval(rt, held);
                try reject_request(rt, request, reason);
                continue;
            }
            const not_yielded = try interval_count(rt, held);
            if (not_yielded == 0) {
                return;
            }
            _ = try node_shared.array_remove_at(rt, queue, 0);
            node_shared.state_set(
                rt,
                held,
                "notYielded",
                value_module.from_number(@floatFromInt(not_yielded - 1)),
            );
            const value = try node_shared.state_get(rt, held, "value");
            try resolve_request(rt, request, value, false);
            continue;
        }
        _ = try node_shared.array_remove_at(rt, queue, 0);
        try finish_interval(rt, held);
        try settle_finished_request(rt, request);
    }
}

//
// Settles a request on a finished interval iterator: next gives done, return gives
// its value done, and throw rejects with its error, as an async generator does once
// it has finished.
//
pub fn settle_finished_request(rt: *Runtime, request: Value) Thrown!void {
    assert(value_module.is_object(request));
    const kind = try node_shared.state_get(rt, request, "kind");
    const value = try node_shared.state_get(rt, request, "value");
    if (string.equals_latin1(rt, kind, "throw")) {
        return reject_request(rt, request, value);
    }
    if (string.equals_latin1(rt, kind, "return")) {
        return resolve_request(rt, request, value, true);
    }
    return resolve_request(rt, request, undefined_value, true);
}

//
// Resolves a queued request's promise with an iterator result of `value` and
// `done`.
//
pub fn resolve_request(rt: *Runtime, request: Value, value: Value, done: bool) Thrown!void {
    assert(value_module.is_object(request));
    const result = object.create_plain_object(rt);
    node_shared.define_data(rt, result, "value", value, attribute.default_data);
    var done_value = value_module.false_value;
    if (done) {
        done_value = value_module.true_value;
    }
    node_shared.define_data(rt, result, "done", done_value, attribute.default_data);
    const resolve = try node_shared.state_get(rt, request, "resolve");
    _ = try function.call(rt, resolve, undefined_value, &.{result});
}

//
// Rejects a queued request's promise with `reason`.
//
pub fn reject_request(rt: *Runtime, request: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(request));
    const reject = try node_shared.state_get(rt, request, "reject");
    _ = try function.call(rt, reject, undefined_value, &.{reason});
}

//
// Returns how many interval ticks have arrived and not yet been given out.
//
pub fn interval_count(rt: *Runtime, held: Value) Thrown!i64 {
    assert(value_module.is_object(held));
    const count = try node_shared.state_get(rt, held, "notYielded");
    const number = try conversions.to_number(rt, count);
    assert(number >= 0);
    return @intFromFloat(number);
}

//
// Starts an interval iterator on its first next(): validates the delay and options,
// throws an AbortError for an aborted signal, starts the global interval counting
// ticks, unrefs it when asked, and listens for the signal aborting, as the async
// generator body in the JavaScript module did. Errors throw for the caller to
// reject the request with, after the finally cleanup there.
//
pub fn start_interval(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    const state = try node_shared.state_get(rt, held, "moduleState");
    const after = try node_shared.state_get(rt, held, "after");
    var options = try node_shared.state_get(rt, held, "options");
    options = try options_or_empty(rt, state, options);
    node_shared.state_set(rt, held, "options", options);
    try validate_delay(rt, state, after);
    try validate_options(rt, state, options);
    const read = try read_signal_and_ref(rt, options);
    const signal = try node_shared.state_get(rt, read, "signal");
    const ref = try node_shared.state_get(rt, read, "ref");
    node_shared.state_set(rt, held, "signal", signal);
    if (conversions.to_boolean(signal)) {
        const aborted = try node_shared.property(rt, signal, "aborted");
        if (conversions.to_boolean(aborted)) {
            const reason = try make_abort_error(rt, state, signal);
            return runtime_state.throw_value(rt, reason);
        }
    }
    node_shared.state_set(rt, held, "started", value_module.true_value);
    const tick = make_state_function(rt, interval_tick, "", 0, held);
    const timers = try node_shared.state_get(rt, state, "globalTimers");
    const interval = try node_shared.call_method(rt, timers, "setInterval", &.{ tick, after });
    node_shared.state_set(rt, held, "interval", interval);
    if (!conversions.to_boolean(ref)) {
        _ = try node_shared.call_method(rt, interval, "unref", &.{});
    }
    if (conversions.to_boolean(signal)) {
        const on_cancel = make_state_function(rt, interval_abort, "onCancel", 0, held);
        node_shared.state_set(rt, held, "onCancel", on_cancel);
        const once = object.create_plain_object(rt);
        node_shared.define_data(rt, once, "once", value_module.true_value, attribute.default_data);
        _ = try node_shared.call_method(
            rt,
            signal,
            "addEventListener",
            &.{ node_shared.text_value(rt, "abort"), on_cancel, once },
        );
    }
}

//
// One interval tick: counts it and serves the queue, giving it to a waiting next()
// call when there is one.
//
pub fn interval_tick(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    const count = try interval_count(rt, held);
    node_shared.state_set(
        rt,
        held,
        "notYielded",
        value_module.from_number(@floatFromInt(count + 1)),
    );
    try serve_interval_queue(rt, held);
    return undefined_value;
}

//
// The abort listener of an interval iterator: clears the interval and serves the
// queue, rejecting a waiting next() call with an AbortError.
//
pub fn interval_abort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    node_shared.state_set(rt, held, "aborted", value_module.true_value);
    const state = try node_shared.state_get(rt, held, "moduleState");
    const timers = try node_shared.state_get(rt, state, "globalTimers");
    const interval = try node_shared.state_get(rt, held, "interval");
    _ = try node_shared.call_method(rt, timers, "clearInterval", &.{interval});
    try serve_interval_queue(rt, held);
    return undefined_value;
}

//
// Finishes an interval iterator: marks it done, clears the interval and takes the
// abort listener off the signal, as the finally block in the JavaScript module did.
//
pub fn finish_interval(rt: *Runtime, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    node_shared.state_set(rt, held, "done", value_module.true_value);
    const state = try node_shared.state_get(rt, held, "moduleState");
    const timers = try node_shared.state_get(rt, state, "globalTimers");
    const interval = try node_shared.state_get(rt, held, "interval");
    _ = try node_shared.call_method(rt, timers, "clearInterval", &.{interval});
    const signal = try node_shared.state_get(rt, held, "signal");
    if (conversions.to_boolean(signal)) {
        const on_cancel = try node_shared.state_get(rt, held, "onCancel");
        _ = try node_shared.call_method(
            rt,
            signal,
            "removeEventListener",
            &.{ node_shared.text_value(rt, "abort"), on_cancel },
        );
    }
}

//
// Makes the Scheduler class and its one instance, the scheduler object, holding the
// module's symbol as the Reflect.construct call in the JavaScript module gave it.
//
pub fn make_scheduler(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        scheduler_constructor,
        "Scheduler",
        0,
        prototype,
        0,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "yield", scheduler_yield, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "wait", scheduler_wait, 2, state, false, @src());
    const scheduler = object.create_object(rt, prototype);
    const key = try node_shared.state_get(rt, state, "kScheduler");
    try object.set_property(rt, scheduler, key, value_module.true_value);
    node_shared.state_set(rt, state, "Scheduler", constructor);
    assert(value_module.is_object(scheduler));
    return scheduler;
}

//
// The Scheduler constructor, which throws ERR_ILLEGAL_CONSTRUCTOR, as node's does:
// the scheduler object is the only instance.
//
pub fn scheduler_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Scheduler");
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "ERR_ILLEGAL_CONSTRUCTOR");
    return node_shared.throw_node_error(rt, constructor, &.{});
}

//
// Checks `this` is the scheduler object, throwing ERR_INVALID_THIS for Scheduler
// when it does not hold the module's symbol, as the methods in the JavaScript module
// did.
//
pub fn require_scheduler(rt: *Runtime, state: Value, this: Value) Thrown!void {
    assert(value_module.is_object(state));
    var held = undefined_value;
    if (this != undefined_value and this != value_module.null_value) {
        const key = try node_shared.state_get(rt, state, "kScheduler");
        held = try object.get_property(rt, this, key);
    }
    if (!conversions.to_boolean(held)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_THIS");
        return node_shared.throw_node_error(
            rt,
            constructor,
            &.{node_shared.text_value(rt, "Scheduler")},
        );
    }
}

//
// Scheduler.prototype.yield(): a promise settling on the next immediate, as
// setImmediate() with no value gives.
//
pub fn scheduler_yield(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try require_scheduler(rt, state, call.this);
    const set_immediate = try node_shared.state_get(rt, state, "setImmediate");
    return function.call(rt, set_immediate, undefined_value, &.{});
}

//
// Scheduler.prototype.wait(delay, options): a promise settling after the delay, as
// setTimeout(delay, undefined, options) gives.
//
pub fn scheduler_wait(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try require_scheduler(rt, state, call.this);
    const set_timeout = try node_shared.state_get(rt, state, "setTimeout");
    return function.call(
        rt,
        set_timeout,
        undefined_value,
        &.{ argument(call, 0), undefined_value, argument(call, 1) },
    );
}

test {
    _ = @import("node-timers-promises.test.zig");
}
