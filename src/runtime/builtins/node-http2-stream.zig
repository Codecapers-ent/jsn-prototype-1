//
// Implements the stream half of node v26.15.0's lib/internal/http2/core.js in Zig, and
// the parts of lib/internal/stream_base_commons.js core.js imports, function by function,
// with their branches, argument checks, conversions, defaults, errors, events, callbacks
// and nextTicks in node's order.
//
// setup_stream_base translates stream_base_commons.js: its symbols (kMaybeDestroy,
// kUpdateTimer, kAfterAsyncWrite, kHandle, kSession, kBoundSession, kBuffer, kBufferCb,
// kBufferGen) and functions (writeGeneric, writevGeneric, afterWriteDispatched,
// onWriteComplete, onStreamRead, onStreamTimeout, setStreamTimeout), with the two helpers
// of lib/internal/timers.js setStreamTimeout calls (getTimerDuration and
// reuseOrCreateUnrefTimeout) and that module's kTimeout symbol. They talk to a StreamBase
// handle exactly as node's do: handle.writev, writeBuffer and write*String with no request
// object, streamBaseState[kBytesWritten] and [kLastWriteErr] after a write, a returned
// WriteWrap whose oncomplete and writeStatus they use, and onread with
// streamBaseState[kReadBytesOrError] and [kArrayBufferOffset].
//
// setup_streams translates core.js from trackWriteState to ClientHttp2Stream, and
// handleHeaderContinue: the classes Http2Stream (extends Duplex), ServerHttp2Stream and
// ClientHttp2Stream with every member in node's order, and every module-level function of
// that range (closeStream, finishCloseStream, prepareResponseHeaders*, the respondWithFD
// and respondWithFile paths, callTimeout ...). It also does natively what the two pieces
// of node's C++ the file response uses do: internalBinding('fs').FileHandle, a StreamBase
// reading a file descriptor from an offset for a length (node's src/node_file.cc), and
// internalBinding('stream_pipe').StreamPipe, which pipes such a source into the
// Http2Stream handle (node's src/stream_pipe.cc).
//
// The node:http2 files share one state record (see node-http2.zig). Everything this file
// makes is put there under node's own name: the symbols and functions above, kTimeout,
// the classes Http2Stream, ServerHttp2Stream and ClientHttp2Stream, the module functions,
// kNoRstStream, kSubmitRstStream and kForceRstStream, the diagnostics channels core.js
// makes at its top (onClientStreamCreatedChannel ... onServerStreamCloseChannel), and
// FileHandle and StreamPipe. The constants core.js destructures from the binding are kept
// under "streams." and their names. Functions from the rest of core.js (submitRstStream,
// streamListenerAdded, streamListenerRemoved, tryClose) and the binding's values
// (streamBaseState, WriteWrap, ShutdownWrap, the k* indices, UV_EOF) are read from the
// state when they are called, since setup_core and some of the binding run after this
// file. docs/http2.md explains how node:http2 works.
//
// The departures from node, each noted where it is made:
// - jsn has no NODE_DEBUG for http2, so core.js's debugStream, debugStreamObj and
//   debugSessionObj calls, which only log when it is on, are left out.
// - Http2Stream.prototype.priority is left out: node deprecates it (DEP0194).
// - async_hooks trigger ids: defaultTriggerAsyncIdScope(id, fn, ...args) calls fn with
//   the arguments directly, as jsn keeps no trigger async id.
// - reuseOrCreateUnrefTimeout reuses a cleared Timeout object in node; jsn's Timeout has
//   no fields to reinitialise, so a new unref'd timer is made with the timers module's
//   setTimeout each time.
// - utcDate is not cached for a second as node's internal/http caches it: each call
//   formats the current time, which gives the same text.
// - aggregateTwoErrors does not reset Error.stackTraceLimit around making its
//   AggregateError, nor recapture the stack; the error's message, errors and code are
//   node's.
// - `fd instanceof fsPromisesInternal.FileHandle` reads the fs/promises FileHandle class
//   from the state under "fsPromisesFileHandle"; when the state holds none, no value is
//   such a handle.
// - StreamPipe: node's pipe is a listener on the native source and sink. Here it uses the
//   sink handle's JavaScript StreamBase methods (writeBuffer with no request object, and
//   shutdown with a ShutdownWrap), taking the completion of a dispatched write through the
//   returned WriteWrap's oncomplete and writeStatus. It reads the next chunk when a write
//   completes, as node's pipe does for a sink without wants-write signals; node's
//   Http2Stream does signal them, so node reads the next chunk when nghttp2 asks for data
//   instead. The bytes sent are the same. The handle tells the pipe it was destroyed by
//   calling the state's streamPipeSinkDestroyed(pipe) when it holds a pipeSource, as
//   node's WritableListener::OnStreamDestroy is told; the unpipe callback is queued with
//   the timers module's setImmediate where node queues it on its native immediate queue.
// - FileHandle reads through the fs module's read, and closes through its close, where
//   node calls libuv directly; it has the methods startFilePipe and onFileUnpipe use
//   (readStart, readStop, close, closeSync, releaseFD, the fd getter) and none of
//   StreamBase's write methods, which node's FileHandle refuses with ENOSYS.
// - Http2Stream.prototype[kProceed] calls assert.fail through the node:assert module the
//   state holds under "assert".
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const exports_module = @import("../exports.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_builtins = @import("object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const NativeBody = define.NativeBody;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;
const text = node_shared.text_value;

//
// core.js's STREAM_FLAGS_* bits of an Http2Stream's kState.flags.
//
const STREAM_FLAGS_PENDING: i32 = 0x0;
const STREAM_FLAGS_READY: i32 = 0x1;
const STREAM_FLAGS_CLOSED: i32 = 0x2;
const STREAM_FLAGS_HEADERS_SENT: i32 = 0x4;
const STREAM_FLAGS_HEAD_REQUEST: i32 = 0x8;
const STREAM_FLAGS_ABORTED: i32 = 0x10;
const STREAM_FLAGS_HAS_TRAILERS: i32 = 0x20;
const STREAM_FLAGS_RST_DEFERRED: i32 = 0x40;

//
// core.js's kMaxInt, the largest code close() takes.
//
const kMaxInt: f64 = 4294967295;

//
// lib/internal/timers.js's TIMEOUT_MAX, 2 ** 31 - 1.
//
const TIMEOUT_MAX: f64 = 2147483647;

//
// closeStream's rstStreamStatus values.
//
const kNoRstStream: f64 = 0;
const kSubmitRstStream: f64 = 1;
const kForceRstStream: f64 = 2;

//
// The constants core.js destructures from binding.constants at load that this range
// uses, kept in the state under "streams." and the name.
//
const constant_names = [_][]const u8{
    "NGHTTP2_CANCEL",                   "NGHTTP2_INTERNAL_ERROR",
    "NGHTTP2_NO_ERROR",                 "NGHTTP2_SESSION_CLIENT",
    "NGHTTP2_SESSION_SERVER",           "NGHTTP2_ERR_STREAM_ID_NOT_AVAILABLE",
    "NGHTTP2_ERR_STREAM_CLOSED",        "HTTP2_HEADER_AUTHORITY",
    "HTTP2_HEADER_DATE",                "HTTP2_HEADER_METHOD",
    "HTTP2_HEADER_PATH",                "HTTP2_HEADER_SCHEME",
    "HTTP2_HEADER_STATUS",              "HTTP2_HEADER_CONTENT_LENGTH",
    "HTTP2_METHOD_GET",                 "HTTP2_METHOD_HEAD",
    "HTTP_STATUS_CONTINUE",             "HTTP_STATUS_RESET_CONTENT",
    "HTTP_STATUS_OK",                   "HTTP_STATUS_NO_CONTENT",
    "HTTP_STATUS_NOT_MODIFIED",         "HTTP_STATUS_SWITCHING_PROTOCOLS",
    "STREAM_OPTION_EMPTY_PAYLOAD",      "STREAM_OPTION_GET_TRAILERS",
};

//
// The diagnostics channels core.js makes at its top level, in its order: the state name
// and the channel name.
//
const channel_names = [_]struct { name: []const u8, channel: []const u8 }{
    .{ .name = "onClientStreamCreatedChannel", .channel = "http2.client.stream.created" },
    .{ .name = "onClientStreamStartChannel", .channel = "http2.client.stream.start" },
    .{ .name = "onClientStreamErrorChannel", .channel = "http2.client.stream.error" },
    .{ .name = "onClientStreamBodyChunkSentChannel", .channel = "http2.client.stream.bodyChunkSent" },
    .{ .name = "onClientStreamBodySentChannel", .channel = "http2.client.stream.bodySent" },
    .{ .name = "onClientStreamFinishChannel", .channel = "http2.client.stream.finish" },
    .{ .name = "onClientStreamCloseChannel", .channel = "http2.client.stream.close" },
    .{ .name = "onServerStreamCreatedChannel", .channel = "http2.server.stream.created" },
    .{ .name = "onServerStreamStartChannel", .channel = "http2.server.stream.start" },
    .{ .name = "onServerStreamErrorChannel", .channel = "http2.server.stream.error" },
    .{ .name = "onServerStreamFinishChannel", .channel = "http2.server.stream.finish" },
    .{ .name = "onServerStreamCloseChannel", .channel = "http2.server.stream.close" },
};

// ---------------------------------------------------------------------------------------
// Shorthands for what the JavaScript writes as member reads, assignments and calls.
// ---------------------------------------------------------------------------------------

//
// Returns target[key] for any value, as a member read does: undefined and null throw.
//
fn get(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    return conversions.get_value_property(rt, target, try conversions.to_property_key(rt, key));
}

//
// Returns target.name.
//
fn get_name(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    return conversions.get_value_property(rt, target, define.key_of(rt, name));
}

//
// Returns target?.name: undefined when target is undefined or null.
//
fn get_optional(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    if (value_module.is_nullish(target)) {
        return undefined_value;
    }
    return get(rt, target, key);
}

//
// Assigns target[key] = value as strict code does: undefined and null throw, and so does
// a failed assignment.
//
fn put(rt: *Runtime, target: Value, given_key: Value, value: Value) Thrown!void {
    const key = try conversions.to_property_key(rt, given_key);
    if (value_module.is_object(target)) {
        return object.set_property(rt, target, key, value);
    }
    if (value_module.is_nullish(target)) {
        return @import("../errors.zig").throw_property_of_nullish(rt, target, key, "set");
    }
    const prototype = conversions.prototype_of_primitive(rt, target);
    if (!try object.set(rt, prototype, key, value, target)) {
        return @import("../errors.zig").throw_type_error_key(rt, "Cannot create property '", key, "' on a primitive value");
    }
}

//
// Assigns target.name = value.
//
fn put_name(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    return put(rt, target, define.key_of(rt, name), value);
}

//
// Calls target[key](...arguments).
//
fn invoke(rt: *Runtime, target: Value, key: Value, arguments: []const Value) Thrown!Value {
    const method = try get(rt, target, key);
    return function.call(rt, method, target, arguments);
}

//
// Calls target.name(...arguments).
//
fn invoke_name(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    return invoke(rt, target, define.key_of(rt, name), arguments);
}

//
// Returns the value the state holds under `name`.
//
fn shared(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    return node_shared.state_get(rt, state, name);
}

//
// Returns target[symbol] for the symbol the state holds under `name`, such as kState.
//
fn get_sym(rt: *Runtime, state: Value, target: Value, name: []const u8) Thrown!Value {
    return get(rt, target, try shared(rt, state, name));
}

//
// Assigns target[symbol] = value for the symbol the state holds under `name`.
//
fn put_sym(rt: *Runtime, state: Value, target: Value, name: []const u8, value: Value) Thrown!void {
    return put(rt, target, try shared(rt, state, name), value);
}

//
// Calls target[symbol](...arguments) for the symbol the state holds under `name`.
//
fn invoke_sym(rt: *Runtime, state: Value, target: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    return invoke(rt, target, try shared(rt, state, name), arguments);
}

//
// Calls the function the state holds under `name` with `this` and `arguments`.
//
fn call_shared(rt: *Runtime, state: Value, name: []const u8, this: Value, arguments: []const Value) Thrown!Value {
    const callee = try shared(rt, state, name);
    return function.call(rt, callee, this, arguments);
}

//
// Returns the binding constant `name` core.js destructured at load.
//
fn constant(rt: *Runtime, state: Value, comptime name: []const u8) Thrown!Value {
    return shared(rt, state, "streams." ++ name);
}

//
// Makes node's coded error `name` with `arguments`.
//
fn make_coded(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    return node_shared.make_node_error(rt, try shared(rt, state, name), arguments);
}

//
// Throws node's coded error `name` with `arguments`.
//
fn throw_coded(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown {
    return node_shared.throw_node_error(rt, try shared(rt, state, name), arguments);
}

//
// Calls process.nextTick(...arguments).
//
fn next_tick(rt: *Runtime, state: Value, arguments: []const Value) Thrown!void {
    _ = try invoke_name(rt, try shared(rt, state, "process"), "nextTick", arguments);
}

//
// Calls the timers module's setImmediate(...arguments).
//
fn set_immediate(rt: *Runtime, state: Value, arguments: []const Value) Thrown!void {
    _ = try call_shared(rt, state, "setImmediate", undefined_value, arguments);
}

//
// Returns whether `value` is the string `bytes`, as `value === 'bytes'` does.
//
fn is_text(rt: *Runtime, value: Value, bytes: []const u8) bool {
    return value_module.is_string(value) and string.equals_latin1(rt, value, bytes);
}

//
// Returns `typeof value === 'function'`.
//
fn is_function(value: Value) bool {
    return object.is_callable(value);
}

//
// Returns the number value of `held`.
//
fn number(held: f64) Value {
    return value_module.from_number(held);
}

//
// Returns `!!value`.
//
fn truthy(value: Value) bool {
    return conversions.to_boolean(value);
}

//
// Returns `left === right`.
//
fn same(rt: *Runtime, left: Value, right: Value) bool {
    return operators.strictly_equal(rt, left, right);
}

//
// Returns `left < right`.
//
fn less(rt: *Runtime, left: Value, right: Value) Thrown!bool {
    return operators.compare(rt, .less, left, right);
}

//
// Returns `left > right`.
//
fn greater(rt: *Runtime, left: Value, right: Value) Thrown!bool {
    return operators.compare(rt, .greater, left, right);
}

//
// Returns `value | 0`.
//
fn or_zero(rt: *Runtime, value: Value) Thrown!Value {
    return operators.numeric(rt, .bitwise_or, value, number(0));
}

//
// Makes an object with a null prototype, as `{ __proto__: null }` does.
//
fn null_object(rt: *Runtime) Value {
    return object.create_object(rt, null_value);
}

//
// Defines the data property `name` of an object literal: enumerable, writable and
// configurable.
//
fn literal_field(rt: *Runtime, target: Value, name: []const u8, value: Value) void {
    node_shared.define_data(rt, target, name, value, attribute.default_data);
}

//
// Makes a function as an arrow function or a method of an object literal makes one: not
// a constructor, named `name`, with the state in its first slot and up to two captured
// values in the others.
//
fn make_arrow(
    rt: *Runtime,
    comptime body: NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
    first: Value,
    second: Value,
) Value {
    const made = define.create_function(rt, body, text(rt, name), length);
    const slots = define.slots_of(made);
    slots[0] = state;
    slots[1] = first;
    slots[2] = second;
    return made;
}

//
// Returns the captured value of an arrow made with make_arrow: 1 is the first, 2 the
// second.
//
fn captured(call: *const NativeCall, comptime index: usize) Value {
    return define.slots_of(call.callee)[index];
}

//
// Defines a class method keyed by the symbol `key` on `prototype`, named "[description]"
// as a class names it, not enumerable.
//
fn define_symbol_method(rt: *Runtime, prototype: Value, key: Value, comptime body: NativeBody, length: u32, state: Value) void {
    assert(value_module.is_symbol(key));
    const made = define.create_function(rt, body, define.symbol_function_name(rt, key, ""), length);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, prototype, key, made, attribute.writable | attribute.configurable);
}

//
// Defines a class method `name` on `prototype`, not enumerable.
//
fn define_method(rt: *Runtime, prototype: Value, name: []const u8, comptime body: NativeBody, length: u32, state: Value) void {
    _ = node_shared.define_method_on(rt, prototype, name, body, length, state, false);
}

//
// Defines a class getter `name` on `prototype`, not enumerable.
//
fn define_getter(rt: *Runtime, prototype: Value, name: []const u8, comptime getter: NativeBody, state: Value) void {
    node_shared.define_accessor_on(rt, prototype, name, getter, null, state, false);
}

//
// Calls the intrinsic Set.prototype method `name` on `set`, as node's SafeSet does.
//
fn call_set(rt: *Runtime, set: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const prototype = runtime_state.intrinsic(rt, .set_prototype);
    const method = try object.get_property(rt, prototype, define.key_of(rt, name));
    return function.call(rt, method, set, arguments);
}

//
// Calls fn.bind(this, ...arguments), as the JavaScript's `.bind` does.
//
fn bind(rt: *Runtime, callee: Value, this: Value, arguments: []const Value) Thrown!Value {
    var list: [8]Value = undefined;
    assert(arguments.len < list.len);
    list[0] = this;
    @memcpy(list[1 .. arguments.len + 1], arguments);
    return invoke_name(rt, callee, "bind", list[0 .. arguments.len + 1]);
}

//
// Returns `ArrayIsArray(value)`.
//
fn is_array(value: Value) bool {
    return object.is_array(value);
}

//
// Returns whether `value` is a Uint8Array, a Buffer included, as isUint8Array does.
//
fn is_uint8_array(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    if (object_layout.class_of(value) != .typed_array) {
        return false;
    }
    const typed_array = typed_array_object.typed_array_of(value);
    return typed_array_object.element_type_of(typed_array) == .uint8;
}

//
// Returns `ObjectHasOwn(target, key)`.
//
fn has_own(rt: *Runtime, target: Value, key: Value) Thrown!bool {
    const made = try conversions.to_object(rt, target);
    const property_key = try conversions.to_property_key(rt, key);
    var descriptor: PropertyDescriptor = .{};
    return object.get_own_property(rt, made, property_key, &descriptor);
}

//
// Returns `ObjectAssign({ __proto__: null }, source)`.
//
fn assign_null_copy(rt: *Runtime, callee: Value, source: Value) Thrown!Value {
    const target = null_object(rt);
    const assign_arguments = [_]Value{ target, source };
    const assign_call: NativeCall = .{
        .callee = callee,
        .this = undefined_value,
        .arguments = &assign_arguments,
        .new_target = undefined_value,
    };
    return object_builtins.assign(rt, &assign_call);
}

//
// Returns `{ ...source }`.
//
fn spread_copy(rt: *Runtime, source: Value) Thrown!Value {
    const target = object.create_plain_object(rt);
    return exports_module.__copy_data_properties(rt, target, source, &.{});
}

//
// Returns the channel the state holds under `name` when it has subscribers, else null,
// as `channel.hasSubscribers` gates a publish.
//
fn subscribed(rt: *Runtime, state: Value, name: []const u8) Thrown!?Value {
    const channel = try shared(rt, state, name);
    if (truthy(try get_name(rt, channel, "hasSubscribers"))) {
        return channel;
    }
    return null;
}

//
// Calls channel.publish(data).
//
fn publish(rt: *Runtime, channel: Value, data: Value) Thrown!void {
    _ = try invoke_name(rt, channel, "publish", &.{data});
}

//
// Returns the kState record of an Http2Stream.
//
fn record_of(rt: *Runtime, state: Value, stream: Value) Thrown!Value {
    return get_sym(rt, state, stream, "kState");
}

//
// Returns `record.flags & bit` as a boolean.
//
fn has_flag(rt: *Runtime, record: Value, bit: i32) Thrown!bool {
    const flags = try get_name(rt, record, "flags");
    const masked = try operators.numeric(rt, .bitwise_and, flags, number(@floatFromInt(bit)));
    return truthy(masked);
}

//
// Does `record.flags |= bit`.
//
fn set_flag(rt: *Runtime, record: Value, bit: i32) Thrown!void {
    const flags = try get_name(rt, record, "flags");
    const updated = try operators.numeric(rt, .bitwise_or, flags, number(@floatFromInt(bit)));
    try put_name(rt, record, "flags", updated);
}

//
// Does `record.flags &= ~bit`.
//
fn clear_flag(rt: *Runtime, record: Value, bit: i32) Thrown!void {
    const flags = try get_name(rt, record, "flags");
    const updated = try operators.numeric(rt, .bitwise_and, flags, number(@floatFromInt(~bit)));
    try put_name(rt, record, "flags", updated);
}

//
// Does `target.name += amount` and `-=` with a negative `sign`.
//
fn add_to(rt: *Runtime, target: Value, name: []const u8, amount: Value, subtract: bool) Thrown!void {
    const held = try get_name(rt, target, name);
    const updated = if (subtract)
        try operators.numeric(rt, .subtract, held, amount)
    else
        try operators.add(rt, held, amount);
    try put_name(rt, target, name, updated);
}

//
// Calls target.emit(name, ...arguments).
//
fn emit(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) Thrown!void {
    var list: [8]Value = undefined;
    assert(arguments.len < list.len);
    list[0] = text(rt, name);
    @memcpy(list[1 .. arguments.len + 1], arguments);
    _ = try invoke_name(rt, target, "emit", list[0 .. arguments.len + 1]);
}

//
// Calls target.on(name, listener), or once when `once` is set.
//
fn listen(rt: *Runtime, target: Value, name: []const u8, listener: Value, once: bool) Thrown!void {
    _ = try invoke_name(rt, target, if (once) "once" else "on", &.{ text(rt, name), listener });
}

//
// Returns streamBaseState[index], with index the binding's constant the state holds
// under `index_name`, such as kBytesWritten.
//
fn stream_base_get(rt: *Runtime, state: Value, index_name: []const u8) Thrown!Value {
    const list = try shared(rt, state, "streamBaseState");
    const index = try conversions.to_property_key(rt, try shared(rt, state, index_name));
    return get(rt, list, index);
}

//
// Does streamBaseState[index] = value, as node's C++ sets the shared fields.
//
fn stream_base_set(rt: *Runtime, state: Value, index_name: []const u8, value: Value) Thrown!void {
    const list = try shared(rt, state, "streamBaseState");
    const index = try conversions.to_property_key(rt, try shared(rt, state, index_name));
    try put(rt, list, index, value);
}

//
// new ErrnoException(err, syscall, original) of node:internal/errors, made by node:util's
// _errnoException, which jsn gives the same message, errno, code and syscall.
//
fn errno_exception(rt: *Runtime, state: Value, err: Value, syscall: []const u8, original: Value) Thrown!Value {
    const util = try shared(rt, state, "util");
    const constructor = try get_name(rt, util, "_errnoException");
    return function.construct(rt, constructor, &.{ err, text(rt, syscall), original }, constructor);
}

//
// aggregateTwoErrors(innerError, outerError) of node:internal/errors: one error standing
// for both when both are set and differ, else the one that is set.
// Departure: Error.stackTraceLimit is not reset around the AggregateError, nor its stack
// recaptured.
//
fn aggregate_two_errors(rt: *Runtime, inner: Value, outer: Value) Thrown!Value {
    if (truthy(inner) and truthy(outer) and !same(rt, inner, outer)) {
        const errors_list = try get_name(rt, outer, "errors");
        if (is_array(errors_list)) {
            // If `outerError` is already an `AggregateError`.
            const push = runtime_state.intrinsic(rt, .array_prototype);
            _ = try function.call(rt, try object.get_property(rt, push, define.key_of(rt, "push")), errors_list, &.{inner});
            return outer;
        }
        const constructor = runtime_state.intrinsic(rt, .aggregate_error_constructor);
        const list = array.create_array_from(rt, &.{ outer, inner });
        const message = try get_name(rt, outer, "message");
        const made = try function.construct(rt, constructor, &.{ list, message }, constructor);
        try put_name(rt, made, "code", try get_name(rt, outer, "code"));
        return made;
    }
    return if (truthy(inner)) inner else outer;
}

// ---------------------------------------------------------------------------------------
// lib/internal/timers.js helpers setStreamTimeout uses.
// ---------------------------------------------------------------------------------------

//
// getTimerDuration(msecs, name): checks the duration and clamps it to TIMEOUT_MAX with a
// TimeoutOverflowWarning.
//
fn get_timer_duration(rt: *Runtime, state: Value, msecs: Value, name: []const u8) Thrown!Value {
    _ = try call_shared(rt, state, "validateNumber", undefined_value, &.{ msecs, text(rt, name) });
    const held = value_module.to_number_unchecked(msecs);
    if (held < 0 or !std.math.isFinite(held)) {
        return throw_coded(rt, state, "ERR_OUT_OF_RANGE", &.{ text(rt, name), text(rt, "a non-negative finite number"), msecs });
    }
    // Ensure that msecs fits into signed int32
    if (held > TIMEOUT_MAX) {
        const process = try shared(rt, state, "process");
        var message = try conversions.to_string(rt, msecs);
        message = try string.concat(rt, message, text(rt, " does not fit into a 32-bit signed integer.\nTimer duration was truncated to 2147483647."));
        _ = try invoke_name(rt, process, "emitWarning", &.{ message, text(rt, "TimeoutOverflowWarning") });
        return number(TIMEOUT_MAX);
    }
    return msecs;
}

//
// reuseOrCreateUnrefTimeout(timer, callback, after, arg): an unref'd timer calling
// callback(arg) after `after` milliseconds.
// Departure: node reuses a cleared Timeout object; jsn's Timeout has no fields to
// reinitialise, so a new one is made with the timers module's setTimeout and unref'd.
//
fn reuse_or_create_unref_timeout(rt: *Runtime, state: Value, timer: Value, callback: Value, after: Value, arg: Value) Thrown!Value {
    _ = timer;
    const made = try call_shared(rt, state, "setTimeout", undefined_value, &.{ callback, after, arg });
    _ = try invoke_name(rt, made, "unref", &.{});
    return made;
}

// ---------------------------------------------------------------------------------------
// lib/internal/stream_base_commons.js.
// ---------------------------------------------------------------------------------------

//
// onWriteComplete(status), a dispatched write request's oncomplete (`this` is the
// WriteWrap): reports the write's error to its callback or destroys the stream, and
// otherwise updates the stream's timer and write accounting before calling back.
//
fn on_write_complete(rt: *Runtime, state: Value, req: Value, status: Value) Thrown!Value {
    const stream = try get_sym(rt, state, try get_name(rt, req, "handle"), "kOwner");
    if (try less(rt, status, number(0))) {
        const made = try errno_exception(rt, state, status, "write", try get_name(rt, req, "error"));
        if (is_function(try get_name(rt, req, "callback"))) {
            return invoke_name(rt, req, "callback", &.{made});
        }
        return invoke_name(rt, stream, "destroy", &.{made});
    }
    if (truthy(try get_name(rt, stream, "destroyed"))) {
        if (is_function(try get_name(rt, req, "callback"))) {
            _ = try invoke_name(rt, req, "callback", &.{null_value});
        }
        return undefined_value;
    }
    _ = try invoke_sym(rt, state, stream, "kUpdateTimer", &.{});
    _ = try invoke_sym(rt, state, stream, "kAfterAsyncWrite", &.{req});
    if (is_function(try get_name(rt, req, "callback"))) {
        _ = try invoke_name(rt, req, "callback", &.{null_value});
    }
    return undefined_value;
}

fn on_write_complete_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return on_write_complete(rt, node_shared.state_of(call), call.this, argument(call, 0));
}

//
// writevGeneric(self, data, cb): writes the stream machinery's buffered chunks with
// handle.writev, as all buffers or as chunk and encoding pairs.
//
fn writev_generic(rt: *Runtime, state: Value, self: Value, data: Value, cb: Value) Thrown!Value {
    const handle = try get_sym(rt, state, self, "kHandle");
    const all_buffers = try get_name(rt, data, "allBuffers");
    var chunks: Value = undefined;
    if (truthy(all_buffers)) {
        chunks = data;
        var index: f64 = 0;
        while (index < try length_of(rt, data)) : (index += 1) {
            const key = object.key_from_number(rt, index);
            try put(rt, data, key, try get_name(rt, try get(rt, data, key), "chunk"));
        }
    } else {
        const length = try conversions.to_int32(rt, try get_name(rt, data, "length"));
        chunks = array.create_array(rt, 0);
        try put_name(rt, chunks, "length", number(@floatFromInt(@as(i64, length) << 1)));
        var index: f64 = 0;
        while (index < try length_of(rt, data)) : (index += 1) {
            const entry = try get(rt, data, object.key_from_number(rt, index));
            try put(rt, chunks, object.key_from_number(rt, index * 2), try get_name(rt, entry, "chunk"));
            try put(rt, chunks, object.key_from_number(rt, index * 2 + 1), try get_name(rt, entry, "encoding"));
        }
    }
    const ret = try invoke_name(rt, handle, "writev", &.{ null_value, chunks, all_buffers });
    return after_write_dispatched(rt, state, handle, ret, chunks, cb);
}

fn writev_generic_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return writev_generic(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), argument(call, 2));
}

//
// Returns `list.length` as a number.
//
fn length_of(rt: *Runtime, list: Value) Thrown!f64 {
    return conversions.to_number(rt, try get_name(rt, list, "length"));
}

//
// writeGeneric(self, data, encoding, cb): writes one chunk with the handle's write method
// for its encoding, or as a Buffer made from it for any other encoding.
//
fn write_generic(rt: *Runtime, state: Value, self: Value, data: Value, encoding: Value, cb: Value) Thrown!Value {
    const handle = try get_sym(rt, state, self, "kHandle");
    var ret: Value = undefined;
    var buffer = null_value;
    if (is_text(rt, encoding, "buffer")) {
        buffer = data;
        ret = try invoke_name(rt, handle, "writeBuffer", &.{ null_value, data });
    } else if (is_text(rt, encoding, "latin1") or is_text(rt, encoding, "binary")) {
        ret = try invoke_name(rt, handle, "writeLatin1String", &.{ null_value, data });
    } else if (is_text(rt, encoding, "utf8") or is_text(rt, encoding, "utf-8")) {
        ret = try invoke_name(rt, handle, "writeUtf8String", &.{ null_value, data });
    } else if (is_text(rt, encoding, "ascii")) {
        ret = try invoke_name(rt, handle, "writeAsciiString", &.{ null_value, data });
    } else if (is_text(rt, encoding, "ucs2") or is_text(rt, encoding, "ucs-2") or
        is_text(rt, encoding, "utf16le") or is_text(rt, encoding, "utf-16le"))
    {
        ret = try invoke_name(rt, handle, "writeUcs2String", &.{ null_value, data });
    } else {
        const buffer_class = try shared(rt, state, "Buffer");
        buffer = try invoke_name(rt, buffer_class, "from", &.{ data, encoding });
        ret = try invoke_name(rt, handle, "writeBuffer", &.{ null_value, buffer });
    }
    return after_write_dispatched(rt, state, handle, ret, buffer, cb);
}

fn write_generic_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return write_generic(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), argument(call, 2), argument(call, 3));
}

//
// Makes `{ async: false, bytes }`.
//
fn sync_result(rt: *Runtime, bytes: Value) Value {
    const made = object.create_plain_object(rt);
    literal_field(rt, made, "async", false_value);
    literal_field(rt, made, "bytes", bytes);
    return made;
}

//
// afterWriteDispatched(handle, ret, buffer, cb): `ret` is a numeric error code when the
// write (or its failure) completed synchronously, else the WriteWrap of a dispatched
// write, which gets its completion callback here, and the status the handle recorded if
// the write completed before the callback was attached.
//
fn after_write_dispatched(rt: *Runtime, state: Value, handle: Value, ret: Value, buffer: Value, cb: Value) Thrown!Value {
    const bytes = try stream_base_get(rt, state, "kBytesWritten");
    if (value_module.is_number(ret)) {
        // The write (or its failure) completed synchronously.
        if (!same(rt, ret, number(0))) {
            _ = try function.call(rt, cb, undefined_value, &.{try errno_exception(rt, state, ret, "write", undefined_value)});
        } else if (is_function(cb)) {
            _ = try function.call(rt, cb, undefined_value, &.{});
        }
        return sync_result(rt, bytes);
    }
    const req = ret;
    const err = try stream_base_get(rt, state, "kLastWriteErr");
    if (!same(rt, err, number(0))) {
        _ = try function.call(rt, cb, undefined_value, &.{try errno_exception(rt, state, err, "write", try get_name(rt, req, "error"))});
        return sync_result(rt, bytes);
    }
    try put_name(rt, req, "handle", handle);
    try put_name(rt, req, "oncomplete", try shared(rt, state, "onWriteComplete"));
    try put_name(rt, req, "callback", cb);
    try put_name(rt, req, "async", true_value);
    try put_name(rt, req, "bytes", bytes);
    // Retain the data (or chunks) being written until the write completes.
    try put_name(rt, req, "buffer", buffer);
    // If the write completed synchronously inside the write call, before
    // `oncomplete` could be attached, the completion status has been recorded;
    // deliver it now.
    const status = try get_name(rt, req, "writeStatus");
    if (status != null_value) {
        try put_name(rt, req, "writeStatus", null_value);
        _ = try invoke_name(rt, req, "oncomplete", &.{status});
    }
    return req;
}

fn after_write_dispatched_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return after_write_dispatched(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), argument(call, 2), argument(call, 3));
}

//
// onStreamRead(arrayBuffer), a StreamBase handle's onread (`this` is the handle): pushes
// the bytes read to the owning stream, stops reading when the stream's buffer is full,
// destroys it on a read error, and ends it at EOF.
//
fn on_stream_read(rt: *Runtime, state: Value, handle: Value, array_buffer: Value) Thrown!Value {
    const nread = try stream_base_get(rt, state, "kReadBytesOrError");
    const stream = try get_sym(rt, state, handle, "kOwner");
    _ = try invoke_sym(rt, state, stream, "kUpdateTimer", &.{});
    if (try greater(rt, nread, number(0)) and !truthy(try get_name(rt, stream, "destroyed"))) {
        var ret = undefined_value;
        var result: bool = undefined;
        const user_buffer = try get_sym(rt, state, stream, "kBuffer");
        if (truthy(user_buffer)) {
            const consumed = try invoke_sym(rt, state, stream, "kBufferCb", &.{ nread, user_buffer });
            result = consumed != false_value;
            const buffer_generator = try get_sym(rt, state, stream, "kBufferGen");
            if (buffer_generator != null_value) {
                const next_buffer = try function.call(rt, buffer_generator, undefined_value, &.{});
                if (is_uint8_array(next_buffer)) {
                    try put_sym(rt, state, stream, "kBuffer", next_buffer);
                    ret = next_buffer;
                }
            }
        } else {
            const offset = try stream_base_get(rt, state, "kArrayBufferOffset");
            const fast_buffer = try shared(rt, state, "FastBuffer");
            const buffer = try function.construct(rt, fast_buffer, &.{ array_buffer, offset, nread }, fast_buffer);
            result = truthy(try invoke_name(rt, stream, "push", &.{buffer}));
        }
        if (!result) {
            try put_name(rt, handle, "reading", false_value);
            if (!truthy(try get_name(rt, stream, "destroyed"))) {
                const err = try invoke_name(rt, handle, "readStop", &.{});
                if (truthy(err)) {
                    _ = try invoke_name(rt, stream, "destroy", &.{try errno_exception(rt, state, err, "read", undefined_value)});
                }
            }
        }
        return ret;
    }
    if (same(rt, nread, number(0))) {
        return undefined_value;
    }
    // After seeing EOF, most streams will be closed permanently,
    // and will not deliver any more read events after this point.
    // (equivalently, it should have called readStop on itself already).
    // Some streams may be reset and explicitly started again with a call
    // to readStart, such as TTY.
    if (!same(rt, nread, try shared(rt, state, "UV_EOF"))) {
        // CallJSOnreadMethod expects the return value to be a buffer.
        _ = try invoke_name(rt, stream, "destroy", &.{try errno_exception(rt, state, nread, "read", undefined_value)});
        return undefined_value;
    }
    // Defer this until we actually emit end
    const readable_state = try get_name(rt, stream, "_readableState");
    if (truthy(try get_name(rt, readable_state, "endEmitted"))) {
        if (truthy(try get_sym(rt, state, stream, "kMaybeDestroy"))) {
            _ = try invoke_sym(rt, state, stream, "kMaybeDestroy", &.{});
        }
    } else {
        if (truthy(try get_sym(rt, state, stream, "kMaybeDestroy"))) {
            try listen(rt, stream, "end", try get_sym(rt, state, stream, "kMaybeDestroy"), false);
        }
        // Push a null to signal the end of data.
        // Do it before `maybeDestroy` for correct order of events:
        // `end` -> `close`
        _ = try invoke_name(rt, stream, "push", &.{null_value});
        _ = try invoke_name(rt, stream, "read", &.{number(0)});
    }
    return undefined_value;
}

fn on_stream_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return on_stream_read(rt, node_shared.state_of(call), call.this, argument(call, 0));
}

//
// onStreamTimeout(stream): the stream's idle timer fired.
//
fn on_stream_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try invoke_name(rt, argument(call, 0), "_onTimeout", &.{});
    return undefined_value;
}

//
// setStreamTimeout(msecs, callback), the setTimeout of Http2Stream and Http2Session
// (`this`): sets or clears the idle timer, and adds or removes the callback as a
// 'timeout' listener.
//
fn set_stream_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var msecs = argument(call, 0);
    const callback = argument(call, 1);
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return this;
    }
    try put_name(rt, this, "timeout", msecs);
    // Type checking identical to timers.enroll()
    msecs = try get_timer_duration(rt, state, msecs, "msecs");
    // Attempt to clear an existing timer in both cases -
    //  even if it will be rescheduled we don't want to leak an existing timer.
    // The cleared Timeout stays referenced in this[kTimeout] so that it can be
    // reused the next time a timeout is set, e.g. on keep-alive connections.
    _ = try call_shared(rt, state, "clearTimeout", undefined_value, &.{try get_sym(rt, state, this, "kTimeout")});
    if (same(rt, msecs, number(0))) {
        if (callback != undefined_value) {
            _ = try call_shared(rt, state, "validateFunction", undefined_value, &.{ callback, text(rt, "callback") });
            _ = try invoke_name(rt, this, "removeListener", &.{ text(rt, "timeout"), callback });
        }
    } else {
        const timer = try reuse_or_create_unref_timeout(
            rt,
            state,
            try get_sym(rt, state, this, "kTimeout"),
            try shared(rt, state, "onStreamTimeout"),
            msecs,
            this,
        );
        try put_sym(rt, state, this, "kTimeout", timer);
        const session = try get_sym(rt, state, this, "kSession");
        if (truthy(session)) {
            _ = try invoke_sym(rt, state, session, "kUpdateTimer", &.{});
        }
        const bound = try get_sym(rt, state, this, "kBoundSession");
        if (truthy(bound)) {
            _ = try invoke_sym(rt, state, bound, "kUpdateTimer", &.{});
        }
        if (callback != undefined_value) {
            _ = try call_shared(rt, state, "validateFunction", undefined_value, &.{ callback, text(rt, "callback") });
            try listen(rt, this, "timeout", callback, true);
        }
    }
    return this;
}

//
// Sets up the parts of lib/internal/stream_base_commons.js core.js imports, with
// internal/timers' kTimeout, and puts each in the state under node's name. Runs after
// setup_binding and before setup_streams.
//
pub fn setup_stream_base(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const symbols = [_]struct { name: []const u8, description: []const u8 }{
        .{ .name = "kMaybeDestroy", .description = "kMaybeDestroy" },
        .{ .name = "kUpdateTimer", .description = "kUpdateTimer" },
        .{ .name = "kAfterAsyncWrite", .description = "kAfterAsyncWrite" },
        .{ .name = "kHandle", .description = "kHandle" },
        .{ .name = "kBoundSession", .description = "kBoundSession" },
        .{ .name = "kSession", .description = "kSession" },
        .{ .name = "kBuffer", .description = "kBuffer" },
        .{ .name = "kBufferGen", .description = "kBufferGen" },
        .{ .name = "kBufferCb", .description = "kBufferCb" },
        // internal/timers' kTimeout.
        .{ .name = "kTimeout", .description = "timeout" },
    };
    for (symbols) |entry| {
        node_shared.state_set(rt, state, entry.name, symbol.create_symbol(rt, text(rt, entry.description)));
    }
    const functions = [_]struct { name: []const u8, body: NativeBody, length: u32 }{
        .{ .name = "onWriteComplete", .body = on_write_complete_body, .length = 1 },
        .{ .name = "writevGeneric", .body = writev_generic_body, .length = 3 },
        .{ .name = "writeGeneric", .body = write_generic_body, .length = 4 },
        .{ .name = "afterWriteDispatched", .body = after_write_dispatched_body, .length = 4 },
        .{ .name = "onStreamRead", .body = on_stream_read_body, .length = 1 },
        .{ .name = "onStreamTimeout", .body = on_stream_timeout_body, .length = 1 },
        .{ .name = "setStreamTimeout", .body = set_stream_timeout_body, .length = 2 },
    };
    inline for (functions) |entry| {
        node_shared.state_set(rt, state, entry.name, node_shared.make_plain_function(rt, entry.body, entry.name, entry.length, state));
    }
}

// ---------------------------------------------------------------------------------------
// core.js: the module functions from trackWriteState to finishCloseStream.
// ---------------------------------------------------------------------------------------

//
// trackWriteState(stream, bytes): counts a dispatched write's bytes on the stream and the
// session, and restarts the session's count of chunks sent since the last write.
//
fn track_write_state(rt: *Runtime, state: Value, stream: Value, bytes: Value) Thrown!void {
    const session = try get_sym(rt, state, stream, "kSession");
    try add_to(rt, try record_of(rt, state, stream), "writeQueueSize", bytes, false);
    try add_to(rt, try get_sym(rt, state, session, "kState"), "writeQueueSize", bytes, false);
    try put_name(rt, try get_sym(rt, state, session, "kHandle"), "chunksSentSinceLastWrite", number(0));
}

fn track_write_state_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try track_write_state(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1));
    return undefined_value;
}

//
// streamOnResume() (`this` is the stream): lets the session take more inbound data and
// starts the handle reading.
//
fn stream_on_resume(rt: *Runtime, state: Value, this: Value) Thrown!void {
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return;
    }
    _ = try invoke_sym(rt, state, this, "kConsumeInbound", &.{});
    const handle = try get_sym(rt, state, this, "kHandle");
    if (!value_module.is_nullish(handle)) {
        _ = try invoke_name(rt, handle, "readStart", &.{});
    }
}

fn stream_on_resume_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try stream_on_resume(rt, node_shared.state_of(call), call.this);
    return undefined_value;
}

//
// onHttp2StreamRead(arrayBuffer), the Http2Stream handle's onread (`this` is the
// handle): counts the bytes read as not yet reported, reads them as onStreamRead does,
// then lets the stream report what it has consumed.
//
fn on_http2_stream_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try get_sym(rt, state, call.this, "kOwner");
    if (stream != undefined_value) {
        const nread = try stream_base_get(rt, state, "kReadBytesOrError");
        if (try greater(rt, nread, number(0))) {
            try add_to(rt, try record_of(rt, state, stream), "inboundDataUnreported", nread, false);
        }
    }
    const result = try on_stream_read(rt, state, call.this, argument(call, 0));
    if (stream != undefined_value) {
        _ = try invoke_sym(rt, state, stream, "kConsumeInbound", &.{});
    }
    return result;
}

//
// streamOnPause() (`this` is the stream), its 'pause' listener: stops the handle reading.
//
fn stream_on_pause_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (!truthy(try get_name(rt, this, "destroyed")) and !truthy(try get_name(rt, this, "pending")) and
        try get_sym(rt, state, this, "kHandle") != undefined_value)
    {
        _ = try invoke_name(rt, try get_sym(rt, state, this, "kHandle"), "readStop", &.{});
    }
    return undefined_value;
}

//
// afterShutdown(status), a ShutdownWrap's oncomplete (`this` is the request): lets the
// stream destroy itself once it finishes, and calls the request's callback.
//
fn after_shutdown(rt: *Runtime, state: Value, req: Value) Thrown!Value {
    const stream = try get_sym(rt, state, try get_name(rt, req, "handle"), "kOwner");
    if (truthy(stream)) {
        try listen(rt, stream, "finish", make_arrow(rt, after_shutdown_finish_body, "", 0, state, stream, undefined_value), false);
    }
    // Currently this status value is unused
    return invoke_name(rt, req, "callback", &.{});
}

fn after_shutdown_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return after_shutdown(rt, node_shared.state_of(call), call.this);
}

//
// The arrow afterShutdown adds as a 'finish' listener: `() => { stream[kMaybeDestroy](); }`.
//
fn after_shutdown_finish_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try invoke_sym(rt, node_shared.state_of(call), captured(call, 1), "kMaybeDestroy", &.{});
    return undefined_value;
}

//
// shutdownWritable(callback) (`this` is the stream): shuts the handle's writable side
// down once, calling back when it is done, at once when there is no handle or it was
// already called, or synchronously when the handle finishes at once.
//
fn shutdown_writable(rt: *Runtime, state: Value, this: Value, callback: Value) Thrown!Value {
    const handle = try get_sym(rt, state, this, "kHandle");
    if (!truthy(handle)) {
        return function.call(rt, callback, undefined_value, &.{});
    }
    const record = try record_of(rt, state, this);
    if (truthy(try get_name(rt, record, "shutdownWritableCalled"))) {
        return function.call(rt, callback, undefined_value, &.{});
    }
    try put_name(rt, record, "shutdownWritableCalled", true_value);
    const shutdown_wrap = try shared(rt, state, "ShutdownWrap");
    const req = try function.construct(rt, shutdown_wrap, &.{}, shutdown_wrap);
    try put_name(rt, req, "oncomplete", try shared(rt, state, "afterShutdown"));
    try put_name(rt, req, "callback", callback);
    try put_name(rt, req, "handle", handle);
    const err = try invoke_name(rt, handle, "shutdown", &.{req});
    if (same(rt, err, number(1))) { // synchronous finish
        return after_shutdown(rt, state, req);
    }
    return undefined_value;
}

fn shutdown_writable_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return shutdown_writable(rt, node_shared.state_of(call), call.this, argument(call, 0));
}

//
// finishWrite(stream): completes one of the two halves of a dispatched write (the write
// callback and the end-of-stream check); the stream machinery's callback runs once both
// have finished, destroying the stream first on an error.
//
fn finish_write(rt: *Runtime, state: Value, stream: Value) Thrown!void {
    const record = try record_of(rt, state, stream);
    const pending = try operators.numeric(rt, .subtract, try get_name(rt, record, "writePending"), number(1));
    try put_name(rt, record, "writePending", pending);
    if (!same(rt, pending, number(0))) {
        return;
    }
    const cb = try get_name(rt, record, "writeCb");
    try put_name(rt, record, "writeCb", null_value);
    const err = try aggregate_two_errors(rt, try get_name(rt, record, "endErr"), try get_name(rt, record, "writeErr"));
    try put_name(rt, record, "writeErr", null_value);
    try put_name(rt, record, "endErr", null_value);
    // writeGeneric does not destroy on error and
    // we cannot enable autoDestroy,
    // so make sure to destroy on error.
    if (truthy(err)) {
        _ = try invoke_name(rt, stream, "destroy", &.{err});
    }
    _ = try function.call(rt, cb, undefined_value, &.{err});
}

fn finish_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try finish_write(rt, node_shared.state_of(call), argument(call, 0));
    return undefined_value;
}

//
// endCheckNT(stream): on the tick after a write was dispatched, shuts the writable side
// down at once if the write was the last chunk of an ending writable, so the final DATA
// frame can carry END_STREAM.
//
fn end_check_nt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const record = try record_of(rt, state, stream);
    const writable_state = try get_name(rt, stream, "_writableState");
    if (truthy(try get_name(rt, record, "writeErr")) or
        !truthy(try get_name(rt, writable_state, "ending")) or
        truthy(try get_name(rt, try get_name(rt, writable_state, "buffered"), "length")) or
        try has_flag(rt, record, STREAM_FLAGS_HAS_TRAILERS))
    {
        try finish_write(rt, state, stream);
        return undefined_value;
    }
    _ = try shutdown_writable(rt, state, stream, make_arrow(rt, end_check_shutdown_body, "", 1, state, record, stream));
    return undefined_value;
}

//
// The arrow endCheckNT passes shutdownWritable:
// `(err) => { state.endErr = err; finishWrite(stream); }`.
//
fn end_check_shutdown_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try put_name(rt, captured(call, 1), "endErr", argument(call, 0));
    try finish_write(rt, state, captured(call, 2));
    return undefined_value;
}

//
// finishSendTrailers(stream, headersList): sends the trailers the stream queued with
// setImmediate, unless it was destroyed or detached meanwhile.
//
fn finish_send_trailers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const headers_list = argument(call, 1);
    // The stream might be destroyed and in that case
    // there is nothing to do.
    // This can happen because finishSendTrailers is
    // scheduled via setImmediate.
    if (truthy(try get_name(rt, stream, "destroyed")) or try get_sym(rt, state, stream, "kHandle") == undefined_value) {
        return undefined_value;
    }
    try clear_flag(rt, try record_of(rt, state, stream), STREAM_FLAGS_HAS_TRAILERS);
    const ret = try invoke_name(rt, try get_sym(rt, state, stream, "kHandle"), "trailers", &.{headers_list});
    if (try less(rt, ret, number(0))) {
        const nghttp_error = try shared(rt, state, "NghttpError");
        _ = try invoke_name(rt, stream, "destroy", &.{try function.construct(rt, nghttp_error, &.{ret}, nghttp_error)});
    } else {
        _ = try invoke_sym(rt, state, stream, "kMaybeDestroy", &.{});
    }
    return undefined_value;
}

//
// closeStream(stream, code, rstStreamStatus = kSubmitRstStream): marks the stream closed
// with `code`, clears its timeout, emits 'aborted' and ends it when its writable side was
// still open, and submits the RST_STREAM now or once the stream finishes.
//
fn close_stream(rt: *Runtime, state: Value, stream: Value, code: Value, rst_stream_status: Value) Thrown!void {
    const session_type = try get_sym(rt, state, try get_sym(rt, state, stream, "kSession"), "kType");
    const record = try record_of(rt, state, stream);
    try set_flag(rt, record, STREAM_FLAGS_CLOSED);
    try put_name(rt, record, "rstCode", code);
    // Clear timeout and remove timeout listeners
    _ = try invoke_name(rt, stream, "setTimeout", &.{number(0)});
    _ = try invoke_name(rt, stream, "removeAllListeners", &.{text(rt, "timeout")});
    const ending = try get_name(rt, try get_name(rt, stream, "_writableState"), "ending");
    if (!truthy(ending)) {
        // If the writable side of the Http2Stream is still open, emit the
        // 'aborted' event and set the aborted flag.
        if (!truthy(try get_name(rt, stream, "aborted"))) {
            try set_flag(rt, record, STREAM_FLAGS_ABORTED);
            try emit(rt, stream, "aborted", &.{});
        }
        // Close the writable side.
        _ = try invoke_name(rt, stream, "end", &.{});
    }
    if (!same(rt, rst_stream_status, number(kNoRstStream))) {
        const finish_close = try shared(rt, state, "finishCloseStream");
        const finish_fn = try bind(rt, finish_close, stream, &.{code});
        if (!truthy(ending) or truthy(try get_name(rt, stream, "writableFinished")) or
            !same(rt, code, try constant(rt, state, "NGHTTP2_NO_ERROR")) or
            same(rt, rst_stream_status, number(kForceRstStream)))
        {
            _ = try function.call(rt, finish_fn, undefined_value, &.{});
        } else {
            // Remember that the RST_STREAM is still owed, so that destroying the
            // stream before 'finish' can submit it. See Http2Stream#_destroy().
            try set_flag(rt, record, STREAM_FLAGS_RST_DEFERRED);
            try listen(rt, stream, "finish", try bind(rt, finish_close, stream, &.{code}), true);
        }
    }
    if (same(rt, session_type, try constant(rt, state, "NGHTTP2_SESSION_CLIENT"))) {
        if (try subscribed(rt, state, "onClientStreamCloseChannel")) |channel| {
            const data = object.create_plain_object(rt);
            literal_field(rt, data, "stream", stream);
            try publish(rt, channel, data);
        }
    } else if (try subscribed(rt, state, "onServerStreamCloseChannel")) |channel| {
        const data = object.create_plain_object(rt);
        literal_field(rt, data, "stream", stream);
        try publish(rt, channel, data);
    }
}

fn close_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var status = argument(call, 2);
    if (status == undefined_value) {
        status = number(kSubmitRstStream);
    }
    try close_stream(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), status);
    return undefined_value;
}

//
// finishCloseStream(code) (`this` is the stream): submits the RST_STREAM with `code`,
// waiting for 'ready' when the stream has no id yet.
//
fn finish_close_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const code = argument(call, 0);
    try clear_flag(rt, try record_of(rt, state, this), STREAM_FLAGS_RST_DEFERRED);
    const rst_stream_fn = try bind(rt, try shared(rt, state, "submitRstStream"), this, &.{code});
    // If the handle has not yet been assigned, queue up the request to
    // ensure that the RST_STREAM frame is sent after the stream ID has
    // been determined.
    if (truthy(try get_name(rt, this, "pending"))) {
        _ = try invoke_name(rt, this, "push", &.{null_value});
        try listen(rt, this, "ready", rst_stream_fn, true);
        return undefined_value;
    }
    _ = try function.call(rt, rst_stream_fn, undefined_value, &.{});
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// class Http2Stream extends Duplex.
// ---------------------------------------------------------------------------------------

//
// constructor(session, options): a Duplex that allows half-open, does not decode strings
// and does not destroy itself, corked until its handle is assigned, registered as one of
// the session's pending streams, with its kState record and its pause and listener
// tracking listeners.
//
fn http2_stream_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Http2Stream");
    const state = node_shared.state_of(call);
    const session = argument(call, 0);
    const options = argument(call, 1);
    try put_name(rt, options, "allowHalfOpen", true_value);
    try put_name(rt, options, "decodeStrings", false_value);
    try put_name(rt, options, "autoDestroy", false_value);
    const parent = try object.get_prototype_of(rt, call.callee);
    const this = try function.construct(rt, parent, &.{options}, call.new_target);
    try put_sym(rt, state, this, "async_id_symbol", number(-1));
    // Corking the stream automatically allows writes to happen
    // but ensures that those are buffered until the handle has
    // been assigned.
    _ = try invoke_name(rt, this, "cork", &.{});
    try put_sym(rt, state, this, "kSession", session);
    const pending_streams = try get_name(rt, try get_sym(rt, state, session, "kState"), "pendingStreams");
    _ = try call_set(rt, pending_streams, "add", &.{this});
    // Allow our logic for determining whether any reads have happened to
    // work in all situations. This is similar to what we do in _http_incoming.
    try put_name(rt, try get_name(rt, this, "_readableState"), "readingMore", true_value);
    try put_sym(rt, state, this, "kTimeout", null_value);
    const record = object.create_plain_object(rt);
    literal_field(rt, record, "didRead", false_value);
    literal_field(rt, record, "inboundDataUnreported", number(0));
    literal_field(rt, record, "flags", number(STREAM_FLAGS_PENDING));
    literal_field(rt, record, "rstCode", try constant(rt, state, "NGHTTP2_NO_ERROR"));
    literal_field(rt, record, "writeQueueSize", number(0));
    literal_field(rt, record, "trailersReady", false_value);
    literal_field(rt, record, "endAfterHeaders", false_value);
    literal_field(rt, record, "writeCb", null_value);
    literal_field(rt, record, "writeErr", null_value);
    literal_field(rt, record, "endErr", null_value);
    literal_field(rt, record, "writePending", number(0));
    literal_field(rt, record, "shutdownWritableCalled", false_value);
    literal_field(rt, record, "fd", number(-1));
    try put_sym(rt, state, this, "kState", record);
    // Fields used by the compat API to avoid megamorphisms.
    try put_sym(rt, state, this, "kRequest", null_value);
    try put_sym(rt, state, this, "kProxySocket", null_value);
    try listen(rt, this, "pause", try shared(rt, state, "streamOnPause"), false);
    try listen(rt, this, "newListener", try shared(rt, state, "streamListenerAdded"), false);
    try listen(rt, this, "removeListener", try shared(rt, state, "streamListenerRemoved"), false);
    return this;
}

//
// [kUpdateTimer](): restarts the stream's and the session's idle timers.
//
fn update_timer(rt: *Runtime, state: Value, this: Value) Thrown!void {
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return;
    }
    const timeout = try get_sym(rt, state, this, "kTimeout");
    if (truthy(timeout)) {
        _ = try invoke_name(rt, timeout, "refresh", &.{});
    }
    const session = try get_sym(rt, state, this, "kSession");
    if (truthy(session)) {
        _ = try invoke_sym(rt, state, session, "kUpdateTimer", &.{});
    }
}

fn update_timer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try update_timer(rt, node_shared.state_of(call), call.this);
    return undefined_value;
}

//
// [kInit](id, handle): the stream got its id and handle: it is ready, moves from the
// session's pending streams to its streams, owns the handle, and uncorks.
//
fn init_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const id = argument(call, 0);
    const handle = argument(call, 1);
    try set_flag(rt, try record_of(rt, state, this), STREAM_FLAGS_READY);
    const session = try get_sym(rt, state, this, "kSession");
    const session_state = try get_sym(rt, state, session, "kState");
    _ = try call_set(rt, try get_name(rt, session_state, "pendingStreams"), "delete", &.{this});
    _ = try node_shared.call_map(rt, try get_name(rt, session_state, "streams"), "set", &.{ id, this });
    try put_sym(rt, state, this, "kID", id);
    try put_sym(rt, state, this, "async_id_symbol", try invoke_name(rt, handle, "getAsyncId", &.{}));
    try put_sym(rt, state, handle, "kOwner", this);
    try put_sym(rt, state, this, "kHandle", handle);
    try put_name(rt, handle, "onread", try shared(rt, state, "onHttp2StreamRead"));
    _ = try invoke_name(rt, this, "uncork", &.{});
    try emit(rt, this, "ready", &.{});
    return undefined_value;
}

//
// [kInspect](depth, opts): "Http2Stream " and the formatted id, closed, destroyed,
// state and readable and writable states.
//
fn inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const depth = argument(call, 0);
    if (value_module.is_number(depth) and try less(rt, depth, number(0))) {
        return this;
    }
    const made = object.create_plain_object(rt);
    var id = try get_sym(rt, state, this, "kID");
    if (!truthy(id)) {
        id = text(rt, "<pending>");
    }
    literal_field(rt, made, "id", id);
    literal_field(rt, made, "closed", try get_name(rt, this, "closed"));
    literal_field(rt, made, "destroyed", try get_name(rt, this, "destroyed"));
    literal_field(rt, made, "state", try get_name(rt, this, "state"));
    literal_field(rt, made, "readableState", try get_name(rt, this, "_readableState"));
    literal_field(rt, made, "writableState", try get_name(rt, this, "_writableState"));
    const formatted = try call_shared(rt, state, "format", undefined_value, &.{made});
    return string.concat(rt, text(rt, "Http2Stream "), try conversions.to_string(rt, formatted));
}

//
// get bufferSize(): the bytes queued on the handle and in the writable buffer.
//
fn buffer_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const queued = try get_name(rt, try record_of(rt, state, call.this), "writeQueueSize");
    return operators.add(rt, queued, try get_name(rt, call.this, "writableLength"));
}

//
// get endAfterHeaders(): whether the headers came with END_STREAM.
//
fn end_after_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_name(rt, try record_of(rt, node_shared.state_of(call), call.this), "endAfterHeaders");
}

//
// get sentHeaders(): the headers sent, built once from the raw headers array when the
// response was given as one.
//
fn sent_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (truthy(try get_sym(rt, state, this, "kSentHeaders")) or !truthy(try get_sym(rt, state, this, "kRawHeaders"))) {
        return get_sym(rt, state, this, "kSentHeaders");
    }
    const raw_headers = try get_sym(rt, state, this, "kRawHeaders");
    const headers_object = null_object(rt);
    var index: f64 = 0;
    while (index < try length_of(rt, raw_headers)) : (index += 2) {
        const key = try get(rt, raw_headers, object.key_from_number(rt, index));
        const value = try get(rt, raw_headers, object.key_from_number(rt, index + 1));
        const property_key = try conversions.to_property_key(rt, key);
        const existing = try get(rt, headers_object, property_key);
        if (existing == undefined_value) {
            try put(rt, headers_object, property_key, value);
        } else if (is_array(existing)) {
            _ = try invoke_name(rt, existing, "push", &.{value});
        } else {
            try put(rt, headers_object, property_key, array.create_array_from(rt, &.{ existing, value }));
        }
    }
    const sensitive = try get_sym(rt, state, raw_headers, "kSensitiveHeaders");
    if (sensitive != undefined_value) {
        try put_sym(rt, state, headers_object, "kSensitiveHeaders", sensitive);
    }
    try put_sym(rt, state, this, "kSentHeaders", headers_object);
    return get_sym(rt, state, this, "kSentHeaders");
}

//
// get sentTrailers(): the trailers sent.
//
fn sent_trailers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_sym(rt, node_shared.state_of(call), call.this, "kSentTrailers");
}

//
// get sentInfoHeaders(): the informational header blocks sent.
//
fn sent_info_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_sym(rt, node_shared.state_of(call), call.this, "kInfoHeaders");
}

//
// get pending(): whether the stream has no id yet.
//
fn pending_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return value_module.from_boolean(try get_sym(rt, node_shared.state_of(call), call.this, "kID") == undefined_value);
}

//
// get id(): the stream's id, undefined until it is assigned.
//
fn id_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_sym(rt, node_shared.state_of(call), call.this, "kID");
}

//
// get session(): the Http2Session that owns the stream.
//
fn session_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_sym(rt, node_shared.state_of(call), call.this, "kSession");
}

//
// _onTimeout(): the idle timer fired.
//
fn on_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try call_timeout(rt, state, call.this, try get_sym(rt, state, call.this, "kSession"));
    return undefined_value;
}

//
// A getter of one STREAM_FLAGS_* bit: headersSent, aborted, headRequest and closed.
//
fn flag_getter(comptime bit: i32) NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const record = try record_of(rt, node_shared.state_of(call), call.this);
            return value_module.from_boolean(try has_flag(rt, record, bit));
        }
    }.body;
}

//
// get rstCode(): the error code the stream was closed with.
//
fn rst_code_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_name(rt, try record_of(rt, node_shared.state_of(call), call.this), "rstCode");
}

//
// get state(): the stream's nghttp2 state, or {} once destroyed or without a handle.
//
fn state_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const id = try get_sym(rt, state, this, "kID");
    if (truthy(try get_name(rt, this, "destroyed")) or id == undefined_value or
        try get_sym(rt, state, this, "kHandle") == undefined_value)
    {
        return object.create_plain_object(rt);
    }
    return call_shared(rt, state, "getStreamState", undefined_value, &.{ try get_sym(rt, state, this, "kHandle"), id });
}

//
// [kProceed](): implementers must override it.
// Departure: assert.fail comes from the node:assert module in the state.
//
fn proceed_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const assert_module = try shared(rt, state, "assert");
    _ = try invoke_name(rt, assert_module, "fail", &.{text(rt, "Implementers MUST implement this. Please report this as a bug in Node.js")});
    return undefined_value;
}

//
// [kAfterAsyncWrite]({ bytes }): takes a completed write's bytes off the stream's and the
// session's queued sizes.
//
fn after_async_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const bytes = try get_name(rt, argument(call, 0), "bytes");
    try add_to(rt, try record_of(rt, state, this), "writeQueueSize", bytes, true);
    const session = try get_name(rt, this, "session");
    if (session != undefined_value) {
        try add_to(rt, try get_sym(rt, state, try get_name(rt, this, "session"), "kState"), "writeQueueSize", bytes, true);
    }
    return undefined_value;
}

//
// [kWriteGeneric](writev, data, encoding, cb): writes through the handle once it is
// assigned, sending the headers first when they have not been, and coordinates the write
// callback with the end-of-stream check on the next tick.
//
fn write_generic_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const writev = argument(call, 0);
    const data = argument(call, 1);
    const encoding = argument(call, 2);
    const cb = argument(call, 3);
    // When the Http2Stream is first created, it is corked until the
    // handle and the stream ID is assigned. However, if the user calls
    // uncork() before that happens, the Duplex will attempt to pass
    // writes through. Those need to be queued up here.
    if (truthy(try get_name(rt, this, "pending"))) {
        const method = try get_sym(rt, state, this, "kWriteGeneric");
        try listen(rt, this, "ready", try bind(rt, method, this, &.{ writev, data, encoding, cb }), true);
        return undefined_value;
    }
    // If the stream has been destroyed, there's nothing else we can do
    // because the handle has been destroyed. This should only be an
    // issue if a write occurs before the 'ready' event in the case where
    // the duplex is uncorked before the stream is ready to go. In that
    // case, drop the data on the floor. An error should have already been
    // emitted.
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return undefined_value;
    }
    // The stream was detached from its session, nothing can be written.
    if (try get_sym(rt, state, this, "kHandle") == undefined_value) {
        return function.call(rt, cb, undefined_value, &.{try make_coded(rt, state, "ERR_HTTP2_INVALID_STREAM", &.{})});
    }
    _ = try invoke_sym(rt, state, this, "kUpdateTimer", &.{});
    if (!truthy(try get_name(rt, this, "headersSent"))) {
        _ = try invoke_sym(rt, state, this, "kProceed", &.{});
    }
    // The stream machinery dispatches at most one _write()/_writev() at a
    // time, so the coordination state between the write callback and the
    // end-of-stream check below can live on the stream state instead of
    // being captured by per-write closures.
    const record = try record_of(rt, state, this);
    try put_name(rt, record, "writeCb", cb);
    try put_name(rt, record, "writeErr", null_value);
    try put_name(rt, record, "endErr", null_value);
    if (try has_flag(rt, record, STREAM_FLAGS_HAS_TRAILERS)) {
        // Trailers are pending, so the writable side cannot be shut down
        // early anyway; there is no point in scheduling the end check.
        try put_name(rt, record, "writePending", number(1));
    } else {
        try put_name(rt, record, "writePending", number(2));
        // Shutdown write stream right after last chunk is sent
        // so final DATA frame can include END_STREAM flag
        try next_tick(rt, state, &.{ try shared(rt, state, "endCheckNT"), this });
    }
    // This is invoked both as a method on the write req and as a plain
    // call, so the stream has to be captured here.
    const write_callback = make_arrow(rt, write_callback_body, "writeCallback", 1, state, record, this);
    var req: Value = undefined;
    if (truthy(writev)) {
        req = try writev_generic(rt, state, this, data, write_callback);
    } else {
        req = try write_generic(rt, state, this, data, encoding, write_callback);
    }
    try track_write_state(rt, state, this, try get_name(rt, req, "bytes"));
    const session = try get_name(rt, this, "session");
    if (same(rt, try get_sym(rt, state, session, "kType"), try constant(rt, state, "NGHTTP2_SESSION_CLIENT"))) {
        if (try subscribed(rt, state, "onClientStreamBodyChunkSentChannel")) |channel| {
            const made = object.create_plain_object(rt);
            literal_field(rt, made, "stream", this);
            literal_field(rt, made, "writev", writev);
            literal_field(rt, made, "data", data);
            literal_field(rt, made, "encoding", encoding);
            try publish(rt, channel, made);
        }
    }
    return undefined_value;
}

//
// writeCallback, the arrow [kWriteGeneric] gives the write:
// `(err) => { state.writeErr = err; finishWrite(this); }`.
//
fn write_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try put_name(rt, captured(call, 1), "writeErr", argument(call, 0));
    try finish_write(rt, node_shared.state_of(call), captured(call, 2));
    return undefined_value;
}

//
// _write(data, encoding, cb): one chunk through [kWriteGeneric].
//
fn write_internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try invoke_sym(rt, state, call.this, "kWriteGeneric", &.{ false_value, argument(call, 0), argument(call, 1), argument(call, 2) });
    return undefined_value;
}

//
// _writev(data, cb): the buffered chunks through [kWriteGeneric].
//
fn writev_internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try invoke_sym(rt, state, call.this, "kWriteGeneric", &.{ true_value, argument(call, 0), text(rt, ""), argument(call, 1) });
    return undefined_value;
}

//
// _final(cb): shuts the writable side down once the stream is ready.
//
fn final_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const cb = argument(call, 0);
    if (truthy(try get_name(rt, this, "pending"))) {
        try listen(rt, this, "ready", make_arrow(rt, final_ready_body, "", 0, state, this, cb), true);
        return undefined_value;
    }
    _ = try shutdown_writable(rt, state, this, cb);
    const session = try get_name(rt, this, "session");
    if (same(rt, try get_sym(rt, state, session, "kType"), try constant(rt, state, "NGHTTP2_SESSION_CLIENT"))) {
        if (try subscribed(rt, state, "onClientStreamBodySentChannel")) |channel| {
            const made = object.create_plain_object(rt);
            literal_field(rt, made, "stream", this);
            try publish(rt, channel, made);
        }
    }
    return undefined_value;
}

//
// The arrow _final waits for 'ready' with: `() => this._final(cb)`.
//
fn final_ready_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return invoke_name(rt, captured(call, 1), "_final", &.{captured(call, 2)});
}

//
// _read(nread): starts the handle reading, at once or when the stream is ready, noting
// the first read.
//
fn read_internal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (truthy(try get_name(rt, this, "destroyed"))) {
        _ = try invoke_name(rt, this, "push", &.{null_value});
        return undefined_value;
    }
    const record = try record_of(rt, state, this);
    if (!truthy(try get_name(rt, record, "didRead"))) {
        try put_name(rt, try get_name(rt, this, "_readableState"), "readingMore", false_value);
        try put_name(rt, record, "didRead", true_value);
    }
    if (!truthy(try get_name(rt, this, "pending"))) {
        try stream_on_resume(rt, state, this);
    } else {
        try listen(rt, this, "ready", try shared(rt, state, "streamOnResume"), true);
    }
    return undefined_value;
}

//
// read(n): Duplex's read through `super`, letting the session take more inbound data
// when a chunk came out.
//
fn read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    // super.read(n): the home object is Http2Stream.prototype.
    const home = try shared(rt, state, "streams.Http2StreamPrototype");
    const base = try object.get_prototype_of(rt, home);
    const method = try object.get(rt, base, define.key_of(rt, "read"), call.this);
    const chunk = try function.call(rt, method, call.this, &.{argument(call, 0)});
    if (chunk != null_value) {
        _ = try invoke_sym(rt, state, call.this, "kConsumeInbound", &.{});
    }
    return chunk;
}

//
// [kConsumeInbound](): tells the handle how much inbound data is still queued in the
// stream and its compat request, when that dropped below what was reported, so the
// session can open its flow-control window again.
//
fn consume_inbound_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return undefined_value;
    }
    const record = try record_of(rt, state, this);
    var remaining = try call_shared(rt, state, "getQueuedDataSize", undefined_value, &.{this});
    const request = try get_sym(rt, state, this, "kRequest");
    if (!value_module.is_nullish(request) and !truthy(try get_name(rt, request, "destroyed"))) {
        remaining = try operators.add(rt, remaining, try call_shared(rt, state, "getQueuedDataSize", undefined_value, &.{request}));
    }
    if (try operators.compare(rt, .greater_equal, remaining, try get_name(rt, record, "inboundDataUnreported"))) {
        return undefined_value;
    }
    const handle = try get_sym(rt, state, this, "kHandle");
    if (!value_module.is_nullish(handle)) {
        _ = try invoke_name(rt, handle, "consumeInbound", &.{remaining});
    }
    try put_name(rt, record, "inboundDataUnreported", remaining);
    return undefined_value;
}

//
// sendTrailers(headers): checks the stream can send trailers, validates and builds them,
// and sends them with setImmediate.
//
fn send_trailers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var headers = argument(call, 0);
    if (truthy(try get_name(rt, this, "destroyed")) or truthy(try get_name(rt, this, "closed"))) {
        return throw_coded(rt, state, "ERR_HTTP2_INVALID_STREAM", &.{});
    }
    if (truthy(try get_sym(rt, state, this, "kSentTrailers"))) {
        return throw_coded(rt, state, "ERR_HTTP2_TRAILERS_ALREADY_SENT", &.{});
    }
    if (!truthy(try get_name(rt, try record_of(rt, state, this), "trailersReady"))) {
        return throw_coded(rt, state, "ERR_HTTP2_TRAILERS_NOT_READY", &.{});
    }
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ headers, text(rt, "headers") });
    headers = try assign_null_copy(rt, call.callee, headers);
    _ = try invoke_sym(rt, state, this, "kUpdateTimer", &.{});
    const headers_list = try call_shared(rt, state, "buildNgHeaderString", undefined_value, &.{
        headers,
        try shared(rt, state, "assertValidPseudoHeaderTrailer"),
        try get_sym(rt, state, try get_name(rt, this, "session"), "kStrictSingleValueFields"),
    });
    try put_sym(rt, state, this, "kSentTrailers", headers);
    // Send the trailers in setImmediate so we don't do it on nghttp2 stack.
    try set_immediate(rt, state, &.{ try shared(rt, state, "finishSendTrailers"), this, headers_list });
    return undefined_value;
}

//
// close(code = NGHTTP2_NO_ERROR, callback): closes the stream with an RST_STREAM of
// `code`, calling back on 'close'.
//
fn close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var code = argument(call, 0);
    if (code == undefined_value) {
        code = try constant(rt, state, "NGHTTP2_NO_ERROR");
    }
    const callback = argument(call, 1);
    _ = try call_shared(rt, state, "validateInteger", undefined_value, &.{ code, text(rt, "code"), number(0), number(kMaxInt) });
    if (callback != undefined_value) {
        _ = try call_shared(rt, state, "validateFunction", undefined_value, &.{ callback, text(rt, "callback") });
    }
    if (truthy(try get_name(rt, this, "closed"))) {
        return undefined_value;
    }
    if (callback != undefined_value) {
        try listen(rt, this, "close", callback, true);
    }
    try close_stream(rt, state, this, code, number(kSubmitRstStream));
    return undefined_value;
}

//
// _destroy(err, callback), called by destroy(): closes the stream with the code its error
// or its session gives, submitting the RST_STREAM still owed, destroys the handle, settles
// the write in flight, and lets the session destroy itself on the next immediate.
//
fn destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var err = argument(call, 0);
    const callback = argument(call, 1);
    const session = try get_sym(rt, state, this, "kSession");
    const handle = try get_sym(rt, state, this, "kHandle");
    const id = try get_sym(rt, state, this, "kID");
    const record = try record_of(rt, state, this);
    const session_state = try get_sym(rt, state, session, "kState");
    var session_code = try get_name(rt, session_state, "goawayCode");
    if (!truthy(session_code)) {
        session_code = try get_name(rt, session_state, "destroyCode");
    }
    // If a stream has already closed successfully, there is no error
    // to report from this stream, even if the session has errored.
    var code = if (truthy(try get_name(rt, this, "closed"))) try get_name(rt, this, "rstCode") else session_code;
    if (!value_module.is_nullish(err)) {
        if (truthy(session_code)) {
            code = session_code;
        } else if (try operators.instance_of(rt, err, try shared(rt, state, "AbortError"))) {
            // Enables using AbortController to cancel requests with RST code 8.
            code = try constant(rt, state, "NGHTTP2_CANCEL");
        } else {
            code = try constant(rt, state, "NGHTTP2_INTERNAL_ERROR");
        }
    }
    const has_handle = handle != undefined_value;
    if (!truthy(try get_name(rt, this, "closed"))) {
        try close_stream(rt, state, this, code, number(if (has_handle) kForceRstStream else kNoRstStream));
    } else if (try has_flag(rt, record, STREAM_FLAGS_RST_DEFERRED)) {
        // close() deferred the RST_STREAM until 'finish', which will never be
        // emitted now. Submit it here, otherwise nghttp2 keeps the stream open
        // with a data provider that no longer has a stream to read from.
        try clear_flag(rt, record, STREAM_FLAGS_RST_DEFERRED);
        if (has_handle) {
            _ = try invoke_name(rt, handle, "rstStream", &.{code});
        }
    }
    _ = try invoke_name(rt, this, "push", &.{null_value});
    if (has_handle) {
        _ = try invoke_name(rt, handle, "destroy", &.{});
        _ = try node_shared.call_map(rt, try get_name(rt, session_state, "streams"), "delete", &.{id});
    } else {
        _ = try call_set(rt, try get_name(rt, session_state, "pendingStreams"), "delete", &.{this});
    }
    // Adjust the write queue size for accounting
    try add_to(rt, session_state, "writeQueueSize", try get_name(rt, record, "writeQueueSize"), true);
    try put_name(rt, record, "writeQueueSize", number(0));
    // RST code 8 not emitted as an error as its used by clients to signify
    // abort and is already covered by aborted event, also allows more
    // seamless compatibility with http1
    if (value_module.is_nullish(err) and !same(rt, code, try constant(rt, state, "NGHTTP2_NO_ERROR")) and
        !same(rt, code, try constant(rt, state, "NGHTTP2_CANCEL")))
    {
        const binding = try shared(rt, state, "binding");
        const names = try get_name(rt, binding, "nameForErrorCode");
        var name = try get(rt, names, try conversions.to_property_key(rt, code));
        if (!truthy(name)) {
            name = code;
        }
        err = try make_coded(rt, state, "ERR_HTTP2_STREAM_ERROR", &.{name});
    }
    try put_sym(rt, state, this, "kSession", undefined_value);
    try put_sym(rt, state, this, "kHandle", undefined_value);
    // This notifies the session that this stream has been destroyed and
    // gives the session the opportunity to clean itself up. The session
    // will destroy if it has been closed and there are no other open or
    // pending streams. Delay with setImmediate so we don't do it on the
    // nghttp2 stack.
    try set_immediate(rt, state, &.{make_arrow(rt, destroy_immediate_body, "", 0, state, session, undefined_value)});
    if (truthy(err)) {
        const channel_name = if (same(rt, try get_sym(rt, state, session, "kType"), try constant(rt, state, "NGHTTP2_SESSION_CLIENT")))
            "onClientStreamErrorChannel"
        else
            "onServerStreamErrorChannel";
        if (try subscribed(rt, state, channel_name)) |channel| {
            const made = object.create_plain_object(rt);
            literal_field(rt, made, "stream", this);
            literal_field(rt, made, "error", err);
            try publish(rt, channel, made);
        }
    }
    // A write in flight may never get its native completion callback once the
    // stream tears down; settle it so the Writable can clean up.
    if (try get_name(rt, record, "writeCb") != null_value) {
        const write_cb = try get_name(rt, record, "writeCb");
        try put_name(rt, record, "writeCb", null_value);
        try put_name(rt, record, "writePending", number(0));
        _ = try function.call(rt, write_cb, undefined_value, &.{err});
    }
    _ = try function.call(rt, callback, undefined_value, &.{err});
    return undefined_value;
}

//
// The arrow _destroy queues: `() => { session[kMaybeDestroy](); }`.
//
fn destroy_immediate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try invoke_sym(rt, node_shared.state_of(call), captured(call, 1), "kMaybeDestroy", &.{});
    return undefined_value;
}

//
// [kMaybeDestroy](code = NGHTTP2_NO_ERROR): destroys the stream once it has closed and
// its readable side ended, or gracefully closes a server stream that answered without
// reading a request body that may still come.
//
fn maybe_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var code = argument(call, 0);
    if (code == undefined_value) {
        code = try constant(rt, state, "NGHTTP2_NO_ERROR");
    }
    if (!same(rt, code, try constant(rt, state, "NGHTTP2_NO_ERROR"))) {
        _ = try invoke_name(rt, this, "destroy", &.{});
        return undefined_value;
    }
    if (truthy(try get_name(rt, this, "writableFinished"))) {
        if (!truthy(try get_name(rt, this, "readable")) and truthy(try get_name(rt, this, "closed"))) {
            _ = try invoke_name(rt, this, "destroy", &.{});
            return undefined_value;
        }
        // We've submitted a response from our server session, have not attempted
        // to process any incoming data, and have no trailers. If the client may
        // still be sending a request body, gracefully close the stream to stop it.
        // If the request already ended with its headers, there is nothing to stop,
        // and closing early could reset the stream before END_STREAM is sent.
        const record = try record_of(rt, state, this);
        if (truthy(try get_name(rt, this, "headersSent")) and
            truthy(try get_sym(rt, state, this, "kSession")) and
            same(rt, try get_sym(rt, state, try get_sym(rt, state, this, "kSession"), "kType"), try constant(rt, state, "NGHTTP2_SESSION_SERVER")) and
            !try has_flag(rt, record, STREAM_FLAGS_HAS_TRAILERS) and
            !truthy(try get_name(rt, record, "didRead")) and
            try get_name(rt, this, "readableFlowing") == null_value and
            !truthy(try get_name(rt, this, "endAfterHeaders")))
        {
            // By using setImmediate we allow pushStreams to make it through
            // before the stream is officially closed. This prevents a bug
            // in most browsers where those pushStreams would be rejected.
            try set_immediate(rt, state, &.{ try shared(rt, state, "callStreamClose"), this });
        }
    }
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// core.js: callTimeout to afterOpen.
// ---------------------------------------------------------------------------------------

//
// callTimeout(self, session): emits 'timeout' unless a write is still making progress,
// in which case the timer is restarted.
//
fn call_timeout(rt: *Runtime, state: Value, self: Value, session: Value) Thrown!void {
    // If the session is destroyed, this should never actually be invoked,
    // but just in case...
    if (truthy(try get_name(rt, self, "destroyed"))) {
        return;
    }
    // This checks whether a write is currently in progress and also whether
    // that write is actually sending data across the write. The kHandle
    // stored `chunksSentSinceLastWrite` is only updated when a timeout event
    // happens, meaning that if a write is ongoing it should never equal the
    // newly fetched, updated value.
    if (try greater(rt, try get_name(rt, try record_of(rt, state, self), "writeQueueSize"), number(0))) {
        const handle = try get_optional(rt, session, try shared(rt, state, "kHandle"));
        const chunks_sent = if (handle != undefined_value) try get_name(rt, handle, "chunksSentSinceLastWrite") else null_value;
        if (chunks_sent != null_value and !same(rt, chunks_sent, try invoke_name(rt, handle, "updateChunksSent", &.{}))) {
            _ = try invoke_sym(rt, state, self, "kUpdateTimer", &.{});
            return;
        }
    }
    try emit(rt, self, "timeout", &.{});
}

fn call_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try call_timeout(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1));
    return undefined_value;
}

//
// callStreamClose(stream): stream.close().
//
fn call_stream_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try invoke_name(rt, argument(call, 0), "close", &.{});
    return undefined_value;
}

//
// Makes `{ headers, statusCode }` or, with a list, `{ headers, headersList, statusCode }`.
//
fn headers_result(rt: *Runtime, headers: Value, headers_list: ?Value, status_code: Value) Value {
    const made = object.create_plain_object(rt);
    literal_field(rt, made, "headers", headers);
    if (headers_list) |list| {
        literal_field(rt, made, "headersList", list);
    }
    literal_field(rt, made, "statusCode", status_code);
    return made;
}

//
// prepareResponseHeaders(stream, headersParam, options): prepares the response headers
// given as an array (kept as the stream's raw headers) or an object (kept as its sent
// headers) and builds the header list for nghttp2.
//
fn prepare_response_headers(rt: *Runtime, state: Value, stream: Value, headers_param: Value, options: Value) Thrown!Value {
    var prepared: Value = undefined;
    if (is_array(headers_param)) {
        prepared = try prepare_response_headers_array(rt, state, headers_param, options);
        try put_sym(rt, state, stream, "kRawHeaders", try get_name(rt, prepared, "headers"));
    } else {
        prepared = try prepare_response_headers_object(rt, state, headers_param, options);
        try put_sym(rt, state, stream, "kSentHeaders", try get_name(rt, prepared, "headers"));
    }
    const headers = try get_name(rt, prepared, "headers");
    const status_code = try get_name(rt, prepared, "statusCode");
    const headers_list = try call_shared(rt, state, "buildNgHeaderString", undefined_value, &.{
        headers,
        try shared(rt, state, "assertValidPseudoHeaderResponse"),
        try get_sym(rt, state, try get_name(rt, stream, "session"), "kStrictSingleValueFields"),
    });
    return headers_result(rt, headers, headers_list, status_code);
}

fn prepare_response_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return prepare_response_headers(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), argument(call, 2));
}

//
// Returns utcDate() of node's internal/http: the current time as toUTCString gives it.
// Departure: node caches the text for the rest of the second; it is the same text.
//
fn utc_date(rt: *Runtime) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .date_constructor);
    const now = try function.construct(rt, constructor, &.{}, constructor);
    return invoke_name(rt, now, "toUTCString", &.{});
}

//
// Returns whether `options.sendDate == null || options.sendDate`.
//
fn wants_date(rt: *Runtime, options: Value) Thrown!bool {
    const send_date = try get_name(rt, options, "sendDate");
    return value_module.is_nullish(send_date) or truthy(send_date);
}

//
// prepareResponseHeadersObject(oldHeaders, options): copies the headers to a
// null-prototype object, defaults :status to 200 and adds a date header unless one was
// given or sendDate is off, then validates them.
//
fn prepare_response_headers_object(rt: *Runtime, state: Value, old_headers: Value, options: Value) Thrown!Value {
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{
        old_headers,
        text(rt, "headers"),
        array.create_array_from(rt, &.{ text(rt, "Object"), text(rt, "Array") }),
    });
    const headers = null_object(rt);
    var status_code = undefined_value;
    var has_date = false;
    const status_key = try constant(rt, state, "HTTP2_HEADER_STATUS");
    const date_key = try constant(rt, state, "HTTP2_HEADER_DATE");
    if (!value_module.is_nullish(old_headers)) {
        // This loop is here for performance reason. Do not change.
        // The :status and date fields are picked up while copying so they do
        // not have to be looked up again on the null-prototype copy.
        const keys = try for_in_keys(rt, old_headers);
        var index: u64 = 0;
        while (index < array.length_of(keys)) : (index += 1) {
            const key = try node_shared.array_at(rt, keys, index);
            if (try has_own(rt, old_headers, key)) {
                const value = try get(rt, old_headers, key);
                try put(rt, headers, key, value);
                if (same(rt, key, status_key)) {
                    status_code = value;
                } else if (same(rt, key, date_key)) {
                    has_date = !value_module.is_nullish(value);
                }
            }
        }
        try put_sym(rt, state, headers, "kSensitiveHeaders", try get_sym(rt, state, old_headers, "kSensitiveHeaders"));
    }
    status_code = try or_zero(rt, status_code);
    if (!truthy(status_code)) {
        status_code = try constant(rt, state, "HTTP_STATUS_OK");
    }
    try put(rt, headers, status_key, status_code);
    if (!has_date and try wants_date(rt, options)) {
        try put(rt, headers, date_key, try utc_date(rt));
    }
    try validate_prepared_response_headers(rt, state, headers, status_code);
    return headers_result(rt, headers, null, status_code);
}

fn prepare_response_headers_object_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return prepare_response_headers_object(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1));
}

//
// Returns the keys `for (const key in value)` visits, in its order: the enumerable string
// keys of the object and its prototypes, each name once.
//
fn for_in_keys(rt: *Runtime, value: Value) Thrown!Value {
    const keys = array.create_array(rt, 0);
    const seen = try node_shared.make_map(rt);
    var current = try conversions.to_object(rt, value);
    while (value_module.is_object(current)) {
        const own_keys = try object.own_property_keys(rt, current);
        for (object.keys_of(own_keys)) |key| {
            if (value_module.is_symbol(key)) {
                continue;
            }
            if (truthy(try node_shared.call_map(rt, seen, "has", &.{key}))) {
                continue;
            }
            var descriptor: PropertyDescriptor = .{};
            if (!try object.get_own_property(rt, current, key, &descriptor)) {
                continue;
            }
            _ = try node_shared.call_map(rt, seen, "set", &.{ key, true_value });
            if (descriptor.fields & object.descriptor_field.enumerable != 0) {
                array.append(rt, keys, try conversions.to_string(rt, key));
            }
        }
        current = try object.get_prototype_of(rt, current);
    }
    return keys;
}

//
// prepareResponseHeadersArray(headers, options): finds :status and date in the raw
// header pairs, adds :status 200 at the front and a date at the end when missing, and
// validates them.
//
fn prepare_response_headers_array(rt: *Runtime, state: Value, headers: Value, options: Value) Thrown!Value {
    var status_code = undefined_value;
    var is_date_set = false;
    const status_key = try constant(rt, state, "HTTP2_HEADER_STATUS");
    const date_key = try constant(rt, state, "HTTP2_HEADER_DATE");
    var index: f64 = 0;
    while (index < try length_of(rt, headers)) : (index += 2) {
        const header = try invoke_name(rt, try get(rt, headers, object.key_from_number(rt, index)), "toLowerCase", &.{});
        const value = try get(rt, headers, object.key_from_number(rt, index + 1));
        if (same(rt, header, status_key)) {
            status_code = try or_zero(rt, value);
        } else if (same(rt, header, date_key)) {
            is_date_set = true;
        }
    }
    if (!truthy(status_code)) {
        status_code = try constant(rt, state, "HTTP_STATUS_OK");
        _ = try invoke_name(rt, headers, "unshift", &.{ status_key, status_code });
    }
    if (!is_date_set and try wants_date(rt, options)) {
        _ = try invoke_name(rt, headers, "push", &.{ date_key, try utc_date(rt) });
    }
    try validate_prepared_response_headers(rt, state, headers, status_code);
    return headers_result(rt, headers, null, status_code);
}

fn prepare_response_headers_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return prepare_response_headers_array(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1));
}

//
// validatePreparedResponseHeaders(headers, statusCode): the status must be 200 to 599,
// stricter than HTTP/1 on purpose, and headers[http2.neverIndex] must be an array when
// set.
//
fn validate_prepared_response_headers(rt: *Runtime, state: Value, headers: Value, status_code: Value) Thrown!void {
    if (try less(rt, status_code, number(200)) or try greater(rt, status_code, number(599))) {
        return throw_coded(rt, state, "ERR_HTTP2_STATUS_INVALID", &.{status_code});
    }
    const never_index = try get_sym(rt, state, headers, "kSensitiveHeaders");
    if (never_index != undefined_value and !is_array(never_index)) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "headers[http2.neverIndex]"), never_index });
    }
}

fn validate_prepared_response_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try validate_prepared_response_headers(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1));
    return undefined_value;
}

//
// onFileUnpipe() (`this` is the StreamPipe): closes the file once the pipe ends, when the
// stream owns it, or releases the descriptor otherwise.
//
fn on_file_unpipe_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const stream = try get_sym(rt, state, try get_name(rt, this, "sink"), "kOwner");
    if (truthy(try get_name(rt, stream, "ownsFd"))) {
        const closing = try invoke_name(rt, try get_name(rt, this, "source"), "close", &.{});
        const destroy = try bind(rt, try get_name(rt, stream, "destroy"), stream, &.{});
        _ = try invoke_name(rt, closing, "catch", &.{destroy});
    } else {
        _ = try invoke_name(rt, try get_name(rt, this, "source"), "releaseFD", &.{});
    }
    return undefined_value;
}

//
// onPipedFileHandleRead() (`this` is the FileHandle): only called once the pipe has
// returned control, so it only handles errors and EOF: a read error closes the stream
// with NGHTTP2_INTERNAL_ERROR.
//
fn on_piped_file_handle_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const err = try stream_base_get(rt, state, "kReadBytesOrError");
    if (try less(rt, err, number(0)) and !same(rt, err, try shared(rt, state, "UV_EOF"))) {
        _ = try invoke_name(rt, try get_name(rt, call.this, "stream"), "close", &.{try constant(rt, state, "NGHTTP2_INTERNAL_ERROR")});
    }
    return undefined_value;
}

//
// buildNgHeaderString(headers, assertValidPseudoHeaderResponse,
// self.session[kStrictSingleValueFields]), the call processRespondWithFD's try covers.
//
fn build_response_header_list(rt: *Runtime, state: Value, self: Value, headers: Value) Thrown!Value {
    return call_shared(rt, state, "buildNgHeaderString", undefined_value, &.{
        headers,
        try shared(rt, state, "assertValidPseudoHeaderResponse"),
        try get_sym(rt, state, try get_name(rt, self, "session"), "kStrictSingleValueFields"),
    });
}

//
// processRespondWithFD(self, fd, headers, offset = 0, length = -1, streamOptions = 0):
// sends the headers, closes the writable side as far as the stream machinery is
// concerned, and starts piping the file to the handle.
//
fn process_respond_with_fd(
    rt: *Runtime,
    state: Value,
    self: Value,
    fd: Value,
    headers: Value,
    offset_given: Value,
    length_given: Value,
    stream_options_given: Value,
) Thrown!void {
    const offset = if (offset_given == undefined_value) number(0) else offset_given;
    const length = if (length_given == undefined_value) number(-1) else length_given;
    const stream_options = if (stream_options_given == undefined_value) number(0) else stream_options_given;
    try set_flag(rt, try record_of(rt, state, self), STREAM_FLAGS_HEADERS_SENT);
    const headers_list = build_response_header_list(rt, state, self, headers) catch {
        const thrown = promise.take_exception(rt);
        if (truthy(try get_name(rt, self, "ownsFd"))) {
            _ = try call_shared(rt, state, "tryClose", undefined_value, &.{fd});
        }
        _ = try invoke_name(rt, self, "destroy", &.{thrown});
        return;
    };
    try put_sym(rt, state, self, "kSentHeaders", headers);
    // Close the writable side of the stream, but only as far as the writable
    // stream implementation is concerned.
    try put_name(rt, self, "_final", null_value);
    _ = try invoke_name(rt, self, "end", &.{});
    const ret = try invoke_name(rt, try get_sym(rt, state, self, "kHandle"), "respond", &.{ headers_list, stream_options });
    if (try less(rt, ret, number(0))) {
        if (truthy(try get_name(rt, self, "ownsFd"))) {
            _ = try call_shared(rt, state, "tryClose", undefined_value, &.{fd});
        }
        const nghttp_error = try shared(rt, state, "NghttpError");
        _ = try invoke_name(rt, self, "destroy", &.{try function.construct(rt, nghttp_error, &.{ret}, nghttp_error)});
        return;
    }
    // defaultTriggerAsyncIdScope(self[async_id_symbol], startFilePipe, self, fd, offset,
    // length). Departure: jsn keeps no trigger async id, so startFilePipe runs directly.
    _ = try get_sym(rt, state, self, "async_id_symbol");
    try start_file_pipe(rt, state, self, fd, offset, length);
}

fn process_respond_with_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try process_respond_with_fd(
        rt,
        node_shared.state_of(call),
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
        argument(call, 4),
        argument(call, 5),
    );
    return undefined_value;
}

//
// startFilePipe(self, fd, offset, length): pipes a FileHandle reading the descriptor into
// the stream's handle.
//
fn start_file_pipe(rt: *Runtime, state: Value, self: Value, fd: Value, offset: Value, length: Value) Thrown!void {
    const file_handle = try shared(rt, state, "FileHandle");
    const handle = try function.construct(rt, file_handle, &.{ fd, offset, length }, file_handle);
    try put_name(rt, handle, "onread", try shared(rt, state, "onPipedFileHandleRead"));
    try put_name(rt, handle, "stream", self);
    const stream_pipe = try shared(rt, state, "StreamPipe");
    const pipe = try function.construct(rt, stream_pipe, &.{ handle, try get_sym(rt, state, self, "kHandle") }, stream_pipe);
    try put_name(rt, pipe, "onunpipe", try shared(rt, state, "onFileUnpipe"));
    _ = try invoke_name(rt, pipe, "start", &.{});
    // Exact length of the file doesn't matter here, since the
    // stream is closing anyway - just use 1 to signify that
    // a write does exist
    try track_write_state(rt, state, self, number(1));
}

fn start_file_pipe_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try start_file_pipe(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), argument(call, 2), argument(call, 3));
    return undefined_value;
}

//
// Makes `{ offset: options.offset ?? 0, length: options.length ?? -1 }` as doSendFD and
// doSendFileFD do, with undefined as the only missing value.
//
fn stat_options_of(rt: *Runtime, options: Value) Thrown!Value {
    const made = object.create_plain_object(rt);
    const offset = try get_name(rt, options, "offset");
    literal_field(rt, made, "offset", if (offset != undefined_value) try get_name(rt, options, "offset") else number(0));
    const length = try get_name(rt, options, "length");
    literal_field(rt, made, "length", if (length != undefined_value) try get_name(rt, options, "length") else number(-1));
    return made;
}

//
// doSendFD(session, options, fd, headers, streamOptions, err, stat) (`this` is the
// stream): fstat's callback for respondWithFD with a statCheck: runs the check and
// responds from the descriptor unless it cancelled or another response was sent.
//
fn do_send_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const options = argument(call, 1);
    const fd = argument(call, 2);
    const headers = argument(call, 3);
    const stream_options = argument(call, 4);
    const err = argument(call, 5);
    const stat = argument(call, 6);
    if (truthy(err)) {
        _ = try invoke_name(rt, this, "destroy", &.{err});
        return undefined_value;
    }
    // This can happen if the stream is destroyed or closed while we are waiting
    // for the file descriptor to be opened or the stat call to be completed.
    // In either case, we do not want to continue because the we are shutting
    // down and should not attempt to send any data.
    if (truthy(try get_name(rt, this, "destroyed")) or truthy(try get_name(rt, this, "closed"))) {
        _ = try invoke_name(rt, this, "destroy", &.{try make_coded(rt, state, "ERR_HTTP2_INVALID_STREAM", &.{})});
        return undefined_value;
    }
    const stat_options = try stat_options_of(rt, options);
    // options.statCheck is a user-provided function that can be used to
    // verify stat values, override or set headers, or even cancel the
    // response operation. If statCheck explicitly returns false, the
    // response is canceled. The user code may also send a separate type
    // of response so check again for the HEADERS_SENT flag
    if (is_function(try get_name(rt, options, "statCheck")) and
        try invoke_name(rt, try get_name(rt, options, "statCheck"), "call", &.{ this, stat, headers, stat_options }) == false_value)
    {
        return undefined_value;
    }
    if (try has_flag(rt, try record_of(rt, state, this), STREAM_FLAGS_HEADERS_SENT)) {
        return undefined_value;
    }
    try process_respond_with_fd(
        rt,
        state,
        this,
        fd,
        headers,
        try or_zero(rt, try get_name(rt, stat_options, "offset")),
        try or_zero(rt, try get_name(rt, stat_options, "length")),
        stream_options,
    );
    return undefined_value;
}

//
// Reports `err` to options.onError when it is set, else destroys the stream with it.
//
fn report_send_error(rt: *Runtime, this: Value, on_error: Value, err: Value) Thrown!void {
    if (truthy(on_error)) {
        _ = try function.call(rt, on_error, undefined_value, &.{err});
    } else {
        _ = try invoke_name(rt, this, "destroy", &.{err});
    }
}

//
// doSendFileFD(session, options, fd, headers, streamOptions, err, stat) (`this` is the
// stream): fstat's callback for respondWithFile: refuses a directory or an offset or
// length on a file that cannot seek, runs the statCheck, sets content-length for a
// regular file, and responds from the descriptor.
//
fn do_send_file_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const options = argument(call, 1);
    const fd = argument(call, 2);
    const headers = argument(call, 3);
    const stream_options = argument(call, 4);
    const err = argument(call, 5);
    const stat = argument(call, 6);
    const on_error = try get_name(rt, options, "onError");
    if (truthy(err)) {
        _ = try call_shared(rt, state, "tryClose", undefined_value, &.{fd});
        try report_send_error(rt, this, on_error, err);
        return undefined_value;
    }
    if (!truthy(try invoke_name(rt, stat, "isFile", &.{}))) {
        const is_directory = truthy(try invoke_name(rt, stat, "isDirectory", &.{}));
        if (try get_name(rt, options, "offset") != undefined_value or
            try greater(rt, try get_name(rt, options, "offset"), number(0)) or
            try get_name(rt, options, "length") != undefined_value or
            try operators.compare(rt, .greater_equal, try get_name(rt, options, "length"), number(0)) or
            is_directory)
        {
            const failure = if (is_directory)
                try make_coded(rt, state, "ERR_HTTP2_SEND_FILE", &.{})
            else
                try make_coded(rt, state, "ERR_HTTP2_SEND_FILE_NOSEEK", &.{});
            _ = try call_shared(rt, state, "tryClose", undefined_value, &.{fd});
            try report_send_error(rt, this, on_error, failure);
            return undefined_value;
        }
        try put_name(rt, options, "offset", number(-1));
        try put_name(rt, options, "length", number(-1));
    }
    if (truthy(try get_name(rt, this, "destroyed")) or truthy(try get_name(rt, this, "closed"))) {
        _ = try call_shared(rt, state, "tryClose", undefined_value, &.{fd});
        _ = try invoke_name(rt, this, "destroy", &.{try make_coded(rt, state, "ERR_HTTP2_INVALID_STREAM", &.{})});
        return undefined_value;
    }
    const stat_options = try stat_options_of(rt, options);
    // options.statCheck is a user-provided function that can be used to
    // verify stat values, override or set headers, or even cancel the
    // response operation. If statCheck explicitly returns false, the
    // response is canceled. The user code may also send a separate type
    // of response so check again for the HEADERS_SENT flag
    if ((is_function(try get_name(rt, options, "statCheck")) and
        try invoke_name(rt, try get_name(rt, options, "statCheck"), "call", &.{ this, stat, headers }) == false_value) or
        try has_flag(rt, try record_of(rt, state, this), STREAM_FLAGS_HEADERS_SENT))
    {
        _ = try call_shared(rt, state, "tryClose", undefined_value, &.{fd});
        return undefined_value;
    }
    if (truthy(try invoke_name(rt, stat, "isFile", &.{}))) {
        const size = try get_name(rt, stat, "size");
        const offset = try conversions.to_number(rt, try get_name(rt, stat_options, "offset"));
        const remaining = try operators.numeric(rt, .subtract, size, number(offset));
        const length = try get_name(rt, stat_options, "length");
        var updated: Value = undefined;
        if (try less(rt, length, number(0))) {
            updated = remaining;
        } else {
            // MathMin(stat.size - (+statOptions.offset), statOptions.length)
            const first = try conversions.to_number(rt, remaining);
            const second = try conversions.to_number(rt, length);
            updated = number(math_min(first, second));
        }
        try put_name(rt, stat_options, "length", updated);
        try put(rt, headers, try constant(rt, state, "HTTP2_HEADER_CONTENT_LENGTH"), try get_name(rt, stat_options, "length"));
    }
    try process_respond_with_fd(
        rt,
        state,
        this,
        fd,
        headers,
        try or_zero(rt, try get_name(rt, options, "offset")),
        try or_zero(rt, try get_name(rt, stat_options, "length")),
        stream_options,
    );
    return undefined_value;
}

//
// Math.min of two numbers: NaN when either is, and -0 before +0.
//
fn math_min(first: f64, second: f64) f64 {
    if (std.math.isNan(first) or std.math.isNan(second)) {
        return std.math.nan(f64);
    }
    if (first == 0 and second == 0) {
        return if (std.math.signbit(first)) first else second;
    }
    return @min(first, second);
}

//
// afterOpen(session, options, headers, streamOptions, err, fd) (`this` is the stream):
// fs.open's callback for respondWithFile: reports an open error, closes the file again
// when the stream went away meanwhile, else keeps the descriptor and fstats it.
//
fn after_open_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const session = argument(call, 0);
    const options = argument(call, 1);
    const headers = argument(call, 2);
    const stream_options = argument(call, 3);
    const err = argument(call, 4);
    const fd = argument(call, 5);
    const record = try record_of(rt, state, this);
    const on_error = try get_name(rt, options, "onError");
    if (truthy(err)) {
        try report_send_error(rt, this, on_error, err);
        return undefined_value;
    }
    if (truthy(try get_name(rt, this, "destroyed")) or truthy(try get_name(rt, this, "closed"))) {
        _ = try call_shared(rt, state, "tryClose", undefined_value, &.{fd});
        return undefined_value;
    }
    try put_name(rt, record, "fd", fd);
    const fs = try shared(rt, state, "fs");
    const callback = try bind(rt, try shared(rt, state, "doSendFileFD"), this, &.{ session, options, fd, headers, stream_options });
    _ = try invoke_name(rt, fs, "fstat", &.{ fd, callback });
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// class ServerHttp2Stream extends Http2Stream.
// ---------------------------------------------------------------------------------------

//
// constructor(session, handle, id, options, headers): a stream the server received or
// pushed, initialised with its id and handle, keeping the request's scheme and
// authority for push streams.
//
fn server_stream_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ServerHttp2Stream");
    const state = node_shared.state_of(call);
    const session = argument(call, 0);
    const handle = argument(call, 1);
    const id = argument(call, 2);
    const options = argument(call, 3);
    const headers = argument(call, 4);
    const parent = try object.get_prototype_of(rt, call.callee);
    const this = try function.construct(rt, parent, &.{ session, options }, call.new_target);
    try put_name(rt, handle, "owner", this);
    _ = try invoke_sym(rt, state, this, "kInit", &.{ id, handle });
    try put_sym(rt, state, this, "kProtocol", try get(rt, headers, try constant(rt, state, "HTTP2_HEADER_SCHEME")));
    try put_sym(rt, state, this, "kAuthority", try call_shared(rt, state, "getAuthority", undefined_value, &.{headers}));
    return this;
}

//
// get pushAllowed(): whether the stream and its session are open and the peer accepts
// push streams, as the && chain gives it.
//
fn push_allowed_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return false_value;
    }
    if (truthy(try get_name(rt, this, "closed"))) {
        return false_value;
    }
    if (truthy(try get_name(rt, try get_name(rt, this, "session"), "closed"))) {
        return false_value;
    }
    if (truthy(try get_name(rt, try get_name(rt, this, "session"), "destroyed"))) {
        return false_value;
    }
    const settings = try get_name(rt, try get_sym(rt, state, this, "kSession"), "remoteSettings");
    return get_name(rt, settings, "enablePush");
}

//
// pushStream(headers, options, callback): opens a push stream with a PUSH_PROMISE, filling
// in :method, :authority, :scheme and :path, and calls back on the next tick with the new
// stream or the error.
//
fn push_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var headers = argument(call, 0);
    var options = argument(call, 1);
    var callback = argument(call, 2);
    if (!truthy(try get_name(rt, this, "pushAllowed"))) {
        return throw_coded(rt, state, "ERR_HTTP2_PUSH_DISABLED", &.{});
    }
    const parity = try operators.numeric(rt, .remainder, try get_sym(rt, state, this, "kID"), number(2));
    if (same(rt, parity, number(0))) {
        return throw_coded(rt, state, "ERR_HTTP2_NESTED_PUSH", &.{});
    }
    const session = try get_sym(rt, state, this, "kSession");
    _ = try invoke_sym(rt, state, this, "kUpdateTimer", &.{});
    if (is_function(options)) {
        callback = options;
        options = undefined_value;
    }
    _ = try call_shared(rt, state, "validateFunction", undefined_value, &.{ callback, text(rt, "callback") });
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ options, text(rt, "options") });
    options = try spread_copy(rt, options);
    try put_name(rt, options, "endStream", value_module.from_boolean(truthy(try get_name(rt, options, "endStream"))));
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ headers, text(rt, "headers") });
    headers = try assign_null_copy(rt, call.callee, headers);
    const method_key = try constant(rt, state, "HTTP2_HEADER_METHOD");
    const scheme_key = try constant(rt, state, "HTTP2_HEADER_SCHEME");
    const path_key = try constant(rt, state, "HTTP2_HEADER_PATH");
    if (try get(rt, headers, method_key) == undefined_value) {
        try put(rt, headers, method_key, try constant(rt, state, "HTTP2_METHOD_GET"));
    }
    if (try call_shared(rt, state, "getAuthority", undefined_value, &.{headers}) == undefined_value) {
        try put(rt, headers, try constant(rt, state, "HTTP2_HEADER_AUTHORITY"), try get_sym(rt, state, this, "kAuthority"));
    }
    if (try get(rt, headers, scheme_key) == undefined_value) {
        try put(rt, headers, scheme_key, try get_sym(rt, state, this, "kProtocol"));
    }
    if (try get(rt, headers, path_key) == undefined_value) {
        try put(rt, headers, path_key, text(rt, "/"));
    }
    var head_request = false;
    if (same(rt, try get(rt, headers, method_key), try constant(rt, state, "HTTP2_METHOD_HEAD"))) {
        try put_name(rt, options, "endStream", true_value);
        head_request = true;
    }
    const headers_list = try call_shared(rt, state, "buildNgHeaderString", undefined_value, &.{
        headers,
        try shared(rt, state, "assertValidPseudoHeader"),
        try get_sym(rt, state, try get_name(rt, this, "session"), "kStrictSingleValueFields"),
    });
    const stream_options = if (truthy(try get_name(rt, options, "endStream")))
        try constant(rt, state, "STREAM_OPTION_EMPTY_PAYLOAD")
    else
        number(0);
    const ret = try invoke_name(rt, try get_sym(rt, state, this, "kHandle"), "pushPromise", &.{ headers_list, stream_options });
    if (value_module.is_number(ret)) {
        var err: Value = undefined;
        if (same(rt, ret, try constant(rt, state, "NGHTTP2_ERR_STREAM_ID_NOT_AVAILABLE"))) {
            err = try make_coded(rt, state, "ERR_HTTP2_OUT_OF_STREAMS", &.{});
        } else if (same(rt, ret, try constant(rt, state, "NGHTTP2_ERR_STREAM_CLOSED"))) {
            err = try make_coded(rt, state, "ERR_HTTP2_INVALID_STREAM", &.{});
        } else {
            const nghttp_error = try shared(rt, state, "NghttpError");
            err = try function.construct(rt, nghttp_error, &.{ret}, nghttp_error);
        }
        try next_tick(rt, state, &.{ callback, err });
        return undefined_value;
    }
    const id = try invoke_name(rt, ret, "id", &.{});
    const server_stream = try shared(rt, state, "ServerHttp2Stream");
    const stream = try function.construct(rt, server_stream, &.{ session, ret, id, options, headers }, server_stream);
    try put_sym(rt, state, stream, "kSentHeaders", headers);
    _ = try invoke_name(rt, stream, "push", &.{null_value});
    if (truthy(try get_name(rt, options, "endStream"))) {
        _ = try invoke_name(rt, stream, "end", &.{});
    }
    if (head_request) {
        try set_flag(rt, try record_of(rt, state, stream), STREAM_FLAGS_HEAD_REQUEST);
    }
    const pair = array.create_array_from(rt, &.{ headers, callback });
    try next_tick(rt, state, &.{make_arrow(rt, push_stream_tick_body, "", 0, state, stream, pair)});
    if (try subscribed(rt, state, "onServerStreamCreatedChannel")) |channel| {
        const made = object.create_plain_object(rt);
        literal_field(rt, made, "stream", stream);
        literal_field(rt, made, "headers", headers);
        try publish(rt, channel, made);
    }
    return undefined_value;
}

//
// The arrow pushStream runs on the next tick: publishes the server stream start and calls
// back with the push stream, its headers and flags 0.
//
fn push_stream_tick_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = captured(call, 1);
    const pair = captured(call, 2);
    const headers = try node_shared.array_at(rt, pair, 0);
    const callback = try node_shared.array_at(rt, pair, 1);
    if (try subscribed(rt, state, "onServerStreamStartChannel")) |channel| {
        const made = object.create_plain_object(rt);
        literal_field(rt, made, "stream", stream);
        literal_field(rt, made, "headers", headers);
        try publish(rt, channel, made);
    }
    _ = try function.call(rt, callback, undefined_value, &.{ null_value, stream, headers, number(0) });
    return undefined_value;
}

//
// Throws ERR_HTTP2_INVALID_STREAM when the stream is destroyed or closed, and
// `sent_error` when its headers were sent, as the respond methods begin.
//
fn check_can_respond(rt: *Runtime, state: Value, this: Value, sent_error: []const u8) Thrown!void {
    if (truthy(try get_name(rt, this, "destroyed")) or truthy(try get_name(rt, this, "closed"))) {
        return throw_coded(rt, state, "ERR_HTTP2_INVALID_STREAM", &.{});
    }
    if (truthy(try get_name(rt, this, "headersSent"))) {
        return throw_coded(rt, state, sent_error, &.{});
    }
}

//
// respond(headersParam, options): sends the response headers, ending the writable side
// when the response has no payload.
//
fn respond_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const headers_param = argument(call, 0);
    var options = argument(call, 1);
    try check_can_respond(rt, state, this, "ERR_HTTP2_HEADERS_SENT");
    const record = try record_of(rt, state, this);
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ options, text(rt, "options") });
    // The options are only read, never mutated, so the user-provided object
    // can be used directly instead of copying it.
    if (value_module.is_nullish(options)) {
        options = try shared(rt, state, "kEmptyObject");
    }
    _ = try invoke_sym(rt, state, this, "kUpdateTimer", &.{});
    const end_stream = truthy(try get_name(rt, options, "endStream"));
    var stream_options = number(0);
    if (end_stream) {
        stream_options = try operators.numeric(rt, .bitwise_or, stream_options, try constant(rt, state, "STREAM_OPTION_EMPTY_PAYLOAD"));
    }
    if (truthy(try get_name(rt, options, "waitForTrailers"))) {
        stream_options = try operators.numeric(rt, .bitwise_or, stream_options, try constant(rt, state, "STREAM_OPTION_GET_TRAILERS"));
        try set_flag(rt, record, STREAM_FLAGS_HAS_TRAILERS);
    }
    const prepared = try prepare_response_headers(rt, state, this, headers_param, options);
    const headers = try get_name(rt, prepared, "headers");
    const headers_list = try get_name(rt, prepared, "headersList");
    const status_code = try get_name(rt, prepared, "statusCode");
    try set_flag(rt, record, STREAM_FLAGS_HEADERS_SENT);
    // Close the writable side if the endStream option is set or status
    // is one of known codes with no payload, or it's a head request
    if (end_stream or
        same(rt, status_code, try constant(rt, state, "HTTP_STATUS_NO_CONTENT")) or
        same(rt, status_code, try constant(rt, state, "HTTP_STATUS_RESET_CONTENT")) or
        same(rt, status_code, try constant(rt, state, "HTTP_STATUS_NOT_MODIFIED")) or
        try get_name(rt, this, "headRequest") == true_value)
    {
        _ = try invoke_name(rt, this, "end", &.{});
    }
    const ret = try invoke_name(rt, try get_sym(rt, state, this, "kHandle"), "respond", &.{ headers_list, stream_options });
    if (try less(rt, ret, number(0))) {
        const nghttp_error = try shared(rt, state, "NghttpError");
        _ = try invoke_name(rt, this, "destroy", &.{try function.construct(rt, nghttp_error, &.{ret}, nghttp_error)});
    } else if (try subscribed(rt, state, "onServerStreamFinishChannel")) |channel| {
        // No point in running this if the respond() call above fails because
        // that would mean that it is an invalid call.
        const made = object.create_plain_object(rt);
        literal_field(rt, made, "stream", this);
        literal_field(rt, made, "headers", headers);
        literal_field(rt, made, "flags", try get_name(rt, record, "flags"));
        try publish(rt, channel, made);
    }
    return undefined_value;
}

//
// Checks the offset, length and statCheck options of respondWithFD and respondWithFile,
// and sets the trailers option, returning the stream options.
//
fn check_fd_options(rt: *Runtime, state: Value, this: Value, options: Value) Thrown!Value {
    const offset = try get_name(rt, options, "offset");
    if (offset != undefined_value and !value_module.is_number(try get_name(rt, options, "offset"))) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "options.offset"), try get_name(rt, options, "offset") });
    }
    const length = try get_name(rt, options, "length");
    if (length != undefined_value and !value_module.is_number(try get_name(rt, options, "length"))) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "options.length"), try get_name(rt, options, "length") });
    }
    const stat_check = try get_name(rt, options, "statCheck");
    if (stat_check != undefined_value and !is_function(try get_name(rt, options, "statCheck"))) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "options.statCheck"), try get_name(rt, options, "statCheck") });
    }
    var stream_options = number(0);
    if (truthy(try get_name(rt, options, "waitForTrailers"))) {
        stream_options = try operators.numeric(rt, .bitwise_or, stream_options, try constant(rt, state, "STREAM_OPTION_GET_TRAILERS"));
        try set_flag(rt, try record_of(rt, state, this), STREAM_FLAGS_HAS_TRAILERS);
    }
    return stream_options;
}

//
// Throws ERR_HTTP2_PAYLOAD_FORBIDDEN when the status or a HEAD request allows no payload.
//
fn check_payload_allowed(rt: *Runtime, state: Value, this: Value, status_code: Value) Thrown!void {
    // Payload/DATA frames are not permitted in these cases
    if (same(rt, status_code, try constant(rt, state, "HTTP_STATUS_NO_CONTENT")) or
        same(rt, status_code, try constant(rt, state, "HTTP_STATUS_RESET_CONTENT")) or
        same(rt, status_code, try constant(rt, state, "HTTP_STATUS_NOT_MODIFIED")) or
        truthy(try get_name(rt, this, "headRequest")))
    {
        return throw_coded(rt, state, "ERR_HTTP2_PAYLOAD_FORBIDDEN", &.{status_code});
    }
}

//
// respondWithFD(fd, headersParam, options): responds with the contents of an open
// descriptor or FileHandle, after the statCheck when one is given.
//
fn respond_with_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var fd = argument(call, 0);
    const headers_param = argument(call, 1);
    var options = argument(call, 2);
    try check_can_respond(rt, state, this, "ERR_HTTP2_HEADERS_SENT");
    const session = try get_sym(rt, state, this, "kSession");
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ options, text(rt, "options") });
    options = try spread_copy(rt, options);
    const stream_options = try check_fd_options(rt, state, this, options);
    // Departure: the fs/promises FileHandle class is read from the state under
    // "fsPromisesFileHandle"; without one no value is such a handle.
    const file_handle_class = try shared(rt, state, "fsPromisesFileHandle");
    if (value_module.is_object(file_handle_class) and try operators.instance_of(rt, fd, file_handle_class)) {
        fd = try get_name(rt, fd, "fd");
    } else if (!value_module.is_number(fd)) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{
            text(rt, "fd"),
            array.create_array_from(rt, &.{ text(rt, "number"), text(rt, "FileHandle") }),
            fd,
        });
    }
    _ = try invoke_sym(rt, state, this, "kUpdateTimer", &.{});
    try put_name(rt, this, "ownsFd", false_value);
    const prepared = try prepare_response_headers_object(rt, state, headers_param, options);
    const headers = try get_name(rt, prepared, "headers");
    const status_code = try get_name(rt, prepared, "statusCode");
    try check_payload_allowed(rt, state, this, status_code);
    if (try get_name(rt, options, "statCheck") != undefined_value) {
        const fs = try shared(rt, state, "fs");
        const callback = try bind(rt, try shared(rt, state, "doSendFD"), this, &.{ session, options, fd, headers, stream_options });
        _ = try invoke_name(rt, fs, "fstat", &.{ fd, callback });
        return undefined_value;
    }
    try process_respond_with_fd(
        rt,
        state,
        this,
        fd,
        headers,
        try get_name(rt, options, "offset"),
        try get_name(rt, options, "length"),
        stream_options,
    );
    return undefined_value;
}

//
// respondWithFile(path, headersParam, options): opens the file read-only, then fstats it
// and responds from it.
//
fn respond_with_file_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const path = argument(call, 0);
    const headers_param = argument(call, 1);
    var options = argument(call, 2);
    try check_can_respond(rt, state, this, "ERR_HTTP2_HEADERS_SENT");
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ options, text(rt, "options") });
    options = try spread_copy(rt, options);
    const stream_options = try check_fd_options(rt, state, this, options);
    const session = try get_sym(rt, state, this, "kSession");
    _ = try invoke_sym(rt, state, this, "kUpdateTimer", &.{});
    try put_name(rt, this, "ownsFd", true_value);
    const prepared = try prepare_response_headers_object(rt, state, headers_param, options);
    const headers = try get_name(rt, prepared, "headers");
    const status_code = try get_name(rt, prepared, "statusCode");
    try check_payload_allowed(rt, state, this, status_code);
    const fs = try shared(rt, state, "fs");
    const callback = try bind(rt, try shared(rt, state, "afterOpen"), this, &.{ session, options, headers, stream_options });
    _ = try invoke_name(rt, fs, "open", &.{ path, text(rt, "r"), callback });
    return undefined_value;
}

//
// additionalHeaders(headers): sends a block of informational headers before the
// response; a :status in it must be 1xx and not 101.
//
fn additional_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var headers = argument(call, 0);
    try check_can_respond(rt, state, this, "ERR_HTTP2_HEADERS_AFTER_RESPOND");
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ headers, text(rt, "headers") });
    headers = try assign_null_copy(rt, call.callee, headers);
    const status_key = try constant(rt, state, "HTTP2_HEADER_STATUS");
    if (!value_module.is_nullish(try get(rt, headers, status_key))) {
        const status_code = try or_zero(rt, try get(rt, headers, status_key));
        try put(rt, headers, status_key, status_code);
        if (same(rt, status_code, try constant(rt, state, "HTTP_STATUS_SWITCHING_PROTOCOLS"))) {
            return throw_coded(rt, state, "ERR_HTTP2_STATUS_101", &.{});
        }
        if (try less(rt, status_code, number(100)) or try operators.compare(rt, .greater_equal, status_code, number(200))) {
            return throw_coded(rt, state, "ERR_HTTP2_INVALID_INFO_STATUS", &.{try get(rt, headers, status_key)});
        }
    }
    _ = try invoke_sym(rt, state, this, "kUpdateTimer", &.{});
    const headers_list = try call_shared(rt, state, "buildNgHeaderString", undefined_value, &.{
        headers,
        try shared(rt, state, "assertValidPseudoHeaderResponse"),
        try get_sym(rt, state, try get_name(rt, this, "session"), "kStrictSingleValueFields"),
    });
    const info = try get_sym(rt, state, this, "kInfoHeaders");
    if (!truthy(info)) {
        try put_sym(rt, state, this, "kInfoHeaders", array.create_array_from(rt, &.{headers}));
    } else {
        _ = try invoke_name(rt, info, "push", &.{headers});
    }
    const ret = try invoke_name(rt, try get_sym(rt, state, this, "kHandle"), "info", &.{headers_list});
    if (try less(rt, ret, number(0))) {
        const nghttp_error = try shared(rt, state, "NghttpError");
        _ = try invoke_name(rt, this, "destroy", &.{try function.construct(rt, nghttp_error, &.{ret}, nghttp_error)});
    }
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// class ClientHttp2Stream extends Http2Stream, and handleHeaderContinue.
// ---------------------------------------------------------------------------------------

//
// constructor(session, handle, id, options): a request stream whose headers count as
// sent, initialised now when it already has an id, emitting 'continue' on a 100 status.
//
fn client_stream_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ClientHttp2Stream");
    const state = node_shared.state_of(call);
    const session = argument(call, 0);
    const handle = argument(call, 1);
    const id = argument(call, 2);
    const options = argument(call, 3);
    const parent = try object.get_prototype_of(rt, call.callee);
    const this = try function.construct(rt, parent, &.{ session, options }, call.new_target);
    try set_flag(rt, try record_of(rt, state, this), STREAM_FLAGS_HEADERS_SENT);
    if (id != undefined_value) {
        _ = try invoke_sym(rt, state, this, "kInit", &.{ id, handle });
    }
    try listen(rt, this, "headers", try shared(rt, state, "handleHeaderContinue"), false);
    return this;
}

//
// handleHeaderContinue(headers) (`this` is the client stream), its 'headers' listener:
// emits 'continue' for a 100 status.
//
fn handle_header_continue_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const status = try get(rt, argument(call, 0), try constant(rt, state, "HTTP2_HEADER_STATUS"));
    if (same(rt, status, try constant(rt, state, "HTTP_STATUS_CONTINUE"))) {
        try emit(rt, call.this, "continue", &.{});
    }
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// internalBinding('fs').FileHandle: a StreamBase reading a file descriptor (node's
// src/node_file.cc FileHandle), with the parts startFilePipe and onFileUnpipe use.
// ---------------------------------------------------------------------------------------

//
// The read size node's FileHandle::ReadStart asks for, and StreamPipe's wanted size.
//
const recommended_read: f64 = 65536;

//
// Returns the record a FileHandle object holds: fd, readOffset, readLength, reading,
// currentRead, closing, closed, closePromise and listener (the StreamPipe reading it, or
// null).
//
fn file_record(rt: *Runtime, state: Value, handle: Value) Thrown!Value {
    const records = try shared(rt, state, "streams.fileHandleRecords");
    const held = try node_shared.call_weak_map(rt, records, "get", &.{handle});
    if (held == undefined_value) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "this"), text(rt, "FileHandle"), handle });
    }
    return held;
}

//
// Returns the number record field `name`.
//
fn field_number(rt: *Runtime, record: Value, name: []const u8) Thrown!f64 {
    return conversions.to_number(rt, try get_name(rt, record, name));
}

//
// Returns the boolean record field `name`.
//
fn field_bool(rt: *Runtime, record: Value, name: []const u8) Thrown!bool {
    return truthy(try get_name(rt, record, name));
}

//
// new FileHandle(fd, offset, length): wraps an int32 descriptor, reading from `offset`
// (-1 for the current position) for `length` bytes (-1 for all), as FileHandle::New does.
//
fn file_handle_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "FileHandle");
    const state = node_shared.state_of(call);
    const fd = argument(call, 0);
    assert(value_module.is_number(fd));
    const fallback = try shared(rt, state, "streams.FileHandlePrototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const this = object.create_object(rt, prototype);
    const record = null_object(rt);
    literal_field(rt, record, "fd", fd);
    literal_field(rt, record, "readOffset", number(-1));
    literal_field(rt, record, "readLength", number(-1));
    if (value_module.is_number(argument(call, 1))) {
        literal_field(rt, record, "readOffset", number(try conversions.to_integer_or_infinity(rt, argument(call, 1))));
    }
    if (value_module.is_number(argument(call, 2))) {
        literal_field(rt, record, "readLength", number(try conversions.to_integer_or_infinity(rt, argument(call, 2))));
    }
    literal_field(rt, record, "reading", false_value);
    literal_field(rt, record, "currentRead", false_value);
    literal_field(rt, record, "closing", false_value);
    literal_field(rt, record, "closed", false_value);
    literal_field(rt, record, "closePromise", undefined_value);
    literal_field(rt, record, "listener", null_value);
    _ = try node_shared.call_weak_map(rt, try shared(rt, state, "streams.fileHandleRecords"), "set", &.{ this, record });
    return this;
}

//
// get fd: the descriptor, -1 once closed or released.
//
fn file_handle_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try file_record(rt, node_shared.state_of(call), call.this);
    return get_name(rt, record, "fd");
}

//
// EmitRead(nread, buffer): gives a read's result to the handle's listener: the pipe when
// one reads it, else onread with the shared stream state set, as
// EmitToJSStreamListener::OnStreamRead does.
//
fn file_emit_read(rt: *Runtime, state: Value, handle: Value, nread: f64, buffer: Value) Thrown!void {
    const record = try file_record(rt, state, handle);
    const listener = try get_name(rt, record, "listener");
    if (listener != null_value) {
        return pipe_readable_on_read(rt, state, listener, nread, buffer);
    }
    return file_emit_to_js(rt, state, handle, nread, buffer);
}

//
// EmitToJSStreamListener::OnStreamRead: calls handle.onread with the buffer's
// ArrayBuffer for data, or nothing for EOF or an error, after setting
// streamBaseState[kReadBytesOrError] and [kArrayBufferOffset].
//
fn file_emit_to_js(rt: *Runtime, state: Value, handle: Value, nread: f64, buffer: Value) Thrown!void {
    try stream_base_set(rt, state, "kReadBytesOrError", number(nread));
    var array_buffer = undefined_value;
    var offset = number(0);
    if (nread > 0 and buffer != undefined_value) {
        array_buffer = try get_name(rt, buffer, "buffer");
        offset = try get_name(rt, buffer, "byteOffset");
    }
    try stream_base_set(rt, state, "kArrayBufferOffset", offset);
    const onread = try get_name(rt, handle, "onread");
    if (is_function(onread)) {
        _ = try function.call(rt, onread, handle, &.{array_buffer});
    }
}

//
// FileHandle::ReadStart: reads the next chunk, at most 64 KiB, the pipe's wanted size and
// the bytes left, through the fs module's read, unless a read is already in flight; with
// no bytes left it gives EOF at once.
//
fn file_read_start(rt: *Runtime, state: Value, handle: Value) Thrown!Value {
    const record = try file_record(rt, state, handle);
    if (try field_bool(rt, record, "closed") or try field_bool(rt, record, "closing")) {
        return shared(rt, state, "UV_EOF");
    }
    try put_name(rt, record, "reading", true_value);
    if (try field_bool(rt, record, "currentRead")) {
        return number(0);
    }
    const read_length = try field_number(rt, record, "readLength");
    if (read_length == 0) {
        try file_emit_read(rt, state, handle, try conversions.to_number(rt, try shared(rt, state, "UV_EOF")), undefined_value);
        return number(0);
    }
    var size = recommended_read;
    if (read_length >= 0 and read_length <= size) {
        size = read_length;
    }
    // EmitAlloc(recommended_read): a pipe reading the handle caps the size at what its
    // sink wants.
    const listener = try get_name(rt, record, "listener");
    if (listener != null_value) {
        size = @min(size, try field_number(rt, try pipe_record(rt, state, listener), "wantedData"));
    }
    assert(size > 0);
    const fast_buffer = try shared(rt, state, "FastBuffer");
    const buffer = try function.construct(rt, fast_buffer, &.{number(size)}, fast_buffer);
    try put_name(rt, record, "currentRead", true_value);
    const read_offset = try field_number(rt, record, "readOffset");
    const position = if (read_offset >= 0) number(read_offset) else null_value;
    const callback = make_arrow(rt, file_read_done_body, "", 2, state, handle, buffer);
    const fs = try shared(rt, state, "fs");
    _ = try invoke_name(rt, fs, "read", &.{ try get_name(rt, record, "fd"), buffer, number(0), number(size), position, callback });
    return number(0);
}

fn file_read_start_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return file_read_start(rt, node_shared.state_of(call), call.this);
}

//
// The fs read's callback, FileHandle::ReadStart's uv_fs_read callback: trims the result
// to the bytes asked for, moves the offset and length on, turns 0 bytes into EOF, emits
// the read, and reads on while the handle is reading.
//
fn file_read_done_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handle = captured(call, 1);
    const buffer = captured(call, 2);
    const record = try file_record(rt, state, handle);
    try put_name(rt, record, "currentRead", false_value);
    const err = argument(call, 0);
    var result: f64 = undefined;
    if (truthy(err)) {
        result = try conversions.to_number(rt, try get_name(rt, err, "errno"));
    } else {
        result = try conversions.to_number(rt, argument(call, 1));
    }
    if (result >= 0) {
        const read_length = try field_number(rt, record, "readLength");
        // Read at most as many bytes as we originally planned to.
        if (read_length >= 0 and read_length < result) {
            result = read_length;
        }
        // If we read data and we have an expected length, decrease it by
        // how much we have read.
        if (read_length >= 0) {
            try put_name(rt, record, "readLength", number(read_length - result));
        }
        // If we have an offset, increase it by how much we have read.
        const read_offset = try field_number(rt, record, "readOffset");
        if (read_offset >= 0) {
            try put_name(rt, record, "readOffset", number(read_offset + result));
        }
    }
    // Reading 0 bytes from a file always means EOF, or that we reached
    // the end of the requested range.
    if (result == 0) {
        result = try conversions.to_number(rt, try shared(rt, state, "UV_EOF"));
    }
    try file_emit_read(rt, state, handle, result, buffer);
    // Start over, if EmitRead() didn't tell us to stop.
    if (try field_bool(rt, record, "reading")) {
        _ = try file_read_start(rt, state, handle);
    }
    return undefined_value;
}

//
// FileHandle::ReadStop: stops reading after the read in flight.
//
fn file_read_stop(rt: *Runtime, state: Value, handle: Value) Thrown!void {
    try put_name(rt, try file_record(rt, state, handle), "reading", false_value);
}

fn file_read_stop_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try file_read_stop(rt, node_shared.state_of(call), call.this);
    return number(0);
}

//
// FileHandle::AfterClose: the handle is closed, and a reader gets EOF.
//
fn file_after_close(rt: *Runtime, state: Value, handle: Value) Thrown!void {
    const record = try file_record(rt, state, handle);
    try put_name(rt, record, "closing", false_value);
    try put_name(rt, record, "closed", true_value);
    try put_name(rt, record, "fd", number(-1));
    if (try field_bool(rt, record, "reading")) {
        try file_emit_read(rt, state, handle, try conversions.to_number(rt, try shared(rt, state, "UV_EOF")), undefined_value);
    }
}

//
// close(): closes the descriptor and returns a promise resolved once it is closed, or
// rejected with the close error; the same promise on later calls.
//
fn file_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handle = call.this;
    const record = try file_record(rt, state, handle);
    const existing = try get_name(rt, record, "closePromise");
    if (existing != undefined_value) {
        return existing;
    }
    assert(!try field_bool(rt, record, "closed"));
    assert(!try field_bool(rt, record, "closing"));
    const made = promise.create_promise(rt, runtime_state.intrinsic(rt, .promise_prototype));
    try put_name(rt, record, "closing", true_value);
    try put_name(rt, record, "closePromise", made);
    const fs = try shared(rt, state, "fs");
    const callback = make_arrow(rt, file_close_done_body, "", 1, state, handle, made);
    _ = try invoke_name(rt, fs, "close", &.{ try get_name(rt, record, "fd"), callback });
    return made;
}

//
// The close's callback: the handle is closed, and the promise settles.
// Departure: the rejection is the fs module's close error, which holds the same code
// and syscall as node's UVException.
//
fn file_close_done_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try file_after_close(rt, state, captured(call, 1));
    const err = argument(call, 0);
    if (truthy(err)) {
        promise.reject_promise(rt, captured(call, 2), err);
    } else {
        promise.resolve_promise(rt, captured(call, 2), undefined_value);
    }
    return undefined_value;
}

//
// closeSync(): closes the descriptor now, unless it is closed or closing.
//
fn file_close_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try file_record(rt, state, call.this);
    if (try field_bool(rt, record, "closed") or try field_bool(rt, record, "closing")) {
        return undefined_value;
    }
    const fd = try get_name(rt, record, "fd");
    try file_after_close(rt, state, call.this);
    _ = try invoke_name(rt, try shared(rt, state, "fs"), "closeSync", &.{fd});
    return undefined_value;
}

//
// releaseFD(): gives up the descriptor without closing it, as if it were closed, and
// returns it.
//
fn file_release_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try file_record(rt, state, call.this);
    const fd = try get_name(rt, record, "fd");
    try file_after_close(rt, state, call.this);
    return fd;
}

//
// Makes the FileHandle class with its prototype methods, and keeps its prototype in the
// state for the constructor.
//
fn create_file_handle_class(rt: *Runtime, state: Value) Value {
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(rt, file_handle_constructor_body, "FileHandle", 0, prototype, 0, state);
    define_method(rt, prototype, "close", file_close_body, 0, state);
    define_method(rt, prototype, "closeSync", file_close_sync_body, 0, state);
    define_method(rt, prototype, "releaseFD", file_release_fd_body, 0, state);
    define_method(rt, prototype, "readStart", file_read_start_body, 0, state);
    define_method(rt, prototype, "readStop", file_read_stop_body, 0, state);
    define_getter(rt, prototype, "fd", file_handle_fd_body, state);
    node_shared.define_data(rt, prototype, "isStreamBase", true_value, attribute.default_data);
    node_shared.state_set(rt, state, "streams.FileHandlePrototype", prototype);
    return constructor;
}

// ---------------------------------------------------------------------------------------
// internalBinding('stream_pipe').StreamPipe: pipes a StreamBase source into a sink
// handle (node's src/stream_pipe.cc).
// ---------------------------------------------------------------------------------------

//
// Returns the record a StreamPipe object holds: source and sink (the objects), isReading,
// isEof, isClosed, sinkDestroyed, sourceDestroyed, pendingWrites and wantedData, as
// StreamPipe's members.
//
fn pipe_record(rt: *Runtime, state: Value, pipe: Value) Thrown!Value {
    const records = try shared(rt, state, "streams.streamPipeRecords");
    const held = try node_shared.call_weak_map(rt, records, "get", &.{pipe});
    if (held == undefined_value) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "this"), text(rt, "StreamPipe"), pipe });
    }
    return held;
}

//
// new StreamPipe(source, sink): becomes the source's reader and the sink's writer, and
// links the three objects as StreamPipe::New does: pipe.source, source.pipeTarget,
// pipe.sink and sink.pipeSource.
//
fn stream_pipe_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "StreamPipe");
    const state = node_shared.state_of(call);
    const source = argument(call, 0);
    const sink = argument(call, 1);
    assert(value_module.is_object(source));
    assert(value_module.is_object(sink));
    const fallback = try shared(rt, state, "streams.StreamPipePrototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const this = object.create_object(rt, prototype);
    const record = null_object(rt);
    literal_field(rt, record, "source", source);
    literal_field(rt, record, "sink", sink);
    literal_field(rt, record, "isReading", false_value);
    literal_field(rt, record, "isEof", false_value);
    literal_field(rt, record, "isClosed", true_value);
    literal_field(rt, record, "sinkDestroyed", false_value);
    literal_field(rt, record, "sourceDestroyed", false_value);
    literal_field(rt, record, "pendingWrites", number(0));
    literal_field(rt, record, "wantedData", number(0));
    _ = try node_shared.call_weak_map(rt, try shared(rt, state, "streams.streamPipeRecords"), "set", &.{ this, record });
    // source->PushStreamListener(&readable_listener_).
    try put_name(rt, try file_record(rt, state, source), "listener", this);
    try put_name(rt, this, "source", source);
    try put_name(rt, source, "pipeTarget", this);
    try put_name(rt, this, "sink", sink);
    try put_name(rt, sink, "pipeSource", this);
    return this;
}

//
// StreamPipe::Unpipe: stops reading the source, detaches from both ends, and on the next
// immediate calls pipe.onunpipe() and clears the links between the three objects.
//
fn pipe_unpipe(rt: *Runtime, state: Value, pipe: Value) Thrown!void {
    const record = try pipe_record(rt, state, pipe);
    if (try field_bool(rt, record, "isClosed")) {
        return;
    }
    const source = try get_name(rt, record, "source");
    if (!try field_bool(rt, record, "sourceDestroyed")) {
        try file_read_stop(rt, state, source);
    }
    try put_name(rt, record, "isClosed", true_value);
    try put_name(rt, record, "isReading", false_value);
    // source()->RemoveStreamListener(&readable_listener_).
    try put_name(rt, try file_record(rt, state, source), "listener", null_value);
    // Delay the JS-facing part with SetImmediate.
    // Departure: queued with the timers module's setImmediate.
    try set_immediate(rt, state, &.{make_arrow(rt, pipe_unpipe_immediate_body, "", 0, state, pipe, undefined_value)});
}

//
// The immediate Unpipe queues: calls pipe.onunpipe() when it is a function, then sets
// pipe.source, pipe.sink, source.pipeTarget and sink.pipeSource to null.
//
fn pipe_unpipe_immediate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const pipe = captured(call, 1);
    const onunpipe = try get_name(rt, pipe, "onunpipe");
    if (is_function(onunpipe)) {
        _ = try function.call(rt, onunpipe, pipe, &.{});
    }
    // Set all the links established in the constructor to `null`.
    const source = try get_name(rt, pipe, "source");
    const sink = try get_name(rt, pipe, "sink");
    if (!value_module.is_object(source) or !value_module.is_object(sink)) {
        return undefined_value;
    }
    try put_name(rt, pipe, "source", null_value);
    try put_name(rt, pipe, "sink", null_value);
    try put_name(rt, source, "pipeTarget", null_value);
    try put_name(rt, sink, "pipeSource", null_value);
    return undefined_value;
}

//
// sink->Shutdown(): shuts the sink's writable side down with a ShutdownWrap whose
// completion reaches the pipe, as WritableListener::OnStreamAfterShutdown.
//
fn pipe_shutdown_sink(rt: *Runtime, state: Value, pipe: Value, sink: Value) Thrown!void {
    const shutdown_wrap = try shared(rt, state, "ShutdownWrap");
    const req = try function.construct(rt, shutdown_wrap, &.{}, shutdown_wrap);
    try put_name(rt, req, "oncomplete", make_arrow(rt, pipe_after_shutdown_body, "", 1, state, pipe, undefined_value));
    try put_name(rt, req, "handle", sink);
    _ = try invoke_name(rt, sink, "shutdown", &.{req});
}

//
// WritableListener::OnStreamAfterShutdown: the sink finished shutting down; the pipe ends.
//
fn pipe_after_shutdown_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try pipe_unpipe(rt, node_shared.state_of(call), captured(call, 1));
    return undefined_value;
}

//
// ReadableListener::OnStreamRead: EOF or a read error stops the source, passes the
// result on to the source's onread, and shuts the sink down and unpipes unless a write is
// still pending; data is written to the sink.
//
fn pipe_readable_on_read(rt: *Runtime, state: Value, pipe: Value, nread: f64, buffer: Value) Thrown!void {
    const record = try pipe_record(rt, state, pipe);
    const source = try get_name(rt, record, "source");
    if (nread < 0) {
        // EOF or error; stop reading and pass the error to the previous listener
        // (which might end up in JS).
        try put_name(rt, record, "isEof", true_value);
        // Cache `sink()` here because the previous listener might do things
        // that eventually lead to an `Unpipe()` call.
        const sink = try get_name(rt, record, "sink");
        try file_read_stop(rt, state, source);
        try file_emit_to_js(rt, state, source, nread, undefined_value);
        // If we're not writing, close now. Otherwise, we'll do that in
        // `OnStreamAfterWrite()`.
        if (try field_number(rt, record, "pendingWrites") == 0) {
            try pipe_shutdown_sink(rt, state, pipe, sink);
            try pipe_unpipe(rt, state, pipe);
        }
        return;
    }
    try pipe_process_data(rt, state, pipe, nread, buffer);
}

//
// StreamPipe::ProcessData: writes the chunk read to the sink with writeBuffer and no
// request object; a write that completes synchronously reports at once, and one
// dispatched stops the source until its WriteWrap completes.
//
fn pipe_process_data(rt: *Runtime, state: Value, pipe: Value, nread: f64, buffer: Value) Thrown!void {
    const record = try pipe_record(rt, state, pipe);
    const sink = try get_name(rt, record, "sink");
    const chunk = try invoke_name(rt, buffer, "subarray", &.{ number(0), number(nread) });
    const ret = try invoke_name(rt, sink, "writeBuffer", &.{ null_value, chunk });
    try put_name(rt, record, "pendingWrites", number(try field_number(rt, record, "pendingWrites") + 1));
    if (value_module.is_number(ret)) {
        return pipe_after_write(rt, state, pipe, ret);
    }
    const req = ret;
    try put_name(rt, record, "isReading", false_value);
    const source = try get_name(rt, record, "source");
    if (value_module.is_object(source)) {
        try file_read_stop(rt, state, source);
    }
    // res.wrap->SetBackingStore(std::move(bs)): the request keeps the chunk.
    try put_name(rt, req, "buffer", chunk);
    try put_name(rt, req, "oncomplete", make_arrow(rt, pipe_write_complete_body, "", 1, state, pipe, undefined_value));
    const status = try get_name(rt, req, "writeStatus");
    if (status != null_value and status != undefined_value) {
        try put_name(rt, req, "writeStatus", null_value);
        try pipe_after_write(rt, state, pipe, status);
    }
}

//
// The completion of a write the pipe dispatched.
//
fn pipe_write_complete_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try pipe_after_write(rt, node_shared.state_of(call), captured(call, 1), argument(call, 0));
    return undefined_value;
}

//
// WritableListener::OnStreamAfterWrite: a write finished: once closed, the last one calls
// pipe.oncomplete(); after EOF the sink is shut down and the pipe ends; an error ends the
// pipe; otherwise the next chunk is read.
//
fn pipe_after_write(rt: *Runtime, state: Value, pipe: Value, status: Value) Thrown!void {
    const record = try pipe_record(rt, state, pipe);
    const pending = try field_number(rt, record, "pendingWrites") - 1;
    try put_name(rt, record, "pendingWrites", number(pending));
    if (try field_bool(rt, record, "isClosed")) {
        if (pending == 0) {
            const oncomplete = try get_name(rt, pipe, "oncomplete");
            if (is_function(oncomplete)) {
                _ = try function.call(rt, oncomplete, pipe, &.{});
            }
        }
        return;
    }
    if (try field_bool(rt, record, "isEof")) {
        try pipe_shutdown_sink(rt, state, pipe, try get_name(rt, record, "sink"));
        try pipe_unpipe(rt, state, pipe);
        return;
    }
    if (!same(rt, status, number(0))) {
        try pipe_unpipe(rt, state, pipe);
        return;
    }
    // !uses_wants_write_: see the departure in the file header.
    try pipe_wants_write(rt, state, pipe, recommended_read);
}

//
// WritableListener::OnStreamWantsWrite: the sink wants `size` more bytes: start the
// source reading unless it is reading or the pipe is closed.
//
fn pipe_wants_write(rt: *Runtime, state: Value, pipe: Value, size: f64) Thrown!void {
    const record = try pipe_record(rt, state, pipe);
    try put_name(rt, record, "wantedData", number(size));
    if (try field_bool(rt, record, "isReading") or try field_bool(rt, record, "isClosed")) {
        return;
    }
    try put_name(rt, record, "isReading", true_value);
    _ = try file_read_start(rt, state, try get_name(rt, record, "source"));
}

//
// start(): opens the pipe and asks the source for the first 64 KiB.
//
fn stream_pipe_start_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try put_name(rt, try pipe_record(rt, state, call.this), "isClosed", false_value);
    try pipe_wants_write(rt, state, call.this, recommended_read);
    return undefined_value;
}

//
// unpipe(): ends the pipe.
//
fn stream_pipe_unpipe_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try pipe_unpipe(rt, node_shared.state_of(call), call.this);
    return undefined_value;
}

//
// isClosed(): whether the pipe is not running.
//
fn stream_pipe_is_closed_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_name(rt, try pipe_record(rt, node_shared.state_of(call), call.this), "isClosed");
}

//
// pendingWrites(): the writes to the sink not completed yet.
//
fn stream_pipe_pending_writes_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_name(rt, try pipe_record(rt, node_shared.state_of(call), call.this), "pendingWrites");
}

//
// streamPipeSinkDestroyed(pipe): WritableListener::OnStreamDestroy, which the binding's
// Http2Stream handle calls with its pipeSource when it is destroyed: the pipe ends
// without waiting for its writes.
//
fn stream_pipe_sink_destroyed_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const pipe = argument(call, 0);
    const record = try pipe_record(rt, state, pipe);
    try put_name(rt, record, "sinkDestroyed", true_value);
    try put_name(rt, record, "isEof", true_value);
    try put_name(rt, record, "pendingWrites", number(0));
    try pipe_unpipe(rt, state, pipe);
    return undefined_value;
}

//
// Makes the StreamPipe class with its prototype methods, and keeps its prototype in the
// state for the constructor.
//
fn create_stream_pipe_class(rt: *Runtime, state: Value) Value {
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(rt, stream_pipe_constructor_body, "StreamPipe", 0, prototype, 0, state);
    define_method(rt, prototype, "unpipe", stream_pipe_unpipe_body, 0, state);
    define_method(rt, prototype, "start", stream_pipe_start_body, 0, state);
    define_method(rt, prototype, "isClosed", stream_pipe_is_closed_body, 0, state);
    define_method(rt, prototype, "pendingWrites", stream_pipe_pending_writes_body, 0, state);
    node_shared.state_set(rt, state, "streams.StreamPipePrototype", prototype);
    return constructor;
}

// ---------------------------------------------------------------------------------------
// Setting up the classes.
// ---------------------------------------------------------------------------------------

//
// Makes class Http2Stream extends Duplex with its members in node's order, then
// setTimeout as core.js defines it after the classes.
//
fn create_http2_stream_class(rt: *Runtime, state: Value) Thrown!Value {
    const duplex = try shared(rt, state, "Duplex");
    const prototype = object.create_object(rt, try get_name(rt, duplex, "prototype"));
    const constructor = node_shared.create_class(rt, http2_stream_constructor_body, "Http2Stream", 2, prototype, duplex, state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kUpdateTimer"), update_timer_body, 0, state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kInit"), init_body, 2, state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kInspect"), inspect_body, 2, state);
    define_getter(rt, prototype, "bufferSize", buffer_size_body, state);
    define_getter(rt, prototype, "endAfterHeaders", end_after_headers_body, state);
    define_getter(rt, prototype, "sentHeaders", sent_headers_body, state);
    define_getter(rt, prototype, "sentTrailers", sent_trailers_body, state);
    define_getter(rt, prototype, "sentInfoHeaders", sent_info_headers_body, state);
    define_getter(rt, prototype, "pending", pending_body, state);
    define_getter(rt, prototype, "id", id_body, state);
    define_getter(rt, prototype, "session", session_body, state);
    define_method(rt, prototype, "_onTimeout", on_timeout_body, 0, state);
    define_getter(rt, prototype, "headersSent", flag_getter(STREAM_FLAGS_HEADERS_SENT), state);
    define_getter(rt, prototype, "aborted", flag_getter(STREAM_FLAGS_ABORTED), state);
    define_getter(rt, prototype, "headRequest", flag_getter(STREAM_FLAGS_HEAD_REQUEST), state);
    define_getter(rt, prototype, "rstCode", rst_code_body, state);
    define_getter(rt, prototype, "state", state_body, state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kProceed"), proceed_body, 0, state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kAfterAsyncWrite"), after_async_write_body, 1, state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kWriteGeneric"), write_generic_method_body, 4, state);
    define_method(rt, prototype, "_write", write_internal_body, 3, state);
    define_method(rt, prototype, "_writev", writev_internal_body, 2, state);
    define_method(rt, prototype, "_final", final_body, 1, state);
    define_method(rt, prototype, "_read", read_internal_body, 1, state);
    define_method(rt, prototype, "read", read_body, 1, state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kConsumeInbound"), consume_inbound_body, 0, state);
    define_method(rt, prototype, "sendTrailers", send_trailers_body, 1, state);
    define_getter(rt, prototype, "closed", flag_getter(STREAM_FLAGS_CLOSED), state);
    define_method(rt, prototype, "close", close_body, 0, state);
    define_method(rt, prototype, "_destroy", destroy_body, 2, state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kMaybeDestroy"), maybe_destroy_body, 0, state);
    // Departure: Http2Stream.prototype.priority is left out, as node deprecates it
    // (DEP0194).
    // ObjectDefineProperty(Http2Stream.prototype, 'setTimeout', setTimeoutValue): the
    // same function Http2Session.prototype.setTimeout is, enumerable.
    node_shared.define_data(rt, prototype, "setTimeout", try shared(rt, state, "setStreamTimeout"), attribute.default_data);
    node_shared.state_set(rt, state, "streams.Http2StreamPrototype", prototype);
    return constructor;
}

//
// Makes class ServerHttp2Stream extends Http2Stream with its members in node's order, and
// the [kProceed] alias of respond core.js assigns after it.
//
fn create_server_stream_class(rt: *Runtime, state: Value, parent: Value) Thrown!Value {
    const prototype = object.create_object(rt, try get_name(rt, parent, "prototype"));
    const constructor = node_shared.create_class(rt, server_stream_constructor_body, "ServerHttp2Stream", 5, prototype, parent, state);
    define_getter(rt, prototype, "pushAllowed", push_allowed_body, state);
    define_method(rt, prototype, "pushStream", push_stream_body, 3, state);
    define_method(rt, prototype, "respond", respond_body, 2, state);
    define_method(rt, prototype, "respondWithFD", respond_with_fd_body, 3, state);
    define_method(rt, prototype, "respondWithFile", respond_with_file_body, 3, state);
    define_method(rt, prototype, "additionalHeaders", additional_headers_body, 1, state);
    // ServerHttp2Stream.prototype[kProceed] = ServerHttp2Stream.prototype.respond;
    try put(rt, prototype, try shared(rt, state, "kProceed"), try get_name(rt, prototype, "respond"));
    return constructor;
}

//
// Makes class ClientHttp2Stream extends Http2Stream.
//
fn create_client_stream_class(rt: *Runtime, state: Value, parent: Value) Thrown!Value {
    const prototype = object.create_object(rt, try get_name(rt, parent, "prototype"));
    return node_shared.create_class(rt, client_stream_constructor_body, "ClientHttp2Stream", 4, prototype, parent, state);
}

//
// Sets up core.js from trackWriteState to ClientHttp2Stream, and handleHeaderContinue,
// after setup_stream_base: reads the binding constants the range uses, makes the
// diagnostics channels, the module functions, the FileHandle and StreamPipe classes and
// the three stream classes, and puts each in the state under node's name.
//
pub fn setup_streams(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const binding = try shared(rt, state, "binding");
    const constants = try get_name(rt, binding, "constants");
    inline for (constant_names) |name| {
        node_shared.state_set(rt, state, "streams." ++ name, try get_name(rt, constants, name));
    }
    const dc = try shared(rt, state, "dc");
    for (channel_names) |entry| {
        node_shared.state_set(rt, state, entry.name, try invoke_name(rt, dc, "channel", &.{text(rt, entry.channel)}));
    }
    node_shared.state_set(rt, state, "kNoRstStream", number(kNoRstStream));
    node_shared.state_set(rt, state, "kSubmitRstStream", number(kSubmitRstStream));
    node_shared.state_set(rt, state, "kForceRstStream", number(kForceRstStream));
    const functions = [_]struct { name: []const u8, body: NativeBody, length: u32 }{
        .{ .name = "trackWriteState", .body = track_write_state_body, .length = 2 },
        .{ .name = "streamOnResume", .body = stream_on_resume_body, .length = 0 },
        .{ .name = "onHttp2StreamRead", .body = on_http2_stream_read_body, .length = 1 },
        .{ .name = "streamOnPause", .body = stream_on_pause_body, .length = 0 },
        .{ .name = "afterShutdown", .body = after_shutdown_body, .length = 1 },
        .{ .name = "shutdownWritable", .body = shutdown_writable_body, .length = 1 },
        .{ .name = "finishWrite", .body = finish_write_body, .length = 1 },
        .{ .name = "endCheckNT", .body = end_check_nt_body, .length = 1 },
        .{ .name = "finishSendTrailers", .body = finish_send_trailers_body, .length = 2 },
        .{ .name = "closeStream", .body = close_stream_body, .length = 2 },
        .{ .name = "finishCloseStream", .body = finish_close_stream_body, .length = 1 },
        .{ .name = "callTimeout", .body = call_timeout_body, .length = 2 },
        .{ .name = "callStreamClose", .body = call_stream_close_body, .length = 1 },
        .{ .name = "prepareResponseHeaders", .body = prepare_response_headers_body, .length = 3 },
        .{ .name = "prepareResponseHeadersObject", .body = prepare_response_headers_object_body, .length = 2 },
        .{ .name = "prepareResponseHeadersArray", .body = prepare_response_headers_array_body, .length = 2 },
        .{ .name = "validatePreparedResponseHeaders", .body = validate_prepared_response_headers_body, .length = 2 },
        .{ .name = "onFileUnpipe", .body = on_file_unpipe_body, .length = 0 },
        .{ .name = "onPipedFileHandleRead", .body = on_piped_file_handle_read_body, .length = 0 },
        .{ .name = "processRespondWithFD", .body = process_respond_with_fd_body, .length = 3 },
        .{ .name = "startFilePipe", .body = start_file_pipe_body, .length = 4 },
        .{ .name = "doSendFD", .body = do_send_fd_body, .length = 7 },
        .{ .name = "doSendFileFD", .body = do_send_file_fd_body, .length = 7 },
        .{ .name = "afterOpen", .body = after_open_body, .length = 6 },
        .{ .name = "handleHeaderContinue", .body = handle_header_continue_body, .length = 1 },
        .{ .name = "streamPipeSinkDestroyed", .body = stream_pipe_sink_destroyed_body, .length = 1 },
    };
    inline for (functions) |entry| {
        node_shared.state_set(rt, state, entry.name, node_shared.make_plain_function(rt, entry.body, entry.name, entry.length, state));
    }
    node_shared.state_set(rt, state, "streams.fileHandleRecords", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "streams.streamPipeRecords", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "FileHandle", create_file_handle_class(rt, state));
    node_shared.state_set(rt, state, "StreamPipe", create_stream_pipe_class(rt, state));
    const http2_stream = try create_http2_stream_class(rt, state);
    node_shared.state_set(rt, state, "Http2Stream", http2_stream);
    node_shared.state_set(rt, state, "ServerHttp2Stream", try create_server_stream_class(rt, state, http2_stream));
    node_shared.state_set(rt, state, "ClientHttp2Stream", try create_client_stream_class(rt, state, http2_stream));
}

test {
    _ = @import("node-http2-stream.test.zig");
}
