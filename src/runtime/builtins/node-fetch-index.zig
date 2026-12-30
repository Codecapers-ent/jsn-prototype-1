//
// undici's lib/web/fetch/index.js, as node v26.15.0 bundles it (undici 8.14.1): fetch()
// and the fetch algorithm behind it (fetching, main fetch, scheme fetch, HTTP fetch,
// HTTP-redirect fetch, HTTP-network-or-cache fetch and HTTP-network fetch), the Fetch
// controller, and the parts of lib/web/fetch/util.js they use. node's own global fetch,
// from lib/internal/bootstrap/web/exposed-window-or-worker.js, calls this one with
// (input, init). An async function of undici's is a function here that returns its promise
// and runs each step after an await in a continuation, holding its locals in a frame
// object. The request goes out through the dispatcher the request names or the global
// dispatcher, whatever object it is, through its dispatch(options, handler) method.
// docs/fetch.md explains the design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const data_url = @import("node-fetch-data-url.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_fetch_body = @import("node-fetch-body.zig");
const node_fetch_formdata = @import("node-fetch-formdata.zig");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_fetch_request = @import("node-fetch-request.zig");
const node_fetch_response = @import("node-fetch-response.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
const value_module = @import("../value.zig");
const webidl = @import("node-webidl.zig");
const u = @import("node-undici-shared.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const NativeBody = define.NativeBody;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const closure = node_fetch_body.closure;
const context_of = node_fetch_body.context_of;
const held = node_fetch_body.held;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// Shorthands for the property work the translation is made of.
//
fn get(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    if (value_module.is_object(target)) return node_shared.property(rt, target, name);
    return node_shared.property(rt, try conversions.to_object(rt, target), name);
}

fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    return node_shared.set_property(rt, target, name, value);
}

fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

fn is_text(rt: *Runtime, value: Value, bytes: []const u8) bool {
    return value_module.is_string(value) and string.equals_latin1(rt, value, bytes);
}

fn nullish(value: Value) bool {
    return value == null_value or value == undefined_value;
}

fn truthy(value: Value) bool {
    return conversions.to_boolean(value);
}

fn boolean(value: bool) Value {
    return if (value) true_value else false_value;
}

fn call(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    return node_shared.call_method(rt, if (value_module.is_object(target)) target else try conversions.to_object(rt, target), name, arguments);
}

fn plain(rt: *Runtime) Value {
    return object.create_plain_object(rt);
}

fn number(value: f64) Value {
    return value_module.from_number(value);
}

fn num(value: Value) f64 {
    return if (value_module.is_number(value)) value_module.to_number_unchecked(value) else std.math.nan(f64);
}

//
// `value?.name`.
//
fn optional(rt: *Runtime, value: Value, name: []const u8) Thrown!Value {
    if (nullish(value)) return undefined_value;
    return get(rt, value, name);
}

//
// `value.name?.(arguments)`.
//
fn optional_call(rt: *Runtime, value: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const method = try get(rt, value, name);
    if (nullish(method)) return undefined_value;
    return function.call(rt, method, value, arguments);
}

//
// queueMicrotask(callback).
//
fn queue_microtask(rt: *Runtime, callback: Value) Thrown!void {
    const queue = try node_shared.read_global(rt, "queueMicrotask");
    _ = try function.call(rt, queue, undefined_value, &.{callback});
}

//
// await: PerformPromiseThen(PromiseResolve(%Promise%, value), fulfilled, rejected), the
// continuations holding the async function's frame.
//
fn await_value(rt: *Runtime, state: Value, value: Value, comptime fulfilled: NativeBody, comptime rejected: NativeBody, frame: Value) Thrown!void {
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const awaited = try promise.promise_resolve(rt, constructor, value);
    promise.perform_then(rt, awaited, closure(rt, fulfilled, "", 1, state, frame), closure(rt, rejected, "", 1, state, frame), null, undefined_value);
}

//
// An async function's frame, holding the promise it returns.
//
fn make_frame(rt: *Runtime) Thrown!Value {
    const frame = plain(rt);
    try put(rt, frame, "promise", promise.create_intrinsic_promise(rt));
    return frame;
}

//
// return value from an async function.
//
fn async_return(rt: *Runtime, frame: Value, value: Value) Thrown!void {
    promise.resolve_promise(rt, try get(rt, frame, "promise"), value);
}

//
// An exception leaving an async function: rejects its promise with what was thrown.
//
fn async_throw(rt: *Runtime, frame: Value) Thrown!void {
    const thrown = promise.take_exception(rt);
    promise.reject_promise(rt, try get(rt, frame, "promise"), thrown);
}

fn async_reject(rt: *Runtime, frame: Value, reason: Value) Thrown!void {
    promise.reject_promise(rt, try get(rt, frame, "promise"), reason);
}

//
// new DOMException(message, name), or with one argument when name is null.
//
fn dom_exception(rt: *Runtime, message: []const u8, name: ?[]const u8) Thrown!Value {
    const class = try node_shared.read_global(rt, "DOMException");
    if (name) |given| return function.construct(rt, class, &.{ text(rt, message), text(rt, given) }, class);
    return function.construct(rt, class, &.{text(rt, message)}, class);
}

//
// new TypeError(message, { cause }) with the intrinsic TypeError.
//
fn type_error(rt: *Runtime, message: []const u8, cause: ?Value) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .type_error_constructor);
    if (cause) |given| {
        const options = plain(rt);
        try put(rt, options, "cause", given);
        return function.construct(rt, constructor, &.{ text(rt, message), options }, constructor);
    }
    return function.construct(rt, constructor, &.{text(rt, message)}, constructor);
}

//
// assert(condition) of node:assert.
//
fn assert_that(rt: *Runtime, state: Value, condition: bool) Thrown!void {
    _ = try function.call(rt, try held(rt, state, "assert"), undefined_value, &.{boolean(condition)});
}

//
// Defines fetch's part of the module: the Fetch class, markResourceTiming read from
// performance as undici reads it, the global dispatcher as lib/global.js installs it, and
// the global fetch, writable, enumerable and configurable as node defines it.
//
pub fn create_fetch(rt: *Runtime, state: Value) Thrown!Value {
    const emitter = try held(rt, state, "EventEmitter");
    const prototype = object.create_object(rt, try get(rt, emitter, "prototype"));
    const class = node_shared.create_class(rt, construct_fetch, "Fetch", 1, prototype, emitter, state);
    node_shared.state_set(rt, state, "Fetch", class);
    node_shared.define_kept_method(rt, prototype, "terminate", fetch_terminate, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "abort", fetch_abort, 1, state, false, @src());
    const performance = try node_shared.read_global(rt, "performance");
    node_shared.state_set(rt, state, "markResourceTiming", try get(rt, performance, "markResourceTiming"));
    // fetch's code is kept only when something names it (node_shared.make_kept_function,
    // docs/tree-shaking.md), so its name is a label here.
    const made = node_shared.make_kept_function(rt, "fetch", &.{"fetch"}, global_fetch, 1, state, @src());
    node_shared.state_set(rt, state, runtime_state.label("fetch"), made);
    return made;
}

//
// new Fetch(dispatcher): super() makes the EventEmitter, then the fields.
//
pub fn construct_fetch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "Fetch");
    const emitter = try held(rt, state, "EventEmitter");
    const instance = try function.construct(rt, emitter, &.{}, call_info.new_target);
    try put(rt, instance, "dispatcher", argument(call_info, 0));
    try put(rt, instance, "connection", null_value);
    try put(rt, instance, "dump", false_value);
    try put(rt, instance, "state", text(rt, "ongoing"));
    return instance;
}

//
// Fetch.prototype.terminate(reason).
//
pub fn fetch_terminate(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const controller = call_info.this;
    const reason = argument(call_info, 0);
    if (!is_text(rt, try get(rt, controller, "state"), "ongoing")) return undefined_value;
    try put(rt, controller, "state", text(rt, "terminated"));
    const connection = try get(rt, controller, "connection");
    if (!nullish(connection)) _ = try call(rt, connection, "destroy", &.{reason});
    _ = try call(rt, controller, "emit", &.{ text(rt, "terminated"), reason });
    return undefined_value;
}

//
// Fetch.prototype.abort(error).
//
pub fn fetch_abort(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const controller = call_info.this;
    var failure = argument(call_info, 0);
    if (!is_text(rt, try get(rt, controller, "state"), "ongoing")) return undefined_value;
    try put(rt, controller, "state", text(rt, "aborted"));
    if (failure == undefined_value) {
        failure = try dom_exception(rt, "The operation was aborted.", "AbortError");
    }
    try put(rt, controller, "serializedAbortReason", failure);
    const connection = try get(rt, controller, "connection");
    if (!nullish(connection)) _ = try call(rt, connection, "destroy", &.{failure});
    _ = try call(rt, controller, "emit", &.{ text(rt, "terminated"), failure });
    return undefined_value;
}

//
// The global fetch of exposed-window-or-worker.js: fetch(input, init = undefined) calls
// undici's fetch with both, so undici's argument check sees two arguments.
//
pub fn global_fetch(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    return fetch(rt, state, argument(call_info, 0), argument(call_info, 1), 2);
}

//
// The settings object's global object, which node's has none of.
//
fn client_field(rt: *Runtime, request: Value, name: []const u8) Thrown!Value {
    return optional(rt, try get(rt, request, "client"), name);
}

//
// `value?.constructor?.name === name`.
//
fn constructor_named(rt: *Runtime, value: Value, name: []const u8) Thrown!bool {
    const constructor = try optional(rt, value, "constructor");
    const found = try optional(rt, constructor, "name");
    return is_text(rt, found, name);
}

//
// fetch(input, init): the promise for the response, as undici's fetch makes it.
//
pub fn fetch(rt: *Runtime, state: Value, input: Value, init: Value, argument_count: usize) Thrown!Value {
    try webidl.argument_length_check(rt, argument_count, 1, "globalThis.fetch");
    const promise_constructor = try node_shared.read_global(rt, "Promise");
    const p = try call(rt, promise_constructor, "withResolvers", &.{});
    const frame = plain(rt);
    try put(rt, frame, "p", p);
    const request_class = try held(rt, state, "Request");
    const request_object = function.construct(rt, request_class, &.{ input, init }, request_class) catch {
        const thrown = promise.take_exception(rt);
        _ = try call(rt, p, "reject", &.{thrown});
        return get(rt, p, "promise");
    };
    try put(rt, frame, "requestObject", request_object);
    const request = try node_fetch_request.get_request_state(rt, state, request_object);
    try put(rt, frame, "request", request);
    const signal = try get(rt, request_object, "signal");
    if (truthy(try get(rt, signal, "aborted"))) {
        try abort_fetch(rt, state, p, request, null_value, try get(rt, signal, "reason"), null_value);
        return get(rt, p, "promise");
    }
    const global_object = try client_field(rt, request, "globalObject");
    if (try constructor_named(rt, global_object, "ServiceWorkerGlobalScope")) {
        try put(rt, request, "serviceWorkers", text(rt, "none"));
    }
    try put(rt, frame, "responseObject", null_value);
    try put(rt, frame, "locallyAborted", false_value);
    try put(rt, frame, "controller", null_value);
    const remove = try add_abort_listener(rt, state, signal, closure(rt, fetch_abort_steps, "", 0, state, frame));
    try put(rt, frame, "removeAbortListener", remove);
    const params = plain(rt);
    try put(rt, params, "request", request);
    try put(rt, params, "processResponseEndOfBody", closure(rt, fetch_process_response_end_of_body, "processResponseEndOfBody", 1, state, frame));
    try put(rt, params, "processResponse", closure(rt, fetch_process_response, "processResponse", 1, state, frame));
    try put(rt, params, "dispatcher", try node_fetch_request.get_request_dispatcher(rt, state, request_object));
    const controller = try fetching(rt, state, params);
    try put(rt, frame, "controller", controller);
    return get(rt, p, "promise");
}

//
// core/util.js's addAbortListener, giving the function that removes the listener: for a
// signal with `aborted`, node:events' addAbortListener's disposer.
//
pub fn add_abort_listener(rt: *Runtime, state: Value, signal: Value, listener: Value) Thrown!Value {
    if (!truthy(signal) or try object.has_property(rt, signal, define.key_of(rt, "aborted"))) {
        const native = try held(rt, state, "addAbortListener");
        const disposable = try function.call(rt, native, undefined_value, &.{ signal, listener });
        return object.get_property(rt, try conversions.to_object(rt, disposable), runtime_state.well_known_symbol(rt, .dispose));
    }
    const context = plain(rt);
    try put(rt, context, "signal", signal);
    try put(rt, context, "listener", listener);
    const add = try get(rt, signal, "addEventListener");
    if (node_shared.is_function_value(rt, add)) {
        const options = plain(rt);
        try put(rt, options, "once", true_value);
        _ = try function.call(rt, add, signal, &.{ text(rt, "abort"), listener, options });
        return closure(rt, remove_event_listener, "", 0, state, context);
    }
    _ = try call(rt, signal, "once", &.{ text(rt, "abort"), listener });
    return closure(rt, remove_listener, "", 0, state, context);
}

pub fn remove_event_listener(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = context_of(call_info);
    return call(rt, try get(rt, context, "signal"), "removeEventListener", &.{ text(rt, "abort"), try get(rt, context, "listener") });
}

pub fn remove_listener(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = context_of(call_info);
    return call(rt, try get(rt, context, "signal"), "removeListener", &.{ text(rt, "abort"), try get(rt, context, "listener") });
}

//
// The abort steps fetch adds to the request's signal.
//
pub fn fetch_abort_steps(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    try put(rt, frame, "locallyAborted", true_value);
    const controller = try get(rt, frame, "controller");
    try assert_that(rt, state, !nullish(controller));
    const signal = try get(rt, try get(rt, frame, "requestObject"), "signal");
    _ = try call(rt, controller, "abort", &.{try get(rt, signal, "reason")});
    const response_object = try get(rt, frame, "responseObject");
    const real_response = if (nullish(response_object)) undefined_value else try call(rt, response_object, "deref", &.{});
    try abort_fetch(rt, state, try get(rt, frame, "p"), try get(rt, frame, "request"), real_response, try get(rt, signal, "reason"), try get(rt, controller, "controller"));
    return undefined_value;
}

//
// cleanupAbortListeners: removes fetch's abort steps and the Request's following.
//
fn cleanup_abort_listeners(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    _ = try function.call(rt, try get(rt, frame, "removeAbortListener"), undefined_value, &.{});
    try node_fetch_request.remove_request_abort_listener(rt, state, try get(rt, frame, "requestObject"));
}

pub fn fetch_process_response_end_of_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try finalize_and_report_timing(rt, state, argument(call_info, 0), "fetch");
    try cleanup_abort_listeners(rt, state, context_of(call_info));
    return undefined_value;
}

//
// processResponse: rejects for an aborted response or a network error, or resolves with
// a Response made from the response.
//
pub fn fetch_process_response(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    const response = argument(call_info, 0);
    if (truthy(try get(rt, frame, "locallyAborted"))) return undefined_value;
    const p = try get(rt, frame, "p");
    if (truthy(try get(rt, response, "aborted"))) {
        const controller = try get(rt, frame, "controller");
        try abort_fetch(rt, state, p, try get(rt, frame, "request"), try get(rt, frame, "responseObject"), try get(rt, controller, "serializedAbortReason"), try get(rt, controller, "controller"));
        try cleanup_abort_listeners(rt, state, frame);
        return undefined_value;
    }
    if (is_text(rt, try get(rt, response, "type"), "error")) {
        _ = try call(rt, p, "reject", &.{try type_error(rt, "fetch failed", try get(rt, response, "error"))});
        try cleanup_abort_listeners(rt, state, frame);
        return undefined_value;
    }
    const weak_class = try node_shared.read_global(rt, "WeakRef");
    const made = try node_fetch_response.from_inner_response(rt, state, response, "immutable");
    const weak = try function.construct(rt, weak_class, &.{made}, weak_class);
    try put(rt, frame, "responseObject", weak);
    _ = try call(rt, p, "resolve", &.{try call(rt, weak, "deref", &.{})});
    try put(rt, frame, "p", null_value);
    return undefined_value;
}

//
// finalizeAndReportTiming(response, initiatorType).
//
pub fn finalize_and_report_timing(rt: *Runtime, state: Value, response: Value, initiator_type: []const u8) Thrown!void {
    if (is_text(rt, try get(rt, response, "type"), "error") and truthy(try get(rt, response, "aborted"))) return;
    const url_list = try get(rt, response, "urlList");
    if (!truthy(try optional(rt, url_list, "length"))) return;
    const original_url = try get(rt, url_list, "0");
    var timing_info = try get(rt, response, "timingInfo");
    var cache_state = try get(rt, response, "cacheState");
    if (!try url_is_http_https_scheme(rt, state, original_url)) return;
    if (timing_info == null_value) return;
    if (!truthy(try get(rt, response, "timingAllowPassed"))) {
        const start = plain(rt);
        try put(rt, start, "startTime", try get(rt, timing_info, "startTime"));
        timing_info = try create_opaque_timing_info(rt, start);
        cache_state = text(rt, "");
    }
    try put(rt, timing_info, "endTime", try coarsened_shared_current_time(rt, state));
    try put(rt, response, "timingInfo", timing_info);
    const mark = try held(rt, state, "markResourceTiming");
    _ = try function.call(rt, mark, undefined_value, &.{ timing_info, try get(rt, original_url, "href"), text(rt, initiator_type), runtime_state.intrinsic(rt, .global_object), cache_state, text(rt, ""), try get(rt, response, "status") });
}

//
// abortFetch(p, request, responseObject, error, controller).
//
pub fn abort_fetch(rt: *Runtime, state: Value, p: Value, request: Value, response_object: Value, failure: Value, controller: Value) Thrown!void {
    if (truthy(p)) _ = try call(rt, p, "reject", &.{failure});
    const request_stream = try optional(rt, try get(rt, request, "body"), "stream");
    if (!nullish(request_stream) and try is_readable(rt, state, request_stream)) {
        const cancelled = try call(rt, request_stream, "cancel", &.{failure});
        _ = try call(rt, cancelled, "catch", &.{closure(rt, cancel_failed, "", 1, state, undefined_value)});
    }
    if (nullish(response_object)) return;
    const response = try node_fetch_response.get_response_state(rt, state, response_object);
    const response_stream = try optional(rt, try get(rt, response, "body"), "stream");
    if (!nullish(response_stream) and try is_readable(rt, state, response_stream)) {
        _ = try call(rt, controller, "error", &.{failure});
    }
}

//
// The catch of abortFetch's cancel: an ERR_INVALID_STATE error is ignored, any other thrown
// again.
//
pub fn cancel_failed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const failure = argument(call_info, 0);
    if (is_text(rt, try get(rt, failure, "code"), "ERR_INVALID_STATE")) return undefined_value;
    return runtime_state.throw_value(rt, failure);
}

//
// node:stream's isReadable and isErrored.
//
fn is_readable(rt: *Runtime, state: Value, stream: Value) Thrown!bool {
    return truthy(try function.call(rt, try held(rt, state, "isReadable"), undefined_value, &.{stream}));
}

fn is_errored(rt: *Runtime, state: Value, stream: Value) Thrown!bool {
    return truthy(try function.call(rt, try held(rt, state, "isErrored"), undefined_value, &.{stream}));
}

//
// fetching({ request, processRequestBodyChunkLength, processRequestEndOfBody,
// processResponse, processResponseEndOfBody, processResponseConsumeBody, useParallelQueue,
// dispatcher = getGlobalDispatcher() }).
//
pub fn fetching(rt: *Runtime, state: Value, options: Value) Thrown!Value {
    var dispatcher = try get(rt, options, "dispatcher");
    if (dispatcher == undefined_value) dispatcher = try get_global_dispatcher(rt, state);
    try assert_that(rt, state, truthy(dispatcher));
    const request = try get(rt, options, "request");
    var task_destination = null_value;
    var cross_origin_isolated_capability = false_value;
    const client = try get(rt, request, "client");
    if (!nullish(client)) {
        task_destination = try get(rt, client, "globalObject");
        cross_origin_isolated_capability = try get(rt, client, "crossOriginIsolatedCapability");
    }
    const current_time = try coarsened_shared_current_time(rt, state);
    const start = plain(rt);
    try put(rt, start, "startTime", current_time);
    const timing_info = try create_opaque_timing_info(rt, start);
    const fetch_class = try held(rt, state, "Fetch");
    const params = plain(rt);
    try put(rt, params, "controller", try function.construct(rt, fetch_class, &.{dispatcher}, fetch_class));
    try put(rt, params, "request", request);
    try put(rt, params, "timingInfo", timing_info);
    for ([_][]const u8{ "processRequestBodyChunkLength", "processRequestEndOfBody", "processResponse", "processResponseConsumeBody", "processResponseEndOfBody" }) |name| {
        try put(rt, params, name, try get(rt, options, name));
    }
    try put(rt, params, "taskDestination", task_destination);
    try put(rt, params, "crossOriginIsolatedCapability", cross_origin_isolated_capability);
    const body = try get(rt, request, "body");
    try assert_that(rt, state, !truthy(body) or truthy(try get(rt, body, "stream")));
    if (is_text(rt, try get(rt, request, "window"), "client")) {
        const global_object = try client_field(rt, request, "globalObject");
        try put(rt, request, "window", if (try constructor_named(rt, global_object, "Window")) client else text(rt, "no-window"));
    }
    if (is_text(rt, try get(rt, request, "origin"), "client")) {
        try put(rt, request, "origin", try get(rt, client, "origin"));
    }
    if (is_text(rt, try get(rt, request, "policyContainer"), "client")) {
        if (!nullish(client)) {
            try put(rt, request, "policyContainer", try clone_policy_container(rt, try get(rt, client, "policyContainer")));
        } else {
            try put(rt, request, "policyContainer", try make_policy_container(rt));
        }
    }
    const list = try get(rt, request, "headersList");
    if (!try node_fetch_headers.list_contains(rt, list, text(rt, "accept"), true)) {
        try node_fetch_headers.list_append(rt, list, text(rt, "accept"), text(rt, "*/*"), true);
    }
    if (!try node_fetch_headers.list_contains(rt, list, text(rt, "accept-language"), true)) {
        try node_fetch_headers.list_append(rt, list, text(rt, "accept-language"), text(rt, "*"), true);
    }
    // Steps 14 and 15, the priority and a subresource request, are TODOs in undici, which
    // does nothing there.
    _ = try main_fetch(rt, state, params, false);
    return get(rt, params, "controller");
}

//
// lib/global.js's getGlobalDispatcher: globalThis[Symbol.for('undici.globalDispatcher.2')],
// or the fallback kept when globalThis was not extensible.
//
pub fn get_global_dispatcher(rt: *Runtime, state: Value) Thrown!Value {
    const key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "undici.globalDispatcher.2"));
    const found = try object.get_property(rt, runtime_state.intrinsic(rt, .global_object), key);
    if (!nullish(found)) return found;
    return held(rt, state, "fallbackDispatcher");
}

//
// makePolicyContainer and clonePolicyContainer.
//
pub fn make_policy_container(rt: *Runtime) Thrown!Value {
    const container = plain(rt);
    try put(rt, container, "referrerPolicy", text(rt, "strict-origin-when-cross-origin"));
    return container;
}

pub fn clone_policy_container(rt: *Runtime, policy_container: Value) Thrown!Value {
    const container = plain(rt);
    try put(rt, container, "referrerPolicy", try get(rt, policy_container, "referrerPolicy"));
    return container;
}

//
// coarsenedSharedCurrentTime: performance.now() of node:perf_hooks, which coarsenTime gives
// back as it is.
//
pub fn coarsened_shared_current_time(rt: *Runtime, state: Value) Thrown!Value {
    return call(rt, try held(rt, state, "perfHooksPerformance"), "now", &.{});
}

//
// createOpaqueTimingInfo(timingInfo).
//
pub fn create_opaque_timing_info(rt: *Runtime, timing_info: Value) Thrown!Value {
    var start = try get(rt, timing_info, "startTime");
    if (nullish(start)) start = number(0);
    const made = plain(rt);
    try put(rt, made, "startTime", start);
    try put(rt, made, "redirectStartTime", number(0));
    try put(rt, made, "redirectEndTime", number(0));
    try put(rt, made, "postRedirectStartTime", start);
    try put(rt, made, "finalServiceWorkerStartTime", number(0));
    try put(rt, made, "finalNetworkResponseStartTime", number(0));
    try put(rt, made, "finalNetworkRequestStartTime", number(0));
    try put(rt, made, "endTime", number(0));
    try put(rt, made, "encodedBodySize", number(0));
    try put(rt, made, "decodedBodySize", number(0));
    try put(rt, made, "finalConnectionTimingInfo", null_value);
    return made;
}

//
// clampAndCoarsenConnectionTimingInfo(connectionTimingInfo, defaultStartTime).
//
pub fn clamp_and_coarsen_connection_timing_info(rt: *Runtime, connection_timing_info: Value, default_start_time: Value) Thrown!Value {
    const made = plain(rt);
    const start = try optional(rt, connection_timing_info, "startTime");
    if (!truthy(start) or try u.less(rt, start, default_start_time)) {
        for ([_][]const u8{ "domainLookupStartTime", "domainLookupEndTime", "connectionStartTime", "connectionEndTime", "secureConnectionStartTime" }) |name| {
            try put(rt, made, name, default_start_time);
        }
        try put(rt, made, "ALPNNegotiatedProtocol", try optional(rt, connection_timing_info, "ALPNNegotiatedProtocol"));
        return made;
    }
    for ([_][]const u8{ "domainLookupStartTime", "domainLookupEndTime", "connectionStartTime", "connectionEndTime", "secureConnectionStartTime", "ALPNNegotiatedProtocol" }) |name| {
        try put(rt, made, name, try get(rt, connection_timing_info, name));
    }
    return made;
}

//
// requestCurrentURL(request): the last URL of its list.
//
pub fn request_current_url(rt: *Runtime, request: Value) Thrown!Value {
    const list = try get(rt, request, "urlList");
    const length = try node_shared.array_length(rt, list);
    return node_shared.array_at(rt, list, length -% 1);
}

//
// urlIsHttpHttpsScheme(url), urlIsLocal(url) and urlHasHttpsScheme(url).
//
pub fn url_is_http_https_scheme(rt: *Runtime, state: Value, url: Value) Thrown!bool {
    try assert_that(rt, state, try object.has_property(rt, try conversions.to_object(rt, url), define.key_of(rt, "protocol")));
    const protocol = try get(rt, url, "protocol");
    return is_text(rt, protocol, "http:") or is_text(rt, protocol, "https:");
}

pub fn url_is_local(rt: *Runtime, state: Value, url: Value) Thrown!bool {
    try assert_that(rt, state, try object.has_property(rt, try conversions.to_object(rt, url), define.key_of(rt, "protocol")));
    const protocol = try get(rt, url, "protocol");
    return is_text(rt, protocol, "about:") or is_text(rt, protocol, "blob:") or is_text(rt, protocol, "data:");
}

pub fn url_has_https_scheme(rt: *Runtime, url: Value) Thrown!bool {
    if (value_module.is_string(url)) {
        const units = string.units_of(rt, url);
        if (string.units_length(units) > 5) {
            const word = "https:";
            var matched = true;
            for (word, 0..) |byte, index| {
                if (string.unit_at(units, index) != byte) matched = false;
            }
            if (matched) return true;
        }
    }
    return is_text(rt, try get(rt, url, "protocol"), "https:");
}

//
// isCancelled and isAborted: the controller's state.
//
pub fn is_aborted(rt: *Runtime, params: Value) Thrown!bool {
    return is_text(rt, try get(rt, try get(rt, params, "controller"), "state"), "aborted");
}

pub fn is_cancelled(rt: *Runtime, params: Value) Thrown!bool {
    const controller_state = try get(rt, try get(rt, params, "controller"), "state");
    return is_text(rt, controller_state, "aborted") or is_text(rt, controller_state, "terminated");
}

//
// makeAppropriateNetworkError(fetchParams, err = null).
//
pub fn make_appropriate_network_error(rt: *Runtime, state: Value, params: Value, cause: Value) Thrown!Value {
    try assert_that(rt, state, try is_cancelled(rt, params));
    const object_constructor = try node_shared.read_global(rt, "Object");
    const extra = plain(rt);
    try put(rt, extra, "cause", cause);
    const failure = if (try is_aborted(rt, params))
        try dom_exception(rt, "The operation was aborted.", "AbortError")
    else
        try dom_exception(rt, "Request was cancelled.", null);
    return node_fetch_response.make_network_error(rt, try call(rt, object_constructor, "assign", &.{ failure, extra }));
}

fn network_error(rt: *Runtime, reason: []const u8) Thrown!Value {
    return node_fetch_response.make_network_error(rt, text(rt, reason));
}

//
// The bad ports of constants.js, as strings.
//
const bad_ports = [_][]const u8{ "1", "7", "9", "11", "13", "15", "17", "19", "20", "21", "22", "23", "25", "37", "42", "43", "53", "69", "77", "79", "87", "95", "101", "102", "103", "104", "109", "110", "111", "113", "115", "117", "119", "123", "135", "137", "139", "143", "161", "179", "389", "427", "465", "512", "513", "514", "515", "526", "530", "531", "532", "540", "548", "554", "556", "563", "587", "601", "636", "989", "990", "993", "995", "1719", "1720", "1723", "2049", "3659", "4045", "4190", "5060", "5061", "6000", "6566", "6665", "6666", "6667", "6668", "6669", "6679", "6697", "10080" };

//
// requestBadPort(request).
//
pub fn request_bad_port(rt: *Runtime, state: Value, request: Value) Thrown!bool {
    const url = try request_current_url(rt, request);
    if (try url_is_http_https_scheme(rt, state, url)) {
        const port = try get(rt, url, "port");
        for (bad_ports) |bad| {
            if (is_text(rt, port, bad)) return true;
        }
    }
    return false;
}

//
// mainFetch(fetchParams, recursive), an async function: its frame holds fetchParams,
// recursive and the promise. Everything up to the end of step 11 runs in main_fetch_start,
// and what follows the await of scheme fetch or HTTP fetch in main_fetch_finish; anything
// either throws, or an awaited rejection, goes to main_fetch_catch, the function's catch.
//
pub fn main_fetch(rt: *Runtime, state: Value, params: Value, recursive: bool) Thrown!Value {
    const frame = try make_frame(rt);
    try put(rt, frame, "fetchParams", params);
    try put(rt, frame, "recursive", boolean(recursive));
    main_fetch_start(rt, state, frame) catch try main_fetch_catch(rt, state, frame, promise.take_exception(rt));
    return get(rt, frame, "promise");
}

fn main_fetch_catch(rt: *Runtime, state: Value, frame: Value, failure: Value) Thrown!void {
    _ = state;
    const controller = try get(rt, try get(rt, frame, "fetchParams"), "controller");
    _ = call(rt, controller, "terminate", &.{failure}) catch {
        try async_throw(rt, frame);
        return;
    };
    try async_return(rt, frame, undefined_value);
}

fn main_fetch_start(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    const params = try get(rt, frame, "fetchParams");
    const request = try get(rt, params, "request");
    var response = null_value;
    if (truthy(try get(rt, request, "localURLsOnly")) and !try url_is_local(rt, state, try request_current_url(rt, request))) {
        response = try network_error(rt, "local URLs only");
    }
    // Step 5, tryUpgradeRequestToAPotentiallyTrustworthyURL, is a TODO that does nothing.
    if (try request_bad_port(rt, state, request)) {
        response = try network_error(rt, "bad port");
    }
    if (is_text(rt, try get(rt, request, "referrerPolicy"), "")) {
        try put(rt, request, "referrerPolicy", try get(rt, try get(rt, request, "policyContainer"), "referrerPolicy"));
    }
    if (!is_text(rt, try get(rt, request, "referrer"), "no-referrer")) {
        try put(rt, request, "referrer", try determine_requests_referrer(rt, state, request));
    }
    if (response == null_value) {
        const current_url = try request_current_url(rt, request);
        const basic = try node_fetch_request.same_origin(rt, current_url, try get(rt, request, "url")) and is_text(rt, try get(rt, request, "responseTainting"), "basic");
        const mode = try get(rt, request, "mode");
        if (basic or is_text(rt, try get(rt, current_url, "protocol"), "data:") or is_text(rt, mode, "navigate") or is_text(rt, mode, "websocket")) {
            try put(rt, request, "responseTainting", text(rt, "basic"));
            return await_value(rt, state, try scheme_fetch(rt, state, params), main_fetch_after, main_fetch_failed, frame);
        } else if (is_text(rt, mode, "same-origin")) {
            response = try network_error(rt, "request mode cannot be \"same-origin\"");
        } else if (is_text(rt, mode, "no-cors")) {
            if (!is_text(rt, try get(rt, request, "redirect"), "follow")) {
                response = try network_error(rt, "redirect mode cannot be \"follow\" for \"no-cors\" request");
            } else {
                try put(rt, request, "responseTainting", text(rt, "opaque"));
                return await_value(rt, state, try scheme_fetch(rt, state, params), main_fetch_after, main_fetch_failed, frame);
            }
        } else if (!try url_is_http_https_scheme(rt, state, try request_current_url(rt, request))) {
            response = try network_error(rt, "URL scheme must be a HTTP(S) scheme");
        } else {
            try put(rt, request, "responseTainting", text(rt, "cors"));
            return await_value(rt, state, try http_fetch(rt, state, params), main_fetch_after, main_fetch_failed, frame);
        }
    }
    try main_fetch_finish(rt, state, frame, response);
}

pub fn main_fetch_after(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    main_fetch_finish(rt, state, frame, argument(call_info, 0)) catch try main_fetch_catch(rt, state, frame, promise.take_exception(rt));
    return undefined_value;
}

pub fn main_fetch_failed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try main_fetch_catch(rt, node_shared.state_of(call_info), context_of(call_info), argument(call_info, 0));
    return undefined_value;
}

//
// Steps 12 to 21 of main fetch.
//
fn main_fetch_finish(rt: *Runtime, state: Value, frame: Value, given: Value) Thrown!void {
    const params = try get(rt, frame, "fetchParams");
    const request = try get(rt, params, "request");
    var response = given;
    if (truthy(try get(rt, frame, "recursive"))) {
        return async_return(rt, frame, response);
    }
    if (!operators.strictly_equal(rt, try get(rt, response, "status"), number(0)) and !truthy(try get(rt, response, "internalResponse"))) {
        // The CORS-exposed header-name steps for a "cors" tainting are TODOs in undici.
        const tainting = try get(rt, request, "responseTainting");
        if (is_text(rt, tainting, "basic")) {
            response = try node_fetch_response.filter_response(rt, state, response, "basic");
        } else if (is_text(rt, tainting, "cors")) {
            response = try node_fetch_response.filter_response(rt, state, response, "cors");
        } else if (is_text(rt, tainting, "opaque")) {
            response = try node_fetch_response.filter_response(rt, state, response, "opaque");
        } else {
            try assert_that(rt, state, false);
        }
    }
    var internal_response = if (operators.strictly_equal(rt, try get(rt, response, "status"), number(0))) response else try get(rt, response, "internalResponse");
    const internal_list = try get(rt, internal_response, "urlList");
    if (operators.strictly_equal(rt, try get(rt, internal_list, "length"), number(0))) {
        const request_list = try get(rt, request, "urlList");
        const count = try node_shared.array_length(rt, request_list);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            _ = try call(rt, internal_list, "push", &.{try node_shared.array_at(rt, request_list, index)});
        }
    }
    if (!truthy(try get(rt, request, "timingAllowFailed"))) {
        try put(rt, response, "timingAllowPassed", true_value);
    }
    if (is_text(rt, try get(rt, response, "type"), "opaque") and operators.strictly_equal(rt, try get(rt, internal_response, "status"), number(206)) and truthy(try get(rt, internal_response, "rangeRequested"))) {
        if (!truthy(try call(rt, try get(rt, request, "headers"), "contains", &.{ text(rt, "range"), true_value }))) {
            internal_response = try node_fetch_response.make_network_error(rt, undefined_value);
            response = internal_response;
        }
    }
    const method = try get(rt, request, "method");
    if (!operators.strictly_equal(rt, try get(rt, response, "status"), number(0)) and
        (is_text(rt, method, "HEAD") or is_text(rt, method, "CONNECT") or node_fetch_response.is_null_body_status(num(try get(rt, internal_response, "status")))))
    {
        try put(rt, internal_response, "body", null_value);
        try put(rt, try get(rt, params, "controller"), "dump", true_value);
    }
    if (truthy(try get(rt, request, "integrity"))) {
        const context = plain(rt);
        try put(rt, context, "fetchParams", params);
        try put(rt, context, "response", response);
        if (is_text(rt, try get(rt, request, "responseTainting"), "opaque") or nullish(try get(rt, response, "body"))) {
            try fetch_finale(rt, state, params, try node_fetch_response.make_network_error(rt, try get(rt, response, "error")));
            return async_return(rt, frame, undefined_value);
        }
        try fully_read_body(rt, state, try get(rt, response, "body"), closure(rt, integrity_process_body, "processBody", 1, state, context), closure(rt, integrity_process_body_error, "processBodyError", 1, state, context));
    } else {
        try fetch_finale(rt, state, params, response);
    }
    try async_return(rt, frame, undefined_value);
}

//
// processBody of main fetch's integrity step: a body whose bytes match the metadata is
// set again as a body of those bytes.
//
pub fn integrity_process_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = context_of(call_info);
    const bytes = argument(call_info, 0);
    const params = try get(rt, context, "fetchParams");
    const response = try get(rt, context, "response");
    if (!try @import("node-fetch-sri.zig").bytes_match(rt, state, bytes, try get(rt, try get(rt, params, "request"), "integrity"))) {
        try fetch_finale(rt, state, params, try network_error(rt, "integrity mismatch"));
        return undefined_value;
    }
    try put(rt, response, "body", (try node_fetch_body.safely_extract_body(rt, state, bytes, false)).body);
    try fetch_finale(rt, state, params, response);
    return undefined_value;
}

pub fn integrity_process_body_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = context_of(call_info);
    try fetch_finale(rt, state, try get(rt, context, "fetchParams"), try node_fetch_response.make_network_error(rt, argument(call_info, 0)));
    return undefined_value;
}

//
// fullyReadBody(body, processBody, processBodyError): reads every byte of the body's
// stream, then calls processBody with them, or processBodyError with what failed.
//
pub fn fully_read_body(rt: *Runtime, state: Value, body: Value, process_body: Value, process_body_failure: Value) Thrown!void {
    const reader = call(rt, try get(rt, body, "stream"), "getReader", &.{}) catch {
        const thrown = promise.take_exception(rt);
        _ = try function.call(rt, process_body_failure, undefined_value, &.{thrown});
        return;
    };
    const frame = plain(rt);
    try put(rt, frame, "reader", reader);
    try put(rt, frame, "successSteps", process_body);
    try put(rt, frame, "failureSteps", process_body_failure);
    try put(rt, frame, "bytes", node_shared.make_array(rt));
    try put(rt, frame, "byteLength", number(0));
    try read_all_bytes_step(rt, state, frame);
}

//
// One turn of readAllBytes' loop: await reader.read(), whose failure, or a throw in the
// loop, goes to failureSteps.
//
fn read_all_bytes_step(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    const read = call(rt, try get(rt, frame, "reader"), "read", &.{}) catch {
        return read_all_bytes_failed_with(rt, frame, promise.take_exception(rt));
    };
    try await_value(rt, state, read, read_all_bytes_read, read_all_bytes_failed, frame);
}

fn read_all_bytes_failed_with(rt: *Runtime, frame: Value, failure: Value) Thrown!void {
    _ = try function.call(rt, try get(rt, frame, "failureSteps"), undefined_value, &.{failure});
}

pub fn read_all_bytes_failed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try read_all_bytes_failed_with(rt, context_of(call_info), argument(call_info, 0));
    return undefined_value;
}

pub fn read_all_bytes_read(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    read_all_bytes_continue(rt, state, frame, argument(call_info, 0)) catch {
        try read_all_bytes_failed_with(rt, frame, promise.take_exception(rt));
    };
    return undefined_value;
}

fn read_all_bytes_continue(rt: *Runtime, state: Value, frame: Value, result: Value) Thrown!void {
    const done = try get(rt, result, "done");
    const chunk = try get(rt, result, "value");
    const bytes = try get(rt, frame, "bytes");
    if (truthy(done)) {
        const buffer = try held(rt, state, "Buffer");
        const joined = try call(rt, buffer, "concat", &.{ bytes, try get(rt, frame, "byteLength") });
        _ = try function.call(rt, try get(rt, frame, "successSteps"), undefined_value, &.{joined});
        return;
    }
    const types = try webidl.node_utilities_types(rt, state);
    if (!truthy(try call(rt, types, "isUint8Array", &.{chunk}))) {
        _ = try function.call(rt, try get(rt, frame, "failureSteps"), undefined_value, &.{try type_error(rt, "Received non-Uint8Array chunk", null)});
        return;
    }
    _ = try call(rt, bytes, "push", &.{chunk});
    const length = num(try get(rt, chunk, "length"));
    try put(rt, frame, "byteLength", number(num(try get(rt, frame, "byteLength")) + length));
    try read_all_bytes_step(rt, state, frame);
}

//
// A Uint8Array holding a copy of the bytes.
//
fn uint8_from_bytes(rt: *Runtime, bytes: []const u8) Thrown!Value {
    const uint8 = try node_shared.read_global(rt, "Uint8Array");
    const view = try function.construct(rt, uint8, &.{number(@floatFromInt(bytes.len))}, uint8);
    const target = try @import("node-buffer.zig").bytes_argument(rt, view);
    assert(target.len == bytes.len);
    @memcpy(target, bytes);
    return view;
}

fn resolved_with(rt: *Runtime, value: Value) Thrown!Value {
    return promise.promise_resolve(rt, runtime_state.intrinsic(rt, .promise_constructor), value);
}

//
// isomorphicEncode(`${value}`).
//
fn serialized(rt: *Runtime, value: Value) Thrown!Value {
    return conversions.to_string(rt, value);
}

//
// schemeFetch(fetchParams): a promise for the response of about:, blob:, data:, file:,
// http: and https: URLs, and a network error for any other scheme.
//
pub fn scheme_fetch(rt: *Runtime, state: Value, params: Value) Thrown!Value {
    if (try is_cancelled(rt, params)) {
        return resolved_with(rt, try make_appropriate_network_error(rt, state, params, null_value));
    }
    const request = try get(rt, params, "request");
    const scheme = try get(rt, try request_current_url(rt, request), "protocol");
    if (is_text(rt, scheme, "about:")) {
        return resolved_with(rt, try network_error(rt, "about scheme is not supported"));
    } else if (is_text(rt, scheme, "blob:")) {
        return blob_scheme_fetch(rt, state, request);
    } else if (is_text(rt, scheme, "data:")) {
        const current_url = try request_current_url(rt, request);
        const processed = try data_url.data_url_processor(rt, current_url) orelse {
            return resolved_with(rt, try network_error(rt, "failed to fetch the data URL"));
        };
        defer runtime_state.system_allocator(rt).free(processed.body);
        const mime_type = try data_url.serialize_mime_type(rt, processed.mime_type);
        const entry = plain(rt);
        try put(rt, entry, "name", text(rt, "Content-Type"));
        try put(rt, entry, "value", mime_type);
        const pair = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, pair, text(rt, "content-type"));
        _ = try node_shared.array_push(rt, pair, entry);
        const list = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, list, pair);
        const init = plain(rt);
        try put(rt, init, "statusText", text(rt, "OK"));
        try put(rt, init, "headersList", list);
        try put(rt, init, "body", (try node_fetch_body.safely_extract_body(rt, state, try uint8_from_bytes(rt, processed.body), false)).body);
        return resolved_with(rt, try node_fetch_response.make_response(rt, init));
    } else if (is_text(rt, scheme, "file:")) {
        return resolved_with(rt, try network_error(rt, "not implemented... yet..."));
    } else if (is_text(rt, scheme, "http:") or is_text(rt, scheme, "https:")) {
        const fetched = try http_fetch(rt, state, params);
        return call(rt, fetched, "catch", &.{closure(rt, network_error_of, "", 1, state, undefined_value)});
    }
    return resolved_with(rt, try network_error(rt, "unknown scheme"));
}

pub fn network_error_of(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return node_fetch_response.make_network_error(rt, argument(call_info, 0));
}

//
// The blob: case of scheme fetch: the Blob the URL names, whole or the range the Range
// header asks for.
//
fn blob_scheme_fetch(rt: *Runtime, state: Value, request: Value) Thrown!Value {
    const blob_url_entry = try request_current_url(rt, request);
    if (!operators.strictly_equal(rt, try get(rt, try get(rt, blob_url_entry, "search"), "length"), number(0))) {
        return resolved_with(rt, try network_error(rt, "NetworkError when attempting to fetch resource."));
    }
    const resolve_object_url = try held(rt, state, "resolveObjectURL");
    const blob = try function.call(rt, resolve_object_url, undefined_value, &.{try call(rt, blob_url_entry, "toString", &.{})});
    if (!is_text(rt, try get(rt, request, "method"), "GET") or !try node_fetch_formdata.is_instance(rt, state, "Blob", blob)) {
        return resolved_with(rt, try network_error(rt, "invalid method"));
    }
    const response = try node_fetch_response.make_response(rt, plain(rt));
    const full_length = try get(rt, blob, "size");
    const serialized_full_length = try serialized(rt, full_length);
    const blob_type = try get(rt, blob, "type");
    const request_list = try get(rt, request, "headersList");
    const response_list = try get(rt, response, "headersList");
    if (!try node_fetch_headers.list_contains(rt, request_list, text(rt, "range"), true)) {
        const body_with_type = try node_fetch_body.extract_body(rt, state, blob, false);
        try put(rt, response, "statusText", text(rt, "OK"));
        try put(rt, response, "body", body_with_type.body);
        try node_fetch_headers.list_set(rt, response_list, text(rt, "content-length"), serialized_full_length, true);
        try node_fetch_headers.list_set(rt, response_list, text(rt, "content-type"), blob_type, true);
    } else {
        try put(rt, response, "rangeRequested", true_value);
        const range_header = try node_fetch_headers.list_get(rt, request_list, text(rt, "range"), true);
        const range_value = try simple_range_header_value(rt, range_header, true) orelse {
            return resolved_with(rt, try network_error(rt, "failed to fetch the data URL"));
        };
        const full = num(full_length);
        var range_start = range_value.start;
        var range_end = range_value.end;
        if (range_start == null) {
            range_start = full - range_end.?;
            range_end = range_start.? + range_end.? - 1;
        } else {
            if (range_start.? >= full) {
                return resolved_with(rt, try network_error(rt, "Range start is greater than the blob's size."));
            }
            if (range_end == null or range_end.? >= full) {
                range_end = full - 1;
            }
        }
        const sliced_blob = try call(rt, blob, "slice", &.{ number(range_start.?), number(range_end.? + 1), blob_type });
        const sliced_body_with_type = try node_fetch_body.extract_body(rt, state, sliced_blob, false);
        try put(rt, response, "body", sliced_body_with_type.body);
        const serialized_sliced_length = try serialized(rt, try get(rt, sliced_blob, "size"));
        const content_range = try build_content_range(rt, number(range_start.?), number(range_end.?), full_length);
        try put(rt, response, "status", number(206));
        try put(rt, response, "statusText", text(rt, "Partial Content"));
        try node_fetch_headers.list_set(rt, response_list, text(rt, "content-length"), serialized_sliced_length, true);
        try node_fetch_headers.list_set(rt, response_list, text(rt, "content-type"), blob_type, true);
        try node_fetch_headers.list_set(rt, response_list, text(rt, "content-range"), content_range, true);
    }
    return resolved_with(rt, response);
}

//
// The result of simpleRangeHeaderValue: the start and end, each null when left out.
//
pub const RangeValue = struct { start: ?f64, end: ?f64 };

fn skip_tab_or_space(units: string.Units, length: usize, position: *usize) void {
    while (position.* < length) {
        const unit = string.unit_at(units, position.*);
        if (unit != '\t' and unit != ' ') break;
        position.* += 1;
    }
}

fn collect_digits(units: string.Units, length: usize, position: *usize) ?f64 {
    const begin = position.*;
    var value: f64 = 0;
    while (position.* < length) {
        const unit = string.unit_at(units, position.*);
        if (unit < '0' or unit > '9') break;
        value = value * 10 + @as(f64, @floatFromInt(unit - '0'));
        position.* += 1;
    }
    return if (position.* == begin) null else value;
}

//
// simpleRangeHeaderValue(value, allowWhitespace), or null for 'failure'.
//
pub fn simple_range_header_value(rt: *Runtime, value: Value, allow_whitespace: bool) Thrown!?RangeValue {
    const data = try conversions.to_string(rt, value);
    const units = string.units_of(rt, data);
    const length = string.units_length(units);
    const word = "bytes";
    if (length < word.len) return null;
    for (word, 0..) |byte, index| {
        if (string.unit_at(units, index) != byte) return null;
    }
    var position: usize = 5;
    if (allow_whitespace) skip_tab_or_space(units, length, &position);
    if (position >= length or string.unit_at(units, position) != '=') return null;
    position += 1;
    if (allow_whitespace) skip_tab_or_space(units, length, &position);
    const range_start = collect_digits(units, length, &position);
    if (allow_whitespace) skip_tab_or_space(units, length, &position);
    if (position >= length or string.unit_at(units, position) != '-') return null;
    position += 1;
    if (allow_whitespace) skip_tab_or_space(units, length, &position);
    const range_end = collect_digits(units, length, &position);
    if (position < length) return null;
    if (range_end == null and range_start == null) return null;
    if (range_start != null and range_end != null and range_start.? > range_end.?) return null;
    return .{ .start = range_start, .end = range_end };
}

//
// buildContentRange(rangeStart, rangeEnd, fullLength): `bytes start-end/full`.
//
pub fn build_content_range(rt: *Runtime, range_start: Value, range_end: Value, full_length: Value) Thrown!Value {
    var content_range = text(rt, "bytes ");
    content_range = try string.concat(rt, content_range, try serialized(rt, range_start));
    content_range = try string.concat(rt, content_range, text(rt, "-"));
    content_range = try string.concat(rt, content_range, try serialized(rt, range_end));
    content_range = try string.concat(rt, content_range, text(rt, "/"));
    return string.concat(rt, content_range, try serialized(rt, full_length));
}

//
// finalizeResponse(fetchParams, response).
//
pub fn finalize_response(rt: *Runtime, state: Value, params: Value, response: Value) Thrown!void {
    try put(rt, try get(rt, params, "request"), "done", true_value);
    if (!nullish(try get(rt, params, "processResponseDone"))) {
        const context = plain(rt);
        try put(rt, context, "fetchParams", params);
        try put(rt, context, "response", response);
        try queue_microtask(rt, closure(rt, process_response_done_task, "", 0, state, context));
    }
}

pub fn process_response_done_task(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = context_of(call_info);
    return call(rt, try get(rt, context, "fetchParams"), "processResponseDone", &.{try get(rt, context, "response")});
}

//
// fetchFinale(fetchParams, response).
//
pub fn fetch_finale(rt: *Runtime, state: Value, params: Value, response: Value) Thrown!void {
    const context = plain(rt);
    try put(rt, context, "fetchParams", params);
    try put(rt, context, "response", response);
    try put(rt, context, "timingInfo", try get(rt, params, "timingInfo"));
    // Step 2, the server-timing headers, is a TODO in undici.
    if (is_text(rt, try get(rt, try get(rt, params, "request"), "destination"), "document")) {
        try put(rt, try get(rt, params, "controller"), "fullTimingInfo", try get(rt, context, "timingInfo"));
    }
    if (!nullish(try get(rt, params, "processResponse"))) {
        try queue_microtask(rt, closure(rt, process_response_task, "", 0, state, context));
    }
    const internal_response = if (is_text(rt, try get(rt, response, "type"), "error")) response else blk: {
        const internal = try get(rt, response, "internalResponse");
        break :blk if (nullish(internal)) response else internal;
    };
    if (nullish(try get(rt, internal_response, "body"))) {
        try process_response_end_of_body(rt, state, context);
    } else {
        const finished = try held(rt, state, "finished");
        _ = try function.call(rt, finished, undefined_value, &.{ try get(rt, try get(rt, internal_response, "body"), "stream"), closure(rt, process_response_end_of_body_callback, "", 0, state, context) });
    }
    if (!nullish(try get(rt, params, "processResponseConsumeBody"))) {
        if (nullish(try get(rt, internal_response, "body"))) {
            try queue_microtask(rt, closure(rt, process_body_null_task, "", 0, state, context));
        } else {
            try fully_read_body(rt, state, try get(rt, internal_response, "body"), closure(rt, consume_process_body, "processBody", 1, state, context), closure(rt, consume_process_body_error, "processBodyError", 0, state, context));
        }
    }
}

pub fn process_response_task(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = context_of(call_info);
    const params = try get(rt, context, "fetchParams");
    _ = try call(rt, params, "processResponse", &.{try get(rt, context, "response")});
    try put(rt, params, "processResponse", null_value);
    return undefined_value;
}

pub fn process_response_end_of_body_callback(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try process_response_end_of_body(rt, node_shared.state_of(call_info), context_of(call_info));
    return undefined_value;
}

//
// fetchFinale's processResponseEndOfBody: keeps the report timing steps on the controller
// and queues processResponseEndOfBodyTask.
//
fn process_response_end_of_body(rt: *Runtime, state: Value, context: Value) Thrown!void {
    const date = try node_shared.read_global(rt, "Date");
    try put(rt, context, "unsafeEndTime", try call(rt, date, "now", &.{}));
    const params = try get(rt, context, "fetchParams");
    try put(rt, try get(rt, params, "controller"), "reportTimingSteps", closure(rt, report_timing_steps, "", 0, state, context));
    try queue_microtask(rt, closure(rt, process_response_end_of_body_task, "", 0, state, context));
}

pub fn process_response_end_of_body_task(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = context_of(call_info);
    const params = try get(rt, context, "fetchParams");
    const request = try get(rt, params, "request");
    try put(rt, request, "done", true_value);
    if (!nullish(try get(rt, params, "processResponseEndOfBody"))) {
        try queue_microtask(rt, closure(rt, process_response_end_of_body_call, "", 0, state, context));
    }
    if (!nullish(try get(rt, request, "initiatorType"))) {
        _ = try call(rt, try get(rt, params, "controller"), "reportTimingSteps", &.{});
    }
    return undefined_value;
}

pub fn process_response_end_of_body_call(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = context_of(call_info);
    return call(rt, try get(rt, context, "fetchParams"), "processResponseEndOfBody", &.{try get(rt, context, "response")});
}

//
// The controller's report timing steps, which run only for a request with an initiator
// type, which node's requests have none of.
//
pub fn report_timing_steps(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = context_of(call_info);
    const params = try get(rt, context, "fetchParams");
    const request = try get(rt, params, "request");
    const response = try get(rt, context, "response");
    if (!try url_is_http_https_scheme(rt, state, try get(rt, request, "url"))) return undefined_value;
    var timing_info = try get(rt, context, "timingInfo");
    try put(rt, timing_info, "endTime", try get(rt, context, "unsafeEndTime"));
    var cache_state = try get(rt, response, "cacheState");
    const body_info = try get(rt, response, "bodyInfo");
    if (!truthy(try get(rt, response, "timingAllowPassed"))) {
        timing_info = try create_opaque_timing_info(rt, timing_info);
        try put(rt, context, "timingInfo", timing_info);
        cache_state = text(rt, "");
    }
    var response_status = number(0);
    if (!is_text(rt, try get(rt, request, "mode"), "navigate") or !truthy(try get(rt, response, "hasCrossOriginRedirects"))) {
        response_status = try get(rt, response, "status");
        const content_type = try node_fetch_headers.list_get_text(rt, try get(rt, response, "headersList"), "content-type");
        if (try data_url.extract_mime_type(rt, content_type)) |mime_type| {
            try put(rt, body_info, "contentType", try minimize_supported_mime_type(rt, mime_type));
        }
    }
    const initiator_type = try get(rt, request, "initiatorType");
    if (!nullish(initiator_type)) {
        const mark = try held(rt, state, "markResourceTiming");
        _ = try function.call(rt, mark, undefined_value, &.{ timing_info, try get(rt, try get(rt, request, "url"), "href"), initiator_type, runtime_state.intrinsic(rt, .global_object), cache_state, body_info, response_status });
    }
    return undefined_value;
}

//
// minimizeSupportedMimeType(mimeType) of lib/web/fetch/data-url.js.
//
pub fn minimize_supported_mime_type(rt: *Runtime, mime_type: Value) Thrown!Value {
    const essence = try get(rt, mime_type, "essence");
    const javascript = [_][]const u8{ "application/ecmascript", "application/javascript", "application/x-ecmascript", "application/x-javascript", "text/ecmascript", "text/javascript", "text/javascript1.0", "text/javascript1.1", "text/javascript1.2", "text/javascript1.3", "text/javascript1.4", "text/javascript1.5", "text/jscript", "text/livescript", "text/x-ecmascript", "text/x-javascript" };
    for (javascript) |name| if (is_text(rt, essence, name)) return text(rt, "text/javascript");
    if (is_text(rt, essence, "application/json") or is_text(rt, essence, "text/json")) return text(rt, "application/json");
    if (is_text(rt, essence, "image/svg+xml")) return text(rt, "image/svg+xml");
    if (is_text(rt, essence, "text/xml") or is_text(rt, essence, "application/xml")) return text(rt, "application/xml");
    const subtype = try get(rt, mime_type, "subtype");
    if (truthy(try call(rt, subtype, "endsWith", &.{text(rt, "+json")}))) return text(rt, "application/json");
    if (truthy(try call(rt, subtype, "endsWith", &.{text(rt, "+xml")}))) return text(rt, "application/xml");
    return text(rt, "");
}

pub fn process_body_null_task(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = context_of(call_info);
    return call(rt, try get(rt, context, "fetchParams"), "processResponseConsumeBody", &.{ try get(rt, context, "response"), null_value });
}

pub fn consume_process_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = context_of(call_info);
    return call(rt, try get(rt, context, "fetchParams"), "processResponseConsumeBody", &.{ try get(rt, context, "response"), argument(call_info, 0) });
}

pub fn consume_process_body_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = context_of(call_info);
    return call(rt, try get(rt, context, "fetchParams"), "processResponseConsumeBody", &.{ try get(rt, context, "response"), text(rt, "failure") });
}

//
// webidl.is.URL: an instance of the URL class node:internal/globals/url gives.
//
fn is_url(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    return node_fetch_formdata.is_instance(rt, state, "URL", value);
}

fn new_url(rt: *Runtime, state: Value, arguments: []const Value) Thrown!Value {
    const url_class = try held(rt, state, "URL");
    return function.construct(rt, url_class, arguments, url_class);
}

//
// determineRequestsReferrer(request): no referrer, or the URL the referrer policy gives.
//
pub fn determine_requests_referrer(rt: *Runtime, state: Value, request: Value) Thrown!Value {
    const policy = try get(rt, request, "referrerPolicy");
    try assert_that(rt, state, truthy(policy));
    var referrer_source = null_value;
    const referrer = try get(rt, request, "referrer");
    if (is_text(rt, referrer, "client")) {
        const global_origin = try node_fetch_request.get_global_origin(rt);
        if (!truthy(global_origin) or is_text(rt, try get(rt, global_origin, "origin"), "null")) {
            return text(rt, "no-referrer");
        }
        referrer_source = try new_url(rt, state, &.{global_origin});
    } else if (try is_url(rt, state, referrer)) {
        referrer_source = referrer;
    }
    var referrer_url = try strip_url_for_referrer(rt, state, referrer_source, false);
    const referrer_origin = try strip_url_for_referrer(rt, state, referrer_source, true);
    if (num(try get(rt, try call(rt, referrer_url, "toString", &.{}), "length")) > 4096) {
        referrer_url = referrer_origin;
    }
    if (is_text(rt, policy, "no-referrer")) {
        return text(rt, "no-referrer");
    } else if (is_text(rt, policy, "origin")) {
        if (!nullish(referrer_origin)) return referrer_origin;
        return strip_url_for_referrer(rt, state, referrer_source, true);
    } else if (is_text(rt, policy, "unsafe-url")) {
        return referrer_url;
    } else if (is_text(rt, policy, "strict-origin")) {
        const current_url = try request_current_url(rt, request);
        if (try is_url_potentially_trustworthy(rt, state, referrer_url) and !try is_url_potentially_trustworthy(rt, state, current_url)) {
            return text(rt, "no-referrer");
        }
        return referrer_origin;
    } else if (is_text(rt, policy, "strict-origin-when-cross-origin")) {
        const current_url = try request_current_url(rt, request);
        if (try node_fetch_request.same_origin(rt, referrer_url, current_url)) return referrer_url;
        if (try is_url_potentially_trustworthy(rt, state, referrer_url) and !try is_url_potentially_trustworthy(rt, state, current_url)) {
            return text(rt, "no-referrer");
        }
        return referrer_origin;
    } else if (is_text(rt, policy, "same-origin")) {
        if (try node_fetch_request.same_origin(rt, request, referrer_url)) return referrer_url;
        return text(rt, "no-referrer");
    } else if (is_text(rt, policy, "origin-when-cross-origin")) {
        if (try node_fetch_request.same_origin(rt, request, referrer_url)) return referrer_url;
        return referrer_origin;
    } else if (is_text(rt, policy, "no-referrer-when-downgrade")) {
        const current_url = try request_current_url(rt, request);
        if (try is_url_potentially_trustworthy(rt, state, referrer_url) and !try is_url_potentially_trustworthy(rt, state, current_url)) {
            return text(rt, "no-referrer");
        }
        return referrer_url;
    }
    return undefined_value;
}

//
// stripURLForReferrer(url, originOnly).
//
pub fn strip_url_for_referrer(rt: *Runtime, state: Value, given: Value, origin_only: bool) Thrown!Value {
    try assert_that(rt, state, try is_url(rt, state, given));
    const url = try new_url(rt, state, &.{given});
    if (try url_is_local(rt, state, url)) return text(rt, "no-referrer");
    try put(rt, url, "username", text(rt, ""));
    try put(rt, url, "password", text(rt, ""));
    try put(rt, url, "hash", text(rt, ""));
    if (origin_only) {
        try put(rt, url, "pathname", text(rt, ""));
        try put(rt, url, "search", text(rt, ""));
    }
    return url;
}

//
// isPotentiallyTrustworthyIPv4: /^127\.(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]\d|\d)\.){2}
// (?:25[0-5]|2[0-4]\d|1\d\d|[1-9]\d|\d)$/, an octet being a decimal of 0 to 255 without a
// leading zero.
//
fn is_octet(part: []const u16) bool {
    if (part.len == 0 or part.len > 3) return false;
    for (part) |unit| if (unit < '0' or unit > '9') return false;
    if (part.len > 1 and part[0] == '0') return false;
    var value: u32 = 0;
    for (part) |unit| value = value * 10 + (unit - '0');
    return value <= 255;
}

fn is_potentially_trustworthy_ipv4(units: []const u16) bool {
    var parts: [4][]const u16 = undefined;
    var count: usize = 0;
    var begin: usize = 0;
    for (units, 0..) |unit, index| {
        if (unit == '.') {
            if (count == 3) return false;
            parts[count] = units[begin..index];
            count += 1;
            begin = index + 1;
        }
    }
    if (count != 3) return false;
    parts[3] = units[begin..];
    if (!(parts[0].len == 3 and parts[0][0] == '1' and parts[0][1] == '2' and parts[0][2] == '7')) return false;
    return is_octet(parts[1]) and is_octet(parts[2]) and is_octet(parts[3]);
}

//
// isPotentiallyTrustworthyIPv6: /^(?:(?:0{1,4}:){7}|(?:0{1,4}:){1,6}:|::)0{0,3}1$/.
//
fn is_potentially_trustworthy_ipv6(units: []const u16) bool {
    if (units.len == 0 or units[units.len - 1] != '1') return false;
    var end = units.len - 1;
    var zeros: usize = 0;
    while (end > 0 and units[end - 1] == '0' and zeros < 3) : (zeros += 1) end -= 1;
    // Try each split of the trailing zeros, since 0{0,3} is greedy and backtracks.
    var take: usize = 0;
    while (take <= zeros) : (take += 1) {
        if (ipv6_prefix_matches(units[0 .. end + take])) return true;
    }
    return false;
}

fn ipv6_prefix_matches(prefix: []const u16) bool {
    if (prefix.len == 2 and prefix[0] == ':' and prefix[1] == ':') return true;
    // (0{1,4}:){7} or (0{1,4}:){1,6}: as groups of zeros, each ending in a colon.
    var groups: usize = 0;
    var index: usize = 0;
    while (index < prefix.len) {
        var run: usize = 0;
        while (index < prefix.len and prefix[index] == '0') : (index += 1) run += 1;
        if (run == 0) {
            // An empty group is the closing colon of (0{1,4}:){1,6}:.
            if (index == prefix.len - 1 and prefix[index] == ':' and groups >= 1 and groups <= 6) return true;
            return false;
        }
        if (run > 4 or index >= prefix.len or prefix[index] != ':') return false;
        index += 1;
        groups += 1;
    }
    return groups == 7;
}

//
// isOriginIPPotentiallyTrustworthy(origin).
//
fn is_origin_ip_potentially_trustworthy(rt: *Runtime, origin: Value) bool {
    const copy = data_url.units_copy(rt, origin);
    defer runtime_state.system_allocator(rt).free(copy);
    var units: []const u16 = copy;
    if (std.mem.indexOfScalar(u16, units, ':') != null) {
        if (units.len >= 2 and units[0] == '[' and units[units.len - 1] == ']') units = units[1 .. units.len - 1];
        return is_potentially_trustworthy_ipv6(units);
    }
    return is_potentially_trustworthy_ipv4(units);
}

//
// isOriginPotentiallyTrustworthy(origin).
//
pub fn is_origin_potentially_trustworthy(rt: *Runtime, state: Value, given: Value) Thrown!bool {
    if (nullish(given) or is_text(rt, given, "null")) return false;
    const origin = try new_url(rt, state, &.{given});
    const protocol = try get(rt, origin, "protocol");
    if (is_text(rt, protocol, "https:") or is_text(rt, protocol, "wss:")) return true;
    const hostname = try get(rt, origin, "hostname");
    if (is_origin_ip_potentially_trustworthy(rt, hostname)) return true;
    if (is_text(rt, hostname, "localhost") or is_text(rt, hostname, "localhost.")) return true;
    if (truthy(try call(rt, hostname, "endsWith", &.{text(rt, ".localhost")})) or truthy(try call(rt, hostname, "endsWith", &.{text(rt, ".localhost.")}))) return true;
    if (is_text(rt, protocol, "file:")) return true;
    return false;
}

//
// isURLPotentiallyTrustworthy(url).
//
pub fn is_url_potentially_trustworthy(rt: *Runtime, state: Value, url: Value) Thrown!bool {
    if (!try is_url(rt, state, url)) return false;
    const href = try get(rt, url, "href");
    if (is_text(rt, href, "about:blank") or is_text(rt, href, "about:srcdoc")) return true;
    const protocol = try get(rt, url, "protocol");
    if (is_text(rt, protocol, "data:")) return true;
    if (is_text(rt, protocol, "blob:")) return true;
    return is_origin_potentially_trustworthy(rt, state, try get(rt, url, "origin"));
}

//
// httpFetch(fetchParams), an async function.
//
pub fn http_fetch(rt: *Runtime, state: Value, params: Value) Thrown!Value {
    const frame = try make_frame(rt);
    try put(rt, frame, "fetchParams", params);
    http_fetch_start(rt, state, frame) catch try async_throw(rt, frame);
    return get(rt, frame, "promise");
}

fn http_fetch_start(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    const params = try get(rt, frame, "fetchParams");
    const request = try get(rt, params, "request");
    // Step 5, the service workers, is a TODO in undici, and step 6.1, a CORS preflight.
    if (is_text(rt, try get(rt, request, "redirect"), "follow")) {
        try put(rt, request, "serviceWorkers", text(rt, "none"));
    }
    try await_value(rt, state, try http_network_or_cache_fetch(rt, state, params, false, false), http_fetch_after_network, http_fetch_failed, frame);
}

pub fn http_fetch_failed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try async_reject(rt, context_of(call_info), argument(call_info, 0));
    return undefined_value;
}

pub fn http_fetch_after_network(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    http_fetch_continue(rt, state, frame, argument(call_info, 0)) catch try async_throw(rt, frame);
    return undefined_value;
}

fn http_fetch_continue(rt: *Runtime, state: Value, frame: Value, response: Value) Thrown!void {
    const params = try get(rt, frame, "fetchParams");
    const request = try get(rt, params, "request");
    try put(rt, frame, "timingInfo", try get(rt, params, "timingInfo"));
    const actual_response = response;
    // corsCheck and TAOCheck are TODOs in undici that give success; the cross-origin
    // resource policy check gives allowed.
    const redirect = try get(rt, request, "redirect");
    if (node_fetch_response.is_redirect_status(num(try get(rt, actual_response, "status")))) {
        if (!is_text(rt, redirect, "manual")) {
            _ = try call(rt, try get(rt, try get(rt, params, "controller"), "connection"), "destroy", &.{});
        }
        if (is_text(rt, redirect, "error")) {
            return http_fetch_return(rt, frame, try network_error(rt, "unexpected redirect"));
        } else if (is_text(rt, redirect, "manual")) {
            return http_fetch_return(rt, frame, actual_response);
        } else if (is_text(rt, redirect, "follow")) {
            return await_value(rt, state, try http_redirect_fetch(rt, state, params, response), http_fetch_after_redirect, http_fetch_failed, frame);
        } else {
            try assert_that(rt, state, false);
        }
    }
    try http_fetch_return(rt, frame, response);
}

pub fn http_fetch_after_redirect(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const frame = context_of(call_info);
    http_fetch_return(rt, frame, argument(call_info, 0)) catch try async_throw(rt, frame);
    return undefined_value;
}

fn http_fetch_return(rt: *Runtime, frame: Value, response: Value) Thrown!void {
    try put(rt, response, "timingInfo", try get(rt, frame, "timingInfo"));
    try async_return(rt, frame, response);
}

//
// responseURL(response) and responseLocationURL(response, requestFragment).
//
fn response_url(rt: *Runtime, response: Value) Thrown!Value {
    const list = try get(rt, response, "urlList");
    const length = try node_shared.array_length(rt, list);
    if (length == 0) return null_value;
    return call(rt, try node_shared.array_at(rt, list, length - 1), "toString", &.{});
}

pub fn response_location_url(rt: *Runtime, state: Value, response: Value, request_fragment: Value) Thrown!Value {
    if (!node_fetch_response.is_redirect_status(num(try get(rt, response, "status")))) return null_value;
    var location = try node_fetch_headers.list_get(rt, try get(rt, response, "headersList"), text(rt, "location"), true);
    if (location != null_value and is_valid_header_value(rt, location)) {
        if (!is_valid_encoded_url(rt, location)) {
            const buffer = try held(rt, state, "Buffer");
            location = try call(rt, try call(rt, buffer, "from", &.{ location, text(rt, "binary") }), "toString", &.{text(rt, "utf8")});
        }
        location = try new_url(rt, state, &.{ location, try response_url(rt, response) });
    }
    if (truthy(location) and !truthy(try get(rt, location, "hash"))) {
        try put(rt, location, "hash", request_fragment);
    }
    return location;
}

//
// isValidEncodedURL(url): no code unit above 0x7E or below 0x20.
//
fn is_valid_encoded_url(rt: *Runtime, url: Value) bool {
    const units = string.units_of(rt, url);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const code = string.unit_at(units, index);
        if (code > 0x7e or code < 0x20) return false;
    }
    return true;
}

//
// isValidHeaderValue of lib/web/fetch/util.js: no leading or trailing tab or space, and no
// NUL, CR or LF.
//
fn is_valid_header_value(rt: *Runtime, value: Value) bool {
    return node_fetch_headers.is_valid_header_value(rt, value);
}

//
// httpRedirectFetch(fetchParams, response): a promise for main fetch of the location, or
// the response or a network error, as a value or a promise.
//
pub fn http_redirect_fetch(rt: *Runtime, state: Value, params: Value, response: Value) Thrown!Value {
    const request = try get(rt, params, "request");
    const internal = try get(rt, response, "internalResponse");
    const actual_response = if (truthy(internal)) internal else response;
    const fragment = try get(rt, try request_current_url(rt, request), "hash");
    const location_url = response_location_url(rt, state, actual_response, fragment) catch {
        const thrown = promise.take_exception(rt);
        return resolved_with(rt, try node_fetch_response.make_network_error(rt, thrown));
    };
    if (nullish(location_url)) return response;
    if (!try url_is_http_https_scheme(rt, state, location_url)) {
        return resolved_with(rt, try network_error(rt, "URL scheme must be a HTTP(S) scheme"));
    }
    const redirect_count = num(try get(rt, request, "redirectCount"));
    if (redirect_count == 20) {
        return resolved_with(rt, try network_error(rt, "redirect count exceeded"));
    }
    try put(rt, request, "redirectCount", number(redirect_count + 1));
    const has_credentials = truthy(try get(rt, location_url, "username")) or truthy(try get(rt, location_url, "password"));
    if (is_text(rt, try get(rt, request, "mode"), "cors") and has_credentials and !try node_fetch_request.same_origin(rt, request, location_url)) {
        return resolved_with(rt, try network_error(rt, "cross origin not allowed for request mode \"cors\""));
    }
    if (is_text(rt, try get(rt, request, "responseTainting"), "cors") and has_credentials) {
        return resolved_with(rt, try network_error(rt, "URL cannot contain credentials for request mode \"cors\""));
    }
    const status = num(try get(rt, actual_response, "status"));
    const body = try get(rt, request, "body");
    if (status != 303 and !nullish(body) and nullish(try get(rt, body, "source"))) {
        return resolved_with(rt, try node_fetch_response.make_network_error(rt, undefined_value));
    }
    const method = try get(rt, request, "method");
    if (((status == 301 or status == 302) and is_text(rt, method, "POST")) or
        (status == 303 and !(is_text(rt, method, "GET") or is_text(rt, method, "HEAD"))))
    {
        try put(rt, request, "method", text(rt, "GET"));
        try put(rt, request, "body", null_value);
        const list = try get(rt, request, "headersList");
        for ([_][]const u8{ "content-encoding", "content-language", "content-location", "content-type", "content-length" }) |name| {
            try node_fetch_headers.list_delete(rt, list, text(rt, name), false);
        }
    }
    if (!try node_fetch_request.same_origin(rt, try request_current_url(rt, request), location_url)) {
        const list = try get(rt, request, "headersList");
        for ([_][]const u8{ "authorization", "proxy-authorization", "cookie", "host" }) |name| {
            try node_fetch_headers.list_delete(rt, list, text(rt, name), true);
        }
    }
    const current_body = try get(rt, request, "body");
    if (!nullish(current_body)) {
        const source = try get(rt, current_body, "source");
        try assert_that(rt, state, !nullish(source));
        try put(rt, request, "body", (try node_fetch_body.safely_extract_body(rt, state, source, false)).body);
    }
    const timing_info = try get(rt, params, "timingInfo");
    const now = try coarsened_shared_current_time(rt, state);
    try put(rt, timing_info, "postRedirectStartTime", now);
    try put(rt, timing_info, "redirectEndTime", now);
    if (operators.strictly_equal(rt, try get(rt, timing_info, "redirectStartTime"), number(0))) {
        try put(rt, timing_info, "redirectStartTime", try get(rt, timing_info, "startTime"));
    }
    _ = try call(rt, try get(rt, request, "urlList"), "push", &.{location_url});
    try set_request_referrer_policy_on_redirect(rt, request, actual_response);
    return main_fetch(rt, state, params, true);
}

//
// setRequestReferrerPolicyOnRedirect(request, actualResponse), with parseReferrerPolicy:
// the right-most referrer policy token of the Referrer-Policy header, when there is one.
//
pub fn set_request_referrer_policy_on_redirect(rt: *Runtime, request: Value, actual_response: Value) Thrown!void {
    var header = try node_fetch_headers.list_get(rt, try get(rt, actual_response, "headersList"), text(rt, "referrer-policy"), true);
    if (nullish(header)) header = text(rt, "");
    const policy_header = try call(rt, header, "split", &.{text(rt, ",")});
    var policy = text(rt, "");
    var index = try node_shared.array_length(rt, policy_header);
    while (index != 0) : (index -= 1) {
        const token = try call(rt, try node_shared.array_at(rt, policy_header, index - 1), "trim", &.{});
        if (!is_text(rt, token, "") and node_fetch_request.in_list(rt, &node_fetch_request.referrer_policy, token)) {
            policy = token;
            break;
        }
    }
    if (!is_text(rt, policy, "")) {
        try put(rt, request, "referrerPolicy", policy);
    }
}

//
// includesCredentials(url) and isTraversableNavigable(navigable); hasAuthenticationEntry
// gives false.
//
fn includes_credentials(rt: *Runtime, url: Value) Thrown!bool {
    return truthy(try get(rt, url, "username")) or truthy(try get(rt, url, "password"));
}

fn is_traversable_navigable(rt: *Runtime, navigable: Value) bool {
    return !nullish(navigable) and !is_text(rt, navigable, "client") and !is_text(rt, navigable, "no-traversable");
}

fn list_has(rt: *Runtime, list: Value, name: []const u8) Thrown!bool {
    return node_fetch_headers.list_contains(rt, list, text(rt, name), true);
}

fn list_add(rt: *Runtime, list: Value, name: []const u8, value: Value) Thrown!void {
    return node_fetch_headers.list_append(rt, list, text(rt, name), value, true);
}

//
// appendRequestOriginHeader(request).
//
pub fn append_request_origin_header(rt: *Runtime, request: Value) Thrown!void {
    var serialized_origin = try get(rt, request, "origin");
    if (is_text(rt, serialized_origin, "client") or serialized_origin == undefined_value) return;
    const list = try get(rt, request, "headersList");
    const method = try get(rt, request, "method");
    if (is_text(rt, try get(rt, request, "responseTainting"), "cors") or is_text(rt, try get(rt, request, "mode"), "websocket")) {
        try list_add(rt, list, "origin", serialized_origin);
    } else if (!is_text(rt, method, "GET") and !is_text(rt, method, "HEAD")) {
        const policy = try get(rt, request, "referrerPolicy");
        if (is_text(rt, policy, "no-referrer")) {
            serialized_origin = null_value;
        } else if (is_text(rt, policy, "no-referrer-when-downgrade") or is_text(rt, policy, "strict-origin") or is_text(rt, policy, "strict-origin-when-cross-origin")) {
            const origin = try get(rt, request, "origin");
            if (truthy(origin) and try url_has_https_scheme(rt, origin) and !try url_has_https_scheme(rt, try request_current_url(rt, request))) {
                serialized_origin = null_value;
            }
        } else if (is_text(rt, policy, "same-origin")) {
            if (!try node_fetch_request.same_origin(rt, request, try request_current_url(rt, request))) {
                serialized_origin = null_value;
            }
        }
        try list_add(rt, list, "origin", serialized_origin);
    }
}

//
// appendFetchMetadata(httpRequest): Sec-Fetch-Mode for a potentially trustworthy URL.
//
pub fn append_fetch_metadata(rt: *Runtime, state: Value, http_request: Value) Thrown!void {
    if (!try is_url_potentially_trustworthy(rt, state, try request_current_url(rt, http_request))) return;
    const header = try get(rt, http_request, "mode");
    try node_fetch_headers.list_set(rt, try get(rt, http_request, "headersList"), text(rt, "sec-fetch-mode"), header, true);
}

//
// httpNetworkOrCacheFetch(fetchParams, isAuthenticationFetch, isNewConnectionFetch), an
// async function.
//
pub fn http_network_or_cache_fetch(rt: *Runtime, state: Value, params: Value, is_authentication_fetch: bool, is_new_connection_fetch: bool) Thrown!Value {
    const frame = try make_frame(rt);
    try put(rt, frame, "fetchParams", params);
    try put(rt, frame, "isAuthenticationFetch", boolean(is_authentication_fetch));
    try put(rt, frame, "isNewConnectionFetch", boolean(is_new_connection_fetch));
    http_network_or_cache_fetch_start(rt, state, frame) catch try async_throw(rt, frame);
    return get(rt, frame, "promise");
}

fn http_network_or_cache_fetch_start(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    const params = try get(rt, frame, "fetchParams");
    const request = try get(rt, params, "request");
    var http_fetch_params = null_value;
    var http_request = null_value;
    const request_body = try get(rt, request, "body");
    if (is_text(rt, try get(rt, request, "window"), "no-window") and is_text(rt, try get(rt, request, "redirect"), "error")) {
        http_fetch_params = params;
        http_request = request;
    } else {
        if (!nullish(try optional(rt, request_body, "source"))) {
            http_request = try node_fetch_request.clone_request(rt, state, request);
        } else {
            const object_constructor = try node_shared.read_global(rt, "Object");
            const spread = try call(rt, object_constructor, "assign", &.{ plain(rt), request });
            try put(rt, spread, "body", null_value);
            http_request = try node_fetch_request.clone_request(rt, state, spread);
            try put(rt, http_request, "body", request_body);
        }
        const object_constructor = try node_shared.read_global(rt, "Object");
        http_fetch_params = try call(rt, object_constructor, "assign", &.{ plain(rt), params });
        try put(rt, http_fetch_params, "request", http_request);
    }
    try put(rt, frame, "httpRequest", http_request);
    const credentials = try get(rt, request, "credentials");
    const include_credentials = is_text(rt, credentials, "include") or (is_text(rt, credentials, "same-origin") and is_text(rt, try get(rt, request, "responseTainting"), "basic"));
    try put(rt, frame, "includeCredentials", boolean(include_credentials));
    const http_body = try get(rt, http_request, "body");
    const content_length = if (truthy(http_body)) try get(rt, http_body, "length") else null_value;
    var content_length_header_value = null_value;
    const http_method = try get(rt, http_request, "method");
    if (nullish(http_body) and (is_text(rt, http_method, "POST") or is_text(rt, http_method, "PUT"))) {
        content_length_header_value = text(rt, "0");
    }
    if (!nullish(content_length)) {
        content_length_header_value = try serialized(rt, content_length);
    }
    const list = try get(rt, http_request, "headersList");
    if (!nullish(content_length_header_value) and !try list_has(rt, list, "content-length")) {
        try list_add(rt, list, "content-length", content_length_header_value);
    }
    // Step 10, keepalive with a content length, does nothing outside a browser.
    const referrer = try get(rt, http_request, "referrer");
    if (try is_url(rt, state, referrer)) {
        try list_add(rt, list, "referer", try get(rt, referrer, "href"));
    }
    try append_request_origin_header(rt, http_request);
    try append_fetch_metadata(rt, state, http_request);
    if (!try list_has(rt, list, "user-agent")) {
        try list_add(rt, list, "user-agent", text(rt, "node"));
    }
    if (is_text(rt, try get(rt, http_request, "cache"), "default") and
        (try list_has(rt, list, "if-modified-since") or try list_has(rt, list, "if-none-match") or
        try list_has(rt, list, "if-unmodified-since") or try list_has(rt, list, "if-match") or try list_has(rt, list, "if-range")))
    {
        try put(rt, http_request, "cache", text(rt, "no-store"));
    }
    if (is_text(rt, try get(rt, http_request, "cache"), "no-cache") and !truthy(try get(rt, http_request, "preventNoCacheCacheControlHeaderModification")) and !try list_has(rt, list, "cache-control")) {
        try list_add(rt, list, "cache-control", text(rt, "max-age=0"));
    }
    const cache = try get(rt, http_request, "cache");
    if (is_text(rt, cache, "no-store") or is_text(rt, cache, "reload")) {
        if (!try list_has(rt, list, "pragma")) try list_add(rt, list, "pragma", text(rt, "no-cache"));
        if (!try list_has(rt, list, "cache-control")) try list_add(rt, list, "cache-control", text(rt, "no-cache"));
    }
    if (try list_has(rt, list, "range")) {
        try list_add(rt, list, "accept-encoding", text(rt, "identity"));
    }
    if (!try list_has(rt, list, "accept-encoding")) {
        if (try url_has_https_scheme(rt, try request_current_url(rt, http_request))) {
            try list_add(rt, list, "accept-encoding", text(rt, "br, gzip, deflate, zstd"));
        } else {
            try list_add(rt, list, "accept-encoding", text(rt, "gzip, deflate"));
        }
    }
    try node_fetch_headers.list_delete(rt, list, text(rt, "host"), true);
    if (include_credentials) {
        if (!try list_has(rt, list, "authorization")) {
            var authorization_value = null_value;
            const current_url = try request_current_url(rt, http_request);
            // hasAuthenticationEntry gives false, so its branch, a TODO, never runs.
            if (try includes_credentials(rt, current_url) and truthy(try get(rt, frame, "isAuthenticationFetch"))) {
                const pair = try string.concat(rt, try string.concat(rt, try conversions.to_string(rt, try get(rt, current_url, "username")), text(rt, ":")), try conversions.to_string(rt, try get(rt, current_url, "password")));
                const buffer = try held(rt, state, "Buffer");
                const encoded = try call(rt, try call(rt, buffer, "from", &.{pair}), "toString", &.{text(rt, "base64")});
                authorization_value = try string.concat(rt, text(rt, "Basic "), encoded);
            }
            if (authorization_value != null_value) {
                try node_fetch_headers.list_append(rt, list, text(rt, "Authorization"), authorization_value, false);
            }
        }
    }
    // httpCache is null, so the cache mode becomes no-store, and the cache steps, TODOs in
    // undici, do nothing.
    try put(rt, http_request, "cache", text(rt, "no-store"));
    if (is_text(rt, try get(rt, http_request, "cache"), "only-if-cached")) {
        return async_return(rt, frame, try network_error(rt, "only if cached"));
    }
    try await_value(rt, state, try http_network_fetch(rt, state, http_fetch_params, include_credentials, truthy(try get(rt, frame, "isNewConnectionFetch"))), http_network_or_cache_fetch_after_network, http_fetch_failed, frame);
}

pub fn http_network_or_cache_fetch_after_network(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    http_network_or_cache_fetch_continue(rt, state, frame, argument(call_info, 0)) catch try async_throw(rt, frame);
    return undefined_value;
}

fn http_network_or_cache_fetch_continue(rt: *Runtime, state: Value, frame: Value, response: Value) Thrown!void {
    const params = try get(rt, frame, "fetchParams");
    const request = try get(rt, params, "request");
    const http_request = try get(rt, frame, "httpRequest");
    // The cache invalidation and revalidation steps are TODOs in undici.
    try put(rt, response, "urlList", try node_shared.array_copy(rt, try get(rt, http_request, "urlList")));
    if (try list_has(rt, try get(rt, http_request, "headersList"), "range")) {
        try put(rt, response, "rangeRequested", true_value);
    }
    const include_credentials = truthy(try get(rt, frame, "includeCredentials"));
    try put(rt, response, "requestIncludesCredentials", boolean(include_credentials));
    const is_authentication_fetch = truthy(try get(rt, frame, "isAuthenticationFetch"));
    const status = num(try get(rt, response, "status"));
    if (status == 401 and !is_text(rt, try get(rt, http_request, "responseTainting"), "cors") and include_credentials and
        (try get(rt, request, "useURLCredentials") != undefined_value or is_traversable_navigable(rt, try get(rt, request, "traversableForUserPrompts"))))
    {
        const body = try get(rt, request, "body");
        if (!nullish(body)) {
            const source = try get(rt, body, "source");
            if (nullish(source)) return async_return(rt, frame, response);
            try put(rt, request, "body", (try node_fetch_body.safely_extract_body(rt, state, source, false)).body);
        }
        if (try get(rt, request, "useURLCredentials") == undefined_value or is_authentication_fetch) {
            if (try is_cancelled(rt, params)) {
                return async_return(rt, frame, try make_appropriate_network_error(rt, state, params, null_value));
            }
            // Prompting for a username and password is a TODO in undici, which returns the
            // response to stop a loop of 401s.
            return async_return(rt, frame, response);
        }
        _ = try call(rt, try get(rt, try get(rt, params, "controller"), "connection"), "destroy", &.{});
        return await_value(rt, state, try http_network_or_cache_fetch(rt, state, params, true, false), http_network_or_cache_fetch_after_retry, http_fetch_failed, frame);
    }
    try http_network_or_cache_fetch_tail(rt, state, frame, response);
}

pub fn http_network_or_cache_fetch_after_retry(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    http_network_or_cache_fetch_tail(rt, state, frame, argument(call_info, 0)) catch try async_throw(rt, frame);
    return undefined_value;
}

//
// Steps 15 to 18: a 407, a 421 on a reused connection, then the response.
//
fn http_network_or_cache_fetch_tail(rt: *Runtime, state: Value, frame: Value, response: Value) Thrown!void {
    const params = try get(rt, frame, "fetchParams");
    const request = try get(rt, params, "request");
    const status = num(try get(rt, response, "status"));
    if (status == 407) {
        if (is_text(rt, try get(rt, request, "window"), "no-window")) {
            return async_return(rt, frame, try node_fetch_response.make_network_error(rt, undefined_value));
        }
        if (try is_cancelled(rt, params)) {
            return async_return(rt, frame, try make_appropriate_network_error(rt, state, params, null_value));
        }
        return async_return(rt, frame, try network_error(rt, "proxy authentication required"));
    }
    const body = try get(rt, request, "body");
    if (status == 421 and !truthy(try get(rt, frame, "isNewConnectionFetch")) and (nullish(body) or !nullish(try get(rt, body, "source")))) {
        if (try is_cancelled(rt, params)) {
            return async_return(rt, frame, try make_appropriate_network_error(rt, state, params, null_value));
        }
        _ = try call(rt, try get(rt, try get(rt, params, "controller"), "connection"), "destroy", &.{});
        return await_value(rt, state, try http_network_or_cache_fetch(rt, state, params, truthy(try get(rt, frame, "isAuthenticationFetch")), true), http_network_or_cache_fetch_after_new_connection, http_fetch_failed, frame);
    }
    // Step 17, creating an authentication entry, is a TODO in undici.
    try async_return(rt, frame, response);
}

pub fn http_network_or_cache_fetch_after_new_connection(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const frame = context_of(call_info);
    async_return(rt, frame, argument(call_info, 0)) catch try async_throw(rt, frame);
    return undefined_value;
}

//
// fetchParams.controller.connection: { abort, destroyed, destroy(err) }.
//
pub fn connection_destroy(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const connection = call_info.this;
    if (!truthy(try get(rt, connection, "destroyed"))) {
        try put(rt, connection, "destroyed", true_value);
        const abort = try get(rt, connection, "abort");
        if (!nullish(abort)) {
            var failure = argument(call_info, 0);
            if (nullish(failure)) failure = try dom_exception(rt, "The operation was aborted.", "AbortError");
            _ = try function.call(rt, abort, undefined_value, &.{failure});
        }
    }
    return undefined_value;
}

//
// httpNetworkFetch(fetchParams, includeCredentials, forceNewConnection), an async function.
// Its frame holds fetchParams, the request, timingInfo, and once the response is in, the
// response and its stream.
//
pub fn http_network_fetch(rt: *Runtime, state: Value, params: Value, include_credentials: bool, force_new_connection: bool) Thrown!Value {
    _ = include_credentials;
    _ = force_new_connection;
    const frame = try make_frame(rt);
    try put(rt, frame, "fetchParams", params);
    http_network_fetch_start(rt, state, frame) catch try async_throw(rt, frame);
    return get(rt, frame, "promise");
}

fn http_network_fetch_start(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    const params = try get(rt, frame, "fetchParams");
    const controller = try get(rt, params, "controller");
    const old_connection = try get(rt, controller, "connection");
    try assert_that(rt, state, !truthy(old_connection) or truthy(try get(rt, old_connection, "destroyed")));
    const connection = plain(rt);
    try put(rt, connection, "abort", null_value);
    try put(rt, connection, "destroyed", false_value);
    try put(rt, connection, "destroy", closure(rt, connection_destroy, "destroy", 1, state, undefined_value));
    try put(rt, controller, "connection", connection);
    const request = try get(rt, params, "request");
    try put(rt, frame, "request", request);
    try put(rt, frame, "timingInfo", try get(rt, params, "timingInfo"));
    // httpCache is null, so the cache mode becomes no-store. Obtaining a connection, for a
    // websocket or any other mode, is a TODO in undici: the dispatcher does it.
    try put(rt, request, "cache", text(rt, "no-store"));
    var request_body = null_value;
    const body = try get(rt, request, "body");
    if (nullish(body) and truthy(try get(rt, params, "processRequestEndOfBody"))) {
        try queue_microtask(rt, closure(rt, process_request_end_of_body_task, "", 0, state, params));
    } else if (!nullish(body)) {
        request_body = try make_request_body(rt, state, params, request);
    }
    const dispatched = dispatch(rt, state, frame, request_body, undefined_value) catch {
        return http_network_fetch_dispatch_failed_with(rt, state, frame, promise.take_exception(rt));
    };
    try await_value(rt, state, dispatched, http_network_fetch_dispatched, http_network_fetch_dispatch_failed, frame);
}

pub fn process_request_end_of_body_task(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return call(rt, context_of(call_info), "processRequestEndOfBody", &.{});
}

pub fn http_network_fetch_dispatch_failed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    http_network_fetch_dispatch_failed_with(rt, state, frame, argument(call_info, 0)) catch try async_throw(rt, frame);
    return undefined_value;
}

//
// The catch of the dispatch: an AbortError destroys the connection and gives the
// appropriate network error, anything else a network error of it.
//
fn http_network_fetch_dispatch_failed_with(rt: *Runtime, state: Value, frame: Value, failure: Value) Thrown!void {
    const params = try get(rt, frame, "fetchParams");
    if (is_text(rt, try get(rt, failure, "name"), "AbortError")) {
        _ = try call(rt, try get(rt, try get(rt, params, "controller"), "connection"), "destroy", &.{});
        return async_return(rt, frame, try make_appropriate_network_error(rt, state, params, failure));
    }
    try async_return(rt, frame, try node_fetch_response.make_network_error(rt, failure));
}

pub fn http_network_fetch_dispatched(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    http_network_fetch_got_response(rt, state, frame, argument(call_info, 0)) catch {
        const thrown = promise.take_exception(rt);
        http_network_fetch_dispatch_failed_with(rt, state, frame, thrown) catch try async_throw(rt, frame);
        return undefined_value;
    };
    http_network_fetch_body(rt, state, frame) catch try async_throw(rt, frame);
    return undefined_value;
}

//
// The try block's work after the dispatch: the response, with an iterator over the body.
//
fn http_network_fetch_got_response(rt: *Runtime, state: Value, frame: Value, result: Value) Thrown!void {
    _ = state;
    const params = try get(rt, frame, "fetchParams");
    const body = try get(rt, result, "body");
    const status = try get(rt, result, "status");
    const status_text = try get(rt, result, "statusText");
    const headers_list = try get(rt, result, "headersList");
    const socket = try get(rt, result, "socket");
    const init = plain(rt);
    try put(rt, init, "status", status);
    try put(rt, init, "statusText", status_text);
    try put(rt, init, "headersList", headers_list);
    if (truthy(socket)) {
        try put(rt, init, "socket", socket);
    } else {
        const iterator_method = try object.get_property(rt, try conversions.to_object(rt, body), runtime_state.well_known_symbol(rt, .async_iterator));
        const iterator = try function.call(rt, iterator_method, body, &.{});
        try put(rt, try get(rt, params, "controller"), "next", closure(rt, controller_next, "next", 0, undefined_value, iterator));
    }
    try put(rt, frame, "response", try node_fetch_response.make_response(rt, init));
}

pub fn controller_next(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return call(rt, context_of(call_info), "next", &.{});
}

//
// Steps 11 to 20: the response's body stream, whose pull resumes the fetch and whose cancel
// aborts it, and the controller's resume loop.
//
fn http_network_fetch_body(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    const params = try get(rt, frame, "fetchParams");
    const controller = try get(rt, params, "controller");
    const readable = try held(rt, state, "ReadableStream");
    const source = plain(rt);
    try put(rt, source, "start", closure(rt, body_stream_start, "start", 1, state, params));
    try put(rt, source, "pull", closure(rt, body_stream_pull, "pullAlgorithm", 0, state, params));
    try put(rt, source, "cancel", closure(rt, body_stream_cancel, "cancelAlgorithm", 1, state, params));
    try put(rt, source, "type", text(rt, "bytes"));
    const stream = try function.construct(rt, readable, &.{source}, readable);
    try put(rt, frame, "stream", stream);
    const response = try get(rt, frame, "response");
    const response_body = plain(rt);
    try put(rt, response_body, "stream", stream);
    try put(rt, response_body, "source", null_value);
    try put(rt, response_body, "length", null_value);
    try put(rt, response, "body", response_body);
    // The cache update and the Set-Cookie parsing are TODOs in undici.
    if (!truthy(try get(rt, controller, "resume"))) {
        _ = try call(rt, controller, "on", &.{ text(rt, "terminated"), closure(rt, on_aborted, "onAborted", 1, state, frame) });
    }
    try put(rt, controller, "resume", closure(rt, controller_resume, "resume", 0, state, frame));
    try async_return(rt, frame, response);
}

pub fn body_stream_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    try put(rt, try get(rt, context_of(call_info), "controller"), "controller", argument(call_info, 0));
    return undefined_value;
}

pub fn body_stream_pull(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return call(rt, try get(rt, context_of(call_info), "controller"), "resume", &.{});
}

pub fn body_stream_cancel(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const params = context_of(call_info);
    if (!try is_cancelled(rt, params)) {
        _ = try call(rt, try get(rt, params, "controller"), "abort", &.{argument(call_info, 0)});
    }
    return undefined_value;
}

//
// fetchParams.controller.resume, an async function: a loop that reads the next chunk of
// the body, enqueues it and stops when the stream needs no more.
//
pub fn controller_resume(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const network_frame = context_of(call_info);
    const frame = try make_frame(rt);
    try put(rt, frame, "network", network_frame);
    resume_step(rt, state, frame) catch try async_throw(rt, frame);
    return get(rt, frame, "promise");
}

fn resume_step(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    const network = try get(rt, frame, "network");
    const params = try get(rt, network, "fetchParams");
    const next = call(rt, try get(rt, params, "controller"), "next", &.{}) catch {
        return resume_caught(rt, state, frame, promise.take_exception(rt));
    };
    try await_value(rt, state, next, resume_read, resume_failed, frame);
}

pub fn resume_read(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    resume_got(rt, state, frame, argument(call_info, 0)) catch try async_throw(rt, frame);
    return undefined_value;
}

pub fn resume_failed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    resume_caught(rt, state, frame, argument(call_info, 0)) catch try async_throw(rt, frame);
    return undefined_value;
}

fn resume_got(rt: *Runtime, state: Value, frame: Value, result: Value) Thrown!void {
    const network = try get(rt, frame, "network");
    const params = try get(rt, network, "fetchParams");
    const done = get(rt, result, "done") catch return resume_caught(rt, state, frame, promise.take_exception(rt));
    const value = get(rt, result, "value") catch return resume_caught(rt, state, frame, promise.take_exception(rt));
    if (try is_aborted(rt, params)) return async_return(rt, frame, undefined_value);
    try resume_bytes(rt, state, frame, if (truthy(done)) undefined_value else value, false);
}

fn resume_caught(rt: *Runtime, state: Value, frame: Value, failure: Value) Thrown!void {
    const network = try get(rt, frame, "network");
    const params = try get(rt, network, "fetchParams");
    const timing_info = try get(rt, network, "timingInfo");
    if (truthy(try get(rt, try get(rt, params, "controller"), "ended")) and !truthy(try get(rt, timing_info, "encodedBodySize"))) {
        return resume_bytes(rt, state, frame, undefined_value, false);
    }
    try resume_bytes(rt, state, frame, failure, true);
}

//
// The rest of one turn of the loop, given the bytes read, or the failure.
//
fn resume_bytes(rt: *Runtime, state: Value, frame: Value, bytes: Value, is_failure: bool) Thrown!void {
    const network = try get(rt, frame, "network");
    const params = try get(rt, network, "fetchParams");
    const controller = try get(rt, params, "controller");
    const timing_info = try get(rt, network, "timingInfo");
    if (bytes == undefined_value) {
        try node_fetch_body.readable_stream_close(rt, try get(rt, controller, "controller"));
        try finalize_response(rt, state, params, try get(rt, network, "response"));
        return async_return(rt, frame, undefined_value);
    }
    var length = try optional(rt, bytes, "byteLength");
    if (nullish(length)) length = number(0);
    const decoded = try operators.add(rt, try get(rt, timing_info, "decodedBodySize"), length);
    try put(rt, timing_info, "decodedBodySize", decoded);
    if (is_failure) {
        _ = try call(rt, controller, "terminate", &.{bytes});
        return async_return(rt, frame, undefined_value);
    }
    const uint8 = try node_shared.read_global(rt, "Uint8Array");
    const buffer = try function.construct(rt, uint8, &.{bytes}, uint8);
    const stream_controller = try get(rt, controller, "controller");
    if (truthy(try get(rt, buffer, "byteLength"))) {
        _ = try call(rt, stream_controller, "enqueue", &.{buffer});
    }
    if (try is_errored(rt, state, try get(rt, network, "stream"))) {
        _ = try call(rt, controller, "terminate", &.{});
        return async_return(rt, frame, undefined_value);
    }
    const desired = try get(rt, stream_controller, "desiredSize");
    if (try u.less_or_equal(rt, desired, number(0))) {
        return async_return(rt, frame, undefined_value);
    }
    try resume_step(rt, state, frame);
}

//
// onAborted(reason): errors the body stream with the abort reason, or a TypeError, and
// destroys the connection.
//
pub fn on_aborted(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const network = context_of(call_info);
    const reason = argument(call_info, 0);
    const params = try get(rt, network, "fetchParams");
    const controller = try get(rt, params, "controller");
    const stream = try get(rt, network, "stream");
    if (try is_aborted(rt, params)) {
        try put(rt, try get(rt, network, "response"), "aborted", true_value);
        if (try is_readable(rt, state, stream)) {
            _ = try call(rt, try get(rt, controller, "controller"), "error", &.{try get(rt, controller, "serializedAbortReason")});
        }
    } else {
        if (try is_readable(rt, state, stream)) {
            const cause = if (try node_fetch_response.is_error_like(rt, reason)) reason else undefined_value;
            _ = try call(rt, try get(rt, controller, "controller"), "error", &.{try type_error(rt, "terminated", cause)});
        }
    }
    _ = try call(rt, try get(rt, controller, "connection"), "destroy", &.{});
    return undefined_value;
}

//
// requestBody: undici's async generator over the request body's stream, as an async
// iterator. Each chunk is yielded unless the fetch was cancelled, processRequestBodyChunkLength
// runs once the consumer asks for the next one, processEndOfBody once the stream ends, and
// processBodyError takes anything thrown. Its frame holds the stream's iterator, whether it
// is done, the length of the last chunk it yielded and the turn in flight, as the
// generator's queue serializes its requests.
//
fn make_request_body(rt: *Runtime, state: Value, params: Value, request: Value) Thrown!Value {
    const frame = plain(rt);
    try put(rt, frame, "fetchParams", params);
    try put(rt, frame, "request", request);
    try put(rt, frame, "iterator", undefined_value);
    try put(rt, frame, "done", false_value);
    try put(rt, frame, "pendingLength", undefined_value);
    try put(rt, frame, "inFlight", undefined_value);
    const generator = plain(rt);
    try put(rt, generator, "next", closure(rt, request_body_next, "next", 1, state, frame));
    try put(rt, generator, "return", closure(rt, request_body_return, "return", 1, state, frame));
    try put(rt, generator, "throw", closure(rt, request_body_throw, "throw", 1, state, frame));
    const self = closure(rt, return_this, "[Symbol.asyncIterator]", 0, state, undefined_value);
    object.define_property_with_attributes(rt, generator, runtime_state.well_known_symbol(rt, .async_iterator), self, @import("../property-table.zig").attribute.writable | @import("../property-table.zig").attribute.configurable);
    return generator;
}

pub fn return_this(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    _ = rt;
    return call_info.this;
}

fn iterator_result(rt: *Runtime, value: Value, done: bool) Thrown!Value {
    const result = plain(rt);
    try put(rt, result, "value", value);
    try put(rt, result, "done", boolean(done));
    return result;
}

//
// next(): one turn, after the turn in flight if there is one.
//
pub fn request_body_next(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    const in_flight = try get(rt, frame, "inFlight");
    if (promise.is_promise(in_flight) and promise.is_pending(in_flight)) {
        return call(rt, in_flight, "then", &.{closure(rt, request_body_next_again, "", 0, state, frame)});
    }
    const turn = try make_frame(rt);
    try put(rt, turn, "body", frame);
    try put(rt, frame, "inFlight", try get(rt, turn, "promise"));
    request_body_turn(rt, state, turn) catch try request_body_caught(rt, state, turn, promise.take_exception(rt));
    return get(rt, turn, "promise");
}

pub fn request_body_next_again(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    const next = closure(rt, request_body_next, "next", 1, state, frame);
    return function.call(rt, next, undefined_value, &.{});
}

fn request_body_turn(rt: *Runtime, state: Value, turn: Value) Thrown!void {
    const frame = try get(rt, turn, "body");
    if (truthy(try get(rt, frame, "done"))) return async_return(rt, turn, try iterator_result(rt, undefined_value, true));
    const params = try get(rt, frame, "fetchParams");
    const pending = try get(rt, frame, "pendingLength");
    if (pending != undefined_value) {
        try put(rt, frame, "pendingLength", undefined_value);
        _ = try optional_call(rt, params, "processRequestBodyChunkLength", &.{pending});
    }
    var iterator = try get(rt, frame, "iterator");
    if (iterator == undefined_value) {
        const stream = try get(rt, try get(rt, try get(rt, frame, "request"), "body"), "stream");
        const method = try object.get_property(rt, try conversions.to_object(rt, stream), runtime_state.well_known_symbol(rt, .async_iterator));
        iterator = try function.call(rt, method, stream, &.{});
        try put(rt, frame, "iterator", iterator);
    }
    try await_value(rt, state, try call(rt, iterator, "next", &.{}), request_body_read, request_body_failed, turn);
}

pub fn request_body_read(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const turn = context_of(call_info);
    request_body_got(rt, state, turn, argument(call_info, 0)) catch try request_body_caught(rt, state, turn, promise.take_exception(rt));
    return undefined_value;
}

pub fn request_body_failed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const turn = context_of(call_info);
    // A throw from the stream's iterator leaves the for await without closing it.
    try put(rt, try get(rt, turn, "body"), "iterator", null_value);
    try request_body_caught(rt, state, turn, argument(call_info, 0));
    return undefined_value;
}

fn request_body_got(rt: *Runtime, state: Value, turn: Value, result: Value) Thrown!void {
    const frame = try get(rt, turn, "body");
    const params = try get(rt, frame, "fetchParams");
    if (truthy(try get(rt, result, "done"))) {
        try put(rt, frame, "iterator", null_value);
        try process_end_of_body(rt, params);
        try put(rt, frame, "done", true_value);
        return async_return(rt, turn, try iterator_result(rt, undefined_value, true));
    }
    const bytes = try get(rt, result, "value");
    if (try is_cancelled(rt, params)) {
        // processBodyChunk returns, and the loop goes on to the next chunk.
        return request_body_turn(rt, state, turn);
    }
    try put(rt, frame, "pendingLength", try get(rt, bytes, "byteLength"));
    try async_return(rt, turn, try iterator_result(rt, bytes, false));
}

//
// processEndOfBody and the generator's catch, which runs processBodyError.
//
fn process_end_of_body(rt: *Runtime, params: Value) Thrown!void {
    if (try is_cancelled(rt, params)) return;
    if (truthy(try get(rt, params, "processRequestEndOfBody"))) {
        _ = try call(rt, params, "processRequestEndOfBody", &.{});
    }
}

fn process_body_error(rt: *Runtime, params: Value, failure: Value) Thrown!void {
    if (try is_cancelled(rt, params)) return;
    const controller = try get(rt, params, "controller");
    if (is_text(rt, try get(rt, failure, "name"), "AbortError")) {
        _ = try call(rt, controller, "abort", &.{});
    } else {
        _ = try call(rt, controller, "terminate", &.{failure});
    }
}

fn request_body_caught(rt: *Runtime, state: Value, turn: Value, failure: Value) Thrown!void {
    _ = state;
    const frame = try get(rt, turn, "body");
    try close_iterator(rt, frame);
    try put(rt, frame, "done", true_value);
    process_body_error(rt, try get(rt, frame, "fetchParams"), failure) catch {
        try async_throw(rt, turn);
        return;
    };
    try async_return(rt, turn, try iterator_result(rt, undefined_value, true));
}

//
// AsyncIteratorClose of the for await: the stream iterator's return, when it has one.
//
fn close_iterator(rt: *Runtime, frame: Value) Thrown!void {
    const iterator = try get(rt, frame, "iterator");
    try put(rt, frame, "iterator", null_value);
    if (!nullish(iterator)) {
        const returned = try optional_call(rt, iterator, "return", &.{});
        if (promise.is_promise(returned)) promise.untrack_rejection(rt, returned);
    }
}

//
// return(value): the generator finishes, closing the stream's iterator.
//
pub fn request_body_return(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const frame = context_of(call_info);
    try close_iterator(rt, frame);
    try put(rt, frame, "done", true_value);
    return resolved_with(rt, try iterator_result(rt, argument(call_info, 0), true));
}

//
// throw(error): thrown at the yield, inside the generator's try, so it goes to
// processBodyError and the generator finishes.
//
pub fn request_body_throw(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = context_of(call_info);
    const turn = try make_frame(rt);
    try put(rt, turn, "body", frame);
    if (truthy(try get(rt, frame, "done"))) {
        try async_reject(rt, turn, argument(call_info, 0));
    } else {
        try request_body_caught(rt, state, turn, argument(call_info, 0));
    }
    return get(rt, turn, "promise");
}

//
// dispatch({ body }): dispatchWithProtocolPreference(body, allowH2), a promise for the
// response's status, status text, header list and body, or its socket for an upgrade, from
// the dispatcher's handler.
//
fn dispatch(rt: *Runtime, state: Value, network: Value, body: Value, allow_h2: Value) Thrown!Value {
    const params = try get(rt, network, "fetchParams");
    const request = try get(rt, network, "request");
    const url = try request_current_url(rt, request);
    const agent = try get(rt, try get(rt, params, "controller"), "dispatcher");
    const path = try string.concat(rt, try conversions.to_string(rt, try get(rt, url, "pathname")), try conversions.to_string(rt, try get(rt, url, "search")));
    const href = try conversions.to_string(rt, try get(rt, url, "href"));
    const hash_length = num(try get(rt, try get(rt, url, "hash"), "length"));
    const href_length = num(try get(rt, href, "length"));
    const index = href_length - hash_length - 1;
    var trailing_question_mark = false;
    if (operators.strictly_equal(rt, try get(rt, try get(rt, url, "search"), "length"), number(0)) and index >= 0) {
        const units = string.units_of(rt, href);
        trailing_question_mark = string.unit_at(units, @intFromFloat(index)) == '?';
    }
    const resolvers = try call(rt, try node_shared.read_global(rt, "Promise"), "withResolvers", &.{});
    const options = plain(rt);
    try put(rt, options, "path", if (trailing_question_mark) try string.concat(rt, path, text(rt, "?")) else path);
    try put(rt, options, "origin", try get(rt, url, "origin"));
    try put(rt, options, "method", try get(rt, request, "method"));
    var dispatch_body = body;
    if (truthy(try get(rt, agent, "isMockActive"))) {
        const request_body = try get(rt, request, "body");
        dispatch_body = request_body;
        if (truthy(request_body)) {
            const source = try get(rt, request_body, "source");
            dispatch_body = if (truthy(source)) source else try get(rt, request_body, "stream");
        }
    }
    try put(rt, options, "body", dispatch_body);
    try put(rt, options, "__mockAgentBodyForDispatch", body);
    try put(rt, options, "headers", try node_fetch_headers.list_entries_object(rt, try get(rt, request, "headersList")));
    try put(rt, options, "maxRedirections", number(0));
    try put(rt, options, "upgrade", if (is_text(rt, try get(rt, request, "mode"), "websocket")) text(rt, "websocket") else undefined_value);
    if (allow_h2 == false_value) try put(rt, options, "allowH2", allow_h2);
    const context = plain(rt);
    try put(rt, context, "network", network);
    try put(rt, context, "resolve", try get(rt, resolvers, "resolve"));
    try put(rt, context, "reject", try get(rt, resolvers, "reject"));
    try put(rt, context, "requestBody", body);
    try put(rt, context, "allowH2", allow_h2);
    const handler = plain(rt);
    try put(rt, handler, "body", null_value);
    try put(rt, handler, "abort", null_value);
    try put(rt, handler, "onRequestStart", closure(rt, on_request_start, "onRequestStart", 1, state, context));
    try put(rt, handler, "onResponseStarted", closure(rt, on_response_started, "onResponseStarted", 0, state, context));
    try put(rt, handler, "onResponseStart", closure(rt, on_response_start, "onResponseStart", 4, state, context));
    try put(rt, handler, "onResponseData", closure(rt, on_response_data, "onResponseData", 2, state, context));
    try put(rt, handler, "onResponseEnd", closure(rt, on_response_end, "onResponseEnd", 0, state, context));
    try put(rt, handler, "onResponseError", closure(rt, on_response_error, "onResponseError", 2, state, context));
    try put(rt, handler, "onRequestUpgrade", closure(rt, on_request_upgrade, "onRequestUpgrade", 4, state, context));
    // The executor of new Promise((resolve, reject) => agent.dispatch(...)): a throw rejects.
    _ = call(rt, agent, "dispatch", &.{ options, handler }) catch {
        const thrown = promise.take_exception(rt);
        _ = try call(rt, resolvers, "reject", &.{thrown});
    };
    return get(rt, resolvers, "promise");
}

fn network_of(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return get(rt, context_of(call_info), "network");
}

//
// onRequestStart(controller): the connection timing, and the abort that the connection and
// the controller's terminated event use.
//
pub fn on_request_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const network = try network_of(rt, call_info);
    const params = try get(rt, network, "fetchParams");
    const fetch_controller = try get(rt, params, "controller");
    const connection = try get(rt, fetch_controller, "connection");
    const timing_info = try get(rt, network, "timingInfo");
    try put(rt, timing_info, "finalConnectionTimingInfo", try clamp_and_coarsen_connection_timing_info(rt, undefined_value, try get(rt, timing_info, "postRedirectStartTime")));
    const abort = closure(rt, controller_abort, "abort", 1, state, argument(call_info, 0));
    if (truthy(try get(rt, connection, "destroyed"))) {
        _ = try function.call(rt, abort, undefined_value, &.{try dom_exception(rt, "The operation was aborted.", "AbortError")});
    } else {
        _ = try call(rt, fetch_controller, "on", &.{ text(rt, "terminated"), abort });
        try put(rt, connection, "abort", abort);
        try put(rt, call_info.this, "abort", abort);
    }
    try put(rt, timing_info, "finalNetworkRequestStartTime", try coarsened_shared_current_time(rt, state));
    return undefined_value;
}

pub fn controller_abort(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return call(rt, context_of(call_info), "abort", &.{argument(call_info, 0)});
}

pub fn on_response_started(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const network = try network_of(rt, call_info);
    try put(rt, try get(rt, network, "timingInfo"), "finalNetworkResponseStartTime", try coarsened_shared_current_time(rt, state));
    return undefined_value;
}

//
// appendHeadersListFromResponseHeaders(headersList, headers, rawHeaders).
//
pub fn append_headers_list_from_response_headers(rt: *Runtime, state: Value, headers_list: Value, headers: Value, raw_headers: Value) Thrown!void {
    const array_constructor = try node_shared.read_global(rt, "Array");
    if (truthy(try call(rt, array_constructor, "isArray", &.{raw_headers}))) {
        const buffer = try held(rt, state, "Buffer");
        const length = num(try get(rt, raw_headers, "length"));
        var index: f64 = 0;
        while (index < length) : (index += 2) {
            // bufferToLowerCasedHeaderName: the well-known name the tree finds, which is the
            // name lowercased, or the latin1 text lowercased.
            const raw_name = try node_shared.array_at(rt, raw_headers, @intFromFloat(index));
            const name = try call(rt, try call(rt, raw_name, "toString", &.{text(rt, "latin1")}), "toLowerCase", &.{});
            const value = try node_shared.array_at(rt, raw_headers, @intFromFloat(index + 1));
            if (truthy(try call(rt, array_constructor, "isArray", &.{value})) and !truthy(try call(rt, buffer, "isBuffer", &.{value}))) {
                const count = try node_shared.array_length(rt, value);
                var item: u64 = 0;
                while (item < count) : (item += 1) {
                    const entry = try node_shared.array_at(rt, value, item);
                    try node_fetch_headers.list_append(rt, headers_list, name, try call(rt, entry, "toString", &.{text(rt, "latin1")}), true);
                }
            } else {
                try node_fetch_headers.list_append(rt, headers_list, name, try call(rt, value, "toString", &.{text(rt, "latin1")}), true);
            }
        }
        return;
    }
    const object_constructor = try node_shared.read_global(rt, "Object");
    const source = if (nullish(headers)) plain(rt) else headers;
    const entries = try call(rt, object_constructor, "entries", &.{source});
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const pair = try node_shared.array_at(rt, entries, index);
        const name = try node_shared.array_at(rt, pair, 0);
        const value = try node_shared.array_at(rt, pair, 1);
        if (truthy(try call(rt, array_constructor, "isArray", &.{value}))) {
            const values = try node_shared.array_length(rt, value);
            var item: u64 = 0;
            while (item < values) : (item += 1) {
                try node_fetch_headers.list_append(rt, headers_list, name, try conversions.to_string(rt, try node_shared.array_at(rt, value, item)), true);
            }
        } else {
            try node_fetch_headers.list_append(rt, headers_list, name, try conversions.to_string(rt, value), true);
        }
    }
}

//
// onResponseStart(controller, status, headers, statusText): resolves with the response,
// its body a Readable fed by onResponseData and decoded by the zlib streams its
// Content-Encoding names.
//
pub fn on_response_start(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = context_of(call_info);
    const network = try get(rt, context, "network");
    const request = try get(rt, network, "request");
    const handler = call_info.this;
    const controller = argument(call_info, 0);
    const status = argument(call_info, 1);
    const headers = argument(call_info, 2);
    const status_text = argument(call_info, 3);
    if (try u.less(rt, status, number(200))) return undefined_value;
    var raw_headers = try optional(rt, controller, "rawHeaders");
    if (nullish(raw_headers)) raw_headers = node_shared.make_array(rt);
    const headers_list = try node_fetch_headers.make_list(rt);
    try append_headers_list_from_response_headers(rt, state, headers_list, headers, raw_headers);
    const location = try node_fetch_headers.list_get(rt, headers_list, text(rt, "location"), true);
    const status_number = num(status);
    const will_follow = truthy(location) and is_text(rt, try get(rt, request, "redirect"), "follow") and node_fetch_response.is_redirect_status(status_number);
    const decoders = node_shared.make_array(rt);
    const method = try get(rt, request, "method");
    if (!is_text(rt, method, "HEAD") and !is_text(rt, method, "CONNECT") and !node_fetch_response.is_null_body_status(status_number) and !will_follow) {
        const content_encoding = try node_fetch_headers.list_get(rt, headers_list, text(rt, "content-encoding"), true);
        const codings = if (truthy(content_encoding)) try call(rt, try call(rt, content_encoding, "toLowerCase", &.{}), "split", &.{text(rt, ",")}) else node_shared.make_array(rt);
        const coding_count = try node_shared.array_length(rt, codings);
        const max_content_encodings = 5;
        if (coding_count > max_content_encodings) {
            const error_class = try node_shared.read_global(rt, "Error");
            var message = text(rt, "too many content-encodings in response: ");
            message = try string.concat(rt, message, try conversions.to_string(rt, number(@floatFromInt(coding_count))));
            message = try string.concat(rt, message, text(rt, ", maximum allowed is 5"));
            _ = try call(rt, controller, "abort", &.{try function.construct(rt, error_class, &.{message}, error_class)});
            return undefined_value;
        }
        var index = coding_count;
        while (index > 0) : (index -= 1) {
            const coding = try call(rt, try node_shared.array_at(rt, codings, index - 1), "trim", &.{});
            const decoder = try make_decoder(rt, state, coding) orelse {
                try put(rt, decoders, "length", number(0));
                break;
            };
            _ = try call(rt, decoders, "push", &.{decoder});
        }
    }
    try put(rt, handler, "nullBodyStatus", boolean(node_fetch_response.is_null_body_status(status_number)));
    const readable_class = try held(rt, state, "Readable");
    const readable_options = plain(rt);
    try put(rt, readable_options, "read", closure(rt, readable_read, "read", 0, state, controller));
    const readable = try function.construct(rt, readable_class, &.{readable_options}, readable_class);
    try put(rt, handler, "body", readable);
    const error_context = plain(rt);
    try put(rt, error_context, "handler", handler);
    try put(rt, error_context, "controller", controller);
    const on_error = closure(rt, response_body_error, "onError", 1, state, error_context);
    var body = undefined_value;
    if (try node_shared.array_length(rt, decoders) != 0) {
        const pipeline = try held(rt, state, "pipeline");
        const arguments = node_shared.make_array(rt);
        _ = try call(rt, arguments, "push", &.{readable});
        const decoder_count = try node_shared.array_length(rt, decoders);
        var index: u64 = 0;
        while (index < decoder_count) : (index += 1) {
            _ = try call(rt, arguments, "push", &.{try node_shared.array_at(rt, decoders, index)});
        }
        _ = try call(rt, arguments, "push", &.{closure(rt, pipeline_done, "", 1, state, error_context)});
        const reflect = try node_shared.read_global(rt, "Reflect");
        const piped = try call(rt, reflect, "apply", &.{ pipeline, undefined_value, arguments });
        body = try call(rt, piped, "on", &.{ text(rt, "error"), on_error });
    } else {
        body = try call(rt, readable, "on", &.{ text(rt, "error"), on_error });
    }
    const result = plain(rt);
    try put(rt, result, "status", status);
    try put(rt, result, "statusText", status_text);
    try put(rt, result, "headersList", headers_list);
    try put(rt, result, "body", body);
    _ = try function.call(rt, try get(rt, context, "resolve"), undefined_value, &.{result});
    return undefined_value;
}

//
// The zlib stream for a coding, or null for one undici does not decode.
//
fn make_decoder(rt: *Runtime, state: Value, coding: Value) Thrown!?Value {
    const zlib = try held(rt, state, "zlib");
    const constants = try get(rt, zlib, "constants");
    const options = plain(rt);
    if (is_text(rt, coding, "x-gzip") or is_text(rt, coding, "gzip")) {
        try put(rt, options, "flush", try get(rt, constants, "Z_SYNC_FLUSH"));
        try put(rt, options, "finishFlush", try get(rt, constants, "Z_SYNC_FLUSH"));
        return try call(rt, zlib, "createGunzip", &.{options});
    } else if (is_text(rt, coding, "deflate")) {
        try put(rt, options, "flush", try get(rt, constants, "Z_SYNC_FLUSH"));
        try put(rt, options, "finishFlush", try get(rt, constants, "Z_SYNC_FLUSH"));
        return try create_inflate(rt, state, options);
    } else if (is_text(rt, coding, "br")) {
        try put(rt, options, "flush", try get(rt, constants, "BROTLI_OPERATION_FLUSH"));
        try put(rt, options, "finishFlush", try get(rt, constants, "BROTLI_OPERATION_FLUSH"));
        return try call(rt, zlib, "createBrotliDecompress", &.{options});
    } else if (is_text(rt, coding, "zstd")) {
        try put(rt, options, "flush", try get(rt, constants, "ZSTD_e_continue"));
        try put(rt, options, "finishFlush", try get(rt, constants, "ZSTD_e_end"));
        const params = plain(rt);
        const key = try conversions.to_property_key(rt, try get(rt, constants, "ZSTD_d_windowLogMax"));
        try object.set_property(rt, params, key, number(23));
        try put(rt, options, "params", params);
        return try call(rt, zlib, "createZstdDecompress", &.{options});
    }
    return null;
}

pub fn readable_read(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return call(rt, context_of(call_info), "resume", &.{});
}

pub fn response_body_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = context_of(call_info);
    return call(rt, try get(rt, context, "handler"), "onResponseError", &.{ try get(rt, context, "controller"), argument(call_info, 0) });
}

pub fn pipeline_done(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const failure = argument(call_info, 0);
    if (truthy(failure)) {
        const context = context_of(call_info);
        _ = try call(rt, try get(rt, context, "handler"), "onResponseError", &.{ try get(rt, context, "controller"), failure });
    }
    return undefined_value;
}

//
// onResponseData(controller, chunk).
//
pub fn on_response_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const network = try network_of(rt, call_info);
    const handler = call_info.this;
    const controller = argument(call_info, 0);
    const chunk = argument(call_info, 1);
    if (truthy(try get(rt, handler, "nullBodyStatus"))) {
        const informational = try held(rt, state, "InformationalError");
        _ = try call(rt, controller, "abort", &.{try function.construct(rt, informational, &.{text(rt, "response with null body status has content")}, informational)});
        return undefined_value;
    }
    const params = try get(rt, network, "fetchParams");
    if (truthy(try get(rt, try get(rt, params, "controller"), "dump"))) return undefined_value;
    const timing_info = try get(rt, network, "timingInfo");
    try put(rt, timing_info, "encodedBodySize", try operators.add(rt, try get(rt, timing_info, "encodedBodySize"), try get(rt, chunk, "byteLength")));
    if (try call(rt, try get(rt, handler, "body"), "push", &.{chunk}) == false_value) {
        _ = try call(rt, controller, "pause", &.{});
    }
    return undefined_value;
}

//
// onResponseEnd().
//
pub fn on_response_end(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const network = try network_of(rt, call_info);
    const handler = call_info.this;
    const fetch_controller = try get(rt, try get(rt, network, "fetchParams"), "controller");
    const abort = try get(rt, handler, "abort");
    if (truthy(abort)) _ = try call(rt, fetch_controller, "off", &.{ text(rt, "terminated"), abort });
    try put(rt, fetch_controller, "ended", true_value);
    const body = try get(rt, handler, "body");
    if (!nullish(body)) _ = try call(rt, body, "push", &.{null_value});
    return undefined_value;
}

//
// onResponseError(controller, error).
//
pub fn on_response_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = context_of(call_info);
    const network = try get(rt, context, "network");
    const request = try get(rt, network, "request");
    const handler = call_info.this;
    const controller = argument(call_info, 0);
    const failure = argument(call_info, 1);
    const fetch_controller = try get(rt, try get(rt, network, "fetchParams"), "controller");
    const abort = try get(rt, handler, "abort");
    if (truthy(abort)) _ = try call(rt, fetch_controller, "off", &.{ text(rt, "terminated"), abort });
    const body = try get(rt, handler, "body");
    if (truthy(try get(rt, handler, "nullBodyStatus"))) {
        if (!nullish(body)) _ = try call(rt, body, "destroy", &.{});
        return undefined_value;
    }
    if (is_text(rt, try get(rt, request, "mode"), "websocket") and try get(rt, context, "allowH2") != false_value and
        is_text(rt, try optional(rt, failure, "code"), "UND_ERR_INFO") and
        is_text(rt, try optional(rt, failure, "message"), "HTTP/2: Extended CONNECT protocol not supported by server"))
    {
        const retried = try dispatch(rt, state, network, try get(rt, context, "requestBody"), false_value);
        _ = try function.call(rt, try get(rt, context, "resolve"), undefined_value, &.{retried});
        return undefined_value;
    }
    if (!nullish(body)) _ = try call(rt, body, "destroy", &.{failure});
    if (!truthy(try optional(rt, controller, "aborted"))) {
        _ = try call(rt, fetch_controller, "terminate", &.{failure});
    }
    _ = try function.call(rt, try get(rt, context, "reject"), undefined_value, &.{failure});
    return undefined_value;
}

//
// onRequestUpgrade(controller, status, headers, socket): a 101, or a 200 over an HTTP/2
// session, resolves with the socket.
//
pub fn on_request_upgrade(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = context_of(call_info);
    const controller = argument(call_info, 0);
    const status = argument(call_info, 1);
    const headers = argument(call_info, 2);
    const socket = argument(call_info, 3);
    const session = try get(rt, socket, "session");
    const status_number = num(status);
    if ((!nullish(session) and status_number != 200) or (nullish(session) and status_number != 101)) {
        if (!nullish(session)) {
            const socket_error = try held(rt, state, "SocketError");
            _ = try call(rt, controller, "abort", &.{try function.construct(rt, socket_error, &.{ text(rt, "bad upgrade"), null_value }, socket_error)});
        }
        return false_value;
    }
    var raw_headers = try optional(rt, controller, "rawHeaders");
    if (nullish(raw_headers)) raw_headers = node_shared.make_array(rt);
    const headers_list = try node_fetch_headers.make_list(rt);
    try append_headers_list_from_response_headers(rt, state, headers_list, headers, raw_headers);
    const result = plain(rt);
    try put(rt, result, "status", status);
    const status_codes = try held(rt, state, "STATUS_CODES");
    try put(rt, result, "statusText", try object.get_property(rt, status_codes, try conversions.to_property_key(rt, status)));
    try put(rt, result, "headersList", headers_list);
    try put(rt, result, "socket", socket);
    _ = try function.call(rt, try get(rt, context, "resolve"), undefined_value, &.{result});
    return true_value;
}

//
// util.js's InflateStream, a Transform that pipes through zlib.createInflate() when the
// low four bits of the first byte are 8, a zlib stream, and zlib.createInflateRaw()
// otherwise. Its #zlibOptions is kept in a WeakMap.
//
pub fn create_inflate_class(rt: *Runtime, state: Value) Thrown!void {
    const transform = try held(rt, state, "Transform");
    const prototype = object.create_object(rt, try get(rt, transform, "prototype"));
    const class = node_shared.create_class(rt, construct_inflate, "InflateStream", 1, prototype, transform, state);
    node_shared.define_kept_method(rt, prototype, "_transform", inflate_transform, 3, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "_final", inflate_final, 1, state, false, @src());
    node_shared.state_set(rt, state, "InflateStream", class);
    node_shared.state_set(rt, state, "inflateOptions", try node_shared.make_weak_map(rt));
}

pub fn construct_inflate(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "InflateStream");
    const transform = try held(rt, state, "Transform");
    const instance = try function.construct(rt, transform, &.{}, call_info.new_target);
    _ = try node_shared.call_weak_map(rt, try held(rt, state, "inflateOptions"), "set", &.{ instance, argument(call_info, 0) });
    return instance;
}

pub fn create_inflate(rt: *Runtime, state: Value, options: Value) Thrown!Value {
    const class = try held(rt, state, "InflateStream");
    return function.construct(rt, class, &.{options}, class);
}

pub fn inflate_transform(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const stream = call_info.this;
    const chunk = argument(call_info, 0);
    const encoding = argument(call_info, 1);
    const callback = argument(call_info, 2);
    if (!truthy(try get(rt, stream, "_inflateStream"))) {
        if (operators.strictly_equal(rt, try get(rt, chunk, "length"), number(0))) {
            _ = try function.call(rt, callback, undefined_value, &.{});
            return undefined_value;
        }
        const zlib = try held(rt, state, "zlib");
        const options = try node_shared.call_weak_map(rt, try held(rt, state, "inflateOptions"), "get", &.{stream});
        const first = num(try get(rt, chunk, "0"));
        const is_zlib = (@as(u32, @intFromFloat(first)) & 0x0f) == 0x08;
        const inflate = try call(rt, zlib, if (is_zlib) "createInflate" else "createInflateRaw", &.{options});
        try put(rt, stream, "_inflateStream", inflate);
        const push = try get(rt, stream, "push");
        _ = try call(rt, inflate, "on", &.{ text(rt, "data"), try call(rt, push, "bind", &.{stream}) });
        _ = try call(rt, inflate, "on", &.{ text(rt, "end"), closure(rt, inflate_ended, "", 0, state, stream) });
        _ = try call(rt, inflate, "on", &.{ text(rt, "error"), closure(rt, inflate_failed, "", 1, state, stream) });
    }
    _ = try call(rt, try get(rt, stream, "_inflateStream"), "write", &.{ chunk, encoding, callback });
    return undefined_value;
}

pub fn inflate_ended(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return call(rt, context_of(call_info), "push", &.{null_value});
}

pub fn inflate_failed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    return call(rt, context_of(call_info), "destroy", &.{argument(call_info, 0)});
}

pub fn inflate_final(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const stream = call_info.this;
    const inflate = try get(rt, stream, "_inflateStream");
    if (truthy(inflate)) {
        _ = try call(rt, inflate, "end", &.{});
        try put(rt, stream, "_inflateStream", null_value);
    }
    _ = try function.call(rt, argument(call_info, 0), undefined_value, &.{});
    return undefined_value;
}

test {
    _ = @import("node-fetch-index.test.zig");
}
