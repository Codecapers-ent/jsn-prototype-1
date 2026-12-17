//
// Tests for disposable-stack.zig, through the shared test runtime.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const call = test_runtime.call;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// A native function that records how it was called, and throws its first argument when it is
// a string.
//
fn record_call(rt: *Runtime, native: *const NativeCall) Thrown!Value {
    const calls = define.slots_of(native.callee)[0];
    array.append(rt, calls, native.this);
    array.append(rt, calls, number(@floatFromInt(native.arguments.len)));
    const first = define.argument(native, 0);
    array.append(rt, calls, first);
    if (value_module.is_string(first)) {
        return runtime_state.throw_value(rt, first);
    }
    return number(9);
}

//
// Makes the recording function, which keeps its array of calls in its first slot:
// [this, argument count, first argument] for each call.
//
fn recorder(rt: *Runtime) Value {
    const made = define.create_function(rt, record_call, define.key_of(rt, "record"), 0);
    define.slots_of(made)[0] = array.create_array(rt, 0);
    return made;
}

//
// The calls a recording function has recorded.
//
fn calls_of(record: Value) []Value {
    return array.dense_elements_of(define.slots_of(record)[0]);
}

//
// Makes a new DisposableStack; a throw fails the test.
//
fn new_stack(rt: *Runtime) Value {
    return test_runtime.construct(rt, "DisposableStack", &.{}).value;
}

test "use, adopt and defer run last first with their own this and arguments" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record = recorder(rt);
    const stack = new_stack(rt);
    try test_runtime.expect_thrown(rt, call(rt, "DisposableStack", undefined_value, &.{}), "TypeError");
    const resource = object.create_plain_object(rt);
    try object.set_property(rt, resource, runtime_state.well_known_symbol(rt, .dispose), record);
    try test_runtime.expect_value(call(rt, "DisposableStack.prototype.use", stack, &.{resource}), resource);
    try test_runtime.expect_value(call(rt, "DisposableStack.prototype.use", stack, &.{value_module.null_value}), value_module.null_value);
    try test_runtime.expect_number(call(rt, "DisposableStack.prototype.adopt", stack, &.{ number(5), record }), 5);
    try test_runtime.expect_value(call(rt, "DisposableStack.prototype.defer", stack, &.{record}), undefined_value);
    try test_runtime.expect_value(test_runtime.call_getter(rt, "DisposableStack.prototype.disposed", stack), false_value);
    try test_runtime.expect_value(call(rt, "DisposableStack.prototype.dispose", stack, &.{}), undefined_value);
    try test_runtime.expect_value(test_runtime.call_getter(rt, "DisposableStack.prototype.disposed", stack), true_value);
    const expected = [_]Value{ undefined_value, number(0), undefined_value, undefined_value, number(1), number(5), resource, number(0), undefined_value };
    try testing.expectEqualSlices(Value, &expected, calls_of(record));
    try test_runtime.expect_value(call(rt, "DisposableStack.prototype.dispose", stack, &.{}), undefined_value);
    try testing.expectEqual(@as(usize, 9), calls_of(record).len);
}

test "disposing joins thrown errors into SuppressedErrors, newest outermost" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record = recorder(rt);
    const stack = new_stack(rt);
    for ([_][]const u8{ "a", "b", "c" }) |label| {
        _ = try test_runtime.call_value(rt, "DisposableStack.prototype.adopt", stack, &.{ test_runtime.text(rt, label), record });
    }
    const thrown = call(rt, "DisposableStack.prototype.dispose", stack, &.{}).thrown;
    const error_key = object.key_from_bytes(rt, "error");
    const suppressed_key = object.key_from_bytes(rt, "suppressed");
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, thrown, error_key) }, "a");
    const inner = try object.get_property(rt, thrown, suppressed_key);
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, inner, error_key) }, "b");
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, inner, suppressed_key) }, "c");
    const single = new_stack(rt);
    _ = try test_runtime.call_value(rt, "DisposableStack.prototype.adopt", single, &.{ test_runtime.text(rt, "only"), record });
    try test_runtime.expect_text(rt, .{ .value = call(rt, "DisposableStack.prototype.dispose", single, &.{}).thrown }, "only");
}

test "a disposed stack, another receiver or a bad resource throws" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record = recorder(rt);
    const stack = new_stack(rt);
    try test_runtime.expect_thrown(rt, call(rt, "DisposableStack.prototype.use", stack, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "DisposableStack.prototype.use", stack, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "DisposableStack.prototype.adopt", stack, &.{ number(1), number(2) }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "DisposableStack.prototype.defer", stack, &.{number(2)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "DisposableStack.prototype.dispose", number(1), &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "DisposableStack.prototype.disposed", number(1)), "TypeError");
    _ = try test_runtime.call_value(rt, "DisposableStack.prototype.dispose", stack, &.{});
    const methods = [_][]const u8{ "DisposableStack.prototype.use", "DisposableStack.prototype.adopt", "DisposableStack.prototype.defer", "DisposableStack.prototype.move" };
    for (methods) |method| {
        try test_runtime.expect_thrown(rt, call(rt, method, stack, &.{ record, record }), "ReferenceError");
    }
}

test "move hands the resources to a new stack and leaves the old one disposed" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record = recorder(rt);
    const stack = new_stack(rt);
    _ = try test_runtime.call_value(rt, "DisposableStack.prototype.defer", stack, &.{record});
    const moved = try test_runtime.call_value(rt, "DisposableStack.prototype.move", stack, &.{});
    try test_runtime.expect_value(test_runtime.call_getter(rt, "DisposableStack.prototype.disposed", stack), true_value);
    try test_runtime.expect_value(test_runtime.call_getter(rt, "DisposableStack.prototype.disposed", moved), false_value);
    try testing.expectEqual(@as(usize, 0), calls_of(record).len);
    _ = try test_runtime.call_value(rt, "DisposableStack.prototype.dispose", moved, &.{});
    try testing.expectEqual(@as(usize, 3), calls_of(record).len);
}

test "Iterator.prototype[Symbol.dispose] calls return when there is one" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record = recorder(rt);
    const dispose = try object.get_property(rt, test_runtime.lookup(rt, "Iterator.prototype"), runtime_state.well_known_symbol(rt, .dispose));
    const function = @import("../function.zig");
    const iterator = object.create_plain_object(rt);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, function.call(rt, dispose, iterator, &.{})), undefined_value);
    try object.set_property(rt, iterator, object.key_from_bytes(rt, "return"), record);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, function.call(rt, dispose, iterator, &.{})), undefined_value);
    const expected = [_]Value{ iterator, number(0), undefined_value };
    try testing.expectEqualSlices(Value, &expected, calls_of(record));
    try object.set_property(rt, iterator, object.key_from_bytes(rt, "return"), number(1));
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, dispose, iterator, &.{})), "TypeError");
}

//
// Runs every queued job, then returns a promise's state and result.
//
fn settle(rt: *Runtime, promise_value: Value) !struct { state: u64, result: Value } {
    const promise_core = @import("../promise.zig");
    try testing.expectEqual(@as(?Value, null), promise_core.run_jobs(rt));
    const layout = promise_core.promise_of(promise_value);
    return .{ .state = layout.state, .result = layout.result };
}

test "disposeAsync awaits each resource, last first, and falls back to Symbol.dispose" {
    const promise_state = @import("../object-layout.zig").promise_state;
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record = recorder(rt);
    const stack = test_runtime.construct(rt, "AsyncDisposableStack", &.{}).value;
    try test_runtime.expect_thrown(rt, call(rt, "AsyncDisposableStack", undefined_value, &.{}), "TypeError");
    const resource = object.create_plain_object(rt);
    try object.set_property(rt, resource, runtime_state.well_known_symbol(rt, .dispose), record);
    _ = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.use", stack, &.{resource});
    _ = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.use", stack, &.{value_module.null_value});
    _ = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.adopt", stack, &.{ number(5), record });
    _ = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.defer", stack, &.{record});
    const disposing = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.disposeAsync", stack, &.{});
    try test_runtime.expect_value(test_runtime.call_getter(rt, "AsyncDisposableStack.prototype.disposed", stack), true_value);
    try testing.expectEqual(@as(usize, 3), calls_of(record).len);
    const outcome = try settle(rt, disposing);
    try testing.expectEqual(promise_state.fulfilled, outcome.state);
    try testing.expectEqual(undefined_value, outcome.result);
    const expected = [_]Value{ undefined_value, number(0), undefined_value, undefined_value, number(1), number(5), resource, number(0), undefined_value };
    try testing.expectEqualSlices(Value, &expected, calls_of(record));
    const again = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.disposeAsync", stack, &.{});
    try testing.expectEqual(promise_state.fulfilled, (try settle(rt, again)).state);
    try test_runtime.expect_thrown(rt, call(rt, "AsyncDisposableStack.prototype.use", stack, &.{value_module.null_value}), "ReferenceError");
}

test "disposeAsync rejects with the errors joined, and for another receiver" {
    const promise_state = @import("../object-layout.zig").promise_state;
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record = recorder(rt);
    const stack = test_runtime.construct(rt, "AsyncDisposableStack", &.{}).value;
    const throwing = object.create_plain_object(rt);
    try object.set_property(rt, throwing, runtime_state.well_known_symbol(rt, .dispose), record);
    _ = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.adopt", stack, &.{ test_runtime.text(rt, "a"), record });
    _ = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.adopt", stack, &.{ test_runtime.text(rt, "b"), record });
    const disposing = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.disposeAsync", stack, &.{});
    const outcome = try settle(rt, disposing);
    try testing.expectEqual(promise_state.rejected, outcome.state);
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, outcome.result, object.key_from_bytes(rt, "error")) }, "a");
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, outcome.result, object.key_from_bytes(rt, "suppressed")) }, "b");
    const wrong = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.disposeAsync", number(1), &.{});
    try testing.expectEqual(promise_state.rejected, (try settle(rt, wrong)).state);
    try test_runtime.expect_thrown(rt, call(rt, "AsyncDisposableStack.prototype.use", stack, &.{number(1)}), "ReferenceError");
    const fresh = test_runtime.construct(rt, "AsyncDisposableStack", &.{}).value;
    try test_runtime.expect_thrown(rt, call(rt, "AsyncDisposableStack.prototype.use", fresh, &.{object.create_plain_object(rt)}), "TypeError");
    const moved = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.move", fresh, &.{});
    try test_runtime.expect_value(test_runtime.call_getter(rt, "AsyncDisposableStack.prototype.disposed", fresh), true_value);
    try test_runtime.expect_value(test_runtime.call_getter(rt, "AsyncDisposableStack.prototype.disposed", moved), false_value);
}

test "AsyncIterator.prototype[Symbol.asyncDispose] calls return with undefined and settles" {
    const promise_state = @import("../object-layout.zig").promise_state;
    const function = @import("../function.zig");
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record = recorder(rt);
    const async_iterator_prototype = runtime_state.intrinsic(rt, .async_iterator_prototype);
    const dispose = try object.get_property(rt, async_iterator_prototype, runtime_state.well_known_symbol(rt, .async_dispose));
    const iterator = object.create_plain_object(rt);
    const without = try function.call(rt, dispose, iterator, &.{});
    try testing.expectEqual(promise_state.fulfilled, (try settle(rt, without)).state);
    try object.set_property(rt, iterator, object.key_from_bytes(rt, "return"), record);
    const with_return = try function.call(rt, dispose, iterator, &.{});
    const outcome = try settle(rt, with_return);
    try testing.expectEqual(promise_state.fulfilled, outcome.state);
    try testing.expectEqual(undefined_value, outcome.result);
    const expected = [_]Value{ iterator, number(1), undefined_value };
    try testing.expectEqualSlices(Value, &expected, calls_of(record));
    try object.set_property(rt, iterator, object.key_from_bytes(rt, "return"), number(5));
    const broken = try function.call(rt, dispose, iterator, &.{});
    try testing.expectEqual(promise_state.rejected, (try settle(rt, broken)).state);
}

//
// Makes a resource whose Symbol.dispose, or Symbol.asyncDispose when `is_async`, is the
// recording function.
//
fn recorded_resource(rt: *Runtime, record: Value, is_async: bool) !Value {
    const resource = object.create_plain_object(rt);
    var symbol = runtime_state.well_known_symbol(rt, .dispose);
    if (is_async) {
        symbol = runtime_state.well_known_symbol(rt, .async_dispose);
    }
    try object.set_property(rt, resource, symbol, record);
    return resource;
}

//
// The outcome of a call that returns nothing: undefined, or what it threw.
//
fn outcome_of_void(rt: *Runtime, result: Thrown!void) test_runtime.Outcome {
    if (result) {
        return test_runtime.outcome_of(rt, undefined_value);
    } else |failure| {
        return test_runtime.outcome_of(rt, failure);
    }
}

test "a `using` stack disposes its values last first and joins an earlier error" {
    const disposable_stack = @import("disposable-stack.zig");
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record = recorder(rt);
    const stack = disposable_stack.create_using_stack(rt, false);
    const first = try recorded_resource(rt, record, false);
    const second = try recorded_resource(rt, record, false);
    try disposable_stack.add_using_value(rt, stack, first, false);
    try disposable_stack.add_using_value(rt, stack, value_module.null_value, false);
    try disposable_stack.add_using_value(rt, stack, second, false);
    try disposable_stack.dispose_using_stack(rt, stack, null);
    const expected = [_]Value{ second, number(0), undefined_value, first, number(0), undefined_value };
    try testing.expectEqualSlices(Value, &expected, calls_of(record));
    const bad = disposable_stack.create_using_stack(rt, false);
    try test_runtime.expect_thrown(rt, outcome_of_void(rt, disposable_stack.add_using_value(rt, bad, number(5), false)), "TypeError");
    const throwing = disposable_stack.create_using_stack(rt, false);
    _ = try test_runtime.call_value(rt, "DisposableStack.prototype.adopt", throwing, &.{ test_runtime.text(rt, "late"), record });
    const earlier = test_runtime.text(rt, "early");
    const thrown = outcome_of_void(rt, disposable_stack.dispose_using_stack(rt, throwing, earlier)).thrown;
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, thrown, object.key_from_bytes(rt, "error")) }, "late");
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, thrown, object.key_from_bytes(rt, "suppressed")) }, "early");
    const quiet = disposable_stack.create_using_stack(rt, false);
    try disposable_stack.dispose_using_stack(rt, quiet, earlier);
}

test "an `await using` stack awaits its values, but not the `using` ones, and rejects on error" {
    const disposable_stack = @import("disposable-stack.zig");
    const promise_state = @import("../object-layout.zig").promise_state;
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record = recorder(rt);
    const stack = disposable_stack.create_using_stack(rt, true);
    const awaited = try recorded_resource(rt, record, true);
    const sync_awaited = try recorded_resource(rt, record, false);
    const unawaited = try recorded_resource(rt, record, false);
    try disposable_stack.add_using_value(rt, stack, awaited, true);
    try disposable_stack.add_using_value(rt, stack, sync_awaited, true);
    try disposable_stack.add_using_value(rt, stack, value_module.null_value, true);
    try disposable_stack.add_using_value(rt, stack, unawaited, false);
    const disposing = try disposable_stack.dispose_using_stack_async(rt, stack, null);
    const outcome = try settle(rt, disposing);
    try testing.expectEqual(promise_state.fulfilled, outcome.state);
    const expected = [_]Value{ unawaited, number(0), undefined_value, sync_awaited, number(0), undefined_value, awaited, number(0), undefined_value };
    try testing.expectEqualSlices(Value, &expected, calls_of(record));
    const only_sync = disposable_stack.create_using_stack(rt, true);
    try disposable_stack.add_using_value(rt, only_sync, try recorded_resource(rt, record, false), false);
    try testing.expectEqual(promise_state.fulfilled, (try settle(rt, try disposable_stack.dispose_using_stack_async(rt, only_sync, null))).state);
    const throwing = disposable_stack.create_using_stack(rt, true);
    _ = try test_runtime.call_value(rt, "AsyncDisposableStack.prototype.adopt", throwing, &.{ test_runtime.text(rt, "late"), record });
    const rejected = try settle(rt, try disposable_stack.dispose_using_stack_async(rt, throwing, test_runtime.text(rt, "early")));
    try testing.expectEqual(promise_state.rejected, rejected.state);
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, rejected.result, object.key_from_bytes(rt, "suppressed")) }, "early");
    const kept = disposable_stack.create_using_stack(rt, true);
    const early = test_runtime.text(rt, "kept");
    const kept_outcome = try settle(rt, try disposable_stack.dispose_using_stack_async(rt, kept, early));
    try testing.expectEqual(promise_state.fulfilled, kept_outcome.state);
}
