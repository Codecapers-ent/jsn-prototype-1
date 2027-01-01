//
// The timer globals of Node: setTimeout, setInterval, setImmediate, their clear functions,
// queueMicrotask, and the Timeout and Immediate prototypes (ref, unref, hasRef, refresh, close and
// conversion to the timer's id). The event loop in event-loop.zig runs what they queue.
//

const std = @import("std");
const array = @import("../array.zig");
const async_context = @import("../async-context.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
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
// Installs the timer globals and the Timeout and Immediate prototypes.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const timeout_prototype = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .timeout_prototype, timeout_prototype);
    define.method(rt, timeout_prototype, "close", timeout_close, 0, @src());
    define.method(rt, timeout_prototype, "hasRef", timeout_has_ref, 0, @src());
    define.method(rt, timeout_prototype, "ref", timeout_ref, 0, @src());
    define.method(rt, timeout_prototype, "refresh", timeout_refresh, 0, @src());
    define.method(rt, timeout_prototype, "unref", timeout_unref, 0, @src());
    const configurable_writable = attribute.writable | attribute.configurable;
    define.symbol_method(rt, timeout_prototype, .to_primitive, timeout_to_primitive, 0, configurable_writable, @src());
    const immediate_prototype = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .immediate_prototype, immediate_prototype);
    define.method(rt, immediate_prototype, "hasRef", immediate_has_ref, 0, @src());
    define.method(rt, immediate_prototype, "ref", immediate_ref, 0, @src());
    define.method(rt, immediate_prototype, "unref", immediate_unref, 0, @src());
    const global = runtime_state.intrinsic(rt, .global_object);
    define.method(rt, global, "setTimeout", set_timeout, 2, @src());
    define.method(rt, global, "setInterval", set_interval, 2, @src());
    define.method(rt, global, "setImmediate", set_immediate, 1, @src());
    define.method(rt, global, "clearTimeout", clear_timeout, 1, @src());
    define.method(rt, global, "clearInterval", clear_timeout, 1, @src());
    define.method(rt, global, "clearImmediate", clear_immediate, 1, @src());
    define.method(rt, global, "queueMicrotask", queue_microtask, 1, @src());
    assert(value_module.is_object(global));
}

//
// Throws Node's TypeError when a callback argument is not a function.
//
pub fn require_callback(rt: *Runtime, callback: Value) Thrown!void {
    if (!object.is_callable(callback)) {
        return errors.throw_invalid_argument_type(rt, "callback", "function", callback);
    }
}

//
// Returns the arguments after the first `skip` as an array, or undefined when there are none.
//
pub fn extra_arguments(rt: *Runtime, call: *const NativeCall, skip: usize) Value {
    if (call.arguments.len <= skip) {
        return undefined_value;
    }
    return array.create_array_from(rt, call.arguments[skip..]);
}

//
// Starts a timeout or an interval: validates the callback and converts the delay with ToNumber.
//
pub fn start(rt: *Runtime, call: *const NativeCall, repeat: bool) Thrown!Value {
    const callback = argument(call, 0);
    try require_callback(rt, callback);
    var delay: f64 = 1;
    if (call.arguments.len > 1) {
        delay = event_loop.clamp_delay(try conversions.to_number(rt, call.arguments[1]));
    }
    const arguments = extra_arguments(rt, call, 2);
    return event_loop.start_timer(rt, callback, delay, arguments, repeat);
}

//
// setTimeout(callback, delay, ...arguments).
//
pub fn set_timeout(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return start(rt, call, false);
}

//
// setInterval(callback, delay, ...arguments).
//
pub fn set_interval(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return start(rt, call, true);
}

//
// setImmediate(callback, ...arguments).
//
pub fn set_immediate(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const callback = argument(call, 0);
    try require_callback(rt, callback);
    return event_loop.queue_immediate(rt, callback, extra_arguments(rt, call, 1));
}

//
// clearTimeout(timer) and clearInterval(timer): a Timeout object or the id it converts to.
//
pub fn clear_timeout(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    event_loop.clear_timer(rt, argument(call, 0));
    return undefined_value;
}

//
// clearImmediate(immediate).
//
pub fn clear_immediate(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    event_loop.clear_immediate(rt, argument(call, 0));
    return undefined_value;
}

//
// queueMicrotask(callback): queues a job that calls the callback with no arguments.
//
pub fn queue_microtask(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const callback = argument(call, 0);
    try require_callback(rt, callback);
    const resource = try make_microtask_resource(rt);
    var execution_id: i64 = 0;
    var trigger_id: i64 = 0;
    var execution_resource = undefined_value;
    var destroy_id: i64 = 0;
    if (async_context.hooks_enabled(rt) or rt.async_context_active) {
        execution_id = resource.async_id;
        trigger_id = rt.async_execution_id;
        execution_resource = resource.value;
        destroy_id = resource.async_id;
    }
    promise.enqueue_job(rt, .{
        .kind = runtime_state.job_kind.callback,
        .first = callback,
        .second = undefined_value,
        .third = undefined_value,
        .async_context = rt.async_context,
        .async_id = execution_id,
        .async_trigger_id = trigger_id,
        .async_resource = execution_resource,
        .async_destroy_id = destroy_id,
    });
    return undefined_value;
}

//
// A microtask's resource and its async id.
//
pub const MicrotaskResource = struct {
    //
    // The resource object executionAsyncResource gives in the microtask.
    //
    value: Value,

    //
    // Its async id.
    //
    async_id: i64,
};

//
// Makes a microtask's resource: an AsyncResource of type Microtask once
// node:async_hooks has loaded, as node makes, and a plain object with the
// next async id before that, which no program can tell apart until it loads
// the module and reads executionAsyncResource in a microtask.
//
pub fn make_microtask_resource(rt: *Runtime) Thrown!MicrotaskResource {
    if (rt.async_resource_class != undefined_value) {
        const class = rt.async_resource_class;
        const type_value = node_shared.text_value(rt, "Microtask");
        const made = try function.construct(rt, class, &.{type_value}, class);
        const prototype = try node_shared.property(rt, class, "prototype");
        const async_id_fn = try node_shared.property(rt, prototype, "asyncId");
        const id_value = try function.call(rt, async_id_fn, made, &.{});
        assert(value_module.is_number(id_value));
        const async_id: i64 = @intFromFloat(value_module.to_number_unchecked(id_value));
        return .{
            .value = made,
            .async_id = async_id,
        };
    }
    const made = object.create_plain_object(rt);
    const async_id = async_context.allocate_id(rt, "Microtask", made);
    return .{
        .value = made,
        .async_id = async_id,
    };
}

//
// Returns `this` when it is a Timeout object, else null.
//
pub fn timeout_of(call: *const NativeCall) ?Value {
    if (value_module.is_object(call.this) and object_layout.class_of(call.this) == .timeout) {
        return call.this;
    }
    return null;
}

//
// Timeout.prototype.close(): clears the timer; returns it.
//
pub fn timeout_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (timeout_of(call)) |handle| {
        event_loop.clear_timer(rt, handle);
    }
    return call.this;
}

//
// Timeout.prototype.hasRef(): whether the timer keeps the loop alive.
//
pub fn timeout_has_ref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const handle = timeout_of(call) orelse return value_module.false_value;
    const slot = event_loop.find_timer(rt, handle) orelse return value_module.true_value;
    return value_module.from_boolean(rt.timer_slots.items[slot].referenced == 1);
}

//
// Timeout.prototype.ref(): the timer keeps the loop alive again; returns it.
//
pub fn timeout_ref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (timeout_of(call)) |handle| {
        event_loop.set_timer_referenced(rt, handle, true);
    }
    return call.this;
}

//
// Timeout.prototype.unref(): the loop may end while the timer waits; returns it.
//
pub fn timeout_unref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (timeout_of(call)) |handle| {
        event_loop.set_timer_referenced(rt, handle, false);
    }
    return call.this;
}

//
// Timeout.prototype.refresh(): starts the timer again from now; returns it.
//
pub fn timeout_refresh(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (timeout_of(call)) |handle| {
        event_loop.refresh_timer(rt, handle);
    }
    return call.this;
}

//
// Timeout.prototype[Symbol.toPrimitive](): the timer's id.
//
pub fn timeout_to_primitive(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const handle = timeout_of(call) orelse return value_module.from_number(std.math.nan(f64));
    return object_layout.layout_of(object_layout.TimerObject, handle).id;
}

//
// Immediate.prototype.hasRef(): whether the immediate waits to run and keeps the loop alive.
//
pub fn immediate_has_ref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const immediate = event_loop.queued_immediate(rt, call.this) orelse return value_module.false_value;
    return value_module.from_boolean(immediate.referenced != 0);
}

//
// Immediate.prototype.ref() and unref(): say whether an immediate that waits to run keeps the
// loop alive, and return it.
//
pub fn immediate_ref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (event_loop.queued_immediate(rt, call.this)) |immediate| {
        immediate.referenced = 1;
    }
    return call.this;
}

pub fn immediate_unref(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (event_loop.queued_immediate(rt, call.this)) |immediate| {
        immediate.referenced = 0;
    }
    return call.this;
}

test {
    _ = @import("timer.test.zig");
}
