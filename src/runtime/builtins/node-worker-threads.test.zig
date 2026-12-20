//
// Tests node-worker-threads.zig: node:worker_threads' exports for the main thread, the
// environment data, postMessageToThread's checks, responses and timing, and, through the
// module's exports, the parts other modules give it: markAsUncloneable and the transfer
// checks of structuredClone and postMessage (node-clone.zig), receiveMessageOnPort and
// moveMessagePortToContext (node-messaging.zig), and the shared untransferable marks.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const node_worker_threads = @import("node-worker-threads.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const path = "node:worker_threads";

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn number(value: f64) Value {
    return value_module.from_number(value);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

fn thrown_by(rt: *Runtime, result: Thrown!Value) !Value {
    const outcome = test_runtime.outcome_of(rt, result);
    try testing.expect(outcome == .thrown);
    return outcome.thrown;
}

//
// Expects `error_value` to have the name, code (when given) and message.
//
fn expect_fields(rt: *Runtime, error_value: Value, name: []const u8, code: ?[]const u8, message: []const u8) !void {
    try expect_text(rt, try get(rt, error_value, "name"), name);
    if (code) |expected| {
        try expect_text(rt, try get(rt, error_value, "code"), expected);
    }
    try expect_text(rt, try get(rt, error_value, "message"), message);
}

//
// Expects `result` to throw an error with the name, code (when given) and message.
//
fn expect_throw(rt: *Runtime, result: Thrown!Value, name: []const u8, code: ?[]const u8, message: []const u8) !void {
    try expect_fields(rt, try thrown_by(rt, result), name, code, message);
}

fn drain(rt: *Runtime) !void {
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
}

fn state_of_promise(value: Value) u64 {
    return promise.promise_of(value).state;
}

//
// Expects `value` to be a promise rejected with an error with the code and message.
//
fn expect_rejected(rt: *Runtime, value: Value, name: []const u8, code: []const u8, message: []const u8) !void {
    try testing.expect(promise.is_promise(value));
    try testing.expectEqual(object_layout.promise_state.rejected, state_of_promise(value));
    const reason = promise.promise_of(value).result;
    try expect_fields(rt, reason, name, code, message);
    promise.untrack_rejection(rt, value);
}

//
// A native listener that pushes its first argument onto the array in its second slot.
//
fn record_body(rt: *Runtime, native: *const NativeCall) Thrown!Value {
    _ = try node_shared.array_push(rt, define.slots_of(native.callee)[1], define.argument(native, 0));
    return undefined_value;
}

//
// A native listener that always throws.
//
fn throw_body(rt: *Runtime, native: *const NativeCall) Thrown!Value {
    _ = native;
    return @import("node-crypto.zig").throw_coded_error(rt, "Error", "ERR_TEST", "thrown");
}

fn turn(rt: *Runtime) !void {
    try testing.expect(event_loop.run_port_messages(rt) == .completed);
    try testing.expect(event_loop.run_port_closes(rt) == .completed);
}

fn call_export(rt: *Runtime, modules: *node_modules_test.NativeModules, name: []const u8, arguments: []const Value) Thrown!Value {
    return function.call(rt, modules.export_of(path, name), undefined_value, arguments);
}

fn structured_clone(rt: *Runtime, arguments: []const Value) Thrown!Value {
    const clone = try node_shared.read_global(rt, "structuredClone");
    return function.call(rt, clone, undefined_value, arguments);
}

fn transfer_options(rt: *Runtime, list: Value) Value {
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "transfer", list, property_table.attribute.default_data);
    return options;
}

fn list_of(rt: *Runtime, items: []const Value) !Value {
    const made = node_shared.make_array(rt);
    for (items) |item| {
        _ = try node_shared.array_push(rt, made, item);
    }
    return made;
}

fn new_buffer(rt: *Runtime, length: f64) !Value {
    const constructor = try node_shared.read_global(rt, "ArrayBuffer");
    return function.construct(rt, constructor, &.{number(length)}, constructor);
}

fn new_channel(rt: *Runtime) !Value {
    const channel_class = try node_shared.read_global(rt, "MessageChannel");
    return function.construct(rt, channel_class, &.{}, channel_class);
}

test "the exports are node's main-thread values, shared with the modules they come from" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    try testing.expectEqual(value_module.false_value, modules.export_of(path, "isInternalThread"));
    try testing.expectEqual(value_module.true_value, modules.export_of(path, "isMainThread"));
    try testing.expectEqual(number(0), modules.export_of(path, "threadId"));
    try expect_text(rt, modules.export_of(path, "threadName"), "");
    try testing.expectEqual(null_value, modules.export_of(path, "parentPort"));
    try testing.expectEqual(null_value, modules.export_of(path, "workerData"));
    const limits = modules.export_of(path, "resourceLimits");
    try testing.expectEqual(@as(usize, 0), object.keys_of(try object.own_property_keys(rt, limits)).len);
    const share_env = modules.export_of(path, "SHARE_ENV");
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const registered = try node_shared.call_method(rt, symbol_global, "for", &.{text(rt, "nodejs.worker_threads.SHARE_ENV")});
    try testing.expectEqual(registered, share_env);
    for ([_][]const u8{ "MessagePort", "MessageChannel", "BroadcastChannel" }) |name| {
        try testing.expectEqual(try node_shared.read_global(rt, name), modules.export_of(path, name));
    }
    for ([_][]const u8{ "markAsUncloneable", "moveMessagePortToContext", "receiveMessageOnPort" }) |name| {
        try testing.expectEqual(modules.export_of("node:internal/globals/messaging", name), modules.export_of(path, name));
    }
    for ([_][]const u8{ "markAsUntransferable", "isMarkedAsUntransferable" }) |name| {
        try testing.expectEqual(modules.export_of("node:internal/buffer", name), modules.export_of(path, name));
    }
    const navigator = try node_shared.read_global(rt, "navigator");
    try testing.expectEqual(try get(rt, navigator, "locks"), modules.export_of(path, "locks"));

    // module.exports holds every export in node's order, as enumerable data properties.
    const exports = modules.export_of(path, "default");
    const keys = object.keys_of(try object.own_property_keys(rt, exports));
    try testing.expectEqual(node_worker_threads.export_names.len, keys.len);
    for (node_worker_threads.export_names, keys) |name, key| {
        try expect_text(rt, key, name);
        try testing.expectEqual(modules.export_of(path, name), try get(rt, exports, name));
        var descriptor: object.PropertyDescriptor = undefined;
        try testing.expect(try object.get_own_property(rt, exports, define.key_of(rt, name), &descriptor));
        try testing.expect(!object.is_accessor_descriptor(&descriptor));
    }

    // The functions' names and lengths are node's.
    const lengths = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "postMessageToThread", .length = 4 },
        .{ .name = "setEnvironmentData", .length = 2 },
        .{ .name = "getEnvironmentData", .length = 1 },
        .{ .name = "markAsUncloneable", .length = 1 },
        .{ .name = "moveMessagePortToContext", .length = 0 },
        .{ .name = "receiveMessageOnPort", .length = 1 },
    };
    for (lengths) |entry| {
        const made = modules.export_of(path, entry.name);
        try expect_text(rt, try get(rt, made, "name"), entry.name);
        try testing.expectEqual(number(entry.length), try get(rt, made, "length"));
    }
}

test "setEnvironmentData and getEnvironmentData keep one Map for the process" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const key = object.create_plain_object(rt);
    try testing.expectEqual(undefined_value, try call_export(rt, &modules, "getEnvironmentData", &.{key}));
    try testing.expectEqual(undefined_value, try call_export(rt, &modules, "setEnvironmentData", &.{ key, number(5) }));
    try testing.expectEqual(number(5), try call_export(rt, &modules, "getEnvironmentData", &.{key}));
    _ = try call_export(rt, &modules, "setEnvironmentData", &.{ text(rt, "k"), null_value });
    try testing.expectEqual(null_value, try call_export(rt, &modules, "getEnvironmentData", &.{text(rt, "k")}));
    _ = try call_export(rt, &modules, "setEnvironmentData", &.{ key, undefined_value });
    try testing.expectEqual(undefined_value, try call_export(rt, &modules, "getEnvironmentData", &.{key}));
    _ = try call_export(rt, &modules, "setEnvironmentData", &.{key});
    try testing.expectEqual(undefined_value, try call_export(rt, &modules, "getEnvironmentData", &.{key}));
    // They are plain functions, so new makes an object, as it does for node's.
    const set = modules.export_of(path, "setEnvironmentData");
    try testing.expect(value_module.is_object(try function.construct(rt, set, &.{}, set)));
    const get_data = modules.export_of(path, "getEnvironmentData");
    try testing.expect(value_module.is_object(try function.construct(rt, get_data, &.{}, get_data)));
}

test "markAsUncloneable makes structuredClone and postMessage throw node's DataCloneError" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const message = "Cannot clone object of unsupported type.";
    // A primitive is left alone.
    for ([_]Value{ number(1), null_value, undefined_value, text(rt, "s") }) |primitive| {
        try testing.expectEqual(undefined_value, try call_export(rt, &modules, "markAsUncloneable", &.{primitive}));
    }
    const plain = object.create_plain_object(rt);
    try testing.expect(value_module.is_object(try structured_clone(rt, &.{plain})));
    _ = try call_export(rt, &modules, "markAsUncloneable", &.{plain});
    try testing.expect(try node_shared.is_marked(rt, .uncloneable, plain));
    try testing.expect(!try node_shared.is_marked(rt, .uncloneable, number(1)));
    try expect_throw(rt, structured_clone(rt, &.{plain}), "DataCloneError", null, message);
    const outer = try list_of(rt, &.{plain});
    try expect_throw(rt, structured_clone(rt, &.{outer}), "DataCloneError", null, message);
    // An error is asked about too, an array is not.
    const error_constructor = try node_shared.read_global(rt, "Error");
    const error_value = try function.construct(rt, error_constructor, &.{text(rt, "x")}, error_constructor);
    _ = try call_export(rt, &modules, "markAsUncloneable", &.{error_value});
    try expect_throw(rt, structured_clone(rt, &.{error_value}), "DataCloneError", null, message);
    const array_value = try list_of(rt, &.{number(1)});
    _ = try call_export(rt, &modules, "markAsUncloneable", &.{array_value});
    try testing.expect(value_module.is_object(try structured_clone(rt, &.{array_value})));
    // A marked function still throws the function's own error.
    const marked_function = modules.export_of(path, "getEnvironmentData");
    _ = try call_export(rt, &modules, "markAsUncloneable", &.{marked_function});
    const thrown = try thrown_by(rt, structured_clone(rt, &.{marked_function}));
    try expect_text(rt, try get(rt, thrown, "name"), "DataCloneError");
    // postMessage serializes the same way.
    const channel = try new_channel(rt);
    const port1 = try get(rt, channel, "port1");
    try expect_throw(rt, node_shared.call_method(rt, port1, "postMessage", &.{plain}), "DataCloneError", null, message);
    // new markAsUncloneable() makes an object, as for node's plain function.
    const mark = modules.export_of(path, "markAsUncloneable");
    try testing.expect(value_module.is_object(try function.construct(rt, mark, &.{}, mark)));
    _ = try node_shared.call_method(rt, port1, "close", &.{});
    try turn(rt);
}

test "transfer lists are checked in node's order, untransferable marks included" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const unsupported = "Cannot transfer object of unsupported type.";
    const invalid = "Found invalid value in transferList.";
    const marked = try new_buffer(rt, 8);
    _ = try call_export(rt, &modules, "markAsUntransferable", &.{marked});
    // Marking through worker_threads is seen through node:internal/buffer and back.
    const buffer_is_marked = modules.export_of("node:internal/buffer", "isMarkedAsUntransferable");
    try testing.expectEqual(value_module.true_value, try function.call(rt, buffer_is_marked, undefined_value, &.{marked}));
    try testing.expectEqual(value_module.true_value, try call_export(rt, &modules, "isMarkedAsUntransferable", &.{marked}));
    const plain = object.create_plain_object(rt);
    try testing.expectEqual(value_module.false_value, try call_export(rt, &modules, "isMarkedAsUntransferable", &.{plain}));
    try testing.expectEqual(value_module.false_value, try call_export(rt, &modules, "isMarkedAsUntransferable", &.{null_value}));

    // structuredClone: the option is a sequence of objects first.
    try expect_throw(rt, structured_clone(rt, &.{ number(1), transfer_options(rt, number(5)) }), "TypeError", "ERR_INVALID_ARG_TYPE", "Failed to execute 'structuredClone': transfer in Options cannot be converted to sequence.");
    try expect_throw(rt, structured_clone(rt, &.{ number(1), transfer_options(rt, plain) }), "TypeError", "ERR_INVALID_ARG_TYPE", "Failed to execute 'structuredClone': transfer in Options cannot be converted to sequence.");
    const fresh = try new_buffer(rt, 4);
    try expect_throw(rt, structured_clone(rt, &.{ number(1), transfer_options(rt, try list_of(rt, &.{ fresh, number(1) })) }), "TypeError", "ERR_INVALID_ARG_TYPE", "Failed to execute 'structuredClone': transfer in Options[1] is not an object.");
    try testing.expectEqual(number(4), try get(rt, fresh, "byteLength"));
    // Then each entry, in order, before any buffer moves.
    try expect_throw(rt, structured_clone(rt, &.{ number(1), transfer_options(rt, try list_of(rt, &.{ marked, marked })) }), "DataCloneError", null, unsupported);
    try expect_throw(rt, structured_clone(rt, &.{ number(1), transfer_options(rt, try list_of(rt, &.{ fresh, marked })) }), "DataCloneError", null, unsupported);
    try testing.expectEqual(number(4), try get(rt, fresh, "byteLength"));
    try expect_throw(rt, structured_clone(rt, &.{ number(1), transfer_options(rt, try list_of(rt, &.{ plain, marked })) }), "DataCloneError", null, invalid);
    try expect_throw(rt, structured_clone(rt, &.{ number(1), transfer_options(rt, try list_of(rt, &.{ fresh, fresh })) }), "DataCloneError", null, "Transfer list contains duplicate ArrayBuffer");
    _ = try call_export(rt, &modules, "markAsUntransferable", &.{plain});
    try expect_throw(rt, structured_clone(rt, &.{ number(1), transfer_options(rt, try list_of(rt, &.{plain})) }), "DataCloneError", null, unsupported);
    const detached = try new_buffer(rt, 2);
    _ = try node_shared.call_method(rt, detached, "transfer", &.{});
    try expect_throw(rt, structured_clone(rt, &.{ number(1), transfer_options(rt, try list_of(rt, &.{detached})) }), "DataCloneError", null, unsupported);
    // A marked buffer still clones by copying.
    const copy = try structured_clone(rt, &.{marked});
    try testing.expectEqual(number(8), try get(rt, copy, "byteLength"));
    // A good transfer moves the buffer.
    const moved = try structured_clone(rt, &.{ fresh, transfer_options(rt, try list_of(rt, &.{fresh})) });
    try testing.expectEqual(number(4), try get(rt, moved, "byteLength"));
    try testing.expectEqual(number(0), try get(rt, fresh, "byteLength"));

    // postMessage reads its list without the sequence conversion.
    const channel = try new_channel(rt);
    const port1 = try get(rt, channel, "port1");
    try expect_throw(rt, node_shared.call_method(rt, port1, "postMessage", &.{ number(1), try list_of(rt, &.{number(1)}) }), "DataCloneError", null, invalid);
    const other = try new_buffer(rt, 3);
    try expect_throw(rt, node_shared.call_method(rt, port1, "postMessage", &.{ number(1), try list_of(rt, &.{ other, marked }) }), "DataCloneError", null, unsupported);
    try testing.expectEqual(number(3), try get(rt, other, "byteLength"));
    _ = try node_shared.call_method(rt, port1, "close", &.{});
    try turn(rt);
}

test "receiveMessageOnPort takes the next message off a port, as node's binding does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const not_a_port = "The \"port\" argument must be a MessagePort instance";
    try expect_throw(rt, call_export(rt, &modules, "receiveMessageOnPort", &.{}), "TypeError", "ERR_INVALID_ARG_TYPE", not_a_port);
    try expect_throw(rt, call_export(rt, &modules, "receiveMessageOnPort", &.{null_value}), "TypeError", "ERR_INVALID_ARG_TYPE", not_a_port);
    try expect_throw(rt, call_export(rt, &modules, "receiveMessageOnPort", &.{number(3)}), "TypeError", "ERR_INVALID_ARG_TYPE", not_a_port);
    try expect_throw(rt, call_export(rt, &modules, "receiveMessageOnPort", &.{object.create_plain_object(rt)}), "TypeError", "ERR_INVALID_ARG_TYPE", not_a_port);
    const port_class = try node_shared.read_global(rt, "MessagePort");
    const port_prototype = try get(rt, port_class, "prototype");
    try expect_throw(rt, call_export(rt, &modules, "receiveMessageOnPort", &.{object.create_object(rt, port_prototype)}), "TypeError", "ERR_INVALID_ARG_TYPE", not_a_port);

    const channel = try new_channel(rt);
    const port1 = try get(rt, channel, "port1");
    const port2 = try get(rt, channel, "port2");
    try testing.expectEqual(undefined_value, try call_export(rt, &modules, "receiveMessageOnPort", &.{port2}));
    const payload = object.create_plain_object(rt);
    try node_shared.set_property(rt, payload, "a", number(1));
    _ = try node_shared.call_method(rt, port1, "postMessage", &.{payload});
    _ = try node_shared.call_method(rt, port1, "postMessage", &.{number(2)});
    const first = try call_export(rt, &modules, "receiveMessageOnPort", &.{port2});
    const first_message = try get(rt, first, "message");
    try testing.expect(first_message != payload);
    try testing.expectEqual(number(1), try get(rt, first_message, "a"));
    const second = try call_export(rt, &modules, "receiveMessageOnPort", &.{port2});
    try testing.expectEqual(number(2), try get(rt, second, "message"));
    try testing.expectEqual(undefined_value, try call_export(rt, &modules, "receiveMessageOnPort", &.{port2}));
    // new receiveMessageOnPort(port) gives the result object, or the new object for none.
    const receive = modules.export_of(path, "receiveMessageOnPort");
    _ = try node_shared.call_method(rt, port1, "postMessage", &.{number(3)});
    const constructed = try function.construct(rt, receive, &.{port2}, receive);
    try testing.expectEqual(number(3), try get(rt, constructed, "message"));
    try testing.expect(value_module.is_object(try function.construct(rt, receive, &.{port2}, receive)));

    // A closing port still gives its messages; once closed it gives none.
    _ = try node_shared.call_method(rt, port1, "postMessage", &.{number(4)});
    _ = try node_shared.call_method(rt, port2, "close", &.{});
    const closing = try call_export(rt, &modules, "receiveMessageOnPort", &.{port2});
    try testing.expectEqual(number(4), try get(rt, closing, "message"));
    _ = try node_shared.call_method(rt, port1, "postMessage", &.{number(5)});
    try turn(rt);
    try testing.expectEqual(undefined_value, try call_export(rt, &modules, "receiveMessageOnPort", &.{port2}));
    // The close message the sibling got closes it and gives no message.
    try testing.expectEqual(undefined_value, try call_export(rt, &modules, "receiveMessageOnPort", &.{port1}));
    try turn(rt);

    // A BroadcastChannel gives its port's messages until it is closed.
    const broadcast_class = try node_shared.read_global(rt, "BroadcastChannel");
    const sender = try function.construct(rt, broadcast_class, &.{text(rt, "x")}, broadcast_class);
    const receiver = try function.construct(rt, broadcast_class, &.{text(rt, "x")}, broadcast_class);
    _ = try node_shared.call_method(rt, sender, "postMessage", &.{text(rt, "hi")});
    const got = try call_export(rt, &modules, "receiveMessageOnPort", &.{receiver});
    try expect_text(rt, try get(rt, got, "message"), "hi");
    try testing.expectEqual(undefined_value, try call_export(rt, &modules, "receiveMessageOnPort", &.{sender}));
    _ = try node_shared.call_method(rt, sender, "close", &.{});
    _ = try node_shared.call_method(rt, receiver, "close", &.{});
    try expect_throw(rt, call_export(rt, &modules, "receiveMessageOnPort", &.{receiver}), "TypeError", "ERR_INVALID_ARG_TYPE", not_a_port);
    try turn(rt);
}

test "moveMessagePortToContext checks its arguments in node's order and finds no context" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const not_a_port = "The \"port\" argument must be a MessagePort instance";
    const sandbox = object.create_plain_object(rt);
    try expect_throw(rt, call_export(rt, &modules, "moveMessagePortToContext", &.{}), "TypeError", "ERR_INVALID_ARG_TYPE", not_a_port);
    try expect_throw(rt, call_export(rt, &modules, "moveMessagePortToContext", &.{ sandbox, sandbox }), "TypeError", "ERR_INVALID_ARG_TYPE", not_a_port);
    const channel = try new_channel(rt);
    const port1 = try get(rt, channel, "port1");
    try expect_throw(rt, call_export(rt, &modules, "moveMessagePortToContext", &.{port1}), "TypeError", "ERR_INVALID_ARG_TYPE", "Invalid context argument");
    try expect_throw(rt, call_export(rt, &modules, "moveMessagePortToContext", &.{ port1, sandbox }), "TypeError", "ERR_INVALID_ARG_TYPE", "Invalid context argument");
    _ = try node_shared.call_method(rt, port1, "close", &.{});
    const closed = "Cannot send data on closed MessagePort";
    try expect_throw(rt, call_export(rt, &modules, "moveMessagePortToContext", &.{ port1, sandbox }), "Error", "ERR_CLOSED_MESSAGE_PORT", closed);
    try turn(rt);
    try expect_throw(rt, call_export(rt, &modules, "moveMessagePortToContext", &.{ port1, sandbox }), "Error", "ERR_CLOSED_MESSAGE_PORT", closed);
    try turn(rt);
}

test "postMessageToThread rejects in node's order and settles a microtask later" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const same = "Cannot sent a message to the same thread";
    const failed = "Cannot find the destination thread or listener";
    const timeout_message = "Sending a message to another thread timed out";
    // Errors before the await reject the promise before it is returned.
    const own = try call_export(rt, &modules, "postMessageToThread", &.{ number(0), text(rt, "x") });
    try expect_rejected(rt, own, "Error", "ERR_WORKER_MESSAGING_SAME_THREAD", same);
    const negative_zero = try call_export(rt, &modules, "postMessageToThread", &.{ number(-0.0), text(rt, "x") });
    try expect_rejected(rt, negative_zero, "Error", "ERR_WORKER_MESSAGING_SAME_THREAD", same);
    const negative = try call_export(rt, &modules, "postMessageToThread", &.{ number(0), text(rt, "x"), number(-1) });
    try expect_rejected(rt, negative, "RangeError", "ERR_OUT_OF_RANGE", "The value of \"timeout\" is out of range. It must be >= 0. Received -1");
    const typed = try call_export(rt, &modules, "postMessageToThread", &.{ number(5), text(rt, "x"), node_shared.make_array(rt), text(rt, "1") });
    try expect_rejected(rt, typed, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"timeout\" argument must be of type number. Received type string ('1')");

    // Any other thread has no port: the promise is pending, then rejects a microtask later.
    const unknown = try call_export(rt, &modules, "postMessageToThread", &.{ number(5), text(rt, "x") });
    try testing.expect(promise.is_pending(unknown));
    const named = try call_export(rt, &modules, "postMessageToThread", &.{ text(rt, "0"), text(rt, "x") });
    const string_list = try call_export(rt, &modules, "postMessageToThread", &.{ number(5), text(rt, "x"), text(rt, "1") });
    const long_wait = try call_export(rt, &modules, "postMessageToThread", &.{ number(5), text(rt, "x"), number(10) });
    const forever = try call_export(rt, &modules, "postMessageToThread", &.{ number(5), text(rt, "x"), node_shared.make_array(rt), number(std.math.inf(f64)) });
    // A timeout that is no whole nanosecond times out at once, as Atomics.waitAsync does.
    const zero = try call_export(rt, &modules, "postMessageToThread", &.{ number(5), text(rt, "x"), number(0) });
    const zero_list = try call_export(rt, &modules, "postMessageToThread", &.{ number(5), text(rt, "x"), node_shared.make_array(rt), number(0) });
    const tiny = try call_export(rt, &modules, "postMessageToThread", &.{ number(5), text(rt, "x"), number(1e-9) });
    try drain(rt);
    try expect_rejected(rt, unknown, "Error", "ERR_WORKER_MESSAGING_FAILED", failed);
    try expect_rejected(rt, named, "Error", "ERR_WORKER_MESSAGING_FAILED", failed);
    try expect_rejected(rt, string_list, "Error", "ERR_WORKER_MESSAGING_FAILED", failed);
    try expect_rejected(rt, long_wait, "Error", "ERR_WORKER_MESSAGING_FAILED", failed);
    try expect_rejected(rt, forever, "Error", "ERR_WORKER_MESSAGING_FAILED", failed);
    try expect_rejected(rt, zero, "Error", "ERR_WORKER_MESSAGING_TIMEOUT", timeout_message);
    try expect_rejected(rt, zero_list, "Error", "ERR_WORKER_MESSAGING_TIMEOUT", timeout_message);
    try expect_rejected(rt, tiny, "Error", "ERR_WORKER_MESSAGING_TIMEOUT", timeout_message);

    try testing.expect(node_worker_threads.waits_for_response(undefined_value));
    try testing.expect(node_worker_threads.waits_for_response(number(1e-6)));
    try testing.expect(!node_worker_threads.waits_for_response(number(0)));
}

test "a message for the main thread is emitted on process as workerMessage" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const post = modules.export_of(path, "postMessageToThread");
    const state = define.slots_of(post)[0];
    const process = try node_shared.state_get(rt, state, "process");
    const name = text(rt, "workerMessage");
    // No listener: no listeners.
    try testing.expectEqual(node_worker_threads.result_no_listeners, try node_worker_threads.send_message_to_worker(rt, state, 3, number(0), text(rt, "v"), undefined_value));
    // A listener gets the value and the source thread's id: delivered.
    const log = node_shared.make_array(rt);
    const listener = define.create_function(rt, record_body, text(rt, "listener"), 2);
    define.slots_of(listener)[1] = log;
    _ = try node_shared.call_method(rt, process, "on", &.{ name, listener });
    try testing.expectEqual(node_worker_threads.result_delivered, try node_worker_threads.receive_message_from_worker(rt, state, number(3), text(rt, "v")));
    try expect_text(rt, try node_shared.array_at(rt, log, 0), "v");
    _ = try node_shared.call_method(rt, process, "off", &.{ name, listener });
    // A listener that throws: listener error.
    const thrower = define.create_function(rt, throw_body, text(rt, "thrower"), 0);
    _ = try node_shared.call_method(rt, process, "on", &.{ name, thrower });
    try testing.expectEqual(node_worker_threads.result_listener_error, try node_worker_threads.receive_message_from_worker(rt, state, number(3), text(rt, "v")));
    try testing.expectEqual(undefined_value, rt.pending_exception);
    _ = try node_shared.call_method(rt, process, "off", &.{ name, thrower });

    // What the await gives decides the settlement: delivered resolves, a listener error
    // rejects with ERR_WORKER_MESSAGING_ERRORED.
    const step = define.create_function(rt, node_worker_threads.finish_post, text(rt, ""), 1);
    define.slots_of(step)[0] = state;
    define.slots_of(step)[1] = number(node_worker_threads.result_delivered);
    try testing.expectEqual(undefined_value, try function.call(rt, step, undefined_value, &.{}));
    define.slots_of(step)[1] = number(node_worker_threads.result_listener_error);
    try expect_throw(rt, function.call(rt, step, undefined_value, &.{}), "Error", "ERR_WORKER_MESSAGING_ERRORED", "The destination thread threw an error while processing the message");
    try testing.expect(node_worker_threads.is_thread(number(-0.0), 0));
    try testing.expect(!node_worker_threads.is_thread(text(rt, "0"), 0));
}
