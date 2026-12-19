//
// Tests node-stream.zig, the node:stream module: the stream classes and their prototype chains, readable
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
    const held_name = try property(rt, value, "name");
    if (!string.equals_latin1(rt, held_name, name)) {
        if (value_module.is_string(held_name)) {
            const units = string.units_of(rt, held_name);
            if (units.latin1) |held| {
                std.debug.print("expected function name \"{s}\", found \"{s}\"\n", .{ name, held });
            }
        }
        return error.TestUnexpectedResult;
    }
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
//
// node's default byte high water mark on the system the tests run on: 16 KiB on Windows,
// 64 KiB elsewhere.
//
const default_byte_mark: f64 = if (@import("builtin").os.tag == .windows) 16384 else 65536;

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

//
// The tests below drive the real node:stream module, with node:stream/promises,
// node:stream/consumers, node:stream/web and node:buffer, through the
// NativeModules harness of node-modules.test.zig: every native module evaluated
// in one runtime, as a compiled program importing all of them runs them. The
// event loop drains ticks, immediates and promise jobs between the synchronous
// steps of a test, so no test waits on a timer. Expected values are node
// v26.15.0 values, checked against node and examples/node/stream/.
//

const node_modules_test = @import("node-modules.test.zig");
const event_loop = @import("../event-loop.zig");

//
// Records one call of a recorder below as an array of `this` then the arguments
// in the recorder's held state, keeps `this` and the first argument in the held
// state for the test to read back (a stream controller, for one), and returns
// the held state.
//
fn nm_record(rt: *Runtime, call: *const define.NativeCall) !Value {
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
// Calls the callback argument a completing recorder holds, at its held index,
// with the held callback arguments: none, one or two of them.
//
fn nm_complete(rt: *Runtime, call: *const define.NativeCall, held: Value) !void {
    const at = try node_shared.state_get(rt, held, "callbackAt");
    const index: usize = @intFromFloat(value_module.to_number_unchecked(at));
    const callback = define.argument(call, index);
    const args = try node_shared.state_get(rt, held, "callbackArgs");
    const count = try node_shared.array_length(rt, args);
    if (count == 0) {
        _ = try function.call(rt, callback, call.this, &.{});
        return;
    }
    if (count == 1) {
        const first = try node_shared.array_at(rt, args, 0);
        _ = try function.call(rt, callback, call.this, &.{first});
        return;
    }
    const first = try node_shared.array_at(rt, args, 0);
    const second = try node_shared.array_at(rt, args, 1);
    _ = try function.call(rt, callback, call.this, &.{ first, second });
}

//
// Returns the text of a chunk as a string value: a string chunk as itself, and
// any other chunk through its toString method, as a Buffer chunk gives.
//
fn nm_chunk_string(rt: *Runtime, chunk: Value) !Value {
    if (value_module.is_string(chunk)) {
        return chunk;
    }
    return call_method(rt, chunk, "toString", &.{});
}

//
// The body of every recorder below. The held mode names what the recorder does
// after recording the call: complete a write, transform or final callback (with
// the chunk, an upper-case copy of it, a doubled or incremented number, or the
// held callback arguments), push the chunk or a held set of chunks, hold the
// callback for the test to call later, throw or reject with the held error,
// enqueue held values on a web stream controller, answer a BYOB request, or
// compute a value from the arguments for an iterator helper. With no mode
// matching, the held return value is the result.
//
fn nm_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = try nm_record(rt, call);
    const mode = try node_shared.state_get(rt, held, "mode");
    const first = define.argument(call, 0);
    if (string.equals_latin1(rt, mode, "complete")) {
        try nm_complete(rt, call, held);
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "completePass")) {
        const callback = define.argument(call, 2);
        _ = try function.call(rt, callback, call.this, &.{ null_value, first });
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "completeUpper")) {
        const chunk_string = try nm_chunk_string(rt, first);
        const units = string.units_of(rt, chunk_string);
        const bytes = units.latin1 orelse return errors.throw_type_error(rt, "not latin1");
        var upper: [256]u8 = undefined;
        for (bytes, 0..) |byte, index| {
            var made = byte;
            if (byte >= 'a' and byte <= 'z') {
                made = byte - 32;
            }
            upper[index] = made;
        }
        const callback = define.argument(call, 2);
        const made = text(rt, upper[0..bytes.len]);
        _ = try function.call(rt, callback, call.this, &.{ null_value, made });
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "completeDouble")) {
        const callback = define.argument(call, 2);
        const doubled = number(value_module.to_number_unchecked(first) * 2);
        _ = try function.call(rt, callback, call.this, &.{ null_value, doubled });
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "completeIncrement")) {
        const callback = define.argument(call, 2);
        const incremented = number(value_module.to_number_unchecked(first) + 1);
        _ = try function.call(rt, callback, call.this, &.{ null_value, incremented });
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "pushChunk")) {
        _ = try call_method(rt, call.this, "push", &.{first});
        const callback = define.argument(call, 2);
        _ = try function.call(rt, callback, call.this, &.{});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "flushBang")) {
        _ = try call_method(rt, call.this, "push", &.{text(rt, "!")});
        _ = try function.call(rt, first, call.this, &.{});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "readPush")) {
        const done = try node_shared.state_get(rt, held, "done");
        if (done == true_value) {
            return undefined_value;
        }
        node_shared.state_set(rt, held, "done", true_value);
        const items = try node_shared.state_get(rt, held, "items");
        const count = try node_shared.array_length(rt, items);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const item = try node_shared.array_at(rt, items, index);
            _ = try call_method(rt, call.this, "push", &.{item});
        }
        _ = try call_method(rt, call.this, "push", &.{null_value});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "hold")) {
        const at = try node_shared.state_get(rt, held, "callbackAt");
        const index: usize = @intFromFloat(value_module.to_number_unchecked(at));
        const pending = try node_shared.state_get(rt, held, "pending");
        _ = try node_shared.array_push(rt, pending, define.argument(call, index));
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "throwHeld")) {
        rt.pending_exception = try node_shared.state_get(rt, held, "errorValue");
        return error.Thrown;
    }
    if (string.equals_latin1(rt, mode, "double")) {
        return number(value_module.to_number_unchecked(first) * 2);
    }
    if (string.equals_latin1(rt, mode, "even")) {
        const value = value_module.to_number_unchecked(first);
        if (@mod(value, 2) == 0) {
            return true_value;
        }
        return false_value;
    }
    if (string.equals_latin1(rt, mode, "greaterThanOne")) {
        if (value_module.to_number_unchecked(first) > 1) {
            return true_value;
        }
        return false_value;
    }
    if (string.equals_latin1(rt, mode, "sum")) {
        const second = define.argument(call, 1);
        const total = value_module.to_number_unchecked(first);
        return number(total + value_module.to_number_unchecked(second));
    }
    if (string.equals_latin1(rt, mode, "pairArray")) {
        const made = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, made, first);
        const tenfold = number(value_module.to_number_unchecked(first) * 10);
        _ = try node_shared.array_push(rt, made, tenfold);
        return made;
    }
    if (string.equals_latin1(rt, mode, "enqueueAll")) {
        const items = try node_shared.state_get(rt, held, "items");
        const count = try node_shared.array_length(rt, items);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const item = try node_shared.array_at(rt, items, index);
            _ = try call_method(rt, first, "enqueue", &.{item});
        }
        _ = try call_method(rt, first, "close", &.{});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "pullOne")) {
        const items = try node_shared.state_get(rt, held, "items");
        const count = try node_shared.array_length(rt, items);
        const at = try node_shared.state_get(rt, held, "counter");
        const index: u64 = @intFromFloat(value_module.to_number_unchecked(at));
        if (index < count) {
            const item = try node_shared.array_at(rt, items, index);
            node_shared.state_set(rt, held, "counter", number(@floatFromInt(index + 1)));
            _ = try call_method(rt, first, "enqueue", &.{item});
            return undefined_value;
        }
        _ = try call_method(rt, first, "close", &.{});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "byob")) {
        const at = try node_shared.state_get(rt, held, "counter");
        const index: u64 = @intFromFloat(value_module.to_number_unchecked(at));
        node_shared.state_set(rt, held, "counter", number(@floatFromInt(index + 1)));
        const request = try property(rt, first, "byobRequest");
        if (request == null_value) {
            return undefined_value;
        }
        const view = try property(rt, request, "view");
        if (index == 0) {
            try node_shared.array_set(rt, view, 0, number(104));
            try node_shared.array_set(rt, view, 1, number(105));
            _ = try call_method(rt, request, "respond", &.{number(2)});
            return undefined_value;
        }
        const buffer = try property(rt, view, "buffer");
        const uint8_array = try node_shared.read_global(rt, "Uint8Array");
        const made = try function.construct(
            rt,
            uint8_array,
            &.{ buffer, number(0), number(1) },
            uint8_array,
        );
        try node_shared.array_set(rt, made, 0, number(33));
        _ = try call_method(rt, request, "respondWithNewView", &.{made});
        return undefined_value;
    }
    if (string.equals_latin1(rt, mode, "promise")) {
        const promise_global = try node_shared.read_global(rt, "Promise");
        return call_method(rt, promise_global, "resolve", &.{undefined_value});
    }
    if (string.equals_latin1(rt, mode, "rejectPromise")) {
        const promise_global = try node_shared.read_global(rt, "Promise");
        const failure = try node_shared.state_get(rt, held, "errorValue");
        return call_method(rt, promise_global, "reject", &.{failure});
    }
    return node_shared.state_get(rt, held, "returnValue");
}

//
// Makes a recorder function named `name` whose held mode is `mode`, with empty
// calls, items, pending callbacks and callback arguments for the test to fill.
//
fn nm_recorder(rt: *Runtime, name: []const u8, mode: []const u8) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "items", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "pending", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "callbackArgs", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "mode", text(rt, mode));
    node_shared.state_set(rt, held, "returnValue", undefined_value);
    node_shared.state_set(rt, held, "callbackAt", number(0));
    node_shared.state_set(rt, held, "counter", number(0));
    node_shared.state_set(rt, held, "done", false_value);
    node_shared.state_set(rt, held, "errorValue", undefined_value);
    node_shared.state_set(rt, held, "lastThis", undefined_value);
    node_shared.state_set(rt, held, "lastArg", undefined_value);
    return node_shared.make_plain_function(rt, nm_body, name, 0, held);
}

//
// Returns the held state of a recorder made above.
//
fn nm_held(recorder: Value) Value {
    return define.slots_of(recorder)[0];
}

//
// Sets one field of a recorder's held state.
//
fn nm_held_set(rt: *Runtime, recorder: Value, name: []const u8, value: Value) void {
    node_shared.state_set(rt, nm_held(recorder), name, value);
}

//
// Returns one field of a recorder's held state.
//
fn nm_held_get(rt: *Runtime, recorder: Value, name: []const u8) !Value {
    return node_shared.state_get(rt, nm_held(recorder), name);
}

//
// Gives a recorder the values its read, start or pull mode pushes or enqueues.
//
fn nm_set_items(rt: *Runtime, recorder: Value, values: []const Value) !void {
    const items = node_shared.make_array(rt);
    for (values) |value| {
        _ = try node_shared.array_push(rt, items, value);
    }
    nm_held_set(rt, recorder, "items", items);
}

//
// Gives a completing or holding recorder its callback index and the arguments
// the callback is called with.
//
fn nm_set_callback(
    rt: *Runtime,
    recorder: Value,
    index: f64,
    arguments: []const Value,
) !void {
    nm_held_set(rt, recorder, "callbackAt", number(index));
    const args = node_shared.make_array(rt);
    for (arguments) |value| {
        _ = try node_shared.array_push(rt, args, value);
    }
    nm_held_set(rt, recorder, "callbackArgs", args);
}

//
// The body of a labelled event recorder: records the held label, `this` and the
// arguments in the calls array the held state shares with the other labelled
// recorders of one test, so the test reads the order events arrived in.
//
fn nm_label_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, try node_shared.state_get(rt, held, "label"));
    _ = try node_shared.array_push(rt, entry, call.this);
    for (call.arguments) |value| {
        _ = try node_shared.array_push(rt, entry, value);
    }
    const calls = try node_shared.state_get(rt, held, "calls");
    _ = try node_shared.array_push(rt, calls, entry);
    return undefined_value;
}

//
// Makes a labelled event recorder sharing the calls array `shared`.
//
fn nm_labelled(rt: *Runtime, label: []const u8, shared: Value) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", shared);
    node_shared.state_set(rt, held, "label", text(rt, label));
    return node_shared.make_plain_function(rt, nm_label_body, label, 0, held);
}

//
// Checks the labels recorded in a shared calls array, joined with commas, are
// `expected`.
//
fn nm_expect_labels(rt: *Runtime, shared: Value, expected: []const u8) !void {
    var joined: [512]u8 = undefined;
    var at: usize = 0;
    const count = try node_shared.array_length(rt, shared);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        if (index > 0) {
            joined[at] = ',';
            at += 1;
        }
        const entry = try node_shared.array_at(rt, shared, index);
        const label = try node_shared.array_at(rt, entry, 0);
        const units = string.units_of(rt, label);
        const bytes = units.latin1 orelse return error.TestUnexpectedResult;
        @memcpy(joined[at .. at + bytes.len], bytes);
        at += bytes.len;
    }
    try testing.expectEqualStrings(expected, joined[0..at]);
}

//
// Runs the event loop until ticks, immediates and promise jobs are done,
// failing the test on an uncaught throw or a rejection no handler took.
//
fn nm_drain(rt: *Runtime) !void {
    const outcome = event_loop.run_event_loop(rt);
    try testing.expectEqual(event_loop.Outcome.completed, outcome);
}

//
// Checks a value is the string `expected`.
//
fn nm_expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    if (!string.equals_latin1(rt, value, expected)) {
        if (value_module.is_string(value)) {
            const units = string.units_of(rt, value);
            if (units.latin1) |held| {
                std.debug.print("expected text \"{s}\", found \"{s}\"\n", .{ expected, held });
            }
        } else {
            std.debug.print("expected text \"{s}\", found a non-string\n", .{expected});
        }
        return error.TestUnexpectedResult;
    }
}

//
// Checks a value is the number `expected`.
//
fn nm_expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Checks property `name` of `target` is the string `expected`.
//
fn nm_expect_prop_text(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    expected: []const u8,
) !void {
    try nm_expect_text(rt, try property(rt, target, name), expected);
}

//
// Checks property `name` of `target` is the number `expected`.
//
fn nm_expect_prop_number(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    expected: f64,
) !void {
    try nm_expect_number(try property(rt, target, name), expected);
}

//
// Checks a chunk's text is `expected`, through toString for a Buffer chunk.
//
fn nm_expect_chunk(rt: *Runtime, chunk: Value, expected: []const u8) !void {
    try nm_expect_text(rt, try nm_chunk_string(rt, chunk), expected);
}

//
// Checks the chunks a data recorder recorded, joined in order, are `expected`.
//
fn nm_expect_data(rt: *Runtime, recorder: Value, expected: []const u8) !void {
    var joined: [512]u8 = undefined;
    var at: usize = 0;
    const count = try call_count(rt, recorder);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const chunk = try call_element(rt, recorder, index, 1);
        const chunk_string = try nm_chunk_string(rt, chunk);
        const units = string.units_of(rt, chunk_string);
        const bytes = units.latin1 orelse return error.TestUnexpectedResult;
        @memcpy(joined[at .. at + bytes.len], bytes);
        at += bytes.len;
    }
    try testing.expectEqualStrings(expected, joined[0..at]);
}

//
// Checks an array holds the numbers `expected` in order.
//
fn nm_expect_numbers(rt: *Runtime, array: Value, expected: []const f64) !void {
    try testing.expectEqual(
        @as(u64, @intCast(expected.len)),
        try node_shared.array_length(rt, array),
    );
    for (expected, 0..) |value, index| {
        const at: u64 = @intCast(index);
        try nm_expect_number(try node_shared.array_at(rt, array, at), value);
    }
}

//
// Checks a call outcome threw an error with name `name` and, when `code` is not
// empty, the node error code `code`.
//
fn nm_expect_thrown(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
    code: []const u8,
) !void {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expect(value_module.is_object(thrown));
            try nm_expect_prop_text(rt, thrown, "name", name);
            if (code.len > 0) {
                try nm_expect_prop_text(rt, thrown, "code", code);
            }
        },
    }
}

//
// Attaches a fulfilment recorder and a rejection recorder to a promise, so the
// test reads how it settled after draining and no rejection is left unhandled.
//
fn nm_watch(
    rt: *Runtime,
    promise_value: Value,
    on_fulfilled: Value,
    on_rejected: Value,
) !void {
    _ = try call_method(rt, promise_value, "then", &.{ on_fulfilled, on_rejected });
}

//
// Makes an array holding `values`.
//
fn nm_array(rt: *Runtime, values: []const Value) !Value {
    const made = node_shared.make_array(rt);
    for (values) |value| {
        _ = try node_shared.array_push(rt, made, value);
    }
    return made;
}

//
// Makes an Error with message `message`.
//
fn nm_error(rt: *Runtime, message: []const u8) !Value {
    const error_global = try node_shared.read_global(rt, "Error");
    return function.construct(rt, error_global, &.{text(rt, message)}, error_global);
}

//
// Constructs `class` with `arguments`, as `new` does.
//
fn nm_new(rt: *Runtime, class: Value, arguments: []const Value) !Value {
    return function.construct(rt, class, arguments, class);
}

//
// Calls `callee` with no receiver and `arguments`.
//
fn nm_call(rt: *Runtime, callee: Value, arguments: []const Value) !Value {
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Returns the joined own keys of `target`, as Object.keys gives them.
//
fn nm_keys(rt: *Runtime, target: Value) !Value {
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try call_method(rt, object_global, "keys", &.{target});
    return call_method(rt, keys, "join", &.{text(rt, ",")});
}

//
// The real node:stream default export holds node's keys in node's order, the
// promises and consumers modules hold theirs, the classes and helpers keep
// node's names and lengths, the prototype methods keep theirs, and the default
// high water marks read and set as node gives, with node's errors for a bad
// mark or a bad object-mode flag.
//
test "node:stream module surface through NativeModules" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    try nm_expect_text(
        rt,
        try nm_keys(rt, stream),
        "isDestroyed,isDisturbed,isErrored,isReadable,isWritable,Readable," ++
            "Writable,Duplex,Transform,PassThrough,duplexPair,pipeline," ++
            "addAbortSignal,finished,destroy,compose,setDefaultHighWaterMark," ++
            "getDefaultHighWaterMark,promises,Stream,_isArrayBufferView," ++
            "_isUint8Array,_uint8ArrayToBuffer",
    );
    const promises = modules.export_of("node:stream/promises", "default");
    try nm_expect_text(rt, try nm_keys(rt, promises), "finished,pipeline");
    const consumers = modules.export_of("node:stream/consumers", "default");
    try nm_expect_text(
        rt,
        try nm_keys(rt, consumers),
        "arrayBuffer,blob,buffer,bytes,text,json",
    );
    const class_names = [_][]const u8{
        "Stream", "Readable", "Writable", "Duplex", "Transform", "PassThrough",
    };
    for (class_names) |name| {
        const class = try property(rt, stream, name);
        try expect_name_length(rt, class, name, 1);
        const named = modules.export_of("node:stream", name);
        try testing.expectEqual(class, named);
    }
    const helpers = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "isDestroyed", .length = 1 },
        .{ .name = "isDisturbed", .length = 1 },
        .{ .name = "isErrored", .length = 1 },
        .{ .name = "isReadable", .length = 1 },
        .{ .name = "isWritable", .length = 1 },
        .{ .name = "duplexPair", .length = 1 },
        .{ .name = "pipeline", .length = 0 },
        .{ .name = "addAbortSignal", .length = 2 },
        .{ .name = "finished", .length = 3 },
        .{ .name = "destroy", .length = 2 },
        .{ .name = "compose", .length = 0 },
        .{ .name = "setDefaultHighWaterMark", .length = 2 },
        .{ .name = "getDefaultHighWaterMark", .length = 1 },
    };
    for (helpers) |helper| {
        const value = try property(rt, stream, helper.name);
        var function_name = helper.name;
        if (std.mem.eql(u8, helper.name, "finished")) {
            function_name = "eos";
        }
        if (std.mem.eql(u8, helper.name, "destroy")) {
            function_name = "destroyer";
        }
        try expect_name_length(rt, value, function_name, helper.length);
    }
    try expect_name_length(rt, try property(rt, promises, "pipeline"), "pipeline", 0);
    try expect_name_length(rt, try property(rt, promises, "finished"), "finished", 2);
    const consumer_names = [_][]const u8{
        "arrayBuffer", "blob", "buffer", "bytes", "text", "json",
    };
    for (consumer_names) |name| {
        const value = try property(rt, consumers, name);
        try expect_name_length(rt, value, name, 1);
        try testing.expectEqual(value, modules.export_of("node:stream/consumers", name));
    }
    const readable = try property(rt, stream, "Readable");
    const readable_prototype = try property(rt, readable, "prototype");
    const readable_methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "read", .length = 1 },
        .{ .name = "push", .length = 2 },
        .{ .name = "unshift", .length = 2 },
        .{ .name = "pipe", .length = 2 },
        .{ .name = "unpipe", .length = 1 },
        .{ .name = "on", .length = 2 },
        .{ .name = "once", .length = 2 },
        .{ .name = "emit", .length = 1 },
        .{ .name = "pause", .length = 0 },
        .{ .name = "resume", .length = 0 },
        .{ .name = "setEncoding", .length = 1 },
        .{ .name = "destroy", .length = 2 },
        .{ .name = "isPaused", .length = 0 },
        .{ .name = "iterator", .length = 1 },
        .{ .name = "toArray", .length = 1 },
        .{ .name = "map", .length = 2 },
        .{ .name = "filter", .length = 2 },
        .{ .name = "take", .length = 1 },
        .{ .name = "drop", .length = 1 },
        .{ .name = "reduce", .length = 3 },
        .{ .name = "forEach", .length = 2 },
        .{ .name = "every", .length = 1 },
        .{ .name = "some", .length = 1 },
        .{ .name = "find", .length = 2 },
        .{ .name = "flatMap", .length = 2 },
    };
    for (readable_methods) |method| {
        const value = try property(rt, readable_prototype, method.name);
        var function_name: []const u8 = "";
        const named_readable_method_names = [_][]const u8{
            "map", "filter", "take", "drop", "reduce", "forEach",
            "every", "some", "find", "flatMap", "toArray", "once",
            "emit", "destroy",
        };
        for (named_readable_method_names) |named| {
            if (std.mem.eql(u8, method.name, named)) {
                function_name = method.name;
            }
        }
        try expect_name_length(rt, value, function_name, method.length);
    }
    const writable = try property(rt, stream, "Writable");
    const writable_prototype = try property(rt, writable, "prototype");
    const writable_methods = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "write", .length = 3 },
        .{ .name = "end", .length = 3 },
        .{ .name = "cork", .length = 0 },
        .{ .name = "uncork", .length = 0 },
        .{ .name = "setDefaultEncoding", .length = 1 },
        .{ .name = "destroy", .length = 2 },
    };
    for (writable_methods) |method| {
        const value = try property(rt, writable_prototype, method.name);
        var function_name: []const u8 = "";
        if (std.mem.eql(u8, method.name, "setDefaultEncoding")) {
            function_name = method.name;
        }
        try expect_name_length(rt, value, function_name, method.length);
    }
    const readable_statics = [_][]const u8{ "from", "fromWeb", "toWeb", "wrap" };
    for (readable_statics) |name| {
        const value = try property(rt, readable, name);
        try testing.expect(node_shared.is_function_value(rt, value));
    }
    try expect_name_length(rt, try property(rt, readable, "from"), "from", 2);
    const get_mark = try property(rt, stream, "getDefaultHighWaterMark");
    const byte_mark = try nm_call(rt, get_mark, &.{false_value});
    try nm_expect_number(byte_mark, default_byte_mark);
    const object_mark = try nm_call(rt, get_mark, &.{true_value});
    try nm_expect_number(object_mark, 16);
    const set_mark = try property(rt, stream, "setDefaultHighWaterMark");
    _ = try nm_call(rt, set_mark, &.{ false_value, number(1024) });
    try nm_expect_number(try nm_call(rt, get_mark, &.{false_value}), 1024);
    const read_impl = nm_recorder(rt, "read", "record");
    const options = make_options(rt, &.{.{ .name = "read", .value = read_impl }});
    const made = try nm_new(rt, readable, &.{options});
    try nm_expect_prop_number(rt, made, "readableHighWaterMark", 1024);
    _ = try call_method(rt, made, "destroy", &.{});
    _ = try nm_call(rt, set_mark, &.{ false_value, number(65536) });
    try nm_expect_number(try nm_call(rt, get_mark, &.{false_value}), 65536);
    const bad_mark = test_runtime.outcome_of(
        rt,
        nm_call(rt, set_mark, &.{ false_value, number(-1) }),
    );
    try nm_expect_thrown(rt, bad_mark, "RangeError", "ERR_OUT_OF_RANGE");
    _ = try nm_call(rt, set_mark, &.{ text(rt, "x"), number(10) });
    try nm_expect_number(try nm_call(rt, get_mark, &.{true_value}), 10);
    _ = try nm_call(rt, set_mark, &.{ true_value, number(16) });
    try nm_drain(rt);
}

//
// Each class constructs with node's default state, options set object mode and
// the high water marks on each side of a duplex, a PassThrough is an instance
// of every class in its chain, and a negative high water mark throws node's
// coded TypeError.
//
test "stream construction defaults and options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    const readable_class = try property(rt, stream, "Readable");
    const writable_class = try property(rt, stream, "Writable");
    const duplex_class = try property(rt, stream, "Duplex");
    const transform_class = try property(rt, stream, "Transform");
    const pass_class = try property(rt, stream, "PassThrough");
    const stream_base_class = try property(rt, stream, "Stream");
    const read_impl = nm_recorder(rt, "read", "record");
    const readable = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    try testing.expectEqual(true_value, try property(rt, readable, "readable"));
    try testing.expectEqual(false_value, try property(rt, readable, "readableObjectMode"));
    try nm_expect_prop_number(rt, readable, "readableHighWaterMark", default_byte_mark);
    try nm_expect_prop_number(rt, readable, "readableLength", 0);
    try testing.expectEqual(null_value, try property(rt, readable, "readableFlowing"));
    try testing.expectEqual(false_value, try property(rt, readable, "readableEnded"));
    try testing.expectEqual(false_value, try property(rt, readable, "readableAborted"));
    try testing.expectEqual(false_value, try property(rt, readable, "readableDidRead"));
    try testing.expectEqual(null_value, try property(rt, readable, "readableEncoding"));
    try testing.expectEqual(false_value, try property(rt, readable, "destroyed"));
    try testing.expectEqual(false_value, try property(rt, readable, "closed"));
    try testing.expectEqual(null_value, try property(rt, readable, "errored"));
    try testing.expectEqual(
        false_value,
        try call_method(rt, readable, "isPaused", &.{}),
    );
    try testing.expect(try operators.instance_of(rt, readable, stream_base_class));
    const write_impl = nm_recorder(rt, "write", "complete");
    try nm_set_callback(rt, write_impl, 2, &.{});
    const writable = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = write_impl }}),
    });
    try testing.expectEqual(true_value, try property(rt, writable, "writable"));
    try testing.expectEqual(false_value, try property(rt, writable, "writableObjectMode"));
    try nm_expect_prop_number(rt, writable, "writableHighWaterMark", default_byte_mark);
    try nm_expect_prop_number(rt, writable, "writableLength", 0);
    try nm_expect_prop_number(rt, writable, "writableCorked", 0);
    try testing.expectEqual(false_value, try property(rt, writable, "writableFinished"));
    try testing.expectEqual(false_value, try property(rt, writable, "writableEnded"));
    try testing.expectEqual(false_value, try property(rt, writable, "writableNeedDrain"));
    try testing.expectEqual(false_value, try property(rt, writable, "writableAborted"));
    try testing.expectEqual(null_value, try property(rt, writable, "errored"));
    const duplex = try nm_new(rt, duplex_class, &.{
        make_options(rt, &.{
            .{ .name = "read", .value = nm_recorder(rt, "read", "record") },
            .{ .name = "write", .value = write_impl },
            .{ .name = "readableObjectMode", .value = true_value },
            .{ .name = "writableObjectMode", .value = false_value },
            .{ .name = "readableHighWaterMark", .value = number(7) },
            .{ .name = "writableHighWaterMark", .value = number(9) },
            .{ .name = "allowHalfOpen", .value = false_value },
        }),
    });
    try testing.expectEqual(true_value, try property(rt, duplex, "readableObjectMode"));
    try testing.expectEqual(false_value, try property(rt, duplex, "writableObjectMode"));
    try nm_expect_prop_number(rt, duplex, "readableHighWaterMark", 7);
    try nm_expect_prop_number(rt, duplex, "writableHighWaterMark", 9);
    try testing.expectEqual(false_value, try property(rt, duplex, "allowHalfOpen"));
    try testing.expect(try operators.instance_of(rt, duplex, readable_class));
    try testing.expect(try operators.instance_of(rt, duplex, writable_class));
    const object_readable = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{
            .{ .name = "read", .value = read_impl },
            .{ .name = "objectMode", .value = true_value },
        }),
    });
    try testing.expectEqual(true_value, try property(rt, object_readable, "readableObjectMode"));
    try nm_expect_prop_number(rt, object_readable, "readableHighWaterMark", 16);
    const transform = try nm_new(rt, transform_class, &.{
        make_options(rt, &.{
            .{ .name = "transform", .value = nm_recorder(rt, "transform", "completePass") },
            .{ .name = "objectMode", .value = true_value },
            .{ .name = "highWaterMark", .value = number(3) },
        }),
    });
    try testing.expectEqual(true_value, try property(rt, transform, "readableObjectMode"));
    try testing.expectEqual(true_value, try property(rt, transform, "writableObjectMode"));
    try nm_expect_prop_number(rt, transform, "readableHighWaterMark", 3);
    try nm_expect_prop_number(rt, transform, "writableHighWaterMark", 3);
    const pass = try nm_new(rt, pass_class, &.{make_options(rt, &.{})});
    const chain = [_]Value{
        pass_class, transform_class, duplex_class, readable_class,
        writable_class, stream_base_class,
    };
    for (chain) |class| {
        try testing.expect(try operators.instance_of(rt, pass, class));
    }
    const bad_options = make_options(rt, &.{
        .{ .name = "read", .value = read_impl },
        .{ .name = "highWaterMark", .value = number(-1) },
    });
    const bad = test_runtime.outcome_of(rt, nm_new(rt, readable_class, &.{bad_options}));
    try nm_expect_thrown(rt, bad, "TypeError", "ERR_INVALID_ARG_VALUE");
    const made_streams = [_]Value{
        readable, writable, duplex, object_readable, transform, pass,
    };
    for (made_streams) |made| {
        _ = try call_method(rt, made, "destroy", &.{});
    }
    try nm_drain(rt);
    for (made_streams) |made| {
        try testing.expectEqual(true_value, try property(rt, made, "destroyed"));
        try testing.expectEqual(true_value, try property(rt, made, "closed"));
    }
}

//
// A paused readable buffers pushed chunks, read(0) and read(n) split and join
// them, unshift puts a chunk back, setEncoding makes reads give text, the
// readable and end events arrive in order, and pushing after the end or
// pushing a number emits node's coded error instead of throwing.
//
test "readable paused reads, encoding and push errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    const readable_class = try property(rt, stream, "Readable");
    const read_impl = nm_recorder(rt, "read", "record");
    const readable = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{
            .{ .name = "read", .value = read_impl },
            .{ .name = "highWaterMark", .value = number(4) },
        }),
    });
    const shared = node_shared.make_array(rt);
    const on_readable = nm_labelled(rt, "readable", shared);
    const on_end = nm_labelled(rt, "end", shared);
    _ = try call_method(rt, readable, "on", &.{ text(rt, "readable"), on_readable });
    _ = try call_method(rt, readable, "on", &.{ text(rt, "end"), on_end });
    try testing.expectEqual(
        true_value,
        try call_method(rt, readable, "push", &.{text(rt, "ab")}),
    );
    try testing.expectEqual(
        false_value,
        try call_method(rt, readable, "push", &.{text(rt, "cdef")}),
    );
    try nm_expect_prop_number(rt, readable, "readableLength", 6);
    try testing.expectEqual(
        null_value,
        try call_method(rt, readable, "read", &.{number(0)}),
    );
    try nm_expect_prop_number(rt, readable, "readableLength", 6);
    const first = try call_method(rt, readable, "read", &.{number(4)});
    try nm_expect_chunk(rt, first, "abcd");
    try nm_expect_prop_number(rt, readable, "readableLength", 2);
    try testing.expectEqual(
        null_value,
        try call_method(rt, readable, "read", &.{number(10)}),
    );
    try testing.expectEqual(
        true_value,
        try call_method(rt, readable, "unshift", &.{text(rt, "xy")}),
    );
    try nm_expect_prop_number(rt, readable, "readableLength", 4);
    const second = try call_method(rt, readable, "read", &.{});
    try nm_expect_chunk(rt, second, "xy");
    const third = try call_method(rt, readable, "read", &.{});
    try nm_expect_chunk(rt, third, "ef");
    try testing.expectEqual(
        false_value,
        try call_method(rt, readable, "push", &.{null_value}),
    );
    try testing.expectEqual(null_value, try call_method(rt, readable, "read", &.{}));
    try nm_drain(rt);
    try testing.expectEqual(true_value, try property(rt, readable, "readableEnded"));
    try testing.expectEqual(false_value, try property(rt, readable, "readable"));
    const labels = try node_shared.array_length(rt, shared);
    try testing.expect(labels >= 2);
    const last = try node_shared.array_at(rt, shared, labels - 1);
    try nm_expect_text(rt, try node_shared.array_at(rt, last, 0), "end");
    const encoded = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const set_result = try call_method(rt, encoded, "setEncoding", &.{text(rt, "hex")});
    try testing.expectEqual(encoded, set_result);
    try nm_expect_prop_text(rt, encoded, "readableEncoding", "hex");
    const buffer = modules.export_of("node:buffer", "Buffer");
    const from = try property(rt, buffer, "from");
    const bytes = try nm_array(rt, &.{ number(255), number(0), number(16) });
    const chunk = try nm_call(rt, from, &.{bytes});
    _ = try call_method(rt, encoded, "push", &.{chunk});
    _ = try call_method(rt, encoded, "push", &.{null_value});
    const hex = try call_method(rt, encoded, "read", &.{});
    try testing.expect(value_module.is_string(hex));
    try nm_expect_text(rt, hex, "ff0010");
    const bad_encoding = test_runtime.outcome_of(
        rt,
        call_method(rt, encoded, "setEncoding", &.{text(rt, "bogus")}),
    );
    try nm_expect_thrown(rt, bad_encoding, "TypeError", "ERR_UNKNOWN_ENCODING");
    const after_eof = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const on_error = nm_recorder(rt, "onError", "record");
    _ = try call_method(rt, after_eof, "on", &.{ text(rt, "error"), on_error });
    _ = try call_method(rt, after_eof, "push", &.{text(rt, "a")});
    _ = try call_method(rt, after_eof, "push", &.{null_value});
    try testing.expectEqual(
        false_value,
        try call_method(rt, after_eof, "push", &.{text(rt, "b")}),
    );
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_error));
    const eof_error = try call_element(rt, on_error, 0, 1);
    try nm_expect_prop_text(rt, eof_error, "code", "ERR_STREAM_PUSH_AFTER_EOF");
    const invalid = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const invalid_error = nm_recorder(rt, "onError", "record");
    _ = try call_method(rt, invalid, "on", &.{ text(rt, "error"), invalid_error });
    _ = try call_method(rt, invalid, "push", &.{number(123)});
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, invalid_error));
    const chunk_error = try call_element(rt, invalid_error, 0, 1);
    try nm_expect_prop_text(rt, chunk_error, "name", "TypeError");
    try nm_expect_prop_text(rt, chunk_error, "code", "ERR_INVALID_ARG_TYPE");
    try testing.expectEqual(true_value, try property(rt, invalid, "destroyed"));
}

//
// A flowing readable emits resume, data, end and close in order, pause and
// resume switch the flow, Readable.from gives an object-mode readable over an
// iterable or a string, its async iterator gives each value then done and
// destroys the stream on return, and the iterator helpers map, filter, take,
// drop, flatMap, reduce, every, some, find and forEach give node's values.
//
test "readable flowing, from, iteration and helpers" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    const readable_class = try property(rt, stream, "Readable");
    const read_impl = nm_recorder(rt, "readPush", "readPush");
    try nm_set_items(rt, read_impl, &.{ text(rt, "hello "), text(rt, "world") });
    const flowing = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const shared = node_shared.make_array(rt);
    const listened = [_][]const u8{ "resume", "data", "end", "close" };
    for (listened) |name| {
        const listener = nm_labelled(rt, name, shared);
        _ = try call_method(rt, flowing, "on", &.{ text(rt, name), listener });
    }
    try nm_drain(rt);
    try nm_expect_labels(rt, shared, "resume,data,data,end,close");
    const first_data = try node_shared.array_at(rt, shared, 1);
    try nm_expect_chunk(rt, try node_shared.array_at(rt, first_data, 2), "hello ");
    const second_data = try node_shared.array_at(rt, shared, 2);
    try nm_expect_chunk(rt, try node_shared.array_at(rt, second_data, 2), "world");
    try testing.expectEqual(true_value, try property(rt, flowing, "readableEnded"));
    try testing.expectEqual(true_value, try property(rt, flowing, "destroyed"));
    const from = try property(rt, readable_class, "from");
    const values = try nm_array(rt, &.{ number(1), text(rt, "two"), number(3) });
    const from_stream = try nm_call(rt, from, &.{values});
    try testing.expectEqual(true_value, try property(rt, from_stream, "readableObjectMode"));
    try nm_expect_prop_number(rt, from_stream, "readableHighWaterMark", 1);
    const collected = nm_recorder(rt, "collected", "record");
    const rejected = nm_recorder(rt, "rejected", "record");
    const to_array = try call_method(rt, from_stream, "toArray", &.{});
    try nm_watch(rt, to_array, collected, rejected);
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, collected));
    try testing.expectEqual(@as(u64, 0), try call_count(rt, rejected));
    const collected_values = try call_element(rt, collected, 0, 1);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, collected_values));
    try nm_expect_number(try node_shared.array_at(rt, collected_values, 0), 1);
    try nm_expect_text(rt, try node_shared.array_at(rt, collected_values, 1), "two");
    try nm_expect_number(try node_shared.array_at(rt, collected_values, 2), 3);
    const is_disturbed = try property(rt, stream, "isDisturbed");
    try testing.expectEqual(true_value, try nm_call(rt, is_disturbed, &.{from_stream}));
    const from_string = try nm_call(rt, from, &.{text(rt, "abc")});
    const string_values = nm_recorder(rt, "collected", "record");
    const string_rejected = nm_recorder(rt, "rejected", "record");
    try nm_watch(
        rt,
        try call_method(rt, from_string, "toArray", &.{}),
        string_values,
        string_rejected,
    );
    try nm_drain(rt);
    const letters = try call_element(rt, string_values, 0, 1);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, letters));
    try nm_expect_text(rt, try node_shared.array_at(rt, letters, 0), "abc");
    const iterated = try nm_call(rt, from, &.{
        try nm_array(rt, &.{ number(10), number(20) }),
    });
    const iterator = try call_method(rt, iterated, "iterator", &.{});
    const next_seen = nm_recorder(rt, "next", "record");
    const next_rejected = nm_recorder(rt, "rejected", "record");
    try nm_watch(rt, try call_method(rt, iterator, "next", &.{}), next_seen, next_rejected);
    try nm_drain(rt);
    const first_result = try call_element(rt, next_seen, 0, 1);
    try nm_expect_prop_number(rt, first_result, "value", 10);
    try testing.expectEqual(false_value, try property(rt, first_result, "done"));
    const return_seen = nm_recorder(rt, "returned", "record");
    const return_rejected = nm_recorder(rt, "rejected", "record");
    try nm_watch(
        rt,
        try call_method(rt, iterator, "return", &.{}),
        return_seen,
        return_rejected,
    );
    try nm_drain(rt);
    const return_result = try call_element(rt, return_seen, 0, 1);
    try testing.expectEqual(true_value, try property(rt, return_result, "done"));
    try testing.expectEqual(true_value, try property(rt, iterated, "destroyed"));
    const helper_cases = [_]struct {
        name: []const u8,
        mode: []const u8,
        argument: f64,
        expected: []const f64,
    }{
        .{ .name = "map", .mode = "double", .argument = 0, .expected = &.{ 2, 4, 6, 8 } },
        .{ .name = "filter", .mode = "even", .argument = 0, .expected = &.{ 2, 4 } },
        .{ .name = "take", .mode = "record", .argument = 2, .expected = &.{ 1, 2 } },
        .{ .name = "drop", .mode = "record", .argument = 1, .expected = &.{ 2, 3, 4 } },
        .{
            .name = "flatMap",
            .mode = "pairArray",
            .argument = 0,
            .expected = &.{ 1, 10, 2, 20 },
        },
    };
    for (helper_cases) |case| {
        const source_values = try nm_array(rt, &.{
            number(1), number(2), number(3), number(4),
        });
        var source = try nm_call(rt, from, &.{source_values});
        if (std.mem.eql(u8, case.name, "flatMap")) {
            source = try nm_call(rt, from, &.{
                try nm_array(rt, &.{ number(1), number(2) }),
            });
        }
        var derived: Value = undefined;
        if (std.mem.eql(u8, case.mode, "record")) {
            derived = try call_method(rt, source, case.name, &.{number(case.argument)});
        } else {
            const helper_fn = nm_recorder(rt, case.name, case.mode);
            derived = try call_method(rt, source, case.name, &.{helper_fn});
        }
        const seen = nm_recorder(rt, "seen", "record");
        const failed = nm_recorder(rt, "failed", "record");
        try nm_watch(rt, try call_method(rt, derived, "toArray", &.{}), seen, failed);
        try nm_drain(rt);
        try testing.expectEqual(@as(u64, 0), try call_count(rt, failed));
        try nm_expect_numbers(rt, try call_element(rt, seen, 0, 1), case.expected);
    }
    const reduce_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{ number(1), number(2), number(3) }),
    });
    const sum_fn = nm_recorder(rt, "sum", "sum");
    const reduced = try call_method(rt, reduce_source, "reduce", &.{ sum_fn, number(0) });
    const reduce_seen = nm_recorder(rt, "seen", "record");
    const reduce_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(rt, reduced, reduce_seen, reduce_failed);
    try nm_drain(rt);
    try nm_expect_number(try call_element(rt, reduce_seen, 0, 1), 6);
    const checks = [_]struct {
        name: []const u8,
        mode: []const u8,
        values: []const f64,
        expected: Value,
    }{
        .{ .name = "every", .mode = "even", .values = &.{ 2, 4 }, .expected = true_value },
        .{ .name = "some", .mode = "even", .values = &.{ 1, 3 }, .expected = false_value },
        .{
            .name = "find",
            .mode = "greaterThanOne",
            .values = &.{ 1, 2 },
            .expected = number(2),
        },
    };
    for (checks) |check| {
        const items = node_shared.make_array(rt);
        for (check.values) |value| {
            _ = try node_shared.array_push(rt, items, number(value));
        }
        const source = try nm_call(rt, from, &.{items});
        const check_fn = nm_recorder(rt, check.name, check.mode);
        const promise_value = try call_method(rt, source, check.name, &.{check_fn});
        const seen = nm_recorder(rt, "seen", "record");
        const failed = nm_recorder(rt, "failed", "record");
        try nm_watch(rt, promise_value, seen, failed);
        try nm_drain(rt);
        try testing.expectEqual(@as(u64, 0), try call_count(rt, failed));
        try testing.expectEqual(check.expected, try call_element(rt, seen, 0, 1));
    }
    const each_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{ number(5), number(6) }),
    });
    const each_fn = nm_recorder(rt, "each", "record");
    const each_seen = nm_recorder(rt, "seen", "record");
    const each_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try call_method(rt, each_source, "forEach", &.{each_fn}),
        each_seen,
        each_failed,
    );
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 2), try call_count(rt, each_fn));
    try nm_expect_number(try call_element(rt, each_fn, 0, 1), 5);
    try nm_expect_number(try call_element(rt, each_fn, 1, 1), 6);
    try testing.expectEqual(
        undefined_value,
        try call_element(rt, each_seen, 0, 1),
    );
}

//
// A writable stream reports backpressure from its high water mark while write
// callbacks are held, emits drain when the queue empties, gathers corked
// writes into one writev call, runs its final implementation before finish,
// calls the end callback, and refuses a write after end with node's coded
// error in the write callback and the error event.
//
test "writable backpressure, cork, final and write after end" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    const writable_class = try property(rt, stream, "Writable");
    const write_impl = nm_recorder(rt, "write", "hold");
    try nm_set_callback(rt, write_impl, 2, &.{});
    const writable = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{
            .{ .name = "write", .value = write_impl },
            .{ .name = "highWaterMark", .value = number(4) },
        }),
    });
    const on_drain = nm_recorder(rt, "onDrain", "record");
    _ = try call_method(rt, writable, "on", &.{ text(rt, "drain"), on_drain });
    try testing.expectEqual(
        false_value,
        try call_method(rt, writable, "write", &.{text(rt, "abcd")}),
    );
    try nm_expect_prop_number(rt, writable, "writableLength", 4);
    try testing.expectEqual(true_value, try property(rt, writable, "writableNeedDrain"));
    try testing.expectEqual(
        false_value,
        try call_method(rt, writable, "write", &.{text(rt, "ef")}),
    );
    try nm_expect_prop_number(rt, writable, "writableLength", 6);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, write_impl));
    const pending = try nm_held_get(rt, write_impl, "pending");
    const first_callback = try node_shared.array_at(rt, pending, 0);
    _ = try nm_call(rt, first_callback, &.{});
    try nm_expect_prop_number(rt, writable, "writableLength", 2);
    try testing.expectEqual(@as(u64, 2), try call_count(rt, write_impl));
    try nm_expect_chunk(rt, try call_element(rt, write_impl, 1, 1), "ef");
    try nm_expect_text(rt, try call_element(rt, write_impl, 1, 2), "buffer");
    const second_callback = try node_shared.array_at(rt, pending, 1);
    _ = try nm_call(rt, second_callback, &.{});
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_drain));
    try nm_expect_prop_number(rt, writable, "writableLength", 0);
    try testing.expectEqual(false_value, try property(rt, writable, "writableNeedDrain"));
    const encoding_result = try call_method(
        rt,
        writable,
        "setDefaultEncoding",
        &.{text(rt, "hex")},
    );
    try testing.expectEqual(writable, encoding_result);
    _ = try call_method(rt, writable, "destroy", &.{});
    const writev_impl = nm_recorder(rt, "writev", "complete");
    try nm_set_callback(rt, writev_impl, 1, &.{});
    const cork_write = nm_recorder(rt, "write", "complete");
    try nm_set_callback(rt, cork_write, 2, &.{});
    const final_impl = nm_recorder(rt, "final", "complete");
    try nm_set_callback(rt, final_impl, 0, &.{});
    const corked = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{
            .{ .name = "write", .value = cork_write },
            .{ .name = "writev", .value = writev_impl },
            .{ .name = "final", .value = final_impl },
        }),
    });
    const shared = node_shared.make_array(rt);
    const on_finish = nm_labelled(rt, "finish", shared);
    _ = try call_method(rt, corked, "on", &.{ text(rt, "finish"), on_finish });
    _ = try call_method(rt, corked, "cork", &.{});
    _ = try call_method(rt, corked, "cork", &.{});
    try nm_expect_prop_number(rt, corked, "writableCorked", 2);
    _ = try call_method(rt, corked, "write", &.{text(rt, "a")});
    _ = try call_method(rt, corked, "write", &.{text(rt, "b")});
    _ = try call_method(rt, corked, "uncork", &.{});
    try nm_expect_prop_number(rt, corked, "writableCorked", 1);
    try testing.expectEqual(@as(u64, 0), try call_count(rt, writev_impl));
    _ = try call_method(rt, corked, "uncork", &.{});
    try nm_expect_prop_number(rt, corked, "writableCorked", 0);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, writev_impl));
    const chunks = try call_element(rt, writev_impl, 0, 1);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, chunks));
    const first_entry = try node_shared.array_at(rt, chunks, 0);
    try nm_expect_chunk(rt, try property(rt, first_entry, "chunk"), "a");
    try nm_expect_prop_text(rt, first_entry, "encoding", "buffer");
    const second_entry = try node_shared.array_at(rt, chunks, 1);
    try nm_expect_chunk(rt, try property(rt, second_entry, "chunk"), "b");
    const end_callback = nm_recorder(rt, "endCallback", "record");
    const end_result = try call_method(
        rt,
        corked,
        "end",
        &.{ text(rt, "c"), end_callback },
    );
    try testing.expectEqual(corked, end_result);
    try testing.expectEqual(true_value, try property(rt, corked, "writableEnded"));
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, final_impl));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, end_callback));
    try nm_expect_labels(rt, shared, "finish");
    try testing.expectEqual(true_value, try property(rt, corked, "writableFinished"));
    try testing.expectEqual(false_value, try property(rt, corked, "writable"));
    try testing.expectEqual(true_value, try property(rt, corked, "closed"));
    const late_write = nm_recorder(rt, "write", "complete");
    try nm_set_callback(rt, late_write, 2, &.{});
    const late = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = late_write }}),
    });
    const late_error = nm_recorder(rt, "onError", "record");
    const late_callback = nm_recorder(rt, "writeCallback", "record");
    _ = try call_method(rt, late, "on", &.{ text(rt, "error"), late_error });
    _ = try call_method(rt, late, "end", &.{text(rt, "x")});
    try testing.expectEqual(
        false_value,
        try call_method(rt, late, "write", &.{ text(rt, "y"), late_callback }),
    );
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, late_callback));
    const callback_error = try call_element(rt, late_callback, 0, 1);
    try nm_expect_prop_text(rt, callback_error, "code", "ERR_STREAM_WRITE_AFTER_END");
    try testing.expectEqual(@as(u64, 1), try call_count(rt, late_error));
    const event_error = try call_element(rt, late_error, 0, 1);
    try nm_expect_prop_text(rt, event_error, "code", "ERR_STREAM_WRITE_AFTER_END");
    const bad_write = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = late_write }}),
    });
    const bad_outcome = test_runtime.outcome_of(
        rt,
        call_method(rt, bad_write, "write", &.{number(123)}),
    );
    try nm_expect_thrown(rt, bad_outcome, "TypeError", "ERR_INVALID_ARG_TYPE");
    _ = try call_method(rt, bad_write, "destroy", &.{});
    try nm_drain(rt);
}

//
// Pipe returns the destination, emits pipe and unpipe on it, ends it when the
// source ends and stops carrying chunks after unpipe; a transform upper-cases
// and flushes a last chunk, a PassThrough carries object-mode values, and a
// duplex reads and writes on its two sides at once.
//
test "pipe, unpipe, transform, passthrough and duplex" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    const readable_class = try property(rt, stream, "Readable");
    const writable_class = try property(rt, stream, "Writable");
    const duplex_class = try property(rt, stream, "Duplex");
    const transform_class = try property(rt, stream, "Transform");
    const pass_class = try property(rt, stream, "PassThrough");
    const from = try property(rt, readable_class, "from");
    const source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{ text(rt, "a"), text(rt, "b") }),
    });
    const sink_write = nm_recorder(rt, "write", "complete");
    try nm_set_callback(rt, sink_write, 2, &.{});
    const sink = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = sink_write }}),
    });
    const shared = node_shared.make_array(rt);
    const on_pipe = nm_labelled(rt, "pipe", shared);
    const on_unpipe = nm_labelled(rt, "unpipe", shared);
    _ = try call_method(rt, sink, "on", &.{ text(rt, "pipe"), on_pipe });
    _ = try call_method(rt, sink, "on", &.{ text(rt, "unpipe"), on_unpipe });
    const pipe_result = try call_method(rt, source, "pipe", &.{sink});
    try testing.expectEqual(sink, pipe_result);
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 2), try call_count(rt, sink_write));
    try nm_expect_chunk(rt, try call_element(rt, sink_write, 0, 1), "a");
    try nm_expect_chunk(rt, try call_element(rt, sink_write, 1, 1), "b");
    try testing.expectEqual(true_value, try property(rt, sink, "writableFinished"));
    try nm_expect_labels(rt, shared, "pipe,unpipe");
    const pipe_event = try node_shared.array_at(rt, shared, 0);
    try testing.expectEqual(source, try node_shared.array_at(rt, pipe_event, 2));
    const read_impl = nm_recorder(rt, "read", "record");
    const unpiped_source = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const unpiped_sink = try nm_new(rt, pass_class, &.{make_options(rt, &.{})});
    _ = try call_method(rt, unpiped_source, "pipe", &.{unpiped_sink});
    const unpipe_result = try call_method(
        rt,
        unpiped_source,
        "unpipe",
        &.{unpiped_sink},
    );
    try testing.expectEqual(unpiped_source, unpipe_result);
    _ = try call_method(rt, unpiped_source, "push", &.{text(rt, "x")});
    try nm_drain(rt);
    try testing.expectEqual(
        null_value,
        try call_method(rt, unpiped_sink, "read", &.{}),
    );
    _ = try call_method(rt, unpiped_source, "destroy", &.{});
    _ = try call_method(rt, unpiped_sink, "destroy", &.{});
    const upper = try nm_new(rt, transform_class, &.{
        make_options(rt, &.{
            .{ .name = "transform", .value = nm_recorder(rt, "transform", "completeUpper") },
            .{ .name = "flush", .value = nm_recorder(rt, "flush", "complete") },
        }),
    });
    const upper_data = nm_recorder(rt, "onData", "record");
    _ = try call_method(rt, upper, "on", &.{ text(rt, "data"), upper_data });
    _ = try call_method(rt, upper, "end", &.{text(rt, "hi")});
    try nm_drain(rt);
    try nm_expect_data(rt, upper_data, "HI");
    const flushed = try nm_new(rt, transform_class, &.{
        make_options(rt, &.{
            .{ .name = "transform", .value = nm_recorder(rt, "transform", "completeUpper") },
            .{ .name = "flush", .value = nm_recorder(rt, "flush", "flushBang") },
        }),
    });
    const flushed_data = nm_recorder(rt, "onData", "record");
    _ = try call_method(rt, flushed, "on", &.{ text(rt, "data"), flushed_data });
    _ = try call_method(rt, flushed, "write", &.{text(rt, "hi")});
    _ = try call_method(rt, flushed, "end", &.{});
    try nm_drain(rt);
    try nm_expect_data(rt, flushed_data, "HI!");
    const object_pass = try nm_new(rt, pass_class, &.{
        make_options(rt, &.{.{ .name = "objectMode", .value = true_value }}),
    });
    const pass_data = nm_recorder(rt, "onData", "record");
    _ = try call_method(rt, object_pass, "on", &.{ text(rt, "data"), pass_data });
    const payload = make_options(rt, &.{.{ .name = "answer", .value = number(42) }});
    _ = try call_method(rt, object_pass, "write", &.{payload});
    _ = try call_method(rt, object_pass, "end", &.{});
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, pass_data));
    try testing.expectEqual(payload, try call_element(rt, pass_data, 0, 1));
    const duplex_read = nm_recorder(rt, "read", "readPush");
    try nm_set_items(rt, duplex_read, &.{text(rt, "from duplex")});
    const duplex_write = nm_recorder(rt, "write", "complete");
    try nm_set_callback(rt, duplex_write, 2, &.{});
    const duplex = try nm_new(rt, duplex_class, &.{
        make_options(rt, &.{
            .{ .name = "read", .value = duplex_read },
            .{ .name = "write", .value = duplex_write },
        }),
    });
    const duplex_data = nm_recorder(rt, "onData", "record");
    _ = try call_method(rt, duplex, "on", &.{ text(rt, "data"), duplex_data });
    _ = try call_method(rt, duplex, "end", &.{text(rt, "to duplex")});
    try nm_drain(rt);
    try nm_expect_data(rt, duplex_data, "from duplex");
    try testing.expectEqual(@as(u64, 1), try call_count(rt, duplex_write));
    try nm_expect_chunk(rt, try call_element(rt, duplex_write, 0, 1), "to duplex");
    try testing.expectEqual(true_value, try property(rt, duplex, "writableFinished"));
    try testing.expectEqual(true_value, try property(rt, duplex, "readableEnded"));
    try nm_drain(rt);
}

//
// Destroying with an error emits error then close and keeps the error in the
// errored property, destroying with no error emits close alone, a write or
// transform callback error destroys the stream, the destroy helper does the
// same from outside, autoDestroy false keeps an ended readable open, the state
// checks give node's values for streams and for values that are no stream, and
// on, once, off and emit follow the EventEmitter rules streams inherit.
//
test "destroy, error paths, state checks and events" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    const readable_class = try property(rt, stream, "Readable");
    const writable_class = try property(rt, stream, "Writable");
    const transform_class = try property(rt, stream, "Transform");
    const read_impl = nm_recorder(rt, "read", "record");
    const readable = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const shared = node_shared.make_array(rt);
    const on_error = nm_labelled(rt, "error", shared);
    const on_close = nm_labelled(rt, "close", shared);
    _ = try call_method(rt, readable, "on", &.{ text(rt, "error"), on_error });
    _ = try call_method(rt, readable, "on", &.{ text(rt, "close"), on_close });
    const failure = try nm_error(rt, "boom");
    const destroy_result = try call_method(rt, readable, "destroy", &.{failure});
    try testing.expectEqual(readable, destroy_result);
    try testing.expectEqual(true_value, try property(rt, readable, "destroyed"));
    try testing.expectEqual(failure, try property(rt, readable, "errored"));
    try testing.expectEqual(false_value, try property(rt, readable, "readable"));
    try nm_drain(rt);
    try nm_expect_labels(rt, shared, "error,close");
    const error_event = try node_shared.array_at(rt, shared, 0);
    try testing.expectEqual(failure, try node_shared.array_at(rt, error_event, 2));
    try testing.expectEqual(true_value, try property(rt, readable, "closed"));
    const checks = [_]struct { name: []const u8, expected: Value }{
        .{ .name = "isReadable", .expected = false_value },
        .{ .name = "isWritable", .expected = null_value },
        .{ .name = "isDestroyed", .expected = true_value },
        .{ .name = "isDisturbed", .expected = true_value },
        .{ .name = "isErrored", .expected = true_value },
    };
    for (checks) |check| {
        const check_fn = try property(rt, stream, check.name);
        try testing.expectEqual(check.expected, try nm_call(rt, check_fn, &.{readable}));
    }
    const plain = object.create_plain_object(rt);
    const non_stream = [_]struct { name: []const u8, expected: Value }{
        .{ .name = "isReadable", .expected = null_value },
        .{ .name = "isWritable", .expected = null_value },
        .{ .name = "isDestroyed", .expected = null_value },
        .{ .name = "isDisturbed", .expected = false_value },
        .{ .name = "isErrored", .expected = false_value },
    };
    for (non_stream) |check| {
        const check_fn = try property(rt, stream, check.name);
        try testing.expectEqual(check.expected, try nm_call(rt, check_fn, &.{plain}));
        try testing.expectEqual(
            check.expected,
            try nm_call(rt, check_fn, &.{null_value}),
        );
    }
    const fresh = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const is_readable = try property(rt, stream, "isReadable");
    const is_disturbed = try property(rt, stream, "isDisturbed");
    try testing.expectEqual(true_value, try nm_call(rt, is_readable, &.{fresh}));
    try testing.expectEqual(false_value, try nm_call(rt, is_disturbed, &.{fresh}));
    _ = try call_method(rt, fresh, "destroy", &.{});
    const write_impl = nm_recorder(rt, "write", "complete");
    const write_failure = try nm_error(rt, "write failed");
    try nm_set_callback(rt, write_impl, 2, &.{write_failure});
    const writable = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = write_impl }}),
    });
    const writable_error = nm_recorder(rt, "onError", "record");
    const write_callback = nm_recorder(rt, "writeCallback", "record");
    _ = try call_method(rt, writable, "on", &.{ text(rt, "error"), writable_error });
    _ = try call_method(rt, writable, "write", &.{ text(rt, "x"), write_callback });
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, write_callback));
    try testing.expectEqual(write_failure, try call_element(rt, write_callback, 0, 1));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, writable_error));
    try testing.expectEqual(write_failure, try call_element(rt, writable_error, 0, 1));
    try testing.expectEqual(true_value, try property(rt, writable, "destroyed"));
    try testing.expectEqual(write_failure, try property(rt, writable, "errored"));
    const transform_impl = nm_recorder(rt, "transform", "complete");
    const transform_failure = try nm_error(rt, "transform failed");
    try nm_set_callback(rt, transform_impl, 2, &.{transform_failure});
    const transform = try nm_new(rt, transform_class, &.{
        make_options(rt, &.{.{ .name = "transform", .value = transform_impl }}),
    });
    const transform_error = nm_recorder(rt, "onError", "record");
    _ = try call_method(rt, transform, "on", &.{ text(rt, "error"), transform_error });
    _ = try call_method(rt, transform, "write", &.{text(rt, "x")});
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, transform_error));
    try testing.expectEqual(true_value, try property(rt, transform, "destroyed"));
    const helper_target = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const helper_shared = node_shared.make_array(rt);
    const helper_error = nm_labelled(rt, "error", helper_shared);
    const helper_close = nm_labelled(rt, "close", helper_shared);
    _ = try call_method(rt, helper_target, "on", &.{ text(rt, "error"), helper_error });
    _ = try call_method(rt, helper_target, "on", &.{ text(rt, "close"), helper_close });
    const destroy_helper = try property(rt, stream, "destroy");
    const helper_failure = try nm_error(rt, "via helper");
    const helper_result = try nm_call(
        rt,
        destroy_helper,
        &.{ helper_target, helper_failure },
    );
    try testing.expectEqual(undefined_value, helper_result);
    try nm_drain(rt);
    try nm_expect_labels(rt, helper_shared, "error,close");
    const kept_open = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{
            .{ .name = "read", .value = read_impl },
            .{ .name = "autoDestroy", .value = false_value },
        }),
    });
    const kept_shared = node_shared.make_array(rt);
    const kept_data = nm_labelled(rt, "data", kept_shared);
    const kept_end = nm_labelled(rt, "end", kept_shared);
    const kept_close = nm_labelled(rt, "close", kept_shared);
    _ = try call_method(rt, kept_open, "on", &.{ text(rt, "data"), kept_data });
    _ = try call_method(rt, kept_open, "on", &.{ text(rt, "end"), kept_end });
    _ = try call_method(rt, kept_open, "on", &.{ text(rt, "close"), kept_close });
    _ = try call_method(rt, kept_open, "push", &.{text(rt, "x")});
    _ = try call_method(rt, kept_open, "push", &.{null_value});
    try nm_drain(rt);
    try nm_expect_labels(rt, kept_shared, "data,end");
    try testing.expectEqual(false_value, try property(rt, kept_open, "destroyed"));
    try testing.expectEqual(true_value, try property(rt, kept_open, "readableEnded"));
    _ = try call_method(rt, kept_open, "destroy", &.{});
    try nm_drain(rt);
    try nm_expect_labels(rt, kept_shared, "data,end,close");
    const emitter = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const ping = nm_recorder(rt, "ping", "record");
    const once_result = try call_method(rt, emitter, "once", &.{ text(rt, "ping"), ping });
    try testing.expectEqual(emitter, once_result);
    try nm_expect_number(
        try call_method(rt, emitter, "listenerCount", &.{text(rt, "ping")}),
        1,
    );
    try testing.expectEqual(
        true_value,
        try call_method(rt, emitter, "emit", &.{ text(rt, "ping"), number(7) }),
    );
    try nm_expect_number(try call_element(rt, ping, 0, 1), 7);
    try testing.expectEqual(
        false_value,
        try call_method(rt, emitter, "emit", &.{text(rt, "ping")}),
    );
    try testing.expectEqual(@as(u64, 1), try call_count(rt, ping));
    try nm_expect_number(
        try call_method(rt, emitter, "listenerCount", &.{text(rt, "ping")}),
        0,
    );
    const on_result = try call_method(rt, emitter, "on", &.{ text(rt, "pong"), ping });
    try testing.expectEqual(emitter, on_result);
    const off_result = try call_method(rt, emitter, "off", &.{ text(rt, "pong"), ping });
    try testing.expectEqual(emitter, off_result);
    try testing.expectEqual(
        false_value,
        try call_method(rt, emitter, "emit", &.{text(rt, "pong")}),
    );
    const unhandled = try nm_error(rt, "unhandled");
    const emit_outcome = test_runtime.outcome_of(
        rt,
        call_method(rt, emitter, "emit", &.{ text(rt, "error"), unhandled }),
    );
    switch (emit_outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| try testing.expectEqual(unhandled, thrown),
    }
    _ = try call_method(rt, emitter, "destroy", &.{});
    try nm_drain(rt);
}

//
// Pipeline carries chunks through a transform to a writable and calls back
// with no error, a source error reaches the pipeline callback and destroys the
// destination, the promises forms resolve and reject the same way, and
// finished calls back or settles when a stream ends, finishes or is destroyed
// with an error.
//
test "pipeline and finished, callback and promise forms" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    const readable_class = try property(rt, stream, "Readable");
    const writable_class = try property(rt, stream, "Writable");
    const transform_class = try property(rt, stream, "Transform");
    const from = try property(rt, readable_class, "from");
    const pipeline = try property(rt, stream, "pipeline");
    const finished = try property(rt, stream, "finished");
    const sink_write = nm_recorder(rt, "write", "complete");
    try nm_set_callback(rt, sink_write, 2, &.{});
    const sink = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = sink_write }}),
    });
    const upper = try nm_new(rt, transform_class, &.{
        make_options(rt, &.{
            .{ .name = "transform", .value = nm_recorder(rt, "transform", "completeUpper") },
        }),
    });
    const source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{ text(rt, "a"), text(rt, "b"), text(rt, "c") }),
    });
    const pipeline_callback = nm_recorder(rt, "pipelineCallback", "record");
    const pipeline_result = try nm_call(
        rt,
        pipeline,
        &.{ source, upper, sink, pipeline_callback },
    );
    try testing.expectEqual(sink, pipeline_result);
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 3), try call_count(rt, sink_write));
    try nm_expect_chunk(rt, try call_element(rt, sink_write, 0, 1), "A");
    try nm_expect_chunk(rt, try call_element(rt, sink_write, 2, 1), "C");
    try testing.expectEqual(@as(u64, 1), try call_count(rt, pipeline_callback));
    try testing.expectEqual(
        undefined_value,
        try call_element(rt, pipeline_callback, 0, 1),
    );
    const failing_read = nm_recorder(rt, "read", "throwHeld");
    const source_failure = try nm_error(rt, "source failed");
    nm_held_set(rt, failing_read, "errorValue", source_failure);
    const failing_source = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = failing_read }}),
    });
    const failing_sink_write = nm_recorder(rt, "write", "complete");
    try nm_set_callback(rt, failing_sink_write, 2, &.{});
    const failing_sink = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = failing_sink_write }}),
    });
    const failing_callback = nm_recorder(rt, "pipelineCallback", "record");
    _ = try nm_call(
        rt,
        pipeline,
        &.{ failing_source, failing_sink, failing_callback },
    );
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, failing_callback));
    const pipeline_error = try call_element(rt, failing_callback, 0, 1);
    try nm_expect_prop_text(rt, pipeline_error, "message", "source failed");
    try testing.expectEqual(true_value, try property(rt, failing_sink, "destroyed"));
    const promises = modules.export_of("node:stream/promises", "default");
    const pipeline_promise = try property(rt, promises, "pipeline");
    const finished_promise = try property(rt, promises, "finished");
    const promise_sink_write = nm_recorder(rt, "write", "complete");
    try nm_set_callback(rt, promise_sink_write, 2, &.{});
    const promise_sink = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = promise_sink_write }}),
    });
    const promise_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{ text(rt, "x"), text(rt, "y") }),
    });
    const promise_seen = nm_recorder(rt, "seen", "record");
    const promise_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try nm_call(rt, pipeline_promise, &.{ promise_source, promise_sink }),
        promise_seen,
        promise_failed,
    );
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, promise_seen));
    try testing.expectEqual(@as(u64, 0), try call_count(rt, promise_failed));
    try testing.expectEqual(@as(u64, 2), try call_count(rt, promise_sink_write));
    const finished_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{text(rt, "x")}),
    });
    const finished_callback = nm_recorder(rt, "finishedCallback", "record");
    const finished_result = try nm_call(
        rt,
        finished,
        &.{ finished_source, finished_callback },
    );
    try testing.expect(node_shared.is_function_value(rt, finished_result));
    _ = try call_method(rt, finished_source, "resume", &.{});
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, finished_callback));
    try testing.expectEqual(
        undefined_value,
        try call_element(rt, finished_callback, 0, 1),
    );
    const finished_writable_write = nm_recorder(rt, "write", "complete");
    try nm_set_callback(rt, finished_writable_write, 2, &.{});
    const finished_writable = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = finished_writable_write }}),
    });
    const writable_callback = nm_recorder(rt, "finishedCallback", "record");
    _ = try nm_call(rt, finished, &.{ finished_writable, writable_callback });
    _ = try call_method(rt, finished_writable, "end", &.{text(rt, "done")});
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, writable_callback));
    try testing.expectEqual(
        undefined_value,
        try call_element(rt, writable_callback, 0, 1),
    );
    const read_impl = nm_recorder(rt, "read", "record");
    const doomed = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const doomed_seen = nm_recorder(rt, "seen", "record");
    const doomed_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try nm_call(rt, finished_promise, &.{doomed}),
        doomed_seen,
        doomed_failed,
    );
    const doomed_error = try nm_error(rt, "gone");
    const doomed_listener = nm_recorder(rt, "onError", "record");
    _ = try call_method(rt, doomed, "on", &.{ text(rt, "error"), doomed_listener });
    _ = try call_method(rt, doomed, "destroy", &.{doomed_error});
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 0), try call_count(rt, doomed_seen));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, doomed_failed));
    try testing.expectEqual(doomed_error, try call_element(rt, doomed_failed, 0, 1));
    const bad_pipeline = test_runtime.outcome_of(rt, nm_call(rt, pipeline, &.{}));
    try nm_expect_thrown(rt, bad_pipeline, "TypeError", "ERR_INVALID_ARG_TYPE");
    const bad_finished = test_runtime.outcome_of(
        rt,
        nm_call(rt, finished, &.{ number(123), finished_callback }),
    );
    try nm_expect_thrown(rt, bad_finished, "TypeError", "ERR_INVALID_ARG_TYPE");
    try nm_drain(rt);
}

//
// Compose joins transforms into one duplex that carries a value through both,
// duplexPair carries writes and the end to the other side in both directions
// and honours object-mode options, and addAbortSignal destroys a stream with
// the abort error when the signal fires or has fired already, as the signal
// option of a constructor does.
//
test "compose, duplexPair and addAbortSignal" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    const readable_class = try property(rt, stream, "Readable");
    const duplex_class = try property(rt, stream, "Duplex");
    const transform_class = try property(rt, stream, "Transform");
    const compose = try property(rt, stream, "compose");
    const double_transform = try nm_new(rt, transform_class, &.{
        make_options(rt, &.{
            .{ .name = "objectMode", .value = true_value },
            .{ .name = "transform", .value = nm_recorder(rt, "transform", "completeDouble") },
        }),
    });
    const increment_transform = try nm_new(rt, transform_class, &.{
        make_options(rt, &.{
            .{ .name = "objectMode", .value = true_value },
            .{
                .name = "transform",
                .value = nm_recorder(rt, "transform", "completeIncrement"),
            },
        }),
    });
    const composed = try nm_call(
        rt,
        compose,
        &.{ double_transform, increment_transform },
    );
    try testing.expect(try operators.instance_of(rt, composed, duplex_class));
    try testing.expectEqual(true_value, try property(rt, composed, "readableObjectMode"));
    try testing.expectEqual(true_value, try property(rt, composed, "writableObjectMode"));
    const composed_data = nm_recorder(rt, "onData", "record");
    _ = try call_method(rt, composed, "on", &.{ text(rt, "data"), composed_data });
    _ = try call_method(rt, composed, "end", &.{number(10)});
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, composed_data));
    try nm_expect_number(try call_element(rt, composed_data, 0, 1), 21);
    const bad_compose = test_runtime.outcome_of(rt, nm_call(rt, compose, &.{}));
    try nm_expect_thrown(rt, bad_compose, "TypeError", "ERR_MISSING_ARGS");
    const duplex_pair = try property(rt, stream, "duplexPair");
    const pair = try nm_call(rt, duplex_pair, &.{});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, pair));
    const first_side = try node_shared.array_at(rt, pair, 0);
    const second_side = try node_shared.array_at(rt, pair, 1);
    try testing.expect(try operators.instance_of(rt, first_side, duplex_class));
    try testing.expect(try operators.instance_of(rt, second_side, duplex_class));
    const second_shared = node_shared.make_array(rt);
    const second_data = nm_labelled(rt, "data", second_shared);
    const second_end = nm_labelled(rt, "end", second_shared);
    _ = try call_method(rt, second_side, "on", &.{ text(rt, "data"), second_data });
    _ = try call_method(rt, second_side, "on", &.{ text(rt, "end"), second_end });
    const first_data = nm_recorder(rt, "onData", "record");
    _ = try call_method(rt, first_side, "on", &.{ text(rt, "data"), first_data });
    _ = try call_method(rt, second_side, "write", &.{text(rt, "back")});
    _ = try call_method(rt, first_side, "end", &.{text(rt, "across")});
    try nm_drain(rt);
    try nm_expect_labels(rt, second_shared, "data,end");
    const across_event = try node_shared.array_at(rt, second_shared, 0);
    try nm_expect_chunk(rt, try node_shared.array_at(rt, across_event, 2), "across");
    try nm_expect_data(rt, first_data, "back");
    try testing.expectEqual(true_value, try property(rt, first_side, "writableFinished"));
    _ = try call_method(rt, second_side, "destroy", &.{});
    const object_pair = try nm_call(rt, duplex_pair, &.{
        make_options(rt, &.{
            .{ .name = "readableObjectMode", .value = true_value },
            .{ .name = "writableObjectMode", .value = true_value },
        }),
    });
    const object_first = try node_shared.array_at(rt, object_pair, 0);
    const object_second = try node_shared.array_at(rt, object_pair, 1);
    try testing.expectEqual(true_value, try property(rt, object_first, "readableObjectMode"));
    try testing.expectEqual(true_value, try property(rt, object_first, "writableObjectMode"));
    const object_data = nm_recorder(rt, "onData", "record");
    _ = try call_method(rt, object_second, "on", &.{ text(rt, "data"), object_data });
    _ = try call_method(rt, object_first, "write", &.{number(42)});
    try nm_drain(rt);
    try nm_expect_number(try call_element(rt, object_data, 0, 1), 42);
    _ = try call_method(rt, object_first, "destroy", &.{});
    _ = try call_method(rt, object_second, "destroy", &.{});
    const add_abort_signal = try property(rt, stream, "addAbortSignal");
    const controller_class = try node_shared.read_global(rt, "AbortController");
    const controller = try nm_new(rt, controller_class, &.{});
    const signal = try property(rt, controller, "signal");
    const read_impl = nm_recorder(rt, "read", "record");
    const guarded = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const guarded_shared = node_shared.make_array(rt);
    const guarded_error = nm_labelled(rt, "error", guarded_shared);
    const guarded_close = nm_labelled(rt, "close", guarded_shared);
    _ = try call_method(rt, guarded, "on", &.{ text(rt, "error"), guarded_error });
    _ = try call_method(rt, guarded, "on", &.{ text(rt, "close"), guarded_close });
    const guarded_result = try nm_call(rt, add_abort_signal, &.{ signal, guarded });
    try testing.expectEqual(guarded, guarded_result);
    _ = try call_method(rt, controller, "abort", &.{});
    try nm_drain(rt);
    try nm_expect_labels(rt, guarded_shared, "error,close");
    const abort_event = try node_shared.array_at(rt, guarded_shared, 0);
    const abort_error = try node_shared.array_at(rt, abort_event, 2);
    try nm_expect_prop_text(rt, abort_error, "name", "AbortError");
    try nm_expect_prop_text(rt, abort_error, "code", "ABORT_ERR");
    try testing.expectEqual(true_value, try property(rt, guarded, "destroyed"));
    const early_controller = try nm_new(rt, controller_class, &.{});
    _ = try call_method(rt, early_controller, "abort", &.{});
    const early_signal = try property(rt, early_controller, "signal");
    const early = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{.{ .name = "read", .value = read_impl }}),
    });
    const early_error = nm_recorder(rt, "onError", "record");
    _ = try call_method(rt, early, "on", &.{ text(rt, "error"), early_error });
    _ = try nm_call(rt, add_abort_signal, &.{ early_signal, early });
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, early_error));
    const early_value = try call_element(rt, early_error, 0, 1);
    try nm_expect_prop_text(rt, early_value, "name", "AbortError");
    try testing.expectEqual(true_value, try property(rt, early, "destroyed"));
    const option_controller = try nm_new(rt, controller_class, &.{});
    const option_signal = try property(rt, option_controller, "signal");
    const option_guarded = try nm_new(rt, readable_class, &.{
        make_options(rt, &.{
            .{ .name = "read", .value = read_impl },
            .{ .name = "signal", .value = option_signal },
        }),
    });
    const option_error = nm_recorder(rt, "onError", "record");
    _ = try call_method(rt, option_guarded, "on", &.{ text(rt, "error"), option_error });
    _ = try call_method(rt, option_controller, "abort", &.{});
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, option_error));
    try testing.expectEqual(true_value, try property(rt, option_guarded, "destroyed"));
    const bad_signal = test_runtime.outcome_of(
        rt,
        nm_call(rt, add_abort_signal, &.{ number(123), early }),
    );
    try nm_expect_thrown(rt, bad_signal, "TypeError", "ERR_INVALID_ARG_TYPE");
    try nm_drain(rt);
}

//
// The consumers read a node readable or a web readable to text, json, a
// Buffer, an ArrayBuffer, bytes or a Blob, bad json rejects with a SyntaxError
// and a value that is no stream rejects with a TypeError.
//
test "stream consumers" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    const readable_class = try property(rt, stream, "Readable");
    const from = try property(rt, readable_class, "from");
    const consumers = modules.export_of("node:stream/consumers", "default");
    const text_fn = try property(rt, consumers, "text");
    const json_fn = try property(rt, consumers, "json");
    const buffer_fn = try property(rt, consumers, "buffer");
    const array_buffer_fn = try property(rt, consumers, "arrayBuffer");
    const bytes_fn = try property(rt, consumers, "bytes");
    const blob_fn = try property(rt, consumers, "blob");
    const text_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{ text(rt, "he"), text(rt, "llo") }),
    });
    const text_seen = nm_recorder(rt, "seen", "record");
    const text_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(rt, try nm_call(rt, text_fn, &.{text_source}), text_seen, text_failed);
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 0), try call_count(rt, text_failed));
    try nm_expect_text(rt, try call_element(rt, text_seen, 0, 1), "hello");
    const json_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{ text(rt, "{\"a\":"), text(rt, "1}") }),
    });
    const json_seen = nm_recorder(rt, "seen", "record");
    const json_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(rt, try nm_call(rt, json_fn, &.{json_source}), json_seen, json_failed);
    try nm_drain(rt);
    const parsed = try call_element(rt, json_seen, 0, 1);
    try nm_expect_prop_number(rt, parsed, "a", 1);
    const buffer_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{ text(rt, "ab"), text(rt, "cd") }),
    });
    const buffer_seen = nm_recorder(rt, "seen", "record");
    const buffer_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try nm_call(rt, buffer_fn, &.{buffer_source}),
        buffer_seen,
        buffer_failed,
    );
    try nm_drain(rt);
    const buffer_value = try call_element(rt, buffer_seen, 0, 1);
    try nm_expect_chunk(rt, buffer_value, "abcd");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const is_buffer = try property(rt, buffer_class, "isBuffer");
    try testing.expectEqual(true_value, try nm_call(rt, is_buffer, &.{buffer_value}));
    try nm_expect_prop_number(rt, buffer_value, "byteLength", 4);
    const array_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{text(rt, "abc")}),
    });
    const array_seen = nm_recorder(rt, "seen", "record");
    const array_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try nm_call(rt, array_buffer_fn, &.{array_source}),
        array_seen,
        array_failed,
    );
    try nm_drain(rt);
    const array_value = try call_element(rt, array_seen, 0, 1);
    try nm_expect_prop_number(rt, array_value, "byteLength", 3);
    const bytes_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{text(rt, "ab")}),
    });
    const bytes_seen = nm_recorder(rt, "seen", "record");
    const bytes_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(rt, try nm_call(rt, bytes_fn, &.{bytes_source}), bytes_seen, bytes_failed);
    try nm_drain(rt);
    const bytes_value = try call_element(rt, bytes_seen, 0, 1);
    try nm_expect_prop_number(rt, bytes_value, "byteLength", 2);
    try nm_expect_number(try node_shared.array_at(rt, bytes_value, 0), 97);
    try nm_expect_number(try node_shared.array_at(rt, bytes_value, 1), 98);
    const blob_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{text(rt, "hi")}),
    });
    const blob_seen = nm_recorder(rt, "seen", "record");
    const blob_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(rt, try nm_call(rt, blob_fn, &.{blob_source}), blob_seen, blob_failed);
    try nm_drain(rt);
    const blob_value = try call_element(rt, blob_seen, 0, 1);
    try nm_expect_prop_number(rt, blob_value, "size", 2);
    try nm_expect_prop_text(rt, blob_value, "type", "");
    const blob_text_seen = nm_recorder(rt, "seen", "record");
    const blob_text_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try call_method(rt, blob_value, "text", &.{}),
        blob_text_seen,
        blob_text_failed,
    );
    try nm_drain(rt);
    try nm_expect_text(rt, try call_element(rt, blob_text_seen, 0, 1), "hi");
    const web = modules.export_of("node:stream/web", "default");
    const web_readable_class = try property(rt, web, "ReadableStream");
    const web_start = nm_recorder(rt, "start", "enqueueAll");
    const encoder_class = try node_shared.read_global(rt, "TextEncoder");
    const encoder = try nm_new(rt, encoder_class, &.{});
    const encoded = try call_method(rt, encoder, "encode", &.{text(rt, "consumed")});
    try nm_set_items(rt, web_start, &.{encoded});
    const web_source = try nm_new(rt, web_readable_class, &.{
        make_options(rt, &.{.{ .name = "start", .value = web_start }}),
    });
    const web_seen = nm_recorder(rt, "seen", "record");
    const web_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(rt, try nm_call(rt, text_fn, &.{web_source}), web_seen, web_failed);
    try nm_drain(rt);
    try nm_expect_text(rt, try call_element(rt, web_seen, 0, 1), "consumed");
    const bad_json_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{text(rt, "nope")}),
    });
    const bad_json_seen = nm_recorder(rt, "seen", "record");
    const bad_json_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try nm_call(rt, json_fn, &.{bad_json_source}),
        bad_json_seen,
        bad_json_failed,
    );
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 0), try call_count(rt, bad_json_seen));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, bad_json_failed));
    const syntax_error = try call_element(rt, bad_json_failed, 0, 1);
    try nm_expect_prop_text(rt, syntax_error, "name", "SyntaxError");
    const bad_seen = nm_recorder(rt, "seen", "record");
    const bad_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(rt, try nm_call(rt, text_fn, &.{number(123)}), bad_seen, bad_failed);
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 0), try call_count(rt, bad_seen));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, bad_failed));
    const type_error = try call_element(rt, bad_failed, 0, 1);
    try nm_expect_prop_text(rt, type_error, "name", "TypeError");
}

//
// Readable.fromWeb and Writable.fromWeb wrap web streams as node streams,
// Readable.toWeb and Writable.toWeb wrap node streams as web streams, and
// Duplex.fromWeb and Duplex.toWeb carry both sides across.
//
test "node and web stream conversion" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const stream = modules.export_of("node:stream", "default");
    const readable_class = try property(rt, stream, "Readable");
    const writable_class = try property(rt, stream, "Writable");
    const duplex_class = try property(rt, stream, "Duplex");
    const web = modules.export_of("node:stream/web", "default");
    const web_readable_class = try property(rt, web, "ReadableStream");
    const web_writable_class = try property(rt, web, "WritableStream");
    const encoder_class = try node_shared.read_global(rt, "TextEncoder");
    const encoder = try nm_new(rt, encoder_class, &.{});
    const from_web = try property(rt, readable_class, "fromWeb");
    const web_start = nm_recorder(rt, "start", "enqueueAll");
    const first_bytes = try call_method(rt, encoder, "encode", &.{text(rt, "from ")});
    const second_bytes = try call_method(rt, encoder, "encode", &.{text(rt, "web")});
    try nm_set_items(rt, web_start, &.{ first_bytes, second_bytes });
    const web_source = try nm_new(rt, web_readable_class, &.{
        make_options(rt, &.{.{ .name = "start", .value = web_start }}),
    });
    const node_readable = try nm_call(rt, from_web, &.{web_source});
    try testing.expect(try operators.instance_of(rt, node_readable, readable_class));
    const node_data = nm_recorder(rt, "onData", "record");
    _ = try call_method(rt, node_readable, "on", &.{ text(rt, "data"), node_data });
    try nm_drain(rt);
    try nm_expect_data(rt, node_data, "from web");
    const to_web = try property(rt, readable_class, "toWeb");
    const from = try property(rt, readable_class, "from");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const buffer_from_fn = try property(rt, buffer_class, "from");
    const node_source = try nm_call(rt, from, &.{
        try nm_array(rt, &.{try nm_call(rt, buffer_from_fn, &.{text(rt, "to web")})}),
    });
    const web_readable = try nm_call(rt, to_web, &.{node_source});
    try testing.expect(try operators.instance_of(rt, web_readable, web_readable_class));
    const reader = try call_method(rt, web_readable, "getReader", &.{});
    const read_seen = nm_recorder(rt, "seen", "record");
    const read_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(rt, try call_method(rt, reader, "read", &.{}), read_seen, read_failed);
    try nm_drain(rt);
    const read_result = try call_element(rt, read_seen, 0, 1);
    try testing.expectEqual(false_value, try property(rt, read_result, "done"));
    const read_value = try property(rt, read_result, "value");
    const decoder_class = try node_shared.read_global(rt, "TextDecoder");
    const decoder = try nm_new(rt, decoder_class, &.{});
    const decoded = try call_method(rt, decoder, "decode", &.{read_value});
    try nm_expect_text(rt, decoded, "to web");
    const done_seen = nm_recorder(rt, "seen", "record");
    const done_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(rt, try call_method(rt, reader, "read", &.{}), done_seen, done_failed);
    try nm_drain(rt);
    const done_result = try call_element(rt, done_seen, 0, 1);
    try testing.expectEqual(true_value, try property(rt, done_result, "done"));
    _ = try call_method(rt, reader, "releaseLock", &.{});
    const writable_from_web = try property(rt, writable_class, "fromWeb");
    const sink_write = nm_recorder(rt, "write", "record");
    const web_sink = try nm_new(rt, web_writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = sink_write }}),
    });
    const node_writable = try nm_call(rt, writable_from_web, &.{web_sink});
    try testing.expect(try operators.instance_of(rt, node_writable, writable_class));
    const finish_seen = nm_recorder(rt, "onFinish", "record");
    _ = try call_method(rt, node_writable, "on", &.{ text(rt, "finish"), finish_seen });
    _ = try call_method(rt, node_writable, "end", &.{text(rt, "written")});
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, finish_seen));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, sink_write));
    const sink_chunk = try call_element(rt, sink_write, 0, 1);
    const sink_text = try call_method(rt, decoder, "decode", &.{sink_chunk});
    try nm_expect_text(rt, sink_text, "written");
    const writable_to_web = try property(rt, writable_class, "toWeb");
    const node_sink_write = nm_recorder(rt, "write", "complete");
    try nm_set_callback(rt, node_sink_write, 2, &.{});
    const node_sink = try nm_new(rt, writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = node_sink_write }}),
    });
    const web_writable = try nm_call(rt, writable_to_web, &.{node_sink});
    try testing.expect(try operators.instance_of(rt, web_writable, web_writable_class));
    const writer = try call_method(rt, web_writable, "getWriter", &.{});
    const sink_bytes = try call_method(rt, encoder, "encode", &.{text(rt, "sink")});
    const write_seen = nm_recorder(rt, "seen", "record");
    const write_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try call_method(rt, writer, "write", &.{sink_bytes}),
        write_seen,
        write_failed,
    );
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, write_seen));
    const close_seen = nm_recorder(rt, "seen", "record");
    const close_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(rt, try call_method(rt, writer, "close", &.{}), close_seen, close_failed);
    try nm_drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, close_seen));
    try testing.expectEqual(@as(u64, 1), try call_count(rt, node_sink_write));
    try nm_expect_chunk(rt, try call_element(rt, node_sink_write, 0, 1), "sink");
    _ = try call_method(rt, writer, "releaseLock", &.{});
    const duplex_from_web = try property(rt, duplex_class, "fromWeb");
    const duplex_start = nm_recorder(rt, "start", "enqueueAll");
    const duplex_bytes = try call_method(
        rt,
        encoder,
        "encode",
        &.{text(rt, "duplex read")},
    );
    try nm_set_items(rt, duplex_start, &.{duplex_bytes});
    const duplex_web_readable = try nm_new(rt, web_readable_class, &.{
        make_options(rt, &.{.{ .name = "start", .value = duplex_start }}),
    });
    const duplex_sink_write = nm_recorder(rt, "write", "record");
    const duplex_web_writable = try nm_new(rt, web_writable_class, &.{
        make_options(rt, &.{.{ .name = "write", .value = duplex_sink_write }}),
    });
    const duplex_options = make_options(rt, &.{
        .{ .name = "readable", .value = duplex_web_readable },
        .{ .name = "writable", .value = duplex_web_writable },
    });
    const duplex = try nm_call(rt, duplex_from_web, &.{duplex_options});
    try testing.expect(try operators.instance_of(rt, duplex, duplex_class));
    const duplex_data = nm_recorder(rt, "onData", "record");
    _ = try call_method(rt, duplex, "on", &.{ text(rt, "data"), duplex_data });
    _ = try call_method(rt, duplex, "write", &.{text(rt, "duplex data")});
    try nm_drain(rt);
    try nm_expect_data(rt, duplex_data, "duplex read");
    try testing.expectEqual(@as(u64, 1), try call_count(rt, duplex_sink_write));
    const duplex_chunk = try call_element(rt, duplex_sink_write, 0, 1);
    const duplex_text = try call_method(rt, decoder, "decode", &.{duplex_chunk});
    try nm_expect_text(rt, duplex_text, "duplex data");
    _ = try call_method(rt, duplex, "destroy", &.{});
    const duplex_to_web = try property(rt, duplex_class, "toWeb");
    const pass_class = try property(rt, stream, "PassThrough");
    const pass = try nm_new(rt, pass_class, &.{make_options(rt, &.{})});
    const web_pair = try nm_call(rt, duplex_to_web, &.{pass});
    const pair_readable = try property(rt, web_pair, "readable");
    const pair_writable = try property(rt, web_pair, "writable");
    try testing.expect(try operators.instance_of(rt, pair_readable, web_readable_class));
    try testing.expect(try operators.instance_of(rt, pair_writable, web_writable_class));
    const pair_writer = try call_method(rt, pair_writable, "getWriter", &.{});
    const pair_reader = try call_method(rt, pair_readable, "getReader", &.{});
    const through_bytes = try call_method(rt, encoder, "encode", &.{text(rt, "through")});
    const pair_write_seen = nm_recorder(rt, "seen", "record");
    const pair_write_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try call_method(rt, pair_writer, "write", &.{through_bytes}),
        pair_write_seen,
        pair_write_failed,
    );
    const pair_read_seen = nm_recorder(rt, "seen", "record");
    const pair_read_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try call_method(rt, pair_reader, "read", &.{}),
        pair_read_seen,
        pair_read_failed,
    );
    try nm_drain(rt);
    const pair_result = try call_element(rt, pair_read_seen, 0, 1);
    const pair_value = try property(rt, pair_result, "value");
    const pair_text = try call_method(rt, decoder, "decode", &.{pair_value});
    try nm_expect_text(rt, pair_text, "through");
    const pair_close_seen = nm_recorder(rt, "seen", "record");
    const pair_close_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try call_method(rt, pair_writer, "close", &.{}),
        pair_close_seen,
        pair_close_failed,
    );
    const pair_done_seen = nm_recorder(rt, "seen", "record");
    const pair_done_failed = nm_recorder(rt, "failed", "record");
    try nm_watch(
        rt,
        try call_method(rt, pair_reader, "read", &.{}),
        pair_done_seen,
        pair_done_failed,
    );
    try nm_drain(rt);
    const pair_done = try call_element(rt, pair_done_seen, 0, 1);
    try testing.expectEqual(true_value, try property(rt, pair_done, "done"));
    _ = try call_method(rt, pair_reader, "releaseLock", &.{});
    _ = try call_method(rt, pair_writer, "releaseLock", &.{});
    try nm_drain(rt);
}
