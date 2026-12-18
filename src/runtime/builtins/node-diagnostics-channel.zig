//
// Implements node:diagnostics_channel in Zig: node's Channel, BoundedChannel and
// tracing channels, following lib/diagnostics_channel.js from Node v26.15.0 function
// by function. A channel starts inactive, with Channel.prototype, and gains the
// ActiveChannel prototype when its first subscriber or bound store arrives, as node's
// markActive does; it returns to Channel.prototype when the last one leaves.
// node-modules.zig evaluates the module by calling evaluate_diagnostics_channel here.
// docs/diagnostics-channel.md explains the module and where it departs from node.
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
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// Fills node:diagnostics_channel's exports in node's module.exports order, with the
// same values in the default export object. The dependencies, in the order the module
// table lists them, are node:internal/errors and node:internal/globals/process, which
// are the imports the JavaScript module had for its error constructor, its validator
// and the process global it schedules uncaught errors and warnings on.
//
pub fn evaluate_diagnostics_channel(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = try make_module_state(rt, index);
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    const names = [_][]const u8{
        "channel", "hasSubscribers", "subscribe", "tracingChannel",
        "unsubscribe", "boundedChannel", "Channel", "BoundedChannel",
    };
    const bodies = [_]define.NativeBody{
        channel_function, has_subscribers_function, subscribe_function,
        tracing_channel_function, unsubscribe_function, bounded_channel_function,
    };
    const lengths = [_]u32{ 1, 1, 2, 1, 2, 1 };
    inline for (names[0..6], bodies, lengths) |name, body, length| {
        const value = node_shared.make_plain_function(rt, body, name, length, state);
        assert(value_module.is_object(value));
        node_shared.define_data(rt, made, name, value, attribute.default_data);
        try node_modules.set_export(rt, index, name, value);
    }
    for (names[6..]) |name| {
        const value = try node_shared.state_get(rt, state, name);
        assert(value_module.is_object(value));
        node_shared.define_data(rt, made, name, value, attribute.default_data);
        try node_modules.set_export(rt, index, name, value);
    }
    try node_modules.set_export(rt, index, "default", made);
    assert(value_module.is_object(made));
}

//
// Makes the shared state the module's functions keep: the channels map, the error
// constructor and validator from node:internal/errors, the process object, and the
// Channel, ActiveChannel, BoundedChannel and TracingChannel classes. Node keeps its
// channels in a WeakRefMap, so a channel with no subscriber can be collected; the map
// here holds channels strongly, which docs/diagnostics-channel.md records.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const node_modules = @import("node-modules.zig");
    const state = node_shared.make_state(rt);
    const error_constructor = try node_modules.dependency_export(
        rt,
        index,
        0,
        "ERR_INVALID_ARG_TYPE",
    );
    node_shared.state_set(rt, state, "ERR_INVALID_ARG_TYPE", error_constructor);
    const validate_function = try node_modules.dependency_export(rt, index, 0, "validateFunction");
    node_shared.state_set(rt, state, "validateFunction", validate_function);
    const process = try node_modules.dependency_export(rt, index, 1, "default");
    node_shared.state_set(rt, state, "process", process);
    const channels = try node_shared.make_map(rt);
    node_shared.state_set(rt, state, "channels", channels);
    const empty_object = object.create_object(rt, value_module.null_value);
    node_shared.state_set(rt, state, "kEmptyObject", empty_object);
    const channel_class = try make_channel_class(rt, state);
    node_shared.state_set(rt, state, "Channel", channel_class);
    const active_prototype = make_active_prototype(rt, state);
    node_shared.state_set(rt, state, "ActiveChannelPrototype", active_prototype);
    const bounded_class = try make_bounded_channel_class(rt, state);
    node_shared.state_set(rt, state, "BoundedChannel", bounded_class);
    const tracing_class = try make_tracing_channel_class(rt, state);
    node_shared.state_set(rt, state, "TracingChannel", tracing_class);
    assert(value_module.is_object(channel_class));
    assert(value_module.is_object(tracing_class));
    return state;
}

//
// Makes the Channel class with node's prototype methods in node's order, and the
// static Symbol.hasInstance that accepts both the inactive and active prototypes.
//
pub fn make_channel_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_channel,
        "Channel",
        1,
        prototype,
        0,
        state,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "subscribe", channel_subscribe, 1, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "unsubscribe", channel_unsubscribe, 0, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "bindStore", channel_bind_store, 2, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "unbindStore", channel_unbind_store, 0, state, false,
    );
    node_shared.define_accessor_on(
        rt, prototype, "hasSubscribers", channel_has_subscribers, null, state, false,
    );
    _ = node_shared.define_method_on(rt, prototype, "publish", channel_publish, 0, state, false);
    _ = node_shared.define_method_on(
        rt, prototype, "runStores", channel_run_stores, 3, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "withStoreScope", channel_with_store_scope, 0, state, false,
    );
    const has_instance = node_shared.make_plain_function(
        rt,
        channel_has_instance,
        "[Symbol.hasInstance]",
        1,
        state,
    );
    const symbol_key = runtime_state.well_known_symbol(rt, .has_instance);
    const descriptor = object.data_descriptor(
        has_instance,
        attribute.writable | attribute.configurable,
    );
    try object.define_property_or_throw(rt, constructor, symbol_key, &descriptor);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the ActiveChannel prototype, with node's methods in node's order and a
// constructor property naming a function called ActiveChannel, as the class node's
// markActive switches a channel to has.
//
pub fn make_active_prototype(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.make_plain_function(
        rt,
        active_channel_constructor,
        "ActiveChannel",
        0,
        state,
    );
    node_shared.define_data(
        rt,
        prototype,
        "constructor",
        constructor,
        attribute.writable | attribute.configurable,
    );
    _ = node_shared.define_method_on(rt, prototype, "subscribe", active_subscribe, 1, state, false);
    _ = node_shared.define_method_on(
        rt, prototype, "unsubscribe", active_unsubscribe, 1, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "bindStore", active_bind_store, 2, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "unbindStore", active_unbind_store, 1, state, false,
    );
    node_shared.define_accessor_on(
        rt, prototype, "hasSubscribers", active_has_subscribers, null, state, false,
    );
    _ = node_shared.define_method_on(rt, prototype, "publish", active_publish, 1, state, false);
    _ = node_shared.define_method_on(
        rt, prototype, "withStoreScope", active_with_store_scope, 1, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "runStores", active_run_stores, 3, state, false,
    );
    assert(value_module.is_object(prototype));
    return prototype;
}

//
// Makes the BoundedChannel class with node's prototype members in node's order.
//
pub fn make_bounded_channel_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_bounded_channel,
        "BoundedChannel",
        1,
        prototype,
        0,
        state,
    );
    node_shared.define_accessor_on(
        rt, prototype, "hasSubscribers", bounded_has_subscribers, null, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "subscribe", bounded_subscribe, 1, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "unsubscribe", bounded_unsubscribe, 1, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "withScope", bounded_with_scope, 0, state, false,
    );
    _ = node_shared.define_method_on(rt, prototype, "run", bounded_run, 3, state, false);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the TracingChannel class, which node does not export, with node's prototype
// members in node's order. Its instances keep the two bounded windows in a WeakMap.
//
pub fn make_tracing_channel_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const windows = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "tracingWindows", windows);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_tracing_channel,
        "TracingChannel",
        1,
        prototype,
        0,
        state,
    );
    node_shared.define_accessor_on(rt, prototype, "start", tracing_start, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "end", tracing_end, null, state, false);
    node_shared.define_accessor_on(
        rt, prototype, "asyncStart", tracing_async_start, null, state, false,
    );
    node_shared.define_accessor_on(
        rt, prototype, "asyncEnd", tracing_async_end, null, state, false,
    );
    node_shared.define_accessor_on(
        rt, prototype, "hasSubscribers", tracing_has_subscribers, null, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "subscribe", tracing_subscribe, 1, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "unsubscribe", tracing_unsubscribe, 1, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "traceSync", tracing_trace_sync, 1, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "tracePromise", tracing_trace_promise, 1, state, false,
    );
    _ = node_shared.define_method_on(
        rt, prototype, "traceCallback", tracing_trace_callback, 1, state, false,
    );
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Throws ERR_INVALID_ARG_TYPE for `name`, the types node lists in `types` and the
// received `value`, as node's channel and channelFromMap do.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    types: []const []const u8,
    value: Value,
) Thrown {
    assert(name.len > 0);
    assert(types.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const type_list = node_shared.make_array(rt);
    for (types) |type_name| {
        _ = try node_shared.array_push(rt, type_list, node_shared.text_value(rt, type_name));
    }
    const name_value = node_shared.text_value(rt, name);
    return node_shared.throw_node_error(rt, constructor, &.{ name_value, type_list, value });
}

//
// Returns whether `value` is a string or a symbol, the two channel name types.
//
pub fn is_channel_name(value: Value) bool {
    if (value_module.is_string(value)) {
        return true;
    }
    return value_module.is_symbol(value);
}

//
// Returns the channel registered under `name`, or undefined when the map holds none,
// as WeakRefMap.get does for a collected or absent channel.
//
pub fn registered_channel(rt: *Runtime, state: Value, name: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const channels = try node_shared.state_get(rt, state, "channels");
    const found = try node_shared.call_map(rt, channels, "get", &.{name});
    assert(found != value_module.empty_value);
    return found;
}

//
// Makes a Channel instance with `name`, registers it in the channels map and returns
// it, as node's Channel constructor does, with _subscribers, _stores, name and _index
// in that order.
//
pub fn make_channel(rt: *Runtime, state: Value, name: Value, prototype: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(prototype));
    const made = object.create_object(rt, prototype);
    node_shared.define_data(rt, made, "_subscribers", undefined_value, attribute.default_data);
    node_shared.define_data(rt, made, "_stores", undefined_value, attribute.default_data);
    node_shared.define_data(rt, made, "name", name, attribute.default_data);
    node_shared.define_data(rt, made, "_index", undefined_value, attribute.default_data);
    const channels = try node_shared.state_get(rt, state, "channels");
    _ = try node_shared.call_map(rt, channels, "set", &.{ name, made });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the channel for `name`, making and registering one when none exists, and
// throwing ERR_INVALID_ARG_TYPE when `name` is neither string nor symbol, in node's
// order: the map first, then the type check.
//
pub fn channel_for_name(rt: *Runtime, state: Value, name: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const existing = try registered_channel(rt, state, name);
    if (existing != undefined_value) {
        assert(value_module.is_object(existing));
        return existing;
    }
    if (!is_channel_name(name)) {
        return throw_invalid_arg_type(rt, state, "channel", &.{ "string", "symbol" }, name);
    }
    const channel_class = try node_shared.state_get(rt, state, "Channel");
    const prototype = try node_shared.property(rt, channel_class, "prototype");
    return make_channel(rt, state, name, prototype);
}

//
// Switches `channel` to the active prototype with an empty subscriber list and store
// map, as node's markActive does. Node also notifies its native channel binding,
// which jsn has no counterpart for, because no native code publishes to channels.
//
pub fn mark_active(rt: *Runtime, state: Value, channel: Value) Thrown!void {
    assert(value_module.is_object(channel));
    const prototype = try node_shared.state_get(rt, state, "ActiveChannelPrototype");
    _ = try object.set_prototype_of(rt, channel, prototype);
    try node_shared.set_property(rt, channel, "_subscribers", node_shared.make_array(rt));
    const stores = try node_shared.make_map(rt);
    try node_shared.set_property(rt, channel, "_stores", stores);
    assert(try object.get_prototype_of(rt, channel) == prototype);
}

//
// Switches `channel` back to Channel.prototype when it holds no subscriber and no
// bound store, as node's maybeMarkInactive does.
//
pub fn maybe_mark_inactive(rt: *Runtime, state: Value, channel: Value) Thrown!void {
    assert(value_module.is_object(channel));
    const subscribers = try node_shared.property(rt, channel, "_subscribers");
    const stores = try node_shared.property(rt, channel, "_stores");
    const subscriber_count = try node_shared.array_length(rt, subscribers);
    const store_count_value = try node_shared.property(rt, stores, "size");
    const store_count = value_module.to_number_unchecked(store_count_value);
    if (subscriber_count != 0) {
        return;
    }
    if (store_count != 0) {
        return;
    }
    const channel_class = try node_shared.state_get(rt, state, "Channel");
    const prototype = try node_shared.property(rt, channel_class, "prototype");
    _ = try object.set_prototype_of(rt, channel, prototype);
    try node_shared.set_property(rt, channel, "_subscribers", undefined_value);
    try node_shared.set_property(rt, channel, "_stores", undefined_value);
    assert(try object.get_prototype_of(rt, channel) == prototype);
}

//
// Validates `subscription` with node's validateFunction, throwing its
// ERR_INVALID_ARG_TYPE when it is not a function.
//
pub fn validate_subscription(rt: *Runtime, state: Value, subscription: Value) Thrown!void {
    assert(value_module.is_object(state));
    const validate = try node_shared.state_get(rt, state, "validateFunction");
    const name = node_shared.text_value(rt, "subscription");
    _ = try function.call(rt, validate, undefined_value, &.{ subscription, name });
    assert(node_shared.is_function_value(rt, subscription));
}

//
// Queues `error_value` as an uncaught exception on the next tick, as node's publish
// does through triggerUncaughtException: a closure throwing it runs from
// process.nextTick, so an uncaughtException listener receives it and a program with
// no listener ends with node's report.
//
pub fn queue_uncaught(rt: *Runtime, state: Value, error_value: Value) Thrown!void {
    assert(value_module.is_object(state));
    const process = try node_shared.state_get(rt, state, "process");
    const next_tick = try node_shared.property(rt, process, "nextTick");
    const closure = node_shared.make_plain_function(rt, throw_captured, "", 0, state);
    define.slots_of(closure)[1] = error_value;
    _ = try function.call(rt, next_tick, process, &.{closure});
    assert(define.slots_of(closure)[1] == error_value);
}

//
// Throws the error queue_uncaught captured in the closure's second slot.
//
pub fn throw_captured(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const captured = define.slots_of(call.callee)[1];
    assert(captured != value_module.empty_value);
    return runtime_state.throw_value(rt, captured);
}

//
// Publishes `data` to every subscriber of an active channel with the channel's name,
// queueing a subscriber's error as uncaught and continuing, as ActiveChannel.publish
// does. The list is read once, so a subscriber removing another mid-publish follows
// node's copy-on-write list.
//
pub fn publish_active(rt: *Runtime, state: Value, channel: Value, data: Value) Thrown!void {
    assert(value_module.is_object(channel));
    const subscribers = try node_shared.property(rt, channel, "_subscribers");
    if (subscribers == undefined_value) {
        return;
    }
    const name = try node_shared.property(rt, channel, "name");
    const count = try node_shared.array_length(rt, subscribers);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const on_message = try node_shared.array_at(rt, subscribers, index);
        _ = function.call(rt, on_message, undefined_value, &.{ data, name }) catch {
            const thrown = promise.take_exception(rt);
            try queue_uncaught(rt, state, thrown);
        };
    }
    assert(index == count);
}

//
// Disposes every scope in `stack`, last first, aggregating errors as node's
// disposeStoreScopes does, and throws the aggregate or the single error.
//
pub fn dispose_store_scopes(
    rt: *Runtime,
    stack: Value,
    earlier: Value,
    has_earlier: bool,
) Thrown!void {
    assert(value_module.is_object(stack));
    var error_value = earlier;
    var has_error = has_earlier;
    const count = try node_shared.array_length(rt, stack);
    var index = count;
    while (index > 0) {
        index -= 1;
        const scope = try node_shared.array_at(rt, stack, index);
        dispose_value(rt, scope) catch {
            const thrown = promise.take_exception(rt);
            if (has_error) {
                error_value = try aggregate_two_errors(rt, thrown, error_value);
            } else {
                error_value = thrown;
            }
            has_error = true;
        };
    }
    if (has_error) {
        return runtime_state.throw_value(rt, error_value);
    }
    assert(!has_error);
}

//
// Calls Symbol.dispose on `scope` with `scope` as this, as node's scope disposal does.
//
pub fn dispose_value(rt: *Runtime, scope: Value) Thrown!void {
    assert(value_module.is_object(scope));
    const key = runtime_state.well_known_symbol(rt, .dispose);
    const method = try object.get_property(rt, scope, key);
    _ = try function.call(rt, method, scope, &.{});
    assert(method != value_module.empty_value);
}

//
// Makes an AggregateError holding `first` and `second`, as node's aggregateTwoErrors
// does for two disposal errors.
//
pub fn aggregate_two_errors(rt: *Runtime, first: Value, second: Value) Thrown!Value {
    assert(first != value_module.empty_value);
    assert(second != value_module.empty_value);
    const constructor = runtime_state.intrinsic(rt, .aggregate_error_constructor);
    const list = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, list, first);
    _ = try node_shared.array_push(rt, list, second);
    const made = try function.construct(rt, constructor, &.{list}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Enters every bound store of an active channel with `data`, transformed where a
// transform was bound, publishes `data`, and returns the scope object whose
// Symbol.dispose leaves the stores, as node's RunStoresScope does. A transform error
// queues uncaught and that store is skipped; a withScope error disposes the scopes
// already entered and throws.
//
pub fn make_run_stores_scope(
    rt: *Runtime,
    state: Value,
    channel: Value,
    data: Value,
) Thrown!Value {
    assert(value_module.is_object(channel));
    const stack = node_shared.make_array(rt);
    const stores = try node_shared.property(rt, channel, "_stores");
    if (stores != undefined_value) {
        const entries = try node_shared.call_map(rt, stores, "entries", &.{});
        while (true) {
            const step = try node_shared.call_method(rt, entries, "next", &.{});
            const done = try node_shared.property(rt, step, "done");
            if (done == value_module.true_value) {
                break;
            }
            const entry = try node_shared.property(rt, step, "value");
            const store = try node_shared.array_at(rt, entry, 0);
            const transform = try node_shared.array_at(rt, entry, 1);
            var context = data;
            if (transform != undefined_value) {
                context = function.call(rt, transform, undefined_value, &.{data}) catch {
                    const thrown = promise.take_exception(rt);
                    try queue_uncaught(rt, state, thrown);
                    continue;
                };
            }
            const scope = node_shared.call_method(rt, store, "withScope", &.{context}) catch {
                const thrown = promise.take_exception(rt);
                try dispose_store_scopes(rt, stack, thrown, true);
                unreachable;
            };
            _ = try node_shared.array_push(rt, stack, scope);
        }
    }
    try publish_active(rt, state, channel, data);
    const made = object.create_plain_object(rt);
    const dispose = node_shared.make_plain_function(rt, run_stores_scope_dispose, "", 0, state);
    define.slots_of(dispose)[1] = stack;
    const key = runtime_state.well_known_symbol(rt, .dispose);
    const descriptor = object.data_descriptor(
        dispose,
        attribute.writable | attribute.configurable,
    );
    try object.define_property_or_throw(rt, made, key, &descriptor);
    assert(value_module.is_object(made));
    return made;
}

//
// Disposes a run-stores scope once, as RunStoresScope's Symbol.dispose does: the
// stack is cleared before disposal, so a second call does nothing.
//
pub fn run_stores_scope_dispose(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const stack = define.slots_of(call.callee)[1];
    if (stack == undefined_value) {
        return undefined_value;
    }
    define.slots_of(call.callee)[1] = undefined_value;
    try dispose_store_scopes(rt, stack, undefined_value, false);
    assert(define.slots_of(call.callee)[1] == undefined_value);
    return undefined_value;
}

//
// Returns a no-op disposable, as an inactive channel's withStoreScope does.
//
pub fn make_noop_scope(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    const dispose = node_shared.make_plain_function(rt, noop_dispose, "", 0, state);
    const key = runtime_state.well_known_symbol(rt, .dispose);
    const descriptor = object.data_descriptor(
        dispose,
        attribute.writable | attribute.configurable,
    );
    try object.define_property_or_throw(rt, made, key, &descriptor);
    assert(value_module.is_object(made));
    return made;
}

//
// Does nothing, as the inactive scope's Symbol.dispose does.
//
pub fn noop_dispose(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    return undefined_value;
}

//
// Applies `fn` with `this_arg` and the arguments from `first` on, as Reflect.apply
// does in node's runStores and trace functions.
//
pub fn apply_from(
    rt: *Runtime,
    call: *const define.NativeCall,
    fn_value: Value,
    this_arg: Value,
    first: usize,
) Thrown!Value {
    assert(first <= call.arguments.len or first == 3);
    var rest: []const Value = &.{};
    if (first < call.arguments.len) {
        rest = call.arguments[first..];
    }
    const result = try function.call(rt, fn_value, this_arg, rest);
    assert(result != value_module.empty_value);
    return result;
}

//
// Constructs a Channel with the given name and registers it, as node's Channel
// constructor does, honouring new.target's prototype. Calling without new throws the
// class constructor TypeError.
//
pub fn construct_channel(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "Channel");
    const channel_class = try node_shared.state_get(rt, state, "Channel");
    const fallback = try node_shared.property(rt, channel_class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = try make_channel(rt, state, argument(call, 0), prototype);
    assert(value_module.is_object(made));
    return made;
}

//
// The ActiveChannel constructor function on the active prototype, which node never
// constructs through; it returns undefined as an empty class constructor body does
// when called, and the object a plain function makes when constructed.
//
pub fn active_channel_constructor(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    assert(made != value_module.empty_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Channel's Symbol.hasInstance: true when the instance's prototype is Channel's or
// ActiveChannel's, as node's static method checks. Reading the prototype of a
// primitive throws, as Object.getPrototypeOf does in node.
//
pub fn channel_has_instance(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const instance = argument(call, 0);
    const prototype = try object.get_prototype_of(rt, instance);
    const channel_class = try node_shared.state_get(rt, state, "Channel");
    const channel_prototype = try node_shared.property(rt, channel_class, "prototype");
    if (prototype == channel_prototype) {
        return value_module.true_value;
    }
    const active_prototype = try node_shared.state_get(rt, state, "ActiveChannelPrototype");
    if (prototype == active_prototype) {
        return value_module.true_value;
    }
    assert(prototype != channel_prototype);
    return value_module.false_value;
}

//
// Returns whether `value` is a Channel, by the Symbol.hasInstance check node's
// assertChannel uses.
//
pub fn is_channel(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(state));
    if (value == undefined_value or value == value_module.null_value) {
        return errors.throw_type_error(rt, "Cannot convert undefined or null to object");
    }
    if (!value_module.is_object(value)) {
        return false;
    }
    const prototype = try object.get_prototype_of(rt, value);
    const channel_class = try node_shared.state_get(rt, state, "Channel");
    const channel_prototype = try node_shared.property(rt, channel_class, "prototype");
    if (prototype == channel_prototype) {
        return true;
    }
    const active_prototype = try node_shared.state_get(rt, state, "ActiveChannelPrototype");
    return prototype == active_prototype;
}

//
// Inactive Channel.subscribe: validates, marks active, then subscribes as the active
// channel does.
//
pub fn channel_subscribe(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try validate_subscription(rt, state, argument(call, 0));
    try mark_active(rt, state, call.this);
    return active_subscribe(rt, call);
}

//
// Inactive Channel.unsubscribe: returns false, as node does.
//
pub fn channel_unsubscribe(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    return value_module.false_value;
}

//
// Inactive Channel.bindStore: marks active, then binds as the active channel does.
//
pub fn channel_bind_store(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try mark_active(rt, state, call.this);
    return active_bind_store(rt, call);
}

//
// Inactive Channel.unbindStore: returns false, as node does.
//
pub fn channel_unbind_store(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    return value_module.false_value;
}

//
// Inactive Channel.hasSubscribers: false.
//
pub fn channel_has_subscribers(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    return value_module.false_value;
}

//
// Inactive Channel.publish: does nothing, whatever the data.
//
pub fn channel_publish(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    return undefined_value;
}

//
// Inactive Channel.runStores: applies fn with thisArg and the rest, publishing
// nothing, as node does.
//
pub fn channel_run_stores(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return apply_from(rt, call, argument(call, 1), argument(call, 2), 3);
}

//
// Inactive Channel.withStoreScope: returns a no-op disposable.
//
pub fn channel_with_store_scope(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(call.callee));
    return make_noop_scope(rt, state);
}

//
// ActiveChannel.subscribe: validates, copies the subscriber list and appends, as
// node does, so a publish in progress keeps its list.
//
pub fn active_subscribe(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const subscription = argument(call, 0);
    try validate_subscription(rt, state, subscription);
    const subscribers = try node_shared.property(rt, call.this, "_subscribers");
    const copy = try node_shared.array_copy(rt, subscribers);
    _ = try node_shared.array_push(rt, copy, subscription);
    try node_shared.set_property(rt, call.this, "_subscribers", copy);
    assert(try node_shared.array_length(rt, copy) > 0);
    return undefined_value;
}

//
// ActiveChannel.unsubscribe: removes the first matching subscription and returns
// true, or returns false when none matches, marking inactive when the last leaves.
//
pub fn active_unsubscribe(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const subscription = argument(call, 0);
    const subscribers = try node_shared.property(rt, call.this, "_subscribers");
    const count = try node_shared.array_length(rt, subscribers);
    var index: u64 = 0;
    var found: ?u64 = null;
    while (index < count) : (index += 1) {
        const held = try node_shared.array_at(rt, subscribers, index);
        if (held == subscription) {
            found = index;
            break;
        }
    }
    if (found == null) {
        return value_module.false_value;
    }
    const copy = try node_shared.array_copy(rt, subscribers);
    _ = try node_shared.array_remove_at(rt, copy, found.?);
    try node_shared.set_property(rt, call.this, "_subscribers", copy);
    try maybe_mark_inactive(rt, state, call.this);
    assert(found.? < count);
    return value_module.true_value;
}

//
// ActiveChannel.bindStore: binds `store` to the optional transform, replacing any
// transform already bound, as node does.
//
pub fn active_bind_store(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const stores = try node_shared.property(rt, call.this, "_stores");
    _ = try node_shared.call_map(rt, stores, "set", &.{ argument(call, 0), argument(call, 1) });
    assert(value_module.is_object(stores));
    return undefined_value;
}

//
// ActiveChannel.unbindStore: removes the store and returns true, or returns false
// when it was not bound, marking inactive when nothing remains.
//
pub fn active_unbind_store(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stores = try node_shared.property(rt, call.this, "_stores");
    const held = try node_shared.call_map(rt, stores, "has", &.{argument(call, 0)});
    if (held != value_module.true_value) {
        return value_module.false_value;
    }
    _ = try node_shared.call_map(rt, stores, "delete", &.{argument(call, 0)});
    try maybe_mark_inactive(rt, state, call.this);
    assert(held == value_module.true_value);
    return value_module.true_value;
}

//
// ActiveChannel.hasSubscribers: true, whether subscribers or only stores remain, as
// node gives it.
//
pub fn active_has_subscribers(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = rt;
    assert(value_module.is_object(call.callee));
    return value_module.true_value;
}

//
// ActiveChannel.publish: sends data and the channel name to every subscriber.
//
pub fn active_publish(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try publish_active(rt, state, call.this, argument(call, 0));
    assert(value_module.is_object(call.this));
    return undefined_value;
}

//
// ActiveChannel.withStoreScope: enters the bound stores, publishes, and returns the
// disposable scope.
//
pub fn active_with_store_scope(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return make_run_stores_scope(rt, state, call.this, argument(call, 0));
}

//
// ActiveChannel.runStores: enters the stores and publishes through a scope, applies
// fn, and disposes the scope even when fn throws, as node does.
//
pub fn active_run_stores(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const scope = try make_run_stores_scope(rt, state, call.this, argument(call, 0));
    const result = apply_from(rt, call, argument(call, 1), argument(call, 2), 3) catch {
        const thrown = promise.take_exception(rt);
        dispose_value(rt, scope) catch {
            const dispose_thrown = promise.take_exception(rt);
            return runtime_state.throw_value(rt, dispose_thrown);
        };
        return runtime_state.throw_value(rt, thrown);
    };
    try dispose_value(rt, scope);
    assert(result != value_module.empty_value);
    return result;
}

//
// channel(name): returns the registered channel or makes one.
//
pub fn channel_function(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return channel_for_name(rt, state, argument(call, 0));
}

//
// subscribe(name, subscription): subscribes to the named channel.
//
pub fn subscribe_function(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const channel = try channel_for_name(rt, state, argument(call, 0));
    return node_shared.call_method(rt, channel, "subscribe", &.{argument(call, 1)});
}

//
// unsubscribe(name, subscription): unsubscribes from the named channel, making it
// first when none exists, as node does.
//
pub fn unsubscribe_function(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const channel = try channel_for_name(rt, state, argument(call, 0));
    return node_shared.call_method(rt, channel, "unsubscribe", &.{argument(call, 1)});
}

//
// hasSubscribers(name): false when no channel is registered, else its hasSubscribers,
// for a name of any type, as node gives it.
//
pub fn has_subscribers_function(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const channel = try registered_channel(rt, state, argument(call, 0));
    if (channel == undefined_value) {
        return value_module.false_value;
    }
    assert(value_module.is_object(channel));
    return node_shared.property(rt, channel, "hasSubscribers");
}

//
// Throws ERR_INVALID_ARG_TYPE naming `name` when `value` is not a Channel, as node's
// assertChannel does. A primitive value throws from the prototype read first, as
// node's Symbol.hasInstance does.
//
pub fn assert_channel(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    const held = try is_channel(rt, state, value);
    if (!held) {
        return throw_invalid_arg_type(rt, state, name, &.{"Channel"}, value);
    }
    assert(held);
}

//
// Returns the channel for one event of a bounded or tracing channel: from the name
// when a string is given, from the object's property when an object is given, and
// ERR_INVALID_ARG_TYPE otherwise, as node's channelFromMap does. A function value is
// neither, as typeof checks it in node.
//
pub fn channel_from_map(
    rt: *Runtime,
    state: Value,
    name_or_channels: Value,
    name: []const u8,
    class_name: []const u8,
) Thrown!Value {
    assert(name.len > 0);
    assert(class_name.len > 0);
    if (value_module.is_string(name_or_channels)) {
        const text = string.units_of(rt, name_or_channels);
        assert(text.latin1 != null or text.utf16 != null);
        const full = try tracing_channel_name(rt, name_or_channels, name);
        return channel_for_name(rt, state, full);
    }
    if (node_shared.has_object_type(name_or_channels)) {
        const channel = try node_shared.property(rt, name_or_channels, name);
        var buffer: [64]u8 = undefined;
        const label = std.fmt.bufPrint(&buffer, "nameOrChannels.{s}", .{name}) catch unreachable;
        try assert_channel(rt, state, channel, label);
        assert(value_module.is_object(channel));
        return channel;
    }
    return throw_invalid_arg_type(
        rt,
        state,
        "nameOrChannels",
        &.{ "string", "object", class_name },
        name_or_channels,
    );
}

//
// Returns the tracing channel name `tracing:<name>:<event>` as a string value.
//
pub fn tracing_channel_name(rt: *Runtime, name: Value, event: []const u8) Thrown!Value {
    assert(value_module.is_string(name));
    assert(event.len > 0);
    const prefix = node_shared.text_value(rt, "tracing:");
    const joined = try string.concat(rt, prefix, name);
    const suffix = try string.concat(rt, joined, node_shared.text_value(rt, ":"));
    const full = try string.concat(rt, suffix, node_shared.text_value(rt, event));
    assert(value_module.is_string(full));
    return full;
}

//
// Constructs a BoundedChannel: start and end channels defined as non-writable,
// non-enumerable, non-configurable properties, as node defines them.
//
pub fn construct_bounded_channel(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "BoundedChannel");
    const bounded_class = try node_shared.state_get(rt, state, "BoundedChannel");
    const fallback = try node_shared.property(rt, bounded_class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const events = [_][]const u8{ "start", "end" };
    for (events) |event| {
        const channel = try channel_from_map(
            rt,
            state,
            argument(call, 0),
            event,
            "BoundedChannel",
        );
        node_shared.define_data(rt, made, event, channel, 0);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// boundedChannel(nameOrChannels): constructs a BoundedChannel.
//
pub fn bounded_channel_function(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const bounded_class = try node_shared.state_get(rt, state, "BoundedChannel");
    return function.construct(rt, bounded_class, &.{argument(call, 0)}, bounded_class);
}

//
// BoundedChannel.hasSubscribers: whether start or end has subscribers.
//
pub fn bounded_has_subscribers(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const start = try node_shared.property(rt, call.this, "start");
    if (start != undefined_value and start != value_module.null_value) {
        const held = try node_shared.property(rt, start, "hasSubscribers");
        if (conversions.to_boolean(held)) {
            return held;
        }
    }
    const end = try node_shared.property(rt, call.this, "end");
    if (end == undefined_value or end == value_module.null_value) {
        return undefined_value;
    }
    return node_shared.property(rt, end, "hasSubscribers");
}

//
// BoundedChannel.subscribe(handlers): subscribes each handler given, start then end,
// skipping absent ones, as node does. Reading a handler of a null handlers throws,
// as node throws.
//
pub fn bounded_subscribe(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const handlers = argument(call, 0);
    const events = [_][]const u8{ "start", "end" };
    for (events) |event| {
        const handler = try node_shared.property(rt, handlers, event);
        if (!conversions.to_boolean(handler)) {
            continue;
        }
        const channel = try node_shared.property(rt, call.this, event);
        if (channel == undefined_value or channel == value_module.null_value) {
            continue;
        }
        _ = try node_shared.call_method(rt, channel, "subscribe", &.{handler});
    }
    return undefined_value;
}

//
// BoundedChannel.unsubscribe(handlers): unsubscribes each handler given and returns
// whether every one was removed, as node does.
//
pub fn bounded_unsubscribe(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const handlers = argument(call, 0);
    var done = true;
    const events = [_][]const u8{ "start", "end" };
    for (events) |event| {
        const handler = try node_shared.property(rt, handlers, event);
        if (!conversions.to_boolean(handler)) {
            continue;
        }
        const channel = try node_shared.property(rt, call.this, event);
        if (channel == undefined_value or channel == value_module.null_value) {
            done = false;
            continue;
        }
        const removed = try node_shared.call_method(rt, channel, "unsubscribe", &.{handler});
        if (!conversions.to_boolean(removed)) {
            done = false;
        }
    }
    if (done) {
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// BoundedChannel.withScope(context): returns the scope that publishes start now and
// end on disposal, or a scope that does nothing when there are no subscribers. The
// default context is node's shared empty object.
//
pub fn bounded_with_scope(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var context = argument(call, 0);
    if (context == undefined_value) {
        context = try node_shared.state_get(rt, state, "kEmptyObject");
    }
    return make_bounded_scope(rt, state, call.this, context);
}

//
// Makes a bounded scope for `bounded` and `context`: when the bounded channel has
// subscribers, the start channel's stores are entered and start is published, and
// disposal publishes end and leaves the stores, as node's BoundedChannelScope does.
//
pub fn make_bounded_scope(
    rt: *Runtime,
    state: Value,
    bounded: Value,
    context: Value,
) Thrown!Value {
    assert(value_module.is_object(bounded));
    const made = object.create_plain_object(rt);
    const dispose = node_shared.make_plain_function(rt, bounded_scope_dispose, "", 0, state);
    define.slots_of(dispose)[1] = undefined_value;
    define.slots_of(dispose)[2] = undefined_value;
    const key = runtime_state.well_known_symbol(rt, .dispose);
    const descriptor = object.data_descriptor(
        dispose,
        attribute.writable | attribute.configurable,
    );
    try object.define_property_or_throw(rt, made, key, &descriptor);
    const has = try node_shared.property(rt, bounded, "hasSubscribers");
    if (!conversions.to_boolean(has)) {
        return made;
    }
    const start = try node_shared.property(rt, bounded, "start");
    const end = try node_shared.property(rt, bounded, "end");
    const scope = try make_run_stores_scope(rt, state, start, context);
    define.slots_of(dispose)[1] = scope;
    const held = object.create_plain_object(rt);
    node_shared.define_data(rt, held, "end", end, attribute.default_data);
    node_shared.define_data(rt, held, "context", context, attribute.default_data);
    define.slots_of(dispose)[2] = held;
    assert(value_module.is_object(made));
    return made;
}

//
// Disposes a bounded scope: publishes end with the context, then disposes the start
// scope, once, as node's BoundedChannelScope does.
//
pub fn bounded_scope_dispose(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const scope = define.slots_of(call.callee)[1];
    if (scope == undefined_value) {
        return undefined_value;
    }
    const held = define.slots_of(call.callee)[2];
    define.slots_of(call.callee)[1] = undefined_value;
    const end = try node_shared.property(rt, held, "end");
    const context = try node_shared.property(rt, held, "context");
    _ = try node_shared.call_method(rt, end, "publish", &.{context});
    try dispose_value(rt, scope);
    assert(define.slots_of(call.callee)[1] == undefined_value);
    return undefined_value;
}

//
// BoundedChannel.run(context, fn, thisArg, ...args): runs fn inside the scope and
// disposes it even when fn throws. A null or undefined context becomes a new object,
// as node gives it.
//
pub fn bounded_run(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var context = argument(call, 0);
    if (context == undefined_value or context == value_module.null_value) {
        context = object.create_plain_object(rt);
    }
    const scope = try make_bounded_scope(rt, state, call.this, context);
    const result = apply_from(rt, call, argument(call, 1), argument(call, 2), 3) catch {
        const thrown = promise.take_exception(rt);
        dispose_value(rt, scope) catch {
            const dispose_thrown = promise.take_exception(rt);
            return runtime_state.throw_value(rt, dispose_thrown);
        };
        return runtime_state.throw_value(rt, thrown);
    };
    try dispose_value(rt, scope);
    assert(result != value_module.empty_value);
    return result;
}

//
// Constructs a TracingChannel from a name or an object of channels, as node does: a
// call window for start and end, a continuation window for asyncStart and asyncEnd,
// and the error channel defined as a non-writable, non-enumerable, non-configurable
// property. A value that is neither string nor object reaches channelFromMap for the
// error channel and throws there, as node throws; null reads its start property and
// throws, as node throws.
//
pub fn construct_tracing_channel(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "TracingChannel");
    const tracing_class = try node_shared.state_get(rt, state, "TracingChannel");
    const fallback = try node_shared.property(rt, tracing_class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const given = argument(call, 0);
    var call_window: Value = undefined;
    var continuation_window: Value = undefined;
    const bounded_class = try node_shared.state_get(rt, state, "BoundedChannel");
    if (value_module.is_string(given)) {
        call_window = try function.construct(rt, bounded_class, &.{given}, bounded_class);
        const channels = object.create_plain_object(rt);
        const async_start = try channel_for_name(
            rt,
            state,
            try tracing_channel_name(rt, given, "asyncStart"),
        );
        const async_end = try channel_for_name(
            rt,
            state,
            try tracing_channel_name(rt, given, "asyncEnd"),
        );
        node_shared.define_data(rt, channels, "start", async_start, attribute.default_data);
        node_shared.define_data(rt, channels, "end", async_end, attribute.default_data);
        continuation_window = try function.construct(
            rt,
            bounded_class,
            &.{channels},
            bounded_class,
        );
    } else if (node_shared.has_object_type(given) or given == value_module.null_value) {
        const call_channels = object.create_plain_object(rt);
        node_shared.define_data(
            rt,
            call_channels,
            "start",
            try node_shared.property(rt, given, "start"),
            attribute.default_data,
        );
        node_shared.define_data(
            rt,
            call_channels,
            "end",
            try node_shared.property(rt, given, "end"),
            attribute.default_data,
        );
        call_window = try function.construct(rt, bounded_class, &.{call_channels}, bounded_class);
        const continuation_channels = object.create_plain_object(rt);
        node_shared.define_data(
            rt,
            continuation_channels,
            "start",
            try node_shared.property(rt, given, "asyncStart"),
            attribute.default_data,
        );
        node_shared.define_data(
            rt,
            continuation_channels,
            "end",
            try node_shared.property(rt, given, "asyncEnd"),
            attribute.default_data,
        );
        continuation_window = try function.construct(
            rt,
            bounded_class,
            &.{continuation_channels},
            bounded_class,
        );
    } else {
        call_window = undefined_value;
        continuation_window = undefined_value;
    }
    const error_channel = try channel_from_map(rt, state, given, "error", "TracingChannel");
    node_shared.define_data(rt, made, "error", error_channel, 0);
    const windows = try node_shared.state_get(rt, state, "tracingWindows");
    const held = object.create_plain_object(rt);
    node_shared.define_data(rt, held, "callWindow", call_window, attribute.default_data);
    node_shared.define_data(
        rt,
        held,
        "continuationWindow",
        continuation_window,
        attribute.default_data,
    );
    _ = try node_shared.call_weak_map(rt, windows, "set", &.{ made, held });
    assert(value_module.is_object(made));
    return made;
}

//
// tracingChannel(nameOrChannels): constructs a TracingChannel.
//
pub fn tracing_channel_function(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const tracing_class = try node_shared.state_get(rt, state, "TracingChannel");
    return function.construct(rt, tracing_class, &.{argument(call, 0)}, tracing_class);
}

//
// Returns the windows object of the TracingChannel `this`, or throws the TypeError a
// private field read throws in node when `this` is not one.
//
pub fn tracing_windows_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(this)) {
        return errors.throw_type_error(
            rt,
            "Cannot read private member #callWindow from an object whose class did not declare it",
        );
    }
    const windows = try node_shared.state_get(rt, state, "tracingWindows");
    const held = try node_shared.call_weak_map(rt, windows, "get", &.{this});
    if (held == undefined_value) {
        return errors.throw_type_error(
            rt,
            "Cannot read private member #callWindow from an object whose class did not declare it",
        );
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Returns one channel of a tracing window, for the start, end, asyncStart and
// asyncEnd getters.
//
pub fn tracing_window_channel(
    rt: *Runtime,
    state: Value,
    this: Value,
    window_name: []const u8,
    event: []const u8,
) Thrown!Value {
    assert(window_name.len > 0);
    assert(event.len > 0);
    const held = try tracing_windows_of(rt, state, this);
    const window = try node_shared.property(rt, held, window_name);
    return node_shared.property(rt, window, event);
}

//
// TracingChannel.start: the call window's start channel.
//
pub fn tracing_start(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return tracing_window_channel(rt, state, call.this, "callWindow", "start");
}

//
// TracingChannel.end: the call window's end channel.
//
pub fn tracing_end(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return tracing_window_channel(rt, state, call.this, "callWindow", "end");
}

//
// TracingChannel.asyncStart: the continuation window's start channel.
//
pub fn tracing_async_start(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return tracing_window_channel(rt, state, call.this, "continuationWindow", "start");
}

//
// TracingChannel.asyncEnd: the continuation window's end channel.
//
pub fn tracing_async_end(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return tracing_window_channel(rt, state, call.this, "continuationWindow", "end");
}

//
// TracingChannel.hasSubscribers: whether either window or the error channel has
// subscribers.
//
pub fn tracing_has_subscribers(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try tracing_windows_of(rt, state, call.this);
    const call_window = try node_shared.property(rt, held, "callWindow");
    const call_has = try node_shared.property(rt, call_window, "hasSubscribers");
    if (conversions.to_boolean(call_has)) {
        return call_has;
    }
    const continuation = try node_shared.property(rt, held, "continuationWindow");
    const continuation_has = try node_shared.property(rt, continuation, "hasSubscribers");
    if (conversions.to_boolean(continuation_has)) {
        return continuation_has;
    }
    const error_channel = try node_shared.property(rt, call.this, "error");
    if (error_channel == undefined_value or error_channel == value_module.null_value) {
        return undefined_value;
    }
    return node_shared.property(rt, error_channel, "hasSubscribers");
}

//
// Returns whether the TracingChannel `this` has subscribers, for the trace
// functions' fast path.
//
pub fn tracing_has_subscribers_bool(rt: *Runtime, call: *const define.NativeCall) Thrown!bool {
    const held = try tracing_has_subscribers(rt, call);
    assert(held != value_module.empty_value);
    return conversions.to_boolean(held);
}

//
// TracingChannel.subscribe(handlers): subscribes start and end to the call window,
// asyncStart and asyncEnd to the continuation window, and error to the error
// channel, each only when given, as node does.
//
pub fn tracing_subscribe(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try tracing_windows_of(rt, state, call.this);
    const handlers = argument(call, 0);
    const start = try node_shared.property(rt, handlers, "start");
    const end = try node_shared.property(rt, handlers, "end");
    if (conversions.to_boolean(start) or conversions.to_boolean(end)) {
        const window = try node_shared.property(rt, held, "callWindow");
        const given = object.create_plain_object(rt);
        node_shared.define_data(rt, given, "start", start, attribute.default_data);
        node_shared.define_data(rt, given, "end", end, attribute.default_data);
        _ = try node_shared.call_method(rt, window, "subscribe", &.{given});
    }
    const async_start = try node_shared.property(rt, handlers, "asyncStart");
    const async_end = try node_shared.property(rt, handlers, "asyncEnd");
    if (conversions.to_boolean(async_start) or conversions.to_boolean(async_end)) {
        const window = try node_shared.property(rt, held, "continuationWindow");
        const given = object.create_plain_object(rt);
        node_shared.define_data(rt, given, "start", async_start, attribute.default_data);
        node_shared.define_data(rt, given, "end", async_end, attribute.default_data);
        _ = try node_shared.call_method(rt, window, "subscribe", &.{given});
    }
    const error_handler = try node_shared.property(rt, handlers, "error");
    if (conversions.to_boolean(error_handler)) {
        const error_channel = try node_shared.property(rt, call.this, "error");
        _ = try node_shared.call_method(rt, error_channel, "subscribe", &.{error_handler});
    }
    return undefined_value;
}

//
// TracingChannel.unsubscribe(handlers): unsubscribes as subscribe subscribed and
// returns whether every handler given was removed.
//
pub fn tracing_unsubscribe(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try tracing_windows_of(rt, state, call.this);
    const handlers = argument(call, 0);
    var done = true;
    const start = try node_shared.property(rt, handlers, "start");
    const end = try node_shared.property(rt, handlers, "end");
    if (conversions.to_boolean(start) or conversions.to_boolean(end)) {
        const window = try node_shared.property(rt, held, "callWindow");
        const given = object.create_plain_object(rt);
        node_shared.define_data(rt, given, "start", start, attribute.default_data);
        node_shared.define_data(rt, given, "end", end, attribute.default_data);
        const removed = try node_shared.call_method(rt, window, "unsubscribe", &.{given});
        if (!conversions.to_boolean(removed)) {
            done = false;
        }
    }
    const async_start = try node_shared.property(rt, handlers, "asyncStart");
    const async_end = try node_shared.property(rt, handlers, "asyncEnd");
    if (conversions.to_boolean(async_start) or conversions.to_boolean(async_end)) {
        const window = try node_shared.property(rt, held, "continuationWindow");
        const given = object.create_plain_object(rt);
        node_shared.define_data(rt, given, "start", async_start, attribute.default_data);
        node_shared.define_data(rt, given, "end", async_end, attribute.default_data);
        const removed = try node_shared.call_method(rt, window, "unsubscribe", &.{given});
        if (!conversions.to_boolean(removed)) {
            done = false;
        }
    }
    const error_handler = try node_shared.property(rt, handlers, "error");
    if (conversions.to_boolean(error_handler)) {
        const error_channel = try node_shared.property(rt, call.this, "error");
        const removed = try node_shared.call_method(
            rt,
            error_channel,
            "unsubscribe",
            &.{error_handler},
        );
        if (!conversions.to_boolean(removed)) {
            done = false;
        }
    }
    if (done) {
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// Returns the context for a trace call: the given one, or a new null-prototype
// object when none was given, as node makes it.
//
pub fn trace_context(rt: *Runtime, given: Value) Value {
    if (given != undefined_value) {
        assert(given != value_module.empty_value);
        return given;
    }
    const made = object.create_object(rt, value_module.null_value);
    assert(value_module.is_object(made));
    return made;
}

//
// Publishes `context` to the error channel of `this` after setting its error, as the
// trace functions do.
//
pub fn publish_trace_error(
    rt: *Runtime,
    this: Value,
    context: Value,
    error_value: Value,
) Thrown!void {
    assert(value_module.is_object(this));
    try node_shared.set_property(rt, context, "error", error_value);
    const error_channel = try node_shared.property(rt, this, "error");
    _ = try node_shared.call_method(rt, error_channel, "publish", &.{context});
    assert(error_value != value_module.empty_value);
}

//
// TracingChannel.traceSync(fn, context, thisArg, ...args): applies fn directly when
// there are no subscribers; otherwise publishes start, sets context.result or
// context.error with an error publish, and publishes end, as node does.
//
pub fn tracing_trace_sync(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (!try tracing_has_subscribers_bool(rt, call)) {
        return apply_from(rt, call, argument(call, 0), argument(call, 2), 3);
    }
    const context = trace_context(rt, argument(call, 1));
    const held = try tracing_windows_of(rt, state, call.this);
    const window = try node_shared.property(rt, held, "callWindow");
    const scope = try make_bounded_scope(rt, state, window, context);
    const result = apply_from(rt, call, argument(call, 0), argument(call, 2), 3) catch {
        const thrown = promise.take_exception(rt);
        publish_trace_error(rt, call.this, context, thrown) catch {
            const publish_thrown = promise.take_exception(rt);
            dispose_value(rt, scope) catch {};
            return runtime_state.throw_value(rt, publish_thrown);
        };
        dispose_value(rt, scope) catch {
            const dispose_thrown = promise.take_exception(rt);
            return runtime_state.throw_value(rt, dispose_thrown);
        };
        return runtime_state.throw_value(rt, thrown);
    };
    try node_shared.set_property(rt, context, "result", result);
    try dispose_value(rt, scope);
    assert(result != value_module.empty_value);
    return result;
}

//
// Emits node's warning that tracePromise received a function returning a
// non-thenable, naming the function or <anonymous>.
//
pub fn emit_non_thenable_warning(rt: *Runtime, state: Value, fn_value: Value) Thrown!void {
    assert(value_module.is_object(state));
    var name = node_shared.text_value(rt, "<anonymous>");
    if (value_module.is_object(fn_value)) {
        const given = try node_shared.property(rt, fn_value, "name");
        if (conversions.to_boolean(given)) {
            name = try node_shared.to_string_value(rt, given);
        }
    }
    const prefix = node_shared.text_value(
        rt,
        "tracePromise was called with the function '",
    );
    const joined = try string.concat(rt, prefix, name);
    const message = try string.concat(
        rt,
        joined,
        node_shared.text_value(rt, "', which returned a non-thenable."),
    );
    const process = try node_shared.state_get(rt, state, "process");
    _ = try node_shared.call_method(rt, process, "emitWarning", &.{message});
    assert(value_module.is_string(message));
}

//
// Returns whether `value` has a callable then property, as node's thenable check
// reads it. A null or undefined value is not thenable.
//
pub fn is_thenable(rt: *Runtime, value: Value) Thrown!bool {
    if (value == undefined_value or value == value_module.null_value) {
        return false;
    }
    const then = try node_shared.property(rt, value, "then");
    assert(then != value_module.empty_value);
    return node_shared.is_function_value(rt, then);
}

//
// TracingChannel.tracePromise(fn, context, thisArg, ...args): as node does, warning
// on a non-thenable result, publishing start and end around the call, error on
// rejection or a synchronous throw, and asyncStart and asyncEnd around the
// continuation. A native promise gets a new promise from then; another thenable is
// returned as it came.
//
pub fn tracing_trace_promise(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const fn_value = argument(call, 0);
    if (!try tracing_has_subscribers_bool(rt, call)) {
        const result = try apply_from(rt, call, fn_value, argument(call, 2), 3);
        if (!try is_thenable(rt, result)) {
            try emit_non_thenable_warning(rt, state, fn_value);
        }
        return result;
    }
    const context = trace_context(rt, argument(call, 1));
    const held = try tracing_windows_of(rt, state, call.this);
    const window = try node_shared.property(rt, held, "callWindow");
    const continuation = try node_shared.property(rt, held, "continuationWindow");
    const scope = try make_bounded_scope(rt, state, window, context);
    const result = apply_from(rt, call, fn_value, argument(call, 2), 3) catch {
        const thrown = promise.take_exception(rt);
        publish_trace_error(rt, call.this, context, thrown) catch {
            const publish_thrown = promise.take_exception(rt);
            dispose_value(rt, scope) catch {};
            return runtime_state.throw_value(rt, publish_thrown);
        };
        dispose_value(rt, scope) catch {
            const dispose_thrown = promise.take_exception(rt);
            return runtime_state.throw_value(rt, dispose_thrown);
        };
        return runtime_state.throw_value(rt, thrown);
    };
    if (!try is_thenable(rt, result)) {
        emit_non_thenable_warning(rt, state, fn_value) catch {
            const thrown = promise.take_exception(rt);
            dispose_value(rt, scope) catch {};
            return runtime_state.throw_value(rt, thrown);
        };
        try node_shared.set_property(rt, context, "result", result);
        try dispose_value(rt, scope);
        return result;
    }
    const on_resolve = make_trace_closure(
        rt, state, trace_on_resolve, call.this, context, continuation,
    );
    const on_reject = make_trace_closure(
        rt, state, trace_on_reject, call.this, context, continuation,
    );
    const on_reject_rethrow = make_trace_closure(
        rt,
        state,
        trace_on_reject_rethrow,
        call.this,
        context,
        continuation,
    );
    var returned = result;
    if (promise.is_promise(result)) {
        const prototype = try object.get_prototype_of(rt, result);
        const promise_prototype = runtime_state.intrinsic(rt, .promise_prototype);
        if (prototype == promise_prototype) {
            const then = try node_shared.property(rt, promise_prototype, "then");
            returned = function.call(rt, then, result, &.{ on_resolve, on_reject_rethrow }) catch {
                const thrown = promise.take_exception(rt);
                dispose_value(rt, scope) catch {};
                return runtime_state.throw_value(rt, thrown);
            };
            try dispose_value(rt, scope);
            return returned;
        }
    }
    _ = node_shared.call_method(rt, result, "then", &.{ on_resolve, on_reject }) catch {
        const thrown = promise.take_exception(rt);
        dispose_value(rt, scope) catch {};
        return runtime_state.throw_value(rt, thrown);
    };
    try dispose_value(rt, scope);
    assert(returned == result);
    return returned;
}

//
// Makes a trace continuation closure holding the tracing channel, context and
// continuation window in a held object in its second slot.
//
pub fn make_trace_closure(
    rt: *Runtime,
    state: Value,
    comptime body: define.NativeBody,
    channel: Value,
    context: Value,
    continuation: Value,
) Value {
    assert(value_module.is_object(channel));
    const held = object.create_plain_object(rt);
    node_shared.define_data(rt, held, "channel", channel, attribute.default_data);
    node_shared.define_data(rt, held, "context", context, attribute.default_data);
    node_shared.define_data(rt, held, "continuation", continuation, attribute.default_data);
    const made = node_shared.make_plain_function(rt, body, "", 1, state);
    define.slots_of(made)[1] = held;
    assert(value_module.is_object(made));
    return made;
}

//
// Runs the continuation window scope for a settled tracePromise, as node's onResolve
// and onReject do.
//
pub fn run_continuation_scope(rt: *Runtime, state: Value, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    const continuation = try node_shared.property(rt, held, "continuation");
    const context = try node_shared.property(rt, held, "context");
    const scope = try make_bounded_scope(rt, state, continuation, context);
    try dispose_value(rt, scope);
    assert(value_module.is_object(scope));
}

//
// tracePromise resolution: sets context.result, runs the continuation scope and
// returns the result.
//
pub fn trace_on_resolve(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = define.slots_of(call.callee)[1];
    const context = try node_shared.property(rt, held, "context");
    try node_shared.set_property(rt, context, "result", argument(call, 0));
    try run_continuation_scope(rt, state, held);
    assert(argument(call, 0) != value_module.empty_value);
    return argument(call, 0);
}

//
// tracePromise rejection for a non-native thenable: sets context.error, publishes
// error and runs the continuation scope, swallowing the rejection as node does.
//
pub fn trace_on_reject(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = define.slots_of(call.callee)[1];
    const channel = try node_shared.property(rt, held, "channel");
    const context = try node_shared.property(rt, held, "context");
    try publish_trace_error(rt, channel, context, argument(call, 0));
    try run_continuation_scope(rt, state, held);
    return undefined_value;
}

//
// tracePromise rejection for a native promise: as trace_on_reject, then rethrows.
//
pub fn trace_on_reject_rethrow(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = try trace_on_reject(rt, call);
    assert(argument(call, 0) != value_module.empty_value);
    return runtime_state.throw_value(rt, argument(call, 0));
}

//
// TracingChannel.traceCallback(fn, position, context, thisArg, ...args): wraps the
// callback at `position` in args so its call publishes error or result and runs the
// continuation scope, publishing start and end around fn, as node does. With no
// subscribers fn applies directly and the callback is not validated.
//
pub fn tracing_trace_callback(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (!try tracing_has_subscribers_bool(rt, call)) {
        return apply_from(rt, call, argument(call, 0), argument(call, 3), 4);
    }
    var position = argument(call, 1);
    if (position == undefined_value) {
        position = value_module.from_number(-1);
    }
    const context = trace_context(rt, argument(call, 2));
    const held = try tracing_windows_of(rt, state, call.this);
    const window = try node_shared.property(rt, held, "callWindow");
    const continuation = try node_shared.property(rt, held, "continuationWindow");
    const rest = try arguments_from(rt, call, 4);
    const callback = try array_at_position(rt, rest, position);
    const validate = try node_shared.state_get(rt, state, "validateFunction");
    _ = try function.call(
        rt,
        validate,
        undefined_value,
        &.{ callback, node_shared.text_value(rt, "callback") },
    );
    const wrapped = make_trace_closure(
        rt,
        state,
        trace_wrapped_callback,
        call.this,
        context,
        continuation,
    );
    define.slots_of(wrapped)[2] = callback;
    try array_splice_position(rt, rest, position, wrapped);
    const scope = try make_bounded_scope(rt, state, window, context);
    const result = call_with_array(rt, argument(call, 0), argument(call, 3), rest) catch {
        const thrown = promise.take_exception(rt);
        publish_trace_error(rt, call.this, context, thrown) catch {
            const publish_thrown = promise.take_exception(rt);
            dispose_value(rt, scope) catch {};
            return runtime_state.throw_value(rt, publish_thrown);
        };
        dispose_value(rt, scope) catch {
            const dispose_thrown = promise.take_exception(rt);
            return runtime_state.throw_value(rt, dispose_thrown);
        };
        return runtime_state.throw_value(rt, thrown);
    };
    try dispose_value(rt, scope);
    assert(result != value_module.empty_value);
    return result;
}

//
// Returns the arguments of `call` from `first` on as a new array, as node's rest
// parameter collects them.
//
pub fn arguments_from(rt: *Runtime, call: *const define.NativeCall, first: usize) Thrown!Value {
    assert(first <= 4);
    const made = node_shared.make_array(rt);
    var index = first;
    while (index < call.arguments.len) : (index += 1) {
        _ = try node_shared.array_push(rt, made, call.arguments[index]);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the element of `list` at `position` as Array.prototype.at reads it: a
// negative position counts from the end, and an absent element is undefined.
//
pub fn array_at_position(rt: *Runtime, list: Value, position: Value) Thrown!Value {
    assert(value_module.is_object(list));
    const length = try node_shared.array_length(rt, list);
    const given = try conversions.to_integer_or_infinity(rt, position);
    var index: i64 = @intFromFloat(given);
    if (index < 0) {
        index += @intCast(length);
    }
    if (index < 0 or index >= @as(i64, @intCast(length))) {
        return undefined_value;
    }
    return node_shared.array_at(rt, list, @intCast(index));
}

//
// Replaces the element of `list` at `position` with `value`, as
// Array.prototype.splice(position, 1, value) does, growing the list when the
// position is past its end.
//
pub fn array_splice_position(
    rt: *Runtime,
    list: Value,
    position: Value,
    value: Value,
) Thrown!void {
    assert(value_module.is_object(list));
    const length = try node_shared.array_length(rt, list);
    const given = try conversions.to_integer_or_infinity(rt, position);
    var start: i64 = @intFromFloat(given);
    if (start < 0) {
        start = @max(@as(i64, @intCast(length)) + start, 0);
    }
    if (start > @as(i64, @intCast(length))) {
        start = @intCast(length);
    }
    const at: u64 = @intCast(start);
    if (at < length) {
        try node_shared.array_set(rt, list, at, value);
    } else {
        _ = try node_shared.array_push(rt, list, value);
    }
    assert(at <= length);
}

//
// Calls `fn_value` with `this_arg` and the elements of `list` as arguments.
//
pub fn call_with_array(
    rt: *Runtime,
    fn_value: Value,
    this_arg: Value,
    list: Value,
) Thrown!Value {
    assert(value_module.is_object(list));
    const length = try node_shared.array_length(rt, list);
    var buffer: [64]Value = undefined;
    assert(length <= buffer.len);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        buffer[index] = try node_shared.array_at(rt, list, index);
    }
    const result = try function.call(rt, fn_value, this_arg, buffer[0..length]);
    assert(result != value_module.empty_value);
    return result;
}

//
// The wrapped callback traceCallback installs: sets context.error with an error
// publish, or context.result, then applies the original callback inside the
// continuation scope, as node does.
//
pub fn trace_wrapped_callback(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = define.slots_of(call.callee)[1];
    const callback = define.slots_of(call.callee)[2];
    const channel = try node_shared.property(rt, held, "channel");
    const context = try node_shared.property(rt, held, "context");
    const error_value = argument(call, 0);
    if (conversions.to_boolean(error_value)) {
        try publish_trace_error(rt, channel, context, error_value);
    } else {
        try node_shared.set_property(rt, context, "result", argument(call, 1));
    }
    const continuation = try node_shared.property(rt, held, "continuation");
    const scope = try make_bounded_scope(rt, state, continuation, context);
    const result = function.call(rt, callback, call.this, call.arguments) catch {
        const thrown = promise.take_exception(rt);
        dispose_value(rt, scope) catch {
            const dispose_thrown = promise.take_exception(rt);
            return runtime_state.throw_value(rt, dispose_thrown);
        };
        return runtime_state.throw_value(rt, thrown);
    };
    try dispose_value(rt, scope);
    assert(result != value_module.empty_value);
    return result;
}

test {
    _ = @import("node-diagnostics-channel.test.zig");
}
