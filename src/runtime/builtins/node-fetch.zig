//
// node:internal/globals/fetch: the globals node takes from its bundled undici
// (deps/undici, version 8.14.1, built from index-fetch.js), translated from undici's
// JavaScript into Zig. Each part lives in the file named after undici's: the Web IDL
// conversions in node-webidl.zig, Headers in node-fetch-headers.zig and FormData in
// node-fetch-formdata.zig, Response in node-fetch-response.zig and Request in
// node-fetch-request.zig. node-modules.zig
// evaluates the module by calling evaluate_fetch here. docs/fetch.md explains the design.
//

const std = @import("std");
const node_fetch_formdata = @import("node-fetch-formdata.zig");
const node_fetch_formdata_parser = @import("node-fetch-formdata-parser.zig");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_fetch_index = @import("node-fetch-index.zig");
const node_fetch_request = @import("node-fetch-request.zig");
const node_fetch_sri = @import("node-fetch-sri.zig");
const node_undici = @import("node-undici.zig");
const node_undici_errors = @import("node-undici-errors.zig");
const node_fetch_response = @import("node-fetch-response.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_websocket = @import("node-websocket.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// Defines the globals, writable, not enumerable and configurable, as node defines the
// ones it takes from undici, and fills the module's exports. The dependencies are
// node:internal/errors, node:util, node:internal/globals/web-streams, node:stream,
// node:stream/web, node:internal/encoding, node:internal/globals/url, node:buffer,
// node:assert, node:events, node:internal/globals/abort, node:zlib, node:http,
// node:perf_hooks, node:crypto, node:net, node:async_hooks, node:diagnostics_channel and
// node:querystring, in that order.
//
pub fn evaluate_fetch(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    for ([_][]const u8{ "inspect", "formatWithOptions", "types" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 1, name));
    }
    for ([_][]const u8{ "Blob", "File", "ReadableStream", "TextDecoderStream" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 2, name));
    }
    for ([_][]const u8{ "isDisturbed", "isErrored", "isReadable", "Readable", "Transform", "pipeline", "finished" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 3, name));
    }
    node_shared.state_set(rt, state, "ReadableStreamTee", try node_modules.dependency_export(rt, index, 4, "ReadableStreamTee"));
    const encoder_class = try node_modules.dependency_export(rt, index, 5, "TextEncoder");
    node_shared.state_set(rt, state, "textEncoder", try function.construct(rt, encoder_class, &.{}, encoder_class));
    const decoder_class = try node_modules.dependency_export(rt, index, 5, "TextDecoder");
    node_shared.state_set(rt, state, "textDecoder", try function.construct(rt, decoder_class, &.{}, decoder_class));
    const ignore_bom = object.create_plain_object(rt);
    try node_shared.set_property(rt, ignore_bom, "ignoreBOM", value_module.true_value);
    node_shared.state_set(rt, state, "textDecoderIgnoreBOM", try function.construct(rt, decoder_class, &.{ node_shared.text_value(rt, "utf-8"), ignore_bom }, decoder_class));
    for ([_][]const u8{ "URL", "URLSearchParams" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 6, name));
    }
    node_shared.state_set(rt, state, "Buffer", try node_modules.dependency_export(rt, index, 7, "Buffer"));
    node_shared.state_set(rt, state, "assert", try node_modules.dependency_export(rt, index, 8, "default"));
    node_shared.state_set(rt, state, "addAbortListener", try node_modules.dependency_export(rt, index, 9, "addAbortListener"));
    node_shared.state_set(rt, state, "AbortSignal", try node_modules.dependency_export(rt, index, 10, "AbortSignal"));
    node_shared.state_set(rt, state, "EventEmitter", try node_modules.dependency_export(rt, index, 9, "EventEmitter"));
    node_shared.state_set(rt, state, "kStringMaxLength", try node_modules.dependency_export(rt, index, 7, "kStringMaxLength"));
    node_shared.state_set(rt, state, "resolveObjectURL", try node_modules.dependency_export(rt, index, 7, "resolveObjectURL"));
    node_shared.state_set(rt, state, "zlib", try node_modules.dependency_export(rt, index, 11, "default"));
    node_shared.state_set(rt, state, "STATUS_CODES", try node_modules.dependency_export(rt, index, 12, "STATUS_CODES"));
    node_shared.state_set(rt, state, "http", try node_modules.dependency_export(rt, index, 12, "default"));
    node_shared.state_set(rt, state, "perfHooksPerformance", try node_modules.dependency_export(rt, index, 13, "performance"));
    node_shared.state_set(rt, state, "fallbackDispatcher", value_module.undefined_value);
    node_shared.state_set(rt, state, "util", try node_modules.dependency_export(rt, index, 1, "default"));
    node_shared.state_set(rt, state, "streamModule", try node_modules.dependency_export(rt, index, 3, "default"));
    node_shared.state_set(rt, state, "net", try node_modules.dependency_export(rt, index, 15, "default"));
    node_shared.state_set(rt, state, "AsyncResource", try node_modules.dependency_export(rt, index, 16, "AsyncResource"));
    node_shared.state_set(rt, state, "diagnosticsChannel", try node_modules.dependency_export(rt, index, 17, "default"));
    node_shared.state_set(rt, state, "querystring", try node_modules.dependency_export(rt, index, 18, "default"));
    const crypto = try node_modules.dependency_export(rt, index, 14, "default");
    node_shared.state_set(rt, state, "crypto", crypto);
    try node_fetch_sri.setup(rt, state, crypto);
    try node_undici_errors.create_error_classes(rt, state);
    node_shared.state_set(rt, state, "multipartFormDataParser", node_shared.make_plain_function(rt, node_fetch_formdata_parser.multipart_form_data_parser, "multipartFormDataParser", 2, state));
    const headers = try node_fetch_headers.create_headers_class(rt, state);
    node_shared.define_global(rt, "Headers", headers, false);
    try node_modules.set_export(rt, index, "Headers", headers);
    const form_data = try node_fetch_formdata.create_form_data_class(rt, state);
    node_shared.define_global(rt, "FormData", form_data, false);
    try node_modules.set_export(rt, index, "FormData", form_data);
    const response = try node_fetch_response.create_response_class(rt, state);
    node_shared.define_global(rt, "Response", response, false);
    try node_modules.set_export(rt, index, "Response", response);
    const request = try node_fetch_request.create_request_class(rt, state);
    node_shared.define_global(rt, "Request", request, false);
    try node_modules.set_export(rt, index, "Request", request);
    try node_fetch_index.create_inflate_class(rt, state);
    try node_undici.install(rt, state);
    const fetch = try node_fetch_index.create_fetch(rt, state);
    // By a label, which names nothing, so fetch's code is kept only when something else names
    // it (node_fetch_index.create_fetch).
    node_shared.define_global(rt, runtime_state.label("fetch"), fetch, true);
    try node_modules.set_export(rt, index, runtime_state.label("fetch"), fetch);
    const websocket = try node_websocket.create_websocket_class(rt, state);
    node_shared.define_global(rt, "WebSocket", websocket, false);
    try node_modules.set_export(rt, index, "WebSocket", websocket);
    // node:http's WebSocket is this class, as node's http.js reads it from undici.
    const http = try node_modules.dependency_export(rt, index, 12, "default");
    const http_state = try node_shared.state_get(rt, http, "_jsnState");
    node_shared.state_set(rt, http_state, "WebSocket", websocket);
    try node_modules.set_dependency_export(rt, index, 12, "WebSocket", websocket);
    assert(value_module.is_object(headers));
}
