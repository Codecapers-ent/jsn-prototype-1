//
// Tests node-messaging.zig: the MessageChannel, MessagePort, BroadcastChannel and
// NodeEventTarget classes, their errors, and the delivery of messages and close events
// through the runtime's message hook, as the event loop drives it.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn call(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

fn number(value: f64) Value {
    return value_module.from_number(value);
}

fn thrown_by(rt: *Runtime, result: Thrown!Value) !Value {
    const outcome = test_runtime.outcome_of(rt, result);
    try testing.expect(outcome == .thrown);
    return outcome.thrown;
}

//
// Expects `result` to throw an error whose `field` is `expected`.
//
fn expect_error(rt: *Runtime, result: Thrown!Value, field: []const u8, expected: []const u8) !void {
    const thrown = try thrown_by(rt, result);
    try expect_text(rt, try get(rt, thrown, field), expected);
}

//
// A native listener that pushes its first argument onto the array in its second slot.
//
fn record_body(rt: *Runtime, native: *const NativeCall) Thrown!Value {
    const log = define.slots_of(native.callee)[1];
    _ = try node_shared.array_push(rt, log, define.argument(native, 0));
    return undefined_value;
}

fn recorder(rt: *Runtime, log: Value) Value {
    const made = define.create_function(rt, record_body, text(rt, "record"), 1);
    define.slots_of(made)[1] = log;
    return made;
}

//
// A native function that always throws a TypeError.
//
fn throw_body(rt: *Runtime, native: *const NativeCall) Thrown!Value {
    _ = native;
    return @import("node-crypto.zig").throw_coded_error(rt, "TypeError", "ERR_TEST", "thrown");
}

//
// A native listener that closes the port in its second slot.
//
fn close_body(rt: *Runtime, native: *const NativeCall) Thrown!Value {
    _ = try node_shared.call_method(rt, define.slots_of(native.callee)[1], "close", &.{});
    return undefined_value;
}

//
// Runs the poll phase's message delivery and the close phase once, as a turn of the
// event loop does, and expects neither to end with an uncaught error.
//
fn turn(rt: *Runtime) !void {
    try testing.expect(event_loop.run_port_messages(rt) == .completed);
    try testing.expect(event_loop.run_port_closes(rt) == .completed);
}

//
// Returns the own symbol of `target` whose description is `name`.
//
fn own_symbol(rt: *Runtime, target: Value, name: []const u8) !Value {
    const list = try object.own_property_keys(rt, target);
    for (object.keys_of(list)) |key| {
        if (!value_module.is_symbol(key)) {
            continue;
        }
        const description = symbol.description_of(key);
        if (value_module.is_string(description) and string.equals_latin1(rt, description, name)) {
            return key;
        }
    }
    return error.TestUnexpectedResult;
}

test "MessageChannel and MessagePort are made and checked as node's C++ makes them" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const path = "node:internal/globals/messaging";
    const channel_class = modules.export_of(path, "MessageChannel");
    const port_class = modules.export_of(path, "MessagePort");
    const node_event_target = modules.export_of(path, "NodeEventTarget");
    try testing.expectEqual(channel_class, try node_shared.read_global(rt, "MessageChannel"));
    try testing.expectEqual(port_class, try node_shared.read_global(rt, "MessagePort"));
    try testing.expect(rt.message_hook != undefined_value);

    // The constructors' errors: MessagePort always throws, MessageChannel needs new.
    try expect_error(rt, function.construct(rt, port_class, &.{}, port_class), "code", "ERR_CONSTRUCT_CALL_INVALID");
    try expect_error(rt, function.call(rt, channel_class, undefined_value, &.{}), "code", "ERR_CONSTRUCT_CALL_REQUIRED");

    // A channel holds two ports, open and not referenced, each with the node-style
    // listeners setupPortReferencing added and NodeEventTarget's fields.
    const channel = try function.construct(rt, channel_class, &.{}, channel_class);
    const first = try get(rt, channel, "port1");
    const second = try get(rt, channel, "port2");
    try testing.expectEqual(value_module.false_value, try call(rt, first, "hasRef", &.{}));
    const names = try call(rt, first, "eventNames", &.{});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, names));
    try testing.expectEqual(number(10), try call(rt, first, "getMaxListeners", &.{}));
    try testing.expectEqual(number(0), try call(rt, first, "listenerCount", &.{text(rt, "message")}));
    try testing.expectEqual(number(10), try get(rt, node_event_target, "defaultMaxListeners"));
    _ = try call(rt, first, "setMaxListeners", &.{number(3)});
    try testing.expectEqual(number(3), try call(rt, first, "getMaxListeners", &.{}));

    // A NodeEventTarget made directly works the same way; another object is no
    // NodeEventTarget.
    const plain = try function.construct(rt, node_event_target, &.{}, node_event_target);
    try testing.expectEqual(number(10), try call(rt, plain, "getMaxListeners", &.{}));
    const node_prototype = try get(rt, node_event_target, "prototype");
    const get_max = try get(rt, node_prototype, "getMaxListeners");
    try expect_error(rt, function.call(rt, get_max, object.create_plain_object(rt), &.{}), "code", "ERR_INVALID_THIS");
    try expect_error(rt, function.call(rt, get_max, undefined_value, &.{}), "code", "ERR_INVALID_THIS");
    const no_constructor = object.create_object(rt, value_module.null_value);
    try expect_error(rt, function.call(rt, get_max, no_constructor, &.{}), "code", "ERR_INVALID_THIS");

    // postMessage's errors: another `this`, no argument, a bad transfer list, a value
    // structuredClone cannot copy.
    const port_prototype = try get(rt, port_class, "prototype");
    const post = try get(rt, port_prototype, "postMessage");
    const wrong = object.create_plain_object(rt);
    try expect_error(rt, function.call(rt, post, wrong, &.{number(1)}), "message", "Illegal invocation");
    try expect_error(rt, call(rt, first, "postMessage", &.{}), "code", "ERR_MISSING_ARGS");
    try expect_error(rt, call(rt, first, "postMessage", &.{ number(1), number(5) }), "message", "Optional transferList argument must be an iterable");
    const bad_option = object.create_plain_object(rt);
    node_shared.define_data(rt, bad_option, "transfer", number(5), property_table.attribute.default_data);
    try expect_error(rt, call(rt, first, "postMessage", &.{ number(1), bad_option }), "message", "Optional options.transfer argument must be an iterable");
    const uncloneable = define.create_function(rt, record_body, text(rt, "f"), 0);
    try expect_error(rt, call(rt, first, "postMessage", &.{uncloneable}), "name", "DataCloneError");
    for ([_][]const u8{ "start", "ref", "unref", "hasRef", "close" }) |name| {
        const method = try get(rt, port_prototype, name);
        try expect_error(rt, function.call(rt, method, wrong, &.{}), "message", "Illegal invocation");
    }

    // Transfer lists: null, an array, an options object with and without `transfer`.
    try testing.expectEqual(value_module.true_value, try call(rt, first, "postMessage", &.{ number(1), value_module.null_value }));
    _ = try call(rt, first, "postMessage", &.{ number(2), node_shared.make_array(rt) });
    const empty_option = object.create_plain_object(rt);
    node_shared.define_data(rt, empty_option, "transfer", node_shared.make_array(rt), property_table.attribute.default_data);
    _ = try call(rt, first, "postMessage", &.{ number(3), empty_option });
    _ = try call(rt, first, "postMessage", &.{ number(4), object.create_plain_object(rt) });
    const buffer_class = try node_shared.read_global(rt, "ArrayBuffer");
    const buffer = try function.construct(rt, buffer_class, &.{number(8)}, buffer_class);
    const transfer = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, transfer, buffer);
    _ = try call(rt, first, "postMessage", &.{ buffer, transfer });
    try testing.expectEqual(number(0), try get(rt, buffer, "byteLength"));

    // The second port does not receive yet, so the messages wait; the loop is not kept
    // alive by unreferenced ports.
    try testing.expectEqual(@as(u32, 1), rt.message_pending);
    try testing.expectEqual(@as(u32, 0), rt.message_referenced);
    try turn(rt);
    try testing.expectEqual(@as(u32, 0), rt.message_pending);
    _ = second;
}

test "messages reach node-style and web listeners in order, one callback each" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const channel_class = modules.export_of("node:internal/globals/messaging", "MessageChannel");
    const channel = try function.construct(rt, channel_class, &.{}, channel_class);
    const first = try get(rt, channel, "port1");
    const second = try get(rt, channel, "port2");

    // A node-style listener references and starts the port and gets the copies.
    const data_log = node_shared.make_array(rt);
    const message_text = text(rt, "message");
    try testing.expectEqual(second, try call(rt, second, "on", &.{ message_text, recorder(rt, data_log) }));
    try testing.expectEqual(value_module.true_value, try call(rt, second, "hasRef", &.{}));
    try testing.expectEqual(@as(u32, 1), rt.message_referenced);
    try testing.expect(event_loop.is_alive(rt));
    const sent = object.create_plain_object(rt);
    try testing.expectEqual(value_module.true_value, try call(rt, first, "postMessage", &.{sent}));
    _ = try call(rt, first, "postMessage", &.{text(rt, "two")});
    try testing.expectEqual(@as(u32, 1), rt.message_pending);
    try turn(rt);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, data_log));
    const got = try node_shared.array_at(rt, data_log, 0);
    try testing.expect(value_module.is_object(got));
    try testing.expect(got != sent);
    try expect_text(rt, try node_shared.array_at(rt, data_log, 1), "two");

    // onmessage adds a web listener that gets a MessageEvent with no ports.
    const event_log = node_shared.make_array(rt);
    try object.set_property(rt, second, define.key_of(rt, "onmessage"), recorder(rt, event_log));
    _ = try call(rt, first, "postMessage", &.{number(3)});
    try turn(rt);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, event_log));
    const event = try node_shared.array_at(rt, event_log, 0);
    try testing.expectEqual(number(3), try get(rt, event, "data"));
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, try get(rt, event, "ports")));
    try expect_text(rt, try get(rt, try get(rt, event, "constructor"), "name"), "MessageEvent");

    // Other types: emit runs node-style listeners with the value and web ones with a
    // CustomEvent, and says whether any were there; once comes off after one call and
    // leaves the type in eventNames, as node's dispatch does.
    const other_log = node_shared.make_array(rt);
    const other = text(rt, "other");
    _ = try call(rt, first, "addEventListener", &.{ other, recorder(rt, other_log) });
    try testing.expectEqual(value_module.true_value, try call(rt, first, "emit", &.{ other, number(7) }));
    try testing.expectEqual(value_module.false_value, try call(rt, first, "emit", &.{ text(rt, "none"), number(7) }));
    const custom = try node_shared.array_at(rt, other_log, 0);
    try testing.expectEqual(number(7), try get(rt, custom, "detail"));
    try expect_error(rt, call(rt, first, "emit", &.{number(5)}), "code", "ERR_INVALID_ARG_TYPE");
    const once_log = node_shared.make_array(rt);
    const single = text(rt, "single");
    _ = try call(rt, first, "once", &.{ single, recorder(rt, once_log) });
    _ = try call(rt, first, "emit", &.{ single, number(1) });
    _ = try call(rt, first, "emit", &.{ single, number(2) });
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, once_log));
    try testing.expectEqual(number(0), try call(rt, first, "listenerCount", &.{single}));
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, try call(rt, first, "eventNames", &.{})));
    const listener = recorder(rt, other_log);
    try testing.expectEqual(first, try call(rt, first, "addListener", &.{ single, listener }));
    try testing.expectEqual(first, try call(rt, first, "off", &.{ single, listener }));
    try testing.expectEqual(first, try call(rt, first, "removeListener", &.{ single, listener }));
    try testing.expectEqual(first, try call(rt, first, "removeAllListeners", &.{single}));
    try testing.expectEqual(first, try call(rt, first, "removeAllListeners", &.{}));
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, try call(rt, first, "eventNames", &.{})));

    // Turning onmessage off and taking the node-style listener off stops the port and
    // unreferences it, so the next message waits until start().
    try object.set_property(rt, second, define.key_of(rt, "onmessage"), value_module.null_value);
    _ = try call(rt, second, "removeAllListeners", &.{message_text});
    const late_log = node_shared.make_array(rt);
    const late = recorder(rt, late_log);
    _ = try call(rt, second, "on", &.{ message_text, late });
    _ = try call(rt, second, "off", &.{ message_text, late });
    try testing.expectEqual(value_module.false_value, try call(rt, second, "hasRef", &.{}));
    _ = try call(rt, first, "postMessage", &.{number(4)});
    try turn(rt);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, event_log));
    try testing.expect(try get(rt, second, "onmessage") == value_module.null_value);
    _ = try call(rt, second, "addEventListener", &.{ message_text, recorder(rt, late_log) });
    try turn(rt);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, late_log));

    // Emitting 'newListener' and 'removeListener' runs setupPortReferencing's node-style
    // listeners, which reference and unreference the port by the listener count.
    const fresh = try function.construct(rt, channel_class, &.{}, channel_class);
    const third = try get(rt, fresh, "port2");
    _ = try call(rt, third, "emit", &.{ text(rt, "newListener"), message_text });
    try testing.expectEqual(value_module.true_value, try call(rt, third, "hasRef", &.{}));
    _ = try call(rt, third, "emit", &.{ text(rt, "newListener"), other });
    _ = try call(rt, third, "emit", &.{ text(rt, "removeListener"), other });
    _ = try call(rt, third, "emit", &.{ text(rt, "removeListener"), message_text });
    try testing.expectEqual(value_module.false_value, try call(rt, third, "hasRef", &.{}));
}

test "closing a port closes its sibling after the messages it took" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const channel_class = modules.export_of("node:internal/globals/messaging", "MessageChannel");
    const channel = try function.construct(rt, channel_class, &.{}, channel_class);
    const first = try get(rt, channel, "port1");
    const second = try get(rt, channel, "port2");
    const close_text = text(rt, "close");
    const message_text = text(rt, "message");
    const data_log = node_shared.make_array(rt);
    _ = try call(rt, second, "on", &.{ message_text, recorder(rt, data_log) });
    const first_closed = node_shared.make_array(rt);
    const second_closed = node_shared.make_array(rt);
    _ = try call(rt, second, "addEventListener", &.{ close_text, recorder(rt, second_closed) });

    // close(cb) adds cb for 'close'; the port is closing until the close phase, then
    // closed, and its 'close' event is a MessagePortCloseEvent.
    _ = try call(rt, first, "postMessage", &.{number(1)});
    _ = try call(rt, first, "close", &.{recorder(rt, first_closed)});
    _ = try call(rt, first, "close", &.{});
    try testing.expectEqual(@as(u32, 1), rt.message_closing);
    try testing.expectEqual(value_module.false_value, try call(rt, first, "hasRef", &.{}));
    try testing.expectEqual(undefined_value, try call(rt, first, "postMessage", &.{number(2)}));
    try turn(rt);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, try node_shared.array_copy(rt, data_log)));
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, first_closed));
    const event = try node_shared.array_at(rt, first_closed, 0);
    try expect_text(rt, try get(rt, try get(rt, event, "constructor"), "name"), "MessagePortCloseEvent");
    try expect_text(rt, try get(rt, event, "type"), "close");

    // A closed port does nothing more; its sibling took the close message and closes in
    // the next turn.
    try testing.expectEqual(value_module.false_value, try call(rt, first, "hasRef", &.{}));
    _ = try call(rt, first, "start", &.{});
    _ = try call(rt, first, "ref", &.{});
    try testing.expectEqual(undefined_value, try call(rt, first, "postMessage", &.{number(3)}));
    try testing.expectEqual(value_module.false_value, try call(rt, second, "postMessage", &.{number(3)}));
    try turn(rt);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, second_closed));
    try testing.expectEqual(@as(u32, 0), rt.message_closing);
    try testing.expectEqual(@as(u32, 0), rt.message_referenced);
    try testing.expect(!event_loop.has_port_work(rt));

    // A port that does not receive keeps its sibling's close message behind a message it
    // has not read, so it stays open.
    const quiet = try function.construct(rt, channel_class, &.{}, channel_class);
    const quiet_first = try get(rt, quiet, "port1");
    const quiet_second = try get(rt, quiet, "port2");
    _ = try call(rt, quiet_first, "postMessage", &.{number(1)});
    _ = try call(rt, quiet_first, "close", &.{});
    try turn(rt);
    try turn(rt);
    try testing.expectEqual(value_module.false_value, try call(rt, quiet_second, "postMessage", &.{number(1)}));
    _ = try call(rt, quiet_second, "close", &.{});
    try turn(rt);

    // The event loop runs the ports to the end: a listener that closes its port on the
    // first message lets the loop finish.
    const looped = try function.construct(rt, channel_class, &.{}, channel_class);
    const looped_first = try get(rt, looped, "port1");
    const looped_second = try get(rt, looped, "port2");
    const closer = define.create_function(rt, close_body, text(rt, "closer"), 1);
    define.slots_of(closer)[1] = looped_second;
    _ = try call(rt, looped_second, "on", &.{ message_text, closer });
    _ = try call(rt, looped_first, "postMessage", &.{number(1)});
    try testing.expect(event_loop.run_event_loop(rt) == .completed);
    try testing.expectEqual(@as(u32, 0), rt.message_referenced);
    try testing.expectEqual(@as(u32, 0), rt.message_closing);
}

test "emitMessage falls back to onmessage and an error re-triggers the port" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const channel_class = modules.export_of("node:internal/globals/messaging", "MessageChannel");
    const channel = try function.construct(rt, channel_class, &.{}, channel_class);
    const first = try get(rt, channel, "port1");
    const second = try get(rt, channel, "port2");
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const hybrid = try call(rt, symbol_global, "for", &.{text(rt, "nodejs.internal.kHybridDispatch")});

    // With no kHybridDispatch function, an own onmessage function gets a plain event.
    _ = try call(rt, second, "start", &.{});
    try object.create_data_property_or_throw(rt, second, hybrid, number(1));
    const log = node_shared.make_array(rt);
    try object.create_data_property_or_throw(rt, second, define.key_of(rt, "onmessage"), recorder(rt, log));
    _ = try call(rt, first, "postMessage", &.{number(5)});
    try turn(rt);
    const event = try node_shared.array_at(rt, log, 0);
    try testing.expectEqual(number(5), try get(rt, event, "data"));
    try testing.expectEqual(second, try get(rt, event, "target"));
    try object.create_data_property_or_throw(rt, second, define.key_of(rt, "onmessage"), number(1));
    _ = try call(rt, first, "postMessage", &.{number(6)});
    try turn(rt);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, log));

    // A kHybridDispatch that throws ends the pass with the error and triggers the port
    // again, so the next pass delivers the rest.
    const thrower = define.create_function(rt, throw_body, text(rt, "thrower"), 0);
    try object.create_data_property_or_throw(rt, second, hybrid, thrower);
    _ = try call(rt, first, "postMessage", &.{number(7)});
    _ = try call(rt, first, "postMessage", &.{number(8)});
    const outcome = event_loop.run_port_messages(rt);
    try testing.expect(outcome == .uncaught);
    try testing.expectEqual(@as(u32, 1), rt.message_pending);
    _ = try object.delete(rt, second, hybrid);
    try turn(rt);
    try testing.expectEqual(@as(u32, 0), rt.message_pending);

    // An error from a close callback ends the close pass with it.
    const message_port = modules.export_of("node:internal/globals/messaging", "MessagePort");
    _ = message_port;
    try object.create_data_property_or_throw(rt, first, define.key_of(rt, "dispatchEvent"), thrower);
    _ = try call(rt, first, "close", &.{});
    try testing.expect(event_loop.run_port_closes(rt) == .uncaught);
}

test "MessagePort's kCreateEvent makes MessageEvents only for message types" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const channel_class = modules.export_of("node:internal/globals/messaging", "MessageChannel");
    const channel = try function.construct(rt, channel_class, &.{}, channel_class);
    const port = try get(rt, channel, "port1");
    const create_key = modules.export_of("node:internal/globals/event-target", "kCreateEvent");
    const create = try object.get_property(rt, port, create_key);
    const error_event = try function.call(rt, create, port, &.{ number(1), text(rt, "messageerror") });
    try expect_text(rt, try get(rt, try get(rt, error_event, "constructor"), "name"), "MessageEvent");
    try expect_text(rt, try get(rt, error_event, "type"), "messageerror");
    const custom = try function.call(rt, create, port, &.{ number(2), text(rt, "other") });
    try expect_text(rt, try get(rt, try get(rt, custom, "constructor"), "name"), "CustomEvent");
    try testing.expectEqual(number(2), try get(rt, custom, "detail"));
    const not_text = try function.call(rt, create, port, &.{ number(3), number(4) });
    try expect_text(rt, try get(rt, try get(rt, not_text, "constructor"), "name"), "CustomEvent");
}

test "BroadcastChannel delivers to the other channels of its name" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const broadcast_class = modules.export_of("node:internal/globals/messaging", "BroadcastChannel");
    try testing.expectEqual(broadcast_class, try node_shared.read_global(rt, "BroadcastChannel"));

    // The constructor needs new and a name; the methods need a BroadcastChannel.
    try expect_error(rt, function.call(rt, broadcast_class, undefined_value, &.{text(rt, "x")}), "name", "TypeError");
    try expect_error(rt, function.construct(rt, broadcast_class, &.{}, broadcast_class), "code", "ERR_MISSING_ARGS");
    const prototype = try get(rt, broadcast_class, "prototype");
    const close = try get(rt, prototype, "close");
    try expect_error(rt, function.call(rt, close, object.create_plain_object(rt), &.{}), "code", "ERR_INVALID_THIS");
    try expect_error(rt, function.call(rt, close, value_module.null_value, &.{}), "code", "ERR_INVALID_THIS");

    const news = text(rt, "news");
    const first = try function.construct(rt, broadcast_class, &.{news}, broadcast_class);
    const second = try function.construct(rt, broadcast_class, &.{news}, broadcast_class);
    const third = try function.construct(rt, broadcast_class, &.{news}, broadcast_class);
    const other = try function.construct(rt, broadcast_class, &.{number(5)}, broadcast_class);
    try expect_text(rt, try get(rt, first, "name"), "news");
    try expect_text(rt, try get(rt, other, "name"), "5");
    try testing.expectEqual(@as(u32, 4), rt.message_referenced);
    try testing.expectEqual(first, try call(rt, first, "unref", &.{}));
    try testing.expectEqual(@as(u32, 3), rt.message_referenced);
    try testing.expectEqual(first, try call(rt, first, "ref", &.{}));
    try expect_error(rt, call(rt, first, "postMessage", &.{}), "code", "ERR_MISSING_ARGS");

    const logs = [_]Value{ node_shared.make_array(rt), node_shared.make_array(rt), node_shared.make_array(rt), node_shared.make_array(rt) };
    const channels = [_]Value{ first, second, third, other };
    for (channels, logs) |channel, log| {
        try object.set_property(rt, channel, define.key_of(rt, "onmessage"), recorder(rt, log));
    }
    _ = try call(rt, first, "postMessage", &.{text(rt, "one")});
    _ = try call(rt, second, "postMessage", &.{text(rt, "two")});
    try turn(rt);
    const expected = [_]u64{ 1, 1, 2, 0 };
    for (logs, expected) |log, count| {
        try testing.expectEqual(count, try node_shared.array_length(rt, log));
    }
    const event = try node_shared.array_at(rt, logs[0], 0);
    try expect_text(rt, try get(rt, event, "data"), "two");
    try expect_text(rt, try get(rt, try get(rt, event, "constructor"), "name"), "MessageEvent");

    // Closing forgets the port; a closed channel throws InvalidStateError, and ref, unref
    // and close do nothing more.
    _ = try call(rt, first, "close", &.{});
    _ = try call(rt, first, "close", &.{});
    try expect_error(rt, call(rt, first, "postMessage", &.{number(1)}), "name", "InvalidStateError");
    try testing.expectEqual(first, try call(rt, first, "ref", &.{}));
    try testing.expectEqual(first, try call(rt, first, "unref", &.{}));
    try turn(rt);

    // A channel alone in its name posts to nobody; a handle closed under the channel
    // makes postMessage throw that the message could not be posted.
    const handle_key = try own_symbol(rt, other, "kHandle");
    _ = try call(rt, other, "postMessage", &.{number(1)});
    const handle = try object.get_property(rt, other, handle_key);
    _ = try call(rt, handle, "close", &.{});
    try expect_error(rt, call(rt, other, "postMessage", &.{number(1)}), "message", "Message could not be posted.");
    try turn(rt);
    for ([_]Value{ second, third, other }) |channel| {
        _ = try call(rt, channel, "close", &.{});
    }
    try turn(rt);
    try testing.expectEqual(@as(u32, 0), rt.message_referenced);
}

test "a transfer list cannot go to more than one port" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const broadcast_class = modules.export_of("node:internal/globals/messaging", "BroadcastChannel");
    const name = text(rt, "group");
    const first = try function.construct(rt, broadcast_class, &.{name}, broadcast_class);
    _ = try function.construct(rt, broadcast_class, &.{name}, broadcast_class);
    _ = try function.construct(rt, broadcast_class, &.{name}, broadcast_class);
    const handle = try object.get_property(rt, first, try own_symbol(rt, first, "kHandle"));
    const posted = try call(rt, handle, "postMessage", &.{ number(1), node_shared.make_array(rt) });
    try testing.expectEqual(undefined_value, posted);
    try testing.expectEqual(value_module.true_value, try call(rt, handle, "postMessage", &.{number(1)}));
}

test "a closing port takes no async trigger and a primitive this is no port" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const port_class = modules.export_of("node:internal/globals/messaging", "MessagePort");
    const channel_class = modules.export_of("node:internal/globals/messaging", "MessageChannel");
    const post = try get(rt, try get(rt, port_class, "prototype"), "postMessage");
    try expect_error(rt, function.call(rt, post, undefined_value, &.{number(1)}), "message", "Illegal invocation");

    // A message posted to a closing port is queued but does not trigger it.
    const channel = try function.construct(rt, channel_class, &.{}, channel_class);
    const first = try get(rt, channel, "port1");
    const second = try get(rt, channel, "port2");
    _ = try call(rt, second, "start", &.{});
    _ = try call(rt, second, "close", &.{});
    try testing.expectEqual(value_module.true_value, try call(rt, first, "postMessage", &.{number(1)}));
    try testing.expectEqual(@as(u32, 0), rt.message_pending);
    try turn(rt);
    try turn(rt);
    try testing.expectEqual(@as(u32, 0), rt.message_closing);
}
