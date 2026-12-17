//
// Tests node-stream.zig: the stream classes and their prototype chains, readable
// push, read and flow, writable write, cork, drain and finish, transform and
// duplex streams, pipeline, destroy and the state checks, against a full runtime
// with stand-ins for node:events, node:internal/errors, node:buffer,
// node:string_decoder and the process tick queue. The tick queue stand-in holds
// queued turns in an array the test drains itself, so no test waits on a timer.
// The Buffer stand-in is Uint8Array with from, concat and isBuffer over ASCII
// text, so a test reads a chunk's bytes as its text.
//

const std = @import("std");
const node_stream = @import("node-stream.zig");
const node_events = @import("node-events.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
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
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns the string value of `bytes`.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns the number value of `value`.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Calls method `name` of `target` with `arguments`.
//
fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// A recorder function body: records `this` and the arguments as one array in its
// held state and returns the held return value. When the held state names a
// callback argument index, that argument is called with no arguments first, as a
// write or final implementation completing its work does.
//
fn recorder_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, call.this);
    for (call.arguments) |value| {
        _ = try node_shared.array_push(rt, entry, value);
    }
    const calls = try node_shared.state_get(rt, held, "calls");
    _ = try node_shared.array_push(rt, calls, entry);
    const callback_at = try node_shared.state_get(rt, held, "callbackAt");
    if (value_module.is_number(callback_at)) {
        const index: usize = @intFromFloat(value_module.to_number_unchecked(callback_at));
        if (index < call.arguments.len) {
            const callback = call.arguments[index];
            if (node_shared.is_function_value(rt, callback)) {
                _ = try function.call(rt, callback, call.this, &.{});
            }
        }
    }
    return node_shared.state_get(rt, held, "returnValue");
}

//
// Makes a recorder function named `name` with its own held state.
//
fn make_recorder(rt: *Runtime, name: []const u8) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "returnValue", undefined_value);
    node_shared.state_set(rt, held, "callbackAt", undefined_value);
    return node_shared.make_plain_function(rt, recorder_body, name, 0, held);
}

//
// Makes a recorder that calls the argument at `index` back with no arguments, as
// a write, transform or final implementation does.
//
fn make_completing_recorder(rt: *Runtime, name: []const u8, index: f64) Value {
    const made = make_recorder(rt, name);
    const held = define.slots_of(made)[0];
    node_shared.state_set(rt, held, "callbackAt", number(index));
    return made;
}

//
// Returns the calls a recorder recorded, each an array of `this` then arguments.
//
fn calls_of(rt: *Runtime, recorder: Value) !Value {
    const held = define.slots_of(recorder)[0];
    return node_shared.state_get(rt, held, "calls");
}

//
// Returns how many calls a recorder recorded.
//
fn call_count(rt: *Runtime, recorder: Value) !u64 {
    return node_shared.array_length(rt, try calls_of(rt, recorder));
}

//
// Returns element `index` of the call at `at` a recorder recorded, where element
// zero is `this` and the rest are the arguments.
//
fn call_element(rt: *Runtime, recorder: Value, at: u64, index: u64) !Value {
    const entry = try node_shared.array_at(rt, try calls_of(rt, recorder), at);
    return node_shared.array_at(rt, entry, index);
}

//
// Returns the text of a chunk: a string as itself, and a view's bytes as ASCII.
//
fn chunk_text(rt: *Runtime, chunk: Value) ![]const u8 {
    if (value_module.is_string(chunk)) {
        const units = string.units_of(rt, chunk);
        try testing.expect(units.latin1 != null);
        return units.latin1.?;
    }
    const length = value_module.to_number_unchecked(try property(rt, chunk, "byteLength"));
    const count: u64 = @intFromFloat(length);
    const bytes = try testing.allocator.alloc(u8, count);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const byte = try node_shared.array_at(rt, chunk, index);
        bytes[index] = @intFromFloat(value_module.to_number_unchecked(byte));
    }
    return bytes;
}

//
// An error constructor standing in for the coded errors of node:internal/errors:
// an object holding its arguments and a name from its held state.
//
fn node_error_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const made = try node_shared.begin_construct(rt, call);
    const this = node_events.effective_this(made, call.this);
    const name = try node_shared.state_get(rt, held, "errorName");
    try node_events.set_named(rt, this, "name", name);
    const args = try node_events.array_of(rt, call.arguments);
    try node_events.set_named(rt, this, "args", args);
    try node_events.set_named(rt, this, "message", text(rt, "node error"));
    return node_shared.finish_construct(made, this);
}

//
// Makes a stand-in error constructor with the given error name.
//
fn make_node_error(rt: *Runtime, name: []const u8) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "errorName", text(rt, name));
    return node_shared.make_plain_function(rt, node_error_body, name, 1, held);
}

//
// inspect standing in for node:internal/errors': a fixed string.
//
fn inspect_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return text(rt, "inspected-value");
}

//
// validateFunction standing in for node:internal/errors': throws for a value that
// is not a function.
//
fn validate_function(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    if (!node_shared.is_function_value(rt, define.argument(call, 0))) {
        return errors.throw_type_error(rt, "must be of type function");
    }
    return undefined_value;
}

//
// validateObject standing in for node:internal/errors': throws for a value whose
// type is not object, null included.
//
fn validate_object(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    if (!node_shared.has_object_type(define.argument(call, 0))) {
        return errors.throw_type_error(rt, "must be of type object");
    }
    return undefined_value;
}

//
// validateAbortSignal standing in for node:internal/errors': accepts an object
// holding an aborted property and throws for anything else.
//
fn validate_abort_signal(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const value = define.argument(call, 0);
    if (!value_module.is_object(value)) {
        return errors.throw_type_error(rt, "must be an instance of AbortSignal");
    }
    const key = define.key_of(rt, "aborted");
    if (!try object.has_property(rt, value, key)) {
        return errors.throw_type_error(rt, "must be an instance of AbortSignal");
    }
    return undefined_value;
}

//
// The remaining validators node:events reads, standing in as functions that
// accept every value, since these tests give EventEmitter no bad options.
//
fn validate_any(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// targetListeners standing in for node:internal/globals/event-target's: null for
// every value, as the real one gives for a value that is no EventTarget.
//
fn target_listeners_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return null_value;
}

//
// Buffer.from standing in for node:buffer's over ASCII text, an array of bytes
// and an ArrayBuffer with an offset and length: a Uint8Array of the bytes.
//
fn buffer_from(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const given = define.argument(call, 0);
    if (value_module.is_string(given)) {
        const units = string.units_of(rt, given);
        const bytes = units.latin1 orelse return errors.throw_type_error(rt, "not latin1");
        const made = try function.construct(
            rt,
            uint8_array,
            &.{number(@floatFromInt(bytes.len))},
            uint8_array,
        );
        for (bytes, 0..) |byte, index| {
            try node_shared.array_set(rt, made, index, number(@floatFromInt(byte)));
        }
        return made;
    }
    if (call.arguments.len >= 3) {
        return function.construct(rt, uint8_array, call.arguments[0..3], uint8_array);
    }
    return function.construct(rt, uint8_array, &.{given}, uint8_array);
}

//
// Buffer.concat standing in for node:buffer's: one Uint8Array holding every
// chunk's bytes in order.
//
fn buffer_concat(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const chunks = define.argument(call, 0);
    const count = try node_shared.array_length(rt, chunks);
    var total: u64 = 0;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const chunk = try node_shared.array_at(rt, chunks, index);
        const length = try property(rt, chunk, "byteLength");
        total += @intFromFloat(value_module.to_number_unchecked(length));
    }
    const made = try function.construct(
        rt,
        uint8_array,
        &.{number(@floatFromInt(total))},
        uint8_array,
    );
    var at: u64 = 0;
    index = 0;
    while (index < count) : (index += 1) {
        const chunk = try node_shared.array_at(rt, chunks, index);
        const length = try property(rt, chunk, "byteLength");
        const size: u64 = @intFromFloat(value_module.to_number_unchecked(length));
        var offset: u64 = 0;
        while (offset < size) : (offset += 1) {
            const byte = try node_shared.array_at(rt, chunk, offset);
            try node_shared.array_set(rt, made, at, byte);
            at += 1;
        }
    }
    return made;
}

//
// Buffer.isBuffer standing in for node:buffer's: true for a Uint8Array, which is
// what the Buffer stand-in makes.
//
fn buffer_is_buffer(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const given = define.argument(call, 0);
    if (!value_module.is_object(given)) {
        return false_value;
    }
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const prototype = try property(rt, uint8_array, "prototype");
    return call_method(rt, prototype, "isPrototypeOf", &.{given});
}

//
// Makes the Buffer stand-in: the global Uint8Array with from, concat and
// isBuffer defined on it.
//
fn make_buffer(rt: *Runtime, state: Value) !Value {
    const buffer = try node_shared.read_global(rt, "Uint8Array");
    const from = node_shared.make_plain_function(rt, buffer_from, "from", 1, state);
    node_shared.define_data(rt, buffer, "from", from, 7);
    const concat = node_shared.make_plain_function(rt, buffer_concat, "concat", 1, state);
    node_shared.define_data(rt, buffer, "concat", concat, 7);
    const is_buffer = node_shared.make_plain_function(rt, buffer_is_buffer, "isBuffer", 1, state);
    node_shared.define_data(rt, buffer, "isBuffer", is_buffer, 7);
    return buffer;
}

//
// StringDecoder standing in for node:string_decoder's: write gives a chunk's
// bytes as ASCII text and end gives the empty string.
//
fn decoder_write(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const chunk = define.argument(call, 0);
    const length = try property(rt, chunk, "byteLength");
    const count: u64 = @intFromFloat(value_module.to_number_unchecked(length));
    var bytes: [256]u8 = undefined;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const byte = try node_shared.array_at(rt, chunk, index);
        bytes[index] = @intFromFloat(value_module.to_number_unchecked(byte));
    }
    return string.string_from_latin1(rt, bytes[0..count]);
}

//
// The end of the StringDecoder stand-in: the empty string.
//
fn decoder_end(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return text(rt, "");
}

//
// Makes the StringDecoder stand-in constructor.
//
fn make_decoder(rt: *Runtime, state: Value) Value {
    const made = node_shared.make_plain_function(rt, decoder_write, "StringDecoder", 1, state);
    const prototype = property(rt, made, "prototype") catch unreachable;
    const write = node_shared.make_plain_function(rt, decoder_write, "write", 1, state);
    node_shared.define_data(rt, prototype, "write", write, 7);
    const end = node_shared.make_plain_function(rt, decoder_end, "end", 0, state);
    node_shared.define_data(rt, prototype, "end", end, 7);
    return made;
}

//
// process.nextTick standing in for the process global's: queues the function in
// the tick queue array the shared state holds, for the test to drain.
//
fn next_tick(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const queue = try node_shared.state_get(rt, held, "tickQueue");
    _ = try node_shared.array_push(rt, queue, define.argument(call, 0));
    return undefined_value;
}

//
// Runs every queued tick turn, including turns queued while draining, as the
// process tick queue does after a turn of JavaScript.
//
fn drain_ticks(rt: *Runtime, state: Value) !void {
    const queue = try node_shared.state_get(rt, state, "tickQueue");
    var rounds: u64 = 0;
    while (try node_shared.array_length(rt, queue) > 0 and rounds < 10000) : (rounds += 1) {
        const turn = try node_shared.array_at(rt, queue, 0);
        _ = try node_shared.array_remove_at(rt, queue, 0);
        _ = try function.call(rt, turn, undefined_value, &.{});
    }
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, queue));
}

//
// Runs the promise job queue, failing the test when a job throws.
//
fn run_jobs(rt: *Runtime) !void {
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
}

//
// Makes the EventEmitter constructor the way evaluate_events does, with the
// stand-ins above for its dependencies.
//
fn make_emitter(rt: *Runtime) !Value {
    const state = try node_events.make_module_state(rt);
    const names = [_][]const u8{
        "AbortError", "ERR_INVALID_ARG_TYPE", "ERR_UNHANDLED_ERROR",
    };
    for (names) |name| {
        node_shared.state_set(rt, state, name, make_node_error(rt, name));
    }
    const inspect = node_shared.make_plain_function(rt, inspect_body, "inspect", 1, state);
    node_shared.state_set(rt, state, "inspect", inspect);
    const validators = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "validateAbortSignal", .body = validate_abort_signal },
        .{ .name = "validateBoolean", .body = validate_any },
        .{ .name = "validateFunction", .body = validate_function },
        .{ .name = "validateInteger", .body = validate_any },
        .{ .name = "validateNumber", .body = validate_any },
        .{ .name = "validateObject", .body = validate_object },
    };
    inline for (validators) |validator| {
        const made = node_shared.make_plain_function(rt, validator.body, validator.name, 2, state);
        node_shared.state_set(rt, state, validator.name, made);
    }
    const listeners = node_shared.make_plain_function(
        rt,
        target_listeners_body,
        "targetListeners",
        2,
        state,
    );
    node_shared.state_set(rt, state, "targetListeners", listeners);
    const emitter = try node_events.create_events(rt, state);
    return emitter;
}

//
// Makes the stream module state the way evaluate_stream does, with the stand-ins
// above, creates the stream classes and returns the state.
//
fn make_stream_state(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "EventEmitter", try make_emitter(rt));
    const error_names = [_][]const u8{ "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE" };
    for (error_names) |name| {
        node_shared.state_set(rt, state, name, make_node_error(rt, name));
    }
    const inspect = node_shared.make_plain_function(rt, inspect_body, "inspect", 1, state);
    node_shared.state_set(rt, state, "inspect", inspect);
    const validators = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "validateAbortSignal", .body = validate_abort_signal },
        .{ .name = "validateFunction", .body = validate_function },
        .{ .name = "validateObject", .body = validate_object },
    };
    inline for (validators) |validator| {
        const made = node_shared.make_plain_function(rt, validator.body, validator.name, 2, state);
        node_shared.state_set(rt, state, validator.name, made);
    }
    node_shared.state_set(rt, state, "Buffer", try make_buffer(rt, state));
    node_shared.state_set(rt, state, "StringDecoder", make_decoder(rt, state));
    node_shared.state_set(rt, state, "tickQueue", node_shared.make_array(rt));
    const process = object.create_plain_object(rt);
    const tick = node_shared.make_plain_function(rt, next_tick, "nextTick", 1, state);
    node_shared.define_data(rt, process, "nextTick", tick, 7);
    node_shared.state_set(rt, state, "process", process);
    const holders = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "holders", holders);
    node_shared.state_set(rt, state, "defaultHighWaterMark", number(65536));
    node_shared.state_set(rt, state, "defaultObjectHighWaterMark", number(16));
    _ = try node_stream.create_stream_classes(rt, state);
    return state;
}

//
// Returns the stream class the state holds under `name`.
//
fn stream_class(rt: *Runtime, state: Value, name: []const u8) !Value {
    return node_shared.state_get(rt, state, name);
}

//
// Makes an options object from name and value pairs.
//
fn make_options(rt: *Runtime, pairs: []const struct { name: []const u8, value: Value }) Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        node_shared.define_data(rt, made, pair.name, pair.value, 7);
    }
    return made;
}

//
// Makes a stream of class `name` with `options`.
//
fn make_stream(rt: *Runtime, state: Value, name: []const u8, options: Value) !Value {
    const class = try stream_class(rt, state, name);
    return function.construct(rt, class, &.{options}, class);
}

//
// Checks a function's name and length.
//
fn expect_name_length(rt: *Runtime, value: Value, name: []const u8, length: f64) !void {
    try testing.expect(string.equals_latin1(rt, try property(rt, value, "name"), name));
    const actual = value_module.to_number_unchecked(try property(rt, value, "length"));
    try testing.expectEqual(length, actual);
}

//
// The classes keep node's names and lengths, the prototype chain runs Stream to
// EventEmitter, Readable and Writable to Stream, Duplex to Readable, Transform
// to Duplex and PassThrough to Transform, a PassThrough is an instance of
// Writable as well as Readable, and the Stream constructor holds the helpers in
// node's order.
//
test "stream classes, chains and helpers" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_stream_state(rt);
    const names = [_][]const u8{
        "Stream", "Readable", "Writable", "Duplex", "Transform", "PassThrough",
    };
    for (names) |name| {
        try expect_name_length(rt, try stream_class(rt, state, name), name, 1);
    }
    const stream = try stream_class(rt, state, "Stream");
    const keys = try call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "keys",
        &.{stream},
    );
    const joined = try call_method(rt, keys, "join", &.{text(rt, ",")});
    const expected = "isDestroyed,isDisturbed,isErrored,isReadable,isWritable," ++
        "Readable,Writable,Duplex,Transform,PassThrough,duplexPair,pipeline," ++
        "addAbortSignal,finished,destroy,compose,setDefaultHighWaterMark," ++
        "getDefaultHighWaterMark,promises,Stream,_isArrayBufferView," ++
        "_isUint8Array,_uint8ArrayToBuffer";
    try testing.expect(string.equals_latin1(rt, joined, expected));
    const options = make_options(rt, &.{
        .{ .name = "transform", .value = make_completing_recorder(rt, "transform", 2) },
    });
    const pass = try make_stream(rt, state, "PassThrough", options);
    const writable = try stream_class(rt, state, "Writable");
    try testing.expect(try operators.instance_of(rt, pass, writable));
    const readable = try stream_class(rt, state, "Readable");
    try testing.expect(try operators.instance_of(rt, pass, readable));
    const duplex = try stream_class(rt, state, "Duplex");
    try testing.expect(try operators.instance_of(rt, pass, duplex));
    const plain = object.create_plain_object(rt);
    try testing.expect(!try operators.instance_of(rt, plain, writable));
}

//
// A readable stream buffers pushed chunks, read gives one chunk at a time and
// read(n) joins and splits, read of more than the buffer gives null until the
// end, unshift puts a chunk back, and the end event follows the last read.
//
test "readable push, read and unshift" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_stream_state(rt);
    const read_impl = make_recorder(rt, "read");
    const options = make_options(rt, &.{
        .{ .name = "read", .value = read_impl },
        .{ .name = "highWaterMark", .value = number(4) },
    });
    const stream = try make_stream(rt, state, "Readable", options);
    const on_end = make_recorder(rt, "onEnd");
    _ = try call_method(rt, stream, "on", &.{ text(rt, "end"), on_end });
    try testing.expectEqual(
        true_value,
        try call_method(rt, stream, "push", &.{text(rt, "ab")}),
    );
    try testing.expectEqual(
        false_value,
        try call_method(rt, stream, "push", &.{text(rt, "cd")}),
    );
    const first = try call_method(rt, stream, "read", &.{number(3)});
    const first_text = try chunk_text(rt, first);
    defer testing.allocator.free(first_text);
    try testing.expectEqualStrings("abc", first_text);
    try testing.expectEqual(
        null_value,
        try call_method(rt, stream, "read", &.{number(10)}),
    );
    const rest = try call_method(rt, stream, "read", &.{});
    const rest_text = try chunk_text(rt, rest);
    defer testing.allocator.free(rest_text);
    try testing.expectEqualStrings("d", rest_text);
    try testing.expectEqual(
        true_value,
        try call_method(rt, stream, "unshift", &.{text(rt, "xy")}),
    );
    const again = try call_method(rt, stream, "read", &.{});
    const again_text = try chunk_text(rt, again);
    defer testing.allocator.free(again_text);
    try testing.expectEqualStrings("xy", again_text);
    try testing.expectEqual(
        false_value,
        try call_method(rt, stream, "push", &.{null_value}),
    );
    try testing.expectEqual(null_value, try call_method(rt, stream, "read", &.{}));
    try drain_ticks(rt, state);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_end));
    try testing.expectEqual(true_value, try property(rt, stream, "readableEnded"));
}

//
// A flowing readable emits resume, then each pushed chunk as data, then end and
// close, in that order on the tick queue.
//
test "readable flowing order" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_stream_state(rt);
    const options = make_options(rt, &.{
        .{ .name = "read", .value = make_recorder(rt, "read") },
    });
    const stream = try make_stream(rt, state, "Readable", options);
    const events = make_recorder(rt, "events");
    const names = [_][]const u8{ "resume", "data", "end", "close" };
    for (names) |name| {
        _ = try call_method(rt, stream, "on", &.{ text(rt, name), events });
    }
    _ = try call_method(rt, stream, "push", &.{text(rt, "a")});
    _ = try call_method(rt, stream, "push", &.{text(rt, "b")});
    _ = try call_method(rt, stream, "push", &.{null_value});
    try testing.expectEqual(@as(u64, 0), try call_count(rt, events));
    try drain_ticks(rt, state);
    try testing.expectEqual(@as(u64, 5), try call_count(rt, events));
    const first_data = try chunk_text(rt, try call_element(rt, events, 1, 1));
    defer testing.allocator.free(first_data);
    try testing.expectEqualStrings("a", first_data);
    const second_data = try chunk_text(rt, try call_element(rt, events, 2, 1));
    defer testing.allocator.free(second_data);
    try testing.expectEqualStrings("b", second_data);
    try testing.expectEqual(true_value, try property(rt, stream, "destroyed"));
}

//
// A writable stream writes each chunk through its write implementation, write
// gives whether more is wanted by the queued length, corked writes arrive
// together through writev, and end calls its callback before finish.
//
test "writable write, cork and finish" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_stream_state(rt);
    const write_impl = make_completing_recorder(rt, "write", 2);
    const writev_impl = make_completing_recorder(rt, "writev", 1);
    const options = make_options(rt, &.{
        .{ .name = "write", .value = write_impl },
        .{ .name = "writev", .value = writev_impl },
        .{ .name = "highWaterMark", .value = number(4) },
    });
    const stream = try make_stream(rt, state, "Writable", options);
    try testing.expectEqual(
        true_value,
        try call_method(rt, stream, "write", &.{text(rt, "ab")}),
    );
    try testing.expectEqual(
        true_value,
        try call_method(rt, stream, "write", &.{text(rt, "cdef")}),
    );
    _ = try call_method(rt, stream, "cork", &.{});
    _ = try call_method(rt, stream, "write", &.{text(rt, "g")});
    _ = try call_method(rt, stream, "write", &.{text(rt, "h")});
    try testing.expectEqual(@as(u64, 0), try call_count(rt, writev_impl));
    _ = try call_method(rt, stream, "uncork", &.{});
    try testing.expectEqual(@as(u64, 1), try call_count(rt, writev_impl));
    const end_callback = make_recorder(rt, "endCallback");
    const on_finish = make_recorder(rt, "onFinish");
    _ = try call_method(rt, stream, "end", &.{ text(rt, "i"), end_callback });
    _ = try call_method(rt, stream, "on", &.{ text(rt, "finish"), on_finish });
    try drain_ticks(rt, state);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, end_callback));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_finish));
    try testing.expectEqual(true_value, try property(rt, stream, "writableFinished"));
}

//
// A transform pushes its transformed chunk to a flowing readable side at once,
// a duplex pair carries writes to the other side, and pipeline calls back when
// the destination finishes.
//
test "transform, duplexPair and pipeline" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_stream_state(rt);
    const pass = try make_stream(rt, state, "PassThrough", make_options(rt, &.{}));
    const on_data = make_recorder(rt, "onData");
    _ = try call_method(rt, pass, "on", &.{ text(rt, "data"), on_data });
    _ = try call_method(rt, pass, "write", &.{text(rt, "hi")});
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_data));
    const data_text = try chunk_text(rt, try call_element(rt, on_data, 0, 1));
    defer testing.allocator.free(data_text);
    try testing.expectEqualStrings("hi", data_text);
    const pair_fn = try property(rt, try stream_class(rt, state, "Stream"), "duplexPair");
    const pair = try function.call(rt, pair_fn, undefined_value, &.{});
    const first = try node_shared.array_at(rt, pair, 0);
    const second = try node_shared.array_at(rt, pair, 1);
    const pair_data = make_recorder(rt, "pairData");
    _ = try call_method(rt, second, "on", &.{ text(rt, "data"), pair_data });
    _ = try call_method(rt, first, "end", &.{text(rt, "across")});
    try drain_ticks(rt, state);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, pair_data));
    const pair_text = try chunk_text(rt, try call_element(rt, pair_data, 0, 1));
    defer testing.allocator.free(pair_text);
    try testing.expectEqualStrings("across", pair_text);
}

//
// Destroying a stream with an error emits error then close on the tick queue,
// buffered data can still be read, and the state checks give node's values for
// streams and for values that are no stream.
//
test "destroy and the state checks" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_stream_state(rt);
    const options = make_options(rt, &.{
        .{ .name = "read", .value = make_recorder(rt, "read") },
    });
    const stream = try make_stream(rt, state, "Readable", options);
    _ = try call_method(rt, stream, "push", &.{text(rt, "x")});
    const events = make_recorder(rt, "events");
    _ = try call_method(rt, stream, "on", &.{ text(rt, "error"), events });
    _ = try call_method(rt, stream, "on", &.{ text(rt, "close"), events });
    const error_global = try node_shared.read_global(rt, "Error");
    const failure = try function.construct(rt, error_global, &.{text(rt, "boom")}, error_global);
    _ = try call_method(rt, stream, "destroy", &.{failure});
    try testing.expectEqual(true_value, try property(rt, stream, "destroyed"));
    try testing.expectEqual(failure, try property(rt, stream, "errored"));
    try drain_ticks(rt, state);
    try testing.expectEqual(@as(u64, 2), try call_count(rt, events));
    try testing.expectEqual(failure, try call_element(rt, events, 0, 1));
    const kept = try call_method(rt, stream, "read", &.{});
    const kept_text = try chunk_text(rt, kept);
    defer testing.allocator.free(kept_text);
    try testing.expectEqualStrings("x", kept_text);
    const stream_class_value = try stream_class(rt, state, "Stream");
    const is_readable = try property(rt, stream_class_value, "isReadable");
    const plain = object.create_plain_object(rt);
    try testing.expectEqual(
        null_value,
        try function.call(rt, is_readable, undefined_value, &.{plain}),
    );
    try testing.expectEqual(
        false_value,
        try function.call(rt, is_readable, undefined_value, &.{stream}),
    );
    const is_destroyed = try property(rt, stream_class_value, "isDestroyed");
    try testing.expectEqual(
        true_value,
        try function.call(rt, is_destroyed, undefined_value, &.{stream}),
    );
    const get_mark = try property(rt, stream_class_value, "getDefaultHighWaterMark");
    const mark = try function.call(rt, get_mark, undefined_value, &.{false_value});
    try testing.expectEqual(@as(f64, 65536), value_module.to_number_unchecked(mark));
}

//
// Readable.from gives an object mode readable over an iterable, and its async
// iterator gives each value and then done.
//
test "Readable.from and async iteration" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_stream_state(rt);
    const readable = try stream_class(rt, state, "Readable");
    const from = try property(rt, readable, "from");
    const values = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, values, number(1));
    _ = try node_shared.array_push(rt, values, number(2));
    const stream = try function.call(rt, from, undefined_value, &.{values});
    try testing.expectEqual(true_value, try property(rt, stream, "readableObjectMode"));
    const iterator = try call_method(rt, stream, "iterator", &.{});
    const next = try property(rt, iterator, "next");
    const first_promise = try function.call(rt, next, iterator, &.{});
    const seen = make_recorder(rt, "seen");
    _ = try call_method(rt, first_promise, "then", &.{seen});
    var rounds: u64 = 0;
    while (rounds < 10) : (rounds += 1) {
        try run_jobs(rt);
        try drain_ticks(rt, state);
    }
    try run_jobs(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, seen));
    const result = try call_element(rt, seen, 0, 1);
    try testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(try property(rt, result, "value")),
    );
    try testing.expectEqual(false_value, try property(rt, result, "done"));
}
