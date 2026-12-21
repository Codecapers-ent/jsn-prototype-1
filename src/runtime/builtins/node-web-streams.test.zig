//
// Tests for the web streams and Blob module's record helpers. The stream behaviour
// itself is covered by the examples and smoke tests, which run compiled programs
// against node; these tests cover the helpers a unit test can reach directly.
//

const std = @import("std");
const node_web_streams = @import("node-web-streams.zig");

const assert = std.debug.assert;

test "class names are the nineteen globals in order" {
    assert(node_web_streams.class_names.len == 19);
    try std.testing.expectEqualStrings("ReadableStream", node_web_streams.class_names[0]);
    try std.testing.expectEqualStrings("File", node_web_streams.class_names[16]);
    try std.testing.expectEqualStrings(
        "CompressionStream",
        node_web_streams.class_names[17],
    );
    try std.testing.expectEqualStrings(
        "DecompressionStream",
        node_web_streams.class_names[18],
    );
}

//
// The tests below drive the real node:stream/web module and the Blob and File
// globals through the NativeModules harness of node-modules.test.zig: every
// native module evaluated in one runtime, as a compiled program importing all
// of them runs them. The event loop drains ticks, immediates and promise jobs
// between the synchronous steps of a test, so no test waits on a timer.
// Expected values are node v26.15.0 values, checked against node and
// examples/node/stream/. CompressionStream and DecompressionStream belong to
// node:zlib and are covered there.
//

const define = @import("define.zig");
const errors = @import("../errors.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn web_property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns the string value of `bytes`.
//
fn web_text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns the number value of `value`.
//
fn web_number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Calls method `name` of `target` with `arguments`.
//
fn web_call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Records one call of a recorder below as an array of `this` then the arguments
// in the recorder's held state, keeps `this` and the first argument in the held
// state for the test to read back (a stream controller, for one), and returns
// the held state.
//
fn web_record(rt: *Runtime, call: *const define.NativeCall) !Value {
    const held = define.slots_of(call.callee)[0];
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, call.this);
    for (call.arguments) |value| {
        _ = try node_shared.array_push(rt, entry, value);
    }
    const calls = try node_shared.state_get(rt, held, "calls");
    _ = try node_shared.array_push(rt, calls, entry);
    node_shared.state_set(rt, held, "lastThis", call.this);
    node_shared.state_set(rt, held, "lastArg", define.argument(call, 0));
    return held;
}

//
// The body of every recorder below. The held mode names what the recorder does
// after recording the call: enqueue held values on a controller and close it,
// enqueue one held value per pull, answer a BYOB request, transform a chunk to
// its upper-case text or pass it on, flush a last chunk, error a controller,
// throw or settle a promise with the held error. With no mode matching, the
// held return value is the result.
//
fn web_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = try web_record(rt, call);
    const mode = try node_shared.state_get(rt, held, "mode");
    const first = define.argument(call, 0);
    if (string.equals_latin1(rt, mode, "enqueueAll")) {
        const items = try node_shared.state_get(rt, held, "items");
        const count = try node_shared.array_length(rt, items);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const item = try node_shared.array_at(rt, items, index);
            _ = try web_call_method(rt, first, "enqueue", &.{item});
        }
        _ = try web_call_method(rt, first, "close", &.{});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "enqueueOnly")) {
        const items = try node_shared.state_get(rt, held, "items");
        const count = try node_shared.array_length(rt, items);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const item = try node_shared.array_at(rt, items, index);
            _ = try web_call_method(rt, first, "enqueue", &.{item});
        }
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "pullOne")) {
        const items = try node_shared.state_get(rt, held, "items");
        const count = try node_shared.array_length(rt, items);
        const at = try node_shared.state_get(rt, held, "counter");
        const index: u64 = @intFromFloat(value_module.to_number_unchecked(at));
        if (index < count) {
            const item = try node_shared.array_at(rt, items, index);
            const next = web_number(@floatFromInt(index + 1));
            node_shared.state_set(rt, held, "counter", next);
            _ = try web_call_method(rt, first, "enqueue", &.{item});
            return undefined_value;
        }
        _ = try web_call_method(rt, first, "close", &.{});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "byob")) {
        const at = try node_shared.state_get(rt, held, "counter");
        const index: u64 = @intFromFloat(value_module.to_number_unchecked(at));
        const next = web_number(@floatFromInt(index + 1));
        node_shared.state_set(rt, held, "counter", next);
        const request = try web_property(rt, first, "byobRequest");
        if (request == null_value) {
            return undefined_value;
        }
        const view = try web_property(rt, request, "view");
        if (index == 0) {
            try node_shared.array_set(rt, view, 0, web_number(104));
            try node_shared.array_set(rt, view, 1, web_number(105));
            _ = try web_call_method(rt, request, "respond", &.{web_number(2)});
            return undefined_value;
        }
        const buffer = try web_property(rt, view, "buffer");
        const uint8_array = try node_shared.read_global(rt, "Uint8Array");
        const made = try function.construct(
            rt,
            uint8_array,
            &.{ buffer, web_number(0), web_number(1) },
            uint8_array,
        );
        try node_shared.array_set(rt, made, 0, web_number(33));
        _ = try web_call_method(rt, request, "respondWithNewView", &.{made});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "transformUpper")) {
        const controller = define.argument(call, 1);
        const units = string.units_of(rt, first);
        const bytes = units.latin1 orelse {
            return errors.throw_type_error(rt, "not latin1");
        };
        var upper: [256]u8 = undefined;
        for (bytes, 0..) |byte, index| {
            var made = byte;
            if (byte >= 'a' and byte <= 'z') {
                made = byte - 32;
            }
            upper[index] = made;
        }
        _ = try web_call_method(rt, controller, "enqueue", &.{web_text(rt, upper[0..bytes.len])});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "transformPass")) {
        const controller = define.argument(call, 1);
        _ = try web_call_method(rt, controller, "enqueue", &.{first});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "flushBang")) {
        _ = try web_call_method(rt, first, "enqueue", &.{web_text(rt, "!")});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "errorController")) {
        const failure = try node_shared.state_get(rt, held, "errorValue");
        _ = try web_call_method(rt, first, "error", &.{failure});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "throwHeld")) {
        rt.pending_exception = try node_shared.state_get(rt, held, "errorValue");
        return error.Thrown;
    }
    if (string.equals_latin1(rt, mode, "promise")) {
        const promise_global = try node_shared.read_global(rt, "Promise");
        return web_call_method(rt, promise_global, "resolve", &.{undefined_value});
    }
    if (string.equals_latin1(rt, mode, "rejectPromise")) {
        const promise_global = try node_shared.read_global(rt, "Promise");
        const failure = try node_shared.state_get(rt, held, "errorValue");
        return web_call_method(rt, promise_global, "reject", &.{failure});
    }
    return node_shared.state_get(rt, held, "returnValue");
}

//
// Makes a recorder function named `name` whose held mode is `mode`, with empty
// calls and items for the test to fill.
//
fn web_recorder(rt: *Runtime, name: []const u8, mode: []const u8) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "items", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "mode", web_text(rt, mode));
    node_shared.state_set(rt, held, "returnValue", undefined_value);
    node_shared.state_set(rt, held, "counter", web_number(0));
    node_shared.state_set(rt, held, "errorValue", undefined_value);
    node_shared.state_set(rt, held, "lastThis", undefined_value);
    node_shared.state_set(rt, held, "lastArg", undefined_value);
    return node_shared.make_plain_function(rt, web_body, name, 0, held);
}

//
// Sets one field of a recorder's held state.
//
fn web_held_set(rt: *Runtime, recorder: Value, name: []const u8, value: Value) void {
    node_shared.state_set(rt, define.slots_of(recorder)[0], name, value);
}

//
// Returns one field of a recorder's held state.
//
fn web_held_get(rt: *Runtime, recorder: Value, name: []const u8) !Value {
    return node_shared.state_get(rt, define.slots_of(recorder)[0], name);
}

//
// Gives a recorder the values its start or pull mode enqueues.
//
fn web_set_items(rt: *Runtime, recorder: Value, values: []const Value) !void {
    const items = node_shared.make_array(rt);
    for (values) |value| {
        _ = try node_shared.array_push(rt, items, value);
    }
    web_held_set(rt, recorder, "items", items);
}

//
// Returns how many calls a recorder recorded.
//
fn web_call_count(rt: *Runtime, recorder: Value) !u64 {
    const calls = try web_held_get(rt, recorder, "calls");
    return node_shared.array_length(rt, calls);
}

//
// Returns element `index` of the call at `at` a recorder recorded, where
// element zero is `this` and the rest are the arguments.
//
fn web_call_element(rt: *Runtime, recorder: Value, at: u64, index: u64) !Value {
    const calls = try web_held_get(rt, recorder, "calls");
    const entry = try node_shared.array_at(rt, calls, at);
    return node_shared.array_at(rt, entry, index);
}

//
// Runs the event loop until ticks, immediates and promise jobs are done,
// failing the test on an uncaught throw or a rejection no handler took.
//
fn web_drain(rt: *Runtime) !void {
    const outcome = event_loop.run_event_loop(rt);
    try testing.expectEqual(event_loop.Outcome.completed, outcome);
}

//
// Checks a value is the string `expected`.
//
fn web_expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks a value is the number `expected`.
//
fn web_expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Checks property `name` of `target` is the string `expected`.
//
fn web_expect_prop_text(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    expected: []const u8,
) !void {
    try web_expect_text(rt, try web_property(rt, target, name), expected);
}

//
// Checks property `name` of `target` is the number `expected`.
//
fn web_expect_prop_number(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    expected: f64,
) !void {
    try web_expect_number(try web_property(rt, target, name), expected);
}

//
// Checks a byte view holds `expected` in order.
//
fn web_expect_bytes(rt: *Runtime, view: Value, expected: []const u8) !void {
    try web_expect_prop_number(rt, view, "byteLength", @floatFromInt(expected.len));
    for (expected, 0..) |byte, index| {
        const at: u64 = @intCast(index);
        try web_expect_number(
            try node_shared.array_at(rt, view, at),
            @floatFromInt(byte),
        );
    }
}

//
// Checks a function's name and length.
//
fn web_expect_name_length(
    rt: *Runtime,
    value: Value,
    name: []const u8,
    length: f64,
) !void {
    try web_expect_prop_text(rt, value, "name", name);
    try web_expect_prop_number(rt, value, "length", length);
}

//
// Checks a call outcome threw an error with name `name`.
//
fn web_expect_thrown(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
) !void {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expect(value_module.is_object(thrown));
            try web_expect_prop_text(rt, thrown, "name", name);
        },
    }
}

//
// Attaches a fulfilment recorder and a rejection recorder to a promise, so the
// test reads how it settled after draining and no rejection is left unhandled.
//
fn web_watch(
    rt: *Runtime,
    promise_value: Value,
    on_fulfilled: Value,
    on_rejected: Value,
) !void {
    _ = try web_call_method(rt, promise_value, "then", &.{ on_fulfilled, on_rejected });
}

//
// Makes an array holding `values`.
//
fn web_array(rt: *Runtime, values: []const Value) !Value {
    const made = node_shared.make_array(rt);
    for (values) |value| {
        _ = try node_shared.array_push(rt, made, value);
    }
    return made;
}

//
// Makes an options object from name and value pairs.
//
fn web_options(
    rt: *Runtime,
    pairs: []const struct { name: []const u8, value: Value },
) Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        node_shared.define_data(rt, made, pair.name, pair.value, 7);
    }
    return made;
}

//
// Makes an Error with message `message`.
//
fn web_error(rt: *Runtime, message: []const u8) !Value {
    const error_global = try node_shared.read_global(rt, "Error");
    return function.construct(rt, error_global, &.{web_text(rt, message)}, error_global);
}

//
// Constructs `class` with `arguments`, as `new` does.
//
fn web_new(rt: *Runtime, class: Value, arguments: []const Value) !Value {
    return function.construct(rt, class, arguments, class);
}

//
// Calls `callee` with no receiver and `arguments`.
//
fn web_call(rt: *Runtime, callee: Value, arguments: []const Value) !Value {
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Returns the joined own keys of `target`, as Object.keys gives them.
//
fn web_keys(rt: *Runtime, target: Value) !Value {
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try web_call_method(rt, object_global, "keys", &.{target});
    return web_call_method(rt, keys, "join", &.{web_text(rt, ",")});
}

//
// Encodes `value` as UTF-8 bytes with a TextEncoder.
//
fn web_encode(rt: *Runtime, value: []const u8) !Value {
    const encoder_class = try node_shared.read_global(rt, "TextEncoder");
    const encoder = try web_new(rt, encoder_class, &.{});
    return web_call_method(rt, encoder, "encode", &.{web_text(rt, value)});
}

//
// Decodes a byte view as UTF-8 text with a TextDecoder.
//
fn web_decode(rt: *Runtime, view: Value) !Value {
    const decoder_class = try node_shared.read_global(rt, "TextDecoder");
    const decoder = try web_new(rt, decoder_class, &.{});
    return web_call_method(rt, decoder, "decode", &.{view});
}

//
// The real node:stream/web default export holds node's keys in node's order,
// the classes keep node's names and lengths and are the globals of the same
// name, the prototype methods keep theirs, and the controller and reader
// classes refuse direct construction as node gives, while a default reader
// constructed on a stream locks it.
//
test "node:stream/web module surface through NativeModules" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const web = modules.export_of("node:stream/web", "default");
    try web_expect_text(
        rt,
        try web_keys(rt, web),
        "ReadableStream,ReadableStreamTee,ReadableStreamDefaultReader," ++
            "ReadableStreamBYOBReader,ReadableStreamBYOBRequest," ++
            "ReadableByteStreamController,ReadableStreamDefaultController," ++
            "TransformStream,TransformStreamDefaultController,WritableStream," ++
            "WritableStreamDefaultWriter,WritableStreamDefaultController," ++
            "ByteLengthQueuingStrategy,CountQueuingStrategy,TextEncoderStream," ++
            "TextDecoderStream,CompressionStream,DecompressionStream",
    );
    const classes = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "ReadableStream", .length = 0 },
        .{ .name = "ReadableStreamDefaultReader", .length = 1 },
        .{ .name = "ReadableStreamBYOBReader", .length = 1 },
        .{ .name = "ReadableStreamBYOBRequest", .length = 0 },
        .{ .name = "ReadableByteStreamController", .length = 0 },
        .{ .name = "ReadableStreamDefaultController", .length = 0 },
        .{ .name = "TransformStream", .length = 0 },
        .{ .name = "TransformStreamDefaultController", .length = 0 },
        .{ .name = "WritableStream", .length = 0 },
        .{ .name = "WritableStreamDefaultWriter", .length = 1 },
        .{ .name = "WritableStreamDefaultController", .length = 0 },
        .{ .name = "ByteLengthQueuingStrategy", .length = 1 },
        .{ .name = "CountQueuingStrategy", .length = 1 },
        .{ .name = "TextEncoderStream", .length = 0 },
        .{ .name = "TextDecoderStream", .length = 0 },
    };
    for (classes) |class| {
        const value = try web_property(rt, web, class.name);
        try web_expect_name_length(rt, value, class.name, class.length);
        try testing.expectEqual(value, modules.export_of("node:stream/web", class.name));
        const global_value = try node_shared.read_global(rt, class.name);
        try testing.expectEqual(value, global_value);
    }
    const tee = try web_property(rt, web, "ReadableStreamTee");
    try testing.expect(node_shared.is_function_value(rt, tee));
    const readable_class = try web_property(rt, web, "ReadableStream");
    const readable_prototype = try web_property(rt, readable_class, "prototype");
    const readable_methods = [_][]const u8{
        "cancel", "getReader", "pipeThrough", "pipeTo", "tee", "values",
    };
    for (readable_methods) |name| {
        const value = try web_property(rt, readable_prototype, name);
        try testing.expect(node_shared.is_function_value(rt, value));
    }
    const from = try web_property(rt, readable_class, "from");
    try testing.expect(node_shared.is_function_value(rt, from));
    const writable_class = try web_property(rt, web, "WritableStream");
    const writable_prototype = try web_property(rt, writable_class, "prototype");
    const writable_methods = [_][]const u8{ "abort", "close", "getWriter" };
    for (writable_methods) |name| {
        const value = try web_property(rt, writable_prototype, name);
        try testing.expect(node_shared.is_function_value(rt, value));
    }
    const illegal = [_][]const u8{
        "ReadableStreamDefaultReader",
        "ReadableStreamBYOBReader",
        "ReadableStreamBYOBRequest",
        "ReadableByteStreamController",
        "ReadableStreamDefaultController",
        "WritableStreamDefaultWriter",
        "WritableStreamDefaultController",
        "TransformStreamDefaultController",
    };
    for (illegal) |name| {
        const class = try web_property(rt, web, name);
        const outcome = test_runtime.outcome_of(rt, web_new(rt, class, &.{}));
        try web_expect_thrown(rt, outcome, "TypeError");
    }
    const source = try web_new(rt, readable_class, &.{});
    try testing.expectEqual(false_value, try web_property(rt, source, "locked"));
    const reader_class = try web_property(rt, web, "ReadableStreamDefaultReader");
    const reader = try web_new(rt, reader_class, &.{source});
    try testing.expectEqual(true_value, try web_property(rt, source, "locked"));
    _ = try web_call_method(rt, reader, "releaseLock", &.{});
    try testing.expectEqual(false_value, try web_property(rt, source, "locked"));
    const cancel_seen = web_recorder(rt, "seen", "record");
    const cancel_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, source, "cancel", &.{}),
        cancel_seen,
        cancel_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, cancel_seen));
}

//
// A readable stream enqueues from start and pull, a default reader reads each
// chunk and then done, the closed promise resolves, locking refuses a second
// reader and tee, and releasing the lock unlocks the stream.
//
test "web readable start, pull, reader and locks" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const web = modules.export_of("node:stream/web", "default");
    const readable_class = try web_property(rt, web, "ReadableStream");
    const reader_class = try web_property(rt, web, "ReadableStreamDefaultReader");
    const start_impl = web_recorder(rt, "start", "enqueueOnly");
    try web_set_items(rt, start_impl, &.{web_text(rt, "a")});
    const pull_impl = web_recorder(rt, "pull", "pullOne");
    try web_set_items(rt, pull_impl, &.{web_text(rt, "b")});
    const source = try web_new(rt, readable_class, &.{
        web_options(rt, &.{
            .{ .name = "start", .value = start_impl },
            .{ .name = "pull", .value = pull_impl },
        }),
    });
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, start_impl));
    const controller = try web_held_get(rt, start_impl, "lastArg");
    const controller_class = try web_property(rt, web, "ReadableStreamDefaultController");
    try testing.expect(try operators.instance_of(rt, controller, controller_class));
    try testing.expectEqual(false_value, try web_property(rt, source, "locked"));
    const reader = try web_call_method(rt, source, "getReader", &.{});
    try testing.expect(try operators.instance_of(rt, reader, reader_class));
    try testing.expectEqual(true_value, try web_property(rt, source, "locked"));
    const second_reader = test_runtime.outcome_of(
        rt,
        web_call_method(rt, source, "getReader", &.{}),
    );
    try web_expect_thrown(rt, second_reader, "TypeError");
    const locked_tee = test_runtime.outcome_of(
        rt,
        web_call_method(rt, source, "tee", &.{}),
    );
    try web_expect_thrown(rt, locked_tee, "TypeError");
    const expected = [_][]const u8{ "a", "b" };
    for (expected) |chunk| {
        const seen = web_recorder(rt, "seen", "record");
        const failed = web_recorder(rt, "failed", "record");
        try web_watch(rt, try web_call_method(rt, reader, "read", &.{}), seen, failed);
        try web_drain(rt);
        try testing.expectEqual(@as(u64, 0), try web_call_count(rt, failed));
        const result = try web_call_element(rt, seen, 0, 1);
        try testing.expectEqual(false_value, try web_property(rt, result, "done"));
        try web_expect_prop_text(rt, result, "value", chunk);
    }
    const done_seen = web_recorder(rt, "seen", "record");
    const done_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_call_method(rt, reader, "read", &.{}), done_seen, done_failed);
    try web_drain(rt);
    const done_result = try web_call_element(rt, done_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, done_result, "done"));
    try testing.expectEqual(
        undefined_value,
        try web_property(rt, done_result, "value"),
    );
    try testing.expect(try web_call_count(rt, pull_impl) >= 2);
    const closed_seen = web_recorder(rt, "seen", "record");
    const closed_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_property(rt, reader, "closed"), closed_seen, closed_failed);
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, closed_seen));
    try testing.expectEqual(@as(u64, 0), try web_call_count(rt, closed_failed));
    _ = try web_call_method(rt, reader, "releaseLock", &.{});
    try testing.expectEqual(false_value, try web_property(rt, source, "locked"));
    const bad_type = test_runtime.outcome_of(rt, web_new(rt, readable_class, &.{
        web_options(rt, &.{.{ .name = "type", .value = web_text(rt, "bogus") }}),
    }));
    try web_expect_thrown(rt, bad_type, "TypeError");
    const bad_source = test_runtime.outcome_of(
        rt,
        web_new(rt, readable_class, &.{web_number(123)}),
    );
    try web_expect_thrown(rt, bad_source, "TypeError");
    const bad_start = test_runtime.outcome_of(rt, web_new(rt, readable_class, &.{
        web_options(rt, &.{.{ .name = "start", .value = web_number(123) }}),
    }));
    try web_expect_thrown(rt, bad_start, "TypeError");
    const throwing_start = web_recorder(rt, "start", "throwHeld");
    const start_failure = try web_error(rt, "start failed");
    web_held_set(rt, throwing_start, "errorValue", start_failure);
    const start_outcome = test_runtime.outcome_of(rt, web_new(rt, readable_class, &.{
        web_options(rt, &.{.{ .name = "start", .value = throwing_start }}),
    }));
    switch (start_outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| try testing.expectEqual(start_failure, thrown),
    }
}

//
// Cancelling a reader or the stream runs the cancel callback with the reason
// and later reads give done; erroring the controller rejects reads and the
// closed promise with the error; enqueue or close after close throws.
//
test "web readable cancel and error paths" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const web = modules.export_of("node:stream/web", "default");
    const readable_class = try web_property(rt, web, "ReadableStream");
    const start_impl = web_recorder(rt, "start", "enqueueOnly");
    try web_set_items(rt, start_impl, &.{web_text(rt, "x")});
    const cancel_impl = web_recorder(rt, "cancel", "record");
    const source = try web_new(rt, readable_class, &.{
        web_options(rt, &.{
            .{ .name = "start", .value = start_impl },
            .{ .name = "cancel", .value = cancel_impl },
        }),
    });
    const reader = try web_call_method(rt, source, "getReader", &.{});
    const cancel_seen = web_recorder(rt, "seen", "record");
    const cancel_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, reader, "cancel", &.{web_text(rt, "bye")}),
        cancel_seen,
        cancel_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, cancel_seen));
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, cancel_impl));
    try web_expect_text(rt, try web_call_element(rt, cancel_impl, 0, 1), "bye");
    const read_seen = web_recorder(rt, "seen", "record");
    const read_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_call_method(rt, reader, "read", &.{}), read_seen, read_failed);
    try web_drain(rt);
    const read_result = try web_call_element(rt, read_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, read_result, "done"));
    _ = try web_call_method(rt, reader, "releaseLock", &.{});
    const direct_cancel = web_recorder(rt, "cancel", "record");
    const direct = try web_new(rt, readable_class, &.{
        web_options(rt, &.{.{ .name = "cancel", .value = direct_cancel }}),
    });
    const direct_seen = web_recorder(rt, "seen", "record");
    const direct_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, direct, "cancel", &.{web_text(rt, "done")}),
        direct_seen,
        direct_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, direct_seen));
    try web_expect_text(rt, try web_call_element(rt, direct_cancel, 0, 1), "done");
    const error_start = web_recorder(rt, "start", "errorController");
    const source_failure = try web_error(rt, "source error");
    web_held_set(rt, error_start, "errorValue", source_failure);
    const errored = try web_new(rt, readable_class, &.{
        web_options(rt, &.{.{ .name = "start", .value = error_start }}),
    });
    const errored_reader = try web_call_method(rt, errored, "getReader", &.{});
    const error_seen = web_recorder(rt, "seen", "record");
    const error_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, errored_reader, "read", &.{}),
        error_seen,
        error_failed,
    );
    const closed_seen = web_recorder(rt, "seen", "record");
    const closed_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_property(rt, errored_reader, "closed"),
        closed_seen,
        closed_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 0), try web_call_count(rt, error_seen));
    try testing.expectEqual(source_failure, try web_call_element(rt, error_failed, 0, 1));
    try testing.expectEqual(@as(u64, 0), try web_call_count(rt, closed_seen));
    try testing.expectEqual(source_failure, try web_call_element(rt, closed_failed, 0, 1));
    _ = try web_call_method(rt, errored_reader, "releaseLock", &.{});
    const capture_start = web_recorder(rt, "start", "record");
    const captured = try web_new(rt, readable_class, &.{
        web_options(rt, &.{.{ .name = "start", .value = capture_start }}),
    });
    const controller = try web_held_get(rt, capture_start, "lastArg");
    _ = try web_call_method(rt, controller, "close", &.{});
    const enqueue_outcome = test_runtime.outcome_of(
        rt,
        web_call_method(rt, controller, "enqueue", &.{web_text(rt, "x")}),
    );
    try web_expect_thrown(rt, enqueue_outcome, "TypeError");
    const close_outcome = test_runtime.outcome_of(
        rt,
        web_call_method(rt, controller, "close", &.{}),
    );
    try web_expect_thrown(rt, close_outcome, "TypeError");
    const captured_reader = try web_call_method(rt, captured, "getReader", &.{});
    const captured_seen = web_recorder(rt, "seen", "record");
    const captured_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, captured_reader, "read", &.{}),
        captured_seen,
        captured_failed,
    );
    try web_drain(rt);
    const captured_result = try web_call_element(rt, captured_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, captured_result, "done"));
    _ = try web_call_method(rt, captured_reader, "releaseLock", &.{});
}

//
// Count and byte-length queuing strategies hold their high water mark and
// size each chunk as node gives, a missing mark throws, and a controller's
// desiredSize falls as chunks queue against either strategy.
//
test "web queuing strategies and desiredSize" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const web = modules.export_of("node:stream/web", "default");
    const readable_class = try web_property(rt, web, "ReadableStream");
    const count_class = try web_property(rt, web, "CountQueuingStrategy");
    const byte_class = try web_property(rt, web, "ByteLengthQueuingStrategy");
    const count_strategy = try web_new(rt, count_class, &.{
        web_options(rt, &.{.{ .name = "highWaterMark", .value = web_number(2) }}),
    });
    try web_expect_prop_number(rt, count_strategy, "highWaterMark", 2);
    const count_size = try web_property(rt, count_strategy, "size");
    try web_expect_name_length(rt, count_size, "size", 1);
    try web_expect_number(try web_call(rt, count_size, &.{web_text(rt, "anything")}), 1);
    const byte_strategy = try web_new(rt, byte_class, &.{
        web_options(rt, &.{.{ .name = "highWaterMark", .value = web_number(10) }}),
    });
    try web_expect_prop_number(rt, byte_strategy, "highWaterMark", 10);
    const byte_size = try web_property(rt, byte_strategy, "size");
    const three_bytes = try web_encode(rt, "abc");
    try web_expect_number(try web_call(rt, byte_size, &.{three_bytes}), 3);
    const missing_count = test_runtime.outcome_of(
        rt,
        web_new(rt, count_class, &.{web_options(rt, &.{})}),
    );
    try web_expect_thrown(rt, missing_count, "TypeError");
    const missing_byte = test_runtime.outcome_of(rt, web_new(rt, byte_class, &.{}));
    try web_expect_thrown(rt, missing_byte, "TypeError");
    const capture_start = web_recorder(rt, "start", "record");
    const counted = try web_new(rt, readable_class, &.{
        web_options(rt, &.{.{ .name = "start", .value = capture_start }}),
        count_strategy,
    });
    const controller = try web_held_get(rt, capture_start, "lastArg");
    try web_expect_prop_number(rt, controller, "desiredSize", 2);
    _ = try web_call_method(rt, controller, "enqueue", &.{web_text(rt, "a")});
    try web_expect_prop_number(rt, controller, "desiredSize", 1);
    _ = try web_call_method(rt, controller, "enqueue", &.{web_text(rt, "b")});
    try web_expect_prop_number(rt, controller, "desiredSize", 0);
    _ = try web_call_method(rt, controller, "close", &.{});
    try web_expect_prop_number(rt, controller, "desiredSize", 0);
    const reader = try web_call_method(rt, counted, "getReader", &.{});
    const expected = [_][]const u8{ "a", "b" };
    for (expected) |chunk| {
        const seen = web_recorder(rt, "seen", "record");
        const failed = web_recorder(rt, "failed", "record");
        try web_watch(rt, try web_call_method(rt, reader, "read", &.{}), seen, failed);
        try web_drain(rt);
        const result = try web_call_element(rt, seen, 0, 1);
        try web_expect_prop_text(rt, result, "value", chunk);
    }
    _ = try web_call_method(rt, reader, "releaseLock", &.{});
    const byte_start = web_recorder(rt, "start", "record");
    const byte_counted = try web_new(rt, readable_class, &.{
        web_options(rt, &.{.{ .name = "start", .value = byte_start }}),
        byte_strategy,
    });
    const byte_controller = try web_held_get(rt, byte_start, "lastArg");
    try web_expect_prop_number(rt, byte_controller, "desiredSize", 10);
    const four_bytes = try web_encode(rt, "abcd");
    _ = try web_call_method(rt, byte_controller, "enqueue", &.{four_bytes});
    try web_expect_prop_number(rt, byte_controller, "desiredSize", 6);
    _ = try web_call_method(rt, byte_controller, "close", &.{});
    const byte_reader = try web_call_method(rt, byte_counted, "getReader", &.{});
    const byte_seen = web_recorder(rt, "seen", "record");
    const byte_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, byte_reader, "read", &.{}),
        byte_seen,
        byte_failed,
    );
    try web_drain(rt);
    const byte_result = try web_call_element(rt, byte_seen, 0, 1);
    try web_expect_bytes(rt, try web_property(rt, byte_result, "value"), "abcd");
    _ = try web_call_method(rt, byte_reader, "releaseLock", &.{});
    try web_drain(rt);
}

//
// A writable stream runs its sink start, write and close callbacks, a writer
// reports desiredSize and ready against a count strategy, locking refuses a
// second writer, writing after close rejects, aborting rejects the closed and
// ready promises and runs the sink abort callback, a sink write that throws
// rejects the write, and the stream itself can close and abort with the
// controller signal following.
//
test "web writable sink, writer, abort and error paths" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const web = modules.export_of("node:stream/web", "default");
    const writable_class = try web_property(rt, web, "WritableStream");
    const writer_class = try web_property(rt, web, "WritableStreamDefaultWriter");
    const count_class = try web_property(rt, web, "CountQueuingStrategy");
    const start_impl = web_recorder(rt, "start", "record");
    const write_impl = web_recorder(rt, "write", "record");
    const close_impl = web_recorder(rt, "close", "record");
    const strategy = try web_new(rt, count_class, &.{
        web_options(rt, &.{.{ .name = "highWaterMark", .value = web_number(1) }}),
    });
    const sink = try web_new(rt, writable_class, &.{
        web_options(rt, &.{
            .{ .name = "start", .value = start_impl },
            .{ .name = "write", .value = write_impl },
            .{ .name = "close", .value = close_impl },
        }),
        strategy,
    });
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, start_impl));
    const controller = try web_held_get(rt, start_impl, "lastArg");
    const controller_class = try web_property(rt, web, "WritableStreamDefaultController");
    try testing.expect(try operators.instance_of(rt, controller, controller_class));
    const signal = try web_property(rt, controller, "signal");
    try testing.expectEqual(false_value, try web_property(rt, signal, "aborted"));
    try testing.expectEqual(false_value, try web_property(rt, sink, "locked"));
    const writer = try web_call_method(rt, sink, "getWriter", &.{});
    try testing.expect(try operators.instance_of(rt, writer, writer_class));
    try testing.expectEqual(true_value, try web_property(rt, sink, "locked"));
    const second_writer = test_runtime.outcome_of(
        rt,
        web_call_method(rt, sink, "getWriter", &.{}),
    );
    try web_expect_thrown(rt, second_writer, "TypeError");
    try web_expect_prop_number(rt, writer, "desiredSize", 1);
    const first_write = try web_call_method(rt, writer, "write", &.{web_text(rt, "one")});
    try web_expect_prop_number(rt, writer, "desiredSize", 0);
    const write_seen = web_recorder(rt, "seen", "record");
    const write_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, first_write, write_seen, write_failed);
    const ready_seen = web_recorder(rt, "seen", "record");
    const ready_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_property(rt, writer, "ready"), ready_seen, ready_failed);
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, write_seen));
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, ready_seen));
    try web_expect_prop_number(rt, writer, "desiredSize", 1);
    const second_seen = web_recorder(rt, "seen", "record");
    const second_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, writer, "write", &.{web_text(rt, "two")}),
        second_seen,
        second_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 2), try web_call_count(rt, write_impl));
    try web_expect_text(rt, try web_call_element(rt, write_impl, 0, 1), "one");
    try web_expect_text(rt, try web_call_element(rt, write_impl, 1, 1), "two");
    const close_seen = web_recorder(rt, "seen", "record");
    const close_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_call_method(rt, writer, "close", &.{}), close_seen, close_failed);
    const closed_seen = web_recorder(rt, "seen", "record");
    const closed_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_property(rt, writer, "closed"), closed_seen, closed_failed);
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, close_seen));
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, closed_seen));
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, close_impl));
    const late_seen = web_recorder(rt, "seen", "record");
    const late_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, writer, "write", &.{web_text(rt, "x")}),
        late_seen,
        late_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 0), try web_call_count(rt, late_seen));
    const late_error = try web_call_element(rt, late_failed, 0, 1);
    try web_expect_prop_text(rt, late_error, "name", "TypeError");
    _ = try web_call_method(rt, writer, "releaseLock", &.{});
    try testing.expectEqual(false_value, try web_property(rt, sink, "locked"));
    const abort_write = web_recorder(rt, "write", "record");
    const abort_impl = web_recorder(rt, "abort", "record");
    const aborted_sink = try web_new(rt, writable_class, &.{
        web_options(rt, &.{
            .{ .name = "write", .value = abort_write },
            .{ .name = "abort", .value = abort_impl },
        }),
    });
    const abort_writer = try web_call_method(rt, aborted_sink, "getWriter", &.{});
    const abort_first_seen = web_recorder(rt, "seen", "record");
    const abort_first_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, abort_writer, "write", &.{web_text(rt, "a")}),
        abort_first_seen,
        abort_first_failed,
    );
    try web_drain(rt);
    const abort_reason = try web_error(rt, "stop");
    const abort_seen = web_recorder(rt, "seen", "record");
    const abort_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, abort_writer, "abort", &.{abort_reason}),
        abort_seen,
        abort_failed,
    );
    const abort_closed_seen = web_recorder(rt, "seen", "record");
    const abort_closed_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_property(rt, abort_writer, "closed"),
        abort_closed_seen,
        abort_closed_failed,
    );
    const abort_ready_seen = web_recorder(rt, "seen", "record");
    const abort_ready_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_property(rt, abort_writer, "ready"),
        abort_ready_seen,
        abort_ready_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, abort_seen));
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, abort_impl));
    try testing.expectEqual(abort_reason, try web_call_element(rt, abort_impl, 0, 1));
    try testing.expectEqual(
        abort_reason,
        try web_call_element(rt, abort_closed_failed, 0, 1),
    );
    try testing.expectEqual(
        abort_reason,
        try web_call_element(rt, abort_ready_failed, 0, 1),
    );
    _ = try web_call_method(rt, abort_writer, "releaseLock", &.{});
    const failing_write = web_recorder(rt, "write", "throwHeld");
    const sink_failure = try web_error(rt, "sink failed");
    web_held_set(rt, failing_write, "errorValue", sink_failure);
    const failing_sink = try web_new(rt, writable_class, &.{
        web_options(rt, &.{.{ .name = "write", .value = failing_write }}),
    });
    const failing_writer = try web_call_method(rt, failing_sink, "getWriter", &.{});
    const failing_seen = web_recorder(rt, "seen", "record");
    const failing_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, failing_writer, "write", &.{web_text(rt, "x")}),
        failing_seen,
        failing_failed,
    );
    const failing_closed_seen = web_recorder(rt, "seen", "record");
    const failing_closed_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_property(rt, failing_writer, "closed"),
        failing_closed_seen,
        failing_closed_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(sink_failure, try web_call_element(rt, failing_failed, 0, 1));
    try testing.expectEqual(
        sink_failure,
        try web_call_element(rt, failing_closed_failed, 0, 1),
    );
    _ = try web_call_method(rt, failing_writer, "releaseLock", &.{});
    const bad_sink = test_runtime.outcome_of(rt, web_new(rt, writable_class, &.{
        web_options(rt, &.{.{ .name = "write", .value = web_number(123) }}),
    }));
    try web_expect_thrown(rt, bad_sink, "TypeError");
    const direct_start = web_recorder(rt, "start", "record");
    const direct_abort = web_recorder(rt, "abort", "record");
    const direct = try web_new(rt, writable_class, &.{
        web_options(rt, &.{
            .{ .name = "start", .value = direct_start },
            .{ .name = "write", .value = web_recorder(rt, "write", "record") },
            .{ .name = "abort", .value = direct_abort },
        }),
    });
    const direct_controller = try web_held_get(rt, direct_start, "lastArg");
    const direct_signal = try web_property(rt, direct_controller, "signal");
    const direct_seen = web_recorder(rt, "seen", "record");
    const direct_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, direct, "abort", &.{web_text(rt, "nope")}),
        direct_seen,
        direct_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, direct_seen));
    try web_expect_text(rt, try web_call_element(rt, direct_abort, 0, 1), "nope");
    try testing.expectEqual(true_value, try web_property(rt, direct_signal, "aborted"));
    try web_expect_prop_text(rt, direct_signal, "reason", "nope");
    const closing_impl = web_recorder(rt, "close", "record");
    const closing = try web_new(rt, writable_class, &.{
        web_options(rt, &.{
            .{ .name = "write", .value = web_recorder(rt, "write", "record") },
            .{ .name = "close", .value = closing_impl },
        }),
    });
    const closing_seen = web_recorder(rt, "seen", "record");
    const closing_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, closing, "close", &.{}),
        closing_seen,
        closing_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, closing_seen));
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, closing_impl));
}

//
// A transform stream runs start, transform and flush with its controller,
// holds readable and writable sides of the web classes, passes chunks through
// with no transformer, terminates its readable side on controller terminate,
// and carries a source through pipeThrough.
//
test "web transform stream" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const web = modules.export_of("node:stream/web", "default");
    const readable_class = try web_property(rt, web, "ReadableStream");
    const writable_class = try web_property(rt, web, "WritableStream");
    const transform_class = try web_property(rt, web, "TransformStream");
    const start_impl = web_recorder(rt, "start", "record");
    const transform = try web_new(rt, transform_class, &.{
        web_options(rt, &.{
            .{ .name = "start", .value = start_impl },
            .{ .name = "transform", .value = web_recorder(rt, "transform", "transformUpper") },
            .{ .name = "flush", .value = web_recorder(rt, "flush", "flushBang") },
        }),
    });
    const readable_side = try web_property(rt, transform, "readable");
    const writable_side = try web_property(rt, transform, "writable");
    try testing.expect(try operators.instance_of(rt, readable_side, readable_class));
    try testing.expect(try operators.instance_of(rt, writable_side, writable_class));
    const controller = try web_held_get(rt, start_impl, "lastArg");
    const controller_class = try web_property(rt, web, "TransformStreamDefaultController");
    try testing.expect(try operators.instance_of(rt, controller, controller_class));
    try web_expect_prop_number(rt, controller, "desiredSize", 0);
    const from = try web_property(rt, readable_class, "from");
    const source = try web_call(rt, from, &.{
        try web_array(rt, &.{ web_text(rt, "hi"), web_text(rt, "yo") }),
    });
    const piped = try web_call_method(rt, source, "pipeThrough", &.{transform});
    const reader = try web_call_method(rt, piped, "getReader", &.{});
    const expected = [_][]const u8{ "HI", "YO", "!" };
    for (expected) |chunk| {
        const seen = web_recorder(rt, "seen", "record");
        const failed = web_recorder(rt, "failed", "record");
        try web_watch(rt, try web_call_method(rt, reader, "read", &.{}), seen, failed);
        try web_drain(rt);
        const result = try web_call_element(rt, seen, 0, 1);
        try testing.expectEqual(false_value, try web_property(rt, result, "done"));
        try web_expect_prop_text(rt, result, "value", chunk);
    }
    const done_seen = web_recorder(rt, "seen", "record");
    const done_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_call_method(rt, reader, "read", &.{}), done_seen, done_failed);
    try web_drain(rt);
    const done_result = try web_call_element(rt, done_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, done_result, "done"));
    _ = try web_call_method(rt, reader, "releaseLock", &.{});
    const identity = try web_new(rt, transform_class, &.{});
    const identity_reader = try web_call_method(
        rt,
        try web_property(rt, identity, "readable"),
        "getReader",
        &.{},
    );
    const identity_writer = try web_call_method(
        rt,
        try web_property(rt, identity, "writable"),
        "getWriter",
        &.{},
    );
    const identity_write_seen = web_recorder(rt, "seen", "record");
    const identity_write_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, identity_writer, "write", &.{web_text(rt, "pass")}),
        identity_write_seen,
        identity_write_failed,
    );
    const identity_seen = web_recorder(rt, "seen", "record");
    const identity_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, identity_reader, "read", &.{}),
        identity_seen,
        identity_failed,
    );
    try web_drain(rt);
    const identity_result = try web_call_element(rt, identity_seen, 0, 1);
    try web_expect_prop_text(rt, identity_result, "value", "pass");
    const identity_close_seen = web_recorder(rt, "seen", "record");
    const identity_close_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, identity_writer, "close", &.{}),
        identity_close_seen,
        identity_close_failed,
    );
    const identity_done_seen = web_recorder(rt, "seen", "record");
    const identity_done_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, identity_reader, "read", &.{}),
        identity_done_seen,
        identity_done_failed,
    );
    try web_drain(rt);
    const identity_done = try web_call_element(rt, identity_done_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, identity_done, "done"));
    const identity_closed_seen = web_recorder(rt, "seen", "record");
    const identity_closed_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_property(rt, identity_writer, "closed"),
        identity_closed_seen,
        identity_closed_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, identity_closed_seen));
    _ = try web_call_method(rt, identity_reader, "releaseLock", &.{});
    _ = try web_call_method(rt, identity_writer, "releaseLock", &.{});
    const terminating_start = web_recorder(rt, "start", "record");
    const terminating = try web_new(rt, transform_class, &.{
        web_options(rt, &.{
            .{ .name = "start", .value = terminating_start },
            .{ .name = "transform", .value = web_recorder(rt, "transform", "transformPass") },
        }),
    });
    const terminating_controller = try web_held_get(rt, terminating_start, "lastArg");
    const terminating_reader = try web_call_method(
        rt,
        try web_property(rt, terminating, "readable"),
        "getReader",
        &.{},
    );
    const terminating_writer = try web_call_method(
        rt,
        try web_property(rt, terminating, "writable"),
        "getWriter",
        &.{},
    );
    const term_write_seen = web_recorder(rt, "seen", "record");
    const term_write_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, terminating_writer, "write", &.{web_text(rt, "x")}),
        term_write_seen,
        term_write_failed,
    );
    const term_seen = web_recorder(rt, "seen", "record");
    const term_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, terminating_reader, "read", &.{}),
        term_seen,
        term_failed,
    );
    try web_drain(rt);
    const term_result = try web_call_element(rt, term_seen, 0, 1);
    try web_expect_prop_text(rt, term_result, "value", "x");
    _ = try web_call_method(rt, terminating_controller, "terminate", &.{});
    const term_done_seen = web_recorder(rt, "seen", "record");
    const term_done_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, terminating_reader, "read", &.{}),
        term_done_seen,
        term_done_failed,
    );
    try web_drain(rt);
    const term_done = try web_call_element(rt, term_done_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, term_done, "done"));
    const term_closed_seen = web_recorder(rt, "seen", "record");
    const term_closed_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_property(rt, terminating_writer, "closed"),
        term_closed_seen,
        term_closed_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 0), try web_call_count(rt, term_closed_seen));
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, term_closed_failed));
    const term_closed_error = try web_call_element(rt, term_closed_failed, 0, 1);
    try web_expect_prop_text(rt, term_closed_error, "name", "TypeError");
    _ = try web_call_method(rt, terminating_reader, "releaseLock", &.{});
    _ = try web_call_method(rt, terminating_writer, "releaseLock", &.{});
    try web_drain(rt);
}

//
// PipeTo carries a source to a sink and closes it, preventClose leaves the
// sink open for more writes, an abort signal rejects the pipe, a locked source
// refuses pipeTo, tee gives two branches that each read every chunk and locks
// the original, and ReadableStream.from with values iteration gives each item
// then done.
//
test "web pipeTo, tee, from and values" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const web = modules.export_of("node:stream/web", "default");
    const readable_class = try web_property(rt, web, "ReadableStream");
    const writable_class = try web_property(rt, web, "WritableStream");
    const from = try web_property(rt, readable_class, "from");
    const sink_write = web_recorder(rt, "write", "record");
    const sink_close = web_recorder(rt, "close", "record");
    const sink = try web_new(rt, writable_class, &.{
        web_options(rt, &.{
            .{ .name = "write", .value = sink_write },
            .{ .name = "close", .value = sink_close },
        }),
    });
    const source = try web_call(rt, from, &.{
        try web_array(rt, &.{ web_text(rt, "a"), web_text(rt, "b") }),
    });
    const pipe_seen = web_recorder(rt, "seen", "record");
    const pipe_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, source, "pipeTo", &.{sink}),
        pipe_seen,
        pipe_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, pipe_seen));
    try testing.expectEqual(@as(u64, 2), try web_call_count(rt, sink_write));
    try web_expect_text(rt, try web_call_element(rt, sink_write, 0, 1), "a");
    try web_expect_text(rt, try web_call_element(rt, sink_write, 1, 1), "b");
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, sink_close));
    const kept_write = web_recorder(rt, "write", "record");
    const kept_close = web_recorder(rt, "close", "record");
    const kept_sink = try web_new(rt, writable_class, &.{
        web_options(rt, &.{
            .{ .name = "write", .value = kept_write },
            .{ .name = "close", .value = kept_close },
        }),
    });
    const kept_source = try web_call(rt, from, &.{
        try web_array(rt, &.{web_text(rt, "a")}),
    });
    const kept_seen = web_recorder(rt, "seen", "record");
    const kept_failed = web_recorder(rt, "failed", "record");
    const prevent_close = web_options(rt, &.{
        .{ .name = "preventClose", .value = true_value },
    });
    try web_watch(
        rt,
        try web_call_method(rt, kept_source, "pipeTo", &.{ kept_sink, prevent_close }),
        kept_seen,
        kept_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, kept_seen));
    try testing.expectEqual(@as(u64, 0), try web_call_count(rt, kept_close));
    const kept_writer = try web_call_method(rt, kept_sink, "getWriter", &.{});
    const kept_write_seen = web_recorder(rt, "seen", "record");
    const kept_write_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, kept_writer, "write", &.{web_text(rt, "b")}),
        kept_write_seen,
        kept_write_failed,
    );
    const kept_close_seen = web_recorder(rt, "seen", "record");
    const kept_close_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, kept_writer, "close", &.{}),
        kept_close_seen,
        kept_close_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 2), try web_call_count(rt, kept_write));
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, kept_close));
    _ = try web_call_method(rt, kept_writer, "releaseLock", &.{});
    const controller_class = try node_shared.read_global(rt, "AbortController");
    const controller = try web_new(rt, controller_class, &.{});
    const signal = try web_property(rt, controller, "signal");
    const abort_write = web_recorder(rt, "write", "record");
    const abort_sink = try web_new(rt, writable_class, &.{
        web_options(rt, &.{.{ .name = "write", .value = abort_write }}),
    });
    const abort_source = try web_call(rt, from, &.{
        try web_array(rt, &.{web_text(rt, "a")}),
    });
    const abort_options = web_options(rt, &.{.{ .name = "signal", .value = signal }});
    const abort_seen = web_recorder(rt, "seen", "record");
    const abort_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, abort_source, "pipeTo", &.{ abort_sink, abort_options }),
        abort_seen,
        abort_failed,
    );
    _ = try web_call_method(rt, controller, "abort", &.{});
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 0), try web_call_count(rt, abort_seen));
    try testing.expectEqual(@as(u64, 1), try web_call_count(rt, abort_failed));
    const abort_error = try web_call_element(rt, abort_failed, 0, 1);
    try web_expect_prop_text(rt, abort_error, "name", "AbortError");
    const locked_start = web_recorder(rt, "start", "enqueueOnly");
    try web_set_items(rt, locked_start, &.{web_text(rt, "x")});
    const locked_source = try web_new(rt, readable_class, &.{
        web_options(rt, &.{.{ .name = "start", .value = locked_start }}),
    });
    const locked_reader = try web_call_method(rt, locked_source, "getReader", &.{});
    const locked_sink = try web_new(rt, writable_class, &.{
        web_options(rt, &.{.{ .name = "write", .value = web_recorder(rt, "write", "record") }}),
    });
    const locked_seen = web_recorder(rt, "seen", "record");
    const locked_failed = web_recorder(rt, "failed", "record");
    const locked_pipe = test_runtime.outcome_of(
        rt,
        web_call_method(rt, locked_source, "pipeTo", &.{locked_sink}),
    );
    switch (locked_pipe) {
        .value => |promise_value| {
            try web_watch(rt, promise_value, locked_seen, locked_failed);
            try web_drain(rt);
            try testing.expectEqual(@as(u64, 1), try web_call_count(rt, locked_failed));
            const locked_error = try web_call_element(rt, locked_failed, 0, 1);
            try web_expect_prop_text(rt, locked_error, "name", "TypeError");
        },
        .thrown => |thrown| {
            try web_expect_prop_text(rt, thrown, "name", "TypeError");
        },
    }
    _ = try web_call_method(rt, locked_reader, "releaseLock", &.{});
    const tee_source = try web_call(rt, from, &.{
        try web_array(rt, &.{ web_number(1), web_number(2) }),
    });
    const branches = try web_call_method(rt, tee_source, "tee", &.{});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, branches));
    try testing.expectEqual(true_value, try web_property(rt, tee_source, "locked"));
    for (0..2) |branch_index| {
        const at: u64 = @intCast(branch_index);
        const branch = try node_shared.array_at(rt, branches, at);
        try testing.expect(try operators.instance_of(rt, branch, readable_class));
        const branch_reader = try web_call_method(rt, branch, "getReader", &.{});
        const expected = [_]f64{ 1, 2 };
        for (expected) |value| {
            const seen = web_recorder(rt, "seen", "record");
            const failed = web_recorder(rt, "failed", "record");
            try web_watch(
                rt,
                try web_call_method(rt, branch_reader, "read", &.{}),
                seen,
                failed,
            );
            try web_drain(rt);
            const result = try web_call_element(rt, seen, 0, 1);
            try web_expect_prop_number(rt, result, "value", value);
            try testing.expectEqual(false_value, try web_property(rt, result, "done"));
        }
        const done_seen = web_recorder(rt, "seen", "record");
        const done_failed = web_recorder(rt, "failed", "record");
        try web_watch(
            rt,
            try web_call_method(rt, branch_reader, "read", &.{}),
            done_seen,
            done_failed,
        );
        try web_drain(rt);
        const done_result = try web_call_element(rt, done_seen, 0, 1);
        try testing.expectEqual(true_value, try web_property(rt, done_result, "done"));
        _ = try web_call_method(rt, branch_reader, "releaseLock", &.{});
    }
    const values_source = try web_call(rt, from, &.{
        try web_array(rt, &.{ web_text(rt, "a"), web_text(rt, "b") }),
    });
    const values_fn = try web_property(rt, values_source, "values");
    try web_expect_name_length(rt, values_fn, "values", 0);
    const iterator = try web_call_method(rt, values_source, "values", &.{});
    const expected_values = [_][]const u8{ "a", "b" };
    for (expected_values) |value| {
        const seen = web_recorder(rt, "seen", "record");
        const failed = web_recorder(rt, "failed", "record");
        try web_watch(rt, try web_call_method(rt, iterator, "next", &.{}), seen, failed);
        try web_drain(rt);
        const result = try web_call_element(rt, seen, 0, 1);
        try web_expect_prop_text(rt, result, "value", value);
        try testing.expectEqual(false_value, try web_property(rt, result, "done"));
    }
    const values_done_seen = web_recorder(rt, "seen", "record");
    const values_done_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, iterator, "next", &.{}),
        values_done_seen,
        values_done_failed,
    );
    try web_drain(rt);
    const values_done = try web_call_element(rt, values_done_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, values_done, "done"));
    try web_drain(rt);
}

//
// A byte stream answers a BYOB reader through the controller byobRequest with
// respond and respondWithNewView, a queued byte stream reads into views of
// the size asked for and then gives done with an empty view, a BYOB reader on
// a default stream and a bad reader mode throw, and an auto-allocate byte
// stream gives a default reader Uint8Array chunks.
//
test "web byte streams and BYOB reader" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const web = modules.export_of("node:stream/web", "default");
    const readable_class = try web_property(rt, web, "ReadableStream");
    const byob_reader_class = try web_property(rt, web, "ReadableStreamBYOBReader");
    const byte_controller_class = try web_property(rt, web, "ReadableByteStreamController");
    const pull_impl = web_recorder(rt, "pull", "byob");
    const source = try web_new(rt, readable_class, &.{
        web_options(rt, &.{
            .{ .name = "type", .value = web_text(rt, "bytes") },
            .{ .name = "pull", .value = pull_impl },
        }),
    });
    const byob_options = web_options(rt, &.{.{ .name = "mode", .value = web_text(rt, "byob") }});
    const reader = try web_call_method(rt, source, "getReader", &.{byob_options});
    try testing.expect(try operators.instance_of(rt, reader, byob_reader_class));
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const first_view = try web_new(rt, uint8_array, &.{web_number(4)});
    const min_options = web_options(rt, &.{.{ .name = "min", .value = web_number(2) }});
    const first_seen = web_recorder(rt, "seen", "record");
    const first_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, reader, "read", &.{ first_view, min_options }),
        first_seen,
        first_failed,
    );
    try web_drain(rt);
    try testing.expectEqual(@as(u64, 0), try web_call_count(rt, first_failed));
    const first_result = try web_call_element(rt, first_seen, 0, 1);
    try testing.expectEqual(false_value, try web_property(rt, first_result, "done"));
    try web_expect_bytes(rt, try web_property(rt, first_result, "value"), "hi");
    const controller = try web_held_get(rt, pull_impl, "lastArg");
    try testing.expect(try operators.instance_of(rt, controller, byte_controller_class));
    const second_view = try web_new(rt, uint8_array, &.{web_number(4)});
    const second_seen = web_recorder(rt, "seen", "record");
    const second_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, reader, "read", &.{second_view}),
        second_seen,
        second_failed,
    );
    try web_drain(rt);
    const second_result = try web_call_element(rt, second_seen, 0, 1);
    try testing.expectEqual(false_value, try web_property(rt, second_result, "done"));
    try web_expect_bytes(rt, try web_property(rt, second_result, "value"), "!");
    const cancel_seen = web_recorder(rt, "seen", "record");
    const cancel_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, reader, "cancel", &.{}),
        cancel_seen,
        cancel_failed,
    );
    try web_drain(rt);
    _ = try web_call_method(rt, reader, "releaseLock", &.{});
    const queued_start = web_recorder(rt, "start", "enqueueAll");
    try web_set_items(rt, queued_start, &.{try web_encode(rt, "hi!")});
    const queued = try web_new(rt, readable_class, &.{
        web_options(rt, &.{
            .{ .name = "type", .value = web_text(rt, "bytes") },
            .{ .name = "start", .value = queued_start },
        }),
    });
    const queued_reader = try web_call_method(rt, queued, "getReader", &.{byob_options});
    const queued_expected = [_][]const u8{ "hi", "!" };
    for (queued_expected) |chunk| {
        const view = try web_new(rt, uint8_array, &.{web_number(2)});
        const seen = web_recorder(rt, "seen", "record");
        const failed = web_recorder(rt, "failed", "record");
        try web_watch(
            rt,
            try web_call_method(rt, queued_reader, "read", &.{view}),
            seen,
            failed,
        );
        try web_drain(rt);
        const result = try web_call_element(rt, seen, 0, 1);
        try testing.expectEqual(false_value, try web_property(rt, result, "done"));
        try web_expect_bytes(rt, try web_property(rt, result, "value"), chunk);
    }
    const done_view = try web_new(rt, uint8_array, &.{web_number(2)});
    const done_seen = web_recorder(rt, "seen", "record");
    const done_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, queued_reader, "read", &.{done_view}),
        done_seen,
        done_failed,
    );
    try web_drain(rt);
    const done_result = try web_call_element(rt, done_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, done_result, "done"));
    try web_expect_bytes(rt, try web_property(rt, done_result, "value"), "");
    _ = try web_call_method(rt, queued_reader, "releaseLock", &.{});
    const default_start = web_recorder(rt, "start", "enqueueOnly");
    try web_set_items(rt, default_start, &.{web_text(rt, "x")});
    const default_source = try web_new(rt, readable_class, &.{
        web_options(rt, &.{.{ .name = "start", .value = default_start }}),
    });
    const byob_outcome = test_runtime.outcome_of(
        rt,
        web_call_method(rt, default_source, "getReader", &.{byob_options}),
    );
    try web_expect_thrown(rt, byob_outcome, "TypeError");
    const bad_mode = web_options(rt, &.{.{ .name = "mode", .value = web_text(rt, "bogus") }});
    const mode_outcome = test_runtime.outcome_of(
        rt,
        web_call_method(rt, default_source, "getReader", &.{bad_mode}),
    );
    try web_expect_thrown(rt, mode_outcome, "TypeError");
    const auto_start = web_recorder(rt, "start", "enqueueAll");
    try web_set_items(rt, auto_start, &.{try web_encode(rt, "auto")});
    const auto_source = try web_new(rt, readable_class, &.{
        web_options(rt, &.{
            .{ .name = "type", .value = web_text(rt, "bytes") },
            .{ .name = "autoAllocateChunkSize", .value = web_number(8) },
            .{ .name = "start", .value = auto_start },
        }),
    });
    const auto_reader = try web_call_method(rt, auto_source, "getReader", &.{});
    const auto_seen = web_recorder(rt, "seen", "record");
    const auto_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_call_method(rt, auto_reader, "read", &.{}), auto_seen, auto_failed);
    try web_drain(rt);
    const auto_result = try web_call_element(rt, auto_seen, 0, 1);
    const auto_value = try web_property(rt, auto_result, "value");
    try testing.expect(try operators.instance_of(rt, auto_value, uint8_array));
    try web_expect_bytes(rt, auto_value, "auto");
    const auto_done_seen = web_recorder(rt, "seen", "record");
    const auto_done_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, auto_reader, "read", &.{}),
        auto_done_seen,
        auto_done_failed,
    );
    try web_drain(rt);
    const auto_done = try web_call_element(rt, auto_done_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, auto_done, "done"));
    _ = try web_call_method(rt, auto_reader, "releaseLock", &.{});
    const direct_cancel_seen = web_recorder(rt, "seen", "record");
    const direct_cancel_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, default_source, "cancel", &.{}),
        direct_cancel_seen,
        direct_cancel_failed,
    );
    try web_drain(rt);
}

//
// Blob parts join into size and normalised type, text, bytes and arrayBuffer
// give the contents, slice cuts by index and negative index with its own
// type, stream and textStream give a chunk per part, nested blobs and coerced
// parts join, an empty blob is empty, File adds name and lastModified with
// node defaults, bad parts and a missing file name throw, and an object URL
// resolves back through node:buffer until revoked.
//
test "erroring a byte stream rejects its waiting default and BYOB reads" {
    //
    // The reads wait on an empty byte stream whose pull does nothing; the
    // controller's error then rejects each with the error, as node's does.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const web = modules.export_of("node:stream/web", "default");
    const readable_class = try web_property(rt, web, "ReadableStream");
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const byob_options = web_options(rt, &.{.{ .name = "mode", .value = web_text(rt, "byob") }});
    for ([_]bool{ false, true }) |byob| {
        const start = web_recorder(rt, "start", "record");
        const stream = try web_new(rt, readable_class, &.{
            web_options(rt, &.{
                .{ .name = "type", .value = web_text(rt, "bytes") },
                .{ .name = "start", .value = start },
            }),
        });
        const reader = if (byob)
            try web_call_method(rt, stream, "getReader", &.{byob_options})
        else
            try web_call_method(rt, stream, "getReader", &.{});
        const view = try web_new(rt, uint8_array, &.{web_number(4)});
        const read = if (byob)
            try web_call_method(rt, reader, "read", &.{view})
        else
            try web_call_method(rt, reader, "read", &.{});
        const seen = web_recorder(rt, "seen", "record");
        const failed = web_recorder(rt, "failed", "record");
        try web_watch(rt, read, seen, failed);
        try web_drain(rt);
        try testing.expectEqual(@as(u64, 0), try web_call_count(rt, failed));
        const controller = try web_held_get(rt, start, "lastArg");
        const failure = try web_error(rt, "terminated");
        _ = try web_call_method(rt, controller, "error", &.{failure});
        try web_drain(rt);
        try testing.expectEqual(@as(u64, 0), try web_call_count(rt, seen));
        try testing.expectEqual(@as(u64, 1), try web_call_count(rt, failed));
        try testing.expectEqual(failure, try web_call_element(rt, failed, 0, 1));
    }
}

test "Blob and File" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const blob_class = try node_shared.read_global(rt, "Blob");
    const file_class = try node_shared.read_global(rt, "File");
    try web_expect_name_length(rt, blob_class, "Blob", 0);
    try web_expect_name_length(rt, file_class, "File", 2);
    try testing.expectEqual(blob_class, modules.export_of("node:buffer", "Blob"));
    try testing.expectEqual(file_class, modules.export_of("node:buffer", "File"));
    const parts = try web_array(rt, &.{
        web_text(rt, "hello "),
        try web_encode(rt, "world"),
    });
    const blob = try web_new(rt, blob_class, &.{
        parts,
        web_options(rt, &.{.{ .name = "type", .value = web_text(rt, "TEXT/Plain") }}),
    });
    try web_expect_prop_number(rt, blob, "size", 11);
    try web_expect_prop_text(rt, blob, "type", "text/plain");
    const text_seen = web_recorder(rt, "seen", "record");
    const text_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_call_method(rt, blob, "text", &.{}), text_seen, text_failed);
    try web_drain(rt);
    try web_expect_text(rt, try web_call_element(rt, text_seen, 0, 1), "hello world");
    const bytes_seen = web_recorder(rt, "seen", "record");
    const bytes_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_call_method(rt, blob, "bytes", &.{}), bytes_seen, bytes_failed);
    try web_drain(rt);
    try web_expect_bytes(rt, try web_call_element(rt, bytes_seen, 0, 1), "hello world");
    const buffer_seen = web_recorder(rt, "seen", "record");
    const buffer_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, blob, "arrayBuffer", &.{}),
        buffer_seen,
        buffer_failed,
    );
    try web_drain(rt);
    const array_buffer = try web_call_element(rt, buffer_seen, 0, 1);
    try web_expect_prop_number(rt, array_buffer, "byteLength", 11);
    const sliced = try web_call_method(
        rt,
        blob,
        "slice",
        &.{ web_number(6), web_number(11), web_text(rt, "text/x") },
    );
    try web_expect_prop_number(rt, sliced, "size", 5);
    try web_expect_prop_text(rt, sliced, "type", "text/x");
    const sliced_seen = web_recorder(rt, "seen", "record");
    const sliced_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_call_method(rt, sliced, "text", &.{}), sliced_seen, sliced_failed);
    try web_drain(rt);
    try web_expect_text(rt, try web_call_element(rt, sliced_seen, 0, 1), "world");
    const negative = try web_call_method(rt, blob, "slice", &.{web_number(-5)});
    const negative_seen = web_recorder(rt, "seen", "record");
    const negative_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, negative, "text", &.{}),
        negative_seen,
        negative_failed,
    );
    try web_drain(rt);
    try web_expect_text(rt, try web_call_element(rt, negative_seen, 0, 1), "world");
    const past_end = try web_call_method(rt, blob, "slice", &.{web_number(100)});
    try web_expect_prop_number(rt, past_end, "size", 0);
    const reversed = try web_call_method(
        rt,
        blob,
        "slice",
        &.{ web_number(3), web_number(1) },
    );
    try web_expect_prop_number(rt, reversed, "size", 0);
    const blob_stream = try web_call_method(rt, blob, "stream", &.{});
    const web = modules.export_of("node:stream/web", "default");
    const readable_class = try web_property(rt, web, "ReadableStream");
    try testing.expect(try operators.instance_of(rt, blob_stream, readable_class));
    const stream_reader = try web_call_method(rt, blob_stream, "getReader", &.{});
    const stream_expected = [_][]const u8{ "hello ", "world" };
    for (stream_expected) |chunk| {
        const seen = web_recorder(rt, "seen", "record");
        const failed = web_recorder(rt, "failed", "record");
        try web_watch(rt, try web_call_method(rt, stream_reader, "read", &.{}), seen, failed);
        try web_drain(rt);
        const result = try web_call_element(rt, seen, 0, 1);
        try testing.expectEqual(false_value, try web_property(rt, result, "done"));
        try web_expect_bytes(rt, try web_property(rt, result, "value"), chunk);
    }
    const stream_done_seen = web_recorder(rt, "seen", "record");
    const stream_done_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, stream_reader, "read", &.{}),
        stream_done_seen,
        stream_done_failed,
    );
    try web_drain(rt);
    const stream_done = try web_call_element(rt, stream_done_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, stream_done, "done"));
    _ = try web_call_method(rt, stream_reader, "releaseLock", &.{});
    const text_stream = try web_call_method(rt, blob, "textStream", &.{});
    const text_reader = try web_call_method(rt, text_stream, "getReader", &.{});
    for (stream_expected) |chunk| {
        const seen = web_recorder(rt, "seen", "record");
        const failed = web_recorder(rt, "failed", "record");
        try web_watch(rt, try web_call_method(rt, text_reader, "read", &.{}), seen, failed);
        try web_drain(rt);
        const result = try web_call_element(rt, seen, 0, 1);
        try web_expect_prop_text(rt, result, "value", chunk);
    }
    _ = try web_call_method(rt, text_reader, "releaseLock", &.{});
    const inner = try web_new(rt, blob_class, &.{
        try web_array(rt, &.{web_text(rt, "inner")}),
    });
    const nested = try web_new(rt, blob_class, &.{
        try web_array(rt, &.{ inner, web_text(rt, "!") }),
    });
    try web_expect_prop_number(rt, nested, "size", 6);
    const nested_seen = web_recorder(rt, "seen", "record");
    const nested_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_call_method(rt, nested, "text", &.{}), nested_seen, nested_failed);
    try web_drain(rt);
    try web_expect_text(rt, try web_call_element(rt, nested_seen, 0, 1), "inner!");
    const coerced = try web_new(rt, blob_class, &.{
        try web_array(rt, &.{ web_number(123), true_value, null_value }),
    });
    const coerced_seen = web_recorder(rt, "seen", "record");
    const coerced_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, coerced, "text", &.{}),
        coerced_seen,
        coerced_failed,
    );
    try web_drain(rt);
    try web_expect_text(rt, try web_call_element(rt, coerced_seen, 0, 1), "123truenull");
    const empty = try web_new(rt, blob_class, &.{});
    try web_expect_prop_number(rt, empty, "size", 0);
    try web_expect_prop_text(rt, empty, "type", "");
    const bad_parts = test_runtime.outcome_of(
        rt,
        web_new(rt, blob_class, &.{web_text(rt, "nope")}),
    );
    try web_expect_thrown(rt, bad_parts, "TypeError");
    const file = try web_new(rt, file_class, &.{
        try web_array(rt, &.{web_text(rt, "data")}),
        web_text(rt, "notes.txt"),
        web_options(rt, &.{
            .{ .name = "type", .value = web_text(rt, "text/plain") },
            .{ .name = "lastModified", .value = web_number(42) },
        }),
    });
    try web_expect_prop_text(rt, file, "name", "notes.txt");
    try web_expect_prop_number(rt, file, "size", 4);
    try web_expect_prop_text(rt, file, "type", "text/plain");
    try web_expect_prop_number(rt, file, "lastModified", 42);
    try testing.expect(try operators.instance_of(rt, file, blob_class));
    const file_seen = web_recorder(rt, "seen", "record");
    const file_failed = web_recorder(rt, "failed", "record");
    try web_watch(rt, try web_call_method(rt, file, "text", &.{}), file_seen, file_failed);
    try web_drain(rt);
    try web_expect_text(rt, try web_call_element(rt, file_seen, 0, 1), "data");
    const defaulted = try web_new(rt, file_class, &.{
        try web_array(rt, &.{web_text(rt, "x")}),
        web_text(rt, "a.bin"),
    });
    try web_expect_prop_text(rt, defaulted, "type", "");
    const last_modified = try web_property(rt, defaulted, "lastModified");
    try testing.expect(value_module.is_number(last_modified));
    try testing.expect(value_module.to_number_unchecked(last_modified) > 0);
    const missing_name = test_runtime.outcome_of(rt, web_new(rt, file_class, &.{
        try web_array(rt, &.{web_text(rt, "x")}),
    }));
    try web_expect_thrown(rt, missing_name, "TypeError");
    const url_class = try node_shared.read_global(rt, "URL");
    const object_url = try web_call_method(rt, url_class, "createObjectURL", &.{blob});
    const units = string.units_of(rt, object_url);
    const url_bytes = units.latin1 orelse return error.TestUnexpectedResult;
    try testing.expect(std.mem.startsWith(u8, url_bytes, "blob:"));
    const resolve_object_url = modules.export_of("node:buffer", "resolveObjectURL");
    const resolved = try web_call(rt, resolve_object_url, &.{object_url});
    try web_expect_prop_number(rt, resolved, "size", 11);
    _ = try web_call_method(rt, url_class, "revokeObjectURL", &.{object_url});
    const revoked = try web_call(rt, resolve_object_url, &.{object_url});
    try testing.expectEqual(undefined_value, revoked);
    try web_drain(rt);
}

//
// TextEncoderStream encodes text chunks to UTF-8 bytes and TextDecoderStream
// decodes them back, holding encoding, fatal and ignoreBOM as node gives.
//
test "text encoder and decoder streams" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const web = modules.export_of("node:stream/web", "default");
    const readable_class = try web_property(rt, web, "ReadableStream");
    const encoder_class = try web_property(rt, web, "TextEncoderStream");
    const decoder_class = try web_property(rt, web, "TextDecoderStream");
    const encoder_stream = try web_new(rt, encoder_class, &.{});
    try web_expect_prop_text(rt, encoder_stream, "encoding", "utf-8");
    try testing.expect(try operators.instance_of(
        rt,
        try web_property(rt, encoder_stream, "readable"),
        readable_class,
    ));
    const from = try web_property(rt, readable_class, "from");
    const text_source = try web_call(rt, from, &.{
        try web_array(rt, &.{web_text(rt, "hi")}),
    });
    const encoded_stream = try web_call_method(
        rt,
        text_source,
        "pipeThrough",
        &.{encoder_stream},
    );
    const encoded_reader = try web_call_method(rt, encoded_stream, "getReader", &.{});
    const encoded_seen = web_recorder(rt, "seen", "record");
    const encoded_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, encoded_reader, "read", &.{}),
        encoded_seen,
        encoded_failed,
    );
    try web_drain(rt);
    const encoded_result = try web_call_element(rt, encoded_seen, 0, 1);
    try web_expect_bytes(rt, try web_property(rt, encoded_result, "value"), "hi");
    _ = try web_call_method(rt, encoded_reader, "releaseLock", &.{});
    const decoder_stream = try web_new(rt, decoder_class, &.{
        web_text(rt, "utf-8"),
        web_options(rt, &.{
            .{ .name = "fatal", .value = true_value },
            .{ .name = "ignoreBOM", .value = true_value },
        }),
    });
    try web_expect_prop_text(rt, decoder_stream, "encoding", "utf-8");
    try testing.expectEqual(true_value, try web_property(rt, decoder_stream, "fatal"));
    try testing.expectEqual(true_value, try web_property(rt, decoder_stream, "ignoreBOM"));
    const blob_class = try node_shared.read_global(rt, "Blob");
    const blob = try web_new(rt, blob_class, &.{
        try web_array(rt, &.{web_text(rt, "decoded text")}),
    });
    const blob_stream = try web_call_method(rt, blob, "stream", &.{});
    const decoded_stream = try web_call_method(
        rt,
        blob_stream,
        "pipeThrough",
        &.{decoder_stream},
    );
    const decoded_reader = try web_call_method(rt, decoded_stream, "getReader", &.{});
    const decoded_seen = web_recorder(rt, "seen", "record");
    const decoded_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, decoded_reader, "read", &.{}),
        decoded_seen,
        decoded_failed,
    );
    try web_drain(rt);
    const decoded_result = try web_call_element(rt, decoded_seen, 0, 1);
    try web_expect_prop_text(rt, decoded_result, "value", "decoded text");
    const decoded_done_seen = web_recorder(rt, "seen", "record");
    const decoded_done_failed = web_recorder(rt, "failed", "record");
    try web_watch(
        rt,
        try web_call_method(rt, decoded_reader, "read", &.{}),
        decoded_done_seen,
        decoded_done_failed,
    );
    try web_drain(rt);
    const decoded_done = try web_call_element(rt, decoded_done_seen, 0, 1);
    try testing.expectEqual(true_value, try web_property(rt, decoded_done, "done"));
    _ = try web_call_method(rt, decoded_reader, "releaseLock", &.{});
    const default_decoder = try web_new(rt, decoder_class, &.{});
    try web_expect_prop_text(rt, default_decoder, "encoding", "utf-8");
    try testing.expectEqual(false_value, try web_property(rt, default_decoder, "fatal"));
    try testing.expectEqual(false_value, try web_property(rt, default_decoder, "ignoreBOM"));
    try web_drain(rt);
}
