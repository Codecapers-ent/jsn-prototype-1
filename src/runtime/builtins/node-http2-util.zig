//
// Implements lib/internal/http2/util.js of node v26.15.0 in Zig, function by function,
// with its argument checks, conversions, defaults, errors and results in node's order,
// and the parts of internalBinding('http2') that hold no session, doing what node's
// src/node_http2.cc does for them: the constants object, the settings, options, session
// state, stream state and statistics buffers that node_http2_state.h lays out over one
// shared ArrayBuffer, nameForErrorCode, refreshDefaultSettings, packSettings and
// nghttp2ErrorString. It also holds the helpers util.js, compat.js and core.js import
// from elsewhere that jsn has no module for: validateInt32, validateUint32, isUint32 and
// validateLinkHeaderValue from lib/internal/validators.js, and checkIsHttpToken from
// lib/internal/http/common.js (_http_common's _checkIsHttpToken).
//
// setup_util puts every util.js export, those helpers and the `binding` object, standing
// for internalBinding('http2'), in the state record node-http2.zig shares between the
// four node:http2 files, each under node's own name; node-http2.zig explains the record
// and docs/http2.md how node:http2 works. The binding's session handles (Http2Session,
// Http2Stream, setCallbackFunctions) are added to the same object by
// node-http2-binding.zig, which reaches the shared buffers through settings_buffer,
// options_buffer, session_state, stream_state, stream_stats and session_stats, packs a
// SETTINGS frame's entries with settings_entries and reads the index constants here.
//
// The departures from node, each noted where it is made:
// - jsn's errors have no hidden stack frames, so the functions node wraps in
//   hideStackFrames throw the plain error class where node throws its
//   HideStackFramesError variant (same class name, code and message), and the wrapper,
//   a plain function named wrappedFn holding the inner function as withoutStackTrace,
//   runs the same native body as the inner function.
// - jsn's node:internal/errors has no kIsNodeError symbol, so NghttpError.prototype has
//   no [kIsNodeError] getter.
// - getMessage, which NghttpError calls for a custom error code the binding gives, is
//   done here over node-errors.zig's message templates: a code with no template gives an
//   undefined message, as node's does for a code it does not know, and a template that
//   wants arguments throws a plain Error with node's assertion message, where node throws
//   ERR_INTERNAL_ASSERTION. The binding only ever gives
//   ERR_HTTP2_TOO_MANY_INVALID_FRAMES, which has a template without placeholders.
// - The binding object is a plain object, where node's binding target has a prototype of
//   its own; JavaScript code never reaches it.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const nghttp2 = @import("node-nghttp2.zig");
const node_errors = @import("node-errors.zig");
const node_http_core = @import("node-http-core.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const regexp = @import("regexp.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const symbol_builtins = @import("symbol.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const typed_array_elements = @import("../typed-array-elements.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const empty_value = value_module.empty_value;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;
const text = node_shared.text_value;

//
// node_http2_state.h's Http2SettingsIndex: where each setting sits in the settings
// buffer. idx_settings_count is also IDX_SETTINGS_FLAGS, the bit set of the settings
// given, and the slot after it holds the number of custom settings, whose id and value
// pairs follow.
//
pub const idx_settings_header_table_size: usize = 0;
pub const idx_settings_enable_push: usize = 1;
pub const idx_settings_initial_window_size: usize = 2;
pub const idx_settings_max_frame_size: usize = 3;
pub const idx_settings_max_concurrent_streams: usize = 4;
pub const idx_settings_max_header_list_size: usize = 5;
pub const idx_settings_enable_connect_protocol: usize = 6;
pub const idx_settings_count: usize = 7;
pub const idx_settings_flags: usize = idx_settings_count;

//
// MAX_ADDITIONAL_SETTINGS: the most custom settings, those nghttp2 does not implement,
// a SETTINGS frame may carry.
//
pub const max_additional_settings: usize = 10;

//
// node_http2_state.h's Http2SessionStateIndex.
//
pub const idx_session_state_effective_local_window_size: usize = 0;
pub const idx_session_state_effective_recv_data_length: usize = 1;
pub const idx_session_state_next_stream_id: usize = 2;
pub const idx_session_state_local_window_size: usize = 3;
pub const idx_session_state_last_proc_stream_id: usize = 4;
pub const idx_session_state_remote_window_size: usize = 5;
pub const idx_session_state_outbound_queue_size: usize = 6;
pub const idx_session_state_hd_deflate_dynamic_table_size: usize = 7;
pub const idx_session_state_hd_inflate_dynamic_table_size: usize = 8;
pub const idx_session_state_count: usize = 9;

//
// node_http2_state.h's Http2StreamStateIndex.
//
pub const idx_stream_state: usize = 0;
pub const idx_stream_state_weight: usize = 1;
pub const idx_stream_state_sum_dependency_weight: usize = 2;
pub const idx_stream_state_local_close: usize = 3;
pub const idx_stream_state_remote_close: usize = 4;
pub const idx_stream_state_local_window_size: usize = 5;
pub const idx_stream_state_count: usize = 6;

//
// node_http2_state.h's Http2OptionsIndex; idx_options_flags holds the bit set of the
// options given.
//
pub const idx_options_max_deflate_dynamic_table_size: usize = 0;
pub const idx_options_max_reserved_remote_streams: usize = 1;
pub const idx_options_max_send_header_block_length: usize = 2;
pub const idx_options_peer_max_concurrent_streams: usize = 3;
pub const idx_options_padding_strategy: usize = 4;
pub const idx_options_max_header_list_pairs: usize = 5;
pub const idx_options_max_outstanding_pings: usize = 6;
pub const idx_options_max_outstanding_settings: usize = 7;
pub const idx_options_max_session_memory: usize = 8;
pub const idx_options_max_settings: usize = 9;
pub const idx_options_stream_reset_rate: usize = 10;
pub const idx_options_stream_reset_burst: usize = 11;
pub const idx_options_strict_http_field_whitespace_validation: usize = 12;
pub const idx_options_connection_window_size: usize = 13;
pub const idx_options_flags: usize = 14;

//
// node_http2_state.h's Http2StreamStatisticsIndex and Http2SessionStatisticsIndex.
//
pub const idx_stream_stats_id: usize = 0;
pub const idx_stream_stats_timetofirstbyte: usize = 1;
pub const idx_stream_stats_timetofirstheader: usize = 2;
pub const idx_stream_stats_timetofirstbytesent: usize = 3;
pub const idx_stream_stats_sentbytes: usize = 4;
pub const idx_stream_stats_receivedbytes: usize = 5;
pub const idx_stream_stats_count: usize = 6;
pub const idx_session_stats_type: usize = 0;
pub const idx_session_stats_pingrtt: usize = 1;
pub const idx_session_stats_framesreceived: usize = 2;
pub const idx_session_stats_framessent: usize = 3;
pub const idx_session_stats_streamcount: usize = 4;
pub const idx_session_stats_streamaverageduration: usize = 5;
pub const idx_session_stats_data_sent: usize = 6;
pub const idx_session_stats_data_received: usize = 7;
pub const idx_session_stats_max_concurrent_streams: usize = 8;
pub const idx_session_stats_count: usize = 9;

//
// The lengths of the buffers in elements, as Http2State sizes them.
//
pub const options_buffer_length: usize = idx_options_flags + 1;
pub const settings_buffer_length: usize = idx_settings_count + 1 + 1 + 2 * max_additional_settings;

//
// Where each buffer starts in Http2State's http2_state_internal, which puts the doubles
// first so they stay aligned: the byte offsets of the views over the one root buffer.
//
const session_state_offset: u64 = 0;
const stream_state_offset: u64 = session_state_offset + idx_session_state_count * 8;
const stream_stats_offset: u64 = stream_state_offset + idx_stream_state_count * 8;
const session_stats_offset: u64 = stream_stats_offset + idx_stream_stats_count * 8;
const options_offset: u64 = session_stats_offset + idx_session_stats_count * 8;
const settings_offset: u64 = options_offset + options_buffer_length * 4;
const root_buffer_length: u64 = settings_offset + settings_buffer_length * 4;

comptime {
    assert(root_buffer_length == 416);
    assert(settings_buffer_length == 29);
}

//
// node_http2.h's standard HTTP/2 setting defaults and limits.
//
pub const default_settings_header_table_size: u32 = 4096;
pub const default_settings_enable_push: u32 = 1;
pub const default_settings_max_concurrent_streams: u32 = 0xffffffff;
pub const default_settings_initial_window_size: u32 = 65535;
pub const default_settings_max_frame_size: u32 = 16384;
pub const default_settings_max_header_list_size: u32 = 65535;
pub const default_settings_enable_connect_protocol: u32 = 0;
pub const max_max_frame_size: u32 = 16777215;
pub const min_max_frame_size: u32 = default_settings_max_frame_size;
pub const max_initial_window_size: u32 = 2147483647;

//
// node_http2.h's HTTP2_SETTINGS list, the order Http2Settings::Init, Update and
// RefreshDefaults walk the settings in: each setting's buffer index, nghttp2 id and
// default.
//
pub const Http2Setting = struct { index: usize, id: i32, default: u32 };
pub const http2_settings = [_]Http2Setting{
    .{ .index = idx_settings_header_table_size, .id = nghttp2.settings_header_table_size, .default = default_settings_header_table_size },
    .{ .index = idx_settings_enable_push, .id = nghttp2.settings_enable_push, .default = default_settings_enable_push },
    .{ .index = idx_settings_max_concurrent_streams, .id = nghttp2.settings_max_concurrent_streams, .default = default_settings_max_concurrent_streams },
    .{ .index = idx_settings_initial_window_size, .id = nghttp2.settings_initial_window_size, .default = default_settings_initial_window_size },
    .{ .index = idx_settings_max_frame_size, .id = nghttp2.settings_max_frame_size, .default = default_settings_max_frame_size },
    .{ .index = idx_settings_max_header_list_size, .id = nghttp2.settings_max_header_list_size, .default = default_settings_max_header_list_size },
    .{ .index = idx_settings_enable_connect_protocol, .id = nghttp2.settings_enable_connect_protocol, .default = default_settings_enable_connect_protocol },
};

//
// node_http2.h's SessionUint8Fields and SessionBitfieldFlags, which Initialize defines
// on the binding: byte offsets into a session's SessionJSFields and bits of its bitfield.
//
const binding_numbers = [_]struct { name: []const u8, number: f64 }{
    .{ .name = "kBitfield", .number = 0 },
    .{ .name = "kSessionPriorityListenerCount", .number = 1 },
    .{ .name = "kSessionFrameErrorListenerCount", .number = 2 },
    .{ .name = "kSessionMaxInvalidFrames", .number = 4 },
    .{ .name = "kSessionMaxRejectedStreams", .number = 8 },
    .{ .name = "kSessionUint8FieldCount", .number = 12 },
    .{ .name = "kSessionHasRemoteSettingsListeners", .number = 0 },
    .{ .name = "kSessionRemoteSettingsIsUpToDate", .number = 1 },
    .{ .name = "kSessionHasPingListeners", .number = 2 },
    .{ .name = "kSessionHasAltsvcListeners", .number = 3 },
};

//
// node_http2.h's HTTP2_ERROR_CODES, the names Initialize puts in nameForErrorCode, indexed
// by the HTTP/2 error code.
//
pub const error_code_names = [_][]const u8{
    "NGHTTP2_NO_ERROR",           "NGHTTP2_PROTOCOL_ERROR",  "NGHTTP2_INTERNAL_ERROR",
    "NGHTTP2_FLOW_CONTROL_ERROR", "NGHTTP2_SETTINGS_TIMEOUT", "NGHTTP2_STREAM_CLOSED",
    "NGHTTP2_FRAME_SIZE_ERROR",   "NGHTTP2_REFUSED_STREAM",  "NGHTTP2_CANCEL",
    "NGHTTP2_COMPRESSION_ERROR",  "NGHTTP2_CONNECT_ERROR",   "NGHTTP2_ENHANCE_YOUR_CALM",
    "NGHTTP2_INADEQUATE_SECURITY", "NGHTTP2_HTTP_1_1_REQUIRED",
};

//
// One property of the binding's constants object: a number or a string, and whether
// Initialize defines it with NODE_DEFINE_HIDDEN_CONSTANT, which leaves it out of the
// enumerable keys (and so out of http2.constants' keys). Every one is read-only and not
// configurable.
//
pub const Constant = struct { name: []const u8, number: f64 = 0, text: ?[]const u8 = null, hidden: bool = false };

//
// The constants object node_http2.cc's Initialize makes, in its order:
// HTTP2_HIDDEN_CONSTANTS, HTTP2_CONSTANTS (which ends with HTTP2_ERROR_CODES),
// NGHTTP2_DEFAULT_WEIGHT, HTTP_KNOWN_HEADERS as HTTP2_HEADER_*, HTTP_KNOWN_METHODS as
// HTTP2_METHOD_* and HTTP_STATUS_CODES as HTTP_STATUS_*. The nghttp2 values are
// nghttp2.h 1.71.0's, which node-nghttp2.zig's constants match.
//
pub const constants_table = [_]Constant{
    .{ .name = "NGHTTP2_HCAT_REQUEST", .number = 0, .hidden = true },
    .{ .name = "NGHTTP2_HCAT_RESPONSE", .number = 1, .hidden = true },
    .{ .name = "NGHTTP2_HCAT_PUSH_RESPONSE", .number = 2, .hidden = true },
    .{ .name = "NGHTTP2_HCAT_HEADERS", .number = 3, .hidden = true },
    .{ .name = "NGHTTP2_NV_FLAG_NONE", .number = 0, .hidden = true },
    .{ .name = "NGHTTP2_NV_FLAG_NO_INDEX", .number = 1, .hidden = true },
    .{ .name = "NGHTTP2_ERR_DEFERRED", .number = -508, .hidden = true },
    .{ .name = "NGHTTP2_ERR_STREAM_ID_NOT_AVAILABLE", .number = -509, .hidden = true },
    .{ .name = "NGHTTP2_ERR_INVALID_ARGUMENT", .number = -501, .hidden = true },
    .{ .name = "NGHTTP2_ERR_STREAM_CLOSED", .number = -510, .hidden = true },
    .{ .name = "NGHTTP2_ERR_NOMEM", .number = -901, .hidden = true },
    .{ .name = "STREAM_OPTION_EMPTY_PAYLOAD", .number = 1, .hidden = true },
    .{ .name = "STREAM_OPTION_GET_TRAILERS", .number = 2, .hidden = true },
    .{ .name = "NGHTTP2_ERR_FRAME_SIZE_ERROR", .number = -522 },
    .{ .name = "NGHTTP2_SESSION_SERVER", .number = 0 },
    .{ .name = "NGHTTP2_SESSION_CLIENT", .number = 1 },
    .{ .name = "NGHTTP2_STREAM_STATE_IDLE", .number = 1 },
    .{ .name = "NGHTTP2_STREAM_STATE_OPEN", .number = 2 },
    .{ .name = "NGHTTP2_STREAM_STATE_RESERVED_LOCAL", .number = 3 },
    .{ .name = "NGHTTP2_STREAM_STATE_RESERVED_REMOTE", .number = 4 },
    .{ .name = "NGHTTP2_STREAM_STATE_HALF_CLOSED_LOCAL", .number = 5 },
    .{ .name = "NGHTTP2_STREAM_STATE_HALF_CLOSED_REMOTE", .number = 6 },
    .{ .name = "NGHTTP2_STREAM_STATE_CLOSED", .number = 7 },
    .{ .name = "NGHTTP2_FLAG_NONE", .number = 0 },
    .{ .name = "NGHTTP2_FLAG_END_STREAM", .number = 1 },
    .{ .name = "NGHTTP2_FLAG_END_HEADERS", .number = 4 },
    .{ .name = "NGHTTP2_FLAG_ACK", .number = 1 },
    .{ .name = "NGHTTP2_FLAG_PADDED", .number = 8 },
    .{ .name = "NGHTTP2_FLAG_PRIORITY", .number = 32 },
    .{ .name = "DEFAULT_SETTINGS_HEADER_TABLE_SIZE", .number = 4096 },
    .{ .name = "DEFAULT_SETTINGS_ENABLE_PUSH", .number = 1 },
    .{ .name = "DEFAULT_SETTINGS_MAX_CONCURRENT_STREAMS", .number = 4294967295 },
    .{ .name = "DEFAULT_SETTINGS_INITIAL_WINDOW_SIZE", .number = 65535 },
    .{ .name = "DEFAULT_SETTINGS_MAX_FRAME_SIZE", .number = 16384 },
    .{ .name = "DEFAULT_SETTINGS_MAX_HEADER_LIST_SIZE", .number = 65535 },
    .{ .name = "DEFAULT_SETTINGS_ENABLE_CONNECT_PROTOCOL", .number = 0 },
    .{ .name = "MAX_MAX_FRAME_SIZE", .number = 16777215 },
    .{ .name = "MIN_MAX_FRAME_SIZE", .number = 16384 },
    .{ .name = "MAX_INITIAL_WINDOW_SIZE", .number = 2147483647 },
    .{ .name = "NGHTTP2_SETTINGS_HEADER_TABLE_SIZE", .number = 1 },
    .{ .name = "NGHTTP2_SETTINGS_ENABLE_PUSH", .number = 2 },
    .{ .name = "NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS", .number = 3 },
    .{ .name = "NGHTTP2_SETTINGS_INITIAL_WINDOW_SIZE", .number = 4 },
    .{ .name = "NGHTTP2_SETTINGS_MAX_FRAME_SIZE", .number = 5 },
    .{ .name = "NGHTTP2_SETTINGS_MAX_HEADER_LIST_SIZE", .number = 6 },
    .{ .name = "NGHTTP2_SETTINGS_ENABLE_CONNECT_PROTOCOL", .number = 8 },
    .{ .name = "PADDING_STRATEGY_NONE", .number = 0 },
    .{ .name = "PADDING_STRATEGY_ALIGNED", .number = 1 },
    .{ .name = "PADDING_STRATEGY_MAX", .number = 2 },
    .{ .name = "PADDING_STRATEGY_CALLBACK", .number = 1 },
    .{ .name = "NGHTTP2_NO_ERROR", .number = 0 },
    .{ .name = "NGHTTP2_PROTOCOL_ERROR", .number = 1 },
    .{ .name = "NGHTTP2_INTERNAL_ERROR", .number = 2 },
    .{ .name = "NGHTTP2_FLOW_CONTROL_ERROR", .number = 3 },
    .{ .name = "NGHTTP2_SETTINGS_TIMEOUT", .number = 4 },
    .{ .name = "NGHTTP2_STREAM_CLOSED", .number = 5 },
    .{ .name = "NGHTTP2_FRAME_SIZE_ERROR", .number = 6 },
    .{ .name = "NGHTTP2_REFUSED_STREAM", .number = 7 },
    .{ .name = "NGHTTP2_CANCEL", .number = 8 },
    .{ .name = "NGHTTP2_COMPRESSION_ERROR", .number = 9 },
    .{ .name = "NGHTTP2_CONNECT_ERROR", .number = 10 },
    .{ .name = "NGHTTP2_ENHANCE_YOUR_CALM", .number = 11 },
    .{ .name = "NGHTTP2_INADEQUATE_SECURITY", .number = 12 },
    .{ .name = "NGHTTP2_HTTP_1_1_REQUIRED", .number = 13 },
    .{ .name = "NGHTTP2_DEFAULT_WEIGHT", .number = 16 },
    .{ .name = "HTTP2_HEADER_STATUS", .text = ":status" },
    .{ .name = "HTTP2_HEADER_METHOD", .text = ":method" },
    .{ .name = "HTTP2_HEADER_AUTHORITY", .text = ":authority" },
    .{ .name = "HTTP2_HEADER_SCHEME", .text = ":scheme" },
    .{ .name = "HTTP2_HEADER_PATH", .text = ":path" },
    .{ .name = "HTTP2_HEADER_PROTOCOL", .text = ":protocol" },
    .{ .name = "HTTP2_HEADER_ACCEPT_ENCODING", .text = "accept-encoding" },
    .{ .name = "HTTP2_HEADER_ACCEPT_LANGUAGE", .text = "accept-language" },
    .{ .name = "HTTP2_HEADER_ACCEPT_RANGES", .text = "accept-ranges" },
    .{ .name = "HTTP2_HEADER_ACCEPT", .text = "accept" },
    .{ .name = "HTTP2_HEADER_ACCESS_CONTROL_ALLOW_CREDENTIALS", .text = "access-control-allow-credentials" },
    .{ .name = "HTTP2_HEADER_ACCESS_CONTROL_ALLOW_HEADERS", .text = "access-control-allow-headers" },
    .{ .name = "HTTP2_HEADER_ACCESS_CONTROL_ALLOW_METHODS", .text = "access-control-allow-methods" },
    .{ .name = "HTTP2_HEADER_ACCESS_CONTROL_ALLOW_ORIGIN", .text = "access-control-allow-origin" },
    .{ .name = "HTTP2_HEADER_ACCESS_CONTROL_EXPOSE_HEADERS", .text = "access-control-expose-headers" },
    .{ .name = "HTTP2_HEADER_ACCESS_CONTROL_REQUEST_HEADERS", .text = "access-control-request-headers" },
    .{ .name = "HTTP2_HEADER_ACCESS_CONTROL_REQUEST_METHOD", .text = "access-control-request-method" },
    .{ .name = "HTTP2_HEADER_AGE", .text = "age" },
    .{ .name = "HTTP2_HEADER_AUTHORIZATION", .text = "authorization" },
    .{ .name = "HTTP2_HEADER_CACHE_CONTROL", .text = "cache-control" },
    .{ .name = "HTTP2_HEADER_CONNECTION", .text = "connection" },
    .{ .name = "HTTP2_HEADER_CONTENT_DISPOSITION", .text = "content-disposition" },
    .{ .name = "HTTP2_HEADER_CONTENT_ENCODING", .text = "content-encoding" },
    .{ .name = "HTTP2_HEADER_CONTENT_LENGTH", .text = "content-length" },
    .{ .name = "HTTP2_HEADER_CONTENT_TYPE", .text = "content-type" },
    .{ .name = "HTTP2_HEADER_COOKIE", .text = "cookie" },
    .{ .name = "HTTP2_HEADER_DATE", .text = "date" },
    .{ .name = "HTTP2_HEADER_ETAG", .text = "etag" },
    .{ .name = "HTTP2_HEADER_FORWARDED", .text = "forwarded" },
    .{ .name = "HTTP2_HEADER_HOST", .text = "host" },
    .{ .name = "HTTP2_HEADER_IF_MODIFIED_SINCE", .text = "if-modified-since" },
    .{ .name = "HTTP2_HEADER_IF_NONE_MATCH", .text = "if-none-match" },
    .{ .name = "HTTP2_HEADER_IF_RANGE", .text = "if-range" },
    .{ .name = "HTTP2_HEADER_LAST_MODIFIED", .text = "last-modified" },
    .{ .name = "HTTP2_HEADER_LINK", .text = "link" },
    .{ .name = "HTTP2_HEADER_LOCATION", .text = "location" },
    .{ .name = "HTTP2_HEADER_RANGE", .text = "range" },
    .{ .name = "HTTP2_HEADER_REFERER", .text = "referer" },
    .{ .name = "HTTP2_HEADER_SERVER", .text = "server" },
    .{ .name = "HTTP2_HEADER_SET_COOKIE", .text = "set-cookie" },
    .{ .name = "HTTP2_HEADER_STRICT_TRANSPORT_SECURITY", .text = "strict-transport-security" },
    .{ .name = "HTTP2_HEADER_TRANSFER_ENCODING", .text = "transfer-encoding" },
    .{ .name = "HTTP2_HEADER_TE", .text = "te" },
    .{ .name = "HTTP2_HEADER_UPGRADE_INSECURE_REQUESTS", .text = "upgrade-insecure-requests" },
    .{ .name = "HTTP2_HEADER_UPGRADE", .text = "upgrade" },
    .{ .name = "HTTP2_HEADER_USER_AGENT", .text = "user-agent" },
    .{ .name = "HTTP2_HEADER_VARY", .text = "vary" },
    .{ .name = "HTTP2_HEADER_X_CONTENT_TYPE_OPTIONS", .text = "x-content-type-options" },
    .{ .name = "HTTP2_HEADER_X_FRAME_OPTIONS", .text = "x-frame-options" },
    .{ .name = "HTTP2_HEADER_KEEP_ALIVE", .text = "keep-alive" },
    .{ .name = "HTTP2_HEADER_PROXY_CONNECTION", .text = "proxy-connection" },
    .{ .name = "HTTP2_HEADER_X_XSS_PROTECTION", .text = "x-xss-protection" },
    .{ .name = "HTTP2_HEADER_ALT_SVC", .text = "alt-svc" },
    .{ .name = "HTTP2_HEADER_CONTENT_SECURITY_POLICY", .text = "content-security-policy" },
    .{ .name = "HTTP2_HEADER_EARLY_DATA", .text = "early-data" },
    .{ .name = "HTTP2_HEADER_EXPECT_CT", .text = "expect-ct" },
    .{ .name = "HTTP2_HEADER_ORIGIN", .text = "origin" },
    .{ .name = "HTTP2_HEADER_PURPOSE", .text = "purpose" },
    .{ .name = "HTTP2_HEADER_TIMING_ALLOW_ORIGIN", .text = "timing-allow-origin" },
    .{ .name = "HTTP2_HEADER_X_FORWARDED_FOR", .text = "x-forwarded-for" },
    .{ .name = "HTTP2_HEADER_PRIORITY", .text = "priority" },
    .{ .name = "HTTP2_HEADER_ACCEPT_CHARSET", .text = "accept-charset" },
    .{ .name = "HTTP2_HEADER_ACCESS_CONTROL_MAX_AGE", .text = "access-control-max-age" },
    .{ .name = "HTTP2_HEADER_ALLOW", .text = "allow" },
    .{ .name = "HTTP2_HEADER_CONTENT_LANGUAGE", .text = "content-language" },
    .{ .name = "HTTP2_HEADER_CONTENT_LOCATION", .text = "content-location" },
    .{ .name = "HTTP2_HEADER_CONTENT_MD5", .text = "content-md5" },
    .{ .name = "HTTP2_HEADER_CONTENT_RANGE", .text = "content-range" },
    .{ .name = "HTTP2_HEADER_DNT", .text = "dnt" },
    .{ .name = "HTTP2_HEADER_EXPECT", .text = "expect" },
    .{ .name = "HTTP2_HEADER_EXPIRES", .text = "expires" },
    .{ .name = "HTTP2_HEADER_FROM", .text = "from" },
    .{ .name = "HTTP2_HEADER_IF_MATCH", .text = "if-match" },
    .{ .name = "HTTP2_HEADER_IF_UNMODIFIED_SINCE", .text = "if-unmodified-since" },
    .{ .name = "HTTP2_HEADER_MAX_FORWARDS", .text = "max-forwards" },
    .{ .name = "HTTP2_HEADER_PREFER", .text = "prefer" },
    .{ .name = "HTTP2_HEADER_PROXY_AUTHENTICATE", .text = "proxy-authenticate" },
    .{ .name = "HTTP2_HEADER_PROXY_AUTHORIZATION", .text = "proxy-authorization" },
    .{ .name = "HTTP2_HEADER_REFRESH", .text = "refresh" },
    .{ .name = "HTTP2_HEADER_RETRY_AFTER", .text = "retry-after" },
    .{ .name = "HTTP2_HEADER_TRAILER", .text = "trailer" },
    .{ .name = "HTTP2_HEADER_TK", .text = "tk" },
    .{ .name = "HTTP2_HEADER_VIA", .text = "via" },
    .{ .name = "HTTP2_HEADER_WARNING", .text = "warning" },
    .{ .name = "HTTP2_HEADER_WWW_AUTHENTICATE", .text = "www-authenticate" },
    .{ .name = "HTTP2_HEADER_HTTP2_SETTINGS", .text = "http2-settings" },
    .{ .name = "HTTP2_METHOD_ACL", .text = "ACL" },
    .{ .name = "HTTP2_METHOD_BASELINE_CONTROL", .text = "BASELINE-CONTROL" },
    .{ .name = "HTTP2_METHOD_BIND", .text = "BIND" },
    .{ .name = "HTTP2_METHOD_CHECKIN", .text = "CHECKIN" },
    .{ .name = "HTTP2_METHOD_CHECKOUT", .text = "CHECKOUT" },
    .{ .name = "HTTP2_METHOD_CONNECT", .text = "CONNECT" },
    .{ .name = "HTTP2_METHOD_COPY", .text = "COPY" },
    .{ .name = "HTTP2_METHOD_DELETE", .text = "DELETE" },
    .{ .name = "HTTP2_METHOD_GET", .text = "GET" },
    .{ .name = "HTTP2_METHOD_HEAD", .text = "HEAD" },
    .{ .name = "HTTP2_METHOD_LABEL", .text = "LABEL" },
    .{ .name = "HTTP2_METHOD_LINK", .text = "LINK" },
    .{ .name = "HTTP2_METHOD_LOCK", .text = "LOCK" },
    .{ .name = "HTTP2_METHOD_MERGE", .text = "MERGE" },
    .{ .name = "HTTP2_METHOD_MKACTIVITY", .text = "MKACTIVITY" },
    .{ .name = "HTTP2_METHOD_MKCALENDAR", .text = "MKCALENDAR" },
    .{ .name = "HTTP2_METHOD_MKCOL", .text = "MKCOL" },
    .{ .name = "HTTP2_METHOD_MKREDIRECTREF", .text = "MKREDIRECTREF" },
    .{ .name = "HTTP2_METHOD_MKWORKSPACE", .text = "MKWORKSPACE" },
    .{ .name = "HTTP2_METHOD_MOVE", .text = "MOVE" },
    .{ .name = "HTTP2_METHOD_OPTIONS", .text = "OPTIONS" },
    .{ .name = "HTTP2_METHOD_ORDERPATCH", .text = "ORDERPATCH" },
    .{ .name = "HTTP2_METHOD_PATCH", .text = "PATCH" },
    .{ .name = "HTTP2_METHOD_POST", .text = "POST" },
    .{ .name = "HTTP2_METHOD_PRI", .text = "PRI" },
    .{ .name = "HTTP2_METHOD_PROPFIND", .text = "PROPFIND" },
    .{ .name = "HTTP2_METHOD_PROPPATCH", .text = "PROPPATCH" },
    .{ .name = "HTTP2_METHOD_PUT", .text = "PUT" },
    .{ .name = "HTTP2_METHOD_REBIND", .text = "REBIND" },
    .{ .name = "HTTP2_METHOD_REPORT", .text = "REPORT" },
    .{ .name = "HTTP2_METHOD_SEARCH", .text = "SEARCH" },
    .{ .name = "HTTP2_METHOD_TRACE", .text = "TRACE" },
    .{ .name = "HTTP2_METHOD_UNBIND", .text = "UNBIND" },
    .{ .name = "HTTP2_METHOD_UNCHECKOUT", .text = "UNCHECKOUT" },
    .{ .name = "HTTP2_METHOD_UNLINK", .text = "UNLINK" },
    .{ .name = "HTTP2_METHOD_UNLOCK", .text = "UNLOCK" },
    .{ .name = "HTTP2_METHOD_UPDATE", .text = "UPDATE" },
    .{ .name = "HTTP2_METHOD_UPDATEREDIRECTREF", .text = "UPDATEREDIRECTREF" },
    .{ .name = "HTTP2_METHOD_VERSION_CONTROL", .text = "VERSION-CONTROL" },
    .{ .name = "HTTP_STATUS_CONTINUE", .number = 100 },
    .{ .name = "HTTP_STATUS_SWITCHING_PROTOCOLS", .number = 101 },
    .{ .name = "HTTP_STATUS_PROCESSING", .number = 102 },
    .{ .name = "HTTP_STATUS_EARLY_HINTS", .number = 103 },
    .{ .name = "HTTP_STATUS_OK", .number = 200 },
    .{ .name = "HTTP_STATUS_CREATED", .number = 201 },
    .{ .name = "HTTP_STATUS_ACCEPTED", .number = 202 },
    .{ .name = "HTTP_STATUS_NON_AUTHORITATIVE_INFORMATION", .number = 203 },
    .{ .name = "HTTP_STATUS_NO_CONTENT", .number = 204 },
    .{ .name = "HTTP_STATUS_RESET_CONTENT", .number = 205 },
    .{ .name = "HTTP_STATUS_PARTIAL_CONTENT", .number = 206 },
    .{ .name = "HTTP_STATUS_MULTI_STATUS", .number = 207 },
    .{ .name = "HTTP_STATUS_ALREADY_REPORTED", .number = 208 },
    .{ .name = "HTTP_STATUS_IM_USED", .number = 226 },
    .{ .name = "HTTP_STATUS_MULTIPLE_CHOICES", .number = 300 },
    .{ .name = "HTTP_STATUS_MOVED_PERMANENTLY", .number = 301 },
    .{ .name = "HTTP_STATUS_FOUND", .number = 302 },
    .{ .name = "HTTP_STATUS_SEE_OTHER", .number = 303 },
    .{ .name = "HTTP_STATUS_NOT_MODIFIED", .number = 304 },
    .{ .name = "HTTP_STATUS_USE_PROXY", .number = 305 },
    .{ .name = "HTTP_STATUS_TEMPORARY_REDIRECT", .number = 307 },
    .{ .name = "HTTP_STATUS_PERMANENT_REDIRECT", .number = 308 },
    .{ .name = "HTTP_STATUS_BAD_REQUEST", .number = 400 },
    .{ .name = "HTTP_STATUS_UNAUTHORIZED", .number = 401 },
    .{ .name = "HTTP_STATUS_PAYMENT_REQUIRED", .number = 402 },
    .{ .name = "HTTP_STATUS_FORBIDDEN", .number = 403 },
    .{ .name = "HTTP_STATUS_NOT_FOUND", .number = 404 },
    .{ .name = "HTTP_STATUS_METHOD_NOT_ALLOWED", .number = 405 },
    .{ .name = "HTTP_STATUS_NOT_ACCEPTABLE", .number = 406 },
    .{ .name = "HTTP_STATUS_PROXY_AUTHENTICATION_REQUIRED", .number = 407 },
    .{ .name = "HTTP_STATUS_REQUEST_TIMEOUT", .number = 408 },
    .{ .name = "HTTP_STATUS_CONFLICT", .number = 409 },
    .{ .name = "HTTP_STATUS_GONE", .number = 410 },
    .{ .name = "HTTP_STATUS_LENGTH_REQUIRED", .number = 411 },
    .{ .name = "HTTP_STATUS_PRECONDITION_FAILED", .number = 412 },
    .{ .name = "HTTP_STATUS_PAYLOAD_TOO_LARGE", .number = 413 },
    .{ .name = "HTTP_STATUS_URI_TOO_LONG", .number = 414 },
    .{ .name = "HTTP_STATUS_UNSUPPORTED_MEDIA_TYPE", .number = 415 },
    .{ .name = "HTTP_STATUS_RANGE_NOT_SATISFIABLE", .number = 416 },
    .{ .name = "HTTP_STATUS_EXPECTATION_FAILED", .number = 417 },
    .{ .name = "HTTP_STATUS_TEAPOT", .number = 418 },
    .{ .name = "HTTP_STATUS_MISDIRECTED_REQUEST", .number = 421 },
    .{ .name = "HTTP_STATUS_UNPROCESSABLE_ENTITY", .number = 422 },
    .{ .name = "HTTP_STATUS_LOCKED", .number = 423 },
    .{ .name = "HTTP_STATUS_FAILED_DEPENDENCY", .number = 424 },
    .{ .name = "HTTP_STATUS_TOO_EARLY", .number = 425 },
    .{ .name = "HTTP_STATUS_UPGRADE_REQUIRED", .number = 426 },
    .{ .name = "HTTP_STATUS_PRECONDITION_REQUIRED", .number = 428 },
    .{ .name = "HTTP_STATUS_TOO_MANY_REQUESTS", .number = 429 },
    .{ .name = "HTTP_STATUS_REQUEST_HEADER_FIELDS_TOO_LARGE", .number = 431 },
    .{ .name = "HTTP_STATUS_UNAVAILABLE_FOR_LEGAL_REASONS", .number = 451 },
    .{ .name = "HTTP_STATUS_INTERNAL_SERVER_ERROR", .number = 500 },
    .{ .name = "HTTP_STATUS_NOT_IMPLEMENTED", .number = 501 },
    .{ .name = "HTTP_STATUS_BAD_GATEWAY", .number = 502 },
    .{ .name = "HTTP_STATUS_SERVICE_UNAVAILABLE", .number = 503 },
    .{ .name = "HTTP_STATUS_GATEWAY_TIMEOUT", .number = 504 },
    .{ .name = "HTTP_STATUS_HTTP_VERSION_NOT_SUPPORTED", .number = 505 },
    .{ .name = "HTTP_STATUS_VARIANT_ALSO_NEGOTIATES", .number = 506 },
    .{ .name = "HTTP_STATUS_INSUFFICIENT_STORAGE", .number = 507 },
    .{ .name = "HTTP_STATUS_LOOP_DETECTED", .number = 508 },
    .{ .name = "HTTP_STATUS_BANDWIDTH_LIMIT_EXCEEDED", .number = 509 },
    .{ .name = "HTTP_STATUS_NOT_EXTENDED", .number = 510 },
    .{ .name = "HTTP_STATUS_NETWORK_AUTHENTICATION_REQUIRED", .number = 511 },
};

//
// The pseudo-headers HTTP/2 defines, util.js's kValidPseudoHeaders.
//
const valid_pseudo_headers = [_][]const u8{ ":status", ":method", ":authority", ":scheme", ":path", ":protocol" };

//
// The header fields that may hold one value only, util.js's kSingleValueFields.
//
const single_value_fields = [_][]const u8{
    ":status",                          ":method",                       ":authority",
    ":scheme",                          ":path",                         ":protocol",
    "access-control-allow-credentials", "access-control-max-age",        "access-control-request-method",
    "age",                              "authorization",                 "content-language",
    "content-length",                   "content-location",              "content-md5",
    "content-range",                    "content-type",                  "date",
    "dnt",                              "etag",                          "expires",
    "from",                             "host",                          "if-match",
    "if-modified-since",                "if-none-match",                 "if-range",
    "if-unmodified-since",              "last-modified",                 "location",
    "max-forwards",                     "proxy-authorization",           "range",
    "referer",                          "retry-after",                   "tk",
    "upgrade-insecure-requests",        "user-agent",                    "x-content-type-options",
};

//
// The methods that give a request payload no meaning, util.js's kNoPayloadMethods.
//
const no_payload_methods = [_][]const u8{ "DELETE", "GET", "HEAD" };

//
// The pattern of validators.js's linkValueRegExp, which checks a Link header value
// (RFC 8288 section 3): a regular expression's source, not code.
//
const link_value_pattern = "^(?:<[^>\\r\\n]*>)(?:\\s*;\\s*[^;\"\\s]+(?:=(\")?[^;\"\\s]*\\1)?)*$";

//
// The message validateLinkHeaderFormat and validateLinkHeaderValue give.
//
const link_format_message = "must be an array or string of format \"</styles.css>; rel=preload; as=style\"";

//
// Returns the number value of `held`.
//
fn number(held: f64) Value {
    return value_module.from_number(held);
}

//
// Returns the number value of the unsigned integer `held`.
//
fn number_of(held: anytype) Value {
    return value_module.from_number(@floatFromInt(held));
}

//
// Returns property `name` of `target` as reading it in JavaScript does, converting a
// primitive to its wrapper and throwing for null and undefined.
//
fn get(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    return conversions.get_value_property(rt, target, define.key_of(rt, name));
}

//
// Returns `target[key]` for a key value of any type, as a computed member read does.
//
fn get_key(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    if (value_module.is_nullish(target)) {
        return conversions.get_value_property(rt, target, try conversions.to_property_key(rt, key));
    }
    const property_key = try conversions.to_property_key(rt, key);
    return conversions.get_value_property(rt, target, property_key);
}

//
// Returns `target[index]`.
//
fn get_index(rt: *Runtime, target: Value, index: f64) Thrown!Value {
    return get_key(rt, target, number(index));
}

//
// Assigns `target[key] = value` as strict-mode code does: an object takes the property,
// and a primitive throws the TypeError V8 throws.
//
fn put_key(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    const property_key = try conversions.to_property_key(rt, key);
    if (!value_module.is_object(target)) {
        if (value_module.is_nullish(target)) {
            return errors.throw_property_of_nullish(rt, target, property_key, "set");
        }
        return errors.throw_type_error(rt, "Cannot create property on a primitive value");
    }
    try object.set_property(rt, target, property_key, value);
}

//
// Assigns `target.name = value`.
//
fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    return put_key(rt, target, text(rt, name), value);
}

//
// Throws V8's TypeError for calling what is not a function, naming the call's
// `expression` as the source wrote it.
//
fn throw_not_function(rt: *Runtime, expression: []const u8) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, expression);
    errors.append_text(rt, &message, " is not a function");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Calls method `name` of `target` with `arguments`, as `target.name(...)` does, reading
// the method from the value so a program that changed it is called, as in node's
// JavaScript. `expression` names the call for the TypeError a non-function gives.
//
fn invoke(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value, expression: []const u8) Thrown!Value {
    const method = try get(rt, target, name);
    if (!object.is_callable(method)) {
        return throw_not_function(rt, expression);
    }
    return function.call(rt, method, target, arguments);
}

//
// Converts `value` with String(value): a symbol gives its descriptive string and
// anything else is converted with ToString.
//
fn string_of(rt: *Runtime, value: Value) Thrown!Value {
    if (value_module.is_symbol(value)) {
        return symbol_builtins.symbol_descriptive_string(rt, value);
    }
    return conversions.to_string(rt, value);
}

//
// Converts `value` as a template substitution does, so a symbol throws.
//
fn template_of(rt: *Runtime, value: Value) Thrown!Value {
    return conversions.to_string(rt, value);
}

//
// Joins the string values `pieces`.
//
fn join(rt: *Runtime, pieces: []const Value) Thrown!Value {
    assert(pieces.len > 0);
    var joined = pieces[0];
    for (pieces[1..]) |piece| {
        joined = try string.concat(rt, joined, piece);
    }
    return joined;
}

//
// Returns `left === right`.
//
fn strict_equal(rt: *Runtime, left: Value, right: Value) bool {
    return operators.strictly_equal(rt, left, right);
}

//
// Returns whether `value` is the string `bytes`.
//
fn is_text(rt: *Runtime, value: Value, bytes: []const u8) bool {
    return value_module.is_string(value) and string.equals_latin1(rt, value, bytes);
}

//
// Returns whether a SafeSet of the strings `set` has `value`, as Set.prototype.has does.
//
fn set_has(rt: *Runtime, set: []const []const u8, value: Value) bool {
    if (!value_module.is_string(value)) {
        return false;
    }
    for (set) |entry| {
        if (string.equals_latin1(rt, value, entry)) {
            return true;
        }
    }
    return false;
}

//
// Returns `typeof value === "number"`.
//
fn is_number(value: Value) bool {
    return value_module.is_number(value);
}

//
// Returns the number of a value known to be a number.
//
fn number_value(value: Value) f64 {
    assert(value_module.is_number(value));
    return value_module.to_number_unchecked(value);
}

//
// Returns `typeof value === "object"`: an object that is not a function, or null.
//
fn is_typeof_object(value: Value) bool {
    return value == null_value or node_shared.has_object_type(value);
}

//
// ArrayIsArray(value), throwing for a revoked proxy as IsArray does.
//
fn is_array(rt: *Runtime, value: Value) Thrown!bool {
    return object.is_array_or_throw(rt, value);
}

//
// Returns NumberIsInteger(value) for a number.
//
fn is_integer(held: f64) bool {
    if (std.math.isNan(held) or std.math.isInf(held)) {
        return false;
    }
    return @trunc(held) == held;
}

//
// ToUint32 of a number: what storing it in a Uint32Array keeps.
//
fn uint32_of_number(held: f64) u32 {
    if (std.math.isNan(held) or std.math.isInf(held)) {
        return 0;
    }
    const modulo = @mod(@trunc(held), 4294967296.0);
    assert(modulo >= 0 and modulo < 4294967296.0);
    return @intFromFloat(modulo);
}

//
// What `buffer[index] = value` stores in a Uint32Array: ToNumber of the value, then
// ToUint32.
//
fn uint32_of(rt: *Runtime, value: Value) Thrown!u32 {
    return uint32_of_number(try conversions.to_number(rt, value));
}

//
// MathMax(1, value): NaN when the value converts to NaN, and otherwise the larger.
//
fn math_max_one(rt: *Runtime, value: Value) Thrown!f64 {
    const held = try conversions.to_number(rt, value);
    if (std.math.isNan(held)) {
        return held;
    }
    return @max(1, held);
}

//
// Returns a JavaScript relational comparison's number for `value`, as `a > b` with a
// number on the other side converts it. Lengths and limits util.js compares are numbers.
//
fn relational_number(rt: *Runtime, value: Value) Thrown!f64 {
    return conversions.to_number(rt, value);
}

//
// Makes an object literal: a plain object with the data properties `names` and
// `values`, in order.
//
fn literal(rt: *Runtime, names: []const []const u8, values: []const Value) Thrown!Value {
    assert(names.len == values.len);
    const made = object.create_plain_object(rt);
    for (names, values) |name, held| {
        try object.create_data_property_or_throw(rt, made, define.key_of(rt, name), held);
    }
    return made;
}

//
// Makes a function as a function declaration makes one: constructible, with a prototype
// object, holding the state in its first slot.
//
fn make_declared(rt: *Runtime, comptime body: define.NativeBody, name: []const u8, length: u32, state: Value) Value {
    return node_shared.make_plain_function(rt, body, name, length, state);
}

//
// Makes a function as an arrow function or a method is made: not constructible and
// without a prototype, holding the state in its first slot. node's C++ functions,
// which SetMethod makes, are these too.
//
fn make_arrow(rt: *Runtime, comptime body: define.NativeBody, name: []const u8, length: u32, state: Value) Value {
    assert(value_module.is_object(state));
    const made = define.create_function(rt, body, text(rt, name), length);
    define.slots_of(made)[0] = state;
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Makes what node's hideStackFrames(fn) returns for an anonymous arrow function `fn` of
// `length` parameters: a plain function named wrappedFn, of no parameters, holding the
// arrow as its withoutStackTrace property. Both run `body`, since the wrapper only calls
// the arrow and jsn hides no stack frames.
//
fn make_wrapped(rt: *Runtime, comptime body: define.NativeBody, length: u32, state: Value) Value {
    const inner = make_arrow(rt, body, "", length, state);
    const wrapped = make_declared(rt, body, "wrappedFn", 0, state);
    node_shared.define_data(rt, wrapped, "withoutStackTrace", inner, attribute.default_data);
    return wrapped;
}

//
// Throws node's coded error `name`, constructed with `arguments`.
//
fn throw_coded(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown {
    const constructor = try node_shared.state_get(rt, state, name);
    return node_shared.throw_node_error(rt, constructor, arguments);
}

//
// Throws `new ERR_HTTP2_INVALID_SETTING_VALUE.RangeError(...arguments)`.
//
fn throw_setting_range(rt: *Runtime, state: Value, arguments: []const Value) Thrown {
    const constructor = try node_shared.state_get(rt, state, "ERR_HTTP2_INVALID_SETTING_VALUE");
    const range = try node_shared.property(rt, constructor, "RangeError");
    return node_shared.throw_node_error(rt, range, arguments);
}

//
// Returns the binding object setup_util made, standing for internalBinding('http2').
//
fn binding_of(rt: *Runtime, state: Value) Value {
    const binding = node_shared.state_get(rt, state, "binding") catch unreachable;
    assert(value_module.is_object(binding));
    return binding;
}

//
// Returns the live elements of the typed array `typed`, whose elements are `T`s.
//
fn elements_of(comptime T: type, typed: Value) []T {
    const view = typed_array_object.typed_array_of(typed);
    const bytes = typed_array_buffer.bytes_of(typed_array_object.viewed_buffer(view));
    const length = typed_array_object.length_of(view);
    assert(view.byte_offset + length * @sizeOf(T) <= bytes.len);
    const start: [*]T = @ptrCast(@alignCast(bytes.ptr + view.byte_offset));
    return start[0..length];
}

//
// Returns the live elements of the binding's typed array `name`.
//
fn binding_elements(comptime T: type, rt: *Runtime, state: Value, name: []const u8) []T {
    const binding = binding_of(rt, state);
    const typed = object.get_property(rt, binding, define.key_of(rt, name)) catch unreachable;
    return elements_of(T, typed);
}

//
// The live elements of the binding's settingsBuffer, Http2State's settings_buffer:
// settings_buffer_length elements laid out as the idx_settings_ constants say. The
// buffer never moves, so the slice stays good while the binding lives.
//
pub fn settings_buffer(rt: *Runtime, state: Value) []u32 {
    const elements = binding_elements(u32, rt, state, "settingsBuffer");
    assert(elements.len == settings_buffer_length);
    return elements;
}

//
// The live elements of the binding's optionsBuffer, Http2State's options_buffer.
//
pub fn options_buffer(rt: *Runtime, state: Value) []u32 {
    const elements = binding_elements(u32, rt, state, "optionsBuffer");
    assert(elements.len == options_buffer_length);
    return elements;
}

//
// The live elements of the binding's sessionState, Http2State's session_state_buffer.
//
pub fn session_state(rt: *Runtime, state: Value) []f64 {
    const elements = binding_elements(f64, rt, state, "sessionState");
    assert(elements.len == idx_session_state_count);
    return elements;
}

//
// The live elements of the binding's streamState, Http2State's stream_state_buffer.
//
pub fn stream_state(rt: *Runtime, state: Value) []f64 {
    const elements = binding_elements(f64, rt, state, "streamState");
    assert(elements.len == idx_stream_state_count);
    return elements;
}

//
// The live elements of the binding's streamStats, Http2State's stream_stats_buffer.
//
pub fn stream_stats(rt: *Runtime, state: Value) []f64 {
    const elements = binding_elements(f64, rt, state, "streamStats");
    assert(elements.len == idx_stream_stats_count);
    return elements;
}

//
// The live elements of the binding's sessionStats, Http2State's session_stats_buffer.
//
pub fn session_stats(rt: *Runtime, state: Value) []f64 {
    const elements = binding_elements(f64, rt, state, "sessionStats");
    assert(elements.len == idx_session_stats_count);
    return elements;
}

//
// Http2Settings::Init: fills `entries` with the SETTINGS the settings buffer describes,
// the standard settings whose flag bits are set in HTTP2_SETTINGS order and then the
// custom settings, and returns how many it filled. Node's C++ trusts the count of custom
// settings JavaScript wrote, which util.js keeps at MAX_ADDITIONAL_SETTINGS or fewer; it
// is clamped to that here so a wrong count cannot write past `entries`.
//
pub fn settings_entries(
    rt: *Runtime,
    state: Value,
    entries: *[idx_settings_count + max_additional_settings]nghttp2.SettingsEntry,
) usize {
    const buffer = settings_buffer(rt, state);
    const flags = buffer[idx_settings_count];
    var count: usize = 0;
    for (http2_settings) |setting| {
        if (flags & (@as(u32, 1) << @intCast(setting.index)) != 0) {
            entries[count] = .{ .settings_id = setting.id, .value = buffer[setting.index] };
            count += 1;
        }
    }
    const additional = @min(buffer[idx_settings_count + 1], max_additional_settings);
    const offset = idx_settings_count + 1 + 1;
    var index: usize = 0;
    while (index < additional) : (index += 1) {
        const key = buffer[offset + index * 2 + 0];
        const held = buffer[offset + index * 2 + 1];
        entries[count] = .{ .settings_id = @bitCast(key), .value = held };
        count += 1;
    }
    assert(count <= entries.len);
    return count;
}

//
// Http2Settings::RefreshDefaults: writes every standard setting's default into the
// settings buffer, sets every flag bit and clears the custom settings.
//
pub fn refresh_defaults(rt: *Runtime, state: Value) void {
    const buffer = settings_buffer(rt, state);
    var flags: u32 = 0;
    for (http2_settings) |setting| {
        buffer[setting.index] = setting.default;
        flags |= @as(u32, 1) << @intCast(setting.index);
    }
    buffer[idx_settings_count] = flags;
    buffer[idx_settings_count + 1] = 0;
}

//
// binding.refreshDefaultSettings(): node_http2.cc's RefreshDefaultSettings.
//
pub fn refresh_default_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    refresh_defaults(rt, node_shared.state_of(call));
    return undefined_value;
}

//
// binding.packSettings(): node_http2.cc's PackSettings, Http2Settings::Pack: a Buffer
// holding the SETTINGS frame payload the settings buffer describes, six bytes a setting,
// or undefined when nghttp2_pack_settings_payload refuses a value.
//
pub fn pack_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var entries: [idx_settings_count + max_additional_settings]nghttp2.SettingsEntry = undefined;
    const count = settings_entries(rt, state, &entries);
    const fast_buffer = try node_shared.state_get(rt, state, "FastBuffer");
    const made = try function.construct(rt, fast_buffer, &.{number_of(count * 6)}, fast_buffer);
    const bytes = elements_of(u8, made);
    assert(bytes.len == count * 6);
    if (nghttp2.pack_settings_payload(bytes, entries[0..count]) < 0) {
        return undefined_value;
    }
    return made;
}

//
// What V8's Value::Uint32Value gives node's HttpErrorString for `value`: ToUint32 of a
// number, and for any other value ToNumber first, where V8's Object::ConvertToUint32
// turns a small integer (a Smi: an integer from -2^31 to 2^31 - 1 other than -0) at or
// below zero into 0, so the string "-501" gives 0 where the number -501 gives
// 4294966795.
//
fn uint32_value(rt: *Runtime, value: Value) Thrown!u32 {
    if (is_number(value)) {
        return uint32_of_number(number_value(value));
    }
    const held = try conversions.to_number(rt, value);
    if (is_integer(held) and held >= -2147483648.0 and held <= 0) {
        return 0;
    }
    return uint32_of_number(held);
}

//
// binding.nghttp2ErrorString(code): node_http2.cc's HttpErrorString, the message
// nghttp2_strerror gives for the code, read as a uint32 and passed on as an int.
//
pub fn nghttp2_error_string_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const code = try uint32_value(rt, argument(call, 0));
    const signed: i32 = @bitCast(code);
    return text(rt, nghttp2.strerror(signed));
}

//
// Makes the binding's constants object, as Initialize does.
//
fn make_constants(rt: *Runtime) Value {
    const made = object.create_plain_object(rt);
    for (constants_table) |entry| {
        var held = number(entry.number);
        if (entry.text) |bytes| {
            held = text(rt, bytes);
        }
        var attributes: u64 = attribute.enumerable;
        if (entry.hidden) {
            attributes = 0;
        }
        node_shared.define_data(rt, made, entry.name, held, attributes);
    }
    return made;
}

//
// Defines a typed array view of `element_type` over the root buffer on the binding, as
// Initialize's SET_STATE_TYPEDARRAY defines each of Http2State's aliased buffers.
//
fn define_view(
    rt: *Runtime,
    binding: Value,
    name: []const u8,
    element_type: typed_array_elements.ElementType,
    buffer: Value,
    byte_offset: u64,
    length: u64,
) void {
    const prototype = switch (element_type) {
        .float64 => runtime_state.intrinsic(rt, .float64_array_prototype),
        .uint32 => runtime_state.intrinsic(rt, .uint32_array_prototype),
        else => unreachable,
    };
    const made = typed_array_object.create_typed_array(rt, prototype, element_type, buffer, byte_offset, length, false);
    node_shared.define_data(rt, binding, name, made, attribute.default_data);
}

//
// Makes the session-less part of internalBinding('http2') as node_http2.cc's Initialize
// makes it: the six buffers over one root buffer, the SessionUint8Fields and
// SessionBitfieldFlags numbers, nghttp2ErrorString, refreshDefaultSettings, packSettings,
// nameForErrorCode and the constants object, in Initialize's order.
//
fn make_binding(rt: *Runtime, state: Value) Thrown!Value {
    const binding = object.create_plain_object(rt);
    const buffer_prototype = runtime_state.intrinsic(rt, .array_buffer_prototype);
    const root = try typed_array_buffer.create_buffer(rt, buffer_prototype, root_buffer_length, root_buffer_length, 0);
    define_view(rt, binding, "sessionState", .float64, root, session_state_offset, idx_session_state_count);
    define_view(rt, binding, "streamState", .float64, root, stream_state_offset, idx_stream_state_count);
    define_view(rt, binding, "settingsBuffer", .uint32, root, settings_offset, settings_buffer_length);
    define_view(rt, binding, "optionsBuffer", .uint32, root, options_offset, options_buffer_length);
    define_view(rt, binding, "streamStats", .float64, root, stream_stats_offset, idx_stream_stats_count);
    define_view(rt, binding, "sessionStats", .float64, root, session_stats_offset, idx_session_stats_count);
    for (binding_numbers) |entry| {
        node_shared.define_data(rt, binding, entry.name, number(entry.number), attribute.enumerable);
    }
    const methods = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "nghttp2ErrorString", .body = nghttp2_error_string_body },
        .{ .name = "refreshDefaultSettings", .body = refresh_default_settings_body },
        .{ .name = "packSettings", .body = pack_settings_body },
    };
    inline for (methods) |method| {
        const made = make_arrow(rt, method.body, method.name, 0, state);
        node_shared.define_data(rt, binding, method.name, made, attribute.default_data);
    }
    var names: [error_code_names.len]Value = undefined;
    for (error_code_names, 0..) |name, index| {
        names[index] = text(rt, name);
    }
    node_shared.define_data(rt, binding, "nameForErrorCode", array.create_array_from(rt, &names), attribute.default_data);
    node_shared.define_data(rt, binding, "constants", make_constants(rt), attribute.default_data);
    return binding;
}

//
// getQueuedDataSize(stream): the bytes a stream's readable side holds, estimated as
// three bytes a character, plus three, when the stream decodes to strings.
//
pub fn get_queued_data_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const stream = argument(call, 0);
    const size = try get(rt, stream, "readableLength");
    if (try get(rt, stream, "readableEncoding") == null_value) {
        return node_shared.finish_construct(made, size);
    }
    const scaled = try conversions.to_number(rt, size) * 3 + 3;
    return node_shared.finish_construct(made, number(scaled));
}

//
// updateOptionsBuffer(options): writes each session option given as a number (as a
// boolean for strictFieldWhitespaceValidation) into the options buffer and the bit set
// of those given into its flags slot, holding the counting options at one or more.
//
pub fn update_options_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    const buffer = options_buffer(rt, state);
    var flags: u32 = 0;
    const kept = [_]struct { name: []const u8, index: usize }{
        .{ .name = "maxDeflateDynamicTableSize", .index = idx_options_max_deflate_dynamic_table_size },
        .{ .name = "maxReservedRemoteStreams", .index = idx_options_max_reserved_remote_streams },
        .{ .name = "maxSendHeaderBlockLength", .index = idx_options_max_send_header_block_length },
        .{ .name = "peerMaxConcurrentStreams", .index = idx_options_peer_max_concurrent_streams },
        .{ .name = "paddingStrategy", .index = idx_options_padding_strategy },
        .{ .name = "maxHeaderListPairs", .index = idx_options_max_header_list_pairs },
        .{ .name = "maxOutstandingPings", .index = idx_options_max_outstanding_pings },
    };
    for (kept) |entry| {
        if (is_number(try get(rt, options, entry.name))) {
            flags |= @as(u32, 1) << @intCast(entry.index);
            buffer[entry.index] = try uint32_of(rt, try get(rt, options, entry.name));
        }
    }
    const at_least_one = [_]struct { name: []const u8, index: usize }{
        .{ .name = "maxOutstandingSettings", .index = idx_options_max_outstanding_settings },
        .{ .name = "maxSessionMemory", .index = idx_options_max_session_memory },
        .{ .name = "maxSettings", .index = idx_options_max_settings },
        .{ .name = "streamResetRate", .index = idx_options_stream_reset_rate },
        .{ .name = "streamResetBurst", .index = idx_options_stream_reset_burst },
    };
    for (at_least_one) |entry| {
        if (is_number(try get(rt, options, entry.name))) {
            flags |= @as(u32, 1) << @intCast(entry.index);
            buffer[entry.index] = uint32_of_number(try math_max_one(rt, try get(rt, options, entry.name)));
        }
    }
    if (value_module.is_boolean(try get(rt, options, "strictFieldWhitespaceValidation"))) {
        flags |= @as(u32, 1) << @intCast(idx_options_strict_http_field_whitespace_validation);
        var strict: u32 = 1;
        if (try get(rt, options, "strictFieldWhitespaceValidation") == true_value) {
            strict = 0;
        }
        buffer[idx_options_strict_http_field_whitespace_validation] = strict;
    }
    if (is_number(try get(rt, options, "connectionWindowSize"))) {
        flags |= @as(u32, 1) << @intCast(idx_options_connection_window_size);
        buffer[idx_options_connection_window_size] = try uint32_of(rt, try get(rt, options, "connectionWindowSize"));
    }
    buffer[idx_options_flags] = flags;
    return node_shared.finish_construct(made, undefined_value);
}

//
// addCustomSettingsToObj(): an object of the custom settings the settings buffer holds,
// each id, as a string, to its value.
//
fn add_custom_settings_to_obj(rt: *Runtime, state: Value) Thrown!Value {
    const to_return = object.create_plain_object(rt);
    const buffer = settings_buffer(rt, state);
    var index: u32 = 0;
    while (index < buffer[idx_settings_flags + 1]) : (index += 1) {
        const id = buffer[idx_settings_flags + 1 + 2 * index + 1];
        const key = try conversions.to_string(rt, number_of(id));
        const held = number_of(buffer[idx_settings_flags + 1 + 2 * index + 2]);
        try put_key(rt, to_return, key, held);
    }
    return to_return;
}

//
// Sets `holder.name = value`, for the settings objects util.js builds by assignment.
//
fn hold(rt: *Runtime, holder: Value, name: []const u8, value: Value) Thrown!void {
    try put(rt, holder, name, value);
}

//
// Returns whether the bit of setting `index` is set in `flags`.
//
fn flag_set(flags: u32, index: usize) bool {
    const bit = @as(u32, 1) << @intCast(index);
    return flags & bit == bit;
}

//
// getDefaultSettings(): has the binding refresh the default settings into the settings
// buffer and returns them in a null-prototype object.
//
pub fn get_default_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var buffer = settings_buffer(rt, state);
    buffer[idx_settings_flags] = 0;
    buffer[idx_settings_flags + 1] = 0;
    _ = try invoke(rt, binding_of(rt, state), "refreshDefaultSettings", &.{}, "binding.refreshDefaultSettings");
    buffer = settings_buffer(rt, state);
    const holder = object.create_object(rt, null_value);
    const flags = buffer[idx_settings_flags];
    if (flag_set(flags, idx_settings_header_table_size)) {
        try hold(rt, holder, "headerTableSize", number_of(buffer[idx_settings_header_table_size]));
    }
    if (flag_set(flags, idx_settings_enable_push)) {
        try hold(rt, holder, "enablePush", value_module.from_boolean(buffer[idx_settings_enable_push] == 1));
    }
    if (flag_set(flags, idx_settings_initial_window_size)) {
        try hold(rt, holder, "initialWindowSize", number_of(buffer[idx_settings_initial_window_size]));
    }
    if (flag_set(flags, idx_settings_max_frame_size)) {
        try hold(rt, holder, "maxFrameSize", number_of(buffer[idx_settings_max_frame_size]));
    }
    if (flag_set(flags, idx_settings_max_concurrent_streams)) {
        try hold(rt, holder, "maxConcurrentStreams", number_of(buffer[idx_settings_max_concurrent_streams]));
    }
    if (flag_set(flags, idx_settings_max_header_list_size)) {
        // `holder.maxHeaderListSize = holder.maxHeaderSize = value` assigns the inner
        // target first, so maxHeaderSize is made before maxHeaderListSize.
        const size = number_of(buffer[idx_settings_max_header_list_size]);
        try hold(rt, holder, "maxHeaderSize", size);
        try hold(rt, holder, "maxHeaderListSize", size);
    }
    if (flag_set(flags, idx_settings_enable_connect_protocol)) {
        try hold(rt, holder, "enableConnectProtocol", value_module.from_boolean(buffer[idx_settings_enable_connect_protocol] == 1));
    }
    if (buffer[idx_settings_flags + 1] != 0) {
        try hold(rt, holder, "customSettings", try add_custom_settings_to_obj(rt, state));
    }
    return node_shared.finish_construct(made, holder);
}

//
// getSettings(session, remote): has the session handle copy its remote or local
// settings into the settings buffer and returns them in an object.
//
pub fn get_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const session = argument(call, 0);
    if (conversions.to_boolean(argument(call, 1))) {
        _ = try invoke(rt, session, "remoteSettings", &.{}, "session.remoteSettings");
    } else {
        _ = try invoke(rt, session, "localSettings", &.{}, "session.localSettings");
    }
    const buffer = settings_buffer(rt, state);
    const to_return = try literal(rt, &.{
        "headerTableSize",      "enablePush",        "initialWindowSize", "maxFrameSize",
        "maxConcurrentStreams", "maxHeaderListSize", "maxHeaderSize",     "enableConnectProtocol",
    }, &.{
        number_of(buffer[idx_settings_header_table_size]),
        value_module.from_boolean(buffer[idx_settings_enable_push] != 0),
        number_of(buffer[idx_settings_initial_window_size]),
        number_of(buffer[idx_settings_max_frame_size]),
        number_of(buffer[idx_settings_max_concurrent_streams]),
        number_of(buffer[idx_settings_max_header_list_size]),
        number_of(buffer[idx_settings_max_header_list_size]),
        value_module.from_boolean(buffer[idx_settings_enable_connect_protocol] != 0),
    });
    if (buffer[idx_settings_flags + 1] != 0) {
        try put(rt, to_return, "customSettings", try add_custom_settings_to_obj(rt, state));
    }
    return node_shared.finish_construct(made, to_return);
}

//
// Writes the standard setting at `index` when `matches`, setting its flag bit: one case
// of updateSettingsBuffer's switch over a custom setting's id.
//
fn settings_case(buffer: []u32, flags: *u32, index: usize, held: f64) void {
    flags.* |= @as(u32, 1) << @intCast(index);
    buffer[index] = uint32_of_number(held);
}

//
// updateSettingsBuffer(settings): writes the settings given into the settings buffer,
// custom settings first (an id below IDX_SETTINGS_FLAGS names a standard setting by its
// buffer index), checking each custom id and value, and the bit set of the standard
// settings given into its flags slot.
//
pub fn update_settings_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const settings = argument(call, 0);
    const buffer = settings_buffer(rt, state);
    var flags: u32 = 0;
    var custom_count: u32 = 0;
    if (is_typeof_object(try get(rt, settings, "customSettings"))) {
        const custom_settings = try get(rt, settings, "customSettings");
        const iterator = try iteration.for_in_create(rt, custom_settings);
        while (true) {
            const setting = try iteration.for_in_step(rt, iterator);
            if (setting == empty_value) {
                break;
            }
            const held = try get_key(rt, custom_settings, setting);
            if (!is_number(held)) {
                continue;
            }
            var set = false;
            const nsetting = try conversions.to_number(rt, setting);
            if (std.math.isNan(nsetting) or 0 >= nsetting or nsetting > 0xffff) {
                return throw_setting_range(rt, state, &.{ text(rt, "Range Error"), number(nsetting), number(0), number(0xffff) });
            }
            const value = number_value(held);
            if (std.math.isNan(value) or 0 >= value or value > 0xffffffff) {
                return throw_setting_range(rt, state, &.{ text(rt, "Range Error"), held, number(0), number(0xffffffff) });
            }
            if (nsetting < @as(f64, @floatFromInt(idx_settings_flags))) {
                set = true;
                if (nsetting == @as(f64, @floatFromInt(idx_settings_header_table_size))) {
                    settings_case(buffer, &flags, idx_settings_header_table_size, value);
                } else if (nsetting == @as(f64, @floatFromInt(idx_settings_enable_push))) {
                    settings_case(buffer, &flags, idx_settings_enable_push, value);
                } else if (nsetting == @as(f64, @floatFromInt(idx_settings_initial_window_size))) {
                    settings_case(buffer, &flags, idx_settings_initial_window_size, value);
                } else if (nsetting == @as(f64, @floatFromInt(idx_settings_max_frame_size))) {
                    settings_case(buffer, &flags, idx_settings_max_frame_size, value);
                } else if (nsetting == @as(f64, @floatFromInt(idx_settings_max_concurrent_streams))) {
                    settings_case(buffer, &flags, idx_settings_max_concurrent_streams, value);
                } else if (nsetting == @as(f64, @floatFromInt(idx_settings_max_header_list_size))) {
                    settings_case(buffer, &flags, idx_settings_max_header_list_size, value);
                } else if (nsetting == @as(f64, @floatFromInt(idx_settings_enable_connect_protocol))) {
                    settings_case(buffer, &flags, idx_settings_enable_connect_protocol, value);
                } else {
                    set = false;
                }
            }
            if (!set) {
                var index: u32 = 0;
                while (index < custom_count) {
                    if (@as(f64, @floatFromInt(buffer[idx_settings_flags + 1 + 2 * index + 1])) == nsetting) {
                        buffer[idx_settings_flags + 1 + 2 * index + 2] = uint32_of_number(value);
                        break;
                    }
                    index += 1;
                }
                if (index == custom_count) {
                    if (custom_count == max_additional_settings) {
                        return throw_coded(rt, state, "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS", &.{});
                    }
                    buffer[idx_settings_flags + 1 + 2 * custom_count + 1] = uint32_of_number(nsetting);
                    buffer[idx_settings_flags + 1 + 2 * custom_count + 2] = uint32_of_number(value);
                    custom_count += 1;
                }
            }
        }
    }
    buffer[idx_settings_flags + 1] = custom_count;
    const plain = [_]struct { name: []const u8, index: usize }{
        .{ .name = "headerTableSize", .index = idx_settings_header_table_size },
        .{ .name = "maxConcurrentStreams", .index = idx_settings_max_concurrent_streams },
        .{ .name = "initialWindowSize", .index = idx_settings_initial_window_size },
        .{ .name = "maxFrameSize", .index = idx_settings_max_frame_size },
    };
    for (plain) |entry| {
        if (is_number(try get(rt, settings, entry.name))) {
            flags |= @as(u32, 1) << @intCast(entry.index);
            buffer[entry.index] = try uint32_of(rt, try get(rt, settings, entry.name));
        }
    }
    var header_size_given = is_number(try get(rt, settings, "maxHeaderListSize"));
    if (!header_size_given) {
        header_size_given = is_number(try get(rt, settings, "maxHeaderSize"));
    }
    if (header_size_given) {
        flags |= @as(u32, 1) << @intCast(idx_settings_max_header_list_size);
        var overwrite = false;
        if (try get(rt, settings, "maxHeaderSize") != undefined_value) {
            const header_size = try get(rt, settings, "maxHeaderSize");
            const list_size = try get(rt, settings, "maxHeaderListSize");
            overwrite = !strict_equal(rt, header_size, list_size);
        }
        if (overwrite) {
            const process = try node_shared.state_get(rt, state, "process");
            _ = try invoke(rt, process, "emitWarning", &.{
                text(rt, "settings.maxHeaderSize overwrite settings.maxHeaderListSize"),
            }, "process.emitWarning");
            buffer[idx_settings_max_header_list_size] = try uint32_of(rt, try get(rt, settings, "maxHeaderSize"));
        } else {
            buffer[idx_settings_max_header_list_size] = try uint32_of(rt, try get(rt, settings, "maxHeaderListSize"));
        }
    }
    if (value_module.is_boolean(try get(rt, settings, "enablePush"))) {
        flags |= @as(u32, 1) << @intCast(idx_settings_enable_push);
        buffer[idx_settings_enable_push] = try uint32_of(rt, try get(rt, settings, "enablePush"));
    }
    if (value_module.is_boolean(try get(rt, settings, "enableConnectProtocol"))) {
        flags |= @as(u32, 1) << @intCast(idx_settings_enable_connect_protocol);
        buffer[idx_settings_enable_connect_protocol] = try uint32_of(rt, try get(rt, settings, "enableConnectProtocol"));
    }
    buffer[idx_settings_flags] = flags;
    return node_shared.finish_construct(made, undefined_value);
}

//
// remoteCustomSettingsToBuffer(remoteCustomSettings): writes the ids of the custom
// settings a remote peer may send into the settings buffer, throwing for too many ids or
// an id that is not a number from 0 to 0xffff.
//
pub fn remote_custom_settings_to_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const remote = argument(call, 0);
    const buffer = settings_buffer(rt, state);
    if (try relational_number(rt, try get(rt, remote, "length")) > @as(f64, @floatFromInt(max_additional_settings))) {
        return throw_coded(rt, state, "ERR_HTTP2_TOO_MANY_CUSTOM_SETTINGS", &.{});
    }
    var custom_count: u32 = 0;
    var index: f64 = 0;
    while (index < try relational_number(rt, try get(rt, remote, "length"))) : (index += 1) {
        const nsetting = try get_index(rt, remote, index);
        if (is_number(nsetting) and number_value(nsetting) <= 0xffff and number_value(nsetting) >= 0) {
            buffer[idx_settings_flags + 1 + 2 * custom_count + 1] = uint32_of_number(number_value(nsetting));
            custom_count += 1;
        } else {
            return throw_setting_range(rt, state, &.{ text(rt, "Range Error"), nsetting, number(0), number(0xffff) });
        }
    }
    buffer[idx_settings_flags + 1] = custom_count;
    return node_shared.finish_construct(made, undefined_value);
}

//
// getSessionState(session): has the session handle refresh the session state buffer and
// returns its values in an object.
//
pub fn get_session_state_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    _ = try invoke(rt, argument(call, 0), "refreshState", &.{}, "session.refreshState");
    const buffer = session_state(rt, state);
    const result = try literal(rt, &.{
        "effectiveLocalWindowSize", "effectiveRecvDataLength", "nextStreamID",
        "localWindowSize",          "lastProcStreamID",        "remoteWindowSize",
        "outboundQueueSize",        "deflateDynamicTableSize", "inflateDynamicTableSize",
    }, &.{
        number(buffer[idx_session_state_effective_local_window_size]),
        number(buffer[idx_session_state_effective_recv_data_length]),
        number(buffer[idx_session_state_next_stream_id]),
        number(buffer[idx_session_state_local_window_size]),
        number(buffer[idx_session_state_last_proc_stream_id]),
        number(buffer[idx_session_state_remote_window_size]),
        number(buffer[idx_session_state_outbound_queue_size]),
        number(buffer[idx_session_state_hd_deflate_dynamic_table_size]),
        number(buffer[idx_session_state_hd_inflate_dynamic_table_size]),
    });
    return node_shared.finish_construct(made, result);
}

//
// getStreamState(stream): has the stream handle refresh the stream state buffer and
// returns its values in an object.
//
pub fn get_stream_state_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    _ = try invoke(rt, argument(call, 0), "refreshState", &.{}, "stream.refreshState");
    const buffer = stream_state(rt, state);
    const result = try literal(rt, &.{
        "state",      "weight",      "sumDependencyWeight",
        "localClose", "remoteClose", "localWindowSize",
    }, &.{
        number(buffer[idx_stream_state]),
        number(buffer[idx_stream_state_weight]),
        number(buffer[idx_stream_state_sum_dependency_weight]),
        number(buffer[idx_stream_state_local_close]),
        number(buffer[idx_stream_state_remote_close]),
        number(buffer[idx_stream_state_local_window_size]),
    });
    return node_shared.finish_construct(made, result);
}

//
// isIllegalConnectionSpecificHeader(name, value): whether a header is one of HTTP/1's
// connection-specific headers HTTP/2 forbids, te being allowed with "trailers" alone.
//
fn is_illegal_connection_specific_header(rt: *Runtime, name: Value, value: Value) bool {
    const illegal = [_][]const u8{ "connection", "upgrade", "http2-settings", "keep-alive", "proxy-connection", "transfer-encoding" };
    for (illegal) |entry| {
        if (is_text(rt, name, entry)) {
            return true;
        }
    }
    if (is_text(rt, name, "te")) {
        return !is_text(rt, value, "trailers");
    }
    return false;
}

//
// assertValidPseudoHeader(key): throws ERR_HTTP2_INVALID_PSEUDOHEADER unless the key is
// a pseudo-header HTTP/2 defines.
//
pub fn assert_valid_pseudo_header_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const key = argument(call, 0);
    if (!set_has(rt, &valid_pseudo_headers, key)) {
        return throw_coded(rt, node_shared.state_of(call), "ERR_HTTP2_INVALID_PSEUDOHEADER", &.{key});
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// assertValidPseudoHeaderResponse(key): throws ERR_HTTP2_INVALID_PSEUDOHEADER unless the
// key is :status.
//
pub fn assert_valid_pseudo_header_response_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const key = argument(call, 0);
    if (!is_text(rt, key, ":status")) {
        return throw_coded(rt, node_shared.state_of(call), "ERR_HTTP2_INVALID_PSEUDOHEADER", &.{key});
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// assertValidPseudoHeaderTrailer(key): throws ERR_HTTP2_INVALID_PSEUDOHEADER, since
// trailers hold no pseudo-headers.
//
pub fn assert_valid_pseudo_header_trailer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try node_shared.begin_construct(rt, call);
    return throw_coded(rt, node_shared.state_of(call), "ERR_HTTP2_INVALID_PSEUDOHEADER", &.{argument(call, 0)});
}

//
// The arrow `(v) => v.toLowerCase()` buildNgHeaderString maps the sensitive headers
// with.
//
pub fn lower_case_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return invoke(rt, argument(call, 0), "toLowerCase", &.{}, "v.toLowerCase");
}

//
// The variables buildNgHeaderString's processHeader closes over.
//
const HeaderBuild = struct {
    state: Value,
    headers: Value,
    pseudo_headers: Value,
    count: f64,
    singles: Value,
    never_index: Value,
    validate_pseudo_header_value: Value,
    strict_single_value_fields: Value,
};

//
// buildNgHeaderString's processHeader(key, value): lower-cases the key, checks the value
// count of a single-value field, the pseudo-header and the header name, and appends
// `key\0value\0flags` to the pseudo-headers or the headers, once for each value of an
// array.
//
fn process_header(rt: *Runtime, build: *HeaderBuild, key_given: Value, value_given: Value) Thrown!void {
    const state = build.state;
    const key = try invoke(rt, key_given, "toLowerCase", &.{}, "key.toLowerCase");
    var value = value_given;
    const is_single_value_field = set_has(rt, &single_value_fields, key);
    const is_strict_single_value_field = conversions.to_boolean(build.strict_single_value_fields) and is_single_value_field;
    var is_array_value = try is_array(rt, value);
    if (is_array_value) {
        const length = try get(rt, value, "length");
        if (strict_equal(rt, length, number(0))) {
            return;
        } else if (strict_equal(rt, length, number(1))) {
            value = try string_of(rt, try get_index(rt, value, 0));
            is_array_value = false;
        } else if (is_strict_single_value_field) {
            return throw_coded(rt, state, "ERR_HTTP2_HEADER_SINGLE_VALUE", &.{key});
        }
    } else {
        value = try string_of(rt, value);
    }
    if (is_strict_single_value_field) {
        if (build.singles == undefined_value) {
            build.singles = array.create_array_from(rt, &.{key});
        } else if (conversions.to_boolean(try invoke(rt, build.singles, "includes", &.{key}, "singles.includes"))) {
            return throw_coded(rt, state, "ERR_HTTP2_HEADER_SINGLE_VALUE", &.{key});
        } else {
            _ = try invoke(rt, build.singles, "push", &.{key}, "singles.push");
        }
    }
    var flags = text(rt, "\x00");
    if (!strict_equal(rt, try get(rt, build.never_index, "length"), number(0))) {
        if (conversions.to_boolean(try invoke(rt, build.never_index, "includes", &.{key}, "neverIndex.includes"))) {
            flags = text(rt, "\x01");
        }
    }
    const separator = text(rt, "\x00");
    if (is_text(rt, try get_index(rt, key, 0), ":")) {
        const err = try function.call(rt, build.validate_pseudo_header_value, undefined_value, &.{key});
        if (err != undefined_value) {
            return runtime_state.throw_value(rt, err);
        }
        const entry = try join(rt, &.{ try template_of(rt, key), separator, try template_of(rt, value), separator, flags });
        build.pseudo_headers = try string.concat(rt, build.pseudo_headers, entry);
        build.count += 1;
        return;
    }
    // Well-known single-value fields are all valid HTTP tokens and none of them is a
    // connection-specific header, so both checks can be skipped.
    if (!is_single_value_field) {
        if (!try check_is_http_token(rt, key)) {
            return throw_coded(rt, state, "ERR_INVALID_HTTP_TOKEN", &.{ text(rt, "Header name"), key });
        }
        if (is_illegal_connection_specific_header(rt, key, value)) {
            return throw_coded(rt, state, "ERR_HTTP2_INVALID_CONNECTION_HEADERS", &.{key});
        }
    }
    if (is_array_value) {
        var index: f64 = 0;
        while (index < try relational_number(rt, try get(rt, value, "length"))) : (index += 1) {
            const held = try string_of(rt, try get_index(rt, value, index));
            const entry = try join(rt, &.{ try template_of(rt, key), separator, held, separator, flags });
            build.headers = try string.concat(rt, build.headers, entry);
        }
        build.count += try conversions.to_number(rt, try get(rt, value, "length"));
        return;
    }
    const entry = try join(rt, &.{ try template_of(rt, key), separator, try template_of(rt, value), separator, flags });
    build.headers = try string.concat(rt, build.headers, entry);
    build.count += 1;
}

//
// buildNgHeaderString(arrayOrMap, validatePseudoHeaderValue, strictSingleValueFields):
// the NgHeaders string of a flat array of names and values or an object of headers,
// pseudo-headers first, and the number of header fields it holds, as [string, count].
// Each field is `name\0value\0flag`, the flag marking a sensitive header never to be
// indexed.
//
pub fn build_ng_header_string(
    rt: *Runtime,
    state: Value,
    array_or_map: Value,
    validate_pseudo_header_value: Value,
    strict_single_value_fields: Value,
) Thrown!Value {
    const empty_array = try node_shared.state_get(rt, state, "emptyArray");
    const k_sensitive_headers = try node_shared.state_get(rt, state, "kSensitiveHeaders");
    var sensitive_headers = try get_key(rt, array_or_map, k_sensitive_headers);
    if (!conversions.to_boolean(sensitive_headers)) {
        sensitive_headers = empty_array;
    }
    var never_index = empty_array;
    if (!strict_equal(rt, try get(rt, sensitive_headers, "length"), number(0))) {
        const mapper = make_arrow(rt, lower_case_body, "", 1, state);
        never_index = try invoke(rt, sensitive_headers, "map", &.{mapper}, "sensitiveHeaders.map");
    }
    var build: HeaderBuild = .{
        .state = state,
        .headers = text(rt, ""),
        .pseudo_headers = text(rt, ""),
        .count = 0,
        .singles = undefined_value,
        .never_index = never_index,
        .validate_pseudo_header_value = validate_pseudo_header_value,
        .strict_single_value_fields = strict_single_value_fields,
    };
    if (try is_array(rt, array_or_map)) {
        var index: f64 = 0;
        while (index < try relational_number(rt, try get(rt, array_or_map, "length"))) : (index += 2) {
            const key = try get_index(rt, array_or_map, index);
            const value = try get_index(rt, array_or_map, index + 1);
            if (value == undefined_value or is_text(rt, key, "")) {
                continue;
            }
            try process_header(rt, &build, key, value);
        }
    } else {
        const target = try conversions.to_object(rt, array_or_map);
        const object_builtins = @import("object.zig");
        const keys = try object_builtins.enumerable_own_properties(rt, target, .keys);
        const length = array.length_of(keys);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const key = try node_shared.array_at(rt, keys, index);
            const value = try get_key(rt, array_or_map, key);
            if (value == undefined_value or is_text(rt, key, "")) {
                continue;
            }
            try process_header(rt, &build, key, value);
        }
    }
    const joined = try string.concat(rt, build.pseudo_headers, build.headers);
    return array.create_array_from(rt, &.{ joined, number(build.count) });
}

//
// buildNgHeaderString(arrayOrMap, validatePseudoHeaderValue, strictSingleValueFields).
//
pub fn build_ng_header_string_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = try build_ng_header_string(
        rt,
        node_shared.state_of(call),
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    );
    return node_shared.finish_construct(made, result);
}

//
// getMessage(code, [], null) of node's internal/errors for the custom error code the
// binding gives NghttpError: the code's message template, which must want no
// arguments. A code with no template gives undefined, as node's lookup of a code it does
// not know does. A template wanting arguments fails node's assertion, for which jsn
// throws a plain Error with node's assertion message in place of ERR_INTERNAL_ASSERTION.
//
fn get_message(rt: *Runtime, code: Value) Thrown!Value {
    if (!value_module.is_string(code)) {
        return undefined_value;
    }
    for (node_errors.message_templates) |entry| {
        if (!string.equals_latin1(rt, code, entry.code)) {
            continue;
        }
        var expected: usize = 0;
        var index: usize = 0;
        while (index + 1 < entry.template.len) : (index += 1) {
            if (entry.template[index] == '%' and std.mem.indexOfScalar(u8, "dfijoOs", entry.template[index + 1]) != null) {
                expected += 1;
            }
        }
        if (expected != 0) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Code: ");
            errors.append_text(rt, &message, entry.code);
            errors.append_text(rt, &message, "; The provided arguments length (0) does not match the required ones (");
            var digits: [20]u8 = undefined;
            errors.append_text(rt, &message, std.fmt.bufPrint(&digits, "{d}", .{expected}) catch unreachable);
            errors.append_text(rt, &message, ").");
            return errors.throw_built(rt, .@"error", &message);
        }
        return text(rt, entry.template);
    }
    return undefined_value;
}

//
// new NghttpError(integerCode, customErrorCode): an Error whose message is the custom
// code's message, or nghttp2's string for the integer code, with code set to the custom
// code or ERR_HTTP2_ERROR and errno to the integer code.
//
pub fn nghttp_error_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "NghttpError");
    const state = node_shared.state_of(call);
    const integer_code = argument(call, 0);
    const custom_error_code = argument(call, 1);
    var message: Value = undefined_value;
    if (conversions.to_boolean(custom_error_code)) {
        message = try get_message(rt, custom_error_code);
    } else {
        message = try invoke(rt, binding_of(rt, state), "nghttp2ErrorString", &.{integer_code}, "binding.nghttp2ErrorString");
    }
    const base = runtime_state.intrinsic(rt, .error_constructor);
    const made = try function.construct(rt, base, &.{message}, call.new_target);
    var code = custom_error_code;
    if (!conversions.to_boolean(code)) {
        code = text(rt, "ERR_HTTP2_ERROR");
    }
    try put(rt, made, "code", code);
    try put(rt, made, "errno", integer_code);
    return made;
}

//
// NghttpError.prototype.toString(): "name [code]: message".
//
pub fn nghttp_error_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const this = call.this;
    return join(rt, &.{
        try template_of(rt, try get(rt, this, "name")),
        text(rt, " ["),
        try template_of(rt, try get(rt, this, "code")),
        text(rt, "]: "),
        try template_of(rt, try get(rt, this, "message")),
    });
}

//
// Makes the NghttpError class, `class NghttpError extends Error`, with its toString.
//
fn make_nghttp_error(rt: *Runtime, state: Value) Value {
    const base = runtime_state.intrinsic(rt, .error_constructor);
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .error_prototype));
    const constructor = node_shared.create_class(rt, nghttp_error_constructor, "NghttpError", 2, prototype, base, state);
    _ = node_shared.define_method_on(rt, prototype, "toString", nghttp_error_to_string, 0, state, false);
    return constructor;
}

//
// assertIsObject(value, name, types): throws ERR_INVALID_ARG_TYPE when a value given is
// not an object, or is an array.
//
pub fn assert_is_object_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const value = argument(call, 0);
    if (value != undefined_value and (value == null_value or !node_shared.has_object_type(value) or try is_array(rt, value))) {
        var types = argument(call, 2);
        if (!conversions.to_boolean(types)) {
            types = text(rt, "Object");
        }
        return throw_coded(rt, node_shared.state_of(call), "ERR_INVALID_ARG_TYPE", &.{ argument(call, 1), types, value });
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// assertIsArray(value, name, types): throws ERR_INVALID_ARG_TYPE when a value given is
// not an array.
//
pub fn assert_is_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const value = argument(call, 0);
    if (value != undefined_value and (value == null_value or !try is_array(rt, value))) {
        var types = argument(call, 2);
        if (!conversions.to_boolean(types)) {
            types = text(rt, "Array");
        }
        return throw_coded(rt, node_shared.state_of(call), "ERR_INVALID_ARG_TYPE", &.{ argument(call, 1), types, value });
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns `left < right` for a number `left`, as JavaScript compares it with any value.
//
fn less_than(rt: *Runtime, left: f64, right: Value) Thrown!bool {
    return left < try relational_number(rt, right);
}

//
// Returns `left > right` for a number `left`.
//
fn greater_than(rt: *Runtime, left: f64, right: Value) Thrown!bool {
    return left > try relational_number(rt, right);
}

//
// assertWithinRange(name, value, min = 0, max = Infinity): throws
// ERR_HTTP2_INVALID_SETTING_VALUE's RangeError when a value given is not a number
// within the range.
//
pub fn assert_within_range_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const name = argument(call, 0);
    const value = argument(call, 1);
    var min = argument(call, 2);
    if (min == undefined_value) {
        min = number(0);
    }
    var max = argument(call, 3);
    if (max == undefined_value) {
        max = number(std.math.inf(f64));
    }
    if (value != undefined_value) {
        var out = !is_number(value);
        if (!out) {
            out = try less_than(rt, number_value(value), min);
        }
        if (!out) {
            out = try greater_than(rt, number_value(value), max);
        }
        if (out) {
            return throw_setting_range(rt, node_shared.state_of(call), &.{ name, value, min, max });
        }
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// toHeaderObject(headers, sensitiveHeaders): a null-prototype object of the flat array
// of received names and values, :status as an integer, repeated cookie fields joined
// with "; ", set-cookie as an array, other repeated fields that may hold more than one
// value joined with ", " and repeated single-value fields dropped; the sensitive header
// names go under kSensitiveHeaders.
//
pub fn to_header_object_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const headers = argument(call, 0);
    const obj = object.create_object(rt, null_value);
    var index: f64 = 0;
    while (index < try relational_number(rt, try get(rt, headers, "length"))) : (index += 2) {
        const name = try get_index(rt, headers, index);
        var value = try get_index(rt, headers, index + 1);
        if (is_text(rt, name, ":status")) {
            value = number(@floatFromInt(try conversions.to_int32(rt, value)));
        }
        const existing = try get_key(rt, obj, name);
        if (existing == undefined_value) {
            if (is_text(rt, name, "set-cookie")) {
                try put_key(rt, obj, name, array.create_array_from(rt, &.{value}));
            } else {
                try put_key(rt, obj, name, value);
            }
        } else if (!set_has(rt, &single_value_fields, name)) {
            if (is_text(rt, name, "cookie")) {
                // https://tools.ietf.org/html/rfc7540#section-8.1.2.5: cookie fields are
                // joined with "; ".
                const joined = try join(rt, &.{ try template_of(rt, existing), text(rt, "; "), try template_of(rt, value) });
                try put_key(rt, obj, name, joined);
            } else if (is_text(rt, name, "set-cookie")) {
                // https://tools.ietf.org/html/rfc7230#section-3.2.2: set-cookie fields
                // cannot be joined.
                _ = try invoke(rt, existing, "push", &.{value}, "existing.push");
            } else {
                // https://tools.ietf.org/html/rfc7230#section-3.2.2: other fields are
                // joined with ", ".
                const joined = try join(rt, &.{ try template_of(rt, existing), text(rt, ", "), try template_of(rt, value) });
                try put_key(rt, obj, name, joined);
            }
        }
    }
    const k_sensitive_headers = try node_shared.state_get(rt, state, "kSensitiveHeaders");
    try put_key(rt, obj, k_sensitive_headers, argument(call, 1));
    return node_shared.finish_construct(made, obj);
}

//
// isPayloadMeaningless(method): whether the method gives a request payload no meaning.
//
pub fn is_payload_meaningless_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = value_module.from_boolean(set_has(rt, &no_payload_methods, argument(call, 0)));
    return node_shared.finish_construct(made, result);
}

//
// sessionName(type): "client", "server" or "<invalid>" for a session type.
//
pub fn session_name_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const kind = argument(call, 0);
    var result = text(rt, "<invalid>");
    if (strict_equal(rt, kind, number(1))) {
        result = text(rt, "client");
    } else if (strict_equal(rt, kind, number(0))) {
        result = text(rt, "server");
    }
    return node_shared.finish_construct(made, result);
}

//
// getAuthority(headers): the :authority header, or else the host header, or undefined.
// For non-CONNECT requests HTTP/2 allows either; the first is preferred when making
// HTTP/2 requests and the latter when converting from an HTTP/1 message.
//
fn get_authority(rt: *Runtime, headers: Value) Thrown!Value {
    if (try get(rt, headers, ":authority") != undefined_value) {
        return get(rt, headers, ":authority");
    }
    if (try get(rt, headers, "host") != undefined_value) {
        return get(rt, headers, "host");
    }
    return undefined_value;
}

//
// getAuthority(headers).
//
pub fn get_authority_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    return node_shared.finish_construct(made, try get_authority(rt, argument(call, 0)));
}

//
// Returns `session[kProtocol].slice(0, -1)`: the session's protocol without its colon.
//
fn session_scheme(rt: *Runtime, state: Value, session: Value) Thrown!Value {
    const k_protocol = try node_shared.state_get(rt, state, "kProtocol");
    const protocol = try get_key(rt, session, k_protocol);
    return invoke(rt, protocol, "slice", &.{ number(0), number(-1) }, "session[kProtocol].slice");
}

//
// Returns session[kStrictSingleValueFields].
//
fn session_strict(rt: *Runtime, state: Value, session: Value) Thrown!Value {
    const key = try node_shared.state_get(rt, state, "kStrictSingleValueFields");
    return get_key(rt, session, key);
}

//
// prepareRequestHeadersArray(headers, session): reads the pseudo-headers of a flat
// request headers array, puts the missing defaults in front (:method GET, and but for a
// plain CONNECT the session's :authority unless a host header is given, its :scheme and
// :path /), checks a plain CONNECT request's pseudo-headers, and returns the raw headers,
// their NgHeaders string, the scheme, the authority and the method.
//
pub fn prepare_request_headers_array_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const headers = argument(call, 0);
    const session = argument(call, 1);
    var method = undefined_value;
    var scheme = undefined_value;
    var authority = undefined_value;
    var path = undefined_value;
    var protocol = undefined_value;
    // Extract the key pseudo header values from the headers array.
    var index: f64 = 0;
    while (index < try relational_number(rt, try get(rt, headers, "length"))) : (index += 2) {
        if (!is_text(rt, try get_index(rt, try get_index(rt, headers, index), 0), ":")) {
            continue;
        }
        const header = try invoke(rt, try get_index(rt, headers, index), "toLowerCase", &.{}, "headers[i].toLowerCase");
        const value = try get_index(rt, headers, index + 1);
        if (is_text(rt, header, ":method")) {
            method = value;
        } else if (is_text(rt, header, ":scheme")) {
            scheme = value;
        } else if (is_text(rt, header, ":authority")) {
            authority = value;
        } else if (is_text(rt, header, ":path")) {
            path = value;
        } else if (is_text(rt, header, ":protocol")) {
            protocol = value;
        }
    }
    // Build an array of the missing pseudo headers, to prepend default values to the
    // given header array.
    const additional = node_shared.make_array(rt);
    if (method == undefined_value) {
        method = text(rt, "GET");
        _ = try invoke(rt, additional, "push", &.{ text(rt, ":method"), method }, "additionalPseudoHeaders.push");
    }
    const connect = is_text(rt, method, "CONNECT");
    if (!connect or protocol != undefined_value) {
        if (authority == undefined_value and try get(rt, headers, "host") == undefined_value) {
            const k_authority = try node_shared.state_get(rt, state, "kAuthority");
            authority = try get_key(rt, session, k_authority);
            _ = try invoke(rt, additional, "push", &.{ text(rt, ":authority"), authority }, "additionalPseudoHeaders.push");
        }
        if (scheme == undefined_value) {
            scheme = try session_scheme(rt, state, session);
            _ = try invoke(rt, additional, "push", &.{ text(rt, ":scheme"), scheme }, "additionalPseudoHeaders.push");
        }
        if (path == undefined_value) {
            _ = try invoke(rt, additional, "push", &.{ text(rt, ":path"), text(rt, "/") }, "additionalPseudoHeaders.push");
        }
    } else {
        if (authority == undefined_value) {
            return throw_coded(rt, state, "ERR_HTTP2_CONNECT_AUTHORITY", &.{});
        }
        if (scheme != undefined_value) {
            return throw_coded(rt, state, "ERR_HTTP2_CONNECT_SCHEME", &.{});
        }
        if (path != undefined_value) {
            return throw_coded(rt, state, "ERR_HTTP2_CONNECT_PATH", &.{});
        }
    }
    var raw_headers = headers;
    if (conversions.to_boolean(try get(rt, additional, "length"))) {
        raw_headers = try invoke(rt, additional, "concat", &.{headers}, "additionalPseudoHeaders.concat");
    }
    const k_sensitive_headers = try node_shared.state_get(rt, state, "kSensitiveHeaders");
    if (try get_key(rt, headers, k_sensitive_headers) != undefined_value) {
        try put_key(rt, raw_headers, k_sensitive_headers, try get_key(rt, headers, k_sensitive_headers));
    }
    const validator = try node_shared.state_get(rt, state, "assertValidPseudoHeader");
    const headers_list = try build_ng_header_string(rt, state, raw_headers, validator, try session_strict(rt, state, session));
    var result_authority = authority;
    if (value_module.is_nullish(result_authority)) {
        result_authority = try get(rt, headers, "host");
    }
    const result = try literal(rt, &.{ "rawHeaders", "headersList", "scheme", "authority", "method" }, &.{
        raw_headers, headers_list, scheme, result_authority, method,
    });
    return node_shared.finish_construct(made, result);
}

//
// ObjectAssign(target, source) for one source: copies the source's own enumerable
// properties onto the target by assignment, in property order.
//
fn object_assign(rt: *Runtime, target: Value, source: Value) Thrown!void {
    if (value_module.is_nullish(source)) {
        return;
    }
    const from = try conversions.to_object(rt, source);
    var keys = try object.own_property_keys(rt, from);
    for (object.keys_of(keys)) |key| {
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, from, key, &descriptor)) {
            continue;
        }
        if (descriptor.fields & object.descriptor_field.enumerable == 0) {
            continue;
        }
        const value = try object.get_property(rt, from, key);
        try object.set_property(rt, target, key, value);
    }
    keys.count = 0;
}

//
// prepareRequestHeadersObject(headers, session): copies a request headers object into a
// null-prototype object, fills in the defaults (:method GET, and but for a plain CONNECT
// the session's :authority unless a host header is given, its :scheme and :path /),
// checks a plain CONNECT request's pseudo-headers, and returns the object, its NgHeaders
// string, the scheme, the authority and the method.
//
pub fn prepare_request_headers_object_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const headers = argument(call, 0);
    const session = argument(call, 1);
    const headers_object = object.create_object(rt, null_value);
    try object_assign(rt, headers_object, headers);
    if (try get(rt, headers_object, ":method") == undefined_value) {
        try put(rt, headers_object, ":method", text(rt, "GET"));
    }
    const connect = is_text(rt, try get(rt, headers_object, ":method"), "CONNECT");
    if (!connect or try get(rt, headers_object, ":protocol") != undefined_value) {
        if (try get_authority(rt, headers_object) == undefined_value) {
            const k_authority = try node_shared.state_get(rt, state, "kAuthority");
            try put(rt, headers_object, ":authority", try get_key(rt, session, k_authority));
        }
        if (try get(rt, headers_object, ":scheme") == undefined_value) {
            try put(rt, headers_object, ":scheme", try session_scheme(rt, state, session));
        }
        if (try get(rt, headers_object, ":path") == undefined_value) {
            try put(rt, headers_object, ":path", text(rt, "/"));
        }
    } else {
        if (try get(rt, headers_object, ":authority") == undefined_value) {
            return throw_coded(rt, state, "ERR_HTTP2_CONNECT_AUTHORITY", &.{});
        }
        if (try get(rt, headers_object, ":scheme") != undefined_value) {
            return throw_coded(rt, state, "ERR_HTTP2_CONNECT_SCHEME", &.{});
        }
        if (try get(rt, headers_object, ":path") != undefined_value) {
            return throw_coded(rt, state, "ERR_HTTP2_CONNECT_PATH", &.{});
        }
    }
    const validator = try node_shared.state_get(rt, state, "assertValidPseudoHeader");
    const headers_list = try build_ng_header_string(rt, state, headers_object, validator, try session_strict(rt, state, session));
    const scheme = try get(rt, headers_object, ":scheme");
    const authority = try get_authority(rt, headers_object);
    const method = try get(rt, headers_object, ":method");
    const result = try literal(rt, &.{ "headersObject", "headersList", "scheme", "authority", "method" }, &.{
        headers_object, headers_list, scheme, authority, method,
    });
    return node_shared.finish_construct(made, result);
}

//
// The `>= ${min} && <= ${max}` range validators.js names in ERR_OUT_OF_RANGE.
//
fn range_text(rt: *Runtime, min: Value, max: Value) Thrown!Value {
    return join(rt, &.{ text(rt, ">= "), try template_of(rt, min), text(rt, " && <= "), try template_of(rt, max) });
}

//
// validateInt32(value, name, min = -2147483648, max = 2147483647), validators.js:
// throws ERR_INVALID_ARG_TYPE for a value that is not a number and ERR_OUT_OF_RANGE for
// one that is not an integer within the range.
//
pub fn validate_int32_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    var min = argument(call, 2);
    if (min == undefined_value) {
        min = number(-2147483648);
    }
    var max = argument(call, 3);
    if (max == undefined_value) {
        max = number(2147483647);
    }
    // The defaults for min and max correspond to the limits of 32-bit integers.
    if (!is_number(value)) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, text(rt, "number"), value });
    }
    if (!is_integer(number_value(value))) {
        return throw_coded(rt, state, "ERR_OUT_OF_RANGE", &.{ name, text(rt, "an integer"), value });
    }
    if (try less_than(rt, number_value(value), min) or try greater_than(rt, number_value(value), max)) {
        return throw_coded(rt, state, "ERR_OUT_OF_RANGE", &.{ name, try range_text(rt, min, max), value });
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// validateUint32(value, name, positive = false), validators.js: throws
// ERR_INVALID_ARG_TYPE for a value that is not a number and ERR_OUT_OF_RANGE for one
// that is not an integer from 0 (1 when positive) to 4294967295.
//
pub fn validate_uint32_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const value = argument(call, 0);
    const name = argument(call, 1);
    if (!is_number(value)) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_TYPE", &.{ name, text(rt, "number"), value });
    }
    if (!is_integer(number_value(value))) {
        return throw_coded(rt, state, "ERR_OUT_OF_RANGE", &.{ name, text(rt, "an integer"), value });
    }
    var min: f64 = 0;
    if (conversions.to_boolean(argument(call, 2))) {
        min = 1;
    }
    // 2 ** 32 === 4294967296
    const max: f64 = 4_294_967_295;
    if (number_value(value) < min or number_value(value) > max) {
        return throw_coded(rt, state, "ERR_OUT_OF_RANGE", &.{ name, try range_text(rt, number(min), number(max)), value });
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// isUint32(value), validators.js: `value === (value >>> 0)`.
//
pub fn is_uint32_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const value = argument(call, 0);
    const shifted = try uint32_of(rt, value);
    const result = is_number(value) and number_value(value) == @as(f64, @floatFromInt(shifted));
    return node_shared.finish_construct(made, value_module.from_boolean(result));
}

//
// validateLinkHeaderFormat(value, name), validators.js: throws ERR_INVALID_ARG_VALUE
// unless the value is a Link header value linkValueRegExp matches.
//
fn validate_link_header_format(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    var bad = value == undefined_value;
    if (!bad) {
        const pattern = try node_shared.state_get(rt, state, "linkValueRegExp");
        const input = try conversions.to_string(rt, value);
        bad = try regexp.builtin_exec(rt, pattern, input) == null_value;
    }
    if (bad) {
        return throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{ text(rt, name), value, text(rt, link_format_message) });
    }
}

//
// validateLinkHeaderValue(hints), validators.js: a Link header value, or the values of
// an array of them joined with ", ", each checked with validateLinkHeaderFormat.
//
pub fn validate_link_header_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const hints = argument(call, 0);
    if (value_module.is_string(hints)) {
        try validate_link_header_format(rt, state, hints, "hints");
        return node_shared.finish_construct(made, hints);
    } else if (try is_array(rt, hints)) {
        const hints_length = try get(rt, hints, "length");
        var result = text(rt, "");
        if (strict_equal(rt, hints_length, number(0))) {
            return node_shared.finish_construct(made, result);
        }
        const count = try relational_number(rt, hints_length);
        var index: f64 = 0;
        while (index < count) : (index += 1) {
            const link = try get_index(rt, hints, index);
            try validate_link_header_format(rt, state, link, "hints");
            result = try string.concat(rt, result, try conversions.to_string(rt, try conversions.to_primitive(rt, link, .default)));
            if (index != count - 1) {
                result = try string.concat(rt, result, text(rt, ", "));
            }
        }
        return node_shared.finish_construct(made, result);
    }
    return throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{ text(rt, "hints"), hints, text(rt, link_format_message) });
}

//
// Returns whether code unit `unit` may appear in an HTTP token: validTokenChars, which
// has no entry above 127.
//
fn is_token_unit(unit: u16) bool {
    if (unit > 127) {
        return false;
    }
    return node_http_core.is_http_token_char(@intCast(unit));
}

//
// checkIsHttpToken(val) of lib/internal/http/common.js: whether a value is a non-empty
// HTTP token. A string of ten or more units is tested with tokenRegExp and a shorter one
// against validTokenChars, which agree; any other value goes the way the JavaScript
// takes it, reading its length and calling its charCodeAt.
//
fn check_is_http_token(rt: *Runtime, value: Value) Thrown!bool {
    if (value_module.is_string(value)) {
        const units = string.units_of(rt, value);
        const length = string.units_length(units);
        if (length == 0) {
            return false;
        }
        for (0..length) |index| {
            if (!is_token_unit(string.unit_at(units, index))) {
                return false;
            }
        }
        return true;
    }
    if (try relational_number(rt, try get(rt, value, "length")) >= 10) {
        const input = try conversions.to_string(rt, value);
        return check_is_http_token(rt, input);
    }
    if (strict_equal(rt, try get(rt, value, "length"), number(0))) {
        return false;
    }
    var index: f64 = 0;
    while (index < try relational_number(rt, try get(rt, value, "length"))) : (index += 1) {
        const unit = try invoke(rt, value, "charCodeAt", &.{number(index)}, "val.charCodeAt");
        const held = try conversions.to_number(rt, unit);
        if (std.math.isNan(held) or held < 0 or held > 127 or !is_token_unit(@intFromFloat(held))) {
            return false;
        }
    }
    return true;
}

//
// checkIsHttpToken(val).
//
pub fn check_is_http_token_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const result = value_module.from_boolean(try check_is_http_token(rt, argument(call, 0)));
    return node_shared.finish_construct(made, result);
}

//
// Makes a symbol with the description `description`, as `Symbol(description)` does.
//
fn make_symbol(rt: *Runtime, description: []const u8) Value {
    const made = symbol.create_symbol(rt, text(rt, description));
    assert(value_module.is_symbol(made));
    return made;
}

//
// Sets up util.js: makes the binding and puts it, util.js's exports and the validators
// and checkIsHttpToken the other files import into the state, each under node's name.
//
pub fn setup_util(rt: *Runtime, state: Value) Thrown!void {
    node_shared.state_set(rt, state, "binding", try make_binding(rt, state));
    const symbols = [_][]const u8{
        "kAuthority", "kSensitiveHeaders", "kStrictSingleValueFields", "kSocket",
        "kProtocol",  "kProxySocket",      "kRequest",                 "kConsumeInbound",
    };
    for (symbols) |name| {
        // Each symbol's description is its name without the leading k, lower-cased at
        // the start: kAuthority is Symbol('authority').
        var description: [32]u8 = undefined;
        const rest = name[1..];
        @memcpy(description[0..rest.len], rest);
        description[0] = std.ascii.toLower(description[0]);
        node_shared.state_set(rt, state, name, make_symbol(rt, description[0..rest.len]));
    }
    node_shared.state_set(rt, state, "emptyArray", node_shared.make_array(rt));
    const pattern = try regexp.create_regexp(
        rt,
        runtime_state.intrinsic(rt, .regexp_prototype),
        text(rt, link_value_pattern),
        text(rt, ""),
    );
    node_shared.state_set(rt, state, "linkValueRegExp", pattern);
    const declared = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "getQueuedDataSize", .body = get_queued_data_size_body, .length = 1 },
        .{ .name = "updateOptionsBuffer", .body = update_options_buffer_body, .length = 1 },
        .{ .name = "getDefaultSettings", .body = get_default_settings_body, .length = 0 },
        .{ .name = "getSettings", .body = get_settings_body, .length = 2 },
        .{ .name = "updateSettingsBuffer", .body = update_settings_buffer_body, .length = 1 },
        .{ .name = "remoteCustomSettingsToBuffer", .body = remote_custom_settings_to_buffer_body, .length = 1 },
        .{ .name = "getSessionState", .body = get_session_state_body, .length = 1 },
        .{ .name = "getStreamState", .body = get_stream_state_body, .length = 1 },
        .{ .name = "prepareRequestHeadersArray", .body = prepare_request_headers_array_body, .length = 2 },
        .{ .name = "prepareRequestHeadersObject", .body = prepare_request_headers_object_body, .length = 2 },
        .{ .name = "buildNgHeaderString", .body = build_ng_header_string_body, .length = 3 },
        .{ .name = "toHeaderObject", .body = to_header_object_body, .length = 2 },
        .{ .name = "isPayloadMeaningless", .body = is_payload_meaningless_body, .length = 1 },
        .{ .name = "sessionName", .body = session_name_body, .length = 1 },
        .{ .name = "getAuthority", .body = get_authority_body, .length = 1 },
        .{ .name = "isUint32", .body = is_uint32_body, .length = 1 },
        .{ .name = "checkIsHttpToken", .body = check_is_http_token_body, .length = 1 },
    };
    inline for (declared) |entry| {
        node_shared.state_set(rt, state, entry.name, make_declared(rt, entry.body, entry.name, entry.length, state));
    }
    const wrapped = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "assertValidPseudoHeader", .body = assert_valid_pseudo_header_body, .length = 1 },
        .{ .name = "assertValidPseudoHeaderResponse", .body = assert_valid_pseudo_header_response_body, .length = 1 },
        .{ .name = "assertValidPseudoHeaderTrailer", .body = assert_valid_pseudo_header_trailer_body, .length = 1 },
        .{ .name = "assertIsObject", .body = assert_is_object_body, .length = 3 },
        .{ .name = "assertIsArray", .body = assert_is_array_body, .length = 3 },
        .{ .name = "assertWithinRange", .body = assert_within_range_body, .length = 2 },
        .{ .name = "validateInt32", .body = validate_int32_body, .length = 2 },
        .{ .name = "validateUint32", .body = validate_uint32_body, .length = 2 },
        .{ .name = "validateLinkHeaderValue", .body = validate_link_header_value_body, .length = 1 },
    };
    inline for (wrapped) |entry| {
        node_shared.state_set(rt, state, entry.name, make_wrapped(rt, entry.body, entry.length, state));
    }
    node_shared.state_set(rt, state, "MAX_ADDITIONAL_SETTINGS", number_of(max_additional_settings));
    node_shared.state_set(rt, state, "NghttpError", make_nghttp_error(rt, state));
}

test {
    _ = @import("node-http2-util.test.zig");
}
