//
// Runs function bodies on coroutines: async functions (and async module bodies), whose call
// returns a promise, and the shared machinery generators use: making the coroutine object,
// resuming it, the entry function that runs the compiled body, and `await`.
//

const std = @import("std");
const coroutine = @import("coroutine.zig");
const errors = @import("errors.zig");
const function = @import("function.zig");
const generator = @import("generator.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const promise = @import("promise.zig");
const runtime_state = @import("runtime-state.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const CoroutineObject = object_layout.CoroutineObject;
const ObjectClass = object_layout.ObjectClass;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const generator_state = object_layout.generator_state;
const transfer_kind = object_layout.transfer_kind;
const undefined_value = value_module.undefined_value;

//
// Makes a coroutine object of a class for a call of `callee`, keeping a copy of the arguments.
// Its coroutine is made when it first runs.
//
pub fn create_coroutine_object(rt: *Runtime, class: ObjectClass, prototype: Value, callee: Value, this: Value, arguments: []const Value) *CoroutineObject {
    const made = object.allocate_object(rt, CoroutineObject, class, prototype);
    made.coroutine = 0;
    made.state = generator_state.suspended_start;
    made.function = callee;
    made.this = this;
    made.arguments = 0;
    made.argument_count = arguments.len;
    if (arguments.len > 0) {
        made.arguments = value_array.value_array_from(rt, arguments);
    }
    made.promise = undefined_value;
    made.queue = 0;
    made.queue_count = 0;
    made.transfer = undefined_value;
    made.transfer_kind = transfer_kind.normal;
    return made;
}

//
// Calls an async function: runs its body on a new coroutine until its first `await`, and returns
// the promise its completion settles.
//
pub fn start_async_function(rt: *Runtime, callee: Value, this: Value, arguments: []const Value) Thrown!Value {
    // Code that starts an async function keeps the coroutine functions its awaits resume through.
    std.mem.doNotOptimizeAway(&function.kept_coroutines);
    const made = create_coroutine_object(rt, .async_function, value_module.null_value, callee, this, arguments);
    made.promise = promise.create_intrinsic_promise(rt);
    made.state = generator_state.executing;
    const owner = object_layout.value_of_object(&made.object);
    run_coroutine(rt, owner);
    return made.promise;
}

//
// Resumes a coroutine object's coroutine (making it on first use) until it suspends or finishes.
// A finished coroutine's stack goes back to the pool; a finished async generator then serves
// the requests still queued.
//
pub fn run_coroutine(rt: *Runtime, owner: Value) void {
    const layout = object_layout.layout_of(CoroutineObject, owner);
    if (layout.coroutine == 0) {
        layout.coroutine = coroutine.create_coroutine(rt, &coroutine_entry, owner);
        const record: *coroutine.Coroutine = @ptrFromInt(layout.coroutine);
        record.owner = owner;
    }
    coroutine.resume_coroutine(rt, layout.coroutine);
    if (!coroutine.is_finished(layout.coroutine)) {
        return;
    }
    coroutine.release_coroutine(rt, layout.coroutine);
    layout.coroutine = 0;
    if (object_layout.class_of(owner) == .async_generator) {
        generator.async_generator_drain(rt, owner);
    }
}

//
// The first function a coroutine runs: calls the compiled body with the saved `this` and
// arguments, records how it completed for the class of its object, and finishes.
//
pub fn coroutine_entry(rt: *Runtime, owner: u64) callconv(coroutine.switch_call) noreturn {
    const layout = object_layout.layout_of(CoroutineObject, owner);
    var arguments: []const Value = &.{};
    if (layout.arguments != 0) {
        arguments = value_array.values_of(layout.arguments)[0..layout.argument_count];
    }
    var completion_kind = transfer_kind.normal;
    var completion = undefined_value;
    if (function.invoke_code(rt, layout.function, layout.this, arguments, undefined_value)) |result| {
        completion = result;
    } else |_| {
        if (rt.pending_is_return != 0) {
            completion = promise.take_exception(rt);
            completion_kind = transfer_kind.@"return";
        } else {
            completion = promise.take_exception(rt);
            completion_kind = transfer_kind.throw;
        }
    }
    finish_body(rt, owner, completion_kind, completion);
    coroutine.finish_coroutine(rt);
}

//
// Records a body's completion: settles an async function's promise, completes an async
// generator's current request, or leaves a generator's result in its transfer fields, as it
// does for a generator whose parameters threw while its call bound them. A return
// completion (generator return() reaching the end) counts as normal, without the await an async
// generator's own `return` does.
//
pub fn finish_body(rt: *Runtime, owner: Value, kind: u64, completion: Value) void {
    const layout = object_layout.layout_of(CoroutineObject, owner);
    var completion_kind = kind;
    const value = completion;
    // A generator's parameters threw at its call, before any request: the call throws it.
    if (layout.state == generator_state.starting) {
        assert(completion_kind == transfer_kind.throw);
        layout.state = generator_state.completed;
        layout.transfer = value;
        layout.transfer_kind = completion_kind;
        return;
    }
    switch (object_layout.class_of(owner)) {
        .async_function => {
            layout.state = generator_state.completed;
            if (completion_kind == transfer_kind.throw) {
                promise.reject_promise(rt, layout.promise, value);
            } else {
                promise.resolve_promise(rt, layout.promise, value);
            }
        },
        .async_generator => {
            // A `return value` statement has already awaited its value, as compiled code does
            // it where the statement stands, so the body's completion settles the request as it is.
            layout.state = generator_state.completed;
            if (completion_kind == transfer_kind.@"return") {
                completion_kind = transfer_kind.normal;
            }
            generator.async_generator_complete_step(rt, owner, completion_kind == transfer_kind.throw, value, true);
        },
        else => {
            layout.state = generator_state.completed;
            layout.transfer = value;
            layout.transfer_kind = completion_kind;
            if (completion_kind == transfer_kind.@"return") {
                layout.transfer_kind = transfer_kind.normal;
            }
        },
    }
}

//
// Returns the coroutine object of the running coroutine, or null on the native stack.
//
pub fn current_owner(rt: *Runtime) ?Value {
    if (rt.current_coroutine == 0) {
        return null;
    }
    const record: *const coroutine.Coroutine = @ptrFromInt(rt.current_coroutine);
    assert(record.owner != 0);
    return record.owner;
}

//
// Await: suspends the running coroutine until the promise for `value` settles, then returns its
// value or throws its reason.
//
pub fn await_value(rt: *Runtime, value: Value) Thrown!Value {
    const owner = current_owner(rt) orelse {
        return errors.throw_syntax_error(rt, "await is only valid in async functions and the top level bodies of modules");
    };
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    // A promise the await makes for a value that is none is derived, for the init promise
    // hook, from the promise of the async function that awaits, as V8 makes it.
    const outer = object_layout.layout_of(CoroutineObject, owner).promise;
    if (promise.is_promise(outer)) {
        rt.promise_hook_parent = outer;
    }
    const awaited = promise.promise_resolve(rt, constructor, value) catch |err| {
        rt.promise_hook_parent = undefined_value;
        return err;
    };
    rt.promise_hook_parent = undefined_value;
    promise.perform_then(rt, awaited, undefined_value, undefined_value, null, owner);
    coroutine.suspend_coroutine(rt);
    const layout = object_layout.layout_of(CoroutineObject, owner);
    if (layout.transfer_kind == transfer_kind.throw) {
        return runtime_state.throw_value(rt, layout.transfer);
    }
    return layout.transfer;
}

//
// Resumes a coroutine suspended in await with the settled value, as a throw when the promise was
// rejected. Called by the promise reaction job.
//
pub fn resume_after_await(rt: *Runtime, owner: Value, value: Value, thrown: bool) void {
    const layout = object_layout.layout_of(CoroutineObject, owner);
    assert(layout.coroutine != 0);
    layout.transfer = value;
    layout.transfer_kind = transfer_kind.normal;
    if (thrown) {
        layout.transfer_kind = transfer_kind.throw;
    }
    run_coroutine(rt, owner);
}

test {
    _ = @import("async-function.test.zig");
}
