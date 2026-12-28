//
// undici's lib/web/fetch/request.js, as node v26.15.0 bundles it (undici 8.14.1): the
// Request class, the inner requests fetch makes (makeRequest, cloneRequest,
// fromInnerRequest) and the signal that follows another (createDependentSignal). A Request
// keeps undici's private fields, #state, #signal, #dispatcher and #headers, in a record of
// a WeakMap only this file reaches, which is also what webidl.is.Request asks: a value is a
// Request when the WeakMap holds a record for it. An inner request is a plain object with
// undici's fields. docs/fetch.md explains the design.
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

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const MessageText = errors.MessageText;
const argument = define.argument;
const attribute = @import("../property-table.zig").attribute;
const closure = node_fetch_body.closure;
const held = node_fetch_body.held;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// The allowed values of lib/web/fetch/constants.js: referrerPolicy (the empty string and
// the policy tokens), requestMode, requestCredentials, requestCache, requestRedirect and
// requestDuplex, and RequestInit's priority.
//
pub const referrer_policy = [_][]const u8{ "", "no-referrer", "no-referrer-when-downgrade", "same-origin", "origin", "strict-origin", "origin-when-cross-origin", "strict-origin-when-cross-origin", "unsafe-url" };
pub const request_mode = [_][]const u8{ "navigate", "same-origin", "no-cors", "cors" };
pub const request_credentials = [_][]const u8{ "omit", "same-origin", "include" };
pub const request_cache = [_][]const u8{ "default", "no-store", "reload", "no-cache", "force-cache", "only-if-cached" };
pub const request_redirect = [_][]const u8{ "follow", "manual", "error" };
pub const request_duplex = [_][]const u8{"half"};
pub const request_priority = [_][]const u8{ "high", "low", "auto" };

//
// forbiddenMethods and corsSafeListedMethods of constants.js.
//
pub const forbidden_methods = [_][]const u8{ "CONNECT", "TRACE", "TRACK" };
pub const cors_safe_listed_methods = [_][]const u8{ "GET", "HEAD", "POST" };

//
// core/util.js's normalizedMethodRecordsBase, and normalizedMethodRecords, which adds
// patch and PATCH: each key with the method it normalizes to.
//
const MethodRecord = struct { key: []const u8, method: []const u8 };
pub const normalized_method_records_base = [_]MethodRecord{
    .{ .key = "delete", .method = "DELETE" }, .{ .key = "DELETE", .method = "DELETE" },
    .{ .key = "get", .method = "GET" },       .{ .key = "GET", .method = "GET" },
    .{ .key = "head", .method = "HEAD" },     .{ .key = "HEAD", .method = "HEAD" },
    .{ .key = "options", .method = "OPTIONS" }, .{ .key = "OPTIONS", .method = "OPTIONS" },
    .{ .key = "post", .method = "POST" },     .{ .key = "POST", .method = "POST" },
    .{ .key = "put", .method = "PUT" },       .{ .key = "PUT", .method = "PUT" },
    .{ .key = "query", .method = "QUERY" },   .{ .key = "QUERY", .method = "QUERY" },
};
pub const normalized_method_records = normalized_method_records_base ++ [_]MethodRecord{
    .{ .key = "patch", .method = "patch" }, .{ .key = "PATCH", .method = "PATCH" },
};

//
// Looks a method up in one of the records, as the null-prototype objects are indexed.
//
pub fn lookup_method(rt: *Runtime, records: []const MethodRecord, method: Value) ?[]const u8 {
    for (records) |record| {
        if (string.equals_latin1(rt, method, record.key)) return record.method;
    }
    return null;
}

pub fn in_list(rt: *Runtime, list: []const []const u8, value: Value) bool {
    for (list) |item| {
        if (string.equals_latin1(rt, value, item)) return true;
    }
    return false;
}

//
// Throws new TypeError(message, { cause }) with the intrinsic TypeError, the cause left out
// when there is none.
//
pub fn throw_type_error_value(rt: *Runtime, message: Value, cause: ?Value) Thrown {
    const constructor = runtime_state.intrinsic(rt, .type_error_constructor);
    var made: Value = undefined;
    if (cause) |given| {
        const options = object.create_plain_object(rt);
        try node_shared.set_property(rt, options, "cause", given);
        made = try function.construct(rt, constructor, &.{ message, options }, constructor);
    } else {
        made = try function.construct(rt, constructor, &.{message}, constructor);
    }
    return runtime_state.throw_value(rt, made);
}

//
// The message text and a value joined, as a template literal joins them.
//
pub fn join(rt: *Runtime, before: []const u8, value: Value, after: []const u8) Thrown!Value {
    var text = try string.concat(rt, node_shared.text_value(rt, before), try conversions.to_string(rt, value));
    text = try string.concat(rt, text, node_shared.text_value(rt, after));
    return text;
}

//
// Defines the Request class and stores it, with getRequestState for the body mixin, the
// WeakMaps and FinalizationRegistry createDependentSignal uses, abortSignalFollowers, and
// environmentSettingsObject.settingsObject.
//
pub fn create_request_class(rt: *Runtime, state: Value) Thrown!Value {
    node_shared.state_set(rt, state, "requests", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "requestSignals", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "signalFollowers", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "patchMethodWarning", false_value);
    const registry_class = try node_shared.read_global(rt, "FinalizationRegistry");
    const registry = try function.construct(rt, registry_class, &.{closure(rt, finalize_request, "", 1, state, undefined_value)}, registry_class);
    node_shared.state_set(rt, state, "requestFinalizer", registry);
    node_shared.state_set(rt, state, "abortSignalFollowers", node_shared.make_plain_function(rt, abort_signal_followers, "abortSignalFollowers", 0, state));
    node_shared.state_set(rt, state, "settingsObject", try make_settings_object(rt, state));
    const prototype = object.create_plain_object(rt);
    const class = node_shared.create_class(rt, construct_request, "Request", 1, prototype, 0, state);
    node_shared.state_set(rt, state, "Request", class);
    node_shared.define_accessor_on(rt, prototype, "method", get_method, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "url", get_url, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "headers", get_headers, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "destination", get_destination, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "referrer", get_referrer, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "referrerPolicy", get_referrer_policy, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "mode", get_mode, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "credentials", get_credentials, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "cache", get_cache, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "redirect", get_redirect, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "integrity", get_integrity, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "keepalive", get_keepalive, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "isReloadNavigation", get_is_reload_navigation, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "isHistoryNavigation", get_is_history_navigation, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "signal", get_signal, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "body", get_body, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "bodyUsed", get_body_used, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "duplex", get_duplex, null, state, true);
    node_shared.define_kept_method(rt, prototype, "clone", request_clone, 0, state, true, @src());
    const custom_key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "nodejs.util.inspect.custom"));
    const custom = define.create_function(rt, request_inspect, define.symbol_function_name(rt, custom_key, ""), 2);
    define.slots_of(custom)[0] = state;
    object.define_property_with_attributes(rt, prototype, custom_key, custom, attribute.writable | attribute.configurable);
    node_shared.state_set(rt, state, "getRequestState", node_shared.make_plain_function(rt, get_request_state_body, "getRequestState", 1, state));
    node_fetch_body.mixin_body(rt, state, prototype, .request);
    // Object.defineProperties(Request.prototype, { ..., attribute: kEnumerableProperty, ... })
    // names `attribute`, which Request.prototype does not have, so it defines it as a data
    // property, undefined, enumerable, neither writable nor configurable, as node's has it.
    node_shared.define_data(rt, prototype, "attribute", undefined_value, attribute.enumerable);
    define.define_string_tag(rt, prototype, "Request");
    return class;
}

//
// environmentSettingsObject.settingsObject of lib/web/fetch/util.js: baseUrl reads
// globalThis[Symbol.for('undici.globalOrigin.1')], origin is baseUrl?.origin, and
// policyContainer is makePolicyContainer().
//
pub fn make_settings_object(rt: *Runtime, state: Value) Thrown!Value {
    const settings = object.create_plain_object(rt);
    node_shared.define_accessor_on(rt, settings, "baseUrl", settings_base_url, null, state, false);
    node_shared.define_accessor_on(rt, settings, "origin", settings_origin, null, state, false);
    const policy_container = object.create_plain_object(rt);
    try node_shared.set_property(rt, policy_container, "referrerPolicy", node_shared.text_value(rt, "strict-origin-when-cross-origin"));
    try node_shared.set_property(rt, settings, "policyContainer", policy_container);
    return settings;
}

//
// getGlobalOrigin of lib/web/fetch/global.js.
//
pub fn get_global_origin(rt: *Runtime) Thrown!Value {
    const key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "undici.globalOrigin.1"));
    return object.get_property(rt, runtime_state.intrinsic(rt, .global_object), key);
}

pub fn settings_base_url(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return get_global_origin(rt);
}

pub fn settings_origin(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const base = try node_shared.property(rt, call.this, "baseUrl");
    if (base == undefined_value or base == null_value) return undefined_value;
    return node_shared.property(rt, base, "origin");
}

//
// A property read of a value that may be a primitive, as `value.name` reads it, throwing
// for null and undefined.
//
pub fn read(rt: *Runtime, value: Value, name: []const u8) Thrown!Value {
    const target = if (value_module.is_object(value)) value else try conversions.to_object(rt, value);
    return node_shared.property(rt, target, name);
}

//
// sameOrigin(A, B) of lib/web/fetch/util.js.
//
pub fn same_origin(rt: *Runtime, a: Value, b: Value) Thrown!bool {
    const a_origin = try read(rt, a, "origin");
    if (operators.strictly_equal(rt, a_origin, try read(rt, b, "origin")) and value_module.is_string(a_origin) and string.equals_latin1(rt, a_origin, "null")) {
        return true;
    }
    if (operators.strictly_equal(rt, try read(rt, a, "protocol"), try read(rt, b, "protocol")) and
        operators.strictly_equal(rt, try read(rt, a, "hostname"), try read(rt, b, "hostname")) and
        operators.strictly_equal(rt, try read(rt, a, "port"), try read(rt, b, "port")))
    {
        return true;
    }
    return false;
}

//
// The record of a Request, { state, signal, dispatcher, headers }, or undefined.
//
pub fn record_of(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    if (!value_module.is_object(target)) return undefined_value;
    return node_shared.call_weak_map(rt, try held(rt, state, "requests"), "get", &.{target});
}

//
// webidl.is.Request: an object with undici's #state field.
//
pub fn is_request(rt: *Runtime, state: Value, target: Value) Thrown!bool {
    return value_module.is_object(try record_of(rt, state, target));
}

//
// webidl.brandCheck(this, webidl.is.Request), returning the record.
//
pub fn brand_check(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    const record = try record_of(rt, state, target);
    if (!value_module.is_object(record)) return webidl.throw_illegal_invocation(rt);
    return record;
}

//
// getRequestState: the inner request, or undefined for a value that is not a Request.
//
pub fn get_request_state(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    const record = try record_of(rt, state, target);
    if (!value_module.is_object(record)) return undefined_value;
    return node_shared.property(rt, record, "state");
}

pub fn get_request_state_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_request_state(rt, node_shared.state_of(call), argument(call, 0));
}

//
// getRequestDispatcher: the Request's #dispatcher.
//
pub fn get_request_dispatcher(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    return node_shared.property(rt, try brand_check(rt, state, target), "dispatcher");
}

//
// The inner request of a Request, brand checked.
//
fn inner_of(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    return node_shared.property(rt, try brand_check(rt, state, target), "state");
}

//
// new Request(kConstruct): an instance with undici's private fields, all undefined, as
// fromInnerRequest makes one before it sets them.
//
pub fn construct_internal(rt: *Runtime, state: Value, prototype: Value) Thrown!Value {
    const instance = object.create_object(rt, prototype);
    const record = object.create_plain_object(rt);
    try node_shared.set_property(rt, record, "signal", undefined_value);
    try node_shared.set_property(rt, record, "dispatcher", undefined_value);
    try node_shared.set_property(rt, record, "headers", undefined_value);
    try node_shared.set_property(rt, record, "state", undefined_value);
    _ = try node_shared.call_weak_map(rt, try held(rt, state, "requests"), "set", &.{ instance, record });
    try node_fetch_headers.mark_uncloneable(rt, instance);
    return instance;
}

//
// `value instanceof Name` for a global class.
//
pub fn instance_of_global(rt: *Runtime, value: Value, name: []const u8) Thrown!bool {
    return operators.instance_of(rt, value, try node_shared.read_global(rt, name));
}

//
// removeSignalFollower(signal, reference).
//
pub fn remove_signal_follower(rt: *Runtime, state: Value, signal: Value, reference: Value) Thrown!void {
    const followers_map = try held(rt, state, "signalFollowers");
    const followers = try node_shared.call_weak_map(rt, followers_map, "get", &.{signal});
    if (try instance_of_global(rt, followers, "Set")) {
        _ = try node_shared.call_method(rt, followers, "delete", &.{reference});
        const size = try node_shared.property(rt, followers, "size");
        if (!operators.strictly_equal(rt, size, value_module.from_number(0))) return;
    }
    _ = try node_shared.call_method(rt, signal, "removeEventListener", &.{ node_shared.text_value(rt, "abort"), try held(rt, state, "abortSignalFollowers") });
    _ = try node_shared.call_weak_map(rt, followers_map, "delete", &.{signal});
}

//
// requestFinalizer's cleanup: ({ signal, reference }) => removeSignalFollower(signal,
// reference).
//
pub fn finalize_request(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    try remove_signal_follower(rt, state, try node_shared.property(rt, given, "signal"), try node_shared.property(rt, given, "reference"));
    return undefined_value;
}

//
// abortSignalFollower(reference, reason).
//
pub fn abort_signal_follower(rt: *Runtime, state: Value, reference: Value, reason: Value) Thrown!void {
    _ = try node_shared.call_method(rt, try held(rt, state, "requestFinalizer"), "unregister", &.{reference});
    const controller = try node_shared.call_method(rt, reference, "deref", &.{});
    if (controller != undefined_value) {
        _ = try node_shared.call_weak_map(rt, try held(rt, state, "requestSignals"), "delete", &.{try node_shared.property(rt, controller, "signal")});
        _ = try node_shared.call_method(rt, controller, "abort", &.{reason});
    }
}

//
// abortSignalFollowers, with the signal as this.
//
pub fn abort_signal_followers(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const signal = call.this;
    _ = try node_shared.call_method(rt, signal, "removeEventListener", &.{ node_shared.text_value(rt, "abort"), try held(rt, state, "abortSignalFollowers") });
    const followers_map = try held(rt, state, "signalFollowers");
    const followers = try node_shared.call_weak_map(rt, followers_map, "get", &.{signal});
    if (try instance_of_global(rt, followers, "Set")) {
        const array_constructor = try node_shared.read_global(rt, "Array");
        const references = try node_shared.call_method(rt, array_constructor, "from", &.{followers});
        const count = try node_shared.array_length(rt, references);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            try abort_signal_follower(rt, state, try node_shared.array_at(rt, references, index), try node_shared.property(rt, signal, "reason"));
        }
        _ = try node_shared.call_method(rt, followers, "clear", &.{});
    } else {
        try abort_signal_follower(rt, state, followers, try node_shared.property(rt, signal, "reason"));
    }
    _ = try node_shared.call_weak_map(rt, followers_map, "delete", &.{signal});
    return undefined_value;
}

//
// createDependentSignal(signal): a new controller's signal that aborts when the given one
// does, the controller kept alive by its signal through requestSignals.
//
pub fn create_dependent_signal(rt: *Runtime, state: Value, signal: Value) Thrown!Value {
    const controller_class = try node_shared.read_global(rt, "AbortController");
    const controller = try function.construct(rt, controller_class, &.{}, controller_class);
    if (signal == null_value or signal == undefined_value) return node_shared.property(rt, controller, "signal");
    if (conversions.to_boolean(try node_shared.property(rt, signal, "aborted"))) {
        _ = try node_shared.call_method(rt, controller, "abort", &.{try node_shared.property(rt, signal, "reason")});
        return node_shared.property(rt, controller, "signal");
    }
    const weak_class = try node_shared.read_global(rt, "WeakRef");
    const reference = try function.construct(rt, weak_class, &.{controller}, weak_class);
    const followers_map = try held(rt, state, "signalFollowers");
    const followers = try node_shared.call_weak_map(rt, followers_map, "get", &.{signal});
    if (followers == undefined_value) {
        try add_abort_listener(rt, state, signal, try held(rt, state, "abortSignalFollowers"));
        _ = try node_shared.call_weak_map(rt, followers_map, "set", &.{ signal, reference });
    } else if (try instance_of_global(rt, followers, "WeakRef")) {
        const set_class = try node_shared.read_global(rt, "Set");
        const controllers = try function.construct(rt, set_class, &.{}, set_class);
        _ = try node_shared.call_method(rt, controllers, "add", &.{followers});
        _ = try node_shared.call_method(rt, controllers, "add", &.{reference});
        _ = try node_shared.call_weak_map(rt, followers_map, "set", &.{ signal, controllers });
    } else {
        _ = try node_shared.call_method(rt, followers, "add", &.{reference});
    }
    const held_value = object.create_plain_object(rt);
    try node_shared.set_property(rt, held_value, "signal", signal);
    try node_shared.set_property(rt, held_value, "reference", reference);
    _ = try node_shared.call_method(rt, try held(rt, state, "requestFinalizer"), "register", &.{ controller, held_value, reference });
    const signal_state = object.create_plain_object(rt);
    try node_shared.set_property(rt, signal_state, "controller", controller);
    try node_shared.set_property(rt, signal_state, "source", signal);
    try node_shared.set_property(rt, signal_state, "reference", reference);
    const new_signal = try node_shared.property(rt, controller, "signal");
    _ = try node_shared.call_weak_map(rt, try held(rt, state, "requestSignals"), "set", &.{ new_signal, signal_state });
    return new_signal;
}

//
// core/util.js's addAbortListener: a signal with `aborted` goes to node:events'
// addAbortListener, whose disposer undici reads; one without to addEventListener with
// once, or to once.
//
pub fn add_abort_listener(rt: *Runtime, state: Value, signal: Value, listener: Value) Thrown!void {
    if (!conversions.to_boolean(signal) or try object.has_property(rt, signal, define.key_of(rt, "aborted"))) {
        const native = try held(rt, state, "addAbortListener");
        const disposable = try function.call(rt, native, undefined_value, &.{ signal, listener });
        _ = try object.get_property(rt, try conversions.to_object(rt, disposable), runtime_state.well_known_symbol(rt, .dispose));
        return;
    }
    const add = try node_shared.property(rt, signal, "addEventListener");
    if (node_shared.is_function_value(rt, add)) {
        const options = object.create_plain_object(rt);
        try node_shared.set_property(rt, options, "once", true_value);
        _ = try function.call(rt, add, signal, &.{ node_shared.text_value(rt, "abort"), listener, options });
        return;
    }
    _ = try node_shared.call_method(rt, signal, "once", &.{ node_shared.text_value(rt, "abort"), listener });
}

//
// removeRequestAbortListener(request): stops the request's signal following the signal
// given to its constructor, if any.
//
pub fn remove_request_abort_listener(rt: *Runtime, state: Value, request: Value) Thrown!void {
    const record = try brand_check(rt, state, request);
    const signal = try node_shared.property(rt, record, "signal");
    const signals = try held(rt, state, "requestSignals");
    const signal_state = try node_shared.call_weak_map(rt, signals, "get", &.{signal});
    if (signal_state != undefined_value) {
        _ = try node_shared.call_weak_map(rt, signals, "delete", &.{signal});
        const reference = try node_shared.property(rt, signal_state, "reference");
        _ = try node_shared.call_method(rt, try held(rt, state, "requestFinalizer"), "unregister", &.{reference});
        try remove_signal_follower(rt, state, try node_shared.property(rt, signal_state, "source"), reference);
    }
}

//
// `init.name ?? fallback` for makeRequest.
//
fn or_default(rt: *Runtime, init: Value, name: []const u8, fallback: Value) Thrown!Value {
    const given = try node_shared.property(rt, init, name);
    if (given == undefined_value or given == null_value) return fallback;
    return given;
}

//
// makeRequest(init): undici's fields, each init's own or its default, in undici's order,
// with a copy of init's header list.
//
pub fn make_request(rt: *Runtime, init: Value) Thrown!Value {
    const request = object.create_plain_object(rt);
    const text = node_shared.text_value;
    const Default = struct { name: []const u8, value: Value };
    const defaults = [_]Default{
        .{ .name = "method", .value = text(rt, "GET") },
        .{ .name = "localURLsOnly", .value = false_value },
        .{ .name = "unsafeRequest", .value = false_value },
        .{ .name = "body", .value = null_value },
        .{ .name = "client", .value = null_value },
        .{ .name = "reservedClient", .value = null_value },
        .{ .name = "replacesClientId", .value = text(rt, "") },
        .{ .name = "window", .value = text(rt, "client") },
        .{ .name = "keepalive", .value = false_value },
        .{ .name = "serviceWorkers", .value = text(rt, "all") },
        .{ .name = "initiator", .value = text(rt, "") },
        .{ .name = "destination", .value = text(rt, "") },
        .{ .name = "priority", .value = text(rt, "auto") },
        .{ .name = "origin", .value = text(rt, "client") },
        .{ .name = "policyContainer", .value = text(rt, "client") },
        .{ .name = "referrer", .value = text(rt, "client") },
        .{ .name = "referrerPolicy", .value = text(rt, "") },
        .{ .name = "mode", .value = text(rt, "no-cors") },
        .{ .name = "useCORSPreflightFlag", .value = false_value },
        .{ .name = "credentials", .value = text(rt, "same-origin") },
        .{ .name = "useCredentials", .value = false_value },
        .{ .name = "cache", .value = text(rt, "default") },
        .{ .name = "redirect", .value = text(rt, "follow") },
        .{ .name = "integrity", .value = text(rt, "") },
        .{ .name = "cryptoGraphicsNonceMetadata", .value = text(rt, "") },
        .{ .name = "parserMetadata", .value = text(rt, "") },
        .{ .name = "reloadNavigation", .value = false_value },
        .{ .name = "historyNavigation", .value = false_value },
        .{ .name = "userActivation", .value = false_value },
        .{ .name = "taintedOrigin", .value = false_value },
        .{ .name = "redirectCount", .value = value_module.from_number(0) },
        .{ .name = "responseTainting", .value = text(rt, "basic") },
        .{ .name = "preventNoCacheCacheControlHeaderModification", .value = false_value },
        .{ .name = "done", .value = false_value },
        .{ .name = "timingAllowFailed", .value = false_value },
        .{ .name = "useURLCredentials", .value = undefined_value },
        .{ .name = "traversableForUserPrompts", .value = text(rt, "client") },
    };
    for (defaults) |item| {
        try node_shared.set_property(rt, request, item.name, try or_default(rt, init, item.name, item.value));
    }
    const url_list = try node_shared.property(rt, init, "urlList");
    try node_shared.set_property(rt, request, "urlList", url_list);
    try node_shared.set_property(rt, request, "url", try node_shared.property(rt, try conversions.to_object(rt, url_list), "0"));
    const list = try node_shared.property(rt, init, "headersList");
    try node_shared.set_property(rt, request, "headersList", if (conversions.to_boolean(list)) try node_fetch_headers.copy_list(rt, list) else try node_fetch_headers.make_list(rt));
    return request;
}

//
// cloneRequest(request): a copy of the request with a clone of its body.
//
pub fn clone_request(rt: *Runtime, state: Value, request: Value) Thrown!Value {
    const spread = object.create_plain_object(rt);
    const object_constructor = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(rt, object_constructor, "assign", &.{ spread, request });
    try node_shared.set_property(rt, spread, "body", null_value);
    const new_request = try make_request(rt, spread);
    const body = try node_shared.property(rt, request, "body");
    if (body != null_value and body != undefined_value) {
        try node_shared.set_property(rt, new_request, "body", try node_fetch_body.clone_body(rt, state, body));
    }
    return new_request;
}

//
// fromInnerRequest(innerRequest, dispatcher, signal, guard).
//
pub fn from_inner_request(rt: *Runtime, state: Value, inner: Value, dispatcher: Value, signal: Value, guard: Value) Thrown!Value {
    const class = try held(rt, state, "Request");
    const request = try construct_internal(rt, state, try node_shared.property(rt, class, "prototype"));
    const record = try record_of(rt, state, request);
    try node_shared.set_property(rt, record, "state", inner);
    try node_shared.set_property(rt, record, "dispatcher", dispatcher);
    try node_shared.set_property(rt, record, "signal", signal);
    const headers = try node_fetch_headers.construct_empty(rt, state);
    try node_shared.set_property(rt, record, "headers", headers);
    try node_fetch_headers.set_list(rt, state, headers, try node_shared.property(rt, inner, "headersList"));
    const units = data_url.units_copy(rt, guard);
    defer runtime_state.system_allocator(rt).free(units);
    var buffer: [16]u8 = undefined;
    assert(units.len <= buffer.len);
    for (units, 0..) |unit, index| buffer[index] = @intCast(unit);
    try node_fetch_headers.set_guard(rt, state, headers, buffer[0..units.len]);
    return request;
}

//
// webidl.converters.RequestInfo: a string as a USVString, a Request as it is, and anything
// else as a USVString.
//
pub fn convert_request_info(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    if (value_module.is_string(value)) return webidl.usv_string(rt, value);
    if (try is_request(rt, state, value)) return value;
    return webidl.usv_string(rt, value);
}

//
// A DOMString member with allowed values.
//
fn allowed_member(rt: *Runtime, dictionary: Value, init: Value, comptime key: []const u8, allowed: []const []const u8) Thrown!void {
    const given = try webidl.member(rt, init, key);
    if (given == undefined_value) return;
    const converted = try webidl.dom_string(rt, given, "undefined", "undefined." ++ key);
    try webidl.check_allowed(rt, converted, "undefined", allowed);
    try node_shared.set_property(rt, dictionary, key, converted);
}

//
// webidl.converters.RequestInit, a dictionary converter whose members go in key order:
// body, cache, credentials, dispatcher, duplex, headers, integrity, keepalive, method,
// mode, priority, redirect, referrer, referrerPolicy, signal and window. undici calls it
// with no prefix, so its errors read "undefined". A member that is undefined is left out.
//
pub fn convert_request_init(rt: *Runtime, state: Value, init: Value) Thrown!Value {
    try webidl.check_dictionary(rt, init, "undefined");
    const dictionary = object.create_plain_object(rt);
    const body = try webidl.member(rt, init, "body");
    if (body != undefined_value) {
        const converted = if (body == null_value) null_value else try node_fetch_response.convert_body_init(rt, state, body, "undefined", "undefined.body");
        try node_shared.set_property(rt, dictionary, "body", converted);
    }
    try allowed_member(rt, dictionary, init, "cache", &request_cache);
    try allowed_member(rt, dictionary, init, "credentials", &request_credentials);
    const dispatcher = try webidl.member(rt, init, "dispatcher");
    if (dispatcher != undefined_value) try node_shared.set_property(rt, dictionary, "dispatcher", dispatcher);
    try allowed_member(rt, dictionary, init, "duplex", &request_duplex);
    const headers = try webidl.member(rt, init, "headers");
    if (headers != undefined_value) {
        try node_shared.set_property(rt, dictionary, "headers", try node_fetch_headers.convert_headers_init(rt, state, headers));
    }
    const integrity = try webidl.member(rt, init, "integrity");
    if (integrity != undefined_value) {
        try node_shared.set_property(rt, dictionary, "integrity", try webidl.dom_string(rt, integrity, "undefined", "undefined.integrity"));
    }
    const keepalive = try webidl.member(rt, init, "keepalive");
    if (keepalive != undefined_value) {
        try node_shared.set_property(rt, dictionary, "keepalive", if (conversions.to_boolean(keepalive)) true_value else false_value);
    }
    const method = try webidl.member(rt, init, "method");
    if (method != undefined_value) {
        try node_shared.set_property(rt, dictionary, "method", try webidl.byte_string(rt, method, "undefined", "undefined.method"));
    }
    try allowed_member(rt, dictionary, init, "mode", &request_mode);
    try allowed_member(rt, dictionary, init, "priority", &request_priority);
    try allowed_member(rt, dictionary, init, "redirect", &request_redirect);
    const referrer = try webidl.member(rt, init, "referrer");
    if (referrer != undefined_value) {
        try node_shared.set_property(rt, dictionary, "referrer", try webidl.usv_string(rt, referrer));
    }
    try allowed_member(rt, dictionary, init, "referrerPolicy", &referrer_policy);
    const signal = try webidl.member(rt, init, "signal");
    if (signal != undefined_value) {
        if (signal != null_value and !try node_fetch_formdata.is_instance(rt, state, "AbortSignal", signal)) {
            var message: MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            webidl.add(rt, &message, "Expected signal (\"");
            try webidl.add_stringified(rt, &message, signal);
            webidl.add(rt, &message, "\") to be an instance of AbortSignal.");
            return webidl.exception(rt, "RequestInit", &message);
        }
        try node_shared.set_property(rt, dictionary, "signal", signal);
    }
    const window = try webidl.member(rt, init, "window");
    if (window != undefined_value) try node_shared.set_property(rt, dictionary, "window", window);
    return dictionary;
}

//
// A dictionary member, undefined when the converter left it out.
//
fn field(rt: *Runtime, dictionary: Value, name: []const u8) Thrown!Value {
    return node_shared.property(rt, dictionary, name);
}

//
// The init of step 12's makeRequest: the fields of the input's request it carries over.
//
fn carried_init(rt: *Runtime, state: Value, request: Value, window: Value) Thrown!Value {
    const init = object.create_plain_object(rt);
    const names = [_][]const u8{ "method", "headersList", "unsafeRequest" };
    for (names) |name| try node_shared.set_property(rt, init, name, try node_shared.property(rt, request, name));
    try node_shared.set_property(rt, init, "client", try held(rt, state, "settingsObject"));
    try node_shared.set_property(rt, init, "window", window);
    const rest = [_][]const u8{ "priority", "origin", "referrer", "referrerPolicy", "mode", "credentials", "cache", "redirect", "integrity", "keepalive", "reloadNavigation", "historyNavigation" };
    for (rest) |name| try node_shared.set_property(rt, init, name, try node_shared.property(rt, request, name));
    try node_shared.set_property(rt, init, "urlList", try node_shared.array_copy(rt, try node_shared.property(rt, request, "urlList")));
    return init;
}

//
// new Request(input, init).
//
pub fn construct_request(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "Request");
    const class = try held(rt, state, "Request");
    const prototype = try node_shared.prototype_from_new_target(rt, call, try node_shared.property(rt, class, "prototype"));
    const instance = try construct_internal(rt, state, prototype);
    const record = try record_of(rt, state, instance);
    const prefix = "Request constructor";
    try webidl.argument_length_check(rt, call.arguments.len, 1, prefix);
    const input = try convert_request_info(rt, state, argument(call, 0));
    const init = try convert_request_init(rt, state, argument(call, 1));
    const text = node_shared.text_value;
    var request = null_value;
    var fallback_mode = null_value;
    const settings = try held(rt, state, "settingsObject");
    const base_url = try node_shared.property(rt, settings, "baseUrl");
    var signal = null_value;
    if (value_module.is_string(input)) {
        try node_shared.set_property(rt, record, "dispatcher", try field(rt, init, "dispatcher"));
        const url_class = try node_shared.read_global(rt, "URL");
        const parsed_url = function.construct(rt, url_class, &.{ input, base_url }, url_class) catch {
            const cause = promise.take_exception(rt);
            return throw_type_error_value(rt, try join(rt, "Failed to parse URL from ", input, ""), cause);
        };
        if (conversions.to_boolean(try node_shared.property(rt, parsed_url, "username")) or conversions.to_boolean(try node_shared.property(rt, parsed_url, "password"))) {
            return throw_type_error_value(rt, try join(rt, "Request cannot be constructed from a URL that includes credentials: ", input, ""), null);
        }
        const url_list = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, url_list, parsed_url);
        const made_init = object.create_plain_object(rt);
        try node_shared.set_property(rt, made_init, "urlList", url_list);
        request = try make_request(rt, made_init);
        fallback_mode = text(rt, "cors");
    } else {
        assert(try is_request(rt, state, input));
        const input_record = try record_of(rt, state, input);
        request = try node_shared.property(rt, input_record, "state");
        signal = try node_shared.property(rt, input_record, "signal");
        var dispatcher = try field(rt, init, "dispatcher");
        if (!conversions.to_boolean(dispatcher)) dispatcher = try node_shared.property(rt, input_record, "dispatcher");
        try node_shared.set_property(rt, record, "dispatcher", dispatcher);
    }
    const origin = try node_shared.property(rt, settings, "origin");
    var window = text(rt, "client");
    // request.window?.constructor?.name === 'EnvironmentSettingsObject' &&
    // sameOrigin(request.window, origin)
    const request_window = try node_shared.property(rt, request, "window");
    if (request_window != undefined_value and request_window != null_value) {
        const constructor = try read(rt, request_window, "constructor");
        if (constructor != undefined_value and constructor != null_value) {
            const name = try read(rt, constructor, "name");
            if (value_module.is_string(name) and string.equals_latin1(rt, name, "EnvironmentSettingsObject") and try same_origin(rt, request_window, origin)) {
                window = request_window;
            }
        }
    }
    const init_window = try field(rt, init, "window");
    if (init_window != undefined_value and init_window != null_value) {
        return throw_type_error_value(rt, try join(rt, "'window' option '", window, "' must be null"), null);
    }
    if (try object.has_property(rt, init, define.key_of(rt, "window"))) {
        window = text(rt, "no-window");
    }
    request = try make_request(rt, try carried_init(rt, state, request, window));
    const object_constructor = try node_shared.read_global(rt, "Object");
    const init_has_key = try node_shared.array_length(rt, try node_shared.call_method(rt, object_constructor, "keys", &.{init})) != 0;
    if (init_has_key) {
        if (string.equals_latin1(rt, try node_shared.property(rt, request, "mode"), "navigate")) {
            try node_shared.set_property(rt, request, "mode", text(rt, "same-origin"));
        }
        try node_shared.set_property(rt, request, "reloadNavigation", false_value);
        try node_shared.set_property(rt, request, "historyNavigation", false_value);
        try node_shared.set_property(rt, request, "origin", text(rt, "client"));
        try node_shared.set_property(rt, request, "referrer", text(rt, "client"));
        try node_shared.set_property(rt, request, "referrerPolicy", text(rt, ""));
        const url_list = try node_shared.property(rt, request, "urlList");
        const url = try node_shared.array_at(rt, url_list, try node_shared.array_length(rt, url_list) - 1);
        try node_shared.set_property(rt, request, "url", url);
        const single = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, single, url);
        try node_shared.set_property(rt, request, "urlList", single);
    }
    const referrer = try field(rt, init, "referrer");
    if (referrer != undefined_value) {
        if (string.equals_latin1(rt, referrer, "")) {
            try node_shared.set_property(rt, request, "referrer", text(rt, "no-referrer"));
        } else {
            const url_class = try node_shared.read_global(rt, "URL");
            const parsed_referrer = function.construct(rt, url_class, &.{ referrer, base_url }, url_class) catch {
                const cause = promise.take_exception(rt);
                return throw_type_error_value(rt, try join(rt, "Referrer \"", referrer, "\" is not a valid URL."), cause);
            };
            const protocol = try node_shared.property(rt, parsed_referrer, "protocol");
            const hostname = try node_shared.property(rt, parsed_referrer, "hostname");
            const about_client = value_module.is_string(protocol) and string.equals_latin1(rt, protocol, "about:") and value_module.is_string(hostname) and string.equals_latin1(rt, hostname, "client");
            if (about_client or (conversions.to_boolean(origin) and !try same_origin(rt, parsed_referrer, try node_shared.property(rt, settings, "baseUrl")))) {
                try node_shared.set_property(rt, request, "referrer", text(rt, "client"));
            } else {
                try node_shared.set_property(rt, request, "referrer", parsed_referrer);
            }
        }
    }
    const init_referrer_policy = try field(rt, init, "referrerPolicy");
    if (init_referrer_policy != undefined_value) {
        try node_shared.set_property(rt, request, "referrerPolicy", init_referrer_policy);
    }
    var mode = try field(rt, init, "mode");
    if (mode == undefined_value) mode = fallback_mode;
    if (value_module.is_string(mode) and string.equals_latin1(rt, mode, "navigate")) {
        return webidl.exception_text(rt, "Request constructor", "invalid request mode navigate.");
    }
    if (mode != null_value and mode != undefined_value) {
        try node_shared.set_property(rt, request, "mode", mode);
    }
    const credentials = try field(rt, init, "credentials");
    if (credentials != undefined_value) try node_shared.set_property(rt, request, "credentials", credentials);
    const cache = try field(rt, init, "cache");
    if (cache != undefined_value) try node_shared.set_property(rt, request, "cache", cache);
    const request_cache_value = try node_shared.property(rt, request, "cache");
    const request_mode_value = try node_shared.property(rt, request, "mode");
    if (value_module.is_string(request_cache_value) and string.equals_latin1(rt, request_cache_value, "only-if-cached") and !(value_module.is_string(request_mode_value) and string.equals_latin1(rt, request_mode_value, "same-origin"))) {
        return errors.throw_type_error(rt, "'only-if-cached' can be set only with 'same-origin' mode");
    }
    const redirect = try field(rt, init, "redirect");
    if (redirect != undefined_value) try node_shared.set_property(rt, request, "redirect", redirect);
    const integrity = try field(rt, init, "integrity");
    if (integrity != undefined_value and integrity != null_value) {
        try node_shared.set_property(rt, request, "integrity", try conversions.to_string(rt, integrity));
    }
    const keepalive = try field(rt, init, "keepalive");
    if (keepalive != undefined_value) {
        try node_shared.set_property(rt, request, "keepalive", if (conversions.to_boolean(keepalive)) true_value else false_value);
    }
    const init_method = try field(rt, init, "method");
    if (init_method != undefined_value) {
        try set_method(rt, state, request, init_method);
    }
    const init_signal = try field(rt, init, "signal");
    if (init_signal != undefined_value) signal = init_signal;
    try node_shared.set_property(rt, record, "state", request);
    try node_shared.set_property(rt, record, "signal", try create_dependent_signal(rt, state, signal));
    const headers = try node_fetch_headers.construct_empty(rt, state);
    try node_shared.set_property(rt, record, "headers", headers);
    try node_fetch_headers.set_list(rt, state, headers, try node_shared.property(rt, request, "headersList"));
    try node_fetch_headers.set_guard(rt, state, headers, "request");
    if (value_module.is_string(mode) and string.equals_latin1(rt, mode, "no-cors")) {
        const method = try node_shared.property(rt, request, "method");
        if (!(value_module.is_string(method) and in_list(rt, &cors_safe_listed_methods, method))) {
            return throw_type_error_value(rt, try join(rt, "'", method, " is unsupported in no-cors mode."), null);
        }
        try node_fetch_headers.set_guard(rt, state, headers, "request-no-cors");
    }
    if (init_has_key) {
        const headers_list = try node_fetch_headers.get_list(rt, state, headers);
        const init_headers = try field(rt, init, "headers");
        const copy = if (init_headers != undefined_value) null_value else try node_fetch_headers.copy_list(rt, headers_list);
        try node_fetch_headers.list_clear(rt, headers_list);
        if (copy != null_value) {
            const array_constructor = try node_shared.read_global(rt, "Array");
            const raw_values = try node_shared.call_method(rt, array_constructor, "from", &.{try node_shared.call_map(rt, try node_fetch_headers.map_of(rt, copy), "values", &.{})});
            const count = try node_shared.array_length(rt, raw_values);
            var index: u64 = 0;
            while (index < count) : (index += 1) {
                const entry = try node_shared.array_at(rt, raw_values, index);
                try node_fetch_headers.list_append(rt, headers_list, try node_shared.property(rt, entry, "name"), try node_shared.property(rt, entry, "value"), false);
            }
            try node_shared.set_property(rt, headers_list, "cookies", try node_shared.property(rt, copy, "cookies"));
        } else {
            try node_fetch_headers.fill(rt, state, headers, init_headers);
        }
    }
    const input_body = if (try is_request(rt, state, input)) try node_shared.property(rt, try node_shared.property(rt, try record_of(rt, state, input), "state"), "body") else null_value;
    const init_body = try field(rt, init, "body");
    const final_method = try node_shared.property(rt, request, "method");
    const is_get_or_head = value_module.is_string(final_method) and (string.equals_latin1(rt, final_method, "GET") or string.equals_latin1(rt, final_method, "HEAD"));
    const has_init_body = init_body != undefined_value and init_body != null_value;
    const has_input_body = input_body != undefined_value and input_body != null_value;
    if ((has_init_body or has_input_body) and is_get_or_head) {
        return errors.throw_type_error(rt, "Request with GET/HEAD method cannot have body.");
    }
    var initial_body = null_value;
    if (has_init_body) {
        const extracted = try node_fetch_body.extract_body(rt, state, init_body, conversions.to_boolean(try node_shared.property(rt, request, "keepalive")));
        initial_body = extracted.body;
        if (conversions.to_boolean(extracted.type) and !try node_fetch_headers.list_contains(rt, try node_fetch_headers.get_list(rt, state, headers), text(rt, "content-type"), true)) {
            _ = try node_shared.call_method(rt, headers, "append", &.{ text(rt, "content-type"), extracted.type, true_value });
        }
    }
    const input_or_init_body = if (initial_body != null_value and initial_body != undefined_value) initial_body else input_body;
    if (input_or_init_body != null_value and input_or_init_body != undefined_value) {
        const source = try node_shared.property(rt, input_or_init_body, "source");
        if (source == null_value or source == undefined_value) {
            const duplex = try field(rt, init, "duplex");
            if (initial_body != null_value and (duplex == null_value or duplex == undefined_value)) {
                return errors.throw_type_error(rt, "RequestInit: duplex option is required when sending a body.");
            }
            const current_mode = try node_shared.property(rt, request, "mode");
            const allowed_mode = value_module.is_string(current_mode) and (string.equals_latin1(rt, current_mode, "same-origin") or string.equals_latin1(rt, current_mode, "cors"));
            if (!allowed_mode) {
                return errors.throw_type_error(rt, "If request is made from ReadableStream, mode should be \"same-origin\" or \"cors\"");
            }
            try node_shared.set_property(rt, request, "useCORSPreflightFlag", true_value);
        }
    }
    var final_body = input_or_init_body;
    if (initial_body == null_value and has_input_body) {
        if (try node_fetch_body.body_unusable(rt, state, try node_shared.property(rt, try record_of(rt, state, input), "state"))) {
            return errors.throw_type_error(rt, "Cannot construct a Request with a Request object that has already been used.");
        }
        const transform_class = try node_shared.read_global(rt, "TransformStream");
        const identity_transform = try function.construct(rt, transform_class, &.{}, transform_class);
        _ = try node_shared.call_method(rt, try node_shared.property(rt, input_body, "stream"), "pipeThrough", &.{identity_transform});
        final_body = object.create_plain_object(rt);
        try node_shared.set_property(rt, final_body, "source", try node_shared.property(rt, input_body, "source"));
        try node_shared.set_property(rt, final_body, "length", try node_shared.property(rt, input_body, "length"));
        try node_shared.set_property(rt, final_body, "stream", try node_shared.property(rt, identity_transform, "readable"));
    }
    try node_shared.set_property(rt, try node_shared.property(rt, record, "state"), "body", final_body);
    return instance;
}

//
// Step 25 of the constructor: a method that normalizedMethodRecords holds goes in as it
// says, and any other must be a token and not a forbidden method, normalized when its
// upper case is one normalizedMethodRecordsBase holds. Setting `patch` warns once.
//
pub fn set_method(rt: *Runtime, state: Value, request: Value, method: Value) Thrown!void {
    if (lookup_method(rt, &normalized_method_records, method)) |normalized| {
        try node_shared.set_property(rt, request, "method", node_shared.text_value(rt, normalized));
    } else {
        if (!node_fetch_headers.is_valid_header_name(rt, method)) {
            return throw_type_error_value(rt, try join(rt, "'", method, "' is not a valid HTTP method."), null);
        }
        const upper_case = try ascii_upper(rt, method);
        if (in_list(rt, &forbidden_methods, upper_case)) {
            return throw_type_error_value(rt, try join(rt, "'", method, "' HTTP method is unsupported."), null);
        }
        const normalized = lookup_method(rt, &normalized_method_records_base, upper_case);
        try node_shared.set_property(rt, request, "method", if (normalized) |name| node_shared.text_value(rt, name) else method);
    }
    const current = try node_shared.property(rt, request, "method");
    if (!conversions.to_boolean(try held(rt, state, "patchMethodWarning")) and value_module.is_string(current) and string.equals_latin1(rt, current, "patch")) {
        const process = try node_shared.read_global(rt, "process");
        const options = object.create_plain_object(rt);
        try node_shared.set_property(rt, options, "code", node_shared.text_value(rt, "UNDICI-FETCH-patch"));
        _ = try node_shared.call_method(rt, process, "emitWarning", &.{ node_shared.text_value(rt, "Using `patch` is highly likely to result in a `405 Method Not Allowed`. `PATCH` is much more likely to succeed."), options });
        node_shared.state_set(rt, state, "patchMethodWarning", true_value);
    }
}

//
// String.prototype.toUpperCase of a token, which holds ASCII only.
//
pub fn ascii_upper(rt: *Runtime, text: Value) Thrown!Value {
    return node_shared.call_method(rt, try conversions.to_object(rt, text), "toUpperCase", &.{});
}

fn state_field(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!Value {
    return node_shared.property(rt, try inner_of(rt, node_shared.state_of(call), call.this), name);
}

pub fn get_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "method");
}

pub fn get_url(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return data_url.url_serializer(rt, try state_field(rt, call, "url"), false);
}

pub fn get_headers(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try brand_check(rt, node_shared.state_of(call), call.this), "headers");
}

pub fn get_destination(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "destination");
}

pub fn get_referrer(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const referrer = try state_field(rt, call, "referrer");
    if (value_module.is_string(referrer) and string.equals_latin1(rt, referrer, "no-referrer")) {
        return node_shared.text_value(rt, "");
    }
    if (value_module.is_string(referrer) and string.equals_latin1(rt, referrer, "client")) {
        return node_shared.text_value(rt, "about:client");
    }
    return node_shared.call_method(rt, try conversions.to_object(rt, referrer), "toString", &.{});
}

pub fn get_referrer_policy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "referrerPolicy");
}

pub fn get_mode(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "mode");
}

pub fn get_credentials(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "credentials");
}

pub fn get_cache(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "cache");
}

pub fn get_redirect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "redirect");
}

pub fn get_integrity(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "integrity");
}

pub fn get_keepalive(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "keepalive");
}

pub fn get_is_reload_navigation(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "reloadNavigation");
}

pub fn get_is_history_navigation(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return state_field(rt, call, "historyNavigation");
}

pub fn get_signal(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try brand_check(rt, node_shared.state_of(call), call.this), "signal");
}

pub fn get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const body = try state_field(rt, call, "body");
    if (!conversions.to_boolean(body)) return null_value;
    return node_shared.property(rt, body, "stream");
}

pub fn get_body_used(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const body = try node_shared.property(rt, try inner_of(rt, state, call.this), "body");
    if (!conversions.to_boolean(body)) return false_value;
    return if (try node_fetch_body.is_disturbed(rt, state, try node_shared.property(rt, body, "stream"))) true_value else false_value;
}

pub fn get_duplex(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try brand_check(rt, node_shared.state_of(call), call.this);
    return node_shared.text_value(rt, "half");
}

//
// Request.prototype.clone.
//
pub fn request_clone(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try brand_check(rt, state, call.this);
    const inner = try node_shared.property(rt, record, "state");
    if (try node_fetch_body.body_unusable(rt, state, inner)) {
        return errors.throw_type_error(rt, "unusable");
    }
    const cloned = try clone_request(rt, state, inner);
    const signal = try create_dependent_signal(rt, state, try node_shared.property(rt, record, "signal"));
    const guard = try node_fetch_headers.get_guard(rt, state, try node_shared.property(rt, record, "headers"));
    return from_inner_request(rt, state, cloned, try node_shared.property(rt, record, "dispatcher"), signal, guard);
}

//
// Request.prototype[util.inspect.custom].
//
pub fn request_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const options = argument(call, 1);
    if (try node_shared.property(rt, options, "depth") == null_value) {
        try node_shared.set_property(rt, options, "depth", value_module.from_number(2));
    }
    const colors = try node_shared.property(rt, options, "colors");
    if (colors == undefined_value or colors == null_value) {
        try node_shared.set_property(rt, options, "colors", true_value);
    }
    const properties = object.create_plain_object(rt);
    const names = [_][]const u8{ "method", "url", "headers", "destination", "referrer", "referrerPolicy", "mode", "credentials", "cache", "redirect", "integrity", "keepalive", "isReloadNavigation", "isHistoryNavigation", "signal" };
    for (names) |name| {
        try node_shared.set_property(rt, properties, name, try node_shared.property(rt, call.this, name));
    }
    const format = try held(rt, state, "formatWithOptions");
    const formatted = try function.call(rt, format, undefined_value, &.{ options, properties });
    return string.concat(rt, node_shared.text_value(rt, "Request "), formatted);
}

test {
    _ = @import("node-fetch-request.test.zig");
}
