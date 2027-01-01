//
// Tests for timer.zig, through the shared test runtime.
//

const std = @import("std");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

const undefined_value = value_module.undefined_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// Calls the method `name` of `this` with the arguments.
//
fn method(rt: *Runtime, this: Value, name: []const u8, arguments: []const Value) test_runtime.Outcome {
    const callee = object.get_property(rt, this, object.key_from_bytes(rt, name)) catch unreachable;
    return test_runtime.outcome_of(rt, function.call(rt, callee, this, arguments));
}

//
// Calls the Symbol.toPrimitive method of `this`.
//
fn to_primitive(rt: *Runtime, this: Value, receiver: Value) test_runtime.Outcome {
    const key = test_runtime.lookup(rt, "Symbol.toPrimitive");
    const callee = object.get_property(rt, this, key) catch unreachable;
    return test_runtime.outcome_of(rt, function.call(rt, callee, receiver, &.{}));
}

test "setTimeout and setInterval return handles with working methods" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const callback = test_runtime.lookup(rt, "Boolean");
    const one = test_runtime.number(1);
    const timeout = try test_runtime.call_value(rt, "setTimeout", undefined_value, &.{ callback, test_runtime.number(10), one, one });
    try testing.expect(value_module.is_object(timeout));
    const interval = try test_runtime.call_value(rt, "setInterval", undefined_value, &.{callback});
    const no_delay = try test_runtime.call_value(rt, "setTimeout", undefined_value, &.{ callback, test_runtime.text(rt, "5") });
    _ = no_delay;

    try test_runtime.expect_value(method(rt, timeout, "hasRef", &.{}), true_value);
    try test_runtime.expect_value(method(rt, timeout, "unref", &.{}), timeout);
    try test_runtime.expect_value(method(rt, timeout, "hasRef", &.{}), false_value);
    try test_runtime.expect_value(method(rt, timeout, "ref", &.{}), timeout);
    try test_runtime.expect_value(method(rt, timeout, "hasRef", &.{}), true_value);
    try test_runtime.expect_value(method(rt, timeout, "refresh", &.{}), timeout);
    switch (to_primitive(rt, timeout, timeout)) {
        .value => |id| try testing.expect(value_module.is_number(id)),
        .thrown => return error.TestUnexpectedThrow,
    }
    try test_runtime.expect_value(method(rt, timeout, "close", &.{}), timeout);
    // A closed timer is no longer in the list, so hasRef answers true.
    try test_runtime.expect_value(method(rt, timeout, "hasRef", &.{}), true_value);
    try test_runtime.expect_value(test_runtime.call(rt, "clearInterval", undefined_value, &.{interval}), undefined_value);
    try test_runtime.expect_value(test_runtime.call(rt, "clearTimeout", undefined_value, &.{one}), undefined_value);

    // The methods on a receiver that is not a timer do nothing.
    const plain = object.create_plain_object(rt);
    const close = object.get_property(rt, timeout, object.key_from_bytes(rt, "close")) catch unreachable;
    try test_runtime.expect_value(test_runtime.outcome_of(rt, function.call(rt, close, plain, &.{})), plain);
    inline for (.{ "ref", "unref", "refresh" }) |name| {
        const callee = object.get_property(rt, timeout, object.key_from_bytes(rt, name)) catch unreachable;
        try test_runtime.expect_value(test_runtime.outcome_of(rt, function.call(rt, callee, plain, &.{})), plain);
    }
    const has_ref = object.get_property(rt, timeout, object.key_from_bytes(rt, "hasRef")) catch unreachable;
    try test_runtime.expect_value(test_runtime.outcome_of(rt, function.call(rt, has_ref, one, &.{})), false_value);
    try test_runtime.expect_number(to_primitive(rt, timeout, plain), std.math.nan(f64));
}

test "the timer functions reject a callback that is not a function" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const one = test_runtime.number(1);
    inline for (.{ "setTimeout", "setInterval", "setImmediate", "queueMicrotask" }) |path| {
        try test_runtime.expect_thrown(rt, test_runtime.call(rt, path, undefined_value, &.{one}), "TypeError");
    }
}

test "setImmediate, clearImmediate and queueMicrotask" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const callback = test_runtime.lookup(rt, "Boolean");
    const one = test_runtime.number(1);
    const immediate = try test_runtime.call_value(rt, "setImmediate", undefined_value, &.{ callback, one });
    try testing.expect(value_module.is_object(immediate));
    try test_runtime.expect_value(method(rt, immediate, "hasRef", &.{}), true_value);
    try testing.expect(event_loop.is_alive(rt));
    try test_runtime.expect_value(method(rt, immediate, "unref", &.{}), immediate);
    try test_runtime.expect_value(method(rt, immediate, "hasRef", &.{}), false_value);
    try testing.expect(!event_loop.is_alive(rt));
    try test_runtime.expect_value(method(rt, immediate, "ref", &.{}), immediate);
    try test_runtime.expect_value(method(rt, immediate, "hasRef", &.{}), true_value);
    try testing.expect(event_loop.is_alive(rt));
    try test_runtime.expect_value(test_runtime.call(rt, "clearImmediate", undefined_value, &.{immediate}), undefined_value);
    try test_runtime.expect_value(test_runtime.call(rt, "queueMicrotask", undefined_value, &.{callback}), undefined_value);
}

var refresh_count: u32 = 0;
var refresh_handle: Value = undefined_value;

fn refresh_from_callback(rt: *Runtime, call: *const @import("define.zig").NativeCall) runtime_state.Thrown!Value {
    _ = call;
    refresh_count += 1;
    if (refresh_count < 3) {
        const refresh = try object.get_property(rt, refresh_handle, object.key_from_bytes(rt, "refresh"));
        _ = try function.call(rt, refresh, refresh_handle, &.{});
    }
    return undefined_value;
}

test "a timeout refreshed from its own callback fires again, as node's does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    refresh_count = 0;
    const callback = @import("define.zig").create_function(rt, refresh_from_callback, test_runtime.text(rt, ""), 0);
    refresh_handle = try test_runtime.call_value(rt, "setTimeout", undefined_value, &.{ callback, test_runtime.number(1) });
    try testing.expectEqual(@import("../event-loop.zig").Outcome.completed, @import("../event-loop.zig").run_event_loop(rt));
    try testing.expectEqual(@as(u32, 3), refresh_count);
}
