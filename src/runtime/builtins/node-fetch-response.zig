//
// undici's lib/web/fetch/response.js, as node v26.15.0 bundles it: the Response class and
// the inner responses fetch makes (makeResponse, makeNetworkError, filterResponse,
// cloneResponse, fromInnerResponse). A Response keeps undici's #state, its inner response,
// and #headers in a WeakMap only this file reaches. An inner response is a plain object
// with undici's fields, and a filtered response is a Proxy over its internal response with
// native get and set traps, as makeFilteredResponse makes it. docs/fetch.md explains the
// design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const data_url = @import("node-fetch-data-url.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_fetch_body = @import("node-fetch-body.zig");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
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
const context_of = node_fetch_body.context_of;
const held = node_fetch_body.held;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// nullBodyStatus and redirectStatus of lib/web/fetch/constants.js.
//
pub const null_body_status = [_]f64{ 101, 204, 205, 304 };
pub const redirect_status = [_]f64{ 301, 302, 303, 307, 308 };

pub fn is_null_body_status(status: f64) bool {
    for (null_body_status) |code| if (code == status) return true;
    return false;
}

pub fn is_redirect_status(status: f64) bool {
    for (redirect_status) |code| if (code == status) return true;
    return false;
}

//
// Defines the Response class and stores it, with getResponseState for the body mixin.
//
pub fn create_response_class(rt: *Runtime, state: Value) Thrown!Value {
    node_shared.state_set(rt, state, "responses", try node_shared.make_weak_map(rt));
    const prototype = object.create_plain_object(rt);
    const class = node_shared.create_class(rt, construct_response, "Response", 0, prototype, 0, state);
    node_shared.state_set(rt, state, "Response", class);
    node_shared.define_kept_method(rt, class, "error", response_error, 0, state, true, @src());
    node_shared.define_kept_method(rt, class, "json", response_json, 1, state, true, @src());
    node_shared.define_kept_method(rt, class, "redirect", response_redirect, 1, state, true, @src());
    node_shared.define_accessor_on(rt, prototype, "type", get_type, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "url", get_url, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "redirected", get_redirected, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "status", get_status, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "ok", get_ok, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "statusText", get_status_text, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "headers", get_headers, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "body", get_body, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "bodyUsed", get_body_used, null, state, true);
    node_shared.define_kept_method(rt, prototype, "clone", response_clone, 0, state, true, @src());
    const custom_key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "nodejs.util.inspect.custom"));
    const custom = define.create_function(rt, response_inspect, define.symbol_function_name(rt, custom_key, ""), 2);
    define.slots_of(custom)[0] = state;
    object.define_property_with_attributes(rt, prototype, custom_key, custom, attribute.writable | attribute.configurable);
    node_fetch_body.mixin_body(rt, state, prototype, .response);
    define.define_string_tag(rt, prototype, "Response");
    node_shared.state_set(rt, state, "getResponseState", node_shared.make_plain_function(rt, get_response_state_body, "getResponseState", 1, state));
    const registry_class = try node_shared.read_global(rt, "FinalizationRegistry");
    const registry = try function.construct(rt, registry_class, &.{closure(rt, collect_stream, "", 1, state, undefined_value)}, registry_class);
    node_shared.state_set(rt, state, "streamRegistry", registry);
    return class;
}

//
// streamRegistry's cleanup: cancels a collected response's stream that nobody locked,
// read or errored.
//
pub fn collect_stream(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const weak = argument(call, 0);
    const stream = try node_shared.call_method(rt, weak, "deref", &.{});
    if (stream == undefined_value) return undefined_value;
    if (conversions.to_boolean(try node_shared.property(rt, stream, "locked"))) return undefined_value;
    if (try node_fetch_body.is_disturbed(rt, state, stream) or try node_fetch_body.is_errored(rt, state, stream)) return undefined_value;
    const cancelled = try node_shared.call_method(rt, stream, "cancel", &.{node_shared.text_value(rt, "Response object has been garbage collected")});
    _ = try node_shared.call_method(rt, cancelled, "catch", &.{closure(rt, node_fetch_body.body_start, "noop", 0, state, undefined_value)});
    return undefined_value;
}

//
// streamRegistry.register(response, new WeakRef(stream)).
//
pub fn register_stream(rt: *Runtime, state: Value, response: Value, stream: Value) Thrown!void {
    const weak_class = try node_shared.read_global(rt, "WeakRef");
    const weak = try function.construct(rt, weak_class, &.{stream}, weak_class);
    _ = try node_shared.call_method(rt, try held(rt, state, "streamRegistry"), "register", &.{ response, weak });
}

//
// The record of a Response, { state, headers }, or undefined.
//
pub fn record_of(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    if (!value_module.is_object(target)) return undefined_value;
    return node_shared.call_weak_map(rt, try held(rt, state, "responses"), "get", &.{target});
}

//
// webidl.brandCheck(this, webidl.is.Response), returning the record.
//
pub fn brand_check(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    const record = try record_of(rt, state, target);
    if (!value_module.is_object(record)) return webidl.throw_illegal_invocation(rt);
    return record;
}

//
// getResponseState: the inner response, or undefined for a value that is not a Response.
//
pub fn get_response_state(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    const record = try record_of(rt, state, target);
    if (!value_module.is_object(record)) return undefined_value;
    return node_shared.property(rt, record, "state");
}

pub fn get_response_state_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return get_response_state(rt, node_shared.state_of(call), argument(call, 0));
}

//
// The inner response of a Response, brand checked.
//
fn inner_of(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    return node_shared.property(rt, try brand_check(rt, state, target), "state");
}

//
// makeResponse(init): undici's defaults, init's own fields over them, and copies of its
// header list and URL list.
//
pub fn make_response(rt: *Runtime, init: Value) Thrown!Value {
    const response = object.create_plain_object(rt);
    try node_shared.set_property(rt, response, "aborted", false_value);
    try node_shared.set_property(rt, response, "rangeRequested", false_value);
    try node_shared.set_property(rt, response, "timingAllowPassed", false_value);
    try node_shared.set_property(rt, response, "requestIncludesCredentials", false_value);
    try node_shared.set_property(rt, response, "type", node_shared.text_value(rt, "default"));
    try node_shared.set_property(rt, response, "status", value_module.from_number(200));
    try node_shared.set_property(rt, response, "timingInfo", null_value);
    try node_shared.set_property(rt, response, "cacheState", node_shared.text_value(rt, ""));
    try node_shared.set_property(rt, response, "statusText", node_shared.text_value(rt, ""));
    const object_constructor = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(rt, object_constructor, "assign", &.{ response, init });
    const init_list = try node_shared.property(rt, init, "headersList");
    try node_shared.set_property(rt, response, "headersList", if (conversions.to_boolean(init_list)) try node_fetch_headers.construct_list(rt, init_list) else try node_fetch_headers.make_list(rt));
    const url_list = try node_shared.property(rt, init, "urlList");
    try node_shared.set_property(rt, response, "urlList", if (value_module.is_object(url_list)) try node_shared.array_copy(rt, url_list) else node_shared.make_array(rt));
    return response;
}

//
// isErrorLike: an Error, or an object whose constructor is named Error or DOMException.
//
pub fn is_error_like(rt: *Runtime, value: Value) Thrown!bool {
    if (!value_module.is_object(value)) return false;
    const error_constructor = try node_shared.read_global(rt, "Error");
    const operators = @import("../operators.zig");
    if (try operators.instance_of(rt, value, error_constructor)) {
        return true;
    }
    const constructor = try node_shared.property(rt, value, "constructor");
    if (!value_module.is_object(constructor)) return false;
    const name = try node_shared.property(rt, constructor, "name");
    return value_module.is_string(name) and (string.equals_latin1(rt, name, "Error") or string.equals_latin1(rt, name, "DOMException"));
}

//
// makeNetworkError(reason): a response of type error, status 0, with the reason as its
// error, or an Error of it, and aborted when the reason is an AbortError.
//
pub fn make_network_error(rt: *Runtime, reason: Value) Thrown!Value {
    const init = object.create_plain_object(rt);
    try node_shared.set_property(rt, init, "type", node_shared.text_value(rt, "error"));
    try node_shared.set_property(rt, init, "status", value_module.from_number(0));
    var failure = reason;
    if (!try is_error_like(rt, reason)) {
        const error_constructor = try node_shared.read_global(rt, "Error");
        const message = if (conversions.to_boolean(reason)) try conversions.to_string(rt, reason) else reason;
        failure = try function.construct(rt, error_constructor, &.{message}, error_constructor);
    }
    try node_shared.set_property(rt, init, "error", failure);
    var aborted = false_value;
    if (conversions.to_boolean(reason)) {
        const name = try node_shared.property(rt, reason, "name");
        aborted = if (value_module.is_string(name) and string.equals_latin1(rt, name, "AbortError")) true_value else false_value;
    } else {
        aborted = reason;
    }
    try node_shared.set_property(rt, init, "aborted", aborted);
    return make_response(rt, init);
}

//
// isNetworkError.
//
pub fn is_network_error(rt: *Runtime, response: Value) Thrown!bool {
    const kind = try node_shared.property(rt, response, "type");
    const status = try node_shared.property(rt, response, "status");
    return value_module.is_string(kind) and string.equals_latin1(rt, kind, "error") and value_module.is_number(status) and value_module.to_number_unchecked(status) == 0;
}

//
// makeFilteredResponse: a Proxy over the response whose get reads the filter's fields
// first, internalResponse among them, and whose set writes through to the response.
//
pub fn make_filtered_response(rt: *Runtime, state: Value, response: Value, fields: Value) Thrown!Value {
    const filter = object.create_plain_object(rt);
    try node_shared.set_property(rt, filter, "internalResponse", response);
    const object_constructor = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(rt, object_constructor, "assign", &.{ filter, fields });
    const handler = object.create_plain_object(rt);
    try node_shared.set_property(rt, handler, "get", closure(rt, filtered_get, "get", 2, state, filter));
    try node_shared.set_property(rt, handler, "set", closure(rt, filtered_set, "set", 3, state, filter));
    const proxy = try node_shared.read_global(rt, "Proxy");
    return function.construct(rt, proxy, &.{ response, handler }, proxy);
}

pub fn filtered_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const filter = context_of(call);
    const key = try conversions.to_property_key(rt, argument(call, 1));
    if (try object.has_property(rt, filter, key)) {
        return object.get_property(rt, filter, key);
    }
    return object.get_property(rt, argument(call, 0), key);
}

pub fn filtered_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const filter = context_of(call);
    const key = try conversions.to_property_key(rt, argument(call, 1));
    const assert_function = try held(rt, node_shared.state_of(call), "assert");
    _ = try function.call(rt, assert_function, undefined_value, &.{if (try object.has_property(rt, filter, key)) false_value else true_value});
    try object.set_property(rt, argument(call, 0), key, argument(call, 2));
    return true_value;
}

//
// filterResponse: the basic, cors, opaque and opaqueredirect filters.
//
pub fn filter_response(rt: *Runtime, state: Value, response: Value, kind: []const u8) Thrown!Value {
    const fields = object.create_plain_object(rt);
    try node_shared.set_property(rt, fields, "type", node_shared.text_value(rt, kind));
    if (std.mem.eql(u8, kind, "basic") or std.mem.eql(u8, kind, "cors")) {
        try node_shared.set_property(rt, fields, "headersList", try node_shared.property(rt, response, "headersList"));
    } else if (std.mem.eql(u8, kind, "opaque")) {
        try node_shared.set_property(rt, fields, "urlList", node_shared.make_array(rt));
        try node_shared.set_property(rt, fields, "status", value_module.from_number(0));
        try node_shared.set_property(rt, fields, "statusText", node_shared.text_value(rt, ""));
        try node_shared.set_property(rt, fields, "body", null_value);
    } else if (std.mem.eql(u8, kind, "opaqueredirect")) {
        try node_shared.set_property(rt, fields, "status", value_module.from_number(0));
        try node_shared.set_property(rt, fields, "statusText", node_shared.text_value(rt, ""));
        try node_shared.set_property(rt, fields, "headersList", node_shared.make_array(rt));
        try node_shared.set_property(rt, fields, "body", null_value);
    } else {
        const assert_function = try held(rt, state, "assert");
        _ = try function.call(rt, assert_function, undefined_value, &.{false_value});
    }
    return make_filtered_response(rt, state, response, fields);
}

//
// cloneResponse: a filtered response's internal response cloned and filtered again, or a
// copy whose body is a tee of the original's.
//
pub fn clone_response(rt: *Runtime, state: Value, response: Value) Thrown!Value {
    const internal = try node_shared.property(rt, response, "internalResponse");
    if (conversions.to_boolean(internal)) {
        const cloned = try clone_response(rt, state, internal);
        const kind = try node_shared.property(rt, response, "type");
        const text = data_url.units_copy(rt, kind);
        defer runtime_state.system_allocator(rt).free(text);
        var buffer: [32]u8 = undefined;
        var length: usize = 0;
        for (text) |unit| {
            if (length < buffer.len) buffer[length] = @intCast(unit & 0x7f);
            length += 1;
        }
        return filter_response(rt, state, cloned, buffer[0..@min(length, buffer.len)]);
    }
    const copy = object.create_plain_object(rt);
    const object_constructor = try node_shared.read_global(rt, "Object");
    _ = try node_shared.call_method(rt, object_constructor, "assign", &.{ copy, response });
    try node_shared.set_property(rt, copy, "body", null_value);
    const new_response = try make_response(rt, copy);
    const body = try node_shared.property(rt, response, "body");
    if (body != null_value and body != undefined_value) {
        try node_shared.set_property(rt, new_response, "body", try node_fetch_body.clone_body(rt, state, body));
    }
    return new_response;
}

//
// A new Response over an inner response, with a Headers of its list and the guard, as
// fromInnerResponse makes it.
//
pub fn from_inner_response(rt: *Runtime, state: Value, inner: Value, guard: []const u8) Thrown!Value {
    const class = try held(rt, state, "Response");
    const prototype = try node_shared.property(rt, class, "prototype");
    const response = object.create_object(rt, prototype);
    try node_fetch_headers.mark_uncloneable(rt, response);
    const headers = try node_fetch_headers.construct_empty(rt, state);
    try node_fetch_headers.set_list(rt, state, headers, try node_shared.property(rt, inner, "headersList"));
    try node_fetch_headers.set_guard(rt, state, headers, guard);
    const record = object.create_plain_object(rt);
    try node_shared.set_property(rt, record, "state", inner);
    try node_shared.set_property(rt, record, "headers", headers);
    _ = try node_shared.call_weak_map(rt, try held(rt, state, "responses"), "set", &.{ response, record });
    const url_list = try node_shared.property(rt, inner, "urlList");
    const body = try node_shared.property(rt, inner, "body");
    if (try node_shared.array_length(rt, url_list) != 0 and value_module.is_object(body)) {
        const stream = try node_shared.property(rt, body, "stream");
        if (conversions.to_boolean(stream)) {
            try register_stream(rt, state, response, stream);
        }
    }
    return response;
}

//
// fromInnerResponse with the guard as a string value.
//
pub fn from_inner_response_value(rt: *Runtime, state: Value, inner: Value, guard: Value) Thrown!Value {
    const units = data_url.units_copy(rt, guard);
    defer runtime_state.system_allocator(rt).free(units);
    var buffer: [16]u8 = undefined;
    for (units, 0..) |unit, index| buffer[index] = @intCast(unit);
    return from_inner_response(rt, state, inner, buffer[0..units.len]);
}

//
// webidl.converters.ResponseInit, a dictionary converter whose members go in key order:
// headers (HeadersInit), status (unsigned short, 200 by default) and statusText
// (ByteString, '' by default). undici calls it with no prefix, so its errors read
// "undefined".
//
pub fn convert_response_init(rt: *Runtime, state: Value, init: Value) Thrown!Value {
    try webidl.check_dictionary(rt, init, "undefined");
    const dictionary = object.create_plain_object(rt);
    const headers = try webidl.member(rt, init, "headers");
    if (headers != undefined_value) {
        try node_shared.set_property(rt, dictionary, "headers", try node_fetch_headers.convert_headers_init(rt, state, headers));
    }
    var status = try webidl.member(rt, init, "status");
    if (status == undefined_value) status = value_module.from_number(200);
    try node_shared.set_property(rt, dictionary, "status", value_module.from_number(try webidl.unsigned_short(rt, status)));
    var status_text = try webidl.member(rt, init, "statusText");
    if (status_text == undefined_value) status_text = node_shared.text_value(rt, "");
    try node_shared.set_property(rt, dictionary, "statusText", try webidl.byte_string(rt, status_text, "undefined", "undefined.statusText"));
    return dictionary;
}

//
// webidl.converters.BodyInit: a ReadableStream or async iterable as it is, then
// XMLHttpRequestBodyInit: a string, Blob, BufferSource, FormData or URLSearchParams as it
// is, and anything else as a DOMString.
//
pub fn convert_body_init(rt: *Runtime, state: Value, value: Value, prefix: []const u8, name: []const u8) Thrown!Value {
    if (try node_fetch_body.is_readable_stream(rt, state, value)) return value;
    if (value != undefined_value and value != null_value) {
        const target = if (value_module.is_object(value)) value else try conversions.to_object(rt, value);
        if (conversions.to_boolean(try object.get_property(rt, target, runtime_state.well_known_symbol(rt, .async_iterator)))) return value;
    }
    if (value_module.is_string(value)) return webidl.usv_string(rt, value);
    if (try @import("node-fetch-formdata.zig").is_instance(rt, state, "Blob", value)) return value;
    if (try node_fetch_body.is_buffer_source(rt, state, value)) return value;
    if (try @import("node-fetch-formdata.zig").is_form_data(rt, state, value)) return value;
    if (try node_fetch_body.is_url_search_params(rt, state, value)) return value;
    return webidl.dom_string(rt, value, prefix, name);
}

//
// isValidReasonPhrase: tab, 0x20 to 0x7E and 0x80 to 0xFF only.
//
pub fn is_valid_reason_phrase(rt: *Runtime, text: Value) bool {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const c = string.unit_at(units, index);
        if (!(c == 0x09 or (c >= 0x20 and c <= 0x7e) or (c >= 0x80 and c <= 0xff))) return false;
    }
    return true;
}

//
// initializeResponse: checks the status and statusText, sets them and the headers, and
// takes the body, refusing one for a null body status and adding its Content-Type.
//
pub fn initialize_response(rt: *Runtime, state: Value, response: Value, init: Value, body: ?node_fetch_body.Extracted) Thrown!void {
    const status = try node_shared.property(rt, init, "status");
    if (status != null_value) {
        const number = value_module.to_number_unchecked(status);
        if (number < 200 or number > 599) {
            return errors.throw_range_error(rt, "init[\"status\"] must be in the range of 200 to 599, inclusive.");
        }
    }
    const status_text = try node_shared.property(rt, init, "statusText");
    if (status_text != null_value and status_text != undefined_value) {
        if (!is_valid_reason_phrase(rt, try conversions.to_string(rt, status_text))) {
            return errors.throw_type_error(rt, "Invalid statusText");
        }
    }
    const record = try brand_check(rt, state, response);
    const inner = try node_shared.property(rt, record, "state");
    if (status != null_value and status != undefined_value) {
        try node_shared.set_property(rt, inner, "status", status);
    }
    if (status_text != null_value and status_text != undefined_value) {
        try node_shared.set_property(rt, inner, "statusText", status_text);
    }
    const headers = try node_shared.property(rt, init, "headers");
    if (headers != null_value and headers != undefined_value) {
        try node_fetch_headers.fill(rt, state, try node_shared.property(rt, record, "headers"), headers);
    }
    if (body) |given| {
        // undici reads response.status here, the getter of the Response itself.
        const current = value_module.to_number_unchecked(try node_shared.property(rt, inner, "status"));
        if (is_null_body_status(current)) {
            var message: MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            webidl.add(rt, &message, "Invalid response status code ");
            try webidl.add_number(rt, &message, current);
            return webidl.exception(rt, "Response constructor", &message);
        }
        try node_shared.set_property(rt, inner, "body", given.body);
        const list = try node_shared.property(rt, inner, "headersList");
        if (given.type != null_value and !try node_fetch_headers.list_contains(rt, list, node_shared.text_value(rt, "content-type"), true)) {
            try node_fetch_headers.list_append(rt, list, node_shared.text_value(rt, "content-type"), given.type, true);
        }
    }
}

//
// new Response(body = null, init).
//
pub fn construct_response(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "Response");
    const class = try held(rt, state, "Response");
    const prototype = try node_shared.prototype_from_new_target(rt, call, try node_shared.property(rt, class, "prototype"));
    const instance = object.create_object(rt, prototype);
    try node_fetch_headers.mark_uncloneable(rt, instance);
    var body = if (call.arguments.len > 0) argument(call, 0) else null_value;
    if (body == undefined_value) body = null_value;
    if (body != null_value) {
        body = try convert_body_init(rt, state, body, "Response", "body");
    }
    const init = try convert_response_init(rt, state, argument(call, 1));
    const inner = try make_response(rt, object.create_plain_object(rt));
    const headers = try node_fetch_headers.construct_empty(rt, state);
    try node_fetch_headers.set_guard(rt, state, headers, "response");
    try node_fetch_headers.set_list(rt, state, headers, try node_shared.property(rt, inner, "headersList"));
    const record = object.create_plain_object(rt);
    try node_shared.set_property(rt, record, "state", inner);
    try node_shared.set_property(rt, record, "headers", headers);
    _ = try node_shared.call_weak_map(rt, try held(rt, state, "responses"), "set", &.{ instance, record });
    var extracted: ?node_fetch_body.Extracted = null;
    if (body != null_value) {
        extracted = try node_fetch_body.extract_body(rt, state, body, false);
    }
    try initialize_response(rt, state, instance, init, extracted);
    return instance;
}

//
// Response.error().
//
pub fn response_error(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return from_inner_response(rt, state, try make_network_error(rt, undefined_value), "immutable");
}

//
// Response.json(data, init).
//
pub fn response_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try webidl.argument_length_check(rt, call.arguments.len, 1, "Response.json");
    const init = try convert_response_init(rt, state, argument(call, 1));
    const json = try node_shared.read_global(rt, "JSON");
    const serialized = try node_shared.call_method(rt, json, "stringify", &.{argument(call, 0)});
    if (serialized == undefined_value) {
        return errors.throw_type_error(rt, "Value is not JSON serializable");
    }
    const bytes = try node_fetch_body.encode_text(rt, state, serialized);
    const extracted = try node_fetch_body.extract_body(rt, state, bytes, false);
    const response = try from_inner_response(rt, state, try make_response(rt, object.create_plain_object(rt)), "response");
    try initialize_response(rt, state, response, init, .{ .body = extracted.body, .type = node_shared.text_value(rt, "application/json") });
    return response;
}

//
// Response.redirect(url, status = 302).
//
pub fn response_redirect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try webidl.argument_length_check(rt, call.arguments.len, 1, "Response.redirect");
    const url = try webidl.usv_string(rt, argument(call, 0));
    const given = if (call.arguments.len > 1 and argument(call, 1) != undefined_value) argument(call, 1) else value_module.from_number(302);
    const status = try webidl.unsigned_short(rt, given);
    const url_class = try held(rt, state, "URL");
    const origin_key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "undici.globalOrigin.1"));
    const base = try object.get_property(rt, runtime_state.intrinsic(rt, .global_object), origin_key);
    const parsed = function.construct(rt, url_class, &.{ url, base }, url_class) catch {
        const cause = rt.pending_exception;
        rt.pending_exception = undefined_value;
        const type_error = try node_shared.read_global(rt, "TypeError");
        const options = object.create_plain_object(rt);
        try node_shared.set_property(rt, options, "cause", cause);
        const message = try string.concat(rt, node_shared.text_value(rt, "Failed to parse URL from "), url);
        return runtime_state.throw_value(rt, try function.construct(rt, type_error, &.{ message, options }, type_error));
    };
    if (!is_redirect_status(status)) {
        var message: MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        webidl.add(rt, &message, "Invalid status code ");
        try webidl.add_number(rt, &message, status);
        return errors.throw_built(rt, .range_error, &message);
    }
    const response = try from_inner_response(rt, state, try make_response(rt, object.create_plain_object(rt)), "immutable");
    const inner = try inner_of(rt, state, response);
    try node_shared.set_property(rt, inner, "status", value_module.from_number(status));
    const value = try data_url.url_serializer(rt, parsed, false);
    try node_fetch_headers.list_append(rt, try node_shared.property(rt, inner, "headersList"), node_shared.text_value(rt, "location"), value, true);
    return response;
}

pub fn get_type(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try inner_of(rt, node_shared.state_of(call), call.this), "type");
}

pub fn get_url(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const inner = try inner_of(rt, node_shared.state_of(call), call.this);
    const url_list = try node_shared.property(rt, inner, "urlList");
    const length = try node_shared.array_length(rt, url_list);
    if (length == 0) return node_shared.text_value(rt, "");
    const url = try node_shared.array_at(rt, url_list, length - 1);
    if (url == null_value or url == undefined_value) return node_shared.text_value(rt, "");
    return data_url.url_serializer(rt, url, true);
}

pub fn get_redirected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const inner = try inner_of(rt, node_shared.state_of(call), call.this);
    return if (try node_shared.array_length(rt, try node_shared.property(rt, inner, "urlList")) > 1) true_value else false_value;
}

pub fn get_status(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try inner_of(rt, node_shared.state_of(call), call.this), "status");
}

pub fn get_ok(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const status = value_module.to_number_unchecked(try node_shared.property(rt, try inner_of(rt, node_shared.state_of(call), call.this), "status"));
    return if (status >= 200 and status <= 299) true_value else false_value;
}

pub fn get_status_text(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try inner_of(rt, node_shared.state_of(call), call.this), "statusText");
}

pub fn get_headers(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return node_shared.property(rt, try brand_check(rt, node_shared.state_of(call), call.this), "headers");
}

pub fn get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const body = try node_shared.property(rt, try inner_of(rt, node_shared.state_of(call), call.this), "body");
    if (!conversions.to_boolean(body)) return null_value;
    return node_shared.property(rt, body, "stream");
}

pub fn get_body_used(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const body = try node_shared.property(rt, try inner_of(rt, state, call.this), "body");
    if (!conversions.to_boolean(body)) return false_value;
    return if (try node_fetch_body.is_disturbed(rt, state, try node_shared.property(rt, body, "stream"))) true_value else false_value;
}

//
// Response.prototype.clone.
//
pub fn response_clone(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const record = try brand_check(rt, state, call.this);
    const inner = try node_shared.property(rt, record, "state");
    if (try node_fetch_body.body_unusable(rt, state, inner)) {
        return webidl.exception_text(rt, "Response.clone", "Body has already been consumed.");
    }
    const cloned = try clone_response(rt, state, inner);
    const url_list = try node_shared.property(rt, inner, "urlList");
    const body = try node_shared.property(rt, inner, "body");
    if (try node_shared.array_length(rt, url_list) != 0 and value_module.is_object(body)) {
        const stream = try node_shared.property(rt, body, "stream");
        if (conversions.to_boolean(stream)) try register_stream(rt, state, call.this, stream);
    }
    const guard = try node_fetch_headers.get_guard(rt, state, try node_shared.property(rt, record, "headers"));
    return from_inner_response_value(rt, state, cloned, guard);
}

//
// Response.prototype[util.inspect.custom].
//
pub fn response_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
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
    const names = [_][]const u8{ "status", "statusText", "headers", "body", "bodyUsed", "ok", "redirected", "type", "url" };
    for (names) |name| {
        try node_shared.set_property(rt, properties, name, try node_shared.property(rt, call.this, name));
    }
    const format = try held(rt, state, "formatWithOptions");
    const formatted = try function.call(rt, format, undefined_value, &.{ options, properties });
    return string.concat(rt, node_shared.text_value(rt, "Response "), formatted);
}

test {
    _ = @import("node-fetch-response.test.zig");
}
