//
// Tests promise.zig.
//

const std = @import("std");
const function = @import("function.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const promise = @import("promise.zig");
const runtime_state = @import("runtime-state.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const state = object_layout.promise_state;
const undefined_value = value_module.undefined_value;

var seen: Value = 0;

fn on_settled(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ rt, callee, this, new_target };
    seen = if (argument_count > 0) arguments[0] else undefined_value;
    return value_module.from_number(42);
}

fn throws(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ callee, this, argument_count, arguments, new_target };
    return runtime_state.result_of(runtime_state.throw_value(rt, value_module.from_number(13)));
}

fn native(rt: *Runtime, code: anytype) Value {
    return function.create_native_function(rt, code, function.native_name(rt, "f"), 1, .{});
}

fn number_of(value: Value) f64 {
    return value_module.to_number_unchecked(value);
}

test "fulfill, reject and resolve settle once" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const made = promise.create_intrinsic_promise(rt);
    try testing.expect(promise.is_promise(made));
    try testing.expect(!promise.is_promise(undefined_value));
    try testing.expect(!promise.is_promise(test_runtime.text(rt, "p")));
    promise.resolve_promise(rt, made, value_module.from_number(1));
    try testing.expectEqual(state.fulfilled, promise.promise_of(made).state);
    try testing.expectEqual(@as(f64, 1), number_of(promise.promise_of(made).result));

    // Self-resolution rejects with a TypeError.
    const cycle = promise.create_intrinsic_promise(rt);
    promise.resolve_promise(rt, cycle, cycle);
    try testing.expectEqual(state.rejected, promise.promise_of(cycle).state);
    promise.untrack_rejection(rt, cycle);
    try testing.expectEqual(@as(usize, 0), rt.unhandled_rejections.items.len);

    // A plain object without a callable then fulfills with the object.
    const plain = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const with_plain = promise.create_intrinsic_promise(rt);
    promise.resolve_promise(rt, with_plain, plain);
    try testing.expectEqual(plain, promise.promise_of(with_plain).result);

    // A thenable queues a job that calls its then.
    const then_able = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    try object.set_property(rt, then_able, object.key_from_bytes(rt, "then"), native(rt, &throws));
    const via_thenable = promise.create_intrinsic_promise(rt);
    promise.resolve_promise(rt, via_thenable, then_able);
    try testing.expectEqual(state.pending, promise.promise_of(via_thenable).state);
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try testing.expectEqual(state.rejected, promise.promise_of(via_thenable).state);
    try testing.expectEqual(@as(f64, 13), number_of(promise.promise_of(via_thenable).result));
    promise.untrack_rejection(rt, via_thenable);

    // Another promise as the resolution adopts its state.
    const adopted = promise.create_intrinsic_promise(rt);
    promise.resolve_promise(rt, adopted, made);
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try testing.expectEqual(state.fulfilled, promise.promise_of(adopted).state);
}

test "resolving functions run once, then reactions and capabilities" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const made = promise.create_intrinsic_promise(rt);
    const pair = promise.create_resolving_functions(rt, made);
    _ = try function.call(rt, pair[0], undefined_value, &.{value_module.from_number(5)});
    _ = try function.call(rt, pair[1], undefined_value, &.{value_module.from_number(6)});
    _ = try function.call(rt, pair[0], undefined_value, &.{});
    try testing.expectEqual(@as(f64, 5), number_of(promise.promise_of(made).result));

    const rejected = promise.create_intrinsic_promise(rt);
    const rejecters = promise.create_resolving_functions(rt, rejected);
    _ = try function.call(rt, rejecters[1], undefined_value, &.{});
    try testing.expectEqual(state.rejected, promise.promise_of(rejected).state);

    // then on a settled and a pending promise, with a capability from the intrinsic constructor.
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const capability = try promise.new_capability(rt, constructor);
    seen = 0;
    promise.perform_then(rt, made, native(rt, &on_settled), undefined_value, capability, undefined_value);
    promise.perform_then(rt, rejected, undefined_value, native(rt, &on_settled), null, undefined_value);
    const pending = promise.create_intrinsic_promise(rt);
    const pending_capability = try promise.new_capability(rt, constructor);
    promise.perform_then(rt, pending, native(rt, &throws), undefined_value, pending_capability, undefined_value);
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try testing.expectEqual(state.fulfilled, promise.promise_of(capability.promise).state);
    try testing.expectEqual(@as(f64, 42), number_of(promise.promise_of(capability.promise).result));
    promise.fulfill_promise(rt, pending, value_module.from_number(1));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try testing.expectEqual(state.rejected, promise.promise_of(pending_capability.promise).state);
    promise.untrack_rejection(rt, pending_capability.promise);
    rt.unhandled_rejections.clearRetainingCapacity();

    // A non-constructor is refused; a derived constructor goes through the executor.
    try testing.expectError(error.Thrown, promise.new_capability(rt, value_module.from_number(1)));
    _ = promise.take_exception(rt);
    const generic = try promise.new_capability(rt, test_runtime.lookup(rt, "Promise"));
    try promise.resolve_capability(rt, generic, value_module.from_number(2));
    const other = try promise.new_capability(rt, constructor);
    try promise.reject_capability(rt, other, value_module.from_number(3));
    promise.untrack_rejection(rt, other.promise);

    // PromiseResolve returns a promise of the constructor as is and wraps anything else.
    try testing.expectEqual(made, try promise.promise_resolve(rt, constructor, made));
    const wrapped = try promise.promise_resolve(rt, constructor, value_module.from_number(8));
    try testing.expect(promise.is_promise(wrapped));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
}

//
// How many more times `queues_itself` does so.
//
var requeues_left: u32 = 0;

fn queues_itself(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = .{ this, argument_count, arguments, new_target };
    if (requeues_left > 0) {
        requeues_left -= 1;
        promise.enqueue_job(rt, .{ .kind = runtime_state.job_kind.callback, .first = callee, .second = undefined_value, .third = undefined_value });
    }
    return undefined_value;
}

test "a chain of jobs that each queue the next keeps only a few of those that ran" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    requeues_left = 20000;
    promise.enqueue_job(rt, .{ .kind = runtime_state.job_kind.callback, .first = native(rt, &queues_itself), .second = undefined_value, .third = undefined_value });
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    try testing.expectEqual(0, requeues_left);
    try testing.expect(rt.jobs.capacity < 4096);
}

test "a queued function job that throws stops run_jobs" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    promise.enqueue_job(rt, .{ .kind = runtime_state.job_kind.callback, .first = native(rt, &throws), .second = undefined_value, .third = undefined_value });
    promise.enqueue_job(rt, .{ .kind = runtime_state.job_kind.callback, .first = native(rt, &on_settled), .second = undefined_value, .third = undefined_value });
    const thrown = promise.run_jobs(rt);
    try testing.expectEqual(@as(f64, 13), number_of(thrown.?));
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
}
