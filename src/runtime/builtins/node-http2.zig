//
// Implements node:http2 in Zig, following node's lib/http2.js and
// lib/internal/http2/core.js from v26.15.0 function by function, with their argument
// checks, errors, events and callbacks in node's order. The module is in four files:
//
// - node-http2.zig (this file): http2.js and core.js, the Http2Session,
//   ServerHttp2Session, ClientHttp2Session, Http2Stream, ServerHttp2Stream,
//   ClientHttp2Stream and Http2Server classes, connect, createServer and the other
//   exports.
// - node-http2-util.zig: lib/internal/http2/util.js, and the parts of
//   internalBinding('http2') that hold no session: the constants, the shared settings,
//   options and state buffers, refreshDefaultSettings, packSettings and
//   nghttp2ErrorString.
// - node-http2-compat.zig: lib/internal/http2/compat.js, Http2ServerRequest,
//   Http2ServerResponse and onServerStream.
// - node-http2-binding.zig: the Http2Session and Http2Stream handles of
//   internalBinding('http2'), doing what node's src/node_http2.cc does over the
//   protocol engine in node-nghttp2.zig, which does what nghttp2 does.
//
// The files share one state record, made by evaluate_http2. Every function one file
// calls in another is a function value in that record under node's name for it, as the
// JavaScript modules exported them, and every value the files share, such as the
// symbols util.js makes, is held there under node's name too. docs/http2.md explains
// how node:http2 works, and docs/node-modules.md how built-in modules work.
//
// The departures from node, each noted where it is made:
// - jsn has no node:tls yet, so createSecureServer and connecting to an https:
//   authority are not there: the module does not export createSecureServer, and connect
//   to an https: URL throws ERR_HTTP2_UNSUPPORTED_PROTOCOL as it does for any protocol
//   it cannot reach.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");
const http2_util = @import("node-http2-util.zig");
const http2_compat = @import("node-http2-compat.zig");
const http2_binding = @import("node-http2-binding.zig");
const http2_stream = @import("node-http2-stream.zig");
const http2_session = @import("node-http2-session.zig");
const http2_server = @import("node-http2-server.zig");
const symbol = @import("../symbol.zig");
const symbol_builtins = @import("symbol.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// The names node:http2 exports besides the default export, in the order the module
// object holds them.
//
pub const export_names = [_][]const u8{
    "connect",              "constants",              "createServer",
    "getDefaultSettings",   "getPackedSettings",      "getUnpackedSettings",
    "performServerHandshake", "sensitiveHeaders",     "Http2ServerRequest",
    "Http2ServerResponse",
};

//
// The coded errors the four files throw, read from node:internal/errors' codes into
// the state under their codes.
//
const error_names = [_][]const u8{
    "ERR_HTTP2_ALTSVC_INVALID_ORIGIN",     "ERR_HTTP2_ALTSVC_LENGTH",
    "ERR_HTTP2_CONNECT_AUTHORITY",         "ERR_HTTP2_CONNECT_PATH",
    "ERR_HTTP2_CONNECT_SCHEME",            "ERR_HTTP2_GOAWAY_SESSION",
    "ERR_HTTP2_HEADERS_AFTER_RESPOND",     "ERR_HTTP2_HEADERS_SENT",
    "ERR_HTTP2_HEADER_SINGLE_VALUE",       "ERR_HTTP2_INFO_STATUS_NOT_ALLOWED",
    "ERR_HTTP2_INVALID_CONNECTION_HEADERS", "ERR_HTTP2_INVALID_HEADER_VALUE",
    "ERR_HTTP2_INVALID_INFO_STATUS",       "ERR_HTTP2_INVALID_ORIGIN",
    "ERR_HTTP2_INVALID_PACKED_SETTINGS_LENGTH", "ERR_HTTP2_INVALID_PSEUDOHEADER",
    "ERR_HTTP2_INVALID_SESSION",           "ERR_HTTP2_INVALID_SETTING_VALUE",
    "ERR_HTTP2_INVALID_STREAM",            "ERR_HTTP2_MAX_PENDING_SETTINGS_ACK",
    "ERR_HTTP2_NESTED_PUSH",               "ERR_HTTP2_NO_MEM",
    "ERR_HTTP2_NO_SOCKET_MANIPULATION",    "ERR_HTTP2_ORIGIN_LENGTH",
    "ERR_HTTP2_OUT_OF_STREAMS",            "ERR_HTTP2_PAYLOAD_FORBIDDEN",
    "ERR_HTTP2_PING_CANCEL",               "ERR_HTTP2_PING_LENGTH",
    "ERR_HTTP2_PSEUDOHEADER_NOT_ALLOWED",  "ERR_HTTP2_PUSH_DISABLED",
    "ERR_HTTP2_SEND_FILE",                 "ERR_HTTP2_SEND_FILE_NOSEEK",
    "ERR_HTTP2_SESSION_ERROR",             "ERR_HTTP2_SETTINGS_CANCEL",
    "ERR_HTTP2_SOCKET_BOUND",              "ERR_HTTP2_SOCKET_UNBOUND",
    "ERR_HTTP2_STATUS_101",                "ERR_HTTP2_STATUS_INVALID",
    "ERR_HTTP2_STREAM_CANCEL",             "ERR_HTTP2_STREAM_ERROR",
    "ERR_HTTP2_STREAM_SELF_DEPENDENCY",    "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS",
    "ERR_HTTP2_TOO_MANY_INVALID_FRAMES",   "ERR_HTTP2_TOO_MANY_ORIGINS",
    "ERR_HTTP2_TRAILERS_ALREADY_SENT",     "ERR_HTTP2_TRAILERS_NOT_READY",
    "ERR_HTTP2_UNSUPPORTED_PROTOCOL",      "ERR_INVALID_CHAR",
    "ERR_INVALID_HTTP_TOKEN",              "ERR_SOCKET_CLOSED",
    "ERR_STREAM_WRITE_AFTER_END",          "ERR_INVALID_ARG_TYPE",
    "ERR_INVALID_ARG_VALUE",               "ERR_OUT_OF_RANGE",
};

//
// The exports of node:internal/errors the files read besides the coded errors.
//
const validator_names = [_][]const u8{
    "validateString",  "validateFunction", "validateObject",      "validateNumber",
    "validateInteger", "validateBoolean",  "validateBuffer",      "validateAbortSignal",
    "AbortError",
};

//
// Evaluates node:http2: reads its dependencies into the shared state, sets up util.js,
// compat.js and core.js in node's order, and fills the module object and the named
// exports.
//
pub fn evaluate_http2(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const state = node_shared.make_state(rt);
    const codes = try node_modules.dependency_export(rt, index, 0, "codes");
    for (error_names) |name| {
        node_shared.state_set(rt, state, name, try node_shared.property(rt, codes, name));
    }
    for (validator_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 0, name));
    }
    node_shared.state_set(rt, state, "EventEmitter", try node_modules.dependency_export(rt, index, 1, "EventEmitter"));
    node_shared.state_set(rt, state, "addAbortListener", try node_modules.dependency_export(rt, index, 1, "addAbortListener"));
    node_shared.state_set(rt, state, "Stream", try node_modules.dependency_export(rt, index, 2, "default"));
    node_shared.state_set(rt, state, "Readable", try node_modules.dependency_export(rt, index, 2, "Readable"));
    node_shared.state_set(rt, state, "Duplex", try node_modules.dependency_export(rt, index, 2, "Duplex"));
    const net_default = try node_modules.dependency_export(rt, index, 3, "default");
    node_shared.state_set(rt, state, "net", net_default);
    node_shared.state_set(rt, state, "netState", try node_shared.property(rt, net_default, "_jsnState"));
    node_shared.state_set(rt, state, "Buffer", try node_modules.dependency_export(rt, index, 4, "Buffer"));
    node_shared.state_set(rt, state, "FastBuffer", try node_modules.dependency_export(rt, index, 5, "FastBuffer"));
    node_shared.state_set(rt, state, "readUInt16BE", try node_modules.dependency_export(rt, index, 5, "readUInt16BE"));
    node_shared.state_set(rt, state, "readUInt32BE", try node_modules.dependency_export(rt, index, 5, "readUInt32BE"));
    node_shared.state_set(rt, state, "process", try node_modules.dependency_export(rt, index, 6, "default"));
    node_shared.state_set(rt, state, "URL", try node_modules.dependency_export(rt, index, 7, "URL"));
    node_shared.state_set(rt, state, "http", try node_modules.dependency_export(rt, index, 8, "default"));
    node_shared.state_set(rt, state, "dc", try node_modules.dependency_export(rt, index, 9, "default"));
    node_shared.state_set(rt, state, "fs", try node_modules.dependency_export(rt, index, 10, "default"));
    node_shared.state_set(rt, state, "util", try node_modules.dependency_export(rt, index, 11, "default"));
    node_shared.state_set(rt, state, "promisify", try node_modules.dependency_export(rt, index, 11, "promisify"));
    node_shared.state_set(rt, state, "format", try node_modules.dependency_export(rt, index, 11, "format"));
    node_shared.state_set(rt, state, "isArrayBufferView", try node_modules.dependency_export(rt, index, 12, "isArrayBufferView"));
    node_shared.state_set(rt, state, "setImmediate", try node_modules.dependency_export(rt, index, 13, "setImmediate"));
    node_shared.state_set(rt, state, "setTimeout", try node_modules.dependency_export(rt, index, 13, "setTimeout"));
    node_shared.state_set(rt, state, "clearTimeout", try node_modules.dependency_export(rt, index, 13, "clearTimeout"));
    node_shared.state_set(rt, state, "AsyncResource", try node_modules.dependency_export(rt, index, 14, "AsyncResource"));
    node_shared.state_set(rt, state, "fsPromises", try node_modules.dependency_export(rt, index, 15, "default"));
    node_shared.state_set(rt, state, "assert", try node_modules.dependency_export(rt, index, 16, "default"));
    const empty = object.create_object(rt, value_module.null_value);
    _ = try object.set_integrity_level(rt, empty, true);
    node_shared.state_set(rt, state, "kEmptyObject", empty);
    setup_core_symbols(rt, state);
    try http2_util.setup_util(rt, state);
    try http2_binding.setup_binding(rt, state);
    try http2_compat.setup_compat(rt, state);
    try http2_stream.setup_stream_base(rt, state);
    try http2_stream.setup_streams(rt, state);
    try setup_core(rt, state);
    const made = object.create_plain_object(rt);
    for (export_names) |name| {
        node_shared.define_data(rt, made, name, try node_shared.state_get(rt, state, name), attribute.default_data);
    }
    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        try node_modules.set_export(rt, index, name, try node_shared.property(rt, made, name));
    }
    assert(value_module.is_object(made));
}

//
// The symbols core.js makes at its top level, each under its constant's name with the
// description node gives it. kOwner is node's owner_symbol of internal/async_hooks, and
// async_id_symbol its async id symbol; the binding sets owner_symbol on its handles.
//
const core_symbols = [_]struct { name: []const u8, description: []const u8 }{
    .{ .name = "kAlpnProtocol", .description = "alpnProtocol" },
    .{ .name = "kEncrypted", .description = "encrypted" },
    .{ .name = "kID", .description = "id" },
    .{ .name = "kInit", .description = "init" },
    .{ .name = "kInfoHeaders", .description = "sent-info-headers" },
    .{ .name = "kLocalSettings", .description = "local-settings" },
    .{ .name = "kNativeFields", .description = "kNativeFields" },
    .{ .name = "kMaxOriginSetSize", .description = "max-ORIGIN-set-size" },
    .{ .name = "kOptions", .description = "options" },
    .{ .name = "kOwner", .description = "owner_symbol" },
    .{ .name = "kOrigin", .description = "origin" },
    .{ .name = "kPendingRequestCalls", .description = "kPendingRequestCalls" },
    .{ .name = "kProceed", .description = "proceed" },
    .{ .name = "kRemoteSettings", .description = "remote-settings" },
    .{ .name = "kRequestAsyncResource", .description = "requestAsyncResource" },
    .{ .name = "kSentHeaders", .description = "sent-headers" },
    .{ .name = "kRawHeaders", .description = "raw-headers" },
    .{ .name = "kSentTrailers", .description = "sent-trailers" },
    .{ .name = "kServer", .description = "server" },
    .{ .name = "kState", .description = "state" },
    .{ .name = "kType", .description = "type" },
    .{ .name = "kWriteGeneric", .description = "write-generic" },
    .{ .name = "kSessions", .description = "sessions" },
    .{ .name = "async_id_symbol", .description = "async_id_symbol" },
    .{ .name = "kInspect", .description = "nodejs.util.inspect.custom" },
};

//
// Makes core.js's top-level symbols and keeps each in the state under its name.
// kInspect is util.inspect.custom, the registered symbol Symbol.for gives, as node's
// customInspectSymbol is.
//
pub fn setup_core_symbols(rt: *Runtime, state: Value) void {
    for (core_symbols) |entry| {
        if (std.mem.eql(u8, entry.name, "kInspect")) {
            const registered = symbol_builtins.registered_symbol(rt, node_shared.text_value(rt, entry.description));
            node_shared.state_set(rt, state, entry.name, registered);
            continue;
        }
        const made = symbol.create_symbol(rt, node_shared.text_value(rt, entry.description));
        node_shared.state_set(rt, state, entry.name, made);
    }
}

//
// Sets up core.js: makes its classes and functions and keeps the exports in the state.
//
pub fn setup_core(rt: *Runtime, state: Value) Thrown!void {
    try http2_session.setup_sessions(rt, state);
    try http2_server.setup_servers(rt, state);
}

test {
    _ = @import("node-http2.test.zig");
}
