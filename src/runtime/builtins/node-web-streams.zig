//
// Implements the Web Streams API and the Blob and File globals in Zig, following
// the WHATWG Streams and File API standards as node v26 gives them: ReadableStream
// (default and byte streams, with BYOB readers), WritableStream, TransformStream,
// the queuing strategies, TextEncoderStream and TextDecoderStream, and Blob and
// File with the object URL registry URL.createObjectURL and
// buffer.resolveObjectURL share, and CompressionStream and
// DecompressionStream over the zlib and brotli cores. Each instance keeps its working state in a
// record only this module reaches, held in a WeakMap keyed by the instance, as
// the other globals modules keep theirs. docs/streams.md explains how streams
// work and docs/node-modules.md how built-in modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const brotli_core = @import("node-brotli-core.zig");
const node_modules = @import("node-modules.zig");
const zlib_core = @import("node-zlib-core.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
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
// module keeps the working state of a stream, a reader, a queued chunk or a
// scheduled task where JavaScript code cannot reach it.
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
// Stores the text `text` in field `name` of record `record`.
//
pub fn set_field_text(rt: *Runtime, record: Value, name: []const u8, text: []const u8) void {
    assert(name.len > 0);
    assert(text.len > 0);
    set_field(rt, record, name, node_shared.text_value(rt, text));
    assert(field_is_text(rt, record, name, text));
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
// Calls `callee` with `this` and `arguments` and returns what it returns.
//
pub fn call_value(rt: *Runtime, callee: Value, this: Value, arguments: []const Value) Thrown!Value {
    assert(value_module.is_object(callee));
    return function.call(rt, callee, this, arguments);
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
    assert(target != undefined_value);
    assert(target != null_value);
    return node_shared.call_method(rt, target, name, arguments);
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
// Returns a promise resolved with `value`, as Promise.resolve does.
//
pub fn promise_resolve(rt: *Runtime, value: Value) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    assert(value_module.is_object(constructor));
    const made = try promise.promise_resolve(rt, constructor, value);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a promise rejected with `reason`, as Promise.reject does.
//
pub fn promise_reject(rt: *Runtime, reason: Value) Value {
    const made = promise.create_intrinsic_promise(rt);
    assert(value_module.is_object(made));
    promise.reject_promise(rt, made, reason);
    return made;
}

//
// Marks a promise's rejection as handled, as node does for a reader's closed and
// a writer's ready and closed promises, so a rejection nobody reads does not end
// the program. Reading the promise still gives the rejection.
//
pub fn mark_handled(rt: *Runtime, given: Value) Thrown!void {
    assert(value_module.is_object(given));
    const task = make_record(rt);
    const noop = make_closure(rt, noop_algorithm, "", 1, task);
    _ = try call_method(rt, given, "then", &.{ undefined_value, noop });
}

//
// Attaches the fulfilment and rejection handlers a task record holds to the
// promise `given` resolves to, as a then call with two closures does.
//
pub fn attach_handlers(
    rt: *Runtime,
    given: Value,
    comptime on_fulfilled: define.NativeBody,
    comptime on_rejected: define.NativeBody,
    task: Value,
) Thrown!void {
    assert(value_module.is_object(task));
    const resolved = try promise_resolve(rt, given);
    const fulfilled = make_closure(rt, on_fulfilled, "", 1, task);
    const rejected = make_closure(rt, on_rejected, "", 1, task);
    _ = try call_method(rt, resolved, "then", &.{ fulfilled, rejected });
}

//
// Throws a TypeError with the message `text`, as the WebIDL conversions and the
// stream algorithms throw for a value of the wrong kind.
//
pub fn throw_type_error(rt: *Runtime, text: []const u8) Thrown {
    assert(text.len > 0);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, text);
    return errors.throw_built(rt, .type_error, &message);
}

//
// Throws a RangeError with the message `text`.
//
pub fn throw_range_error(rt: *Runtime, text: []const u8) Thrown {
    assert(text.len > 0);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, text);
    return errors.throw_built(rt, .range_error, &message);
}

//
// Throws the ERR_INVALID_THIS error for `type_name`, as a method or getter does on
// an object the class did not make. The constructor comes from the shared state,
// where the module put node:internal/errors' export.
//
pub fn throw_invalid_this(rt: *Runtime, state: Value, type_name: []const u8) Thrown {
    assert(type_name.len > 0);
    return node_shared.throw_invalid_this(rt, state, type_name);
}

//
// Returns the state record `this` holds in the WeakMap the shared state keeps
// under `map_name`, or throws ERR_INVALID_THIS for `type_name` when the map holds
// no record for `this`.
//
pub fn instance_record(
    rt: *Runtime,
    state: Value,
    map_name: []const u8,
    this: Value,
    type_name: []const u8,
) Thrown!Value {
    assert(map_name.len > 0);
    assert(type_name.len > 0);
    return node_shared.instance_state(rt, state, map_name, this, type_name);
}

//
// Returns the state record `value` holds in the WeakMap under `map_name`, or
// undefined when the map holds none for it, for the checks that ask whether a
// value is one of this module's instances without throwing.
//
pub fn record_of(rt: *Runtime, state: Value, map_name: []const u8, value: Value) Thrown!Value {
    assert(map_name.len > 0);
    if (!value_module.is_object(value)) {
        return undefined_value;
    }
    const map = try node_shared.state_get(rt, state, map_name);
    const held = try node_shared.call_weak_map(rt, map, "get", &.{value});
    assert(held == undefined_value or value_module.is_object(held));
    return held;
}

//
// Stores `record` as the state of `instance` in the WeakMap under `map_name`.
//
pub fn set_instance_record(
    rt: *Runtime,
    state: Value,
    map_name: []const u8,
    instance: Value,
    record: Value,
) Thrown!void {
    assert(map_name.len > 0);
    assert(value_module.is_object(instance));
    const map = try node_shared.state_get(rt, state, map_name);
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, record });
}

//
// Returns how many elements the array `list` holds.
//
pub fn list_length(rt: *Runtime, list: Value) Thrown!u64 {
    assert(value_module.is_object(list));
    const length = try node_shared.array_length(rt, list);
    assert(length <= 0xffff_ffff);
    return length;
}

//
// Returns element `index` of the array `list`.
//
pub fn list_at(rt: *Runtime, list: Value, index: u64) Thrown!Value {
    assert(value_module.is_object(list));
    assert(index <= 0xffff_ffff);
    return node_shared.array_at(rt, list, index);
}

//
// Removes and returns the first element of the array `list`, as shift does. The
// caller has checked the list holds an element.
//
pub fn list_shift(rt: *Runtime, list: Value) Thrown!Value {
    assert(value_module.is_object(list));
    assert(try list_length(rt, list) > 0);
    return node_shared.array_remove_at(rt, list, 0);
}

//
// Returns the Uint8Array constructor, from the intrinsic prototype, so replacing
// the global does not change what this module makes.
//
pub fn uint8_array_constructor(rt: *Runtime) Thrown!Value {
    const prototype = runtime_state.intrinsic(rt, .uint8_array_prototype);
    assert(value_module.is_object(prototype));
    const constructor = try property(rt, prototype, "constructor");
    assert(is_function(constructor));
    return constructor;
}

//
// Returns a new Uint8Array of `length` bytes, zero filled.
//
pub fn make_uint8_array(rt: *Runtime, length: u64) Thrown!Value {
    assert(length <= 0xffff_ffff);
    const constructor = try uint8_array_constructor(rt);
    const made = try function.construct(
        rt,
        constructor,
        &.{value_module.from_number(@floatFromInt(length))},
        constructor,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Returns whether `value` is an ArrayBuffer view, as ArrayBuffer.isView does.
//
pub fn is_array_buffer_view(rt: *Runtime, value: Value) Thrown!bool {
    const constructor = runtime_state.intrinsic(rt, .array_buffer_constructor);
    assert(value_module.is_object(constructor));
    const given = try call_method(rt, constructor, "isView", &.{value});
    assert(value_module.is_boolean(given));
    return given == true_value;
}

//
// Returns whether `value` is an ArrayBuffer, as the instanceof check does.
//
pub fn is_array_buffer(rt: *Runtime, value: Value) Thrown!bool {
    const constructor = runtime_state.intrinsic(rt, .array_buffer_constructor);
    assert(value_module.is_object(constructor));
    const given = try operators.instance_of(rt, value, constructor);
    return given;
}

//
// Returns the byte length of the view or buffer `value`.
//
pub fn byte_length_of(rt: *Runtime, value: Value) Thrown!u64 {
    assert(value_module.is_object(value));
    const length = try property(rt, value, "byteLength");
    const count = try conversions.to_length(rt, length);
    assert(count >= 0);
    return @intFromFloat(count);
}

//
// Returns a Uint8Array holding a copy of the bytes of the view or buffer `value`.
//
pub fn copy_bytes(rt: *Runtime, value: Value) Thrown!Value {
    assert(value_module.is_object(value));
    var view = value;
    if (try is_array_buffer(rt, value)) {
        const constructor = try uint8_array_constructor(rt);
        view = try function.construct(rt, constructor, &.{value}, constructor);
    }
    const length = try byte_length_of(rt, view);
    const made = try make_uint8_array(rt, length);
    const source = try uint8_view_of(rt, view);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const byte = try list_at(rt, source, index);
        try node_shared.array_set(rt, made, index, byte);
    }
    assert(try byte_length_of(rt, made) == length);
    return made;
}

//
// Returns a Uint8Array over the same bytes as the view `value`, without copying.
//
pub fn uint8_view_of(rt: *Runtime, value: Value) Thrown!Value {
    assert(value_module.is_object(value));
    const buffer = try property(rt, value, "buffer");
    const offset = try property(rt, value, "byteOffset");
    const length = try property(rt, value, "byteLength");
    const constructor = try uint8_array_constructor(rt);
    const made = try function.construct(rt, constructor, &.{ buffer, offset, length }, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a read result object, { value, done }, as a reader's read promise
// resolves with.
//
pub fn make_read_result(rt: *Runtime, value: Value, done: bool) Value {
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "value", value, attribute.default_data);
    var held = false_value;
    if (done) {
        held = true_value;
    }
    node_shared.define_data(rt, made, "done", held, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the desired size of a readable stream record: its high water mark less
// the size of its queue, or null when the stream is closed and the reader is
// gone, or zero when it is errored, as the controller's desiredSize reads.
//
pub fn readable_desired_size(rt: *Runtime, record: Value) f64 {
    assert(value_module.is_object(record));
    if (field_is_text(rt, record, "state", "errored")) {
        return 0;
    }
    if (field_is_text(rt, record, "state", "closed")) {
        return 0;
    }
    const mark = field_number(rt, record, "highWaterMark");
    const queued = field_number(rt, record, "queueTotalSize");
    assert(mark >= 0);
    return mark - queued;
}

//
// Returns whether a readable stream record wants a pull: it is readable, not
// close-requested, started, and either a read is waiting or its desired size is
// above zero.
//
pub fn readable_should_pull(rt: *Runtime, record: Value) Thrown!bool {
    assert(value_module.is_object(record));
    if (!field_is_text(rt, record, "state", "readable")) {
        return false;
    }
    if (field_bool(rt, record, "closeRequested")) {
        return false;
    }
    if (!field_bool(rt, record, "started")) {
        return false;
    }
    const reader = field(rt, record, "reader");
    if (reader != undefined_value) {
        const reader_record = field(rt, record, "readerRecord");
        const requests = field(rt, reader_record, "readRequests");
        if (try list_length(rt, requests) > 0) {
            return true;
        }
        const pull_intos = field(rt, record, "pendingPullIntos");
        if (try list_length(rt, pull_intos) > 0) {
            return true;
        }
    }
    return readable_desired_size(rt, record) > 0;
}

//
// Calls a readable stream's pull algorithm when it wants one, holding the pulling
// flag while the promise it gives is unsettled and pulling again after it settles
// when a read arrived meanwhile, as the standard's pull steps do.
//
pub fn readable_pull(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    if (!try readable_should_pull(rt, record)) {
        return;
    }
    if (field_bool(rt, record, "pulling")) {
        set_field_bool(rt, record, "pullAgain", true);
        return;
    }
    assert(!field_bool(rt, record, "pulling"));
    set_field_bool(rt, record, "pulling", true);
    const algorithm = field(rt, record, "pullAlgorithm");
    const controller = field(rt, record, "controller");
    const given = call_value(rt, algorithm, undefined_value, &.{controller}) catch {
        const thrown = promise.take_exception(rt);
        set_field_bool(rt, record, "pulling", false);
        try readable_error(rt, record, thrown);
        return;
    };
    const task = make_record(rt);
    set_field(rt, task, "record", record);
    try attach_handlers(rt, given, readable_pull_fulfilled, readable_pull_rejected, task);
}

//
// Runs when a pull algorithm's promise fulfils: clears the pulling flag and pulls
// again when a read arrived while it ran.
//
pub fn readable_pull_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    assert(value_module.is_object(record));
    set_field_bool(rt, record, "pulling", false);
    if (field_bool(rt, record, "pullAgain")) {
        set_field_bool(rt, record, "pullAgain", false);
        try readable_pull(rt, record);
    }
    return undefined_value;
}

//
// Runs when a pull algorithm's promise rejects: errors the stream with the
// rejection reason.
//
pub fn readable_pull_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    assert(value_module.is_object(record));
    set_field_bool(rt, record, "pulling", false);
    try readable_error(rt, record, argument(call, 0));
    return undefined_value;
}

//
// Errors a readable stream with `reason`: clears its queue, rejects its waiting
// reads and its reader's closed promise, and drops its pending BYOB requests.
//
pub fn readable_error(rt: *Runtime, record: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(record));
    if (!field_is_text(rt, record, "state", "readable")) {
        return;
    }
    set_field_text(rt, record, "state", "errored");
    set_field(rt, record, "storedError", reason);
    try settle_stream_closed_promise(rt, record, reason);
    set_field(rt, record, "queue", node_shared.make_array(rt));
    set_field_number(rt, record, "queueTotalSize", 0);
    // A byte stream keeps its readers' waiting reads, default and BYOB, as its
    // pending pull-intos, so they reject here as ReadableStreamError rejects the
    // read requests and read-into requests.
    const pull_intos = field(rt, record, "pendingPullIntos");
    if (value_module.is_object(pull_intos)) {
        while (try list_length(rt, pull_intos) > 0) {
            const request = try list_shift(rt, pull_intos);
            reject_if_pending(rt, field(rt, request, "reject"), reason);
        }
    }
    set_field(rt, record, "pendingPullIntos", node_shared.make_array(rt));
    set_field(rt, record, "byobRequest", null_value);
    const reader_record = field(rt, record, "readerRecord");
    if (reader_record != undefined_value) {
        const requests = field(rt, reader_record, "readRequests");
        while (try list_length(rt, requests) > 0) {
            const request = try list_shift(rt, requests);
            const reject = field(rt, request, "reject");
            promise.reject_promise(rt, reject, reason);
        }
        const closed = field(rt, reader_record, "closedPromise");
        reject_if_pending(rt, closed, reason);
    }
    assert(field_is_text(rt, record, "state", "errored"));
}

//
// Closes a readable stream whose queue has drained: fulfils its waiting reads
// with done and resolves its reader's closed promise.
//
pub fn readable_close(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    if (!field_is_text(rt, record, "state", "readable")) {
        return;
    }
    set_field_text(rt, record, "state", "closed");
    try settle_stream_closed_promise(rt, record, null);
    const reader_record = field(rt, record, "readerRecord");
    if (reader_record != undefined_value) {
        const requests = field(rt, reader_record, "readRequests");
        while (try list_length(rt, requests) > 0) {
            const request = try list_shift(rt, requests);
            const resolve = field(rt, request, "resolve");
            const view = field(rt, request, "view");
            var result = make_read_result(rt, undefined_value, true);
            if (view != undefined_value) {
                const empty = try make_uint8_array(rt, 0);
                result = make_read_result(rt, empty, true);
            }
            promise.fulfill_promise(rt, resolve, result);
        }
        const closed = field(rt, reader_record, "closedPromise");
        fulfill_if_pending(rt, closed, undefined_value);
    }
    assert(field_is_text(rt, record, "state", "closed"));
}

//
// Enqueues `chunk` on a default readable stream: hands it to a waiting read, or
// queues it with its size from the strategy, closing the stream after it when a
// close was requested and the queue drains.
//
pub fn readable_enqueue(rt: *Runtime, record: Value, chunk: Value) Thrown!void {
    assert(value_module.is_object(record));
    if (field_bool(rt, record, "closeRequested")) {
        return throw_type_error(rt, "Invalid state: Controller is already closed");
    }
    if (!field_is_text(rt, record, "state", "readable")) {
        return;
    }
    const reader_record = field(rt, record, "readerRecord");
    if (reader_record != undefined_value) {
        const requests = field(rt, reader_record, "readRequests");
        if (try list_length(rt, requests) > 0) {
            const request = try list_shift(rt, requests);
            const resolve = field(rt, request, "resolve");
            promise.fulfill_promise(rt, resolve, make_read_result(rt, chunk, false));
            return;
        }
    }
    const size_algorithm = field(rt, record, "sizeAlgorithm");
    const given = try call_value(rt, size_algorithm, undefined_value, &.{chunk});
    const size = try conversions.to_number(rt, given);
    if (std.math.isNan(size) or size < 0 or std.math.isInf(size)) {
        const made = try make_range_error(rt, "Invalid chunk size");
        try readable_error(rt, record, made);
        return runtime_state.throw_value(rt, made);
    }
    const entry = make_record(rt);
    set_field(rt, entry, "chunk", chunk);
    set_field_number(rt, entry, "size", size);
    const queue = field(rt, record, "queue");
    _ = try node_shared.array_push(rt, queue, entry);
    const total = field_number(rt, record, "queueTotalSize");
    set_field_number(rt, record, "queueTotalSize", total + size);
    assert(try list_length(rt, queue) > 0);
}

//
// Makes a RangeError with the message `text` without throwing it.
//
pub fn make_range_error(rt: *Runtime, text: []const u8) Thrown!Value {
    assert(text.len > 0);
    const constructor = runtime_state.intrinsic(rt, .range_error_constructor);
    assert(value_module.is_object(constructor));
    const message = node_shared.text_value(rt, text);
    const made = try function.construct(rt, constructor, &.{message}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a TypeError with the message `text` without throwing it.
//
pub fn make_type_error(rt: *Runtime, text: []const u8) Thrown!Value {
    assert(text.len > 0);
    const constructor = runtime_state.intrinsic(rt, .type_error_constructor);
    assert(value_module.is_object(constructor));
    const message = node_shared.text_value(rt, text);
    const made = try function.construct(rt, constructor, &.{message}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Fulfils a default reader's read from a readable stream: from the queue when it
// holds a chunk, done when closed, a rejection when errored, and otherwise a
// waiting request that pulls the source.
//
pub fn readable_read(rt: *Runtime, record: Value, reader_record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    assert(value_module.is_object(reader_record));
    set_field_bool(rt, record, "disturbed", true);
    if (field_is_text(rt, record, "state", "errored")) {
        return promise_reject(rt, field(rt, record, "storedError"));
    }
    if (field_is_text(rt, record, "state", "closed")) {
        return promise_resolve(rt, make_read_result(rt, undefined_value, true));
    }
    const queue = field(rt, record, "queue");
    if (try list_length(rt, queue) > 0) {
        const entry = try list_shift(rt, queue);
        const total = field_number(rt, record, "queueTotalSize");
        const size = field_number(rt, entry, "size");
        set_field_number(rt, record, "queueTotalSize", total - size);
        if (field_bool(rt, record, "closeRequested")) {
            if (try list_length(rt, queue) == 0) {
                try readable_close(rt, record);
            }
        } else {
            try readable_pull(rt, record);
        }
        const chunk = field(rt, entry, "chunk");
        return promise_resolve(rt, make_read_result(rt, chunk, false));
    }
    const made = promise.create_intrinsic_promise(rt);
    const request = make_record(rt);
    set_field(rt, request, "resolve", made);
    set_field(rt, request, "reject", made);
    const requests = field(rt, reader_record, "readRequests");
    _ = try node_shared.array_push(rt, requests, request);
    try readable_pull(rt, record);
    assert(value_module.is_object(made));
    return made;
}

//
// Cancels a readable stream with `reason` and returns a promise for the cancel
// algorithm's result: a closed stream resolves, an errored stream rejects with
// its stored error, and a readable stream clears its queue, finishes its waiting
// reads as done and runs its cancel algorithm.
//
pub fn readable_cancel(rt: *Runtime, record: Value, reason: Value) Thrown!Value {
    assert(value_module.is_object(record));
    set_field_bool(rt, record, "disturbed", true);
    if (field_is_text(rt, record, "state", "closed")) {
        return promise_resolve(rt, undefined_value);
    }
    if (field_is_text(rt, record, "state", "errored")) {
        return promise_reject(rt, field(rt, record, "storedError"));
    }
    set_field(rt, record, "queue", node_shared.make_array(rt));
    set_field_number(rt, record, "queueTotalSize", 0);
    set_field(rt, record, "pendingPullIntos", node_shared.make_array(rt));
    set_field(rt, record, "byobRequest", null_value);
    try readable_close(rt, record);
    const algorithm = field(rt, record, "cancelAlgorithm");
    const given = call_value(rt, algorithm, undefined_value, &.{reason}) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const task = make_record(rt);
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "promise", made);
    try attach_handlers(rt, given, settle_fulfilled, settle_rejected, task);
    assert(value_module.is_object(made));
    return made;
}

//
// Fulfils the promise a task record holds with undefined, for the operations that
// give a promise for completion rather than for a value.
//
pub fn settle_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const made = field(rt, task, "promise");
    assert(value_module.is_object(made));
    promise.fulfill_promise(rt, made, undefined_value);
    return undefined_value;
}

//
// Rejects the promise a task record holds with the rejection reason it was called
// with.
//
pub fn settle_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const made = field(rt, task, "promise");
    assert(value_module.is_object(made));
    promise.reject_promise(rt, made, argument(call, 0));
    return undefined_value;
}

//
// Enqueues the bytes of `view` on a byte stream: fills waiting BYOB reads first,
// then queues what is left, closing the stream after it when a close was
// requested and the queue drains.
//
pub fn byte_enqueue(rt: *Runtime, record: Value, view: Value) Thrown!void {
    assert(value_module.is_object(record));
    assert(value_module.is_object(view));
    if (field_bool(rt, record, "closeRequested")) {
        return throw_type_error(rt, "Invalid state: Controller is already closed");
    }
    if (!field_is_text(rt, record, "state", "readable")) {
        return;
    }
    if (!try is_array_buffer_view(rt, view)) {
        return throw_type_error(rt, "The \"chunk\" argument must be an ArrayBufferView");
    }
    const bytes = try copy_bytes(rt, view);
    const length = try byte_length_of(rt, bytes);
    if (length == 0) {
        return;
    }
    const entry = make_record(rt);
    set_field(rt, entry, "bytes", bytes);
    set_field_number(rt, entry, "offset", 0);
    set_field_number(rt, entry, "size", @floatFromInt(length));
    const queue = field(rt, record, "queue");
    _ = try node_shared.array_push(rt, queue, entry);
    const total = field_number(rt, record, "queueTotalSize");
    set_field_number(rt, record, "queueTotalSize", total + @as(f64, @floatFromInt(length)));
    try byte_fill_waiting(rt, record);
    if (field_bool(rt, record, "closeRequested")) {
        if (try list_length(rt, queue) == 0) {
            try readable_close(rt, record);
        }
    }
}

//
// Fills waiting BYOB and default reads of a byte stream from its queue, in the
// order the reads arrived, while the queue holds bytes.
//
pub fn byte_fill_waiting(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const queue = field(rt, record, "queue");
    const pull_intos = field(rt, record, "pendingPullIntos");
    while (try list_length(rt, pull_intos) > 0) {
        if (try list_length(rt, queue) == 0) {
            break;
        }
        const request = try list_at(rt, pull_intos, 0);
        const filled = try byte_fill_request(rt, record, request);
        if (!filled) {
            break;
        }
        _ = try list_shift(rt, pull_intos);
        if (try list_length(rt, pull_intos) == 0) {
            set_field(rt, record, "byobRequest", null_value);
        }
    }
}

//
// Fills one waiting read of a byte stream from the queue and fulfils it when it
// holds at least the minimum it asked for, or any bytes for a default read.
// Returns whether the read was fulfilled.
//
pub fn byte_fill_request(rt: *Runtime, record: Value, request: Value) Thrown!bool {
    assert(value_module.is_object(record));
    assert(value_module.is_object(request));
    const queue = field(rt, record, "queue");
    const view = field(rt, request, "view");
    const minimum = field_number(rt, request, "min");
    var filled = field_number(rt, request, "filled");
    if (view == undefined_value) {
        const entry = try list_shift(rt, queue);
        const bytes = field(rt, entry, "bytes");
        const offset = field_number(rt, entry, "offset");
        const size = field_number(rt, entry, "size");
        const total = field_number(rt, record, "queueTotalSize");
        set_field_number(rt, record, "queueTotalSize", total - size);
        const chunk = try slice_bytes(rt, bytes, @intFromFloat(offset), @intFromFloat(size));
        const resolve = field(rt, request, "resolve");
        promise.fulfill_promise(rt, resolve, make_read_result(rt, chunk, false));
        return true;
    }
    const capacity = try byte_length_of(rt, view);
    while (try list_length(rt, queue) > 0) {
        if (filled >= @as(f64, @floatFromInt(capacity))) {
            break;
        }
        const entry = try list_at(rt, queue, 0);
        const bytes = field(rt, entry, "bytes");
        const offset = field_number(rt, entry, "offset");
        const size = field_number(rt, entry, "size");
        const room = @as(f64, @floatFromInt(capacity)) - filled;
        var take = size;
        if (take > room) {
            take = room;
        }
        var index: u64 = 0;
        const take_count: u64 = @intFromFloat(take);
        while (index < take_count) : (index += 1) {
            const from: u64 = @intFromFloat(offset);
            const byte = try list_at(rt, bytes, from + index);
            const into: u64 = @intFromFloat(filled);
            try node_shared.array_set(rt, view, into + index, byte);
        }
        filled += take;
        set_field_number(rt, entry, "offset", offset + take);
        set_field_number(rt, entry, "size", size - take);
        const total = field_number(rt, record, "queueTotalSize");
        set_field_number(rt, record, "queueTotalSize", total - take);
        if (size - take == 0) {
            _ = try list_shift(rt, queue);
        }
    }
    set_field_number(rt, request, "filled", filled);
    if (filled < minimum) {
        return false;
    }
    if (filled == 0) {
        return false;
    }
    const result_view = try slice_bytes(rt, view, 0, @intFromFloat(filled));
    const resolve = field(rt, request, "resolve");
    promise.fulfill_promise(rt, resolve, make_read_result(rt, result_view, false));
    return true;
}

//
// Returns a Uint8Array holding `length` bytes of `bytes` from `offset`, copied.
//
pub fn slice_bytes(rt: *Runtime, bytes: Value, offset: u64, length: u64) Thrown!Value {
    assert(value_module.is_object(bytes));
    assert(offset + length <= try byte_length_of(rt, bytes));
    const made = try make_uint8_array(rt, length);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const byte = try list_at(rt, bytes, offset + index);
        try node_shared.array_set(rt, made, index, byte);
    }
    assert(try byte_length_of(rt, made) == length);
    return made;
}

//
// Fulfils a BYOB reader's read into `view` with at least `minimum` bytes: from
// the queue when it holds enough, done when closed, a rejection when errored, and
// otherwise a pending request the controller's byobRequest exposes, pulling the
// source.
//
pub fn byte_read(
    rt: *Runtime,
    record: Value,
    reader_record: Value,
    view: Value,
    minimum: f64,
) Thrown!Value {
    assert(value_module.is_object(record));
    assert(value_module.is_object(view));
    _ = reader_record;
    set_field_bool(rt, record, "disturbed", true);
    if (field_is_text(rt, record, "state", "errored")) {
        return promise_reject(rt, field(rt, record, "storedError"));
    }
    const capacity = try byte_length_of(rt, view);
    if (capacity == 0) {
        return promise_reject(
            rt,
            try make_type_error(rt, "The \"view\" argument must have a non-zero byteLength"),
        );
    }
    if (field_is_text(rt, record, "state", "closed")) {
        const empty = try slice_bytes(rt, view, 0, 0);
        return promise_resolve(rt, make_read_result(rt, empty, true));
    }
    const made = promise.create_intrinsic_promise(rt);
    const request = make_record(rt);
    set_field(rt, request, "resolve", made);
    set_field(rt, request, "reject", made);
    set_field(rt, request, "view", view);
    set_field_number(rt, request, "min", minimum);
    set_field_number(rt, request, "filled", 0);
    const pull_intos = field(rt, record, "pendingPullIntos");
    _ = try node_shared.array_push(rt, pull_intos, request);
    try byte_fill_waiting(rt, record);
    if (field_bool(rt, record, "closeRequested")) {
        const queue = field(rt, record, "queue");
        if (try list_length(rt, queue) == 0) {
            if (try list_length(rt, pull_intos) == 0) {
                try readable_close(rt, record);
            }
        }
    } else {
        try readable_pull(rt, record);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Fulfils a default reader's read of a byte stream: a queued chunk as a
// Uint8Array, an auto-allocated chunk when the stream was made with
// autoAllocateChunkSize, done when closed and a rejection when errored.
//
pub fn byte_default_read(rt: *Runtime, record: Value, reader_record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    assert(value_module.is_object(reader_record));
    set_field_bool(rt, record, "disturbed", true);
    if (field_is_text(rt, record, "state", "errored")) {
        return promise_reject(rt, field(rt, record, "storedError"));
    }
    if (field_is_text(rt, record, "state", "closed")) {
        return promise_resolve(rt, make_read_result(rt, undefined_value, true));
    }
    const queue = field(rt, record, "queue");
    if (try list_length(rt, queue) > 0) {
        const made = promise.create_intrinsic_promise(rt);
        const request = make_record(rt);
        set_field(rt, request, "resolve", made);
        set_field(rt, request, "reject", made);
        const pull_intos = field(rt, record, "pendingPullIntos");
        _ = try node_shared.array_push(rt, pull_intos, request);
        try byte_fill_waiting(rt, record);
        if (field_bool(rt, record, "closeRequested")) {
            if (try list_length(rt, queue) == 0) {
                try readable_close(rt, record);
            }
        } else {
            try readable_pull(rt, record);
        }
        return made;
    }
    const auto_size = field_number(rt, record, "autoAllocateChunkSize");
    if (auto_size > 0) {
        const view = try make_uint8_array(rt, @intFromFloat(auto_size));
        return byte_read(rt, record, reader_record, view, 1);
    }
    const made = promise.create_intrinsic_promise(rt);
    const request = make_record(rt);
    set_field(rt, request, "resolve", made);
    set_field(rt, request, "reject", made);
    const pull_intos = field(rt, record, "pendingPullIntos");
    _ = try node_shared.array_push(rt, pull_intos, request);
    try readable_pull(rt, record);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the desired size of a writable stream record: its high water mark less
// the size of its queue, or null when the stream is errored or its writer is
// gone, as the writer's desiredSize reads. The caller checks the null cases.
//
pub fn writable_desired_size(rt: *Runtime, record: Value) f64 {
    assert(value_module.is_object(record));
    const mark = field_number(rt, record, "highWaterMark");
    const queued = field_number(rt, record, "queueTotalSize");
    assert(mark >= 0);
    return mark - queued;
}


//
// The promise of a stream's [[closedPromise]] record, which node's ReadableStream and
// WritableStream materialize lazily for end-of-stream (stream[kIsClosedPromise]): pending
// while the stream is open, fulfilled once it closed, and rejected, marked handled, with
// the stored error once it errored. The record keeps it as streamClosedPromise. A
// writable stream's close counts once its close algorithm settled, as node's state is
// 'closed' only then. Undefined for a value that is not a stream of this module.
//
pub fn is_closed_promise(rt: *Runtime, class: Value, stream: Value) Thrown!Value {
    if (!value_module.is_object(stream) or !value_module.is_object(class)) return undefined_value;
    const state = define.slots_of(class)[0];
    var record = try record_of(rt, state, "readables", stream);
    var writable = false;
    if (record == undefined_value) {
        record = try record_of(rt, state, "writables", stream);
        writable = true;
    }
    if (record == undefined_value) return undefined_value;
    const cached = field(rt, record, "streamClosedPromise");
    if (cached != undefined_value) return cached;
    const made = promise.create_intrinsic_promise(rt);
    const open = if (writable)
        field_is_text(rt, record, "state", "writable") or field_is_text(rt, record, "state", "erroring") or
            (field_is_text(rt, record, "state", "closed") and !field_bool(rt, record, "closeSettled"))
    else
        field_is_text(rt, record, "state", "readable");
    if (!open) {
        if (field_is_text(rt, record, "state", "closed")) {
            promise.fulfill_promise(rt, made, undefined_value);
        } else {
            try mark_handled(rt, made);
            promise.reject_promise(rt, made, field(rt, record, "storedError"));
        }
    }
    set_field(rt, record, "streamClosedPromise", made);
    return made;
}

//
// Settles a stream's closedPromise record where node's readableStreamClose and
// readableStreamError, and the writable stream's close and error, settle it: fulfilled
// when `reason` is null, otherwise rejected with it and marked handled.
//
pub fn settle_stream_closed_promise(rt: *Runtime, record: Value, reason: ?Value) Thrown!void {
    const cached = field(rt, record, "streamClosedPromise");
    if (cached == undefined_value or !promise.is_pending(cached)) return;
    if (reason) |failure| {
        try mark_handled(rt, cached);
        promise.reject_promise(rt, cached, failure);
    } else {
        promise.fulfill_promise(rt, cached, undefined_value);
    }
}

//
// Rejects `promise_value` with `reason` when it is still pending, as settling
// an already settled promise does nothing in JavaScript.
//
pub fn reject_if_pending(rt: *Runtime, promise_value: Value, reason: Value) void {
    assert(value_module.is_object(promise_value));
    if (promise.is_pending(promise_value)) {
        promise.reject_promise(rt, promise_value, reason);
    }
}

//
// Fulfills `promise_value` with `value` when it is still pending.
//
pub fn fulfill_if_pending(rt: *Runtime, promise_value: Value, value: Value) void {
    assert(value_module.is_object(promise_value));
    if (promise.is_pending(promise_value)) {
        promise.fulfill_promise(rt, promise_value, value);
    }
}

//
// Errors a writable stream with `reason`: rejects its waiting writes, its
// writer's ready and closed promises, and calls its controller's signal to abort
// with the reason.
//
pub fn writable_error(rt: *Runtime, record: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(record));
    if (!field_is_text(rt, record, "state", "writable")) {
        return;
    }
    set_field_text(rt, record, "state", "errored");
    set_field(rt, record, "storedError", reason);
    try settle_stream_closed_promise(rt, record, reason);
    const queue = field(rt, record, "queue");
    while (try list_length(rt, queue) > 0) {
        const entry = try list_shift(rt, queue);
        const reject = field(rt, entry, "reject");
        if (reject != undefined_value) {
            promise.reject_promise(rt, reject, reason);
        }
    }
    set_field_number(rt, record, "queueTotalSize", 0);
    const writer_record = field(rt, record, "writerRecord");
    if (writer_record != undefined_value) {
        const ready = promise.create_intrinsic_promise(rt);
        set_field(rt, writer_record, "readyPromise", ready);
        try mark_handled(rt, ready);
        reject_if_pending(rt, ready, reason);
        const closed = field(rt, writer_record, "closedPromise");
        reject_if_pending(rt, closed, reason);
    }
    const abort_controller = field(rt, record, "abortController");
    if (abort_controller != undefined_value) {
        _ = call_method(rt, abort_controller, "abort", &.{reason}) catch {
            _ = promise.take_exception(rt);
        };
    }
    assert(field_is_text(rt, record, "state", "errored"));
}

//
// Queues a chunk for a writable stream and returns a promise for its write: the
// chunk's size comes from the strategy, and the queue is worked in order.
//
pub fn writable_write(rt: *Runtime, record: Value, chunk: Value) Thrown!Value {
    assert(value_module.is_object(record));
    if (field_is_text(rt, record, "state", "errored")) {
        return promise_reject(rt, field(rt, record, "storedError"));
    }
    if (!field_is_text(rt, record, "state", "writable")) {
        const made = try make_type_error(rt, "Invalid state: WritableStream is closed");
        return promise_reject(rt, made);
    }
    if (field_bool(rt, record, "closeRequested")) {
        const made = try make_type_error(rt, "Invalid state: WritableStream is closing");
        return promise_reject(rt, made);
    }
    const size_algorithm = field(rt, record, "sizeAlgorithm");
    const given = call_value(rt, size_algorithm, undefined_value, &.{chunk}) catch {
        const thrown = promise.take_exception(rt);
        try writable_error(rt, record, thrown);
        return promise_reject(rt, thrown);
    };
    const size = conversions.to_number(rt, given) catch {
        const thrown = promise.take_exception(rt);
        try writable_error(rt, record, thrown);
        return promise_reject(rt, thrown);
    };
    if (std.math.isNan(size) or size < 0 or std.math.isInf(size)) {
        const made = try make_range_error(rt, "Invalid chunk size");
        try writable_error(rt, record, made);
        return promise_reject(rt, made);
    }
    const made = promise.create_intrinsic_promise(rt);
    const entry = make_record(rt);
    set_field(rt, entry, "chunk", chunk);
    set_field_number(rt, entry, "size", size);
    set_field(rt, entry, "resolve", made);
    set_field(rt, entry, "reject", made);
    const queue = field(rt, record, "queue");
    _ = try node_shared.array_push(rt, queue, entry);
    const total = field_number(rt, record, "queueTotalSize");
    set_field_number(rt, record, "queueTotalSize", total + size);
    try writable_update_ready(rt, record);
    try writable_process(rt, record);
    assert(value_module.is_object(made));
    return made;
}

//
// Works a writable stream's queue: runs the write algorithm for the first entry
// when the stream has started and no write is in flight, and runs the close
// algorithm when the queue drains after a close was requested.
//
pub fn writable_process(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    if (!field_is_text(rt, record, "state", "writable")) {
        return;
    }
    if (!field_bool(rt, record, "started")) {
        return;
    }
    if (field_bool(rt, record, "writing")) {
        return;
    }
    const queue = field(rt, record, "queue");
    if (try list_length(rt, queue) == 0) {
        if (field_bool(rt, record, "closeRequested")) {
            try writable_finish_close(rt, record);
        }
        return;
    }
    const entry = try list_at(rt, queue, 0);
    if (field_is_text(rt, entry, "kind", "close")) {
        _ = try list_shift(rt, queue);
        try writable_finish_close(rt, record);
        return;
    }
    set_field_bool(rt, record, "writing", true);
    const algorithm = field(rt, record, "writeAlgorithm");
    const controller = field(rt, record, "controller");
    const chunk = field(rt, entry, "chunk");
    const given = call_value(rt, algorithm, undefined_value, &.{ chunk, controller }) catch {
        const thrown = promise.take_exception(rt);
        set_field_bool(rt, record, "writing", false);
        try writable_error(rt, record, thrown);
        return;
    };
    const task = make_record(rt);
    set_field(rt, task, "record", record);
    set_field(rt, task, "entry", entry);
    try attach_handlers(rt, given, writable_write_fulfilled, writable_write_rejected, task);
}

//
// Runs when a write algorithm's promise fulfils: takes the entry off the queue,
// fulfils its write promise, updates the writer's ready promise and works the
// next entry.
//
pub fn writable_write_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    const entry = field(rt, task, "entry");
    assert(value_module.is_object(record));
    set_field_bool(rt, record, "writing", false);
    if (!field_is_text(rt, record, "state", "writable")) {
        return undefined_value;
    }
    const queue = field(rt, record, "queue");
    if (try list_length(rt, queue) > 0) {
        const first = try list_at(rt, queue, 0);
        if (first == entry) {
            _ = try list_shift(rt, queue);
            const total = field_number(rt, record, "queueTotalSize");
            const size = field_number(rt, entry, "size");
            set_field_number(rt, record, "queueTotalSize", total - size);
        }
    }
    const resolve = field(rt, entry, "resolve");
    promise.fulfill_promise(rt, resolve, undefined_value);
    try writable_update_ready(rt, record);
    try writable_process(rt, record);
    return undefined_value;
}

//
// Runs when a write algorithm's promise rejects: errors the stream with the
// rejection reason.
//
pub fn writable_write_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    assert(value_module.is_object(record));
    set_field_bool(rt, record, "writing", false);
    try writable_error(rt, record, argument(call, 0));
    return undefined_value;
}

//
// Updates a writer's ready promise: a fresh pending promise while the desired
// size is at or below zero, fulfilled when it rises above zero.
//
pub fn writable_update_ready(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    const writer_record = field(rt, record, "writerRecord");
    if (writer_record == undefined_value) {
        return;
    }
    if (!field_is_text(rt, record, "state", "writable")) {
        return;
    }
    const desired = writable_desired_size(rt, record);
    const pending = field_bool(rt, writer_record, "readyPending");
    if (desired > 0 and pending) {
        set_field_bool(rt, writer_record, "readyPending", false);
        const ready = field(rt, writer_record, "readyPromise");
        fulfill_if_pending(rt, ready, undefined_value);
    }
    if (desired <= 0 and !pending) {
        set_field_bool(rt, writer_record, "readyPending", true);
        const made = promise.create_intrinsic_promise(rt);
        set_field(rt, writer_record, "readyPromise", made);
        try mark_handled(rt, made);
    }
}

//
// Runs a writable stream's close algorithm and settles its closed promises when
// the algorithm's promise settles.
//
pub fn writable_finish_close(rt: *Runtime, record: Value) Thrown!void {
    assert(value_module.is_object(record));
    if (!field_is_text(rt, record, "state", "writable")) {
        return;
    }
    set_field_text(rt, record, "state", "closed");
    const algorithm = field(rt, record, "closeAlgorithm");
    const given = call_value(rt, algorithm, undefined_value, &.{}) catch {
        const thrown = promise.take_exception(rt);
        try writable_close_rejected(rt, record, thrown);
        return;
    };
    const task = make_record(rt);
    set_field(rt, task, "record", record);
    try attach_handlers(rt, given, writable_close_fulfilled, writable_close_rejected_task, task);
}

//
// Runs when a close algorithm's promise fulfils: resolves the writer's closed
// promise and the promise close gave.
//
pub fn writable_close_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    assert(value_module.is_object(record));
    set_field_bool(rt, record, "closeSettled", true);
    try settle_stream_closed_promise(rt, record, null);
    const writer_record = field(rt, record, "writerRecord");
    if (writer_record != undefined_value) {
        const closed = field(rt, writer_record, "closedPromise");
        fulfill_if_pending(rt, closed, undefined_value);
    }
    const close_promise = field(rt, record, "closePromise");
    if (close_promise != undefined_value) {
        fulfill_if_pending(rt, close_promise, undefined_value);
    }
    return undefined_value;
}

//
// Runs when a close algorithm's promise rejects, through its task record.
//
pub fn writable_close_rejected_task(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    assert(value_module.is_object(record));
    try writable_close_rejected(rt, record, argument(call, 0));
    return undefined_value;
}

//
// Rejects a writable stream's closed promises with `reason` when its close
// algorithm fails, and errors the stream for any later write.
//
pub fn writable_close_rejected(rt: *Runtime, record: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(record));
    set_field_text(rt, record, "state", "errored");
    set_field(rt, record, "storedError", reason);
    try settle_stream_closed_promise(rt, record, reason);
    const writer_record = field(rt, record, "writerRecord");
    if (writer_record != undefined_value) {
        const closed = field(rt, writer_record, "closedPromise");
        reject_if_pending(rt, closed, reason);
    }
    const close_promise = field(rt, record, "closePromise");
    if (close_promise != undefined_value) {
        reject_if_pending(rt, close_promise, reason);
    }
}

//
// Closes a writable stream and returns a promise for its close: queues the close
// behind the waiting writes, or rejects when the stream is errored or closed.
//
pub fn writable_close(rt: *Runtime, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    if (field_is_text(rt, record, "state", "errored")) {
        return promise_reject(rt, field(rt, record, "storedError"));
    }
    if (!field_is_text(rt, record, "state", "writable")) {
        const made = try make_type_error(rt, "Invalid state: WritableStream is closed");
        return promise_reject(rt, made);
    }
    if (field_bool(rt, record, "closeRequested")) {
        const made = try make_type_error(rt, "Invalid state: WritableStream is closing");
        return promise_reject(rt, made);
    }
    set_field_bool(rt, record, "closeRequested", true);
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, record, "closePromise", made);
    const entry = make_record(rt);
    set_field_text(rt, entry, "kind", "close");
    const queue = field(rt, record, "queue");
    _ = try node_shared.array_push(rt, queue, entry);
    try writable_process(rt, record);
    assert(value_module.is_object(made));
    return made;
}

//
// Aborts a writable stream with `reason` and returns a promise for the abort
// algorithm's result: a closed stream resolves, an errored stream rejects with
// its stored error, and a writable stream errors and runs its abort algorithm.
//
pub fn writable_abort(rt: *Runtime, record: Value, reason: Value) Thrown!Value {
    assert(value_module.is_object(record));
    if (field_is_text(rt, record, "state", "closed")) {
        return promise_resolve(rt, undefined_value);
    }
    if (field_is_text(rt, record, "state", "errored")) {
        return promise_reject(rt, field(rt, record, "storedError"));
    }
    const algorithm = field(rt, record, "abortAlgorithm");
    try writable_error(rt, record, reason);
    const given = call_value(rt, algorithm, undefined_value, &.{reason}) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const task = make_record(rt);
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "promise", made);
    try attach_handlers(rt, given, settle_fulfilled, settle_rejected, task);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the dictionary argument `value` as an object, an empty object for
// undefined, or throws the TypeError node gives for a non-object `name` argument.
//
pub fn dictionary_argument(rt: *Runtime, value: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (value == undefined_value) {
        return object.create_plain_object(rt);
    }
    if (!value_module.is_object(value)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "The \"");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, "\" argument must be of type object.");
        return errors.throw_built(rt, .type_error, &message);
    }
    assert(value_module.is_object(value));
    return value;
}

//
// Returns the function property `name` of dictionary `dict`, or undefined when it
// holds none, throwing when it holds a value that is not a function.
//
pub fn dictionary_function(rt: *Runtime, dict: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(dict));
    const given = try property(rt, dict, name);
    if (given == undefined_value) {
        return undefined_value;
    }
    if (!is_function(given)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "The \"");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, "\" property must be of type function.");
        return errors.throw_built(rt, .type_error, &message);
    }
    assert(is_function(given));
    return given;
}

//
// Returns an algorithm that calls dictionary `dict`'s method `name` with `dict` as
// this, or a closure giving undefined when the dictionary holds no such method, as
// the standard extracts an underlying source or sink algorithm.
//
pub fn extract_algorithm(
    rt: *Runtime,
    dict: Value,
    name: []const u8,
    comptime body: define.NativeBody,
) Thrown!Value {
    assert(name.len > 0);
    const given = try dictionary_function(rt, dict, name);
    const task = make_record(rt);
    set_field(rt, task, "dict", dict);
    set_field(rt, task, "method", given);
    const made = make_closure(rt, body, "", 1, task);
    assert(is_function(made));
    return made;
}

//
// Calls the method a task record holds with its dictionary as this and the first
// argument the algorithm was called with, or gives undefined when it holds none.
//
pub fn call_extracted(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const method = field(rt, task, "method");
    assert(value_module.is_object(task));
    if (method == undefined_value) {
        return undefined_value;
    }
    const dict = field(rt, task, "dict");
    return call_value(rt, method, dict, call.arguments);
}

//
// Returns the size algorithm and high water mark of a queuing strategy argument:
// the strategy's size function and highWaterMark, with the defaults a readable or
// writable stream gives when the strategy holds neither. The values are stored in
// record fields sizeAlgorithm and highWaterMark.
//
pub fn extract_strategy(
    rt: *Runtime,
    record: Value,
    strategy: Value,
    default_mark: f64,
) Thrown!void {
    assert(value_module.is_object(record));
    const dict = try dictionary_argument(rt, strategy, "strategy");
    const size = try dictionary_function(rt, dict, "size");
    if (size == undefined_value) {
        const task = make_record(rt);
        const made = make_closure(rt, default_size_algorithm, "", 1, task);
        set_field(rt, record, "sizeAlgorithm", made);
    } else {
        const task = make_record(rt);
        set_field(rt, task, "dict", dict);
        set_field(rt, task, "method", size);
        const made = make_closure(rt, call_extracted, "", 1, task);
        set_field(rt, record, "sizeAlgorithm", made);
    }
    const given = try property(rt, dict, "highWaterMark");
    if (given == undefined_value) {
        set_field_number(rt, record, "highWaterMark", default_mark);
        return;
    }
    const mark = try conversions.to_number(rt, given);
    if (std.math.isNan(mark) or mark < 0) {
        return throw_range_error(rt, "The property 'strategy.highWaterMark' is invalid.");
    }
    set_field_number(rt, record, "highWaterMark", mark);
    assert(field_number(rt, record, "highWaterMark") >= 0);
}

//
// The default size algorithm: every chunk counts as one.
//
pub fn default_size_algorithm(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = held_of(call);
    _ = argument(call, 0);
    assert(value_module.is_object(call.callee));
    return value_module.from_number(1);
}

//
// Makes a readable stream instance with prototype `prototype` and a fresh record
// of the given kind, "default" or "byte", with its controller instance made and
// linked. The caller sets the algorithms and calls readable_start.
//
pub fn make_readable_instance(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    kind: []const u8,
) Thrown!Value {
    assert(kind.len > 0);
    assert(value_module.is_object(prototype));
    const instance = object.create_object(rt, prototype);
    const record = make_record(rt);
    set_field(rt, record, "stream", instance);
    set_field_text(rt, record, "kind", kind);
    set_field_text(rt, record, "state", "readable");
    set_field(rt, record, "queue", node_shared.make_array(rt));
    set_field_number(rt, record, "queueTotalSize", 0);
    set_field(rt, record, "pendingPullIntos", node_shared.make_array(rt));
    set_field(rt, record, "byobRequest", null_value);
    set_field_number(rt, record, "highWaterMark", 1);
    set_field_number(rt, record, "autoAllocateChunkSize", 0);
    try set_instance_record(rt, state, "readables", instance, record);
    var controller_name: []const u8 = "ReadableStreamDefaultController";
    if (std.mem.eql(u8, kind, "byte")) {
        controller_name = "ReadableByteStreamController";
    }
    const controller_class = try node_shared.state_get(rt, state, controller_name);
    const controller_prototype = try property(rt, controller_class, "prototype");
    const controller = object.create_object(rt, controller_prototype);
    const controller_record = make_record(rt);
    set_field(rt, controller_record, "streamRecord", record);
    set_field(rt, controller_record, "stream", instance);
    try set_instance_record(rt, state, "controllers", controller, controller_record);
    set_field(rt, record, "controller", controller);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Starts a readable stream: calls its start algorithm with its controller and
// marks the stream started when the promise it gives settles, pulling then, or
// errors the stream when it rejects.
//
pub fn readable_start(rt: *Runtime, record: Value, start_algorithm: Value) Thrown!void {
    assert(value_module.is_object(record));
    assert(is_function(start_algorithm));
    const controller = field(rt, record, "controller");
    const given = try call_value(rt, start_algorithm, undefined_value, &.{controller});
    const task = make_record(rt);
    set_field(rt, task, "record", record);
    try attach_handlers(rt, given, readable_start_fulfilled, readable_start_rejected, task);
}

//
// Runs when a start algorithm's promise fulfils: marks the stream started and
// pulls it.
//
pub fn readable_start_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    assert(value_module.is_object(record));
    set_field_bool(rt, record, "started", true);
    try readable_pull(rt, record);
    return undefined_value;
}

//
// Runs when a start algorithm's promise rejects: errors the stream.
//
pub fn readable_start_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    assert(value_module.is_object(record));
    set_field_bool(rt, record, "started", true);
    try readable_error(rt, record, argument(call, 0));
    return undefined_value;
}

//
// Makes a reader instance for a readable stream record, of the given kind,
// "default" or "byob", locking the stream to it.
//
pub fn make_reader(
    rt: *Runtime,
    state: Value,
    stream: Value,
    record: Value,
    kind: []const u8,
) Thrown!Value {
    assert(kind.len > 0);
    assert(value_module.is_object(stream));
    var class_name: []const u8 = "ReadableStreamDefaultReader";
    if (std.mem.eql(u8, kind, "byob")) {
        class_name = "ReadableStreamBYOBReader";
    }
    const reader_class = try node_shared.state_get(rt, state, class_name);
    const prototype = try property(rt, reader_class, "prototype");
    const instance = object.create_object(rt, prototype);
    const reader_record = make_record(rt);
    set_field(rt, reader_record, "stream", stream);
    set_field(rt, reader_record, "streamRecord", record);
    set_field_text(rt, reader_record, "kind", kind);
    set_field(rt, reader_record, "readRequests", node_shared.make_array(rt));
    const closed = promise.create_intrinsic_promise(rt);
    set_field(rt, reader_record, "closedPromise", closed);
    try mark_handled(rt, closed);
    if (field_is_text(rt, record, "state", "closed")) {
        fulfill_if_pending(rt, closed, undefined_value);
    }
    if (field_is_text(rt, record, "state", "errored")) {
        reject_if_pending(rt, closed, field(rt, record, "storedError"));
    }
    try set_instance_record(rt, state, "readers", instance, reader_record);
    set_field(rt, record, "reader", instance);
    set_field(rt, record, "readerRecord", reader_record);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Releases a reader's lock on its stream: waiting reads reject with a TypeError,
// the closed promise rejects, and the stream is unlocked.
//
pub fn reader_release(rt: *Runtime, reader_record: Value) Thrown!Value {
    assert(value_module.is_object(reader_record));
    const record = field(rt, reader_record, "streamRecord");
    if (record == undefined_value) {
        return undefined_value;
    }
    const made = try make_type_error(rt, "Invalid state: Releasing reader");
    const requests = field(rt, reader_record, "readRequests");
    while (try list_length(rt, requests) > 0) {
        const request = try list_shift(rt, requests);
        const reject = field(rt, request, "reject");
        promise.reject_promise(rt, reject, made);
    }
    const pull_intos = field(rt, record, "pendingPullIntos");
    while (try list_length(rt, pull_intos) > 0) {
        const request = try list_shift(rt, pull_intos);
        const reject = field(rt, request, "reject");
        promise.reject_promise(rt, reject, made);
    }
    set_field(rt, record, "byobRequest", null_value);
    const closed_error = try make_type_error(rt, "Invalid state: Reader released");
    const held_closed = field(rt, reader_record, "closedPromise");
    if (field_is_text(rt, record, "state", "readable") and promise.is_pending(held_closed)) {
        reject_if_pending(rt, held_closed, closed_error);
    } else {
        const closed = promise.create_intrinsic_promise(rt);
        set_field(rt, reader_record, "closedPromise", closed);
        try mark_handled(rt, closed);
        reject_if_pending(rt, closed, closed_error);
    }
    set_field(rt, record, "reader", undefined_value);
    set_field(rt, record, "readerRecord", undefined_value);
    set_field(rt, reader_record, "streamRecord", undefined_value);
    set_field(rt, reader_record, "stream", undefined_value);
    assert(field(rt, record, "reader") == undefined_value);
    return undefined_value;
}

//
// Makes a writable stream instance with prototype `prototype` and a fresh record
// with its controller instance made and linked, holding an AbortController whose
// signal the controller gives. The caller sets the algorithms and calls
// writable_start.
//
pub fn make_writable_instance(rt: *Runtime, state: Value, prototype: Value) Thrown!Value {
    assert(value_module.is_object(prototype));
    const instance = object.create_object(rt, prototype);
    const record = make_record(rt);
    set_field(rt, record, "stream", instance);
    set_field_text(rt, record, "state", "writable");
    set_field(rt, record, "queue", node_shared.make_array(rt));
    set_field_number(rt, record, "queueTotalSize", 0);
    set_field_number(rt, record, "highWaterMark", 1);
    try set_instance_record(rt, state, "writables", instance, record);
    const abort_class = try node_shared.state_get(rt, state, "AbortController");
    const abort_controller = try function.construct(rt, abort_class, &.{}, abort_class);
    set_field(rt, record, "abortController", abort_controller);
    const controller_class = try node_shared.state_get(
        rt,
        state,
        "WritableStreamDefaultController",
    );
    const controller_prototype = try property(rt, controller_class, "prototype");
    const controller = object.create_object(rt, controller_prototype);
    const controller_record = make_record(rt);
    set_field(rt, controller_record, "streamRecord", record);
    set_field(rt, controller_record, "stream", instance);
    try set_instance_record(rt, state, "controllers", controller, controller_record);
    set_field(rt, record, "controller", controller);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Starts a writable stream: calls its start algorithm with its controller and
// marks the stream started when the promise it gives settles, working its queue
// then, or errors the stream when it rejects.
//
pub fn writable_start(rt: *Runtime, record: Value, start_algorithm: Value) Thrown!void {
    assert(value_module.is_object(record));
    assert(is_function(start_algorithm));
    const controller = field(rt, record, "controller");
    const given = try call_value(rt, start_algorithm, undefined_value, &.{controller});
    const task = make_record(rt);
    set_field(rt, task, "record", record);
    try attach_handlers(rt, given, writable_start_fulfilled, writable_start_rejected, task);
}

//
// Runs when a writable start algorithm's promise fulfils: marks the stream
// started and works its queue.
//
pub fn writable_start_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    assert(value_module.is_object(record));
    set_field_bool(rt, record, "started", true);
    try writable_process(rt, record);
    return undefined_value;
}

//
// Runs when a writable start algorithm's promise rejects: errors the stream.
//
pub fn writable_start_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const record = field(rt, task, "record");
    assert(value_module.is_object(record));
    set_field_bool(rt, record, "started", true);
    try writable_error(rt, record, argument(call, 0));
    return undefined_value;
}

//
// Makes a writer instance for a writable stream record, locking the stream to it,
// with its ready and closed promises set from the stream's state.
//
pub fn make_writer(rt: *Runtime, state: Value, stream: Value, record: Value) Thrown!Value {
    assert(value_module.is_object(stream));
    assert(value_module.is_object(record));
    const writer_class = try node_shared.state_get(rt, state, "WritableStreamDefaultWriter");
    const prototype = try property(rt, writer_class, "prototype");
    const instance = object.create_object(rt, prototype);
    const writer_record = make_record(rt);
    set_field(rt, writer_record, "stream", stream);
    set_field(rt, writer_record, "streamRecord", record);
    const ready = promise.create_intrinsic_promise(rt);
    set_field(rt, writer_record, "readyPromise", ready);
    try mark_handled(rt, ready);
    const closed = promise.create_intrinsic_promise(rt);
    set_field(rt, writer_record, "closedPromise", closed);
    try mark_handled(rt, closed);
    if (field_is_text(rt, record, "state", "closed")) {
        fulfill_if_pending(rt, ready, undefined_value);
        fulfill_if_pending(rt, closed, undefined_value);
    } else if (field_is_text(rt, record, "state", "errored")) {
        const reason = field(rt, record, "storedError");
        reject_if_pending(rt, ready, reason);
        reject_if_pending(rt, closed, reason);
    } else if (writable_desired_size(rt, record) > 0) {
        fulfill_if_pending(rt, ready, undefined_value);
    } else {
        set_field_bool(rt, writer_record, "readyPending", true);
    }
    try set_instance_record(rt, state, "writers", instance, writer_record);
    set_field(rt, record, "writer", instance);
    set_field(rt, record, "writerRecord", writer_record);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Releases a writer's lock on its stream: its ready and closed promises reject
// with a TypeError and the stream is unlocked.
//
pub fn writer_release(rt: *Runtime, writer_record: Value) Thrown!Value {
    assert(value_module.is_object(writer_record));
    const record = field(rt, writer_record, "streamRecord");
    if (record == undefined_value) {
        return undefined_value;
    }
    const made = try make_type_error(rt, "Invalid state: Writer has been released");
    const ready = promise.create_intrinsic_promise(rt);
    set_field(rt, writer_record, "readyPromise", ready);
    try mark_handled(rt, ready);
    reject_if_pending(rt, ready, made);
    const held_closed = field(rt, writer_record, "closedPromise");
    if (field_is_text(rt, record, "state", "writable") and promise.is_pending(held_closed)) {
        reject_if_pending(rt, held_closed, made);
    } else {
        const closed = promise.create_intrinsic_promise(rt);
        set_field(rt, writer_record, "closedPromise", closed);
        try mark_handled(rt, closed);
        reject_if_pending(rt, closed, made);
    }
    set_field(rt, record, "writer", undefined_value);
    set_field(rt, record, "writerRecord", undefined_value);
    set_field(rt, writer_record, "streamRecord", undefined_value);
    set_field(rt, writer_record, "stream", undefined_value);
    assert(field(rt, record, "writer") == undefined_value);
    return undefined_value;
}

//
// The ReadableStream constructor: reads the underlying source and strategy,
// making a byte stream when the source's type is "bytes", and starts the source
// with its controller.
//
pub fn readable_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "ReadableStream");
    const source = try dictionary_argument(rt, argument(call, 0), "source");
    const type_value = try property(rt, source, "type");
    var kind: []const u8 = "default";
    if (type_value != undefined_value) {
        const text = try conversions.to_string(rt, type_value);
        if (string.equals_latin1(rt, text, "bytes")) {
            kind = "byte";
        } else {
            return throw_type_error(rt, "The property 'source.type' is invalid.");
        }
    }
    const class = try node_shared.state_get(rt, state, "ReadableStream");
    const fallback = try property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const instance = try make_readable_instance(rt, state, prototype, kind);
    const record = try instance_record(rt, state, "readables", instance, "ReadableStream");
    var default_mark: f64 = 1;
    if (std.mem.eql(u8, kind, "byte")) {
        default_mark = 0;
        const auto = try property(rt, source, "autoAllocateChunkSize");
        if (auto != undefined_value) {
            const size = try conversions.to_number(rt, auto);
            if (std.math.isNan(size) or size <= 0 or std.math.isInf(size)) {
                return throw_type_error(
                    rt,
                    "The property 'source.autoAllocateChunkSize' is invalid.",
                );
            }
            set_field_number(rt, record, "autoAllocateChunkSize", @floor(size));
        }
    }
    try extract_strategy(rt, record, argument(call, 1), default_mark);
    const pull = try extract_algorithm(rt, source, "pull", call_extracted);
    set_field(rt, record, "pullAlgorithm", pull);
    const cancel = try extract_algorithm(rt, source, "cancel", call_extracted);
    set_field(rt, record, "cancelAlgorithm", cancel);
    const start = try extract_algorithm(rt, source, "start", call_extracted);
    try readable_start(rt, record, start);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Returns the record of the readable stream `this` is, or throws ERR_INVALID_THIS.
//
pub fn readable_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try instance_record(rt, state, "readables", call.this, "ReadableStream");
    assert(value_module.is_object(record));
    return record;
}

//
// ReadableStream.prototype.locked: whether a reader holds the stream.
//
pub fn readable_get_locked(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try readable_this(rt, call);
    assert(value_module.is_object(record));
    if (field(rt, record, "reader") != undefined_value) {
        return true_value;
    }
    return false_value;
}

//
// ReadableStream.prototype.cancel(reason): cancels the stream, giving a promise
// for the cancel algorithm's result. A locked stream rejects.
//
pub fn readable_cancel_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = instance_record(rt, state, "readables", call.this, "ReadableStream") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    assert(value_module.is_object(record));
    if (field(rt, record, "reader") != undefined_value) {
        const made = try make_type_error(rt, "Invalid state: ReadableStream is locked");
        return promise_reject(rt, made);
    }
    return readable_cancel(rt, record, argument(call, 0));
}

//
// ReadableStream.prototype.getReader(options): locks the stream to a new reader,
// a BYOB reader when the mode is "byob" on a byte stream.
//
pub fn readable_get_reader(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try readable_this(rt, call);
    const options = try dictionary_argument(rt, argument(call, 0), "options");
    const mode = try property(rt, options, "mode");
    var kind: []const u8 = "default";
    if (mode != undefined_value) {
        const text = try conversions.to_string(rt, mode);
        if (!string.equals_latin1(rt, text, "byob")) {
            return throw_type_error(rt, "The property 'options.mode' is invalid.");
        }
        if (!field_is_text(rt, record, "kind", "byte")) {
            return throw_type_error(
                rt,
                "Invalid state: ReadableStream is not a byte stream",
            );
        }
        kind = "byob";
    }
    if (field(rt, record, "reader") != undefined_value) {
        return throw_type_error(rt, "Invalid state: ReadableStream is locked");
    }
    const made = try make_reader(rt, state, call.this, record, kind);
    assert(value_module.is_object(made));
    return made;
}

//
// ReadableStream.prototype.tee(): two branch streams reading this stream, each
// chunk going to both, and this stream cancelled when both branches cancel.
//
pub fn readable_tee(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tee_stream(rt, call, false);
}

//
// node:stream/web's ReadableStreamTee(stream, cloneForBranch2): node's readableStreamTee,
// which undici's cloneBody calls. With cloneForBranch2, the second branch gets its own copy
// of each chunk that is an ArrayBufferView, as node's byte stream tee copies each chunk with
// cloneAsUint8Array. A chunk of another kind goes to both branches as it is; node's default
// stream tee would structuredClone it, which this module, having no dependency on
// node:internal/globals/clone, does not do.
//
pub fn readable_stream_tee_function(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const forwarded = NativeCall{
        .callee = call.callee,
        .this = argument(call, 0),
        .arguments = &.{},
        .new_target = undefined_value,
    };
    return tee_stream(rt, &forwarded, conversions.to_boolean(argument(call, 1)));
}

//
// The tee of ReadableStream.prototype.tee and ReadableStreamTee: two default branches fed
// from one reader of the stream.
//
pub fn tee_stream(rt: *Runtime, call: *const NativeCall, clone_for_branch2: bool) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try readable_this(rt, call);
    if (field(rt, record, "reader") != undefined_value) {
        return throw_type_error(rt, "Invalid state: ReadableStream is locked");
    }
    const reader = try make_reader(rt, state, call.this, record, "default");
    const reader_record = try instance_record(
        rt,
        state,
        "readers",
        reader,
        "ReadableStreamDefaultReader",
    );
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "reader", reader);
    set_field(rt, task, "readerRecord", reader_record);
    set_field(rt, task, "streamRecord", record);
    set_field_bool(rt, task, "cloneForBranch2", clone_for_branch2);
    const class = try node_shared.state_get(rt, state, "ReadableStream");
    const prototype = try property(rt, class, "prototype");
    var branches: [2]Value = undefined;
    var index: u64 = 0;
    while (index < 2) : (index += 1) {
        const branch = try make_readable_instance(rt, state, prototype, "default");
        const branch_record = try instance_record(rt, state, "readables", branch, "ReadableStream");
        set_field_number(rt, branch_record, "highWaterMark", 1);
        const pull_task = make_record(rt);
        set_field(rt, pull_task, "task", task);
        set_field_number(rt, pull_task, "branch", @floatFromInt(index));
        const pull = make_closure(rt, tee_pull, "", 1, pull_task);
        set_field(rt, branch_record, "pullAlgorithm", pull);
        const cancel_task = make_record(rt);
        set_field(rt, cancel_task, "task", task);
        set_field_number(rt, cancel_task, "branch", @floatFromInt(index));
        const cancel = make_closure(rt, tee_cancel, "", 1, cancel_task);
        set_field(rt, branch_record, "cancelAlgorithm", cancel);
        const size_task = make_record(rt);
        const size = make_closure(rt, default_size_algorithm, "", 1, size_task);
        set_field(rt, branch_record, "sizeAlgorithm", size);
        set_field_bool(rt, branch_record, "started", true);
        branches[index] = branch;
        if (index == 0) {
            set_field(rt, task, "branch1", branch);
            set_field(rt, task, "branch1Record", branch_record);
        } else {
            set_field(rt, task, "branch2", branch);
            set_field(rt, task, "branch2Record", branch_record);
        }
    }
    const made = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, made, branches[0]);
    _ = try node_shared.array_push(rt, made, branches[1]);
    assert(try list_length(rt, made) == 2);
    return made;
}

//
// A tee branch's pull algorithm: reads one chunk from the original stream when no
// read is in flight and enqueues it on both branches that have not cancelled,
// closing or erroring them as the original ends.
//
pub fn tee_pull(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const pull_task = held_of(call);
    const task = field(rt, pull_task, "task");
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "reading")) {
        return undefined_value;
    }
    if (field_bool(rt, task, "cancelled1") and field_bool(rt, task, "cancelled2")) {
        return undefined_value;
    }
    set_field_bool(rt, task, "reading", true);
    const record = field(rt, task, "streamRecord");
    const reader_record = field(rt, task, "readerRecord");
    // A byte stream's default reader reads through the byte path, as the reader's read
    // method does.
    const promised = if (field_is_text(rt, record, "kind", "byte"))
        try byte_default_read(rt, record, reader_record)
    else
        try readable_read(rt, record, reader_record);
    try attach_handlers(rt, promised, tee_read_fulfilled, tee_read_rejected, task);
    return undefined_value;
}

//
// Runs when a tee read fulfils: enqueues the chunk on both live branches, or
// closes them when the original stream ended.
//
pub fn tee_read_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field_bool(rt, task, "reading", false);
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    const chunk = try optional_property(rt, result, "value");
    var index: u64 = 1;
    while (index <= 2) : (index += 1) {
        var cancelled_name: []const u8 = "cancelled1";
        var record_name: []const u8 = "branch1Record";
        if (index == 2) {
            cancelled_name = "cancelled2";
            record_name = "branch2Record";
        }
        if (field_bool(rt, task, cancelled_name)) {
            continue;
        }
        const branch_record = field(rt, task, record_name);
        if (conversions.to_boolean(done)) {
            set_field_bool(rt, branch_record, "closeRequested", true);
            const queue = field(rt, branch_record, "queue");
            if (try list_length(rt, queue) == 0) {
                try readable_close(rt, branch_record);
            }
        } else {
            var branch_chunk = chunk;
            if (index == 2 and field_bool(rt, task, "cloneForBranch2")) {
                branch_chunk = try copy_view_chunk(rt, chunk);
            }
            readable_enqueue(rt, branch_record, branch_chunk) catch {
                _ = promise.take_exception(rt);
            };
        }
    }
    return undefined_value;
}

//
// cloneAsUint8Array: a new Uint8Array of a view's bytes; any other chunk as it is.
//
pub fn copy_view_chunk(rt: *Runtime, chunk: Value) Thrown!Value {
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    if (!conversions.to_boolean(try call_method(rt, array_buffer, "isView", &.{chunk}))) {
        return chunk;
    }
    const uint8 = try node_shared.read_global(rt, "Uint8Array");
    const view = try function.construct(rt, uint8, &.{ try property(rt, chunk, "buffer"), try property(rt, chunk, "byteOffset"), try property(rt, chunk, "byteLength") }, uint8);
    return call_method(rt, view, "slice", &.{});
}

//
// Runs when a tee read rejects: errors both live branches with the reason.
//
pub fn tee_read_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field_bool(rt, task, "reading", false);
    var index: u64 = 1;
    while (index <= 2) : (index += 1) {
        var cancelled_name: []const u8 = "cancelled1";
        var record_name: []const u8 = "branch1Record";
        if (index == 2) {
            cancelled_name = "cancelled2";
            record_name = "branch2Record";
        }
        if (!field_bool(rt, task, cancelled_name)) {
            const branch_record = field(rt, task, record_name);
            try readable_error(rt, branch_record, argument(call, 0));
        }
    }
    return undefined_value;
}

//
// A tee branch's cancel algorithm: marks the branch cancelled and cancels the
// original stream, with the first branch's reason, when both have cancelled.
//
pub fn tee_cancel(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const cancel_task = held_of(call);
    const task = field(rt, cancel_task, "task");
    const branch = field_number(rt, cancel_task, "branch");
    assert(value_module.is_object(task));
    if (branch == 0) {
        set_field_bool(rt, task, "cancelled1", true);
        set_field(rt, task, "reason1", argument(call, 0));
    } else {
        set_field_bool(rt, task, "cancelled2", true);
        set_field(rt, task, "reason2", argument(call, 0));
    }
    if (field_bool(rt, task, "cancelled1") and field_bool(rt, task, "cancelled2")) {
        const record = field(rt, task, "streamRecord");
        const reason = field(rt, task, "reason1");
        return readable_cancel(rt, record, reason);
    }
    return undefined_value;
}

//
// ReadableStream.prototype.pipeTo(destination, options): pipes this stream into
// the writable destination, giving a promise for the pipe's end, honouring
// preventClose, preventAbort, preventCancel and an abort signal.
//
pub fn readable_pipe_to(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = instance_record(rt, state, "readables", call.this, "ReadableStream") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const destination = argument(call, 0);
    const dest_record = record_of(rt, state, "writables", destination) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    if (dest_record == undefined_value) {
        const made = try make_type_error(
            rt,
            "The \"destination\" argument must be an instance of WritableStream",
        );
        return promise_reject(rt, made);
    }
    if (field(rt, record, "reader") != undefined_value) {
        const made = try make_type_error(rt, "Invalid state: ReadableStream is locked");
        return promise_reject(rt, made);
    }
    if (field(rt, dest_record, "writer") != undefined_value) {
        const made = try make_type_error(rt, "Invalid state: WritableStream is locked");
        return promise_reject(rt, made);
    }
    const options = dictionary_argument(rt, argument(call, 1), "options") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "source", call.this);
    set_field(rt, task, "sourceRecord", record);
    set_field(rt, task, "destination", destination);
    set_field(rt, task, "destRecord", dest_record);
    const names = [_][]const u8{ "preventClose", "preventAbort", "preventCancel" };
    for (names) |name| {
        const given = property(rt, options, name) catch {
            const thrown = promise.take_exception(rt);
            return promise_reject(rt, thrown);
        };
        set_field_bool(rt, task, name, conversions.to_boolean(given));
    }
    const signal = property(rt, options, "signal") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "promise", made);
    const reader = make_reader(rt, state, call.this, record, "default") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const reader_record = try instance_record(
        rt,
        state,
        "readers",
        reader,
        "ReadableStreamDefaultReader",
    );
    set_field(rt, task, "reader", reader);
    set_field(rt, task, "readerRecord", reader_record);
    const writer = make_writer(rt, state, destination, dest_record) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const writer_record = try instance_record(
        rt,
        state,
        "writers",
        writer,
        "WritableStreamDefaultWriter",
    );
    set_field(rt, task, "writer", writer);
    set_field(rt, task, "writerRecord", writer_record);
    // readableStreamPipeTo marks the source disturbed as soon as it has its reader and
    // writer, before the first read.
    set_field_bool(rt, record, "disturbed", true);
    if (signal != undefined_value) {
        set_field(rt, task, "signal", signal);
        const aborted = optional_property(rt, signal, "aborted") catch undefined_value;
        if (aborted == true_value) {
            const reason = try optional_property(rt, signal, "reason");
            try pipe_abort(rt, task, reason);
            return made;
        }
        const listener = make_closure(rt, pipe_signal_abort, "", 1, task);
        set_field(rt, task, "signalListener", listener);
        _ = call_method(rt, signal, "addEventListener", &.{
            node_shared.text_value(rt, "abort"),
            listener,
        }) catch {
            _ = promise.take_exception(rt);
        };
    }
    try pipe_step(rt, task);
    assert(value_module.is_object(made));
    return made;
}

//
// Runs when a pipe's abort signal fires: aborts the pipe with the signal's
// reason.
//
pub fn pipe_signal_abort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const signal = field(rt, task, "signal");
    const reason = try optional_property(rt, signal, "reason");
    try pipe_abort(rt, task, reason);
    return undefined_value;
}

//
// Aborts a pipe with `reason`: cancels the source unless preventCancel, aborts the
// destination unless preventAbort, and rejects the pipe's promise.
//
pub fn pipe_abort(rt: *Runtime, task: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "settled")) {
        return;
    }
    set_field_bool(rt, task, "settled", true);
    if (!field_bool(rt, task, "preventCancel")) {
        const record = field(rt, task, "sourceRecord");
        _ = readable_cancel(rt, record, reason) catch {
            _ = promise.take_exception(rt);
        };
    }
    if (!field_bool(rt, task, "preventAbort")) {
        const dest_record = field(rt, task, "destRecord");
        _ = writable_abort(rt, dest_record, reason) catch {
            _ = promise.take_exception(rt);
        };
    }
    try pipe_release(rt, task);
    const made = field(rt, task, "promise");
    promise.reject_promise(rt, made, reason);
}

//
// Releases a pipe's reader and writer locks and removes its abort listener.
//
pub fn pipe_release(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const signal = field(rt, task, "signal");
    const listener = field(rt, task, "signalListener");
    if (signal != undefined_value and listener != undefined_value) {
        _ = call_method(rt, signal, "removeEventListener", &.{
            node_shared.text_value(rt, "abort"),
            listener,
        }) catch {
            _ = promise.take_exception(rt);
        };
    }
    const reader_record = field(rt, task, "readerRecord");
    if (reader_record != undefined_value) {
        _ = try reader_release(rt, reader_record);
    }
    const writer_record = field(rt, task, "writerRecord");
    if (writer_record != undefined_value) {
        _ = try writer_release(rt, writer_record);
    }
}

//
// One step of a pipe: waits for the writer to be ready, reads a chunk and writes
// it, or finishes when the source ends, closing the destination unless
// preventClose.
//
pub fn pipe_step(rt: *Runtime, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "settled")) {
        return;
    }
    const writer_record = field(rt, task, "writerRecord");
    const ready = field(rt, writer_record, "readyPromise");
    try attach_handlers(rt, ready, pipe_ready, pipe_failed, task);
}

//
// Runs when a pipe's writer is ready: reads the next chunk from the source.
//
pub fn pipe_ready(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "settled")) {
        return undefined_value;
    }
    const record = field(rt, task, "sourceRecord");
    const reader_record = field(rt, task, "readerRecord");
    var promised: Value = undefined;
    if (field_is_text(rt, record, "kind", "byte")) {
        promised = try byte_default_read(rt, record, reader_record);
    } else {
        promised = try readable_read(rt, record, reader_record);
    }
    try attach_handlers(rt, promised, pipe_read, pipe_failed, task);
    return undefined_value;
}

//
// Runs when a pipe read fulfils: writes the chunk to the destination, or finishes
// the pipe when the source ended.
//
pub fn pipe_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "settled")) {
        return undefined_value;
    }
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        if (field_bool(rt, task, "preventClose")) {
            set_field_bool(rt, task, "settled", true);
            try pipe_release(rt, task);
            const made = field(rt, task, "promise");
            promise.fulfill_promise(rt, made, undefined_value);
            return undefined_value;
        }
        const dest_record = field(rt, task, "destRecord");
        const promised = try writable_close(rt, dest_record);
        try attach_handlers(rt, promised, pipe_closed, pipe_failed, task);
        return undefined_value;
    }
    const chunk = try optional_property(rt, result, "value");
    const dest_record = field(rt, task, "destRecord");
    const promised = try writable_write(rt, dest_record, chunk);
    try attach_handlers(rt, promised, pipe_written, pipe_failed, task);
    return undefined_value;
}

//
// Runs when a pipe write fulfils: takes the next step.
//
pub fn pipe_written(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    try pipe_step(rt, task);
    return undefined_value;
}

//
// Runs when a pipe's destination has closed: releases the locks and fulfils the
// pipe's promise.
//
pub fn pipe_closed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "settled")) {
        return undefined_value;
    }
    set_field_bool(rt, task, "settled", true);
    try pipe_release(rt, task);
    const made = field(rt, task, "promise");
    promise.fulfill_promise(rt, made, undefined_value);
    return undefined_value;
}

//
// Runs when any part of a pipe fails: cancels the source and aborts the
// destination as the options allow, and rejects the pipe's promise with the
// reason.
//
pub fn pipe_failed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "settled")) {
        return undefined_value;
    }
    set_field_bool(rt, task, "settled", true);
    const reason = argument(call, 0);
    if (!field_bool(rt, task, "preventCancel")) {
        const record = field(rt, task, "sourceRecord");
        _ = readable_cancel(rt, record, reason) catch {
            _ = promise.take_exception(rt);
        };
    }
    if (!field_bool(rt, task, "preventAbort")) {
        const dest_record = field(rt, task, "destRecord");
        _ = writable_abort(rt, dest_record, reason) catch {
            _ = promise.take_exception(rt);
        };
    }
    try pipe_release(rt, task);
    const made = field(rt, task, "promise");
    promise.reject_promise(rt, made, reason);
    return undefined_value;
}

//
// ReadableStream.prototype.pipeThrough(transform, options): pipes this stream
// into the transform's writable side and gives its readable side.
//
pub fn readable_pipe_through(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try readable_this(rt, call);
    const transform = argument(call, 0);
    const transform_record = try record_of(rt, state, "transforms", transform);
    var readable: Value = undefined;
    var writable: Value = undefined;
    if (transform_record != undefined_value) {
        readable = field(rt, transform_record, "readable");
        writable = field(rt, transform_record, "writable");
    } else {
        readable = try optional_property(rt, transform, "readable");
        writable = try optional_property(rt, transform, "writable");
    }
    if (readable == undefined_value or writable == undefined_value) {
        return throw_type_error(
            rt,
            "The \"transform\" argument must be an instance of TransformStream",
        );
    }
    const pipe_call = NativeCall{
        .callee = call.callee,
        .this = call.this,
        .arguments = &.{ writable, argument(call, 1) },
        .new_target = undefined_value,
    };
    _ = try readable_pipe_to(rt, &pipe_call);
    assert(value_module.is_object(readable));
    return readable;
}

//
// ReadableStream.prototype.values(options): an async iterator over the stream's
// chunks, cancelling the stream when iteration ends early unless preventCancel is
// set. Symbol.asyncIterator is this same function.
//
pub fn readable_values(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try readable_this(rt, call);
    const options = try dictionary_argument(rt, argument(call, 0), "options");
    const given = try property(rt, options, "preventCancel");
    const reader = try readable_get_reader(rt, call);
    const reader_record = try instance_record(
        rt,
        state,
        "readers",
        reader,
        "ReadableStreamDefaultReader",
    );
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "record", record);
    set_field(rt, task, "reader", reader);
    set_field(rt, task, "readerRecord", reader_record);
    set_field_bool(rt, task, "preventCancel", conversions.to_boolean(given));
    const prototype = runtime_state.intrinsic(rt, .iterator_helper_prototype);
    const iterator = object.create_object(rt, prototype);
    set_field(rt, task, "iterator", iterator);
    const next = make_closure(rt, values_next, "next", 0, task);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    const return_method = make_closure(rt, values_return, "return", 1, task);
    node_shared.define_data(rt, iterator, "return", return_method, attribute.default_data);
    const async_iterator = make_closure(rt, values_self, "[Symbol.asyncIterator]", 0, task);
    const key = runtime_state.well_known_symbol(rt, .async_iterator);
    object.define_property_with_attributes(rt, iterator, key, async_iterator, 5);
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// The async iterator a values iterator gives for itself.
//
pub fn values_self(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const iterator = field(rt, task, "iterator");
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// A values iterator's next: reads one chunk from the stream, releasing the lock
// when the stream ends or errors.
//
pub fn values_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "finished")) {
        return promise_resolve(rt, make_read_result(rt, undefined_value, true));
    }
    const record = field(rt, task, "record");
    const reader_record = field(rt, task, "readerRecord");
    var promised: Value = undefined;
    if (field_is_text(rt, record, "kind", "byte")) {
        promised = try byte_default_read(rt, record, reader_record);
    } else {
        promised = try readable_read(rt, record, reader_record);
    }
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "nextPromise", made);
    try attach_handlers(rt, promised, values_read, values_failed, task);
    assert(value_module.is_object(made));
    return made;
}

//
// Runs when a values read fulfils: settles the next promise with the chunk, or
// with done and the lock released when the stream ended.
//
pub fn values_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    const made = field(rt, task, "nextPromise");
    if (conversions.to_boolean(done)) {
        set_field_bool(rt, task, "finished", true);
        const reader_record = field(rt, task, "readerRecord");
        _ = try reader_release(rt, reader_record);
        promise.fulfill_promise(rt, made, make_read_result(rt, undefined_value, true));
        return undefined_value;
    }
    const chunk = try optional_property(rt, result, "value");
    promise.fulfill_promise(rt, made, make_read_result(rt, chunk, false));
    return undefined_value;
}

//
// Runs when a values read rejects: releases the lock and rejects the next
// promise with the reason.
//
pub fn values_failed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    set_field_bool(rt, task, "finished", true);
    const reader_record = field(rt, task, "readerRecord");
    _ = try reader_release(rt, reader_record);
    const made = field(rt, task, "nextPromise");
    promise.reject_promise(rt, made, argument(call, 0));
    return undefined_value;
}

//
// A values iterator's return: cancels the stream unless preventCancel was set,
// releases the lock and gives a done result with the value passed.
//
pub fn values_return(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const value = argument(call, 0);
    if (field_bool(rt, task, "finished")) {
        return promise_resolve(rt, make_read_result(rt, value, true));
    }
    set_field_bool(rt, task, "finished", true);
    const record = field(rt, task, "record");
    const reader_record = field(rt, task, "readerRecord");
    if (field_bool(rt, task, "preventCancel")) {
        _ = try reader_release(rt, reader_record);
        return promise_resolve(rt, make_read_result(rt, value, true));
    }
    const promised = try readable_cancel(rt, record, value);
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "nextPromise", made);
    set_field(rt, task, "returnValue", value);
    try attach_handlers(rt, promised, values_cancelled, values_cancel_failed, task);
    assert(value_module.is_object(made));
    return made;
}

//
// Runs when a values iterator's cancel fulfils: releases the lock and settles the
// return promise with done.
//
pub fn values_cancelled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const reader_record = field(rt, task, "readerRecord");
    _ = try reader_release(rt, reader_record);
    const made = field(rt, task, "nextPromise");
    const value = field(rt, task, "returnValue");
    promise.fulfill_promise(rt, made, make_read_result(rt, value, true));
    return undefined_value;
}

//
// Runs when a values iterator's cancel rejects: releases the lock and rejects the
// return promise with the reason.
//
pub fn values_cancel_failed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const reader_record = field(rt, task, "readerRecord");
    _ = try reader_release(rt, reader_record);
    const made = field(rt, task, "nextPromise");
    promise.reject_promise(rt, made, argument(call, 0));
    return undefined_value;
}

//
// ReadableStream.from(iterable): a readable stream over an iterable or async
// iterable, pulling one value at a time and calling the iterator's return when
// the stream is cancelled.
//
pub fn readable_from_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    const async_key = runtime_state.well_known_symbol(rt, .async_iterator);
    var iterator: Value = undefined;
    const async_method = try conversions.get_value_property(rt, given, async_key);
    if (is_function(async_method)) {
        iterator = try call_value(rt, async_method, given, &.{});
    } else {
        const sync_key = runtime_state.well_known_symbol(rt, .iterator);
        const sync_method = try conversions.get_value_property(rt, given, sync_key);
        if (!is_function(sync_method)) {
            return throw_type_error(rt, "The \"iterable\" argument must be iterable");
        }
        iterator = try call_value(rt, sync_method, given, &.{});
    }
    set_field(rt, task, "iterator", iterator);
    const class = try node_shared.state_get(rt, state, "ReadableStream");
    const prototype = try property(rt, class, "prototype");
    const instance = try make_readable_instance(rt, state, prototype, "default");
    const record = try instance_record(rt, state, "readables", instance, "ReadableStream");
    set_field(rt, task, "record", record);
    const pull = make_closure(rt, from_pull, "", 1, task);
    set_field(rt, record, "pullAlgorithm", pull);
    const cancel = make_closure(rt, from_cancel, "", 1, task);
    set_field(rt, record, "cancelAlgorithm", cancel);
    const size_task = make_record(rt);
    const size = make_closure(rt, default_size_algorithm, "", 1, size_task);
    set_field(rt, record, "sizeAlgorithm", size);
    set_field_bool(rt, record, "started", true);
    assert(value_module.is_object(instance));
    return instance;
}

//
// A from stream's pull algorithm: takes the iterator's next value and enqueues
// it, closing the stream when the iterator ends. The promise it gives settles
// when the value arrives, so pulls do not overlap.
//
pub fn from_pull(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const iterator = field(rt, task, "iterator");
    const next = try property(rt, iterator, "next");
    const given = call_value(rt, next, iterator, &.{}) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "pullPromise", made);
    try attach_handlers(rt, given, from_next, from_failed, task);
    assert(value_module.is_object(made));
    return made;
}

//
// Runs when a from iterator's next value arrives: enqueues it or closes the
// stream, and settles the pull promise.
//
pub fn from_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const record = field(rt, task, "record");
    const result = argument(call, 0);
    const done = try optional_property(rt, result, "done");
    if (conversions.to_boolean(done)) {
        set_field_bool(rt, record, "closeRequested", true);
        const queue = field(rt, record, "queue");
        if (try list_length(rt, queue) == 0) {
            try readable_close(rt, record);
        }
    } else {
        const chunk = try optional_property(rt, result, "value");
        readable_enqueue(rt, record, chunk) catch {
            _ = promise.take_exception(rt);
        };
    }
    const made = field(rt, task, "pullPromise");
    promise.fulfill_promise(rt, made, undefined_value);
    return undefined_value;
}

//
// Runs when a from iterator's next rejects: settles the pull promise with the
// rejection, which errors the stream.
//
pub fn from_failed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const made = field(rt, task, "pullPromise");
    promise.reject_promise(rt, made, argument(call, 0));
    return undefined_value;
}

//
// A from stream's cancel algorithm: calls the iterator's return method when it
// has one.
//
pub fn from_cancel(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const iterator = field(rt, task, "iterator");
    const return_method = try optional_property(rt, iterator, "return");
    if (!is_function(return_method)) {
        return undefined_value;
    }
    return call_value(rt, return_method, iterator, &.{argument(call, 0)});
}

//
// The ReadableStreamDefaultReader constructor: locks the stream given to a new
// reader, as getReader does.
//
pub fn default_reader_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "ReadableStreamDefaultReader");
    const stream = argument(call, 0);
    const record = try record_of(rt, state, "readables", stream);
    if (record == undefined_value) {
        return throw_type_error(
            rt,
            "The \"stream\" argument must be an instance of ReadableStream.",
        );
    }
    if (field(rt, record, "reader") != undefined_value) {
        return throw_type_error(rt, "Invalid state: ReadableStream is locked");
    }
    const made = try make_reader(rt, state, stream, record, "default");
    assert(value_module.is_object(made));
    return made;
}

//
// The ReadableStreamBYOBReader constructor: locks the byte stream given to a new
// BYOB reader.
//
pub fn byob_reader_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "ReadableStreamBYOBReader");
    const stream = argument(call, 0);
    const record = try record_of(rt, state, "readables", stream);
    if (record == undefined_value) {
        return throw_type_error(
            rt,
            "The \"stream\" argument must be an instance of ReadableStream.",
        );
    }
    if (!field_is_text(rt, record, "kind", "byte")) {
        return throw_type_error(rt, "Invalid state: ReadableStream is not a byte stream");
    }
    if (field(rt, record, "reader") != undefined_value) {
        return throw_type_error(rt, "Invalid state: ReadableStream is locked");
    }
    const made = try make_reader(rt, state, stream, record, "byob");
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the record of the reader `this` is, or throws ERR_INVALID_THIS naming
// `type_name`.
//
pub fn reader_this(rt: *Runtime, call: *const NativeCall, type_name: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try instance_record(rt, state, "readers", call.this, type_name);
    assert(value_module.is_object(record));
    return record;
}

//
// ReadableStreamDefaultReader.prototype.read(): a promise for the next chunk.
//
pub fn default_reader_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const reader_record = instance_record(
        rt,
        state,
        "readers",
        call.this,
        "ReadableStreamDefaultReader",
    ) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const record = field(rt, reader_record, "streamRecord");
    if (record == undefined_value) {
        const made = try make_type_error(rt, "Invalid state: The reader is not attached to a stream");
        return promise_reject(rt, made);
    }
    assert(value_module.is_object(record));
    if (field_is_text(rt, record, "kind", "byte")) {
        return byte_default_read(rt, record, reader_record);
    }
    return readable_read(rt, record, reader_record);
}

//
// ReadableStreamBYOBReader.prototype.read(view, options): a promise for bytes
// read into the view, at least the minimum the options name.
//
pub fn byob_reader_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const reader_record = instance_record(
        rt,
        state,
        "readers",
        call.this,
        "ReadableStreamBYOBReader",
    ) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const record = field(rt, reader_record, "streamRecord");
    if (record == undefined_value) {
        const made = try make_type_error(rt, "Invalid state: The reader is not attached to a stream");
        return promise_reject(rt, made);
    }
    const view = argument(call, 0);
    if (!try is_array_buffer_view(rt, view)) {
        const made = try make_type_error(rt, "The \"view\" argument must be an ArrayBufferView");
        return promise_reject(rt, made);
    }
    const options = dictionary_argument(rt, argument(call, 1), "options") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    var minimum: f64 = 1;
    const given = property(rt, options, "min") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    if (given != undefined_value) {
        minimum = conversions.to_number(rt, given) catch {
            const thrown = promise.take_exception(rt);
            return promise_reject(rt, thrown);
        };
        if (std.math.isNan(minimum) or minimum <= 0) {
            const made = try make_type_error(rt, "The property 'options.min' is invalid.");
            return promise_reject(rt, made);
        }
        minimum = @floor(minimum);
    }
    const capacity = try byte_length_of(rt, view);
    if (minimum > @as(f64, @floatFromInt(capacity))) {
        const made = try make_range_error(
            rt,
            "The property 'options.min' is greater than the view's byteLength",
        );
        return promise_reject(rt, made);
    }
    assert(value_module.is_object(record));
    return byte_read(rt, record, reader_record, view, minimum);
}

//
// A reader's releaseLock method: releases the stream lock.
//
pub fn reader_release_lock(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var reader_record = instance_record(
        rt,
        state,
        "readers",
        call.this,
        "ReadableStreamDefaultReader",
    ) catch undefined_value;
    if (reader_record == undefined_value) {
        _ = promise.take_exception(rt);
        reader_record = try instance_record(
            rt,
            state,
            "readers",
            call.this,
            "ReadableStreamBYOBReader",
        );
    }
    assert(value_module.is_object(reader_record));
    return reader_release(rt, reader_record);
}

//
// A reader's closed getter: the promise that settles when the stream closes,
// errors or the lock is released.
//
pub fn reader_get_closed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var reader_record = instance_record(
        rt,
        state,
        "readers",
        call.this,
        "ReadableStreamDefaultReader",
    ) catch undefined_value;
    if (reader_record == undefined_value) {
        _ = promise.take_exception(rt);
        reader_record = try instance_record(
            rt,
            state,
            "readers",
            call.this,
            "ReadableStreamBYOBReader",
        );
    }
    const closed = field(rt, reader_record, "closedPromise");
    assert(value_module.is_object(closed));
    return closed;
}

//
// A reader's cancel method: cancels the stream with the reason given.
//
pub fn reader_cancel(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var reader_record = instance_record(
        rt,
        state,
        "readers",
        call.this,
        "ReadableStreamDefaultReader",
    ) catch undefined_value;
    if (reader_record == undefined_value) {
        _ = promise.take_exception(rt);
        reader_record = instance_record(
            rt,
            state,
            "readers",
            call.this,
            "ReadableStreamBYOBReader",
        ) catch {
            const thrown = promise.take_exception(rt);
            return promise_reject(rt, thrown);
        };
    }
    const record = field(rt, reader_record, "streamRecord");
    if (record == undefined_value) {
        const made = try make_type_error(rt, "Invalid state: The reader is not attached to a stream");
        return promise_reject(rt, made);
    }
    assert(value_module.is_object(record));
    return readable_cancel(rt, record, argument(call, 0));
}

//
// The illegal constructor of the controller and request classes, which only the
// stream machinery makes.
//
pub fn illegal_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = node_shared.state_of(call);
    assert(value_module.is_object(call.callee));
    return throw_type_error(rt, "Illegal constructor");
}

//
// Returns the stream record of the controller `this` is, or throws
// ERR_INVALID_THIS naming `type_name`.
//
pub fn controller_this(rt: *Runtime, call: *const NativeCall, type_name: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    const controller_record = try instance_record(rt, state, "controllers", call.this, type_name);
    const record = field(rt, controller_record, "streamRecord");
    assert(value_module.is_object(record));
    return record;
}

//
// A readable controller's desiredSize getter: the stream's desired size, or null
// when the stream is errored.
//
pub fn readable_controller_desired_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const controller_record = try instance_record(
        rt,
        state,
        "controllers",
        call.this,
        "ReadableStreamDefaultController",
    );
    const record = field(rt, controller_record, "streamRecord");
    assert(value_module.is_object(record));
    if (field_is_text(rt, record, "state", "errored")) {
        return null_value;
    }
    return value_module.from_number(readable_desired_size(rt, record));
}

//
// A readable controller's close method: closes the stream once its queue drains.
//
pub fn readable_controller_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const controller_record = try instance_record(
        rt,
        state,
        "controllers",
        call.this,
        "ReadableStreamDefaultController",
    );
    const record = field(rt, controller_record, "streamRecord");
    assert(value_module.is_object(record));
    if (field_bool(rt, record, "closeRequested")) {
        return throw_type_error(rt, "Invalid state: Controller is already closed");
    }
    if (!field_is_text(rt, record, "state", "readable")) {
        return throw_type_error(rt, "Invalid state: Controller is already closed");
    }
    set_field_bool(rt, record, "closeRequested", true);
    const queue = field(rt, record, "queue");
    if (try list_length(rt, queue) == 0) {
        const pull_intos = field(rt, record, "pendingPullIntos");
        if (try list_length(rt, pull_intos) == 0) {
            try readable_close(rt, record);
        } else {
            try byte_fill_waiting(rt, record);
            // A default reader's read waiting on an empty byte stream is a read request in
            // node, which closing the stream fulfils with done; only BYOB pull-intos, which
            // hold a view, wait for the request's respond(0).
            try settle_default_reads_on_close(rt, record);
            if (try list_length(rt, pull_intos) == 0) {
                try readable_close(rt, record);
            }
        }
    }
    return undefined_value;
}

//
// Fulfils with done every waiting default read of a closing byte stream, as node's
// ReadableStreamClose fulfils the reader's read requests, keeping the BYOB pull-intos.
//
pub fn settle_default_reads_on_close(rt: *Runtime, record: Value) Thrown!void {
    const pull_intos = field(rt, record, "pendingPullIntos");
    const kept = node_shared.make_array(rt);
    while (try list_length(rt, pull_intos) > 0) {
        const request = try list_shift(rt, pull_intos);
        if (field(rt, request, "view") != undefined_value) {
            _ = try node_shared.array_push(rt, kept, request);
            continue;
        }
        const resolve = field(rt, request, "resolve");
        fulfill_if_pending(rt, resolve, make_read_result(rt, undefined_value, true));
    }
    const count = try list_length(rt, kept);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        _ = try node_shared.array_push(rt, pull_intos, try list_at(rt, kept, index));
    }
}

//
// A default controller's enqueue method: queues the chunk on the stream.
//
pub fn readable_controller_enqueue(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const controller_record = try instance_record(
        rt,
        state,
        "controllers",
        call.this,
        "ReadableStreamDefaultController",
    );
    const record = field(rt, controller_record, "streamRecord");
    assert(value_module.is_object(record));
    try readable_enqueue(rt, record, argument(call, 0));
    return undefined_value;
}

//
// A byte controller's enqueue method: queues the view's bytes on the stream.
//
pub fn byte_controller_enqueue(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const controller_record = try instance_record(
        rt,
        state,
        "controllers",
        call.this,
        "ReadableByteStreamController",
    );
    const record = field(rt, controller_record, "streamRecord");
    assert(value_module.is_object(record));
    try byte_enqueue(rt, record, argument(call, 0));
    return undefined_value;
}

//
// A readable controller's error method: errors the stream with the reason given.
//
pub fn readable_controller_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const controller_record = try instance_record(
        rt,
        state,
        "controllers",
        call.this,
        "ReadableStreamDefaultController",
    );
    const record = field(rt, controller_record, "streamRecord");
    assert(value_module.is_object(record));
    try readable_error(rt, record, argument(call, 0));
    return undefined_value;
}

//
// A byte controller's byobRequest getter: the pending BYOB request, or null when
// no BYOB read is waiting.
//
pub fn byte_controller_byob_request(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const controller_record = try instance_record(
        rt,
        state,
        "controllers",
        call.this,
        "ReadableByteStreamController",
    );
    const record = field(rt, controller_record, "streamRecord");
    assert(value_module.is_object(record));
    const pull_intos = field(rt, record, "pendingPullIntos");
    if (try list_length(rt, pull_intos) == 0) {
        return null_value;
    }
    // Only a BYOB pull-into, which holds a view, makes a request; a default reader's read
    // is a read request in node, for which byobRequest is null.
    if (field(rt, try list_at(rt, pull_intos, 0), "view") == undefined_value) {
        return null_value;
    }
    const existing = field(rt, record, "byobRequest");
    if (existing != null_value and existing != undefined_value) {
        return existing;
    }
    const request_class = try node_shared.state_get(rt, state, "ReadableStreamBYOBRequest");
    const prototype = try property(rt, request_class, "prototype");
    const instance = object.create_object(rt, prototype);
    const request_record = make_record(rt);
    set_field(rt, request_record, "streamRecord", record);
    try set_instance_record(rt, state, "byobRequests", instance, request_record);
    set_field(rt, record, "byobRequest", instance);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Returns the stream record of the BYOB request `this` is, or throws
// ERR_INVALID_THIS.
//
pub fn byob_request_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const request_record = try instance_record(
        rt,
        state,
        "byobRequests",
        call.this,
        "ReadableStreamBYOBRequest",
    );
    const record = field(rt, request_record, "streamRecord");
    assert(value_module.is_object(record));
    return record;
}

//
// ReadableStreamBYOBRequest.prototype.view: the view of the first waiting BYOB
// read, or null when none is waiting.
//
pub fn byob_request_get_view(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try byob_request_this(rt, call);
    assert(value_module.is_object(record));
    const pull_intos = field(rt, record, "pendingPullIntos");
    if (try list_length(rt, pull_intos) == 0) {
        return null_value;
    }
    const request = try list_at(rt, pull_intos, 0);
    const view = field(rt, request, "view");
    if (view == undefined_value) {
        return null_value;
    }
    return view;
}

//
// ReadableStreamBYOBRequest.prototype.respond(bytesWritten): fulfils the first
// waiting BYOB read with that many bytes of its view, which the source has
// written into.
//
pub fn byob_request_respond(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try byob_request_this(rt, call);
    assert(value_module.is_object(record));
    const pull_intos = field(rt, record, "pendingPullIntos");
    if (try list_length(rt, pull_intos) == 0) {
        return throw_type_error(rt, "Invalid state: No BYOB request is pending");
    }
    const request = try list_at(rt, pull_intos, 0);
    const view = field(rt, request, "view");
    const capacity = try byte_length_of(rt, view);
    const written = try conversions.to_number(rt, argument(call, 0));
    if (std.math.isNan(written) or written < 0 or written > @as(f64, @floatFromInt(capacity))) {
        return throw_range_error(rt, "The \"bytesWritten\" argument is out of range");
    }
    _ = try list_shift(rt, pull_intos);
    if (try list_length(rt, pull_intos) == 0) {
        set_field(rt, record, "byobRequest", null_value);
    }
    const filled = field_number(rt, request, "filled");
    const total = filled + written;
    if (total == 0) {
        if (field_bool(rt, record, "closeRequested")) {
            const empty = try slice_bytes(rt, view, 0, 0);
            const resolve = field(rt, request, "resolve");
            promise.fulfill_promise(rt, resolve, make_read_result(rt, empty, true));
            try readable_close(rt, record);
            return undefined_value;
        }
        return throw_type_error(rt, "Invalid state: BYOB request responded with no bytes");
    }
    const result_view = try slice_bytes(rt, view, 0, @intFromFloat(total));
    const resolve = field(rt, request, "resolve");
    promise.fulfill_promise(rt, resolve, make_read_result(rt, result_view, false));
    return undefined_value;
}

//
// ReadableStreamBYOBRequest.prototype.respondWithNewView(view): fulfils the first
// waiting BYOB read with the view given, holding the bytes the source wrote.
//
pub fn byob_request_respond_with_new_view(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try byob_request_this(rt, call);
    assert(value_module.is_object(record));
    const view = argument(call, 0);
    if (!try is_array_buffer_view(rt, view)) {
        return throw_type_error(rt, "The \"view\" argument must be an ArrayBufferView");
    }
    const pull_intos = field(rt, record, "pendingPullIntos");
    if (try list_length(rt, pull_intos) == 0) {
        return throw_type_error(rt, "Invalid state: No BYOB request is pending");
    }
    const request = try list_shift(rt, pull_intos);
    if (try list_length(rt, pull_intos) == 0) {
        set_field(rt, record, "byobRequest", null_value);
    }
    const length = try byte_length_of(rt, view);
    const resolve = field(rt, request, "resolve");
    if (length == 0 and field_bool(rt, record, "closeRequested")) {
        promise.fulfill_promise(rt, resolve, make_read_result(rt, view, true));
        try readable_close(rt, record);
        return undefined_value;
    }
    promise.fulfill_promise(rt, resolve, make_read_result(rt, view, false));
    return undefined_value;
}

//
// The WritableStream constructor: reads the underlying sink and strategy and
// starts the sink with its controller.
//
pub fn writable_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "WritableStream");
    const sink = try dictionary_argument(rt, argument(call, 0), "sink");
    const class = try node_shared.state_get(rt, state, "WritableStream");
    const fallback = try property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const instance = try make_writable_instance(rt, state, prototype);
    const record = try instance_record(rt, state, "writables", instance, "WritableStream");
    try extract_strategy(rt, record, argument(call, 1), 1);
    const write = try extract_algorithm(rt, sink, "write", call_extracted);
    set_field(rt, record, "writeAlgorithm", write);
    const close = try extract_algorithm(rt, sink, "close", call_extracted);
    set_field(rt, record, "closeAlgorithm", close);
    const abort = try extract_algorithm(rt, sink, "abort", call_extracted);
    set_field(rt, record, "abortAlgorithm", abort);
    const start = try extract_algorithm(rt, sink, "start", call_extracted);
    try writable_start(rt, record, start);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Returns the record of the writable stream `this` is, or throws ERR_INVALID_THIS.
//
pub fn writable_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try instance_record(rt, state, "writables", call.this, "WritableStream");
    assert(value_module.is_object(record));
    return record;
}

//
// WritableStream.prototype.locked: whether a writer holds the stream.
//
pub fn writable_get_locked(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try writable_this(rt, call);
    assert(value_module.is_object(record));
    if (field(rt, record, "writer") != undefined_value) {
        return true_value;
    }
    return false_value;
}

//
// WritableStream.prototype.abort(reason): aborts the stream, giving a promise for
// the abort algorithm's result. A locked stream rejects.
//
pub fn writable_abort_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = instance_record(rt, state, "writables", call.this, "WritableStream") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    assert(value_module.is_object(record));
    if (field(rt, record, "writer") != undefined_value) {
        const made = try make_type_error(rt, "Invalid state: WritableStream is locked");
        return promise_reject(rt, made);
    }
    return writable_abort(rt, record, argument(call, 0));
}

//
// WritableStream.prototype.close(): closes the stream, giving a promise for its
// close. A locked stream rejects.
//
pub fn writable_close_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = instance_record(rt, state, "writables", call.this, "WritableStream") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    assert(value_module.is_object(record));
    if (field(rt, record, "writer") != undefined_value) {
        const made = try make_type_error(rt, "Invalid state: WritableStream is locked");
        return promise_reject(rt, made);
    }
    return writable_close(rt, record);
}

//
// WritableStream.prototype.getWriter(): locks the stream to a new writer.
//
pub fn writable_get_writer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try writable_this(rt, call);
    if (field(rt, record, "writer") != undefined_value) {
        return throw_type_error(rt, "Invalid state: WritableStream is locked");
    }
    const made = try make_writer(rt, state, call.this, record);
    assert(value_module.is_object(made));
    return made;
}

//
// The WritableStreamDefaultWriter constructor: locks the stream given to a new
// writer, as getWriter does.
//
pub fn writer_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "WritableStreamDefaultWriter");
    const stream = argument(call, 0);
    const record = try record_of(rt, state, "writables", stream);
    if (record == undefined_value) {
        return throw_type_error(
            rt,
            "The \"stream\" argument must be an instance of WritableStream.",
        );
    }
    if (field(rt, record, "writer") != undefined_value) {
        return throw_type_error(rt, "Invalid state: WritableStream is locked");
    }
    const made = try make_writer(rt, state, stream, record);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the record of the writer `this` is, or throws ERR_INVALID_THIS.
//
pub fn writer_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try instance_record(
        rt,
        state,
        "writers",
        call.this,
        "WritableStreamDefaultWriter",
    );
    assert(value_module.is_object(record));
    return record;
}

//
// WritableStreamDefaultWriter.prototype.closed: the promise that settles when the
// stream closes, errors or the lock is released.
//
pub fn writer_get_closed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer_record = try writer_this(rt, call);
    const closed = field(rt, writer_record, "closedPromise");
    assert(value_module.is_object(closed));
    return closed;
}

//
// WritableStreamDefaultWriter.prototype.desiredSize: the stream's desired size,
// or null when the writer is released or the stream is errored.
//
pub fn writer_get_desired_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer_record = try writer_this(rt, call);
    const record = field(rt, writer_record, "streamRecord");
    if (record == undefined_value) {
        return null_value;
    }
    assert(value_module.is_object(record));
    if (field_is_text(rt, record, "state", "errored")) {
        return null_value;
    }
    return value_module.from_number(writable_desired_size(rt, record));
}

//
// WritableStreamDefaultWriter.prototype.ready: the promise that fulfils when the
// stream wants another chunk.
//
pub fn writer_get_ready(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer_record = try writer_this(rt, call);
    const ready = field(rt, writer_record, "readyPromise");
    assert(value_module.is_object(ready));
    return ready;
}

//
// WritableStreamDefaultWriter.prototype.abort(reason): aborts the stream.
//
pub fn writer_abort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const writer_record = instance_record(
        rt,
        state,
        "writers",
        call.this,
        "WritableStreamDefaultWriter",
    ) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const record = field(rt, writer_record, "streamRecord");
    if (record == undefined_value) {
        const made = try make_type_error(rt, "Invalid state: Writer is not bound to a WritableStream");
        return promise_reject(rt, made);
    }
    assert(value_module.is_object(record));
    return writable_abort(rt, record, argument(call, 0));
}

//
// WritableStreamDefaultWriter.prototype.close(): closes the stream.
//
pub fn writer_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const writer_record = instance_record(
        rt,
        state,
        "writers",
        call.this,
        "WritableStreamDefaultWriter",
    ) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const record = field(rt, writer_record, "streamRecord");
    if (record == undefined_value) {
        const made = try make_type_error(rt, "Invalid state: Writer is not bound to a WritableStream");
        return promise_reject(rt, made);
    }
    assert(value_module.is_object(record));
    return writable_close(rt, record);
}

//
// WritableStreamDefaultWriter.prototype.releaseLock(): releases the stream lock.
//
pub fn writer_release_lock(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const writer_record = try writer_this(rt, call);
    assert(value_module.is_object(writer_record));
    return writer_release(rt, writer_record);
}

//
// WritableStreamDefaultWriter.prototype.write(chunk): queues the chunk, giving a
// promise for its write.
//
pub fn writer_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const writer_record = instance_record(
        rt,
        state,
        "writers",
        call.this,
        "WritableStreamDefaultWriter",
    ) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const record = field(rt, writer_record, "streamRecord");
    if (record == undefined_value) {
        const made = try make_type_error(rt, "Invalid state: Writer is not bound to a WritableStream");
        return promise_reject(rt, made);
    }
    assert(value_module.is_object(record));
    return writable_write(rt, record, argument(call, 0));
}

//
// WritableStreamDefaultController.prototype.signal: the abort signal that fires
// when the stream is aborted or errored.
//
pub fn writable_controller_get_signal(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const controller_record = try instance_record(
        rt,
        state,
        "controllers",
        call.this,
        "WritableStreamDefaultController",
    );
    const record = field(rt, controller_record, "streamRecord");
    const abort_controller = field(rt, record, "abortController");
    const signal = try property(rt, abort_controller, "signal");
    assert(value_module.is_object(signal));
    return signal;
}

//
// WritableStreamDefaultController.prototype.error(reason): errors the stream.
//
pub fn writable_controller_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const controller_record = try instance_record(
        rt,
        state,
        "controllers",
        call.this,
        "WritableStreamDefaultController",
    );
    const record = field(rt, controller_record, "streamRecord");
    assert(value_module.is_object(record));
    if (field_is_text(rt, record, "state", "writable")) {
        try writable_error(rt, record, argument(call, 0));
    }
    return undefined_value;
}

//
// Makes a transform stream record with its readable and writable sides wired to
// the transform algorithms a task record holds: the writable side runs the
// transform for each chunk and its write promise settles when the transform is
// done and the readable side wants more, and closing the writable side runs the
// flush algorithm and closes the readable side. The caller sets the transform,
// flush and start algorithms in the task record first.
//
pub fn make_transform_sides(
    rt: *Runtime,
    state: Value,
    task: Value,
    readable_strategy: Value,
    writable_strategy: Value,
) Thrown!void {
    assert(value_module.is_object(task));
    const readable_class = try node_shared.state_get(rt, state, "ReadableStream");
    const readable_prototype = try property(rt, readable_class, "prototype");
    const readable = try make_readable_instance(rt, state, readable_prototype, "default");
    const readable_record = try instance_record(rt, state, "readables", readable, "ReadableStream");
    try extract_strategy(rt, readable_record, readable_strategy, 0);
    const pull = make_closure(rt, transform_pull, "", 1, task);
    set_field(rt, readable_record, "pullAlgorithm", pull);
    const cancel = make_closure(rt, transform_cancel, "", 1, task);
    set_field(rt, readable_record, "cancelAlgorithm", cancel);
    set_field_bool(rt, readable_record, "started", true);
    const writable_class = try node_shared.state_get(rt, state, "WritableStream");
    const writable_prototype = try property(rt, writable_class, "prototype");
    const writable = try make_writable_instance(rt, state, writable_prototype);
    const writable_record = try instance_record(rt, state, "writables", writable, "WritableStream");
    try extract_strategy(rt, writable_record, writable_strategy, 1);
    const write = make_closure(rt, transform_write, "", 2, task);
    set_field(rt, writable_record, "writeAlgorithm", write);
    const close = make_closure(rt, transform_close, "", 0, task);
    set_field(rt, writable_record, "closeAlgorithm", close);
    const abort = make_closure(rt, transform_abort, "", 1, task);
    set_field(rt, writable_record, "abortAlgorithm", abort);
    set_field_bool(rt, writable_record, "started", true);
    set_field(rt, readable_record, "transformTask", task);
    set_field(rt, writable_record, "transformTask", task);
    set_field(rt, task, "readable", readable);
    set_field(rt, task, "readableRecord", readable_record);
    set_field(rt, task, "writable", writable);
    set_field(rt, task, "writableRecord", writable_record);
    const controller_class = try node_shared.state_get(
        rt,
        state,
        "TransformStreamDefaultController",
    );
    const controller_prototype = try property(rt, controller_class, "prototype");
    const controller = object.create_object(rt, controller_prototype);
    try set_instance_record(rt, state, "transformControllers", controller, task);
    set_field(rt, task, "controller", controller);
    assert(value_module.is_object(readable));
    assert(value_module.is_object(writable));
}

//
// A transform readable side's pull algorithm: releases a waiting write whose
// transform finished while the readable side was full.
//
pub fn transform_pull(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const waiting = field(rt, task, "writePromise");
    if (waiting != undefined_value) {
        set_field(rt, task, "writePromise", undefined_value);
        promise.fulfill_promise(rt, waiting, undefined_value);
    }
    return undefined_value;
}

//
// A transform readable side's cancel algorithm: errors the writable side with
// the cancel reason.
//
pub fn transform_cancel(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const writable_record = field(rt, task, "writableRecord");
    try writable_error(rt, writable_record, argument(call, 0));
    return undefined_value;
}

//
// A transform writable side's write algorithm: runs the transform for the chunk
// and gives a promise that settles when the transform is done and the readable
// side wants more, or rejects when the transform fails.
//
pub fn transform_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const algorithm = field(rt, task, "transformAlgorithm");
    const controller = field(rt, task, "controller");
    const given = call_value(rt, algorithm, undefined_value, &.{
        argument(call, 0),
        controller,
    }) catch {
        const thrown = promise.take_exception(rt);
        try transform_error(rt, task, thrown);
        return promise_reject(rt, thrown);
    };
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "pendingWrite", made);
    try attach_handlers(rt, given, transform_write_done, transform_write_failed, task);
    assert(value_module.is_object(made));
    return made;
}

//
// Runs when a transform algorithm's promise fulfils: settles the write promise at
// once when the readable side wants more, and holds it for the next pull when
// the readable side is full.
//
pub fn transform_write_done(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const made = field(rt, task, "pendingWrite");
    set_field(rt, task, "pendingWrite", undefined_value);
    const readable_record = field(rt, task, "readableRecord");
    if (!field_is_text(rt, readable_record, "state", "readable")) {
        promise.fulfill_promise(rt, made, undefined_value);
        return undefined_value;
    }
    if (readable_desired_size(rt, readable_record) > 0) {
        promise.fulfill_promise(rt, made, undefined_value);
        return undefined_value;
    }
    const queue = field(rt, readable_record, "queue");
    if (try list_length(rt, queue) == 0) {
        promise.fulfill_promise(rt, made, undefined_value);
        return undefined_value;
    }
    set_field(rt, task, "writePromise", made);
    return undefined_value;
}

//
// Runs when a transform algorithm's promise rejects: errors both sides and
// rejects the write promise with the reason.
//
pub fn transform_write_failed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const made = field(rt, task, "pendingWrite");
    set_field(rt, task, "pendingWrite", undefined_value);
    try transform_error(rt, task, argument(call, 0));
    promise.reject_promise(rt, made, argument(call, 0));
    return undefined_value;
}

//
// Errors both sides of a transform stream with `reason`.
//
pub fn transform_error(rt: *Runtime, task: Value, reason: Value) Thrown!void {
    assert(value_module.is_object(task));
    const readable_record = field(rt, task, "readableRecord");
    try readable_error(rt, readable_record, reason);
    const writable_record = field(rt, task, "writableRecord");
    try writable_error(rt, writable_record, reason);
    const waiting = field(rt, task, "writePromise");
    if (waiting != undefined_value) {
        set_field(rt, task, "writePromise", undefined_value);
        promise.reject_promise(rt, waiting, reason);
    }
}

//
// A transform writable side's close algorithm: runs the flush algorithm and
// closes the readable side when it settles.
//
pub fn transform_close(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const algorithm = field(rt, task, "flushAlgorithm");
    const controller = field(rt, task, "controller");
    const given = call_value(rt, algorithm, undefined_value, &.{controller}) catch {
        const thrown = promise.take_exception(rt);
        try transform_error(rt, task, thrown);
        return promise_reject(rt, thrown);
    };
    const made = promise.create_intrinsic_promise(rt);
    set_field(rt, task, "closePromise", made);
    try attach_handlers(rt, given, transform_flush_done, transform_flush_failed, task);
    assert(value_module.is_object(made));
    return made;
}

//
// Runs when a flush algorithm's promise fulfils: closes the readable side and
// settles the close promise.
//
pub fn transform_flush_done(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const readable_record = field(rt, task, "readableRecord");
    if (field_is_text(rt, readable_record, "state", "readable")) {
        set_field_bool(rt, readable_record, "closeRequested", true);
        const queue = field(rt, readable_record, "queue");
        if (try list_length(rt, queue) == 0) {
            try readable_close(rt, readable_record);
        }
    }
    const made = field(rt, task, "closePromise");
    promise.fulfill_promise(rt, made, undefined_value);
    return undefined_value;
}

//
// Runs when a flush algorithm's promise rejects: errors both sides and rejects
// the close promise with the reason.
//
pub fn transform_flush_failed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    try transform_error(rt, task, argument(call, 0));
    const made = field(rt, task, "closePromise");
    promise.reject_promise(rt, made, argument(call, 0));
    return undefined_value;
}

//
// A transform writable side's abort algorithm: errors the readable side with the
// abort reason.
//
pub fn transform_abort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const readable_record = field(rt, task, "readableRecord");
    try readable_error(rt, readable_record, argument(call, 0));
    return undefined_value;
}

//
// The default transform algorithm: enqueues the chunk on the readable side
// unchanged, as a transformer with no transform method does.
//
pub fn transform_identity(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const readable_record = field(rt, task, "readableRecord");
    assert(value_module.is_object(readable_record));
    try readable_enqueue(rt, readable_record, argument(call, 0));
    return undefined_value;
}

//
// The TransformStream constructor: reads the transformer and the two strategies,
// wires the readable and writable sides and runs the transformer's start.
//
pub fn transform_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "TransformStream");
    const transformer = try dictionary_argument(rt, argument(call, 0), "transformer");
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    const transform_method = try dictionary_function(rt, transformer, "transform");
    if (transform_method == undefined_value) {
        const identity = make_closure(rt, transform_identity, "", 2, task);
        set_field(rt, task, "transformAlgorithm", identity);
    } else {
        const extract_task = make_record(rt);
        set_field(rt, extract_task, "dict", transformer);
        set_field(rt, extract_task, "method", transform_method);
        const transform = make_closure(rt, call_extracted, "", 1, extract_task);
        set_field(rt, task, "transformAlgorithm", transform);
    }
    const flush = try extract_algorithm(rt, transformer, "flush", call_extracted);
    set_field(rt, task, "flushAlgorithm", flush);
    try make_transform_sides(rt, state, task, argument(call, 2), argument(call, 1));
    const class = try node_shared.state_get(rt, state, "TransformStream");
    const fallback = try property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const instance = object.create_object(rt, prototype);
    try set_instance_record(rt, state, "transforms", instance, task);
    set_field(rt, task, "stream", instance);
    const start = try extract_algorithm(rt, transformer, "start", call_extracted);
    const controller = field(rt, task, "controller");
    const given = try call_value(rt, start, undefined_value, &.{controller});
    try attach_handlers(rt, given, transform_start_done, transform_start_failed, task);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Runs when a transformer's start promise fulfils: the sides are already live,
// so there is no work to do.
//
pub fn transform_start_done(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const task = held_of(call);
    assert(value_module.is_object(task));
    return undefined_value;
}

//
// Runs when a transformer's start promise rejects: errors both sides.
//
pub fn transform_start_failed(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    try transform_error(rt, task, argument(call, 0));
    return undefined_value;
}

//
// Returns the transform record of the transform stream `this` is, or throws
// ERR_INVALID_THIS naming `type_name`.
//
pub fn transform_this(rt: *Runtime, call: *const NativeCall, type_name: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    const task = try instance_record(rt, state, "transforms", call.this, type_name);
    assert(value_module.is_object(task));
    return task;
}

//
// TransformStream.prototype.readable: the readable side.
//
pub fn transform_get_readable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = try transform_this(rt, call, "TransformStream");
    const readable = field(rt, task, "readable");
    assert(value_module.is_object(readable));
    return readable;
}

//
// TransformStream.prototype.writable: the writable side.
//
pub fn transform_get_writable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = try transform_this(rt, call, "TransformStream");
    const writable = field(rt, task, "writable");
    assert(value_module.is_object(writable));
    return writable;
}

//
// Returns the transform record of the transform controller `this` is, or throws
// ERR_INVALID_THIS.
//
pub fn transform_controller_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const task = try instance_record(
        rt,
        state,
        "transformControllers",
        call.this,
        "TransformStreamDefaultController",
    );
    assert(value_module.is_object(task));
    return task;
}

//
// TransformStreamDefaultController.prototype.desiredSize: the readable side's
// desired size, or null when it is errored.
//
pub fn transform_controller_desired_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = try transform_controller_this(rt, call);
    const readable_record = field(rt, task, "readableRecord");
    assert(value_module.is_object(readable_record));
    if (field_is_text(rt, readable_record, "state", "errored")) {
        return null_value;
    }
    return value_module.from_number(readable_desired_size(rt, readable_record));
}

//
// TransformStreamDefaultController.prototype.enqueue(chunk): queues the chunk on
// the readable side.
//
pub fn transform_controller_enqueue(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = try transform_controller_this(rt, call);
    const readable_record = field(rt, task, "readableRecord");
    assert(value_module.is_object(readable_record));
    try readable_enqueue(rt, readable_record, argument(call, 0));
    return undefined_value;
}

//
// TransformStreamDefaultController.prototype.error(reason): errors both sides.
//
pub fn transform_controller_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = try transform_controller_this(rt, call);
    assert(value_module.is_object(task));
    try transform_error(rt, task, argument(call, 0));
    return undefined_value;
}

//
// TransformStreamDefaultController.prototype.terminate(): closes the readable
// side and errors the writable side, as ending the transform early does.
//
pub fn transform_controller_terminate(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = try transform_controller_this(rt, call);
    assert(value_module.is_object(task));
    const readable_record = field(rt, task, "readableRecord");
    if (field_is_text(rt, readable_record, "state", "readable")) {
        set_field_bool(rt, readable_record, "closeRequested", true);
        const queue = field(rt, readable_record, "queue");
        if (try list_length(rt, queue) == 0) {
            try readable_close(rt, readable_record);
        }
    }
    const made = try make_type_error(rt, "TransformStream terminated");
    const writable_record = field(rt, task, "writableRecord");
    try writable_error(rt, writable_record, made);
    return undefined_value;
}

//
// The queuing strategy constructors: read the required highWaterMark from the
// init dictionary and keep it on the instance.
//
pub fn strategy_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name_value = try property(rt, call.callee, "name");
    const name = try conversions.to_string(rt, name_value);
    var class_name: []const u8 = "CountQueuingStrategy";
    if (string.equals_latin1(rt, name, "ByteLengthQueuingStrategy")) {
        class_name = "ByteLengthQueuingStrategy";
    }
    try node_shared.require_new(rt, call, class_name);
    const init = argument(call, 0);
    if (!value_module.is_object(init)) {
        return throw_type_error(rt, "The \"init\" argument must be of type object.");
    }
    const given = try property(rt, init, "highWaterMark");
    if (given == undefined_value) {
        return throw_type_error(rt, "init.highWaterMark is required");
    }
    const mark = try conversions.to_number(rt, given);
    if (std.math.isNan(mark) or mark < 0) {
        return throw_range_error(rt, "The property 'init.highWaterMark' is invalid.");
    }
    const class = try node_shared.state_get(rt, state, class_name);
    const fallback = try property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const instance = object.create_object(rt, prototype);
    const record = make_record(rt);
    set_field_number(rt, record, "highWaterMark", mark);
    try set_instance_record(rt, state, "strategies", instance, record);
    node_shared.define_data(
        rt,
        instance,
        "highWaterMark",
        value_module.from_number(mark),
        attribute.default_data,
    );
    assert(value_module.is_object(instance));
    return instance;
}

//
// A queuing strategy's highWaterMark getter: the mark the constructor was given.
// The own property the constructor defines shadows it, as node's does.
//
pub fn strategy_get_high_water_mark(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try instance_record(rt, state, "strategies", call.this, "QueuingStrategy");
    const mark = field_number(rt, record, "highWaterMark");
    assert(mark >= 0);
    return value_module.from_number(mark);
}

//
// ByteLengthQueuingStrategy.prototype.size: a function giving a chunk's byte
// length.
//
pub fn byte_length_strategy_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try instance_record(rt, state, "strategies", call.this, "ByteLengthQueuingStrategy");
    const task = make_record(rt);
    const made = make_closure(rt, byte_length_size, "size", 1, task);
    assert(is_function(made));
    return made;
}

//
// The size function of a byte length strategy: the chunk's byteLength.
//
pub fn byte_length_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = held_of(call);
    const chunk = argument(call, 0);
    assert(value_module.is_object(chunk));
    return property(rt, chunk, "byteLength");
}

//
// CountQueuingStrategy.prototype.size: a function giving one for every chunk.
//
pub fn count_strategy_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try instance_record(rt, state, "strategies", call.this, "CountQueuingStrategy");
    const task = make_record(rt);
    const made = make_closure(rt, default_size_algorithm, "size", 1, task);
    assert(is_function(made));
    return made;
}

//
// The TextEncoderStream constructor: a transform stream encoding string chunks to
// UTF-8 bytes, holding a trailing high surrogate for the next chunk.
//
pub fn text_encoder_stream_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "TextEncoderStream");
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    const encoder_class = try node_shared.state_get(rt, state, "TextEncoder");
    const encoder = try function.construct(rt, encoder_class, &.{}, encoder_class);
    set_field(rt, task, "encoder", encoder);
    set_field(rt, task, "pending", node_shared.text_value(rt, ""));
    const transform = make_closure(rt, text_encoder_transform, "", 2, task);
    set_field(rt, task, "transformAlgorithm", transform);
    const flush = make_closure(rt, text_encoder_flush, "", 1, task);
    set_field(rt, task, "flushAlgorithm", flush);
    try make_transform_sides(rt, state, task, undefined_value, undefined_value);
    const class = try node_shared.state_get(rt, state, "TextEncoderStream");
    const fallback = try property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const instance = object.create_object(rt, prototype);
    try set_instance_record(rt, state, "transforms", instance, task);
    set_field(rt, task, "stream", instance);
    assert(value_module.is_object(instance));
    return instance;
}

//
// A text encoder stream's transform: encodes the string chunk, holding back a
// trailing high surrogate until the next chunk or the flush.
//
pub fn text_encoder_transform(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const chunk = argument(call, 0);
    if (!value_module.is_string(chunk)) {
        return throw_type_error(rt, "The \"chunk\" argument must be of type string");
    }
    const pending = field(rt, task, "pending");
    const joined = try operators.add(rt, pending, chunk);
    const units = string.units_of(rt, joined);
    const count = string.units_length(units);
    var held = node_shared.text_value(rt, "");
    var encode_value = joined;
    if (count > 0) {
        const last = string.unit_at(units, count - 1);
        if (last >= 0xd800 and last <= 0xdbff) {
            held = try call_method(rt, joined, "slice", &.{
                value_module.from_number(@floatFromInt(count - 1)),
            });
            encode_value = try call_method(rt, joined, "slice", &.{
                value_module.from_number(0),
                value_module.from_number(@floatFromInt(count - 1)),
            });
        }
    }
    set_field(rt, task, "pending", held);
    const encoder = field(rt, task, "encoder");
    const encoded = try call_method(rt, encoder, "encode", &.{encode_value});
    const length = try byte_length_of(rt, encoded);
    if (length > 0) {
        const readable_record = field(rt, task, "readableRecord");
        try readable_enqueue(rt, readable_record, encoded);
    }
    return undefined_value;
}

//
// A text encoder stream's flush: encodes any held surrogate as the replacement
// character.
//
pub fn text_encoder_flush(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const pending = field(rt, task, "pending");
    const encoder = field(rt, task, "encoder");
    const encoded = try call_method(rt, encoder, "encode", &.{pending});
    const length = try byte_length_of(rt, encoded);
    if (length > 0) {
        const readable_record = field(rt, task, "readableRecord");
        try readable_enqueue(rt, readable_record, encoded);
    }
    return undefined_value;
}

//
// TextEncoderStream.prototype.encoding: "utf-8".
//
pub fn text_encoder_get_encoding(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try transform_this(rt, call, "TextEncoderStream");
    assert(value_module.is_object(call.this));
    return node_shared.text_value(rt, "utf-8");
}

//
// The TextDecoderStream constructor: a transform stream decoding byte chunks to
// strings with a TextDecoder for the label and options given.
//
pub fn text_decoder_stream_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "TextDecoderStream");
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    const decoder_class = try node_shared.state_get(rt, state, "TextDecoder");
    const decoder = try function.construct(
        rt,
        decoder_class,
        &.{ argument(call, 0), argument(call, 1) },
        decoder_class,
    );
    set_field(rt, task, "decoder", decoder);
    const transform = make_closure(rt, text_decoder_transform, "", 2, task);
    set_field(rt, task, "transformAlgorithm", transform);
    const flush = make_closure(rt, text_decoder_flush, "", 1, task);
    set_field(rt, task, "flushAlgorithm", flush);
    try make_transform_sides(rt, state, task, undefined_value, undefined_value);
    const class = try node_shared.state_get(rt, state, "TextDecoderStream");
    const fallback = try property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const instance = object.create_object(rt, prototype);
    try set_instance_record(rt, state, "transforms", instance, task);
    set_field(rt, task, "stream", instance);
    assert(value_module.is_object(instance));
    return instance;
}

//
// A text decoder stream's transform: decodes the byte chunk with streaming, so a
// split multi-byte character is held for the next chunk.
//
pub fn text_decoder_transform(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const chunk = argument(call, 0);
    if (!try is_array_buffer_view(rt, chunk)) {
        if (!try is_array_buffer(rt, chunk)) {
            return throw_type_error(rt, "The \"chunk\" argument must be an ArrayBufferView");
        }
    }
    const decoder = field(rt, task, "decoder");
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "stream", true_value, attribute.default_data);
    const decoded = try call_method(rt, decoder, "decode", &.{ chunk, options });
    if (value_module.is_string(decoded)) {
        const units = string.units_of(rt, decoded);
        if (string.units_length(units) > 0) {
            const readable_record = field(rt, task, "readableRecord");
            try readable_enqueue(rt, readable_record, decoded);
        }
    }
    return undefined_value;
}

//
// A text decoder stream's flush: decodes what the decoder still holds.
//
pub fn text_decoder_flush(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const decoder = field(rt, task, "decoder");
    const decoded = try call_method(rt, decoder, "decode", &.{});
    if (value_module.is_string(decoded)) {
        const units = string.units_of(rt, decoded);
        if (string.units_length(units) > 0) {
            const readable_record = field(rt, task, "readableRecord");
            try readable_enqueue(rt, readable_record, decoded);
        }
    }
    return undefined_value;
}

//
// TextDecoderStream.prototype.encoding: the decoder's encoding name.
//
pub fn text_decoder_get_encoding(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = try transform_this(rt, call, "TextDecoderStream");
    const decoder = field(rt, task, "decoder");
    const encoding = try property(rt, decoder, "encoding");
    assert(value_module.is_string(encoding));
    return encoding;
}

//
// TextDecoderStream.prototype.fatal: whether the decoder throws on invalid
// input.
//
pub fn text_decoder_get_fatal(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = try transform_this(rt, call, "TextDecoderStream");
    const decoder = field(rt, task, "decoder");
    const fatal = try property(rt, decoder, "fatal");
    assert(value_module.is_boolean(fatal));
    return fatal;
}

//
// TextDecoderStream.prototype.ignoreBOM: whether the decoder keeps a byte order
// mark.
//
pub fn text_decoder_get_ignore_bom(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = try transform_this(rt, call, "TextDecoderStream");
    const decoder = field(rt, task, "decoder");
    const given = try property(rt, decoder, "ignoreBOM");
    assert(value_module.is_boolean(given));
    return given;
}

//
// Returns the bytes of a Blob part: a string encoded as UTF-8 with its line
// endings converted when `native_endings` is set, a Blob's bytes, or a copy of a
// buffer or view's bytes. Any other value is converted to a string first, as the
// File API gives.
//
pub fn blob_part_bytes(
    rt: *Runtime,
    state: Value,
    part: Value,
    native_endings: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    const blob_record = try record_of(rt, state, "blobs", part);
    if (blob_record != undefined_value) {
        const bytes = field(rt, blob_record, "bytes");
        return copy_bytes(rt, bytes);
    }
    if (value_module.is_object(part)) {
        if (try is_array_buffer_view(rt, part)) {
            return copy_bytes(rt, part);
        }
        if (try is_array_buffer(rt, part)) {
            return copy_bytes(rt, part);
        }
    }
    var text = try conversions.to_string(rt, part);
    if (native_endings) {
        text = try convert_line_endings(rt, text);
    }
    const encoder_class = try node_shared.state_get(rt, state, "TextEncoder");
    const encoder = try function.construct(rt, encoder_class, &.{}, encoder_class);
    const encoded = try call_method(rt, encoder, "encode", &.{text});
    assert(value_module.is_object(encoded));
    return encoded;
}

//
// Converts the line endings of `text` to the platform's, as a Blob part with
// endings "native" is stored: CRLF and CR become LF, and on Windows LF becomes
// CRLF.
//
pub fn convert_line_endings(rt: *Runtime, text: Value) Thrown!Value {
    assert(value_module.is_string(text));
    const crlf = node_shared.text_value(rt, "\r\n");
    const lf = node_shared.text_value(rt, "\n");
    const cr = node_shared.text_value(rt, "\r");
    var made = try call_method(rt, text, "replaceAll", &.{ crlf, lf });
    made = try call_method(rt, made, "replaceAll", &.{ cr, lf });
    assert(value_module.is_string(made));
    return made;
}

//
// Returns the normalised Blob type of `value`: lowercased when every character is
// printable ASCII, and the empty string otherwise.
//
pub fn normalise_blob_type(rt: *Runtime, value: Value) Thrown!Value {
    if (value == undefined_value) {
        return node_shared.text_value(rt, "");
    }
    const text = try conversions.to_string(rt, value);
    const units = string.units_of(rt, text);
    const count = string.units_length(units);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const unit = string.unit_at(units, index);
        if (unit < 0x20 or unit > 0x7e) {
            return node_shared.text_value(rt, "");
        }
    }
    const lowered = try call_method(rt, text, "toLowerCase", &.{});
    assert(value_module.is_string(lowered));
    return lowered;
}

//
// Reads a Blob options dictionary: its type normalised and whether its endings
// are "native", stored in the record fields type and nativeEndings.
//
pub fn read_blob_options(rt: *Runtime, record: Value, options: Value) Thrown!void {
    assert(value_module.is_object(record));
    const dict = try dictionary_argument(rt, options, "options");
    const type_value = try property(rt, dict, "type");
    const normalised = try normalise_blob_type(rt, type_value);
    set_field(rt, record, "type", normalised);
    const endings = try property(rt, dict, "endings");
    var native = false;
    if (endings != undefined_value) {
        const text = try conversions.to_string(rt, endings);
        if (string.equals_latin1(rt, text, "native")) {
            native = true;
        } else if (!string.equals_latin1(rt, text, "transparent")) {
            return throw_type_error(rt, "The property 'options.endings' is invalid.");
        }
    }
    set_field_bool(rt, record, "nativeEndings", native);
    assert(field(rt, record, "type") == normalised);
}

//
// Gathers the bytes of a Blob parts sequence into one Uint8Array, converting
// line endings in string parts when `native_endings` is set.
//
pub fn gather_blob_parts(
    rt: *Runtime,
    state: Value,
    parts: Value,
    native_endings: bool,
) Thrown!Value {
    const holder = make_record(rt);
    return gather_blob_parts_into(rt, state, parts, native_endings, holder);
}

//
// Gathers the bytes of a Blob parts sequence as gather_blob_parts does, keeping
// each part's bytes in the holder record's parts array, which Blob.stream gives
// as its chunks, as node gives one chunk per part.
//
pub fn gather_blob_parts_into(
    rt: *Runtime,
    state: Value,
    parts: Value,
    native_endings: bool,
    holder: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    set_field(rt, holder, "parts", node_shared.make_array(rt));
    if (parts == undefined_value) {
        return make_uint8_array(rt, 0);
    }
    if (!value_module.is_object(parts)) {
        return throw_type_error(rt, "Value cannot be converted to sequence.");
    }
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    const method = try conversions.get_value_property(rt, parts, iterator_key);
    if (!is_function(method)) {
        return throw_type_error(rt, "Value cannot be converted to sequence.");
    }
    const iterator = try call_value(rt, method, parts, &.{});
    const chunks = node_shared.make_array(rt);
    var total: u64 = 0;
    while (true) {
        const next = try call_method(rt, iterator, "next", &.{});
        const done = try optional_property(rt, next, "done");
        if (conversions.to_boolean(done)) {
            break;
        }
        const part = try optional_property(rt, next, "value");
        const bytes = try blob_part_bytes(rt, state, part, native_endings);
        total += try byte_length_of(rt, bytes);
        _ = try node_shared.array_push(rt, chunks, bytes);
    }
    set_field(rt, holder, "parts", chunks);
    const made = try make_uint8_array(rt, total);
    var offset: u64 = 0;
    const count = try list_length(rt, chunks);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const bytes = try list_at(rt, chunks, index);
        const length = try byte_length_of(rt, bytes);
        var at: u64 = 0;
        while (at < length) : (at += 1) {
            const byte = try list_at(rt, bytes, at);
            try node_shared.array_set(rt, made, offset + at, byte);
        }
        offset += length;
    }
    assert(offset == total);
    return made;
}

//
// Makes a Blob instance with prototype `prototype` holding `bytes` and `type`.
//
pub fn make_blob_instance(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    bytes: Value,
    type_value: Value,
) Thrown!Value {
    const holder = make_record(rt);
    const parts = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, parts, bytes);
    set_field(rt, holder, "parts", parts);
    return make_blob_instance_parts(rt, state, prototype, bytes, type_value, holder);
}

//
// Makes a Blob instance as make_blob_instance does, keeping the holder record's
// parts array as the chunks its stream gives.
//
pub fn make_blob_instance_parts(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    bytes: Value,
    type_value: Value,
    holder: Value,
) Thrown!Value {
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(bytes));
    const instance = object.create_object(rt, prototype);
    const record = make_record(rt);
    set_field(rt, record, "bytes", bytes);
    set_field(rt, record, "parts", field(rt, holder, "parts"));
    set_field(rt, record, "type", type_value);
    try set_instance_record(rt, state, "blobs", instance, record);
    assert(value_module.is_object(instance));
    return instance;
}

//
// The Blob constructor: gathers the parts into bytes with the options' type and
// endings.
//
pub fn blob_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "Blob");
    const record = make_record(rt);
    try read_blob_options(rt, record, argument(call, 1));
    const native = field_bool(rt, record, "nativeEndings");
    const holder = make_record(rt);
    const bytes = try gather_blob_parts_into(rt, state, argument(call, 0), native, holder);
    const class = try node_shared.state_get(rt, state, "Blob");
    const fallback = try property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = try make_blob_instance_parts(
        rt,
        state,
        prototype,
        bytes,
        field(rt, record, "type"),
        holder,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// The File constructor: a Blob with a name and a last modified time.
//
pub fn file_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "File");
    if (call.arguments.len < 2) {
        return throw_type_error(
            rt,
            "The \"fileBits\" and \"fileName\" arguments must be specified",
        );
    }
    const record = make_record(rt);
    try read_blob_options(rt, record, argument(call, 2));
    const native = field_bool(rt, record, "nativeEndings");
    const holder = make_record(rt);
    const bytes = try gather_blob_parts_into(rt, state, argument(call, 0), native, holder);
    const name = try conversions.to_string(rt, argument(call, 1));
    const options = try dictionary_argument(rt, argument(call, 2), "options");
    const given = try property(rt, options, "lastModified");
    var modified: f64 = 0;
    if (given == undefined_value) {
        const date_class = runtime_state.intrinsic(rt, .date_constructor);
        const now = try call_method(rt, date_class, "now", &.{});
        modified = try conversions.to_number(rt, now);
    } else {
        modified = try conversions.to_number(rt, given);
    }
    const class = try node_shared.state_get(rt, state, "File");
    const fallback = try property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = try make_blob_instance_parts(
        rt,
        state,
        prototype,
        bytes,
        field(rt, record, "type"),
        holder,
    );
    const blob_record = try instance_record(rt, state, "blobs", made, "Blob");
    set_field(rt, blob_record, "name", name);
    set_field_number(rt, blob_record, "lastModified", modified);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the record of the Blob `this` is, or throws ERR_INVALID_THIS.
//
pub fn blob_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try instance_record(rt, state, "blobs", call.this, "Blob");
    assert(value_module.is_object(record));
    return record;
}

//
// Blob.prototype.type: the normalised type.
//
pub fn blob_get_type(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try blob_this(rt, call);
    const type_value = field(rt, record, "type");
    assert(value_module.is_string(type_value));
    return type_value;
}

//
// Blob.prototype.size: the byte length.
//
pub fn blob_get_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try blob_this(rt, call);
    const bytes = field(rt, record, "bytes");
    const length = try byte_length_of(rt, bytes);
    assert(length <= 0xffff_ffff);
    return value_module.from_number(@floatFromInt(length));
}

//
// Blob.prototype.slice(start, end, contentType): a new Blob over the byte range
// the relative indexes name, with the content type given.
//
pub fn blob_slice(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try blob_this(rt, call);
    const bytes = field(rt, record, "bytes");
    const size: f64 = @floatFromInt(try byte_length_of(rt, bytes));
    var start: f64 = 0;
    if (argument(call, 0) != undefined_value) {
        start = try conversions.to_number(rt, argument(call, 0));
        if (std.math.isNan(start)) {
            start = 0;
        }
    }
    var end: f64 = size;
    if (argument(call, 1) != undefined_value) {
        end = try conversions.to_number(rt, argument(call, 1));
        if (std.math.isNan(end)) {
            end = 0;
        }
    }
    var from: f64 = start;
    if (start < 0) {
        from = @max(size + start, 0);
    } else {
        from = @min(start, size);
    }
    var to: f64 = end;
    if (end < 0) {
        to = @max(size + end, 0);
    } else {
        to = @min(end, size);
    }
    var length: f64 = to - from;
    if (length < 0) {
        length = 0;
    }
    const sliced = try slice_bytes(rt, bytes, @intFromFloat(from), @intFromFloat(length));
    const type_value = try normalise_blob_type(rt, argument(call, 2));
    const class = try node_shared.state_get(rt, state, "Blob");
    const prototype = try property(rt, class, "prototype");
    const made = try make_blob_instance(rt, state, prototype, sliced, type_value);
    assert(value_module.is_object(made));
    return made;
}

//
// Blob.prototype.arrayBuffer(): a promise for a copy of the bytes as an
// ArrayBuffer.
//
pub fn blob_array_buffer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = instance_record(rt, state, "blobs", call.this, "Blob") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const bytes = field(rt, record, "bytes");
    const copied = try copy_bytes(rt, bytes);
    const buffer = try property(rt, copied, "buffer");
    assert(value_module.is_object(buffer));
    return promise_resolve(rt, buffer);
}

//
// Blob.prototype.bytes(): a promise for a copy of the bytes as a Uint8Array.
//
pub fn blob_bytes_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = instance_record(rt, state, "blobs", call.this, "Blob") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const bytes = field(rt, record, "bytes");
    const copied = try copy_bytes(rt, bytes);
    assert(value_module.is_object(copied));
    return promise_resolve(rt, copied);
}

//
// Blob.prototype.text(): a promise for the bytes decoded as UTF-8.
//
pub fn blob_text_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = instance_record(rt, state, "blobs", call.this, "Blob") catch {
        const thrown = promise.take_exception(rt);
        return promise_reject(rt, thrown);
    };
    const bytes = field(rt, record, "bytes");
    const decoder_class = try node_shared.state_get(rt, state, "TextDecoder");
    const decoder = try function.construct(rt, decoder_class, &.{}, decoder_class);
    const decoded = try call_method(rt, decoder, "decode", &.{bytes});
    assert(value_module.is_string(decoded));
    return promise_resolve(rt, decoded);
}

//
// Blob.prototype.stream(): a readable stream giving the bytes as one chunk.
//
pub fn blob_stream_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try blob_this(rt, call);
    const bytes = field(rt, record, "bytes");
    const class = try node_shared.state_get(rt, state, "ReadableStream");
    const prototype = try property(rt, class, "prototype");
    const instance = try make_readable_instance(rt, state, prototype, "default");
    const stream_record = try instance_record(rt, state, "readables", instance, "ReadableStream");
    const task = make_record(rt);
    set_field(rt, task, "bytes", bytes);
    set_field(rt, task, "parts", field(rt, record, "parts"));
    const pull = make_closure(rt, blob_stream_pull, "", 1, task);
    set_field(rt, stream_record, "pullAlgorithm", pull);
    const cancel = make_closure(rt, noop_algorithm, "", 1, task);
    set_field(rt, stream_record, "cancelAlgorithm", cancel);
    const size = make_closure(rt, default_size_algorithm, "", 1, task);
    set_field(rt, stream_record, "sizeAlgorithm", size);
    set_field_bool(rt, stream_record, "started", true);
    assert(value_module.is_object(instance));
    return instance;
}

//
// A blob stream's pull algorithm: enqueues the bytes once and closes the stream.
//
pub fn blob_stream_pull(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "sent")) {
        return undefined_value;
    }
    set_field_bool(rt, task, "sent", true);
    const controller = argument(call, 0);
    const parts = field(rt, task, "parts");
    const count = try list_length(rt, parts);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const part = try list_at(rt, parts, index);
        const copied = try copy_bytes(rt, part);
        _ = try call_method(rt, controller, "enqueue", &.{copied});
    }
    _ = try call_method(rt, controller, "close", &.{});
    return undefined_value;
}

//
// An algorithm that does nothing, for the cancel and start steps a stream does
// not need.
//
pub fn noop_algorithm(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = held_of(call);
    assert(value_module.is_object(call.callee));
    return undefined_value;
}

//
// Blob.prototype.textStream(): a readable stream giving the bytes decoded as
// UTF-8 text.
//
pub fn blob_text_stream_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try blob_this(rt, call);
    const stream = try blob_stream_method(rt, call);
    const decoder_class = try node_shared.state_get(rt, state, "TextDecoderStream");
    const decoder = try function.construct(rt, decoder_class, &.{}, decoder_class);
    const made = try call_method(rt, stream, "pipeThrough", &.{decoder});
    assert(value_module.is_object(made));
    return made;
}

//
// File.prototype.name: the file name.
//
pub fn file_get_name(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try instance_record(rt, state, "blobs", call.this, "File");
    const name = field(rt, record, "name");
    if (name == undefined_value) {
        return throw_invalid_this(rt, state, "File");
    }
    assert(value_module.is_string(name));
    return name;
}

//
// File.prototype.lastModified: the last modified time in milliseconds.
//
pub fn file_get_last_modified(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try instance_record(rt, state, "blobs", call.this, "File");
    if (field(rt, record, "name") == undefined_value) {
        return throw_invalid_this(rt, state, "File");
    }
    const modified = field_number(rt, record, "lastModified");
    assert(!std.math.isNan(modified));
    return value_module.from_number(modified);
}

//
// URL.createObjectURL(obj) as this module gives it for node:url: registers the
// Blob under a fresh blob: URL and gives the URL. A value that is not a Blob is
// refused as node refuses it.
//
pub fn create_object_url(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    const record = try record_of(rt, state, "blobs", given);
    if (record == undefined_value) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "obj");
        const expected = node_shared.text_value(rt, "Blob");
        return node_shared.throw_node_error(rt, constructor, &.{ name, expected, given });
    }
    const count = field_number(rt, state, "objectUrlCount");
    set_field_number(rt, state, "objectUrlCount", count + 1);
    var buffer: [64]u8 = undefined;
    const text = std.fmt.bufPrint(
        &buffer,
        "blob:nodedata:jsn-{d}",
        .{@as(u64, @intFromFloat(count + 1))},
    ) catch unreachable;
    const url = node_shared.text_value(rt, text);
    const registry = try node_shared.state_get(rt, state, "objectUrls");
    _ = try node_shared.call_map(rt, registry, "set", &.{ url, given });
    assert(value_module.is_string(url));
    return url;
}

//
// URL.revokeObjectURL(url) as this module gives it for node:url: drops the Blob
// registered under the URL.
//
pub fn revoke_object_url(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const text = try conversions.to_string(rt, argument(call, 0));
    const registry = try node_shared.state_get(rt, state, "objectUrls");
    _ = try node_shared.call_map(rt, registry, "delete", &.{text});
    assert(value_module.is_string(text));
    return undefined_value;
}

//
// buffer.resolveObjectURL(id): the Blob registered under the object URL, or
// undefined when none is.
//
pub fn resolve_object_url(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const text = try conversions.to_string(rt, argument(call, 0));
    const registry = try node_shared.state_get(rt, state, "objectUrls");
    const given = try node_shared.call_map(rt, registry, "get", &.{text});
    assert(value_module.is_string(text));
    if (given == undefined_value) {
        return undefined_value;
    }
    const record = try record_of(rt, state, "blobs", given);
    const bytes = try copy_bytes(rt, field(rt, record, "bytes"));
    const class = try node_shared.state_get(rt, state, "Blob");
    const prototype = try property(rt, class, "prototype");
    return make_blob_instance(rt, state, prototype, bytes, field(rt, record, "type"));
}


//
// The CompressionStream constructor: a transform stream compressing byte
// chunks in the format named, "gzip", "deflate", "deflate-raw" or
// "brotli", as node gives. The input gathers and the output comes when
// the writable side closes.
//
pub fn compression_stream_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compression_constructor(rt, call, "CompressionStream", true);
}

//
// The DecompressionStream constructor: a transform stream decompressing
// byte chunks in the format named.
//
pub fn decompression_stream_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compression_constructor(rt, call, "DecompressionStream", false);
}

//
// Makes a compression or decompression stream instance for the format
// argument, refusing a format node does not give with its
// ERR_INVALID_ARG_VALUE message.
//
pub fn compression_constructor(
    rt: *Runtime,
    call: *const NativeCall,
    class_name: []const u8,
    compressing: bool,
) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, class_name);
    const format = try read_compression_format(rt, state, class_name, argument(call, 0));
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "format", node_shared.text_value(rt, format));
    set_field_bool(rt, task, "compressing", compressing);
    set_field(rt, task, "chunks", node_shared.make_array(rt));
    const transform = make_closure(rt, compression_transform, "", 2, task);
    set_field(rt, task, "transformAlgorithm", transform);
    const flush = make_closure(rt, compression_flush, "", 1, task);
    set_field(rt, task, "flushAlgorithm", flush);
    try make_transform_sides(rt, state, task, undefined_value, undefined_value);
    const class = try node_shared.state_get(rt, state, class_name);
    const fallback = try property(rt, class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const instance = object.create_object(rt, prototype);
    try set_instance_record(rt, state, "transforms", instance, task);
    set_field(rt, task, "stream", instance);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Returns the compression format a constructor argument names, as one
// of the module's constants, or throws node's error for another value.
//
pub fn read_compression_format(
    rt: *Runtime,
    state: Value,
    class_name: []const u8,
    given: Value,
) Thrown![]const u8 {
    assert(class_name.len > 0);
    assert(value_module.is_object(state));
    const formats = [_][]const u8{ "gzip", "deflate", "deflate-raw", "brotli" };
    if (value_module.is_string(given)) {
        for (formats) |format| {
            if (string.equals_latin1(rt, given, format)) {
                return format;
            }
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Failed to construct '");
    errors.append_text(rt, &message, class_name);
    errors.append_text(rt, &message, "': 1st argument '");
    if (value_module.is_string(given)) {
        errors.append_string(rt, &message, given);
    } else if (given == undefined_value) {
        errors.append_text(rt, &message, "undefined");
    } else {
        errors.append_value(rt, &message, given);
    }
    errors.append_text(
        rt,
        &message,
        "' is not a valid enum value of type CompressionFormat.",
    );
    const words = string.string_from_wtf8(rt, message.items);
    const made = try make_coded_type_error(rt, "ERR_INVALID_ARG_VALUE", words);
    return runtime_state.throw_value(rt, made);
}

//
// Makes a TypeError with the given code and message value.
//
pub fn make_coded_type_error(rt: *Runtime, code: []const u8, words: Value) Thrown!Value {
    assert(code.len > 0);
    const constructor = try node_shared.read_global(rt, "TypeError");
    const made = try function.construct(rt, constructor, &.{words}, constructor);
    try node_shared.set_property(rt, made, "code", node_shared.text_value(rt, code));
    assert(value_module.is_object(made));
    return made;
}

//
// A compression stream's transform: gathers the byte chunk, refusing a
// chunk that is not a BufferSource with node's TypeError.
//
pub fn compression_transform(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const chunk = argument(call, 0);
    if (!try is_array_buffer_view(rt, chunk)) {
        if (!try is_array_buffer(rt, chunk)) {
            return throw_type_error(rt, "The \"chunk\" argument must be an ArrayBufferView");
        }
    }
    const held = try copy_bytes(rt, chunk);
    const chunks = field(rt, task, "chunks");
    _ = try node_shared.array_push(rt, chunks, held);
    assert(value_module.is_object(task));
    return undefined_value;
}

//
// A compression stream's flush: runs the format over the gathered
// input and enqueues the output, or throws the error a corrupt input
// gives, which errors both sides.
//
pub fn compression_flush(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    assert(value_module.is_object(task));
    const chunks = field(rt, task, "chunks");
    const count = try list_length(rt, chunks);
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(runtime_state.system_allocator(rt));
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const chunk = try list_at(rt, chunks, index);
        const length = try byte_length_of(rt, chunk);
        var at: u64 = 0;
        while (at < length) : (at += 1) {
            const byte = try list_at(rt, chunk, at);
            const number = try conversions.to_length(rt, byte);
            joined.append(runtime_state.system_allocator(rt), @intFromFloat(number)) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        }
    }
    const format = field(rt, task, "format");
    const compressing = field_bool(rt, task, "compressing");
    const allocator = runtime_state.system_allocator(rt);
    const result = run_compression(allocator, rt, format, compressing, joined.items) catch {
        return throw_type_error(rt, "The compressed data is corrupt");
    };
    defer allocator.free(result);
    if (result.len > 0) {
        const made = try make_uint8_array(rt, result.len);
        for (result, 0..) |byte, at| {
            try node_shared.array_set(rt, made, at, value_module.from_number(@floatFromInt(byte)));
        }
        const readable_record = field(rt, task, "readableRecord");
        try readable_enqueue(rt, readable_record, made);
    }
    assert(value_module.is_object(task));
    return undefined_value;
}

//
// Runs one compression format over `data` in the direction given.
//
pub fn run_compression(
    allocator: std.mem.Allocator,
    rt: *Runtime,
    format: Value,
    compressing: bool,
    data: []const u8,
) ![]u8 {
    assert(value_module.is_string(format));
    if (string.equals_latin1(rt, format, "brotli")) {
        if (compressing) {
            return brotli_core.compress_stored(allocator, data);
        }
        return brotli_core.decompress(allocator, data, null);
    }
    var wrapper = zlib_core.Wrapper.zlib;
    if (string.equals_latin1(rt, format, "gzip")) {
        wrapper = .gzip;
    }
    if (string.equals_latin1(rt, format, "deflate-raw")) {
        wrapper = .raw;
    }
    if (compressing) {
        return zlib_core.deflate(allocator, data, wrapper, .{});
    }
    return zlib_core.inflate(allocator, data, wrapper, &.{}, null);
}

//
// Makes one WebIDL class: its prototype on Object.prototype with the methods and
// accessors the caller defines, its Symbol.toStringTag, and the constructor kept
// in the shared state under its name.
//
pub fn make_web_class(
    rt: *Runtime,
    state: Value,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
) Thrown!Value {
    assert(name.len > 0);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(rt, body, name, length, prototype, 0, state);
    node_shared.state_set(rt, state, name, constructor);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// make_web_class for a class whose constructor's code the executable keeps only when something
// names the class (node_shared.create_kept_class). `name` is stored as a label, which names
// nothing; `place` is the caller's @src().
//
pub inline fn make_kept_web_class(
    rt: *Runtime,
    state: Value,
    comptime body: define.NativeBody,
    comptime name: []const u8,
    length: u32,
    comptime place: std.builtin.SourceLocation,
) Thrown!Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_kept_class(rt, body, name, length, prototype, 0, state, place);
    node_shared.state_set(rt, state, runtime_state.label(name), constructor);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Returns the prototype of the class kept in the shared state under `name`.
//
pub fn prototype_of_class(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const class = try node_shared.state_get(rt, state, name);
    const prototype = try property(rt, class, "prototype");
    assert(value_module.is_object(prototype));
    return prototype;
}

//
// Defines every web stream and Blob class in the shared state, in the order the
// globals module gives them, with their methods and accessors in node's order.
//
pub fn create_classes(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    _ = try make_web_class(rt, state, illegal_constructor, "ReadableStreamDefaultController", 0);
    _ = try make_web_class(rt, state, illegal_constructor, "ReadableByteStreamController", 0);
    _ = try make_web_class(rt, state, illegal_constructor, "ReadableStreamBYOBRequest", 0);
    _ = try make_web_class(rt, state, default_reader_constructor, "ReadableStreamDefaultReader", 1);
    _ = try make_web_class(rt, state, byob_reader_constructor, "ReadableStreamBYOBReader", 1);
    _ = try make_web_class(rt, state, readable_constructor, "ReadableStream", 0);
    _ = try make_web_class(rt, state, illegal_constructor, "WritableStreamDefaultController", 0);
    _ = try make_web_class(rt, state, writer_constructor, "WritableStreamDefaultWriter", 1);
    _ = try make_web_class(rt, state, writable_constructor, "WritableStream", 0);
    _ = try make_web_class(rt, state, illegal_constructor, "TransformStreamDefaultController", 0);
    _ = try make_web_class(rt, state, transform_constructor, "TransformStream", 0);
    _ = try make_web_class(rt, state, strategy_constructor, "ByteLengthQueuingStrategy", 1);
    _ = try make_web_class(rt, state, strategy_constructor, "CountQueuingStrategy", 1);
    _ = try make_web_class(rt, state, text_encoder_stream_constructor, "TextEncoderStream", 0);
    _ = try make_web_class(rt, state, text_decoder_stream_constructor, "TextDecoderStream", 0);
    _ = try make_web_class(rt, state, blob_constructor, "Blob", 0);
    // The compression classes' constructors, which bring in zlib, brotli and zstd, are kept
    // only when something names the class (node_shared.create_kept_class).
    _ = try make_kept_web_class(rt, state, compression_stream_constructor, "CompressionStream", 1, @src());
    _ = try make_kept_web_class(rt, state, decompression_stream_constructor, "DecompressionStream", 1, @src());
    try create_file_class(rt, state);
    try define_prototypes(rt, state);
    try define_blob_inspect(rt, state);
}

//
// The [kInspect] methods of node's lib/internal/blob.js and lib/internal/file.js: a Blob
// shows its size and type, a File also its name and lastModified, formatted with the
// options one level deeper, and a depth below zero gives the object itself.
//
pub fn define_blob_inspect(rt: *Runtime, state: Value) Thrown!void {
    const key = @import("symbol.zig").registered_symbol(rt, string.string_from_latin1(rt, "nodejs.util.inspect.custom"));
    const names = [_][]const u8{ "Blob", "File" };
    inline for (names, 0..) |name, position| {
        const class = try node_shared.state_get(rt, state, name);
        const prototype = try property(rt, class, "prototype");
        const body = if (position == 0) blob_inspect else file_inspect;
        const made = define.create_function(rt, body, define.symbol_function_name(rt, key, ""), 2);
        define.slots_of(made)[0] = state;
        object.define_property_with_attributes(rt, prototype, key, made, attribute.writable | attribute.configurable);
    }
    const readable_class = try node_shared.state_get(rt, state, "ReadableStream");
    const readable_prototype = try property(rt, readable_class, "prototype");
    const readable_custom = define.create_function(rt, readable_inspect, define.symbol_function_name(rt, key, ""), 2);
    define.slots_of(readable_custom)[0] = state;
    object.define_property_with_attributes(rt, readable_prototype, key, readable_custom, attribute.writable | attribute.configurable);
}

//
// ReadableStream's [kInspect], through lib/internal/webstreams/util.js's customInspect:
// locked, the state and whether a byte controller (supportsBYOB) feeds it, formatted one
// level deeper; a depth below zero gives customInspect's own this, undefined.
//
pub fn readable_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const depth = argument(call, 0);
    if (value_module.is_number(depth) and value_module.to_number_unchecked(depth) < 0) {
        return undefined_value;
    }
    const record = try instance_record(rt, state, "readables", call.this, "ReadableStream");
    const data = object.create_plain_object(rt);
    try node_shared.set_property(rt, data, "locked", try property(rt, call.this, "locked"));
    try node_shared.set_property(rt, data, "state", field(rt, record, "state"));
    try node_shared.set_property(rt, data, "supportsBYOB", if (field_is_text(rt, record, "kind", "byte")) value_module.true_value else value_module.false_value);
    return format_inspected(rt, argument(call, 1), "ReadableStream ", data);
}

//
// `${name} ${inspect(data, { ...options, depth: options.depth == null ? null :
// options.depth - 1 })}`.
//
fn format_inspected(rt: *Runtime, options: Value, prefix: []const u8, data: Value) Thrown!Value {
    const opts = object.create_plain_object(rt);
    const object_constructor = try node_shared.read_global(rt, "Object");
    _ = try call_method(rt, object_constructor, "assign", &.{ opts, options });
    const given = try property(rt, options, "depth");
    var next_depth = null_value;
    if (given != null_value and given != undefined_value) {
        next_depth = value_module.from_number(try conversions.to_number(rt, given) - 1);
    }
    try node_shared.set_property(rt, opts, "depth", next_depth);
    var text: @import("../inspect.zig").Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try @import("../inspect.zig").inspect_with_options(rt, &text, data, opts);
    return string.concat(rt, string.string_from_latin1(rt, prefix), string.string_from_wtf8(rt, text.items));
}

pub fn blob_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return inspect_blob_like(rt, call, "Blob ", &.{ "size", "type" });
}

pub fn file_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return inspect_blob_like(rt, call, "File ", &.{ "size", "type", "name", "lastModified" });
}

fn inspect_blob_like(rt: *Runtime, call: *const NativeCall, prefix: []const u8, names: []const []const u8) Thrown!Value {
    const depth = argument(call, 0);
    if (value_module.is_number(depth) and value_module.to_number_unchecked(depth) < 0) {
        return call.this;
    }
    const shown = object.create_plain_object(rt);
    for (names) |name| {
        try node_shared.set_property(rt, shown, name, try property(rt, call.this, name));
    }
    return format_inspected(rt, argument(call, 1), prefix, shown);
}

//
// Makes the File class extending Blob, as node's does.
//
pub fn create_file_class(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const blob_class = try node_shared.state_get(rt, state, "Blob");
    const blob_prototype = try property(rt, blob_class, "prototype");
    const prototype = object.create_object(rt, blob_prototype);
    const constructor = node_shared.create_class(
        rt,
        file_constructor,
        "File",
        2,
        prototype,
        blob_class,
        state,
    );
    node_shared.state_set(rt, state, "File", constructor);
    assert(value_module.is_object(constructor));
}

//
// Defines the methods and accessors of every class prototype, enumerable as
// WebIDL defines them, in node's order, each with its Symbol.toStringTag last.
//
pub fn define_prototypes(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    var prototype = try prototype_of_class(rt, state, "ReadableStream");
    node_shared.define_accessor_on(rt, prototype, "locked", readable_get_locked, null, state, true);
    node_shared.define_kept_method(rt, prototype, "cancel", readable_cancel_method, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "getReader", readable_get_reader, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "pipeThrough", readable_pipe_through, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "pipeTo", readable_pipe_to, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "tee", readable_tee, 0, state, true, @src());
    const values = node_shared.define_method_on(rt, prototype, "values", readable_values, 0,
        state,
        true,
    );
    const async_key = runtime_state.well_known_symbol(rt, .async_iterator);
    object.define_property_with_attributes(rt, prototype, async_key, values, 5);
    node_shared.define_tag(rt, prototype, "ReadableStream");
    const readable_class = try node_shared.state_get(rt, state, "ReadableStream");
    _ = node_shared.define_static_method(rt, readable_class, "from", readable_from_static, 1,
        state,
    );

    prototype = try prototype_of_class(rt, state, "ReadableStreamDefaultReader");
    node_shared.define_kept_method(rt, prototype, "read", default_reader_read, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "releaseLock", reader_release_lock, 0, state, true, @src());
    node_shared.define_accessor_on(rt, prototype, "closed", reader_get_closed, null, state, true);
    node_shared.define_kept_method(rt, prototype, "cancel", reader_cancel, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "ReadableStreamDefaultReader");

    prototype = try prototype_of_class(rt, state, "ReadableStreamBYOBReader");
    node_shared.define_kept_method(rt, prototype, "read", byob_reader_read, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "releaseLock", reader_release_lock, 0, state, true, @src());
    node_shared.define_accessor_on(rt, prototype, "closed", reader_get_closed, null, state, true);
    node_shared.define_kept_method(rt, prototype, "cancel", reader_cancel, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "ReadableStreamBYOBReader");

    prototype = try prototype_of_class(rt, state, "ReadableStreamDefaultController");
    node_shared.define_accessor_on(
        rt,
        prototype,
        "desiredSize",
        readable_controller_desired_size,
        null,
        state,
        true,
    );
    node_shared.define_kept_method(rt, prototype, "close", readable_controller_close, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "enqueue", readable_controller_enqueue, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "error", readable_controller_error, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "ReadableStreamDefaultController");

    prototype = try prototype_of_class(rt, state, "ReadableByteStreamController");
    node_shared.define_accessor_on(
        rt,
        prototype,
        "byobRequest",
        byte_controller_byob_request,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "desiredSize",
        readable_controller_desired_size,
        null,
        state,
        true,
    );
    node_shared.define_kept_method(rt, prototype, "close", readable_controller_close, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "enqueue", byte_controller_enqueue, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "error", readable_controller_error, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "ReadableByteStreamController");

    prototype = try prototype_of_class(rt, state, "ReadableStreamBYOBRequest");
    node_shared.define_accessor_on(rt, prototype, "view", byob_request_get_view, null, state, true);
    node_shared.define_kept_method(rt, prototype, "respond", byob_request_respond, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "respondWithNewView", byob_request_respond_with_new_view, 1, state, true, @src());
    node_shared.define_tag(rt, prototype, "ReadableStreamBYOBRequest");

    prototype = try prototype_of_class(rt, state, "WritableStream");
    node_shared.define_accessor_on(rt, prototype, "locked", writable_get_locked, null, state, true);
    node_shared.define_kept_method(rt, prototype, "abort", writable_abort_method, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "close", writable_close_method, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "getWriter", writable_get_writer, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "WritableStream");

    prototype = try prototype_of_class(rt, state, "WritableStreamDefaultWriter");
    node_shared.define_accessor_on(rt, prototype, "closed", writer_get_closed, null, state, true);
    node_shared.define_accessor_on(
        rt,
        prototype,
        "desiredSize",
        writer_get_desired_size,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "ready", writer_get_ready, null, state, true);
    node_shared.define_kept_method(rt, prototype, "abort", writer_abort, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "close", writer_close, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "releaseLock", writer_release_lock, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "write", writer_write, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "WritableStreamDefaultWriter");

    prototype = try prototype_of_class(rt, state, "WritableStreamDefaultController");
    node_shared.define_accessor_on(
        rt,
        prototype,
        "signal",
        writable_controller_get_signal,
        null,
        state,
        true,
    );
    node_shared.define_kept_method(rt, prototype, "error", writable_controller_error, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "WritableStreamDefaultController");

    prototype = try prototype_of_class(rt, state, "TransformStream");
    node_shared.define_accessor_on(rt, prototype, "readable", transform_get_readable, null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "writable", transform_get_writable, null,
        state,
        true,
    );
    node_shared.define_tag(rt, prototype, "TransformStream");

    prototype = try prototype_of_class(rt, state, "TransformStreamDefaultController");
    node_shared.define_accessor_on(
        rt,
        prototype,
        "desiredSize",
        transform_controller_desired_size,
        null,
        state,
        true,
    );
    node_shared.define_kept_method(rt, prototype, "enqueue", transform_controller_enqueue, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "error", transform_controller_error, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "terminate", transform_controller_terminate, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "TransformStreamDefaultController");

    prototype = try prototype_of_class(rt, state, "ByteLengthQueuingStrategy");
    node_shared.define_accessor_on(
        rt,
        prototype,
        "highWaterMark",
        strategy_get_high_water_mark,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "size", byte_length_strategy_size, null,
        state,
        true,
    );
    node_shared.define_tag(rt, prototype, "ByteLengthQueuingStrategy");

    prototype = try prototype_of_class(rt, state, "CountQueuingStrategy");
    node_shared.define_accessor_on(
        rt,
        prototype,
        "highWaterMark",
        strategy_get_high_water_mark,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "size", count_strategy_size, null, state, true);
    node_shared.define_tag(rt, prototype, "CountQueuingStrategy");

    prototype = try prototype_of_class(rt, state, "TextEncoderStream");
    node_shared.define_accessor_on(rt, prototype, "encoding", text_encoder_get_encoding, null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "readable", transform_get_readable, null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "writable", transform_get_writable, null,
        state,
        true,
    );

    prototype = try prototype_of_class(rt, state, "TextDecoderStream");
    node_shared.define_accessor_on(rt, prototype, "encoding", text_decoder_get_encoding, null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "fatal", text_decoder_get_fatal, null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        prototype,
        "ignoreBOM",
        text_decoder_get_ignore_bom,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "readable", transform_get_readable, null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "writable", transform_get_writable, null,
        state,
        true,
    );

    prototype = try prototype_of_class(rt, state, "Blob");
    node_shared.define_accessor_on(rt, prototype, "type", blob_get_type, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "size", blob_get_size, null, state, true);
    node_shared.define_kept_method(rt, prototype, "slice", blob_slice, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "arrayBuffer", blob_array_buffer, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "text", blob_text_method, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "bytes", blob_bytes_method, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "stream", blob_stream_method, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "textStream", blob_text_stream_method, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "Blob");

    prototype = try prototype_of_class(rt, state, runtime_state.label("CompressionStream"));
    node_shared.define_accessor_on(rt, prototype, "readable", transform_get_readable, null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "writable", transform_get_writable, null,
        state,
        true,
    );
    node_shared.define_tag(rt, prototype, runtime_state.label("CompressionStream"));

    prototype = try prototype_of_class(rt, state, runtime_state.label("DecompressionStream"));
    node_shared.define_accessor_on(rt, prototype, "readable", transform_get_readable, null,
        state,
        true,
    );
    node_shared.define_accessor_on(rt, prototype, "writable", transform_get_writable, null,
        state,
        true,
    );
    node_shared.define_tag(rt, prototype, runtime_state.label("DecompressionStream"));

    prototype = try prototype_of_class(rt, state, "File");
    node_shared.define_accessor_on(rt, prototype, "name", file_get_name, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "lastModified", file_get_last_modified, null,
        state,
        true,
    );
    node_shared.define_tag(rt, prototype, "File");
    assert(value_module.is_object(prototype));
}

//
// The names of the classes this module defines, in the order the globals module
// exports them.
//
pub const class_names = [_][]const u8{
    "ReadableStream",
    "ReadableStreamDefaultReader",
    "ReadableStreamBYOBReader",
    "ReadableStreamBYOBRequest",
    "ReadableByteStreamController",
    "ReadableStreamDefaultController",
    "WritableStream",
    "WritableStreamDefaultWriter",
    "WritableStreamDefaultController",
    "TransformStream",
    "TransformStreamDefaultController",
    "ByteLengthQueuingStrategy",
    "CountQueuingStrategy",
    "TextEncoderStream",
    "TextDecoderStream",
    "Blob",
    "File",
    // Labels, which name nothing, so the compression classes' constructors are kept only when
    // something else names them (make_kept_web_class).
    runtime_state.label("CompressionStream"),
    runtime_state.label("DecompressionStream"),
};

//
// Defines the web stream and Blob globals, writable, not enumerable and
// configurable, as node gives them, and fills the internal module's exports. The
// dependencies are node:internal/errors, node:internal/encoding and
// node:internal/globals/abort, in that order.
//
pub fn evaluate_web_stream_globals(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const map_names = [_][]const u8{
        "readables",
        "writables",
        "readers",
        "writers",
        "controllers",
        "byobRequests",
        "transforms",
        "transformControllers",
        "strategies",
        "blobs",
    };
    for (map_names) |name| {
        node_shared.state_set(rt, state, name, try node_shared.make_weak_map(rt));
    }
    const error_names = [_][]const u8{ "ERR_INVALID_THIS", "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE" };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, constructor);
    }
    const encoder = try node_modules.dependency_export(rt, index, 1, "TextEncoder");
    node_shared.state_set(rt, state, "TextEncoder", encoder);
    const decoder = try node_modules.dependency_export(rt, index, 1, "TextDecoder");
    node_shared.state_set(rt, state, "TextDecoder", decoder);
    const abort_controller = try node_modules.dependency_export(rt, index, 2, "AbortController");
    node_shared.state_set(rt, state, "AbortController", abort_controller);
    node_shared.state_set(rt, state, "objectUrls", try node_shared.make_map(rt));
    set_field_number(rt, state, "objectUrlCount", 0);
    try create_classes(rt, state);
    for (class_names) |name| {
        const class = try node_shared.state_get(rt, state, name);
        node_shared.define_global(rt, name, class, false);
        try node_modules.set_export(rt, index, name, class);
    }
    const create = node_shared.make_plain_function(rt, create_object_url, "createObjectURL", 1,
        state,
    );
    try node_modules.set_export(rt, index, "createObjectURL", create);
    const revoke = node_shared.make_plain_function(rt, revoke_object_url, "revokeObjectURL", 1,
        state,
    );
    try node_modules.set_export(rt, index, "revokeObjectURL", revoke);
    const resolve = node_shared.make_plain_function(rt, resolve_object_url, "resolveObjectURL", 1,
        state,
    );
    try node_modules.set_export(rt, index, "resolveObjectURL", resolve);
    assert(value_module.is_object(state));
}

//
// Fills node:stream/web's exports from the globals module's classes, in node's
// order, with a default object holding them. ReadableStreamTee is the tee
// function node exports there. The dependency is node:internal/globals/web-streams.
//
pub fn evaluate_stream_web(rt: *Runtime, index: u64) Thrown!void {
    const names = [_][]const u8{
        "ReadableStream",
        "ReadableStreamDefaultReader",
        "ReadableStreamBYOBReader",
        "ReadableStreamBYOBRequest",
        "ReadableByteStreamController",
        "ReadableStreamDefaultController",
        "TransformStream",
        "TransformStreamDefaultController",
        "WritableStream",
        "WritableStreamDefaultWriter",
        "WritableStreamDefaultController",
        "ByteLengthQueuingStrategy",
        "CountQueuingStrategy",
        "TextEncoderStream",
        "TextDecoderStream",
        runtime_state.label("CompressionStream"),
        runtime_state.label("DecompressionStream"),
    };
    const made = object.create_plain_object(rt);
    try node_modules.set_export(rt, index, "default", made);
    for (names) |name| {
        const class = try node_modules.dependency_export(rt, index, 0, name);
        try node_modules.set_export(rt, index, name, class);
        node_modules.define_enumerable(rt, made, name, class);
        if (std.mem.eql(u8, name, "ReadableStream")) {
            const tee_method = node_shared.make_plain_function(rt, readable_stream_tee_function, "readableStreamTee", 2, define.slots_of(class)[0]);
            try node_modules.set_export(rt, index, "ReadableStreamTee", tee_method);
            node_modules.define_enumerable(rt, made, "ReadableStreamTee", tee_method);
        }
    }
    assert(value_module.is_object(made));
}

test {
    _ = @import("node-web-streams.test.zig");
}

//
// What node's web streams give through their kIsDisturbed and kIsErrored getters, which
// node:stream's isDisturbed and isErrored read: for a ReadableStream whether it was read
// or cancelled and whether it errored, for a WritableStream whether it errored, or null
// for a value that is neither. `class` is a class of this module, whose first slot holds
// the module's state.
//
pub const WebStreamFlags = struct { disturbed: ?bool, errored: bool };

pub fn web_stream_flags(rt: *Runtime, class: Value, stream: Value) Thrown!?WebStreamFlags {
    if (!value_module.is_object(stream) or !value_module.is_object(class)) {
        return null;
    }
    const state = define.slots_of(class)[0];
    const readable = try record_of(rt, state, "readables", stream);
    if (readable != undefined_value) {
        return .{
            .disturbed = field_bool(rt, readable, "disturbed"),
            .errored = field_is_text(rt, readable, "state", "errored"),
        };
    }
    const writable = try record_of(rt, state, "writables", stream);
    if (writable != undefined_value) {
        return .{ .disturbed = null, .errored = field_is_text(rt, writable, "state", "errored") };
    }
    return null;
}
