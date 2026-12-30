//
// The async context machinery node:async_hooks exposes: the context running now, the
// async id and resource running now, and the hooks createHook registers. A context is
// a Map from AsyncLocalStorage instances to their stores, or undefined for the empty
// context. Timers, immediates, ticks, microtasks and promise reactions capture the
// context where they are queued and restore it where they run, which is how a store
// follows work across awaits. docs/async-hooks.md explains the design.
//

const std = @import("std");
const array = @import("array.zig");
const conversions = @import("conversions.zig");
const function = @import("function.zig");
const object = @import("object.zig");
const runtime_state = @import("runtime-state.zig");
const property_table = @import("property-table.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// One async execution: the context it runs in, its async id, the id that triggered
// it, and the resource it runs as.
//
pub const Frame = struct {
    //
    // The context Map, or undefined for the empty context.
    //
    context: Value,

    //
    // The async id running, or 0 where node's executionAsyncId is 0.
    //
    id: i64,

    //
    // The async id that triggered this execution.
    //
    trigger_id: i64,

    //
    // The resource running, or undefined.
    //
    resource: Value,
};

//
// Returns the frame running now.
//
pub fn capture(rt: *const Runtime) Frame {
    assert(rt.async_next_id >= 2);
    return .{
        .context = rt.async_context,
        .id = rt.async_execution_id,
        .trigger_id = rt.async_trigger_id,
        .resource = rt.async_execution_resource,
    };
}

//
// Runs in `frame` from now on and returns the frame it replaced, for restore.
//
pub fn enter(rt: *Runtime, frame: Frame) Frame {
    const previous = capture(rt);
    rt.async_context = frame.context;
    rt.async_execution_id = frame.id;
    rt.async_trigger_id = frame.trigger_id;
    rt.async_execution_resource = frame.resource;
    assert(rt.async_execution_id == frame.id);
    return previous;
}

//
// Puts back a frame enter returned.
//
pub fn restore(rt: *Runtime, frame: Frame) void {
    rt.async_context = frame.context;
    rt.async_execution_id = frame.id;
    rt.async_trigger_id = frame.trigger_id;
    rt.async_execution_resource = frame.resource;
    assert(rt.async_trigger_id == frame.trigger_id);
}

//
// Allocates the next async id for a resource of `type_name` triggered by the
// execution running now, tells the enabled hooks' init callbacks, and returns the
// id. `resource` is the resource object, or undefined when there is none a program
// can reach, as for a promise.
//
pub fn allocate_id(rt: *Runtime, type_name: []const u8, resource: Value) i64 {
    assert(type_name.len > 0);
    return allocate_id_triggered_by(rt, type_name, rt.async_execution_id, resource);
}

//
// Allocates the next async id for a resource triggered by `trigger_id` instead of
// the execution running now, as a derived promise is triggered by its source.
//
pub fn allocate_id_triggered_by(
    rt: *Runtime,
    type_name: []const u8,
    trigger_id: i64,
    resource: Value,
) i64 {
    assert(type_name.len > 0);
    const id: i64 = @intCast(rt.async_next_id);
    rt.async_next_id += 1;
    assert(id > 1);
    notify_init(rt, id, type_name, trigger_id, resource);
    return id;
}

//
// Returns whether any async hook is enabled now.
//
pub fn hooks_enabled(rt: *const Runtime) bool {
    return rt.async_hooks_enabled > 0;
}

//
// Returns whether an enabled hook has a callback named `name` now.
//
pub fn has_hook(rt: *Runtime, name: []const u8) bool {
    assert(name.len > 0);
    if (!hooks_enabled(rt)) {
        return false;
    }
    if (rt.async_hooks == undefined_value) {
        return false;
    }
    const hooks = rt.async_hooks;
    const count = array.length_of(hooks);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const record = hook_record_at(rt, hooks, index) orelse continue;
        const enabled = record_property(rt, record, "enabled") orelse continue;
        if (!conversions.to_boolean(enabled)) {
            continue;
        }
        const callback = record_property(rt, record, name) orelse continue;
        if (object.is_callable(callback)) {
            return true;
        }
    }
    return false;
}

//
// Tells the enabled hooks a resource was made.
//
pub fn notify_init(
    rt: *Runtime,
    id: i64,
    type_name: []const u8,
    trigger_id: i64,
    resource: Value,
) void {
    assert(id > 0);
    assert(type_name.len > 0);
    if (!hooks_enabled(rt)) {
        return;
    }
    const type_value = string.string_from_latin1(rt, type_name);
    const arguments = [_]Value{
        value_module.from_number(@floatFromInt(id)),
        type_value,
        value_module.from_number(@floatFromInt(trigger_id)),
        resource,
    };
    notify(rt, "init", &arguments);
}

//
// Tells the enabled hooks the resource `id` is about to run its callback.
//
pub fn notify_before(rt: *Runtime, id: i64) void {
    assert(id != 0);
    notify_one(rt, "before", id);
}

//
// Tells the enabled hooks the resource `id` finished running its callback.
//
pub fn notify_after(rt: *Runtime, id: i64) void {
    assert(id != 0);
    notify_one(rt, "after", id);
}

//
// Tells the enabled hooks the promise `id` resolved.
//
pub fn notify_promise_resolve(rt: *Runtime, id: i64) void {
    assert(id > 0);
    notify_one(rt, "promiseResolve", id);
}

//
// Tells the enabled hooks named `name` about the resource `id`.
//
pub fn notify_one(rt: *Runtime, name: []const u8, id: i64) void {
    assert(name.len > 0);
    if (!hooks_enabled(rt)) {
        return;
    }
    const arguments = [_]Value{value_module.from_number(@floatFromInt(id))};
    notify(rt, name, &arguments);
}

//
// Queues the destroy hooks of the resource `id`, which node calls after the
// tick and microtask queues drain, before immediates. Queuing the same id
// twice is the caller's to prevent, as emitDestroy does.
//
pub fn queue_destroy(rt: *Runtime, id: i64) void {
    assert(id != 0);
    if (rt.async_destroy_queue == undefined_value) {
        rt.async_destroy_queue = array.create_internal_array(rt);
    }
    const queue = rt.async_destroy_queue;
    const count = array.length_of(queue);
    array.append(rt, queue, value_module.from_number(@floatFromInt(id)));
    assert(array.length_of(rt.async_destroy_queue) == count + 1);
}

//
// Returns whether destroy hooks are queued.
//
pub fn destroy_queued(rt: *const Runtime) bool {
    if (rt.async_destroy_queue == undefined_value) {
        return false;
    }
    return array.length_of(rt.async_destroy_queue) > 0;
}

//
// Calls the queued destroy hooks in order and returns whether any were
// queued. A destroy callback that queues more destroys has them called in
// this drain too, as node's destroy queue does.
//
pub fn drain_destroy(rt: *Runtime) bool {
    if (!destroy_queued(rt)) {
        return false;
    }
    var index: u64 = 0;
    while (index < array.length_of(rt.async_destroy_queue)) : (index += 1) {
        const key = object.index_key(@intCast(index));
        const value = object.get_property(rt, rt.async_destroy_queue, key) catch {
            rt.pending_exception = undefined_value;
            continue;
        };
        if (!value_module.is_number(value)) {
            continue;
        }
        const id: i64 = @intFromFloat(value_module.to_number_unchecked(value));
        if (id != 0) {
            notify_one(rt, "destroy", id);
        }
    }
    _ = array.truncate(rt, rt.async_destroy_queue, 0);
    assert(!destroy_queued(rt));
    return true;
}

//
// Returns the hook record at `index` of the hooks array, or null when reading
// it throws or it is not an object.
//
pub fn hook_record_at(rt: *Runtime, hooks: Value, index: u64) ?Value {
    const record = object.get_property(rt, hooks, object.index_key(@intCast(index))) catch {
        rt.pending_exception = undefined_value;
        return null;
    };
    if (!value_module.is_object(record)) {
        return null;
    }
    return record;
}

//
// Returns property `name` of a hook record, or null when reading it throws.
//
pub fn record_property(rt: *Runtime, record: Value, name: []const u8) ?Value {
    assert(name.len > 0);
    const key = object.key_from_bytes(rt, name);
    const value = object.get_property(rt, record, key) catch {
        rt.pending_exception = undefined_value;
        return null;
    };
    return value;
}

//
// Calls the `name` callback of every enabled hook record with `arguments`. A
// callback that throws stops the rest and its exception is dropped: node's hook
// dispatch ends the program with the throw, but the allocation sites here
// cannot throw, and leaving the exception pending would corrupt the next
// operation. docs/async-hooks.md records the difference.
//
pub fn notify(rt: *Runtime, name: []const u8, arguments: []const Value) void {
    assert(name.len > 0);
    assert(arguments.len > 0);
    if (rt.async_hooks == undefined_value) {
        return;
    }
    const hooks = rt.async_hooks;
    const count = array.length_of(hooks);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const record = hook_record_at(rt, hooks, index) orelse continue;
        const enabled = record_property(rt, record, "enabled") orelse continue;
        if (!conversions.to_boolean(enabled)) {
            continue;
        }
        const callback = record_property(rt, record, name) orelse continue;
        if (!object.is_callable(callback)) {
            continue;
        }
        _ = function.call(rt, callback, undefined_value, arguments) catch {
            rt.pending_exception = undefined_value;
            rt.pending_is_return = 0;
            return;
        };
    }
}

test {
    _ = @import("async-context.test.zig");
}

//
// Returns the Symbol(async_id_symbol) node puts on a resource, making it on
// first use so every resource and tick object shares the one symbol.
//
pub fn id_symbol(rt: *Runtime) Value {
    if (rt.async_id_symbol == undefined_value) {
        const description = string.string_from_latin1(rt, "async_id_symbol");
        rt.async_id_symbol = symbol.create_symbol(rt, description);
    }
    assert(value_module.is_symbol(rt.async_id_symbol));
    return rt.async_id_symbol;
}

//
// Returns the Symbol(trigger_async_id_symbol) node puts on a resource.
//
pub fn trigger_symbol(rt: *Runtime) Value {
    if (rt.async_trigger_symbol == undefined_value) {
        const description = string.string_from_latin1(rt, "trigger_async_id_symbol");
        rt.async_trigger_symbol = symbol.create_symbol(rt, description);
    }
    assert(value_module.is_symbol(rt.async_trigger_symbol));
    return rt.async_trigger_symbol;
}

//
// Returns the Symbol(kAsyncContextFrame) node puts on a tick object, and the
// Symbol(context_frame) of an AsyncResource is context_frame_symbol below.
//
pub fn context_frame_symbol(rt: *Runtime) Value {
    if (rt.async_context_frame_symbol == undefined_value) {
        const description = string.string_from_latin1(rt, "kAsyncContextFrame");
        rt.async_context_frame_symbol = symbol.create_symbol(rt, description);
    }
    assert(value_module.is_symbol(rt.async_context_frame_symbol));
    return rt.async_context_frame_symbol;
}

//
// Defines `value` on `target` under symbol `key`, writable, enumerable and
// configurable, as node's symbol assignments on resources define them.
//
pub fn define_symbol_data(rt: *Runtime, target: Value, key: Value, value: Value) void {
    assert(value_module.is_object(target));
    assert(value_module.is_symbol(key));
    object.define_property_with_attributes(
        rt,
        target,
        key,
        value,
        property_table.attribute.default_data,
    );
}

//
// Returns the value of symbol `key` on `target`, or undefined when reading it
// throws or `target` is not an object.
//
pub fn symbol_data(rt: *Runtime, target: Value, key: Value) Value {
    assert(value_module.is_symbol(key));
    if (!value_module.is_object(target)) {
        return undefined_value;
    }
    const value = object.get_property(rt, target, key) catch {
        rt.pending_exception = undefined_value;
        return undefined_value;
    };
    return value;
}
