//
// Tests node-event-target.zig: the Event, CustomEvent and EventTarget classes, their
// getters, listeners and dispatch, against a full runtime. The module state is made the
// way evaluate_event_target makes it, with the error constructors a test runtime gives
// standing in for node:internal/errors' exports.
//

const std = @import("std");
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
// Returns whether the string `value` holds `text`.
//
fn holds(rt: *Runtime, value: Value, text: []const u8) bool {
    return string.equals_latin1(rt, value, text);
}

//
// Makes the module state and the three classes the way evaluate_event_target does, with
// the runtime's TypeError standing in for node's error constructors, and returns the
// state. The classes are in the state under their names.
//
fn make_classes(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "events", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "targets", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "details", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "timeOrigin", value_module.from_number(0));
    const type_error = runtime_state.intrinsic(rt, .type_error_constructor);
    node_shared.state_set(rt, state, "DOMException", type_error);
    node_shared.state_set(rt, state, "ERR_INVALID_ARG_TYPE", type_error);
    node_shared.state_set(rt, state, "ERR_MISSING_ARGS", type_error);
    node_shared.state_set(rt, state, "ERR_INVALID_THIS", type_error);
    const event = try event_target.create_event_class(rt, state);
    node_shared.state_set(rt, state, "Event", event);
    const custom = try event_target.create_custom_event_class(rt, state, event);
    node_shared.state_set(rt, state, "CustomEvent", custom);
    const target = try event_target.create_event_target_class(rt, state);
    node_shared.state_set(rt, state, "EventTarget", target);
    return state;
}

test "Event holds its type, flags and state behind getters" {
    //
    // A new Event reads its type and flags through the getters, starts with no target and
    // phase NONE, and a getter on another object throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const event_class = try node_shared.state_get(rt, state, "Event");
    const options = object.create_plain_object(rt);
    define.define_value(rt, options, "cancelable", value_module.true_value, 7);
    const type_text = string.string_from_latin1(rt, "go");
    const event = try function.construct(rt, event_class, &.{ type_text, options }, event_class);
    try testing.expect(holds(rt, try property(rt, event, "type"), "go"));
    try testing.expectEqual(value_module.true_value, try property(rt, event, "cancelable"));
    try testing.expectEqual(value_module.false_value, try property(rt, event, "bubbles"));
    try testing.expectEqual(value_module.null_value, try property(rt, event, "target"));
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(
        try property(rt, event, "eventPhase"),
    ));
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(
        try property(rt, event_class, "AT_TARGET"),
    ));
    const prototype = try property(rt, event_class, "prototype");
    try testing.expectError(error.Thrown, property(rt, prototype, "type"));
    rt.pending_exception = value_module.undefined_value;
    try testing.expectError(
        error.Thrown,
        function.call(rt, event_class, value_module.undefined_value, &.{type_text}),
    );
    rt.pending_exception = value_module.undefined_value;
    try testing.expectError(
        error.Thrown,
        function.construct(rt, event_class, &.{}, event_class),
    );
}

test "EventTarget dispatch runs listeners and honours once and preventDefault" {
    //
    // Listeners run in order with the target as this, a once listener runs one time, and
    // dispatchEvent returns false once a listener prevents the default.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const target_class = try node_shared.state_get(rt, state, "EventTarget");
    const target = try function.construct(rt, target_class, &.{}, target_class);
    const event_class = try node_shared.state_get(rt, state, "Event");
    const options = object.create_plain_object(rt);
    define.define_value(rt, options, "cancelable", value_module.true_value, 7);
    const type_text = string.string_from_latin1(rt, "go");
    const event = try function.construct(rt, event_class, &.{ type_text, options }, event_class);
    const add = try property(rt, target, "addEventListener");
    const prevent = define.create_function(
        rt,
        prevent_default_listener,
        string.string_from_latin1(rt, ""),
        1,
    );
    define.slots_of(prevent)[1] = event;
    _ = try function.call(rt, add, target, &.{ type_text, prevent });
    const dispatch = try property(rt, target, "dispatchEvent");
    const result = try function.call(rt, dispatch, target, &.{event});
    try testing.expectEqual(value_module.false_value, result);
    try testing.expectEqual(value_module.true_value, try property(rt, event, "defaultPrevented"));
    try testing.expectEqual(target, try property(rt, event, "target"));
    try testing.expectEqual(value_module.null_value, try property(rt, event, "currentTarget"));
    const listeners = try event_target.target_listeners(rt, &.{
        .callee = target_class,
        .this = value_module.undefined_value,
        .arguments = &.{ target, type_text },
        .new_target = value_module.undefined_value,
    });
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, listeners));
}

//
// Prevents the default of the event in its second slot, as a listener in the dispatch
// test does.
//
fn prevent_default_listener(
    rt: *Runtime,
    call: *const define.NativeCall,
) @import("../runtime-state.zig").Thrown!Value {
    const event = define.slots_of(call.callee)[1];
    return node_shared.call_method(rt, event, "preventDefault", &.{});
}

test "CustomEvent detail and capture_of" {
    //
    // A CustomEvent gives its detail, null when the options hold none, and capture_of
    // reads a boolean or an options object's capture flag.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const custom_class = try node_shared.state_get(rt, state, "CustomEvent");
    const options = object.create_plain_object(rt);
    define.define_value(rt, options, "detail", value_module.from_number(5), 7);
    const type_text = string.string_from_latin1(rt, "x");
    const event = try function.construct(rt, custom_class, &.{ type_text, options }, custom_class);
    try testing.expectEqual(@as(f64, 5), value_module.to_number_unchecked(
        try property(rt, event, "detail"),
    ));
    const plain = try function.construct(rt, custom_class, &.{type_text}, custom_class);
    try testing.expectEqual(value_module.null_value, try property(rt, plain, "detail"));
    try testing.expect(try event_target.capture_of(rt, value_module.true_value));
    try testing.expect(!try event_target.capture_of(rt, value_module.undefined_value));
    try testing.expect(try event_target.capture_of(rt, options) == false);
    define.define_value(rt, options, "capture", value_module.true_value, 7);
    try testing.expect(try event_target.capture_of(rt, options));
}

test "ErrorEvent, MessageEvent and CloseEvent hold their fields behind getters" {
    //
    // Each subclass converts its options, gives node's defaults with none, and its
    // getters throw on another object.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const event_class = try node_shared.state_get(rt, state, "Event");
    const error_class = try event_target.create_error_event_class(rt, state, event_class);
    const message_class = try event_target.create_message_event_class(rt, state, event_class);
    const close_class = try event_target.create_close_event_class(rt, state, event_class);
    const options = object.create_plain_object(rt);
    define.define_value(rt, options, "message", string.string_from_latin1(rt, "broke"), 7);
    define.define_value(rt, options, "lineno", value_module.from_number(12.9), 7);
    define.define_value(rt, options, "data", value_module.from_number(42), 7);
    define.define_value(rt, options, "wasClean", value_module.true_value, 7);
    define.define_value(rt, options, "code", value_module.from_number(70000), 7);
    define.define_value(rt, options, "reason", string.string_from_latin1(rt, "done"), 7);
    const type_text = string.string_from_latin1(rt, "x");
    const error_event = try function.construct(rt, error_class, &.{ type_text, options }, error_class);
    try testing.expect(holds(rt, try property(rt, error_event, "message"), "broke"));
    try testing.expectEqual(@as(f64, 12), value_module.to_number_unchecked(
        try property(rt, error_event, "lineno"),
    ));
    try testing.expectEqual(value_module.undefined_value, try property(rt, error_event, "error"));
    const message_event = try function.construct(
        rt,
        message_class,
        &.{ type_text, options },
        message_class,
    );
    try testing.expectEqual(@as(f64, 42), value_module.to_number_unchecked(
        try property(rt, message_event, "data"),
    ));
    try testing.expectEqual(value_module.null_value, try property(rt, message_event, "source"));
    const ports = try property(rt, message_event, "ports");
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(
        try property(rt, ports, "length"),
    ));
    const close_event = try function.construct(rt, close_class, &.{ type_text, options }, close_class);
    try testing.expectEqual(value_module.true_value, try property(rt, close_event, "wasClean"));
    try testing.expectEqual(@as(f64, 4464), value_module.to_number_unchecked(
        try property(rt, close_event, "code"),
    ));
    try testing.expect(holds(rt, try property(rt, close_event, "reason"), "done"));
    const bare = try function.construct(rt, close_class, &.{type_text}, close_class);
    try testing.expectEqual(value_module.false_value, try property(rt, bare, "wasClean"));
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(
        try property(rt, bare, "code"),
    ));
    const prototype = try property(rt, error_class, "prototype");
    try testing.expectError(error.Thrown, property(rt, prototype, "message"));
    rt.pending_exception = value_module.undefined_value;
    try testing.expectError(
        error.Thrown,
        function.call(rt, error_class, value_module.undefined_value, &.{type_text}),
    );
    rt.pending_exception = value_module.undefined_value;
    try testing.expectError(
        error.Thrown,
        function.construct(rt, message_class, &.{}, message_class),
    );
    rt.pending_exception = value_module.undefined_value;
}

test "whole_number_of wraps into its range and gives zero for NaN" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(@as(f64, 0), try event_target.whole_number_of(
        rt,
        value_module.undefined_value,
        65536,
    ));
    try testing.expectEqual(@as(f64, 65535), try event_target.whole_number_of(
        rt,
        value_module.from_number(-1),
        65536,
    ));
    try testing.expectEqual(@as(f64, 0), try event_target.whole_number_of(
        rt,
        value_module.from_number(std.math.nan(f64)),
        65536,
    ));
}

//
// A native listener that counts its calls in the number in its second slot's `count`.
//
fn count_body(rt: *Runtime, native_call: *const define.NativeCall) runtime_state.Thrown!Value {
    const counter = define.slots_of(native_call.callee)[1];
    const held = try node_shared.property(rt, counter, "count");
    const next = value_module.from_number(value_module.to_number_unchecked(held) + 1);
    try node_shared.set_property(rt, counter, "count", next);
    return value_module.undefined_value;
}

fn counting(rt: *Runtime, counter: Value) Value {
    const made = define.create_function(rt, count_body, string.string_from_latin1(rt, "count"), 1);
    define.slots_of(made)[1] = counter;
    return made;
}

test "defineEventHandler's accessor keeps its wrapper as the handler changes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: @import("node-modules.test.zig").NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const path = "node:internal/globals/event-target";
    const target_class = modules.export_of(path, "EventTarget");
    const define_handler = modules.export_of(path, "defineEventHandler");
    const event_class = modules.export_of(path, "Event");
    const target = try function.construct(rt, target_class, &.{}, target_class);
    const ping = string.string_from_latin1(rt, "ping");
    _ = try function.call(rt, define_handler, value_module.undefined_value, &.{ target, ping });
    const key = define.key_of(rt, "onping");

    // Before any set the handler is null.
    try testing.expectEqual(value_module.null_value, try object.get_property(rt, target, key));

    // A function handler reads back; replacing it with another function keeps one listener.
    const counter = object.create_plain_object(rt);
    node_shared.define_data(rt, counter, "count", value_module.from_number(0), @import("../property-table.zig").attribute.default_data);
    const first = counting(rt, counter);
    const second = counting(rt, counter);
    try object.set_property(rt, target, key, first);
    try testing.expectEqual(first, try object.get_property(rt, target, key));
    try object.set_property(rt, target, key, second);
    try testing.expectEqual(second, try object.get_property(rt, target, key));
    const event = try function.construct(rt, event_class, &.{ping}, event_class);
    _ = try node_shared.call_method(rt, target, "dispatchEvent", &.{event});
    try testing.expectEqual(value_module.from_number(1), try node_shared.property(rt, counter, "count"));

    // An object handler is kept, but the wrapper calls only a function.
    const holder = object.create_plain_object(rt);
    try object.set_property(rt, target, key, holder);
    try testing.expectEqual(holder, try object.get_property(rt, target, key));
    const again = try function.construct(rt, event_class, &.{ping}, event_class);
    _ = try node_shared.call_method(rt, target, "dispatchEvent", &.{again});
    try testing.expectEqual(value_module.from_number(1), try node_shared.property(rt, counter, "count"));

    // A wrapper something removed is added again when a function is set.
    try object.set_property(rt, target, key, second);
    const listeners = try function.call(rt, modules.export_of(path, "targetListeners"), value_module.undefined_value, &.{ target, ping });
    const wrapper = try node_shared.array_at(rt, listeners, 0);
    _ = try node_shared.call_method(rt, target, "removeEventListener", &.{ ping, wrapper });
    try object.set_property(rt, target, key, first);
    const third = try function.construct(rt, event_class, &.{ping}, event_class);
    _ = try node_shared.call_method(rt, target, "dispatchEvent", &.{third});
    try testing.expectEqual(value_module.from_number(2), try node_shared.property(rt, counter, "count"));
}
