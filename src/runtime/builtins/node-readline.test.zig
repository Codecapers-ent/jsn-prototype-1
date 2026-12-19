//
// Tests node-readline.zig: the readline and promises objects' properties,
// function names, lengths and descriptors, line reading over a stream the
// tests make, question and prompt, terminal editing and history, the
// keypress decoder, the cursor functions and the Readline class, against a
// full runtime. The streams, EventEmitter, StringDecoder and Writable the
// module reads from its dependencies are made here, recording what the
// module calls on them, as node-os.test.zig makes its Buffer.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_abort = @import("node-abort.zig");
const node_errors = @import("node-errors.zig");
const node_event_target = @import("node-event-target.zig");
const node_readline = @import("node-readline.zig");
const node_shared = @import("node-shared.zig");
const node_tty = @import("node-tty.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test when reading it
// throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns a string value for Latin-1 text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `value` is the number `expected`.
//
fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Returns the own enumerable string keys of `target` in Object.keys order, as
// an array value.
//
fn keys_of(rt: *Runtime, target: Value) !Value {
    const object_global = try node_shared.read_global(rt, "Object");
    return node_shared.call_method(rt, object_global, "keys", &.{target});
}

//
// Checks that the own enumerable string keys of `target`, in Object.keys
// order, are `expected`.
//
fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const keys = try keys_of(rt, target);
    try testing.expectEqual(@as(u64, expected.len), array.length_of(keys));
    for (expected, 0..) |name, index| {
        const key = try object.get_property(rt, keys, object.index_key(@intCast(index)));
        try expect_text(rt, key, name);
    }
}

//
// Checks a function's name and length.
//
fn expect_name_length(rt: *Runtime, target: Value, name: []const u8, length: f64) !void {
    try expect_text(rt, try property(rt, target, "name"), name);
    try expect_number(try property(rt, target, "length"), length);
}

//
// Checks an array of strings holds `expected` in order.
//
fn expect_texts(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    try testing.expectEqual(@as(u64, expected.len), array.length_of(target));
    for (expected, 0..) |held, index| {
        const entry = try object.get_property(rt, target, object.index_key(@intCast(index)));
        try expect_text(rt, entry, held);
    }
}


//
// Returns the error a throwing call left pending, clearing it.
//
fn take_thrown(rt: *Runtime) Value {
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    return thrown;
}

//
// Checks the pending error holds `code`.
//
fn expect_thrown_code(rt: *Runtime, code: []const u8) !void {
    try expect_text(rt, try property(rt, take_thrown(rt), "code"), code);
}

//
// Returns the entry at `index` of an array value.
//
fn entry_at(rt: *Runtime, list: Value, index: u64) !Value {
    return node_shared.array_at(rt, list, index);
}

//
// Makes a process global for the tests: nextTick queues in the state,
// emitWarning records there, env is an empty object, and platform, pid and
// kill stand for the values the module reads.
//
fn install_process(rt: *Runtime, state: Value) Value {
    node_shared.state_set(rt, state, "tickQueue", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "callbackArgs", node_shared.make_array(rt));
    const process = object.create_plain_object(rt);
    const tick = node_shared.make_plain_function(rt, next_tick_body, "nextTick", 1, state);
    node_shared.define_data(rt, process, "nextTick", tick, 7);
    const env = object.create_plain_object(rt);
    node_shared.define_data(rt, process, "env", env, 7);
    node_shared.define_data(rt, process, "platform", text(rt, "linux"), 7);
    node_shared.define_data(rt, process, "pid", value_module.from_number(123), 7);
    node_shared.define_global(rt, "process", process, false);
    return process;
}

//
// process.nextTick for the tests: queues the callback and argument.
//
fn next_tick_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const queue = try node_shared.state_get(rt, state, "tickQueue");
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, define.argument(call, 0));
    _ = try node_shared.array_push(rt, entry, define.argument(call, 1));
    _ = try node_shared.array_push(rt, queue, entry);
    return undefined_value;
}

//
// Runs queued tick turns.
//
fn drain_ticks(rt: *Runtime, state: Value) !void {
    const queue = try node_shared.state_get(rt, state, "tickQueue");
    var rounds: u64 = 0;
    while (try node_shared.array_length(rt, queue) > 0 and rounds < 1000) : (rounds += 1) {
        const entry = try node_shared.array_at(rt, queue, 0);
        _ = try node_shared.array_remove_at(rt, queue, 0);
        const callback = try node_shared.array_at(rt, entry, 0);
        const argument = try node_shared.array_at(rt, entry, 1);
        _ = try function.call(rt, callback, undefined_value, &.{argument});
    }
}

//
// Makes the shared state the module's functions hold, with the real error
// constructors and validators from node:internal/errors and an EventEmitter,
// Buffer, StringDecoder and Writable the tests make.
//
fn make_state(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const errors_state = try node_errors.create_errors(rt);
    const names = [_][]const u8{
        "AbortError",
        "ERR_INVALID_ARG_TYPE",
        "ERR_INVALID_ARG_VALUE",
        "ERR_INVALID_THIS",
        "ERR_OUT_OF_RANGE",
        "validateAbortSignal",
    };
    for (names) |name| {
        const value = try node_shared.state_get(rt, errors_state, name);
        node_shared.state_set(rt, state, name, value);
    }
    node_shared.state_set(rt, state, "EventEmitter", make_event_emitter(rt, state));
    node_shared.state_set(rt, state, "Buffer", object.create_plain_object(rt));
    node_shared.state_set(rt, state, "StringDecoder", make_string_decoder(rt, state));
    node_shared.state_set(rt, state, "Writable", make_writable(rt, state));
    const holders = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "holders", holders);
    const keypress_states = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "keypressStates", keypress_states);
    return state;
}

//
// Makes an EventEmitter class for the tests: its constructor gives an object
// with _events, _eventsCount and _maxListeners and on, once, emit,
// listenerCount and removeListener methods over a listener table.
//
fn make_event_emitter(rt: *Runtime, state: Value) Value {
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        emitter_constructor_body,
        "EventEmitter",
        0,
        prototype,
        0,
        state,
    );
    const methods = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "on", .body = emitter_on_body, .length = 2 },
        .{ .name = "addListener", .body = emitter_on_body, .length = 2 },
        .{ .name = "once", .body = emitter_once_body, .length = 2 },
        .{ .name = "emit", .body = emitter_emit_body, .length = 1 },
        .{ .name = "listenerCount", .body = emitter_count_body, .length = 1 },
        .{ .name = "removeListener", .body = emitter_remove_body, .length = 2 },
        .{ .name = "off", .body = emitter_remove_body, .length = 2 },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(
            rt,
            prototype,
            method.name,
            method.body,
            method.length,
            state,
            false,
        );
    }
    return constructor;
}

//
// The EventEmitter constructor for the tests: defines the emitter properties
// on its receiver, or on a new object where it has no receiver object.
//
fn emitter_constructor_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    var made = call.this;
    if (!value_module.is_object(made)) {
        made = object.create_plain_object(rt);
    }
    const data = property_table.attribute.default_data;
    const events = object.create_object(rt, value_module.null_value);
    node_shared.define_data(rt, made, "_events", events, data);
    node_shared.define_data(rt, made, "_eventsCount", value_module.from_number(0), data);
    node_shared.define_data(rt, made, "_maxListeners", undefined_value, data);
    return made;
}

//
// Returns the listener array an emitter the tests made holds for an event,
// making it where the emitter holds none and `make` is set.
//
fn listeners_of(rt: *Runtime, emitter: Value, event: Value, make: bool) !Value {
    const events = try property(rt, emitter, "_events");
    const key = object.key_from_string(rt, event);
    const held = try object.get_property(rt, events, key);
    if (value_module.is_object(held)) {
        return held;
    }
    if (!make) {
        return undefined_value;
    }
    const made = node_shared.make_array(rt);
    try object.set_property(rt, events, key, made);
    return made;
}

//
// on(event, listener) of an emitter the tests made: records the listener and
// gives the emitter back.
//
fn emitter_on_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const waiting = try listeners_of(rt, call.this, text(rt, "newListener"), false);
    if (value_module.is_object(waiting)) {
        const snapshot = try node_shared.array_copy(rt, waiting);
        const count = try node_shared.array_length(rt, snapshot);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const listener = try node_shared.array_at(rt, snapshot, index);
            _ = try function.call(rt, listener, call.this, &.{
                define.argument(call, 0),
                define.argument(call, 1),
            });
        }
    }
    const listeners = try listeners_of(rt, call.this, define.argument(call, 0), true);
    _ = try node_shared.array_push(rt, listeners, define.argument(call, 1));
    return call.this;
}

//
// once(event, listener) of an emitter the tests made: records a wrapper that
// removes itself before calling the listener.
//
fn emitter_once_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const record = node_tty.make_record(rt);
    node_tty.set_field(rt, record, "emitter", call.this);
    node_tty.set_field(rt, record, "event", define.argument(call, 0));
    node_tty.set_field(rt, record, "listener", define.argument(call, 1));
    const wrapper = node_tty.make_closure(rt, emitter_once_call_body, "once", 1, state, record);
    node_tty.set_field(rt, record, "wrapper", wrapper);
    const waiting = try listeners_of(rt, call.this, text(rt, "newListener"), false);
    if (value_module.is_object(waiting)) {
        const snapshot = try node_shared.array_copy(rt, waiting);
        const count = try node_shared.array_length(rt, snapshot);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const listener = try node_shared.array_at(rt, snapshot, index);
            _ = try function.call(rt, listener, call.this, &.{
                define.argument(call, 0),
                define.argument(call, 1),
            });
        }
    }
    const listeners = try listeners_of(rt, call.this, define.argument(call, 0), true);
    _ = try node_shared.array_push(rt, listeners, wrapper);
    return call.this;
}

//
// A once wrapper of an emitter the tests made: removes itself and calls the
// listener it holds with the event's first argument.
//
fn emitter_once_call_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const record = node_tty.held_of(call);
    const emitter = node_tty.field(rt, record, "emitter");
    const event = node_tty.field(rt, record, "event");
    const wrapper = node_tty.field(rt, record, "wrapper");
    _ = try node_shared.call_method(rt, emitter, "removeListener", &.{ event, wrapper });
    const listener = node_tty.field(rt, record, "listener");
    return function.call(rt, listener, emitter, call.arguments);
}

//
// emit(event, arguments) of an emitter the tests made: calls each listener
// for the event with the arguments after it and gives whether any waited. An
// error event with no listener throws its argument, as node's emitter does.
//
fn emitter_emit_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const event = define.argument(call, 0);
    const listeners = try listeners_of(rt, call.this, event, false);
    if (!value_module.is_object(listeners)) {
        if (value_module.is_string(event) and string.equals_latin1(rt, event, "error")) {
            return runtime_state.throw_value(rt, define.argument(call, 1));
        }
        return value_module.false_value;
    }
    const snapshot = try node_shared.array_copy(rt, listeners);
    const count = try node_shared.array_length(rt, snapshot);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const listener = try node_shared.array_at(rt, snapshot, index);
        _ = try function.call(rt, listener, call.this, call.arguments[1..]);
    }
    return value_module.from_boolean(count > 0);
}

//
// listenerCount(event) of an emitter the tests made.
//
fn emitter_count_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const listeners = try listeners_of(rt, call.this, define.argument(call, 0), false);
    if (!value_module.is_object(listeners)) {
        return value_module.from_number(0);
    }
    const count = try node_shared.array_length(rt, listeners);
    return value_module.from_number(@floatFromInt(count));
}

//
// removeListener(event, listener) of an emitter the tests made.
//
fn emitter_remove_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const listeners = try listeners_of(rt, call.this, define.argument(call, 0), false);
    if (value_module.is_object(listeners)) {
        const count = try node_shared.array_length(rt, listeners);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const held = try node_shared.array_at(rt, listeners, index);
            if (held == define.argument(call, 1)) {
                _ = try node_shared.array_remove_at(rt, listeners, index);
                break;
            }
        }
    }
    return call.this;
}

//
// Makes a StringDecoder class for the tests: write gives a string chunk back
// and an empty string for any other chunk, and end gives an empty string.
//
fn make_string_decoder(rt: *Runtime, state: Value) Value {
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        decoder_constructor_body,
        "StringDecoder",
        1,
        prototype,
        0,
        state,
    );
    _ = node_shared.define_method_on(rt, prototype, "write", decoder_write_body, 1, state, false);
    _ = node_shared.define_method_on(rt, prototype, "end", decoder_end_body, 1, state, false);
    return constructor;
}

//
// The StringDecoder constructor for the tests.
//
fn decoder_constructor_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "StringDecoder");
    const prototype = try property(rt, constructor, "prototype");
    return object.create_object(rt, prototype);
}

//
// StringDecoder write for the tests.
//
fn decoder_write_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    if (value_module.is_string(define.argument(call, 0))) {
        return define.argument(call, 0);
    }
    if (value_module.is_object(define.argument(call, 0))) {
        return text(rt, "");
    }
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const expected = text(rt, "Buffer, TypedArray, or DataView");
    return node_shared.throw_node_error(rt, constructor, &.{
        text(rt, "buf"),
        expected,
        define.argument(call, 0),
    });
}

//
// StringDecoder end for the tests.
//
fn decoder_end_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return text(rt, "");
}

//
// Makes a Writable class for the tests: its constructor gives an object with
// a written array its write method records chunks in and calls back.
//
fn make_writable(rt: *Runtime, state: Value) Value {
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        writable_constructor_body,
        "Writable",
        1,
        prototype,
        0,
        state,
    );
    _ = node_shared.define_method_on(rt, prototype, "write", stream_write_body, 3, state, false);
    return constructor;
}

//
// The Writable constructor for the tests.
//
fn writable_constructor_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "Writable");
    const prototype = try property(rt, constructor, "prototype");
    const made = object.create_object(rt, prototype);
    const data = property_table.attribute.default_data;
    node_shared.define_data(rt, made, "written", node_shared.make_array(rt), data);
    return made;
}

//
// The write method of a stream the tests made: records the chunk, calls the
// callback where one is given and gives true.
//
fn stream_write_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const written = try property(rt, call.this, "written");
    _ = try node_shared.array_push(rt, written, define.argument(call, 0));
    var callback = define.argument(call, 1);
    if (!object.is_callable(callback)) {
        callback = define.argument(call, 2);
    }
    if (object.is_callable(callback)) {
        _ = try function.call(rt, callback, call.this, &.{value_module.null_value});
    }
    return value_module.true_value;
}

//
// Makes a stream for the tests: an emitter with a written array, write,
// pause and resume methods, and the columns and isTTY values given.
//
fn make_stream(rt: *Runtime, state: Value, columns: Value, is_tty: bool) !Value {
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = try property(rt, emitter, "prototype");
    const made = object.create_object(rt, prototype);
    _ = try function.call(rt, emitter, made, &.{});
    const data = property_table.attribute.default_data;
    node_shared.define_data(rt, made, "written", node_shared.make_array(rt), data);
    node_shared.define_data(rt, made, "calls", node_shared.make_array(rt), data);
    node_shared.define_data(rt, made, "isRaw", value_module.false_value, data);
    const write = node_shared.make_plain_function(rt, stream_write_body, "write", 3, state);
    node_shared.define_data(rt, made, "write", write, data);
    const pause = node_shared.make_plain_function(rt, stream_pause_body, "pause", 0, state);
    node_shared.define_data(rt, made, "pause", pause, data);
    const resume_method = node_shared.make_plain_function(
        rt,
        stream_pause_body,
        "resume",
        0,
        state,
    );
    node_shared.define_data(rt, made, "resume", resume_method, data);
    const set_raw = node_shared.make_plain_function(
        rt,
        stream_set_raw_body,
        "setRawMode",
        1,
        state,
    );
    node_shared.define_data(rt, made, "setRawMode", set_raw, data);
    if (columns != undefined_value) {
        node_shared.define_data(rt, made, "columns", columns, data);
    }
    if (is_tty) {
        node_shared.define_data(rt, made, "isTTY", value_module.true_value, data);
    }
    return made;
}

//
// pause and resume of a stream the tests made: gives the stream back.
//
fn stream_pause_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const calls = try property(rt, call.this, "calls");
    const name = try property(rt, call.callee, "name");
    _ = try node_shared.array_push(rt, calls, name);
    return call.this;
}

//
// setRawMode of a stream the tests made: records the call and mode and sets
// isRaw.
//
fn stream_set_raw_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const calls = try property(rt, call.this, "calls");
    _ = try node_shared.array_push(rt, calls, text(rt, "setRawMode"));
    _ = try node_shared.array_push(rt, calls, define.argument(call, 0));
    try node_shared.set_property(rt, call.this, "isRaw", define.argument(call, 0));
    return call.this;
}

//
// Makes a recorder for the tests: an object with a seen array, and a function
// that records its first argument there. The pair sits in a record under
// recorder and record.
//
fn make_recorder(rt: *Runtime, state: Value) Value {
    const record = node_tty.make_record(rt);
    const seen = node_shared.make_array(rt);
    node_tty.set_field(rt, record, "seen", seen);
    const recorder = node_tty.make_closure(rt, recorder_body, "record", 1, state, record);
    node_tty.set_field(rt, record, "recorder", recorder);
    return record;
}

//
// A recorder function for the tests: records its first argument.
//
fn recorder_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const record = node_tty.held_of(call);
    const seen = node_tty.field(rt, record, "seen");
    _ = try node_shared.array_push(rt, seen, define.argument(call, 0));
    return undefined_value;
}

//
// Makes an options object for createInterface from input, output and the
// extra properties a test sets on it afterwards.
//
fn make_options(rt: *Runtime, input: Value, output: Value) !Value {
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "input", input);
    if (output != undefined_value) {
        try node_shared.set_property(rt, options, "output", output);
    }
    return options;
}

//
// Calls createInterface of the readline object with `options`.
//
fn create_interface(rt: *Runtime, made: Value, options: Value) !Value {
    const create = try property(rt, made, "createInterface");
    return function.call(rt, create, undefined_value, &.{options});
}

//
// Emits a data event with `chunk` on a stream the tests made.
//
fn emit_data(rt: *Runtime, stream: Value, chunk: []const u8) !void {
    _ = try node_shared.call_method(rt, stream, "emit", &.{
        text(rt, "data"),
        text(rt, chunk),
    });
}

//
// Emits a data chunk holding the UTF-16 units `chunk` on a stream the tests
// made, for text Latin-1 cannot hold.
//
fn emit_data_units(rt: *Runtime, stream: Value, chunk: []const u16) !void {
    _ = try node_shared.call_method(rt, stream, "emit", &.{
        text(rt, "data"),
        string.string_from_utf16(rt, chunk),
    });
}

//
// Runs the promise jobs waiting in the runtime.
//
fn run_jobs(rt: *Runtime) !void {
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
}

//
// Checks the readline and promises objects' keys, function names and
// lengths, and the interface prototypes' methods.
//
test "the readline object holds node's properties in node's order" {
    //
    // The object is ordinary, its keys are node's order, each function has
    // node's name and length, the promises object holds its three in node's
    // order, and the interface question is enumerable where the promises
    // question is not.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_readline.create_readline_object(rt, state);
    try testing.expectEqual(
        runtime_state.intrinsic(rt, .object_prototype),
        try object.get_prototype_of(rt, made),
    );
    try expect_keys(rt, made, &node_readline.export_names);
    const cases = [_]struct { []const u8, f64 }{
        .{ "Interface", 4 },
        .{ "clearLine", 3 },
        .{ "clearScreenDown", 2 },
        .{ "createInterface", 4 },
        .{ "cursorTo", 4 },
        .{ "emitKeypressEvents", 1 },
        .{ "moveCursor", 4 },
    };
    for (cases) |case| {
        const held = try property(rt, made, case[0]);
        try expect_name_length(rt, held, case[0], case[1]);
    }
    const promises = try property(rt, made, "promises");
    try testing.expectEqual(
        runtime_state.intrinsic(rt, .object_prototype),
        try object.get_prototype_of(rt, promises),
    );
    try expect_keys(rt, promises, &node_readline.promises_export_names);
    const promises_interface = try property(rt, promises, "Interface");
    try expect_name_length(rt, promises_interface, "Interface", 0);
    const readline_class = try property(rt, promises, "Readline");
    try expect_name_length(rt, readline_class, "Readline", 1);
    const interface = try property(rt, made, "Interface");
    const prototype = try property(rt, interface, "prototype");
    try expect_keys(rt, prototype, &.{
        "question",
        "_setRawMode",
        "_onLine",
        "_writeToOutput",
        "_addHistory",
        "_refreshLine",
        "_normalWrite",
        "_insertString",
        "_tabComplete",
        "_wordLeft",
        "_wordRight",
        "_deleteLeft",
        "_deleteRight",
        "_deleteWordLeft",
        "_deleteWordRight",
        "_deleteLineLeft",
        "_deleteLineRight",
        "_line",
        "_historyNext",
        "_historyPrev",
        "_getDisplayPos",
        "_getCursorPos",
        "_moveCursor",
        "_ttyWrite",
    });
    const legacy_cases = [_]struct { []const u8, []const u8, f64 }{
        .{ "_setRawMode", "[_setRawMode]", 1 },
        .{ "_onLine", "[_onLine]", 1 },
        .{ "_tabComplete", "", 1 },
        .{ "_getDisplayPos", "[_getDisplayPos]", 1 },
        .{ "_getCursorPos", "getCursorPos", 0 },
        .{ "_moveCursor", "[_moveCursor]", 1 },
        .{ "_ttyWrite", "[_ttyWrite]", 2 },
    };
    for (legacy_cases) |case| {
        const method = try property(rt, prototype, case[0]);
        try expect_name_length(rt, method, case[1], case[2]);
    }
    const object_global = try node_shared.read_global(rt, "Object");
    const descriptor = try node_shared.call_method(
        rt,
        object_global,
        "getOwnPropertyDescriptor",
        &.{ interface, text(rt, "prototype") },
    );
    try testing.expectEqual(value_module.true_value, try property(rt, descriptor, "writable"));
    const promisify_symbol = try node_shared.call_method(
        rt,
        try node_shared.read_global(rt, "Symbol"),
        "for",
        &.{text(rt, "nodejs.util.promisify.custom")},
    );
    const custom = try object.get_property(
        rt,
        try property(rt, prototype, "question"),
        promisify_symbol,
    );
    try expect_name_length(rt, custom, "question", 2);
    const question = try property(rt, prototype, "question");
    try expect_name_length(rt, question, "question", 3);
    const promises_prototype = try property(rt, promises_interface, "prototype");
    try expect_keys(rt, promises_prototype, &.{});
    const promises_question = try property(rt, promises_prototype, "question");
    try expect_name_length(rt, promises_question, "question", 1);
    const readline_prototype = try property(rt, readline_class, "prototype");
    try expect_keys(rt, readline_prototype, &.{});
    const readline_cases = [_]struct { []const u8, f64 }{
        .{ "cursorTo", 1 },
        .{ "moveCursor", 2 },
        .{ "clearLine", 1 },
        .{ "clearScreenDown", 0 },
        .{ "commit", 0 },
        .{ "rollback", 0 },
    };
    for (readline_cases) |case| {
        const method = try property(rt, readline_prototype, case[0]);
        try expect_name_length(rt, method, case[0], case[1]);
    }
}

//
// Checks line reading over a stream: lines split across chunks, carriage
// return endings, a partial last line at the end of the input, and the close
// event after it.
//
test "an interface reads lines from its input" {
    //
    // Two lines arrive across three chunks, one ending with a carriage
    // return and line feed pair and one with a carriage return alone, then
    // the input ends with a partial line, which is delivered before close.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const output = try make_stream(rt, state, undefined_value, false);
    const options = try make_options(rt, input, output);
    const interface = try create_interface(rt, made, options);
    const lines = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "line"),
        node_tty.field(rt, lines, "recorder"),
    });
    const closes = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "close"),
        node_tty.field(rt, closes, "recorder"),
    });
    try emit_data(rt, input, "one\ntw");
    try emit_data(rt, input, "o\r\nthree\rfour");
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{ "one", "two", "three" });
    _ = try node_shared.call_method(rt, input, "emit", &.{text(rt, "end")});
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{ "one", "two", "three", "four" });
    try testing.expectEqual(@as(u64, 1), array.length_of(node_tty.field(rt, closes, "seen")));
    try testing.expectEqual(value_module.false_value, try property(rt, interface, "terminal"));
    const prompt = try node_shared.call_method(rt, interface, "getPrompt", &.{});
    try expect_text(rt, prompt, "> ");
}

//
// Checks prompt, setPrompt, getPrompt and question with a callback, and
// pause, resume and close events.
//
test "prompt and question write and answer" {
    //
    // prompt writes the prompt set by setPrompt, question writes its query
    // and its callback takes the next line in place of a line event, and
    // pause and close emit their events.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const output = try make_stream(rt, state, undefined_value, false);
    const options = try make_options(rt, input, output);
    try node_shared.set_property(rt, options, "prompt", text(rt, "P> "));
    const interface = try create_interface(rt, made, options);
    const prompt = try node_shared.call_method(rt, interface, "getPrompt", &.{});
    try expect_text(rt, prompt, "P> ");
    _ = try node_shared.call_method(rt, interface, "setPrompt", &.{text(rt, ">> ")});
    _ = try node_shared.call_method(rt, interface, "prompt", &.{});
    const answers = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "question", &.{
        text(rt, "Name? "),
        node_tty.field(rt, answers, "recorder"),
    });
    const written = try property(rt, output, "written");
    try expect_texts(rt, written, &.{ ">> ", "Name? " });
    try emit_data(rt, input, "bob\n");
    try expect_texts(rt, node_tty.field(rt, answers, "seen"), &.{"bob"});
    const pauses = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "pause"),
        node_tty.field(rt, pauses, "recorder"),
    });
    const paused = try node_shared.call_method(rt, interface, "pause", &.{});
    try testing.expectEqual(interface, paused);
    try testing.expectEqual(@as(u64, 1), array.length_of(node_tty.field(rt, pauses, "seen")));
    _ = try node_shared.call_method(rt, interface, "close", &.{});
    try testing.expectEqual(@as(u64, 1), array.length_of(node_tty.field(rt, pauses, "seen")));
}

//
// Checks terminal editing: typing, cursor moves, insert, backspace, history
// walking and submit, with the output refreshes they write.
//
test "a terminal interface edits a line" {
    //
    // Typing echoes, left arrows move the cursor, an insert in the middle
    // refreshes, backspace deletes, return submits and adds history, and
    // the up arrow brings the line back.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, true);
    const output = try make_stream(rt, state, value_module.from_number(80), true);
    const options = try make_options(rt, input, output);
    try node_shared.set_property(rt, options, "prompt", text(rt, "P> "));
    const interface = try create_interface(rt, made, options);
    try testing.expectEqual(value_module.true_value, try property(rt, interface, "terminal"));
    const lines = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "line"),
        node_tty.field(rt, lines, "recorder"),
    });
    _ = try node_shared.call_method(rt, interface, "prompt", &.{});
    try emit_data(rt, input, "abc");
    try expect_text(rt, try property(rt, interface, "line"), "abc");
    try expect_number(try property(rt, interface, "cursor"), 3);
    try emit_data(rt, input, "\x1b[D\x1b[D");
    try expect_number(try property(rt, interface, "cursor"), 1);
    try emit_data(rt, input, "X");
    try expect_text(rt, try property(rt, interface, "line"), "aXbc");
    try emit_data(rt, input, "\x7f");
    try expect_text(rt, try property(rt, interface, "line"), "abc");
    try emit_data(rt, input, "\r");
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{"abc"});
    const history = try property(rt, interface, "history");
    try expect_texts(rt, history, &.{"abc"});
    try emit_data(rt, input, "\x1b[A");
    try expect_text(rt, try property(rt, interface, "line"), "abc");
    const written = try property(rt, output, "written");
    try expect_text(rt, try entry_at(rt, written, 0), "\x1b[1G");
    try expect_text(rt, try entry_at(rt, written, 1), "\x1b[0J");
    try expect_text(rt, try entry_at(rt, written, 2), "P> ");
    try expect_text(rt, try entry_at(rt, written, 3), "\x1b[4G");
    _ = try node_shared.call_method(rt, interface, "close", &.{});
}

//
// Checks the keypress decoder: characters, arrows, control keys, meta keys
// and function keys with their names, modifiers and codes.
//
test "emitKeypressEvents decodes keys" {
    //
    // Each key in the input emits one keypress event with the text and key
    // object node gives for it.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const emit_keys = try property(rt, made, "emitKeypressEvents");
    _ = try function.call(rt, emit_keys, undefined_value, &.{input});
    const keys = make_recorder(rt, state);
    const record = node_tty.make_record(rt);
    node_tty.set_field(rt, record, "keys", keys);
    const listener = node_tty.make_closure(rt, keypress_record_body, "record", 2, state, record);
    _ = try node_shared.call_method(rt, input, "on", &.{ text(rt, "keypress"), listener });
    try emit_data(rt, input, "a\x1b[A\r\x03\x7f\x1b[3~\x1ba\x1bOP\x1b[1;5D");
    const seen = node_tty.field(rt, keys, "seen");
    try testing.expectEqual(@as(u64, 9), array.length_of(seen));
    const names = [_][]const u8{
        "a",
        "up",
        "return",
        "c",
        "backspace",
        "delete",
        "a",
        "f1",
        "left",
    };
    for (names, 0..) |name, index| {
        const key = try object.get_property(rt, seen, object.index_key(@intCast(index)));
        try expect_text(rt, try property(rt, key, "name"), name);
    }
    const control = try object.get_property(rt, seen, object.index_key(3));
    try testing.expectEqual(value_module.true_value, try property(rt, control, "ctrl"));
    const meta = try object.get_property(rt, seen, object.index_key(6));
    try testing.expectEqual(value_module.true_value, try property(rt, meta, "meta"));
    const up = try object.get_property(rt, seen, object.index_key(1));
    try expect_text(rt, try property(rt, up, "code"), "[A");
    try testing.expectEqual(undefined_value, try property(rt, up, "text"));
}

//
// A keypress listener for the tests: records the key object with the text it
// was given under text.
//
fn keypress_record_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const record = node_tty.held_of(call);
    const keys = node_tty.field(rt, record, "keys");
    const key = define.argument(call, 1);
    try node_shared.set_property(rt, key, "text", define.argument(call, 0));
    const seen = node_tty.field(rt, keys, "seen");
    _ = try node_shared.array_push(rt, seen, key);
    return undefined_value;
}

//
// Checks the cursor functions write node's sequences to a stream and give
// what write gives, and that a row without a column throws.
//
test "the cursor functions write sequences" {
    //
    // cursorTo, moveCursor, clearLine and clearScreenDown write to the
    // stream the tests made, a callback is called, and cursorTo with a row
    // and no column throws ERR_INVALID_CURSOR_POS.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_readline.create_readline_object(rt, state);
    const stream = try make_stream(rt, state, undefined_value, false);
    const cursor_to = try property(rt, made, "cursorTo");
    const result = try function.call(rt, cursor_to, undefined_value, &.{
        stream,
        value_module.from_number(2),
        value_module.from_number(3),
    });
    try testing.expectEqual(value_module.true_value, result);
    const move_cursor = try property(rt, made, "moveCursor");
    _ = try function.call(rt, move_cursor, undefined_value, &.{
        stream,
        value_module.from_number(1),
        value_module.from_number(-1),
    });
    const clear_line = try property(rt, made, "clearLine");
    _ = try function.call(rt, clear_line, undefined_value, &.{
        stream,
        value_module.from_number(-1),
    });
    const clear_down = try property(rt, made, "clearScreenDown");
    _ = try function.call(rt, clear_down, undefined_value, &.{stream});
    const written = try property(rt, stream, "written");
    try expect_texts(rt, written, &.{ "\x1b[4;3H", "\x1b[1C\x1b[1A", "\x1b[1K", "\x1b[0J" });
    const bad = function.call(rt, cursor_to, undefined_value, &.{
        stream,
        undefined_value,
        value_module.from_number(3),
    });
    try testing.expectError(error.Thrown, bad);
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_CURSOR_POS");
}

//
// Checks the promises interface question and the Readline class: a question
// promise resolves with the answer, and queued cursor sequences write on
// commit and drop on rollback.
//
test "the promises interface and Readline class work" {
    //
    // The promises createInterface gives an interface whose question promise
    // resolves with the next line, and a Readline queues sequences until
    // commit writes them, with rollback dropping its queue.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_readline.create_readline_object(rt, state);
    const promises = try property(rt, made, "promises");
    const input = try make_stream(rt, state, undefined_value, false);
    const output = try make_stream(rt, state, undefined_value, false);
    const options = try make_options(rt, input, output);
    const create = try property(rt, promises, "createInterface");
    const interface = try function.call(rt, create, undefined_value, &.{options});
    const answers = make_recorder(rt, state);
    const asked = try node_shared.call_method(rt, interface, "question", &.{text(rt, "Name? ")});
    const then = try property(rt, asked, "then");
    _ = try function.call(rt, then, asked, &.{node_tty.field(rt, answers, "recorder")});
    try emit_data(rt, input, "bob\n");
    try run_jobs(rt);
    try expect_texts(rt, node_tty.field(rt, answers, "seen"), &.{"bob"});
    _ = try node_shared.call_method(rt, interface, "close", &.{});
    const writable = try node_shared.state_get(rt, state, "Writable");
    const stream = try function.construct(rt, writable, &.{}, writable);
    const readline_class = try property(rt, promises, "Readline");
    const readline = try function.construct(rt, readline_class, &.{stream}, readline_class);
    const chained = try node_shared.call_method(rt, readline, "cursorTo", &.{
        value_module.from_number(2),
        value_module.from_number(3),
    });
    try testing.expectEqual(readline, chained);
    _ = try node_shared.call_method(rt, readline, "clearLine", &.{value_module.from_number(0)});
    const written = try property(rt, stream, "written");
    try testing.expectEqual(@as(u64, 0), array.length_of(written));
    const committed = try node_shared.call_method(rt, readline, "commit", &.{});
    const commits = make_recorder(rt, state);
    const commit_then = try property(rt, committed, "then");
    _ = try function.call(rt, commit_then, committed, &.{
        node_tty.field(rt, commits, "recorder"),
    });
    try run_jobs(rt);
    try expect_texts(rt, written, &.{"\x1b[4;3H\x1b[2K"});
    try testing.expectEqual(@as(u64, 1), array.length_of(node_tty.field(rt, commits, "seen")));
    try testing.expectEqual(
        value_module.null_value,
        try entry_at(rt, node_tty.field(rt, commits, "seen"), 0),
    );
    _ = try node_shared.call_method(rt, readline, "cursorTo", &.{value_module.from_number(0)});
    const rolled = try node_shared.call_method(rt, readline, "rollback", &.{});
    try testing.expectEqual(readline, rolled);
    _ = try node_shared.call_method(rt, readline, "commit", &.{});
    try expect_texts(rt, written, &.{ "\x1b[4;3H\x1b[2K", "" });
    const bad = function.construct(rt, readline_class, &.{undefined_value}, readline_class);
    try testing.expectError(error.Thrown, bad);
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
}

//
// Checks option validation: a completer that is no function, a historySize
// below zero and a tabSize of zero throw as node's validators throw.
//
test "createInterface validates its options" {
    //
    // Each bad option throws the coded error node throws for it, and an
    // interface with no input throws a TypeError naming input.on.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const options = try make_options(rt, input, undefined_value);
    try node_shared.set_property(rt, options, "completer", value_module.from_number(123));
    try testing.expectError(error.Thrown, create_interface(rt, made, options));
    var thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_VALUE");
    const size_options = try make_options(rt, input, undefined_value);
    try node_shared.set_property(rt, size_options, "historySize", value_module.from_number(-1));
    try testing.expectError(error.Thrown, create_interface(rt, made, size_options));
    thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, thrown, "code"), "ERR_OUT_OF_RANGE");
    const tab_options = try make_options(rt, input, undefined_value);
    try node_shared.set_property(rt, tab_options, "tabSize", value_module.from_number(0));
    try testing.expectError(error.Thrown, create_interface(rt, made, tab_options));
    thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, thrown, "code"), "ERR_OUT_OF_RANGE");
    const empty = object.create_plain_object(rt);
    try testing.expectError(error.Thrown, create_interface(rt, made, empty));
    thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try expect_text(rt, try property(rt, thrown, "message"), "input.on is not a function");
}

//
// A completer for the tests: gives hello and help for the text it is given,
// taking one argument as a completer node wraps does.
//
fn completer_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    const completions = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, completions, text(rt, "hello"));
    _ = try node_shared.array_push(rt, completions, text(rt, "help"));
    const result = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, result, completions);
    _ = try node_shared.array_push(rt, result, text(rt, "hel"));
    return result;
}

//
// A completer for the tests taking the callback: calls it with an error.
//
fn completer_error_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const error_global = try node_shared.read_global(rt, "Error");
    const failure = try function.construct(
        rt,
        error_global,
        &.{text(rt, "no completions")},
        error_global,
    );
    _ = try function.call(rt, define.argument(call, 1), undefined_value, &.{failure});
    return undefined_value;
}

//
// validateAbortSignal for the tests: accepts the mock signals below.
//
fn accept_signal_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// addEventListener of a mock abort signal: records the listener.
//
fn signal_on_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try node_shared.set_property(rt, call.this, "listener", define.argument(call, 1));
    return undefined_value;
}

//
// removeEventListener of a mock abort signal: drops the listener.
//
fn signal_off_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try node_shared.set_property(rt, call.this, "listener", undefined_value);
    return undefined_value;
}

//
// Makes a mock abort signal with aborted, reason, addEventListener and
// removeEventListener, for question abort tests.
//
fn make_signal(rt: *Runtime, state: Value, aborted: bool) !Value {
    const made = object.create_plain_object(rt);
    try node_shared.set_property(rt, made, "aborted", value_module.from_boolean(aborted));
    const error_global = try node_shared.read_global(rt, "Error");
    const reason = try function.construct(
        rt,
        error_global,
        &.{text(rt, "stop")},
        error_global,
    );
    try node_shared.set_property(rt, made, "reason", reason);
    const on = node_shared.make_plain_function(rt, signal_on_body, "addEventListener", 2, state);
    try node_shared.set_property(rt, made, "addEventListener", on);
    const off = node_shared.make_plain_function(
        rt,
        signal_off_body,
        "removeEventListener",
        2,
        state,
    );
    try node_shared.set_property(rt, made, "removeEventListener", off);
    return made;
}

//
// Fires a mock abort signal: sets aborted and calls its listener.
//
fn fire_signal(rt: *Runtime, signal: Value) !void {
    try node_shared.set_property(rt, signal, "aborted", value_module.true_value);
    const listener = try property(rt, signal, "listener");
    if (object.is_callable(listener)) {
        _ = try function.call(rt, listener, signal, &.{});
    }
}

//
// Checks constructor options: completer wrapping, prompt and history held
// as given, option validation in node's order, attach calls and the plain
// call form.
//
test "createInterface follows node's options" {
    //
    // A length-one completer in options is wrapped and the options object
    // mutated, where the promises interface leaves it; prompt and history
    // are held as given; history, historySize, tabSize, escapeCodeTimeout,
    // crlfDelay and signal validate as node validates them; a terminal
    // interface resumes its input, sets raw mode and hears resize; and
    // Interface called without new gives an interface.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const output = try make_stream(rt, state, undefined_value, false);
    const options = try make_options(rt, input, output);
    const completer = node_shared.make_plain_function(rt, completer_body, "complete", 1, state);
    try node_shared.set_property(rt, options, "completer", completer);
    try node_shared.set_property(rt, options, "prompt", value_module.from_number(123));
    const history = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, history, text(rt, "old"));
    try node_shared.set_property(rt, options, "history", history);
    const interface = try create_interface(rt, made, options);
    const wrapped = try property(rt, options, "completer");
    try testing.expect(wrapped != completer);
    try expect_name_length(rt, wrapped, "", 2);
    try testing.expectEqual(wrapped, try property(rt, interface, "completer"));
    try expect_number(try node_shared.call_method(rt, interface, "getPrompt", &.{}), 123);
    try testing.expectEqual(history, try property(rt, interface, "history"));
    const prompt_bad = node_shared.call_method(rt, interface, "prompt", &.{});
    try testing.expectError(error.Thrown, prompt_bad);
    try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    _ = try node_shared.call_method(rt, interface, "close", &.{});
    const promises = try property(rt, made, "promises");
    const promises_create = try property(rt, promises, "createInterface");
    const promises_input = try make_stream(rt, state, undefined_value, false);
    const promises_options = try make_options(rt, promises_input, output);
    try node_shared.set_property(rt, promises_options, "completer", completer);
    const promises_interface = try function.call(
        rt,
        promises_create,
        undefined_value,
        &.{promises_options},
    );
    try testing.expectEqual(completer, try property(rt, promises_interface, "completer"));
    _ = try node_shared.call_method(rt, promises_interface, "close", &.{});
    const cases = [_]struct { name: []const u8, value: Value, code: []const u8 }{
        .{ .name = "history", .value = text(rt, "abc"), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "historySize", .value = text(rt, "30"), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .name = "tabSize", .value = value_module.from_number(1.5), .code = "ERR_OUT_OF_RANGE" },
        .{
            .name = "escapeCodeTimeout",
            .value = text(rt, "500"),
            .code = "ERR_INVALID_ARG_VALUE",
        },
        .{ .name = "signal", .value = value_module.from_number(1), .code = "ERR_INVALID_ARG_TYPE" },
    };
    for (cases) |case| {
        const bad_input = try make_stream(rt, state, undefined_value, false);
        const bad_options = try make_options(rt, bad_input, output);
        try node_shared.set_property(rt, bad_options, case.name, case.value);
        try testing.expectError(error.Thrown, create_interface(rt, made, bad_options));
        try expect_thrown_code(rt, case.code);
    }
    const delay_input = try make_stream(rt, state, undefined_value, false);
    const delay_options = try make_options(rt, delay_input, output);
    try node_shared.set_property(rt, delay_options, "crlfDelay", text(rt, "200"));
    const delayed = try create_interface(rt, made, delay_options);
    try expect_number(try property(rt, delayed, "crlfDelay"), 200);
    _ = try node_shared.call_method(rt, delayed, "close", &.{});
    const term_input = try make_stream(rt, state, undefined_value, true);
    const term_output = try make_stream(rt, state, value_module.from_number(80), true);
    const term_options = try make_options(rt, term_input, term_output);
    try node_shared.set_property(rt, term_options, "terminal", value_module.true_value);
    const terminal = try create_interface(rt, made, term_options);
    const calls = try property(rt, term_input, "calls");
    try expect_text(rt, try entry_at(rt, calls, 0), "setRawMode");
    try testing.expectEqual(value_module.true_value, try entry_at(rt, calls, 1));
    try expect_text(rt, try entry_at(rt, calls, 2), "resume");
    try testing.expectEqual(value_module.true_value, try property(rt, term_input, "isRaw"));
    const resize_count = try node_shared.call_method(
        rt,
        term_output,
        "listenerCount",
        &.{text(rt, "resize")},
    );
    try expect_number(resize_count, 1);
    _ = try node_shared.call_method(rt, terminal, "close", &.{});
    const after_close = try property(rt, term_input, "calls");
    try expect_text(rt, try entry_at(rt, after_close, 3), "pause");
    try expect_text(rt, try entry_at(rt, after_close, 4), "setRawMode");
    try testing.expectEqual(value_module.false_value, try entry_at(rt, after_close, 5));
    const interface_class = try property(rt, made, "Interface");
    const plain_input = try make_stream(rt, state, undefined_value, false);
    const plain = try function.call(rt, interface_class, undefined_value, &.{plain_input});
    try testing.expectEqual(value_module.false_value, try property(rt, plain, "terminal"));
    _ = try node_shared.call_method(rt, plain, "close", &.{});
    const null_input = create_interface(rt, made, value_module.null_value);
    try testing.expectError(error.Thrown, null_input);
    const null_thrown = take_thrown(rt);
    try expect_text(
        rt,
        try property(rt, null_thrown, "message"),
        "Cannot read properties of null (reading 'history')",
    );
}

//
// Checks question edges: no callback, a second question while one waits, a
// bad query, an aborted signal and aborting while waiting.
//
test "question follows node's edges" {
    //
    // No callback writes no query; a second question writes the first query
    // again and the first callback takes the line; a bad query throws after
    // the callback stands; an already-aborted signal starts nothing; and
    // aborting while waiting writes a carriage return and frees the line.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const accept = node_shared.make_plain_function(rt, accept_signal_body, "validate", 2, state);
    node_shared.state_set(rt, state, "validateAbortSignal", accept);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const output = try make_stream(rt, state, undefined_value, false);
    const options = try make_options(rt, input, output);
    const interface = try create_interface(rt, made, options);
    const lines = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "line"),
        node_tty.field(rt, lines, "recorder"),
    });
    _ = try node_shared.call_method(rt, interface, "question", &.{text(rt, "Name? ")});
    try expect_texts(rt, try property(rt, output, "written"), &.{});
    try emit_data(rt, input, "one\n");
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{"one"});
    const first = make_recorder(rt, state);
    const second = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "question", &.{
        text(rt, "A? "),
        node_tty.field(rt, first, "recorder"),
    });
    _ = try node_shared.call_method(rt, interface, "question", &.{
        text(rt, "B? "),
        node_tty.field(rt, second, "recorder"),
    });
    try expect_texts(rt, try property(rt, output, "written"), &.{ "A? ", "A? " });
    try emit_data(rt, input, "answer\nnext\n");
    try expect_texts(rt, node_tty.field(rt, first, "seen"), &.{"answer"});
    try expect_texts(rt, node_tty.field(rt, second, "seen"), &.{});
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{ "one", "next" });
    const bad_answers = make_recorder(rt, state);
    const bad = node_shared.call_method(rt, interface, "question", &.{
        value_module.from_number(123),
        node_tty.field(rt, bad_answers, "recorder"),
    });
    try testing.expectError(error.Thrown, bad);
    try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    try emit_data(rt, input, "still\n");
    try expect_texts(rt, node_tty.field(rt, bad_answers, "seen"), &.{"still"});
    const aborted = try make_signal(rt, state, true);
    const aborted_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, aborted_options, "signal", aborted);
    const never = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "question", &.{
        text(rt, "Never? "),
        aborted_options,
        node_tty.field(rt, never, "recorder"),
    });
    try emit_data(rt, input, "free\n");
    try expect_texts(rt, node_tty.field(rt, never, "seen"), &.{});
    const waiting = try make_signal(rt, state, false);
    const waiting_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, waiting_options, "signal", waiting);
    const dropped = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "question", &.{
        text(rt, "Wait? "),
        waiting_options,
        node_tty.field(rt, dropped, "recorder"),
    });
    try fire_signal(rt, waiting);
    try emit_data(rt, input, "after\n");
    try expect_texts(rt, node_tty.field(rt, dropped, "seen"), &.{});
    const written = try property(rt, output, "written");
    try expect_text(rt, try entry_at(rt, written, 2), "Wait? ");
    try expect_text(rt, try entry_at(rt, written, 3), "\r\n");
    _ = try node_shared.call_method(rt, interface, "close", &.{});
    const closed_question = node_shared.call_method(rt, interface, "question", &.{
        text(rt, "Late? "),
        node_tty.field(rt, never, "recorder"),
    });
    try testing.expectError(error.Thrown, closed_question);
    try expect_thrown_code(rt, "ERR_USE_AFTER_CLOSE");
}

//
// Checks line splitting, the async iterator and history delivery.
//
test "lines, iterator and history follow node" {
    //
    // Unicode line separators split lines, a carriage return at a chunk end
    // swallows a following line feed, the iterator and a question both take
    // a line, return ends the iterator and closes, throw rejects the next
    // read and ends it, and terminal history caps, de-duplicates and
    // navigates by substring.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const output = try make_stream(rt, state, undefined_value, false);
    const options = try make_options(rt, input, output);
    const interface = try create_interface(rt, made, options);
    const lines = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "line"),
        node_tty.field(rt, lines, "recorder"),
    });
    try emit_data_units(rt, input, &.{ 'a', 0x2028, 'b', 0x2029, 'c', '\n' });
    try emit_data(rt, input, "d\r");
    try emit_data(rt, input, "\ne\n");
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{ "a", "b", "c", "d", "e" });
    try emit_data(rt, input, "partial");
    try expect_text(rt, try property(rt, interface, "line"), "");
    const iterator_symbol = try property(
        rt,
        try node_shared.read_global(rt, "Symbol"),
        "asyncIterator",
    );
    const make_iterator = try object.get_property(
        rt,
        interface,
        iterator_symbol,
    );
    const iterator = try function.call(rt, make_iterator, interface, &.{});
    const answers = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "question", &.{
        text(rt, "Q? "),
        node_tty.field(rt, answers, "recorder"),
    });
    const first_read = try node_shared.call_method(rt, iterator, "next", &.{});
    const reads = make_recorder(rt, state);
    _ = try function.call(
        rt,
        try property(rt, first_read, "then"),
        first_read,
        &.{node_tty.field(rt, reads, "recorder")},
    );
    try emit_data(rt, input, "x\n");
    try run_jobs(rt);
    try expect_texts(rt, node_tty.field(rt, answers, "seen"), &.{"partialx"});
    try testing.expectEqual(
        @as(u64, 0),
        array.length_of(node_tty.field(rt, reads, "seen")),
    );
    try emit_data(rt, input, "y\n");
    try run_jobs(rt);
    const first_result = try entry_at(rt, node_tty.field(rt, reads, "seen"), 0);
    try expect_text(rt, try property(rt, first_result, "value"), "y");
    const returned = try node_shared.call_method(rt, iterator, "return", &.{text(rt, "bye")});
    const returns = make_recorder(rt, state);
    _ = try function.call(
        rt,
        try property(rt, returned, "then"),
        returned,
        &.{node_tty.field(rt, returns, "recorder")},
    );
    try run_jobs(rt);
    const return_result = try entry_at(rt, node_tty.field(rt, returns, "seen"), 0);
    try testing.expectEqual(undefined_value, try property(rt, return_result, "value"));
    try testing.expectEqual(value_module.true_value, try property(rt, return_result, "done"));
    const term_input = try make_stream(rt, state, undefined_value, true);
    const term_output = try make_stream(rt, state, value_module.from_number(80), true);
    const term_options = try make_options(rt, term_input, term_output);
    try node_shared.set_property(rt, term_options, "terminal", value_module.true_value);
    try node_shared.set_property(rt, term_options, "historySize", value_module.from_number(2));
    const terminal = try create_interface(rt, made, term_options);
    const histories = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, terminal, "on", &.{
        text(rt, "history"),
        node_tty.field(rt, histories, "recorder"),
    });
    try emit_data(rt, term_input, "one\r");
    try emit_data(rt, term_input, "two\r");
    try emit_data(rt, term_input, "two\r");
    try emit_data(rt, term_input, "\r");
    try emit_data(rt, term_input, "three\r");
    try expect_texts(rt, try property(rt, terminal, "history"), &.{ "three", "two" });
    try expect_number(try property(rt, terminal, "historyIndex"), -1);
    try testing.expectEqual(@as(u64, 4), array.length_of(node_tty.field(rt, histories, "seen")));
    try emit_data(rt, term_input, "t\x1b[A");
    try expect_text(rt, try property(rt, terminal, "line"), "three");
    try emit_data(rt, term_input, "\x1b[A");
    try expect_text(rt, try property(rt, terminal, "line"), "two");
    try emit_data(rt, term_input, "\x1b[B");
    try expect_text(rt, try property(rt, terminal, "line"), "three");
    try emit_data(rt, term_input, "\x1b[B");
    try expect_text(rt, try property(rt, terminal, "line"), "t");
    _ = try node_shared.call_method(rt, terminal, "close", &.{});
}

//
// Checks terminal editing beyond typing: word moves and deletions, kill and
// yank, undo and redo, tab completion and its listing, display position for
// tabs and wide characters, and control keys.
//
test "terminal editing follows node's keys" {
    //
    // Meta and control word keys move and delete by node's word rules,
    // control-U and control-K kill to the ring control-Y and meta-Y yank
    // from, control-underscore and control-caret undo and redo, tab
    // completes and a second tab lists two spaces apart, and getCursorPos
    // counts a tab and a wide character as node counts them.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, true);
    const output = try make_stream(rt, state, value_module.from_number(80), true);
    const options = try make_options(rt, input, output);
    try node_shared.set_property(rt, options, "terminal", value_module.true_value);
    try node_shared.set_property(rt, options, "prompt", text(rt, "> "));
    const completer = node_shared.make_plain_function(rt, completer_body, "complete", 1, state);
    try node_shared.set_property(rt, options, "completer", completer);
    const interface = try create_interface(rt, made, options);
    try emit_data(rt, input, "foo bar-baz qux");
    try emit_data(rt, input, "\x1bb");
    try expect_number(try property(rt, interface, "cursor"), 12);
    try emit_data(rt, input, "\x1bf");
    try expect_number(try property(rt, interface, "cursor"), 15);
    try emit_data(rt, input, "\x17");
    try expect_text(rt, try property(rt, interface, "line"), "foo bar-baz ");
    try emit_data(rt, input, "\x1b\x7f");
    try expect_text(rt, try property(rt, interface, "line"), "foo bar-");
    try emit_data(rt, input, "\x15");
    try expect_text(rt, try property(rt, interface, "line"), "");
    try emit_data(rt, input, "\x19");
    try expect_text(rt, try property(rt, interface, "line"), "foo bar-");
    try emit_data(rt, input, "\x01\x0b");
    try expect_text(rt, try property(rt, interface, "line"), "");
    try emit_data(rt, input, "abcdef\x1b[D\x1b[D\x0b\x15\x19");
    try expect_text(rt, try property(rt, interface, "line"), "abcd");
    try emit_data(rt, input, "\x1by");
    try expect_text(rt, try property(rt, interface, "line"), "ef");
    _ = try node_shared.call_method(rt, interface, "close", &.{});
    const undo_input = try make_stream(rt, state, undefined_value, true);
    const undo_options = try make_options(rt, undo_input, output);
    try node_shared.set_property(rt, undo_options, "terminal", value_module.true_value);
    const undoing = try create_interface(rt, made, undo_options);
    try emit_data(rt, undo_input, "abc\x7f");
    try expect_text(rt, try property(rt, undoing, "line"), "ab");
    try emit_data(rt, undo_input, "\x1f");
    try expect_text(rt, try property(rt, undoing, "line"), "abc");
    try emit_data(rt, undo_input, "\x1f");
    try expect_text(rt, try property(rt, undoing, "line"), "ab");
    try emit_data(rt, undo_input, "\x1e");
    try expect_text(rt, try property(rt, undoing, "line"), "abc");
    _ = try node_shared.call_method(rt, undoing, "close", &.{});
    const tab_input = try make_stream(rt, state, undefined_value, true);
    const tab_output = try make_stream(rt, state, value_module.from_number(80), true);
    const tab_options = try make_options(rt, tab_input, tab_output);
    try node_shared.set_property(rt, tab_options, "terminal", value_module.true_value);
    try node_shared.set_property(rt, tab_options, "prompt", text(rt, "> "));
    try node_shared.set_property(rt, tab_options, "completer", completer);
    const tabbing = try create_interface(rt, made, tab_options);
    try emit_data(rt, tab_input, "hel\t");
    try expect_text(rt, try property(rt, tabbing, "line"), "hel");
    try emit_data(rt, tab_input, "\t");
    const tab_written = try property(rt, tab_output, "written");
    var found = false;
    const count = array.length_of(tab_written);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const chunk = try entry_at(rt, tab_written, index);
        if (string.equals_latin1(rt, chunk, "\r\nhello  help\r\n\r\n")) {
            found = true;
        }
    }
    try testing.expect(found);
    _ = try node_shared.call_method(rt, tabbing, "close", &.{});
    const pos_input = try make_stream(rt, state, undefined_value, true);
    const pos_options = try make_options(rt, pos_input, output);
    try node_shared.set_property(rt, pos_options, "terminal", value_module.true_value);
    try node_shared.set_property(rt, pos_options, "prompt", text(rt, "> "));
    const positioned = try create_interface(rt, made, pos_options);
    try emit_data(rt, pos_input, "a\tb");
    var pos = try node_shared.call_method(rt, positioned, "getCursorPos", &.{});
    try expect_number(try property(rt, pos, "cols"), 9);
    try expect_number(try property(rt, pos, "rows"), 0);
    const wide_line = string.string_from_utf16(rt, &.{ 'a', 0xe9, 0xd83d, 0xde00, 'b' });
    try node_shared.set_property(rt, positioned, "line", wide_line);
    try node_shared.set_property(rt, positioned, "cursor", value_module.from_number(5));
    pos = try node_shared.call_method(rt, positioned, "getCursorPos", &.{});
    try expect_number(try property(rt, pos, "cols"), 7);
    _ = try node_shared.call_method(rt, positioned, "close", &.{});
}

//
// Checks the keypress decoder and listener handling beyond the common keys.
//
test "emitKeypressEvents follows node's decoder" {
    //
    // Space and punctuation names, clear, function keys in their three
    // forms, unknown sequences named "undefined", modifier digits in the
    // first parameter and after a semicolon, mouse and private sequences
    // ending where node's match ends, and the data listener standing only
    // while a keypress listener waits.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const emit_keys = try property(rt, made, "emitKeypressEvents");
    _ = try function.call(rt, emit_keys, undefined_value, &.{input});
    var count = try node_shared.call_method(rt, input, "listenerCount", &.{text(rt, "data")});
    try expect_number(count, 0);
    count = try node_shared.call_method(rt, input, "listenerCount", &.{text(rt, "newListener")});
    try expect_number(count, 1);
    const keys = make_recorder(rt, state);
    const record = node_tty.make_record(rt);
    node_tty.set_field(rt, record, "keys", keys);
    const listener = node_tty.make_closure(rt, keypress_record_body, "record", 2, state, record);
    _ = try node_shared.call_method(rt, input, "on", &.{ text(rt, "keypress"), listener });
    count = try node_shared.call_method(rt, input, "listenerCount", &.{text(rt, "data")});
    try expect_number(count, 1);
    count = try node_shared.call_method(rt, input, "listenerCount", &.{text(rt, "newListener")});
    try expect_number(count, 0);
    _ = try function.call(rt, emit_keys, undefined_value, &.{input});
    count = try node_shared.call_method(rt, input, "listenerCount", &.{text(rt, "data")});
    try expect_number(count, 1);
    try emit_data(rt, input, " !\x1b[E\x1b[P\x1b[[E\x1b[I\x1b[2A\x1b[0A\x1b[;5A");
    const seen = node_tty.field(rt, keys, "seen");
    try testing.expectEqual(@as(u64, 9), array.length_of(seen));
    try expect_text(rt, try property(rt, try entry_at(rt, seen, 0), "name"), "space");
    try testing.expectEqual(undefined_value, try property(rt, try entry_at(rt, seen, 1), "name"));
    try expect_text(rt, try property(rt, try entry_at(rt, seen, 2), "name"), "clear");
    try expect_text(rt, try property(rt, try entry_at(rt, seen, 3), "name"), "f1");
    try expect_text(rt, try property(rt, try entry_at(rt, seen, 4), "name"), "f5");
    try expect_text(rt, try property(rt, try entry_at(rt, seen, 5), "name"), "undefined");
    const shifted = try entry_at(rt, seen, 6);
    try expect_text(rt, try property(rt, shifted, "name"), "up");
    try testing.expectEqual(value_module.true_value, try property(rt, shifted, "shift"));
    try expect_text(rt, try property(rt, shifted, "code"), "[A");
    const all = try entry_at(rt, seen, 7);
    try testing.expectEqual(value_module.true_value, try property(rt, all, "ctrl"));
    try testing.expectEqual(value_module.true_value, try property(rt, all, "meta"));
    try testing.expectEqual(value_module.true_value, try property(rt, all, "shift"));
    const last = try entry_at(rt, seen, 8);
    try expect_text(rt, try property(rt, last, "name"), "undefined");
    try expect_text(rt, try property(rt, last, "code"), "[;5A");
    _ = try node_shared.call_method(rt, input, "removeListener", &.{
        text(rt, "keypress"),
        listener,
    });
    try emit_data(rt, input, "x");
    count = try node_shared.call_method(rt, input, "listenerCount", &.{text(rt, "data")});
    try expect_number(count, 0);
    count = try node_shared.call_method(rt, input, "listenerCount", &.{text(rt, "newListener")});
    try expect_number(count, 1);
}

//
// Checks the promises Readline validation, autoCommit and commit failure,
// and the cursor functions' check order.
//
test "Readline and cursor functions follow node" {
    //
    // Readline validates its integers, moveCursor with no move does no
    // work, autoCommit writes on the next tick, commit resolves with the
    // write callback's error, and the cursor functions queue callbacks and
    // compare non-number values as node does.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const promises = try property(rt, made, "promises");
    const writable = try node_shared.state_get(rt, state, "Writable");
    const stream = try function.construct(rt, writable, &.{}, writable);
    const readline_class = try property(rt, promises, "Readline");
    const bad_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad_options, "autoCommit", text(rt, "yes"));
    const bad_auto = function.construct(
        rt,
        readline_class,
        &.{ stream, bad_options },
        readline_class,
    );
    try testing.expectError(error.Thrown, bad_auto);
    try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const readline = try function.construct(rt, readline_class, &.{stream}, readline_class);
    const bad_cursor = node_shared.call_method(rt, readline, "cursorTo", &.{});
    try testing.expectError(error.Thrown, bad_cursor);
    try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const fractional = node_shared.call_method(rt, readline, "cursorTo", &.{
        value_module.from_number(1.5),
    });
    try testing.expectError(error.Thrown, fractional);
    try expect_thrown_code(rt, "ERR_OUT_OF_RANGE");
    _ = try node_shared.call_method(rt, readline, "cursorTo", &.{value_module.from_number(-1)});
    _ = try node_shared.call_method(rt, readline, "cursorTo", &.{
        value_module.from_number(1),
        value_module.null_value,
    });
    const no_move = try node_shared.call_method(rt, readline, "moveCursor", &.{});
    try testing.expectEqual(readline, no_move);
    const half_move = node_shared.call_method(rt, readline, "moveCursor", &.{
        value_module.from_number(1),
    });
    try testing.expectError(error.Thrown, half_move);
    try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const bad_dir = node_shared.call_method(rt, readline, "clearLine", &.{
        value_module.from_number(2),
    });
    try testing.expectError(error.Thrown, bad_dir);
    try expect_thrown_code(rt, "ERR_OUT_OF_RANGE");
    _ = try node_shared.call_method(rt, readline, "commit", &.{});
    try expect_texts(rt, try property(rt, stream, "written"), &.{"\x1b[0G\x1b[2G"});
    const auto_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, auto_options, "autoCommit", value_module.true_value);
    const auto_stream = try function.construct(rt, writable, &.{}, writable);
    const auto = try function.construct(
        rt,
        readline_class,
        &.{ auto_stream, auto_options },
        readline_class,
    );
    _ = try node_shared.call_method(rt, auto, "clearScreenDown", &.{});
    try expect_texts(rt, try property(rt, auto_stream, "written"), &.{});
    try drain_ticks(rt, state);
    try expect_texts(rt, try property(rt, auto_stream, "written"), &.{"\x1b[0J"});
    const cursor_to = try property(rt, made, "cursorTo");
    const plain_stream = try make_stream(rt, state, undefined_value, false);
    const bad_callback = function.call(rt, cursor_to, undefined_value, &.{
        plain_stream,
        value_module.from_number(1),
        value_module.from_number(1),
        text(rt, "x"),
    });
    try testing.expectError(error.Thrown, bad_callback);
    try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const nan = value_module.from_number(std.math.nan(f64));
    const nan_call = function.call(rt, cursor_to, undefined_value, &.{
        value_module.null_value,
        nan,
    });
    try testing.expectError(error.Thrown, nan_call);
    try expect_thrown_code(rt, "ERR_INVALID_ARG_VALUE");
    const move_cursor = try property(rt, made, "moveCursor");
    _ = try function.call(rt, move_cursor, undefined_value, &.{
        plain_stream,
        text(rt, "1"),
        value_module.from_number(0),
    });
    _ = try function.call(rt, move_cursor, undefined_value, &.{
        plain_stream,
        value_module.true_value,
        value_module.false_value,
    });
    const clear_line = try property(rt, made, "clearLine");
    _ = try function.call(rt, clear_line, undefined_value, &.{
        plain_stream,
        text(rt, "-1"),
    });
    try expect_texts(
        rt,
        try property(rt, plain_stream, "written"),
        &.{ "\x1b[1C", "\x1b[trueC", "\x1b[1K" },
    );
}

//
// Checks interface methods and their return values, the legacy prototype
// accessors and methods, the history manager, dispose, and the promises
// constructor called without new.
//
test "interface methods, legacy names and history manager follow node" {
    //
    // pause and resume give the interface back once and undefined after,
    // write takes text and a key object, clearLine writes a carriage
    // return and line feed, the legacy accessors read the state, the
    // history manager navigates the list, dispose closes, and the
    // promises Interface throws without new.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, true);
    const output = try make_stream(rt, state, value_module.from_number(80), true);
    const options = try make_options(rt, input, output);
    try node_shared.set_property(rt, options, "terminal", value_module.true_value);
    try node_shared.set_property(rt, options, "prompt", text(rt, "> "));
    try node_shared.set_property(rt, options, "historySize", value_module.from_number(3));
    const interface = try create_interface(rt, made, options);
    try expect_number(try property(rt, interface, "columns"), 80);
    const paused = try node_shared.call_method(rt, interface, "pause", &.{});
    try testing.expectEqual(interface, paused);
    try testing.expectEqual(value_module.true_value, try property(rt, interface, "paused"));
    const paused_again = try node_shared.call_method(rt, interface, "pause", &.{});
    try testing.expectEqual(undefined_value, paused_again);
    const resumed = try node_shared.call_method(rt, interface, "resume", &.{});
    try testing.expectEqual(interface, resumed);
    const resumed_again = try node_shared.call_method(rt, interface, "resume", &.{});
    try testing.expectEqual(undefined_value, resumed_again);
    _ = try node_shared.call_method(rt, interface, "write", &.{text(rt, "abc")});
    try expect_text(rt, try property(rt, interface, "line"), "abc");
    try expect_number(try property(rt, interface, "cursor"), 3);
    const key = object.create_plain_object(rt);
    try node_shared.set_property(rt, key, "name", text(rt, "left"));
    _ = try node_shared.call_method(rt, interface, "write", &.{ undefined_value, key });
    try expect_number(try property(rt, interface, "cursor"), 2);
    _ = try node_shared.call_method(rt, interface, "clearLine", &.{});
    const written = try property(rt, output, "written");
    const last = try entry_at(rt, written, array.length_of(written) - 1);
    try expect_text(rt, last, "\r\n");
    try expect_text(rt, try property(rt, interface, "_prompt"), "> ");
    const insert = try property(rt, interface, "_insertString");
    _ = try function.call(rt, insert, interface, &.{text(rt, "xy")});
    try expect_text(rt, try property(rt, interface, "line"), "xy");
    const manager = try property(rt, interface, "historyManager");
    try expect_number(try property(rt, manager, "size"), 3);
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, manager, "isFlushing"),
    );
    try expect_number(try property(rt, manager, "index"), -1);
    const can_next = try node_shared.call_method(rt, manager, "canNavigateToNext", &.{});
    try testing.expectEqual(value_module.false_value, can_next);
    try emit_data(rt, input, "\r");
    try expect_texts(rt, try property(rt, interface, "history"), &.{"xy"});
    const can_previous = try node_shared.call_method(
        rt,
        manager,
        "canNavigateToPrevious",
        &.{},
    );
    try testing.expectEqual(value_module.true_value, can_previous);
    const setup = try node_shared.call_method(rt, interface, "setupHistoryManager", &.{
        text(rt, "some/path"),
    });
    try testing.expectEqual(undefined_value, setup);
    const bad_setup = node_shared.call_method(rt, interface, "setupHistoryManager", &.{});
    try testing.expectError(error.Thrown, bad_setup);
    _ = take_thrown(rt);
    const dispose_key = runtime_state.well_known_symbol(rt, .dispose);
    const dispose = try object.get_property(rt, interface, dispose_key);
    _ = try function.call(rt, dispose, interface, &.{});
    try testing.expectEqual(value_module.true_value, try property(rt, interface, "paused"));
    const closed_write = node_shared.call_method(rt, interface, "write", &.{text(rt, "x")});
    try testing.expectError(error.Thrown, closed_write);
    try expect_thrown_code(rt, "ERR_USE_AFTER_CLOSE");
    const promises = try property(rt, made, "promises");
    const promises_interface = try property(rt, promises, "Interface");
    const no_new = function.call(rt, promises_interface, undefined_value, &.{});
    try testing.expectError(error.Thrown, no_new);
    const thrown = take_thrown(rt);
    try expect_text(
        rt,
        try property(rt, thrown, "message"),
        "Class constructor Interface cannot be invoked without 'new'",
    );
}

//
// Checks the positional createInterface form, the promisified question,
// and the async iterator's throw, return and caching.
//
test "positional form, promisified question and iterator edges follow node" {
    //
    // createInterface(input, output) reads lines, the question promisify
    // custom function resolves with the answer, the iterator is the same
    // object each time, throw rejects the next call and ends iteration,
    // and return closes the interface.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const create = try property(rt, made, "createInterface");
    const input = try make_stream(rt, state, undefined_value, false);
    const output = try make_stream(rt, state, undefined_value, false);
    const interface = try function.call(rt, create, undefined_value, &.{ input, output });
    const lines = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "line"),
        node_tty.field(rt, lines, "recorder"),
    });
    try emit_data(rt, input, "hi\n");
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{"hi"});
    const question = try property(rt, interface, "question");
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const custom_key = try node_shared.call_method(rt, symbol_global, "for", &.{
        text(rt, "nodejs.util.promisify.custom"),
    });
    const promisified = try object.get_property(rt, question, custom_key);
    const answers = make_recorder(rt, state);
    const asked = try function.call(rt, promisified, interface, &.{text(rt, "Q? ")});
    _ = try function.call(
        rt,
        try property(rt, asked, "then"),
        asked,
        &.{node_tty.field(rt, answers, "recorder")},
    );
    try emit_data(rt, input, "ans\n");
    try run_jobs(rt);
    try expect_texts(rt, node_tty.field(rt, answers, "seen"), &.{"ans"});
    const iterator_key = runtime_state.well_known_symbol(rt, .async_iterator);
    const make_iterator = try object.get_property(rt, interface, iterator_key);
    const iterator = try function.call(rt, make_iterator, interface, &.{});
    const again = try function.call(rt, make_iterator, interface, &.{});
    try testing.expectEqual(iterator, again);
    const boom = object.create_plain_object(rt);
    const throw_result = try node_shared.call_method(rt, iterator, "throw", &.{boom});
    try testing.expectEqual(undefined_value, throw_result);
    const rejected = make_recorder(rt, state);
    const next_promise = try node_shared.call_method(rt, iterator, "next", &.{});
    _ = try function.call(
        rt,
        try property(rt, next_promise, "then"),
        next_promise,
        &.{ undefined_value, node_tty.field(rt, rejected, "recorder") },
    );
    try run_jobs(rt);
    try testing.expectEqual(
        boom,
        try entry_at(rt, node_tty.field(rt, rejected, "seen"), 0),
    );
    try emit_data(rt, input, "later\n");
    const done_promise = try node_shared.call_method(rt, iterator, "next", &.{});
    const dones = make_recorder(rt, state);
    _ = try function.call(
        rt,
        try property(rt, done_promise, "then"),
        done_promise,
        &.{node_tty.field(rt, dones, "recorder")},
    );
    try run_jobs(rt);
    const done_result = try entry_at(rt, node_tty.field(rt, dones, "seen"), 0);
    try testing.expectEqual(value_module.true_value, try property(rt, done_result, "done"));
    _ = try node_shared.call_method(rt, iterator, "return", &.{});
    try testing.expectEqual(value_module.true_value, try property(rt, interface, "paused"));
}

//
// Checks a keypress sequence split across chunks and an incomplete
// escape sequence completed by the next chunk.
//
test "split keypress sequences follow node" {
    //
    // An escape at a chunk end waits, the rest of its sequence in the
    // next chunk gives one key, and a plain character after it gives
    // its own key.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const emit_keys = try property(rt, made, "emitKeypressEvents");
    _ = try function.call(rt, emit_keys, undefined_value, &.{input});
    const keys = make_recorder(rt, state);
    const record = node_tty.make_record(rt);
    node_tty.set_field(rt, record, "keys", keys);
    const listener = node_tty.make_closure(rt, keypress_record_body, "record", 2, state, record);
    _ = try node_shared.call_method(rt, input, "on", &.{ text(rt, "keypress"), listener });
    try emit_data(rt, input, "\x1b");
    try testing.expectEqual(
        @as(u64, 0),
        array.length_of(node_tty.field(rt, keys, "seen")),
    );
    try emit_data(rt, input, "[A");
    try emit_data(rt, input, "x");
    const seen = node_tty.field(rt, keys, "seen");
    try testing.expectEqual(@as(u64, 2), array.length_of(seen));
    try expect_text(rt, try property(rt, try entry_at(rt, seen, 0), "name"), "up");
    try expect_text(rt, try property(rt, try entry_at(rt, seen, 1), "name"), "x");
}

test "a dumb terminal inserts and submits as node's does" {
    //
    // With TERM dumb, typed text and return submit a line, a delete
    // character is inserted as it stands rather than deleting, and
    // control-C emits SIGINT where a listener waits.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const process = install_process(rt, state);
    const env = try property(rt, process, "env");
    try node_shared.set_property(rt, env, "TERM", text(rt, "dumb"));
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, true);
    const output = try make_stream(rt, state, value_module.from_number(80), true);
    const options = try make_options(rt, input, output);
    try node_shared.set_property(rt, options, "terminal", value_module.true_value);
    const interface = try create_interface(rt, made, options);
    const lines = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "line"),
        node_tty.field(rt, lines, "recorder"),
    });
    const signals = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "SIGINT"),
        node_tty.field(rt, signals, "recorder"),
    });
    try emit_data(rt, input, "abc\x7fd\r");
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{"abc\x7fd"});
    try emit_data(rt, input, "\x03");
    try testing.expectEqual(
        @as(u64, 1),
        array.length_of(node_tty.field(rt, signals, "seen")),
    );
    _ = try node_shared.call_method(rt, interface, "close", &.{});
}

test "terminal control keys follow node" {
    //
    // Control-C emits SIGINT, control-L clears, home and end move,
    // delete removes, control-P and control-N walk history, and write
    // takes a key object.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, true);
    const output = try make_stream(rt, state, value_module.from_number(80), true);
    const options = try make_options(rt, input, output);
    try node_shared.set_property(rt, options, "terminal", value_module.true_value);
    const interface = try create_interface(rt, made, options);
    const signals = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "SIGINT"),
        node_tty.field(rt, signals, "recorder"),
    });
    const lines = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "line"),
        node_tty.field(rt, lines, "recorder"),
    });
    try emit_data(rt, input, "first\r");
    try emit_data(rt, input, "second\r");
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{ "first", "second" });
    try emit_data(rt, input, "\x10");
    try expect_text(rt, try property(rt, interface, "line"), "second");
    try emit_data(rt, input, "\x10");
    try expect_text(rt, try property(rt, interface, "line"), "first");
    try emit_data(rt, input, "\x0e");
    try expect_text(rt, try property(rt, interface, "line"), "second");
    try emit_data(rt, input, "\x01");
    try expect_number(try property(rt, interface, "cursor"), 0);
    try emit_data(rt, input, "\x1b[3~");
    try expect_text(rt, try property(rt, interface, "line"), "econd");
    try emit_data(rt, input, "\x05");
    try expect_number(try property(rt, interface, "cursor"), 5);
    try emit_data(rt, input, "\x0c");
    try expect_text(rt, try property(rt, interface, "line"), "econd");
    try emit_data(rt, input, "\x03");
    try testing.expectEqual(
        @as(u64, 1),
        array.length_of(node_tty.field(rt, signals, "seen")),
    );
    const key = object.create_plain_object(rt);
    try node_shared.set_property(rt, key, "name", text(rt, "x"));
    try node_shared.set_property(rt, key, "sequence", text(rt, "x"));
    try expect_text(rt, try property(rt, interface, "line"), "econd");
    _ = try node_shared.call_method(rt, interface, "write", &.{ text(rt, "x"), key });
    try expect_text(rt, try property(rt, interface, "line"), "econdx");
    _ = try node_shared.call_method(rt, interface, "close", &.{});
}

test "interface options hold history, duplicates and colorize" {
    //
    // An initial history array, removeHistoryDuplicates, historySize and
    // a colorize function land on the interface, and bad option values
    // throw node's errors.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const output = try make_stream(rt, state, undefined_value, false);
    const options = try make_options(rt, input, output);
    const history = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, history, text(rt, "old one"));
    _ = try node_shared.array_push(rt, history, text(rt, "old two"));
    try node_shared.set_property(rt, options, "history", history);
    try node_shared.set_property(
        rt,
        options,
        "removeHistoryDuplicates",
        value_module.true_value,
    );
    try node_shared.set_property(rt, options, "historySize", value_module.from_number(10));
    const interface = try create_interface(rt, made, options);
    const held_history = try property(rt, interface, "history");
    try expect_texts(rt, held_history, &.{ "old one", "old two" });
    const lines = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{
        text(rt, "line"),
        node_tty.field(rt, lines, "recorder"),
    });
    try emit_data(rt, input, "old one\n");
    try emit_data(rt, input, "new\n");
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{ "old one", "new" });
    _ = try node_shared.call_method(rt, interface, "close", &.{});
    const bad_history = try make_options(rt, input, output);
    try node_shared.set_property(rt, bad_history, "history", text(rt, "x"));
    const bad = create_interface(rt, made, bad_history);
    try testing.expectError(error.Thrown, bad);
    _ = take_thrown(rt);
    const bad_size = try make_options(rt, input, output);
    try node_shared.set_property(rt, bad_size, "historySize", text(rt, "x"));
    const bad_size_made = create_interface(rt, made, bad_size);
    try testing.expectError(error.Thrown, bad_size_made);
    _ = take_thrown(rt);
}

test "input end, error, pause and resume follow node" {
    //
    // Ending the input closes the interface, an input error reaches the
    // interface, and pause and resume emit their events.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, false);
    const output = try make_stream(rt, state, value_module.from_number(40), false);
    const options = try make_options(rt, input, output);
    const interface = try create_interface(rt, made, options);
    const events = make_recorder(rt, state);
    const names = [_][]const u8{ "pause", "resume", "close" };
    for (names) |name| {
        _ = try node_shared.call_method(rt, interface, "on", &.{
            text(rt, name),
            node_tty.field(rt, events, "recorder"),
        });
    }
    _ = try node_shared.call_method(rt, interface, "pause", &.{});
    try testing.expectEqual(value_module.true_value, try property(rt, interface, "paused"));
    _ = try node_shared.call_method(rt, interface, "resume", &.{});
    try testing.expectEqual(value_module.false_value, try property(rt, interface, "paused"));
    try expect_number(try property(rt, interface, "columns"), 40);
    _ = try node_shared.call_method(rt, output, "emit", &.{text(rt, "resize")});
    _ = try node_shared.call_method(rt, input, "emit", &.{text(rt, "end")});
    try drain_ticks(rt, state);
    try testing.expect(
        array.length_of(node_tty.field(rt, events, "seen")) >= 2,
    );
    const second_input = try make_stream(rt, state, undefined_value, false);
    const second_options = try make_options(rt, second_input, output);
    const second = try create_interface(rt, made, second_options);
    const errors = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, second, "on", &.{
        text(rt, "error"),
        node_tty.field(rt, errors, "recorder"),
    });
    const failure = object.create_plain_object(rt);
    _ = try node_shared.call_method(rt, second_input, "emit", &.{
        text(rt, "error"),
        failure,
    });
    try drain_ticks(rt, state);
    _ = try node_shared.call_method(rt, second, "close", &.{});
}

//
// Makes an AbortController from the real abort and event-target classes,
// the way node-abort.test.zig makes them, with the runtime's TypeError
// giving the DOMException and error constructors, since a test
// runtime gives the readline tests no AbortController global.
//
fn make_abort_controller(rt: *Runtime) !Value {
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
    const event = try node_event_target.create_event_class(rt, event_state);
    node_shared.state_set(rt, event_state, "Event", event);
    const target = try node_event_target.create_event_target_class(rt, event_state);
    node_shared.state_set(rt, event_state, "EventTarget", target);
    const abort_state = node_shared.make_state(rt);
    node_shared.state_set(rt, abort_state, "signals", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, abort_state, "controllers", try node_shared.make_weak_map(rt));
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const token = try function.call(rt, symbol_global, undefined_value, &.{text(rt, "kCreate")});
    node_shared.state_set(rt, abort_state, "kCreate", token);
    node_shared.state_set(rt, abort_state, "DOMException", type_error);
    node_shared.state_set(rt, abort_state, "Event", event);
    node_shared.state_set(rt, abort_state, "EventTarget", target);
    const trust = define.create_function(
        rt,
        node_event_target.trust_event,
        text(rt, "trustEvent"),
        1,
    );
    define.slots_of(trust)[0] = event_state;
    node_shared.state_set(rt, abort_state, "trustEvent", trust);
    node_shared.state_set(rt, abort_state, "ERR_ILLEGAL_CONSTRUCTOR", type_error);
    node_shared.state_set(rt, abort_state, "ERR_INVALID_ARG_TYPE", type_error);
    node_shared.state_set(rt, abort_state, "ERR_INVALID_THIS", type_error);
    node_shared.state_set(rt, abort_state, "validateInteger", type_error);
    const signal_class = try node_abort.create_abort_signal_class(rt, abort_state);
    node_shared.state_set(rt, abort_state, "AbortSignal", signal_class);
    const controller_class = try node_abort.create_abort_controller_class(rt, abort_state);
    node_shared.state_set(rt, abort_state, "AbortController", controller_class);
    return function.construct(rt, controller_class, &.{}, controller_class);
}

test "question and interface signals abort as node's do" {
    //
    // A question with an abort signal rejects with an AbortError when
    // the signal aborts, and an interface signal aborts the interface
    // closed, emitting close.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_readline.create_readline_object(rt, state);
    const promises = try property(rt, made, "promises");
    const input = try make_stream(rt, state, undefined_value, false);
    const output = try make_stream(rt, state, undefined_value, false);
    const options = try make_options(rt, input, output);
    const create = try property(rt, promises, "createInterface");
    const interface = try function.call(rt, create, undefined_value, &.{options});
    const controller = try make_abort_controller(rt);
    const signal = try property(rt, controller, "signal");
    const question_options = object.create_plain_object(rt);
    try node_shared.set_property(rt, question_options, "signal", signal);
    const asked = try node_shared.call_method(rt, interface, "question", &.{
        text(rt, "Q? "),
        question_options,
    });
    const rejected = make_recorder(rt, state);
    _ = try function.call(
        rt,
        try property(rt, asked, "then"),
        asked,
        &.{ undefined_value, node_tty.field(rt, rejected, "recorder") },
    );
    _ = try node_shared.call_method(rt, controller, "abort", &.{});
    try run_jobs(rt);
    try testing.expectEqual(
        @as(u64, 1),
        array.length_of(node_tty.field(rt, rejected, "seen")),
    );
    const rejection = try entry_at(rt, node_tty.field(rt, rejected, "seen"), 0);
    try expect_text(rt, try property(rt, rejection, "name"), "AbortError");
    try expect_text(rt, try property(rt, rejection, "code"), "ABORT_ERR");
    _ = try node_shared.call_method(rt, interface, "close", &.{});
    const closing = try make_abort_controller(rt);
    const closing_signal = try property(rt, closing, "signal");
    const second_input = try make_stream(rt, state, undefined_value, false);
    const second_options = try make_options(rt, second_input, output);
    try node_shared.set_property(rt, second_options, "signal", closing_signal);
    const second = try function.call(rt, create, undefined_value, &.{second_options});
    const closes = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, second, "on", &.{
        text(rt, "close"),
        node_tty.field(rt, closes, "recorder"),
    });
    _ = try node_shared.call_method(rt, closing, "abort", &.{});
    try run_jobs(rt);
    try testing.expectEqual(
        @as(u64, 1),
        array.length_of(node_tty.field(rt, closes, "seen")),
    );
}

//
// A completer for the tests: the words starting with the line, or every word where none
// does, as node's completer callback returns [hits, line].
//
fn word_completer_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const line = define.argument(call, 0);
    const words = [_][]const u8{ "alpha", "alpine", "beta" };
    var line_bytes: [64]u8 = undefined;
    var line_length: usize = 0;
    const units = string.units_of(rt, line);
    const count = string.units_length(units);
    while (line_length < count and line_length < line_bytes.len) : (line_length += 1) {
        line_bytes[line_length] = @truncate(string.unit_at(units, line_length));
    }
    const hits = node_shared.make_array(rt);
    for (words) |word| {
        if (std.mem.startsWith(u8, word, line_bytes[0..line_length])) {
            _ = try node_shared.array_push(rt, hits, text(rt, word));
        }
    }
    if (try node_shared.array_length(rt, hits) == 0) {
        for (words) |word| {
            _ = try node_shared.array_push(rt, hits, text(rt, word));
        }
    }
    const result = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, result, hits);
    _ = try node_shared.array_push(rt, result, line);
    return result;
}

//
// Checks a terminal interface's line editing against node's: each chunk of keys below
// goes to an interface with a completer, a SIGINT listener, a history of five and an
// output twenty columns wide, and the line and cursor after it are what node's
// interface holds after the same keys. The keys cover the control and meta editing
// keys, word moves, home and end in each of their forms, kills, transposes, tab
// completion, history, function and paging keys and a line that wraps.
//
test "terminal editing keys leave node's line and cursor" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_readline.create_readline_object(rt, state);
    const input = try make_stream(rt, state, undefined_value, true);
    const output = try make_stream(rt, state, value_module.from_number(20), true);
    const options = try make_options(rt, input, output);
    try node_shared.set_property(rt, options, "prompt", text(rt, "> "));
    try node_shared.set_property(rt, options, "historySize", value_module.from_number(5));
    const completer = node_tty.make_closure(rt, word_completer_body, "completer", 1, state, node_tty.make_record(rt));
    try node_shared.set_property(rt, options, "completer", completer);
    const interface = try create_interface(rt, made, options);
    const lines = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{ text(rt, "line"), node_tty.field(rt, lines, "recorder") });
    const interrupts = make_recorder(rt, state);
    _ = try node_shared.call_method(rt, interface, "on", &.{ text(rt, "SIGINT"), node_tty.field(rt, interrupts, "recorder") });
    _ = try node_shared.call_method(rt, interface, "prompt", &.{});
    const steps = [_]struct { []const u8, []const u8, f64 }{
        .{ "hello world foo", "hello world foo", 15 },
        .{ "\x01", "hello world foo", 0 },
        .{ "\x05", "hello world foo", 15 },
        .{ "\x02\x02", "hello world foo", 13 },
        .{ "\x06", "hello world foo", 14 },
        .{ "\x1bb", "hello world foo", 12 },
        .{ "\x1bf", "hello world foo", 15 },
        .{ "\x1b[1;5D", "hello world foo", 12 },
        .{ "\x1b[1;5C", "hello world foo", 15 },
        .{ "\x1b[H", "hello world foo", 0 },
        .{ "\x1b[F", "hello world foo", 15 },
        .{ "\x17", "hello world ", 12 },
        .{ "\x1bd", "hello world ", 12 },
        .{ "\x01\x1bd", "world ", 0 },
        .{ "\x0b", "", 0 },
        .{ "abc def", "abc def", 7 },
        .{ "\x15", "", 0 },
        .{ "al", "al", 2 },
        .{ "\x09", "alp", 3 },
        .{ "p", "alpp", 4 },
        .{ "\x09", "alpp", 4 },
        .{ "\x0d", "", 0 },
        .{ "x\x03", "x", 1 },
        .{ "be\x09\x0d", "", 0 },
        .{ "\x1b[A", "xbe\x09", 4 },
        .{ "\x1b[A", "alpp", 4 },
        .{ "\x1b[B", "xbe\x09", 4 },
        .{ "\x1b[B", "", 0 },
        .{ "zz\x1b[D\x1b[3~", "z", 1 },
        .{ "\x08", "", 0 },
        .{ "\x14", "", 0 },
        .{ "ab\x14", "ab", 2 },
        .{ "\x0c", "ab", 2 },
        .{ "\x1b[2~", "ab", 2 },
        .{ "\x1b[5~", "ab", 2 },
        .{ "\x1b[6~", "ab", 2 },
        .{ "\x1b[15~", "ab", 2 },
        .{ "\x1b[24~", "ab", 2 },
        .{ "\x1b\x7f", "", 0 },
        .{ "one two\x1b\x7f", "one ", 4 },
        .{ "\x1b[3;5~", "one ", 4 },
        .{ "\x1b[1;3D", "one ", 4 },
        .{ "\x1b[1;2C", "one ", 4 },
        .{ "\x1bOH", "one ", 0 },
        .{ "\x1bOF", "one ", 4 },
        .{ "\x1b[7~", "one ", 0 },
        .{ "\x1b[8~", "one ", 4 },
        .{ "\x1b[1~", "one ", 0 },
        .{ "\x1b[4~", "one ", 4 },
        .{ "a very long line that wraps past twenty columns", "one a very long line that wraps past twenty columns", 51 },
        .{ "\x01", "one a very long line that wraps past twenty columns", 0 },
        .{ "\x05", "one a very long line that wraps past twenty columns", 51 },
    };
    for (steps) |step| {
        try emit_data(rt, input, step[0]);
        try expect_text(rt, try property(rt, interface, "line"), step[1]);
        try expect_number(try property(rt, interface, "cursor"), step[2]);
    }
    try expect_texts(rt, node_tty.field(rt, lines, "seen"), &.{ "alpp", "xbe\t" });
    try testing.expectEqual(@as(u64, 1), array.length_of(node_tty.field(rt, interrupts, "seen")));
    try expect_texts(rt, try property(rt, interface, "history"), &.{ "xbe\t", "alpp" });
    _ = try node_shared.call_method(rt, interface, "close", &.{});
}
