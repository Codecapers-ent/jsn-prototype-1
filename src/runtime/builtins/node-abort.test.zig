//
// Tests node-abort.zig: AbortController and AbortSignal, aborting, onabort,
// AbortSignal.abort and AbortSignal.any, against a full runtime. The event-target
// classes come from node-event-target.zig and the error constructors a test runtime
// gives stand in for node:internal/errors' exports.
//

const std = @import("std");
const abort = @import("node-abort.zig");
const define = @import("define.zig");
const event_target = @import("node-event-target.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Makes the abort module state and classes the way evaluate_abort does, with the
// event-target classes made first and the runtime's TypeError standing in for node's
// error constructors, and returns the state.
//
fn make_classes(rt: *Runtime) !Value {
    const event_state = node_shared.make_state(rt);
    node_shared.state_set(rt, event_state, "events", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, event_state, "targets", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, event_state, "details", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, event_state, "timeOrigin", value_module.from_number(0));
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    node_shared.state_set(rt, event_state, "DOMException", type_error);
    node_shared.state_set(rt, event_state, "ERR_INVALID_ARG_TYPE", type_error);
    node_shared.state_set(rt, event_state, "ERR_MISSING_ARGS", type_error);
    node_shared.state_set(rt, event_state, "ERR_INVALID_THIS", type_error);
    const event = try event_target.create_event_class(rt, event_state);
    node_shared.state_set(rt, event_state, "Event", event);
    const target = try event_target.create_event_target_class(rt, event_state);
    node_shared.state_set(rt, event_state, "EventTarget", target);
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "signals", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "controllers", try node_shared.make_weak_map(rt));
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const description = string.string_from_latin1(rt, "kCreate");
    const token = try function.call(
        rt,
        symbol_constructor,
        value_module.undefined_value,
        &.{description},
    );
    node_shared.state_set(rt, state, "kCreate", token);
    node_shared.state_set(rt, state, "DOMException", type_error);
    node_shared.state_set(rt, state, "Event", event);
    node_shared.state_set(rt, state, "EventTarget", target);
    const trust = define.create_function(
        rt,
        event_target.trust_event,
        string.string_from_latin1(rt, "trustEvent"),
        1,
    );
    define.slots_of(trust)[0] = event_state;
    node_shared.state_set(rt, state, "trustEvent", trust);
    node_shared.state_set(rt, state, "ERR_ILLEGAL_CONSTRUCTOR", type_error);
    node_shared.state_set(rt, state, "ERR_INVALID_ARG_TYPE", type_error);
    node_shared.state_set(rt, state, "ERR_INVALID_THIS", type_error);
    node_shared.state_set(rt, state, "validateInteger", type_error);
    const signal = try abort.create_abort_signal_class(rt, state);
    node_shared.state_set(rt, state, "AbortSignal", signal);
    const controller = try abort.create_abort_controller_class(rt, state);
    node_shared.state_set(rt, state, "AbortController", controller);
    return state;
}

test "AbortController aborts its signal once, with the first reason" {
    //
    // A controller's signal starts unaborted, aborting sets the reason and fires onabort,
    // and a second abort keeps the first reason. Making an AbortSignal directly throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const controller_class = try node_shared.state_get(rt, state, "AbortController");
    const controller = try function.construct(rt, controller_class, &.{}, controller_class);
    const signal = try property(rt, controller, "signal");
    try testing.expectEqual(value_module.false_value, try property(rt, signal, "aborted"));
    try testing.expectEqual(value_module.null_value, try property(rt, signal, "onabort"));
    const abort_method = try property(rt, controller, "abort");
    const reason = string.string_from_latin1(rt, "why");
    _ = try function.call(rt, abort_method, controller, &.{reason});
    try testing.expectEqual(value_module.true_value, try property(rt, signal, "aborted"));
    try testing.expect(string.equals_latin1(rt, try property(rt, signal, "reason"), "why"));
    const again = string.string_from_latin1(rt, "again");
    _ = try function.call(rt, abort_method, controller, &.{again});
    try testing.expect(string.equals_latin1(rt, try property(rt, signal, "reason"), "why"));
    const throw_if_aborted = try property(rt, signal, "throwIfAborted");
    try testing.expectError(error.Thrown, function.call(rt, throw_if_aborted, signal, &.{}));
    try testing.expect(string.equals_latin1(rt, rt.pending_exception, "why"));
    rt.pending_exception = value_module.undefined_value;
    const signal_class = try node_shared.state_get(rt, state, "AbortSignal");
    try testing.expectError(
        error.Thrown,
        function.construct(rt, signal_class, &.{}, signal_class),
    );
    rt.pending_exception = value_module.undefined_value;
}

test "AbortSignal.abort and AbortSignal.any" {
    //
    // AbortSignal.abort gives an aborted signal, any aborts when a source does, and a
    // source that is no signal throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const signal_class = try node_shared.state_get(rt, state, "AbortSignal");
    const abort_static = try property(rt, signal_class, "abort");
    const why = string.string_from_latin1(rt, "early");
    const aborted = try function.call(rt, abort_static, signal_class, &.{why});
    try testing.expectEqual(value_module.true_value, try property(rt, aborted, "aborted"));
    const controller_class = try node_shared.state_get(rt, state, "AbortController");
    const first = try function.construct(rt, controller_class, &.{}, controller_class);
    const second = try function.construct(rt, controller_class, &.{}, controller_class);
    const sources = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, sources, try property(rt, first, "signal"));
    _ = try node_shared.array_push(rt, sources, try property(rt, second, "signal"));
    const any_static = try property(rt, signal_class, "any");
    const any = try function.call(rt, any_static, signal_class, &.{sources});
    try testing.expectEqual(value_module.false_value, try property(rt, any, "aborted"));
    const abort_method = try property(rt, second, "abort");
    _ = try function.call(rt, abort_method, second, &.{value_module.from_number(7)});
    try testing.expectEqual(value_module.true_value, try property(rt, any, "aborted"));
    try testing.expectEqual(@as(f64, 7), value_module.to_number_unchecked(
        try property(rt, any, "reason"),
    ));
    const bad = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, bad, value_module.from_number(1));
    try testing.expectError(
        error.Thrown,
        function.call(rt, any_static, signal_class, &.{bad}),
    );
    rt.pending_exception = value_module.undefined_value;
    const name = try abort.index_name(rt, "signals[", 2, "]");
    try testing.expect(string.equals_latin1(rt, name, "signals[2]"));
}
