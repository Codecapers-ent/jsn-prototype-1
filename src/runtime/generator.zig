//
// Generators and async generators: making the generator object at the call, next/throw/return
// (GeneratorResume and the async generator request queue), `yield` and `yield*` from inside the
// body, and iterator result objects.
//

const std = @import("std");
const async_function = @import("async-function.zig");
const conversions = @import("conversions.zig");
const coroutine = @import("coroutine.zig");
const errors = @import("errors.zig");
const function = @import("function.zig");
const function_info = @import("function-info.zig");
const iteration = @import("iteration.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const promise = @import("promise.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const CoroutineObject = object_layout.CoroutineObject;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const generator_state = object_layout.generator_state;
const transfer_kind = object_layout.transfer_kind;
const undefined_value = value_module.undefined_value;

//
// The words of one queued async generator request: its kind, its value and its promise.
//
pub const request_words: u64 = 3;

//
// Calls a generator or async generator function (EvaluateGeneratorBody and
// EvaluateAsyncGeneratorBody): binds the parameters, then makes the generator object, whose
// prototype is the function's `prototype` (or the intrinsic generator prototype). The rest of the
// body runs at the first next().
//
// A function whose parameter list is simple has nothing to bind that anyone could see, so its
// body starts at the first next(), parameters and all, and its object is made at once. Any other
// starts its coroutine here and runs the prologue up to jsn_generator_start, which the compiler
// puts after the parameters and the hoisted functions, so an error in a default or a pattern is
// thrown by the call, and the `prototype` is read after the parameters, as the specification
// orders them.
//
pub fn create_generator(rt: *Runtime, callee: Value, this: Value, arguments: []const Value, is_async: bool) Thrown!Value {
    // Code that makes a generator keeps the coroutine functions its awaits resume through.
    std.mem.doNotOptimizeAway(&function.kept_coroutines);
    var fallback: runtime_state.Intrinsic = .generator_prototype;
    var class: object_layout.ObjectClass = .generator;
    if (is_async) {
        fallback = .async_generator_prototype;
        class = .async_generator;
    }
    if (!binds_parameters_at_call(callee)) {
        const prototype = try function.prototype_from_constructor_in(rt, callee, .iterator, fallback);
        const made = async_function.create_coroutine_object(rt, class, prototype, callee, this, arguments);
        return object_layout.value_of_object(&made.object);
    }
    const made = async_function.create_coroutine_object(rt, class, value_module.null_value, callee, this, arguments);
    const owner = object_layout.value_of_object(&made.object);
    made.state = generator_state.starting;
    async_function.run_coroutine(rt, owner);
    if (made.state == generator_state.completed) {
        assert(made.transfer_kind == transfer_kind.throw);
        const thrown = made.transfer;
        made.transfer = undefined_value;
        return runtime_state.throw_value(rt, thrown);
    }
    assert(made.state == generator_state.suspended_start);
    made.object.prototype = try function.prototype_from_constructor_in(rt, callee, .iterator, fallback);
    return owner;
}

//
// Returns whether a generator or async generator function binds its parameters at its call,
// which every function whose parameter list is not simple does, as create_generator explains.
//
pub fn binds_parameters_at_call(callee: Value) bool {
    const layout = function.function_of(callee);
    assert(layout.info != 0);
    const info: *const function_info.FunctionInfo = @ptrFromInt(layout.info);
    return info.flags & function_info.flag_simple_parameters == 0;
}

//
// jsn_generator_start: the end of the prologue of a generator or async generator whose
// parameters were bound at its call. Suspends the coroutine create_generator started, and returns
// when the first next() resumes it. A throw() or return() before then completes the generator
// without resuming it.
//
pub fn generator_start(rt: *Runtime) void {
    const owner = async_function.current_owner(rt) orelse unreachable;
    const layout = object_layout.layout_of(CoroutineObject, owner);
    assert(layout.state == generator_state.starting);
    layout.state = generator_state.suspended_start;
    coroutine.suspend_coroutine(rt);
    assert(layout.state == generator_state.executing);
    assert(layout.transfer_kind == transfer_kind.normal);
    layout.transfer = undefined_value;
}

//
// Completes a generator that has not started, for a throw() or return() that comes first. Its
// coroutine, when create_generator started it, is suspended at jsn_generator_start and never runs
// again, so its stack goes back to the pool.
//
pub fn __complete_unstarted(rt: *Runtime, layout: *CoroutineObject) void {
    assert(layout.state == generator_state.suspended_start);
    layout.state = generator_state.completed;
    if (layout.coroutine != 0) {
        coroutine.release_coroutine(rt, layout.coroutine);
        layout.coroutine = 0;
    }
}

//
// CreateIterResultObject: `{ value, done }`.
//
pub fn create_iter_result(rt: *Runtime, value: Value, done: bool) Value {
    const result = object.create_plain_object(rt);
    object.add_property(rt, result, runtime_state.name_value(rt, .value), value, undefined_value, property_table.attribute.default_data);
    object.add_property(rt, result, runtime_state.name_value(rt, .done), value_module.from_boolean(done), undefined_value, property_table.attribute.default_data);
    return result;
}

//
// GeneratorResume and GeneratorResumeAbrupt: runs a generator with a normal, throw or return
// completion and returns the iterator result of where it stopped.
//
pub fn generator_resume(rt: *Runtime, generator_value: Value, kind: u64, value: Value, method: []const u8) Thrown!Value {
    if (!value_module.is_object(generator_value) or object_layout.class_of(generator_value) != .generator) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Method ");
        errors.append_text(rt, &message, method);
        errors.append_text(rt, &message, " called on incompatible receiver ");
        errors.append_plain_value(rt, &message, generator_value);
        return errors.throw_built(rt, .type_error, &message);
    }
    const layout = object_layout.layout_of(CoroutineObject, generator_value);
    if (layout.state == generator_state.executing) {
        return errors.throw_type_error(rt, "Generator is already running");
    }
    if (layout.state == generator_state.suspended_start and kind != transfer_kind.normal) {
        __complete_unstarted(rt, layout);
    }
    if (layout.state == generator_state.completed) {
        if (kind == transfer_kind.throw) {
            return runtime_state.throw_value(rt, value);
        }
        if (kind == transfer_kind.@"return") {
            return create_iter_result(rt, value, true);
        }
        return create_iter_result(rt, undefined_value, true);
    }
    layout.transfer = value;
    layout.transfer_kind = kind;
    layout.state = generator_state.executing;
    async_function.run_coroutine(rt, generator_value);
    if (layout.state == generator_state.suspended_yield) {
        if (layout.transfer_kind == transfer_kind.iterator_result) {
            return layout.transfer;
        }
        return create_iter_result(rt, layout.transfer, false);
    }
    assert(layout.state == generator_state.completed);
    if (layout.transfer_kind == transfer_kind.throw) {
        const thrown = layout.transfer;
        layout.transfer = undefined_value;
        return runtime_state.throw_value(rt, thrown);
    }
    const result = layout.transfer;
    layout.transfer = undefined_value;
    return create_iter_result(rt, result, true);
}

//
// Returns the coroutine object running the current body, or throws when `yield` runs outside a
// generator.
//
pub fn __current_generator(rt: *Runtime) Thrown!Value {
    const owner = async_function.current_owner(rt) orelse {
        return errors.throw_syntax_error(rt, "yield is only valid in generator functions");
    };
    return owner;
}

//
// Suspends a generator's body after a yield with the value (or inner result) given, and returns
// when the generator is resumed; the resumption is left in its transfer fields.
//
pub fn __suspend_yield(rt: *Runtime, owner: Value, value: Value, kind: u64) void {
    const layout = object_layout.layout_of(CoroutineObject, owner);
    layout.transfer = value;
    layout.transfer_kind = kind;
    layout.state = generator_state.suspended_yield;
    coroutine.suspend_coroutine(rt);
    assert(layout.state == generator_state.executing);
}

//
// Turns a resumption into the result of `yield`: the value of next(), a throw for throw(), and a
// pending return completion for return().
//
pub fn unwrap_resumption(rt: *Runtime, owner: Value) Thrown!Value {
    const layout = object_layout.layout_of(CoroutineObject, owner);
    const value = layout.transfer;
    layout.transfer = undefined_value;
    switch (layout.transfer_kind) {
        transfer_kind.throw => {
            return runtime_state.throw_value(rt, value);
        },
        transfer_kind.@"return" => {
            return throw_return(rt, value);
        },
        else => {
            return value;
        },
    }
}

//
// Starts a return completion: the value is pending like an exception, with the flag that makes
// catch blocks pass it on and the body's end finish the generator with it.
//
pub fn throw_return(rt: *Runtime, value: Value) Thrown {
    rt.pending_exception = value;
    rt.pending_is_return = 1;
    return error.Thrown;
}

//
// `yield value` inside a generator or async generator body.
//
pub fn yield_value(rt: *Runtime, value: Value) Thrown!Value {
    const owner = try __current_generator(rt);
    if (object_layout.class_of(owner) == .async_generator) {
        const awaited = try async_function.await_value(rt, value);
        return async_generator_yield(rt, owner, awaited);
    }
    __suspend_yield(rt, owner, value, transfer_kind.normal);
    return unwrap_resumption(rt, owner);
}

//
// `yield* iterable`: passes next/throw/return through to the inner iterator until it is done,
// and returns its final value.
//
pub fn yield_delegate(rt: *Runtime, iterable: Value) Thrown!Value {
    const owner = try __current_generator(rt);
    const is_async = object_layout.class_of(owner) == .async_generator;
    const record_value = try iteration.get_iterator_from_method(rt, iterable, is_async);
    const record = object_layout.layout_of(object_layout.IteratorRecordObject, record_value);
    const iterator = record.iterator;
    var received_kind = transfer_kind.normal;
    var received = undefined_value;
    while (true) {
        var inner = undefined_value;
        switch (received_kind) {
            transfer_kind.normal => {
                inner = try function.call(rt, record.next_method, iterator, &.{received});
            },
            transfer_kind.throw => {
                const throw_method = try conversions.get_method(rt, iterator, runtime_state.name_value(rt, .throw));
                if (throw_method == undefined_value) {
                    try iteration.close_iterator(rt, record_value);
                    return errors.throw_type_error(rt, "The iterator does not provide a 'throw' method");
                }
                inner = try function.call(rt, throw_method, iterator, &.{received});
            },
            else => {
                const return_method = try conversions.get_method(rt, iterator, runtime_state.name_value(rt, .@"return"));
                if (return_method == undefined_value) {
                    var value = received;
                    if (is_async) {
                        value = try async_function.await_value(rt, value);
                    }
                    return throw_return(rt, value);
                }
                inner = try function.call(rt, return_method, iterator, &.{received});
            },
        }
        if (record.is_async == iteration.record_async) {
            inner = try async_function.await_value(rt, inner);
        }
        if (!value_module.is_object(inner)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Iterator result ");
            errors.append_value(rt, &message, inner);
            errors.append_text(rt, &message, " is not an object");
            return errors.throw_built(rt, .type_error, &message);
        }
        const done = conversions.to_boolean(try object.get_named(rt, inner, .done));
        if (done) {
            var value = try object.get_named(rt, inner, .value);
            if (record.is_async == iteration.record_sync_as_async) {
                value = try async_function.await_value(rt, value);
            }
            if (received_kind == transfer_kind.@"return") {
                return throw_return(rt, value);
            }
            return value;
        }
        if (is_async) {
            var value = try object.get_named(rt, inner, .value);
            if (record.is_async == iteration.record_sync_as_async) {
                //
                // AsyncFromSyncIteratorContinuation closes the sync iterator when the value it
                // gave for next() or throw() cannot be awaited or is a rejected promise.
                //
                value = async_function.await_value(rt, value) catch {
                    if (received_kind != transfer_kind.@"return") {
                        iteration.close_on_throw(rt, record_value);
                    }
                    return error.Thrown;
                };
            }
            received = try __async_generator_yield_raw(rt, owner, value, &received_kind);
        } else {
            __suspend_yield(rt, owner, inner, transfer_kind.iterator_result);
            const layout = object_layout.layout_of(CoroutineObject, owner);
            received_kind = layout.transfer_kind;
            received = layout.transfer;
            layout.transfer = undefined_value;
        }
    }
}

//
// AsyncGeneratorYield: completes the current request with `{ value, done: false }`, then takes
// the next request's completion at once when one is queued, else suspends until one comes.
// Returns the resumption as `yield` sees it.
//
pub fn async_generator_yield(rt: *Runtime, owner: Value, value: Value) Thrown!Value {
    var kind: u64 = transfer_kind.normal;
    const received = try __async_generator_yield_raw(rt, owner, value, &kind);
    switch (kind) {
        transfer_kind.throw => {
            return runtime_state.throw_value(rt, received);
        },
        transfer_kind.@"return" => {
            return throw_return(rt, received);
        },
        else => {
            return received;
        },
    }
}

//
// The steps of AsyncGeneratorYield up to AsyncGeneratorUnwrapYieldResumption, returning the
// resumption's kind through `kind`; a return's value is awaited.
//
pub fn __async_generator_yield_raw(rt: *Runtime, owner: Value, value: Value, kind: *u64) Thrown!Value {
    const layout = object_layout.layout_of(CoroutineObject, owner);
    layout.state = generator_state.suspended_yield;
    async_generator_complete_step(rt, owner, false, value, false);
    if (layout.queue_count > 0) {
        const head = value_array.values_of(layout.queue)[0..request_words];
        layout.state = generator_state.executing;
        layout.transfer_kind = @intFromFloat(value_module.to_number_unchecked(head[0]));
        layout.transfer = head[1];
    } else {
        coroutine.suspend_coroutine(rt);
    }
    kind.* = layout.transfer_kind;
    const received = layout.transfer;
    layout.transfer = undefined_value;
    if (kind.* != transfer_kind.@"return") {
        return received;
    }
    return async_function.await_value(rt, received);
}

//
// AsyncGenerator.prototype.next/throw/return: queues the request and returns its promise,
// running the generator when it is idle. A receiver that is not an async generator gets a
// rejected promise.
//
pub fn async_generator_enqueue(rt: *Runtime, generator_value: Value, kind: u64, value: Value) Value {
    const result = promise.create_intrinsic_promise(rt);
    if (!value_module.is_object(generator_value) or object_layout.class_of(generator_value) != .async_generator) {
        const reason = errors.create_error(rt, .type_error, "AsyncGenerator method called on incompatible receiver");
        promise.reject_promise(rt, result, reason);
        return result;
    }
    const layout = object_layout.layout_of(CoroutineObject, generator_value);
    const needed = (layout.queue_count + 1) * request_words;
    if (layout.queue == 0) {
        layout.queue = value_array.allocate_value_array(rt, request_words * 2);
    } else if (value_array.capacity_of(layout.queue) < needed) {
        layout.queue = value_array.grow_value_array(rt, layout.queue, layout.queue_count * request_words, needed);
    }
    const slot = value_array.values_of(layout.queue)[layout.queue_count * request_words ..][0..request_words];
    slot[0] = value_module.from_number(@floatFromInt(kind));
    slot[1] = value;
    slot[2] = result;
    layout.queue_count += 1;
    if (layout.state != generator_state.executing and layout.state != generator_state.awaiting_return) {
        async_generator_drain(rt, generator_value);
    }
    return result;
}

//
// AsyncGeneratorResumeNext / DrainQueue: serves queued requests while the generator is idle:
// resumes it for a request it can take, completes requests of a finished generator, and awaits
// the value of a return() on a finished generator.
//
pub fn async_generator_drain(rt: *Runtime, generator_value: Value) void {
    const layout = object_layout.layout_of(CoroutineObject, generator_value);
    while (layout.queue_count > 0) {
        if (layout.state == generator_state.executing or layout.state == generator_state.awaiting_return) {
            return;
        }
        const head = value_array.values_of(layout.queue)[0..request_words];
        const kind: u64 = @intFromFloat(value_module.to_number_unchecked(head[0]));
        const value = head[1];
        if (kind != transfer_kind.normal and layout.state == generator_state.suspended_start) {
            __complete_unstarted(rt, layout);
        }
        if (layout.state == generator_state.completed) {
            if (kind == transfer_kind.@"return") {
                __async_generator_await_return(rt, generator_value, value);
                return;
            }
            if (kind == transfer_kind.throw) {
                async_generator_complete_step(rt, generator_value, true, value, true);
            } else {
                async_generator_complete_step(rt, generator_value, false, undefined_value, true);
            }
            continue;
        }
        layout.transfer = value;
        layout.transfer_kind = kind;
        layout.state = generator_state.executing;
        async_function.run_coroutine(rt, generator_value);
        return;
    }
}

//
// AsyncGeneratorAwaitReturn: waits for the value of a return() on a finished generator, then
// completes the request with it (or with the rejection) and drains the queue.
//
pub fn __async_generator_await_return(rt: *Runtime, generator_value: Value, value: Value) void {
    const layout = object_layout.layout_of(CoroutineObject, generator_value);
    layout.state = generator_state.awaiting_return;
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const awaited = promise.promise_resolve(rt, constructor, value) catch {
        layout.state = generator_state.completed;
        async_generator_complete_step(rt, generator_value, true, promise.take_exception(rt), true);
        return async_generator_drain(rt, generator_value);
    };
    const empty = runtime_state.name_value(rt, .empty);
    const on_fulfilled = function.create_native_function(rt, &__async_generator_return_settled, empty, 1, .{});
    const on_rejected = function.create_native_function(rt, &__async_generator_return_settled, empty, 1, .{});
    function.function_of(on_fulfilled).slots[0] = generator_value;
    function.function_of(on_fulfilled).slots[1] = value_module.false_value;
    function.function_of(on_rejected).slots[0] = generator_value;
    function.function_of(on_rejected).slots[1] = value_module.true_value;
    promise.perform_then(rt, awaited, on_fulfilled, on_rejected, null, undefined_value);
}

//
// The reaction of AsyncGeneratorAwaitReturn: completes the return request with the settled
// value (slot 1 is true for a rejection) and drains the queue.
//
pub fn __async_generator_return_settled(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = new_target;
    const slots = function.function_of(callee).slots;
    const generator_value = slots[0];
    const layout = object_layout.layout_of(CoroutineObject, generator_value);
    layout.state = generator_state.completed;
    const value = function.argument_at(function.arguments_slice(argument_count, arguments), 0);
    async_generator_complete_step(rt, generator_value, slots[1] == value_module.true_value, value, true);
    async_generator_drain(rt, generator_value);
    return undefined_value;
}

//
// AsyncGeneratorCompleteStep: takes the oldest request off the queue and settles its promise:
// rejects it for a throw, else resolves it with `{ value, done }`.
//
pub fn async_generator_complete_step(rt: *Runtime, generator_value: Value, thrown: bool, value: Value, done: bool) void {
    const layout = object_layout.layout_of(CoroutineObject, generator_value);
    assert(layout.queue_count > 0);
    const values = value_array.values_of(layout.queue);
    const result_promise = values[2];
    const remaining = (layout.queue_count - 1) * request_words;
    std.mem.copyForwards(Value, values[0..remaining], values[request_words..][0..remaining]);
    @memset(values[remaining..][0..request_words], undefined_value);
    layout.queue_count -= 1;
    if (thrown) {
        promise.reject_promise(rt, result_promise, value);
        return;
    }
    promise.fulfill_promise(rt, result_promise, create_iter_result(rt, value, done));
}

test {
    _ = @import("generator.test.zig");
}
