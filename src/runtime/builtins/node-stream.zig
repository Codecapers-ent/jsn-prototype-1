//
// Implements node:stream, node:stream/promises and node:stream/consumers in Zig:
// Stream, Readable, Writable, Duplex, Transform and PassThrough over EventEmitter,
// with pipeline, finished, compose, duplexPair, addAbortSignal and the state
// checks node gives, following node's internal/streams modules. Each stream keeps
// its working state in a record only this module reaches, held in a WeakMap keyed
// by the stream, while _readableState and _writableState hold the fields node
// exposes. node-modules.zig evaluates the modules by calling evaluate_stream,
// evaluate_stream_promises and evaluate_stream_consumers here. docs/streams.md
// explains how streams work and docs/node-modules.md how built-in modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// Makes a record: a null-prototype object holding named fields, which is how this
// module keeps the working state of a stream, a queued chunk or a scheduled task
// where JavaScript code cannot reach it.
//
pub fn make_record(rt: *Runtime) Value {
    const record = object.create_object(rt, null_value);
    assert(value_module.is_object(record));
    assert(object.get_prototype_of(rt, record) catch unreachable == null_value);
    return record;
}

//
// Returns field `name` of record `record`, or undefined when the record holds no
// field of that name.
//
pub fn field(rt: *Runtime, record: Value, name: []const u8) Value {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    const value = object.get_property(rt, record, define.key_of(rt, name)) catch unreachable;
    assert(value != value_module.empty_value);
    return value;
}

//
// Stores `value` in field `name` of record `record`, replacing any value held
// there.
//
pub fn set_field(rt: *Runtime, record: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    node_shared.define_data(rt, record, name, value, attribute.default_data);
    assert(field(rt, record, name) == value);
}

//
// Returns whether field `name` of record `record` holds true.
//
pub fn field_bool(rt: *Runtime, record: Value, name: []const u8) bool {
    assert(name.len > 0);
    const value = field(rt, record, name);
    assert(value == undefined_value or value_module.is_boolean(value));
    return value == true_value;
}

//
// Stores `value` as a boolean in field `name` of record `record`.
//
pub fn set_field_bool(rt: *Runtime, record: Value, name: []const u8, value: bool) void {
    assert(name.len > 0);
    var held = false_value;
    if (value) {
        held = true_value;
    }
    set_field(rt, record, name, held);
    assert(field_bool(rt, record, name) == value);
}

//
// Returns field `name` of record `record` as a number, or zero when the record
// holds no number there.
//
pub fn field_number(rt: *Runtime, record: Value, name: []const u8) f64 {
    assert(name.len > 0);
    const value = field(rt, record, name);
    if (!value_module.is_number(value)) {
        return 0;
    }
    const number = value_module.to_number_unchecked(value);
    assert(!std.math.isNan(number));
    return number;
}

//
// Stores `value` as a number in field `name` of record `record`.
//
pub fn set_field_number(rt: *Runtime, record: Value, name: []const u8, value: f64) void {
    assert(name.len > 0);
    assert(!std.math.isNan(value));
    set_field(rt, record, name, value_module.from_number(value));
    assert(field_number(rt, record, name) == value);
}

//
// Returns whether field `name` of record `record` holds the text `text`.
//
pub fn field_is_text(rt: *Runtime, record: Value, name: []const u8, text: []const u8) bool {
    assert(name.len > 0);
    assert(text.len > 0);
    const value = field(rt, record, name);
    if (!value_module.is_string(value)) {
        return false;
    }
    return string.equals_latin1(rt, value, text);
}

//
// Returns property `name` of `target`, as reading it in JavaScript does.
//
pub fn property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    return node_shared.property(rt, target, name);
}

//
// Returns property `name` of `target`, or undefined when `target` is undefined or
// null, as an optional chain read does.
//
pub fn optional_property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (value_module.is_nullish(target)) {
        return undefined_value;
    }
    return property(rt, target, name);
}

//
// Assigns `value` to property `name` of `target`, as an assignment in JavaScript
// does.
//
pub fn set_property(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    try object.set_property(rt, target, define.key_of(rt, name), value);
}

//
// Calls property `name` of `target` with `target` as `this` and `arguments`, as a
// method call in JavaScript does, and returns what it returns.
//
pub fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    if (!value_module.is_object(target)) {
        // Node's code reads the method off what it was given, which throws for anything
        // but an object, as stream.on(...) does on undefined.
        var message_buffer: [160]u8 = undefined;
        const kind = if (target == value_module.null_value) "null" else "undefined";
        const message = std.fmt.bufPrint(
            &message_buffer,
            "Cannot read properties of {s} (reading '{s}')",
            .{ kind, name },
        ) catch "Cannot read properties of undefined";
        if (target == value_module.null_value or target == value_module.undefined_value) {
            return errors.throw_type_error(rt, message);
        }
        const not_function = std.fmt.bufPrint(
            &message_buffer,
            "stream.{s} is not a function",
            .{name},
        ) catch "stream method is not a function";
        return errors.throw_type_error(rt, not_function);
    }
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Calls `callee` with `this` and `arguments` and returns what it returns.
//
pub fn call_value(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(callee));
    return function.call(rt, callee, this, arguments);
}

//
// Returns whether `value` is a function, as `typeof value === "function"` does.
//
pub fn is_function(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    return object.is_callable(value);
}

//
// Returns whether `value` is an object other than null, functions included, as
// node's stream checks take it.
//
pub fn is_object(value: Value) bool {
    return value_module.is_object(value);
}

//
// Makes a function holding `held` in its first slot, as a closure in node's
// JavaScript held its variables. It is not constructible and has no prototype, as
// an arrow function or a method is.
//
pub fn make_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(value_module.is_object(held));
    const made = define.create_function(rt, body, node_shared.text_value(rt, name), length);
    define.slots_of(made)[0] = held;
    assert(define.slots_of(made)[0] == held);
    return made;
}

//
// Returns the record a closure was made with, from its first slot.
//
pub fn held_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    return held;
}

//
// Makes a plain constructible function named `name` on `target` as a writable,
// enumerable and configurable property, as assigning a function expression does,
// holding the shared state in its first slot, and returns the function. Node's
// stream methods are enumerable assignments of this kind.
//
pub fn define_plain_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    node_shared.define_data(rt, target, name, made, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines an accessor named `name` on `target` that is neither enumerable nor
// configurable, as node's stream state accessors are, with a getter and, when
// `setter` is given, a setter, each holding the shared state in its first slot.
//
pub fn define_state_accessor(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    comptime getter: define.NativeBody,
    comptime setter: ?define.NativeBody,
    state: Value,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const key = define.key_of(rt, name);
    const getter_function = define.create_function(
        rt,
        getter,
        define.accessor_name(rt, key, "get "),
        0,
    );
    define.slots_of(getter_function)[0] = state;
    var setter_function = undefined_value;
    if (setter) |body| {
        setter_function = define.create_function(
            rt,
            body,
            define.accessor_name(rt, key, "set "),
            1,
        );
        define.slots_of(setter_function)[0] = state;
    }
    object.define_accessor_with_attributes(
        rt,
        target,
        key,
        getter_function,
        setter_function,
        0,
    );
    assert(define.slots_of(getter_function)[0] == state);
}

//
// Makes an error of the kind `kind` names, such as Error or TypeError, with node's
// `code` and `message`, and returns it without throwing.
//
pub fn make_coded_error(
    rt: *Runtime,
    kind: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown!Value {
    assert(kind.len > 0);
    const constructor = try node_shared.read_global(rt, kind);
    const text = node_shared.text_value(rt, message);
    const made = try function.construct(rt, constructor, &.{text}, constructor);
    assert(value_module.is_object(made));
    if (code.len > 0) {
        try set_property(rt, made, "code", node_shared.text_value(rt, code));
    }
    return made;
}

//
// Throws an error of the kind `kind` names, with node's `code` and `message`.
//
pub fn throw_coded_error(
    rt: *Runtime,
    kind: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown {
    assert(kind.len > 0);
    assert(code.len > 0);
    const made = try make_coded_error(rt, kind, code, message);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Throws the ERR_INVALID_ARG_TYPE error for argument `name`, which had to be
// `expected` and was `received`, through the constructor node:internal/errors
// gives, which the shared state holds.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: Value,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const name_value = node_shared.text_value(rt, name);
    return node_shared.throw_node_error(rt, constructor, &.{ name_value, expected, received });
}

//
// Makes an array of the strings in `names`, as an array literal of them did for an
// error constructor's expected-types argument.
//
pub fn text_array(rt: *Runtime, names: []const []const u8) Thrown!Value {
    assert(names.len > 0);
    const made = node_shared.make_array(rt);
    for (names) |name| {
        assert(name.len > 0);
        _ = try node_shared.array_push(rt, made, node_shared.text_value(rt, name));
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Calls the validator the shared state holds under `name` with `arguments`, as
// node's JavaScript called the function it imported from node:internal/errors.
//
pub fn call_validator(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const validator = try node_shared.state_get(rt, state, name);
    _ = try function.call(rt, validator, undefined_value, arguments);
}

//
// Queues task record `task` on the tick queue through process.nextTick, so it runs
// after the current turn of JavaScript and before timers, as node's stream code
// schedules its next turn. The task's action field names what run_task does.
//
pub fn queue_task(rt: *Runtime, state: Value, task: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(task));
    set_field(rt, task, "state", state);
    const process = try node_shared.state_get(rt, state, "process");
    const run = make_closure(rt, run_task, "", 0, task);
    _ = try call_method(rt, process, "nextTick", &.{run});
}

//
// Makes a task record for action `action` on stream holder `holder` and queues it
// on the tick queue.
//
pub fn queue_action(rt: *Runtime, state: Value, holder: Value, action: []const u8) Thrown!void {
    assert(action.len > 0);
    assert(value_module.is_object(holder));
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, action));
    set_field(rt, task, "holder", holder);
    try queue_task(rt, state, task);
}

//
// Returns a promise resolved with `value`, through the global Promise read at call
// time as node's JavaScript read it.
//
pub fn promise_resolve(rt: *Runtime, value: Value) Thrown!Value {
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try call_method(rt, promise_global, "resolve", &.{value});
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a promise rejected with `reason`, through the global Promise read at
// call time.
//
pub fn promise_reject(rt: *Runtime, reason: Value) Thrown!Value {
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try call_method(rt, promise_global, "reject", &.{reason});
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a promise with the global Promise constructor, running `executor` with its
// resolve and reject functions, as `new Promise(executor)` did.
//
pub fn promise_construct(rt: *Runtime, executor: Value) Thrown!Value {
    assert(value_module.is_object(executor));
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try function.construct(rt, promise_global, &.{executor}, promise_global);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a function with an async function's prototype, name and length and no
// prototype of its own, holding `held` in its first slot, for a function node's
// JavaScript declared async. Its body gives a promise for every outcome.
//
pub fn make_async_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(held));
    const prototype = runtime_state.intrinsic(rt, .async_function_prototype);
    const options: function.NativeOptions = .{
        .prototype = prototype,
    };
    const code = define.native_code(body);
    const made = function.create_native_function(
        rt,
        code,
        node_shared.text_value(rt, name),
        length,
        options,
    );
    define.slots_of(made)[0] = held;
    assert(define.slots_of(made)[0] == held);
    return made;
}

//
// Returns the canonical name of encoding `given`, such as utf8 for utf-8, or null
// when `given` names no encoding node knows. A non-string gives null.
//
pub fn canonical_encoding(rt: *Runtime, given: Value) ?[]const u8 {
    if (!value_module.is_string(given)) {
        return null;
    }
    const pairs = [_][2][]const u8{
        .{ "utf8", "utf8" },
        .{ "utf-8", "utf8" },
        .{ "utf16le", "utf16le" },
        .{ "utf-16le", "utf16le" },
        .{ "ucs2", "utf16le" },
        .{ "ucs-2", "utf16le" },
        .{ "latin1", "latin1" },
        .{ "binary", "latin1" },
        .{ "base64", "base64" },
        .{ "base64url", "base64url" },
        .{ "hex", "hex" },
        .{ "ascii", "ascii" },
    };
    for (pairs) |pair| {
        if (string.equals_latin1(rt, given, pair[0])) {
            return pair[1];
        }
    }
    return null;
}

//
// Returns the canonical name of encoding `given`, throwing node's
// ERR_UNKNOWN_ENCODING when it names no encoding node knows, with the text of
// `given` in the message as node puts it.
//
pub fn require_encoding(rt: *Runtime, given: Value) Thrown![]const u8 {
    if (canonical_encoding(rt, given)) |name| {
        assert(name.len > 0);
        return name;
    }
    const text = try conversions.to_string(rt, given);
    const prefix = node_shared.text_value(rt, "Unknown encoding: ");
    const whole = try operators.add(rt, prefix, text);
    const made = try make_coded_error(rt, "TypeError", "ERR_UNKNOWN_ENCODING", "");
    try set_property(rt, made, "message", whole);
    return runtime_state.throw_value(rt, made);
}

//
// Returns whether `chunk` is a Buffer, through Buffer.isBuffer from node:buffer,
// which the shared state holds.
//
pub fn is_buffer(rt: *Runtime, state: Value, chunk: Value) Thrown!bool {
    assert(value_module.is_object(state));
    if (!value_module.is_object(chunk)) {
        return false;
    }
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const result = try call_method(rt, buffer, "isBuffer", &.{chunk});
    assert(value_module.is_boolean(result));
    return result == true_value;
}

//
// Returns whether `chunk` is a TypedArray or DataView, through ArrayBuffer.isView
// read from the global at call time.
//
pub fn is_array_buffer_view(rt: *Runtime, chunk: Value) Thrown!bool {
    if (!value_module.is_object(chunk)) {
        return false;
    }
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const result = try call_method(rt, array_buffer, "isView", &.{chunk});
    assert(value_module.is_boolean(result));
    return result == true_value;
}

//
// Returns whether `chunk` is a Uint8Array, Buffer included, through the global
// Uint8Array read at call time.
//
pub fn is_uint8_array(rt: *Runtime, chunk: Value) Thrown!bool {
    if (!value_module.is_object(chunk)) {
        return false;
    }
    const constructor = try node_shared.read_global(rt, "Uint8Array");
    const prototype = try property(rt, constructor, "prototype");
    const result = try call_method(rt, prototype, "isPrototypeOf", &.{chunk});
    assert(value_module.is_boolean(result));
    return result == true_value;
}

//
// Returns the byte length of a Buffer or view chunk, or the length of a string
// chunk, which is what a stream counts against its highWaterMark. Any other chunk
// counts as one, as an object mode chunk does.
//
pub fn chunk_length(rt: *Runtime, chunk: Value) Thrown!f64 {
    if (value_module.is_string(chunk)) {
        const length = string.length_of(chunk);
        assert(length >= 0);
        return @floatFromInt(length);
    }
    if (value_module.is_object(chunk)) {
        const byte_length = try optional_property(rt, chunk, "byteLength");
        if (value_module.is_number(byte_length)) {
            const length = value_module.to_number_unchecked(byte_length);
            assert(length >= 0);
            return length;
        }
    }
    return 1;
}

//
// Converts chunk `chunk` to a Buffer: a string in `encoding`, a view over its
// bytes, and a Buffer as itself. Any other chunk gives undefined, for the caller
// to refuse as node refuses it.
//
pub fn chunk_to_buffer(
    rt: *Runtime,
    state: Value,
    chunk: Value,
    encoding: []const u8,
) Thrown!Value {
    assert(encoding.len > 0);
    assert(value_module.is_object(state));
    if (try is_buffer(rt, state, chunk)) {
        return chunk;
    }
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    if (value_module.is_string(chunk)) {
        const name = node_shared.text_value(rt, encoding);
        const made = try call_method(rt, buffer, "from", &.{ chunk, name });
        assert(value_module.is_object(made));
        return made;
    }
    if (try is_array_buffer_view(rt, chunk)) {
        const backing = try property(rt, chunk, "buffer");
        const offset = try property(rt, chunk, "byteOffset");
        const length = try property(rt, chunk, "byteLength");
        const made = try call_method(rt, buffer, "from", &.{ backing, offset, length });
        assert(value_module.is_object(made));
        return made;
    }
    return undefined_value;
}

//
// Returns a Buffer holding the bytes of every Buffer in array `chunks`, through
// Buffer.concat, for a read that joins buffered chunks or a consumer that gathers
// a whole stream.
//
pub fn concat_buffers(rt: *Runtime, state: Value, chunks: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(chunks));
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const made = try call_method(rt, buffer, "concat", &.{chunks});
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the part of Buffer `chunk` from byte `start` to byte `end`, a view of
// the same bytes as subarray gives.
//
pub fn buffer_part(rt: *Runtime, chunk: Value, start: f64, end: f64) Thrown!Value {
    assert(value_module.is_object(chunk));
    assert(start >= 0);
    const from = value_module.from_number(start);
    const to = value_module.from_number(end);
    const made = try call_method(rt, chunk, "subarray", &.{ from, to });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the holder record of stream `stream`, or undefined when `stream` is not
// a stream this module made. The holders live in the WeakMap the shared state
// holds, keyed by the stream itself.
//
pub fn holder_of(rt: *Runtime, state: Value, stream: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(stream)) {
        return undefined_value;
    }
    const holders = try node_shared.state_get(rt, state, "holders");
    const held = try node_shared.call_weak_map(rt, holders, "get", &.{stream});
    if (held != undefined_value) {
        assert(value_module.is_object(held));
    }
    return held;
}

//
// Returns the holder record of `this`, throwing a TypeError when `this` is not a
// stream this module made, as a stream method does on a foreign receiver.
//
pub fn require_holder(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const holder = try holder_of(rt, state, this);
    if (holder == undefined_value) {
        return errors.throw_type_error(rt, "The receiver is not a stream.");
    }
    assert(value_module.is_object(holder));
    return holder;
}

//
// Returns the readable record of holder `holder`, or undefined when the stream has
// no readable side.
//
pub fn readable_record(rt: *Runtime, holder: Value) Value {
    assert(value_module.is_object(holder));
    const record = field(rt, holder, "readable");
    assert(record == null_value or value_module.is_object(record));
    if (record == null_value) {
        return undefined_value;
    }
    return record;
}

//
// Returns the writable record of holder `holder`, or undefined when the stream has
// no writable side.
//
pub fn writable_record(rt: *Runtime, holder: Value) Value {
    assert(value_module.is_object(holder));
    const record = field(rt, holder, "writable");
    assert(record == null_value or value_module.is_object(record));
    if (record == null_value) {
        return undefined_value;
    }
    return record;
}

//
// Emits event `name` on the stream holder `holder` belongs to, with `arguments`,
// through its emit method as node's stream code emits, and returns whether any
// listener was called. An 'error' event with no listener throws, as
// EventEmitter gives it.
//
pub fn emit_event(
    rt: *Runtime,
    holder: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!bool {
    assert(name.len > 0);
    assert(value_module.is_object(holder));
    const stream = field(rt, holder, "self");
    assert(value_module.is_object(stream));
    const all = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, all, node_shared.text_value(rt, name));
    for (arguments) |value| {
        _ = try node_shared.array_push(rt, all, value);
    }
    const emit = try property(rt, stream, "emit");
    const apply = try property(rt, emit, "apply");
    const result = try call_value(rt, apply, emit, &.{ stream, all });
    assert(value_module.is_boolean(result));
    return result == true_value;
}

//
// Returns how many listeners stream `stream` holds for event `name`, through its
// listenerCount method, or zero when it holds none or has no such method.
//
pub fn listener_count(rt: *Runtime, stream: Value, name: []const u8) Thrown!f64 {
    assert(name.len > 0);
    assert(value_module.is_object(stream));
    const method = try optional_property(rt, stream, "listenerCount");
    if (!is_function(method)) {
        return 0;
    }
    const result = try call_value(rt, method, stream, &.{node_shared.text_value(rt, name)});
    if (!value_module.is_number(result)) {
        return 0;
    }
    const count = value_module.to_number_unchecked(result);
    assert(count >= 0);
    return count;
}

//
// Returns option `name` of `options`, or undefined when `options` is not an object
// or holds no such option, reading it as node's constructor reads it.
//
pub fn option_of(rt: *Runtime, options: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (!is_object(options)) {
        return undefined_value;
    }
    return property(rt, options, name);
}

//
// Returns whether option `name` of `options` is set true, as node's constructor
// reads its boolean options by truthiness.
//
pub fn option_bool(rt: *Runtime, options: Value, name: []const u8) Thrown!bool {
    assert(name.len > 0);
    const value = try option_of(rt, options, name);
    return conversions.to_boolean(value);
}

//
// Returns the highWaterMark option `name` of `options` names, or `fallback` when
// the option is absent, throwing node's ERR_INVALID_ARG_VALUE when it is present
// and is not a number of at least zero.
//
pub fn option_high_water_mark(
    rt: *Runtime,
    state: Value,
    options: Value,
    name: []const u8,
    fallback: f64,
) Thrown!f64 {
    assert(name.len > 0);
    assert(fallback >= 0);
    const value = try option_of(rt, options, name);
    if (value == undefined_value or value == null_value) {
        return fallback;
    }
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        if (number >= 0 and !std.math.isInf(number)) {
            return @floor(number);
        }
    }
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const shown = try call_value(rt, inspect, undefined_value, &.{value});
    const prefix = node_shared.text_value(rt, "The property 'options.");
    const middle = try operators.add(rt, prefix, node_shared.text_value(rt, name));
    const suffix = node_shared.text_value(rt, "' is invalid. Received ");
    const headed = try operators.add(rt, middle, suffix);
    const whole = try operators.add(rt, headed, shown);
    const made = try make_coded_error(rt, "TypeError", "ERR_INVALID_ARG_VALUE", "");
    try set_property(rt, made, "message", whole);
    return runtime_state.throw_value(rt, made);
}

//
// Returns the default highWaterMark for a stream of the given mode, from the
// module settings setDefaultHighWaterMark writes.
//
pub fn default_high_water_mark(rt: *Runtime, state: Value, object_mode: bool) f64 {
    assert(value_module.is_object(state));
    var name: []const u8 = "defaultHighWaterMark";
    if (object_mode) {
        name = "defaultObjectHighWaterMark";
    }
    const value = node_shared.state_get(rt, state, name) catch unreachable;
    assert(value_module.is_number(value));
    return value_module.to_number_unchecked(value);
}

//
// Writes the readable record's exposed fields into its _readableState object, so a
// program reading stream._readableState sees the buffer, length and
// highWaterMark node exposes there.
//
pub fn sync_readable_state(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    if (record == undefined_value) {
        return;
    }
    const exposed = field(rt, record, "stateObject");
    assert(value_module.is_object(exposed));
    const mark = field_number(rt, record, "highWaterMark");
    try set_property(rt, exposed, "highWaterMark", value_module.from_number(mark));
    const length = field_number(rt, record, "length");
    try set_property(rt, exposed, "length", value_module.from_number(length));
    const buffer = field(rt, record, "buffer");
    const shown = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, buffer);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        _ = try node_shared.array_push(rt, shown, try node_shared.array_at(rt, buffer, index));
    }
    try set_property(rt, exposed, "buffer", shown);
    const pipes = field(rt, record, "pipes");
    try set_property(rt, exposed, "pipes", pipes);
}

//
// Writes the writable record's exposed fields into its _writableState object, so a
// program reading stream._writableState sees the length, corked count and
// highWaterMark node exposes there.
//
pub fn sync_writable_state(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    if (record == undefined_value) {
        return;
    }
    const exposed = field(rt, record, "stateObject");
    assert(value_module.is_object(exposed));
    const mark = field_number(rt, record, "highWaterMark");
    try set_property(rt, exposed, "highWaterMark", value_module.from_number(mark));
    const length = field_number(rt, record, "length");
    try set_property(rt, exposed, "length", value_module.from_number(length));
    const corked = field_number(rt, record, "corked");
    try set_property(rt, exposed, "corked", value_module.from_number(corked));
}

//
// Deletes own property `name` of `target` when it holds one, as `delete` does,
// for putting a stream's own properties in node's order after EventEmitter set
// its own.
//
pub fn delete_own(rt: *Runtime, target: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    _ = try object.delete(rt, target, define.key_of(rt, name));
}

//
// Makes the _readableState object node exposes on a readable stream, with node's
// fields in node's order and the ReadableState prototype the shared state holds.
//
pub fn make_readable_state_object(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ReadableState");
    const prototype = try property(rt, constructor, "prototype");
    const exposed = object.create_object(rt, prototype);
    const zero = value_module.from_number(0);
    node_shared.define_data(rt, exposed, "highWaterMark", zero, attribute.default_data);
    const buffer = node_shared.make_array(rt);
    node_shared.define_data(rt, exposed, "buffer", buffer, attribute.default_data);
    node_shared.define_data(rt, exposed, "bufferIndex", zero, attribute.default_data);
    node_shared.define_data(rt, exposed, "length", zero, attribute.default_data);
    node_shared.define_data(rt, exposed, "fastChunk", null_value, attribute.default_data);
    node_shared.define_data(rt, exposed, "pipeOnData", null_value, attribute.default_data);
    node_shared.define_data(rt, exposed, "pipePause", null_value, attribute.default_data);
    const pipes = node_shared.make_array(rt);
    node_shared.define_data(rt, exposed, "pipes", pipes, attribute.default_data);
    const awaited = null_value;
    node_shared.define_data(rt, exposed, "awaitDrainWriters", awaited, attribute.default_data);
    assert(value_module.is_object(exposed));
    return exposed;
}

//
// ReadableState.prototype.reading: whether a _read call is still to push something. The sources
// under node's own streams clear it when they stop reading.
//
pub fn state_reading_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try record_of_state(rt, call);
    if (record == undefined_value) {
        return undefined_value;
    }
    return value_module.from_boolean(field_bool(rt, record, "reading"));
}

pub fn state_reading_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try record_of_state(rt, call);
    if (record != undefined_value) {
        set_field_bool(rt, record, "reading", conversions.to_boolean(argument(call, 0)));
    }
    return undefined_value;
}

//
// The readable record of the _readableState object an accessor is called on, or undefined for
// any other receiver.
//
fn record_of_state(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (!value_module.is_object(call.this)) {
        return undefined_value;
    }
    const records = try node_shared.state_get(rt, node_shared.state_of(call), "stateRecords");
    return node_shared.call_weak_map(rt, records, "get", &.{call.this});
}

//
// Makes the _writableState object node exposes on a writable stream, with node's
// fields in node's order and the WritableState prototype the shared state holds.
// The onwrite function is the one node's state holds for its write completion,
// which this module does not call through the exposed object.
//
pub fn make_writable_state_object(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "WritableState");
    const prototype = try property(rt, constructor, "prototype");
    const exposed = object.create_object(rt, prototype);
    const zero = value_module.from_number(0);
    node_shared.define_data(rt, exposed, "highWaterMark", zero, attribute.default_data);
    node_shared.define_data(rt, exposed, "length", zero, attribute.default_data);
    node_shared.define_data(rt, exposed, "corked", zero, attribute.default_data);
    const onwrite = make_closure(rt, writable_state_onwrite, "", 0, exposed);
    node_shared.define_data(rt, exposed, "onwrite", onwrite, attribute.default_data);
    node_shared.define_data(rt, exposed, "writelen", zero, attribute.default_data);
    node_shared.define_data(rt, exposed, "bufferedIndex", zero, attribute.default_data);
    node_shared.define_data(rt, exposed, "pendingcb", zero, attribute.default_data);
    assert(value_module.is_object(exposed));
    return exposed;
}

//
// Gives undefined for a call of the onwrite function a _writableState object
// holds, which node calls from its own write completion and this module does not.
//
pub fn writable_state_onwrite(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// Makes a readable record with node's starting state: an empty buffer, no flow
// decided yet, and the highWaterMark and object mode the options give.
//
pub fn make_readable_record(
    rt: *Runtime,
    state: Value,
    options: Value,
    object_mode: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    const record = make_record(rt);
    set_field(rt, record, "buffer", node_shared.make_array(rt));
    set_field_number(rt, record, "length", 0);
    var fallback = default_high_water_mark(rt, state, object_mode);
    const specific = try option_of(rt, options, "readableHighWaterMark");
    if (specific != undefined_value and specific != null_value) {
        fallback = try option_high_water_mark(
            rt,
            state,
            options,
            "readableHighWaterMark",
            fallback,
        );
    } else {
        fallback = try option_high_water_mark(rt, state, options, "highWaterMark", fallback);
    }
    set_field_number(rt, record, "highWaterMark", fallback);
    set_field_bool(rt, record, "objectMode", object_mode);
    set_field(rt, record, "flowing", null_value);
    set_field_bool(rt, record, "ended", false);
    set_field_bool(rt, record, "endEmitted", false);
    set_field_bool(rt, record, "reading", false);
    set_field_bool(rt, record, "needReadable", false);
    set_field_bool(rt, record, "emittedReadable", false);
    set_field_bool(rt, record, "resumeScheduled", false);
    set_field_bool(rt, record, "readableListening", false);
    set_field_bool(rt, record, "hasPaused", false);
    set_field_bool(rt, record, "paused", false);
    set_field_bool(rt, record, "disturbed", false);
    set_field_bool(rt, record, "didRead", false);
    set_field_bool(rt, record, "aborted", false);
    set_field_bool(rt, record, "sync", true);
    set_field(rt, record, "decoder", null_value);
    set_field(rt, record, "encoding", null_value);
    set_field(rt, record, "pipes", node_shared.make_array(rt));
    set_field(rt, record, "awaitDrain", null_value);
    const exposed = try make_readable_state_object(rt, state);
    set_field(rt, record, "stateObject", exposed);
    assert(value_module.is_object(record));
    return record;
}

//
// Makes a writable record with node's starting state: an empty queue, strings
// decoded to buffers unless the options say otherwise, and the highWaterMark and
// object mode the options give.
//
pub fn make_writable_record(
    rt: *Runtime,
    state: Value,
    options: Value,
    object_mode: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    const record = make_record(rt);
    set_field(rt, record, "buffer", node_shared.make_array(rt));
    set_field_number(rt, record, "length", 0);
    var fallback = default_high_water_mark(rt, state, object_mode);
    const specific = try option_of(rt, options, "writableHighWaterMark");
    if (specific != undefined_value and specific != null_value) {
        fallback = try option_high_water_mark(
            rt,
            state,
            options,
            "writableHighWaterMark",
            fallback,
        );
    } else {
        fallback = try option_high_water_mark(rt, state, options, "highWaterMark", fallback);
    }
    set_field_number(rt, record, "highWaterMark", fallback);
    set_field_bool(rt, record, "objectMode", object_mode);
    const decode = try option_of(rt, options, "decodeStrings");
    var decode_strings = true;
    if (decode != undefined_value) {
        decode_strings = conversions.to_boolean(decode);
    }
    set_field_bool(rt, record, "decodeStrings", decode_strings);
    var default_encoding: []const u8 = "utf8";
    const given_encoding = try option_of(rt, options, "defaultEncoding");
    if (given_encoding != undefined_value) {
        default_encoding = try require_encoding(rt, given_encoding);
    }
    set_field(rt, record, "defaultEncoding", node_shared.text_value(rt, default_encoding));
    set_field_number(rt, record, "corked", 0);
    set_field_bool(rt, record, "writing", false);
    set_field_bool(rt, record, "needDrain", false);
    set_field_bool(rt, record, "ending", false);
    set_field_bool(rt, record, "ended", false);
    set_field_bool(rt, record, "finished", false);
    set_field_bool(rt, record, "prefinished", false);
    set_field_bool(rt, record, "aborted", false);
    set_field_bool(rt, record, "sync", false);
    set_field(rt, record, "finalCallback", null_value);
    set_field(rt, record, "lateEndCallbacks", node_shared.make_array(rt));
    const exposed = try make_writable_state_object(rt, state);
    set_field(rt, record, "stateObject", exposed);
    assert(value_module.is_object(record));
    return record;
}

//
// Assigns the implementation functions the options give, such as read and write,
// as own properties _read and _write of stream `stream`, in the order the pairs
// list them, when each option is a function as node assigns it.
//
pub fn assign_option_impls(
    rt: *Runtime,
    stream: Value,
    options: Value,
    pairs: []const [2][]const u8,
) Thrown!void {
    assert(value_module.is_object(stream));
    for (pairs) |pair| {
        const given = try option_of(rt, options, pair[0]);
        if (is_function(given)) {
            try set_property(rt, stream, pair[1], given);
        }
    }
}

//
// Sets stream `stream` up as a stream of kind `kind`: an EventEmitter with the
// event names node pre-creates, a holder record in the WeakMap, the readable and
// writable records its sides need with their _readableState and _writableState
// objects, the implementation functions its options give, and the construct and
// signal options node honours. Returns the holder.
//
pub fn init_stream(
    rt: *Runtime,
    state: Value,
    stream: Value,
    kind: []const u8,
    options: Value,
    want_readable: bool,
    want_writable: bool,
) Thrown!Value {
    assert(kind.len > 0);
    assert(value_module.is_object(stream));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    _ = try call_value(rt, emitter, stream, &.{options});
    const most = try property(rt, stream, "_maxListeners");
    try delete_own(rt, stream, "_maxListeners");
    try delete_own(rt, stream, "_eventsCount");
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "self", stream);
    set_field(rt, holder, "kind", node_shared.text_value(rt, kind));
    set_field_bool(rt, holder, "destroyed", false);
    set_field_bool(rt, holder, "closed", false);
    set_field(rt, holder, "errored", null_value);
    set_field_bool(rt, holder, "errorEmitted", false);
    set_field_bool(rt, holder, "closeEmitted", false);
    set_field_bool(rt, holder, "constructed", true);
    set_field_bool(rt, holder, "pendingDestroy", false);
    set_field(rt, holder, "pendingDestroyError", null_value);
    set_field(rt, holder, "pendingDestroyCallback", null_value);
    set_field(rt, holder, "signalCleanup", null_value);
    var emit_close = true;
    const emit_option = try option_of(rt, options, "emitClose");
    if (emit_option != undefined_value) {
        emit_close = conversions.to_boolean(emit_option);
    }
    set_field_bool(rt, holder, "emitClose", emit_close);
    var auto_destroy = true;
    const auto_option = try option_of(rt, options, "autoDestroy");
    if (auto_option != undefined_value) {
        auto_destroy = conversions.to_boolean(auto_option);
    }
    set_field_bool(rt, holder, "autoDestroy", auto_destroy);
    const holders = try node_shared.state_get(rt, state, "holders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ stream, holder });
    var object_mode = try option_bool(rt, options, "objectMode");
    if (want_readable) {
        var readable_mode = object_mode;
        const readable_option = try option_of(rt, options, "readableObjectMode");
        if (readable_option != undefined_value) {
            readable_mode = conversions.to_boolean(readable_option);
        }
        const record = try make_readable_record(rt, state, options, readable_mode);
        if (std.mem.eql(u8, kind, "transform") or std.mem.eql(u8, kind, "passthrough")) {
            set_field_bool(rt, record, "sync", false);
        }
        set_field(rt, holder, "readable", record);
        const exposed = field(rt, record, "stateObject");
        try set_property(rt, stream, "_readableState", exposed);
        const records = try node_shared.state_get(rt, state, "stateRecords");
        _ = try node_shared.call_weak_map(rt, records, "set", &.{ exposed, record });
        try sync_readable_state(rt, holder);
    } else {
        set_field(rt, holder, "readable", null_value);
    }
    if (want_writable) {
        var writable_mode = object_mode;
        const writable_option = try option_of(rt, options, "writableObjectMode");
        if (writable_option != undefined_value) {
            writable_mode = conversions.to_boolean(writable_option);
        }
        const record = try make_writable_record(rt, state, options, writable_mode);
        set_field(rt, holder, "writable", record);
        const exposed = field(rt, record, "stateObject");
        try set_property(rt, stream, "_writableState", exposed);
        try sync_writable_state(rt, holder);
    } else {
        set_field(rt, holder, "writable", null_value);
    }
    _ = &object_mode;
    if (want_readable and want_writable) {
        var allow_half_open = true;
        const half_option = try option_of(rt, options, "allowHalfOpen");
        if (half_option != undefined_value) {
            allow_half_open = conversions.to_boolean(half_option);
        }
        set_field_bool(rt, holder, "allowHalfOpen", allow_half_open);
        var allow_value = false_value;
        if (allow_half_open) {
            allow_value = true_value;
        }
        try set_property(rt, stream, "allowHalfOpen", allow_value);
    }
    const events = try property(rt, stream, "_events");
    if (value_module.is_object(events)) {
        const names = event_names_for(kind, want_readable, want_writable);
        for (names) |name| {
            try set_property(rt, events, name, undefined_value);
        }
    }
    try assign_kind_impls(rt, stream, kind, options);
    try set_property(rt, stream, "_maxListeners", most);
    const signal = try option_of(rt, options, "signal");
    if (signal != undefined_value) {
        try add_abort_signal_to(rt, state, signal, holder);
    }
    if (want_readable) {
        const encoding = try option_of(rt, options, "encoding");
        if (encoding != undefined_value) {
            _ = try readable_set_encoding(rt, state, holder, encoding);
        }
    }
    try begin_construct_stream(rt, state, holder, options);
    assert(value_module.is_object(holder));
    return holder;
}

//
// Returns the event names node pre-creates in a stream's _events object, in node's
// order for the sides the stream has.
//
pub fn event_names_for(
    kind: []const u8,
    want_readable: bool,
    want_writable: bool,
) []const []const u8 {
    assert(kind.len > 0);
    if (want_readable and want_writable) {
        return &.{
            "close", "error", "prefinish", "finish",
            "drain", "data",  "end",       "readable",
        };
    }
    if (want_readable) {
        return &.{ "close", "error", "data", "end", "readable" };
    }
    if (want_writable) {
        return &.{ "close", "error", "prefinish", "finish", "drain" };
    }
    return &.{};
}

//
// Assigns the implementation functions the options of a stream of kind `kind`
// give, each under the underscore name node calls it by, in node's own-property
// order for that kind.
//
pub fn assign_kind_impls(
    rt: *Runtime,
    stream: Value,
    kind: []const u8,
    options: Value,
) Thrown!void {
    assert(kind.len > 0);
    assert(value_module.is_object(stream));
    if (std.mem.eql(u8, kind, "readable")) {
        try assign_option_impls(rt, stream, options, &.{
            .{ "read", "_read" },
            .{ "destroy", "_destroy" },
            .{ "construct", "_construct" },
        });
    } else if (std.mem.eql(u8, kind, "writable")) {
        try assign_option_impls(rt, stream, options, &.{
            .{ "write", "_write" },
            .{ "writev", "_writev" },
            .{ "final", "_final" },
            .{ "destroy", "_destroy" },
            .{ "construct", "_construct" },
        });
    } else if (std.mem.eql(u8, kind, "duplex")) {
        try assign_option_impls(rt, stream, options, &.{
            .{ "read", "_read" },
            .{ "write", "_write" },
            .{ "writev", "_writev" },
            .{ "final", "_final" },
            .{ "destroy", "_destroy" },
            .{ "construct", "_construct" },
        });
    } else if (std.mem.eql(u8, kind, "transform") or std.mem.eql(u8, kind, "passthrough")) {
        if (std.mem.eql(u8, kind, "transform")) {
            try assign_option_impls(rt, stream, options, &.{
                .{ "transform", "_transform" },
                .{ "flush", "_flush" },
            });
        }
        try assign_option_impls(rt, stream, options, &.{
            .{ "destroy", "_destroy" },
            .{ "construct", "_construct" },
        });
    }
}

//
// Runs the stream's _construct function when it has one, from the construct
// option or a subclass, holding reads and writes until its callback runs as node
// holds them. A stream with no _construct is constructed at once.
//
pub fn begin_construct_stream(
    rt: *Runtime,
    state: Value,
    holder: Value,
    options: Value,
) Thrown!void {
    _ = options;
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const stream = field(rt, holder, "self");
    const construct = try optional_property(rt, stream, "_construct");
    if (!is_function(construct)) {
        return;
    }
    set_field_bool(rt, holder, "constructed", false);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    const callback = make_closure(rt, construct_callback, "", 1, task);
    const result = call_value(rt, construct, stream, &.{callback}) catch {
        const thrown = promise.take_exception(rt);
        set_field_bool(rt, holder, "constructed", true);
        try destroy_stream(rt, state, holder, thrown, undefined_value);
        return;
    };
    _ = result;
}

//
// Completes a stream's construction: marks it constructed, destroys it with the
// error its _construct callback gave or a destroy that waited for construction,
// and otherwise starts the reads and writes that waited.
//
pub fn construct_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "constructed")) {
        return undefined_value;
    }
    set_field_bool(rt, holder, "constructed", true);
    const given = argument(call, 0);
    if (!value_module.is_nullish(given)) {
        try destroy_stream(rt, state, holder, given, undefined_value);
        return undefined_value;
    }
    if (field_bool(rt, holder, "pendingDestroy")) {
        set_field_bool(rt, holder, "pendingDestroy", false);
        const pending_error = field(rt, holder, "pendingDestroyError");
        const pending_callback = field(rt, holder, "pendingDestroyCallback");
        try destroy_stream(rt, state, holder, pending_error, pending_callback);
        return undefined_value;
    }
    try after_construct(rt, state, holder);
    return undefined_value;
}

//
// Starts what waited for construction: the writable queue, a readable flow or
// readable check, and an end that was called while construction ran.
//
pub fn after_construct(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    if (writable_record(rt, holder) != undefined_value) {
        try process_writable_queue(rt, state, holder);
        try maybe_finish_writable(rt, state, holder);
    }
    const record = readable_record(rt, holder);
    if (record != undefined_value) {
        const flowing = field(rt, record, "flowing");
        if (flowing == true_value) {
            try queue_action(rt, state, holder, "flow");
        } else if (field_bool(rt, record, "needReadable")) {
            try queue_action(rt, state, holder, "emitReadable");
        }
    }
}

//
// Destroys the stream holder `holder` belongs to with `error`, or with no error
// when `error` is null or undefined, calling `callback` with the error its
// _destroy function completes with. The 'error' and 'close' events follow on the
// tick queue, as node emits them, and a stream already destroyed calls its
// callback on the tick queue with no argument.
//
pub fn destroy_stream(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
    callback: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "destroyed")) {
        if (is_function(callback)) {
            const task = make_record(rt);
            set_field(rt, task, "action", node_shared.text_value(rt, "callCallback"));
            set_field(rt, task, "holder", holder);
            set_field(rt, task, "callback", callback);
            set_field(rt, task, "argument", undefined_value);
            try queue_task(rt, state, task);
        }
        return;
    }
    if (!field_bool(rt, holder, "constructed")) {
        set_field_bool(rt, holder, "pendingDestroy", true);
        set_field(rt, holder, "pendingDestroyError", error_value);
        set_field(rt, holder, "pendingDestroyCallback", callback);
        return;
    }
    set_field_bool(rt, holder, "destroyed", true);
    set_field_bool(rt, holder, "closed", true);
    var given = error_value;
    if (value_module.is_nullish(given)) {
        given = null_value;
    }
    if (given != null_value and field(rt, holder, "errored") == null_value) {
        set_field(rt, holder, "errored", given);
    }
    const readable = readable_record(rt, holder);
    if (readable != undefined_value) {
        if (given != null_value) {
            set_field_bool(rt, readable, "aborted", true);
        }
        try sync_readable_state(rt, holder);
    }
    const writable = writable_record(rt, holder);
    if (writable != undefined_value and given != null_value) {
        set_field_bool(rt, writable, "aborted", true);
    }
    const stream = field(rt, holder, "self");
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "callback", callback);
    set_field(rt, task, "error", given);
    const done = make_closure(rt, destroy_callback, "", 1, task);
    const destroy_impl = try optional_property(rt, stream, "_destroy");
    if (is_function(destroy_impl)) {
        _ = call_value(rt, destroy_impl, stream, &.{ given, done }) catch {
            const thrown = promise.take_exception(rt);
            try finish_destroy(rt, state, holder, thrown, callback);
            return;
        };
    } else {
        try finish_destroy(rt, state, holder, given, callback);
    }
}

//
// Completes a destroy when the stream's _destroy function calls back: records its
// error, calls the destroy callback with it, and queues the 'error' and 'close'
// events for the tick queue.
//
pub fn destroy_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    const callback = field(rt, task, "callback");
    assert(value_module.is_object(holder));
    // onDestroy(err) goes by the error _destroy called back with: a _destroy that calls
    // back with none, as IncomingMessage's does when nobody listens for 'error', ends the
    // destroy without an 'error' event.
    try finish_destroy(rt, state, holder, argument(call, 0), callback);
    return undefined_value;
}

//
// Finishes a destroy with `error`: keeps it as the stream's errored value when it
// has none, calls `callback` with it, fails the writes still queued, and queues
// the 'error' and 'close' events. A second completion is ignored.
//
pub fn finish_destroy(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
    callback: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "destroyFinished")) {
        return;
    }
    set_field_bool(rt, holder, "destroyFinished", true);
    var given = error_value;
    if (value_module.is_nullish(given)) {
        given = null_value;
    }
    if (given != null_value and field(rt, holder, "errored") == null_value) {
        set_field(rt, holder, "errored", given);
    }
    const cleanup = field(rt, holder, "signalCleanup");
    if (is_function(cleanup)) {
        set_field(rt, holder, "signalCleanup", null_value);
        _ = call_value(rt, cleanup, undefined_value, &.{}) catch {
            _ = promise.take_exception(rt);
        };
    }
    if (is_function(callback)) {
        const stream = field(rt, holder, "self");
        _ = try call_value(rt, callback, stream, &.{given});
    }
    // onDestroy queues emitErrorCloseNT with the error _destroy called back with, so a
    // destroy whose _destroy drops the error, as IncomingMessage's does when nobody
    // listens for 'error', emits only 'close'.
    set_field(rt, holder, "destroyError", given);
    try queue_action(rt, state, holder, "emitErrorClose");
    if (!field_bool(rt, holder, "drainQueuedWrites")) {
        const writable = writable_record(rt, holder);
        var writing = false;
        if (writable != undefined_value) {
            writing = field_bool(rt, writable, "writing");
        }
        if (!writing) {
            try fail_queued_writes(rt, state, holder);
        }
    }
}

//
// Calls the callbacks of the writes still queued on a destroyed stream with the
// stream's error, or with ERR_STREAM_DESTROYED when it was destroyed with none,
// as node fails them, and empties the queue.
//
pub fn fail_queued_writes(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    if (record == undefined_value) {
        return;
    }
    const buffer = field(rt, record, "buffer");
    const count = try node_shared.array_length(rt, buffer);
    if (count == 0) {
        return;
    }
    const failure = field(rt, holder, "errored");
    const queued = try node_shared.array_copy(rt, buffer);
    set_field(rt, record, "buffer", node_shared.make_array(rt));
    set_field_number(rt, record, "length", 0);
    try sync_writable_state(rt, holder);
    if (failure == null_value) {
        return;
    }
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, queued, index);
        const callback = field(rt, entry, "callback");
        try queue_write_callback(rt, state, holder, callback, failure);
    }
}

//
// Emits the 'error' event of a destroyed stream when it holds an error it has not
// emitted, then its 'close' event when emitClose allows, in that order on one
// turn of the tick queue as node emits them.
//
pub fn emit_error_close(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    _ = state;
    assert(value_module.is_object(holder));
    var errored = field(rt, holder, "destroyError");
    if (errored == undefined_value) errored = null_value;
    if (errored != null_value and !field_bool(rt, holder, "errorEmitted")) {
        set_field_bool(rt, holder, "errorEmitted", true);
        _ = try emit_event(rt, holder, "error", &.{errored});
    }
    if (field_bool(rt, holder, "emitClose") and !field_bool(rt, holder, "closeEmitted")) {
        set_field_bool(rt, holder, "closeEmitted", true);
        _ = try emit_event(rt, holder, "close", &.{});
    }
    try call_end_callbacks(rt, holder, field(rt, holder, "errored"));
}

//
// Calls the end callbacks a writable side still holds, with `failure` when it is
// an error, as node calls them after 'close' when the stream was destroyed before
// it finished. The first end callback and any later end callbacks both run here
// when the finish turn never ran.
//
pub fn call_end_callbacks(rt: *Runtime, holder: Value, failure: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    if (record == undefined_value) {
        return;
    }
    if (field_bool(rt, record, "finished")) {
        return;
    }
    const stream = field(rt, holder, "self");
    var given = failure;
    if (given == null_value) {
        given = undefined_value;
    }
    const callback = field(rt, record, "finalCallback");
    set_field(rt, record, "finalCallback", null_value);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, stream, &.{given});
    }
    const late = field(rt, record, "lateEndCallbacks");
    if (object.is_array(late)) {
        set_field(rt, record, "lateEndCallbacks", node_shared.make_array(rt));
        const count = try node_shared.array_length(rt, late);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const late_callback = try node_shared.array_at(rt, late, index);
            if (is_function(late_callback)) {
                _ = try call_value(rt, late_callback, stream, &.{given});
            }
        }
    }
}

//
// Destroys the stream with `error` when it is not already destroyed, for the
// places node's stream code destroys on an error it found, such as a push of a
// chunk the stream cannot hold.
//
pub fn destroy_with_error(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    try destroy_stream(rt, state, holder, error_value, undefined_value);
}

//
// Returns the stream to use again after a destroy, as _undestroy does: clears the
// destroyed, closed and errored state and the end and finish flags of its sides.
//
pub fn undestroy_stream(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    set_field_bool(rt, holder, "destroyed", false);
    set_field_bool(rt, holder, "closed", false);
    set_field_bool(rt, holder, "destroyFinished", false);
    set_field_bool(rt, holder, "errorEmitted", false);
    set_field_bool(rt, holder, "closeEmitted", false);
    set_field(rt, holder, "errored", null_value);
    const readable = readable_record(rt, holder);
    if (readable != undefined_value) {
        set_field_bool(rt, readable, "ended", false);
        set_field_bool(rt, readable, "endEmitted", false);
        set_field_bool(rt, readable, "endScheduled", false);
        set_field_bool(rt, readable, "aborted", false);
    }
    const writable = writable_record(rt, holder);
    if (writable != undefined_value) {
        set_field_bool(rt, writable, "ended", false);
        set_field_bool(rt, writable, "ending", false);
        set_field_bool(rt, writable, "finished", false);
        set_field_bool(rt, writable, "prefinished", false);
        set_field_bool(rt, writable, "aborted", false);
    }
}

//
// Adds abort signal `signal` to the stream holder `holder` belongs to, as
// addAbortSignal and the signal option do: an already-aborted signal destroys the
// stream with its reason on the tick queue, and a later abort destroys it then.
// The listener is taken off when the stream closes.
//
pub fn add_abort_signal_to(
    rt: *Runtime,
    state: Value,
    signal: Value,
    holder: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const name = node_shared.text_value(rt, "signal");
    try call_validator(rt, state, "validateAbortSignal", &.{ signal, name });
    const stream = field(rt, holder, "self");
    const aborted = try property(rt, signal, "aborted");
    if (conversions.to_boolean(aborted)) {
        const reason = try make_abort_error(rt);
        const task = make_record(rt);
        set_field(rt, task, "action", node_shared.text_value(rt, "destroyWith"));
        set_field(rt, task, "holder", holder);
        set_field(rt, task, "error", reason);
        try queue_task(rt, state, task);
        return;
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "signal", signal);
    const listener = make_closure(rt, abort_listener, "", 0, task);
    set_field(rt, task, "listener", listener);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "once", true_value, attribute.default_data);
    const event_name = node_shared.text_value(rt, "abort");
    _ = try call_method(rt, signal, "addEventListener", &.{ event_name, listener, options });
    const cleanup = make_closure(rt, abort_cleanup, "", 0, task);
    set_field(rt, holder, "signalCleanup", cleanup);
    _ = stream;
}

//
// Destroys the stream an abort signal was added to, with the signal's reason, when
// the signal aborts.
//
pub fn abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    const signal = field(rt, task, "signal");
    assert(value_module.is_object(holder));
    _ = signal;
    const reason = try make_abort_error(rt);
    try destroy_stream(rt, state, holder, reason, undefined_value);
    return undefined_value;
}

//
// Takes the abort listener off its signal when the stream it guards closes, so a
// later abort reaches no destroyed stream.
//
pub fn abort_cleanup(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const signal = field(rt, task, "signal");
    const listener = field(rt, task, "listener");
    assert(value_module.is_object(signal));
    const event_name = node_shared.text_value(rt, "abort");
    _ = try call_method(rt, signal, "removeEventListener", &.{ event_name, listener });
    return undefined_value;
}

//
// Returns whether the stream wants more data pushed: its buffer is below its
// highWaterMark and it has neither ended nor been destroyed, which is what push
// and unshift give their caller.
//
pub fn readable_wants_more(rt: *Runtime, holder: Value) bool {
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (field_bool(rt, holder, "destroyed")) {
        return false;
    }
    if (field_bool(rt, record, "ended")) {
        return false;
    }
    const length = field_number(rt, record, "length");
    const mark = field_number(rt, record, "highWaterMark");
    return length < mark;
}

//
// Converts chunk `chunk` for the readable side of holder `holder`, in `encoding`
// when it is a string: an object mode chunk as itself, a string or view as a
// Buffer. Gives undefined for a chunk the stream cannot hold, which the caller
// refuses as node refuses it.
//
pub fn readable_chunk(
    rt: *Runtime,
    state: Value,
    holder: Value,
    chunk: Value,
    encoding: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (field_bool(rt, record, "objectMode")) {
        return chunk;
    }
    var encoding_name: []const u8 = "utf8";
    if (value_module.is_string(chunk) and encoding != undefined_value) {
        encoding_name = try require_encoding(rt, encoding);
    }
    return chunk_to_buffer(rt, state, chunk, encoding_name);
}

//
// Destroys the stream with node's ERR_INVALID_ARG_TYPE for a chunk it cannot hold,
// as push and unshift do when the chunk is neither a string, a Buffer nor a view
// and the stream is not in object mode.
//
pub fn destroy_invalid_chunk(
    rt: *Runtime,
    state: Value,
    holder: Value,
    chunk: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const expected = try text_array(rt, &.{
        "string", "Buffer", "TypedArray", "DataView",
    });
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const name = node_shared.text_value(rt, "chunk");
    const made = try node_shared.make_node_error(
        rt,
        constructor,
        &.{ name, expected, chunk },
    );
    try destroy_stream(rt, state, holder, made, undefined_value);
}

//
// Adds chunk `chunk` to the readable buffer of holder `holder`, at the front when
// `front` is set as unshift does and at the back as push does, counting it against
// the length and waking a flowing stream or a waiting readable listener. A null
// chunk ends the stream. Returns whether the stream wants more data.
//
pub fn readable_add_chunk(
    rt: *Runtime,
    state: Value,
    holder: Value,
    chunk: Value,
    encoding: Value,
    front: bool,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (chunk == null_value) {
        if (!front) {
            try readable_end_of_data(rt, state, holder);
        }
        return false;
    }
    if (field_bool(rt, holder, "destroyed")) {
        return false;
    }
    if (field_bool(rt, record, "ended")) {
        const code = "ERR_STREAM_PUSH_AFTER_EOF";
        const message = "stream.push() after EOF";
        const made = try make_coded_error(rt, "Error", code, message);
        try destroy_stream(rt, state, holder, made, undefined_value);
        return false;
    }
    const converted = readable_chunk(rt, state, holder, chunk, encoding) catch {
        const thrown = promise.take_exception(rt);
        try destroy_stream(rt, state, holder, thrown, undefined_value);
        return false;
    };
    if (converted == undefined_value) {
        try destroy_invalid_chunk(rt, state, holder, chunk);
        return false;
    }
    const size = try chunk_length(rt, converted);
    const object_mode = field_bool(rt, record, "objectMode");
    if (size == 0 and !object_mode) {
        set_field_bool(rt, record, "reading", false);
        return readable_wants_more(rt, holder);
    }
    if (!front and field(rt, record, "flowing") == true_value) {
        if (field_number(rt, record, "length") == 0 and !field_bool(rt, record, "sync")) {
            set_field_bool(rt, record, "reading", false);
            var emitted = converted;
            const decoder = field(rt, record, "decoder");
            if (decoder != null_value and !object_mode) {
                emitted = try call_method(rt, decoder, "write", &.{converted});
                if (value_module.is_string(emitted) and string.length_of(emitted) == 0) {
                    return readable_wants_more(rt, holder);
                }
            }
            set_field_bool(rt, record, "disturbed", true);
            set_field_bool(rt, record, "didRead", true);
            _ = try emit_event(rt, holder, "data", &.{emitted});
            if (!field_bool(rt, holder, "destroyed") and !field_bool(rt, record, "ended")) {
                if (field(rt, record, "flowing") == true_value) {
                    const mark = field_number(rt, record, "highWaterMark");
                    try call_read_impl(rt, state, holder, mark);
                }
            }
            return readable_wants_more(rt, holder);
        }
    }
    const buffer = field(rt, record, "buffer");
    if (front) {
        try array_unshift(rt, buffer, converted);
    } else {
        _ = try node_shared.array_push(rt, buffer, converted);
    }
    const length = field_number(rt, record, "length");
    var counted = size;
    if (object_mode) {
        counted = 1;
    }
    set_field_number(rt, record, "length", length + counted);
    set_field_bool(rt, record, "reading", false);
    try sync_readable_state(rt, holder);
    try readable_wake(rt, state, holder);
    return readable_wants_more(rt, holder);
}

//
// Adds `value` at the front of array `list`, moving its elements up one, as
// unshift does.
//
pub fn array_unshift(rt: *Runtime, list: Value, value: Value) Thrown!void {
    assert(value_module.is_object(list));
    const length = try node_shared.array_length(rt, list);
    var index = length;
    while (index > 0) : (index -= 1) {
        const moved = try node_shared.array_at(rt, list, index - 1);
        try node_shared.array_set(rt, list, index, moved);
    }
    try node_shared.array_set(rt, list, 0, value);
    assert(try node_shared.array_length(rt, list) == length + 1);
}

//
// Removes and returns the first element of array `list`, moving its elements down
// one, as shift does. The list must hold an element.
//
pub fn array_shift(rt: *Runtime, list: Value) Thrown!Value {
    assert(value_module.is_object(list));
    const length = try node_shared.array_length(rt, list);
    assert(length > 0);
    const first = try node_shared.array_at(rt, list, 0);
    _ = try node_shared.array_remove_at(rt, list, 0);
    assert(try node_shared.array_length(rt, list) == length - 1);
    return first;
}

//
// Marks the readable side ended, as push(null) does, and wakes a flowing stream or
// a waiting readable listener so the end is read and emitted.
//
pub fn readable_end_of_data(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (field_bool(rt, record, "ended")) {
        return;
    }
    set_field_bool(rt, record, "ended", true);
    set_field_bool(rt, record, "reading", false);
    try readable_wake(rt, state, holder);
    if (field(rt, record, "flowing") == true_value) {
        if (field_number(rt, record, "length") == 0) {
            try maybe_emit_end(rt, state, holder);
        }
    }
}

//
// Wakes the readable side after data or the end of data arrived: a flowing stream
// is queued to flow on the tick queue, and a stream with a readable listener
// waiting is queued to emit 'readable'.
//
pub fn readable_wake(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    const flowing = field(rt, record, "flowing");
    if (flowing == true_value) {
        if (!field_bool(rt, record, "resumeScheduled")) {
            set_field_bool(rt, record, "resumeScheduled", true);
            try queue_action(rt, state, holder, "flow");
        }
        return;
    }
    if (field_bool(rt, record, "needReadable") and !field_bool(rt, record, "emittedReadable")) {
        try queue_action(rt, state, holder, "emitReadable");
    }
}

//
// Calls the stream's _read function with the number of bytes it wants, when it is
// not already reading, ended, destroyed or still constructing, as node's readable
// code asks for more data. A _read that throws destroys the stream with the error.
//
pub fn call_read_impl(rt: *Runtime, state: Value, holder: Value, size: f64) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    if (!field_bool(rt, holder, "constructed")) {
        return;
    }
    if (field_bool(rt, record, "ended") or field_bool(rt, record, "reading")) {
        return;
    }
    set_field_bool(rt, record, "reading", true);
    set_field_bool(rt, record, "sync", true);
    const stream = field(rt, holder, "self");
    const read_impl = try optional_property(rt, stream, "_read");
    if (is_function(read_impl)) {
        const wanted = value_module.from_number(size);
        _ = call_value(rt, read_impl, stream, &.{wanted}) catch {
            const thrown = promise.take_exception(rt);
            set_field_bool(rt, record, "sync", false);
            set_field_bool(rt, record, "reading", false);
            try destroy_stream(rt, state, holder, thrown, undefined_value);
            return;
        };
    }
    set_field_bool(rt, record, "sync", false);
}

//
// Takes up to `count` bytes from the readable buffer as one Buffer, joining and
// splitting the buffered chunks as read(n) does, and counts them out of the
// length. The buffer must hold at least one byte.
//
pub fn readable_take_bytes(rt: *Runtime, holder: Value, count: f64) Thrown!Value {
    assert(value_module.is_object(holder));
    assert(count > 0);
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    const buffer = field(rt, record, "buffer");
    const first = try node_shared.array_at(rt, buffer, 0);
    const first_length = try chunk_length(rt, first);
    if (first_length <= count and try node_shared.array_length(rt, buffer) == 1) {
        _ = try array_shift(rt, buffer);
        const length = field_number(rt, record, "length");
        set_field_number(rt, record, "length", length - first_length);
        try sync_readable_state(rt, holder);
        return first;
    }
    if (first_length > count) {
        const part = try buffer_part(rt, first, 0, count);
        const rest = try buffer_part(rt, first, count, first_length);
        try node_shared.array_set(rt, buffer, 0, rest);
        const length = field_number(rt, record, "length");
        set_field_number(rt, record, "length", length - count);
        try sync_readable_state(rt, holder);
        return part;
    }
    const parts = node_shared.make_array(rt);
    var taken: f64 = 0;
    while (taken < count) {
        if (try node_shared.array_length(rt, buffer) == 0) {
            break;
        }
        const chunk = try node_shared.array_at(rt, buffer, 0);
        const chunk_size = try chunk_length(rt, chunk);
        if (taken + chunk_size <= count) {
            _ = try array_shift(rt, buffer);
            _ = try node_shared.array_push(rt, parts, chunk);
            taken += chunk_size;
        } else {
            const wanted = count - taken;
            const part = try buffer_part(rt, chunk, 0, wanted);
            const rest = try buffer_part(rt, chunk, wanted, chunk_size);
            try node_shared.array_set(rt, buffer, 0, rest);
            _ = try node_shared.array_push(rt, parts, part);
            taken += wanted;
        }
    }
    const length = field_number(rt, record, "length");
    set_field_number(rt, record, "length", length - taken);
    try sync_readable_state(rt, holder);
    const state = field(rt, holder, "state");
    if (try node_shared.array_length(rt, parts) == 1) {
        return node_shared.array_at(rt, parts, 0);
    }
    return concat_buffers(rt, state, parts);
}

//
// Reads from the readable side as read(size) does: gives a chunk of the size
// asked for, the whole buffer when no size is given, one chunk in object mode, or
// null when the data is not there yet or the stream has ended. Asking for data
// calls _read when the buffer is below its highWaterMark, and reading the last of
// an ended stream queues its 'end' event.
//
pub fn readable_read(
    rt: *Runtime,
    state: Value,
    holder: Value,
    size_value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (size_value != undefined_value) {
        if (!value_module.is_number(size_value)) {
            return null_value;
        }
        const given = value_module.to_number_unchecked(size_value);
        if (std.math.isNan(given) or given < 0 or @floor(given) != given) {
            return null_value;
        }
    }
    set_field_bool(rt, record, "disturbed", true);
    if (field_bool(rt, holder, "destroyed") and field_number(rt, record, "length") == 0) {
        return null_value;
    }
    var size: f64 = -1;
    if (value_module.is_number(size_value)) {
        size = value_module.to_number_unchecked(size_value);
    }
    if (size == 0) {
        const mark = field_number(rt, record, "highWaterMark");
        if (field_number(rt, record, "length") < mark) {
            try call_read_impl(rt, state, holder, mark);
        }
        if (field_number(rt, record, "length") == 0 and field_bool(rt, record, "ended")) {
            try maybe_emit_end(rt, state, holder);
        }
        return null_value;
    }
    if (size > 0) {
        const mark = field_number(rt, record, "highWaterMark");
        if (size > mark) {
            set_field_number(rt, record, "highWaterMark", size);
            try sync_readable_state(rt, holder);
        }
    }
    var rounds: u64 = 0;
    while (rounds < 16) : (rounds += 1) {
        const length = field_number(rt, record, "length");
        const ended = field_bool(rt, record, "ended");
        const object_mode = field_bool(rt, record, "objectMode");
        var enough = length > 0;
        if (size > 0 and !object_mode and length < size and !ended) {
            enough = false;
        }
        if (enough) {
            const chunk = try readable_take_chunk(rt, state, holder, size);
            if (chunk != null_value) {
                set_field_bool(rt, record, "didRead", true);
                set_field_bool(rt, record, "emittedReadable", false);
                if (field(rt, record, "flowing") == false_value) {
                    const stream = field(rt, holder, "self");
                    if (try listener_count(rt, stream, "data") > 0) {
                        _ = try emit_event(rt, holder, "data", &.{chunk});
                    }
                }
                try readable_after_read(rt, state, holder);
                return chunk;
            }
            return null_value;
        }
        if (ended) {
            try maybe_emit_end(rt, state, holder);
            return null_value;
        }
        if (field_bool(rt, record, "reading")) {
            set_field_bool(rt, record, "needReadable", true);
            return null_value;
        }
        const mark = field_number(rt, record, "highWaterMark");
        var wanted = mark;
        if (size > 0) {
            wanted = size;
        }
        try call_read_impl(rt, state, holder, wanted);
        if (field_bool(rt, holder, "destroyed")) {
            return null_value;
        }
        if (field_number(rt, record, "length") == length and !field_bool(rt, record, "ended")) {
            set_field_bool(rt, record, "needReadable", true);
            return null_value;
        }
    }
    return null_value;
}

//
// Takes one chunk from the readable buffer for read: one object mode chunk as
// itself, up to `size` bytes or the whole buffer as a Buffer, decoded to a string
// when an encoding is set. Gives null when a decoder holds a partial character
// and the stream has not ended.
//
pub fn readable_take_chunk(
    rt: *Runtime,
    state: Value,
    holder: Value,
    size: f64,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    const buffer = field(rt, record, "buffer");
    assert(try node_shared.array_length(rt, buffer) > 0);
    if (field_bool(rt, record, "objectMode")) {
        const chunk = try array_shift(rt, buffer);
        const length = field_number(rt, record, "length");
        set_field_number(rt, record, "length", length - 1);
        try sync_readable_state(rt, holder);
        return chunk;
    }
    var count = try chunk_length(rt, try node_shared.array_at(rt, buffer, 0));
    if (size > 0 and size < count) {
        count = size;
    }
    if (size > 0) {
        const length = field_number(rt, record, "length");
        if (size < length) {
            count = size;
        } else {
            count = length;
        }
    }
    const decoder = field(rt, record, "decoder");
    var rounds: u64 = 0;
    while (rounds < 100000) : (rounds += 1) {
        const chunk = try readable_take_bytes(rt, holder, count);
        if (decoder == null_value) {
            return chunk;
        }
        const text = try call_method(rt, decoder, "write", &.{chunk});
        if (!value_module.is_string(text) or string.length_of(text) > 0) {
            return text;
        }
        if (field_number(rt, record, "length") == 0) {
            if (field_bool(rt, record, "ended")) {
                const tail = try call_method(rt, decoder, "end", &.{});
                if (value_module.is_string(tail) and string.length_of(tail) > 0) {
                    return tail;
                }
            }
            return null_value;
        }
        count = try chunk_length(rt, try node_shared.array_at(rt, buffer, 0));
    }
    return null_value;
}

//
// Follows a read that gave a chunk: asks _read for more when the buffer fell below
// its highWaterMark, queues 'readable' when a listener waits and data remains, and
// queues 'end' when the stream ended and its buffer is empty.
//
pub fn readable_after_read(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    const length = field_number(rt, record, "length");
    const mark = field_number(rt, record, "highWaterMark");
    if (length == 0 and field_bool(rt, record, "ended")) {
        try maybe_emit_end(rt, state, holder);
        return;
    }
    if (length < mark and !field_bool(rt, record, "ended")) {
        try call_read_impl(rt, state, holder, mark);
    }
    if (field_bool(rt, record, "needReadable")) {
        if (field_number(rt, record, "length") > 0 or field_bool(rt, record, "ended")) {
            if (!field_bool(rt, record, "emittedReadable")) {
                try queue_action(rt, state, holder, "emitReadable");
            }
        }
    }
}

//
// Queues the 'end' event when the readable side has ended, its buffer is empty and
// 'end' has not been emitted, as node emits it once the last data is read.
//
pub fn maybe_emit_end(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (!field_bool(rt, record, "ended")) {
        return;
    }
    if (field_number(rt, record, "length") > 0) {
        return;
    }
    if (field_bool(rt, record, "endEmitted")) {
        return;
    }
    if (field_bool(rt, record, "endScheduled")) {
        return;
    }
    set_field_bool(rt, record, "endScheduled", true);
    if (field_bool(rt, record, "needReadable") and !field_bool(rt, record, "emittedReadable")) {
        try queue_action(rt, state, holder, "emitReadable");
    }
    try queue_action(rt, state, holder, "emitEnd");
}

//
// Emits 'end', then ends the writable side of a duplex that does not allow half
// open, and destroys the stream when autoDestroy allows and both sides are done.
//
pub fn emit_end(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    if (record != undefined_value) {
        // endReadableNT: emits 'end' only when the stream has not errored or closed in
        // the meantime and no data came back with unshift.
        set_field_bool(rt, record, "endScheduled", false);
        if (field(rt, holder, "errored") != null_value or field_bool(rt, holder, "closeEmitted") or
            field_bool(rt, record, "endEmitted") or field_number(rt, record, "length") > 0)
        {
            return;
        }
        set_field_bool(rt, record, "endEmitted", true);
        set_field_bool(rt, record, "disturbed", true);
    }
    _ = try emit_event(rt, holder, "end", &.{});
    const writable = writable_record(rt, holder);
    if (writable != undefined_value) {
        const allow = field_bool(rt, holder, "allowHalfOpen");
        if (!allow and !field_bool(rt, writable, "ended")) {
            try writable_end(rt, state, holder, undefined_value, undefined_value, undefined_value);
        }
    }
    try maybe_auto_destroy(rt, state, holder);
}

//
// Destroys the stream when autoDestroy allows and every side it has is done: the
// readable side ended and emitted 'end', the writable side finished.
//
pub fn maybe_auto_destroy(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    if (!field_bool(rt, holder, "autoDestroy")) {
        return;
    }
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    const readable = readable_record(rt, holder);
    if (readable != undefined_value and !field_bool(rt, readable, "endEmitted")) {
        return;
    }
    const writable = writable_record(rt, holder);
    if (writable != undefined_value and !field_bool(rt, writable, "finished")) {
        return;
    }
    try destroy_stream(rt, state, holder, null_value, undefined_value);
}

//
// Flows a readable stream on one turn of the tick queue: reads chunks and emits
// 'data' with each until the buffer empties, the stream pauses or it ends, as
// node's flow loop does. Data pushed while flowing queues another turn.
//
pub fn flow_readable(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    set_field_bool(rt, record, "resumeScheduled", false);
    var rounds: u64 = 0;
    while (rounds < 100000) : (rounds += 1) {
        if (field(rt, record, "flowing") != true_value) {
            return;
        }
        if (field_bool(rt, holder, "destroyed")) {
            return;
        }
        const chunk = try readable_read(rt, state, holder, undefined_value);
        if (chunk == null_value) {
            return;
        }
        _ = try emit_event(rt, holder, "data", &.{chunk});
    }
}

//
// Emits 'readable' when data or the end of data is waiting and a listener asked
// for it, once until the next read, as node emits it.
//
pub fn emit_readable(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    _ = state;
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (field_bool(rt, record, "emittedReadable")) {
        return;
    }
    const length = field_number(rt, record, "length");
    if (length == 0 and !field_bool(rt, record, "ended")) {
        return;
    }
    set_field_bool(rt, record, "emittedReadable", true);
    _ = try emit_event(rt, holder, "readable", &.{});
}

//
// Resumes a readable stream: marks it flowing, emits 'resume' and queues a flow
// turn, as resume does. A stream already flowing is left alone.
//
pub fn readable_resume(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    if (field(rt, record, "flowing") != true_value) {
        // resume(): the stream flows only when nobody listens for 'readable'.
        set_field(rt, record, "flowing", if (field_bool(rt, record, "readableListening")) false_value else true_value);
        if (!field_bool(rt, record, "resumeScheduled")) {
            set_field_bool(rt, record, "resumeScheduled", true);
            try queue_action(rt, state, holder, "resumeFlow");
        }
    }
    set_field_bool(rt, record, "hasPaused", true);
    set_field_bool(rt, record, "paused", false);
}

//
// Pauses a readable stream: marks it not flowing and emits 'pause', as pause does.
// A stream already paused is left alone.
//
pub fn readable_pause(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (field(rt, record, "flowing") != false_value) {
        set_field(rt, record, "flowing", false_value);
        _ = try emit_event(rt, holder, "pause", &.{});
    }
    set_field_bool(rt, record, "hasPaused", true);
    set_field_bool(rt, record, "paused", true);
}

//
// Sets the encoding readable chunks are decoded to, through a StringDecoder that
// holds a character split across chunks, and returns the stream. A null encoding
// takes the decoder off, as setEncoding does.
//
pub fn readable_set_encoding(
    rt: *Runtime,
    state: Value,
    holder: Value,
    encoding: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (encoding == null_value or encoding == undefined_value) {
        set_field(rt, record, "decoder", null_value);
        set_field(rt, record, "encoding", null_value);
        return field(rt, holder, "self");
    }
    const name = try require_encoding(rt, encoding);
    const decoder_constructor = try node_shared.state_get(rt, state, "StringDecoder");
    const name_value = node_shared.text_value(rt, name);
    const decoder = try function.construct(
        rt,
        decoder_constructor,
        &.{name_value},
        decoder_constructor,
    );
    set_field(rt, record, "decoder", decoder);
    set_field(rt, record, "encoding", name_value);
    return field(rt, holder, "self");
}

//
// Returns whether the writable side wants more data written: its queued length is
// below its highWaterMark, which is what write gives its caller.
//
pub fn writable_wants_more(rt: *Runtime, holder: Value) bool {
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    const length = field_number(rt, record, "length");
    const mark = field_number(rt, record, "highWaterMark");
    return length < mark;
}

//
// Writes chunk `chunk` to the writable side of holder `holder`, in `encoding`
// when it is a string, calling `callback` when the chunk is written or fails, as
// write does. Returns whether the caller should write more before waiting for
// 'drain'. A null or wrongly typed chunk throws, as node throws it.
//
pub fn writable_write(
    rt: *Runtime,
    state: Value,
    holder: Value,
    chunk: Value,
    encoding: Value,
    callback: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    var write_callback = callback;
    if (!is_function(write_callback)) {
        write_callback = undefined_value;
    }
    if (chunk == null_value) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_STREAM_NULL_VALUES",
            "May not write null values to stream",
        );
    }
    if (field_bool(rt, record, "ended")) {
        if (!field_bool(rt, record, "finished") and !field_bool(rt, holder, "destroyed")) {
            set_field_bool(rt, holder, "writeAfterEndPending", true);
        }
        const made = try make_coded_error(
            rt,
            "Error",
            "ERR_STREAM_WRITE_AFTER_END",
            "write after end",
        );
        const task = make_record(rt);
        set_field(rt, task, "action", node_shared.text_value(rt, "writeAfterEnd"));
        set_field(rt, task, "holder", holder);
        set_field(rt, task, "callback", write_callback);
        set_field(rt, task, "error", made);
        try queue_task(rt, state, task);
        return false;
    }
    if (field_bool(rt, holder, "destroyed")) {
        if (is_function(write_callback)) {
            const made = try make_coded_error(
                rt,
                "Error",
                "ERR_STREAM_DESTROYED",
                "Cannot call write after a stream was destroyed",
            );
            const task = make_record(rt);
            set_field(rt, task, "action", node_shared.text_value(rt, "callCallback"));
            set_field(rt, task, "holder", holder);
            set_field(rt, task, "callback", write_callback);
            set_field(rt, task, "argument", made);
            try queue_task(rt, state, task);
        }
        return false;
    }
    const object_mode = field_bool(rt, record, "objectMode");
    var held_chunk = chunk;
    var held_encoding = node_shared.text_value(rt, "buffer");
    if (object_mode) {
        held_encoding = undefined_value;
    } else if (value_module.is_string(chunk)) {
        var encoding_name: []const u8 = "utf8";
        const default_encoding = field(rt, record, "defaultEncoding");
        if (value_module.is_string(default_encoding)) {
            encoding_name = string_latin1(rt, default_encoding);
        }
        if (encoding != undefined_value) {
            encoding_name = try require_encoding(rt, encoding);
        }
        if (field_bool(rt, record, "decodeStrings")) {
            held_chunk = try chunk_to_buffer(rt, state, chunk, encoding_name);
            held_encoding = node_shared.text_value(rt, "buffer");
        } else {
            held_encoding = node_shared.text_value(rt, encoding_name);
        }
    } else {
        const converted = try chunk_to_buffer(rt, state, chunk, "utf8");
        if (converted == undefined_value) {
            const expected = try text_array(rt, &.{
                "string", "Buffer", "TypedArray", "DataView",
            });
            return throw_invalid_arg_type(rt, state, "chunk", expected, chunk);
        }
        held_chunk = converted;
    }
    // A zero-length chunk goes through _write like any other, as node's writeOrBuffer sends
    // it, so a zlib stream's flush buffers reach its _transform.
    const size = try chunk_length(rt, held_chunk);
    const entry = make_record(rt);
    set_field(rt, entry, "chunk", held_chunk);
    set_field(rt, entry, "encoding", held_encoding);
    set_field(rt, entry, "callback", write_callback);
    var counted = size;
    if (object_mode) {
        counted = 1;
    }
    set_field_number(rt, entry, "size", counted);
    const buffer = field(rt, record, "buffer");
    _ = try node_shared.array_push(rt, buffer, entry);
    const length = field_number(rt, record, "length");
    set_field_number(rt, record, "length", length + counted);
    try sync_writable_state(rt, holder);
    try process_writable_queue(rt, state, holder);
    const wants_more = writable_wants_more(rt, holder);
    if (!wants_more) {
        set_field_bool(rt, record, "needDrain", true);
        try sync_writable_state(rt, holder);
    }
    return wants_more;
}

//
// Returns the Latin-1 text of a string value this module made, such as an encoding
// name it stored, for the places a Zig slice of it is needed.
//
pub fn string_latin1(rt: *Runtime, value: Value) []const u8 {
    assert(value_module.is_string(value));
    const units = string.units_of(rt, value);
    assert(units.latin1 != null);
    return units.latin1.?;
}

//
// Starts writing the queued chunks of the writable side when it is not already
// writing, corked, destroyed or still constructing: one chunk through _write, or
// every queued chunk through _writev when the stream gives one and more than one
// chunk waits, as node's writable code does.
//
pub fn process_writable_queue(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    if (field_bool(rt, holder, "destroyed") and !field_bool(rt, holder, "drainQueuedWrites")) {
        return;
    }
    if (!field_bool(rt, holder, "constructed")) {
        return;
    }
    if (field_bool(rt, record, "writing")) {
        return;
    }
    if (field_number(rt, record, "corked") > 0) {
        return;
    }
    const buffer = field(rt, record, "buffer");
    const count = try node_shared.array_length(rt, buffer);
    if (count == 0) {
        return;
    }
    const stream = field(rt, holder, "self");
    const writev_impl = try optional_property(rt, stream, "_writev");
    set_field_bool(rt, record, "writing", true);
    set_field_bool(rt, record, "sync", true);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    if (count > 1 and is_function(writev_impl)) {
        const entries = node_shared.make_array(rt);
        const callbacks = node_shared.make_array(rt);
        var total: f64 = 0;
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const entry = try node_shared.array_at(rt, buffer, index);
            const shown = object.create_plain_object(rt);
            const chunk = field(rt, entry, "chunk");
            node_shared.define_data(rt, shown, "chunk", chunk, attribute.default_data);
            const encoding = field(rt, entry, "encoding");
            node_shared.define_data(rt, shown, "encoding", encoding, attribute.default_data);
            _ = try node_shared.array_push(rt, entries, shown);
            _ = try node_shared.array_push(rt, callbacks, field(rt, entry, "callback"));
            total += field_number(rt, entry, "size");
        }
        set_field(rt, record, "buffer", node_shared.make_array(rt));
        set_field(rt, task, "callbacks", callbacks);
        set_field_number(rt, task, "size", total);
        const done = make_closure(rt, write_complete, "", 1, task);
        _ = call_value(rt, writev_impl, stream, &.{ entries, done }) catch |err| {
            set_field_bool(rt, record, "sync", false);
            set_field_bool(rt, record, "writing", false);
            return err;
        };
    } else {
        const entry = try array_shift(rt, buffer);
        set_field(rt, task, "callbacks", entry);
        set_field_number(rt, task, "size", field_number(rt, entry, "size"));
        const done = make_closure(rt, write_complete, "", 1, task);
        const write_impl = try optional_property(rt, stream, "_write");
        const chunk = field(rt, entry, "chunk");
        const encoding = field(rt, entry, "encoding");
        if (is_function(write_impl)) {
            _ = call_value(rt, write_impl, stream, &.{ chunk, encoding, done }) catch |err| {
                set_field_bool(rt, record, "sync", false);
                set_field_bool(rt, record, "writing", false);
                return err;
            };
        } else {
            set_field_bool(rt, record, "sync", false);
            set_field_bool(rt, record, "writing", false);
            return throw_coded_error(
                rt,
                "Error",
                "ERR_METHOD_NOT_IMPLEMENTED",
                "The _write() method is not implemented",
            );
        }
    }
    set_field_bool(rt, record, "sync", false);
    try sync_writable_state(rt, holder);
}

//
// Completes a write when the stream's _write or _writev function calls back, as
// node's write completion does.
//
pub fn write_complete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    if (field_bool(rt, task, "completed")) {
        return undefined_value;
    }
    try write_completed(rt, state, holder, task, argument(call, 0));
    return undefined_value;
}

//
// Finishes a completed write: counts its bytes out, queues its callback with the
// error it completed with, destroys the stream on an error, and otherwise starts
// the next queued write, emits 'drain' when the queue empties and finishes an end
// that waited.
//
pub fn write_completed(
    rt: *Runtime,
    state: Value,
    holder: Value,
    task: Value,
    error_value: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    if (field_bool(rt, task, "completed")) {
        return;
    }
    set_field_bool(rt, task, "completed", true);
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    set_field_bool(rt, record, "writing", false);
    const length = field_number(rt, record, "length");
    const size = field_number(rt, task, "size");
    set_field_number(rt, record, "length", length - size);
    try sync_writable_state(rt, holder);
    var failure = error_value;
    if (value_module.is_nullish(failure)) {
        failure = null_value;
    }
    const buffer = field(rt, record, "buffer");
    const queued = try node_shared.array_length(rt, buffer);
    var will_drain = false;
    if (failure == null_value and queued == 0 and !field_bool(rt, record, "ended")) {
        if (field_bool(rt, record, "needDrain")) {
            will_drain = true;
        }
    }
    if (will_drain) {
        set_field_bool(rt, record, "needDrain", false);
        try queue_action(rt, state, holder, "emitDrain");
    }
    const callbacks = field(rt, task, "callbacks");
    if (object.is_array(callbacks)) {
        const count = try node_shared.array_length(rt, callbacks);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const callback = try node_shared.array_at(rt, callbacks, index);
            try queue_write_callback(rt, state, holder, callback, failure);
        }
    } else {
        const callback = field(rt, callbacks, "callback");
        try queue_write_callback(rt, state, holder, callback, failure);
    }
    if (failure != null_value) {
        set_field_bool(rt, holder, "drainQueuedWrites", true);
        try destroy_stream(rt, state, holder, failure, undefined_value);
        try process_writable_queue(rt, state, holder);
        return;
    }
    if (field_bool(rt, holder, "destroyed")) {
        if (!field_bool(rt, holder, "drainQueuedWrites")) {
            try fail_queued_writes(rt, state, holder);
        } else if (queued > 0) {
            try process_writable_queue(rt, state, holder);
        }
        return;
    }
    try process_writable_queue(rt, state, holder);
    if (!field_bool(rt, record, "writing")) {
        if (try node_shared.array_length(rt, buffer) == 0) {
            try maybe_finish_writable(rt, state, holder);
        }
    }
}

//
// Queues a write callback on the tick queue with the error its write completed
// with, null when it completed cleanly, as node calls write callbacks after
// the current turn.
//
pub fn queue_write_callback(
    rt: *Runtime,
    state: Value,
    holder: Value,
    callback: Value,
    failure: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    if (!is_function(callback)) {
        return;
    }
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "callCallback"));
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "callback", callback);
    set_field(rt, task, "argument", failure);
    try queue_task(rt, state, task);
}

//
// Ends the writable side, writing a last chunk first when one is given and calling
// `callback` when the stream finishes, as end does. Ending a stream that already
// ended calls the callback with ERR_STREAM_ALREADY_FINISHED.
//
pub fn writable_end(
    rt: *Runtime,
    state: Value,
    holder: Value,
    chunk: Value,
    encoding: Value,
    callback: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    var end_callback = callback;
    if (!is_function(end_callback)) {
        end_callback = undefined_value;
    }
    if (field_bool(rt, record, "ended")) {
        if (chunk != undefined_value and chunk != null_value) {
            _ = try writable_write(rt, state, holder, chunk, encoding, undefined_value);
        }
        if (is_function(end_callback)) {
            if (field_bool(rt, record, "finished")) {
                const task = make_record(rt);
                set_field(rt, task, "action", node_shared.text_value(rt, "callCallback"));
                set_field(rt, task, "holder", holder);
                set_field(rt, task, "callback", end_callback);
                set_field(rt, task, "argument", undefined_value);
                try queue_task(rt, state, task);
            } else {
                const late = field(rt, record, "lateEndCallbacks");
                _ = try node_shared.array_push(rt, late, end_callback);
            }
        }
        return;
    }
    if (chunk != undefined_value and chunk != null_value) {
        _ = try writable_write(rt, state, holder, chunk, encoding, undefined_value);
    }
    set_field_bool(rt, record, "ending", true);
    set_field_bool(rt, record, "ended", true);
    set_field(rt, record, "finalCallback", end_callback);
    if (field_number(rt, record, "corked") > 0) {
        set_field_number(rt, record, "corked", 0);
        try sync_writable_state(rt, holder);
        try process_writable_queue(rt, state, holder);
    }
    try maybe_finish_writable(rt, state, holder);
}

//
// Finishes an ended writable side whose queue is empty: calls its _final function
// when it gives one, then emits 'prefinish', calls the end callback and emits
// 'finish', as node finishes a stream.
//
pub fn maybe_finish_writable(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    if (!field_bool(rt, record, "ended") or field_bool(rt, record, "finished")) {
        return;
    }
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    if (!field_bool(rt, holder, "constructed")) {
        return;
    }
    if (field_bool(rt, record, "writing")) {
        return;
    }
    const buffer = field(rt, record, "buffer");
    if (try node_shared.array_length(rt, buffer) > 0) {
        try process_writable_queue(rt, state, holder);
        return;
    }
    if (field_bool(rt, record, "finalCalled")) {
        return;
    }
    set_field_bool(rt, record, "finalCalled", true);
    const stream = field(rt, holder, "self");
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    const done = make_closure(rt, final_complete, "", 1, task);
    const final_impl = try optional_property(rt, stream, "_final");
    if (is_function(final_impl)) {
        _ = call_value(rt, final_impl, stream, &.{done}) catch {
            const thrown = promise.take_exception(rt);
            try final_completed(rt, state, holder, thrown);
            return;
        };
    } else {
        try final_completed(rt, state, holder, null_value);
    }
}

//
// Completes a writable finish when the stream's _final function calls back.
//
pub fn final_complete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    try final_completed(rt, state, holder, argument(call, 0));
    return undefined_value;
}

//
// Finishes the writable side with `error`: on an error the stream is destroyed
// with it, and cleanly it emits 'prefinish', calls the end callback, emits
// 'finish', ends the readable side of a duplex that does not allow half open, and
// destroys the stream when autoDestroy allows and both sides are done.
//
pub fn final_completed(
    rt: *Runtime,
    state: Value,
    holder: Value,
    error_value: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    if (field_bool(rt, record, "finished")) {
        return;
    }
    var failure = error_value;
    if (value_module.is_nullish(failure)) {
        failure = null_value;
    }
    if (failure != null_value) {
        try destroy_stream(rt, state, holder, failure, undefined_value);
        return;
    }
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    try queue_action(rt, state, holder, "emitFinish");
}

//
// Emits 'prefinish' and 'finish' on one turn of the tick queue, calling the end
// callbacks between them, as node finishes a writable side after its _final
// function completes. A stream destroyed in the meantime keeps its end callbacks
// for the 'close' turn.
//
pub fn emit_finish(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    if (field_bool(rt, record, "finished")) {
        return;
    }
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    if (field_bool(rt, holder, "writeAfterEndPending")) {
        try queue_action(rt, state, holder, "emitFinish");
        return;
    }
    set_field_bool(rt, record, "prefinished", true);
    _ = try emit_event(rt, holder, "prefinish", &.{});
    set_field_bool(rt, record, "finished", true);
    const stream = field(rt, holder, "self");
    const callback = field(rt, record, "finalCallback");
    set_field(rt, record, "finalCallback", null_value);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, stream, &.{});
    }
    const late = field(rt, record, "lateEndCallbacks");
    if (object.is_array(late)) {
        set_field(rt, record, "lateEndCallbacks", node_shared.make_array(rt));
        const count = try node_shared.array_length(rt, late);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const late_callback = try node_shared.array_at(rt, late, index);
            if (is_function(late_callback)) {
                _ = try call_value(rt, late_callback, stream, &.{});
            }
        }
    }
    _ = try emit_event(rt, holder, "finish", &.{});
    try maybe_auto_destroy(rt, state, holder);
}

//
// Corks the writable side, holding its queued writes until uncork, as cork does.
//
pub fn writable_cork(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    const corked = field_number(rt, record, "corked");
    set_field_number(rt, record, "corked", corked + 1);
    try sync_writable_state(rt, holder);
}

//
// Uncorks the writable side once, starting its queued writes when the cork count
// reaches zero, as uncork does.
//
pub fn writable_uncork(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    const corked = field_number(rt, record, "corked");
    if (corked > 0) {
        set_field_number(rt, record, "corked", corked - 1);
    }
    try sync_writable_state(rt, holder);
    if (field_number(rt, record, "corked") == 0) {
        try process_writable_queue(rt, state, holder);
        try maybe_finish_writable(rt, state, holder);
    }
}

//
// Pipes the readable side of holder `holder` into destination `dest`, as pipe
// does: data is written to the destination, the source pauses when a write fills
// the destination and resumes on its 'drain', and the destination ends when the
// source ends unless the options say not to. Returns the destination.
//
pub fn readable_pipe(
    rt: *Runtime,
    state: Value,
    holder: Value,
    dest: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    const dest_on = try property(rt, dest, "on");
    if (!is_function(dest_on)) {
        return errors.throw_type_error(rt, "dest.on is not a function");
    }
    const stream = field(rt, holder, "self");
    const pipe_record = make_record(rt);
    set_field(rt, pipe_record, "state", state);
    set_field(rt, pipe_record, "holder", holder);
    set_field(rt, pipe_record, "dest", dest);
    var end_dest = true;
    const end_option = try option_of(rt, options, "end");
    if (end_option != undefined_value) {
        end_dest = conversions.to_boolean(end_option);
    }
    set_field_bool(rt, pipe_record, "endDest", end_dest);
    set_field_bool(rt, pipe_record, "awaitingDrain", false);
    const on_data = make_closure(rt, pipe_on_data, "ondata", 1, pipe_record);
    set_field(rt, pipe_record, "onData", on_data);
    const on_end = make_closure(rt, pipe_on_end, "onend", 0, pipe_record);
    set_field(rt, pipe_record, "onEnd", on_end);
    const on_drain = make_closure(rt, pipe_on_drain, "ondrain", 0, pipe_record);
    set_field(rt, pipe_record, "onDrain", on_drain);
    const on_error = make_closure(rt, pipe_on_error, "onerror", 1, pipe_record);
    set_field(rt, pipe_record, "onError", on_error);
    const on_close = make_closure(rt, pipe_on_close, "onclose", 0, pipe_record);
    set_field(rt, pipe_record, "onClose", on_close);
    const records = pipe_records(rt, record);
    _ = try node_shared.array_push(rt, records, pipe_record);
    try sync_pipe_dests(rt, holder);
    _ = try call_method(rt, stream, "on", &.{ node_shared.text_value(rt, "data"), on_data });
    _ = try call_method(rt, dest, "on", &.{ node_shared.text_value(rt, "drain"), on_drain });
    if (end_dest) {
        _ = try call_method(rt, stream, "once", &.{ node_shared.text_value(rt, "end"), on_end });
    }
    _ = try call_method(rt, dest, "on", &.{ node_shared.text_value(rt, "error"), on_error });
    _ = try call_method(rt, dest, "on", &.{ node_shared.text_value(rt, "close"), on_close });
    const dest_emit = try optional_property(rt, dest, "emit");
    if (is_function(dest_emit)) {
        _ = try call_value(rt, dest_emit, dest, &.{ node_shared.text_value(rt, "pipe"), stream });
    }
    if (field(rt, record, "flowing") != true_value) {
        try readable_resume(rt, state, holder);
    }
    return dest;
}

//
// Returns the array of pipe records of a readable record, making it when the
// stream is first piped.
//
pub fn pipe_records(rt: *Runtime, record: Value) Value {
    assert(value_module.is_object(record));
    const existing = field(rt, record, "pipeRecords");
    if (value_module.is_object(existing)) {
        return existing;
    }
    const made = node_shared.make_array(rt);
    set_field(rt, record, "pipeRecords", made);
    assert(value_module.is_object(made));
    return made;
}

//
// Writes the destinations of a readable stream's pipes into its pipes array, which
// _readableState exposes, in the order they were piped.
//
pub fn sync_pipe_dests(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    const dests = node_shared.make_array(rt);
    const records = pipe_records(rt, record);
    const count = try node_shared.array_length(rt, records);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const pipe_record = try node_shared.array_at(rt, records, index);
        _ = try node_shared.array_push(rt, dests, field(rt, pipe_record, "dest"));
    }
    set_field(rt, record, "pipes", dests);
    try sync_readable_state(rt, holder);
}

//
// Writes one chunk a pipe received to its destination, pausing the source when the
// write fills the destination until it drains, as node's pipe data listener does.
//
pub fn pipe_on_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const pipe_record = held_of(call);
    const state = field(rt, pipe_record, "state");
    const holder = field(rt, pipe_record, "holder");
    const dest = field(rt, pipe_record, "dest");
    assert(value_module.is_object(holder));
    const chunk = argument(call, 0);
    const result = try call_method(rt, dest, "write", &.{chunk});
    if (result == false_value) {
        set_field_bool(rt, pipe_record, "awaitingDrain", true);
        try readable_pause(rt, holder);
    }
    _ = state;
    return undefined_value;
}

//
// Ends a pipe's destination when its source ends, as node's pipe end listener
// does.
//
pub fn pipe_on_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const pipe_record = held_of(call);
    const dest = field(rt, pipe_record, "dest");
    assert(value_module.is_object(dest));
    const end = try optional_property(rt, dest, "end");
    if (is_function(end)) {
        _ = try call_value(rt, end, dest, &.{});
    }
    return undefined_value;
}

//
// Resumes a pipe's source when its destination drains and no other destination
// still waits, as node's pipe drain listener does.
//
pub fn pipe_on_drain(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const pipe_record = held_of(call);
    const state = field(rt, pipe_record, "state");
    const holder = field(rt, pipe_record, "holder");
    assert(value_module.is_object(holder));
    set_field_bool(rt, pipe_record, "awaitingDrain", false);
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    const records = pipe_records(rt, record);
    const count = try node_shared.array_length(rt, records);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const other = try node_shared.array_at(rt, records, index);
        if (field_bool(rt, other, "awaitingDrain")) {
            return undefined_value;
        }
    }
    if (field(rt, record, "flowing") == false_value) {
        try readable_resume(rt, state, holder);
    }
    return undefined_value;
}

//
// Unpipes a destination that errored, as node's pipe error listener does, leaving
// the error for the destination's own listeners.
//
pub fn pipe_on_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const pipe_record = held_of(call);
    const state = field(rt, pipe_record, "state");
    const holder = field(rt, pipe_record, "holder");
    const dest = field(rt, pipe_record, "dest");
    assert(value_module.is_object(holder));
    try readable_unpipe(rt, state, holder, dest);
    return undefined_value;
}

//
// Unpipes a destination that closed, as node's pipe close listener does.
//
pub fn pipe_on_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const pipe_record = held_of(call);
    const state = field(rt, pipe_record, "state");
    const holder = field(rt, pipe_record, "holder");
    const dest = field(rt, pipe_record, "dest");
    assert(value_module.is_object(holder));
    try readable_unpipe(rt, state, holder, dest);
    return undefined_value;
}

//
// Takes destination `dest` out of the readable side's pipes, or every destination
// when `dest` is undefined, removing the pipe listeners and emitting 'unpipe' on
// each destination taken out, as unpipe does. The source pauses when no pipe and
// no data listener remains.
//
pub fn readable_unpipe(
    rt: *Runtime,
    state: Value,
    holder: Value,
    dest: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    const stream = field(rt, holder, "self");
    const records = pipe_records(rt, record);
    var index: u64 = 0;
    var removed_any = false;
    while (index < try node_shared.array_length(rt, records)) {
        const pipe_record = try node_shared.array_at(rt, records, index);
        const pipe_dest = field(rt, pipe_record, "dest");
        if (dest != undefined_value and pipe_dest != dest) {
            index += 1;
            continue;
        }
        _ = try node_shared.array_remove_at(rt, records, index);
        removed_any = true;
        const on_data = field(rt, pipe_record, "onData");
        _ = try call_method(rt, stream, "removeListener", &.{
            node_shared.text_value(rt, "data"), on_data,
        });
        const on_end = field(rt, pipe_record, "onEnd");
        _ = try call_method(rt, stream, "removeListener", &.{
            node_shared.text_value(rt, "end"), on_end,
        });
        const on_drain = field(rt, pipe_record, "onDrain");
        _ = try call_method(rt, pipe_dest, "removeListener", &.{
            node_shared.text_value(rt, "drain"), on_drain,
        });
        const on_error = field(rt, pipe_record, "onError");
        _ = try call_method(rt, pipe_dest, "removeListener", &.{
            node_shared.text_value(rt, "error"), on_error,
        });
        const on_close = field(rt, pipe_record, "onClose");
        _ = try call_method(rt, pipe_dest, "removeListener", &.{
            node_shared.text_value(rt, "close"), on_close,
        });
        const dest_emit = try optional_property(rt, pipe_dest, "emit");
        if (is_function(dest_emit)) {
            const info = object.create_plain_object(rt);
            node_shared.define_data(rt, info, "hasUnpiped", false_value, attribute.default_data);
            _ = try call_value(rt, dest_emit, pipe_dest, &.{
                node_shared.text_value(rt, "unpipe"), stream, info,
            });
        }
        if (dest != undefined_value) {
            break;
        }
    }
    try sync_pipe_dests(rt, holder);
    if (removed_any and try node_shared.array_length(rt, records) == 0) {
        if (try listener_count(rt, stream, "data") == 0) {
            try readable_pause(rt, holder);
        }
    }
}

//
// Runs one queued task on the tick queue, by the action its record names: flowing
// a readable stream, emitting its 'readable', 'end', 'error' and 'close' or
// 'drain' events, calling a callback, or destroying a stream with an error.
//
pub fn run_task(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    if (field_is_text(rt, task, "action", "flow")) {
        try flow_readable(rt, state, holder);
    } else if (field_is_text(rt, task, "action", "resumeFlow")) {
        const record = readable_record(rt, holder);
        if (record != undefined_value) {
            set_field_bool(rt, record, "resumeScheduled", false);
        }
        _ = try emit_event(rt, holder, "resume", &.{});
        try flow_readable(rt, state, holder);
    } else if (field_is_text(rt, task, "action", "emitFinish")) {
        try emit_finish(rt, state, holder);
    } else if (field_is_text(rt, task, "action", "emitReadable")) {
        try emit_readable(rt, state, holder);
    } else if (field_is_text(rt, task, "action", "updateReadableListening")) {
        try update_readable_listening(rt, state, holder);
    } else if (field_is_text(rt, task, "action", "emitEnd")) {
        try emit_end(rt, state, holder);
    } else if (field_is_text(rt, task, "action", "emitErrorClose")) {
        try emit_error_close(rt, state, holder);
    } else if (field_is_text(rt, task, "action", "emitDrain")) {
        _ = try emit_event(rt, holder, "drain", &.{});
    } else if (field_is_text(rt, task, "action", "callCallback")) {
        const callback = field(rt, task, "callback");
        const stream = field(rt, holder, "self");
        const given = field(rt, task, "argument");
        _ = try call_value(rt, callback, stream, &.{given});
    } else if (field_is_text(rt, task, "action", "writeAfterEnd")) {
        const callback = field(rt, task, "callback");
        const failure = field(rt, task, "error");
        set_field_bool(rt, holder, "writeAfterEndPending", false);
        if (is_function(callback)) {
            const stream = field(rt, holder, "self");
            _ = try call_value(rt, callback, stream, &.{failure});
        }
        const writable = writable_record(rt, holder);
        if (writable != undefined_value and !field_bool(rt, writable, "finished")) {
            const end_callback = field(rt, writable, "finalCallback");
            if (is_function(end_callback)) {
                set_field(rt, writable, "finalCallback", null_value);
                const stream = field(rt, holder, "self");
                _ = try call_value(rt, end_callback, stream, &.{});
            }
        }
        try destroy_stream(rt, state, holder, failure, undefined_value);
    } else if (field_is_text(rt, task, "action", "destroyWith")) {
        const failure = field(rt, task, "error");
        try destroy_stream(rt, state, holder, failure, undefined_value);
    } else if (field_is_text(rt, task, "action", "helperRead")) {
        const helper = field(rt, task, "helper");
        const fake_call: NativeCall = .{
            .callee = make_closure(rt, noop_function, "", 0, helper),
            .this = field(rt, holder, "self"),
            .arguments = &.{},
            .new_target = undefined_value,
        };
        _ = try helper_read(rt, &fake_call);
    } else if (field_is_text(rt, task, "action", "emitEvent")) {
        const name = field(rt, task, "name");
        const given = field(rt, task, "argument");
        const stream = field(rt, holder, "self");
        _ = try call_method(rt, stream, "emit", &.{ name, given });
    }
    return undefined_value;
}

//
// Writes one chunk through a transform stream, as Transform.prototype._write does:
// calls the stream's _transform with the chunk and a callback that pushes the
// transformed data to the readable side and completes the write, holding the
// write callback while the readable side is full.
//
pub fn transform_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try require_holder(rt, state, call.this);
    assert(value_module.is_object(holder));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "writeCallback", argument(call, 2));
    const done = make_closure(rt, transform_callback, "", 2, task);
    const stream = field(rt, holder, "self");
    const transform_impl = try optional_property(rt, stream, "_transform");
    if (!is_function(transform_impl)) {
        return throw_coded_error(
            rt,
            "Error",
            "ERR_METHOD_NOT_IMPLEMENTED",
            "The _transform() method is not implemented",
        );
    }
    _ = try call_value(rt, transform_impl, stream, &.{
        argument(call, 0), argument(call, 1), done,
    });
    return undefined_value;
}

//
// Completes a transform write when _transform calls back: pushes the data it gave
// to the readable side and completes the write, or holds the write callback until
// the readable side is read when the push filled it. An error destroys the stream
// through the write callback.
//
pub fn transform_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    if (field_bool(rt, task, "completed")) {
        return undefined_value;
    }
    set_field_bool(rt, task, "completed", true);
    const write_callback = field(rt, task, "writeCallback");
    const failure = argument(call, 0);
    if (!value_module.is_nullish(failure)) {
        _ = try call_value(rt, write_callback, call.this, &.{failure});
        return undefined_value;
    }
    const data = argument(call, 1);
    var wants_more = true;
    if (data != undefined_value and data != null_value) {
        wants_more = try readable_add_chunk(rt, state, holder, data, undefined_value, false);
    }
    if (wants_more) {
        _ = try call_value(rt, write_callback, field(rt, holder, "self"), &.{});
    } else {
        set_field(rt, holder, "heldWriteCallback", write_callback);
    }
    return undefined_value;
}

//
// Reads from a transform stream, as Transform.prototype._read does: releases a
// write callback held while the readable side was full.
//
pub fn transform_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try require_holder(rt, state, call.this);
    assert(value_module.is_object(holder));
    const held = field(rt, holder, "heldWriteCallback");
    if (is_function(held)) {
        set_field(rt, holder, "heldWriteCallback", null_value);
        _ = try call_value(rt, held, call.this, &.{});
    }
    return undefined_value;
}

//
// Finishes a transform stream, as Transform.prototype._final does: calls the
// stream's _flush when it gives one, pushes the data it gives, ends the readable
// side and completes the finish.
//
pub fn transform_final(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try require_holder(rt, state, call.this);
    assert(value_module.is_object(holder));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "finalCallback", argument(call, 0));
    const stream = field(rt, holder, "self");
    const flush_impl = try optional_property(rt, stream, "_flush");
    if (is_function(flush_impl)) {
        const done = make_closure(rt, flush_callback, "", 2, task);
        _ = try call_value(rt, flush_impl, stream, &.{done});
    } else {
        try flush_completed(rt, state, holder, task, null_value, undefined_value);
    }
    return undefined_value;
}

//
// Completes a transform finish when _flush calls back, with the data it gave.
//
pub fn flush_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    try flush_completed(rt, state, holder, task, argument(call, 0), argument(call, 1));
    return undefined_value;
}

//
// Ends a transform stream's readable side after its flush: pushes the flushed
// data and the end of data, then completes the finish with any error the flush
// gave.
//
pub fn flush_completed(
    rt: *Runtime,
    state: Value,
    holder: Value,
    task: Value,
    error_value: Value,
    data: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    if (field_bool(rt, task, "completed")) {
        return;
    }
    set_field_bool(rt, task, "completed", true);
    const final_callback = field(rt, task, "finalCallback");
    if (!value_module.is_nullish(error_value)) {
        if (is_function(final_callback)) {
            _ = try call_value(rt, final_callback, field(rt, holder, "self"), &.{error_value});
        } else {
            // final() run from prefinish has no callback: node's destroys the stream with
            // the error.
            try destroy_stream(rt, state, holder, error_value, undefined_value);
        }
        return;
    }
    if (data != undefined_value and data != null_value) {
        _ = try readable_add_chunk(rt, state, holder, data, undefined_value, false);
    }
    try readable_end_of_data(rt, state, holder);
    if (is_function(final_callback)) {
        _ = try call_value(rt, final_callback, field(rt, holder, "self"), &.{});
    }
}

//
// Passes a chunk through unchanged, as PassThrough.prototype._transform does.
//
pub fn passthrough_transform(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const callback = argument(call, 2);
    if (!is_function(callback)) {
        return errors.throw_type_error(rt, "callback is not a function");
    }
    _ = try call_value(rt, callback, call.this, &.{ null_value, argument(call, 0) });
    return undefined_value;
}

//
// Throws node's ERR_METHOD_NOT_IMPLEMENTED for _transform, as
// Transform.prototype._transform does when a subclass gives none.
//
pub fn transform_not_implemented(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return throw_coded_error(
        rt,
        "Error",
        "ERR_METHOD_NOT_IMPLEMENTED",
        "The _transform() method is not implemented",
    );
}

//
// Returns the `this` a stream constructor runs with: the object a `new` call made,
// the call's own `this` when a subclass function calls the constructor on itself,
// or a fresh object with the constructor's prototype when the constructor is
// called with no receiver, as Readable(options) gives an instance.
//
pub fn stream_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try node_shared.begin_construct(rt, call);
    if (made != undefined_value) {
        assert(value_module.is_object(made));
        return made;
    }
    if (value_module.is_object(call.this)) {
        const global = runtime_state.intrinsic(rt, .global_object);
        if (call.this != global) {
            return call.this;
        }
    }
    const prototype = try property(rt, call.callee, "prototype");
    assert(value_module.is_object(prototype));
    return object.create_object(rt, prototype);
}

//
// Returns the shared state and holder a stream method call runs with, throwing
// when the receiver is not a stream this module made.
//
pub fn holder_from_call(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = node_shared.state_of(call);
    const holder = try require_holder(rt, state, call.this);
    assert(value_module.is_object(holder));
    return holder;
}

//
// Stream(options): sets the receiver up as an EventEmitter with no readable or
// writable side, as the base class of the stream classes does.
//
pub fn stream_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try stream_this(rt, call);
    if (try holder_of(rt, state, stream) == undefined_value) {
        _ = try init_stream(rt, state, stream, "stream", argument(call, 0), false, false);
    }
    return stream;
}

//
// Readable(options): sets the receiver up as a readable stream with the options'
// read, destroy and construct functions, encoding and highWaterMark.
//
pub fn readable_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try stream_this(rt, call);
    if (try holder_of(rt, state, stream) == undefined_value) {
        _ = try init_stream(rt, state, stream, "readable", argument(call, 0), true, false);
    }
    return stream;
}

//
// Writable(options): sets the receiver up as a writable stream with the options'
// write, writev, final, destroy and construct functions and highWaterMark.
//
pub fn writable_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try stream_this(rt, call);
    if (try holder_of(rt, state, stream) == undefined_value) {
        _ = try init_stream(rt, state, stream, "writable", argument(call, 0), false, true);
    }
    return stream;
}

//
// Duplex(options): sets the receiver up as a stream with both sides and the
// allowHalfOpen option, as node's duplex class does.
//
pub fn duplex_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try stream_this(rt, call);
    if (try holder_of(rt, state, stream) == undefined_value) {
        _ = try init_stream(rt, state, stream, "duplex", argument(call, 0), true, true);
    }
    return stream;
}

//
// Transform(options): sets the receiver up as a duplex whose writable side feeds
// its readable side through the options' transform and flush functions.
//
pub fn transform_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try stream_this(rt, call);
    if (try holder_of(rt, state, stream) == undefined_value) {
        _ = try init_stream(rt, state, stream, "transform", argument(call, 0), true, true);
        // node's Transform does this.on('prefinish', prefinish), so a subclass that replaces
        // _final, as zlib's streams do, still has its _flush called.
        _ = try call_method(rt, stream, "on", &.{ node_shared.text_value(rt, "prefinish"), try node_shared.state_get(rt, state, "transformPrefinish") });
    }
    return stream;
}

//
// node's Transform prefinish(): when the stream's _final is not Transform's own, runs
// Transform's final without a callback: the stream's _flush, then the end of the readable
// side.
//
pub fn transform_prefinish(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = call.this;
    const own_final = try optional_property(rt, stream, "_final");
    if (own_final == try node_shared.state_get(rt, state, "transformFinal")) {
        return undefined_value;
    }
    const holder = try require_holder(rt, state, stream);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "finalCallback", undefined_value);
    const flush_impl = try optional_property(rt, stream, "_flush");
    if (is_function(flush_impl) and !field_bool(rt, holder, "destroyed")) {
        const done = make_closure(rt, flush_callback, "", 2, task);
        _ = try call_value(rt, flush_impl, stream, &.{done});
    } else {
        try flush_completed(rt, state, holder, task, null_value, undefined_value);
    }
    return undefined_value;
}

//
// PassThrough(options): sets the receiver up as a transform that passes its
// chunks through unchanged.
//
pub fn passthrough_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try stream_this(rt, call);
    if (try holder_of(rt, state, stream) == undefined_value) {
        _ = try init_stream(rt, state, stream, "passthrough", argument(call, 0), true, true);
    }
    return stream;
}

//
// ReadableState(options) and WritableState(options): the constructors of the state
// objects a stream exposes, which node gives for a program to read the name of.
//
pub fn state_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Gives undefined for the default _read, which a subclass or the read option
// replaces; a readable stream with neither errors when data is asked for, through
// the check readable_read makes of the prototype it inherits this from.
//
pub fn readable_default_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of(rt, state, call.this);
    if (holder != undefined_value) {
        const made = try make_coded_error(
            rt,
            "Error",
            "ERR_METHOD_NOT_IMPLEMENTED",
            "The _read() method is not implemented",
        );
        try destroy_stream(rt, state, holder, made, undefined_value);
    }
    return undefined_value;
}

//
// Throws node's ERR_METHOD_NOT_IMPLEMENTED for _write, as
// Writable.prototype._write does when a subclass gives none.
//
pub fn writable_default_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return throw_coded_error(
        rt,
        "Error",
        "ERR_METHOD_NOT_IMPLEMENTED",
        "The _write() method is not implemented",
    );
}

//
// Completes a destroy with the error it was given, as the default _destroy of
// every stream class does.
//
pub fn default_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const callback = argument(call, 1);
    if (!is_function(callback)) {
        // Node's default _destroy calls cb(err), which throws for anything but a function.
        return errors.throw_type_error(rt, "cb is not a function");
    }
    _ = try call_value(rt, callback, call.this, &.{argument(call, 0)});
    return undefined_value;
}

//
// Returns the stream to use again after a destroy, as _undestroy does.
//
pub fn undestroy_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_from_call(rt, call);
    try undestroy_stream(rt, holder);
    return undefined_value;
}

//
// Destroys the stream with the error given, calling the callback given when the
// destroy completes, and returns the stream, as destroy does.
//
pub fn destroy_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    var error_value = argument(call, 0);
    var callback = argument(call, 1);
    if (is_function(error_value)) {
        callback = error_value;
        error_value = undefined_value;
    }
    try destroy_stream(rt, state, holder, error_value, callback);
    return call.this;
}

//
// Pushes a chunk to the readable side, or ends it with null, and returns whether
// the stream wants more data, as push does.
//
pub fn push_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const wants = try readable_add_chunk(
        rt,
        state,
        holder,
        argument(call, 0),
        argument(call, 1),
        false,
    );
    if (wants) {
        return true_value;
    }
    return false_value;
}

//
// Puts a chunk back at the front of the readable buffer and returns whether the
// stream wants more data, as unshift does. A null chunk and an unshift after the
// end give false and change no state, as node gives them.
//
pub fn unshift_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (argument(call, 0) == null_value) {
        return false_value;
    }
    if (field_bool(rt, record, "endEmitted")) {
        return false_value;
    }
    if (field_bool(rt, record, "ended")) {
        set_field_bool(rt, record, "ended", false);
    }
    const wants = try readable_add_chunk(
        rt,
        state,
        holder,
        argument(call, 0),
        argument(call, 1),
        true,
    );
    if (wants) {
        return true_value;
    }
    return false_value;
}

//
// Returns whether the readable stream is paused, as isPaused does: true only when
// flowing was set false by pause or a readable listener.
//
pub fn is_paused_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_from_call(rt, call);
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    if (field(rt, record, "flowing") == false_value) {
        return true_value;
    }
    return false_value;
}

//
// Sets the encoding readable chunks are decoded to and returns the stream, as
// setEncoding does.
//
pub fn set_encoding_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    return readable_set_encoding(rt, state, holder, argument(call, 0));
}

//
// Reads a chunk from the readable stream, of the size given or the whole buffer,
// or null when no data is ready, as read does.
//
pub fn read_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    return readable_read(rt, state, holder, argument(call, 0));
}

//
// Pipes the readable stream into the destination given and returns the
// destination, as pipe does.
//
pub fn pipe_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    return readable_pipe(rt, state, holder, argument(call, 0), argument(call, 1));
}

//
// Takes a destination out of the stream's pipes, or every destination, and returns
// the stream, as unpipe does.
//
pub fn unpipe_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    try readable_unpipe(rt, state, holder, argument(call, 0));
    return call.this;
}

//
// Resumes the readable stream and returns it, as resume does.
//
pub fn resume_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    try readable_resume(rt, state, holder);
    return call.this;
}

//
// Pauses the readable stream and returns it, as pause does.
//
pub fn pause_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_from_call(rt, call);
    try readable_pause(rt, holder);
    return call.this;
}

//
// Adds a listener through EventEmitter and then applies the readable rules node
// applies: a data listener resumes a stream that was not paused, and a readable
// listener pauses it and asks for data. Returns the stream, as on does.
//
pub fn readable_on_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    try emitter_add_listener(rt, state, call.this, argument(call, 0), argument(call, 1), false);
    try readable_listener_added(rt, state, holder, argument(call, 0));
    return call.this;
}

//
// Removes a listener through EventEmitter and pauses the stream when its last
// data listener goes and no pipe remains, as removeListener does on a readable
// stream. Returns the stream.
//
pub fn readable_remove_listener_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    try emitter_remove_listener(rt, state, call.this, argument(call, 0), argument(call, 1));
    try readable_listener_removed(rt, state, holder, argument(call, 0));
    return call.this;
}

//
// Removes listeners through EventEmitter and pauses the stream when no data
// listener remains, as removeAllListeners does on a readable stream. Returns the
// stream.
//
pub fn readable_remove_all_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = try property(rt, emitter, "prototype");
    const method = try property(rt, prototype, "removeAllListeners");
    _ = try call_value(rt, method, call.this, call.arguments);
    try readable_listener_removed(rt, state, holder, argument(call, 0));
    return call.this;
}

//
// Adds a listener to an emitter through EventEmitter.prototype.addListener, or
// prependListener when `prepend` is set, so a stream's own on method does not run
// twice for one call.
//
pub fn emitter_add_listener(
    rt: *Runtime,
    state: Value,
    stream: Value,
    event: Value,
    listener: Value,
    prepend: bool,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(stream));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = try property(rt, emitter, "prototype");
    var name: []const u8 = "addListener";
    if (prepend) {
        name = "prependListener";
    }
    const method = try property(rt, prototype, name);
    _ = try call_value(rt, method, stream, &.{ event, listener });
}

//
// Removes a listener from an emitter through
// EventEmitter.prototype.removeListener.
//
pub fn emitter_remove_listener(
    rt: *Runtime,
    state: Value,
    stream: Value,
    event: Value,
    listener: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(stream));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = try property(rt, emitter, "prototype");
    const method = try property(rt, prototype, "removeListener");
    _ = try call_value(rt, method, stream, &.{ event, listener });
}

//
// Applies node's readable rules after a listener was added: a data listener
// resumes a stream whose flow was never decided, and a readable listener marks
// the stream paused, asks _read for data and queues 'readable' when data waits.
//
pub fn readable_listener_added(
    rt: *Runtime,
    state: Value,
    holder: Value,
    event: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    if (record == undefined_value) {
        return;
    }
    const stream = field(rt, holder, "self");
    if (value_module.is_string(event) and string.equals_latin1(rt, event, "data")) {
        // Readable.prototype.on('data'): resume() unless the stream was paused, with
        // readableListening brought up to date so resume() does not flow while a
        // 'readable' listener is there.
        if (try listener_count(rt, stream, "readable") > 0) set_field_bool(rt, record, "readableListening", true);
        if (field(rt, record, "flowing") != false_value) {
            try readable_resume(rt, state, holder);
        }
    } else if (value_module.is_string(event) and string.equals_latin1(rt, event, "readable")) {
        if (field_bool(rt, record, "endEmitted") or field_bool(rt, record, "readableListening")) {
            return;
        }
        set_field_bool(rt, record, "readableListening", true);
        set_field(rt, record, "flowing", false_value);
        set_field_bool(rt, record, "emittedReadable", false);
        set_field_bool(rt, record, "needReadable", true);
        const mark = field_number(rt, record, "highWaterMark");
        if (field_number(rt, record, "length") < mark) {
            try call_read_impl(rt, state, holder, mark);
        }
        if (field_number(rt, record, "length") > 0 or field_bool(rt, record, "ended")) {
            if (!field_bool(rt, record, "emittedReadable")) {
                try queue_action(rt, state, holder, "emitReadable");
            }
        }
    }
}

//
// Pauses a readable stream whose data listeners are gone and which has no pipes,
// as node pauses it when the last data listener is removed.
//
pub fn readable_listener_removed(rt: *Runtime, state: Value, holder: Value, event: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const record = readable_record(rt, holder);
    if (record == undefined_value) {
        return;
    }
    // Readable.prototype.removeListener and removeAllListeners: taking a 'readable'
    // listener off (or every listener) brings readableListening up to date on the next
    // tick, so a once('readable') cycle keeps working. Taking 'data' listeners off does
    // not pause the stream.
    if (event == undefined_value or (value_module.is_string(event) and string.equals_latin1(rt, event, "readable"))) {
        try queue_action(rt, state, holder, "updateReadableListening");
    }
}

//
// updateReadableListening(self): readableListening from the listener count, then the
// stream flows if a resume is pending, resumes if 'data' listeners are there, or drops
// its flowing mode when nobody listens for 'readable' either.
//
pub fn update_readable_listening(rt: *Runtime, state: Value, holder: Value) Thrown!void {
    const record = readable_record(rt, holder);
    if (record == undefined_value) {
        return;
    }
    const stream = field(rt, holder, "self");
    const listening = try listener_count(rt, stream, "readable") > 0;
    set_field_bool(rt, record, "readableListening", listening);
    if (field_bool(rt, record, "hasPaused") and !field_bool(rt, record, "paused") and field_bool(rt, record, "resumeScheduled")) {
        set_field(rt, record, "flowing", true_value);
    } else if (try listener_count(rt, stream, "data") > 0) {
        try readable_resume(rt, state, holder);
    } else if (!listening) {
        set_field(rt, record, "flowing", null_value);
    }
}

//
// Wraps an old-style stream so its data, end and error events feed this readable
// stream, and returns this stream, as wrap does.
//
pub fn wrap_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    try wrap_old_stream(rt, state, holder, argument(call, 0));
    return call.this;
}

//
// Feeds an old-style stream into a readable holder: its data is pushed, its end
// ends the readable side, and its error destroys it, as wrap wires them.
//
pub fn wrap_old_stream(rt: *Runtime, state: Value, holder: Value, old: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    const on_data = make_closure(rt, wrap_on_data, "ondata", 1, task);
    const on_end = make_closure(rt, wrap_on_end, "onend", 0, task);
    const on_error = make_closure(rt, wrap_on_error, "onerror", 1, task);
    _ = try call_method(rt, old, "on", &.{ node_shared.text_value(rt, "data"), on_data });
    _ = try call_method(rt, old, "on", &.{ node_shared.text_value(rt, "end"), on_end });
    _ = try call_method(rt, old, "on", &.{ node_shared.text_value(rt, "error"), on_error });
}

//
// Pushes a chunk an old-style stream emitted into the readable stream wrapping it.
//
pub fn wrap_on_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    _ = try readable_add_chunk(rt, state, holder, argument(call, 0), undefined_value, false);
    return undefined_value;
}

//
// Ends the readable stream wrapping an old-style stream when the old stream ends.
//
pub fn wrap_on_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    try readable_end_of_data(rt, state, holder);
    return undefined_value;
}

//
// Destroys the readable stream wrapping an old-style stream with the old stream's
// error.
//
pub fn wrap_on_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    try destroy_stream(rt, state, holder, argument(call, 0), undefined_value);
    return undefined_value;
}

//
// Writes a chunk to the writable stream and returns whether it wants more, as
// write does. The encoding and callback arguments may be given in either of the
// forms node allows.
//
pub fn write_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    var encoding = argument(call, 1);
    var callback = argument(call, 2);
    if (is_function(encoding)) {
        callback = encoding;
        encoding = undefined_value;
    }
    const wants = try writable_write(rt, state, holder, argument(call, 0), encoding, callback);
    if (wants) {
        return true_value;
    }
    return false_value;
}

//
// Corks the writable stream and returns undefined, as cork does.
//
pub fn cork_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_from_call(rt, call);
    try writable_cork(rt, holder);
    return undefined_value;
}

//
// Uncorks the writable stream and returns undefined, as uncork does.
//
pub fn uncork_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    try writable_uncork(rt, state, holder);
    return undefined_value;
}

//
// Sets the encoding string writes use when they name none, and returns the stream,
// as setDefaultEncoding does.
//
pub fn set_default_encoding_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_from_call(rt, call);
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    const name = try require_encoding(rt, argument(call, 0));
    set_field(rt, record, "defaultEncoding", node_shared.text_value(rt, name));
    return call.this;
}

//
// Ends the writable stream, writing a last chunk first when one is given, and
// returns the stream, as end does. The chunk, encoding and callback arguments may
// be given in any of the forms node allows.
//
pub fn end_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    var chunk = argument(call, 0);
    var encoding = argument(call, 1);
    var callback = argument(call, 2);
    if (is_function(chunk)) {
        callback = chunk;
        chunk = undefined_value;
        encoding = undefined_value;
    } else if (is_function(encoding)) {
        callback = encoding;
        encoding = undefined_value;
    }
    try writable_end(rt, state, holder, chunk, encoding, callback);
    return call.this;
}

//
// Throws node's ERR_STREAM_CANNOT_PIPE error event for a writable stream piped
// from, as Writable.prototype.pipe does: the error is emitted on the stream on the
// tick queue and the stream is returned.
//
pub fn writable_pipe_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const made = try make_coded_error(
        rt,
        "Error",
        "ERR_STREAM_CANNOT_PIPE",
        "Cannot pipe, not readable",
    );
    try destroy_stream(rt, state, holder, made, undefined_value);
    return call.this;
}

//
// Pipes a legacy stream into the destination given through its data and end
// events, as Stream.prototype.pipe does for a stream with no readable side of its
// own, and returns the destination.
//
pub fn stream_pipe_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    if (readable_record(rt, holder) != undefined_value) {
        return readable_pipe(rt, state, holder, argument(call, 0), argument(call, 1));
    }
    const dest = argument(call, 0);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "dest", dest);
    const on_data = make_closure(rt, legacy_pipe_on_data, "ondata", 1, task);
    const on_end = make_closure(rt, pipe_on_end, "onend", 0, task);
    _ = try call_method(rt, call.this, "on", &.{ node_shared.text_value(rt, "data"), on_data });
    _ = try call_method(rt, call.this, "once", &.{ node_shared.text_value(rt, "end"), on_end });
    const dest_emit = try optional_property(rt, dest, "emit");
    if (is_function(dest_emit)) {
        _ = try call_value(
            rt,
            dest_emit,
            dest,
            &.{ node_shared.text_value(rt, "pipe"), call.this },
        );
    }
    return dest;
}

//
// Writes a chunk a legacy stream emitted to its pipe destination.
//
pub fn legacy_pipe_on_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const dest = field(rt, task, "dest");
    assert(value_module.is_object(dest));
    _ = try call_method(rt, dest, "write", &.{argument(call, 0)});
    return undefined_value;
}

//
// Returns the event names the stream holds listeners for, through
// EventEmitter.prototype.eventNames, as Stream.prototype.eventNames does.
//
pub fn stream_event_names_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const prototype = try property(rt, emitter, "prototype");
    const method = try property(rt, prototype, "eventNames");
    return call_value(rt, method, call.this, &.{});
}

//
// Returns the value of stream state property `name` for holder `holder`, which
// the accessors node puts on the stream prototypes read: the readable and
// writable state readings, destroyed, closed and errored.
//
pub fn stream_state_value(rt: *Runtime, holder: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(holder));
    const readable = readable_record(rt, holder);
    const writable = writable_record(rt, holder);
    if (std.mem.eql(u8, name, "destroyed")) {
        return bool_value(field_bool(rt, holder, "destroyed"));
    }
    if (std.mem.eql(u8, name, "closed")) {
        return bool_value(field_bool(rt, holder, "closed"));
    }
    if (std.mem.eql(u8, name, "errored")) {
        return field(rt, holder, "errored");
    }
    if (readable != undefined_value) {
        if (std.mem.eql(u8, name, "readable")) {
            const ended = field_bool(rt, readable, "endEmitted");
            const destroyed = field_bool(rt, holder, "destroyed");
            return bool_value(!ended and !destroyed);
        }
        if (std.mem.eql(u8, name, "readableDidRead")) {
            return bool_value(field_bool(rt, readable, "didRead"));
        }
        if (std.mem.eql(u8, name, "readableAborted")) {
            return bool_value(field_bool(rt, readable, "aborted"));
        }
        if (std.mem.eql(u8, name, "readableHighWaterMark")) {
            return value_module.from_number(field_number(rt, readable, "highWaterMark"));
        }
        if (std.mem.eql(u8, name, "readableBuffer")) {
            const exposed = field(rt, readable, "stateObject");
            return property(rt, exposed, "buffer");
        }
        if (std.mem.eql(u8, name, "readableFlowing")) {
            return field(rt, readable, "flowing");
        }
        if (std.mem.eql(u8, name, "readableLength")) {
            return value_module.from_number(field_number(rt, readable, "length"));
        }
        if (std.mem.eql(u8, name, "readableObjectMode")) {
            return bool_value(field_bool(rt, readable, "objectMode"));
        }
        if (std.mem.eql(u8, name, "readableEncoding")) {
            return field(rt, readable, "encoding");
        }
        if (std.mem.eql(u8, name, "readableEnded")) {
            return bool_value(field_bool(rt, readable, "endEmitted"));
        }
    }
    if (writable != undefined_value) {
        if (std.mem.eql(u8, name, "writable")) {
            const ended = field_bool(rt, writable, "ended");
            const destroyed = field_bool(rt, holder, "destroyed");
            return bool_value(!ended and !destroyed);
        }
        if (std.mem.eql(u8, name, "writableFinished")) {
            return bool_value(field_bool(rt, writable, "finished"));
        }
        if (std.mem.eql(u8, name, "writableObjectMode")) {
            return bool_value(field_bool(rt, writable, "objectMode"));
        }
        if (std.mem.eql(u8, name, "writableBuffer")) {
            return writable_buffer_value(rt, holder);
        }
        if (std.mem.eql(u8, name, "writableEnded")) {
            return bool_value(field_bool(rt, writable, "ended"));
        }
        if (std.mem.eql(u8, name, "writableNeedDrain")) {
            return bool_value(field_bool(rt, writable, "needDrain"));
        }
        if (std.mem.eql(u8, name, "writableHighWaterMark")) {
            return value_module.from_number(field_number(rt, writable, "highWaterMark"));
        }
        if (std.mem.eql(u8, name, "writableCorked")) {
            return value_module.from_number(field_number(rt, writable, "corked"));
        }
        if (std.mem.eql(u8, name, "writableLength")) {
            return value_module.from_number(field_number(rt, writable, "length"));
        }
        if (std.mem.eql(u8, name, "writableAborted")) {
            return bool_value(field_bool(rt, writable, "aborted"));
        }
    }
    return undefined_value;
}

//
// Returns the boolean value of `value`, true or false as a JavaScript value.
//
pub fn bool_value(value: bool) Value {
    if (value) {
        return true_value;
    }
    return false_value;
}

//
// Returns the writable buffer as node exposes it: an array of objects holding each
// queued chunk, its encoding and its callback, in queue order.
//
pub fn writable_buffer_value(rt: *Runtime, holder: Value) Thrown!Value {
    assert(value_module.is_object(holder));
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    const shown = node_shared.make_array(rt);
    const buffer = field(rt, record, "buffer");
    const count = try node_shared.array_length(rt, buffer);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, buffer, index);
        const item = object.create_plain_object(rt);
        node_shared.define_data(
            rt,
            item,
            "chunk",
            field(rt, entry, "chunk"),
            attribute.default_data,
        );
        const encoding = field(rt, entry, "encoding");
        node_shared.define_data(rt, item, "encoding", encoding, attribute.default_data);
        const callback = field(rt, entry, "callback");
        node_shared.define_data(rt, item, "callback", callback, attribute.default_data);
        _ = try node_shared.array_push(rt, shown, item);
    }
    assert(value_module.is_object(shown));
    return shown;
}

//
// Makes the getter body for stream state property `name`, which reads the holder
// of its receiver and gives the property's value, or undefined for a receiver that
// is not a stream this module made.
//
pub fn state_getter(comptime name: []const u8) define.NativeBody {
    const Getter = struct {
        //
        // Gives the value of the state property this getter was made for.
        //
        pub fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call);
            const holder = try holder_of(rt, state, call.this);
            if (holder == undefined_value) {
                return undefined_value;
            }
            return stream_state_value(rt, holder, name);
        }
    };
    return Getter.body;
}

//
// Sets readableFlowing, as its setter does: a true value resumes the stream, a
// false value pauses it, and null leaves its flow undecided.
//
pub fn readable_flowing_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const record = readable_record(rt, holder);
    assert(record != undefined_value);
    const given = argument(call, 0);
    if (given == null_value) {
        set_field(rt, record, "flowing", null_value);
    } else if (conversions.to_boolean(given)) {
        try readable_resume(rt, state, holder);
    } else {
        try readable_pause(rt, holder);
    }
    return undefined_value;
}

//
// Sets destroyed, as its setter does: a true value destroys the stream and a false
// value returns it to use.
//
pub fn destroyed_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    if (conversions.to_boolean(argument(call, 0))) {
        try destroy_stream(rt, state, holder, null_value, undefined_value);
    } else {
        try undestroy_stream(rt, holder);
    }
    return undefined_value;
}

//
// Sets writable, as its setter does: a false value marks the writable side ended,
// which is how node's own code closes it.
//
pub fn writable_setter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_from_call(rt, call);
    const record = writable_record(rt, holder);
    assert(record != undefined_value);
    if (!conversions.to_boolean(argument(call, 0))) {
        set_field_bool(rt, record, "ended", true);
    }
    return undefined_value;
}

//
// Makes node's AbortError for an aborted stream operation: a DOMException named
// AbortError with code ABORT_ERR, as addAbortSignal and iteration break give.
//
pub fn make_abort_error(rt: *Runtime) Thrown!Value {
    const constructor = try node_shared.read_global(rt, "DOMException");
    const message = node_shared.text_value(rt, "The operation was aborted");
    const name = node_shared.text_value(rt, "AbortError");
    const made = try function.construct(rt, constructor, &.{ message, name }, constructor);
    assert(value_module.is_object(made));
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, "ABORT_ERR"),
        attribute.default_data,
    );
    return made;
}

//
// Makes an async iterator over the readable stream holder `holder` belongs to, as
// iterator(options) and Symbol.asyncIterator give: next reads chunks, return
// destroys the stream unless destroyOnReturn is false, and throw destroys it with
// the error given.
//
pub fn make_stream_iterator(
    rt: *Runtime,
    state: Value,
    holder: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const record = make_record(rt);
    set_field(rt, record, "state", state);
    set_field(rt, record, "holder", holder);
    var destroy_on_return = true;
    const option = try option_of(rt, options, "destroyOnReturn");
    if (option != undefined_value) {
        destroy_on_return = conversions.to_boolean(option);
    }
    set_field_bool(rt, record, "destroyOnReturn", destroy_on_return);
    set_field_bool(rt, record, "finished", false);
    set_field(rt, record, "pending", null_value);
    const stream = field(rt, holder, "self");
    const noop = make_closure(rt, noop_function, "", 0, record);
    _ = try call_method(rt, stream, "on", &.{ node_shared.text_value(rt, "error"), noop });
    const iterator = object.create_plain_object(rt);
    const next = make_closure(rt, iterator_next, "next", 0, record);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    const return_function = make_closure(rt, iterator_return, "return", 1, record);
    node_shared.define_data(rt, iterator, "return", return_function, attribute.default_data);
    const throw_function = make_closure(rt, iterator_throw, "throw", 1, record);
    node_shared.define_data(rt, iterator, "throw", throw_function, attribute.default_data);
    const async_iterator = make_closure(rt, iterator_self, "[Symbol.asyncIterator]", 0, iterator);
    const key = runtime_state.well_known_symbol(rt, .async_iterator);
    object.define_property_with_attributes(
        rt,
        iterator,
        key,
        async_iterator,
        attribute.writable | attribute.configurable,
    );
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// Gives the iterator itself, as an async iterator's Symbol.asyncIterator does.
//
pub fn iterator_self(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const iterator = held_of(call);
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// Makes an iterator result object { value, done } in that property order.
//
pub fn iterator_result(rt: *Runtime, value: Value, done: bool) Value {
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "value", value, attribute.default_data);
    node_shared.define_data(rt, made, "done", bool_value(done), attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Reads the next chunk for a stream iterator, as next does: a promise for the
// chunk, for done at the end, or rejected with the stream's error. When no chunk
// is ready the promise waits for 'readable', 'end', 'error' or 'close'.
//
pub fn iterator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    assert(value_module.is_object(holder));
    if (field_bool(rt, record, "finished")) {
        return promise_resolve(rt, iterator_result(rt, undefined_value, true));
    }
    const errored = field(rt, holder, "errored");
    if (errored != null_value) {
        set_field_bool(rt, record, "finished", true);
        return promise_reject(rt, errored);
    }
    const chunk = try readable_read(rt, state, holder, undefined_value);
    if (chunk != null_value) {
        return promise_resolve(rt, iterator_result(rt, chunk, false));
    }
    const readable = readable_record(rt, holder);
    assert(readable != undefined_value);
    if (field_bool(rt, readable, "endEmitted") or field_bool(rt, holder, "destroyed")) {
        set_field_bool(rt, record, "finished", true);
        const failure = field(rt, holder, "errored");
        if (failure != null_value) {
            return promise_reject(rt, failure);
        }
        return promise_resolve(rt, iterator_result(rt, undefined_value, true));
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "record", record);
    const executor = make_closure(rt, iterator_wait_executor, "", 2, task);
    return promise_construct(rt, executor);
}

//
// Waits for a stream iterator's next chunk: keeps the promise's resolve and reject
// and listens once for the events that can give a chunk, the end or an error.
//
pub fn iterator_wait_executor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    const holder = field(rt, record, "holder");
    assert(value_module.is_object(holder));
    set_field(rt, task, "resolve", argument(call, 0));
    set_field(rt, task, "reject", argument(call, 1));
    set_field(rt, record, "pending", task);
    const stream = field(rt, holder, "self");
    const wake = make_closure(rt, iterator_wake, "", 0, task);
    set_field(rt, task, "wake", wake);
    const names = [_][]const u8{ "readable", "end", "error", "close" };
    for (names) |name| {
        _ = try call_method(rt, stream, "once", &.{ node_shared.text_value(rt, name), wake });
    }
    return undefined_value;
}

//
// Wakes a waiting stream iterator when its stream can give a chunk, has ended or
// has errored, settling the promise next gave with the outcome.
//
pub fn iterator_wake(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const record = field(rt, task, "record");
    const holder = field(rt, record, "holder");
    assert(value_module.is_object(holder));
    if (field(rt, record, "pending") != task) {
        return undefined_value;
    }
    set_field(rt, record, "pending", null_value);
    const stream = field(rt, holder, "self");
    const wake = field(rt, task, "wake");
    const names = [_][]const u8{ "readable", "end", "error", "close" };
    for (names) |name| {
        _ = try call_method(rt, stream, "removeListener", &.{
            node_shared.text_value(rt, name), wake,
        });
    }
    const resolve = field(rt, task, "resolve");
    const reject = field(rt, task, "reject");
    const errored = field(rt, holder, "errored");
    if (errored != null_value) {
        set_field_bool(rt, record, "finished", true);
        _ = try call_value(rt, reject, undefined_value, &.{errored});
        return undefined_value;
    }
    const chunk = try readable_read(rt, state, holder, undefined_value);
    if (chunk != null_value) {
        _ = try call_value(rt, resolve, undefined_value, &.{
            iterator_result(rt, chunk, false),
        });
        return undefined_value;
    }
    const readable = readable_record(rt, holder);
    assert(readable != undefined_value);
    if (field_bool(rt, readable, "endEmitted") or field_bool(rt, holder, "destroyed")) {
        set_field_bool(rt, record, "finished", true);
        _ = try call_value(rt, resolve, undefined_value, &.{
            iterator_result(rt, undefined_value, true),
        });
        return undefined_value;
    }
    const executor = make_closure(rt, iterator_wait_executor, "", 2, task);
    const waiting = try promise_construct(rt, executor);
    _ = try call_method(rt, waiting, "then", &.{ resolve, reject });
    return undefined_value;
}

//
// Ends a stream iterator early, as return does: destroys the stream with an
// AbortError unless destroyOnReturn is false, and gives a promise for done with
// the value given.
//
pub fn iterator_return(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    assert(value_module.is_object(holder));
    set_field_bool(rt, record, "finished", true);
    if (field_bool(rt, record, "destroyOnReturn") and !field_bool(rt, holder, "destroyed")) {
        const stream = field(rt, holder, "self");
        if (try listener_count(rt, stream, "error") == 0) {
            const task = make_record(rt);
            const noop = make_closure(rt, noop_function, "", 0, task);
            _ = try call_method(rt, stream, "once", &.{
                node_shared.text_value(rt, "error"), noop,
            });
        }
        const failure = try make_abort_error(rt);
        try destroy_stream(rt, state, holder, failure, undefined_value);
    }
    return promise_resolve(rt, iterator_result(rt, argument(call, 0), true));
}

//
// Gives undefined, for a listener that only keeps an 'error'
// event from going unhandled.
//
pub fn noop_function(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// Ends a stream iterator with an error, as throw does: destroys the stream with
// the error and gives a promise rejected with it.
//
pub fn iterator_throw(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = held_of(call);
    const state = field(rt, record, "state");
    const holder = field(rt, record, "holder");
    assert(value_module.is_object(holder));
    set_field_bool(rt, record, "finished", true);
    try destroy_stream(rt, state, holder, argument(call, 0), undefined_value);
    return promise_reject(rt, argument(call, 0));
}

//
// Gives an async iterator over the stream, as iterator(options) and
// Symbol.asyncIterator do.
//
pub fn iterator_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    return make_stream_iterator(rt, state, holder, argument(call, 0));
}

//
// Makes a readable stream of kind readable with the options record fields given,
// for the streams this module makes itself, such as Readable.from and the iterator
// helpers. The options object is built from the record's option fields.
//
pub fn make_readable_with_options(
    rt: *Runtime,
    state: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "Readable");
    const made = try function.construct(rt, constructor, &.{options}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes an options object holding the fields of record `fields` whose names are
// listed, for passing to a stream constructor this module calls.
//
pub fn options_from_record(
    rt: *Runtime,
    fields: Value,
    names: []const []const u8,
) Thrown!Value {
    assert(value_module.is_object(fields));
    const options = object.create_plain_object(rt);
    for (names) |name| {
        const value = field(rt, fields, name);
        if (value != undefined_value) {
            node_shared.define_data(rt, options, name, value, attribute.default_data);
        }
    }
    assert(value_module.is_object(options));
    return options;
}

//
// Returns an async iterator for `iterable`, which may be an async iterable, a sync
// iterable or an iterator itself, or undefined when it is none of those.
//
pub fn async_iterator_of(rt: *Runtime, iterable: Value) Thrown!Value {
    if (!value_module.is_object(iterable)) {
        return undefined_value;
    }
    const async_key = runtime_state.well_known_symbol(rt, .async_iterator);
    const async_method = try object.get_property(rt, iterable, async_key);
    if (is_function(async_method)) {
        const made = try call_value(rt, async_method, iterable, &.{});
        assert(value_module.is_object(made));
        return made;
    }
    const sync_key = runtime_state.well_known_symbol(rt, .iterator);
    const sync_method = try object.get_property(rt, iterable, sync_key);
    if (is_function(sync_method)) {
        const made = try call_value(rt, sync_method, iterable, &.{});
        assert(value_module.is_object(made));
        return made;
    }
    const next = try optional_property(rt, iterable, "next");
    if (is_function(next)) {
        return iterable;
    }
    return undefined_value;
}

//
// Makes a readable stream from an iterable, as Readable.from does: object mode
// with a highWaterMark of one unless the options say otherwise, each value a
// chunk, a string or Buffer as one chunk, and the iterator closed when the stream
// is destroyed early.
//
pub fn readable_from(rt: *Runtime, state: Value, iterable: Value, options: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    var object_mode = true;
    const mode_option = try option_of(rt, options, "objectMode");
    if (mode_option != undefined_value) {
        object_mode = conversions.to_boolean(mode_option);
    }
    var mark: f64 = 1;
    if (value_module.is_string(iterable) or try is_buffer(rt, state, iterable)) {
        mark = 16;
        set_field(rt, task, "single", iterable);
        set_field_bool(rt, task, "singleDone", false);
    } else {
        const iterator = try async_iterator_of(rt, iterable);
        if (iterator == undefined_value) {
            const expected = try text_array(rt, &.{"Iterable"});
            return throw_invalid_arg_type(rt, state, "iterable", expected, iterable);
        }
        set_field(rt, task, "iterator", iterator);
        set_field(rt, task, "single", null_value);
    }
    const mark_option = try option_of(rt, options, "highWaterMark");
    if (mark_option != undefined_value) {
        mark = try option_high_water_mark(rt, state, options, "highWaterMark", mark);
    }
    set_field_bool(rt, task, "pulling", false);
    set_field_bool(rt, task, "done", false);
    const read_impl = make_closure(rt, from_read, "read", 0, task);
    const destroy_impl = make_closure(rt, from_destroy, "destroy", 2, task);
    const made_options = object.create_plain_object(rt);
    node_shared.define_data(rt, made_options, "objectMode", bool_value(object_mode), 7);
    const mark_value = value_module.from_number(mark);
    node_shared.define_data(rt, made_options, "highWaterMark", mark_value, 7);
    node_shared.define_data(rt, made_options, "read", read_impl, 7);
    node_shared.define_data(rt, made_options, "destroy", destroy_impl, 7);
    const encoding = try option_of(rt, options, "encoding");
    if (encoding != undefined_value) {
        node_shared.define_data(rt, made_options, "encoding", encoding, 7);
    }
    const signal = try option_of(rt, options, "signal");
    if (signal != undefined_value) {
        node_shared.define_data(rt, made_options, "signal", signal, 7);
    }
    const stream = try make_readable_with_options(rt, state, made_options);
    const holder = try holder_of(rt, state, stream);
    set_field(rt, task, "holder", holder);
    return stream;
}

//
// Pulls the next value of a Readable.from stream when it is read: pushes the
// single string or Buffer, or the iterator's next value, ends at its end, and
// destroys the stream with an error the iterator throws or a null value gives.
//
pub fn from_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    if (field_bool(rt, task, "done") or field_bool(rt, task, "pulling")) {
        return undefined_value;
    }
    const single = field(rt, task, "single");
    if (single != null_value) {
        if (!field_bool(rt, task, "singleDone")) {
            set_field_bool(rt, task, "singleDone", true);
            _ = try readable_add_chunk(rt, state, holder, single, undefined_value, false);
        }
        set_field_bool(rt, task, "done", true);
        try readable_end_of_data(rt, state, holder);
        return undefined_value;
    }
    set_field_bool(rt, task, "pulling", true);
    const iterator = field(rt, task, "iterator");
    const next = try property(rt, iterator, "next");
    const result = call_value(rt, next, iterator, &.{}) catch {
        const thrown = promise.take_exception(rt);
        set_field_bool(rt, task, "pulling", false);
        try destroy_stream(rt, state, holder, thrown, undefined_value);
        return undefined_value;
    };
    const promised = try promise_resolve(rt, result);
    const on_value = make_closure(rt, from_next_value, "", 1, task);
    const on_error = make_closure(rt, from_next_error, "", 1, task);
    _ = try call_method(rt, promised, "then", &.{ on_value, on_error });
    return undefined_value;
}

//
// Pushes the value a Readable.from iterator gave, ends the stream at its end, and
// destroys it when the value is null, which no stream can hold.
//
pub fn from_next_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    set_field_bool(rt, task, "pulling", false);
    if (field_bool(rt, holder, "destroyed")) {
        return undefined_value;
    }
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        set_field_bool(rt, task, "done", true);
        try readable_end_of_data(rt, state, holder);
        return undefined_value;
    }
    const value = try optional_property(rt, result, "value");
    if (value == null_value) {
        const made = try make_coded_error(
            rt,
            "TypeError",
            "ERR_STREAM_NULL_VALUES",
            "May not write null values to stream",
        );
        try destroy_stream(rt, state, holder, made, undefined_value);
        return undefined_value;
    }
    _ = try readable_add_chunk(rt, state, holder, value, undefined_value, false);
    return undefined_value;
}

//
// Destroys a Readable.from stream with the error its iterator rejected with.
//
pub fn from_next_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    set_field_bool(rt, task, "pulling", false);
    try destroy_stream(rt, state, holder, argument(call, 0), undefined_value);
    return undefined_value;
}

//
// Destroys a Readable.from stream, closing its iterator first when the stream is
// destroyed before the iterator ended, as node closes it.
//
pub fn from_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const callback = argument(call, 1);
    if (!is_function(callback)) {
        return errors.throw_type_error(rt, "callback is not a function");
    }
    const iterator = field(rt, task, "iterator");
    if (value_module.is_object(iterator) and !field_bool(rt, task, "done")) {
        const return_method = try optional_property(rt, iterator, "return");
        if (is_function(return_method)) {
            const result = call_value(rt, return_method, iterator, &.{}) catch {
                _ = promise.take_exception(rt);
                _ = try call_value(rt, callback, call.this, &.{argument(call, 0)});
                return undefined_value;
            };
            const promised = try promise_resolve(rt, result);
            const done_task = make_record(rt);
            set_field(rt, done_task, "callback", callback);
            set_field(rt, done_task, "error", argument(call, 0));
            set_field(rt, done_task, "stream", call.this);
            const on_done = make_closure(rt, from_destroy_done, "", 0, done_task);
            _ = try call_method(rt, promised, "then", &.{ on_done, on_done });
            return undefined_value;
        }
    }
    _ = try call_value(rt, callback, call.this, &.{argument(call, 0)});
    return undefined_value;
}

//
// Completes a Readable.from destroy once its iterator has closed.
//
pub fn from_destroy_done(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const callback = field(rt, task, "callback");
    const stream = field(rt, task, "stream");
    assert(is_function(callback));
    _ = try call_value(rt, callback, stream, &.{field(rt, task, "error")});
    return undefined_value;
}

//
// Gives a readable stream from the iterable given, as Readable.from does.
//
pub fn readable_from_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return readable_from(rt, state, argument(call, 0), argument(call, 1));
}

//
// Gives a readable stream wrapping the old-style stream given, as Readable.wrap
// does.
//
pub fn readable_wrap_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const options = argument(call, 1);
    const stream = try make_readable_with_options(rt, state, options);
    const holder = try holder_of(rt, state, stream);
    try wrap_old_stream(rt, state, holder, argument(call, 0));
    return stream;
}

//
// Gives the list a readable stream's buffer holds, as Readable._fromList does for
// node's own code: a readable stream holding the chunks of the list given.
//
pub fn readable_from_list(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const list = argument(call, 0);
    const stream = try readable_from(rt, state, list, argument(call, 1));
    assert(value_module.is_object(stream));
    return stream;
}

//
// Returns whether `value` is an instance of the web stream class the shared state
// holds under `name`.
//
pub fn is_web_stream(rt: *Runtime, state: Value, name: []const u8, value: Value) Thrown!bool {
    assert(name.len > 0);
    const class = try node_shared.state_get(rt, state, name);
    const given = try operators.instance_of(rt, value, class);
    assert(given == true or given == false);
    return given;
}

//
// Throws ERR_INVALID_ARG_TYPE for argument `name`, which had to be an instance of
// the class `expected_name` and was `received`.
//
pub fn throw_not_instance(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected_name: []const u8,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(expected_name.len > 0);
    const expected = try text_array(rt, &.{expected_name});
    return throw_invalid_arg_type(rt, state, name, expected, received);
}

//
// Readable.fromWeb(readableStream, options): a node readable stream reading the
// web stream's chunks, cancelling it when the node stream is destroyed.
//
pub fn readable_from_web(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const web = argument(call, 0);
    if (!try is_web_stream(rt, state, "WebReadableStream", web)) {
        return throw_not_instance(rt, state, "readableStream", "ReadableStream", web);
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "web", web);
    const reader = try call_method(rt, web, "getReader", &.{});
    set_field(rt, task, "reader", reader);
    const options = object.create_plain_object(rt);
    const read = make_closure(rt, from_web_read, "read", 1, task);
    node_shared.define_data(rt, options, "read", read, attribute.default_data);
    const destroy = make_closure(rt, from_web_destroy, "destroy", 2, task);
    node_shared.define_data(rt, options, "destroy", destroy, attribute.default_data);
    const given = argument(call, 1);
    if (value_module.is_object(given)) {
        const mode = try optional_property(rt, given, "objectMode");
        if (mode != undefined_value) {
            node_shared.define_data(rt, options, "objectMode", mode, attribute.default_data);
        }
        const mark = try optional_property(rt, given, "highWaterMark");
        if (mark != undefined_value) {
            node_shared.define_data(rt, options, "highWaterMark", mark, attribute.default_data);
        }
    }
    const made = try make_readable_with_options(rt, state, options);
    set_field(rt, task, "stream", made);
    assert(value_module.is_object(made));
    return made;
}

//
// The read method of a fromWeb stream: reads one chunk from the web reader and
// pushes it, or pushes null when the web stream ends, destroying the node stream
// with the error when the read rejects.
//
pub fn from_web_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "reading")) {
        return undefined_value;
    }
    set_field_bool(rt, task, "reading", true);
    set_field(rt, task, "stream", call.this);
    const reader = field(rt, task, "reader");
    const promised = try call_method(rt, reader, "read", &.{});
    const on_value = make_closure(rt, from_web_value, "", 1, task);
    const on_error = make_closure(rt, from_web_error, "", 1, task);
    const resolved = try promise_resolve(rt, promised);
    _ = try call_method(rt, resolved, "then", &.{ on_value, on_error });
    return undefined_value;
}

//
// Runs when a fromWeb read fulfils: pushes the chunk or null at the end.
//
pub fn from_web_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field_bool(rt, task, "reading", false);
    const stream = field(rt, task, "stream");
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        _ = try call_method(rt, stream, "push", &.{null_value});
        return undefined_value;
    }
    const chunk = try optional_property(rt, result, "value");
    _ = try call_method(rt, stream, "push", &.{chunk});
    return undefined_value;
}

//
// Runs when a fromWeb read rejects: destroys the node stream with the error.
//
pub fn from_web_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field_bool(rt, task, "reading", false);
    const stream = field(rt, task, "stream");
    _ = try call_method(rt, stream, "destroy", &.{argument(call, 0)});
    return undefined_value;
}

//
// The destroy method of a fromWeb stream: cancels the web stream with the destroy
// error and calls back when the cancel settles.
//
pub fn from_web_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const callback = argument(call, 1);
    set_field(rt, task, "destroyCallback", callback);
    set_field(rt, task, "destroyError", argument(call, 0));
    const reader = field(rt, task, "reader");
    const promised = call_method(rt, reader, "cancel", &.{argument(call, 0)}) catch {
        _ = promise.take_exception(rt);
        return call_value(rt, callback, undefined_value, &.{argument(call, 0)});
    };
    const on_done = make_closure(rt, from_web_destroyed, "", 1, task);
    const resolved = try promise_resolve(rt, promised);
    _ = try call_method(rt, resolved, "then", &.{ on_done, on_done });
    return undefined_value;
}

//
// Runs when a fromWeb cancel settles: calls the destroy callback with the destroy
// error.
//
pub fn from_web_destroyed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const callback = field(rt, task, "destroyCallback");
    const reason = field(rt, task, "destroyError");
    return call_value(rt, callback, undefined_value, &.{reason});
}

//
// Readable.toWeb(streamReadable): a web readable stream giving the node stream's
// chunks, destroying it when the web stream is cancelled.
//
pub fn readable_to_web(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const holder = try holder_of(rt, state, stream);
    if (holder == undefined_value or readable_record(rt, holder) == undefined_value) {
        return throw_not_instance(rt, state, "streamReadable", "stream.Readable", stream);
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "stream", stream);
    const iterator = try make_stream_iterator(rt, state, holder, undefined_value);
    set_field(rt, task, "iterator", iterator);
    const source = object.create_plain_object(rt);
    const pull = make_closure(rt, to_web_pull, "pull", 1, task);
    node_shared.define_data(rt, source, "pull", pull, attribute.default_data);
    const cancel = make_closure(rt, to_web_cancel, "cancel", 1, task);
    node_shared.define_data(rt, source, "cancel", cancel, attribute.default_data);
    const class = try node_shared.state_get(rt, state, "WebReadableStream");
    const made = try function.construct(rt, class, &.{source}, class);
    assert(value_module.is_object(made));
    return made;
}

//
// The pull algorithm of a toWeb stream: takes the node stream iterator's next
// chunk and enqueues it, closing the web stream at the end and erroring it on a
// failure. The promise it gives settles with the chunk, so pulls do not overlap.
//
pub fn to_web_pull(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field(rt, task, "controller", argument(call, 0));
    const iterator = field(rt, task, "iterator");
    const promised = try call_method(rt, iterator, "next", &.{});
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "pullPromise", made);
    const on_value = make_closure(rt, to_web_value, "", 1, task);
    const on_error = make_closure(rt, to_web_error, "", 1, task);
    const resolved = try promise_resolve(rt, promised);
    _ = try call_method(rt, resolved, "then", &.{ on_value, on_error });
    assert(value_module.is_object(made));
    return made;
}

//
// Runs when a toWeb iterator value arrives: enqueues it or closes the web stream,
// and settles the pull promise.
//
pub fn to_web_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const controller = field(rt, task, "controller");
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        _ = call_method(rt, controller, "close", &.{}) catch {
            _ = promise.take_exception(rt);
        };
    } else {
        const chunk = try optional_property(rt, result, "value");
        _ = call_method(rt, controller, "enqueue", &.{chunk}) catch {
            _ = promise.take_exception(rt);
        };
    }
    const made = field(rt, task, "pullPromise");
    promise.fulfill_promise(rt, made, undefined_value);
    return undefined_value;
}

//
// Runs when a toWeb iterator fails: errors the web stream and settles the pull
// promise with the rejection.
//
pub fn to_web_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const controller = field(rt, task, "controller");
    _ = call_method(rt, controller, "error", &.{argument(call, 0)}) catch {
        _ = promise.take_exception(rt);
    };
    const made = field(rt, task, "pullPromise");
    promise.reject_promise(rt, made, argument(call, 0));
    return undefined_value;
}

//
// The cancel algorithm of a toWeb stream: destroys the node stream with the
// cancel reason.
//
pub fn to_web_cancel(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const stream = field(rt, task, "stream");
    _ = try call_method(rt, stream, "destroy", &.{argument(call, 0)});
    return undefined_value;
}

//
// Writable.fromWeb(writableStream): a node writable stream writing to the web
// stream, aborting it when the node stream is destroyed with an error.
//
pub fn writable_from_web(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const web = argument(call, 0);
    if (!try is_web_stream(rt, state, "WebWritableStream", web)) {
        return throw_not_instance(rt, state, "writableStream", "WritableStream", web);
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "web", web);
    const writer = try call_method(rt, web, "getWriter", &.{});
    set_field(rt, task, "writer", writer);
    const options = object.create_plain_object(rt);
    const write = make_closure(rt, from_web_write, "write", 3, task);
    node_shared.define_data(rt, options, "write", write, attribute.default_data);
    const final = make_closure(rt, from_web_final, "final", 1, task);
    node_shared.define_data(rt, options, "final", final, attribute.default_data);
    const destroy = make_closure(rt, from_web_writable_destroy, "destroy", 2, task);
    node_shared.define_data(rt, options, "destroy", destroy, attribute.default_data);
    const constructor = try node_shared.state_get(rt, state, "Writable");
    const made = try function.construct(rt, constructor, &.{options}, constructor);
    set_field(rt, task, "stream", made);
    assert(value_module.is_object(made));
    return made;
}

//
// The write method of a fromWeb writable: writes the chunk to the web writer and
// calls back when the write settles.
//
pub fn from_web_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field(rt, task, "writeCallback", argument(call, 2));
    const writer = field(rt, task, "writer");
    const promised = try call_method(rt, writer, "write", &.{argument(call, 0)});
    const on_value = make_closure(rt, from_web_written, "", 1, task);
    const on_error = make_closure(rt, from_web_write_error, "", 1, task);
    const resolved = try promise_resolve(rt, promised);
    _ = try call_method(rt, resolved, "then", &.{ on_value, on_error });
    return undefined_value;
}

//
// Runs when a fromWeb write fulfils: calls the write callback with no error.
//
pub fn from_web_written(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const callback = field(rt, task, "writeCallback");
    return call_value(rt, callback, undefined_value, &.{});
}

//
// Runs when a fromWeb write rejects: calls the write callback with the error.
//
pub fn from_web_write_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const callback = field(rt, task, "writeCallback");
    return call_value(rt, callback, undefined_value, &.{argument(call, 0)});
}

//
// The final method of a fromWeb writable: closes the web writer and calls back
// when the close settles.
//
pub fn from_web_final(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field(rt, task, "writeCallback", argument(call, 0));
    const writer = field(rt, task, "writer");
    const promised = try call_method(rt, writer, "close", &.{});
    const on_value = make_closure(rt, from_web_written, "", 1, task);
    const on_error = make_closure(rt, from_web_write_error, "", 1, task);
    const resolved = try promise_resolve(rt, promised);
    _ = try call_method(rt, resolved, "then", &.{ on_value, on_error });
    return undefined_value;
}

//
// The destroy method of a fromWeb writable: aborts the web stream with the
// destroy error and calls back when the abort settles.
//
pub fn from_web_writable_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field(rt, task, "destroyCallback", argument(call, 1));
    set_field(rt, task, "destroyError", argument(call, 0));
    const writer = field(rt, task, "writer");
    const promised = call_method(rt, writer, "abort", &.{argument(call, 0)}) catch {
        _ = promise.take_exception(rt);
        return call_value(rt, argument(call, 1), undefined_value, &.{argument(call, 0)});
    };
    const on_done = make_closure(rt, from_web_destroyed, "", 1, task);
    const resolved = try promise_resolve(rt, promised);
    _ = try call_method(rt, resolved, "then", &.{ on_done, on_done });
    return undefined_value;
}

//
// Writable.toWeb(streamWritable): a web writable stream writing to the node
// stream, destroying it when the web stream is aborted.
//
pub fn writable_to_web(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const holder = try holder_of(rt, state, stream);
    if (holder == undefined_value or writable_record(rt, holder) == undefined_value) {
        return throw_not_instance(rt, state, "streamWritable", "stream.Writable", stream);
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "stream", stream);
    const sink = object.create_plain_object(rt);
    const write = make_closure(rt, to_web_write, "write", 1, task);
    node_shared.define_data(rt, sink, "write", write, attribute.default_data);
    const close = make_closure(rt, to_web_close, "close", 0, task);
    node_shared.define_data(rt, sink, "close", close, attribute.default_data);
    const abort = make_closure(rt, to_web_abort, "abort", 1, task);
    node_shared.define_data(rt, sink, "abort", abort, attribute.default_data);
    const class = try node_shared.state_get(rt, state, "WebWritableStream");
    const made = try function.construct(rt, class, &.{sink}, class);
    assert(value_module.is_object(made));
    return made;
}

//
// The write algorithm of a toWeb writable: writes the chunk to the node stream
// and gives a promise settling with the write callback.
//
pub fn to_web_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "writePromise", made);
    const callback = make_closure(rt, to_web_written, "", 1, task);
    const stream = field(rt, task, "stream");
    _ = try call_method(rt, stream, "write", &.{ argument(call, 0), callback });
    assert(value_module.is_object(made));
    return made;
}

//
// The write callback of a toWeb writable: settles the write promise with the
// error it was called with, or with no value when there was none.
//
pub fn to_web_written(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const made = field(rt, task, "writePromise");
    const reason = argument(call, 0);
    if (value_module.is_nullish(reason)) {
        promise.fulfill_promise(rt, made, undefined_value);
    } else {
        promise.reject_promise(rt, made, reason);
    }
    return undefined_value;
}

//
// The close algorithm of a toWeb writable: ends the node stream and gives a
// promise settling when it finishes.
//
pub fn to_web_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "writePromise", made);
    const callback = make_closure(rt, to_web_written, "", 1, task);
    const stream = field(rt, task, "stream");
    _ = try call_method(rt, stream, "end", &.{callback});
    assert(value_module.is_object(made));
    return made;
}

//
// The abort algorithm of a toWeb writable: destroys the node stream with the
// abort reason.
//
pub fn to_web_abort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const stream = field(rt, task, "stream");
    _ = try call_method(rt, stream, "destroy", &.{argument(call, 0)});
    return undefined_value;
}

//
// Duplex.fromWeb(pair): a node duplex stream over the pair's web readable and
// writable streams.
//
pub fn duplex_from_web(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const pair = argument(call, 0);
    const readable = try optional_property(rt, pair, "readable");
    if (!try is_web_stream(rt, state, "WebReadableStream", readable)) {
        return throw_not_instance(rt, state, "pair.readable", "ReadableStream", readable);
    }
    const writable = try optional_property(rt, pair, "writable");
    if (!try is_web_stream(rt, state, "WebWritableStream", writable)) {
        return throw_not_instance(rt, state, "pair.writable", "WritableStream", writable);
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    const reader = try call_method(rt, readable, "getReader", &.{});
    set_field(rt, task, "reader", reader);
    const writer = try call_method(rt, writable, "getWriter", &.{});
    set_field(rt, task, "writer", writer);
    const options = object.create_plain_object(rt);
    const read = make_closure(rt, from_web_read, "read", 1, task);
    node_shared.define_data(rt, options, "read", read, attribute.default_data);
    const write = make_closure(rt, from_web_write, "write", 3, task);
    node_shared.define_data(rt, options, "write", write, attribute.default_data);
    const final = make_closure(rt, from_web_final, "final", 1, task);
    node_shared.define_data(rt, options, "final", final, attribute.default_data);
    const destroy = make_closure(rt, duplex_from_web_destroy, "destroy", 2, task);
    node_shared.define_data(rt, options, "destroy", destroy, attribute.default_data);
    const constructor = try node_shared.state_get(rt, state, "Duplex");
    const made = try function.construct(rt, constructor, &.{options}, constructor);
    set_field(rt, task, "stream", made);
    assert(value_module.is_object(made));
    return made;
}

//
// The destroy method of a fromWeb duplex: cancels the web readable and aborts the
// web writable with the destroy error, then calls back.
//
pub fn duplex_from_web_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field(rt, task, "destroyCallback", argument(call, 1));
    set_field(rt, task, "destroyError", argument(call, 0));
    const reader = field(rt, task, "reader");
    _ = call_method(rt, reader, "cancel", &.{argument(call, 0)}) catch {
        _ = promise.take_exception(rt);
    };
    const writer = field(rt, task, "writer");
    const promised = call_method(rt, writer, "abort", &.{argument(call, 0)}) catch {
        _ = promise.take_exception(rt);
        return call_value(rt, argument(call, 1), undefined_value, &.{argument(call, 0)});
    };
    const on_done = make_closure(rt, from_web_destroyed, "", 1, task);
    const resolved = try promise_resolve(rt, promised);
    _ = try call_method(rt, resolved, "then", &.{ on_done, on_done });
    return undefined_value;
}

//
// Duplex.toWeb(duplex): a pair of web streams over the node duplex, writable
// first and readable second, as node gives them.
//
pub fn duplex_to_web(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const holder = try holder_of(rt, state, stream);
    if (holder == undefined_value) {
        return throw_not_instance(rt, state, "duplex", "stream.Duplex", stream);
    }
    if (readable_record(rt, holder) == undefined_value) {
        return throw_not_instance(rt, state, "duplex", "stream.Duplex", stream);
    }
    if (writable_record(rt, holder) == undefined_value) {
        return throw_not_instance(rt, state, "duplex", "stream.Duplex", stream);
    }
    const writable = try writable_to_web(rt, call);
    const readable = try readable_to_web(rt, call);
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "writable", writable, attribute.default_data);
    node_shared.define_data(rt, made, "readable", readable, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns whether the readable stream has been disturbed, as
// Readable.isDisturbed does.
//
pub fn readable_is_disturbed_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of(rt, state, argument(call, 0));
    if (holder == undefined_value) {
        return false_value;
    }
    return bool_value(is_disturbed_holder(rt, holder));
}

//
// Returns whether a stream holder has been disturbed: read from, ended or
// destroyed, as isDisturbed reads it.
//
pub fn is_disturbed_holder(rt: *Runtime, holder: Value) bool {
    assert(value_module.is_object(holder));
    const readable = readable_record(rt, holder);
    if (readable == undefined_value) {
        return false;
    }
    if (field_bool(rt, readable, "disturbed")) {
        return true;
    }
    if (field_bool(rt, readable, "endEmitted")) {
        return true;
    }
    return field_bool(rt, holder, "destroyed");
}

//
// Validates an iterator helper's function argument, throwing node's
// ERR_INVALID_ARG_TYPE when it is not a function, as map and filter throw it
// before giving their stream.
//
pub fn require_helper_function(rt: *Runtime, state: Value, given: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (is_function(given)) {
        return;
    }
    const expected = try text_array(rt, &.{"function"});
    return throw_invalid_arg_type(rt, state, "fn", expected, given);
}

//
// Validates an iterator helper's count argument for take and drop, giving the
// count rounded up, and throwing node's ERR_OUT_OF_RANGE when it is negative.
//
pub fn helper_count(rt: *Runtime, state: Value, given: Value) Thrown!f64 {
    assert(value_module.is_object(state));
    const number = try conversions.to_number(rt, given);
    if (number < 0 or std.math.isNan(number)) {
        const inspect = try node_shared.state_get(rt, state, "inspect");
        const shown = try call_value(rt, inspect, undefined_value, &.{given});
        const prefix = node_shared.text_value(
            rt,
            "The value of \"number\" is out of range. It must be >= 0. Received ",
        );
        const whole = try operators.add(rt, prefix, shown);
        const made = try make_coded_error(rt, "RangeError", "ERR_OUT_OF_RANGE", "");
        try set_property(rt, made, "message", whole);
        return runtime_state.throw_value(rt, made);
    }
    assert(number >= 0);
    return @ceil(number);
}

//
// Makes the derived readable stream an iterator helper gives, such as map: object
// mode with a highWaterMark of one, pulling the source stream's iterator and
// applying the helper as each value arrives, in order. The helper record holds
// the kind, function, count and signal the method was given.
//
pub fn make_helper_stream(
    rt: *Runtime,
    state: Value,
    source_holder: Value,
    helper: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(source_holder));
    set_field(rt, helper, "state", state);
    set_field(rt, helper, "sourceHolder", source_holder);
    const source = field(rt, source_holder, "self");
    const iterator = try make_stream_iterator(rt, state, source_holder, undefined_value);
    set_field(rt, helper, "iterator", iterator);
    set_field_bool(rt, helper, "pulling", false);
    set_field_bool(rt, helper, "done", false);
    set_field_number(rt, helper, "seen", 0);
    set_field_number(rt, helper, "emitted", 0);
    const controller_constructor = try node_shared.read_global(rt, "AbortController");
    const controller = try function.construct(
        rt,
        controller_constructor,
        &.{},
        controller_constructor,
    );
    const signal = try property(rt, controller, "signal");
    set_field(rt, helper, "signal", signal);
    _ = source;
    const read_impl = make_closure(rt, helper_read, "read", 0, helper);
    const destroy_impl = make_closure(rt, helper_destroy, "destroy", 2, helper);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "objectMode", true_value, 7);
    node_shared.define_data(rt, options, "highWaterMark", value_module.from_number(1), 7);
    node_shared.define_data(rt, options, "read", read_impl, 7);
    node_shared.define_data(rt, options, "destroy", destroy_impl, 7);
    const given_signal = field(rt, helper, "givenSignal");
    if (given_signal != undefined_value) {
        node_shared.define_data(rt, options, "signal", given_signal, 7);
    }
    const stream = try make_readable_with_options(rt, state, options);
    const holder = try holder_of(rt, state, stream);
    set_field(rt, helper, "holder", holder);
    return stream;
}

//
// Pulls the next source value for a derived helper stream when it is read,
// applying the helper to it and pushing what it gives, as the iterator helpers
// pull their source one value at a time.
//
pub fn helper_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const helper = held_of(call);
    const state = field(rt, helper, "state");
    const holder = field(rt, helper, "holder");
    assert(value_module.is_object(holder));
    if (field_bool(rt, helper, "done") or field_bool(rt, helper, "pulling")) {
        return undefined_value;
    }
    if (field_bool(rt, helper, "busy")) {
        return undefined_value;
    }
    if (field_is_text(rt, helper, "kind", "take")) {
        const count = field_number(rt, helper, "count");
        if (field_number(rt, helper, "emitted") >= count) {
            try helper_finish(rt, state, helper);
            return undefined_value;
        }
    }
    set_field_bool(rt, helper, "pulling", true);
    const iterator = field(rt, helper, "iterator");
    const next = try property(rt, iterator, "next");
    const promised = try call_value(rt, next, iterator, &.{});
    const on_value = make_closure(rt, helper_next_value, "", 1, helper);
    const on_error = make_closure(rt, helper_next_error, "", 1, helper);
    _ = try call_method(rt, promised, "then", &.{ on_value, on_error });
    return undefined_value;
}

//
// Applies an iterator helper to the source value that arrived: map and flatMap
// push what the function gives, filter pushes the value when the function allows
// it, take and drop count values, and the end of the source ends the derived
// stream.
//
pub fn helper_next_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const helper = held_of(call);
    const state = field(rt, helper, "state");
    const holder = field(rt, helper, "holder");
    assert(value_module.is_object(holder));
    set_field_bool(rt, helper, "pulling", false);
    if (field_bool(rt, holder, "destroyed")) {
        return undefined_value;
    }
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        try helper_finish(rt, state, helper);
        return undefined_value;
    }
    set_field_bool(rt, helper, "busy", true);
    const value = try optional_property(rt, result, "value");
    const seen = field_number(rt, helper, "seen") + 1;
    set_field_number(rt, helper, "seen", seen);
    if (field_is_text(rt, helper, "kind", "drop")) {
        if (seen <= field_number(rt, helper, "count")) {
            set_field_bool(rt, helper, "busy", false);
            try helper_read_again(rt, helper);
            return undefined_value;
        }
        try helper_push(rt, state, helper, value);
        return undefined_value;
    }
    if (field_is_text(rt, helper, "kind", "take")) {
        try helper_push(rt, state, helper, value);
        const emitted = field_number(rt, helper, "emitted");
        if (emitted >= field_number(rt, helper, "count")) {
            try helper_finish(rt, state, helper);
        }
        return undefined_value;
    }
    const function_value = field(rt, helper, "function");
    const options = object.create_plain_object(rt);
    const signal = field(rt, helper, "signal");
    node_shared.define_data(rt, options, "signal", signal, 7);
    const applied = call_value(rt, function_value, undefined_value, &.{ value, options }) catch {
        const thrown = promise.take_exception(rt);
        try destroy_stream(rt, state, holder, thrown, undefined_value);
        return undefined_value;
    };
    const promised = try promise_resolve(rt, applied);
    const task = make_record(rt);
    set_field(rt, task, "helper", helper);
    set_field(rt, task, "value", value);
    const on_value = make_closure(rt, helper_applied_value, "", 1, task);
    const on_error = make_closure(rt, helper_next_error, "", 1, helper);
    _ = try call_method(rt, promised, "then", &.{ on_value, on_error });
    return undefined_value;
}

//
// Pushes what an iterator helper's function gave: a mapped value, a filtered
// value it allowed, or every value of a flatMap result, pulling the source again
// when a filter refused its value.
//
pub fn helper_applied_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const helper = field(rt, task, "helper");
    const state = field(rt, helper, "state");
    const holder = field(rt, helper, "holder");
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "destroyed")) {
        return undefined_value;
    }
    const applied = argument(call, 0);
    if (field_is_text(rt, helper, "kind", "filter")) {
        if (conversions.to_boolean(applied)) {
            try helper_push(rt, state, helper, field(rt, task, "value"));
        } else {
            set_field_bool(rt, helper, "busy", false);
            try helper_read_again(rt, helper);
        }
        return undefined_value;
    }
    if (field_is_text(rt, helper, "kind", "flatMap")) {
        const iterator = try async_iterator_of(rt, applied);
        if (iterator == undefined_value) {
            const expected = try text_array(rt, &.{"Iterable"});
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
            const name = node_shared.text_value(rt, "iterable");
            const made = try node_shared.make_node_error(
                rt,
                constructor,
                &.{ name, expected, applied },
            );
            try destroy_stream(rt, state, holder, made, undefined_value);
            return undefined_value;
        }
        set_field(rt, task, "flatIterator", iterator);
        try helper_flat_next(rt, task);
        return undefined_value;
    }
    try helper_push(rt, state, helper, applied);
    return undefined_value;
}

//
// Pulls the next value of a flatMap result and pushes it, until the result ends
// and the source is pulled again.
//
pub fn helper_flat_next(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const helper = field(rt, task, "helper");
    const state = field(rt, helper, "state");
    const holder = field(rt, helper, "holder");
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    const iterator = field(rt, task, "flatIterator");
    const next = try property(rt, iterator, "next");
    const result = call_value(rt, next, iterator, &.{}) catch {
        const thrown = promise.take_exception(rt);
        try destroy_stream(rt, state, holder, thrown, undefined_value);
        return;
    };
    const promised = try promise_resolve(rt, result);
    const on_value = make_closure(rt, helper_flat_value, "", 1, task);
    const on_error = make_closure(rt, helper_next_error, "", 1, helper);
    _ = try call_method(rt, promised, "then", &.{ on_value, on_error });
}

//
// Pushes one value of a flatMap result, or pulls the source again when the result
// has ended.
//
pub fn helper_flat_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const helper = field(rt, task, "helper");
    const state = field(rt, helper, "state");
    const holder = field(rt, helper, "holder");
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "destroyed")) {
        return undefined_value;
    }
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        set_field_bool(rt, helper, "busy", false);
        try helper_read_again(rt, helper);
        return undefined_value;
    }
    const value = try optional_property(rt, result, "value");
    _ = try readable_add_chunk(rt, state, holder, value, undefined_value, false);
    const emitted = field_number(rt, helper, "emitted") + 1;
    set_field_number(rt, helper, "emitted", emitted);
    try helper_flat_next(rt, task);
    return undefined_value;
}

//
// Pushes one value to a derived helper stream and counts it emitted.
//
pub fn helper_push(rt: *Runtime, state: Value, helper: Value, value: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(helper));
    const holder = field(rt, helper, "holder");
    set_field_bool(rt, helper, "busy", false);
    _ = try readable_add_chunk(rt, state, holder, value, undefined_value, false);
    const emitted = field_number(rt, helper, "emitted") + 1;
    set_field_number(rt, helper, "emitted", emitted);
}

//
// Pulls the source of a derived helper stream again after a value was skipped, by
// calling its read function as a fresh read would.
//
pub fn helper_read_again(rt: *Runtime, helper: Value) Thrown!void {
    assert(value_module.is_object(helper));
    const state = field(rt, helper, "state");
    const holder = field(rt, helper, "holder");
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "destroyed")) {
        return;
    }
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "helperRead"));
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "helper", helper);
    try queue_task(rt, state, task);
}

//
// Ends a derived helper stream and closes its source iterator, as the helpers end
// when the source ends or take has given its count.
//
pub fn helper_finish(rt: *Runtime, state: Value, helper: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(helper));
    if (field_bool(rt, helper, "done")) {
        return;
    }
    set_field_bool(rt, helper, "done", true);
    const holder = field(rt, helper, "holder");
    try readable_end_of_data(rt, state, holder);
    const iterator = field(rt, helper, "iterator");
    const return_method = try optional_property(rt, iterator, "return");
    if (is_function(return_method)) {
        _ = call_value(rt, return_method, iterator, &.{}) catch {
            _ = promise.take_exception(rt);
        };
    }
}

//
// Destroys a derived helper stream with the error its source or function gave.
//
pub fn helper_next_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const helper = held_of(call);
    const state = field(rt, helper, "state");
    const holder = field(rt, helper, "holder");
    assert(value_module.is_object(holder));
    set_field_bool(rt, helper, "pulling", false);
    set_field_bool(rt, helper, "busy", false);
    try destroy_stream(rt, state, holder, argument(call, 0), undefined_value);
    return undefined_value;
}

//
// Destroys a derived helper stream, closing its source iterator first when it is
// destroyed before the source ended.
//
pub fn helper_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const helper = held_of(call);
    const callback = argument(call, 1);
    if (!is_function(callback)) {
        return errors.throw_type_error(rt, "callback is not a function");
    }
    if (!field_bool(rt, helper, "done")) {
        const iterator = field(rt, helper, "iterator");
        const return_method = try optional_property(rt, iterator, "return");
        if (is_function(return_method)) {
            _ = call_value(rt, return_method, iterator, &.{}) catch {
                _ = promise.take_exception(rt);
            };
        }
    }
    _ = try call_value(rt, callback, call.this, &.{argument(call, 0)});
    return undefined_value;
}

//
// Makes the helper record a derived stream method was given: its kind, function or
// count, and the signal and concurrency its options give, validated as node
// validates them before giving the stream.
//
pub fn helper_record(
    rt: *Runtime,
    state: Value,
    kind: []const u8,
    given: Value,
    options: Value,
) Thrown!Value {
    assert(kind.len > 0);
    assert(value_module.is_object(state));
    const helper = make_record(rt);
    set_field(rt, helper, "kind", node_shared.text_value(rt, kind));
    if (std.mem.eql(u8, kind, "take") or std.mem.eql(u8, kind, "drop")) {
        const count = try helper_count(rt, state, given);
        set_field_number(rt, helper, "count", count);
    } else {
        try require_helper_function(rt, state, given);
        set_field(rt, helper, "function", given);
    }
    const signal = try option_of(rt, options, "signal");
    if (signal != undefined_value) {
        const name = node_shared.text_value(rt, "options.signal");
        try call_validator(rt, state, "validateAbortSignal", &.{ signal, name });
        set_field(rt, helper, "givenSignal", signal);
    } else {
        set_field(rt, helper, "givenSignal", undefined_value);
    }
    const concurrency = try option_of(rt, options, "concurrency");
    if (concurrency != undefined_value) {
        const number = try conversions.to_number(rt, concurrency);
        if (number < 1 or std.math.isNan(number)) {
            const inspect = try node_shared.state_get(rt, state, "inspect");
            const shown = try call_value(rt, inspect, undefined_value, &.{concurrency});
            const prefix = node_shared.text_value(
                rt,
                "The value of \"options.concurrency\" is out of range. " ++
                    "It must be >= 1 && <= 9007199254740991. Received ",
            );
            const whole = try operators.add(rt, prefix, shown);
            const made = try make_coded_error(rt, "RangeError", "ERR_OUT_OF_RANGE", "");
            try set_property(rt, made, "message", whole);
            return runtime_state.throw_value(rt, made);
        }
        set_field_number(rt, helper, "concurrency", number);
    }
    assert(value_module.is_object(helper));
    return helper;
}

//
// Gives a readable stream mapping each value through the function given, as map
// does.
//
pub fn map_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const helper = try helper_record(rt, state, "map", argument(call, 0), argument(call, 1));
    return make_helper_stream(rt, state, holder, helper);
}

//
// Gives a readable stream of the values the function given allows, as filter does.
//
pub fn filter_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const helper = try helper_record(rt, state, "filter", argument(call, 0), argument(call, 1));
    return make_helper_stream(rt, state, holder, helper);
}

//
// Gives a readable stream of every value of the iterables the function given
// returns, as flatMap does.
//
pub fn flat_map_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const helper = try helper_record(rt, state, "flatMap", argument(call, 0), argument(call, 1));
    return make_helper_stream(rt, state, holder, helper);
}

//
// Gives a readable stream of at most the count of values given, as take does.
//
pub fn take_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const helper = try helper_record(rt, state, "take", argument(call, 0), argument(call, 1));
    return make_helper_stream(rt, state, holder, helper);
}

//
// Gives a readable stream without the first count of values given, as drop does.
//
pub fn drop_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const helper = try helper_record(rt, state, "drop", argument(call, 0), argument(call, 1));
    return make_helper_stream(rt, state, holder, helper);
}

//
// Runs a promise iterator helper over a readable stream, such as every, some,
// find, forEach, reduce and toArray: pulls its iterator one value at a time,
// applying the function given, and settles the promise it gives with the outcome.
// Validation failures reject the promise, as the async helpers give them.
//
pub fn run_promise_helper(
    rt: *Runtime,
    state: Value,
    holder: Value,
    kind: []const u8,
    function_value: Value,
    options: Value,
    initial: Value,
    has_initial: bool,
) Thrown!Value {
    assert(kind.len > 0);
    assert(value_module.is_object(state));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "holder", holder);
    set_field(rt, task, "kind", node_shared.text_value(rt, kind));
    set_field(rt, task, "function", function_value);
    set_field(rt, task, "accumulator", initial);
    set_field_bool(rt, task, "hasAccumulator", has_initial);
    set_field(rt, task, "values", node_shared.make_array(rt));
    const executor = make_closure(rt, promise_helper_executor, "", 2, task);
    const promised = try promise_construct(rt, executor);
    _ = options;
    return promised;
}

//
// Starts a promise iterator helper: validates its function and signal, rejecting
// the promise when they are wrong, and pulls the first source value.
//
pub fn promise_helper_executor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    set_field(rt, task, "resolve", argument(call, 0));
    set_field(rt, task, "reject", argument(call, 1));
    const kind_is_to_array = field_is_text(rt, task, "kind", "toArray");
    if (!kind_is_to_array) {
        const function_value = field(rt, task, "function");
        if (!is_function(function_value)) {
            const expected = try text_array(rt, &.{"function"});
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
            const name = node_shared.text_value(rt, "fn");
            const made = try node_shared.make_node_error(
                rt,
                constructor,
                &.{ name, expected, function_value },
            );
            const reject = field(rt, task, "reject");
            _ = try call_value(rt, reject, undefined_value, &.{made});
            return undefined_value;
        }
    }
    const iterator = try make_stream_iterator(rt, state, holder, undefined_value);
    set_field(rt, task, "iterator", iterator);
    const controller_constructor = try node_shared.read_global(rt, "AbortController");
    const controller = try function.construct(
        rt,
        controller_constructor,
        &.{},
        controller_constructor,
    );
    const signal = try property(rt, controller, "signal");
    set_field(rt, task, "signal", signal);
    try promise_helper_pull(rt, task);
    return undefined_value;
}

//
// Pulls the next source value for a promise iterator helper.
//
pub fn promise_helper_pull(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const iterator = field(rt, task, "iterator");
    assert(value_module.is_object(iterator));
    const next = try property(rt, iterator, "next");
    const promised = try call_value(rt, next, iterator, &.{});
    const on_value = make_closure(rt, promise_helper_value, "", 1, task);
    const on_error = make_closure(rt, promise_helper_error, "", 1, task);
    _ = try call_method(rt, promised, "then", &.{ on_value, on_error });
}

//
// Applies a promise iterator helper to the source value that arrived, settling
// its promise when the helper decides or the source ends, and pulling again
// otherwise.
//
pub fn promise_helper_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(state));
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        try promise_helper_finish(rt, task);
        return undefined_value;
    }
    const value = try optional_property(rt, result, "value");
    if (field_is_text(rt, task, "kind", "toArray")) {
        const values = field(rt, task, "values");
        _ = try node_shared.array_push(rt, values, value);
        try promise_helper_pull(rt, task);
        return undefined_value;
    }
    const function_value = field(rt, task, "function");
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "signal", field(rt, task, "signal"), 7);
    var applied: Value = undefined;
    if (field_is_text(rt, task, "kind", "reduce")) {
        if (!field_bool(rt, task, "hasAccumulator")) {
            set_field(rt, task, "accumulator", value);
            set_field_bool(rt, task, "hasAccumulator", true);
            try promise_helper_pull(rt, task);
            return undefined_value;
        }
        const accumulator = field(rt, task, "accumulator");
        applied = call_value(rt, function_value, undefined_value, &.{
            accumulator, value, options,
        }) catch {
            const thrown = promise.take_exception(rt);
            try promise_helper_reject(rt, task, thrown);
            return undefined_value;
        };
    } else {
        applied = call_value(rt, function_value, undefined_value, &.{ value, options }) catch {
            const thrown = promise.take_exception(rt);
            try promise_helper_reject(rt, task, thrown);
            return undefined_value;
        };
    }
    set_field(rt, task, "value", value);
    const promised = try promise_resolve(rt, applied);
    const on_value = make_closure(rt, promise_helper_applied, "", 1, task);
    const on_error = make_closure(rt, promise_helper_error, "", 1, task);
    _ = try call_method(rt, promised, "then", &.{ on_value, on_error });
    return undefined_value;
}

//
// Acts on what a promise iterator helper's function gave: every and some settle
// on the deciding value, find settles on the value it allows, reduce keeps the
// accumulator, and forEach pulls again.
//
pub fn promise_helper_applied(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const applied = argument(call, 0);
    if (field_is_text(rt, task, "kind", "every")) {
        if (!conversions.to_boolean(applied)) {
            try promise_helper_settle(rt, task, false_value);
            return undefined_value;
        }
    } else if (field_is_text(rt, task, "kind", "some")) {
        if (conversions.to_boolean(applied)) {
            try promise_helper_settle(rt, task, true_value);
            return undefined_value;
        }
    } else if (field_is_text(rt, task, "kind", "find")) {
        if (conversions.to_boolean(applied)) {
            try promise_helper_settle(rt, task, field(rt, task, "value"));
            return undefined_value;
        }
    } else if (field_is_text(rt, task, "kind", "reduce")) {
        set_field(rt, task, "accumulator", applied);
    }
    try promise_helper_pull(rt, task);
    return undefined_value;
}

//
// Settles a promise iterator helper at the end of its source: every gives true,
// some false, find undefined, forEach undefined, toArray its values, and reduce
// its accumulator or a rejection when it has none.
//
pub fn promise_helper_finish(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    if (field_is_text(rt, task, "kind", "every")) {
        try promise_helper_settle(rt, task, true_value);
    } else if (field_is_text(rt, task, "kind", "some")) {
        try promise_helper_settle(rt, task, false_value);
    } else if (field_is_text(rt, task, "kind", "find")) {
        try promise_helper_settle(rt, task, undefined_value);
    } else if (field_is_text(rt, task, "kind", "forEach")) {
        try promise_helper_settle(rt, task, undefined_value);
    } else if (field_is_text(rt, task, "kind", "toArray")) {
        try promise_helper_settle(rt, task, field(rt, task, "values"));
    } else if (field_is_text(rt, task, "kind", "reduce")) {
        if (field_bool(rt, task, "hasAccumulator")) {
            try promise_helper_settle(rt, task, field(rt, task, "accumulator"));
        } else {
            const state = field(rt, task, "state");
            const made = try make_coded_error(
                rt,
                "TypeError",
                "ERR_MISSING_ARGS",
                "Reduce of an empty stream requires an initial value",
            );
            _ = state;
            try promise_helper_reject(rt, task, made);
        }
    }
}

//
// Resolves a promise iterator helper's promise with `value` and closes its source
// iterator, as the helpers settle and stop pulling.
//
pub fn promise_helper_settle(rt: *Runtime, task: Value, value: Value) Thrown!void {
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "settled")) {
        return;
    }
    set_field_bool(rt, task, "settled", true);
    const iterator = field(rt, task, "iterator");
    if (value_module.is_object(iterator)) {
        const return_method = try optional_property(rt, iterator, "return");
        if (is_function(return_method)) {
            _ = call_value(rt, return_method, iterator, &.{}) catch {
                _ = promise.take_exception(rt);
            };
        }
    }
    const resolve = field(rt, task, "resolve");
    _ = try call_value(rt, resolve, undefined_value, &.{value});
}

//
// Rejects a promise iterator helper's promise with `failure` and closes its source
// iterator.
//
pub fn promise_helper_reject(rt: *Runtime, task: Value, failure: Value) Thrown!void {
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "settled")) {
        return;
    }
    set_field_bool(rt, task, "settled", true);
    const iterator = field(rt, task, "iterator");
    if (value_module.is_object(iterator)) {
        const return_method = try optional_property(rt, iterator, "return");
        if (is_function(return_method)) {
            _ = call_value(rt, return_method, iterator, &.{}) catch {
                _ = promise.take_exception(rt);
            };
        }
    }
    const reject = field(rt, task, "reject");
    _ = try call_value(rt, reject, undefined_value, &.{failure});
}

//
// Rejects a promise iterator helper's promise with the error its source or
// function gave.
//
pub fn promise_helper_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    try promise_helper_reject(rt, task, argument(call, 0));
    return undefined_value;
}

//
// Gives a promise for whether every value passes the function given, as every
// does.
//
pub fn every_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    return run_promise_helper(
        rt,
        state,
        holder,
        "every",
        argument(call, 0),
        argument(call, 1),
        undefined_value,
        false,
    );
}

//
// Gives a promise for whether some value passes the function given, as some does.
//
pub fn some_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    return run_promise_helper(
        rt,
        state,
        holder,
        "some",
        argument(call, 0),
        argument(call, 1),
        undefined_value,
        false,
    );
}

//
// Gives a promise for the first value the function given allows, or undefined, as
// find does.
//
pub fn find_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    return run_promise_helper(
        rt,
        state,
        holder,
        "find",
        argument(call, 0),
        argument(call, 1),
        undefined_value,
        false,
    );
}

//
// Gives a promise that settles when the function given has run for every value, as
// forEach does.
//
pub fn for_each_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    return run_promise_helper(
        rt,
        state,
        holder,
        "forEach",
        argument(call, 0),
        argument(call, 1),
        undefined_value,
        false,
    );
}

//
// Gives a promise for the values folded through the function given, from the
// initial value when one is given, as reduce does.
//
pub fn reduce_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    var options = argument(call, 2);
    var initial = argument(call, 1);
    var has_initial = call.arguments.len > 1;
    if (call.arguments.len > 2) {
        has_initial = true;
    } else {
        options = undefined_value;
    }
    if (call.arguments.len == 1) {
        initial = undefined_value;
        has_initial = false;
    }
    return run_promise_helper(
        rt,
        state,
        holder,
        "reduce",
        argument(call, 0),
        options,
        initial,
        has_initial,
    );
}

//
// Gives a promise for every value of the stream in an array, as toArray does. A
// signal option that is not an AbortSignal rejects the promise.
//
pub fn to_array_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_from_call(rt, call);
    const signal = try option_of(rt, argument(call, 0), "signal");
    if (signal != undefined_value) {
        const name = node_shared.text_value(rt, "options.signal");
        call_validator(rt, state, "validateAbortSignal", &.{ signal, name }) catch {
            const thrown = promise.take_exception(rt);
            return promise_reject(rt, thrown);
        };
        const aborted = try property(rt, signal, "aborted");
        if (conversions.to_boolean(aborted)) {
            const failure = try make_abort_error(rt);
            return promise_reject(rt, failure);
        }
    }
    return run_promise_helper(
        rt,
        state,
        holder,
        "toArray",
        undefined_value,
        argument(call, 0),
        undefined_value,
        false,
    );
}

//
// Returns whether `stream` is a stream finished and pipeline accept: a stream this
// module made, or an object with the listener methods and readable or writable
// state of one, such as process.stdout.
//
pub fn is_stream_like(rt: *Runtime, state: Value, stream: Value) Thrown!bool {
    assert(value_module.is_object(state));
    if (!value_module.is_object(stream)) {
        return false;
    }
    if (try holder_of(rt, state, stream) != undefined_value) {
        return true;
    }
    const on = try optional_property(rt, stream, "on");
    if (!is_function(on)) {
        return false;
    }
    const readable = try optional_property(rt, stream, "readable");
    const writable = try optional_property(rt, stream, "writable");
    return readable != undefined_value or writable != undefined_value;
}

//
// Throws node's ERR_INVALID_ARG_TYPE for a stream argument that is not a stream,
// as finished, addAbortSignal and pipeline throw it.
//
pub fn throw_invalid_stream(rt: *Runtime, state: Value, stream: Value) Thrown {
    assert(value_module.is_object(state));
    const expected = try text_array(rt, &.{
        "ReadableStream", "WritableStream", "Stream",
    });
    return throw_invalid_arg_type(rt, state, "stream", expected, stream);
}

//
// Watches a stream for its end, finish, error or close and calls the callback
// given once with the outcome, as finished does. Gives a cleanup function that
// stops the watching. The options say which sides count and whether an error
// counts.
//
pub fn finished_stream(
    rt: *Runtime,
    state: Value,
    stream: Value,
    options: Value,
    callback: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    // eos validates the callback, then hands a web stream to eosWeb, before it asks
    // whether the stream is a node stream.
    if (!is_function(callback)) {
        const expected = try text_array(rt, &.{"function"});
        return throw_invalid_arg_type(rt, state, "callback", expected, callback);
    }
    const closed_promise = try @import("node-web-streams.zig").is_closed_promise(rt, try node_shared.state_get(rt, state, "WebReadableStream"), stream);
    if (closed_promise != undefined_value) {
        return eos_web(rt, state, stream, options, callback, closed_promise);
    }
    if (!try is_stream_like(rt, state, stream)) {
        return throw_invalid_stream(rt, state, stream);
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "stream", stream);
    set_field(rt, task, "callback", callback);
    set_field_bool(rt, task, "done", false);
    var want_readable = true;
    var want_writable = true;
    var want_error = true;
    const readable_option = try option_of(rt, options, "readable");
    if (readable_option != undefined_value) {
        want_readable = conversions.to_boolean(readable_option);
    }
    const writable_option = try option_of(rt, options, "writable");
    if (writable_option != undefined_value) {
        want_writable = conversions.to_boolean(writable_option);
    }
    const error_option = try option_of(rt, options, "error");
    if (error_option != undefined_value) {
        want_error = conversions.to_boolean(error_option);
    }
    const holder = try holder_of(rt, state, stream);
    var has_readable = false;
    var has_writable = false;
    if (holder != undefined_value) {
        has_readable = readable_record(rt, holder) != undefined_value;
        has_writable = writable_record(rt, holder) != undefined_value;
    } else {
        const readable = try optional_property(rt, stream, "readable");
        has_readable = readable != undefined_value;
        const writable = try optional_property(rt, stream, "writable");
        has_writable = writable != undefined_value;
    }
    set_field_bool(rt, task, "wantReadable", want_readable and has_readable);
    set_field_bool(rt, task, "wantWritable", want_writable and has_writable);
    set_field_bool(rt, task, "wantError", want_error);
    set_field_bool(rt, task, "readableDone", false);
    set_field_bool(rt, task, "writableDone", false);
    const on_event = make_closure(rt, finished_event, "", 1, task);
    set_field(rt, task, "onEvent", on_event);
    const names = [_][]const u8{ "end", "finish", "error", "close" };
    for (names) |name| {
        const listener = make_closure(rt, finished_named_event, "", 1, task);
        set_field(rt, task, name, listener);
        _ = try call_method(rt, stream, "on", &.{ node_shared.text_value(rt, name), listener });
    }
    const cleanup = make_closure(rt, finished_cleanup, "", 0, task);
    try finished_check_initial(rt, state, task, holder);
    return cleanup;
}

//
// eosWeb(stream, options, callback): calls the callback once, on the next tick after the
// web stream's closed promise settles, with its rejection reason if it errored, or
// with an AbortError when options.signal aborts first. Gives a cleanup that does
// nothing, as node's nop. node binds the callback to an AsyncResource only when async
// context tracking or hooks are on, which jsn's finished does not track.
//
pub fn eos_web(rt: *Runtime, state: Value, stream: Value, options: Value, callback: Value, closed_promise: Value) Thrown!Value {
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "stream", stream);
    set_field(rt, task, "callback", callback);
    set_field_bool(rt, task, "called", false);
    set_field_bool(rt, task, "aborted", false);
    set_field(rt, task, "disposable", undefined_value);
    const signal = try option_of(rt, options, "signal");
    if (conversions.to_boolean(signal)) {
        set_field(rt, task, "signal", signal);
        const abort = make_closure(rt, eos_web_abort, "", 0, task);
        if (conversions.to_boolean(try optional_property(rt, signal, "aborted"))) {
            const process = try node_shared.state_get(rt, state, "process");
            _ = try call_method(rt, process, "nextTick", &.{abort});
        } else {
            const add_abort_listener = try node_shared.state_get(rt, state, "addAbortListener");
            set_field(rt, task, "disposable", try call_value(rt, add_abort_listener, undefined_value, &.{ signal, abort }));
        }
    }
    const resolver = make_closure(rt, eos_web_resolver, "", 1, task);
    _ = try call_method(rt, closed_promise, "then", &.{ resolver, resolver });
    return make_closure(rt, eos_web_nop, "nop", 0, task);
}

pub fn eos_web_nop(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// The once-wrapped callback, which first disposes of the abort listener when there is
// one, then calls the program's callback with the stream as this.
//
fn eos_web_call(rt: *Runtime, task: Value, arguments: []const Value) Thrown!void {
    if (field_bool(rt, task, "called")) return;
    set_field_bool(rt, task, "called", true);
    const disposable = field(rt, task, "disposable");
    if (disposable != undefined_value) {
        const dispose = try object.get_property(rt, disposable, runtime_state.well_known_symbol(rt, .dispose));
        _ = try call_value(rt, dispose, disposable, &.{});
    }
    _ = try call_value(rt, field(rt, task, "callback"), field(rt, task, "stream"), arguments);
}

pub fn eos_web_abort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    set_field_bool(rt, task, "aborted", true);
    const made = try make_abort_error(rt);
    try set_property(rt, made, "cause", try optional_property(rt, field(rt, task, "signal"), "reason"));
    try eos_web_call(rt, task, &.{made});
    return undefined_value;
}

pub fn eos_web_resolver(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    if (field_bool(rt, task, "aborted")) return undefined_value;
    const tick = make_record(rt);
    set_field(rt, tick, "task", task);
    set_field(rt, tick, "argument", argument(call, 0));
    const process = try node_shared.state_get(rt, field(rt, task, "state"), "process");
    _ = try call_method(rt, process, "nextTick", &.{make_closure(rt, eos_web_tick, "", 0, tick)});
    return undefined_value;
}

pub fn eos_web_tick(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const tick = held_of(call);
    try eos_web_call(rt, field(rt, tick, "task"), &.{field(rt, tick, "argument")});
    return undefined_value;
}

//
// Checks a stream finished was just given for an outcome it already reached: an
// error, an end and finish, or a destroy before either, queueing the callback
// with that outcome as node does.
//
pub fn finished_check_initial(
    rt: *Runtime,
    state: Value,
    task: Value,
    holder: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(task));
    if (holder == undefined_value) {
        return;
    }
    const errored = field(rt, holder, "errored");
    if (errored != null_value) {
        try finished_settle(rt, state, task, errored);
        return;
    }
    var readable_done = true;
    if (field_bool(rt, task, "wantReadable")) {
        const readable = readable_record(rt, holder);
        readable_done = field_bool(rt, readable, "endEmitted");
    }
    var writable_done = true;
    if (field_bool(rt, task, "wantWritable")) {
        const writable = writable_record(rt, holder);
        writable_done = field_bool(rt, writable, "finished");
    }
    set_field_bool(rt, task, "readableDone", readable_done);
    set_field_bool(rt, task, "writableDone", writable_done);
    if (readable_done and writable_done) {
        try finished_settle(rt, state, task, null_value);
        return;
    }
    if (field_bool(rt, holder, "destroyed")) {
        const made = try make_coded_error(
            rt,
            "Error",
            "ERR_STREAM_PREMATURE_CLOSE",
            "Premature close",
        );
        try finished_settle(rt, state, task, made);
    }
}

//
// Settles a finished watch with `failure`, or cleanly when it is null: takes its
// listeners off and queues its callback once with the outcome.
//
pub fn finished_settle(rt: *Runtime, state: Value, task: Value, failure: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "done")) {
        return;
    }
    set_field_bool(rt, task, "done", true);
    try finished_remove_listeners(rt, task);
    const stream = field(rt, task, "stream");
    const holder = try holder_of(rt, state, stream);
    var queue_holder = holder;
    if (queue_holder == undefined_value) {
        queue_holder = make_record(rt);
        set_field(rt, queue_holder, "self", stream);
    }
    var given = failure;
    if (given == null_value) {
        given = undefined_value;
    }
    const queued = make_record(rt);
    set_field(rt, queued, "action", node_shared.text_value(rt, "callCallback"));
    set_field(rt, queued, "holder", queue_holder);
    set_field(rt, queued, "callback", field(rt, task, "callback"));
    set_field(rt, queued, "argument", given);
    try queue_task(rt, state, queued);
}

//
// Takes a finished watch's listeners off its stream.
//
pub fn finished_remove_listeners(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const stream = field(rt, task, "stream");
    assert(value_module.is_object(stream));
    const names = [_][]const u8{ "end", "finish", "error", "close" };
    for (names) |name| {
        const listener = field(rt, task, name);
        if (is_function(listener)) {
            _ = try call_method(rt, stream, "removeListener", &.{
                node_shared.text_value(rt, name), listener,
            });
        }
    }
}

//
// Stops a finished watch without calling its callback, as the cleanup function
// finished gives does.
//
pub fn finished_cleanup(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field_bool(rt, task, "done", true);
    try finished_remove_listeners(rt, task);
    return undefined_value;
}

//
// Gives undefined for a finished listener made before its event name was known,
// which the named listeners below replace.
//
pub fn finished_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// Acts on an event a finished watch heard. The listener record holds which event
// it was made for in its task through the closure the watch stored under the
// event's name, so this body reads the stream's state to tell them apart: an
// error argument, an ended readable side, a finished writable side, or a close
// before either.
//
pub fn finished_named_event(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const stream = field(rt, task, "stream");
    assert(value_module.is_object(stream));
    if (field_bool(rt, task, "done")) {
        return undefined_value;
    }
    const given = argument(call, 0);
    const holder = try holder_of(rt, state, stream);
    if (holder != undefined_value) {
        const errored = field(rt, holder, "errored");
        if (errored != null_value and given == errored) {
            try finished_settle(rt, state, task, errored);
            return undefined_value;
        }
        if (field_bool(rt, task, "wantReadable")) {
            const readable = readable_record(rt, holder);
            if (field_bool(rt, readable, "endEmitted")) {
                set_field_bool(rt, task, "readableDone", true);
            }
        } else {
            set_field_bool(rt, task, "readableDone", true);
        }
        if (field_bool(rt, task, "wantWritable")) {
            const writable = writable_record(rt, holder);
            if (field_bool(rt, writable, "finished")) {
                set_field_bool(rt, task, "writableDone", true);
            }
        } else {
            set_field_bool(rt, task, "writableDone", true);
        }
        if (field_bool(rt, task, "readableDone") and field_bool(rt, task, "writableDone")) {
            try finished_settle(rt, state, task, null_value);
            return undefined_value;
        }
        if (field_bool(rt, holder, "closed")) {
            const made = try make_coded_error(
                rt,
                "Error",
                "ERR_STREAM_PREMATURE_CLOSE",
                "Premature close",
            );
            try finished_settle(rt, state, task, made);
        }
        return undefined_value;
    }
    if (given != undefined_value and value_module.is_object(given)) {
        const code = try optional_property(rt, given, "code");
        _ = code;
        try finished_settle(rt, state, task, given);
        return undefined_value;
    }
    try finished_settle(rt, state, task, null_value);
    return undefined_value;
}

//
// Watches the stream given and calls the callback given when it finishes, as
// finished(stream, options, callback) does, giving the cleanup function.
//
pub fn finished_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var options = argument(call, 1);
    var callback = argument(call, 2);
    if (is_function(options)) {
        callback = options;
        options = undefined_value;
    }
    return finished_stream(rt, state, argument(call, 0), options, callback);
}

//
// Makes a duplex stream from an async generator function or async iterable, as
// compose and pipeline make one from a function member: writes queue into the
// iterable the function is given, and the values it yields are pushed to the
// readable side.
//
pub fn make_generator_duplex(rt: *Runtime, state: Value, source: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "queue", node_shared.make_array(rt));
    set_field(rt, task, "waiter", null_value);
    set_field_bool(rt, task, "inputEnded", false);
    set_field_bool(rt, task, "outputDone", false);
    set_field_bool(rt, task, "pulling", false);
    set_field_bool(rt, task, "wantRead", false);
    set_field(rt, task, "finalCallback", null_value);
    const input = object.create_plain_object(rt);
    const input_next = make_closure(rt, generator_input_next, "next", 0, task);
    node_shared.define_data(rt, input, "next", input_next, 7);
    const input_return = make_closure(rt, generator_input_return, "return", 1, task);
    node_shared.define_data(rt, input, "return", input_return, 7);
    const input_self = make_closure(rt, iterator_self, "[Symbol.asyncIterator]", 0, input);
    const async_key = runtime_state.well_known_symbol(rt, .async_iterator);
    object.define_property_with_attributes(
        rt,
        input,
        async_key,
        input_self,
        attribute.writable | attribute.configurable,
    );
    var output: Value = undefined;
    if (is_function(source)) {
        output = try call_value(rt, source, undefined_value, &.{input});
    } else {
        output = source;
    }
    const iterator = try async_iterator_of(rt, output);
    if (iterator == undefined_value) {
        const expected = try text_array(rt, &.{"AsyncIterable"});
        return throw_invalid_arg_type(rt, state, "source", expected, source);
    }
    set_field(rt, task, "iterator", iterator);
    const write_impl = make_closure(rt, generator_write, "write", 3, task);
    const read_impl = make_closure(rt, generator_read, "read", 0, task);
    const final_impl = make_closure(rt, generator_final, "final", 1, task);
    const destroy_impl = make_closure(rt, generator_destroy, "destroy", 2, task);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "objectMode", true_value, 7);
    node_shared.define_data(rt, options, "write", write_impl, 7);
    node_shared.define_data(rt, options, "read", read_impl, 7);
    node_shared.define_data(rt, options, "final", final_impl, 7);
    node_shared.define_data(rt, options, "destroy", destroy_impl, 7);
    const constructor = try node_shared.state_get(rt, state, "Duplexify");
    const stream = try function.construct(rt, constructor, &.{options}, constructor);
    const holder = try holder_of(rt, state, stream);
    set_field(rt, task, "holder", holder);
    return stream;
}

//
// Gives the next written chunk to the generator a duplex was made from, waiting
// for a write or the end of the writable side when the queue is empty.
//
pub fn generator_input_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const queue = field(rt, task, "queue");
    if (try node_shared.array_length(rt, queue) > 0) {
        const chunk = try array_shift(rt, queue);
        return promise_resolve(rt, iterator_result(rt, chunk, false));
    }
    if (field_bool(rt, task, "inputEnded")) {
        return promise_resolve(rt, iterator_result(rt, undefined_value, true));
    }
    const executor = make_closure(rt, generator_input_wait, "", 2, task);
    return promise_construct(rt, executor);
}

//
// Waits for a chunk written to a generator duplex, keeping the resolve function
// the write or end will call.
//
pub fn generator_input_wait(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field(rt, task, "waiter", argument(call, 0));
    return undefined_value;
}

//
// Ends the input of a generator duplex early, as its iterator return does.
//
pub fn generator_input_return(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field_bool(rt, task, "inputEnded", true);
    try generator_wake_input(rt, task);
    return promise_resolve(rt, iterator_result(rt, argument(call, 0), true));
}

//
// Wakes a generator waiting for input with the next queued chunk or the end.
//
pub fn generator_wake_input(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const waiter = field(rt, task, "waiter");
    if (!is_function(waiter)) {
        return;
    }
    const queue = field(rt, task, "queue");
    if (try node_shared.array_length(rt, queue) > 0) {
        const chunk = try array_shift(rt, queue);
        set_field(rt, task, "waiter", null_value);
        _ = try call_value(rt, waiter, undefined_value, &.{
            iterator_result(rt, chunk, false),
        });
    } else if (field_bool(rt, task, "inputEnded")) {
        set_field(rt, task, "waiter", null_value);
        _ = try call_value(rt, waiter, undefined_value, &.{
            iterator_result(rt, undefined_value, true),
        });
    }
}

//
// Queues a chunk written to a generator duplex for its generator and completes
// the write, as its _write does.
//
pub fn generator_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const queue = field(rt, task, "queue");
    _ = try node_shared.array_push(rt, queue, argument(call, 0));
    try generator_wake_input(rt, task);
    const callback = argument(call, 2);
    _ = try call_value(rt, callback, call.this, &.{});
    return undefined_value;
}

//
// Pulls the generator a duplex was made from when its readable side is read,
// pushing each value it yields until the readable side fills or it ends.
//
pub fn generator_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field_bool(rt, task, "wantRead", true);
    try generator_pull(rt, task);
    return undefined_value;
}

//
// Pulls one value from a generator duplex's iterator when its readable side wants
// data and no pull is running.
//
pub fn generator_pull(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "pulling") or field_bool(rt, task, "outputDone")) {
        return;
    }
    if (!field_bool(rt, task, "wantRead") and !field_bool(rt, task, "inputEnded")) {
        return;
    }
    set_field_bool(rt, task, "pulling", true);
    const iterator = field(rt, task, "iterator");
    const next = try property(rt, iterator, "next");
    const result = call_value(rt, next, iterator, &.{}) catch {
        const thrown = promise.take_exception(rt);
        set_field_bool(rt, task, "pulling", false);
        const state = field(rt, task, "state");
        const holder = field(rt, task, "holder");
        try destroy_stream(rt, state, holder, thrown, undefined_value);
        return;
    };
    const promised = try promise_resolve(rt, result);
    const on_value = make_closure(rt, generator_output_value, "", 1, task);
    const on_error = make_closure(rt, generator_output_error, "", 1, task);
    _ = try call_method(rt, promised, "then", &.{ on_value, on_error });
}

//
// Pushes a value a generator duplex yielded, ends its readable side at the
// generator's end, and completes a finish that waited for it.
//
pub fn generator_output_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    set_field_bool(rt, task, "pulling", false);
    if (field_bool(rt, holder, "destroyed")) {
        return undefined_value;
    }
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        set_field_bool(rt, task, "outputDone", true);
        try readable_end_of_data(rt, state, holder);
        const final_callback = field(rt, task, "finalCallback");
        if (is_function(final_callback)) {
            set_field(rt, task, "finalCallback", null_value);
            _ = try call_value(rt, final_callback, field(rt, holder, "self"), &.{});
        }
        return undefined_value;
    }
    const value = try optional_property(rt, result, "value");
    const wants = try readable_add_chunk(rt, state, holder, value, undefined_value, false);
    if (wants or field_bool(rt, task, "inputEnded")) {
        try generator_pull(rt, task);
    } else {
        set_field_bool(rt, task, "wantRead", false);
    }
    return undefined_value;
}

//
// Destroys a generator duplex with the error its generator rejected with.
//
pub fn generator_output_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    set_field_bool(rt, task, "pulling", false);
    try destroy_stream(rt, state, holder, argument(call, 0), undefined_value);
    return undefined_value;
}

//
// Ends a generator duplex's input and completes its finish once the generator has
// ended, as its _final does.
//
pub fn generator_final(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field_bool(rt, task, "inputEnded", true);
    try generator_wake_input(rt, task);
    if (field_bool(rt, task, "outputDone")) {
        const callback = argument(call, 0);
        _ = try call_value(rt, callback, call.this, &.{});
        return undefined_value;
    }
    set_field(rt, task, "finalCallback", argument(call, 0));
    set_field_bool(rt, task, "wantRead", true);
    try generator_pull(rt, task);
    return undefined_value;
}

//
// Destroys a generator duplex, closing its iterator and ending its input first.
//
pub fn generator_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const callback = argument(call, 1);
    if (!is_function(callback)) {
        return errors.throw_type_error(rt, "callback is not a function");
    }
    set_field_bool(rt, task, "inputEnded", true);
    try generator_wake_input(rt, task);
    const iterator = field(rt, task, "iterator");
    if (value_module.is_object(iterator) and !field_bool(rt, task, "outputDone")) {
        const return_method = try optional_property(rt, iterator, "return");
        if (is_function(return_method)) {
            _ = call_value(rt, return_method, iterator, &.{}) catch {
                _ = promise.take_exception(rt);
            };
        }
    }
    _ = try call_value(rt, callback, call.this, &.{argument(call, 0)});
    return undefined_value;
}

//
// Converts a pipeline or compose member to a stream: a stream as itself, a
// function or async iterable as a generator duplex, and a sync iterable as a
// readable stream, throwing node's ERR_INVALID_ARG_TYPE for anything else.
//
pub fn stream_member(rt: *Runtime, state: Value, member: Value, first: bool) Thrown!Value {
    assert(value_module.is_object(state));
    if (try is_stream_like(rt, state, member)) {
        return member;
    }
    if (is_function(member)) {
        return make_generator_duplex(rt, state, member);
    }
    if (value_module.is_object(member)) {
        const async_key = runtime_state.well_known_symbol(rt, .async_iterator);
        const async_method = try object.get_property(rt, member, async_key);
        if (is_function(async_method)) {
            if (first) {
                return readable_from(rt, state, member, undefined_value);
            }
            return make_generator_duplex(rt, state, member);
        }
        const sync_key = runtime_state.well_known_symbol(rt, .iterator);
        const sync_method = try object.get_property(rt, member, sync_key);
        if (is_function(sync_method) or value_module.is_string(member)) {
            return readable_from(rt, state, member, undefined_value);
        }
    }
    if (value_module.is_string(member)) {
        return readable_from(rt, state, member, undefined_value);
    }
    const expected = try text_array(rt, &.{
        "function", "Blob", "ReadableStream", "WritableStream", "Stream",
        "Iterable", "AsyncIterable", "Promise", "{ readable, writable } pair",
    });
    return throw_invalid_arg_type(rt, state, "body", expected, member);
}

//
// Pipes streams through each other and calls the callback given when they finish
// or one errors, destroying the rest as node destroys them, as pipeline does.
// Gives the destination stream.
//
pub fn pipeline_streams(rt: *Runtime, state: Value, members: Value, callback: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(members));
    const count = try node_shared.array_length(rt, members);
    if (count < 2) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_MISSING_ARGS",
            "The \"streams\" argument must be specified",
        );
    }
    const streams = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const member = try node_shared.array_at(rt, members, index);
        const stream = try stream_member(rt, state, member, index == 0);
        _ = try node_shared.array_push(rt, streams, stream);
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "streams", streams);
    set_field(rt, task, "callback", callback);
    set_field_bool(rt, task, "done", false);
    set_field_number(rt, task, "remaining", @floatFromInt(count));
    index = 0;
    while (index < count) : (index += 1) {
        const stream = try node_shared.array_at(rt, streams, index);
        const watch = make_record(rt);
        set_field(rt, watch, "task", task);
        set_field_number(rt, watch, "index", @floatFromInt(index));
        const on_done = make_closure(rt, pipeline_stream_done, "", 1, watch);
        const options = object.create_plain_object(rt);
        var readable_option = true_value;
        var writable_option = true_value;
        if (index == count - 1) {
            readable_option = false_value;
        }
        if (index == 0) {
            writable_option = false_value;
        }
        node_shared.define_data(rt, options, "readable", readable_option, 7);
        node_shared.define_data(rt, options, "writable", writable_option, 7);
        _ = try finished_stream(rt, state, stream, options, on_done);
    }
    index = 0;
    while (index + 1 < count) : (index += 1) {
        const source = try node_shared.array_at(rt, streams, index);
        const dest = try node_shared.array_at(rt, streams, index + 1);
        _ = try call_method(rt, source, "pipe", &.{dest});
    }
    const destination = try node_shared.array_at(rt, streams, count - 1);
    assert(value_module.is_object(destination));
    return destination;
}

//
// Acts on one pipeline stream finishing or erroring: an error destroys the streams
// before it cleanly and the streams after it with the error, and the callback runs
// once every stream has closed or the error is known and the rest are destroyed.
//
pub fn pipeline_stream_done(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const watch = held_of(call);
    const task = field(rt, watch, "task");
    const state = field(rt, task, "state");
    assert(value_module.is_object(task));
    const failure = argument(call, 0);
    const remaining = field_number(rt, task, "remaining") - 1;
    set_field_number(rt, task, "remaining", remaining);
    if (failure != undefined_value and !field_bool(rt, task, "done")) {
        set_field_bool(rt, task, "done", true);
        set_field(rt, task, "error", failure);
        const streams = field(rt, task, "streams");
        const count = try node_shared.array_length(rt, streams);
        const at = field_number(rt, watch, "index");
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const stream = try node_shared.array_at(rt, streams, index);
            const holder = try holder_of(rt, state, stream);
            if (holder == undefined_value) {
                continue;
            }
            if (@as(f64, @floatFromInt(index)) < at) {
                var before_error = null_value;
                if (at == @as(f64, @floatFromInt(count - 1))) {
                    before_error = failure;
                }
                try destroy_stream(rt, state, holder, before_error, undefined_value);
            } else if (@as(f64, @floatFromInt(index)) > at) {
                try destroy_stream(rt, state, holder, failure, undefined_value);
            }
        }
        try pipeline_maybe_callback(rt, task);
        return undefined_value;
    }
    if (remaining == 0 and !field_bool(rt, task, "done")) {
        set_field_bool(rt, task, "done", true);
        set_field(rt, task, "error", undefined_value);
        try pipeline_maybe_callback(rt, task);
    } else if (field_bool(rt, task, "done")) {
        try pipeline_maybe_callback(rt, task);
    }
    return undefined_value;
}

//
// Calls a pipeline callback once its streams have all finished or been destroyed
// after an error, with the error or no argument.
//
pub fn pipeline_maybe_callback(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "called")) {
        return;
    }
    if (field_number(rt, task, "remaining") > 0) {
        return;
    }
    set_field_bool(rt, task, "called", true);
    const callback = field(rt, task, "callback");
    if (is_function(callback)) {
        const failure = field(rt, task, "error");
        _ = try call_value(rt, callback, undefined_value, &.{failure});
    }
}

//
// Pipes the streams given through each other, as pipeline(...streams, callback)
// does, giving the destination. The callback is the last argument and must be a
// function.
//
pub fn pipeline_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var callback = undefined_value;
    if (call.arguments.len > 0) {
        callback = call.arguments[call.arguments.len - 1];
    }
    if (!is_function(callback)) {
        const expected = try text_array(rt, &.{"function"});
        return throw_invalid_arg_type(
            rt,
            state,
            "streams[stream.length - 1]",
            expected,
            callback,
        );
    }
    const members = node_shared.make_array(rt);
    for (call.arguments[0 .. call.arguments.len - 1]) |member| {
        _ = try node_shared.array_push(rt, members, member);
    }
    if (try node_shared.array_length(rt, members) < 2) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_MISSING_ARGS",
            "The \"streams\" argument must be specified",
        );
    }
    return pipeline_streams(rt, state, members, callback);
}

//
// Composes the streams given into one duplex stream, as compose does: writes go
// to the first, reads come from the last, and an error in any of them destroys
// the composed stream with it.
//
pub fn compose_streams(rt: *Runtime, state: Value, members: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(members));
    const count = try node_shared.array_length(rt, members);
    if (count == 0) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_MISSING_ARGS",
            "The \"streams\" argument must be specified",
        );
    }
    if (count == 1) {
        const member = try node_shared.array_at(rt, members, 0);
        if (is_function(member)) {
            return make_generator_duplex(rt, state, member);
        }
        if (try is_stream_like(rt, state, member)) {
            const holder = try holder_of(rt, state, member);
            if (holder != undefined_value) {
                const has_readable = readable_record(rt, holder) != undefined_value;
                const has_writable = writable_record(rt, holder) != undefined_value;
                if (has_readable and has_writable) {
                    return member;
                }
            }
        }
    }
    const streams = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const member = try node_shared.array_at(rt, members, index);
        const stream = try stream_member(rt, state, member, index == 0);
        _ = try node_shared.array_push(rt, streams, stream);
    }
    index = 0;
    while (index + 1 < count) : (index += 1) {
        const source = try node_shared.array_at(rt, streams, index);
        const dest = try node_shared.array_at(rt, streams, index + 1);
        _ = try call_method(rt, source, "pipe", &.{dest});
    }
    const first = try node_shared.array_at(rt, streams, 0);
    const last = try node_shared.array_at(rt, streams, count - 1);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "streams", streams);
    set_field(rt, task, "first", first);
    set_field(rt, task, "last", last);
    const write_impl = make_closure(rt, compose_write, "write", 3, task);
    const read_impl = make_closure(rt, compose_read, "read", 0, task);
    const final_impl = make_closure(rt, compose_final, "final", 1, task);
    const destroy_impl = make_closure(rt, compose_destroy, "destroy", 2, task);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "objectMode", true_value, 7);
    node_shared.define_data(rt, options, "write", write_impl, 7);
    node_shared.define_data(rt, options, "read", read_impl, 7);
    node_shared.define_data(rt, options, "final", final_impl, 7);
    node_shared.define_data(rt, options, "destroy", destroy_impl, 7);
    const constructor = try node_shared.state_get(rt, state, "Duplex");
    const stream = try function.construct(rt, constructor, &.{options}, constructor);
    const holder = try holder_of(rt, state, stream);
    set_field(rt, task, "holder", holder);
    const on_data = make_closure(rt, compose_on_data, "ondata", 1, task);
    _ = try call_method(rt, last, "on", &.{ node_shared.text_value(rt, "data"), on_data });
    const on_end = make_closure(rt, compose_on_end, "onend", 0, task);
    _ = try call_method(rt, last, "once", &.{ node_shared.text_value(rt, "end"), on_end });
    index = 0;
    while (index < count) : (index += 1) {
        const member_stream = try node_shared.array_at(rt, streams, index);
        const on_error = make_closure(rt, compose_on_error, "onerror", 1, task);
        _ = try call_method(rt, member_stream, "on", &.{
            node_shared.text_value(rt, "error"), on_error,
        });
    }
    return stream;
}

//
// Writes a chunk to the first stream of a composed duplex, completing the write
// when the first stream takes it or drains.
//
pub fn compose_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const first = field(rt, task, "first");
    const callback = argument(call, 2);
    const result = try call_method(rt, first, "write", &.{ argument(call, 0), callback });
    _ = result;
    return undefined_value;
}

//
// Resumes the last stream of a composed duplex when its readable side is read.
//
pub fn compose_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const last = field(rt, task, "last");
    const resume_method_value = try optional_property(rt, last, "resume");
    if (is_function(resume_method_value)) {
        _ = try call_value(rt, resume_method_value, last, &.{});
    }
    return undefined_value;
}

//
// Ends the first stream of a composed duplex and completes its finish, as its
// _final does.
//
pub fn compose_final(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const first = field(rt, task, "first");
    set_field(rt, task, "finalCallback", argument(call, 0));
    const end = try optional_property(rt, first, "end");
    if (is_function(end)) {
        _ = try call_value(rt, end, first, &.{});
    }
    if (field_bool(rt, task, "lastEnded")) {
        const callback = field(rt, task, "finalCallback");
        set_field(rt, task, "finalCallback", null_value);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{});
        }
    }
    return undefined_value;
}

//
// Destroys every stream of a composed duplex and completes its destroy.
//
pub fn compose_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(task));
    const streams = field(rt, task, "streams");
    const count = try node_shared.array_length(rt, streams);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const stream = try node_shared.array_at(rt, streams, index);
        const holder = try holder_of(rt, state, stream);
        if (holder != undefined_value) {
            try destroy_stream(rt, state, holder, argument(call, 0), undefined_value);
        }
    }
    const callback = argument(call, 1);
    _ = try call_value(rt, callback, call.this, &.{argument(call, 0)});
    return undefined_value;
}

//
// Pushes data from the last stream of a composed duplex to its readable side,
// pausing the last stream when the composed buffer fills.
//
pub fn compose_on_data(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    const wants = try readable_add_chunk(
        rt,
        state,
        holder,
        argument(call, 0),
        undefined_value,
        false,
    );
    if (!wants) {
        const last = field(rt, task, "last");
        const pause = try optional_property(rt, last, "pause");
        if (is_function(pause)) {
            _ = try call_value(rt, pause, last, &.{});
        }
    }
    return undefined_value;
}

//
// Ends the readable side of a composed duplex when its last stream ends.
//
pub fn compose_on_end(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    set_field_bool(rt, task, "lastEnded", true);
    try readable_end_of_data(rt, state, holder);
    const callback = field(rt, task, "finalCallback");
    if (is_function(callback)) {
        set_field(rt, task, "finalCallback", null_value);
        _ = try call_value(rt, callback, field(rt, holder, "self"), &.{});
    }
    return undefined_value;
}

//
// Destroys a composed duplex with an error one of its streams gave.
//
pub fn compose_on_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const holder = field(rt, task, "holder");
    assert(value_module.is_object(holder));
    try destroy_stream(rt, state, holder, argument(call, 0), undefined_value);
    return undefined_value;
}

//
// Composes the streams given into one duplex, as compose(...streams) does.
//
pub fn compose_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const members = node_shared.make_array(rt);
    for (call.arguments) |member| {
        _ = try node_shared.array_push(rt, members, member);
    }
    return compose_streams(rt, state, members);
}

//
// Composes this readable stream with the streams given, as readable.compose does,
// giving the composed duplex.
//
pub fn compose_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try holder_from_call(rt, call);
    const members = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, members, call.this);
    for (call.arguments) |member| {
        _ = try node_shared.array_push(rt, members, member);
    }
    return compose_streams(rt, state, members);
}

//
// Makes two duplex streams connected to each other, as duplexPair does: what is
// written to one is read from the other, ending one ends the other's readable
// side, and destroying one destroys the other cleanly.
//
pub fn duplex_pair(rt: *Runtime, state: Value, options: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const pair = make_record(rt);
    set_field(rt, pair, "state", state);
    const first = try make_duplex_side(rt, state, options, pair, "first");
    const second = try make_duplex_side(rt, state, options, pair, "second");
    set_field(rt, pair, "first", first);
    set_field(rt, pair, "second", second);
    const made = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, made, first);
    _ = try node_shared.array_push(rt, made, second);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes one side of a duplex pair: a duplex whose writes push to the other side
// and whose end ends the other side's readable side.
//
pub fn make_duplex_side(
    rt: *Runtime,
    state: Value,
    options: Value,
    pair: Value,
    side: []const u8,
) Thrown!Value {
    assert(side.len > 0);
    assert(value_module.is_object(state));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "pair", pair);
    set_field(rt, task, "side", node_shared.text_value(rt, side));
    const write_impl = make_closure(rt, duplex_side_write, "write", 3, task);
    const read_impl = make_closure(rt, noop_function, "read", 0, task);
    const final_impl = make_closure(rt, duplex_side_final, "final", 1, task);
    const destroy_impl = make_closure(rt, duplex_side_destroy, "destroy", 2, task);
    const made_options = object.create_plain_object(rt);
    const object_mode = try option_bool(rt, options, "objectMode");
    node_shared.define_data(rt, made_options, "objectMode", bool_value(object_mode), 7);
    const readable_mode = try option_of(rt, options, "readableObjectMode");
    if (readable_mode != undefined_value) {
        node_shared.define_data(rt, made_options, "readableObjectMode", readable_mode, 7);
    }
    const writable_mode = try option_of(rt, options, "writableObjectMode");
    if (writable_mode != undefined_value) {
        node_shared.define_data(rt, made_options, "writableObjectMode", writable_mode, 7);
    }
    const mark = try option_of(rt, options, "highWaterMark");
    if (mark != undefined_value) {
        node_shared.define_data(rt, made_options, "highWaterMark", mark, 7);
    }
    node_shared.define_data(rt, made_options, "write", write_impl, 7);
    node_shared.define_data(rt, made_options, "read", read_impl, 7);
    node_shared.define_data(rt, made_options, "final", final_impl, 7);
    node_shared.define_data(rt, made_options, "destroy", destroy_impl, 7);
    const constructor = try node_shared.state_get(rt, state, "DuplexSide");
    const stream = try function.construct(rt, constructor, &.{made_options}, constructor);
    const holder = try holder_of(rt, state, stream);
    set_field(rt, task, "holder", holder);
    return stream;
}

//
// Returns the other side's stream of a duplex pair side task.
//
pub fn duplex_other_side(rt: *Runtime, task: Value) Value {
    assert(value_module.is_object(task));
    const pair = field(rt, task, "pair");
    if (field_is_text(rt, task, "side", "first")) {
        return field(rt, pair, "second");
    }
    return field(rt, pair, "first");
}

//
// Pushes a chunk written to one side of a duplex pair to the other side's
// readable buffer and completes the write.
//
pub fn duplex_side_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(task));
    const other = duplex_other_side(rt, task);
    if (value_module.is_object(other)) {
        const other_holder = try holder_of(rt, state, other);
        if (other_holder != undefined_value) {
            _ = try readable_add_chunk(
                rt,
                state,
                other_holder,
                argument(call, 0),
                undefined_value,
                false,
            );
        }
    }
    const callback = argument(call, 2);
    _ = try call_value(rt, callback, call.this, &.{});
    return undefined_value;
}

//
// Ends the other side's readable side when one side of a duplex pair finishes its
// writable side, and completes the finish.
//
pub fn duplex_side_final(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(task));
    const other = duplex_other_side(rt, task);
    if (value_module.is_object(other)) {
        const other_holder = try holder_of(rt, state, other);
        if (other_holder != undefined_value) {
            try readable_end_of_data(rt, state, other_holder);
        }
    }
    const callback = argument(call, 0);
    _ = try call_value(rt, callback, call.this, &.{});
    return undefined_value;
}

//
// Destroys one side of a duplex pair and the other side cleanly with it, as node
// destroys the pair together.
//
pub fn duplex_side_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(task));
    const other = duplex_other_side(rt, task);
    if (value_module.is_object(other)) {
        const other_holder = try holder_of(rt, state, other);
        if (other_holder != undefined_value and !field_bool(rt, other_holder, "destroyed")) {
            try destroy_stream(rt, state, other_holder, null_value, undefined_value);
        }
    }
    const callback = argument(call, 1);
    _ = try call_value(rt, callback, call.this, &.{argument(call, 0)});
    return undefined_value;
}

//
// Gives two connected duplex streams, as duplexPair(options) does.
//
pub fn duplex_pair_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return duplex_pair(rt, state, argument(call, 0));
}

//
// Returns whether `stream` is readable, as isReadable does: true or false for a
// stream, and null for a value that is no stream at all.
//
pub fn is_readable_value(rt: *Runtime, state: Value, stream: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(stream)) {
        return null_value;
    }
    const holder = try holder_of(rt, state, stream);
    if (holder != undefined_value) {
        if (readable_record(rt, holder) == undefined_value) {
            return null_value;
        }
        return stream_state_value(rt, holder, "readable");
    }
    const get_reader = try optional_property(rt, stream, "getReader");
    if (is_function(get_reader)) {
        return true_value;
    }
    const readable = try optional_property(rt, stream, "readable");
    if (readable != undefined_value) {
        return false_value;
    }
    return null_value;
}

//
// Returns whether `stream` is writable, as isWritable does: true or false for a
// stream, and null for a value that is no stream at all.
//
pub fn is_writable_value(rt: *Runtime, state: Value, stream: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(stream)) {
        return null_value;
    }
    const holder = try holder_of(rt, state, stream);
    if (holder != undefined_value) {
        if (writable_record(rt, holder) == undefined_value) {
            return null_value;
        }
        return stream_state_value(rt, holder, "writable");
    }
    const get_writer = try optional_property(rt, stream, "getWriter");
    if (is_function(get_writer)) {
        return true_value;
    }
    const writable = try optional_property(rt, stream, "writable");
    if (writable != undefined_value) {
        const write = try optional_property(rt, stream, "write");
        const on = try optional_property(rt, stream, "on");
        if (is_function(write) and is_function(on)) {
            return bool_value(conversions.to_boolean(writable));
        }
        return false_value;
    }
    return null_value;
}

//
// Returns whether the value given is a readable stream, as isReadable does.
//
pub fn is_readable_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return is_readable_value(rt, state, argument(call, 0));
}

//
// Returns whether the value given is a writable stream, as isWritable does.
//
pub fn is_writable_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return is_writable_value(rt, state, argument(call, 0));
}

//
// Returns whether the value given is a destroyed stream, as isDestroyed does:
// true or false for a stream, and null for a value that is no stream at all.
//
pub fn is_destroyed_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    if (!value_module.is_object(stream)) {
        return null_value;
    }
    const holder = try holder_of(rt, state, stream);
    if (holder != undefined_value) {
        return bool_value(field_bool(rt, holder, "destroyed"));
    }
    const destroyed = try optional_property(rt, stream, "destroyed");
    if (value_module.is_boolean(destroyed)) {
        return destroyed;
    }
    const writable = try is_writable_value(rt, state, stream);
    if (writable != null_value) {
        return false_value;
    }
    return null_value;
}

//
// Returns whether the value given is a stream that errored, as isErrored does.
//
pub fn is_errored_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    if (!value_module.is_object(stream)) {
        return false_value;
    }
    // A web stream answers through its kIsErrored getter, as node's isErrored reads first.
    if (try web_flags(rt, state, stream)) |flags| {
        return bool_value(flags.errored);
    }
    const holder = try holder_of(rt, state, stream);
    if (holder != undefined_value) {
        return bool_value(field(rt, holder, "errored") != null_value);
    }
    const errored = try optional_property(rt, stream, "errored");
    return bool_value(!value_module.is_nullish(errored));
}

//
// Returns whether the value given is a readable stream that has been disturbed,
// as isDisturbed does.
//
pub fn is_disturbed_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    if (!value_module.is_object(stream)) {
        return false_value;
    }
    // A web ReadableStream answers through its kIsDisturbed getter, as node's isDisturbed
    // reads first.
    if (try web_flags(rt, state, stream)) |flags| {
        if (flags.disturbed) |disturbed| {
            return bool_value(disturbed);
        }
    }
    const holder = try holder_of(rt, state, stream);
    if (holder == undefined_value) {
        return false_value;
    }
    return bool_value(is_disturbed_holder(rt, holder));
}

//
// The kIsDisturbed and kIsErrored flags of a web stream from node:stream/web, or null for
// any other value.
//
pub fn web_flags(rt: *Runtime, state: Value, stream: Value) Thrown!?@import("node-web-streams.zig").WebStreamFlags {
    const class = try node_shared.state_get(rt, state, "WebReadableStream");
    return @import("node-web-streams.zig").web_stream_flags(rt, class, stream);
}

//
// Adds the abort signal given to the stream given and returns the stream, as
// addAbortSignal does, throwing node's errors for a signal or stream of the wrong
// kind.
//
pub fn add_abort_signal_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const signal = argument(call, 0);
    const stream = argument(call, 1);
    const name = node_shared.text_value(rt, "signal");
    try call_validator(rt, state, "validateAbortSignal", &.{ signal, name });
    const holder = try holder_of(rt, state, stream);
    if (holder == undefined_value) {
        return throw_invalid_stream(rt, state, stream);
    }
    try add_abort_signal_to(rt, state, signal, holder);
    return stream;
}

//
// Destroys the stream given with the error given, as stream.destroy does, giving
// undefined. A value that is no stream is left alone.
//
pub fn destroy_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const holder = try holder_of(rt, state, stream);
    if (holder != undefined_value) {
        try destroy_stream(rt, state, holder, argument(call, 1), undefined_value);
    } else if (value_module.is_object(stream)) {
        const destroy = try optional_property(rt, stream, "destroy");
        if (is_function(destroy)) {
            _ = try call_value(rt, destroy, stream, &.{argument(call, 1)});
        }
    }
    return undefined_value;
}

//
// Gives the default highWaterMark for the mode given, as getDefaultHighWaterMark
// does: the object mode default when the argument is true, the byte default
// otherwise.
//
pub fn get_default_high_water_mark(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const object_mode = conversions.to_boolean(argument(call, 0));
    const mark = default_high_water_mark(rt, state, object_mode);
    assert(mark >= 0);
    return value_module.from_number(mark);
}

//
// Sets the default highWaterMark for the mode given, as setDefaultHighWaterMark
// does, throwing node's ERR_OUT_OF_RANGE for a value outside the range node
// allows.
//
pub fn set_default_high_water_mark(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const object_mode = conversions.to_boolean(argument(call, 0));
    const given = argument(call, 1);
    const number = try conversions.to_number(rt, given);
    if (number < 0 or number > 9007199254740991 or std.math.isNan(number)) {
        const inspect = try node_shared.state_get(rt, state, "inspect");
        const shown = try call_value(rt, inspect, undefined_value, &.{given});
        const prefix = node_shared.text_value(
            rt,
            "The value of \"value\" is out of range. " ++
                "It must be >= 0 && <= 9007199254740991. Received ",
        );
        const whole = try operators.add(rt, prefix, shown);
        const made = try make_coded_error(rt, "RangeError", "ERR_OUT_OF_RANGE", "");
        try set_property(rt, made, "message", whole);
        return runtime_state.throw_value(rt, made);
    }
    var name: []const u8 = "defaultHighWaterMark";
    if (object_mode) {
        name = "defaultObjectHighWaterMark";
    }
    node_shared.state_set(rt, state, name, value_module.from_number(@floor(number)));
    return undefined_value;
}

//
// Returns whether the value given is a TypedArray or DataView, as
// Stream._isArrayBufferView does for node's own code.
//
pub fn is_array_buffer_view_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const result = try is_array_buffer_view(rt, argument(call, 0));
    return bool_value(result);
}

//
// Returns whether the value given is a Uint8Array, as Stream._isUint8Array does
// for node's own code.
//
pub fn is_uint8_array_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const result = try is_uint8_array(rt, argument(call, 0));
    return bool_value(result);
}

//
// Gives a Buffer over the bytes of the Uint8Array given, as
// Stream._uint8ArrayToBuffer does for node's own code.
//
pub fn uint8_array_to_buffer_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const chunk = argument(call, 0);
    if (try is_buffer(rt, state, chunk)) {
        return chunk;
    }
    const made = try chunk_to_buffer(rt, state, chunk, "utf8");
    assert(value_module.is_object(made));
    return made;
}

//
// Gives a duplex stream from the source given, as Duplex.from does: a function or
// async iterable becomes a generator duplex, and a duplex stream is itself.
//
pub fn duplex_from_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const source = argument(call, 0);
    if (try is_stream_like(rt, state, source)) {
        const holder = try holder_of(rt, state, source);
        if (holder != undefined_value) {
            const has_readable = readable_record(rt, holder) != undefined_value;
            const has_writable = writable_record(rt, holder) != undefined_value;
            if (has_readable and has_writable) {
                return source;
            }
        }
    }
    return make_generator_duplex(rt, state, source);
}

//
// Writes a known Buffer to a writable stream, as Writable.writeKnownBuffer does
// for node's own code, giving whether the stream wants more.
//
pub fn write_known_buffer_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const holder = try holder_of(rt, state, stream);
    if (holder == undefined_value) {
        return false_value;
    }
    const wants = try writable_write(
        rt,
        state,
        holder,
        argument(call, 1),
        undefined_value,
        argument(call, 2),
    );
    return bool_value(wants);
}

//
// Gives a promise that settles when the streams given finish or one errors, as
// stream.promises.pipeline does.
//
pub fn promises_pipeline(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const members = node_shared.make_array(rt);
    for (call.arguments) |member| {
        _ = try node_shared.array_push(rt, members, member);
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "members", members);
    const executor = make_closure(rt, promises_pipeline_executor, "", 2, task);
    return promise_construct(rt, executor);
}

//
// Starts a promises pipeline, rejecting its promise with the error the pipeline
// callback gives and resolving it when the pipeline finishes cleanly.
//
pub fn promises_pipeline_executor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(task));
    set_field(rt, task, "resolve", argument(call, 0));
    set_field(rt, task, "reject", argument(call, 1));
    const callback = make_closure(rt, promises_pipeline_done, "", 1, task);
    const members = field(rt, task, "members");
    _ = pipeline_streams(rt, state, members, callback) catch {
        const thrown = promise.take_exception(rt);
        const reject = field(rt, task, "reject");
        _ = try call_value(rt, reject, undefined_value, &.{thrown});
        return undefined_value;
    };
    return undefined_value;
}

//
// Settles a promises pipeline promise from its callback's error argument.
//
pub fn promises_pipeline_done(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const failure = argument(call, 0);
    if (failure == undefined_value) {
        const resolve = field(rt, task, "resolve");
        _ = try call_value(rt, resolve, undefined_value, &.{});
    } else {
        const reject = field(rt, task, "reject");
        _ = try call_value(rt, reject, undefined_value, &.{failure});
    }
    return undefined_value;
}

//
// Gives a promise that settles when the stream given finishes or errors, as
// stream.promises.finished does.
//
pub fn promises_finished(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "stream", argument(call, 0));
    set_field(rt, task, "options", argument(call, 1));
    const executor = make_closure(rt, promises_finished_executor, "", 2, task);
    return promise_construct(rt, executor);
}

//
// Starts a promises finished watch, rejecting its promise with the error the
// finished callback gives.
//
pub fn promises_finished_executor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(task));
    set_field(rt, task, "resolve", argument(call, 0));
    set_field(rt, task, "reject", argument(call, 1));
    const callback = make_closure(rt, promises_pipeline_done, "", 1, task);
    const stream = field(rt, task, "stream");
    const options = field(rt, task, "options");
    _ = finished_stream(rt, state, stream, options, callback) catch {
        const thrown = promise.take_exception(rt);
        const reject = field(rt, task, "reject");
        _ = try call_value(rt, reject, undefined_value, &.{thrown});
        return undefined_value;
    };
    return undefined_value;
}

//
// Collects every chunk of a stream for a consumer, as stream/consumers does:
// pulls its async iterator, gathers the chunks as buffers, and settles the
// promise it gives with the kind of value the consumer names.
//
pub fn consume_stream(rt: *Runtime, state: Value, stream: Value, kind: []const u8) Thrown!Value {
    assert(kind.len > 0);
    assert(value_module.is_object(state));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "stream", stream);
    set_field(rt, task, "kind", node_shared.text_value(rt, kind));
    set_field(rt, task, "chunks", node_shared.make_array(rt));
    const executor = make_closure(rt, consume_executor, "", 2, task);
    return promise_construct(rt, executor);
}

//
// Starts a consumer: finds the stream's async iterator, rejecting the promise
// when the value given is not async iterable, and pulls its first chunk.
//
pub fn consume_executor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    const stream = field(rt, task, "stream");
    assert(value_module.is_object(task));
    set_field(rt, task, "resolve", argument(call, 0));
    set_field(rt, task, "reject", argument(call, 1));
    var iterator: Value = undefined;
    const holder = try holder_of(rt, state, stream);
    if (holder != undefined_value and readable_record(rt, holder) != undefined_value) {
        iterator = try make_stream_iterator(rt, state, holder, undefined_value);
    } else {
        iterator = async_iterator_of(rt, stream) catch {
            const thrown = promise.take_exception(rt);
            const reject = field(rt, task, "reject");
            _ = try call_value(rt, reject, undefined_value, &.{thrown});
            return undefined_value;
        };
    }
    if (iterator == undefined_value) {
        const made = try make_coded_error(rt, "TypeError", "", "stream is not async iterable");
        const reject = field(rt, task, "reject");
        _ = try call_value(rt, reject, undefined_value, &.{made});
        return undefined_value;
    }
    set_field(rt, task, "iterator", iterator);
    try consume_pull(rt, task);
    return undefined_value;
}

//
// Pulls the next chunk for a consumer.
//
pub fn consume_pull(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const iterator = field(rt, task, "iterator");
    assert(value_module.is_object(iterator));
    const next = try property(rt, iterator, "next");
    const promised = call_value(rt, next, iterator, &.{}) catch {
        const thrown = promise.take_exception(rt);
        const reject = field(rt, task, "reject");
        _ = try call_value(rt, reject, undefined_value, &.{thrown});
        return;
    };
    const on_value = make_closure(rt, consume_value, "", 1, task);
    const on_error = make_closure(rt, consume_error, "", 1, task);
    const promised_value = try promise_resolve(rt, promised);
    _ = try call_method(rt, promised_value, "then", &.{ on_value, on_error });
}

//
// Gathers one chunk a consumer pulled, as a buffer, and settles its promise with
// the gathered value when the stream ends.
//
pub fn consume_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(task));
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        try consume_finish(rt, task);
        return undefined_value;
    }
    const chunk = try optional_property(rt, result, "value");
    var buffer_chunk = chunk;
    if (value_module.is_string(chunk)) {
        buffer_chunk = try chunk_to_buffer(rt, state, chunk, "utf8");
    } else if (try is_array_buffer_view(rt, chunk)) {
        buffer_chunk = try chunk_to_buffer(rt, state, chunk, "utf8");
    } else {
        const text = try conversions.to_string(rt, chunk);
        buffer_chunk = try chunk_to_buffer(rt, state, text, "utf8");
    }
    const chunks = field(rt, task, "chunks");
    _ = try node_shared.array_push(rt, chunks, buffer_chunk);
    try consume_pull(rt, task);
    return undefined_value;
}

//
// Rejects a consumer's promise with the error its stream gave.
//
pub fn consume_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const reject = field(rt, task, "reject");
    _ = try call_value(rt, reject, undefined_value, &.{argument(call, 0)});
    return undefined_value;
}

//
// Settles a consumer's promise with its gathered chunks in the kind it names:
// text, json, buffer, arrayBuffer, bytes or blob.
//
pub fn consume_finish(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const state = field(rt, task, "state");
    const chunks = field(rt, task, "chunks");
    const buffer = try concat_buffers(rt, state, chunks);
    const resolve = field(rt, task, "resolve");
    const reject = field(rt, task, "reject");
    if (field_is_text(rt, task, "kind", "buffer")) {
        _ = try call_value(rt, resolve, undefined_value, &.{buffer});
    } else if (field_is_text(rt, task, "kind", "bytes")) {
        const constructor = try node_shared.read_global(rt, "Uint8Array");
        const made = try function.construct(rt, constructor, &.{buffer}, constructor);
        _ = try call_value(rt, resolve, undefined_value, &.{made});
    } else if (field_is_text(rt, task, "kind", "arrayBuffer")) {
        const backing = try property(rt, buffer, "buffer");
        const offset = try property(rt, buffer, "byteOffset");
        const length = try property(rt, buffer, "byteLength");
        const end = try operators.add(rt, offset, length);
        const made = try call_method(rt, backing, "slice", &.{ offset, end });
        _ = try call_value(rt, resolve, undefined_value, &.{made});
    } else if (field_is_text(rt, task, "kind", "blob")) {
        const made = try make_blob_value(rt, state, buffer);
        _ = try call_value(rt, resolve, undefined_value, &.{made});
    } else {
        const text = try call_method(rt, buffer, "toString", &.{
            node_shared.text_value(rt, "utf8"),
        });
        if (field_is_text(rt, task, "kind", "json")) {
            const json = try node_shared.read_global(rt, "JSON");
            const parsed = call_method(rt, json, "parse", &.{text}) catch {
                const thrown = promise.take_exception(rt);
                _ = try call_value(rt, reject, undefined_value, &.{thrown});
                return;
            };
            _ = try call_value(rt, resolve, undefined_value, &.{parsed});
        } else {
            _ = try call_value(rt, resolve, undefined_value, &.{text});
        }
    }
}

//
// Makes the Blob value a blob consumer gives while jsn has no Blob global: an
// object with size, type, text and arrayBuffer over the gathered bytes, tagged
// Blob as node's is.
//
pub fn make_blob_value(rt: *Runtime, state: Value, buffer: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(buffer));
    const global = runtime_state.intrinsic(rt, .global_object);
    const blob_constructor = try optional_property(rt, global, "Blob");
    if (is_function(blob_constructor)) {
        const parts = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, parts, buffer);
        const made = try function.construct(rt, blob_constructor, &.{parts}, blob_constructor);
        assert(value_module.is_object(made));
        return made;
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "buffer", buffer);
    const made = object.create_plain_object(rt);
    const size = try property(rt, buffer, "byteLength");
    node_shared.define_data(rt, made, "size", size, 7);
    const empty = node_shared.text_value(rt, "");
    node_shared.define_data(rt, made, "type", empty, 7);
    const text_method = make_closure(rt, blob_text, "text", 0, task);
    node_shared.define_data(rt, made, "text", text_method, 7);
    const buffer_method = make_closure(rt, blob_array_buffer, "arrayBuffer", 0, task);
    node_shared.define_data(rt, made, "arrayBuffer", buffer_method, 7);
    const bytes_method = make_closure(rt, blob_bytes, "bytes", 0, task);
    node_shared.define_data(rt, made, "bytes", bytes_method, 7);
    define.define_string_tag(rt, made, "Blob");
    assert(value_module.is_object(made));
    return made;
}

//
// Gives a promise for the text of a blob consumer's value.
//
pub fn blob_text(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const buffer = field(rt, task, "buffer");
    assert(value_module.is_object(buffer));
    const text = try call_method(rt, buffer, "toString", &.{
        node_shared.text_value(rt, "utf8"),
    });
    return promise_resolve(rt, text);
}

//
// Gives a promise for the ArrayBuffer of a blob consumer's value.
//
pub fn blob_array_buffer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const buffer = field(rt, task, "buffer");
    assert(value_module.is_object(buffer));
    const backing = try property(rt, buffer, "buffer");
    const offset = try property(rt, buffer, "byteOffset");
    const length = try property(rt, buffer, "byteLength");
    const end = try operators.add(rt, offset, length);
    const made = try call_method(rt, backing, "slice", &.{ offset, end });
    return promise_resolve(rt, made);
}

//
// Gives a promise for the bytes of a blob consumer's value.
//
pub fn blob_bytes(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const buffer = field(rt, task, "buffer");
    assert(value_module.is_object(buffer));
    const constructor = try node_shared.read_global(rt, "Uint8Array");
    const made = try function.construct(rt, constructor, &.{buffer}, constructor);
    return promise_resolve(rt, made);
}

//
// Gives a promise for the whole stream as text, as consumers.text does.
//
pub fn consume_text(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return consume_stream(rt, state, argument(call, 0), "text");
}

//
// Gives a promise for the whole stream parsed as JSON, as consumers.json does.
//
pub fn consume_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return consume_stream(rt, state, argument(call, 0), "json");
}

//
// Gives a promise for the whole stream as a Buffer, as consumers.buffer does.
//
pub fn consume_buffer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return consume_stream(rt, state, argument(call, 0), "buffer");
}

//
// Gives a promise for the whole stream as an ArrayBuffer, as consumers.arrayBuffer
// does.
//
pub fn consume_array_buffer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return consume_stream(rt, state, argument(call, 0), "arrayBuffer");
}

//
// Gives a promise for the whole stream as a Uint8Array, as consumers.bytes does.
//
pub fn consume_bytes(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return consume_stream(rt, state, argument(call, 0), "bytes");
}

//
// Gives a promise for the whole stream as a Blob, as consumers.blob does.
//
pub fn consume_blob(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return consume_stream(rt, state, argument(call, 0), "blob");
}

//
// Defines a plain constructible function on `target` under property `name` with
// function name `function_name`, which node gives many stream methods as the empty
// name, as a writable, enumerable and configurable property holding the shared
// state in its first slot. Returns the function.
//
pub fn define_stream_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    function_name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const made = node_shared.make_plain_function(rt, body, function_name, length, state);
    node_shared.define_data(rt, target, name, made, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines a non-enumerable method on `target`, as the iterator helpers are defined
// on Readable.prototype, holding the shared state in its first slot.
//
pub fn define_helper_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    const attributes = attribute.writable | attribute.configurable;
    node_shared.define_data(rt, target, name, made, attributes);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a stream class: a plain constructible function with its prototype chained
// to the parent class's prototype and the constructor chained to the parent, as
// node's stream classes inherit, holding the shared state in its first slot.
//
pub fn make_stream_class(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    parent: Value,
    state: Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const made = node_shared.make_plain_function(rt, body, name, 1, state);
    if (value_module.is_object(parent)) {
        _ = try object.set_prototype_of(rt, made, parent);
        const prototype = try property(rt, made, "prototype");
        const parent_prototype = try property(rt, parent, "prototype");
        _ = try object.set_prototype_of(rt, prototype, parent_prototype);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the prototype object of a stream class constructor.
//
pub fn prototype_of(rt: *Runtime, constructor: Value) Thrown!Value {
    assert(value_module.is_object(constructor));
    const prototype = try property(rt, constructor, "prototype");
    assert(value_module.is_object(prototype));
    return prototype;
}

//
// Defines the readable methods and accessors on Readable.prototype in node's
// order, with node's names, lengths and attributes.
//
pub fn define_readable_prototype(rt: *Runtime, state: Value, prototype: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(prototype));
    _ = define_stream_method(rt, prototype, "destroy", "destroy", destroy_method, 2, state);
    _ = define_stream_method(rt, prototype, "_undestroy", "undestroy", undestroy_method, 0, state);
    _ = define_stream_method(rt, prototype, "_destroy", "", default_destroy, 2, state);
    _ = define_stream_method(rt, prototype, "push", "", push_method, 2, state);
    _ = define_stream_method(rt, prototype, "unshift", "", unshift_method, 2, state);
    _ = define_stream_method(rt, prototype, "isPaused", "", is_paused_method, 0, state);
    _ = define_stream_method(rt, prototype, "setEncoding", "", set_encoding_method, 1, state);
    _ = define_stream_method(rt, prototype, "read", "", read_method, 1, state);
    _ = define_stream_method(rt, prototype, "_read", "", readable_default_read, 1, state);
    _ = define_stream_method(rt, prototype, "pipe", "", pipe_method, 2, state);
    _ = define_stream_method(rt, prototype, "unpipe", "", unpipe_method, 1, state);
    const on = define_stream_method(rt, prototype, "on", "", readable_on_method, 2, state);
    node_shared.define_data(rt, prototype, "addListener", on, attribute.default_data);
    const remove = define_stream_method(
        rt,
        prototype,
        "removeListener",
        "",
        readable_remove_listener_method,
        2,
        state,
    );
    node_shared.define_data(rt, prototype, "off", remove, attribute.default_data);
    _ = define_stream_method(
        rt,
        prototype,
        "removeAllListeners",
        "",
        readable_remove_all_method,
        1,
        state,
    );
    _ = define_stream_method(rt, prototype, "resume", "", resume_method, 0, state);
    _ = define_stream_method(rt, prototype, "pause", "", pause_method, 0, state);
    _ = define_stream_method(rt, prototype, "wrap", "", wrap_method, 1, state);
    _ = define_stream_method(rt, prototype, "iterator", "", iterator_method, 1, state);
    _ = define_stream_method(rt, prototype, "compose", "compose", compose_method, 2, state);
    define_state_accessor(rt, prototype, "readable", state_getter("readable"), null, state);
    define_state_accessor(
        rt,
        prototype,
        "readableDidRead",
        state_getter("readableDidRead"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "readableAborted",
        state_getter("readableAborted"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "readableHighWaterMark",
        state_getter("readableHighWaterMark"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "readableBuffer",
        state_getter("readableBuffer"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "readableFlowing",
        state_getter("readableFlowing"),
        readable_flowing_setter,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "readableLength",
        state_getter("readableLength"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "readableObjectMode",
        state_getter("readableObjectMode"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "readableEncoding",
        state_getter("readableEncoding"),
        null,
        state,
    );
    define_state_accessor(rt, prototype, "errored", state_getter("errored"), null, state);
    define_state_accessor(rt, prototype, "closed", state_getter("closed"), null, state);
    define_state_accessor(
        rt,
        prototype,
        "destroyed",
        state_getter("destroyed"),
        destroyed_setter,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "readableEnded",
        state_getter("readableEnded"),
        null,
        state,
    );
    _ = define_helper_method(rt, prototype, "drop", drop_method, 1, state);
    _ = define_helper_method(rt, prototype, "filter", filter_method, 2, state);
    _ = define_helper_method(rt, prototype, "flatMap", flat_map_method, 2, state);
    _ = define_helper_method(rt, prototype, "map", map_method, 2, state);
    _ = define_helper_method(rt, prototype, "take", take_method, 1, state);
    _ = define_helper_method(rt, prototype, "every", every_method, 1, state);
    _ = define_helper_method(rt, prototype, "forEach", for_each_method, 2, state);
    _ = define_helper_method(rt, prototype, "reduce", reduce_method, 3, state);
    _ = define_helper_method(rt, prototype, "toArray", to_array_method, 1, state);
    _ = define_helper_method(rt, prototype, "some", some_method, 1, state);
    _ = define_helper_method(rt, prototype, "find", find_method, 2, state);
    const async_method = make_closure(rt, iterator_method, "[Symbol.asyncIterator]", 0, state);
    const async_key = runtime_state.well_known_symbol(rt, .async_iterator);
    object.define_property_with_attributes(
        rt,
        prototype,
        async_key,
        async_method,
        attribute.writable | attribute.configurable,
    );
}

//
// Defines the writable methods and accessors on a prototype in node's order, for
// Writable.prototype and, with the destroy methods left to Readable, the writable
// half of Duplex.prototype.
//
pub fn define_writable_prototype(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    with_destroy: bool,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(prototype));
    if (with_destroy) {
        _ = define_stream_method(rt, prototype, "pipe", "", writable_pipe_method, 0, state);
    }
    _ = define_stream_method(rt, prototype, "write", "", write_method, 3, state);
    _ = define_stream_method(rt, prototype, "cork", "", cork_method, 0, state);
    _ = define_stream_method(rt, prototype, "uncork", "", uncork_method, 0, state);
    _ = define_stream_method(
        rt,
        prototype,
        "setDefaultEncoding",
        "setDefaultEncoding",
        set_default_encoding_method,
        1,
        state,
    );
    _ = define_stream_method(rt, prototype, "_write", "", writable_default_write, 3, state);
    node_shared.define_data(rt, prototype, "_writev", null_value, attribute.default_data);
    _ = define_stream_method(rt, prototype, "end", "", end_method, 3, state);
    if (with_destroy) {
        define_state_accessor(rt, prototype, "closed", state_getter("closed"), null, state);
        define_state_accessor(
            rt,
            prototype,
            "destroyed",
            state_getter("destroyed"),
            destroyed_setter,
            state,
        );
    }
    define_state_accessor(
        rt,
        prototype,
        "writable",
        state_getter("writable"),
        writable_setter,
        state,
    );
    if (!with_destroy) {
        define_state_accessor(
            rt,
            prototype,
            "writableHighWaterMark",
            state_getter("writableHighWaterMark"),
            null,
            state,
        );
        define_state_accessor(
            rt,
            prototype,
            "writableObjectMode",
            state_getter("writableObjectMode"),
            null,
            state,
        );
        define_state_accessor(
            rt,
            prototype,
            "writableBuffer",
            state_getter("writableBuffer"),
            null,
            state,
        );
        define_state_accessor(
            rt,
            prototype,
            "writableLength",
            state_getter("writableLength"),
            null,
            state,
        );
        define_state_accessor(
            rt,
            prototype,
            "writableFinished",
            state_getter("writableFinished"),
            null,
            state,
        );
        define_state_accessor(
            rt,
            prototype,
            "writableCorked",
            state_getter("writableCorked"),
            null,
            state,
        );
        define_state_accessor(
            rt,
            prototype,
            "writableEnded",
            state_getter("writableEnded"),
            null,
            state,
        );
        define_state_accessor(
            rt,
            prototype,
            "writableNeedDrain",
            state_getter("writableNeedDrain"),
            null,
            state,
        );
        define_state_accessor(
            rt,
            prototype,
            "destroyed",
            state_getter("destroyed"),
            destroyed_setter,
            state,
        );
        return;
    }
    define_state_accessor(
        rt,
        prototype,
        "writableFinished",
        state_getter("writableFinished"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "writableObjectMode",
        state_getter("writableObjectMode"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "writableBuffer",
        state_getter("writableBuffer"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "writableEnded",
        state_getter("writableEnded"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "writableNeedDrain",
        state_getter("writableNeedDrain"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "writableHighWaterMark",
        state_getter("writableHighWaterMark"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "writableCorked",
        state_getter("writableCorked"),
        null,
        state,
    );
    define_state_accessor(
        rt,
        prototype,
        "writableLength",
        state_getter("writableLength"),
        null,
        state,
    );
    define_state_accessor(rt, prototype, "errored", state_getter("errored"), null, state);
    define_state_accessor(
        rt,
        prototype,
        "writableAborted",
        state_getter("writableAborted"),
        null,
        state,
    );
    _ = define_stream_method(rt, prototype, "destroy", "", destroy_method, 2, state);
    _ = define_stream_method(rt, prototype, "_undestroy", "undestroy", undestroy_method, 0, state);
    _ = define_stream_method(rt, prototype, "_destroy", "", default_destroy, 2, state);
}

//
// Defines a static function on a stream class constructor as a writable,
// enumerable and configurable property, as node's assignments define them, holding
// the shared state in its first slot.
//
pub fn define_stream_static(
    rt: *Runtime,
    constructor: Value,
    name: []const u8,
    function_name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(constructor));
    const made = node_shared.make_plain_function(rt, body, function_name, length, state);
    node_shared.define_data(rt, constructor, name, made, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Gives the promises object Stream.promises holds, making it on first read with
// the finished and pipeline functions stream/promises exports.
//
pub fn promises_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const existing = try node_shared.state_get(rt, state, "promisesObject");
    if (value_module.is_object(existing)) {
        return existing;
    }
    const made = object.create_plain_object(rt);
    const finished = try node_shared.state_get(rt, state, "promisesFinished");
    node_shared.define_data(rt, made, "finished", finished, 7);
    const pipeline = try node_shared.state_get(rt, state, "promisesPipeline");
    node_shared.define_data(rt, made, "pipeline", pipeline, 7);
    node_shared.state_set(rt, state, "promisesObject", made);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns whether a value is a writable stream, as Writable[Symbol.hasInstance]
// does: an instance of Writable or a duplex carrying a writable side, which the
// prototype chain alone does not reach.
//
pub fn writable_has_instance(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    if (try operators.ordinary_has_instance(rt, call.this, given)) {
        return true_value;
    }
    if (!value_module.is_object(given)) {
        return false_value;
    }
    const holder = try holder_of(rt, state, given);
    if (holder == undefined_value) {
        return false_value;
    }
    if (writable_record(rt, holder) == undefined_value) {
        return false_value;
    }
    return true_value;
}

//
// Makes every stream class and helper function, keeps each in the shared state
// under its export name, and returns the Stream constructor, which is the module's
// default export with the helpers and classes as its properties in node's order.
//
pub fn create_stream_classes(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const readable_state = node_shared.make_plain_function(
        rt,
        state_constructor,
        "ReadableState",
        1,
        state,
    );
    node_shared.state_set(rt, state, "ReadableState", readable_state);
    node_shared.state_set(rt, state, "stateRecords", try node_shared.make_weak_map(rt));
    const state_prototype = try property(rt, readable_state, "prototype");
    define_state_accessor(rt, state_prototype, "reading", state_reading_getter, state_reading_setter, state);
    const writable_state = node_shared.make_plain_function(
        rt,
        state_constructor,
        "WritableState",
        1,
        state,
    );
    node_shared.state_set(rt, state, "WritableState", writable_state);
    const stream = try make_stream_class(rt, stream_constructor, "Stream", emitter, state);
    node_shared.state_set(rt, state, "Stream", stream);
    const stream_prototype = try prototype_of(rt, stream);
    _ = define_stream_method(rt, stream_prototype, "pipe", "", stream_pipe_method, 2, state);
    _ = define_stream_method(
        rt,
        stream_prototype,
        "eventNames",
        "eventNames",
        stream_event_names_method,
        0,
        state,
    );
    const readable = try make_stream_class(rt, readable_constructor, "Readable", stream, state);
    node_shared.state_set(rt, state, "Readable", readable);
    try define_readable_prototype(rt, state, try prototype_of(rt, readable));
    const writable = try make_stream_class(rt, writable_constructor, "Writable", stream, state);
    node_shared.state_set(rt, state, "Writable", writable);
    try define_writable_prototype(rt, state, try prototype_of(rt, writable), true);
    const duplex = try make_stream_class(rt, duplex_constructor, "Duplex", readable, state);
    node_shared.state_set(rt, state, "Duplex", duplex);
    const duplex_side = try make_stream_class(
        rt,
        duplex_constructor,
        "DuplexSide",
        duplex,
        state,
    );
    node_shared.state_set(rt, state, "DuplexSide", duplex_side);
    const duplexify = try make_stream_class(rt, duplex_constructor, "Duplexify", duplex, state);
    node_shared.state_set(rt, state, "Duplexify", duplexify);
    const has_instance = make_closure(rt, writable_has_instance, "[Symbol.hasInstance]", 1, state);
    const has_key = runtime_state.well_known_symbol(rt, .has_instance);
    object.define_property_with_attributes(rt, writable, has_key, has_instance, 0);
    const duplex_prototype = try prototype_of(rt, duplex);
    try define_writable_prototype(rt, state, duplex_prototype, false);
    _ = define_stream_method(rt, duplex_prototype, "destroy", "", destroy_method, 2, state);
    const transform = try make_stream_class(rt, transform_constructor, "Transform", duplex, state);
    node_shared.state_set(rt, state, "Transform", transform);
    const transform_prototype = try prototype_of(rt, transform);
    const final_function = define_stream_method(rt, transform_prototype, "_final", "final", transform_final, 1, state);
    node_shared.state_set(rt, state, "transformFinal", final_function);
    node_shared.state_set(rt, state, "transformPrefinish", node_shared.make_plain_function(rt, transform_prefinish, "prefinish", 0, state));
    _ = define_stream_method(
        rt,
        transform_prototype,
        "_transform",
        "",
        transform_not_implemented,
        3,
        state,
    );
    _ = define_stream_method(rt, transform_prototype, "_write", "", transform_write, 3, state);
    _ = define_stream_method(rt, transform_prototype, "_read", "", transform_read, 0, state);
    const passthrough = try make_stream_class(
        rt,
        passthrough_constructor,
        "PassThrough",
        transform,
        state,
    );
    node_shared.state_set(rt, state, "PassThrough", passthrough);
    const passthrough_prototype = try prototype_of(rt, passthrough);
    _ = define_stream_method(
        rt,
        passthrough_prototype,
        "_transform",
        "",
        passthrough_transform,
        3,
        state,
    );
    try define_stream_statics(rt, state, stream, readable, writable, duplex);
    assert(value_module.is_object(stream));
    return stream;
}

//
// Defines the static properties of Stream, Readable, Writable and Duplex in
// node's order: the state checks and helpers on Stream, which is the module's
// default export, and each class's own statics.
//
pub fn define_stream_statics(
    rt: *Runtime,
    state: Value,
    stream: Value,
    readable: Value,
    writable: Value,
    duplex: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(stream));
    const helpers = [_]struct {
        name: []const u8,
        function_name: []const u8,
        body: define.NativeBody,
        length: u32,
    }{
        .{
            .name = "isDestroyed",
            .function_name = "isDestroyed",
            .body = is_destroyed_static,
            .length = 1,
        },
        .{
            .name = "isDisturbed",
            .function_name = "isDisturbed",
            .body = is_disturbed_static,
            .length = 1,
        },
        .{
            .name = "isErrored",
            .function_name = "isErrored",
            .body = is_errored_static,
            .length = 1,
        },
        .{
            .name = "isReadable",
            .function_name = "isReadable",
            .body = is_readable_static,
            .length = 1,
        },
        .{
            .name = "isWritable",
            .function_name = "isWritable",
            .body = is_writable_static,
            .length = 1,
        },
    };
    inline for (helpers) |helper| {
        const made = define_stream_static(
            rt,
            stream,
            helper.name,
            helper.function_name,
            helper.body,
            helper.length,
            state,
        );
        node_shared.state_set(rt, state, helper.name, made);
    }
    node_shared.define_data(rt, stream, "Readable", readable, 7);
    node_shared.define_data(rt, stream, "Writable", writable, 7);
    const duplex_value = try node_shared.state_get(rt, state, "Duplex");
    node_shared.define_data(rt, stream, "Duplex", duplex_value, 7);
    const transform_value = try node_shared.state_get(rt, state, "Transform");
    node_shared.define_data(rt, stream, "Transform", transform_value, 7);
    const passthrough_value = try node_shared.state_get(rt, state, "PassThrough");
    node_shared.define_data(rt, stream, "PassThrough", passthrough_value, 7);
    const duplex_pair_fn = define_stream_static(
        rt,
        stream,
        "duplexPair",
        "duplexPair",
        duplex_pair_static,
        1,
        state,
    );
    node_shared.state_set(rt, state, "duplexPair", duplex_pair_fn);
    const pipeline_fn = define_stream_static(
        rt,
        stream,
        "pipeline",
        "pipeline",
        pipeline_static,
        0,
        state,
    );
    node_shared.state_set(rt, state, "pipeline", pipeline_fn);
    const add_abort_fn = define_stream_static(
        rt,
        stream,
        "addAbortSignal",
        "addAbortSignal",
        add_abort_signal_static,
        2,
        state,
    );
    node_shared.state_set(rt, state, "addAbortSignal", add_abort_fn);
    const finished_fn = define_stream_static(
        rt,
        stream,
        "finished",
        "eos",
        finished_static,
        3,
        state,
    );
    node_shared.state_set(rt, state, "finished", finished_fn);
    const destroy_fn = define_stream_static(
        rt,
        stream,
        "destroy",
        "destroyer",
        destroy_static,
        2,
        state,
    );
    node_shared.state_set(rt, state, "destroy", destroy_fn);
    const compose_fn = define_stream_static(
        rt,
        stream,
        "compose",
        "compose",
        compose_static,
        0,
        state,
    );
    node_shared.state_set(rt, state, "compose", compose_fn);
    const set_mark_fn = define_stream_static(
        rt,
        stream,
        "setDefaultHighWaterMark",
        "setDefaultHighWaterMark",
        set_default_high_water_mark,
        2,
        state,
    );
    node_shared.state_set(rt, state, "setDefaultHighWaterMark", set_mark_fn);
    const get_mark_fn = define_stream_static(
        rt,
        stream,
        "getDefaultHighWaterMark",
        "getDefaultHighWaterMark",
        get_default_high_water_mark,
        1,
        state,
    );
    node_shared.state_set(rt, state, "getDefaultHighWaterMark", get_mark_fn);
    const promises_finished_fn = make_async_function(
        rt,
        promises_finished,
        "finished",
        2,
        state,
    );
    node_shared.state_set(rt, state, "promisesFinished", promises_finished_fn);
    const promises_pipeline_fn = make_async_function(
        rt,
        promises_pipeline,
        "pipeline",
        0,
        state,
    );
    node_shared.state_set(rt, state, "promisesPipeline", promises_pipeline_fn);
    node_shared.state_set(rt, state, "promisesObject", undefined_value);
    const promises_key = define.key_of(rt, "promises");
    const getter = define.create_function(
        rt,
        promises_getter,
        define.accessor_name(rt, promises_key, "get "),
        0,
    );
    define.slots_of(getter)[0] = state;
    object.define_accessor_with_attributes(
        rt,
        stream,
        promises_key,
        getter,
        undefined_value,
        attribute.enumerable | attribute.configurable,
    );
    node_shared.define_data(rt, stream, "Stream", stream, 7);
    const is_view_fn = define_stream_static(
        rt,
        stream,
        "_isArrayBufferView",
        "isView",
        is_array_buffer_view_static,
        1,
        state,
    );
    node_shared.state_set(rt, state, "_isArrayBufferView", is_view_fn);
    const is_uint8_fn = define_stream_static(
        rt,
        stream,
        "_isUint8Array",
        "isUint8Array",
        is_uint8_array_static,
        1,
        state,
    );
    node_shared.state_set(rt, state, "_isUint8Array", is_uint8_fn);
    const to_buffer_fn = define_stream_static(
        rt,
        stream,
        "_uint8ArrayToBuffer",
        "_uint8ArrayToBuffer",
        uint8_array_to_buffer_static,
        1,
        state,
    );
    node_shared.state_set(rt, state, "_uint8ArrayToBuffer", to_buffer_fn);
    const readable_state = try node_shared.state_get(rt, state, "ReadableState");
    node_shared.define_data(rt, readable, "ReadableState", readable_state, 7);
    _ = define_stream_static(rt, readable, "_fromList", "_fromList", readable_from_list, 2, state);
    _ = define_stream_static(rt, readable, "from", "from", readable_from_static, 2, state);
    _ = define_stream_static(rt, readable, "fromWeb", "fromWeb", readable_from_web, 2, state);
    _ = define_stream_static(rt, readable, "toWeb", "toWeb", readable_to_web, 1, state);
    _ = define_stream_static(rt, readable, "wrap", "wrap", readable_wrap_static, 2, state);
    const writable_state = try node_shared.state_get(rt, state, "WritableState");
    node_shared.define_data(rt, writable, "WritableState", writable_state, 7);
    _ = define_stream_static(
        rt,
        writable,
        "writeKnownBuffer",
        "writeKnownBuffer",
        write_known_buffer_static,
        3,
        state,
    );
    _ = define_stream_static(rt, writable, "fromWeb", "fromWeb", writable_from_web, 2, state);
    _ = define_stream_static(rt, writable, "toWeb", "toWeb", writable_to_web, 1, state);
    _ = define_stream_static(rt, duplex, "fromWeb", "fromWeb", duplex_from_web, 2, state);
    _ = define_stream_static(rt, duplex, "toWeb", "toWeb", duplex_to_web, 1, state);
    _ = define_stream_static(rt, duplex, "from", "from", duplex_from_static, 2, state);
}

//
// Fills node:stream's exports: the Stream constructor as the default export, with
// the classes and helpers as named exports in node's order. The dependencies, in
// the order the module table lists them, are node:events, node:internal/errors,
// node:buffer, node:string_decoder and node:internal/globals/process.
//
pub fn evaluate_stream(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = node_shared.make_state(rt);
    const emitter = try node_modules.dependency_export(rt, index, 0, "EventEmitter");
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    node_shared.state_set(rt, state, "addAbortListener", try node_modules.dependency_export(rt, index, 0, "addAbortListener"));
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "inspect",
        "validateAbortSignal",  "validateFunction",      "validateObject",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 1, name);
        node_shared.state_set(rt, state, name, value);
    }
    const buffer = try node_modules.dependency_export(rt, index, 2, "Buffer");
    node_shared.state_set(rt, state, "Buffer", buffer);
    const decoder = try node_modules.dependency_export(rt, index, 3, "StringDecoder");
    node_shared.state_set(rt, state, "StringDecoder", decoder);
    const process = try node_modules.dependency_export(rt, index, 4, "default");
    node_shared.state_set(rt, state, "process", process);
    const web_readable = try node_modules.dependency_export(rt, index, 5, "ReadableStream");
    node_shared.state_set(rt, state, "WebReadableStream", web_readable);
    const web_writable = try node_modules.dependency_export(rt, index, 5, "WritableStream");
    node_shared.state_set(rt, state, "WebWritableStream", web_writable);
    const holders = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "holders", holders);
    // node's default byte high water mark is 16 KiB on Windows and 64 KiB elsewhere.
    const default_mark: f64 = if (rt.platform.os == .windows) 16384 else 65536;
    node_shared.state_set(rt, state, "defaultHighWaterMark", value_module.from_number(default_mark));
    node_shared.state_set(rt, state, "defaultObjectHighWaterMark", value_module.from_number(16));
    const stream = try create_stream_classes(rt, state);
    try node_modules.set_export(rt, index, "default", stream);
    const names = [_][]const u8{
        "isDestroyed", "isDisturbed", "isErrored", "isReadable", "isWritable",
        "Readable",    "Writable",    "Duplex",    "Transform",  "PassThrough",
        "duplexPair",  "pipeline",    "addAbortSignal", "finished", "destroy",
        "compose",     "setDefaultHighWaterMark", "getDefaultHighWaterMark",
    };
    for (names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        try node_modules.set_export(rt, index, name, value);
    }
    const promises = try property(rt, stream, "promises");
    try node_modules.set_export(rt, index, "promises", promises);
    try node_modules.set_export(rt, index, "Stream", stream);
    const internal_names = [_][]const u8{
        "_isArrayBufferView", "_isUint8Array", "_uint8ArrayToBuffer",
    };
    for (internal_names) |name| {
        const value = try node_shared.state_get(rt, state, name);
        try node_modules.set_export(rt, index, name, value);
    }
    assert(value_module.is_object(stream));
}

//
// Fills node:stream/promises' exports from node:stream's promises object: the
// same finished and pipeline functions, as node gives them.
//
pub fn evaluate_stream_promises(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const promises = try node_modules.dependency_export(rt, index, 0, "promises");
    assert(value_module.is_object(promises));
    try node_modules.set_export(rt, index, "default", promises);
    const finished = try property(rt, promises, "finished");
    try node_modules.set_export(rt, index, "finished", finished);
    const pipeline = try property(rt, promises, "pipeline");
    try node_modules.set_export(rt, index, "pipeline", pipeline);
}

//
// Fills node:stream/consumers' exports: arrayBuffer, blob, buffer, bytes, text and
// json as named exports and in the default object, in node's order. The module
// reads the stream state from node:stream's Stream constructor.
//
pub fn evaluate_stream_consumers(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const stream = try node_modules.dependency_export(rt, index, 0, "default");
    assert(value_module.is_object(stream));
    const state = define.slots_of(stream)[0];
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    try node_modules.set_export(rt, index, "default", made);
    const entries = [_]struct {
        name: []const u8,
        body: define.NativeBody,
    }{
        .{ .name = "arrayBuffer", .body = consume_array_buffer },
        .{ .name = "blob", .body = consume_blob },
        .{ .name = "buffer", .body = consume_buffer },
        .{ .name = "bytes", .body = consume_bytes },
        .{ .name = "text", .body = consume_text },
        .{ .name = "json", .body = consume_json },
    };
    inline for (entries) |entry| {
        const made_function = make_async_function(rt, entry.body, entry.name, 1, state);
        node_shared.define_data(rt, made, entry.name, made_function, 7);
        try node_modules.set_export(rt, index, entry.name, made_function);
    }
    assert(value_module.is_object(made));
}

test {
    _ = @import("node-stream.test.zig");
}
