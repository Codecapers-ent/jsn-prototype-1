//
// Tests for promise.zig, through the shared test runtime.
//

const std = @import("std");
const array = @import("../array.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise_core = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const state = object_layout.promise_state;

const undefined_value = value_module.undefined_value;

//
// Calls the method `name` of `this`; a throw fails the test.
//
fn method(rt: *Runtime, this: Value, name: []const u8, arguments: []const Value) !Value {
    const callee = try object.get_property(rt, this, object.key_from_bytes(rt, name));
    return function.call(rt, callee, this, arguments);
}

//
// Runs every queued job, then checks a promise's state and, when it is a number, its result.
//
fn expect_settled(rt: *Runtime, promise_value: Value, expected_state: u64, expected: ?f64) !void {
    try testing.expectEqual(@as(?Value, null), promise_core.run_jobs(rt));
    const layout = promise_core.promise_of(promise_value);
    try testing.expectEqual(expected_state, layout.state);
    if (expected) |number| {
        try test_runtime.expect_number(.{ .value = layout.result }, number);
    }
}

fn list(rt: *Runtime, values: []const Value) Value {
    return array.create_array_from(rt, values);
}

test "resolve, reject, then, catch and finally" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const one = test_runtime.number(1);
    const callback = test_runtime.lookup(rt, "Number");

    const resolved = try test_runtime.call_value(rt, "Promise.resolve", test_runtime.lookup(rt, "Promise"), &.{one});
    try expect_settled(rt, resolved, state.fulfilled, 1);
    const same = try test_runtime.call_value(rt, "Promise.resolve", test_runtime.lookup(rt, "Promise"), &.{resolved});
    try testing.expectEqual(resolved, same);
    const then = try method(rt, resolved, "then", &.{callback});
    try expect_settled(rt, then, state.fulfilled, 1);
    const finally = try method(rt, resolved, "finally", &.{callback});
    try expect_settled(rt, finally, state.fulfilled, 1);
    const finally_plain = try method(rt, resolved, "finally", &.{one});
    try expect_settled(rt, finally_plain, state.fulfilled, 1);

    const rejected = try test_runtime.call_value(rt, "Promise.reject", test_runtime.lookup(rt, "Promise"), &.{one});
    const caught = try method(rt, rejected, "catch", &.{callback});
    try expect_settled(rt, caught, state.fulfilled, 1);
    const finally_rejected = try method(rt, rejected, "finally", &.{callback});
    try expect_settled(rt, finally_rejected, state.rejected, 1);
    _ = try method(rt, finally_rejected, "catch", &.{callback});
    try expect_settled(rt, finally_rejected, state.rejected, 1);

    // Wrong receivers.
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Promise.prototype.then", one, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Promise.resolve", one, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Promise.reject", one, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Promise.prototype.finally", one, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Promise", undefined_value, &.{callback}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Promise", &.{one}), "TypeError");
}

test "the constructor, withResolvers and try" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const one = test_runtime.number(1);
    const promise_constructor = test_runtime.lookup(rt, "Promise");

    // An executor that ignores its functions leaves the promise pending.
    const pending = try function.construct(rt, promise_constructor, &.{test_runtime.lookup(rt, "Number")}, promise_constructor);
    try expect_settled(rt, pending, state.pending, null);
    // An executor that throws rejects it.
    const thrown = try function.construct(rt, promise_constructor, &.{test_runtime.lookup(rt, "Symbol.prototype.toString")}, promise_constructor);
    try expect_settled(rt, thrown, state.rejected, null);
    _ = try method(rt, thrown, "catch", &.{test_runtime.lookup(rt, "Number")});

    const record = try test_runtime.call_value(rt, "Promise.withResolvers", promise_constructor, &.{});
    const made = try object.get_property(rt, record, object.key_from_bytes(rt, "promise"));
    const resolve = try object.get_property(rt, record, object.key_from_bytes(rt, "resolve"));
    _ = try function.call(rt, resolve, undefined_value, &.{one});
    try expect_settled(rt, made, state.fulfilled, 1);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Promise.withResolvers", one, &.{}), "TypeError");

    const tried = try test_runtime.call_value(rt, "Promise.try", promise_constructor, &.{ test_runtime.lookup(rt, "Number"), one });
    try expect_settled(rt, tried, state.fulfilled, 1);
    const failed = try test_runtime.call_value(rt, "Promise.try", promise_constructor, &.{test_runtime.lookup(rt, "Symbol.prototype.toString")});
    try expect_settled(rt, failed, state.rejected, null);
    _ = try method(rt, failed, "catch", &.{test_runtime.lookup(rt, "Number")});
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Promise.try", one, &.{}), "TypeError");

}

test "all, allSettled, any and race" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const one = test_runtime.number(1);
    const two = test_runtime.number(2);
    const promise_constructor = test_runtime.lookup(rt, "Promise");
    const rejected = try test_runtime.call_value(rt, "Promise.reject", promise_constructor, &.{two});
    _ = try method(rt, rejected, "catch", &.{test_runtime.lookup(rt, "Number")});

    const all = try test_runtime.call_value(rt, "Promise.all", promise_constructor, &.{list(rt, &.{ one, two })});
    try expect_settled(rt, all, state.fulfilled, null);
    const all_empty = try test_runtime.call_value(rt, "Promise.all", promise_constructor, &.{list(rt, &.{})});
    try expect_settled(rt, all_empty, state.fulfilled, null);
    const all_rejected = try test_runtime.call_value(rt, "Promise.all", promise_constructor, &.{list(rt, &.{ one, rejected })});
    try expect_settled(rt, all_rejected, state.rejected, 2);
    const settled = try test_runtime.call_value(rt, "Promise.allSettled", promise_constructor, &.{list(rt, &.{ one, rejected })});
    try expect_settled(rt, settled, state.fulfilled, null);
    const any = try test_runtime.call_value(rt, "Promise.any", promise_constructor, &.{list(rt, &.{ rejected, one })});
    try expect_settled(rt, any, state.fulfilled, 1);
    const any_rejected = try test_runtime.call_value(rt, "Promise.any", promise_constructor, &.{list(rt, &.{rejected})});
    try expect_settled(rt, any_rejected, state.rejected, null);
    const any_empty = try test_runtime.call_value(rt, "Promise.any", promise_constructor, &.{list(rt, &.{})});
    try expect_settled(rt, any_empty, state.rejected, null);
    const race = try test_runtime.call_value(rt, "Promise.race", promise_constructor, &.{list(rt, &.{ two, one })});
    try expect_settled(rt, race, state.fulfilled, 2);
    // A value that is not iterable rejects the result.
    const not_iterable = try test_runtime.call_value(rt, "Promise.all", promise_constructor, &.{one});
    try expect_settled(rt, not_iterable, state.rejected, null);
    inline for (.{ not_iterable, any_rejected, any_empty, all_rejected }) |handled| {
        _ = try method(rt, handled, "catch", &.{test_runtime.lookup(rt, "Number")});
    }
    try expect_settled(rt, race, state.fulfilled, 2);
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Promise.race", one, &.{}), "TypeError");
}

test "Promise[Symbol.species] returns this, and then checks the species constructor" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = test_runtime.lookup(rt, "Promise");
    var descriptor: object.PropertyDescriptor = .{};
    const species_key = runtime_state.well_known_symbol(rt, .species);
    try testing.expect(try object.get_own_property(rt, constructor, species_key, &descriptor));
    const marker = test_runtime.number(7);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, function.call(rt, descriptor.getter, marker, &.{})), marker);

    const promise = test_runtime.call(rt, "Promise.resolve", constructor, &.{test_runtime.number(1)}).value;
    const holder = test_runtime.construct(rt, "Object", &.{}).value;
    _ = test_runtime.call(rt, "Reflect.set", undefined_value, &.{ promise, test_runtime.text(rt, "constructor"), holder });
    _ = test_runtime.call(rt, "Reflect.set", undefined_value, &.{ holder, species_key, test_runtime.number(1) });
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Promise.prototype.then", promise, &.{}), "TypeError");
    _ = test_runtime.call(rt, "Reflect.set", undefined_value, &.{ holder, species_key, value_module.null_value });
    const derived = test_runtime.call(rt, "Promise.prototype.then", promise, &.{});
    try testing.expect(value_module.is_object(derived.value));
    _ = promise_core.run_jobs(rt);
}
