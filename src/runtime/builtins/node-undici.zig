//
// undici's dispatchers, as node v26.15.0 bundles them (undici 8.14.1): lib/global.js,
// which installs an Agent as the global dispatcher, lib/dispatcher/dispatcher.js,
// dispatcher-base.js, agent.js and dispatcher1-wrapper.js. Pool and PoolBase are in
// node-undici-pool.zig and Client in node-undici-client.zig. A field undici keys by a symbol
// is kept under that symbol, which the state holds by its undici name; a file's own
// symbols carry the file's name in front, as agent.kOnDrain. docs/fetch.md explains the
// design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
const value_module = @import("../value.zig");
const errors = @import("node-undici-errors.zig");
const u = @import("node-undici-shared.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = u.argument;
const undefined_value = u.undefined_value;
const null_value = u.null_value;
const true_value = u.true_value;
const false_value = u.false_value;

//
// lib/core/symbols.js, and the symbols each dispatcher file makes for itself.
//
const core_symbols = [_][2][]const u8{
    .{ "kClose", "close" },                                .{ "kDestroy", "destroy" },
    .{ "kDispatch", "dispatch" },                          .{ "kUrl", "url" },
    .{ "kRequestOrigin", "request origin" },               .{ "kOriginless", "originless" },
    .{ "kWriting", "writing" },                            .{ "kResuming", "resuming" },
    .{ "kQueue", "queue" },                                .{ "kConnect", "connect" },
    .{ "kConnecting", "connecting" },                      .{ "kKeepAliveDefaultTimeout", "default keep alive timeout" },
    .{ "kKeepAliveMaxTimeout", "max keep alive timeout" }, .{ "kKeepAliveTimeoutThreshold", "keep alive timeout threshold" },
    .{ "kKeepAliveTimeoutValue", "keep alive timeout" },   .{ "kKeepAlive", "keep alive" },
    .{ "kHeadersTimeout", "headers timeout" },             .{ "kBodyTimeout", "body timeout" },
    .{ "kServerName", "server name" },                     .{ "kLocalAddress", "local address" },
    .{ "kHost", "host" },                                  .{ "kNoRef", "no ref" },
    .{ "kBodyUsed", "used" },                              .{ "kBody", "abstracted request body" },
    .{ "kRunning", "running" },                            .{ "kBlocking", "blocking" },
    .{ "kPending", "pending" },                            .{ "kSize", "size" },
    .{ "kBusy", "busy" },                                  .{ "kQueued", "queued" },
    .{ "kFree", "free" },                                  .{ "kConnected", "connected" },
    .{ "kHasConnectedClient", "has connected client" },    .{ "kClosed", "closed" },
    .{ "kNeedDrain", "need drain" },                       .{ "kReset", "reset" },
    .{ "kResume", "resume" },                              .{ "kOnError", "on error" },
    .{ "kMaxHeadersSize", "max headers size" },            .{ "kRunningIdx", "running index" },
    .{ "kPendingIdx", "pending index" },                   .{ "kError", "error" },
    .{ "kClients", "clients" },                            .{ "kClient", "client" },
    .{ "kParser", "parser" },                              .{ "kOnDestroyed", "destroy callbacks" },
    .{ "kPipelining", "pipelining" },                      .{ "kSocket", "socket" },
    .{ "kHostHeader", "host header" },                     .{ "kConnector", "connector" },
    .{ "kStrictContentLength", "strict content length" },  .{ "kMaxRedirections", "maxRedirections" },
    .{ "kMaxRequests", "maxRequestsPerClient" },           .{ "kProxy", "proxy agent options" },
    .{ "kCounter", "socket request counter" },             .{ "kMaxResponseSize", "max response size" },
    .{ "kHTTP2Session", "http2Session" },                  .{ "kHTTP2Options", "http2 options" },
    .{ "kQueuedAbort", "queued abort" },                   .{ "kHTTP2SessionState", "http2Session state" },
    .{ "kConstruct", "constructable" },                    .{ "kListeners", "listeners" },
    .{ "kHTTPContext", "http context" },                   .{ "kMaxConcurrentStreams", "max concurrent streams" },
    .{ "kHostAuthority", "host authority" },               .{ "kHTTP2InitialWindowSize", "http2 initial window size" },
    .{ "kHTTP2ConnectionWindowSize", "http2 connection window size" }, .{ "kEnableConnectProtocol", "http2session connect protocol" },
    .{ "kRemoteSettings", "http2session remote settings" }, .{ "kHTTP2Stream", "http2session client stream" },
    .{ "kPingInterval", "ping interval" },                 .{ "kUseMilo", "use milo" },
    .{ "kInterceptorKind", "interceptor kind" },
    // dispatcher-base.js
    .{ "base.kOnDestroyed", "onDestroyed" },               .{ "base.kOnClosed", "onClosed" },
    .{ "base.kWebSocketOptions", "webSocketOptions" },     .{ "base.kEventSourceOptions", "eventSourceOptions" },
    // agent.js
    .{ "agent.kOnConnect", "onConnect" },                  .{ "agent.kOnDisconnect", "onDisconnect" },
    .{ "agent.kOnConnectionError", "onConnectionError" },  .{ "agent.kOnDrain", "onDrain" },
    .{ "agent.kFactory", "factory" },                      .{ "agent.kOptions", "options" },
    .{ "agent.kOrigins", "origins" },
};

//
// lib/global.js when it loads: makes the symbols and classes, then installs a new Agent
// unless a global dispatcher is already there.
//
pub fn install(rt: *Runtime, state: Value) Thrown!void {
    try u.make_symbols(rt, state, &core_symbols);
    try u.make_registered_symbol(rt, state, "kDestroyed", "nodejs.stream.destroyed");
    try create_classes(rt, state);
    try @import("node-undici-pool.zig").create_classes(rt, state);
    try @import("node-undici-request.zig").setup(rt, state);
    try @import("node-undici-timers.zig").setup(rt, state);
    try @import("node-undici-connect.zig").setup(rt, state);
    try @import("node-undici-client-h1.zig").setup(rt, state);
    try @import("node-undici-client.zig").create_client_class(rt, state);
    if (try get_global_dispatcher(rt, state) == undefined_value) {
        try set_global_dispatcher(rt, state, try u.construct(rt, try u.held(rt, state, "Agent"), &.{}));
    }
}

fn global_key(rt: *Runtime, key: []const u8) Value {
    return symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, key));
}

//
// getGlobalDispatcher(): globalThis[Symbol.for('undici.globalDispatcher.2')] ??
// fallbackDispatcher.
//
pub fn get_global_dispatcher(rt: *Runtime, state: Value) Thrown!Value {
    const found = try object.get_property(rt, runtime_state.intrinsic(rt, .global_object), global_key(rt, "undici.globalDispatcher.2"));
    if (!u.nullish(found)) return found;
    return u.held(rt, state, "fallbackDispatcher");
}

//
// setGlobalDispatcher(agent): the agent under the version 2 key, and a Dispatcher1Wrapper
// of it under the legacy key, each non-enumerable and non-configurable, or kept in
// fallbackDispatcher when globalThis is not extensible.
//
pub fn set_global_dispatcher(rt: *Runtime, state: Value, agent: Value) Thrown!void {
    if (!u.truthy(agent) or !u.is_function(rt, try u.get(rt, agent, "dispatch"))) {
        return errors.throw(rt, state, "InvalidArgumentError", "Argument agent must implement Agent");
    }
    const global_object = runtime_state.intrinsic(rt, .global_object);
    const attribute = @import("../property-table.zig").attribute;
    const descriptor = object.data_descriptor(agent, attribute.writable);
    object.define_property_or_throw(rt, global_object, global_key(rt, "undici.globalDispatcher.2"), &descriptor) catch {
        const thrown = u.take_exception(rt);
        if (try is_type_error(rt, thrown)) {
            node_shared.state_set(rt, state, "fallbackDispatcher", agent);
            return;
        }
        return u.throw_value(rt, thrown);
    };
    const wrapper_class = try u.held(rt, state, "Dispatcher1Wrapper");
    const legacy = if (try operators.instance_of(rt, agent, wrapper_class)) agent else try u.construct(rt, wrapper_class, &.{agent});
    const legacy_descriptor = object.data_descriptor(legacy, attribute.writable);
    object.define_property_or_throw(rt, global_object, global_key(rt, "undici.globalDispatcher.1"), &legacy_descriptor) catch {
        const thrown = u.take_exception(rt);
        if (!try is_type_error(rt, thrown)) return u.throw_value(rt, thrown);
    };
}

fn is_type_error(rt: *Runtime, value: Value) Thrown!bool {
    return operators.instance_of(rt, value, runtime_state.intrinsic(rt, .type_error_constructor));
}

//
// Dispatcher, DispatcherBase, Agent, Dispatcher1Wrapper and LegacyHandlerWrapper.
//
fn create_classes(rt: *Runtime, state: Value) Thrown!void {
    const emitter = try u.held(rt, state, "EventEmitter");
    const dispatcher = try u.make_class(rt, state, construct_dispatcher, "Dispatcher", 0, emitter);
    try u.method(rt, state, dispatcher, "dispatch", not_implemented, 0);
    try u.method(rt, state, dispatcher, "close", not_implemented, 0);
    try u.method(rt, state, dispatcher, "destroy", not_implemented, 0);
    try u.method(rt, state, dispatcher, "compose", dispatcher_compose, 0);
    node_shared.state_set(rt, state, "Dispatcher", dispatcher);

    const base = try u.make_class(rt, state, construct_dispatcher_base, "DispatcherBase", 1, dispatcher);
    try u.getter(rt, state, base, "webSocketOptions", base_web_socket_options);
    try u.getter(rt, state, base, "eventSourceOptions", base_event_source_options);
    try u.getter(rt, state, base, "destroyed", base_destroyed);
    try u.getter(rt, state, base, "closed", base_closed);
    try u.symbol_getter(rt, state, base, "kHasConnectedClient", base_has_connected_client);
    try u.method(rt, state, base, "close", base_close, 1);
    try u.method(rt, state, base, "destroy", base_destroy, 2);
    try u.method(rt, state, base, "dispatch", base_dispatch, 2);
    node_shared.state_set(rt, state, "DispatcherBase", base);

    const agent = try u.make_class(rt, state, construct_agent, "Agent", 0, base);
    try u.symbol_getter(rt, state, agent, "kRunning", agent_running);
    try u.symbol_method(rt, state, agent, "kDispatch", agent_dispatch, 2);
    try u.symbol_method(rt, state, agent, "kClose", agent_close, 0);
    try u.symbol_method(rt, state, agent, "kDestroy", agent_destroy, 1);
    try u.getter(rt, state, agent, "stats", agent_stats);
    node_shared.state_set(rt, state, "Agent", agent);

    const legacy = try u.make_class(rt, state, construct_legacy_handler, "LegacyHandlerWrapper", 1, try u.global(rt, "Object"));
    try u.method(rt, state, legacy, "onRequestStart", legacy_on_request_start, 2);
    try u.method(rt, state, legacy, "onRequestUpgrade", legacy_on_request_upgrade, 4);
    try u.method(rt, state, legacy, "onResponseStart", legacy_on_response_start, 4);
    try u.method(rt, state, legacy, "onResponseData", legacy_on_response_data, 2);
    try u.method(rt, state, legacy, "onResponseEnd", legacy_on_response_end, 2);
    try u.method(rt, state, legacy, "onResponseError", legacy_on_response_error, 2);
    try u.method(rt, state, legacy, "onBodySent", legacy_on_body_sent, 1);
    try u.method(rt, state, legacy, "onRequestSent", legacy_on_request_sent, 0);
    try u.method(rt, state, legacy, "onResponseStarted", legacy_on_response_started, 0);
    node_shared.state_set(rt, state, "LegacyHandlerWrapper", legacy);
    node_shared.state_set(rt, state, "legacyHandlers", try node_shared.make_weak_map(rt));

    const wrapper = try u.make_class(rt, state, construct_dispatcher1_wrapper, "Dispatcher1Wrapper", 1, dispatcher);
    node_shared.define_kept_method(rt, wrapper, "wrapHandler", wrapper_wrap_handler, 1, state, false, @src());
    try u.method(rt, state, wrapper, "dispatch", wrapper_dispatch, 2);
    try u.getter(rt, state, wrapper, "webSocketOptions", wrapper_web_socket_options);
    try u.getter(rt, state, wrapper, "eventSourceOptions", wrapper_event_source_options);
    try u.method(rt, state, wrapper, "close", wrapper_close, 0);
    try u.method(rt, state, wrapper, "destroy", wrapper_destroy, 0);
    node_shared.state_set(rt, state, "Dispatcher1Wrapper", wrapper);
    node_shared.state_set(rt, state, "wrappedDispatchers", try node_shared.make_weak_map(rt));
}

// ---------------------------------------------------------------------------------------
// Dispatcher

pub fn construct_dispatcher(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Dispatcher");
    return u.super_construct(rt, try u.held(rt, state, "EventEmitter"), &.{}, call_info.new_target);
}

pub fn not_implemented(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = call_info;
    return u.throw_value(rt, try u.construct_global(rt, "Error", &.{u.text(rt, "not implemented")}));
}

//
// Dispatcher.prototype.compose(...args): wraps dispatch in each interceptor in turn,
// refusing a cache interceptor composed before a redirect one, and gives a Proxy whose
// dispatch is the composed one.
//
pub fn dispatcher_compose(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const array_class = try u.global(rt, "Array");
    const args = u.array(rt);
    for (call_info.arguments) |item| try u.push(rt, args, item);
    const first = if (call_info.arguments.len > 0) call_info.arguments[0] else undefined_value;
    const interceptors = if (u.truthy(try u.call(rt, array_class, "isArray", &.{first}))) first else args;
    const originless = try u.sget(rt, state, self, "kOriginless");
    const interceptor_origin = if (originless == true_value) null_value else try u.optional(rt, try u.sget(rt, state, self, "kUrl"), "origin");
    var dispatch = try u.call(rt, try u.get(rt, self, "dispatch"), "bind", &.{self});
    const order_sensitive = u.array(rt);
    const count = try u.length_of(rt, interceptors);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const interceptor = try u.at(rt, interceptors, index);
        if (u.nullish(interceptor)) continue;
        if (!u.is_function(rt, interceptor)) {
            const kind = operators.type_of(rt, interceptor);
            return u.throw_value(rt, try u.construct_global(rt, "TypeError", &.{try u.concat(rt, &.{ u.text(rt, "invalid interceptor, expected function received "), kind })}));
        }
        const kind = try u.sget(rt, state, interceptor, "kInterceptorKind");
        if (!u.nullish(kind)) try u.push(rt, order_sensitive, kind);
        dispatch = try u.invoke(rt, interceptor, undefined_value, &.{ dispatch, interceptor_origin });
        if (u.nullish(dispatch) or !u.is_function(rt, dispatch) or !operators.strictly_equal(rt, try u.get(rt, dispatch, "length"), u.number(2))) {
            return u.throw_value(rt, try u.construct_global(rt, "TypeError", &.{u.text(rt, "invalid interceptor")}));
        }
    }
    const cache_index = u.num(try u.call(rt, order_sensitive, "indexOf", &.{u.text(rt, "cache")}));
    const redirect_index = u.num(try u.call(rt, order_sensitive, "indexOf", &.{u.text(rt, "redirect")}));
    if (cache_index != -1 and redirect_index != -1 and cache_index < redirect_index) {
        return errors.throw(rt, state, "InvalidArgumentError", "the cache interceptor must be composed after the redirect interceptor; composing the cache before the redirect disables the cache's cross-origin and credential redirect guards (GHSA-75VM-9G8F-99J4, GHSA-MQG3-3V4R-CM32, GHSA-4W7W-5XRC-9H26, GHSA-7XG3-FPHP-28HG)");
    }
    const context = u.plain(rt);
    try u.put(rt, context, "dispatch", dispatch);
    try u.put(rt, context, "self", self);
    const composed = u.closure(rt, composed_dispatch, "", 2, state, context);
    try u.put(rt, context, "composed", composed);
    const traps = u.plain(rt);
    try u.put(rt, traps, "get", u.closure(rt, compose_proxy_get, "get", 2, state, context));
    return u.construct_global(rt, "Proxy", &.{ self, traps });
}

pub fn composed_dispatch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    const self = try u.get(rt, context, "self");
    var opts = argument(call_info, 0);
    const url = try u.sget(rt, state, self, "kUrl");
    if (u.truthy(opts) and value_module.is_object(opts) and !u.truthy(try u.get(rt, opts, "origin")) and u.truthy(url)) {
        const origin = u.plain(rt);
        try u.put(rt, origin, "origin", try u.get(rt, url, "origin"));
        opts = try u.spread(rt, &.{ opts, origin });
    }
    return u.invoke(rt, try u.get(rt, context, "dispatch"), undefined_value, &.{ opts, argument(call_info, 1) });
}

pub fn compose_proxy_get(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    const target = argument(call_info, 0);
    const key = argument(call_info, 1);
    if (u.is_text(rt, key, "dispatch")) return u.get(rt, context, "composed");
    return object.get_property(rt, target, try conversions.to_property_key(rt, key));
}

// ---------------------------------------------------------------------------------------
// DispatcherBase

pub fn construct_dispatcher_base(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "DispatcherBase");
    const made = try u.super_construct(rt, try u.held(rt, state, "Dispatcher"), &.{}, call_info.new_target);
    try init_dispatcher_base(rt, state, made, argument(call_info, 0));
    return made;
}

//
// DispatcherBase's fields and constructor body.
//
pub fn init_dispatcher_base(rt: *Runtime, state: Value, self: Value, opts: Value) Thrown!void {
    try u.sput(rt, state, self, "kDestroyed", false_value);
    try u.sput(rt, state, self, "base.kOnDestroyed", null_value);
    try u.sput(rt, state, self, "kClosed", false_value);
    try u.sput(rt, state, self, "base.kOnClosed", null_value);
    var web_socket = try u.optional(rt, opts, "webSocket");
    if (u.nullish(web_socket)) web_socket = u.plain(rt);
    try u.sput(rt, state, self, "base.kWebSocketOptions", web_socket);
    var event_source = try u.optional(rt, opts, "eventSource");
    if (u.nullish(event_source)) event_source = u.plain(rt);
    try u.sput(rt, state, self, "base.kEventSourceOptions", event_source);
}

//
// A dispatcher made with DispatcherBase as its base class, through new.target: the class
// constructors below call this as their super().
//
pub fn super_dispatcher_base(rt: *Runtime, state: Value, opts: Value, new_target: Value) Thrown!Value {
    const made = try u.super_construct(rt, try u.held(rt, state, "Dispatcher"), &.{}, new_target);
    try init_dispatcher_base(rt, state, made, opts);
    return made;
}

pub fn base_web_socket_options(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const options = try u.sget(rt, state, call_info.this, "base.kWebSocketOptions");
    const made = u.plain(rt);
    var fragments = try u.get(rt, options, "maxFragments");
    if (u.nullish(fragments)) fragments = u.number(128);
    var payload = try u.get(rt, options, "maxPayloadSize");
    if (u.nullish(payload)) payload = u.number(128 * 1024 * 1024);
    try u.put(rt, made, "maxFragments", fragments);
    try u.put(rt, made, "maxPayloadSize", payload);
    return made;
}

pub fn base_event_source_options(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const options = try u.sget(rt, state, call_info.this, "base.kEventSourceOptions");
    const made = u.plain(rt);
    var size = try u.get(rt, options, "maxEventSize");
    if (u.nullish(size)) size = try u.held(rt, state, "kStringMaxLength");
    try u.put(rt, made, "maxEventSize", size);
    return made;
}

pub fn base_destroyed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.sget(rt, node_shared.state_of(call_info), call_info.this, "kDestroyed");
}

pub fn base_closed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.sget(rt, node_shared.state_of(call_info), call_info.this, "kClosed");
}

pub fn base_has_connected_client(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const connected = try u.sget(rt, node_shared.state_of(call_info), call_info.this, "kConnected");
    return u.boolean(try u.less(rt, u.number(0), connected));
}

//
// The (err, data) => err ? reject(err) : resolve(data) callback of close and destroy.
//
pub fn settle_callback(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const resolvers = u.context_of(call_info);
    const failure = argument(call_info, 0);
    if (u.truthy(failure)) return u.call(rt, resolvers, "reject", &.{failure});
    return u.call(rt, resolvers, "resolve", &.{argument(call_info, 1)});
}

fn with_resolvers(rt: *Runtime) Thrown!Value {
    return u.call(rt, try u.global(rt, "Promise"), "withResolvers", &.{});
}

pub fn call_back_null(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.invoke(rt, u.context_of(call_info), undefined_value, &.{ null_value, null_value });
}

pub fn call_back_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    return u.invoke(rt, try u.get(rt, context, "callback"), undefined_value, &.{ try u.get(rt, context, "error"), null_value });
}

//
// DispatcherBase.prototype.close(callback).
//
pub fn base_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const callback = argument(call_info, 0);
    if (callback == undefined_value) {
        const resolvers = try with_resolvers(rt);
        _ = try u.call(rt, self, "close", &.{u.closure(rt, settle_callback, "", 2, state, resolvers)});
        return u.get(rt, resolvers, "promise");
    }
    if (!u.is_function(rt, callback)) return errors.throw(rt, state, "InvalidArgumentError", "invalid callback");
    if (u.truthy(try u.sget(rt, state, self, "kDestroyed"))) {
        const context = u.plain(rt);
        try u.put(rt, context, "callback", callback);
        try u.put(rt, context, "error", try errors.make(rt, state, "ClientDestroyedError", &.{}));
        try u.queue_microtask(rt, u.closure(rt, call_back_error, "", 0, state, context));
        return undefined_value;
    }
    if (u.truthy(try u.sget(rt, state, self, "kClosed"))) {
        const on_closed = try u.sget(rt, state, self, "base.kOnClosed");
        if (u.truthy(on_closed)) {
            try u.push(rt, on_closed, callback);
        } else {
            try u.queue_microtask(rt, u.closure(rt, call_back_null, "", 0, state, callback));
        }
        return undefined_value;
    }
    try u.sput(rt, state, self, "kClosed", true_value);
    if (u.nullish(try u.sget(rt, state, self, "base.kOnClosed"))) try u.sput(rt, state, self, "base.kOnClosed", u.array(rt));
    try u.push(rt, try u.sget(rt, state, self, "base.kOnClosed"), callback);
    const closed = try u.scall(rt, state, self, "kClose", &.{});
    const then_destroy = try u.call(rt, closed, "then", &.{u.closure(rt, close_then_destroy, "", 0, state, self)});
    _ = try u.call(rt, then_destroy, "then", &.{u.closure(rt, close_then_queue, "", 0, state, self)});
    return undefined_value;
}

pub fn close_then_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.call(rt, u.context_of(call_info), "destroy", &.{});
}

pub fn close_then_queue(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try u.queue_microtask(rt, u.closure(rt, run_on_closed, "onClosed", 0, state, u.context_of(call_info)));
    return undefined_value;
}

fn run_callbacks(rt: *Runtime, callbacks: Value) Thrown!void {
    const count = try u.length_of(rt, callbacks);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        _ = try u.invoke(rt, try u.at(rt, callbacks, index), undefined_value, &.{ null_value, null_value });
    }
}

pub fn run_on_closed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = u.context_of(call_info);
    const callbacks = try u.sget(rt, state, self, "base.kOnClosed");
    try u.sput(rt, state, self, "base.kOnClosed", null_value);
    try run_callbacks(rt, callbacks);
    return undefined_value;
}

//
// DispatcherBase.prototype.destroy(err, callback).
//
pub fn base_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    var failure = argument(call_info, 0);
    var callback = argument(call_info, 1);
    if (u.is_function(rt, failure)) {
        callback = failure;
        failure = null_value;
    }
    if (callback == undefined_value) {
        const resolvers = try with_resolvers(rt);
        _ = try u.call(rt, self, "destroy", &.{ failure, u.closure(rt, settle_callback, "", 2, state, resolvers) });
        return u.get(rt, resolvers, "promise");
    }
    if (!u.is_function(rt, callback)) return errors.throw(rt, state, "InvalidArgumentError", "invalid callback");
    if (u.truthy(try u.sget(rt, state, self, "kDestroyed"))) {
        const on_destroyed = try u.sget(rt, state, self, "base.kOnDestroyed");
        if (u.truthy(on_destroyed)) {
            try u.push(rt, on_destroyed, callback);
        } else {
            try u.queue_microtask(rt, u.closure(rt, call_back_null, "", 0, state, callback));
        }
        return undefined_value;
    }
    if (!u.truthy(failure)) failure = try errors.make(rt, state, "ClientDestroyedError", &.{});
    try u.sput(rt, state, self, "kDestroyed", true_value);
    if (u.nullish(try u.sget(rt, state, self, "base.kOnDestroyed"))) try u.sput(rt, state, self, "base.kOnDestroyed", u.array(rt));
    try u.push(rt, try u.sget(rt, state, self, "base.kOnDestroyed"), callback);
    const destroyed = try u.scall(rt, state, self, "kDestroy", &.{failure});
    _ = try u.call(rt, destroyed, "then", &.{u.closure(rt, destroy_then_queue, "", 0, state, self)});
    return undefined_value;
}

pub fn destroy_then_queue(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try u.queue_microtask(rt, u.closure(rt, run_on_destroyed, "onDestroyed", 0, state, u.context_of(call_info)));
    return undefined_value;
}

pub fn run_on_destroyed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = u.context_of(call_info);
    const callbacks = try u.sget(rt, state, self, "base.kOnDestroyed");
    try u.sput(rt, state, self, "base.kOnDestroyed", null_value);
    try run_callbacks(rt, callbacks);
    return undefined_value;
}

//
// DispatcherBase.prototype.dispatch(opts, handler): a failure before the request is queued
// goes to the handler's onResponseError, and the dispatcher reports itself not busy.
//
pub fn base_dispatch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const opts = argument(call_info, 0);
    const handler = argument(call_info, 1);
    if (!u.truthy(handler) or !value_module.is_object(handler) or u.is_function(rt, handler)) {
        return errors.throw(rt, state, "InvalidArgumentError", "handler must be an object");
    }
    return base_dispatch_try(rt, state, self, opts, handler) catch {
        const thrown = u.take_exception(rt);
        if (!u.is_function(rt, try u.get(rt, handler, "onResponseError"))) return u.throw_value(rt, thrown);
        _ = try u.call(rt, handler, "onResponseError", &.{ null_value, thrown });
        return true_value;
    };
}

fn base_dispatch_try(rt: *Runtime, state: Value, self: Value, opts: Value, handler: Value) Thrown!Value {
    if (!u.truthy(opts) or !value_module.is_object(opts) or u.is_function(rt, opts)) {
        return errors.throw(rt, state, "InvalidArgumentError", "opts must be an object.");
    }
    if (u.truthy(try u.get(rt, opts, "dispatcher"))) {
        return errors.throw(rt, state, "InvalidArgumentError", "opts.dispatcher is not supported by instance methods. Pass opts.dispatcher to the top-level undici functions or call the dispatcher instance method directly.");
    }
    if (u.truthy(try u.sget(rt, state, self, "kDestroyed")) or u.truthy(try u.sget(rt, state, self, "base.kOnDestroyed"))) {
        return u.throw_value(rt, try errors.make(rt, state, "ClientDestroyedError", &.{}));
    }
    if (u.truthy(try u.sget(rt, state, self, "kClosed"))) {
        return u.throw_value(rt, try errors.make(rt, state, "ClientClosedError", &.{}));
    }
    return u.scall(rt, state, self, "kDispatch", &.{ opts, handler });
}

// ---------------------------------------------------------------------------------------
// Agent

//
// The rest of a destructured object: a copy of its own enumerable properties without the
// named ones.
//
pub fn rest_of(rt: *Runtime, source: Value, names: []const []const u8) Thrown!Value {
    const made = try u.spread(rt, &.{source});
    for (names) |name| _ = try object.delete(rt, made, define.key_of(rt, name));
    return made;
}

//
// util.deepClone: JSON.parse(JSON.stringify(obj)).
//
pub fn deep_clone(rt: *Runtime, value: Value) Thrown!Value {
    const json = try u.global(rt, "JSON");
    return u.call(rt, json, "parse", &.{try u.call(rt, json, "stringify", &.{value})});
}

//
// defaultFactory(origin, opts): a Client for one connection, a Pool otherwise.
//
pub fn agent_default_factory(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const origin = argument(call_info, 0);
    const opts = argument(call_info, 1);
    const one = u.truthy(opts) and operators.strictly_equal(rt, try u.get(rt, opts, "connections"), u.number(1));
    return u.construct(rt, try u.held(rt, state, if (one) "Client" else "Pool"), &.{ origin, opts });
}

pub fn construct_agent(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Agent");
    var given = argument(call_info, 0);
    if (given == undefined_value) given = u.plain(rt);
    var factory = try u.get(rt, given, "factory");
    if (factory == undefined_value) factory = node_shared.make_plain_function(rt, agent_default_factory, "defaultFactory", 2, state);
    var max_origins = try u.get(rt, given, "maxOrigins");
    if (max_origins == undefined_value) max_origins = u.number(std.math.inf(f64));
    var connect = try u.get(rt, given, "connect");
    var tls = try u.get(rt, given, "tls");
    const options = try rest_of(rt, given, &.{ "factory", "maxOrigins", "connect", "tls" });
    if (!u.is_function(rt, factory)) return errors.throw(rt, state, "InvalidArgumentError", "factory must be a function.");
    if (!u.nullish(connect) and !u.is_function(rt, connect) and !value_module.is_object(connect)) {
        return errors.throw(rt, state, "InvalidArgumentError", "connect must be a function or an object");
    }
    if (!value_module.is_number(max_origins) or std.math.isNan(u.num(max_origins)) or u.num(max_origins) <= 0) {
        return errors.throw(rt, state, "InvalidArgumentError", "maxOrigins must be a number greater than 0");
    }
    const self = try super_dispatcher_base(rt, state, options, call_info.new_target);
    if (u.truthy(connect) and !u.is_function(rt, connect)) connect = try u.spread(rt, &.{connect});
    if (u.truthy(tls) and !u.is_function(rt, tls)) tls = try u.spread(rt, &.{tls});
    const extra = u.plain(rt);
    try u.put(rt, extra, "maxOrigins", max_origins);
    try u.put(rt, extra, "connect", connect);
    try u.put(rt, extra, "tls", tls);
    try u.sput(rt, state, self, "agent.kOptions", try u.spread(rt, &.{ try deep_clone(rt, options), extra }));
    try u.sput(rt, state, self, "agent.kFactory", factory);
    try u.sput(rt, state, self, "kClients", try u.construct_global(rt, "Map", &.{}));
    try u.sput(rt, state, self, "agent.kOrigins", try u.construct_global(rt, "Set", &.{}));
    try u.sput(rt, state, self, "agent.kOnDrain", u.closure(rt, agent_on_event, "", 2, state, try agent_event(rt, self, "drain")));
    try u.sput(rt, state, self, "agent.kOnConnect", u.closure(rt, agent_on_event, "", 2, state, try agent_event(rt, self, "connect")));
    try u.sput(rt, state, self, "agent.kOnDisconnect", u.closure(rt, agent_on_event, "", 3, state, try agent_event(rt, self, "disconnect")));
    try u.sput(rt, state, self, "agent.kOnConnectionError", u.closure(rt, agent_on_event, "", 3, state, try agent_event(rt, self, "connectionError")));
    return self;
}

fn agent_event(rt: *Runtime, self: Value, name: []const u8) Thrown!Value {
    const context = u.plain(rt);
    try u.put(rt, context, "self", self);
    try u.put(rt, context, "event", u.text(rt, name));
    return context;
}

//
// The agent's kOnDrain, kOnConnect, kOnDisconnect and kOnConnectionError: emit the event
// with the agent in front of the targets, and the error for the last two.
//
pub fn agent_on_event(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = u.context_of(call_info);
    const self = try u.get(rt, context, "self");
    const targets = try prepend(rt, self, argument(call_info, 1));
    const event = try u.get(rt, context, "event");
    if (u.is_text(rt, event, "drain") or u.is_text(rt, event, "connect")) {
        _ = try u.call(rt, self, "emit", &.{ event, argument(call_info, 0), targets });
    } else {
        _ = try u.call(rt, self, "emit", &.{ event, argument(call_info, 0), targets, argument(call_info, 2) });
    }
    return undefined_value;
}

//
// [first, ...list].
//
pub fn prepend(rt: *Runtime, first: Value, list: Value) Thrown!Value {
    const made = u.array(rt);
    try u.push(rt, made, first);
    const array_class = try u.global(rt, "Array");
    const items = try u.call(rt, array_class, "from", &.{list});
    const count = try u.length_of(rt, items);
    var index: u64 = 0;
    while (index < count) : (index += 1) try u.push(rt, made, try u.at(rt, items, index));
    return made;
}

pub fn map_values(rt: *Runtime, map: Value) Thrown!Value {
    return u.call(rt, try u.global(rt, "Array"), "from", &.{try u.call(rt, map, "values", &.{})});
}

pub fn agent_running(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const values = try map_values(rt, try u.sget(rt, state, call_info.this, "kClients"));
    var total = u.number(0);
    const count = try u.length_of(rt, values);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        total = try operators.add(rt, total, try u.sget(rt, state, try u.at(rt, values, index), "kRunning"));
    }
    return total;
}

//
// Agent's [kDispatch](opts, handler): the Pool or Client of the origin, made by the factory
// the first time, which the agent drops once it has nothing to do after a disconnect.
//
pub fn agent_dispatch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const opts = argument(call_info, 0);
    const handler = argument(call_info, 1);
    const opts_origin = try u.get(rt, opts, "origin");
    var origin = undefined_value;
    if (u.truthy(opts_origin) and (value_module.is_string(opts_origin) or try operators.instance_of(rt, opts_origin, try u.global(rt, "URL")))) {
        origin = try conversions.to_string(rt, opts_origin);
    } else {
        return errors.throw(rt, state, "InvalidArgumentError", "opts.origin must be a non-empty string or URL.");
    }
    const options = try u.sget(rt, state, self, "agent.kOptions");
    var allow_h2 = try u.get(rt, opts, "allowH2");
    if (u.nullish(allow_h2)) allow_h2 = try u.get(rt, options, "allowH2");
    const key = if (allow_h2 == false_value) try u.concat(rt, &.{ origin, u.text(rt, "#http1-only") }) else origin;
    const origins = try u.sget(rt, state, self, "agent.kOrigins");
    if (try u.less_or_equal(rt, try u.get(rt, options, "maxOrigins"), try u.get(rt, origins, "size")) and !u.truthy(try u.call(rt, origins, "has", &.{origin}))) {
        return u.throw_value(rt, try errors.make(rt, state, "MaxOriginsReachedError", &.{}));
    }
    const clients = try u.sget(rt, state, self, "kClients");
    var dispatcher = try u.call(rt, clients, "get", &.{key});
    if (!u.truthy(dispatcher)) {
        var factory_options = options;
        if (allow_h2 == false_value) {
            const no_h2 = u.plain(rt);
            try u.put(rt, no_h2, "allowH2", false_value);
            factory_options = try u.spread(rt, &.{ options, no_h2 });
        }
        dispatcher = try u.invoke(rt, try u.sget(rt, state, self, "agent.kFactory"), self, &.{ opts_origin, factory_options });
        const context = u.plain(rt);
        try u.put(rt, context, "agent", self);
        try u.put(rt, context, "key", key);
        try u.put(rt, context, "origin", origin);
        try u.put(rt, context, "dispatcher", dispatcher);
        var chained = try u.call(rt, dispatcher, "on", &.{ u.text(rt, "drain"), try u.sget(rt, state, self, "agent.kOnDrain") });
        chained = try u.call(rt, chained, "on", &.{ u.text(rt, "connect"), try u.sget(rt, state, self, "agent.kOnConnect") });
        chained = try u.call(rt, chained, "on", &.{ u.text(rt, "disconnect"), u.closure(rt, agent_client_disconnect, "", 3, state, context) });
        _ = try u.call(rt, chained, "on", &.{ u.text(rt, "connectionError"), u.closure(rt, agent_client_connection_error, "", 3, state, context) });
        _ = try u.call(rt, clients, "set", &.{ key, dispatcher });
        _ = try u.call(rt, origins, "add", &.{origin});
    }
    return u.call(rt, dispatcher, "dispatch", &.{ opts, handler });
}

pub fn agent_client_disconnect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    try close_client_if_unused(rt, state, context, false);
    const self = try u.get(rt, context, "agent");
    _ = try u.invoke(rt, try u.sget(rt, state, self, "agent.kOnDisconnect"), self, &.{ argument(call_info, 0), argument(call_info, 1), argument(call_info, 2) });
    return undefined_value;
}

pub fn agent_client_connection_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = u.context_of(call_info);
    try close_client_if_unused(rt, state, context, false);
    const self = try u.get(rt, context, "agent");
    _ = try u.invoke(rt, try u.sget(rt, state, self, "agent.kOnConnectionError"), self, &.{ argument(call_info, 0), argument(call_info, 1), argument(call_info, 2) });
    return undefined_value;
}

pub fn close_client_deferred(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try close_client_if_unused(rt, node_shared.state_of(call_info), u.context_of(call_info), true);
    return undefined_value;
}

//
// closeClientIfUnused(deferred): drops a dispatcher that has no connected client, is not
// busy and has nothing pending, and the origin once no dispatcher of it is left.
//
fn close_client_if_unused(rt: *Runtime, state: Value, context: Value, deferred: bool) Thrown!void {
    const self = try u.get(rt, context, "agent");
    const key = try u.get(rt, context, "key");
    const origin = try u.get(rt, context, "origin");
    const dispatcher = try u.get(rt, context, "dispatcher");
    const clients = try u.sget(rt, state, self, "kClients");
    if (!operators.strictly_equal(rt, try u.call(rt, clients, "get", &.{key}), dispatcher)) return;
    if (u.truthy(try u.sget(rt, state, dispatcher, "kHasConnectedClient")) or u.truthy(try u.sget(rt, state, dispatcher, "kBusy"))) return;
    if (try u.less(rt, u.number(0), try u.sget(rt, state, dispatcher, "kPending"))) {
        if (!deferred) try u.queue_microtask(rt, u.closure(rt, close_client_deferred, "", 0, state, context));
        return;
    }
    _ = try u.call(rt, clients, "delete", &.{key});
    if (!u.truthy(try u.get(rt, dispatcher, "destroyed"))) _ = try u.call(rt, dispatcher, "close", &.{});
    var has_origin = false;
    const keys = try u.call(rt, try u.global(rt, "Array"), "from", &.{try u.call(rt, clients, "keys", &.{})});
    const http1_only = try u.concat(rt, &.{ origin, u.text(rt, "#http1-only") });
    const count = try u.length_of(rt, keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const k = try u.at(rt, keys, index);
        if (operators.strictly_equal(rt, k, origin) or operators.strictly_equal(rt, k, http1_only)) {
            has_origin = true;
            break;
        }
    }
    if (!has_origin) _ = try u.call(rt, try u.sget(rt, state, self, "agent.kOrigins"), "delete", &.{origin});
}

fn each_client(rt: *Runtime, state: Value, self: Value, comptime name: []const u8, arguments: []const Value) Thrown!Value {
    const promises = u.array(rt);
    const clients = try u.sget(rt, state, self, "kClients");
    const values = try map_values(rt, clients);
    const count = try u.length_of(rt, values);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        try u.push(rt, promises, try u.call(rt, try u.at(rt, values, index), name, arguments));
    }
    _ = try u.call(rt, clients, "clear", &.{});
    return u.promise_all(rt, promises);
}

pub fn agent_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return each_client(rt, node_shared.state_of(call_info), call_info.this, "close", &.{});
}

pub fn agent_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return each_client(rt, node_shared.state_of(call_info), call_info.this, "destroy", &.{argument(call_info, 0)});
}

pub fn agent_stats(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const all = u.plain(rt);
    const values = try map_values(rt, try u.sget(rt, state, call_info.this, "kClients"));
    const count = try u.length_of(rt, values);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const dispatcher = try u.at(rt, values, index);
        const stats = try u.get(rt, dispatcher, "stats");
        if (u.truthy(stats)) {
            const origin = try u.get(rt, try u.sget(rt, state, dispatcher, "kUrl"), "origin");
            try object.set_property(rt, all, try conversions.to_property_key(rt, origin), try u.get(rt, dispatcher, "stats"));
        }
    }
    return all;
}

// ---------------------------------------------------------------------------------------
// Dispatcher1Wrapper and LegacyHandlerWrapper

pub fn construct_legacy_handler(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "LegacyHandlerWrapper");
    const prototype = try node_shared.prototype_from_new_target(rt, call_info, try u.get(rt, try u.held(rt, state, "LegacyHandlerWrapper"), "prototype"));
    const made = object.create_object(rt, prototype);
    _ = try node_shared.call_weak_map(rt, try u.held(rt, state, "legacyHandlers"), "set", &.{ made, argument(call_info, 0) });
    return made;
}

fn legacy_handler(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    return node_shared.call_weak_map(rt, try u.held(rt, state, "legacyHandlers"), "get", &.{call_info.this});
}

//
// handler.name?.(arguments).
//
fn optional_call(rt: *Runtime, handler: Value, name: []const u8, arguments: []const Value) Thrown!?Value {
    const method = try u.get(rt, handler, name);
    if (u.nullish(method)) return null;
    return try u.invoke(rt, method, handler, arguments);
}

pub fn legacy_abort(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.call(rt, u.context_of(call_info), "abort", &.{argument(call_info, 0)});
}

pub fn legacy_resume(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.call(rt, u.context_of(call_info), "resume", &.{});
}

pub fn legacy_on_request_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const handler = try legacy_handler(rt, call_info);
    _ = try optional_call(rt, handler, "onConnect", &.{ u.closure(rt, legacy_abort, "", 1, state, argument(call_info, 0)), argument(call_info, 1) });
    return undefined_value;
}

//
// The raw headers of the controller, or toRawHeaders of the headers.
//
fn raw_headers_of(rt: *Runtime, state: Value, controller: Value, field: []const u8, headers: Value) Thrown!Value {
    const raw = try u.optional(rt, controller, field);
    if (u.truthy(try u.call(rt, try u.global(rt, "Array"), "isArray", &.{raw}))) return raw;
    var source = raw;
    if (u.nullish(source)) source = headers;
    if (u.nullish(source)) source = u.plain(rt);
    return to_raw_headers(rt, state, source);
}

//
// toRawHeaders(headers) of lib/core/util.js: latin1 Buffers of each name and value.
//
pub fn to_raw_headers(rt: *Runtime, state: Value, headers: Value) Thrown!Value {
    const raw = u.array(rt);
    const buffer = try u.held(rt, state, "Buffer");
    const entries = try u.call(rt, try u.global(rt, "Object"), "entries", &.{headers});
    const count = try u.length_of(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const pair = try u.at(rt, entries, index);
        const name = try u.at(rt, pair, 0);
        const value = try u.at(rt, pair, 1);
        if (u.truthy(try u.call(rt, try u.global(rt, "Array"), "isArray", &.{value}))) {
            const values = try u.length_of(rt, value);
            var item: u64 = 0;
            while (item < values) : (item += 1) {
                try u.push(rt, raw, try u.call(rt, buffer, "from", &.{ name, u.text(rt, "latin1") }));
                try u.push(rt, raw, try u.call(rt, buffer, "from", &.{ try conversions.to_string(rt, try u.at(rt, value, item)), u.text(rt, "latin1") }));
            }
        } else {
            try u.push(rt, raw, try u.call(rt, buffer, "from", &.{ name, u.text(rt, "latin1") }));
            try u.push(rt, raw, try u.call(rt, buffer, "from", &.{ try conversions.to_string(rt, value), u.text(rt, "latin1") }));
        }
    }
    return raw;
}

pub fn legacy_on_request_upgrade(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const controller = argument(call_info, 0);
    const raw = try raw_headers_of(rt, state, controller, "rawHeaders", argument(call_info, 2));
    _ = try optional_call(rt, try legacy_handler(rt, call_info), "onUpgrade", &.{ argument(call_info, 1), raw, argument(call_info, 3) });
    return undefined_value;
}

pub fn legacy_on_response_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const controller = argument(call_info, 0);
    const raw = try raw_headers_of(rt, state, controller, "rawHeaders", argument(call_info, 2));
    const result = try optional_call(rt, try legacy_handler(rt, call_info), "onHeaders", &.{ argument(call_info, 1), raw, u.closure(rt, legacy_resume, "", 0, state, controller), argument(call_info, 3) });
    if (result != null and result.? == false_value) _ = try u.call(rt, controller, "pause", &.{});
    return undefined_value;
}

pub fn legacy_on_response_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const result = try optional_call(rt, try legacy_handler(rt, call_info), "onData", &.{argument(call_info, 1)});
    if (result != null and result.? == false_value) _ = try u.call(rt, argument(call_info, 0), "pause", &.{});
    return undefined_value;
}

pub fn legacy_on_response_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const raw = try raw_headers_of(rt, state, argument(call_info, 0), "rawTrailers", argument(call_info, 1));
    _ = try optional_call(rt, try legacy_handler(rt, call_info), "onComplete", &.{raw});
    return undefined_value;
}

pub fn legacy_on_response_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const handler = try legacy_handler(rt, call_info);
    const failure = argument(call_info, 1);
    if (!u.truthy(try u.get(rt, handler, "onError"))) return u.throw_value(rt, failure);
    _ = try u.call(rt, handler, "onError", &.{failure});
    return undefined_value;
}

pub fn legacy_on_body_sent(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try optional_call(rt, try legacy_handler(rt, call_info), "onBodySent", &.{argument(call_info, 0)});
    return undefined_value;
}

pub fn legacy_on_request_sent(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try optional_call(rt, try legacy_handler(rt, call_info), "onRequestSent", &.{});
    return undefined_value;
}

pub fn legacy_on_response_started(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = try optional_call(rt, try legacy_handler(rt, call_info), "onResponseStarted", &.{});
    return undefined_value;
}

pub fn construct_dispatcher1_wrapper(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Dispatcher1Wrapper");
    const self = try u.super_construct(rt, try u.held(rt, state, "Dispatcher"), &.{}, call_info.new_target);
    const dispatcher = argument(call_info, 0);
    if (!u.truthy(dispatcher) or !u.is_function(rt, try u.get(rt, dispatcher, "dispatch"))) {
        return errors.throw(rt, state, "InvalidArgumentError", "Argument dispatcher must implement dispatch");
    }
    _ = try node_shared.call_weak_map(rt, try u.held(rt, state, "wrappedDispatchers"), "set", &.{ self, dispatcher });
    try u.sput(rt, state, self, "kUrl", try u.sget(rt, state, dispatcher, "kUrl"));
    try u.sput(rt, state, self, "kOriginless", try u.sget(rt, state, dispatcher, "kOriginless"));
    return self;
}

fn wrapped(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const found = try node_shared.call_weak_map(rt, try u.held(rt, state, "wrappedDispatchers"), "get", &.{call_info.this});
    if (found == undefined_value) {
        return u.throw_value(rt, try u.construct_global(rt, "TypeError", &.{u.text(rt, "Cannot read private member #dispatcher from an object whose class did not declare it")}));
    }
    return found;
}

//
// Dispatcher1Wrapper.wrapHandler(handler).
//
pub fn wrapper_wrap_handler(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    return wrap_handler(rt, state, argument(call_info, 0));
}

fn wrap_handler(rt: *Runtime, state: Value, handler: Value) Thrown!Value {
    if (!u.truthy(handler) or !value_module.is_object(handler) or u.is_function(rt, handler)) {
        return errors.throw(rt, state, "InvalidArgumentError", "handler must be an object");
    }
    if (u.is_function(rt, try u.get(rt, handler, "onRequestStart"))) return handler;
    return u.construct(rt, try u.held(rt, state, "LegacyHandlerWrapper"), &.{handler});
}

pub fn wrapper_dispatch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    var opts = argument(call_info, 0);
    if (try u.get(rt, opts, "allowH2") != false_value) {
        const no_h2 = u.plain(rt);
        try u.put(rt, no_h2, "allowH2", false_value);
        opts = try u.spread(rt, &.{ opts, no_h2 });
    }
    const dispatcher = try wrapped(rt, call_info);
    return u.call(rt, dispatcher, "dispatch", &.{ opts, try wrap_handler(rt, state, argument(call_info, 1)) });
}

pub fn wrapper_web_socket_options(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.get(rt, try wrapped(rt, call_info), "webSocketOptions");
}

pub fn wrapper_event_source_options(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return u.get(rt, try wrapped(rt, call_info), "eventSourceOptions");
}

pub fn wrapper_close(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const dispatcher = try wrapped(rt, call_info);
    return u.invoke(rt, try u.get(rt, dispatcher, "close"), dispatcher, call_info.arguments);
}

pub fn wrapper_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const dispatcher = try wrapped(rt, call_info);
    return u.invoke(rt, try u.get(rt, dispatcher, "destroy"), dispatcher, call_info.arguments);
}

test {
    _ = @import("node-undici.test.zig");
}
