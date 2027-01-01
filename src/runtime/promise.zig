//
// Promises: settling, resolving (thenables through jobs), reactions, capabilities, PromiseResolve,
// the job queue and the tracking of rejections that nothing handles. `await` uses reactions whose
// `awaiting` field names the coroutine object to resume instead of a handler.
//

const std = @import("std");
const async_context = @import("async-context.zig");
const async_function = @import("async-function.zig");
const errors = @import("errors.zig");
const function = @import("function.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const platform_module = @import("platform.zig");
const runtime = @import("runtime.zig");
const runtime_state = @import("runtime-state.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const PromiseObject = object_layout.PromiseObject;
const PromiseReactionObject = object_layout.PromiseReactionObject;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const promise_state = object_layout.promise_state;
const reaction_type = object_layout.reaction_type;
const undefined_value = value_module.undefined_value;

//
// A promise capability: the promise and its resolve and reject functions. For a promise of the
// intrinsic %Promise% both functions are UNDEFINED and the runtime settles the promise directly.
//
pub const Capability = struct {
    //
    // The promise.
    //
    promise: Value,

    //
    // Its resolve function, or UNDEFINED for direct resolution.
    //
    resolve: Value = undefined_value,

    //
    // Its reject function, or UNDEFINED for direct rejection.
    //
    reject: Value = undefined_value,
};

//
// The slots of a resolving function: the promise, the partner function and the shared flag that
// either function has run.
//
pub const resolving_slot = struct {
    pub const promise: usize = 0;
    pub const partner: usize = 1;
    pub const already_resolved: usize = 2;
};

//
// Makes a pending promise with a prototype.
//
pub fn create_promise(rt: *Runtime, prototype: Value) Value {
    const made = object.allocate_object(rt, PromiseObject, .promise, prototype);
    made.state = promise_state.pending;
    made.result = undefined_value;
    made.reactions = 0;
    made.reaction_count = 0;
    made.is_handled = 0;
    const value = object_layout.value_of_object(&made.object);
    var trigger_id = rt.async_execution_id;
    if (rt.async_promise_trigger != 0) {
        trigger_id = rt.async_promise_trigger;
        rt.async_promise_trigger = 0;
    }
    made.async_trigger_id = trigger_id;
    made.async_id = async_context.allocate_id_triggered_by(rt, "PROMISE", trigger_id, value);
    const parent = rt.promise_hook_parent;
    rt.promise_hook_parent = undefined_value;
    if (rt.promise_hook_init != undefined_value) {
        run_promise_hook(rt, rt.promise_hook_init, &.{ value, parent });
    }
    return value;
}

//
// Calls a promise hook node:v8's promiseHooks set, as V8 runs its promise hooks, keeping
// any exception pending around the call. What the hook throws is an uncaught exception,
// as node's triggerUncaughtException makes it.
//
pub fn run_promise_hook(rt: *Runtime, hook: Value, arguments: []const Value) void {
    const pending = rt.pending_exception;
    const pending_is_return = rt.pending_is_return;
    rt.pending_exception = undefined_value;
    rt.pending_is_return = 0;
    _ = function.call(rt, hook, undefined_value, arguments) catch {
        trigger_uncaught_exception(rt, take_exception(rt));
    };
    rt.pending_exception = pending;
    rt.pending_is_return = pending_is_return;
}

//
// node's triggerUncaughtException(error, false): hands the error to the process global's
// uncaught hook at once, which emits 'uncaughtException', and ends the program with node's
// report when nothing takes it.
//
pub fn trigger_uncaught_exception(rt: *Runtime, thrown: Value) void {
    if (runtime.settle_uncaught(rt, thrown, null, false)) |status| {
        platform_module.exit_process(&rt.platform, status);
    }
}

//
// Makes a pending promise of the intrinsic %Promise%.
//
pub fn create_intrinsic_promise(rt: *Runtime) Value {
    return create_promise(rt, runtime_state.intrinsic(rt, .promise_prototype));
}

//
// Returns whether a value is a promise object.
//
pub fn is_promise(value: Value) bool {
    return value_module.is_object(value) and object_layout.class_of(value) == .promise;
}

//
// Returns the promise layout of a promise value.
//
pub fn promise_of(value: Value) *PromiseObject {
    assert(is_promise(value));
    return object_layout.layout_of(PromiseObject, value);
}

//
// Returns whether `promise_value` is still pending.
//
pub fn is_pending(promise_value: Value) bool {
    assert(is_promise(promise_value));
    return promise_of(promise_value).state == promise_state.pending;
}

//
// FulfillPromise.
//
pub fn fulfill_promise(rt: *Runtime, promise_value: Value, value: Value) void {
    settle_promise(rt, promise_value, promise_state.fulfilled, value);
}

//
// RejectPromise, with HostPromiseRejectionTracker's "reject" operation.
//
pub fn reject_promise(rt: *Runtime, promise_value: Value, reason: Value) void {
    settle_promise(rt, promise_value, promise_state.rejected, reason);
    if (promise_of(promise_value).is_handled == 0) {
        rt.unhandled_rejections.append(runtime_state.system_allocator(rt), promise_value) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
}

//
// Settles a pending promise and queues a job for each reaction of the matching type.
//
pub fn settle_promise(rt: *Runtime, promise_value: Value, state: u64, result: Value) void {
    const promise = promise_of(promise_value);
    assert(promise.state == promise_state.pending);
    assert(state != promise_state.pending);
    promise.state = state;
    promise.result = result;
    async_context.notify_promise_resolve(rt, promise.async_id);
    if (rt.promise_hook_settled != undefined_value) {
        run_promise_hook(rt, rt.promise_hook_settled, &.{promise_value});
    }
    const reactions = promise.reactions;
    const count = promise.reaction_count;
    promise.reactions = 0;
    promise.reaction_count = 0;
    if (reactions == 0) {
        return;
    }
    for (value_array.values_of(reactions)[0..count]) |reaction| {
        const layout = object_layout.layout_of(PromiseReactionObject, reaction);
        const wanted: u64 = switch (state) {
            promise_state.fulfilled => reaction_type.fulfill,
            else => reaction_type.reject,
        };
        if (layout.reaction_type == wanted) {
            enqueue_job(rt, reaction_job(reaction, result));
        }
    }
}

//
// The [[Resolve]] steps of a promise's resolve function once it has not run before: rejects on
// self-resolution, fulfills with a non-thenable, else queues a job that calls `then`.
//
pub fn resolve_promise(rt: *Runtime, promise_value: Value, resolution: Value) void {
    if (resolution == promise_value) {
        const reason = errors.create_error(rt, .type_error, "Chaining cycle detected for promise #<Promise>");
        return reject_promise(rt, promise_value, reason);
    }
    if (!value_module.is_object(resolution)) {
        return fulfill_promise(rt, promise_value, resolution);
    }
    const then = object.get_named(rt, resolution, .then) catch {
        const reason = rt.pending_exception;
        rt.pending_exception = undefined_value;
        return reject_promise(rt, promise_value, reason);
    };
    if (!object.is_callable(then)) {
        return fulfill_promise(rt, promise_value, resolution);
    }
    enqueue_job(rt, .{
        .kind = runtime_state.job_kind.promise_resolve_thenable,
        .first = promise_value,
        .second = resolution,
        .third = then,
        .async_context = rt.async_context,
        .async_id = promise_of(promise_value).async_id,
        .async_trigger_id = promise_of(promise_value).async_trigger_id,
        .async_resource = promise_value,
    });
}

//
// CreateResolvingFunctions: a resolve and a reject function that share an already-resolved
// flag.
//
pub fn create_resolving_functions(rt: *Runtime, promise_value: Value) [2]Value {
    const empty = runtime_state.name_value(rt, .empty);
    const resolve = function.create_native_function(rt, &resolve_function, empty, 1, .{});
    const reject = function.create_native_function(rt, &reject_function, empty, 1, .{});
    const resolve_layout = function.function_of(resolve);
    const reject_layout = function.function_of(reject);
    resolve_layout.slots[resolving_slot.promise] = promise_value;
    resolve_layout.slots[resolving_slot.partner] = reject;
    resolve_layout.slots[resolving_slot.already_resolved] = value_module.false_value;
    reject_layout.slots[resolving_slot.promise] = promise_value;
    reject_layout.slots[resolving_slot.partner] = resolve;
    reject_layout.slots[resolving_slot.already_resolved] = value_module.false_value;
    return .{ resolve, reject };
}

//
// Marks both resolving functions as used. Returns false when one has run before.
//
pub fn __claim_resolving(callee: Value) bool {
    const layout = function.function_of(callee);
    if (layout.slots[resolving_slot.already_resolved] == value_module.true_value) {
        return false;
    }
    layout.slots[resolving_slot.already_resolved] = value_module.true_value;
    const partner = function.function_of(layout.slots[resolving_slot.partner]);
    partner.slots[resolving_slot.already_resolved] = value_module.true_value;
    return true;
}

//
// A promise resolve function.
//
pub fn resolve_function(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = new_target;
    if (__claim_resolving(callee)) {
        const resolution = function.argument_at(function.arguments_slice(argument_count, arguments), 0);
        resolve_promise(rt, function.function_of(callee).slots[resolving_slot.promise], resolution);
    }
    return undefined_value;
}

//
// A promise reject function.
//
pub fn reject_function(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = new_target;
    if (__claim_resolving(callee)) {
        const reason = function.argument_at(function.arguments_slice(argument_count, arguments), 0);
        reject_promise(rt, function.function_of(callee).slots[resolving_slot.promise], reason);
    }
    return undefined_value;
}

//
// NewPromiseCapability(C): a new intrinsic promise when C is %Promise%, else constructs C with an
// executor that captures the resolve and reject functions.
//
pub fn new_capability(rt: *Runtime, constructor: Value) Thrown!Capability {
    if (constructor == runtime_state.intrinsic(rt, .promise_constructor)) {
        return .{ .promise = create_intrinsic_promise(rt) };
    }
    if (!object.is_constructor(constructor)) {
        return errors.throw_not_callable(rt, constructor, "constructor");
    }
    const empty = runtime_state.name_value(rt, .empty);
    const executor = function.create_native_function(rt, &capability_executor, empty, 2, .{});
    const promise_value = try function.construct(rt, constructor, &.{executor}, constructor);
    const slots = function.function_of(executor).slots;
    if (!object.is_callable(slots[0])) {
        return errors.throw_type_error(rt, "Promise resolve or reject function is not callable");
    }
    if (!object.is_callable(slots[1])) {
        return errors.throw_type_error(rt, "Promise resolve or reject function is not callable");
    }
    return .{ .promise = promise_value, .resolve = slots[0], .reject = slots[1] };
}

//
// GetCapabilitiesExecutor: stores the resolve and reject functions it is called with.
//
pub fn capability_executor(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = new_target;
    const slots = &function.function_of(callee).slots;
    if (slots[0] != undefined_value or slots[1] != undefined_value) {
        return runtime_state.result_of(errors.throw_type_error(rt, "Promise executor has already been invoked with non-undefined arguments"));
    }
    const given = function.arguments_slice(argument_count, arguments);
    slots[0] = function.argument_at(given, 0);
    slots[1] = function.argument_at(given, 1);
    return undefined_value;
}

//
// Resolves a capability's promise with a value, calling its resolve function when it has one.
//
pub fn resolve_capability(rt: *Runtime, capability: Capability, value: Value) Thrown!void {
    if (capability.resolve == undefined_value) {
        if (promise_of(capability.promise).state == promise_state.pending) {
            resolve_promise(rt, capability.promise, value);
        }
        return;
    }
    _ = try function.call(rt, capability.resolve, undefined_value, &.{value});
}

//
// Rejects a capability's promise, calling its reject function when it has one.
//
pub fn reject_capability(rt: *Runtime, capability: Capability, reason: Value) Thrown!void {
    if (capability.reject == undefined_value) {
        if (promise_of(capability.promise).state == promise_state.pending) {
            reject_promise(rt, capability.promise, reason);
        }
        return;
    }
    _ = try function.call(rt, capability.reject, undefined_value, &.{reason});
}

//
// Takes the pending exception: the thrown value, cleared from the runtime.
//
pub fn take_exception(rt: *Runtime) Value {
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    rt.pending_is_return = 0;
    return thrown;
}

//
// PromiseResolve(C, x): x itself when it is a promise whose constructor is C, else a new promise
// of C resolved with x.
//
pub fn promise_resolve(rt: *Runtime, constructor: Value, value: Value) Thrown!Value {
    if (is_promise(value)) {
        const value_constructor = try object.get_named(rt, value, .constructor);
        if (value_constructor == constructor) {
            return value;
        }
    }
    const capability = try new_capability(rt, constructor);
    try resolve_capability(rt, capability, value);
    return capability.promise;
}

//
// PerformPromiseThen: adds a fulfill and a reject reaction, or queues one when the promise has
// settled. `awaiting` is the coroutine object an await resumes, or UNDEFINED.
//
pub fn perform_then(rt: *Runtime, promise_value: Value, on_fulfilled: Value, on_rejected: Value, capability: ?Capability, awaiting: Value) void {
    const promise = promise_of(promise_value);
    var handlers: [2]Value = .{ undefined_value, undefined_value };
    if (object.is_callable(on_fulfilled)) {
        handlers[0] = on_fulfilled;
    }
    if (object.is_callable(on_rejected)) {
        handlers[1] = on_rejected;
    }
    var effective_capability = capability;
    if (awaiting != undefined_value and capability == null) {
        // An await makes a derived promise in node, triggered by the awaited
        // promise; the resumed coroutine runs as that promise, and it settles
        // once the coroutine suspends or completes again.
        rt.async_promise_trigger = promise.async_id;
        rt.promise_hook_parent = promise_value;
        const derived = create_intrinsic_promise(rt);
        effective_capability = .{ .promise = derived };
    }
    var reactions: [2]Value = undefined;
    for (0..2) |position| {
        const made = object.allocate_object(rt, PromiseReactionObject, .promise_reaction, value_module.null_value);
        made.capability_promise = undefined_value;
        made.capability_resolve = undefined_value;
        made.capability_reject = undefined_value;
        if (effective_capability) |given| {
            made.capability_promise = given.promise;
            made.capability_resolve = given.resolve;
            made.capability_reject = given.reject;
        }
        made.reaction_type = position;
        made.handler = handlers[position];
        made.awaiting = awaiting;
        made.async_context = rt.async_context;
        made.async_trigger_id = 0;
        if (async_context.has_hook(rt, "init")) {
            made.async_trigger_id = promise.async_id;
        }
        // The reaction runs as its capability's promise, which has an async id only when it is a
        // promise: a subclass's constructor can return any object as the promise, as node's
        // PromiseHook sees no promise there either.
        made.async_id = 0;
        if (effective_capability) |given| {
            if (is_promise(given.promise)) made.async_id = promise_of(given.promise).async_id;
        }
        reactions[position] = object_layout.value_of_object(&made.object);
    }
    switch (promise.state) {
        promise_state.pending => {
            const needed = promise.reaction_count + 2;
            if (promise.reactions == 0) {
                promise.reactions = value_array.allocate_value_array(rt, 4);
            } else if (value_array.capacity_of(promise.reactions) < needed) {
                promise.reactions = value_array.grow_value_array(rt, promise.reactions, promise.reaction_count, needed);
            }
            const values = value_array.values_of(promise.reactions);
            values[promise.reaction_count] = reactions[0];
            values[promise.reaction_count + 1] = reactions[1];
            promise.reaction_count = needed;
        },
        promise_state.fulfilled => {
            enqueue_job(rt, reaction_job(reactions[0], promise.result));
        },
        else => {
            if (promise.is_handled == 0) {
                untrack_rejection(rt, promise_value);
            }
            enqueue_job(rt, reaction_job(reactions[1], promise.result));
        },
    }
    promise.is_handled = 1;
}

//
// HostPromiseRejectionTracker's "handle" operation: forgets a rejected promise once a handler
// is added.
//
pub fn untrack_rejection(rt: *Runtime, promise_value: Value) void {
    const list = &rt.unhandled_rejections;
    for (list.items, 0..) |tracked, position| {
        if (tracked == promise_value) {
            _ = list.orderedRemove(position);
            return;
        }
    }
}

//
// Makes the job that runs a promise reaction, carrying the context captured where
// the reaction was registered. The execution id is the derived promise's, which
// node reports only while a hook is enabled; without one it reports 0 in a reaction,
// so run_job decides from the hooks then enabled.
//
pub fn reaction_job(reaction: Value, result: Value) runtime_state.Job {
    const layout = object_layout.layout_of(PromiseReactionObject, reaction);
    return .{
        .kind = runtime_state.job_kind.promise_reaction,
        .first = reaction,
        .second = result,
        .third = undefined_value,
        .async_context = layout.async_context,
        .async_id = layout.async_id,
        .async_trigger_id = layout.async_trigger_id,
        .async_resource = layout.capability_promise,
    };
}

//
// Queues a job.
//
pub fn enqueue_job(rt: *Runtime, job: runtime_state.Job) void {
    rt.jobs.append(runtime_state.system_allocator(rt), job) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Runs queued jobs in order, jobs they queue included, until the queue is empty. Returns the
// value a job threw that nothing catches (a queueMicrotask callback), else null.
//
pub fn run_jobs(rt: *Runtime) ?Value {
    while (rt.job_queue_head < rt.jobs.items.len) {
        const job = rt.jobs.items[rt.job_queue_head];
        rt.job_queue_head += 1;
        run_job(rt, job) catch {
            return take_exception(rt);
        };
        // An async loop can keep the queue from ever being empty, so the jobs that ran go once
        // they are half of the list, which moves each job that waits once at most on average.
        if (rt.job_queue_head >= 1024 and rt.job_queue_head * 2 >= rt.jobs.items.len) {
            rt.jobs.replaceRangeAssumeCapacity(0, rt.job_queue_head, &.{});
            rt.job_queue_head = 0;
        }
    }
    rt.jobs.clearRetainingCapacity();
    rt.job_queue_head = 0;
    // No WeakRef's target has to live past the end of a job.
    rt.kept_objects.clearRetainingCapacity();
    return null;
}

//
// Runs one job.
//
pub fn run_job(rt: *Runtime, job: runtime_state.Job) Thrown!void {
    var execution_id = job.async_id;
    var trigger_id = job.async_trigger_id;
    var resource = job.async_resource;
    if (job.kind != runtime_state.job_kind.callback) {
        if (!async_context.hooks_enabled(rt)) {
            execution_id = 0;
            trigger_id = 0;
            resource = undefined_value;
        }
    }
    const previous = async_context.enter(rt, .{
        .context = job.async_context,
        .id = execution_id,
        .trigger_id = trigger_id,
        .resource = resource,
    });
    if (execution_id != 0) {
        async_context.notify_before(rt, execution_id);
    }
    const result = run_job_inner(rt, job);
    if (execution_id != 0) {
        async_context.notify_after(rt, execution_id);
    }
    async_context.restore(rt, previous);
    if (job.async_destroy_id != 0) {
        async_context.queue_destroy(rt, job.async_destroy_id);
    }
    return result;
}

//
// Runs one job in the frame run_job entered.
//
pub fn run_job_inner(rt: *Runtime, job: runtime_state.Job) Thrown!void {
    switch (job.kind) {
        runtime_state.job_kind.promise_reaction => {
            return run_reaction_job(rt, job.first, job.second);
        },
        runtime_state.job_kind.promise_resolve_thenable => {
            return run_thenable_job(rt, job.first, job.second, job.third);
        },
        else => {
            _ = try function.call(rt, job.first, undefined_value, &.{});
        },
    }
}

//
// NewPromiseReactionJob: resumes an awaiting coroutine, or calls the handler (passing the
// argument through when there is none) and settles the derived promise with its completion.
//
pub fn run_reaction_job(rt: *Runtime, reaction: Value, argument: Value) Thrown!void {
    const layout = object_layout.layout_of(PromiseReactionObject, reaction);
    const hooked = layout.capability_promise;
    if (rt.promise_hook_before != undefined_value and is_promise(hooked)) {
        run_promise_hook(rt, rt.promise_hook_before, &.{hooked});
    }
    const result = run_reaction_job_inner(rt, reaction, argument);
    if (rt.promise_hook_after != undefined_value and is_promise(hooked)) {
        run_promise_hook(rt, rt.promise_hook_after, &.{hooked});
    }
    return result;
}

//
// Runs a reaction job between the before and after promise hooks.
//
pub fn run_reaction_job_inner(rt: *Runtime, reaction: Value, argument: Value) Thrown!void {
    const layout = object_layout.layout_of(PromiseReactionObject, reaction);
    if (layout.awaiting != undefined_value) {
        const thrown = layout.reaction_type == reaction_type.reject;
        const derived = layout.capability_promise;
        // Only a coroutine awaits, so the coroutine functions are there (function.coroutines).
        function.coroutine_calls().resume_after_await(rt, layout.awaiting, argument, thrown);
        if (derived != undefined_value and is_promise(derived)) {
            if (promise_of(derived).state == promise_state.pending) {
                settle_promise(rt, derived, promise_state.fulfilled, undefined_value);
            }
        }
        return;
    }
    var handler_result = argument;
    var rejected = layout.reaction_type == reaction_type.reject;
    if (layout.handler != undefined_value) {
        if (function.call(rt, layout.handler, undefined_value, &.{argument})) |result| {
            handler_result = result;
            rejected = false;
        } else |_| {
            handler_result = take_exception(rt);
            rejected = true;
        }
    }
    if (layout.capability_promise == undefined_value) {
        if (rejected and layout.handler != undefined_value) {
            return runtime_state.throw_value(rt, handler_result);
        }
        return;
    }
    const capability: Capability = .{ .promise = layout.capability_promise, .resolve = layout.capability_resolve, .reject = layout.capability_reject };
    if (rejected) {
        return reject_capability(rt, capability, handler_result);
    }
    return resolve_capability(rt, capability, handler_result);
}

//
// NewPromiseResolveThenableJob: calls `then` on the thenable with new resolving functions for the
// promise, rejecting it when `then` throws.
//
pub fn run_thenable_job(rt: *Runtime, promise_value: Value, thenable: Value, then: Value) Thrown!void {
    if (rt.promise_hook_before != undefined_value) {
        run_promise_hook(rt, rt.promise_hook_before, &.{promise_value});
    }
    const result = run_thenable_job_inner(rt, promise_value, thenable, then);
    if (rt.promise_hook_after != undefined_value) {
        run_promise_hook(rt, rt.promise_hook_after, &.{promise_value});
    }
    return result;
}

//
// Runs a thenable job between the before and after promise hooks.
//
pub fn run_thenable_job_inner(rt: *Runtime, promise_value: Value, thenable: Value, then: Value) Thrown!void {
    const resolving = create_resolving_functions(rt, promise_value);
    _ = function.call(rt, then, thenable, &resolving) catch {
        const reason = take_exception(rt);
        _ = try function.call(rt, resolving[1], undefined_value, &.{reason});
    };
}

test {
    _ = @import("promise.test.zig");
}
