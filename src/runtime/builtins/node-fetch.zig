//
// node:internal/globals/fetch: the globals node takes from its bundled undici
// (deps/undici, version 8.14.1, built from index-fetch.js), translated from undici's
// JavaScript into Zig. Each part lives in the file named after undici's: the Web IDL
// conversions in node-webidl.zig, Headers in node-fetch-headers.zig and FormData in
// node-fetch-formdata.zig. node-modules.zig
// evaluates the module by calling evaluate_fetch here. docs/fetch.md explains the design.
//

const std = @import("std");
const node_fetch_formdata = @import("node-fetch-formdata.zig");
const node_fetch_formdata_parser = @import("node-fetch-formdata-parser.zig");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_fetch_response = @import("node-fetch-response.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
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
// node:stream/web, node:internal/globals/encoding, node:internal/globals/url, node:buffer
// and node:assert, in that order.
//
pub fn evaluate_fetch(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    for ([_][]const u8{ "inspect", "formatWithOptions", "types" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 1, name));
    }
    for ([_][]const u8{ "Blob", "File", "ReadableStream", "TextDecoderStream" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 2, name));
    }
    for ([_][]const u8{ "isDisturbed", "isErrored" }) |name| {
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
    assert(value_module.is_object(headers));
}
