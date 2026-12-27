//
// Implements the session half of node v26.15.0's lib/internal/http2/core.js in Zig,
// function by function, with its branches, argument checks, conversions, defaults,
// errors, events, callbacks and nextTicks in node's order: core.js from its top to the
// end of ClientHttp2Session (the module-level functions emit to closeSession, the Proxy
// handler of session.socket, and the classes Http2Session, ServerHttp2Session and
// ClientHttp2Session with every method, getter and symbol-keyed member in node's order),
// Http2Session.prototype.setTimeout, the session functions of the server range
// (socketOnError, sessionOnStream, sessionOnPriority, sessionOnError, sessionOnTimeout,
// setupCompat, releaseDetachedStream and socketOnClose), and the call to
// binding.setCallbackFunctions with node's 11 session callbacks in node's order.
//
// The node:http2 files share one state record (see node-http2.zig). setup_sessions puts
// everything this file makes there under node's own name: the functions above, the
// classes as "Http2Session", "ServerHttp2Session" and "ClientHttp2Session",
// proxySocketHandler, validateSettings, setAndValidatePriorityOptions and getURLOrigin
// (internal/url's, which core.js imports). The constants core.js destructures from the
// binding and binding.constants are kept under "sessions." and their names. What the
// session functions call in the other files (the stream classes, closeStream,
// callTimeout, setStreamTimeout, toHeaderObject and the other util.js functions, the
// binding's Http2Session, onServerStream ...) is read from the state when it is called.
// docs/http2.md explains how node:http2 works.
//
// The departures from node, each noted where it is made:
// - jsn has no NODE_DEBUG for http2, so core.js's debug, debugStream, debugStreamObj,
//   debugSession and debugSessionObj calls, which only log when it is on, are left out.
// - deprecateWeight(options), node's warning for the `weight` request option, which node
//   deprecates (DEP0194), is left out with the option, which core.js ignores anyway.
// - jsn's errors have no hidden stack frames, so validateSettings and
//   setAndValidatePriorityOptions (wrapped in node's hideStackFrames) call the plain
//   validators and throw the plain error classes where node calls their
//   withoutStackTrace variants and throws HideStackFramesError (same class name, code and
//   message); each is made as util.js's wrapped functions are, a plain function named
//   wrappedFn holding the inner function as withoutStackTrace.
// - jsn has no node:tls, so the event a connecting socket's session waits for is always
//   'connect' (node waits for 'secureConnect' on a tls.TLSSocket).
// - jsn has no JSStreamSocket (internal/js_stream_socket), which node wraps a socket
//   without a StreamBase handle in. jsn's node:net Socket has no _handle until its
//   connect starts, a poll turn after the connect call, where node makes the handle at
//   once, so a node:net Socket that is still connecting is taken as it is; its handle is
//   there when the session's setupHandle runs on 'connect'. Any other socket without a
//   StreamBase handle throws ERR_INVALID_ARG_TYPE for the socket.
// - getURLOrigin parses with node:url's parser (node-url-parser.zig), where node calls
//   ada through internalBinding('url').getOrigin; an input that does not parse throws
//   the TypeError with code ERR_INVALID_URL and message 'Invalid URL' node's binding
//   throws.
// - kQuotedString.test(alt) is a loop over the string's code units with the same
//   ranges as node's regular expression.
// - kBoundSession is the real symbol the state holds, where node's is undefined (see
//   node-http2-stream.zig).
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const exports_module = @import("../exports.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const proxy = @import("../proxy.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const url_parser = @import("node-url-parser.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const NativeBody = define.NativeBody;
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
// core.js's STREAM_FLAGS_* bits this file sets on an Http2Stream's kState.flags.
//
const STREAM_FLAGS_HEAD_REQUEST: i32 = 0x8;
const STREAM_FLAGS_HAS_TRAILERS: i32 = 0x20;
const STREAM_FLAGS_RST_DEFERRED: i32 = 0x40;

//
// core.js's SESSION_FLAGS_* bits of an Http2Session's kState.flags.
//
const SESSION_FLAGS_PENDING: i32 = 0x0;
const SESSION_FLAGS_READY: i32 = 0x1;
const SESSION_FLAGS_CLOSED: i32 = 0x2;
const SESSION_FLAGS_DESTROYED: i32 = 0x4;

//
// core.js's limits: kMaxFrameSize, kMaxInt, kMaxInitialWindowSize, kMaxStreams and
// kMaxALTSVC.
//
const kMaxFrameSize: f64 = 16777215;
const kMaxInt: f64 = 4294967295;
const kMaxInitialWindowSize: f64 = 2147483647;
const kMaxStreams: f64 = 4294967295;
const kMaxALTSVC: f64 = 16382;

//
// The constants core.js destructures from binding.constants at load that this file
// uses, kept in the state under "sessions." and the name.
//
const constant_names = [_][]const u8{
    "NGHTTP2_CANCEL",                     "NGHTTP2_REFUSED_STREAM",
    "NGHTTP2_DEFAULT_WEIGHT",             "NGHTTP2_FLAG_END_STREAM",
    "NGHTTP2_HCAT_PUSH_RESPONSE",         "NGHTTP2_HCAT_RESPONSE",
    "NGHTTP2_INTERNAL_ERROR",             "NGHTTP2_NO_ERROR",
    "NGHTTP2_SESSION_CLIENT",             "NGHTTP2_SESSION_SERVER",
    "NGHTTP2_ERR_STREAM_ID_NOT_AVAILABLE", "NGHTTP2_ERR_INVALID_ARGUMENT",
    "NGHTTP2_ERR_NOMEM",                  "HTTP2_HEADER_METHOD",
    "HTTP2_HEADER_STATUS",                "HTTP2_METHOD_HEAD",
    "HTTP_STATUS_MISDIRECTED_REQUEST",    "STREAM_OPTION_EMPTY_PAYLOAD",
    "STREAM_OPTION_GET_TRAILERS",
};

//
// The SessionJSFields indices core.js destructures from the binding itself, kept in the
// state under "sessions." and the name.
//
const field_names = [_][]const u8{
    "kBitfield",                         "kSessionPriorityListenerCount",
    "kSessionFrameErrorListenerCount",   "kSessionMaxInvalidFrames",
    "kSessionMaxRejectedStreams",        "kSessionUint8FieldCount",
    "kSessionHasRemoteSettingsListeners", "kSessionRemoteSettingsIsUpToDate",
    "kSessionHasPingListeners",          "kSessionHasAltsvcListeners",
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
// Returns target?.[key]: undefined when target is undefined or null.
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
// Calls `new C(...arguments)` for the constructor the state holds under `name`.
//
fn construct_shared(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const constructor = try shared(rt, state, name);
    return function.construct(rt, constructor, arguments, constructor);
}

//
// Returns the binding constant or field index `name` core.js destructured at load.
//
fn constant(rt: *Runtime, state: Value, comptime name: []const u8) Thrown!Value {
    return shared(rt, state, "sessions." ++ name);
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
// Returns `value !== null && typeof value === 'object'`.
//
fn is_object_type(value: Value) bool {
    return value_module.is_object(value) and !object.is_callable(value);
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
// Returns `left <relation> right`.
//
fn compare(rt: *Runtime, relation: operators.Relation, left: Value, right: Value) Thrown!bool {
    return operators.compare(rt, relation, left, right);
}

//
// Returns `left <operator> right` for a numeric operator such as `|` or `<<`.
//
fn numeric(rt: *Runtime, operator: operators.NumericOperator, left: Value, right: Value) Thrown!Value {
    return operators.numeric(rt, operator, left, right);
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
// a constructor, named `name`, with the state in its first slot and the values it
// closes over, kept in an array, in its second.
//
fn make_arrow(rt: *Runtime, comptime body: NativeBody, name: []const u8, length: u32, state: Value, captures: []const Value) Value {
    const made = define.create_function(rt, body, text(rt, name), length);
    const slots = define.slots_of(made);
    slots[0] = state;
    slots[1] = array.create_array_from(rt, captures);
    return made;
}

//
// Makes a function as a function declaration or expression makes one, constructible,
// with the state in its first slot and the values it closes over in its second.
//
fn make_closure(rt: *Runtime, comptime body: NativeBody, name: []const u8, length: u32, state: Value, captures: []const Value) Value {
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    define.slots_of(made)[1] = array.create_array_from(rt, captures);
    return made;
}

//
// Returns the value at `index` a function made with make_arrow or make_closure closes
// over.
//
fn captured(rt: *Runtime, call: *const NativeCall, index: u64) Thrown!Value {
    return node_shared.array_at(rt, define.slots_of(call.callee)[1], index);
}

//
// Makes a function as a method of an object literal makes one, closing over nothing.
//
fn make_method(rt: *Runtime, comptime body: NativeBody, name: []const u8, length: u32, state: Value) Value {
    const made = define.create_function(rt, body, text(rt, name), length);
    define.slots_of(made)[0] = state;
    return made;
}

//
// Makes what node's hideStackFrames(fn) returns for an arrow function `fn` of `length`
// parameters, as node-http2-util.zig makes it: a plain function named wrappedFn, of no
// parameters, holding the arrow as its withoutStackTrace property. Both run `body`, as
// jsn hides no stack frames.
//
fn make_wrapped(rt: *Runtime, comptime body: NativeBody, length: u32, state: Value) Value {
    const inner = make_method(rt, body, "", length, state);
    const wrapped = node_shared.make_plain_function(rt, body, "wrappedFn", 0, state);
    node_shared.define_data(rt, wrapped, "withoutStackTrace", inner, attribute.default_data);
    return wrapped;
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
// Makes a SafeSet, an intrinsic Set.
//
fn make_set(rt: *Runtime) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .set_constructor);
    return function.construct(rt, constructor, &.{}, constructor);
}

//
// Returns `set.size` of a SafeSet or SafeMap.
//
fn size_of(rt: *Runtime, collection: Value) Thrown!Value {
    return get_name(rt, collection, "size");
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
// Calls the function the state holds under `name` bound as fn.bind(this, ...arguments).
//
fn bind_shared(rt: *Runtime, state: Value, name: []const u8, this: Value, arguments: []const Value) Thrown!Value {
    return bind(rt, try shared(rt, state, name), this, arguments);
}

//
// Returns `ArrayIsArray(value)`.
//
fn is_array(value: Value) bool {
    return object.is_array(value);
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
// Publishes `{ stream, headers }` on the channel the state holds under `name` when it
// has subscribers.
//
fn publish_stream(rt: *Runtime, state: Value, name: []const u8, stream: Value, headers: Value) Thrown!void {
    if (try subscribed(rt, state, name)) |channel| {
        const message = object.create_plain_object(rt);
        literal_field(rt, message, "stream", stream);
        literal_field(rt, message, "headers", headers);
        _ = try invoke_name(rt, channel, "publish", &.{message});
    }
}

//
// Calls target.emit(name, ...arguments) and returns what it returns.
//
fn emit_event(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    var list: [8]Value = undefined;
    assert(arguments.len < list.len);
    list[0] = text(rt, name);
    @memcpy(list[1 .. arguments.len + 1], arguments);
    return invoke_name(rt, target, "emit", list[0 .. arguments.len + 1]);
}

//
// Calls target.on(name, listener), or once when `once` is set.
//
fn listen(rt: *Runtime, target: Value, name: []const u8, listener: Value, once: bool) Thrown!void {
    _ = try invoke_name(rt, target, if (once) "once" else "on", &.{ text(rt, name), listener });
}

//
// Returns the kState record of a session or stream.
//
fn record_of(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    return get_sym(rt, state, target, "kState");
}

//
// Returns `record.flags & bit` as a boolean.
//
fn has_flag(rt: *Runtime, record: Value, bit: i32) Thrown!bool {
    const flags = try get_name(rt, record, "flags");
    return truthy(try numeric(rt, .bitwise_and, flags, number(@floatFromInt(bit))));
}

//
// Does `record.flags |= bit`.
//
fn set_flag(rt: *Runtime, record: Value, bit: i32) Thrown!void {
    const flags = try get_name(rt, record, "flags");
    try put_name(rt, record, "flags", try numeric(rt, .bitwise_or, flags, number(@floatFromInt(bit))));
}

//
// Does `record.flags &= ~bit`.
//
fn clear_flag(rt: *Runtime, record: Value, bit: i32) Thrown!void {
    const flags = try get_name(rt, record, "flags");
    try put_name(rt, record, "flags", try numeric(rt, .bitwise_and, flags, number(@floatFromInt(~bit))));
}

//
// Does `target[key] |= value`.
//
fn or_assign(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    const held = try get(rt, target, key);
    try put(rt, target, key, try numeric(rt, .bitwise_or, held, value));
}

//
// Does `target[key] &= value`.
//
fn and_assign(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    const held = try get(rt, target, key);
    try put(rt, target, key, try numeric(rt, .bitwise_and, held, value));
}

//
// Does `target[key]++`, or `target[key]--` when `down` is set.
//
fn step(rt: *Runtime, target: Value, key: Value, down: bool) Thrown!void {
    const held = try conversions.to_numeric(rt, try get(rt, target, key));
    const updated = if (down)
        try numeric(rt, .subtract, held, number(1))
    else
        try operators.add(rt, held, number(1));
    try put(rt, target, key, updated);
}

//
// Returns `1 << index` for the field bit index the state holds under `name`.
//
fn bit_of(rt: *Runtime, state: Value, comptime name: []const u8) Thrown!Value {
    return numeric(rt, .shift_left, number(1), try constant(rt, state, name));
}

//
// Returns `${value}`, a template literal's conversion.
//
fn template(rt: *Runtime, value: Value) Thrown!Value {
    return conversions.to_string(rt, value);
}

//
// Returns the concatenation of `parts`, each converted as a template literal does.
//
fn join(rt: *Runtime, parts: []const Value) Thrown!Value {
    var made = text(rt, "");
    for (parts) |part| {
        made = try string.concat(rt, made, try template(rt, part));
    }
    return made;
}

//
// Calls the intrinsic Array.from(items).
//
fn array_from(rt: *Runtime, items: Value) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .array_constructor);
    return invoke_name(rt, constructor, "from", &.{items});
}

//
// Makes `new TypedArray(...arguments)` for the intrinsic typed array whose prototype is
// `prototype`.
//
fn make_typed_array(rt: *Runtime, comptime prototype: runtime_state.Intrinsic, arguments: []const Value) Thrown!Value {
    const constructor = try get_name(rt, runtime_state.intrinsic(rt, prototype), "constructor");
    return function.construct(rt, constructor, arguments, constructor);
}

// ---------------------------------------------------------------------------------------
// internal/url's getURLOrigin.
// ---------------------------------------------------------------------------------------

//
// getURLOrigin(url): the serialized origin of the URL `url` parses to.
// Departure: parsed with node:url's parser where node calls ada through
// internalBinding('url').getOrigin; an input that does not parse throws the TypeError
// with code ERR_INVALID_URL and message 'Invalid URL', without an input property, as
// node's binding throws it.
//
fn get_url_origin(rt: *Runtime, url: Value) Thrown!Value {
    const input = try conversions.to_string(rt, url);
    const allocator = node_url.allocator_of(rt);
    const bytes = node_url.utf8_of_string(rt, input);
    defer allocator.free(bytes);
    var parsed = (url_parser.parse(allocator, bytes, null) catch node_url.out_of_memory(rt)) orelse {
        return node_url.throw_coded(rt, "ERR_INVALID_URL", "Invalid URL", null);
    };
    defer parsed.deinit(allocator);
    const origin = url_parser.origin_of(allocator, &parsed) catch node_url.out_of_memory(rt);
    defer allocator.free(origin);
    return node_url.value_of_utf8(rt, origin);
}

fn get_url_origin_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_url_origin(rt, argument(call, 0));
}

// ---------------------------------------------------------------------------------------
// core.js: emit to onGoawayData.
// ---------------------------------------------------------------------------------------

//
// emit(self, ...args): ReflectApply(self.emit, self, args), top level to avoid creating
// a closure.
//
fn emit_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const self = argument(call, 0);
    const args = if (call.arguments.len > 0) call.arguments[1..] else call.arguments;
    const method = try get_name(rt, self, "emit");
    _ = try function.call(rt, method, self, args);
    return undefined_value;
}

//
// The `() => {}` emitStream adds as an 'error' listener.
//
fn noop_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// emitStream(session, stream, headers, flags, rawHeaders): emits 'stream' on the session,
// or destroys the stream when the session's socket is already destroyed.
//
fn emit_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const session = argument(call, 0);
    const stream = argument(call, 1);
    const socket = try get_sym(rt, state, session, "kSocket");
    if (truthy(try get_optional(rt, socket, define.key_of(rt, "destroyed")))) {
        try listen(rt, stream, "error", make_arrow(rt, noop_body, "", 0, state, &.{}), false);
        _ = try invoke_name(rt, stream, "destroy", &.{});
        return undefined_value;
    }
    _ = try emit_event(rt, session, "stream", &.{ stream, argument(call, 2), argument(call, 3), argument(call, 4) });
    return undefined_value;
}

//
// The `() => stream.push(null)` onSessionHeaders runs in the request's async scope.
//
fn push_null_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try captured(rt, call, 0);
    return invoke_name(rt, stream, "push", &.{null_value});
}

//
// onSessionHeaders(handle, id, cat, flags, headers, sensitiveHeaders) (`this` is the
// session handle): a block of headers arrived for a stream. A new stream gets its
// Http2Stream and the session's 'stream' event on the next tick; a known one gets
// 'headers', 'response', 'push' or 'trailers' on the next tick.
//
fn on_session_headers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handle = argument(call, 0);
    const id = argument(call, 1);
    const cat = argument(call, 2);
    const flags = argument(call, 3);
    const headers = argument(call, 4);
    const sensitive_headers = argument(call, 5);
    const session = try get_sym(rt, state, call.this, "kOwner");
    // Session may have been destroyed mid-receive (e.g. session.destroy() from a
    // 'stream' handler drained via nextTick inside MakeCallback while nghttp2 is
    // still walking the receive buffer). Tear down the C++ stream so subsequent
    // DATA frames do not call CallJSOnreadMethod with a missing onread.
    if (truthy(try get_name(rt, session, "destroyed"))) {
        _ = try invoke_name(rt, handle, "rstStream", &.{try constant(rt, state, "NGHTTP2_REFUSED_STREAM")});
        _ = try invoke_name(rt, handle, "destroy", &.{});
        return undefined_value;
    }
    const session_type = try get_sym(rt, state, session, "kType");
    _ = try invoke_sym(rt, state, session, "kUpdateTimer", &.{});
    const streams = try get_name(rt, try record_of(rt, state, session), "streams");
    const end_of_stream = truthy(try numeric(rt, .bitwise_and, flags, try constant(rt, state, "NGHTTP2_FLAG_END_STREAM")));
    var stream = try node_shared.call_map(rt, streams, "get", &.{id});
    // Convert the array of header name value pairs into an object
    const obj = try call_shared(rt, state, "toHeaderObject", undefined_value, &.{ headers, sensitive_headers });
    if (stream == undefined_value) {
        if (truthy(try get_name(rt, session, "closed"))) {
            // We are not accepting any new streams at this point. This callback
            // should not be invoked at this point in time, but just in case it is,
            // refuse the stream using an RST_STREAM and destroy the handle.
            _ = try invoke_name(rt, handle, "rstStream", &.{try constant(rt, state, "NGHTTP2_REFUSED_STREAM")});
            _ = try invoke_name(rt, handle, "destroy", &.{});
            return undefined_value;
        }
        // session[kType] can be only one of two possible values
        if (same(rt, session_type, try constant(rt, state, "NGHTTP2_SESSION_SERVER"))) {
            stream = try construct_shared(rt, state, "ServerHttp2Stream", &.{ session, handle, id, object.create_plain_object(rt), obj });
            try publish_stream(rt, state, "onServerStreamCreatedChannel", stream, obj);
            try publish_stream(rt, state, "onServerStreamStartChannel", stream, obj);
            if (end_of_stream) {
                _ = try invoke_name(rt, stream, "push", &.{null_value});
            }
            const method = try get(rt, obj, try constant(rt, state, "HTTP2_HEADER_METHOD"));
            if (same(rt, method, try constant(rt, state, "HTTP2_METHOD_HEAD"))) {
                // For head requests, there must not be a body...
                // end the writable side immediately.
                _ = try invoke_name(rt, stream, "end", &.{});
                try set_flag(rt, try record_of(rt, state, stream), STREAM_FLAGS_HEAD_REQUEST);
            }
        } else {
            stream = try construct_shared(rt, state, "ClientHttp2Stream", &.{ session, handle, id, object.create_plain_object(rt) });
            try publish_stream(rt, state, "onClientStreamCreatedChannel", stream, obj);
            try publish_stream(rt, state, "onClientStreamStartChannel", stream, obj);
            if (end_of_stream) {
                _ = try invoke_name(rt, stream, "push", &.{null_value});
            }
            _ = try invoke_name(rt, stream, "end", &.{});
        }
        if (end_of_stream) {
            try put_name(rt, try record_of(rt, state, stream), "endAfterHeaders", true_value);
        }
        try next_tick(rt, state, &.{ try shared(rt, state, "emitStream"), session, stream, obj, flags, headers });
    } else {
        var event: []const u8 = undefined;
        const status = try get(rt, obj, try constant(rt, state, "HTTP2_HEADER_STATUS"));
        if (same(rt, cat, try constant(rt, state, "NGHTTP2_HCAT_RESPONSE"))) {
            if (!end_of_stream and
                status != undefined_value and
                try compare(rt, .greater_equal, status, number(100)) and
                try compare(rt, .less, status, number(200)))
            {
                event = "headers";
            } else {
                event = "response";
            }
        } else if (same(rt, cat, try constant(rt, state, "NGHTTP2_HCAT_PUSH_RESPONSE"))) {
            event = "push";
        } else if (status != undefined_value and try compare(rt, .greater_equal, status, number(200))) {
            event = "response";
        } else {
            event = if (end_of_stream) "trailers" else "headers";
        }
        const stream_session = try get_name(rt, stream, "session");
        if (same(rt, status, try constant(rt, state, "HTTP_STATUS_MISDIRECTED_REQUEST"))) {
            const origin_set = try init_origin_set(rt, state, stream_session);
            try put_name(rt, try record_of(rt, state, stream_session), "originSet", origin_set);
            _ = try call_set(rt, origin_set, "delete", &.{try get_sym(rt, state, stream, "kOrigin")});
        }
        const req_async = try get_sym(rt, state, stream, "kRequestAsyncResource");
        const emit_function = try shared(rt, state, "emit");
        const event_name = text(rt, event);
        if (truthy(req_async)) {
            const tick = try get_name(rt, try shared(rt, state, "process"), "nextTick");
            _ = try invoke_name(rt, req_async, "runInAsyncScope", &.{ tick, null_value, emit_function, stream, event_name, obj, flags, headers });
        } else {
            try next_tick(rt, state, &.{ emit_function, stream, event_name, obj, flags, headers });
        }
        if (std.mem.eql(u8, event, "response") or std.mem.eql(u8, event, "push")) {
            if (try subscribed(rt, state, "onClientStreamFinishChannel")) |channel| {
                const message = object.create_plain_object(rt);
                literal_field(rt, message, "stream", stream);
                literal_field(rt, message, "headers", obj);
                literal_field(rt, message, "flags", flags);
                _ = try invoke_name(rt, channel, "publish", &.{message});
            }
        }
    }
    if (end_of_stream) {
        const req_async = try get_sym(rt, state, stream, "kRequestAsyncResource");
        if (truthy(req_async)) {
            _ = try invoke_name(rt, req_async, "runInAsyncScope", &.{make_arrow(rt, push_null_body, "", 0, state, &.{stream})});
        } else {
            _ = try invoke_name(rt, stream, "push", &.{null_value});
        }
    }
    return undefined_value;
}

//
// tryClose(fd): closes the file descriptor, asserting that closing does not fail.
//
fn try_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    // Try to close the file descriptor. If closing fails, assert because
    // an error really should not happen at this point.
    const if_error = try get_name(rt, try shared(rt, state, "assert"), "ifError");
    _ = try invoke_name(rt, try shared(rt, state, "fs"), "close", &.{ argument(call, 0), if_error });
    return undefined_value;
}

//
// onStreamTrailers() (`this` is the stream handle): the stream is ready for trailers;
// emits 'wantTrailers', or sends empty trailers when nothing listens.
//
fn on_stream_trailers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try get_sym(rt, state, call.this, "kOwner");
    try put_name(rt, try record_of(rt, state, stream), "trailersReady", true_value);
    if (truthy(try get_name(rt, stream, "destroyed")) or truthy(try get_name(rt, stream, "closed"))) {
        return undefined_value;
    }
    if (!truthy(try emit_event(rt, stream, "wantTrailers", &.{}))) {
        // There are no listeners, send empty trailing HEADERS frame and close.
        _ = try invoke_name(rt, stream, "sendTrailers", &.{object.create_plain_object(rt)});
    }
    return undefined_value;
}

//
// submitRstStream(code) (`this` is the stream): submits an RST_STREAM frame, closing the
// stream.
//
fn submit_rst_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handle = try get_sym(rt, state, call.this, "kHandle");
    if (handle != undefined_value) {
        _ = try invoke_name(rt, try get_sym(rt, state, call.this, "kHandle"), "rstStream", &.{argument(call, 0)});
    }
    return undefined_value;
}

//
// sessionListenerAdded(name) (`this` is the session): tells the native side a listener
// for 'ping', 'altsvc', 'remoteSettings', 'priority' or 'frameError' is there.
//
fn session_listener_added_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = argument(call, 0);
    const fields = try get_sym(rt, state, call.this, "kNativeFields");
    if (is_text(rt, name, "ping")) {
        try or_assign(rt, fields, try constant(rt, state, "kBitfield"), try bit_of(rt, state, "kSessionHasPingListeners"));
    } else if (is_text(rt, name, "altsvc")) {
        try or_assign(rt, fields, try constant(rt, state, "kBitfield"), try bit_of(rt, state, "kSessionHasAltsvcListeners"));
    } else if (is_text(rt, name, "remoteSettings")) {
        try or_assign(rt, fields, try constant(rt, state, "kBitfield"), try bit_of(rt, state, "kSessionHasRemoteSettingsListeners"));
    } else if (is_text(rt, name, "priority")) {
        try step(rt, fields, try constant(rt, state, "kSessionPriorityListenerCount"), false);
    } else if (is_text(rt, name, "frameError")) {
        try step(rt, fields, try constant(rt, state, "kSessionFrameErrorListenerCount"), false);
    }
    return undefined_value;
}

//
// sessionListenerRemoved(name) (`this` is the session): tells the native side the last
// such listener is gone, or counts one less.
//
fn session_listener_removed_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = argument(call, 0);
    const this = call.this;
    if (is_text(rt, name, "ping") or is_text(rt, name, "altsvc") or is_text(rt, name, "remoteSettings")) {
        if (try compare(rt, .greater, try invoke_name(rt, this, "listenerCount", &.{name}), number(0))) {
            return undefined_value;
        }
        const bit = if (is_text(rt, name, "ping"))
            try bit_of(rt, state, "kSessionHasPingListeners")
        else if (is_text(rt, name, "altsvc"))
            try bit_of(rt, state, "kSessionHasAltsvcListeners")
        else
            try bit_of(rt, state, "kSessionHasRemoteSettingsListeners");
        const fields = try get_sym(rt, state, this, "kNativeFields");
        try and_assign(rt, fields, try constant(rt, state, "kBitfield"), try operators.bitwise_not(rt, bit));
    } else if (is_text(rt, name, "priority")) {
        try step(rt, try get_sym(rt, state, this, "kNativeFields"), try constant(rt, state, "kSessionPriorityListenerCount"), true);
    } else if (is_text(rt, name, "frameError")) {
        try step(rt, try get_sym(rt, state, this, "kNativeFields"), try constant(rt, state, "kSessionFrameErrorListenerCount"), true);
    }
    return undefined_value;
}

//
// streamListenerAdded(name) and streamListenerRemoved(name) (`this` is the stream):
// count the stream's 'priority' and 'frameError' listeners in its session's fields.
//
fn stream_listener_changed(rt: *Runtime, call: *const NativeCall, down: bool) Thrown!Value {
    const state = node_shared.state_of(call);
    const name = argument(call, 0);
    const session = try get_sym(rt, state, call.this, "kSession");
    if (!truthy(session)) {
        return undefined_value;
    }
    if (is_text(rt, name, "priority")) {
        try step(rt, try get_sym(rt, state, session, "kNativeFields"), try constant(rt, state, "kSessionPriorityListenerCount"), down);
    } else if (is_text(rt, name, "frameError")) {
        try step(rt, try get_sym(rt, state, session, "kNativeFields"), try constant(rt, state, "kSessionFrameErrorListenerCount"), down);
    }
    return undefined_value;
}

fn stream_listener_added_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return stream_listener_changed(rt, call, false);
}

fn stream_listener_removed_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return stream_listener_changed(rt, call, true);
}

//
// onPing(payload) (`this` is the session handle): a PING arrived; emits 'ping'.
//
fn on_ping_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const session = try get_sym(rt, state, call.this, "kOwner");
    if (truthy(try get_name(rt, session, "destroyed"))) {
        return undefined_value;
    }
    _ = try invoke_sym(rt, state, session, "kUpdateTimer", &.{});
    _ = try emit_event(rt, session, "ping", &.{argument(call, 0)});
    return undefined_value;
}

//
// onStreamClose(code, peerReset) (`this` is the stream handle): the stream closed by an
// RST_STREAM or its natural end. Closes its sides, then destroys it at once when it is
// errored or ended, or once its buffered data is read.
//
fn on_stream_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const code = argument(call, 0);
    const peer_reset = argument(call, 1);
    const stream = try get_sym(rt, state, call.this, "kOwner");
    if (!truthy(stream) or truthy(try get_name(rt, stream, "destroyed"))) {
        return false_value;
    }
    if (!truthy(try get_name(rt, stream, "closed"))) {
        _ = try call_shared(rt, state, "closeStream", undefined_value, &.{ stream, code, try shared(rt, state, "kNoRstStream") });
    }
    try put_name(rt, try record_of(rt, state, stream), "fd", number(-1));
    // nghttp2 has already closed the stream, a deferred RST_STREAM is moot.
    try clear_flag(rt, try record_of(rt, state, stream), STREAM_FLAGS_RST_DEFERRED);
    // Defer destroy we actually emit end.
    if (!truthy(try get_name(rt, stream, "readable")) or !same(rt, code, try constant(rt, state, "NGHTTP2_NO_ERROR"))) {
        // If errored or ended, we can destroy immediately.
        _ = try invoke_name(rt, stream, "destroy", &.{});
    } else {
        // Preserve buffered reads after a clean reset, but do not wait for
        // pending writes: the peer reset may prevent them from finishing.
        const listener = if (truthy(peer_reset))
            try get_name(rt, stream, "destroy")
        else
            try get_sym(rt, state, stream, "kMaybeDestroy");
        try listen(rt, stream, "end", listener, false);
        // Push a null so the stream can end whenever the client consumes
        // it completely.
        _ = try invoke_name(rt, stream, "push", &.{null_value});
        // If the user hasn't tried to consume the stream (and this is a server
        // session) then just dump the incoming data so that the stream can
        // be destroyed.
        const stream_session = try get_sym(rt, state, stream, "kSession");
        if (same(rt, try get_sym(rt, state, stream_session, "kType"), try constant(rt, state, "NGHTTP2_SESSION_SERVER")) and
            !truthy(try get_name(rt, try record_of(rt, state, stream), "didRead")) and
            try get_name(rt, stream, "readableFlowing") == null_value)
        {
            _ = try invoke_name(rt, stream, "resume", &.{});
        } else {
            _ = try invoke_name(rt, stream, "read", &.{number(0)});
        }
    }
    return true_value;
}

//
// onSettings() (`this` is the session handle): the peer's settings changed; forgets the
// cached ones and emits 'remoteSettings'.
//
fn on_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const session = try get_sym(rt, state, call.this, "kOwner");
    if (truthy(try get_name(rt, session, "destroyed"))) {
        return undefined_value;
    }
    _ = try invoke_sym(rt, state, session, "kUpdateTimer", &.{});
    try put_sym(rt, state, session, "kRemoteSettings", undefined_value);
    _ = try emit_event(rt, session, "remoteSettings", &.{try get_name(rt, session, "remoteSettings")});
    return undefined_value;
}

//
// onPriority(id, parent, weight, exclusive) (`this` is the session handle): emits
// 'priority' on the stream when it exists, else on the session.
//
fn on_priority_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const id = argument(call, 0);
    const session = try get_sym(rt, state, call.this, "kOwner");
    if (truthy(try get_name(rt, session, "destroyed"))) {
        return undefined_value;
    }
    const streams = try get_name(rt, try record_of(rt, state, session), "streams");
    var emitter = try node_shared.call_map(rt, streams, "get", &.{id});
    if (!truthy(emitter)) {
        emitter = session;
    }
    if (!truthy(try get_name(rt, emitter, "destroyed"))) {
        _ = try invoke_sym(rt, state, emitter, "kUpdateTimer", &.{});
        _ = try emit_event(rt, emitter, "priority", &.{ id, argument(call, 1), argument(call, 2), argument(call, 3) });
    }
    return undefined_value;
}

//
// The setImmediate callback of onFrameError: `stream?.close(code); session.close();`.
//
fn frame_error_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try captured(rt, call, 0);
    const code = try captured(rt, call, 1);
    const session = try captured(rt, call, 2);
    if (!value_module.is_nullish(stream)) {
        _ = try invoke_name(rt, stream, "close", &.{code});
    }
    _ = try invoke_name(rt, session, "close", &.{});
    return undefined_value;
}

//
// onFrameError(id, type, code) (`this` is the session handle): a frame could not be
// sent; emits 'frameError' on the stream or session and closes both on an immediate.
//
fn on_frame_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const id = argument(call, 0);
    const frame_type = argument(call, 1);
    const code = argument(call, 2);
    const session = try get_sym(rt, state, call.this, "kOwner");
    if (truthy(try get_name(rt, session, "destroyed"))) {
        return undefined_value;
    }
    const streams = try get_name(rt, try record_of(rt, state, session), "streams");
    const stream = try node_shared.call_map(rt, streams, "get", &.{id});
    const emitter = if (truthy(stream)) stream else session;
    _ = try invoke_sym(rt, state, emitter, "kUpdateTimer", &.{});
    _ = try emit_event(rt, emitter, "frameError", &.{ frame_type, code, id });
    // When a frameError happens is not uncommon that a pending GOAWAY
    // package from nghttp2 is on flight with a correct error code.
    // We schedule it using setImmediate to give some time for that
    // package to arrive.
    try set_immediate(rt, state, &.{make_arrow(rt, frame_error_close_body, "", 0, state, &.{ stream, code, session })});
    return undefined_value;
}

//
// onAltSvc(stream, origin, alt) (`this` is the session handle): an ALTSVC frame arrived;
// emits 'altsvc'.
//
fn on_alt_svc_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const session = try get_sym(rt, state, call.this, "kOwner");
    if (truthy(try get_name(rt, session, "destroyed"))) {
        return undefined_value;
    }
    _ = try invoke_sym(rt, state, session, "kUpdateTimer", &.{});
    _ = try emit_event(rt, session, "altsvc", &.{ argument(call, 2), argument(call, 1), argument(call, 0) });
    return undefined_value;
}

//
// initOriginSet(session): the session's origin set, made the first time from the socket's
// server name or remote address and port.
//
fn init_origin_set(rt: *Runtime, state: Value, session: Value) Thrown!Value {
    const record = try record_of(rt, state, session);
    var origin_set = try get_name(rt, record, "originSet");
    if (origin_set == undefined_value) {
        const socket = try get_sym(rt, state, session, "kSocket");
        origin_set = try make_set(rt);
        try put_name(rt, record, "originSet", origin_set);
        var host_name = try get_name(rt, socket, "servername");
        if (host_name == null_value or host_name == false_value) {
            if (is_text(rt, try get_name(rt, socket, "remoteFamily"), "IPv6")) {
                host_name = try join(rt, &.{ text(rt, "["), try get_name(rt, socket, "remoteAddress"), text(rt, "]") });
            } else {
                host_name = try get_name(rt, socket, "remoteAddress");
            }
        }
        var origin_string = try join(rt, &.{ text(rt, "https://"), host_name });
        const remote_port = try get_name(rt, socket, "remotePort");
        if (!value_module.is_nullish(remote_port)) {
            origin_string = try string.concat(rt, origin_string, try join(rt, &.{ text(rt, ":"), remote_port }));
        }
        // We have to ensure that it is a properly serialized
        // ASCII origin string. The socket.servername might not
        // be properly ASCII encoded.
        _ = try call_set(rt, origin_set, "add", &.{try get_url_origin(rt, origin_string)});
    }
    return origin_set;
}

fn init_origin_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return init_origin_set(rt, node_shared.state_of(call), argument(call, 0));
}

//
// onOrigin(origins) (`this` is the session handle): an ORIGIN frame arrived; adds its
// origins to an encrypted session's origin set and emits 'origin'.
//
fn on_origin_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const origins = argument(call, 0);
    const session = try get_sym(rt, state, call.this, "kOwner");
    if (truthy(try get_name(rt, session, "destroyed"))) {
        return undefined_value;
    }
    _ = try invoke_sym(rt, state, session, "kUpdateTimer", &.{});
    if (!truthy(try get_name(rt, session, "encrypted")) or truthy(try get_name(rt, session, "destroyed"))) {
        return undefined_value;
    }
    const origin_set = try init_origin_set(rt, state, session);
    var n: f64 = 0;
    while (try compare(rt, .less, number(n), try get_name(rt, origins, "length"))) : (n += 1) {
        const max_size = try get_sym(rt, state, session, "kMaxOriginSetSize");
        if (try compare(rt, .greater_equal, try size_of(rt, origin_set), max_size)) {
            const err = try make_coded(rt, state, "ERR_HTTP2_TOO_MANY_ORIGINS", &.{try get_sym(rt, state, session, "kMaxOriginSetSize")});
            _ = try invoke_name(rt, session, "destroy", &.{err});
            return undefined_value;
        }
        _ = try call_set(rt, origin_set, "add", &.{try get(rt, origins, number(n))});
    }
    _ = try emit_event(rt, session, "origin", &.{origins});
    return undefined_value;
}

//
// onGoawayData(code, lastStreamID, buf) (`this` is the session handle): a GOAWAY frame
// arrived; emits 'goaway', then closes the session gracefully for NO_ERROR or destroys it
// with ERR_HTTP2_SESSION_ERROR for any other code.
//
fn on_goaway_data_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const code = argument(call, 0);
    const last_stream_id = argument(call, 1);
    const session = try get_sym(rt, state, call.this, "kOwner");
    if (truthy(try get_name(rt, session, "destroyed"))) {
        return undefined_value;
    }
    const record = try record_of(rt, state, session);
    try put_name(rt, record, "goawayCode", code);
    try put_name(rt, record, "goawayLastStreamID", last_stream_id);
    _ = try emit_event(rt, session, "goaway", &.{ code, last_stream_id, argument(call, 2) });
    if (same(rt, code, try constant(rt, state, "NGHTTP2_NO_ERROR"))) {
        // If this is a no error goaway, begin shutting down.
        // No new streams permitted, but existing streams may
        // close naturally on their own.
        _ = try invoke_name(rt, session, "close", &.{});
    } else {
        // However, if the code is not NGHTTP_NO_ERROR, destroy the
        // session immediately. We destroy with an error but send a
        // goaway using NGHTTP2_NO_ERROR because there was no error
        // condition on this side of the session that caused the
        // shutdown.
        const err = try make_coded(rt, state, "ERR_HTTP2_SESSION_ERROR", &.{code});
        _ = try invoke_name(rt, session, "destroy", &.{ err, try constant(rt, state, "NGHTTP2_NO_ERROR") });
    }
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// core.js: requestOnConnect to closeSession.
// ---------------------------------------------------------------------------------------

//
// requestOnConnect(headersList, options) (`this` is the client stream): the session is
// connected; submits the request and initializes the stream with its id and handle, or
// destroys the stream or session on an error code.
// Departure: deprecateWeight(options) is left out, as node deprecates the weight option
// (DEP0194).
//
fn request_on_connect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const headers_list = argument(call, 0);
    const options = argument(call, 1);
    const session = try get_sym(rt, state, this, "kSession");
    // At this point, the stream should have already been destroyed during
    // the session.destroy() method. Do nothing else.
    if (session == undefined_value or truthy(try get_name(rt, session, "destroyed"))) {
        return undefined_value;
    }
    // If the session was closed while waiting for the connect, destroy
    // the stream and do not continue with the request.
    if (truthy(try get_name(rt, session, "closed"))) {
        const err = try make_coded(rt, state, "ERR_HTTP2_GOAWAY_SESSION", &.{});
        _ = try invoke_name(rt, this, "destroy", &.{err});
        return undefined_value;
    }
    var stream_options = number(0);
    if (truthy(try get_name(rt, options, "endStream"))) {
        stream_options = try numeric(rt, .bitwise_or, stream_options, try constant(rt, state, "STREAM_OPTION_EMPTY_PAYLOAD"));
    }
    if (truthy(try get_name(rt, options, "waitForTrailers"))) {
        stream_options = try numeric(rt, .bitwise_or, stream_options, try constant(rt, state, "STREAM_OPTION_GET_TRAILERS"));
    }
    // `ret` will be either the reserved stream ID (if positive)
    // or an error code (if negative)
    const parent = try numeric(rt, .bitwise_or, try get_name(rt, options, "parent"), number(0));
    const exclusive = value_module.from_boolean(truthy(try get_name(rt, options, "exclusive")));
    const ret = try invoke_name(rt, try get_sym(rt, state, session, "kHandle"), "request", &.{
        headers_list,
        stream_options,
        parent,
        try constant(rt, state, "NGHTTP2_DEFAULT_WEIGHT"),
        exclusive,
    });
    // In an error condition, one of three possible response codes will be
    // possible:
    // * NGHTTP2_ERR_STREAM_ID_NOT_AVAILABLE - Maximum stream ID is reached, this
    //   is fatal for the session
    // * NGHTTP2_ERR_INVALID_ARGUMENT - Stream was made dependent on itself, this
    //   impacts on this stream.
    // For the first two, emit the error on the session,
    // For the third, emit the error on the stream, it will bubble up to the
    // session if not handled.
    if (value_module.is_number(ret)) {
        if (same(rt, ret, try constant(rt, state, "NGHTTP2_ERR_STREAM_ID_NOT_AVAILABLE"))) {
            const err = try make_coded(rt, state, "ERR_HTTP2_OUT_OF_STREAMS", &.{});
            _ = try invoke_name(rt, this, "destroy", &.{err});
        } else if (same(rt, ret, try constant(rt, state, "NGHTTP2_ERR_INVALID_ARGUMENT"))) {
            const err = try make_coded(rt, state, "ERR_HTTP2_STREAM_SELF_DEPENDENCY", &.{});
            _ = try invoke_name(rt, this, "destroy", &.{err});
        } else {
            const err = try construct_shared(rt, state, "NghttpError", &.{ret});
            _ = try invoke_name(rt, session, "destroy", &.{err});
        }
        return undefined_value;
    }
    _ = try invoke_sym(rt, state, this, "kInit", &.{ try invoke_name(rt, ret, "id", &.{}), ret });
    if (try subscribed(rt, state, "onClientStreamStartChannel")) |channel| {
        const message = object.create_plain_object(rt);
        literal_field(rt, message, "stream", this);
        literal_field(rt, message, "headers", try get_name(rt, this, "sentHeaders"));
        _ = try invoke_name(rt, channel, "publish", &.{message});
    }
    return undefined_value;
}

//
// requestOnError(error) (`this` is the client stream): destroys the stream with the
// error a request on a closed or destroyed session gets.
//
fn request_on_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try invoke_name(rt, call.this, "destroy", &.{argument(call, 0)});
    return undefined_value;
}

//
// setAndValidatePriorityOptions(options): checks the parent, exclusive and silent
// priority options and sets their defaults.
// Departure: deprecateWeight(options) is left out (DEP0194), and the validators are
// called directly, as jsn hides no stack frames.
//
fn set_and_validate_priority_options_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    const parent = try get_name(rt, options, "parent");
    if (parent == undefined_value) {
        try put_name(rt, options, "parent", number(0));
    } else {
        _ = try call_shared(rt, state, "validateNumber", undefined_value, &.{ parent, text(rt, "options.parent"), number(0) });
    }
    const exclusive = try get_name(rt, options, "exclusive");
    if (exclusive == undefined_value) {
        try put_name(rt, options, "exclusive", false_value);
    } else {
        _ = try call_shared(rt, state, "validateBoolean", undefined_value, &.{ exclusive, text(rt, "options.exclusive") });
    }
    const silent = try get_name(rt, options, "silent");
    if (silent == undefined_value) {
        try put_name(rt, options, "silent", false_value);
    } else {
        _ = try call_shared(rt, state, "validateBoolean", undefined_value, &.{ silent, text(rt, "options.silent") });
    }
    return undefined_value;
}

//
// onSessionInternalError(integerCode, customErrorCode) (`this` is the session handle):
// destroys the session with an NghttpError.
//
fn on_session_internal_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const owner = try get_sym(rt, state, call.this, "kOwner");
    if (owner != undefined_value) {
        const err = try construct_shared(rt, state, "NghttpError", &.{ argument(call, 0), argument(call, 1) });
        _ = try invoke_name(rt, try get_sym(rt, state, call.this, "kOwner"), "destroy", &.{err});
    }
    return undefined_value;
}

//
// settingsCallback(cb, ack, duration) (`this` is the session): a SETTINGS frame was
// acknowledged or canceled; calls back and emits 'localSettings' on an acknowledgement.
//
fn settings_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const cb = argument(call, 0);
    const ack = argument(call, 1);
    try step(rt, try record_of(rt, state, this), define.key_of(rt, "pendingAck"), true);
    try put_sym(rt, state, this, "kLocalSettings", undefined_value);
    if (truthy(ack)) {
        const settings = try get_name(rt, this, "localSettings");
        if (is_function(cb)) {
            _ = try function.call(rt, cb, undefined_value, &.{ null_value, settings, argument(call, 2) });
        }
        _ = try emit_event(rt, this, "localSettings", &.{settings});
    } else {
        if (is_function(cb)) {
            _ = try function.call(rt, cb, undefined_value, &.{try make_coded(rt, state, "ERR_HTTP2_SETTINGS_CANCEL", &.{})});
        }
    }
    return undefined_value;
}

//
// submitSettings(settings, callback) (`this` is the session): writes the settings into
// the settings buffer and submits a SETTINGS frame, destroying the session when too many
// wait for an acknowledgement.
//
fn submit_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return undefined_value;
    }
    _ = try invoke_sym(rt, state, this, "kUpdateTimer", &.{});
    _ = try call_shared(rt, state, "updateSettingsBuffer", undefined_value, &.{argument(call, 0)});
    const callback = try bind_shared(rt, state, "settingsCallback", this, &.{argument(call, 1)});
    if (!truthy(try invoke_name(rt, try get_sym(rt, state, this, "kHandle"), "settings", &.{callback}))) {
        _ = try invoke_name(rt, this, "destroy", &.{try make_coded(rt, state, "ERR_HTTP2_MAX_PENDING_SETTINGS_ACK", &.{})});
    }
    return undefined_value;
}

//
// submitGoaway(code, lastStreamID, opaqueData) (`this` is the session): submits a GOAWAY
// frame.
//
fn submit_goaway_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return undefined_value;
    }
    _ = try invoke_sym(rt, state, this, "kUpdateTimer", &.{});
    _ = try invoke_name(rt, try get_sym(rt, state, this, "kHandle"), "goaway", &.{ argument(call, 0), argument(call, 1), argument(call, 2) });
    return undefined_value;
}

//
// Returns whether `prop` is one of the properties proxySocketHandler hands to the
// session itself: setTimeout, ref, unref and destroy.
//
fn is_session_member(rt: *Runtime, prop: Value) bool {
    return is_text(rt, prop, "setTimeout") or is_text(rt, prop, "ref") or
        is_text(rt, prop, "unref") or is_text(rt, prop, "destroy");
}

//
// Returns whether `prop` is one of the socket members proxySocketHandler refuses: emit,
// end, pause, read, resume, write, setEncoding, setKeepAlive and setNoDelay.
//
fn is_forbidden_member(rt: *Runtime, prop: Value) bool {
    const names = [_][]const u8{ "emit", "end", "pause", "read", "resume", "write", "setEncoding", "setKeepAlive", "setNoDelay" };
    for (names) |name| {
        if (is_text(rt, prop, name)) {
            return true;
        }
    }
    return false;
}

//
// proxySocketHandler.get(session, prop): the session's setTimeout, ref, unref and destroy
// bound to it, ERR_HTTP2_NO_SOCKET_MANIPULATION for the members that would touch the
// socket's data, and any other property of the session's socket, a function bound to it.
//
fn proxy_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const session = argument(call, 0);
    const prop = argument(call, 1);
    if (is_session_member(rt, prop)) {
        return bind(rt, try get(rt, session, prop), session, &.{});
    }
    if (is_forbidden_member(rt, prop)) {
        return throw_coded(rt, state, "ERR_HTTP2_NO_SOCKET_MANIPULATION", &.{});
    }
    const socket = try get_sym(rt, state, session, "kSocket");
    if (socket == undefined_value) {
        return throw_coded(rt, state, "ERR_HTTP2_SOCKET_UNBOUND", &.{});
    }
    const value = try get(rt, socket, prop);
    if (is_function(value)) {
        return bind(rt, value, socket, &.{});
    }
    return value;
}

//
// proxySocketHandler.getPrototypeOf(session): the prototype of the session's socket.
//
fn proxy_get_prototype_of_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const socket = try get_sym(rt, state, argument(call, 0), "kSocket");
    if (socket == undefined_value) {
        return throw_coded(rt, state, "ERR_HTTP2_SOCKET_UNBOUND", &.{});
    }
    if (!value_module.is_object(socket)) {
        return @import("../errors.zig").throw_type_error(rt, "Reflect.getPrototypeOf called on non-object");
    }
    return object.get_prototype_of(rt, socket);
}

//
// proxySocketHandler.set(session, prop, value): sets the session's setTimeout, ref,
// unref and destroy, refuses the members that would touch the socket's data, and sets
// any other property on the session's socket.
//
fn proxy_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const session = argument(call, 0);
    const prop = argument(call, 1);
    const value = argument(call, 2);
    if (is_session_member(rt, prop)) {
        try put(rt, session, prop, value);
        return true_value;
    }
    if (is_forbidden_member(rt, prop)) {
        return throw_coded(rt, state, "ERR_HTTP2_NO_SOCKET_MANIPULATION", &.{});
    }
    const socket = try get_sym(rt, state, session, "kSocket");
    if (socket == undefined_value) {
        return throw_coded(rt, state, "ERR_HTTP2_SOCKET_UNBOUND", &.{});
    }
    try put(rt, socket, prop, value);
    return true_value;
}

//
// Makes proxySocketHandler, the object literal with the get, getPrototypeOf and set
// traps of the Proxy session.socket returns.
//
fn create_proxy_socket_handler(rt: *Runtime, state: Value) Value {
    const handler = object.create_plain_object(rt);
    literal_field(rt, handler, "get", make_method(rt, proxy_get_body, "get", 2, state));
    literal_field(rt, handler, "getPrototypeOf", make_method(rt, proxy_get_prototype_of_body, "getPrototypeOf", 1, state));
    literal_field(rt, handler, "set", make_method(rt, proxy_set_body, "set", 3, state));
    return handler;
}

//
// The function pingCallback(cb) returns, pingCallback(ack, duration, payload): calls cb
// with the round trip's duration and payload, or ERR_HTTP2_PING_CANCEL.
//
fn ping_callback_inner_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const cb = try captured(rt, call, 0);
    if (truthy(argument(call, 0))) {
        _ = try function.call(rt, cb, undefined_value, &.{ null_value, argument(call, 1), argument(call, 2) });
    } else {
        _ = try function.call(rt, cb, undefined_value, &.{try make_coded(rt, state, "ERR_HTTP2_PING_CANCEL", &.{})});
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// pingCallback(cb): the function the binding calls when a PING is acknowledged.
//
fn ping_callback(rt: *Runtime, state: Value, cb: Value) Value {
    return make_closure(rt, ping_callback_inner_body, "pingCallback", 3, state, &.{cb});
}

fn ping_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    return node_shared.finish_construct(made, ping_callback(rt, node_shared.state_of(call), argument(call, 0)));
}

//
// validateSettings(settings): checks the custom settings and the range of each setting,
// and that enablePush and enableConnectProtocol are booleans.
// Departure: the plain assertIsObject and error classes are used, as jsn hides no stack
// frames.
//
fn validate_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const settings = argument(call, 0);
    if (settings == undefined_value) {
        return undefined_value;
    }
    const custom_settings = try get_name(rt, settings, "customSettings");
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ custom_settings, text(rt, "customSettings"), text(rt, "Number") });
    if (truthy(try get_name(rt, settings, "customSettings"))) {
        const object_constructor = runtime_state.intrinsic(rt, .object_constructor);
        const entries = try invoke_name(rt, object_constructor, "entries", &.{try get_name(rt, settings, "customSettings")});
        const entries_length = try get_name(rt, entries, "length");
        if (try compare(rt, .greater, entries_length, try shared(rt, state, "MAX_ADDITIONAL_SETTINGS"))) {
            return throw_coded(rt, state, "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS", &.{});
        }
        const count = try node_shared.array_length(rt, entries);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const entry = try node_shared.array_at(rt, entries, index);
            const key = try get(rt, entry, number(0));
            const value = try get(rt, entry, number(1));
            _ = try call_shared(rt, state, "assertWithinRange", undefined_value, &.{ text(rt, "customSettings:id"), number(try conversions.to_number(rt, key)), number(0), number(0xffff) });
            _ = try call_shared(rt, state, "assertWithinRange", undefined_value, &.{ text(rt, "customSettings:value"), number(try conversions.to_number(rt, value)), number(0), number(kMaxInt) });
        }
    }
    const ranges = [_]struct { name: []const u8, min: f64, max: f64 }{
        .{ .name = "headerTableSize", .min = 0, .max = kMaxInt },
        .{ .name = "initialWindowSize", .min = 0, .max = kMaxInitialWindowSize },
        .{ .name = "maxFrameSize", .min = 16384, .max = kMaxFrameSize },
        .{ .name = "maxConcurrentStreams", .min = 0, .max = kMaxStreams },
        .{ .name = "maxHeaderListSize", .min = 0, .max = kMaxInt },
        .{ .name = "maxHeaderSize", .min = 0, .max = kMaxInt },
    };
    for (ranges) |range| {
        _ = try call_shared(rt, state, "assertWithinRange", undefined_value, &.{ text(rt, range.name), try get_name(rt, settings, range.name), number(range.min), number(range.max) });
    }
    const booleans = [_][]const u8{ "enablePush", "enableConnectProtocol" };
    for (booleans) |name| {
        const held = try get_name(rt, settings, name);
        if (held != undefined_value and !value_module.is_boolean(held)) {
            return throw_coded(rt, state, "ERR_HTTP2_INVALID_SETTING_VALUE", &.{ text(rt, name), try get_name(rt, settings, name) });
        }
    }
    return undefined_value;
}

//
// copyAssigned(target), of trackAssignmentsTypedArray: copies the entries that were
// assigned through the proxy to `target`.
//
fn copy_assigned_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const typed_array = try captured(rt, call, 0);
    const modified_entries = try captured(rt, call, 1);
    const typed_array_length = try captured(rt, call, 2);
    const target = argument(call, 0);
    var i: f64 = 0;
    while (try compare(rt, .less, number(i), typed_array_length)) : (i += 1) {
        if (truthy(try get(rt, modified_entries, number(i)))) {
            try put(rt, target, number(i), try get(rt, typed_array, number(i)));
        }
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// The get trap of trackAssignmentsTypedArray's proxy: copyAssigned, else
// ReflectGet(obj, prop, receiver).
//
fn track_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const obj = argument(call, 0);
    const prop = argument(call, 1);
    if (is_text(rt, prop, "copyAssigned")) {
        return captured(rt, call, 0);
    }
    if (!value_module.is_object(obj)) {
        return @import("../errors.zig").throw_type_error(rt, "Reflect.get called on non-object");
    }
    return object.get(rt, obj, try conversions.to_property_key(rt, prop), argument(call, 2));
}

//
// The set trap of trackAssignmentsTypedArray's proxy: marks an index assigned, then
// ReflectSet(obj, prop, value).
//
fn track_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const obj = argument(call, 0);
    const prop = argument(call, 1);
    const value = argument(call, 2);
    const modified_entries = try captured(rt, call, 0);
    // `${+prop}` === prop
    const as_number = try conversions.to_number(rt, prop);
    if (same(rt, try template(rt, number(as_number)), prop)) {
        try put(rt, modified_entries, prop, number(1));
    }
    if (!value_module.is_object(obj)) {
        return @import("../errors.zig").throw_type_error(rt, "Reflect.set called on non-object");
    }
    return value_module.from_boolean(try object.set(rt, obj, try conversions.to_property_key(rt, prop), value, obj));
}

//
// trackAssignmentsTypedArray(typedArray): a proxy of the typed array that records which
// entries were assigned, and whose copyAssigned(target) copies those entries.
//
fn track_assignments_typed_array(rt: *Runtime, state: Value, typed_array: Value) Thrown!Value {
    const typed_array_length = try get_name(rt, typed_array, "length");
    const modified_entries = try make_typed_array(rt, .uint8_array_prototype, &.{typed_array_length});
    const copy_assigned = make_closure(rt, copy_assigned_body, "copyAssigned", 1, state, &.{ typed_array, modified_entries, typed_array_length });
    const handler = object.create_object(rt, null_value);
    literal_field(rt, handler, "get", make_arrow(rt, track_get_body, "get", 3, state, &.{copy_assigned}));
    literal_field(rt, handler, "set", make_arrow(rt, track_set_body, "set", 3, state, &.{modified_entries}));
    return proxy.create(rt, typed_array, handler);
}

fn track_assignments_typed_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try track_assignments_typed_array(rt, node_shared.state_of(call), argument(call, 0));
    return node_shared.finish_construct(made, result);
}

//
// Makes `trackAssignmentsTypedArray(new Uint8Array(kSessionUint8FieldCount))`, the native
// fields a session has while it has no handle.
//
fn make_tracked_fields(rt: *Runtime, state: Value) Thrown!Value {
    const fields = try make_typed_array(rt, .uint8_array_prototype, &.{try constant(rt, state, "kSessionUint8FieldCount")});
    return track_assignments_typed_array(rt, state, fields);
}

//
// Sets `new Uint32Array(this[kNativeFields].buffer, offset, 1)[0] = value`, a limit in
// the native fields.
//
fn set_native_limit(rt: *Runtime, state: Value, session: Value, comptime offset_name: []const u8, value: Value) Thrown!void {
    const buffer = try get_name(rt, try get_sym(rt, state, session, "kNativeFields"), "buffer");
    const uint32 = try make_typed_array(rt, .uint32_array_prototype, &.{ buffer, try constant(rt, state, offset_name), number(1) });
    try put(rt, uint32, number(0), value);
}

//
// setupHandle(socket, type, options) (`this` is the session): makes the binding's
// Http2Session handle once the socket is connected, makes it consume the socket, applies
// the options and initial settings, and emits 'connect' on the next tick.
//
fn setup_handle_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try setup_handle(rt, node_shared.state_of(call), call.this, argument(call, 0), argument(call, 1), argument(call, 2));
    return node_shared.finish_construct(made, undefined_value);
}

fn setup_handle(rt: *Runtime, state: Value, this: Value, socket: Value, session_type: Value, options: Value) Thrown!void {
    // If the session has been destroyed, go ahead and emit 'connect',
    // but do nothing else. The various on('connect') handlers set by
    // core will check for session.destroyed before progressing, this
    // ensures that those at least get cleared out.
    if (truthy(try get_name(rt, this, "destroyed"))) {
        try next_tick(rt, state, &.{ try shared(rt, state, "emit"), this, text(rt, "connect"), this, socket });
        return;
    }
    const has_handle = try get_name(rt, socket, "_handle") != undefined_value;
    _ = try call_shared(rt, state, "assert", undefined_value, &.{
        value_module.from_boolean(has_handle),
        text(rt, "Internal HTTP/2 Failure. The socket is not connected. Please report this as a bug in Node.js"),
    });
    try set_flag(rt, try record_of(rt, state, this), SESSION_FLAGS_READY);
    _ = try call_shared(rt, state, "updateOptionsBuffer", undefined_value, &.{options});
    const remote_custom_settings = try get_name(rt, options, "remoteCustomSettings");
    if (truthy(remote_custom_settings)) {
        _ = try call_shared(rt, state, "remoteCustomSettingsToBuffer", undefined_value, &.{try get_name(rt, options, "remoteCustomSettings")});
    }
    const binding = try shared(rt, state, "binding");
    const handle_class = try get_name(rt, binding, "Http2Session");
    const handle = try function.construct(rt, handle_class, &.{session_type}, handle_class);
    try put_sym(rt, state, handle, "kOwner", this);
    _ = try invoke_name(rt, handle, "consume", &.{try get_name(rt, socket, "_handle")});
    const maybe_destroy = try get_sym(rt, state, this, "kMaybeDestroy");
    try put_name(rt, handle, "ongracefulclosecomplete", try bind(rt, maybe_destroy, this, &.{null_value}));
    try put_sym(rt, state, this, "kHandle", handle);
    if (truthy(try get_sym(rt, state, this, "kNativeFields"))) {
        // If some options have already been set before the handle existed, copy
        // those (and only those) that have manually been set over.
        _ = try invoke_name(rt, try get_sym(rt, state, this, "kNativeFields"), "copyAssigned", &.{try get_name(rt, handle, "fields")});
    }
    try put_sym(rt, state, this, "kNativeFields", try get_name(rt, handle, "fields"));
    if (truthy(try get_name(rt, socket, "encrypted"))) {
        try put_sym(rt, state, this, "kAlpnProtocol", try get_name(rt, socket, "alpnProtocol"));
        try put_sym(rt, state, this, "kEncrypted", true_value);
    } else {
        // 'h2c' is the protocol identifier for HTTP/2 over plain-text. We use
        // it here to identify any session that is not explicitly using an
        // encrypted socket.
        try put_sym(rt, state, this, "kAlpnProtocol", text(rt, "h2c"));
        try put_sym(rt, state, this, "kEncrypted", false_value);
    }
    if (truthy(try call_shared(rt, state, "isUint32", undefined_value, &.{try get_name(rt, options, "maxSessionInvalidFrames")}))) {
        try set_native_limit(rt, state, this, "kSessionMaxInvalidFrames", try get_name(rt, options, "maxSessionInvalidFrames"));
    }
    if (truthy(try call_shared(rt, state, "isUint32", undefined_value, &.{try get_name(rt, options, "maxSessionRejectedStreams")}))) {
        try set_native_limit(rt, state, this, "kSessionMaxRejectedStreams", try get_name(rt, options, "maxSessionRejectedStreams"));
    }
    const given_settings = try get_name(rt, options, "settings");
    const settings = if (is_object_type(given_settings) or given_settings == null_value)
        try get_name(rt, options, "settings")
    else
        object.create_plain_object(rt);
    _ = try invoke_name(rt, this, "settings", &.{settings});
    if (same(rt, session_type, try constant(rt, state, "NGHTTP2_SESSION_SERVER")) and
        is_array(try get_name(rt, options, "origins")))
    {
        const origins = try get_name(rt, options, "origins");
        const method = try get_name(rt, this, "origin");
        const count = try node_shared.array_length(rt, origins);
        var list: std.ArrayList(Value) = .empty;
        const allocator = runtime_state.system_allocator(rt);
        defer list.deinit(allocator);
        runtime_state.root_values(rt, &list.items);
        defer runtime_state.unroot_values(rt, &list.items);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            list.append(allocator, try node_shared.array_at(rt, origins, index)) catch node_url.out_of_memory(rt);
        }
        _ = try function.call(rt, method, this, list.items);
    }
    try next_tick(rt, state, &.{ try shared(rt, state, "emit"), this, text(rt, "connect"), this, socket });
}

//
// emitClose(self, error): emits 'error' when there is an error, then 'close'.
//
fn emit_close(rt: *Runtime, self: Value, err: Value) Thrown!void {
    if (truthy(err)) {
        _ = try emit_event(rt, self, "error", &.{err});
    }
    _ = try emit_event(rt, self, "close", &.{});
}

fn emit_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try emit_close(rt, argument(call, 0), argument(call, 1));
    return node_shared.finish_construct(made, undefined_value);
}

//
// cleanupSession(session): unbinds the session from its socket, handle and server, and
// gives it fresh native fields.
//
fn cleanup_session(rt: *Runtime, state: Value, session: Value) Thrown!void {
    const socket = try get_sym(rt, state, session, "kSocket");
    const handle = try get_sym(rt, state, session, "kHandle");
    const server = try get_sym(rt, state, session, "kServer");
    try put_sym(rt, state, session, "kProxySocket", undefined_value);
    try put_sym(rt, state, session, "kSocket", undefined_value);
    try put_sym(rt, state, session, "kHandle", undefined_value);
    if (truthy(server)) {
        _ = try call_set(rt, try get_sym(rt, state, server, "kSessions"), "delete", &.{session});
    }
    try put_sym(rt, state, session, "kNativeFields", try make_tracked_fields(rt, state));
    if (truthy(handle)) {
        try put_name(rt, handle, "ondone", null_value);
    }
    if (truthy(socket)) {
        try put_sym(rt, state, socket, "kBoundSession", undefined_value);
        try put_sym(rt, state, socket, "kServer", undefined_value);
    }
}

fn cleanup_session_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try cleanup_session(rt, node_shared.state_of(call), argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// The socket 'close' listener of finishSessionClose: `emitClose(session, error)`.
//
fn finish_close_on_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try emit_close(rt, try captured(rt, call, 0), try captured(rt, call, 1));
    return undefined_value;
}

//
// The immediate of finishSessionClose's end callback: `socket.destroy(error)`.
//
fn finish_close_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try invoke_name(rt, try captured(rt, call, 0), "destroy", &.{try captured(rt, call, 1)});
    return undefined_value;
}

//
// The socket.end callback of finishSessionClose: destroys the socket on an immediate
// when session.destroy() was called.
//
fn finish_close_on_end_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const session = try captured(rt, call, 0);
    const err = try captured(rt, call, 1);
    const socket = try captured(rt, call, 2);
    // If session.destroy() was called, destroy the underlying socket. Delay
    // it a bit to try to avoid ECONNRESET on Windows.
    if (!truthy(try get_name(rt, session, "closed"))) {
        try set_immediate(rt, state, &.{make_arrow(rt, finish_close_destroy_body, "", 0, state, &.{ socket, err })});
    }
    return undefined_value;
}

//
// finishSessionClose(session, error): cleans the session up, then ends its socket and
// emits 'close' (after 'error') when the socket closes, or on the next tick when it is
// already destroyed.
//
fn finish_session_close(rt: *Runtime, state: Value, session: Value, err: Value) Thrown!void {
    const socket = try get_sym(rt, state, session, "kSocket");
    try cleanup_session(rt, state, session);
    if (truthy(socket) and !truthy(try get_name(rt, socket, "destroyed"))) {
        try listen(rt, socket, "close", make_arrow(rt, finish_close_on_close_body, "", 0, state, &.{ session, err }), false);
        if (truthy(try get_name(rt, session, "closed"))) {
            // If we're gracefully closing the socket, call resume() so we can detect
            // the peer closing in case binding.Http2Session is already gone.
            _ = try invoke_name(rt, socket, "resume", &.{});
        }
        // Always wait for writable side to finish.
        _ = try invoke_name(rt, socket, "end", &.{make_arrow(rt, finish_close_on_end_body, "", 1, state, &.{ session, err, socket })});
    } else {
        try next_tick(rt, state, &.{ try shared(rt, state, "emitClose"), session, err });
    }
}

fn finish_session_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try finish_session_close(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1));
    return node_shared.finish_construct(made, undefined_value);
}

//
// The pending streams' forEach callback of closeSession: `stream.destroy(cancel)`, and
// the open streams' one, `stream.destroy(error)`.
//
fn destroy_with_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try invoke_name(rt, argument(call, 0), "destroy", &.{try captured(rt, call, 0)});
    return undefined_value;
}

//
// closeSession(session, code, error): marks the session destroyed, clears its timeout,
// destroys its pending and open streams, and destroys the handle, finishing the close
// when the handle is done, or at once when there is none.
//
fn close_session(rt: *Runtime, state: Value, session: Value, code: Value, err: Value) Thrown!void {
    const record = try record_of(rt, state, session);
    // Clear timeout and remove timeout listeners before marking the session
    // destroyed: setTimeout() is a no-op once destroyed, so the idle timer
    // would otherwise stay armed and retain the session.
    _ = try invoke_name(rt, session, "setTimeout", &.{number(0)});
    _ = try invoke_name(rt, session, "removeAllListeners", &.{text(rt, "timeout")});
    try set_flag(rt, record, SESSION_FLAGS_DESTROYED);
    try put_name(rt, record, "destroyCode", code);
    const socket = try get_sym(rt, state, session, "kSocket");
    const handle = try get_sym(rt, state, session, "kHandle");
    // Destroy any pending and open streams
    const pending_streams = try get_name(rt, record, "pendingStreams");
    const streams = try get_name(rt, record, "streams");
    if (try compare(rt, .greater, try size_of(rt, pending_streams), number(0)) or
        try compare(rt, .greater, try size_of(rt, streams), number(0)))
    {
        const cancel = try make_coded(rt, state, "ERR_HTTP2_STREAM_CANCEL", &.{err});
        _ = try call_set(rt, try get_name(rt, record, "pendingStreams"), "forEach", &.{make_arrow(rt, destroy_with_body, "", 1, state, &.{cancel})});
        _ = try node_shared.call_map(rt, try get_name(rt, record, "streams"), "forEach", &.{make_arrow(rt, destroy_with_body, "", 1, state, &.{err})});
    }
    // Destroy the handle if it exists at this point.
    if (handle != undefined_value) {
        try put_name(rt, handle, "ondone", try bind_shared(rt, state, "finishSessionClose", null_value, &.{ session, err }));
        _ = try invoke_name(rt, handle, "destroy", &.{ code, try get_name(rt, socket, "destroyed") });
    } else {
        try finish_session_close(rt, state, session, err);
    }
}

fn close_session_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try close_session(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1), argument(call, 2));
    return node_shared.finish_construct(made, undefined_value);
}

// ---------------------------------------------------------------------------------------
// class Http2Session extends EventEmitter.
// ---------------------------------------------------------------------------------------

//
// The 'connect' listener the constructor adds to a connecting socket: runs setupFn,
// destroying the socket with what it throws.
//
fn setup_on_connect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const setup_fn = try captured(rt, call, 0);
    const socket = try captured(rt, call, 1);
    _ = function.call(rt, setup_fn, undefined_value, &.{}) catch {
        const thrown = @import("../promise.zig").take_exception(rt);
        _ = try invoke_name(rt, socket, "destroy", &.{thrown});
    };
    return undefined_value;
}

//
// The constructor's nextTick: feeds the handle the data the socket already buffered, as
// if it had been received.
//
fn receive_buffered_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = try captured(rt, call, 0);
    const socket = try captured(rt, call, 1);
    // Socket already has some buffered data - emulate receiving it
    // https://github.com/nodejs/node/issues/35475
    // https://github.com/nodejs/node/issues/34532
    if (truthy(try get_name(rt, socket, "readableLength"))) {
        while (true) {
            const buf = try invoke_name(rt, socket, "read", &.{});
            if (buf == null_value) {
                break;
            }
            _ = try invoke_name(rt, try get_sym(rt, state, this, "kHandle"), "receive", &.{buf});
        }
    }
    return undefined_value;
}

//
// constructor(type, options, socket): binds the session to the socket, sets up its state
// and, once the socket is connected, its handle, and tracks its listeners.
// Departure: a node:net Socket that is still connecting has no _handle in jsn and is
// taken as it is; any other socket without a StreamBase handle, which node wraps in a
// JSStreamSocket, throws ERR_INVALID_ARG_TYPE, as jsn has no JSStreamSocket. The event a
// connecting socket's session waits for is always 'connect', as jsn has no
// tls.TLSSocket.
//
fn http2_session_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Http2Session");
    const state = node_shared.state_of(call);
    const session_type = argument(call, 0);
    const options = argument(call, 1);
    const socket = argument(call, 2);
    const parent = try object.get_prototype_of(rt, call.callee);
    const this = try function.construct(rt, parent, &.{}, call.new_target);
    // No validation is performed on the input parameters because this
    // constructor is not exported directly for users.

    // If the session property already exists on the socket,
    // then it has already been bound to an Http2Session instance
    // and cannot be attached again.
    if (try get_sym(rt, state, socket, "kBoundSession") != undefined_value) {
        return throw_coded(rt, state, "ERR_HTTP2_SOCKET_BOUND", &.{});
    }
    try put_sym(rt, state, socket, "kBoundSession", this);
    const socket_handle = try get_name(rt, socket, "_handle");
    if (!truthy(socket_handle) or !truthy(try get_name(rt, socket_handle, "isStreamBase"))) {
        const net_socket = try get_name(rt, try shared(rt, state, "net"), "Socket");
        const is_net_socket = try operators.instance_of(rt, socket, net_socket);
        if (!(is_net_socket and !truthy(socket_handle) and truthy(try get_name(rt, socket, "connecting")))) {
            return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "socket"), text(rt, "Socket"), socket });
        }
    }
    try listen(rt, socket, "error", try shared(rt, state, "socketOnError"), false);
    try listen(rt, socket, "close", try shared(rt, state, "socketOnClose"), false);
    const record = object.create_plain_object(rt);
    literal_field(rt, record, "destroyCode", try constant(rt, state, "NGHTTP2_NO_ERROR"));
    literal_field(rt, record, "flags", number(SESSION_FLAGS_PENDING));
    literal_field(rt, record, "goawayCode", null_value);
    literal_field(rt, record, "goawayLastStreamID", null_value);
    literal_field(rt, record, "streams", try node_shared.make_map(rt));
    literal_field(rt, record, "pendingStreams", try make_set(rt));
    literal_field(rt, record, "pendingAck", number(0));
    literal_field(rt, record, "shutdownWritableCalled", false_value);
    literal_field(rt, record, "writeQueueSize", number(0));
    literal_field(rt, record, "originSet", undefined_value);
    try put_sym(rt, state, this, "kState", record);
    try put_sym(rt, state, this, "kEncrypted", undefined_value);
    try put_sym(rt, state, this, "kAlpnProtocol", undefined_value);
    try put_sym(rt, state, this, "kType", session_type);
    try put_sym(rt, state, this, "kProxySocket", null_value);
    try put_sym(rt, state, this, "kSocket", socket);
    try put_sym(rt, state, this, "kTimeout", null_value);
    try put_sym(rt, state, this, "kHandle", undefined_value);
    try put_sym(rt, state, this, "kStrictSingleValueFields", try get_name(rt, options, "strictSingleValueFields"));
    // Do not use nagle's algorithm
    if (is_function(try get_name(rt, socket, "setNoDelay"))) {
        _ = try invoke_name(rt, socket, "setNoDelay", &.{});
    }
    // Disable TLS renegotiation on the socket
    if (is_function(try get_name(rt, socket, "disableRenegotiation"))) {
        _ = try invoke_name(rt, socket, "disableRenegotiation", &.{});
    }
    const setup_fn = try bind_shared(rt, state, "setupHandle", this, &.{ socket, session_type, options });
    if (truthy(try get_name(rt, socket, "connecting")) or truthy(try get_name(rt, socket, "secureConnecting"))) {
        try listen(rt, socket, "connect", make_arrow(rt, setup_on_connect_body, "", 0, state, &.{ setup_fn, socket }), true);
    } else {
        _ = try function.call(rt, setup_fn, undefined_value, &.{});
    }
    if (!truthy(try get_sym(rt, state, this, "kNativeFields"))) {
        try put_sym(rt, state, this, "kNativeFields", try make_tracked_fields(rt, state));
    }
    try listen(rt, this, "newListener", try shared(rt, state, "sessionListenerAdded"), false);
    try listen(rt, this, "removeListener", try shared(rt, state, "sessionListenerRemoved"), false);
    // Process data on the next tick - a remoteSettings handler may be attached.
    // https://github.com/nodejs/node/issues/35981
    try next_tick(rt, state, &.{make_arrow(rt, receive_buffered_body, "", 0, state, &.{ this, socket })});
    return this;
}

//
// get encrypted(): undefined until the socket is connected, then whether it is a
// TLSSocket.
//
fn encrypted_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_sym(rt, node_shared.state_of(call), call.this, "kEncrypted");
}

//
// get alpnProtocol(): undefined until the socket is connected, then 'h2' or 'h2c'.
//
fn alpn_protocol_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_sym(rt, node_shared.state_of(call), call.this, "kAlpnProtocol");
}

//
// get originSet(): the origins of an encrypted session, as an array.
//
fn origin_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (!truthy(try get_name(rt, call.this, "encrypted")) or truthy(try get_name(rt, call.this, "destroyed"))) {
        return undefined_value;
    }
    return array_from(rt, try init_origin_set(rt, state, call.this));
}

//
// get connecting(): whether the session still waits for the socket to connect.
//
fn connecting_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try record_of(rt, node_shared.state_of(call), call.this);
    const masked = try numeric(rt, .bitwise_and, try get_name(rt, record, "flags"), number(SESSION_FLAGS_READY));
    return value_module.from_boolean(same(rt, masked, number(0)));
}

//
// get closed() and get destroyed(): whether close() or destroy() was called.
//
fn session_flag_getter(comptime bit: i32) NativeBody {
    return struct {
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const record = try record_of(rt, node_shared.state_of(call), call.this);
            return value_module.from_boolean(try has_flag(rt, record, bit));
        }
    }.body;
}

//
// [kUpdateTimer](): resets the timeout counter.
//
fn update_timer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (truthy(try get_name(rt, call.this, "destroyed"))) {
        return undefined_value;
    }
    const timeout = try get_sym(rt, state, call.this, "kTimeout");
    if (truthy(timeout)) {
        _ = try invoke_name(rt, try get_sym(rt, state, call.this, "kTimeout"), "refresh", &.{});
    }
    return undefined_value;
}

//
// setNextStreamID(id): sets the id of the next stream the session makes.
//
fn set_next_stream_id_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const id = argument(call, 0);
    if (truthy(try get_name(rt, call.this, "destroyed"))) {
        return throw_coded(rt, state, "ERR_HTTP2_INVALID_SESSION", &.{});
    }
    _ = try call_shared(rt, state, "validateNumber", undefined_value, &.{ id, text(rt, "id") });
    if (try compare(rt, .less_equal, id, number(0)) or try compare(rt, .greater, id, number(kMaxStreams))) {
        return throw_coded(rt, state, "ERR_OUT_OF_RANGE", &.{ text(rt, "id"), text(rt, "> 0 and <= 4294967295"), id });
    }
    _ = try invoke_name(rt, try get_sym(rt, state, call.this, "kHandle"), "setNextStreamID", &.{id});
    return undefined_value;
}

//
// setLocalWindowSize(windowSize): sets the local endpoint's window size, destroying the
// session when the allocation fails.
//
fn set_local_window_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const window_size = argument(call, 0);
    if (truthy(try get_name(rt, call.this, "destroyed"))) {
        return throw_coded(rt, state, "ERR_HTTP2_INVALID_SESSION", &.{});
    }
    _ = try call_shared(rt, state, "validateInt32", undefined_value, &.{ window_size, text(rt, "windowSize"), number(0) });
    const ret = try invoke_name(rt, try get_sym(rt, state, call.this, "kHandle"), "setLocalWindowSize", &.{window_size});
    if (same(rt, ret, try constant(rt, state, "NGHTTP2_ERR_NOMEM"))) {
        _ = try invoke_name(rt, call.this, "destroy", &.{try make_coded(rt, state, "ERR_HTTP2_NO_MEM", &.{})});
    }
    return undefined_value;
}

//
// ping(payload, callback): sends a PING with an 8-byte payload; the callback gets the
// round trip's duration, or a cancel error at once while connecting or closed.
//
fn ping_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var payload = argument(call, 0);
    var callback = argument(call, 1);
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return throw_coded(rt, state, "ERR_HTTP2_INVALID_SESSION", &.{});
    }
    if (is_function(payload)) {
        callback = payload;
        payload = undefined_value;
    }
    if (truthy(payload)) {
        _ = try call_shared(rt, state, "validateBuffer", undefined_value, &.{ payload, text(rt, "payload") });
        if (!same(rt, try get_name(rt, payload, "byteLength"), number(8))) {
            return throw_coded(rt, state, "ERR_HTTP2_PING_LENGTH", &.{});
        }
    }
    _ = try call_shared(rt, state, "validateFunction", undefined_value, &.{ callback, text(rt, "callback") });
    const cb = ping_callback(rt, state, callback);
    if (truthy(try get_name(rt, this, "connecting")) or truthy(try get_name(rt, this, "closed"))) {
        try next_tick(rt, state, &.{ cb, false_value, number(0.0), payload });
        return undefined_value;
    }
    return invoke_name(rt, try get_sym(rt, state, this, "kHandle"), "ping", &.{ payload, cb });
}

//
// [kInspect](depth, opts): "Http2Session " and the formatted type, closed, destroyed,
// state and settings.
//
fn inspect_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const depth = argument(call, 0);
    if (value_module.is_number(depth) and try compare(rt, .less, depth, number(0))) {
        return this;
    }
    const made = object.create_plain_object(rt);
    literal_field(rt, made, "type", try get_sym(rt, state, this, "kType"));
    literal_field(rt, made, "closed", try get_name(rt, this, "closed"));
    literal_field(rt, made, "destroyed", try get_name(rt, this, "destroyed"));
    literal_field(rt, made, "state", try get_name(rt, this, "state"));
    literal_field(rt, made, "localSettings", try get_name(rt, this, "localSettings"));
    literal_field(rt, made, "remoteSettings", try get_name(rt, this, "remoteSettings"));
    const formatted = try call_shared(rt, state, "format", undefined_value, &.{made});
    return string.concat(rt, text(rt, "Http2Session "), try conversions.to_string(rt, formatted));
}

//
// get socket(): a Proxy of the session that stands for its socket, made the first time.
//
fn socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const proxy_socket = try get_sym(rt, state, call.this, "kProxySocket");
    if (proxy_socket == null_value) {
        const made = try proxy.create(rt, call.this, try shared(rt, state, "proxySocketHandler"));
        try put_sym(rt, state, call.this, "kProxySocket", made);
        return made;
    }
    return proxy_socket;
}

//
// get type(): the session type.
//
fn type_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_sym(rt, node_shared.state_of(call), call.this, "kType");
}

//
// get goawayCode(): the code of a received GOAWAY frame, else NO_ERROR.
//
fn goaway_code_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const code = try get_name(rt, try record_of(rt, state, call.this), "goawayCode");
    if (truthy(code)) {
        return code;
    }
    return constant(rt, state, "NGHTTP2_NO_ERROR");
}

//
// get goawayLastStreamID(): the last stream id of a received GOAWAY frame, else 0.
//
fn goaway_last_stream_id_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const id = try get_name(rt, try record_of(rt, node_shared.state_of(call), call.this), "goawayLastStreamID");
    if (truthy(id)) {
        return id;
    }
    return number(0);
}

//
// get pendingSettingsAck(): whether a SETTINGS frame waits for an acknowledgement.
//
fn pending_settings_ack_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const pending = try get_name(rt, try record_of(rt, node_shared.state_of(call), call.this), "pendingAck");
    return value_module.from_boolean(try compare(rt, .greater, pending, number(0)));
}

//
// get state(): the session's state information, {} while connecting or destroyed.
//
fn state_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (truthy(try get_name(rt, call.this, "connecting")) or truthy(try get_name(rt, call.this, "destroyed"))) {
        return object.create_plain_object(rt);
    }
    return call_shared(rt, state, "getSessionState", undefined_value, &.{try get_sym(rt, state, call.this, "kHandle")});
}

//
// get localSettings(): the local settings in effect, cached until the next
// acknowledgement.
//
fn local_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const settings = try get_sym(rt, state, call.this, "kLocalSettings");
    if (settings != undefined_value) {
        return settings;
    }
    if (truthy(try get_name(rt, call.this, "destroyed")) or truthy(try get_name(rt, call.this, "connecting"))) {
        return object.create_plain_object(rt);
    }
    const made = try call_shared(rt, state, "getSettings", undefined_value, &.{ try get_sym(rt, state, call.this, "kHandle"), false_value });
    try put_sym(rt, state, call.this, "kLocalSettings", made);
    return made;
}

//
// get remoteSettings(): the remote peer's settings in effect, cached while the native
// fields say they are up to date.
//
fn remote_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const bitfield = try get(rt, try get_sym(rt, state, this, "kNativeFields"), try constant(rt, state, "kBitfield"));
    if (truthy(try numeric(rt, .bitwise_and, bitfield, try bit_of(rt, state, "kSessionRemoteSettingsIsUpToDate")))) {
        const settings = try get_sym(rt, state, this, "kRemoteSettings");
        if (settings != undefined_value) {
            return settings;
        }
    }
    if (truthy(try get_name(rt, this, "destroyed")) or truthy(try get_name(rt, this, "connecting"))) {
        return object.create_plain_object(rt);
    }
    try or_assign(rt, try get_sym(rt, state, this, "kNativeFields"), try constant(rt, state, "kBitfield"), try bit_of(rt, state, "kSessionRemoteSettingsIsUpToDate"));
    const made = try call_shared(rt, state, "getSettings", undefined_value, &.{ try get_sym(rt, state, this, "kHandle"), true_value });
    try put_sym(rt, state, this, "kRemoteSettings", made);
    return made;
}

//
// settings(settings, callback): submits a SETTINGS frame, after the socket connects when
// it is still connecting.
//
fn settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const settings = argument(call, 0);
    const callback = argument(call, 1);
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return throw_coded(rt, state, "ERR_HTTP2_INVALID_SESSION", &.{});
    }
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ settings, text(rt, "settings") });
    _ = try call_shared(rt, state, "validateSettings", undefined_value, &.{settings});
    if (truthy(callback)) {
        _ = try call_shared(rt, state, "validateFunction", undefined_value, &.{ callback, text(rt, "callback") });
    }
    try step(rt, try record_of(rt, state, this), define.key_of(rt, "pendingAck"), false);
    const settings_fn = try bind_shared(rt, state, "submitSettings", this, &.{ try spread_copy(rt, settings), callback });
    if (truthy(try get_name(rt, this, "connecting"))) {
        try listen(rt, this, "connect", settings_fn, true);
        return undefined_value;
    }
    _ = try function.call(rt, settings_fn, undefined_value, &.{});
    return undefined_value;
}

//
// goaway(code = NGHTTP2_NO_ERROR, lastStreamID = 0, opaqueData): submits a GOAWAY frame,
// after the socket connects when it is still connecting.
//
fn goaway_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var code = argument(call, 0);
    if (code == undefined_value) {
        code = try constant(rt, state, "NGHTTP2_NO_ERROR");
    }
    var last_stream_id = argument(call, 1);
    if (last_stream_id == undefined_value) {
        last_stream_id = number(0);
    }
    const opaque_data = argument(call, 2);
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return throw_coded(rt, state, "ERR_HTTP2_INVALID_SESSION", &.{});
    }
    if (opaque_data != undefined_value) {
        _ = try call_shared(rt, state, "validateBuffer", undefined_value, &.{ opaque_data, text(rt, "opaqueData") });
    }
    _ = try call_shared(rt, state, "validateNumber", undefined_value, &.{ code, text(rt, "code") });
    _ = try call_shared(rt, state, "validateNumber", undefined_value, &.{ last_stream_id, text(rt, "lastStreamID") });
    const goaway_fn = try bind_shared(rt, state, "submitGoaway", this, &.{ code, last_stream_id, opaque_data });
    if (truthy(try get_name(rt, this, "connecting"))) {
        try listen(rt, this, "connect", goaway_fn, true);
        return undefined_value;
    }
    _ = try function.call(rt, goaway_fn, undefined_value, &.{});
    return undefined_value;
}

//
// destroy(error = NGHTTP2_NO_ERROR, code): destroys the session, making it no longer
// usable; a number error is the code, and an error with no code gets INTERNAL_ERROR.
//
fn destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var err = argument(call, 0);
    if (err == undefined_value) {
        err = try constant(rt, state, "NGHTTP2_NO_ERROR");
    }
    var code = argument(call, 1);
    if (truthy(try get_name(rt, this, "destroyed"))) {
        return undefined_value;
    }
    if (value_module.is_number(err)) {
        code = err;
        err = if (!same(rt, code, try constant(rt, state, "NGHTTP2_NO_ERROR")))
            try make_coded(rt, state, "ERR_HTTP2_SESSION_ERROR", &.{code})
        else
            undefined_value;
    }
    if (code == undefined_value and !value_module.is_nullish(err)) {
        code = try constant(rt, state, "NGHTTP2_INTERNAL_ERROR");
    }
    try close_session(rt, state, this, code, err);
    return undefined_value;
}

//
// close(callback): sends a GOAWAY, marks the session closed so no new streams open, and
// destroys it once its last stream closes.
//
fn close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const callback = argument(call, 0);
    if (truthy(try get_name(rt, this, "closed")) or truthy(try get_name(rt, this, "destroyed"))) {
        return undefined_value;
    }
    try set_flag(rt, try record_of(rt, state, this), SESSION_FLAGS_CLOSED);
    if (is_function(callback)) {
        try listen(rt, this, "close", callback, true);
    }
    _ = try invoke_name(rt, this, "goaway", &.{});
    const handle = try get_sym(rt, state, this, "kHandle");
    if (truthy(handle)) {
        _ = try invoke_name(rt, handle, "setGracefulClose", &.{});
    }
    _ = try invoke_sym(rt, state, this, "kMaybeDestroy", &.{});
    return undefined_value;
}

//
// [EventEmitter.captureRejectionSymbol](err, event, ...args): a rejected 'stream'
// listener destroys the stream; any other destroys the session.
//
fn capture_rejection_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const err = argument(call, 0);
    const event = argument(call, 1);
    if (is_text(rt, event, "stream")) {
        const stream = argument(call, 2);
        _ = try invoke_name(rt, stream, "destroy", &.{err});
    } else {
        _ = try invoke_name(rt, call.this, "destroy", &.{err});
    }
    return undefined_value;
}

//
// [kMaybeDestroy](error): destroys the session when there is an error, or when it is
// closed with no pending or open streams and no pending data.
//
fn maybe_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const err = argument(call, 0);
    if (value_module.is_nullish(err)) {
        const handle = try get_sym(rt, state, this, "kHandle");
        const has_pending_data = truthy(handle) and truthy(try invoke_name(rt, handle, "hasPendingData", &.{}));
        const record = try record_of(rt, state, this);
        // Do not destroy if we're not closed and there are pending/open streams
        if (!truthy(try get_name(rt, this, "closed")) or
            try compare(rt, .greater, try size_of(rt, try get_name(rt, record, "streams")), number(0)) or
            try compare(rt, .greater, try size_of(rt, try get_name(rt, record, "pendingStreams")), number(0)) or
            has_pending_data)
        {
            return undefined_value;
        }
    }
    _ = try invoke_name(rt, this, "destroy", &.{err});
    return undefined_value;
}

//
// _onTimeout(): callTimeout(this, this).
//
fn on_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try call_shared(rt, node_shared.state_of(call), "callTimeout", undefined_value, &.{ call.this, call.this });
    return undefined_value;
}

//
// ref() and unref(): ref or unref the socket.
//
fn ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (truthy(try get_sym(rt, state, call.this, "kSocket"))) {
        _ = try invoke_name(rt, try get_sym(rt, state, call.this, "kSocket"), "ref", &.{});
    }
    return undefined_value;
}

fn unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (truthy(try get_sym(rt, state, call.this, "kSocket"))) {
        _ = try invoke_name(rt, try get_sym(rt, state, call.this, "kSocket"), "unref", &.{});
    }
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// class ServerHttp2Session extends Http2Session.
// ---------------------------------------------------------------------------------------

//
// constructor(options, socket, server): a server session, registered with its server.
//
fn server_session_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ServerHttp2Session");
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    const socket = argument(call, 1);
    const server = argument(call, 2);
    const parent = try object.get_prototype_of(rt, call.callee);
    const session_type = try constant(rt, state, "NGHTTP2_SESSION_SERVER");
    const this = try function.construct(rt, parent, &.{ session_type, options, socket }, call.new_target);
    try put_sym(rt, state, this, "kServer", server);
    if (truthy(server)) {
        _ = try call_set(rt, try get_sym(rt, state, server, "kSessions"), "add", &.{this});
    }
    // This is a bit inaccurate because it does not reflect changes to
    // number of listeners made after the session was created. This should
    // not be an issue in practice. Additionally, the 'priority' event on
    // server instances (or any other object) is fully undocumented.
    const count = if (truthy(server))
        try invoke_name(rt, server, "listenerCount", &.{text(rt, "priority")})
    else
        number(0);
    try put(rt, try get_sym(rt, state, this, "kNativeFields"), try constant(rt, state, "kSessionPriorityListenerCount"), count);
    return this;
}

//
// get server(): the server the session belongs to.
//
fn server_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_sym(rt, node_shared.state_of(call), call.this, "kServer");
}

//
// Returns `kQuotedString.test(value)` for a string, /^[\x09\x20-\x5b\x5d-\x7e\x80-\xff]*$/.
// Departure: a loop over the code units with the same ranges.
//
fn is_quoted_string(rt: *Runtime, value: Value) bool {
    const units = string.units_of(rt, value);
    var index: usize = 0;
    while (index < string.units_length(units)) : (index += 1) {
        const unit = string.unit_at(units, index);
        const allowed = unit == 0x09 or (unit >= 0x20 and unit <= 0x5b) or
            (unit >= 0x5d and unit <= 0x7e) or (unit >= 0x80 and unit <= 0xff);
        if (!allowed) {
            return false;
        }
    }
    return true;
}

//
// altsvc(alt, originOrStream): submits an ALTSVC frame for an origin or a stream id.
//
fn altsvc_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const alt = argument(call, 0);
    const origin_or_stream = argument(call, 1);
    if (truthy(try get_name(rt, call.this, "destroyed"))) {
        return throw_coded(rt, state, "ERR_HTTP2_INVALID_SESSION", &.{});
    }
    var stream = number(0);
    var origin = undefined_value;
    if (value_module.is_string(origin_or_stream)) {
        origin = try get_url_origin(rt, origin_or_stream);
        if (is_text(rt, origin, "null")) {
            return throw_coded(rt, state, "ERR_HTTP2_ALTSVC_INVALID_ORIGIN", &.{});
        }
    } else if (value_module.is_number(origin_or_stream)) {
        const unsigned = try numeric(rt, .shift_right_unsigned, origin_or_stream, number(0));
        if (!same(rt, unsigned, origin_or_stream) or same(rt, origin_or_stream, number(0))) {
            return throw_coded(rt, state, "ERR_OUT_OF_RANGE", &.{ text(rt, "originOrStream"), text(rt, "> 0 && < 4294967296"), origin_or_stream });
        }
        stream = origin_or_stream;
    } else if (origin_or_stream != undefined_value) {
        // Allow origin to be passed a URL or object with origin property
        if (is_object_type(origin_or_stream)) {
            origin = try get_name(rt, origin_or_stream, "origin");
        }
        // Note: if originOrStream is an object with an origin property other
        // than a URL, then it is possible that origin will be malformed.
        // We do not verify that here. Users who go that route need to
        // ensure they are doing the right thing or the payload data will
        // be invalid.
        if (!value_module.is_string(origin)) {
            const expected = array.create_array_from(rt, &.{ text(rt, "string"), text(rt, "number"), text(rt, "URL"), text(rt, "object") });
            return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "originOrStream"), expected, origin_or_stream });
        } else if (is_text(rt, origin, "null") or string.length_of(origin) == 0) {
            return throw_coded(rt, state, "ERR_HTTP2_ALTSVC_INVALID_ORIGIN", &.{});
        }
    }
    _ = try call_shared(rt, state, "validateString", undefined_value, &.{ alt, text(rt, "alt") });
    if (!is_quoted_string(rt, alt)) {
        return throw_coded(rt, state, "ERR_INVALID_CHAR", &.{text(rt, "alt")});
    }
    // Max length permitted for ALTSVC
    const origin_length: f64 = if (origin != undefined_value) @floatFromInt(string.length_of(origin)) else 0;
    if (@as(f64, @floatFromInt(string.length_of(alt))) + origin_length > kMaxALTSVC) {
        return throw_coded(rt, state, "ERR_HTTP2_ALTSVC_LENGTH", &.{});
    }
    const origin_text = if (truthy(origin)) origin else text(rt, "");
    _ = try invoke_name(rt, try get_sym(rt, state, call.this, "kHandle"), "altsvc", &.{ stream, origin_text, alt });
    return undefined_value;
}

//
// origin(...origins): submits an ORIGIN frame with the origins, given as strings, URLs
// or objects with an origin property.
//
fn origin_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const origins = call.arguments;
    if (truthy(try get_name(rt, call.this, "destroyed"))) {
        return throw_coded(rt, state, "ERR_HTTP2_INVALID_SESSION", &.{});
    }
    if (origins.len == 0) {
        return undefined_value;
    }
    var arr = text(rt, "");
    var len: f64 = 0;
    const count = origins.len;
    for (origins[0..count]) |given| {
        var origin = given;
        if (value_module.is_string(origin)) {
            origin = try get_url_origin(rt, origin);
        } else if (is_object_type(origin)) {
            origin = try get_name(rt, origin, "origin");
        }
        _ = try call_shared(rt, state, "validateString", undefined_value, &.{ origin, text(rt, "origin") });
        if (is_text(rt, origin, "null")) {
            return throw_coded(rt, state, "ERR_HTTP2_INVALID_ORIGIN", &.{});
        }
        arr = try join(rt, &.{ arr, origin, text(rt, "\x00") });
        len += @floatFromInt(string.length_of(origin));
    }
    if (len > kMaxALTSVC) {
        return throw_coded(rt, state, "ERR_HTTP2_ORIGIN_LENGTH", &.{});
    }
    _ = try invoke_name(rt, try get_sym(rt, state, call.this, "kHandle"), "origin", &.{ arr, number(@floatFromInt(count)) });
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// class ClientHttp2Session extends Http2Session.
// ---------------------------------------------------------------------------------------

//
// constructor(options, socket): a client session.
//
fn client_session_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ClientHttp2Session");
    const state = node_shared.state_of(call);
    const parent = try object.get_prototype_of(rt, call.callee);
    const session_type = try constant(rt, state, "NGHTTP2_SESSION_CLIENT");
    const this = try function.construct(rt, parent, &.{ session_type, argument(call, 0), argument(call, 1) }, call.new_target);
    try put_sym(rt, state, this, "kPendingRequestCalls", null_value);
    return this;
}

//
// The aborter of a request's signal: destroys the stream with an AbortError.
//
fn aborter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = try captured(rt, call, 0);
    const signal = try captured(rt, call, 1);
    const options = object.create_plain_object(rt);
    literal_field(rt, options, "cause", try get_name(rt, signal, "reason"));
    const err = try construct_shared(rt, state, "AbortError", &.{ undefined_value, options });
    _ = try invoke_name(rt, stream, "destroy", &.{err});
    return undefined_value;
}

//
// The forEach callback that runs a pending request call: `(f) => f()`.
//
fn run_pending_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try function.call(rt, argument(call, 0), undefined_value, &.{});
    return undefined_value;
}

//
// The 'connect' listener that runs the requests made while connecting.
//
fn run_pending_requests_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = try captured(rt, call, 0);
    const pending = try get_sym(rt, state, this, "kPendingRequestCalls");
    _ = try invoke_name(rt, pending, "forEach", &.{make_arrow(rt, run_pending_body, "", 1, state, &.{})});
    try put_sym(rt, state, this, "kPendingRequestCalls", null_value);
    return undefined_value;
}

//
// request(headersParam, options): makes a ClientHttp2Stream for a new request, sent once
// the session is connected; a closed or destroyed session fails the stream on the next
// tick.
//
fn request_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    const headers_param = argument(call, 0);
    var options = argument(call, 1);
    // Keep argument validation synchronous, but defer session-state failures
    // to the returned stream so request retries from stream callbacks do not
    // throw before session lifecycle handlers run.
    var request_error = undefined_value;
    if (truthy(try get_name(rt, this, "destroyed"))) {
        request_error = try make_coded(rt, state, "ERR_HTTP2_INVALID_SESSION", &.{});
    } else if (truthy(try get_name(rt, this, "closed"))) {
        request_error = try make_coded(rt, state, "ERR_HTTP2_GOAWAY_SESSION", &.{});
    }
    _ = try invoke_sym(rt, state, this, "kUpdateTimer", &.{});
    var headers_list = undefined_value;
    var headers_object = undefined_value;
    var raw_headers = undefined_value;
    var scheme = undefined_value;
    var authority = undefined_value;
    var method = undefined_value;
    if (is_array(headers_param)) {
        const prepared = try call_shared(rt, state, "prepareRequestHeadersArray", undefined_value, &.{ headers_param, this });
        raw_headers = try get_name(rt, prepared, "rawHeaders");
        headers_list = try get_name(rt, prepared, "headersList");
        scheme = try get_name(rt, prepared, "scheme");
        authority = try get_name(rt, prepared, "authority");
        method = try get_name(rt, prepared, "method");
    } else if (truthy(headers_param) and is_object_type(headers_param)) {
        const prepared = try call_shared(rt, state, "prepareRequestHeadersObject", undefined_value, &.{ headers_param, this });
        headers_object = try get_name(rt, prepared, "headersObject");
        headers_list = try get_name(rt, prepared, "headersList");
        scheme = try get_name(rt, prepared, "scheme");
        authority = try get_name(rt, prepared, "authority");
        method = try get_name(rt, prepared, "method");
    } else if (headers_param == undefined_value) {
        const prepared = try call_shared(rt, state, "prepareRequestHeadersObject", undefined_value, &.{ object.create_plain_object(rt), this });
        headers_object = try get_name(rt, prepared, "headersObject");
        headers_list = try get_name(rt, prepared, "headersList");
        scheme = try get_name(rt, prepared, "scheme");
        authority = try get_name(rt, prepared, "authority");
        method = try get_name(rt, prepared, "method");
    } else {
        const expected = array.create_array_from(rt, &.{ text(rt, "Object"), text(rt, "Array") });
        return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ text(rt, "headers"), expected, headers_param });
    }
    _ = try call_shared(rt, state, "assertIsObject", undefined_value, &.{ options, text(rt, "options") });
    options = try spread_copy(rt, options);
    _ = try call_shared(rt, state, "setAndValidatePriorityOptions", undefined_value, &.{options});
    const end_stream = try get_name(rt, options, "endStream");
    if (end_stream == undefined_value) {
        // For some methods, we know that a payload is meaningless, so end the
        // stream by default if the user has not specifically indicated a
        // preference.
        try put_name(rt, options, "endStream", try call_shared(rt, state, "isPayloadMeaningless", undefined_value, &.{method}));
    } else {
        _ = try call_shared(rt, state, "validateBoolean", undefined_value, &.{ end_stream, text(rt, "options.endStream") });
    }
    const stream = try construct_shared(rt, state, "ClientHttp2Stream", &.{ this, undefined_value, undefined_value, object.create_plain_object(rt) });
    try put_sym(rt, state, stream, "kSentHeaders", headers_object); // N.b. Only set for object headers, not raw headers
    try put_sym(rt, state, stream, "kRawHeaders", raw_headers); // N.b. Only set for raw headers, not object headers
    try put_sym(rt, state, stream, "kOrigin", try join(rt, &.{ scheme, text(rt, "://"), authority }));
    const req_async = try construct_shared(rt, state, "AsyncResource", &.{text(rt, "PendingRequest")});
    try put_sym(rt, state, stream, "kRequestAsyncResource", req_async);
    // Close the writable side of the stream if options.endStream is set.
    if (truthy(try get_name(rt, options, "endStream"))) {
        _ = try invoke_name(rt, stream, "end", &.{});
    }
    if (truthy(try get_name(rt, options, "waitForTrailers"))) {
        try set_flag(rt, try record_of(rt, state, stream), STREAM_FLAGS_HAS_TRAILERS);
    }
    const signal = try get_name(rt, options, "signal");
    if (truthy(signal)) {
        _ = try call_shared(rt, state, "validateAbortSignal", undefined_value, &.{ signal, text(rt, "options.signal") });
        const aborter = make_arrow(rt, aborter_body, "aborter", 0, state, &.{ stream, signal });
        if (truthy(try get_name(rt, signal, "aborted"))) {
            _ = try function.call(rt, aborter, undefined_value, &.{});
        } else {
            const disposable = try call_shared(rt, state, "addAbortListener", undefined_value, &.{ signal, aborter });
            const dispose = try get(rt, disposable, runtime_state.well_known_symbol(rt, .dispose));
            try listen(rt, stream, "close", dispose, true);
        }
    }
    if (truthy(request_error)) {
        const on_error = try bind_shared(rt, state, "requestOnError", stream, &.{request_error});
        try next_tick(rt, state, &.{try invoke_name(rt, req_async, "bind", &.{on_error})});
    } else {
        const on_connect_inner = try bind_shared(rt, state, "requestOnConnect", stream, &.{ headers_list, options });
        const on_connect = try invoke_name(rt, req_async, "bind", &.{on_connect_inner});
        if (truthy(try get_name(rt, this, "connecting"))) {
            const pending = try get_sym(rt, state, this, "kPendingRequestCalls");
            if (pending != null_value) {
                _ = try invoke_name(rt, pending, "push", &.{on_connect});
            } else {
                try put_sym(rt, state, this, "kPendingRequestCalls", array.create_array_from(rt, &.{on_connect}));
                try listen(rt, this, "connect", make_arrow(rt, run_pending_requests_body, "", 0, state, &.{this}), true);
            }
        } else {
            _ = try function.call(rt, on_connect, undefined_value, &.{});
        }
    }
    try publish_stream(rt, state, "onClientStreamCreatedChannel", stream, try get_name(rt, stream, "sentHeaders"));
    return stream;
}

// ---------------------------------------------------------------------------------------
// core.js: the session functions of the server range.
// ---------------------------------------------------------------------------------------

//
// socketOnError(error) (`this` is the socket): destroys the bound session with the
// socket's error; an ECONNRESET after a GOAWAY destroys it without one.
//
fn socket_on_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const err = argument(call, 0);
    const session = try get_sym(rt, state, call.this, "kBoundSession");
    if (session != undefined_value) {
        // We can ignore ECONNRESET after GOAWAY was received as there's nothing
        // we can do and the other side is fully within its rights to do so.
        if (is_text(rt, try get_name(rt, err, "code"), "ECONNRESET") and
            try get_name(rt, try record_of(rt, state, session), "goawayCode") != null_value)
        {
            return invoke_name(rt, session, "destroy", &.{});
        }
        _ = try invoke_name(rt, session, "destroy", &.{err});
    }
    return undefined_value;
}

//
// sessionOnStream(stream, headers, flags, rawHeaders) (`this` is the session): forwards
// 'stream' to the server.
//
fn session_on_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (try get_sym(rt, state, call.this, "kServer") != undefined_value) {
        _ = try emit_event(rt, try get_sym(rt, state, call.this, "kServer"), "stream", &.{ argument(call, 0), argument(call, 1), argument(call, 2), argument(call, 3) });
    }
    return undefined_value;
}

//
// sessionOnPriority(stream, parent, weight, exclusive) (`this` is the session): forwards
// 'priority' to the server.
//
fn session_on_priority_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (try get_sym(rt, state, call.this, "kServer") != undefined_value) {
        _ = try emit_event(rt, try get_sym(rt, state, call.this, "kServer"), "priority", &.{ argument(call, 0), argument(call, 1), argument(call, 2), argument(call, 3) });
    }
    return undefined_value;
}

//
// sessionOnError(error) (`this` is the session): emits 'sessionError' on the server.
//
fn session_on_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (try get_sym(rt, state, call.this, "kServer") != undefined_value) {
        _ = try emit_event(rt, try get_sym(rt, state, call.this, "kServer"), "sessionError", &.{ argument(call, 0), call.this });
    }
    return undefined_value;
}

//
// sessionOnTimeout() (`this` is the session): emits 'timeout' on the server, or destroys
// the session when nothing listens.
//
fn session_on_timeout_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    // If destroyed or closed already, do nothing
    if (truthy(try get_name(rt, call.this, "destroyed")) or truthy(try get_name(rt, call.this, "closed"))) {
        return undefined_value;
    }
    const server = try get_sym(rt, state, call.this, "kServer");
    if (!truthy(try emit_event(rt, server, "timeout", &.{call.this}))) {
        _ = try invoke_name(rt, call.this, "destroy", &.{}); // No error code, just things down.
    }
    return undefined_value;
}

//
// setupCompat(ev) (`this` is the server): on the first 'request' listener, routes the
// server's streams through the compatibility API.
//
fn setup_compat_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    if (is_text(rt, argument(call, 0), "request")) {
        _ = try invoke_name(rt, this, "removeListener", &.{ text(rt, "newListener"), try shared(rt, state, "setupCompat") });
        const options = try get_sym(rt, state, this, "kOptions");
        const request_class = try get_name(rt, options, "Http2ServerRequest");
        const response_class = try get_name(rt, try get_sym(rt, state, this, "kOptions"), "Http2ServerResponse");
        const listener = try bind_shared(rt, state, "onServerStream", this, &.{ request_class, response_class });
        try listen(rt, this, "stream", listener, false);
    }
    return undefined_value;
}

//
// releaseDetachedStream(stream): releases the native handle of a stream nghttp2 already
// closed that was left out of a destroyed session.
//
fn release_detached_stream(rt: *Runtime, state: Value, stream: Value) Thrown!void {
    const handle = try get_sym(rt, state, stream, "kHandle");
    try put_sym(rt, state, stream, "kHandle", undefined_value);
    if (handle != undefined_value) {
        _ = try invoke_name(rt, handle, "destroy", &.{});
    }
}

fn release_detached_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try release_detached_stream(rt, node_shared.state_of(call), argument(call, 0));
    return node_shared.finish_construct(made, undefined_value);
}

//
// The forEach callback that cancels a stream: `stream.close(NGHTTP2_CANCEL)`.
//
fn cancel_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try invoke_name(rt, argument(call, 0), "close", &.{try constant(rt, state, "NGHTTP2_CANCEL")});
    return undefined_value;
}

//
// The forEach callback of socketOnClose's drain: keeps a closed stream that received all
// its data for detaching, and cancels the others.
//
fn detach_or_cancel_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const stream = argument(call, 0);
    const detached = try captured(rt, call, 0);
    if (truthy(try get_name(rt, stream, "closed")) and truthy(try get_name(rt, try get_name(rt, stream, "_readableState"), "ended"))) {
        try put(rt, detached, try get_name(rt, detached, "length"), stream);
    } else {
        _ = try invoke_name(rt, stream, "close", &.{try constant(rt, state, "NGHTTP2_CANCEL")});
    }
    return undefined_value;
}

//
// socketOnClose() (`this` is the socket): the socket closed; cancels the session's pending
// streams and its open ones (keeping those that received all their data readable when it
// was closing gracefully), closes it and destroys it.
//
fn socket_on_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const session = try get_sym(rt, state, call.this, "kBoundSession");
    if (session == undefined_value) {
        return undefined_value;
    }
    const err = if (truthy(try get_name(rt, session, "connecting")))
        try make_coded(rt, state, "ERR_SOCKET_CLOSED", &.{})
    else
        null_value;
    const record = try record_of(rt, state, session);
    const handle = try get_sym(rt, state, session, "kHandle");
    _ = try call_set(rt, try get_name(rt, record, "pendingStreams"), "forEach", &.{make_arrow(rt, cancel_stream_body, "", 1, state, &.{})});
    if (err == null_value and truthy(try get_name(rt, session, "closed")) and
        try compare(rt, .greater, try size_of(rt, try get_name(rt, record, "streams")), number(0)) and
        handle != undefined_value and !truthy(try invoke_name(rt, handle, "hasPendingData", &.{})))
    {
        // The session is closing gracefully and nghttp2 is done with it, so the
        // remaining streams are already closed. Those that also received all
        // of their data are taken out of the session, so that they stay
        // readable without keeping the session alive, and the session is
        // destroyed. The other streams are cancelled.
        const detached = node_shared.make_array(rt);
        _ = try node_shared.call_map(rt, try get_name(rt, record, "streams"), "forEach", &.{make_arrow(rt, detach_or_cancel_body, "", 1, state, &.{detached})});
        var i: f64 = 0;
        while (try compare(rt, .less, number(i), try get_name(rt, detached, "length"))) : (i += 1) {
            const id = try get_sym(rt, state, try get(rt, detached, number(i)), "kID");
            _ = try node_shared.call_map(rt, try get_name(rt, record, "streams"), "delete", &.{id});
        }
        _ = try invoke_name(rt, session, "close", &.{});
        try close_session(rt, state, session, try constant(rt, state, "NGHTTP2_NO_ERROR"), err);
        i = 0;
        while (try compare(rt, .less, number(i), try get_name(rt, detached, "length"))) : (i += 1) {
            try release_detached_stream(rt, state, try get(rt, detached, number(i)));
        }
        return undefined_value;
    }
    _ = try node_shared.call_map(rt, try get_name(rt, record, "streams"), "forEach", &.{make_arrow(rt, cancel_stream_body, "", 1, state, &.{})});
    _ = try invoke_name(rt, session, "close", &.{});
    try close_session(rt, state, session, try constant(rt, state, "NGHTTP2_NO_ERROR"), err);
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// Setting up the classes.
// ---------------------------------------------------------------------------------------

//
// Makes class Http2Session extends EventEmitter with its members in node's order, then
// setTimeout as core.js defines it after the classes.
//
fn create_http2_session_class(rt: *Runtime, state: Value) Thrown!Value {
    const event_emitter = try shared(rt, state, "EventEmitter");
    const prototype = object.create_object(rt, try get_name(rt, event_emitter, "prototype"));
    const constructor = node_shared.create_class(rt, http2_session_constructor_body, "Http2Session", 3, prototype, event_emitter, state);
    define_getter(rt, prototype, "encrypted", encrypted_body, state);
    define_getter(rt, prototype, "alpnProtocol", alpn_protocol_body, state);
    define_getter(rt, prototype, "originSet", origin_set_body, state);
    define_getter(rt, prototype, "connecting", connecting_body, state);
    define_getter(rt, prototype, "closed", session_flag_getter(SESSION_FLAGS_CLOSED), state);
    define_getter(rt, prototype, "destroyed", session_flag_getter(SESSION_FLAGS_DESTROYED), state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kUpdateTimer"), update_timer_body, 0, state);
    define_method(rt, prototype, "setNextStreamID", set_next_stream_id_body, 1, state);
    define_method(rt, prototype, "setLocalWindowSize", set_local_window_size_body, 1, state);
    define_method(rt, prototype, "ping", ping_body, 2, state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kInspect"), inspect_body, 2, state);
    define_getter(rt, prototype, "socket", socket_body, state);
    define_getter(rt, prototype, "type", type_body, state);
    define_getter(rt, prototype, "goawayCode", goaway_code_body, state);
    define_getter(rt, prototype, "goawayLastStreamID", goaway_last_stream_id_body, state);
    define_getter(rt, prototype, "pendingSettingsAck", pending_settings_ack_body, state);
    define_getter(rt, prototype, "state", state_body, state);
    define_getter(rt, prototype, "localSettings", local_settings_body, state);
    define_getter(rt, prototype, "remoteSettings", remote_settings_body, state);
    define_method(rt, prototype, "settings", settings_body, 2, state);
    define_method(rt, prototype, "goaway", goaway_body, 0, state);
    define_method(rt, prototype, "destroy", destroy_body, 0, state);
    define_method(rt, prototype, "close", close_body, 1, state);
    define_symbol_method(rt, prototype, try get_name(rt, event_emitter, "captureRejectionSymbol"), capture_rejection_body, 2, state);
    define_symbol_method(rt, prototype, try shared(rt, state, "kMaybeDestroy"), maybe_destroy_body, 1, state);
    define_method(rt, prototype, "_onTimeout", on_timeout_body, 0, state);
    define_method(rt, prototype, "ref", ref_body, 0, state);
    define_method(rt, prototype, "unref", unref_body, 0, state);
    // ObjectDefineProperty(Http2Session.prototype, 'setTimeout', setTimeoutValue): the
    // same function Http2Stream.prototype.setTimeout is, enumerable.
    node_shared.define_data(rt, prototype, "setTimeout", try shared(rt, state, "setStreamTimeout"), attribute.default_data);
    return constructor;
}

//
// Makes class ServerHttp2Session extends Http2Session with its members in node's order.
//
fn create_server_session_class(rt: *Runtime, state: Value, parent: Value) Thrown!Value {
    const prototype = object.create_object(rt, try get_name(rt, parent, "prototype"));
    const constructor = node_shared.create_class(rt, server_session_constructor_body, "ServerHttp2Session", 3, prototype, parent, state);
    define_getter(rt, prototype, "server", server_body, state);
    define_method(rt, prototype, "altsvc", altsvc_body, 2, state);
    define_method(rt, prototype, "origin", origin_body, 0, state);
    return constructor;
}

//
// Makes class ClientHttp2Session extends Http2Session with its members in node's order.
//
fn create_client_session_class(rt: *Runtime, state: Value, parent: Value) Thrown!Value {
    const prototype = object.create_object(rt, try get_name(rt, parent, "prototype"));
    const constructor = node_shared.create_class(rt, client_session_constructor_body, "ClientHttp2Session", 2, prototype, parent, state);
    define_method(rt, prototype, "request", request_body, 2, state);
    return constructor;
}

//
// Sets up the session half of core.js, after setup_streams: reads the binding constants
// and field indices it uses, makes its module functions, proxySocketHandler and the
// three session classes, puts each in the state under node's name, and gives the binding
// node's 11 session callbacks with setCallbackFunctions, in node's order.
//
pub fn setup_sessions(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const binding = try shared(rt, state, "binding");
    const constants = try get_name(rt, binding, "constants");
    inline for (constant_names) |name| {
        node_shared.state_set(rt, state, "sessions." ++ name, try get_name(rt, constants, name));
    }
    inline for (field_names) |name| {
        node_shared.state_set(rt, state, "sessions." ++ name, try get_name(rt, binding, name));
    }
    const functions = [_]struct { name: []const u8, body: NativeBody, length: u32 }{
        .{ .name = "getURLOrigin", .body = get_url_origin_body, .length = 1 },
        .{ .name = "emit", .body = emit_body, .length = 1 },
        .{ .name = "emitStream", .body = emit_stream_body, .length = 5 },
        .{ .name = "onSessionHeaders", .body = on_session_headers_body, .length = 6 },
        .{ .name = "tryClose", .body = try_close_body, .length = 1 },
        .{ .name = "onStreamTrailers", .body = on_stream_trailers_body, .length = 0 },
        .{ .name = "submitRstStream", .body = submit_rst_stream_body, .length = 1 },
        .{ .name = "sessionListenerAdded", .body = session_listener_added_body, .length = 1 },
        .{ .name = "sessionListenerRemoved", .body = session_listener_removed_body, .length = 1 },
        .{ .name = "streamListenerAdded", .body = stream_listener_added_body, .length = 1 },
        .{ .name = "streamListenerRemoved", .body = stream_listener_removed_body, .length = 1 },
        .{ .name = "onPing", .body = on_ping_body, .length = 1 },
        .{ .name = "onStreamClose", .body = on_stream_close_body, .length = 2 },
        .{ .name = "onSettings", .body = on_settings_body, .length = 0 },
        .{ .name = "onPriority", .body = on_priority_body, .length = 4 },
        .{ .name = "onFrameError", .body = on_frame_error_body, .length = 3 },
        .{ .name = "onAltSvc", .body = on_alt_svc_body, .length = 3 },
        .{ .name = "initOriginSet", .body = init_origin_set_body, .length = 1 },
        .{ .name = "onOrigin", .body = on_origin_body, .length = 1 },
        .{ .name = "onGoawayData", .body = on_goaway_data_body, .length = 3 },
        .{ .name = "requestOnConnect", .body = request_on_connect_body, .length = 2 },
        .{ .name = "requestOnError", .body = request_on_error_body, .length = 1 },
        .{ .name = "onSessionInternalError", .body = on_session_internal_error_body, .length = 2 },
        .{ .name = "settingsCallback", .body = settings_callback_body, .length = 3 },
        .{ .name = "submitSettings", .body = submit_settings_body, .length = 2 },
        .{ .name = "submitGoaway", .body = submit_goaway_body, .length = 3 },
        .{ .name = "pingCallback", .body = ping_callback_body, .length = 1 },
        .{ .name = "trackAssignmentsTypedArray", .body = track_assignments_typed_array_body, .length = 1 },
        .{ .name = "setupHandle", .body = setup_handle_body, .length = 3 },
        .{ .name = "emitClose", .body = emit_close_body, .length = 2 },
        .{ .name = "cleanupSession", .body = cleanup_session_body, .length = 1 },
        .{ .name = "finishSessionClose", .body = finish_session_close_body, .length = 2 },
        .{ .name = "closeSession", .body = close_session_body, .length = 3 },
        .{ .name = "socketOnError", .body = socket_on_error_body, .length = 1 },
        .{ .name = "sessionOnStream", .body = session_on_stream_body, .length = 4 },
        .{ .name = "sessionOnPriority", .body = session_on_priority_body, .length = 4 },
        .{ .name = "sessionOnError", .body = session_on_error_body, .length = 1 },
        .{ .name = "sessionOnTimeout", .body = session_on_timeout_body, .length = 0 },
        .{ .name = "setupCompat", .body = setup_compat_body, .length = 1 },
        .{ .name = "releaseDetachedStream", .body = release_detached_stream_body, .length = 1 },
        .{ .name = "socketOnClose", .body = socket_on_close_body, .length = 0 },
    };
    inline for (functions) |entry| {
        node_shared.state_set(rt, state, entry.name, node_shared.make_plain_function(rt, entry.body, entry.name, entry.length, state));
    }
    node_shared.state_set(rt, state, "setAndValidatePriorityOptions", make_wrapped(rt, set_and_validate_priority_options_body, 1, state));
    node_shared.state_set(rt, state, "validateSettings", make_wrapped(rt, validate_settings_body, 1, state));
    node_shared.state_set(rt, state, "proxySocketHandler", create_proxy_socket_handler(rt, state));
    const http2_session = try create_http2_session_class(rt, state);
    node_shared.state_set(rt, state, "Http2Session", http2_session);
    node_shared.state_set(rt, state, "ServerHttp2Session", try create_server_session_class(rt, state, http2_session));
    node_shared.state_set(rt, state, "ClientHttp2Session", try create_client_session_class(rt, state, http2_session));
    const callbacks = [_][]const u8{
        "onSessionInternalError", "onPriority",     "onSettings", "onPing",
        "onSessionHeaders",       "onFrameError",   "onGoawayData", "onAltSvc",
        "onOrigin",               "onStreamTrailers", "onStreamClose",
    };
    var arguments: [callbacks.len]Value = undefined;
    for (callbacks, 0..) |name, index| {
        arguments[index] = try shared(rt, state, name);
    }
    _ = try invoke_name(rt, binding, "setCallbackFunctions", &arguments);
}

test {
    _ = @import("node-http2-session.test.zig");
}
