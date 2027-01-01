//
// A pure-Zig HTTP/2 protocol engine: what the nghttp2 library (version 1.71.0) does for
// node v26.15.0's src/node_http2.cc, translated from nghttp2's own C source
// (lib/nghttp2_session.c, nghttp2_frame.c, nghttp2_hd.c, nghttp2_hd_huffman.c,
// nghttp2_http.c, nghttp2_submit.c and nghttp2_helper.c) so that node:http2's native
// layer can drive it exactly as node drives nghttp2. Each public function here is the
// nghttp2 function of the same name without its `nghttp2_` or `nghttp2_session_`
// prefix, with nghttp2's checks, return values and negative error codes; a callback is
// called at the same point, with the same frame, as nghttp2 calls it.
//
// The engine has no I/O of its own. Bytes received from the peer go into mem_recv,
// which parses frames with nghttp2's inbound state machine (connection preface, frame
// headers, padding, CONTINUATION reassembly, HPACK decoding, HTTP messaging checks,
// flow control) and calls the callbacks. Frames to send are queued by the submit_*
// functions and by the engine itself (SETTINGS ACK, PING ACK, WINDOW_UPDATE,
// RST_STREAM, GOAWAY); mem_send serializes them one frame at a time in nghttp2's
// order: the urgent queue (SETTINGS, PING), the regular queue (other non-DATA frames),
// the stream-opening HEADERS queue while SETTINGS_MAX_CONCURRENT_STREAMS allows, then
// DATA scheduled by RFC 9218 urgency, within the flow-control windows.
//
// nghttp2 1.71.0 no longer implements RFC 7540 priorities: PRIORITY frames are parsed
// and ignored, submit_priority and change_stream_priority do nothing, and every stream
// reports weight 16 with no dependants. This file follows that. It imports only `std`,
// so it builds and tests on its own; node-http2's native session code imports it.
// Every allocation goes through the Allocator given to client_new or server_new, and
// del frees everything.
//
// As in nghttp2, a client's first mem_send gives the 24-byte connection preface alone
// and the next one its first SETTINGS; a bad preface makes mem_recv return
// err_bad_client_magic without sending GOAWAY; and too many RST_STREAMs from a client
// queue a GOAWAY with INTERNAL_ERROR. A DATA provider may ask for no copy, as node's
// does: the engine then calls Callbacks.send_data, which writes the frame itself.
//
// Departures from nghttp2, each forced by Zig or by the API contract this file
// implements: the stream map is a Zig hash map, and streams that GOAWAY closes are
// closed in ascending stream id order (nghttp2's order is its hash map's); the DATA
// scheduling queues are scanned lists ordered by nghttp2's own comparison; HPACK
// dynamic tables are searched newest first instead of through nghttp2's hash index,
// which finds the same entries; the clock for the rate limiters is a function the
// caller gives in Option.clock (nghttp2 reads CLOCK_MONOTONIC itself), and
// without one time never advances, so the limiters never refill; the RFC 9218
// `priority` field is parsed by an RFC 8941 dictionary parser written here in place
// of nghttp2's sfparse, which may judge a malformed value differently; and
// initial_max_concurrent_streams is 0xffffffff, as the contract gives it, where
// nghttp2.h's NGHTTP2_INITIAL_MAX_CONCURRENT_STREAMS is 0x7fffffff.
//

const std = @import("std");

const assert = std.debug.assert;

pub const Allocator = std.mem.Allocator;

//
// nghttp2_error: the library's negative error codes. Codes below err_fatal are fatal:
// the session must be dropped.
//
pub const err_invalid_argument: i32 = -501;
pub const err_buffer_error: i32 = -502;
pub const err_unsupported_version: i32 = -503;
pub const err_wouldblock: i32 = -504;
pub const err_proto: i32 = -505;
pub const err_invalid_frame: i32 = -506;
pub const err_eof: i32 = -507;
pub const err_deferred: i32 = -508;
pub const err_stream_id_not_available: i32 = -509;
pub const err_stream_closed: i32 = -510;
pub const err_stream_closing: i32 = -511;
pub const err_stream_shut_wr: i32 = -512;
pub const err_invalid_stream_id: i32 = -513;
pub const err_invalid_stream_state: i32 = -514;
pub const err_deferred_data_exist: i32 = -515;
pub const err_start_stream_not_allowed: i32 = -516;
pub const err_goaway_already_sent: i32 = -517;
pub const err_invalid_header_block: i32 = -518;
pub const err_invalid_state: i32 = -519;
pub const err_temporal_callback_failure: i32 = -521;
pub const err_frame_size_error: i32 = -522;
pub const err_header_comp: i32 = -523;
pub const err_flow_control: i32 = -524;
pub const err_insuff_bufsize: i32 = -525;
pub const err_pause: i32 = -526;
pub const err_too_many_inflight_settings: i32 = -527;
pub const err_push_disabled: i32 = -528;
pub const err_data_exist: i32 = -529;
pub const err_session_closing: i32 = -530;
pub const err_http_header: i32 = -531;
pub const err_http_messaging: i32 = -532;
pub const err_refused_stream: i32 = -533;
pub const err_internal: i32 = -534;
pub const err_cancel: i32 = -535;
pub const err_settings_expected: i32 = -536;
pub const err_too_many_settings: i32 = -537;
pub const err_fatal: i32 = -900;
pub const err_nomem: i32 = -901;
pub const err_callback_failure: i32 = -902;
pub const err_bad_client_magic: i32 = -903;
pub const err_flooded: i32 = -904;
pub const err_too_many_continuations: i32 = -905;

//
// nghttp2's internal error codes (nghttp2_int.h), never returned to the application:
// a header block or payload to ignore, an HTTP header field to ignore or to drop, and
// a pushed stream to cancel.
//
const err_ign_header_block: i32 = -103;
const err_ign_payload: i32 = -104;
const err_ign_http_header: i32 = -105;
const err_remove_http_header: i32 = -106;
const err_push_cancel: i32 = -107;

//
// nghttp2_error_code: the HTTP/2 error codes RST_STREAM and GOAWAY carry.
//
pub const no_error: u32 = 0x0;
pub const protocol_error: u32 = 0x1;
pub const internal_error: u32 = 0x2;
pub const flow_control_error: u32 = 0x3;
pub const settings_timeout: u32 = 0x4;
pub const stream_closed: u32 = 0x5;
pub const frame_size_error: u32 = 0x6;
pub const refused_stream: u32 = 0x7;
pub const cancel: u32 = 0x8;
pub const compression_error: u32 = 0x9;
pub const connect_error: u32 = 0xa;
pub const enhance_your_calm: u32 = 0xb;
pub const inadequate_security: u32 = 0xc;
pub const http_1_1_required: u32 = 0xd;

//
// nghttp2_frame_type: the frame types this engine knows.
//
pub const frame_data: u8 = 0x0;
pub const frame_headers: u8 = 0x1;
pub const frame_priority: u8 = 0x2;
pub const frame_rst_stream: u8 = 0x3;
pub const frame_settings: u8 = 0x4;
pub const frame_push_promise: u8 = 0x5;
pub const frame_ping: u8 = 0x6;
pub const frame_goaway: u8 = 0x7;
pub const frame_window_update: u8 = 0x8;
pub const frame_continuation: u8 = 0x9;
pub const frame_altsvc: u8 = 0xa;
pub const frame_origin: u8 = 0xc;
pub const frame_priority_update: u8 = 0x10;

//
// The same frame types under nghttp2's own names without the prefix (NGHTTP2_DATA is
// `data`), as the engine's API contract names them.
//
pub const data: u8 = frame_data;
pub const headers: u8 = frame_headers;
pub const priority: u8 = frame_priority;
pub const rst_stream: u8 = frame_rst_stream;
pub const settings: u8 = frame_settings;
pub const push_promise: u8 = frame_push_promise;
pub const ping: u8 = frame_ping;
pub const goaway: u8 = frame_goaway;
pub const window_update: u8 = frame_window_update;
pub const continuation: u8 = frame_continuation;
pub const altsvc: u8 = frame_altsvc;
pub const origin: u8 = frame_origin;
pub const priority_update: u8 = frame_priority_update;

//
// nghttp2_flag: frame flags. END_STREAM and ACK share a bit.
//
pub const flag_none: u8 = 0x0;
pub const flag_end_stream: u8 = 0x1;
pub const flag_end_headers: u8 = 0x4;
pub const flag_ack: u8 = 0x1;
pub const flag_padded: u8 = 0x8;
pub const flag_priority: u8 = 0x20;

//
// nghttp2_settings_id: the SETTINGS parameters.
//
pub const settings_header_table_size: i32 = 0x1;
pub const settings_enable_push: i32 = 0x2;
pub const settings_max_concurrent_streams: i32 = 0x3;
pub const settings_initial_window_size: i32 = 0x4;
pub const settings_max_frame_size: i32 = 0x5;
pub const settings_max_header_list_size: i32 = 0x6;
pub const settings_enable_connect_protocol: i32 = 0x8;
pub const settings_no_rfc7540_priorities: i32 = 0x9;

//
// nghttp2_nv_flag: flags of a header field. no_index sends it as a literal that is never
// indexed, and is set on a received field that came as one.
//
pub const nv_flag_none: u8 = 0x0;
pub const nv_flag_no_index: u8 = 0x1;
pub const nv_flag_no_copy_name: u8 = 0x2;
pub const nv_flag_no_copy_value: u8 = 0x4;

//
// nghttp2_data_flag: the flags a DataProvider's read callback sets.
//
pub const data_flag_none: u32 = 0x0;
pub const data_flag_eof: u32 = 0x1;
pub const data_flag_no_end_stream: u32 = 0x2;
pub const data_flag_no_copy: u32 = 0x4;

//
// nghttp2_stream_proto_state: the RFC 9113 state nghttp2_stream_get_state reports.
//
pub const stream_state_idle: u32 = 1;
pub const stream_state_open: u32 = 2;
pub const stream_state_reserved_local: u32 = 3;
pub const stream_state_reserved_remote: u32 = 4;
pub const stream_state_half_closed_local: u32 = 5;
pub const stream_state_half_closed_remote: u32 = 6;
pub const stream_state_closed: u32 = 7;

//
// nghttp2's public limits and defaults.
//
pub const default_weight: i32 = 16;
pub const max_weight: i32 = 256;
pub const min_weight: i32 = 1;
pub const max_window_size: i32 = std.math.maxInt(i32);
pub const initial_window_size: i32 = 65535;
pub const initial_connection_window_size: i32 = 65535;
pub const default_header_table_size: u32 = 4096;
pub const client_magic = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";
pub const client_magic_len: usize = 24;
pub const default_max_settings: usize = 32;
pub const initial_max_concurrent_streams: u32 = 0xffffffff;
pub const max_frame_size_min: u32 = 1 << 14;
pub const max_frame_size_max: u32 = (1 << 24) - 1;
pub const frame_header_length: usize = 9;

//
// nghttp2's internal limits (nghttp2_frame.h and nghttp2_session.h): the largest
// payload a frame buffer holds, which is also the largest DATA payload sent; the
// header block size limit; the largest padding; and the defaults of the session's
// flood and rate limits.
//
const max_payload_length: usize = 16384;
const data_payload_length: usize = max_frame_size_min;
const max_headers_length: usize = 65536;
const settings_entry_length: usize = 6;
const priority_spec_length: usize = 5;
const max_pad_length: usize = 256;
const default_max_obq_flood_item: usize = 1000;
const default_max_concurrent_streams: u32 = 0xffffffff;
const default_stream_reset_burst: u64 = 1000;
const default_stream_reset_rate: u64 = 33;
const default_glitch_burst: u64 = 10000;
const default_glitch_rate: u64 = 330;
const default_max_continuations: usize = 8;
const default_max_outbound_queue_size: usize = 5000;
const max_incoming_reserved_streams: usize = 200;
const stream_id_mask: u32 = 0x7fffffff;

//
// RFC 9218 extensible priorities: the default urgency, the lowest, the number of
// urgency levels, and the bit of a packed priority byte that marks it incremental.
//
const extpri_default_urgency: u8 = 3;
const extpri_urgency_high: u8 = 0;
const extpri_urgency_low: u8 = 7;
const extpri_urgency_levels: usize = 8;
const extpri_inc_mask: u8 = 0x80;

//
// The kind of a HEADERS frame, nghttp2_headers_category.
//
pub const HeadersCategory = enum(u8) { request = 0, response = 1, push_response = 2, headers = 3 };

//
// A header field, nghttp2_nv.
//
pub const Nv = struct { name: []const u8, value: []const u8, flags: u8 = 0 };

//
// A stream priority, nghttp2_priority_spec. nghttp2 1.71.0 ignores it apart from
// reporting what a received HEADERS frame carried.
//
pub const PrioritySpec = struct { stream_id: i32 = 0, weight: i32 = 16, exclusive: bool = false };

//
// One SETTINGS parameter, nghttp2_settings_entry.
//
pub const SettingsEntry = struct { settings_id: i32, value: u32 };

//
// A frame header, nghttp2_frame_hd.
//
pub const FrameHd = struct { length: usize, stream_id: i32, type: u8, flags: u8 };

//
// One received or sent frame, passed to the callbacks: nghttp2_frame. The slices it
// holds are valid only during the callback. A received HEADERS or PUSH_PROMISE frame
// carries no header fields here, as in nghttp2: they come through on_header.
//
pub const Frame = struct {
    hd: FrameHd,
    payload: union(enum) {
        data: struct { padlen: usize },
        headers: struct { padlen: usize, pri_spec: PrioritySpec, nva: []const Nv, cat: HeadersCategory },
        priority: struct { pri_spec: PrioritySpec },
        rst_stream: struct { error_code: u32 },
        settings: struct { iv: []const SettingsEntry },
        push_promise: struct { padlen: usize, nva: []const Nv, promised_stream_id: i32 },
        ping: struct { opaque_data: [8]u8 },
        goaway: struct { last_stream_id: i32, error_code: u32, opaque_data: []const u8 },
        window_update: struct { window_size_increment: i32 },
        altsvc: struct { origin: []const u8, field_value: []const u8 },
        origin: struct { ov: []const []const u8 },
        other: void,
    },
};

//
// The source of a stream's DATA, nghttp2_data_provider2. The engine calls read_callback
// when it wants to send DATA for the stream: the callback copies up to buf.len bytes
// into buf and returns the count, setting data_flags (eof, no_end_stream, no_copy), or
// returns err_deferred to wait for resume_data, err_temporal_callback_failure to reset
// the stream with INTERNAL_ERROR, err_pause, or err_callback_failure, which is fatal.
//
pub const DataProvider = struct {
    source: ?*anyopaque = null,
    read_callback: *const fn (session: *Session, stream_id: i32, buf: []u8, data_flags: *u32, source: ?*anyopaque, user_data: ?*anyopaque) isize,
};

//
// The callbacks, nghttp2_session_callbacks. All are optional, and each returns 0 or an
// nghttp2 error code with nghttp2's meaning. send_data is nghttp2's send_data_callback
// for DATA a read callback marked data_flag_no_copy: it gets the 9-byte frame header
// and the payload length, and must write the header, the pad length byte and padding
// when the frame is padded, and the payload itself, returning 0, err_wouldblock,
// err_pause or err_temporal_callback_failure.
//
pub const Callbacks = struct {
    on_begin_frame: ?*const fn (session: *Session, hd: *const FrameHd, user_data: ?*anyopaque) i32 = null,
    on_begin_headers: ?*const fn (session: *Session, frame: *const Frame, user_data: ?*anyopaque) i32 = null,
    on_header: ?*const fn (session: *Session, frame: *const Frame, name: []const u8, value: []const u8, flags: u8, user_data: ?*anyopaque) i32 = null,
    on_invalid_header: ?*const fn (session: *Session, frame: *const Frame, name: []const u8, value: []const u8, flags: u8, user_data: ?*anyopaque) i32 = null,
    on_frame_recv: ?*const fn (session: *Session, frame: *const Frame, user_data: ?*anyopaque) i32 = null,
    on_data_chunk_recv: ?*const fn (session: *Session, flags: u8, stream_id: i32, data: []const u8, user_data: ?*anyopaque) i32 = null,
    on_stream_close: ?*const fn (session: *Session, stream_id: i32, error_code: u32, user_data: ?*anyopaque) i32 = null,
    on_frame_send: ?*const fn (session: *Session, frame: *const Frame, user_data: ?*anyopaque) i32 = null,
    on_frame_not_send: ?*const fn (session: *Session, frame: *const Frame, lib_error_code: i32, user_data: ?*anyopaque) i32 = null,
    on_invalid_frame_recv: ?*const fn (session: *Session, frame: *const Frame, lib_error_code: i32, user_data: ?*anyopaque) i32 = null,
    error_callback2: ?*const fn (session: *Session, lib_error_code: i32, msg: []const u8, user_data: ?*anyopaque) i32 = null,
    select_padding: ?*const fn (session: *Session, frame: *const Frame, max_payloadlen: usize, user_data: ?*anyopaque) isize = null,
    before_frame_send: ?*const fn (session: *Session, frame: *const Frame, user_data: ?*anyopaque) i32 = null,
    send_data: ?*const fn (session: *Session, frame: *const Frame, framehd: []const u8, length: usize, source: ?*anyopaque, user_data: ?*anyopaque) i32 = null,
};

//
// The session options, nghttp2_option. Every default is nghttp2's own default, so an
// Option with no field set makes a session like nghttp2_session_client_new's.
// clock gives the monotonic time in seconds for the RST_STREAM and glitch rate limiters,
// as nghttp2_time_now_sec does; without it time does not advance, so the limiters never
// refill.
//
pub const Option = struct {
    no_auto_window_update: bool = false,
    peer_max_concurrent_streams: u32 = 100,
    max_reserved_remote_streams: u32 = 200,
    max_send_header_block_length: usize = 64 * 1024,
    max_deflate_dynamic_table_size: usize = 4096,
    max_settings: usize = 32,
    stream_reset_burst: u64 = 1000,
    stream_reset_rate: u64 = 33,
    no_rfc9113_leading_and_trailing_ws_validation: bool = false,
    no_closed_streams: bool = false,
    builtin_recv_extension_altsvc: bool = false,
    builtin_recv_extension_origin: bool = false,
    builtin_recv_extension_priority_update: bool = false,
    no_recv_client_magic: bool = false,
    no_http_messaging: bool = false,
    no_auto_ping_ack: bool = false,
    max_outbound_ack: usize = 1000,
    max_continuations: usize = 8,
    glitch_burst: u64 = 10000,
    glitch_rate: u64 = 330,
    max_outbound_queue_size: usize = 5000,
    clock: ?Clock = null,
};

//
// The clock of a session: a function that gives the seconds, and what it is called with.
//
pub const Clock = struct {
    context: *const anyopaque,
    seconds: *const fn (context: *const anyopaque) u64,
};

//
// Returns the message nghttp2_strerror gives for the library error code `code`.
//
pub fn strerror(code: i32) []const u8 {
    return switch (code) {
        0 => "Success",
        err_invalid_argument => "Invalid argument",
        err_buffer_error => "Out of buffer space",
        err_unsupported_version => "Unsupported SPDY version",
        err_wouldblock => "Operation would block",
        err_proto => "Protocol error",
        err_invalid_frame => "Invalid frame octets",
        err_eof => "EOF",
        err_deferred => "Data transfer deferred",
        err_stream_id_not_available => "No more Stream ID available",
        err_stream_closed => "Stream was already closed or invalid",
        err_stream_closing => "Stream is closing",
        err_stream_shut_wr => "The transmission is not allowed for this stream",
        err_invalid_stream_id => "Stream ID is invalid",
        err_invalid_stream_state => "Invalid stream state",
        err_deferred_data_exist => "Another DATA frame has already been deferred",
        err_start_stream_not_allowed => "request HEADERS is not allowed",
        err_goaway_already_sent => "GOAWAY has already been sent",
        err_invalid_header_block => "Invalid header block",
        err_invalid_state => "Invalid state",
        err_temporal_callback_failure => "The user callback function failed due to the temporal error",
        err_frame_size_error => "The length of the frame is invalid",
        err_header_comp => "Header compression/decompression error",
        err_flow_control => "Flow control error",
        err_insuff_bufsize => "Insufficient buffer size given to function",
        err_pause => "Callback was paused by the application",
        err_too_many_inflight_settings => "Too many inflight SETTINGS",
        err_push_disabled => "Server push is disabled by peer",
        err_data_exist => "DATA or HEADERS frame has already been submitted for the stream",
        err_session_closing => "The current session is closing",
        err_http_header => "Invalid HTTP header field was received",
        err_http_messaging => "Violation in HTTP messaging rule",
        err_refused_stream => "Stream was refused",
        err_internal => "Internal error",
        err_cancel => "Cancel",
        err_settings_expected => "When a local endpoint expects to receive SETTINGS frame, it receives an other type of frame",
        err_nomem => "Out of memory",
        err_callback_failure => "The user callback function failed",
        err_bad_client_magic => "Received bad client magic byte string",
        err_flooded => "Flooding was detected in this HTTP/2 session, and it must be closed",
        err_too_many_settings => "SETTINGS frame contained more than the maximum allowed entries",
        err_too_many_continuations => "Too many CONTINUATION frames following a HEADER frame",
        else => "Unknown error code",
    };
}

//
// Returns the name nghttp2_http2_strerror gives for the HTTP/2 error code `code`.
//
pub fn http2_strerror(code: u32) []const u8 {
    return switch (code) {
        no_error => "NO_ERROR",
        protocol_error => "PROTOCOL_ERROR",
        internal_error => "INTERNAL_ERROR",
        flow_control_error => "FLOW_CONTROL_ERROR",
        settings_timeout => "SETTINGS_TIMEOUT",
        stream_closed => "STREAM_CLOSED",
        frame_size_error => "FRAME_SIZE_ERROR",
        refused_stream => "REFUSED_STREAM",
        cancel => "CANCEL",
        compression_error => "COMPRESSION_ERROR",
        connect_error => "CONNECT_ERROR",
        enhance_your_calm => "ENHANCE_YOUR_CALM",
        inadequate_security => "INADEQUATE_SECURITY",
        http_1_1_required => "HTTP_1_1_REQUIRED",
        else => "unknown",
    };
}

//
// Returns whether the library error code `code` is fatal, nghttp2_is_fatal.
//
pub fn is_fatal(code: i32) bool {
    return code < err_fatal;
}

//
// Returns whether `code` is a non-fatal library error, nghttp2's is_non_fatal.
//
fn is_non_fatal(code: i32) bool {
    return code < 0 and code > err_fatal;
}

//
// Packs the SETTINGS entries `iv` into `buf` as a SETTINGS payload and returns its
// length, err_invalid_argument for an invalid entry, or err_insuff_bufsize when `buf`
// is too small: nghttp2_pack_settings_payload2.
//
pub fn pack_settings_payload(buf: []u8, iv: []const SettingsEntry) isize {
    if (!iv_check(iv)) return err_invalid_argument;
    if (buf.len < iv.len * settings_entry_length) return err_insuff_bufsize;
    return @intCast(pack_settings_entries(buf, iv));
}

//
// Writes the SETTINGS entries `iv` into `buf` and returns the bytes written,
// nghttp2_frame_pack_settings_payload.
//
fn pack_settings_entries(buf: []u8, iv: []const SettingsEntry) usize {
    for (iv, 0..) |entry, index| {
        const at = index * settings_entry_length;
        std.mem.writeInt(u16, buf[at..][0..2], @truncate(@as(u32, @bitCast(entry.settings_id))), .big);
        std.mem.writeInt(u32, buf[at + 2 ..][0..4], entry.value, .big);
    }
    return iv.len * settings_entry_length;
}

//
// Returns whether every SETTINGS entry in `iv` has a value its parameter allows,
// nghttp2_iv_check.
//
fn iv_check(iv: []const SettingsEntry) bool {
    for (iv) |entry| {
        switch (entry.settings_id) {
            settings_enable_push, settings_enable_connect_protocol, settings_no_rfc7540_priorities => {
                if (entry.value != 0 and entry.value != 1) return false;
            },
            settings_initial_window_size => {
                if (entry.value > @as(u32, @intCast(max_window_size))) return false;
            },
            settings_max_frame_size => {
                if (entry.value < max_frame_size_min or entry.value > max_frame_size_max) return false;
            },
            else => {},
        }
    }
    return true;
}

//
// Returns the smaller of two i32 values.
//
fn min_i32(a: i32, b: i32) i32 {
    return if (a < b) a else b;
}

//
// Returns whether a WINDOW_UPDATE should be sent for `recv_window_size` bytes received
// against a window of `local_window_size`: when at least half the window is used,
// nghttp2_should_send_window_update.
//
fn should_send_window_update(local_window_size: i32, recv_window_size: i32) bool {
    return recv_window_size > 0 and local_window_size > 0 and recv_window_size >= @divTrunc(local_window_size, 2);
}

//
// Applies a WINDOW_UPDATE of `delta.*` the local endpoint is about to send, or a
// reduction of the window when it is negative, to the local window, the received
// byte count and the reduction carried from earlier, leaving in `delta.*` the
// increment to send: nghttp2_adjust_local_window_size.
//
fn adjust_local_window_size(local_window_size: *i32, recv_window_size: *i32, recv_reduction: *i32, delta: *i32) i32 {
    if (delta.* > 0) {
        const new_recv_window_size: i64 = @as(i64, @max(0, recv_window_size.*)) - delta.*;
        if (new_recv_window_size >= 0) {
            recv_window_size.* = @intCast(new_recv_window_size);
            return 0;
        }
        const grow: i32 = @intCast(-new_recv_window_size);
        if (local_window_size.* > max_window_size - grow) return err_flow_control;
        local_window_size.* += grow;
        const recv_reduction_delta = min_i32(recv_reduction.*, grow);
        recv_reduction.* -= recv_reduction_delta;
        if (recv_window_size.* < 0) {
            recv_window_size.* += recv_reduction_delta;
        } else {
            recv_window_size.* = recv_reduction_delta;
        }
        delta.* -= recv_reduction_delta;
        return 0;
    }
    if (@as(i64, local_window_size.*) + delta.* < 0 or
        @as(i64, recv_window_size.*) < @as(i64, std.math.minInt(i32)) - delta.* or
        @as(i64, recv_reduction.*) > @as(i64, std.math.maxInt(i32)) + delta.*)
    {
        return err_flow_control;
    }
    local_window_size.* += delta.*;
    recv_window_size.* += delta.*;
    recv_reduction.* -= delta.*;
    delta.* = 0;
    return 0;
}

//
// Grows the local window by `delta.*`, returning what the reduction carried from
// earlier takes back out of it: nghttp2_increase_local_window_size.
//
fn increase_local_window_size(local_window_size: *i32, recv_window_size: *i32, recv_reduction: *i32, delta: *i32) i32 {
    const grow = delta.*;
    assert(grow >= 0);
    if (local_window_size.* > max_window_size - grow) return err_flow_control;
    local_window_size.* += grow;
    const recv_reduction_delta = min_i32(recv_reduction.*, grow);
    recv_reduction.* -= recv_reduction_delta;
    recv_window_size.* += recv_reduction_delta;
    delta.* -= recv_reduction_delta;
    return 0;
}

//
// The character classes of nghttp2_helper.c and nghttp2_http.c: the bytes a header
// field name may hold (1, or 2 for an upper-case letter), a field value, a :method, a
// :path and an :authority (the last without '@', as nghttp2_http.c checks it).
//
const valid_name_chars = make_class("!#$%&'*+-.0123456789^_`abcdefghijklmnopqrstuvwxyz|~", "ABCDEFGHIJKLMNOPQRSTUVWXYZ");
const valid_value_chars = make_value_class();
const valid_method_chars = make_class("!#$%&'*+-.0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ^_`abcdefghijklmnopqrstuvwxyz|~", "");
const valid_path_chars = make_path_class();
const valid_authority_chars = make_class("!$%&'()*+,-.0123456789:;=ABCDEFGHIJKLMNOPQRSTUVWXYZ[]_abcdefghijklmnopqrstuvwxyz~", "");

//
// Builds a 256-entry class table marking the bytes of `ones` with 1 and those of
// `twos` with 2.
//
fn make_class(comptime ones: []const u8, comptime twos: []const u8) [256]u8 {
    var table = [_]u8{0} ** 256;
    for (ones) |byte| table[byte] = 1;
    for (twos) |byte| table[byte] = 2;
    return table;
}

//
// Builds the class table of field-value bytes: tab, space, visible ASCII and 0x80-0xff.
//
fn make_value_class() [256]u8 {
    var table = [_]u8{0} ** 256;
    table['\t'] = 1;
    for (0x20..0x7f) |byte| table[byte] = 1;
    for (0x80..0x100) |byte| table[byte] = 1;
    return table;
}

//
// Builds the class table of :path bytes: visible ASCII and 0x80-0xff.
//
fn make_path_class() [256]u8 {
    var table = [_]u8{0} ** 256;
    for (0x21..0x7f) |byte| table[byte] = 1;
    for (0x80..0x100) |byte| table[byte] = 1;
    return table;
}

//
// Returns 1 when every byte of the non-empty `name` is a lower-case token character,
// 2 when the first offending byte is an upper-case letter, and 0 otherwise:
// nghttp2_check_nonempty_header_name.
//
fn check_nonempty_header_name(name: []const u8) u8 {
    for (name) |byte| {
        const class = valid_name_chars[byte];
        if (class != 1) return class;
    }
    return 1;
}

//
// Returns whether every byte of `value` may appear in a field value,
// nghttp2_check_header_value.
//
fn check_header_value_bytes(value: []const u8) bool {
    for (value) |byte| {
        if (valid_value_chars[byte] == 0) return false;
    }
    return true;
}

//
// Returns whether `value` is a valid field value with no leading or trailing space or
// tab, nghttp2_check_header_value_rfc9113.
//
fn check_header_value_rfc9113(value: []const u8) bool {
    if (value.len == 0) return true;
    const first = value[0];
    const last = value[value.len - 1];
    if (first == ' ' or first == '\t' or last == ' ' or last == '\t') return false;
    return check_header_value_bytes(value);
}

//
// Returns whether `value` is a non-empty token, as a :method must be,
// nghttp2_check_method.
//
fn check_method(value: []const u8) bool {
    if (value.len == 0) return false;
    for (value) |byte| {
        if (valid_method_chars[byte] == 0) return false;
    }
    return true;
}

//
// Returns whether every byte of `value` may appear in a :path, nghttp2_check_path.
//
fn check_path_bytes(value: []const u8) bool {
    for (value) |byte| {
        if (valid_path_chars[byte] == 0) return false;
    }
    return true;
}

//
// Returns whether every byte of `value` may appear in an :authority or host field,
// nghttp2_http.c's check_authority.
//
fn check_authority(value: []const u8) bool {
    for (value) |byte| {
        if (valid_authority_chars[byte] == 0) return false;
    }
    return true;
}

//
// Returns `byte` lower-cased, nghttp2_downcase_byte.
//
fn downcase(byte: u8) u8 {
    return if (byte >= 'A' and byte <= 'Z') byte + 32 else byte;
}

//
// Returns whether `lower` equals `other` ignoring the case of `other`, nghttp2's
// memieq with its length check (lstrieq).
//
fn lstrieq(lower: []const u8, other: []const u8) bool {
    if (lower.len != other.len) return false;
    for (lower, other) |a, b| {
        if (a != downcase(b)) return false;
    }
    return true;
}

// ---------------------------------------------------------------------------------
// Huffman coding (RFC 7541 Appendix B), nghttp2_hd_huffman.c.
// ---------------------------------------------------------------------------------

//
// One symbol's Huffman code: its length in bits and the code left-aligned in 32 bits,
// nghttp2_huff_sym. The table is nghttp2_hd_huffman_data.c's huff_sym_table, symbols
// 0 to 255 and EOS (256).
//
const HuffSym = struct { bits: u8, code: u32 };

const huff_sym_table = [257]HuffSym{
    .{ .bits = 13, .code = 0xFFC00000 }, .{ .bits = 23, .code = 0xFFFFB000 }, .{ .bits = 28, .code = 0xFFFFFE20 },
    .{ .bits = 28, .code = 0xFFFFFE30 }, .{ .bits = 28, .code = 0xFFFFFE40 }, .{ .bits = 28, .code = 0xFFFFFE50 },
    .{ .bits = 28, .code = 0xFFFFFE60 }, .{ .bits = 28, .code = 0xFFFFFE70 }, .{ .bits = 28, .code = 0xFFFFFE80 },
    .{ .bits = 24, .code = 0xFFFFEA00 }, .{ .bits = 30, .code = 0xFFFFFFF0 }, .{ .bits = 28, .code = 0xFFFFFE90 },
    .{ .bits = 28, .code = 0xFFFFFEA0 }, .{ .bits = 30, .code = 0xFFFFFFF4 }, .{ .bits = 28, .code = 0xFFFFFEB0 },
    .{ .bits = 28, .code = 0xFFFFFEC0 }, .{ .bits = 28, .code = 0xFFFFFED0 }, .{ .bits = 28, .code = 0xFFFFFEE0 },
    .{ .bits = 28, .code = 0xFFFFFEF0 }, .{ .bits = 28, .code = 0xFFFFFF00 }, .{ .bits = 28, .code = 0xFFFFFF10 },
    .{ .bits = 28, .code = 0xFFFFFF20 }, .{ .bits = 30, .code = 0xFFFFFFF8 }, .{ .bits = 28, .code = 0xFFFFFF30 },
    .{ .bits = 28, .code = 0xFFFFFF40 }, .{ .bits = 28, .code = 0xFFFFFF50 }, .{ .bits = 28, .code = 0xFFFFFF60 },
    .{ .bits = 28, .code = 0xFFFFFF70 }, .{ .bits = 28, .code = 0xFFFFFF80 }, .{ .bits = 28, .code = 0xFFFFFF90 },
    .{ .bits = 28, .code = 0xFFFFFFA0 }, .{ .bits = 28, .code = 0xFFFFFFB0 }, .{ .bits = 6, .code = 0x50000000 },
    .{ .bits = 10, .code = 0xFE000000 }, .{ .bits = 10, .code = 0xFE400000 }, .{ .bits = 12, .code = 0xFFA00000 },
    .{ .bits = 13, .code = 0xFFC80000 }, .{ .bits = 6, .code = 0x54000000 },  .{ .bits = 8, .code = 0xF8000000 },
    .{ .bits = 11, .code = 0xFF400000 }, .{ .bits = 10, .code = 0xFE800000 }, .{ .bits = 10, .code = 0xFEC00000 },
    .{ .bits = 8, .code = 0xF9000000 },  .{ .bits = 11, .code = 0xFF600000 }, .{ .bits = 8, .code = 0xFA000000 },
    .{ .bits = 6, .code = 0x58000000 },  .{ .bits = 6, .code = 0x5C000000 },  .{ .bits = 6, .code = 0x60000000 },
    .{ .bits = 5, .code = 0x0 },         .{ .bits = 5, .code = 0x8000000 },   .{ .bits = 5, .code = 0x10000000 },
    .{ .bits = 6, .code = 0x64000000 },  .{ .bits = 6, .code = 0x68000000 },  .{ .bits = 6, .code = 0x6C000000 },
    .{ .bits = 6, .code = 0x70000000 },  .{ .bits = 6, .code = 0x74000000 },  .{ .bits = 6, .code = 0x78000000 },
    .{ .bits = 6, .code = 0x7C000000 },  .{ .bits = 7, .code = 0xB8000000 },  .{ .bits = 8, .code = 0xFB000000 },
    .{ .bits = 15, .code = 0xFFF80000 }, .{ .bits = 6, .code = 0x80000000 },  .{ .bits = 12, .code = 0xFFB00000 },
    .{ .bits = 10, .code = 0xFF000000 }, .{ .bits = 13, .code = 0xFFD00000 }, .{ .bits = 6, .code = 0x84000000 },
    .{ .bits = 7, .code = 0xBA000000 },  .{ .bits = 7, .code = 0xBC000000 },  .{ .bits = 7, .code = 0xBE000000 },
    .{ .bits = 7, .code = 0xC0000000 },  .{ .bits = 7, .code = 0xC2000000 },  .{ .bits = 7, .code = 0xC4000000 },
    .{ .bits = 7, .code = 0xC6000000 },  .{ .bits = 7, .code = 0xC8000000 },  .{ .bits = 7, .code = 0xCA000000 },
    .{ .bits = 7, .code = 0xCC000000 },  .{ .bits = 7, .code = 0xCE000000 },  .{ .bits = 7, .code = 0xD0000000 },
    .{ .bits = 7, .code = 0xD2000000 },  .{ .bits = 7, .code = 0xD4000000 },  .{ .bits = 7, .code = 0xD6000000 },
    .{ .bits = 7, .code = 0xD8000000 },  .{ .bits = 7, .code = 0xDA000000 },  .{ .bits = 7, .code = 0xDC000000 },
    .{ .bits = 7, .code = 0xDE000000 },  .{ .bits = 7, .code = 0xE0000000 },  .{ .bits = 7, .code = 0xE2000000 },
    .{ .bits = 7, .code = 0xE4000000 },  .{ .bits = 8, .code = 0xFC000000 },  .{ .bits = 7, .code = 0xE6000000 },
    .{ .bits = 8, .code = 0xFD000000 },  .{ .bits = 13, .code = 0xFFD80000 }, .{ .bits = 19, .code = 0xFFFE0000 },
    .{ .bits = 13, .code = 0xFFE00000 }, .{ .bits = 14, .code = 0xFFF00000 }, .{ .bits = 6, .code = 0x88000000 },
    .{ .bits = 15, .code = 0xFFFA0000 }, .{ .bits = 5, .code = 0x18000000 },  .{ .bits = 6, .code = 0x8C000000 },
    .{ .bits = 5, .code = 0x20000000 },  .{ .bits = 6, .code = 0x90000000 },  .{ .bits = 5, .code = 0x28000000 },
    .{ .bits = 6, .code = 0x94000000 },  .{ .bits = 6, .code = 0x98000000 },  .{ .bits = 6, .code = 0x9C000000 },
    .{ .bits = 5, .code = 0x30000000 },  .{ .bits = 7, .code = 0xE8000000 },  .{ .bits = 7, .code = 0xEA000000 },
    .{ .bits = 6, .code = 0xA0000000 },  .{ .bits = 6, .code = 0xA4000000 },  .{ .bits = 6, .code = 0xA8000000 },
    .{ .bits = 5, .code = 0x38000000 },  .{ .bits = 6, .code = 0xAC000000 },  .{ .bits = 7, .code = 0xEC000000 },
    .{ .bits = 6, .code = 0xB0000000 },  .{ .bits = 5, .code = 0x40000000 },  .{ .bits = 5, .code = 0x48000000 },
    .{ .bits = 6, .code = 0xB4000000 },  .{ .bits = 7, .code = 0xEE000000 },  .{ .bits = 7, .code = 0xF0000000 },
    .{ .bits = 7, .code = 0xF2000000 },  .{ .bits = 7, .code = 0xF4000000 },  .{ .bits = 7, .code = 0xF6000000 },
    .{ .bits = 15, .code = 0xFFFC0000 }, .{ .bits = 11, .code = 0xFF800000 }, .{ .bits = 14, .code = 0xFFF40000 },
    .{ .bits = 13, .code = 0xFFE80000 }, .{ .bits = 28, .code = 0xFFFFFFC0 }, .{ .bits = 20, .code = 0xFFFE6000 },
    .{ .bits = 22, .code = 0xFFFF4800 }, .{ .bits = 20, .code = 0xFFFE7000 }, .{ .bits = 20, .code = 0xFFFE8000 },
    .{ .bits = 22, .code = 0xFFFF4C00 }, .{ .bits = 22, .code = 0xFFFF5000 }, .{ .bits = 22, .code = 0xFFFF5400 },
    .{ .bits = 23, .code = 0xFFFFB200 }, .{ .bits = 22, .code = 0xFFFF5800 }, .{ .bits = 23, .code = 0xFFFFB400 },
    .{ .bits = 23, .code = 0xFFFFB600 }, .{ .bits = 23, .code = 0xFFFFB800 }, .{ .bits = 23, .code = 0xFFFFBA00 },
    .{ .bits = 23, .code = 0xFFFFBC00 }, .{ .bits = 24, .code = 0xFFFFEB00 }, .{ .bits = 23, .code = 0xFFFFBE00 },
    .{ .bits = 24, .code = 0xFFFFEC00 }, .{ .bits = 24, .code = 0xFFFFED00 }, .{ .bits = 22, .code = 0xFFFF5C00 },
    .{ .bits = 23, .code = 0xFFFFC000 }, .{ .bits = 24, .code = 0xFFFFEE00 }, .{ .bits = 23, .code = 0xFFFFC200 },
    .{ .bits = 23, .code = 0xFFFFC400 }, .{ .bits = 23, .code = 0xFFFFC600 }, .{ .bits = 23, .code = 0xFFFFC800 },
    .{ .bits = 21, .code = 0xFFFEE000 }, .{ .bits = 22, .code = 0xFFFF6000 }, .{ .bits = 23, .code = 0xFFFFCA00 },
    .{ .bits = 22, .code = 0xFFFF6400 }, .{ .bits = 23, .code = 0xFFFFCC00 }, .{ .bits = 23, .code = 0xFFFFCE00 },
    .{ .bits = 24, .code = 0xFFFFEF00 }, .{ .bits = 22, .code = 0xFFFF6800 }, .{ .bits = 21, .code = 0xFFFEE800 },
    .{ .bits = 20, .code = 0xFFFE9000 }, .{ .bits = 22, .code = 0xFFFF6C00 }, .{ .bits = 22, .code = 0xFFFF7000 },
    .{ .bits = 23, .code = 0xFFFFD000 }, .{ .bits = 23, .code = 0xFFFFD200 }, .{ .bits = 21, .code = 0xFFFEF000 },
    .{ .bits = 23, .code = 0xFFFFD400 }, .{ .bits = 22, .code = 0xFFFF7400 }, .{ .bits = 22, .code = 0xFFFF7800 },
    .{ .bits = 24, .code = 0xFFFFF000 }, .{ .bits = 21, .code = 0xFFFEF800 }, .{ .bits = 22, .code = 0xFFFF7C00 },
    .{ .bits = 23, .code = 0xFFFFD600 }, .{ .bits = 23, .code = 0xFFFFD800 }, .{ .bits = 21, .code = 0xFFFF0000 },
    .{ .bits = 21, .code = 0xFFFF0800 }, .{ .bits = 22, .code = 0xFFFF8000 }, .{ .bits = 21, .code = 0xFFFF1000 },
    .{ .bits = 23, .code = 0xFFFFDA00 }, .{ .bits = 22, .code = 0xFFFF8400 }, .{ .bits = 23, .code = 0xFFFFDC00 },
    .{ .bits = 23, .code = 0xFFFFDE00 }, .{ .bits = 20, .code = 0xFFFEA000 }, .{ .bits = 22, .code = 0xFFFF8800 },
    .{ .bits = 22, .code = 0xFFFF8C00 }, .{ .bits = 22, .code = 0xFFFF9000 }, .{ .bits = 23, .code = 0xFFFFE000 },
    .{ .bits = 22, .code = 0xFFFF9400 }, .{ .bits = 22, .code = 0xFFFF9800 }, .{ .bits = 23, .code = 0xFFFFE200 },
    .{ .bits = 26, .code = 0xFFFFF800 }, .{ .bits = 26, .code = 0xFFFFF840 }, .{ .bits = 20, .code = 0xFFFEB000 },
    .{ .bits = 19, .code = 0xFFFE2000 }, .{ .bits = 22, .code = 0xFFFF9C00 }, .{ .bits = 23, .code = 0xFFFFE400 },
    .{ .bits = 22, .code = 0xFFFFA000 }, .{ .bits = 25, .code = 0xFFFFF600 }, .{ .bits = 26, .code = 0xFFFFF880 },
    .{ .bits = 26, .code = 0xFFFFF8C0 }, .{ .bits = 26, .code = 0xFFFFF900 }, .{ .bits = 27, .code = 0xFFFFFBC0 },
    .{ .bits = 27, .code = 0xFFFFFBE0 }, .{ .bits = 26, .code = 0xFFFFF940 }, .{ .bits = 24, .code = 0xFFFFF100 },
    .{ .bits = 25, .code = 0xFFFFF680 }, .{ .bits = 19, .code = 0xFFFE4000 }, .{ .bits = 21, .code = 0xFFFF1800 },
    .{ .bits = 26, .code = 0xFFFFF980 }, .{ .bits = 27, .code = 0xFFFFFC00 }, .{ .bits = 27, .code = 0xFFFFFC20 },
    .{ .bits = 26, .code = 0xFFFFF9C0 }, .{ .bits = 27, .code = 0xFFFFFC40 }, .{ .bits = 24, .code = 0xFFFFF200 },
    .{ .bits = 21, .code = 0xFFFF2000 }, .{ .bits = 21, .code = 0xFFFF2800 }, .{ .bits = 26, .code = 0xFFFFFA00 },
    .{ .bits = 26, .code = 0xFFFFFA40 }, .{ .bits = 28, .code = 0xFFFFFFD0 }, .{ .bits = 27, .code = 0xFFFFFC60 },
    .{ .bits = 27, .code = 0xFFFFFC80 }, .{ .bits = 27, .code = 0xFFFFFCA0 }, .{ .bits = 20, .code = 0xFFFEC000 },
    .{ .bits = 24, .code = 0xFFFFF300 }, .{ .bits = 20, .code = 0xFFFED000 }, .{ .bits = 21, .code = 0xFFFF3000 },
    .{ .bits = 22, .code = 0xFFFFA400 }, .{ .bits = 21, .code = 0xFFFF3800 }, .{ .bits = 21, .code = 0xFFFF4000 },
    .{ .bits = 23, .code = 0xFFFFE600 }, .{ .bits = 22, .code = 0xFFFFA800 }, .{ .bits = 22, .code = 0xFFFFAC00 },
    .{ .bits = 25, .code = 0xFFFFF700 }, .{ .bits = 25, .code = 0xFFFFF780 }, .{ .bits = 24, .code = 0xFFFFF400 },
    .{ .bits = 24, .code = 0xFFFFF500 }, .{ .bits = 26, .code = 0xFFFFFA80 }, .{ .bits = 23, .code = 0xFFFFE800 },
    .{ .bits = 26, .code = 0xFFFFFAC0 }, .{ .bits = 27, .code = 0xFFFFFCC0 }, .{ .bits = 26, .code = 0xFFFFFB00 },
    .{ .bits = 26, .code = 0xFFFFFB40 }, .{ .bits = 27, .code = 0xFFFFFCE0 }, .{ .bits = 27, .code = 0xFFFFFD00 },
    .{ .bits = 27, .code = 0xFFFFFD20 }, .{ .bits = 27, .code = 0xFFFFFD40 }, .{ .bits = 27, .code = 0xFFFFFD60 },
    .{ .bits = 28, .code = 0xFFFFFFE0 }, .{ .bits = 27, .code = 0xFFFFFD80 }, .{ .bits = 27, .code = 0xFFFFFDA0 },
    .{ .bits = 27, .code = 0xFFFFFDC0 }, .{ .bits = 27, .code = 0xFFFFFDE0 }, .{ .bits = 27, .code = 0xFFFFFE00 },
    .{ .bits = 26, .code = 0xFFFFFB80 }, .{ .bits = 30, .code = 0xFFFFFFFC },
};

//
// The Huffman decoding tree, built at compile time from huff_sym_table: node 0 is the
// root, and each node's two children are another node's index or, with bit 15 set, a
// symbol.
//
const huff_leaf_bit: u16 = 0x8000;
const huff_tree: [256][2]u16 = build_huff_tree();

//
// Builds the Huffman decoding tree from huff_sym_table.
//
fn build_huff_tree() [256][2]u16 {
    @setEvalBranchQuota(100000);
    var nodes: [256][2]u16 = undefined;
    for (&nodes) |*node| node.* = .{ 0xffff, 0xffff };
    var count: u16 = 1;
    for (huff_sym_table, 0..) |sym, symbol| {
        var node: u16 = 0;
        var bit_index: u8 = 0;
        while (bit_index < sym.bits) : (bit_index += 1) {
            const bit: u1 = @truncate(sym.code >> @intCast(31 - bit_index));
            if (bit_index == sym.bits - 1) {
                nodes[node][bit] = huff_leaf_bit | @as(u16, symbol);
            } else {
                if (nodes[node][bit] == 0xffff) {
                    nodes[node][bit] = count;
                    count += 1;
                }
                node = nodes[node][bit];
            }
        }
    }
    return nodes;
}

//
// Returns the length in bytes of `src` Huffman-encoded, nghttp2_hd_huff_encode_count.
//
fn huff_encode_count(src: []const u8) usize {
    var bits: usize = 0;
    for (src) |byte| bits += huff_sym_table[byte].bits;
    return (bits + 7) / 8;
}

//
// Appends `src` Huffman-encoded to `out`, padded with the most significant bits of EOS,
// nghttp2_hd_huff_encode.
//
fn huff_encode(allocator: Allocator, out: *std.ArrayList(u8), src: []const u8) error{OutOfMemory}!void {
    var code: u64 = 0;
    var bits: u7 = 0;
    for (src) |byte| {
        const sym = huff_sym_table[byte];
        code |= @as(u64, sym.code) << @intCast(32 - @as(u7, bits));
        bits += @intCast(sym.bits);
        while (bits >= 8) {
            try out.append(allocator, @truncate(code >> 56));
            code <<= 8;
            bits -= 8;
        }
    }
    if (bits != 0) {
        const pad: u8 = @intCast((@as(u16, 1) << @intCast(8 - @as(u8, bits))) - 1);
        try out.append(allocator, @as(u8, @truncate(code >> 56)) | pad);
    }
}

//
// The state of a Huffman decoding that spans several input chunks: the tree node
// reached, how many bits were read since the last symbol, and whether they were all
// ones, which with at most 7 of them is a valid end (RFC 7541 section 5.2).
//
const HuffDecodeState = struct {
    node: u16 = 0,
    depth: u8 = 0,
    ones: bool = true,
};

//
// Decodes the Huffman-encoded `src` into `out`, continuing `state`. With `final` set the
// string must end here on a symbol boundary or in at most 7 bits of EOS padding.
// Returns err_header_comp for an EOS symbol in the string or a bad end,
// nghttp2_hd_huff_decode with its failure check.
//
fn huff_decode(allocator: Allocator, state: *HuffDecodeState, out: *std.ArrayList(u8), src: []const u8, final: bool) error{OutOfMemory}!i32 {
    for (src) |byte| {
        var shift: u4 = 8;
        while (shift > 0) {
            shift -= 1;
            const bit: u1 = @truncate(byte >> @intCast(shift));
            state.ones = state.ones and bit == 1;
            state.depth +|= 1;
            const next = huff_tree[state.node][bit];
            if (next & huff_leaf_bit != 0) {
                const symbol = next & ~huff_leaf_bit;
                if (symbol == 256) return err_header_comp;
                try out.append(allocator, @intCast(symbol));
                state.* = .{};
            } else {
                state.node = next;
            }
        }
    }
    if (final and !(state.node == 0 or (state.depth <= 7 and state.ones))) return err_header_comp;
    return 0;
}

// ---------------------------------------------------------------------------------
// HPACK (RFC 7541), nghttp2_hd.c.
// ---------------------------------------------------------------------------------

//
// The per-entry overhead RFC 7541 adds to a dynamic table entry's size, the largest
// string length the decoder accepts, and the static table's length.
//
const hd_entry_overhead: usize = 32;
const hd_max_nv: usize = 65536;
const static_table_length: usize = 61;

//
// nghttp2's header field name tokens: the index of a name's first static table entry,
// or one of the extra names nghttp2 checks, or -1 for any other name.
//
const token_authority: i32 = 0;
const token_method: i32 = 1;
const token_path: i32 = 3;
const token_scheme: i32 = 5;
const token_status: i32 = 7;
const token_age: i32 = 20;
const token_authorization: i32 = 22;
const token_content_length: i32 = 27;
const token_cookie: i32 = 31;
const token_etag: i32 = 33;
const token_host: i32 = 37;
const token_if_modified_since: i32 = 39;
const token_if_none_match: i32 = 40;
const token_location: i32 = 45;
const token_set_cookie: i32 = 54;
const token_transfer_encoding: i32 = 56;
const token_www_authenticate: i32 = 60;
const token_te: i32 = 61;
const token_connection: i32 = 62;
const token_keep_alive: i32 = 63;
const token_proxy_connection: i32 = 64;
const token_upgrade: i32 = 65;
const token_protocol: i32 = 66;
const token_priority: i32 = 67;

//
// One entry of the HPACK static table, with its name's token.
//
const StaticEntry = struct { name: []const u8, value: []const u8, token: i32 };

const static_table = [static_table_length]StaticEntry{
    .{ .name = ":authority", .value = "", .token = 0 },
    .{ .name = ":method", .value = "GET", .token = 1 },
    .{ .name = ":method", .value = "POST", .token = 1 },
    .{ .name = ":path", .value = "/", .token = 3 },
    .{ .name = ":path", .value = "/index.html", .token = 3 },
    .{ .name = ":scheme", .value = "http", .token = 5 },
    .{ .name = ":scheme", .value = "https", .token = 5 },
    .{ .name = ":status", .value = "200", .token = 7 },
    .{ .name = ":status", .value = "204", .token = 7 },
    .{ .name = ":status", .value = "206", .token = 7 },
    .{ .name = ":status", .value = "304", .token = 7 },
    .{ .name = ":status", .value = "400", .token = 7 },
    .{ .name = ":status", .value = "404", .token = 7 },
    .{ .name = ":status", .value = "500", .token = 7 },
    .{ .name = "accept-charset", .value = "", .token = 14 },
    .{ .name = "accept-encoding", .value = "gzip, deflate", .token = 15 },
    .{ .name = "accept-language", .value = "", .token = 16 },
    .{ .name = "accept-ranges", .value = "", .token = 17 },
    .{ .name = "accept", .value = "", .token = 18 },
    .{ .name = "access-control-allow-origin", .value = "", .token = 19 },
    .{ .name = "age", .value = "", .token = 20 },
    .{ .name = "allow", .value = "", .token = 21 },
    .{ .name = "authorization", .value = "", .token = 22 },
    .{ .name = "cache-control", .value = "", .token = 23 },
    .{ .name = "content-disposition", .value = "", .token = 24 },
    .{ .name = "content-encoding", .value = "", .token = 25 },
    .{ .name = "content-language", .value = "", .token = 26 },
    .{ .name = "content-length", .value = "", .token = 27 },
    .{ .name = "content-location", .value = "", .token = 28 },
    .{ .name = "content-range", .value = "", .token = 29 },
    .{ .name = "content-type", .value = "", .token = 30 },
    .{ .name = "cookie", .value = "", .token = 31 },
    .{ .name = "date", .value = "", .token = 32 },
    .{ .name = "etag", .value = "", .token = 33 },
    .{ .name = "expect", .value = "", .token = 34 },
    .{ .name = "expires", .value = "", .token = 35 },
    .{ .name = "from", .value = "", .token = 36 },
    .{ .name = "host", .value = "", .token = 37 },
    .{ .name = "if-match", .value = "", .token = 38 },
    .{ .name = "if-modified-since", .value = "", .token = 39 },
    .{ .name = "if-none-match", .value = "", .token = 40 },
    .{ .name = "if-range", .value = "", .token = 41 },
    .{ .name = "if-unmodified-since", .value = "", .token = 42 },
    .{ .name = "last-modified", .value = "", .token = 43 },
    .{ .name = "link", .value = "", .token = 44 },
    .{ .name = "location", .value = "", .token = 45 },
    .{ .name = "max-forwards", .value = "", .token = 46 },
    .{ .name = "proxy-authenticate", .value = "", .token = 47 },
    .{ .name = "proxy-authorization", .value = "", .token = 48 },
    .{ .name = "range", .value = "", .token = 49 },
    .{ .name = "referer", .value = "", .token = 50 },
    .{ .name = "refresh", .value = "", .token = 51 },
    .{ .name = "retry-after", .value = "", .token = 52 },
    .{ .name = "server", .value = "", .token = 53 },
    .{ .name = "set-cookie", .value = "", .token = 54 },
    .{ .name = "strict-transport-security", .value = "", .token = 55 },
    .{ .name = "transfer-encoding", .value = "", .token = 56 },
    .{ .name = "user-agent", .value = "", .token = 57 },
    .{ .name = "vary", .value = "", .token = 58 },
    .{ .name = "via", .value = "", .token = 59 },
    .{ .name = "www-authenticate", .value = "", .token = 60 },
};

//
// The names with tokens past the static table, in token order from token_te.
//
const extra_token_names = [_][]const u8{ "te", "connection", "keep-alive", "proxy-connection", "upgrade", ":protocol", "priority" };

//
// Returns the token of the header field name `name`, compared exactly (names are
// lower-case by then), or -1: nghttp2_hd.c's lookup_token.
//
fn lookup_token(name: []const u8) i32 {
    for (static_table, 0..) |entry, index| {
        if (entry.token != @as(i32, @intCast(index))) continue;
        if (std.mem.eql(u8, entry.name, name)) return entry.token;
    }
    for (extra_token_names, 0..) |extra, index| {
        if (std.mem.eql(u8, extra, name)) return token_te + @as(i32, @intCast(index));
    }
    return -1;
}

//
// Returns the size RFC 7541 counts for a dynamic table entry, nghttp2's entry_room.
//
fn entry_room(name_length: usize, value_length: usize) usize {
    return hd_entry_overhead + name_length + value_length;
}

//
// A header field as the decoder gives it: name, value, token and nv flags,
// nghttp2_hd_nv. Its slices are valid until the next decoding call.
//
pub const HdNv = struct { name: []const u8, value: []const u8, token: i32, flags: u8 };

//
// One dynamic table entry, owning copies of its name and value.
//
const HdEntry = struct { name: []u8, value: []u8, token: i32 };

//
// A dynamic table with its size accounting, nghttp2_hd_context. `entries` holds the
// oldest entry first, so HPACK index 62 is the last item.
//
const HdContext = struct {
    allocator: Allocator,
    entries: std.ArrayList(*HdEntry) = .empty,
    table_size: usize = 0,
    table_size_max: usize = default_header_table_size,
    bad: bool = false,

    //
    // Frees every entry and the entry list.
    //
    fn deinit(self: *HdContext) void {
        for (self.entries.items) |entry| self.free_entry(entry);
        self.entries.deinit(self.allocator);
    }

    //
    // Frees one entry and its strings.
    //
    fn free_entry(self: *HdContext, entry: *HdEntry) void {
        self.allocator.free(entry.name);
        self.allocator.free(entry.value);
        self.allocator.destroy(entry);
    }

    //
    // Returns the number of dynamic entries.
    //
    fn len(self: *const HdContext) usize {
        return self.entries.items.len;
    }

    //
    // Returns the dynamic entry `index` places from the newest.
    //
    fn get_dynamic(self: *const HdContext, index: usize) *HdEntry {
        assert(index < self.entries.items.len);
        return self.entries.items[self.entries.items.len - 1 - index];
    }

    //
    // Returns the header field at the zero-based HPACK index `index` (static table first),
    // nghttp2_hd_table_get.
    //
    fn get(self: *const HdContext, index: usize) HdNv {
        assert(index < self.len() + static_table_length);
        if (index >= static_table_length) {
            const entry = self.get_dynamic(index - static_table_length);
            return .{ .name = entry.name, .value = entry.value, .token = entry.token, .flags = nv_flag_none };
        }
        const entry = static_table[index];
        return .{ .name = entry.name, .value = entry.value, .token = entry.token, .flags = nv_flag_none };
    }

    //
    // Evicts the oldest entries until the table fits its maximum size, nghttp2's
    // hd_context_shrink_table_size.
    //
    fn shrink(self: *HdContext) void {
        while (self.table_size > self.table_size_max and self.entries.items.len > 0) {
            self.evict_oldest();
        }
    }

    //
    // Removes and frees the oldest entry.
    //
    fn evict_oldest(self: *HdContext) void {
        const entry = self.entries.orderedRemove(0);
        self.table_size -= entry_room(entry.name.len, entry.value.len);
        self.free_entry(entry);
    }

    //
    // Inserts a copy of the field `name: value` as the newest entry, evicting the oldest
    // to make room; a field larger than the whole table empties it and is not kept:
    // nghttp2's add_hd_table_incremental.
    //
    fn add(self: *HdContext, name: []const u8, value: []const u8, token: i32) error{OutOfMemory}!void {
        const room = entry_room(name.len, value.len);
        const name_copy = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(name_copy);
        const value_copy = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(value_copy);
        while (self.table_size + room > self.table_size_max and self.entries.items.len > 0) {
            self.evict_oldest();
        }
        if (room > self.table_size_max) {
            self.allocator.free(name_copy);
            self.allocator.free(value_copy);
            return;
        }
        const entry = try self.allocator.create(HdEntry);
        errdefer self.allocator.destroy(entry);
        entry.* = .{ .name = name_copy, .value = value_copy, .token = token };
        try self.entries.append(self.allocator, entry);
        self.table_size += room;
    }
};

//
// Returns the number of bytes the HPACK integer `n` takes with a `prefix`-bit prefix,
// nghttp2's count_encoded_length.
//
fn count_encoded_length(n: usize, prefix: u4) usize {
    const k: usize = (@as(usize, 1) << prefix) - 1;
    if (n < k) return 1;
    var rest = n - k;
    var length: usize = 1;
    while (rest >= 128) : (rest >>= 7) length += 1;
    return length + 1;
}

//
// Appends the HPACK integer `n` with a `prefix`-bit prefix, its first byte starting
// with the pattern `first`, nghttp2's encode_length.
//
fn encode_length(allocator: Allocator, out: *std.ArrayList(u8), first: u8, n: usize, prefix: u4) error{OutOfMemory}!void {
    const k: usize = (@as(usize, 1) << prefix) - 1;
    const head = first & ~@as(u8, @intCast(k));
    if (n < k) {
        try out.append(allocator, head | @as(u8, @intCast(n)));
        return;
    }
    try out.append(allocator, head | @as(u8, @intCast(k)));
    var rest = n - k;
    while (rest >= 128) : (rest >>= 7) {
        try out.append(allocator, @as(u8, 0x80) | @as(u8, @intCast(rest & 0x7f)));
    }
    try out.append(allocator, @intCast(rest));
}

//
// The result of decoding part of an HPACK integer, nghttp2's decode_length: bytes
// consumed or -1 on overflow, the value so far, the shift to continue with, and
// whether the integer is complete.
//
const DecodeLength = struct { consumed: isize, value: u32, shift: usize, fin: bool };

//
// Decodes the HPACK integer with a `prefix`-bit prefix from `in`, continuing from
// `initial` and `shift` when an earlier chunk held its start, nghttp2's decode_length.
//
fn decode_length(initial: u32, shift_in: usize, in: []const u8, prefix: u4) DecodeLength {
    const k: u32 = (@as(u32, 1) << prefix) - 1;
    var n: u32 = initial;
    var index: usize = 0;
    var shift = shift_in;
    if (n == 0) {
        if ((in[0] & k) != k) {
            return .{ .consumed = 1, .value = in[0] & k, .shift = 0, .fin = true };
        }
        n = k;
        index += 1;
        if (index == in.len) {
            return .{ .consumed = @intCast(index), .value = n, .shift = 0, .fin = false };
        }
    }
    while (index < in.len) : ({
        index += 1;
        shift += 7;
    }) {
        var add: u32 = in[index] & 0x7f;
        if (shift >= 32) return .{ .consumed = -1, .value = 0, .shift = 0, .fin = false };
        if ((@as(u32, std.math.maxInt(u32)) >> @intCast(shift)) < add) return .{ .consumed = -1, .value = 0, .shift = 0, .fin = false };
        add <<= @intCast(shift);
        if (std.math.maxInt(u32) - add < n) return .{ .consumed = -1, .value = 0, .shift = 0, .fin = false };
        n += add;
        if ((in[index] & 0x80) == 0) break;
    }
    if (index == in.len) {
        return .{ .consumed = @intCast(index), .value = n, .shift = shift, .fin = false };
    }
    return .{ .consumed = @intCast(index + 1), .value = n, .shift = shift, .fin = true };
}

//
// The three ways a literal header field is indexed (RFC 7541 section 6.2).
//
const IndexingMode = enum { with_indexing, without_indexing, never_indexing };

//
// Returns the first byte pattern of a literal with indexing mode `mode`, nghttp2's
// pack_first_byte.
//
fn pack_first_byte(mode: IndexingMode) u8 {
    return switch (mode) {
        .with_indexing => 0x40,
        .without_indexing => 0x00,
        .never_indexing => 0x10,
    };
}

//
// Appends the string literal `str`, Huffman-encoded when that is shorter, nghttp2's
// emit_string.
//
fn emit_string(allocator: Allocator, out: *std.ArrayList(u8), str: []const u8) error{OutOfMemory}!void {
    const huffman_length = huff_encode_count(str);
    if (huffman_length < str.len) {
        try encode_length(allocator, out, 0x80, huffman_length, 7);
        try huff_encode(allocator, out, str);
    } else {
        try encode_length(allocator, out, 0x00, str.len, 7);
        try out.appendSlice(allocator, str);
    }
}

//
// The result of looking a field up in the HPACK tables: its zero-based index or -1,
// and whether the value matched too.
//
const SearchResult = struct { index: isize, name_value_match: bool };

//
// The HPACK encoder, nghttp2_hd_deflater: its dynamic table, the largest table size it
// allows itself, and the smallest size the peer announced since the last header block,
// which it must signal with a dynamic table size update.
//
pub const Deflater = struct {
    ctx: HdContext,
    deflate_table_size_max: usize,
    min_table_size_max: usize = std.math.maxInt(u32),
    notify_table_size_change: bool = false,

    //
    // Makes an encoder whose table never exceeds `max_deflate_dynamic_table_size`,
    // nghttp2_hd_deflate_init2.
    //
    pub fn init(allocator: Allocator, max_deflate_dynamic_table_size: usize) Deflater {
        var deflater = Deflater{
            .ctx = .{ .allocator = allocator },
            .deflate_table_size_max = max_deflate_dynamic_table_size,
        };
        if (max_deflate_dynamic_table_size < default_header_table_size) {
            deflater.notify_table_size_change = true;
            deflater.ctx.table_size_max = max_deflate_dynamic_table_size;
        }
        return deflater;
    }

    //
    // Frees the encoder's table.
    //
    pub fn deinit(self: *Deflater) void {
        self.ctx.deinit();
    }

    //
    // Applies the peer's SETTINGS_HEADER_TABLE_SIZE, nghttp2_hd_deflate_change_table_size.
    //
    pub fn change_table_size(self: *Deflater, settings_max_dynamic_table_size: usize) void {
        const next = @min(settings_max_dynamic_table_size, self.deflate_table_size_max);
        self.ctx.table_size_max = next;
        self.min_table_size_max = @min(self.min_table_size_max, next);
        self.notify_table_size_change = true;
        self.ctx.shrink();
    }

    //
    // Returns the dynamic table's current size, nghttp2_hd_deflate_get_dynamic_table_size.
    //
    pub fn dynamic_table_size(self: *const Deflater) usize {
        return self.ctx.table_size;
    }

    //
    // Encodes the header list `nva` as one header block appended to `out`, returning 0
    // or err_header_comp / err_nomem, nghttp2_hd_deflate_hd_bufs.
    //
    pub fn deflate(self: *Deflater, out: *std.ArrayList(u8), nva: []const Nv) i32 {
        if (self.ctx.bad) return err_header_comp;
        const result = self.deflate_all(out, nva);
        if (result != 0) self.ctx.bad = true;
        return result;
    }

    //
    // Encodes the table size updates and every field of `nva`.
    //
    fn deflate_all(self: *Deflater, out: *std.ArrayList(u8), nva: []const Nv) i32 {
        const allocator = self.ctx.allocator;
        if (self.notify_table_size_change) {
            const min_size = self.min_table_size_max;
            self.notify_table_size_change = false;
            self.min_table_size_max = std.math.maxInt(u32);
            if (self.ctx.table_size_max > min_size) {
                encode_length(allocator, out, 0x20, min_size, 5) catch return err_nomem;
            }
            encode_length(allocator, out, 0x20, self.ctx.table_size_max, 5) catch return err_nomem;
        }
        for (nva) |nv| {
            const result = self.deflate_nv(out, nv);
            if (result != 0) return result;
        }
        return 0;
    }

    //
    // Decides whether to index a field the encoder would otherwise index, nghttp2's
    // hd_deflate_decide_indexing: never for values that change per message, nor for a
    // field taking over three quarters of the table.
    //
    fn decide_indexing(self: *const Deflater, nv: Nv, token: i32) IndexingMode {
        if (token == token_path or token == token_age or token == token_content_length or
            token == token_etag or token == token_if_modified_since or token == token_if_none_match or
            token == token_location or token == token_set_cookie or
            entry_room(nv.name.len, nv.value.len) > self.ctx.table_size_max * 3 / 4)
        {
            return .without_indexing;
        }
        return .with_indexing;
    }

    //
    // Looks `nv` up in the dynamic table, newest first, then the static table,
    // nghttp2's search_hd_table with its hd_map_find and search_static_table.
    //
    fn search(self: *const Deflater, nv: Nv, token: i32, mode: IndexingMode) SearchResult {
        const name_only = mode == .never_indexing;
        var found: ?usize = null;
        var exact_match = false;
        for (0..self.ctx.len()) |index| {
            const entry = self.ctx.get_dynamic(index);
            if (token != entry.token or (token == -1 and !std.mem.eql(u8, entry.name, nv.name))) continue;
            if (found == null) {
                found = index;
                if (name_only) break;
            }
            if (std.mem.eql(u8, entry.value, nv.value)) {
                found = index;
                exact_match = true;
                break;
            }
        }
        if (!exact_match and token >= 0 and token <= token_www_authenticate) {
            var result = SearchResult{ .index = token, .name_value_match = false };
            if (name_only) return result;
            var index: usize = @intCast(token);
            while (index <= @as(usize, @intCast(token_www_authenticate)) and static_table[index].token == token) : (index += 1) {
                if (std.mem.eql(u8, static_table[index].value, nv.value)) {
                    result = .{ .index = @intCast(index), .name_value_match = true };
                    return result;
                }
            }
            return result;
        }
        const index = found orelse return .{ .index = -1, .name_value_match = false };
        return .{ .index = @intCast(index + static_table_length), .name_value_match = exact_match };
    }

    //
    // Encodes one field, nghttp2's deflate_nv: an indexed field when the tables hold it,
    // otherwise a literal with an indexed or new name, indexed per decide_indexing but
    // never for authorization, a short cookie or a field flagged nv_flag_no_index.
    //
    fn deflate_nv(self: *Deflater, out: *std.ArrayList(u8), nv: Nv) i32 {
        const allocator = self.ctx.allocator;
        const token = lookup_token(nv.name);
        const mode: IndexingMode = if (token == token_authorization or
            (token == token_cookie and nv.value.len < 20) or
            (nv.flags & nv_flag_no_index) != 0)
            .never_indexing
        else
            self.decide_indexing(nv, token);
        const result = self.search(nv, token, mode);
        if (result.name_value_match) {
            encode_length(allocator, out, 0x80, @as(usize, @intCast(result.index)) + 1, 7) catch return err_nomem;
            return 0;
        }
        if (mode == .with_indexing) {
            const name = if (result.index != -1) self.ctx.get(@intCast(result.index)).name else nv.name;
            self.ctx.add(name, nv.value, token) catch return err_header_comp;
        }
        if (result.index == -1) {
            out.append(allocator, pack_first_byte(mode)) catch return err_nomem;
            emit_string(allocator, out, nv.name) catch return err_nomem;
            emit_string(allocator, out, nv.value) catch return err_nomem;
        } else {
            const prefix: u4 = if (mode == .with_indexing) 6 else 4;
            encode_length(allocator, out, pack_first_byte(mode), @as(usize, @intCast(result.index)) + 1, prefix) catch return err_nomem;
            emit_string(allocator, out, nv.value) catch return err_nomem;
        }
        return 0;
    }
};

//
// Returns an upper bound of the encoded size of `nva`, nghttp2_hd_deflate_bound.
//
fn deflate_bound(nva: []const Nv) usize {
    var n: usize = 12 + 6 * 2 * nva.len;
    for (nva) |nv| n += nv.name.len + nv.value.len;
    return n;
}

//
// The decoder's states and representation kinds, nghttp2_hd_inflate_state and
// nghttp2_hd_opcode.
//
const InflateState = enum {
    expect_table_size,
    inflate_start,
    opcode,
    read_table_size,
    read_index,
    newname_check_namelen,
    newname_read_namelen,
    newname_read_namehuff,
    newname_read_name,
    check_valuelen,
    read_valuelen,
    read_valuehuff,
    read_value,
};
const InflateOpcode = enum { none, indexed, newname, indname };

//
// The flags the decoder sets after a call: a field was emitted, the header block
// ended. nghttp2_hd_inflate_flag.
//
const hd_inflate_emit: u8 = 0x2;
const hd_inflate_final: u8 = 0x1;

//
// The HPACK decoder, nghttp2_hd_inflater: its dynamic table, the table size the local
// SETTINGS allows, the size update the encoder still owes, and the state of a
// representation that spans input chunks.
//
pub const Inflater = struct {
    ctx: HdContext,
    settings_table_size_max: usize = default_header_table_size,
    min_table_size_max: usize = std.math.maxInt(u32),
    state: InflateState = .inflate_start,
    opcode: InflateOpcode = .none,
    huffman_encoded: bool = false,
    index: usize = 0,
    left: usize = 0,
    shift: usize = 0,
    index_required: bool = false,
    no_index: bool = false,
    namebuf: std.ArrayList(u8) = .empty,
    valuebuf: std.ArrayList(u8) = .empty,
    keep_name: std.ArrayList(u8) = .empty,
    huff: HuffDecodeState = .{},

    //
    // Makes a decoder, nghttp2_hd_inflate_init.
    //
    pub fn init(allocator: Allocator) Inflater {
        return .{ .ctx = .{ .allocator = allocator } };
    }

    //
    // Frees the decoder's table and buffers.
    //
    pub fn deinit(self: *Inflater) void {
        const allocator = self.ctx.allocator;
        self.namebuf.deinit(allocator);
        self.valuebuf.deinit(allocator);
        self.keep_name.deinit(allocator);
        self.ctx.deinit();
    }

    //
    // Returns the dynamic table's current size, nghttp2_hd_inflate_get_dynamic_table_size.
    //
    pub fn dynamic_table_size(self: *const Inflater) usize {
        return self.ctx.table_size;
    }

    //
    // Applies the local SETTINGS_HEADER_TABLE_SIZE once acknowledged; a smaller size
    // requires the encoder's next block to start with a size update,
    // nghttp2_hd_inflate_change_table_size.
    //
    pub fn change_table_size(self: *Inflater, settings_max_dynamic_table_size: usize) i32 {
        switch (self.state) {
            .expect_table_size, .inflate_start => {},
            else => return err_invalid_state,
        }
        self.settings_table_size_max = settings_max_dynamic_table_size;
        if (self.ctx.table_size_max > settings_max_dynamic_table_size) {
            self.state = .expect_table_size;
            self.min_table_size_max = settings_max_dynamic_table_size;
            self.ctx.table_size_max = settings_max_dynamic_table_size;
            self.ctx.shrink();
        }
        return 0;
    }

    //
    // Marks the end of a header block, nghttp2_hd_inflate_end_headers.
    //
    pub fn end_headers(self: *Inflater) void {
        self.state = .inflate_start;
    }

    //
    // Reads an HPACK integer into `left`, failing when it exceeds `maxlen`; sets `fin.*`
    // when it is complete, nghttp2's hd_inflate_read_len.
    //
    fn read_len(self: *Inflater, fin: *bool, in: []const u8, prefix: u4, maxlen: usize) isize {
        const result = decode_length(@intCast(self.left), self.shift, in, prefix);
        fin.* = result.fin;
        self.shift = result.shift;
        if (result.consumed == -1) return err_header_comp;
        if (result.value > maxlen) return err_header_comp;
        self.left = result.value;
        return result.consumed;
    }

    //
    // Reads Huffman-encoded string bytes into `buf`, nghttp2's hd_inflate_read_huff.
    //
    fn read_huff(self: *Inflater, buf: *std.ArrayList(u8), in: []const u8) isize {
        var chunk = in;
        var fin = false;
        if (chunk.len >= self.left) {
            chunk = chunk[0..self.left];
            fin = true;
        }
        const result = huff_decode(self.ctx.allocator, &self.huff, buf, chunk, fin) catch return err_nomem;
        if (result != 0) return result;
        self.left -= chunk.len;
        return @intCast(chunk.len);
    }

    //
    // Reads raw string bytes into `buf`, nghttp2's hd_inflate_read.
    //
    fn read_raw(self: *Inflater, buf: *std.ArrayList(u8), in: []const u8) isize {
        const length = @min(in.len, self.left);
        buf.appendSlice(self.ctx.allocator, in[0..length]) catch return err_nomem;
        self.left -= length;
        return @intCast(length);
    }

    //
    // Finishes a literal with a new name, adding it to the table when indexing is
    // required, nghttp2's hd_inflate_commit_newname.
    //
    fn commit_newname(self: *Inflater, nv_out: *HdNv) i32 {
        const nv = HdNv{
            .name = self.namebuf.items,
            .value = self.valuebuf.items,
            .token = lookup_token(self.namebuf.items),
            .flags = if (self.no_index) nv_flag_no_index else nv_flag_none,
        };
        if (self.index_required) {
            self.ctx.add(nv.name, nv.value, nv.token) catch return err_nomem;
        }
        nv_out.* = nv;
        return 0;
    }

    //
    // Finishes a literal with an indexed name, adding it to the table when indexing is
    // required, nghttp2's hd_inflate_commit_indname. The name is copied first, since
    // adding the field may evict the entry it came from.
    //
    fn commit_indname(self: *Inflater, nv_out: *HdNv) i32 {
        const allocator = self.ctx.allocator;
        const source = self.ctx.get(self.index);
        self.keep_name.clearRetainingCapacity();
        self.keep_name.appendSlice(allocator, source.name) catch return err_nomem;
        const nv = HdNv{
            .name = self.keep_name.items,
            .value = self.valuebuf.items,
            .token = source.token,
            .flags = if (self.no_index) nv_flag_no_index else nv_flag_none,
        };
        if (self.index_required) {
            self.ctx.add(nv.name, nv.value, nv.token) catch return err_nomem;
        }
        nv_out.* = nv;
        return 0;
    }

    //
    // Decodes from `in` until one header field is emitted or the input ends, setting
    // hd_inflate_emit in `flags.*` with the field in `nv_out.*`, and hd_inflate_final
    // when `in_final` is set and the block ended cleanly. Returns the bytes consumed or
    // a negative error code, after which the decoder stays failed:
    // nghttp2_hd_inflate_hd_nv.
    //
    pub fn inflate(self: *Inflater, nv_out: *HdNv, flags: *u8, in: []const u8, in_final: bool) isize {
        if (self.ctx.bad) return err_header_comp;
        flags.* = 0;
        const result = self.inflate_step(nv_out, flags, in, in_final);
        if (result < 0) self.ctx.bad = true;
        return result;
    }

    //
    // The body of inflate; returns a negative code to fail the decoder.
    //
    fn inflate_step(self: *Inflater, nv_out: *HdNv, flags: *u8, in: []const u8, in_final: bool) isize {
        const allocator = self.ctx.allocator;
        var pos: usize = 0;
        var busy = false;
        var fin = false;
        while (pos != in.len or busy) {
            busy = false;
            switch (self.state) {
                .expect_table_size, .inflate_start, .opcode => {
                    const byte = in[pos];
                    if (self.state == .expect_table_size and (byte & 0xe0) != 0x20) return err_header_comp;
                    if ((byte & 0xe0) == 0x20) {
                        if (self.state == .opcode) return err_header_comp;
                        self.opcode = .indexed;
                        self.state = .read_table_size;
                    } else if ((byte & 0x80) != 0) {
                        self.opcode = .indexed;
                        self.state = .read_index;
                    } else {
                        if (byte == 0x40 or byte == 0 or byte == 0x10) {
                            self.opcode = .newname;
                            self.state = .newname_check_namelen;
                        } else {
                            self.opcode = .indname;
                            self.state = .read_index;
                        }
                        self.index_required = (byte & 0x40) != 0;
                        self.no_index = (byte & 0xf0) == 0x10;
                        if (self.opcode == .newname) pos += 1;
                    }
                    self.left = 0;
                    self.shift = 0;
                },
                .read_table_size => {
                    const consumed = self.read_len(&fin, in[pos..], 5, @min(self.min_table_size_max, self.settings_table_size_max));
                    if (consumed < 0) return consumed;
                    pos += @intCast(consumed);
                    if (!fin) return almost_ok(pos, in_final);
                    self.min_table_size_max = std.math.maxInt(u32);
                    self.ctx.table_size_max = self.left;
                    self.ctx.shrink();
                    self.state = .inflate_start;
                },
                .read_index => {
                    const prefix: u4 = if (self.opcode == .indexed) 7 else if (self.index_required) 6 else 4;
                    const consumed = self.read_len(&fin, in[pos..], prefix, self.ctx.len() + static_table_length);
                    if (consumed < 0) return consumed;
                    pos += @intCast(consumed);
                    if (!fin) return almost_ok(pos, in_final);
                    if (self.left == 0) return err_header_comp;
                    self.index = self.left - 1;
                    if (self.opcode == .indexed) {
                        nv_out.* = self.ctx.get(self.index);
                        self.state = .opcode;
                        flags.* |= hd_inflate_emit;
                        return @intCast(pos);
                    }
                    self.state = .check_valuelen;
                },
                .newname_check_namelen, .newname_read_namelen => {
                    if (self.state == .newname_check_namelen) {
                        self.huffman_encoded = (in[pos] & 0x80) != 0;
                        self.state = .newname_read_namelen;
                        self.left = 0;
                        self.shift = 0;
                    }
                    const consumed = self.read_len(&fin, in[pos..], 7, hd_max_nv);
                    if (consumed < 0) return consumed;
                    pos += @intCast(consumed);
                    if (!fin) return almost_ok(pos, in_final);
                    self.namebuf.clearRetainingCapacity();
                    if (self.huffman_encoded) {
                        self.huff = .{};
                        self.state = .newname_read_namehuff;
                    } else {
                        self.state = .newname_read_name;
                        self.namebuf.ensureTotalCapacity(allocator, self.left) catch return err_nomem;
                    }
                },
                .newname_read_namehuff, .newname_read_name => {
                    const consumed = if (self.state == .newname_read_namehuff)
                        self.read_huff(&self.namebuf, in[pos..])
                    else
                        self.read_raw(&self.namebuf, in[pos..]);
                    if (consumed < 0) return consumed;
                    pos += @intCast(consumed);
                    if (self.left != 0) return almost_ok(pos, in_final);
                    self.state = .check_valuelen;
                },
                .check_valuelen, .read_valuelen => {
                    if (self.state == .check_valuelen) {
                        self.huffman_encoded = (in[pos] & 0x80) != 0;
                        self.state = .read_valuelen;
                        self.left = 0;
                        self.shift = 0;
                    }
                    const consumed = self.read_len(&fin, in[pos..], 7, hd_max_nv);
                    if (consumed < 0) return consumed;
                    pos += @intCast(consumed);
                    if (!fin) return almost_ok(pos, in_final);
                    self.valuebuf.clearRetainingCapacity();
                    if (self.huffman_encoded) {
                        self.huff = .{};
                        self.state = .read_valuehuff;
                    } else {
                        self.state = .read_value;
                        self.valuebuf.ensureTotalCapacity(allocator, self.left) catch return err_nomem;
                    }
                    busy = true;
                },
                .read_valuehuff, .read_value => {
                    const consumed = if (self.state == .read_valuehuff)
                        self.read_huff(&self.valuebuf, in[pos..])
                    else
                        self.read_raw(&self.valuebuf, in[pos..]);
                    if (consumed < 0) return consumed;
                    pos += @intCast(consumed);
                    if (self.left != 0) return almost_ok(pos, in_final);
                    const result = if (self.opcode == .newname) self.commit_newname(nv_out) else self.commit_indname(nv_out);
                    if (result != 0) return result;
                    self.state = .opcode;
                    flags.* |= hd_inflate_emit;
                    return @intCast(pos);
                },
            }
        }
        assert(pos == in.len);
        if (in_final) {
            if (self.state != .opcode and self.state != .inflate_start) return err_header_comp;
            flags.* |= hd_inflate_final;
        }
        return @intCast(pos);
    }
};

//
// Returns what inflate returns when the input ended inside a representation: the
// bytes consumed, or err_header_comp when that was the end of the block.
//
fn almost_ok(pos: usize, in_final: bool) isize {
    if (in_final) return err_header_comp;
    return @intCast(pos);
}

// ---------------------------------------------------------------------------------
// Streams, nghttp2_stream.c.
// ---------------------------------------------------------------------------------

//
// A stream's internal state, nghttp2_stream_state.
//
const StreamState = enum { initial, opening, opened, closing, reserved, idle };

//
// The directions a stream has shut, nghttp2_shut_flag.
//
const shut_none: u8 = 0x0;
const shut_rd: u8 = 0x1;
const shut_wr: u8 = 0x2;
const shut_rdwr: u8 = 0x3;

//
// Stream flags, NGHTTP2_STREAM_FLAG_*.
//
const stream_flag_none: u8 = 0x0;
const stream_flag_push: u8 = 0x1;
const stream_flag_closed: u8 = 0x2;
const stream_flag_deferred_flow_control: u8 = 0x4;
const stream_flag_deferred_user: u8 = 0x8;
const stream_flag_deferred_all: u8 = 0xc;
const stream_flag_ignore_client_priorities: u8 = 0x20;
const stream_flag_no_rfc9113_leading_and_trailing_ws_validation: u8 = 0x40;

//
// HTTP messaging flags, NGHTTP2_HTTP_FLAG_*: the pseudo-header fields seen, the
// request method and :path kind, whether a final response is still expected, and
// whether a priority field was seen or was bad.
//
const http_flag_authority: u32 = 0x01;
const http_flag_path: u32 = 0x02;
const http_flag_method: u32 = 0x04;
const http_flag_scheme: u32 = 0x08;
const http_flag_host: u32 = 0x10;
const http_flag_status: u32 = 0x20;
const http_flag_req_headers: u32 = http_flag_method | http_flag_path | http_flag_scheme;
const http_flag_pseudo_header_disallowed: u32 = 0x40;
const http_flag_meth_connect: u32 = 0x80;
const http_flag_meth_head: u32 = 0x0100;
const http_flag_meth_options: u32 = 0x0200;
const http_flag_meth_upgrade_workaround: u32 = 0x0400;
const http_flag_meth_all: u32 = http_flag_meth_connect | http_flag_meth_head | http_flag_meth_options | http_flag_meth_upgrade_workaround;
const http_flag_path_regular: u32 = 0x0800;
const http_flag_path_asterisk: u32 = 0x1000;
const http_flag_scheme_http: u32 = 0x2000;
const http_flag_expect_final_response: u32 = 0x4000;
const http_flag_protocol: u32 = 0x8000;
const http_flag_priority: u32 = 0x010000;
const http_flag_bad_priority: u32 = 0x020000;

//
// An HTTP/2 stream, nghttp2_stream: its state, flow-control windows, the DATA item
// attached to it, its place in the DATA scheduling queue and the HTTP messaging state
// nghttp2_http.c keeps for it.
//
pub const Stream = struct {
    state: StreamState,
    content_length: i64 = -1,
    recv_content_length: i64 = 0,
    cycle: u64 = 0,
    seq: u64 = 0,
    stream_user_data: ?*anyopaque = null,
    item: ?*OutboundItem = null,
    last_writelen: usize = 0,
    stream_id: i32,
    remote_window_size: i32 = 0,
    recv_window_size: i32 = 0,
    consumed_size: i32 = 0,
    recv_reduction: i32 = 0,
    local_window_size: i32 = 0,
    status_code: i32 = -1,
    http_flags: u32 = 0,
    flags: u8 = 0,
    shut_flags: u8 = shut_none,
    queued: bool = false,
    window_update_queued: bool = false,
    extpri: u8 = extpri_default_urgency,
    http_extpri: u8 = extpri_default_urgency,

    //
    // Returns the stream's RFC 9113 state, nghttp2_stream_get_state. Stream 0 is the
    // root, which nghttp2 reports as idle.
    //
    pub fn get_state(self: *Stream) u32 {
        if (self.stream_id == 0) return stream_state_idle;
        if ((self.flags & stream_flag_closed) != 0) return stream_state_closed;
        if ((self.flags & stream_flag_push) != 0) {
            if ((self.shut_flags & shut_rd) != 0) return stream_state_reserved_local;
            if ((self.shut_flags & shut_wr) != 0) return stream_state_reserved_remote;
        }
        if ((self.shut_flags & shut_rd) != 0) return stream_state_half_closed_remote;
        if ((self.shut_flags & shut_wr) != 0) return stream_state_half_closed_local;
        if (self.state == .idle) return stream_state_idle;
        return stream_state_open;
    }

    //
    // Returns the stream's weight; nghttp2 1.71.0 has no RFC 7540 priorities and always
    // answers the default weight, nghttp2_stream_get_weight.
    //
    pub fn get_weight(self: *Stream) i32 {
        _ = self;
        return default_weight;
    }

    //
    // Returns the sum of the weights of the stream's dependants, which is always 0 in
    // nghttp2 1.71.0, nghttp2_stream_get_sum_dependency_weight.
    //
    pub fn get_sum_dependency_weight(self: *Stream) i32 {
        _ = self;
        return 0;
    }

    //
    // Returns the stream id, nghttp2_stream_get_stream_id.
    //
    pub fn get_stream_id(self: *Stream) i32 {
        return self.stream_id;
    }

    //
    // Shuts the directions in `flag`, nghttp2_stream_shutdown.
    //
    fn shutdown(self: *Stream, flag: u8) void {
        self.shut_flags |= flag;
    }

    //
    // Returns whether a DATA item is attached and deferred for any reason,
    // nghttp2_stream_check_deferred_item.
    //
    fn check_deferred_item(self: *const Stream) bool {
        return self.item != null and (self.flags & stream_flag_deferred_all) != 0;
    }

    //
    // Returns whether a DATA item is attached and deferred by flow control,
    // nghttp2_stream_check_deferred_by_flow_control.
    //
    fn check_deferred_by_flow_control(self: *const Stream) bool {
        return self.item != null and (self.flags & stream_flag_deferred_flow_control) != 0;
    }

    //
    // Marks a pushed stream as opened by its response, nghttp2_stream_promise_fulfilled.
    //
    fn promise_fulfilled(self: *Stream) void {
        self.state = .opened;
        self.flags &= ~stream_flag_push;
    }
};

//
// Applies a change of the initial window size from `old` to `new` to the window at
// `window`, failing when the result leaves the valid range, nghttp2_stream.c's
// update_initial_window_size.
//
fn update_initial_window_size(window: *i32, new: i32, old: i32) bool {
    const next: i64 = @as(i64, window.*) + new - old;
    if (next < std.math.minInt(i32) or next > max_window_size) return false;
    window.* = @intCast(next);
    return true;
}

//
// Returns the urgency of a packed RFC 9218 priority, nghttp2_extpri_uint8_urgency.
//
fn extpri_urgency(extpri: u8) usize {
    return extpri & ~extpri_inc_mask;
}

//
// Returns whether a packed RFC 9218 priority is incremental, nghttp2_extpri_uint8_inc.
//
fn extpri_inc(extpri: u8) bool {
    return (extpri & extpri_inc_mask) != 0;
}

// ---------------------------------------------------------------------------------
// Outbound frames, nghttp2_outbound_item.h.
// ---------------------------------------------------------------------------------

//
// What a queued DATA item carries, nghttp2_data_aux_data: its data provider, the
// END_STREAM flag to set at EOF, whether EOF was reached, whether the last read asked
// for no copy, and the padding of the frame being sent.
//
const DataAux = struct {
    provider: DataProvider,
    flags: u8,
    eof: bool = false,
    no_copy: bool = false,
    padlen: usize = 0,
};

//
// What a queued HEADERS item carries, nghttp2_headers with nghttp2_headers_aux_data:
// its header list (copied, names lower-cased), category, padding, the data provider
// to submit after it, the user data of the stream it opens, and the error code when a
// request was cancelled while queued.
//
const HeadersAux = struct {
    nva: []Nv,
    nva_storage: []u8,
    cat: HeadersCategory,
    padlen: usize = 0,
    provider: ?DataProvider = null,
    stream_user_data: ?*anyopaque = null,
    error_code: u32 = 0,
    canceled: bool = false,
};

//
// What a queued PUSH_PROMISE item carries: its header list, the promised stream, its
// padding and the promised stream's user data.
//
const PushPromiseAux = struct {
    nva: []Nv,
    nva_storage: []u8,
    promised_stream_id: i32,
    padlen: usize = 0,
    stream_user_data: ?*anyopaque = null,
};

//
// The goaway aux flags, nghttp2_goaway_aux_flag: terminate the session once sent, or
// a graceful shutdown notice that changes no state.
//
const goaway_aux_none: u8 = 0x0;
const goaway_aux_term_on_send: u8 = 0x1;
const goaway_aux_shutdown_notice: u8 = 0x2;

//
// A frame waiting to be sent, nghttp2_outbound_item, linked into one of the session's
// queues or attached to a stream (DATA).
//
const OutboundItem = struct {
    hd: FrameHd,
    queued: bool = false,
    qnext: ?*OutboundItem = null,
    aux: union(enum) {
        data: DataAux,
        headers: HeadersAux,
        rst_stream: struct { error_code: u32, continue_without_stream: bool },
        settings: []SettingsEntry,
        push_promise: PushPromiseAux,
        ping: [8]u8,
        goaway: struct { last_stream_id: i32, error_code: u32, opaque_data: []u8, aux_flags: u8 },
        window_update: i32,
        altsvc: struct { origin: []u8, field_value: []u8 },
        origin: struct { ov: [][]const u8, storage: []u8 },
    },
};

//
// A FIFO of outbound items, nghttp2_outbound_queue.
//
const OutboundQueue = struct {
    head: ?*OutboundItem = null,
    tail: ?*OutboundItem = null,
    n: usize = 0,

    //
    // Appends `item`.
    //
    fn push(self: *OutboundQueue, item: *OutboundItem) void {
        item.qnext = null;
        if (self.tail) |tail| {
            tail.qnext = item;
        } else {
            self.head = item;
        }
        self.tail = item;
        self.n += 1;
    }

    //
    // Removes the first item.
    //
    fn pop(self: *OutboundQueue) void {
        const head = self.head orelse return;
        self.head = head.qnext;
        if (self.head == null) self.tail = null;
        head.qnext = null;
        self.n -= 1;
    }
};

//
// The state of the frame being sent, nghttp2_outbound_state.
//
const OutboundState = enum { pop_item, send_data, send_no_copy, send_client_magic };

// ---------------------------------------------------------------------------------
// Inbound frames, nghttp2_inbound_frame.
// ---------------------------------------------------------------------------------

//
// The inbound state machine's states, nghttp2_inbound_state.
//
const InboundState = enum {
    read_client_magic,
    read_first_settings,
    read_head,
    read_nbyte,
    read_header_block,
    ign_header_block,
    ign_payload,
    frame_size_error,
    read_settings,
    read_goaway_debug,
    expect_continuation,
    ign_continuation,
    read_pad_data,
    read_data,
    ign_data,
    ign_all,
    read_altsvc_payload,
    read_origin_payload,
    read_extension_payload,
};

//
// The frame being received, nghttp2_inbound_frame: its public view, the SETTINGS
// entries read so far (with one more slot keeping the smallest header table size),
// the small buffer fixed-size fields are read into, the large buffer a GOAWAY debug
// payload, ALTSVC or ORIGIN payload is read into, and how much payload is left.
//
const InboundFrame = struct {
    frame: Frame = .{ .hd = .{ .length = 0, .stream_id = 0, .type = 0, .flags = 0 }, .payload = .{ .other = {} } },
    iv: []SettingsEntry = &.{},
    niv: usize = 0,
    max_niv: usize = 0,
    sbuf: [32]u8 = undefined,
    sbuf_last: usize = 0,
    sbuf_mark: usize = 0,
    lbuf: std.ArrayList(u8) = .empty,
    origin_list: std.ArrayList([]const u8) = .empty,
    payloadleft: usize = 0,
    padlen: usize = 0,
    state: InboundState = .read_head,
    altsvc_origin_len: usize = 0,

    //
    // Returns how many more bytes the small buffer wants, nghttp2_buf_mark_avail.
    //
    fn mark_avail(self: *const InboundFrame) usize {
        return self.sbuf_mark - self.sbuf_last;
    }

    //
    // Empties the small buffer and makes it want `left` bytes, inbound_frame_set_mark.
    //
    fn set_mark(self: *InboundFrame, left: usize) void {
        self.sbuf_last = 0;
        self.sbuf_mark = left;
    }

    //
    // Copies into the small buffer as much of `in` as it still wants and returns the
    // count, inbound_frame_buf_read.
    //
    fn buf_read(self: *InboundFrame, in: []const u8) usize {
        const length = @min(in.len, self.mark_avail());
        @memcpy(self.sbuf[self.sbuf_last..][0..length], in[0..length]);
        self.sbuf_last += length;
        return length;
    }

    //
    // Returns how much of `in` belongs to the current payload, inbound_frame_payload_readlen.
    //
    fn payload_readlen(self: *const InboundFrame, in: []const u8) usize {
        return @min(in.len, self.payloadleft);
    }
};

//
// The SETTINGS values of one endpoint, nghttp2_settings_storage.
//
const SettingsStorage = struct {
    header_table_size: u32 = default_header_table_size,
    enable_push: u32 = 1,
    max_concurrent_streams: u32 = default_max_concurrent_streams,
    initial_window_size: u32 = @intCast(initial_window_size),
    max_frame_size: u32 = max_frame_size_min,
    max_header_list_size: u32 = std.math.maxInt(u32),
    enable_connect_protocol: u32 = 0,
    no_rfc7540_priorities: u32 = std.math.maxInt(u32),
};

//
// GOAWAY flags of a session, NGHTTP2_GOAWAY_*: terminate once the GOAWAY is sent, the
// terminating GOAWAY was sent, a GOAWAY was sent, one was received, one was submitted.
//
const goaway_none: u8 = 0x0;
const goaway_term_on_send: u8 = 0x1;
const goaway_term_sent: u8 = 0x2;
const goaway_sent: u8 = 0x4;
const goaway_recv: u8 = 0x8;
const goaway_submitted: u8 = 0x10;

//
// Option flags, NGHTTP2_OPTMASK_*.
//
const optmask_no_auto_window_update: u32 = 0x01;
const optmask_no_recv_client_magic: u32 = 0x02;
const optmask_no_http_messaging: u32 = 0x04;
const optmask_no_auto_ping_ack: u32 = 0x08;
const optmask_no_rfc9113_leading_and_trailing_ws_validation: u32 = 0x40;

//
// Built-in extension frame types to receive, NGHTTP2_TYPEMASK_*.
//
const typemask_altsvc: u32 = 0x01;
const typemask_origin: u32 = 0x02;
const typemask_priority_update: u32 = 0x04;

//
// A token bucket, nghttp2_ratelim: `val` tokens out of `burst`, refilled by `rate` per
// second of the clock.
//
const RateLimiter = struct {
    burst: u64,
    rate: u64,
    val: u64,
    tstamp: u64 = 0,

    //
    // Makes a full bucket, nghttp2_ratelim_init.
    //
    fn init(burst: u64, rate: u64) RateLimiter {
        return .{ .burst = burst, .rate = rate, .val = burst };
    }

    //
    // Refills the bucket for the time passed until `tstamp`, nghttp2_ratelim_update.
    //
    fn update(self: *RateLimiter, tstamp: u64) void {
        if (tstamp == self.tstamp) return;
        const elapsed: u64 = if (tstamp > self.tstamp) tstamp - self.tstamp else 1;
        self.tstamp = tstamp;
        if (std.math.maxInt(u64) / elapsed < self.rate) {
            self.val = self.burst;
            return;
        }
        const gain = self.rate * elapsed;
        if (std.math.maxInt(u64) - gain < self.val) {
            self.val = self.burst;
            return;
        }
        self.val += gain;
        self.val = @min(self.val, self.burst);
    }

    //
    // Takes `n` tokens, returning false when there are not enough, nghttp2_ratelim_drain.
    //
    fn drain(self: *RateLimiter, n: u64) bool {
        if (self.val < n) return false;
        self.val -= n;
        return true;
    }
};

//
// Returns the public view of the queued frame `item`, for the callbacks.
//
fn item_frame(item: *const OutboundItem) Frame {
    return .{
        .hd = item.hd,
        .payload = switch (item.aux) {
            .data => |data_aux| .{ .data = .{ .padlen = data_aux.padlen } },
            .headers => |headers_aux| .{ .headers = .{ .padlen = headers_aux.padlen, .pri_spec = .{}, .nva = headers_aux.nva, .cat = headers_aux.cat } },
            .rst_stream => |rst| .{ .rst_stream = .{ .error_code = rst.error_code } },
            .settings => |iv| .{ .settings = .{ .iv = iv } },
            .push_promise => |push| .{ .push_promise = .{ .padlen = push.padlen, .nva = push.nva, .promised_stream_id = push.promised_stream_id } },
            .ping => |opaque_data| .{ .ping = .{ .opaque_data = opaque_data } },
            .goaway => |goaway_aux| .{ .goaway = .{ .last_stream_id = goaway_aux.last_stream_id, .error_code = goaway_aux.error_code, .opaque_data = goaway_aux.opaque_data } },
            .window_update => |increment| .{ .window_update = .{ .window_size_increment = increment } },
            .altsvc => |altsvc_aux| .{ .altsvc = .{ .origin = altsvc_aux.origin, .field_value = altsvc_aux.field_value } },
            .origin => |origin_aux| .{ .origin = .{ .ov = origin_aux.ov } },
        },
    };
}

//
// Writes the 9-byte frame header `hd` into `buf`, nghttp2_frame_pack_frame_hd.
//
fn pack_frame_hd(buf: *[frame_header_length]u8, hd: FrameHd) void {
    std.mem.writeInt(u32, buf[0..4], @as(u32, @intCast(hd.length)) << 8, .big);
    buf[3] = hd.type;
    buf[4] = hd.flags;
    std.mem.writeInt(u32, buf[5..9], @bitCast(hd.stream_id), .big);
}

//
// Reads a 9-byte frame header, nghttp2_frame_unpack_frame_hd.
//
fn unpack_frame_hd(buf: []const u8) FrameHd {
    return .{
        .length = std.mem.readInt(u32, buf[0..4], .big) >> 8,
        .stream_id = @intCast(std.mem.readInt(u32, buf[5..9], .big) & stream_id_mask),
        .type = buf[3],
        .flags = buf[4],
    };
}

//
// Copies the header list `nva` into one allocation, lower-casing each name unless its
// nv_flag_no_copy_name flag is set, nghttp2_nv_array_copy. The copies point into
// `storage.*`, which the caller frees with the returned slice.
//
fn nv_array_copy(allocator: Allocator, nva: []const Nv, storage: *[]u8) error{OutOfMemory}![]Nv {
    var total: usize = 0;
    for (nva) |nv| total += nv.name.len + nv.value.len;
    const bytes = try allocator.alloc(u8, total);
    errdefer allocator.free(bytes);
    const copy = try allocator.alloc(Nv, nva.len);
    var at: usize = 0;
    for (nva, 0..) |nv, index| {
        const name = bytes[at..][0..nv.name.len];
        @memcpy(name, nv.name);
        if ((nv.flags & nv_flag_no_copy_name) == 0) {
            for (name) |*byte| byte.* = downcase(byte.*);
        }
        at += nv.name.len;
        const value = bytes[at..][0..nv.value.len];
        @memcpy(value, nv.value);
        at += nv.value.len;
        copy[index] = .{ .name = name, .value = value, .flags = nv.flags };
    }
    storage.* = bytes;
    return copy;
}

//
// The largest gap between two streams' cycles that still orders them by cycle,
// NGHTTP2_STREAM_MAX_CYCLE_GAP.
//
const stream_max_cycle_gap: u64 = max_frame_size_max;

//
// Returns whether `lhs` is scheduled before `rhs` in a DATA queue, nghttp2's stream_less.
//
fn stream_less(lhs: *const Stream, rhs: *const Stream) bool {
    if (lhs.cycle == rhs.cycle) return lhs.seq < rhs.seq;
    return rhs.cycle -% lhs.cycle <= stream_max_cycle_gap;
}

//
// An HTTP/2 session, nghttp2_session: one end of one connection, client or server.
//
pub const Session = struct {
    allocator: Allocator,
    streams: std.AutoHashMapUnmanaged(i32, *Stream) = .empty,
    ob_urgent: OutboundQueue = .{},
    ob_reg: OutboundQueue = .{},
    ob_syn: OutboundQueue = .{},
    sched: [extpri_urgency_levels]std.ArrayList(*Stream) = [_]std.ArrayList(*Stream){.empty} ** extpri_urgency_levels,
    aob_item: ?*OutboundItem = null,
    aob_state: OutboundState = .pop_item,
    framebuf: std.ArrayList(u8) = .empty,
    framebuf_chunks: std.ArrayList([2]usize) = .empty,
    framebuf_cur: usize = 0,
    framebuf_pos: usize = 0,
    iframe: InboundFrame = .{},
    hd_deflater: Deflater,
    hd_inflater: Inflater,
    callbacks: Callbacks,
    user_data: ?*anyopaque,
    inflight_settings: std.ArrayList([]SettingsEntry) = .empty,
    stream_reset_ratelim: RateLimiter,
    glitch_ratelim: RateLimiter,
    clock: ?Clock = null,
    stream_seq: u64 = 0,
    num_outgoing_streams: usize = 0,
    num_incoming_streams: usize = 0,
    num_incoming_reserved_streams: usize = 0,
    max_incoming_reserved_streams: usize = max_incoming_reserved_streams,
    num_closed_streams: usize = 0,
    num_idle_streams: usize = 0,
    obq_flood_counter: usize = 0,
    max_outbound_ack: usize = default_max_obq_flood_item,
    max_send_header_block_length: usize = max_headers_length,
    max_settings: usize = default_max_settings,
    max_continuations: usize = default_max_continuations,
    num_continuations: usize = 0,
    max_outbound_queue_size: usize = default_max_outbound_queue_size,
    next_stream_id: u32 = 1,
    last_sent_stream_id: i32 = 0,
    last_recv_stream_id: i32 = 0,
    last_proc_stream_id: i32 = 0,
    local_last_stream_id: i32 = std.math.maxInt(i32),
    remote_last_stream_id: i32 = std.math.maxInt(i32),
    remote_window_size: i32 = initial_connection_window_size,
    recv_window_size: i32 = 0,
    consumed_size: i32 = 0,
    recv_reduction: i32 = 0,
    local_window_size: i32 = initial_connection_window_size,
    remote_settings_received: bool = false,
    remote_settings: SettingsStorage = .{},
    local_settings: SettingsStorage = .{},
    opt_flags: u32 = 0,
    pending_local_max_concurrent_stream: u32 = default_max_concurrent_streams,
    builtin_recv_ext_types: u32 = 0,
    pending_enable_push: u8 = 1,
    pending_enable_connect_protocol: u8 = 0,
    pending_no_rfc7540_priorities: u8 = std.math.maxInt(u8),
    server: bool = false,
    goaway_flags: u8 = goaway_none,
    window_update_queued: bool = false,
    root_stream: Stream = .{ .state = .idle, .stream_id = 0 },

    // -----------------------------------------------------------------------------
    // Creation and destruction.
    // -----------------------------------------------------------------------------

    //
    // Makes a client session, nghttp2_session_client_new2: its first mem_send gives the
    // connection preface, and stream ids it opens are odd.
    //
    pub fn client_new(allocator: Allocator, callbacks: Callbacks, user_data: ?*anyopaque, option: Option) error{OutOfMemory}!*Session {
        const session = try session_new(allocator, callbacks, user_data, false, option);
        session.next_stream_id = 1;
        return session;
    }

    //
    // Makes a server session, nghttp2_session_server_new2: it expects the client's
    // connection preface first, and stream ids it promises are even.
    //
    pub fn server_new(allocator: Allocator, callbacks: Callbacks, user_data: ?*anyopaque, option: Option) error{OutOfMemory}!*Session {
        const session = try session_new(allocator, callbacks, user_data, true, option);
        session.next_stream_id = 2;
        return session;
    }

    //
    // Allocates and sets up a session, nghttp2's session_new.
    //
    fn session_new(allocator: Allocator, callbacks: Callbacks, user_data: ?*anyopaque, server: bool, option: Option) error{OutOfMemory}!*Session {
        const self = try allocator.create(Session);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .hd_deflater = Deflater.init(allocator, option.max_deflate_dynamic_table_size),
            .hd_inflater = Inflater.init(allocator),
            .callbacks = callbacks,
            .user_data = user_data,
            .stream_reset_ratelim = RateLimiter.init(option.stream_reset_burst, option.stream_reset_rate),
            .glitch_ratelim = RateLimiter.init(option.glitch_burst, option.glitch_rate),
            .clock = option.clock,
            .server = server,
        };
        if (option.no_auto_window_update) self.opt_flags |= optmask_no_auto_window_update;
        self.remote_settings.max_concurrent_streams = option.peer_max_concurrent_streams;
        self.max_incoming_reserved_streams = option.max_reserved_remote_streams;
        if (option.no_recv_client_magic) self.opt_flags |= optmask_no_recv_client_magic;
        if (option.no_http_messaging) self.opt_flags |= optmask_no_http_messaging;
        if (option.builtin_recv_extension_altsvc) self.builtin_recv_ext_types |= typemask_altsvc;
        if (option.builtin_recv_extension_origin) self.builtin_recv_ext_types |= typemask_origin;
        if (option.builtin_recv_extension_priority_update) self.builtin_recv_ext_types |= typemask_priority_update;
        if (option.no_auto_ping_ack) self.opt_flags |= optmask_no_auto_ping_ack;
        self.max_send_header_block_length = option.max_send_header_block_length;
        self.max_outbound_ack = option.max_outbound_ack;
        if (option.max_settings != 0) self.max_settings = option.max_settings;
        if (option.no_rfc9113_leading_and_trailing_ws_validation) {
            self.opt_flags |= optmask_no_rfc9113_leading_and_trailing_ws_validation;
        }
        self.max_continuations = option.max_continuations;
        self.max_outbound_queue_size = option.max_outbound_queue_size;

        self.inbound_frame_reset();
        if (server and (self.opt_flags & optmask_no_recv_client_magic) == 0) {
            self.iframe.state = .read_client_magic;
            self.iframe.payloadleft = client_magic_len;
        } else {
            self.iframe.state = .read_first_settings;
        }
        if (!server) {
            self.aob_state = .send_client_magic;
            errdefer self.framebuf.deinit(allocator);
            try self.framebuf.appendSlice(allocator, client_magic);
            try self.framebuf_chunks.append(allocator, .{ 0, client_magic_len });
        }
        return self;
    }

    //
    // Frees the session, its streams, queued frames and everything else it holds,
    // nghttp2_session_del.
    //
    pub fn del(self: *Session) void {
        const allocator = self.allocator;
        for (self.inflight_settings.items) |iv| allocator.free(iv);
        self.inflight_settings.deinit(allocator);
        for (&self.sched) |*queue| queue.deinit(allocator);
        var iterator = self.streams.valueIterator();
        while (iterator.next()) |stream_ptr| {
            const stream = stream_ptr.*;
            if (stream.item) |item| {
                if (!item.queued and item != self.aob_item) self.free_item(item);
            }
            allocator.destroy(stream);
        }
        self.streams.deinit(allocator);
        self.free_queue(&self.ob_urgent);
        self.free_queue(&self.ob_reg);
        self.free_queue(&self.ob_syn);
        self.active_outbound_item_reset();
        self.inbound_frame_free();
        self.iframe.lbuf.deinit(allocator);
        self.iframe.origin_list.deinit(allocator);
        self.hd_deflater.deinit();
        self.hd_inflater.deinit();
        self.framebuf.deinit(allocator);
        self.framebuf_chunks.deinit(allocator);
        allocator.destroy(self);
    }

    //
    // Frees every item of `queue`, nghttp2's ob_q_free.
    //
    fn free_queue(self: *Session, queue: *OutboundQueue) void {
        var item = queue.head;
        while (item) |current| {
            item = current.qnext;
            self.free_item(current);
        }
        queue.* = .{};
    }

    //
    // Allocates an outbound item, or returns null when memory runs out.
    //
    fn create_item(self: *Session, item: OutboundItem) ?*OutboundItem {
        const result = self.allocator.create(OutboundItem) catch return null;
        result.* = item;
        return result;
    }

    //
    // Frees an outbound item and what its frame owns, nghttp2_outbound_item_free.
    //
    fn free_item(self: *Session, item: *OutboundItem) void {
        const allocator = self.allocator;
        switch (item.aux) {
            .headers => |headers_aux| {
                allocator.free(headers_aux.nva);
                allocator.free(headers_aux.nva_storage);
            },
            .push_promise => |push| {
                allocator.free(push.nva);
                allocator.free(push.nva_storage);
            },
            .settings => |iv| allocator.free(iv),
            .goaway => |goaway_aux| allocator.free(goaway_aux.opaque_data),
            .altsvc => |altsvc_aux| {
                allocator.free(altsvc_aux.origin);
                allocator.free(altsvc_aux.field_value);
            },
            .origin => |origin_aux| {
                allocator.free(origin_aux.ov);
                allocator.free(origin_aux.storage);
            },
            else => {},
        }
        allocator.destroy(item);
    }

    //
    // Frees the active outbound item and empties the frame buffer, nghttp2's
    // active_outbound_item_reset. A caller that must keep the item (a deferred DATA
    // item still attached to its stream) clears aob_item first.
    //
    fn active_outbound_item_reset(self: *Session) void {
        if (self.aob_item) |item| self.free_item(item);
        self.aob_item = null;
        self.framebuf.clearRetainingCapacity();
        self.framebuf_chunks.clearRetainingCapacity();
        self.framebuf_cur = 0;
        self.framebuf_pos = 0;
        self.aob_state = .pop_item;
    }

    //
    // Frees what the inbound frame holds for its current frame.
    //
    fn inbound_frame_free(self: *Session) void {
        const allocator = self.allocator;
        if (self.iframe.iv.len != 0) allocator.free(self.iframe.iv);
        self.iframe.iv = &.{};
        self.iframe.niv = 0;
        self.iframe.max_niv = 0;
        self.iframe.lbuf.clearRetainingCapacity();
        self.iframe.origin_list.clearRetainingCapacity();
    }

    //
    // Makes the inbound frame ready for the next frame header, nghttp2's
    // session_inbound_frame_reset.
    //
    fn inbound_frame_reset(self: *Session) void {
        self.inbound_frame_free();
        const iframe = &self.iframe;
        iframe.frame = .{ .hd = .{ .length = 0, .stream_id = 0, .type = 0, .flags = 0 }, .payload = .{ .data = .{ .padlen = 0 } } };
        iframe.state = .read_head;
        iframe.set_mark(frame_header_length);
        iframe.payloadleft = 0;
        iframe.padlen = 0;
        iframe.altsvc_origin_len = 0;
    }

    //
    // Returns the current monotonic time in seconds for the rate limiters.
    //
    fn now_seconds(self: *const Session) u64 {
        if (self.clock) |clock| return clock.seconds(clock.context);
        return 0;
    }

    // -----------------------------------------------------------------------------
    // Small predicates, nghttp2_session.c.
    // -----------------------------------------------------------------------------

    //
    // Returns whether the outgoing streams reached the peer's
    // SETTINGS_MAX_CONCURRENT_STREAMS.
    //
    fn is_outgoing_concurrent_streams_max(self: *const Session) bool {
        return self.remote_settings.max_concurrent_streams <= self.num_outgoing_streams;
    }

    //
    // Returns whether the incoming streams reached the local acknowledged
    // SETTINGS_MAX_CONCURRENT_STREAMS.
    //
    fn is_incoming_concurrent_streams_max(self: *const Session) bool {
        return self.local_settings.max_concurrent_streams <= self.num_incoming_streams;
    }

    //
    // Returns whether the incoming streams reached the local SETTINGS_MAX_CONCURRENT_STREAMS
    // not yet acknowledged.
    //
    fn is_incoming_concurrent_streams_pending_max(self: *const Session) bool {
        return self.pending_local_max_concurrent_stream <= self.num_incoming_streams;
    }

    //
    // Returns whether HTTP messaging rules are enforced.
    //
    fn enforce_http_messaging(self: *const Session) bool {
        return (self.opt_flags & optmask_no_http_messaging) == 0;
    }

    //
    // Returns whether `frame` is a trailer HEADERS frame on `stream`, nghttp2's
    // session_trailer_headers.
    //
    fn trailer_headers(self: *const Session, stream: ?*Stream, frame: *const Frame) bool {
        const subject = stream orelse return false;
        if (frame.hd.type != frame_headers) return false;
        if (self.server) return frame.payload.headers.cat == .headers;
        return frame.payload.headers.cat == .headers and (subject.http_flags & http_flag_expect_final_response) == 0;
    }

    //
    // Returns whether `stream` is reserved (remote).
    //
    fn state_reserved_remote(self: *const Session, stream: *const Stream) bool {
        return stream.state == .reserved and !self.is_my_stream_id(stream.stream_id);
    }

    //
    // Returns whether `stream` is reserved (local).
    //
    fn state_reserved_local(self: *const Session, stream: *const Stream) bool {
        return stream.state == .reserved and self.is_my_stream_id(stream.stream_id);
    }

    //
    // Returns whether `stream_id` is a new stream the peer may open,
    // session_is_new_peer_stream_id.
    //
    fn is_new_peer_stream_id(self: *const Session, stream_id: i32) bool {
        return stream_id != 0 and !self.is_my_stream_id(stream_id) and self.last_recv_stream_id < stream_id;
    }

    //
    // Returns whether `stream_id`, which has no stream object, is idle,
    // session_detect_idle_stream.
    //
    fn detect_idle_stream(self: *const Session, stream_id: i32) bool {
        if (self.is_my_stream_id(stream_id)) return self.last_sent_stream_id < stream_id;
        return self.is_new_peer_stream_id(stream_id);
    }

    //
    // Returns whether `stream_id` is one this endpoint opens: odd for a client, even
    // for a server, nghttp2_session_is_my_stream_id.
    //
    pub fn is_my_stream_id(self: *const Session, stream_id: i32) bool {
        if (stream_id == 0) return false;
        const odd = (stream_id & 1) == 1;
        return if (self.server) !odd else odd;
    }

    //
    // Returns the open stream `stream_id`: null when there is none, it is closed or it
    // is idle, nghttp2_session_get_stream.
    //
    pub fn get_stream(self: *Session, stream_id: i32) ?*Stream {
        const stream = self.streams.get(stream_id) orelse return null;
        if ((stream.flags & stream_flag_closed) != 0 or stream.state == .idle) return null;
        return stream;
    }

    //
    // Returns the stream object `stream_id` whatever its state,
    // nghttp2_session_get_stream_raw.
    //
    fn get_stream_raw(self: *Session, stream_id: i32) ?*Stream {
        return self.streams.get(stream_id);
    }

    //
    // Returns whether new streams from the peer are still accepted.
    //
    fn allow_incoming_new_stream(self: *const Session) bool {
        return (self.goaway_flags & (goaway_term_on_send | goaway_sent)) == 0;
    }

    //
    // Returns whether the session is closing, nghttp2's session_is_closing.
    //
    fn is_closing(self: *Session) bool {
        return (self.goaway_flags & goaway_term_on_send) != 0 or (!self.want_read() and !self.want_write());
    }

    //
    // Returns whether a new request may be submitted now,
    // nghttp2_session_check_request_allowed.
    //
    pub fn check_request_allowed(self: *Session) bool {
        return !self.server and self.next_stream_id <= std.math.maxInt(i32) and
            (self.goaway_flags & goaway_recv) == 0 and !self.is_closing();
    }

    //
    // Returns whether the session is a server, nghttp2_session_check_server_session.
    //
    pub fn check_server_session(self: *const Session) bool {
        return self.server;
    }

    // -----------------------------------------------------------------------------
    // Callbacks, called as nghttp2 calls them.
    // -----------------------------------------------------------------------------

    //
    // Formats a message and passes it to error_callback2, session_call_error_callback.
    //
    fn call_error_callback(self: *Session, lib_error_code: i32, comptime format: []const u8, args: anytype) i32 {
        const callback = self.callbacks.error_callback2 orelse return 0;
        const message = std.fmt.allocPrint(self.allocator, format, args) catch return err_nomem;
        defer self.allocator.free(message);
        if (callback(self, lib_error_code, message, self.user_data) != 0) return err_callback_failure;
        return 0;
    }

    //
    // Calls on_frame_recv, session_call_on_frame_received.
    //
    fn call_on_frame_received(self: *Session, frame: *const Frame) i32 {
        if (self.callbacks.on_frame_recv) |callback| {
            if (callback(self, frame, self.user_data) != 0) return err_callback_failure;
        }
        return 0;
    }

    //
    // Calls on_begin_frame, session_call_on_begin_frame.
    //
    fn call_on_begin_frame(self: *Session, hd: *const FrameHd) i32 {
        if (self.callbacks.on_begin_frame) |callback| {
            if (callback(self, hd, self.user_data) != 0) return err_callback_failure;
        }
        return 0;
    }

    //
    // Calls on_begin_headers, session_call_on_begin_headers.
    //
    fn call_on_begin_headers(self: *Session, frame: *const Frame) i32 {
        if (self.callbacks.on_begin_headers) |callback| {
            const result = callback(self, frame, self.user_data);
            if (result == err_temporal_callback_failure) return result;
            if (result != 0) return err_callback_failure;
        }
        return 0;
    }

    //
    // Calls on_header for a received field, session_call_on_header.
    //
    fn call_on_header(self: *Session, frame: *const Frame, nv: *const HdNv) i32 {
        if (self.callbacks.on_header) |callback| {
            const result = callback(self, frame, nv.name, nv.value, nv.flags, self.user_data);
            if (result == err_pause or result == err_temporal_callback_failure) return result;
            if (result != 0) return err_callback_failure;
        }
        return 0;
    }

    //
    // Calls on_invalid_header for a field HTTP messaging rejected; without the callback
    // the field is ignored, session_call_on_invalid_header.
    //
    fn call_on_invalid_header(self: *Session, frame: *const Frame, nv: *const HdNv) i32 {
        const callback = self.callbacks.on_invalid_header orelse return 0;
        const result = callback(self, frame, nv.name, nv.value, nv.flags, self.user_data);
        if (result == err_pause or result == err_temporal_callback_failure) return result;
        if (result != 0) return err_callback_failure;
        return 0;
    }

    //
    // Calls on_frame_send, session_call_on_frame_send.
    //
    fn call_on_frame_send(self: *Session, frame: *const Frame) i32 {
        if (self.callbacks.on_frame_send) |callback| {
            if (callback(self, frame, self.user_data) != 0) return err_callback_failure;
        }
        return 0;
    }

    //
    // Calls before_frame_send, session_call_before_frame_send.
    //
    fn call_before_frame_send(self: *Session, frame: *const Frame) i32 {
        if (self.callbacks.before_frame_send) |callback| {
            const result = callback(self, frame, self.user_data);
            if (result == err_cancel) return result;
            if (result != 0) return err_callback_failure;
        }
        return 0;
    }

    //
    // Calls on_invalid_frame_recv, session_call_on_invalid_frame_recv_callback.
    //
    fn call_on_invalid_frame_recv(self: *Session, frame: *const Frame, lib_error_code: i32) i32 {
        if (self.callbacks.on_invalid_frame_recv) |callback| {
            if (callback(self, frame, lib_error_code, self.user_data) != 0) return err_callback_failure;
        }
        return 0;
    }

    // -----------------------------------------------------------------------------
    // Session termination.
    // -----------------------------------------------------------------------------

    //
    // Queues a GOAWAY that ends the session once sent and stops reading frames,
    // nghttp2's session_terminate_session.
    //
    fn terminate_session_internal(self: *Session, last_stream_id: i32, error_code: u32, reason: ?[]const u8) i32 {
        if ((self.goaway_flags & goaway_term_on_send) != 0) return 0;
        self.iframe.state = .ign_all;
        const result = self.add_goaway(last_stream_id, error_code, reason orelse "", goaway_aux_term_on_send);
        if (result != 0) return result;
        self.goaway_flags |= goaway_term_on_send;
        return 0;
    }

    //
    // Ends the session with a GOAWAY carrying `error_code` and the last stream id
    // processed, nghttp2_session_terminate_session.
    //
    pub fn terminate_session(self: *Session, error_code: u32) i32 {
        return self.terminate_session_internal(self.last_proc_stream_id, error_code, null);
    }

    //
    // Ends the session with a GOAWAY carrying `last_stream_id`,
    // nghttp2_session_terminate_session2.
    //
    pub fn terminate_session2(self: *Session, last_stream_id: i32, error_code: u32) i32 {
        return self.terminate_session_internal(last_stream_id, error_code, null);
    }

    //
    // Ends the session with a GOAWAY whose debug data is `reason`,
    // nghttp2_session_terminate_session_with_reason.
    //
    fn terminate_session_with_reason(self: *Session, error_code: u32, reason: []const u8) i32 {
        return self.terminate_session_internal(self.last_proc_stream_id, error_code, reason);
    }

    // -----------------------------------------------------------------------------
    // DATA scheduling, nghttp2's RFC 9218 queues.
    // -----------------------------------------------------------------------------

    //
    // Returns the stream first in the DATA queue of `urgency`, nghttp2_pq_top.
    //
    fn pq_top(self: *Session, urgency: usize) ?*Stream {
        const queue = self.sched[urgency].items;
        if (queue.len == 0) return null;
        var best = queue[0];
        for (queue[1..]) |stream| {
            if (stream_less(stream, best)) best = stream;
        }
        return best;
    }

    //
    // Queues `stream` for DATA at its urgency, nghttp2's session_ob_data_push.
    //
    fn ob_data_push(self: *Session, stream: *Stream) i32 {
        assert(!stream.queued);
        const urgency = extpri_urgency(stream.extpri);
        assert(urgency < extpri_urgency_levels);
        stream.cycle = if (self.pq_top(urgency)) |top| top.cycle else 0;
        if (extpri_inc(stream.extpri)) stream.cycle +%= stream.last_writelen;
        self.sched[urgency].append(self.allocator, stream) catch return err_nomem;
        stream.queued = true;
        return 0;
    }

    //
    // Removes `stream` from its DATA queue, nghttp2's session_ob_data_remove.
    //
    fn ob_data_remove(self: *Session, stream: *Stream) void {
        assert(stream.queued);
        const urgency = extpri_urgency(stream.extpri);
        const queue = &self.sched[urgency];
        for (queue.items, 0..) |queued, index| {
            if (queued == stream) {
                _ = queue.orderedRemove(index);
                break;
            }
        }
        stream.queued = false;
    }

    //
    // Attaches the DATA item `item` to `stream` and queues the stream,
    // session_attach_stream_item.
    //
    fn attach_stream_item(self: *Session, stream: *Stream, item: *OutboundItem) i32 {
        assert((stream.flags & stream_flag_deferred_all) == 0);
        assert(stream.item == null);
        stream.item = item;
        const result = self.ob_data_push(stream);
        if (result != 0) {
            stream.item = null;
            stream.flags &= ~stream_flag_deferred_all;
            return result;
        }
        return 0;
    }

    //
    // Detaches the DATA item from `stream` and unqueues it, session_detach_stream_item.
    //
    fn detach_stream_item(self: *Session, stream: *Stream) void {
        stream.item = null;
        stream.flags &= ~stream_flag_deferred_all;
        if (!stream.queued) return;
        self.ob_data_remove(stream);
    }

    //
    // Defers the stream's DATA item for the reasons in `flags`, session_defer_stream_item.
    //
    fn defer_stream_item(self: *Session, stream: *Stream, flags: u8) void {
        assert(stream.item != null);
        stream.flags |= flags;
        if (!stream.queued) return;
        self.ob_data_remove(stream);
    }

    //
    // Clears the deferral reasons in `flags` and queues the stream again when none is
    // left, session_resume_deferred_stream_item.
    //
    fn resume_deferred_stream_item(self: *Session, stream: *Stream, flags: u8) i32 {
        assert(stream.item != null);
        stream.flags &= ~flags;
        if ((stream.flags & stream_flag_deferred_all) != 0) return 0;
        return self.ob_data_push(stream);
    }

    //
    // Returns the DATA item to send next, from the most urgent non-empty queue,
    // session_sched_get_next_outbound_item.
    //
    fn sched_get_next_outbound_item(self: *Session) ?*OutboundItem {
        for (0..extpri_urgency_levels) |urgency| {
            if (self.pq_top(urgency)) |stream| return stream.item;
        }
        return null;
    }

    //
    // Returns whether no stream is queued for DATA, session_sched_empty.
    //
    fn sched_empty(self: *const Session) bool {
        for (self.sched) |queue| {
            if (queue.items.len != 0) return false;
        }
        return true;
    }

    //
    // Moves an incremental stream back by what it just sent, so streams of its urgency
    // take turns, session_sched_reschedule_stream.
    //
    fn sched_reschedule_stream(self: *Session, stream: *Stream) void {
        const urgency = extpri_urgency(stream.extpri);
        if (!extpri_inc(stream.extpri) or self.sched[urgency].items.len == 1) return;
        stream.cycle +%= stream.last_writelen;
    }

    //
    // Changes the RFC 9218 priority of `stream`, requeueing it,
    // session_update_stream_priority.
    //
    fn update_stream_priority(self: *Session, stream: *Stream, extpri: u8) i32 {
        if (stream.extpri == extpri) return 0;
        if (stream.queued) {
            self.ob_data_remove(stream);
            stream.extpri = extpri;
            return self.ob_data_push(stream);
        }
        stream.extpri = extpri;
        return 0;
    }

    //
    // Records what the DATA frame just packed wrote and, on a server, reschedules the
    // stream, session_reschedule_stream.
    //
    fn reschedule_stream(self: *Session, stream: *Stream) void {
        stream.last_writelen = stream.item.?.hd.length;
        if (!self.server) return;
        self.sched_reschedule_stream(stream);
    }

    // -----------------------------------------------------------------------------
    // Queueing frames, nghttp2_session_add_*.
    // -----------------------------------------------------------------------------

    //
    // Puts `item` on the queue its frame type goes to, or attaches a DATA item to its
    // stream, nghttp2_session_add_item.
    //
    fn add_item(self: *Session, item: *OutboundItem) i32 {
        const stream = self.get_stream(item.hd.stream_id);
        switch (item.aux) {
            .data => {
                const subject = stream orelse return err_stream_closed;
                if (subject.item != null) return err_data_exist;
                return self.attach_stream_item(subject, item);
            },
            .headers => |headers_aux| {
                if (headers_aux.cat == .request or (stream != null and stream.?.state == .reserved)) {
                    self.ob_syn.push(item);
                } else {
                    self.ob_reg.push(item);
                }
                item.queued = true;
                return 0;
            },
            .settings, .ping => {
                self.ob_urgent.push(item);
                item.queued = true;
                return 0;
            },
            .rst_stream => {
                if (stream) |subject| subject.state = .closing;
                self.ob_reg.push(item);
                item.queued = true;
                return 0;
            },
            .push_promise => |push| {
                if (stream == null) return err_stream_closed;
                if (self.open_stream(push.promised_stream_id, stream_flag_none, .reserved, push.stream_user_data) == null) {
                    return err_nomem;
                }
                self.ob_reg.push(item);
                item.queued = true;
                return 0;
            },
            .window_update => {
                if (stream) |subject| {
                    subject.window_update_queued = true;
                } else if (item.hd.stream_id == 0) {
                    self.window_update_queued = true;
                }
                self.ob_reg.push(item);
                item.queued = true;
                return 0;
            },
            else => {
                self.ob_reg.push(item);
                item.queued = true;
                return 0;
            },
        }
    }

    //
    // Queues an RST_STREAM even when the stream is gone, nghttp2_session_add_rst_stream.
    //
    fn add_rst_stream(self: *Session, stream_id: i32, error_code: u32) i32 {
        return self.add_rst_stream_continue(stream_id, error_code, true);
    }

    //
    // Queues an RST_STREAM for `stream_id`, nghttp2_session_add_rst_stream_continue: none
    // for a stream already closing or idle, and a request still queued is cancelled
    // instead.
    //
    fn add_rst_stream_continue(self: *Session, stream_id: i32, error_code: u32, continue_without_stream: bool) i32 {
        const stream = self.get_stream(stream_id);
        if (stream) |subject| {
            if (subject.state == .closing) return 0;
        }
        if (self.is_my_stream_id(stream_id)) {
            if (@as(u32, @intCast(stream_id)) >= self.next_stream_id) return 0;
        } else if (self.last_recv_stream_id < stream_id) {
            return 0;
        }
        if (!self.server and self.is_my_stream_id(stream_id)) {
            if (self.ob_syn.head) |top| {
                assert(top.hd.type == frame_headers);
                if (top.hd.stream_id <= stream_id) {
                    var item = self.ob_syn.head;
                    while (item) |current| : (item = current.qnext) {
                        if (current.hd.stream_id < stream_id) continue;
                        if (current.hd.stream_id > stream_id or current.aux.headers.canceled) break;
                        current.aux.headers.error_code = error_code;
                        current.aux.headers.canceled = true;
                        return 0;
                    }
                }
            }
        }
        if (!continue_without_stream and stream == null) return 0;
        const item = self.create_item(.{
            .hd = .{ .length = 4, .stream_id = stream_id, .type = frame_rst_stream, .flags = flag_none },
            .aux = .{ .rst_stream = .{ .error_code = error_code, .continue_without_stream = continue_without_stream } },
        }) orelse return err_nomem;
        const result = self.add_item(item);
        if (result != 0) {
            self.free_item(item);
            return result;
        }
        return 0;
    }

    //
    // Queues a PING, counting an ACK against the flood limit, nghttp2_session_add_ping.
    //
    fn add_ping(self: *Session, flags: u8, opaque_data: ?*const [8]u8) i32 {
        if ((flags & flag_ack) != 0 and self.obq_flood_counter >= self.max_outbound_ack) return err_flooded;
        const item = self.create_item(.{
            .hd = .{ .length = 8, .stream_id = 0, .type = frame_ping, .flags = flags },
            .aux = .{ .ping = if (opaque_data) |bytes| bytes.* else [_]u8{0} ** 8 },
        }) orelse return err_nomem;
        const result = self.add_item(item);
        if (result != 0) {
            self.free_item(item);
            return result;
        }
        if ((flags & flag_ack) != 0) self.obq_flood_counter += 1;
        return 0;
    }

    //
    // Queues a GOAWAY, never raising the last stream id sent before,
    // nghttp2_session_add_goaway.
    //
    fn add_goaway(self: *Session, last_stream_id_in: i32, error_code: u32, opaque_data: []const u8, aux_flags: u8) i32 {
        if (self.is_my_stream_id(last_stream_id_in)) return err_invalid_argument;
        if (opaque_data.len != 0 and opaque_data.len + 8 > max_payload_length) return err_invalid_argument;
        const copy = self.allocator.dupe(u8, opaque_data) catch return err_nomem;
        const last_stream_id = min_i32(last_stream_id_in, self.local_last_stream_id);
        const item = self.create_item(.{
            .hd = .{ .length = 8 + opaque_data.len, .stream_id = 0, .type = frame_goaway, .flags = flag_none },
            .aux = .{ .goaway = .{ .last_stream_id = last_stream_id, .error_code = error_code, .opaque_data = copy, .aux_flags = aux_flags } },
        }) orelse {
            self.allocator.free(copy);
            return err_nomem;
        };
        const result = self.add_item(item);
        if (result != 0) {
            self.free_item(item);
            return result;
        }
        self.goaway_flags |= goaway_submitted;
        return 0;
    }

    //
    // Queues a WINDOW_UPDATE, nghttp2_session_add_window_update.
    //
    fn add_window_update(self: *Session, flags: u8, stream_id: i32, window_size_increment: i32) i32 {
        const item = self.create_item(.{
            .hd = .{ .length = 4, .stream_id = stream_id, .type = frame_window_update, .flags = flags },
            .aux = .{ .window_update = window_size_increment },
        }) orelse return err_nomem;
        const result = self.add_item(item);
        if (result != 0) {
            self.free_item(item);
            return result;
        }
        return 0;
    }

    //
    // Queues a SETTINGS frame, recording a non-ACK one as in flight and taking the
    // values that act before the ACK (max concurrent streams, push, connect protocol),
    // nghttp2_session_add_settings.
    //
    fn add_settings(self: *Session, flags: u8, iv: []const SettingsEntry) i32 {
        var no_rfc7540_pri = self.pending_no_rfc7540_priorities;
        if ((flags & flag_ack) != 0) {
            if (iv.len != 0) return err_invalid_argument;
            if (self.obq_flood_counter >= self.max_outbound_ack) return err_flooded;
        }
        if (!iv_check(iv)) return err_invalid_argument;
        for (iv) |entry| {
            if (entry.settings_id != settings_no_rfc7540_priorities) continue;
            if (no_rfc7540_pri == std.math.maxInt(u8)) {
                no_rfc7540_pri = @intCast(entry.value);
                continue;
            }
            if (entry.value != no_rfc7540_pri) return err_invalid_argument;
        }
        const iv_copy = self.allocator.dupe(SettingsEntry, iv) catch return err_nomem;
        var inflight: ?[]SettingsEntry = null;
        if ((flags & flag_ack) == 0) {
            inflight = self.allocator.dupe(SettingsEntry, iv) catch {
                self.allocator.free(iv_copy);
                return err_nomem;
            };
        }
        const item = self.create_item(.{
            .hd = .{ .length = iv.len * settings_entry_length, .stream_id = 0, .type = frame_settings, .flags = flags },
            .aux = .{ .settings = iv_copy },
        }) orelse {
            if (inflight) |copy| self.allocator.free(copy);
            self.allocator.free(iv_copy);
            return err_nomem;
        };
        if (inflight) |copy| {
            self.inflight_settings.append(self.allocator, copy) catch {
                self.allocator.free(copy);
                self.free_item(item);
                return err_nomem;
            };
        }
        const result = self.add_item(item);
        assert(result == 0);
        if ((flags & flag_ack) != 0) self.obq_flood_counter += 1;

        var index = iv.len;
        while (index > 0) : (index -= 1) {
            if (iv[index - 1].settings_id == settings_max_concurrent_streams) {
                self.pending_local_max_concurrent_stream = iv[index - 1].value;
                break;
            }
        }
        index = iv.len;
        while (index > 0) : (index -= 1) {
            if (iv[index - 1].settings_id == settings_enable_push) {
                self.pending_enable_push = @intCast(iv[index - 1].value);
                break;
            }
        }
        index = iv.len;
        while (index > 0) : (index -= 1) {
            if (iv[index - 1].settings_id == settings_enable_connect_protocol) {
                self.pending_enable_connect_protocol = @intCast(iv[index - 1].value);
                break;
            }
        }
        self.pending_no_rfc7540_priorities = if (no_rfc7540_pri == std.math.maxInt(u8)) 0 else no_rfc7540_pri;
        return 0;
    }

    // -----------------------------------------------------------------------------
    // Opening and closing streams.
    // -----------------------------------------------------------------------------

    //
    // Opens the stream `stream_id` in `initial_state`, reusing an idle stream object,
    // and counts it, nghttp2_session_open_stream. Returns null when memory runs out.
    //
    fn open_stream(self: *Session, stream_id: i32, flags_in: u8, initial_state: StreamState, stream_user_data: ?*anyopaque) ?*Stream {
        var flags = flags_in;
        if ((self.opt_flags & optmask_no_rfc9113_leading_and_trailing_ws_validation) != 0) {
            flags |= stream_flag_no_rfc9113_leading_and_trailing_ws_validation;
        }
        if (initial_state == .reserved) flags |= stream_flag_push;
        var stream: *Stream = undefined;
        if (self.get_stream_raw(stream_id)) |existing| {
            assert(existing.state == .idle);
            assert(initial_state != .idle);
            self.num_idle_streams -= 1;
            stream = existing;
            stream.flags = flags;
            stream.state = initial_state;
            stream.stream_user_data = stream_user_data;
        } else {
            stream = self.allocator.create(Stream) catch return null;
            stream.* = .{
                .state = initial_state,
                .stream_id = stream_id,
                .stream_user_data = stream_user_data,
                .remote_window_size = @intCast(self.remote_settings.initial_window_size),
                .local_window_size = @intCast(self.local_settings.initial_window_size),
                .flags = flags,
                .seq = self.stream_seq,
            };
            self.stream_seq += 1;
            self.streams.put(self.allocator, stream_id, stream) catch {
                self.allocator.destroy(stream);
                return null;
            };
        }
        switch (initial_state) {
            .reserved => {
                if (self.is_my_stream_id(stream_id)) {
                    stream.shutdown(shut_rd);
                } else {
                    stream.shutdown(shut_wr);
                    self.num_incoming_reserved_streams += 1;
                }
            },
            .idle => self.num_idle_streams += 1,
            else => {
                if (self.is_my_stream_id(stream_id)) {
                    self.num_outgoing_streams += 1;
                } else {
                    self.num_incoming_streams += 1;
                }
            },
        }
        return stream;
    }

    //
    // Closes the stream `stream_id`: calls on_stream_close, drops its DATA item, uncounts
    // it and frees it, nghttp2_session_close_stream.
    //
    fn close_stream(self: *Session, stream_id: i32, error_code: u32) i32 {
        const stream = self.get_stream(stream_id) orelse return err_invalid_argument;
        if (self.callbacks.on_stream_close) |callback| {
            if (callback(self, stream_id, error_code, self.user_data) != 0) return err_callback_failure;
        }
        if (stream.item) |item| {
            self.detach_stream_item(stream);
            if (!item.queued and item != self.aob_item) self.free_item(item);
        }
        const mine = self.is_my_stream_id(stream_id);
        if ((stream.flags & stream_flag_push) != 0) {
            if (!mine) self.num_incoming_reserved_streams -= 1;
        } else {
            if (mine) {
                self.num_outgoing_streams -= 1;
            } else {
                self.num_incoming_streams -= 1;
            }
        }
        stream.flags |= stream_flag_closed;
        self.destroy_stream(stream);
        return 0;
    }

    //
    // Unqueues and frees a stream object, nghttp2_session_destroy_stream.
    //
    fn destroy_stream(self: *Session, stream: *Stream) void {
        if (stream.queued) self.ob_data_remove(stream);
        _ = self.streams.remove(stream.stream_id);
        self.allocator.destroy(stream);
    }

    //
    // Closes `stream` with NO_ERROR when both directions are shut,
    // nghttp2_session_close_stream_if_shut_rdwr.
    //
    fn close_stream_if_shut_rdwr(self: *Session, stream: *Stream) i32 {
        if ((stream.shut_flags & shut_rdwr) == shut_rdwr) return self.close_stream(stream.stream_id, no_error);
        return 0;
    }

    //
    // Closes with REFUSED_STREAM every open stream above `last_stream_id` that the peer
    // opened (`incoming`) or this endpoint opened, session_close_stream_on_goaway.
    //
    fn close_stream_on_goaway(self: *Session, last_stream_id: i32, incoming: bool) i32 {
        var ids: std.ArrayList(i32) = .empty;
        defer ids.deinit(self.allocator);
        var iterator = self.streams.valueIterator();
        while (iterator.next()) |stream_ptr| {
            const stream = stream_ptr.*;
            if (self.is_my_stream_id(stream.stream_id)) {
                if (incoming) continue;
            } else if (!incoming) {
                continue;
            }
            if (stream.state != .idle and (stream.flags & stream_flag_closed) == 0 and stream.stream_id > last_stream_id) {
                ids.append(self.allocator, stream.stream_id) catch return err_nomem;
            }
        }
        std.mem.sort(i32, ids.items, {}, std.sort.asc(i32));
        for (ids.items) |stream_id| {
            const result = self.close_stream(stream_id, refused_stream);
            if (is_fatal(result)) return result;
        }
        return 0;
    }

    // -----------------------------------------------------------------------------
    // Predicates for sending, nghttp2_session.c.
    // -----------------------------------------------------------------------------

    //
    // Checks that a frame may be sent on `stream`, session_predicate_for_stream_send.
    //
    fn predicate_for_stream_send(self: *Session, stream: ?*Stream) i32 {
        const subject = stream orelse return err_stream_closed;
        if (self.is_closing()) return err_session_closing;
        if ((subject.shut_flags & shut_wr) != 0) return err_stream_shut_wr;
        return 0;
    }

    //
    // Checks that a request HEADERS may open its stream now,
    // session_predicate_request_headers_send.
    //
    fn predicate_request_headers_send(self: *Session, item: *OutboundItem) i32 {
        if (item.aux.headers.canceled) return err_stream_closing;
        if ((self.goaway_flags & goaway_recv) != 0 or self.is_closing()) return err_start_stream_not_allowed;
        return 0;
    }

    //
    // Checks that the first response HEADERS may be sent on `stream`,
    // session_predicate_response_headers_send.
    //
    fn predicate_response_headers_send(self: *Session, stream: ?*Stream) i32 {
        const result = self.predicate_for_stream_send(stream);
        if (result != 0) return result;
        const subject = stream.?;
        if (!self.server) return err_proto;
        if (self.is_my_stream_id(subject.stream_id)) return err_invalid_stream_id;
        return switch (subject.state) {
            .opening => 0,
            .closing => err_stream_closing,
            else => err_invalid_stream_state,
        };
    }

    //
    // Checks that the HEADERS of a pushed response may be sent on the reserved `stream`,
    // session_predicate_push_response_headers_send.
    //
    fn predicate_push_response_headers_send(self: *Session, stream: ?*Stream) i32 {
        const result = self.predicate_for_stream_send(stream);
        if (result != 0) return result;
        const subject = stream.?;
        if (!self.server) return err_proto;
        if (subject.state != .reserved) return err_proto;
        if ((self.goaway_flags & goaway_recv) != 0) return err_start_stream_not_allowed;
        return 0;
    }

    //
    // Checks that a HEADERS that neither opens a stream nor is a first response may be
    // sent, session_predicate_headers_send.
    //
    fn predicate_headers_send(self: *Session, stream: ?*Stream) i32 {
        const result = self.predicate_for_stream_send(stream);
        if (result != 0) return result;
        const subject = stream.?;
        return switch (subject.state) {
            .opened => 0,
            .closing => err_stream_closing,
            else => if (self.is_my_stream_id(subject.stream_id)) 0 else err_invalid_stream_state,
        };
    }

    //
    // Checks that a PUSH_PROMISE may be sent on `stream`, session_predicate_push_promise_send.
    //
    fn predicate_push_promise_send(self: *Session, stream: ?*Stream) i32 {
        if (!self.server) return err_proto;
        const result = self.predicate_for_stream_send(stream);
        if (result != 0) return result;
        const subject = stream.?;
        if (self.remote_settings.enable_push == 0) return err_push_disabled;
        if (subject.state == .closing) return err_stream_closing;
        if ((self.goaway_flags & goaway_recv) != 0) return err_start_stream_not_allowed;
        return 0;
    }

    //
    // Checks that a WINDOW_UPDATE may be sent for `stream_id`,
    // session_predicate_window_update_send.
    //
    fn predicate_window_update_send(self: *Session, stream_id: i32) i32 {
        if (self.is_closing()) return err_session_closing;
        if (stream_id == 0) return 0;
        const stream = self.get_stream(stream_id) orelse return err_stream_closed;
        if (stream.state == .closing) return err_stream_closing;
        if (self.state_reserved_local(stream)) return err_invalid_stream_state;
        return 0;
    }

    //
    // Checks that an ALTSVC may be sent for `stream_id`, session_predicate_altsvc_send.
    //
    fn predicate_altsvc_send(self: *Session, stream_id: i32) i32 {
        if (self.is_closing()) return err_session_closing;
        if (stream_id == 0) return 0;
        const stream = self.get_stream(stream_id) orelse return err_stream_closed;
        if (stream.state == .closing) return err_stream_closing;
        return 0;
    }

    //
    // Checks that DATA may be sent on `stream`, nghttp2_session_predicate_data_send.
    //
    fn predicate_data_send(self: *Session, stream: ?*Stream) i32 {
        const result = self.predicate_for_stream_send(stream);
        if (result != 0) return result;
        const subject = stream.?;
        if (self.is_my_stream_id(subject.stream_id)) {
            if (subject.state == .closing) return err_stream_closing;
            if (subject.state == .reserved) return err_invalid_stream_state;
            return 0;
        }
        if (subject.state == .opened) return 0;
        if (subject.state == .closing) return err_stream_closing;
        return err_invalid_stream_state;
    }

    //
    // Returns how much DATA `stream` may send in one frame now: the smallest of a full
    // frame, both flow-control windows and the peer's SETTINGS_MAX_FRAME_SIZE,
    // nghttp2_session_next_data_read.
    //
    fn next_data_read(self: *Session, stream: *Stream) usize {
        var window: i64 = data_payload_length;
        window = @min(window, stream.remote_window_size);
        window = @min(window, self.remote_window_size);
        window = @min(window, self.remote_settings.max_frame_size);
        return if (window > 0) @intCast(window) else 0;
    }

    //
    // Asks select_padding how long `frame`'s payload should be with padding, within
    // `max_payloadlen`, session_call_select_padding.
    //
    fn call_select_padding(self: *Session, frame: *const Frame, max_payloadlen: usize) isize {
        const callback = self.callbacks.select_padding orelse return @intCast(frame.hd.length);
        if (frame.hd.length >= max_payloadlen) return @intCast(frame.hd.length);
        const max_paddedlen = @min(frame.hd.length + max_pad_length, max_payloadlen);
        const result = callback(self, frame, max_paddedlen, self.user_data);
        if (result < @as(isize, @intCast(frame.hd.length)) or result > @as(isize, @intCast(max_paddedlen))) {
            return err_callback_failure;
        }
        return result;
    }

    // -----------------------------------------------------------------------------
    // Serializing frames.
    // -----------------------------------------------------------------------------

    //
    // Appends one frame of `hd` with `payload` to the frame buffer as its own chunk.
    //
    fn framebuf_add_frame(self: *Session, hd: FrameHd, payload: []const u8) i32 {
        const allocator = self.allocator;
        const start = self.framebuf.items.len;
        var header: [frame_header_length]u8 = undefined;
        pack_frame_hd(&header, hd);
        self.framebuf.appendSlice(allocator, &header) catch return err_nomem;
        self.framebuf.appendSlice(allocator, payload) catch return err_nomem;
        self.framebuf_chunks.append(allocator, .{ start, self.framebuf.items.len }) catch return err_nomem;
        return 0;
    }

    //
    // Encodes a HEADERS or PUSH_PROMISE item's header block, pads it as select_padding
    // asks, and splits it into the frame and CONTINUATION frames of at most 16384 payload
    // bytes each, nghttp2_frame_pack_headers or nghttp2_frame_pack_push_promise with
    // session_headers_add_pad.
    //
    fn pack_header_block(self: *Session, item: *OutboundItem) i32 {
        const allocator = self.allocator;
        var block: std.ArrayList(u8) = .empty;
        defer block.deinit(allocator);
        const nva = switch (item.aux) {
            .headers => |headers_aux| headers_aux.nva,
            .push_promise => |push| push.nva,
            else => unreachable,
        };
        if (item.aux == .push_promise) {
            var promised: [4]u8 = undefined;
            std.mem.writeInt(u32, &promised, @intCast(item.aux.push_promise.promised_stream_id), .big);
            block.appendSlice(allocator, &promised) catch return err_nomem;
        }
        const result = self.hd_deflater.deflate(&block, nva);
        if (result != 0) return result;
        item.hd.length = block.items.len;
        switch (item.aux) {
            .headers => |*headers_aux| headers_aux.padlen = 0,
            .push_promise => |*push| push.padlen = 0,
            else => unreachable,
        }

        const max_payloadlen = @min(max_payload_length, item.hd.length + max_pad_length);
        const frame = item_frame(item);
        const padded = self.call_select_padding(&frame, max_payloadlen);
        if (is_fatal(@intCast(padded))) return @intCast(padded);
        const padlen: usize = @as(usize, @intCast(padded)) - item.hd.length;

        const first_length = @min(block.items.len, max_payload_length);
        const continued = block.items.len > first_length;
        var first_hd = item.hd;
        first_hd.length = first_length;
        if (continued) first_hd.flags &= ~flag_end_headers;
        if (padlen > 0) {
            first_hd.length += padlen;
            first_hd.flags |= flag_padded;
            item.hd.length += padlen;
            item.hd.flags |= flag_padded;
            switch (item.aux) {
                .headers => |*headers_aux| headers_aux.padlen = padlen,
                .push_promise => |*push| push.padlen = padlen,
                else => unreachable,
            }
            const start = self.framebuf.items.len;
            var header: [frame_header_length]u8 = undefined;
            pack_frame_hd(&header, first_hd);
            self.framebuf.appendSlice(allocator, &header) catch return err_nomem;
            self.framebuf.append(allocator, @intCast(padlen - 1)) catch return err_nomem;
            self.framebuf.appendSlice(allocator, block.items[0..first_length]) catch return err_nomem;
            self.framebuf.appendNTimes(allocator, 0, padlen - 1) catch return err_nomem;
            self.framebuf_chunks.append(allocator, .{ start, self.framebuf.items.len }) catch return err_nomem;
        } else {
            const added = self.framebuf_add_frame(first_hd, block.items[0..first_length]);
            if (added != 0) return added;
        }
        var at = first_length;
        while (at < block.items.len) {
            const length = @min(block.items.len - at, max_payload_length);
            const last = at + length == block.items.len;
            const hd = FrameHd{
                .length = length,
                .stream_id = item.hd.stream_id,
                .type = frame_continuation,
                .flags = if (last) flag_end_headers else flag_none,
            };
            const added = self.framebuf_add_frame(hd, block.items[at..][0..length]);
            if (added != 0) return added;
            at += length;
        }
        return 0;
    }

    //
    // Reads the next DATA payload of `item` from its data provider into the frame
    // buffer, pads it and writes its header, nghttp2_session_pack_data. Returns
    // err_deferred, err_temporal_callback_failure or err_pause as the read callback
    // asked, or err_cancel for an empty frame that would not end the stream.
    //
    fn pack_data(self: *Session, datamax: usize, item: *OutboundItem, stream: *Stream) i32 {
        const allocator = self.allocator;
        const aux = &item.aux.data;
        const offset = frame_header_length + 1;
        assert(self.framebuf.items.len == 0);
        self.framebuf.resize(allocator, offset + datamax + max_pad_length) catch return err_nomem;
        var data_flags: u32 = data_flag_none;
        const payload_result = aux.provider.read_callback(self, item.hd.stream_id, self.framebuf.items[offset..][0..datamax], &data_flags, aux.provider.source, self.user_data);
        if (payload_result == err_deferred or payload_result == err_temporal_callback_failure or payload_result == err_pause) {
            self.framebuf.clearRetainingCapacity();
            return @intCast(payload_result);
        }
        if (payload_result < 0 or @as(usize, @intCast(payload_result)) > datamax) return err_callback_failure;
        const payloadlen: usize = @intCast(payload_result);

        item.hd.flags = flag_none;
        if ((data_flags & data_flag_eof) != 0) {
            aux.eof = true;
            if ((aux.flags & flag_end_stream) != 0 and (data_flags & data_flag_no_end_stream) == 0) {
                item.hd.flags |= flag_end_stream;
            }
        }
        if ((data_flags & data_flag_no_copy) != 0) {
            if (self.callbacks.send_data == null) return err_callback_failure;
            aux.no_copy = true;
        }
        item.hd.length = payloadlen;
        aux.padlen = 0;
        const max_payloadlen = @min(datamax, item.hd.length + max_pad_length);
        const frame = item_frame(item);
        const padded = self.call_select_padding(&frame, max_payloadlen);
        if (is_fatal(@intCast(padded))) return @intCast(padded);
        aux.padlen = @as(usize, @intCast(padded)) - payloadlen;

        var start: usize = 1;
        if (aux.padlen > 0) {
            item.hd.length += aux.padlen;
            item.hd.flags |= flag_padded;
            start = 0;
        }
        pack_frame_hd(self.framebuf.items[start..][0..frame_header_length], item.hd);
        var end = offset + payloadlen;
        if (aux.no_copy) {
            end = start + frame_header_length;
        } else if (aux.padlen > 0) {
            self.framebuf.items[frame_header_length] = @intCast(aux.padlen - 1);
            @memset(self.framebuf.items[end..][0 .. aux.padlen - 1], 0);
            end += aux.padlen - 1;
        }
        self.framebuf.shrinkRetainingCapacity(end);
        self.framebuf_chunks.append(allocator, .{ start, end }) catch return err_nomem;

        self.reschedule_stream(stream);

        if (item.hd.length == 0 and (data_flags & data_flag_eof) != 0 and (data_flags & data_flag_no_end_stream) != 0) {
            return err_cancel;
        }
        return 0;
    }

    //
    // Checks that `item` may be sent now and serializes it into the frame buffer,
    // nghttp2's session_prep_frame. Returns 0, or a fatal or non-fatal error for a
    // frame that is not sent.
    //
    fn prep_frame(self: *Session, item: *OutboundItem) i32 {
        switch (item.aux) {
            .data => {
                const stream = self.get_stream(item.hd.stream_id);
                if (stream) |subject| assert(subject.item == item);
                var result = self.predicate_data_send(stream);
                if (result != 0) {
                    if (self.get_stream_raw(item.hd.stream_id)) |raw| self.detach_stream_item(raw);
                    return result;
                }
                const subject = stream.?;
                const next_readmax = self.next_data_read(subject);
                if (next_readmax == 0) {
                    assert(self.remote_window_size > 0);
                    self.defer_stream_item(subject, stream_flag_deferred_flow_control);
                    self.aob_item = null;
                    self.active_outbound_item_reset();
                    return err_deferred;
                }
                result = self.pack_data(next_readmax, item, subject);
                if (result == err_pause) return result;
                if (result == err_deferred) {
                    self.defer_stream_item(subject, stream_flag_deferred_user);
                    self.aob_item = null;
                    self.active_outbound_item_reset();
                    return err_deferred;
                }
                if (result == err_temporal_callback_failure) {
                    self.detach_stream_item(subject);
                    const added = self.add_rst_stream(item.hd.stream_id, internal_error);
                    if (is_fatal(added)) return added;
                    return err_temporal_callback_failure;
                }
                if (result != 0) {
                    self.detach_stream_item(subject);
                    return result;
                }
                return 0;
            },
            .headers => |*headers_aux| {
                if (headers_aux.cat == .request) {
                    const stream = self.open_stream(item.hd.stream_id, stream_flag_none, .initial, headers_aux.stream_user_data) orelse return err_nomem;
                    const result = self.predicate_request_headers_send(item);
                    if (result != 0) return result;
                    if (self.enforce_http_messaging()) http_record_request_method(stream, headers_aux.nva);
                } else {
                    const stream = self.get_stream(item.hd.stream_id);
                    var result: i32 = 0;
                    if (stream != null and stream.?.state == .reserved) {
                        result = self.predicate_push_response_headers_send(stream);
                        if (result == 0) {
                            headers_aux.cat = .push_response;
                            if (headers_aux.stream_user_data) |user_data| stream.?.stream_user_data = user_data;
                        }
                    } else if (self.predicate_response_headers_send(stream) == 0) {
                        headers_aux.cat = .response;
                        result = 0;
                    } else {
                        headers_aux.cat = .headers;
                        result = self.predicate_headers_send(stream);
                    }
                    if (result != 0) return result;
                }
                const estimated = deflate_bound(headers_aux.nva) + priority_spec_length;
                if (estimated > self.max_send_header_block_length) return err_frame_size_error;
                const result = self.pack_header_block(item);
                if (result != 0) return result;
                if (headers_aux.cat == .request) {
                    assert(self.last_sent_stream_id < item.hd.stream_id);
                    self.last_sent_stream_id = item.hd.stream_id;
                }
                return 0;
            },
            .rst_stream => |rst| {
                if (self.is_closing()) return err_session_closing;
                if (!rst.continue_without_stream and self.get_stream(item.hd.stream_id) == null) return err_stream_closed;
                var payload: [4]u8 = undefined;
                std.mem.writeInt(u32, &payload, rst.error_code, .big);
                return self.framebuf_add_frame(item.hd, &payload);
            },
            .settings => |iv| {
                if ((item.hd.flags & flag_ack) != 0) {
                    assert(self.obq_flood_counter > 0);
                    self.obq_flood_counter -= 1;
                    if (self.is_closing()) return err_session_closing;
                }
                const payload = self.allocator.alloc(u8, iv.len * settings_entry_length) catch return err_nomem;
                defer self.allocator.free(payload);
                _ = pack_settings_entries(payload, iv);
                return self.framebuf_add_frame(item.hd, payload);
            },
            .push_promise => |push| {
                const stream = self.get_stream(item.hd.stream_id);
                var result = self.predicate_push_promise_send(stream);
                if (result != 0) return result;
                const estimated = deflate_bound(push.nva);
                if (estimated > self.max_send_header_block_length) return err_frame_size_error;
                result = self.pack_header_block(item);
                if (result != 0) return result;
                assert(self.last_sent_stream_id + 2 <= push.promised_stream_id);
                self.last_sent_stream_id = push.promised_stream_id;
                return 0;
            },
            .ping => |opaque_data| {
                if ((item.hd.flags & flag_ack) != 0) {
                    assert(self.obq_flood_counter > 0);
                    self.obq_flood_counter -= 1;
                }
                if ((self.goaway_flags & goaway_term_on_send) != 0) return err_session_closing;
                return self.framebuf_add_frame(item.hd, &opaque_data);
            },
            .goaway => |goaway_aux| {
                var payload: std.ArrayList(u8) = .empty;
                defer payload.deinit(self.allocator);
                var fixed: [8]u8 = undefined;
                std.mem.writeInt(u32, fixed[0..4], @intCast(goaway_aux.last_stream_id), .big);
                std.mem.writeInt(u32, fixed[4..8], goaway_aux.error_code, .big);
                payload.appendSlice(self.allocator, &fixed) catch return err_nomem;
                payload.appendSlice(self.allocator, goaway_aux.opaque_data) catch return err_nomem;
                const result = self.framebuf_add_frame(item.hd, payload.items);
                if (result != 0) return result;
                self.local_last_stream_id = goaway_aux.last_stream_id;
                return 0;
            },
            .window_update => |increment| {
                const result = self.predicate_window_update_send(item.hd.stream_id);
                if (result != 0) return result;
                var payload: [4]u8 = undefined;
                std.mem.writeInt(u32, &payload, @intCast(increment), .big);
                return self.framebuf_add_frame(item.hd, &payload);
            },
            .altsvc => |altsvc_aux| {
                const result = self.predicate_altsvc_send(item.hd.stream_id);
                if (result != 0) return result;
                var payload: std.ArrayList(u8) = .empty;
                defer payload.deinit(self.allocator);
                var origin_length: [2]u8 = undefined;
                std.mem.writeInt(u16, &origin_length, @intCast(altsvc_aux.origin.len), .big);
                payload.appendSlice(self.allocator, &origin_length) catch return err_nomem;
                payload.appendSlice(self.allocator, altsvc_aux.origin) catch return err_nomem;
                payload.appendSlice(self.allocator, altsvc_aux.field_value) catch return err_nomem;
                return self.framebuf_add_frame(item.hd, payload.items);
            },
            .origin => |origin_aux| {
                if (self.is_closing()) return err_session_closing;
                var payload: std.ArrayList(u8) = .empty;
                defer payload.deinit(self.allocator);
                for (origin_aux.ov) |entry| {
                    var entry_length: [2]u8 = undefined;
                    std.mem.writeInt(u16, &entry_length, @intCast(entry.len), .big);
                    payload.appendSlice(self.allocator, &entry_length) catch return err_nomem;
                    payload.appendSlice(self.allocator, entry) catch return err_nomem;
                }
                return self.framebuf_add_frame(item.hd, payload.items);
            },
        }
    }

    // -----------------------------------------------------------------------------
    // Picking the next frame, nghttp2_session_get_next_ob_item and pop_next_ob_item.
    // -----------------------------------------------------------------------------

    //
    // Returns the next frame to send without taking it, nghttp2_session_get_next_ob_item.
    //
    fn get_next_ob_item(self: *Session) ?*OutboundItem {
        if (self.ob_urgent.head) |item| return item;
        if (self.ob_reg.head) |item| return item;
        if (!self.is_outgoing_concurrent_streams_max()) {
            if (self.ob_syn.head) |item| return item;
        }
        if (self.remote_window_size > 0) return self.sched_get_next_outbound_item();
        return null;
    }

    //
    // Takes the next frame to send off its queue, nghttp2_session_pop_next_ob_item. A
    // DATA item stays attached to its stream.
    //
    fn pop_next_ob_item(self: *Session) ?*OutboundItem {
        if (self.ob_urgent.head) |item| {
            self.ob_urgent.pop();
            item.queued = false;
            return item;
        }
        if (self.ob_reg.head) |item| {
            self.ob_reg.pop();
            item.queued = false;
            return item;
        }
        if (!self.is_outgoing_concurrent_streams_max()) {
            if (self.ob_syn.head) |item| {
                self.ob_syn.pop();
                item.queued = false;
                return item;
            }
        }
        if (self.remote_window_size > 0) return self.sched_get_next_outbound_item();
        return null;
    }

    // -----------------------------------------------------------------------------
    // After a frame is sent.
    // -----------------------------------------------------------------------------

    //
    // Runs what follows sending the active frame: on_frame_send, closing a stream on
    // END_STREAM or RST_STREAM, submitting the DATA of a HEADERS item, closing streams
    // after GOAWAY and refreshing flow control after WINDOW_UPDATE. It does not reset
    // the active item, session_after_frame_sent1.
    //
    fn after_frame_sent1(self: *Session) i32 {
        const item = self.aob_item.?;
        const frame = item_frame(item);
        if (item.aux == .data) {
            const stream = self.get_stream(item.hd.stream_id);
            if (stream != null and item.aux.data.eof) {
                const subject = stream.?;
                self.detach_stream_item(subject);
                if (self.callbacks.on_frame_send != null) {
                    const result = self.call_on_frame_send(&frame);
                    if (is_fatal(result)) return result;
                }
                if ((item.hd.flags & flag_end_stream) != 0) {
                    const live = self.get_stream(item.hd.stream_id) orelse return 0;
                    live.shutdown(shut_wr);
                    const result = self.close_stream_if_shut_rdwr(live);
                    if (is_fatal(result)) return result;
                }
                return 0;
            }
            if (self.callbacks.on_frame_send != null) {
                const result = self.call_on_frame_send(&frame);
                if (is_fatal(result)) return result;
            }
            return 0;
        }

        if (item.hd.type == frame_headers or item.hd.type == frame_push_promise) {
            if (self.framebuf_cur + 1 < self.framebuf_chunks.items.len) return 0;
        }
        var result = self.call_on_frame_send(&frame);
        if (is_fatal(result)) return result;
        switch (item.aux) {
            .headers => |headers_aux| {
                const stream = self.get_stream(item.hd.stream_id) orelse return 0;
                switch (headers_aux.cat) {
                    .request => {
                        stream.state = .opening;
                        if ((item.hd.flags & flag_end_stream) != 0) stream.shutdown(shut_wr);
                        result = self.close_stream_if_shut_rdwr(stream);
                        if (is_fatal(result)) return result;
                        if (headers_aux.provider) |provider| {
                            result = self.submit_data_shared(flag_end_stream, item.hd.stream_id, provider);
                            if (is_fatal(result)) return result;
                        }
                        return 0;
                    },
                    .push_response, .response, .headers => {
                        if (headers_aux.cat == .push_response) {
                            stream.flags &= ~stream_flag_push;
                            self.num_outgoing_streams += 1;
                        }
                        if (headers_aux.cat == .push_response or headers_aux.cat == .response) stream.state = .opened;
                        if ((item.hd.flags & flag_end_stream) != 0) stream.shutdown(shut_wr);
                        result = self.close_stream_if_shut_rdwr(stream);
                        if (is_fatal(result)) return result;
                        if (headers_aux.provider) |provider| {
                            result = self.submit_data_shared(flag_end_stream, item.hd.stream_id, provider);
                            if (is_fatal(result)) return result;
                        }
                        return 0;
                    },
                }
            },
            .rst_stream => |rst| {
                result = self.close_stream(item.hd.stream_id, rst.error_code);
                if (is_fatal(result)) return result;
                return 0;
            },
            .goaway => |goaway_aux| {
                if ((goaway_aux.aux_flags & goaway_aux_shutdown_notice) == 0) {
                    if ((goaway_aux.aux_flags & goaway_aux_term_on_send) != 0) self.goaway_flags |= goaway_term_sent;
                    self.goaway_flags |= goaway_sent;
                    result = self.close_stream_on_goaway(goaway_aux.last_stream_id, true);
                    if (is_fatal(result)) return result;
                }
                return 0;
            },
            .window_update => {
                if (item.hd.stream_id == 0) {
                    self.window_update_queued = false;
                    result = if ((self.opt_flags & optmask_no_auto_window_update) != 0)
                        self.update_connection_consumed_size(0)
                    else
                        self.update_recv_connection_window_size(0);
                    if (is_fatal(result)) return result;
                    return 0;
                }
                const stream = self.get_stream(item.hd.stream_id) orelse return 0;
                stream.window_update_queued = false;
                if ((stream.shut_flags & shut_rd) != 0) return 0;
                result = if ((self.opt_flags & optmask_no_auto_window_update) != 0)
                    self.update_stream_consumed_size(stream, 0)
                else
                    self.update_recv_stream_window_size(stream, 0, true);
                if (is_fatal(result)) return result;
                return 0;
            },
            else => return 0,
        }
    }

    //
    // Resets the active item once its frame is out, or moves to the next CONTINUATION
    // chunk, keeping a DATA item that has more to send attached to its stream,
    // session_after_frame_sent2.
    //
    fn after_frame_sent2(self: *Session) void {
        const item = self.aob_item.?;
        if (item.aux != .data) {
            if (item.hd.type == frame_headers or item.hd.type == frame_push_promise) {
                if (self.framebuf_cur + 1 < self.framebuf_chunks.items.len) {
                    self.framebuf_cur += 1;
                    self.framebuf_pos = self.framebuf_chunks.items[self.framebuf_cur][0];
                    return;
                }
            }
            self.active_outbound_item_reset();
            return;
        }
        if (item.aux.data.eof) {
            self.active_outbound_item_reset();
            return;
        }
        item.aux.data.no_copy = false;
        const stream = self.get_stream(item.hd.stream_id);
        if (self.predicate_data_send(stream) != 0) {
            if (stream) |subject| self.detach_stream_item(subject);
            self.active_outbound_item_reset();
            return;
        }
        self.aob_item = null;
        self.active_outbound_item_reset();
    }

    //
    // Calls send_data for a DATA frame whose read asked for no copy,
    // session_call_send_data.
    //
    fn call_send_data(self: *Session, item: *OutboundItem) i32 {
        const frame = item_frame(item);
        const chunk = self.framebuf_chunks.items[self.framebuf_cur];
        const length = item.hd.length - item.aux.data.padlen;
        const callback = self.callbacks.send_data.?;
        const result = callback(self, &frame, self.framebuf.items[chunk[0]..chunk[1]], length, item.aux.data.provider.source, self.user_data);
        return switch (result) {
            0, err_wouldblock, err_pause, err_temporal_callback_failure => result,
            else => err_callback_failure,
        };
    }

    //
    // Takes `datalen` bytes of DATA off both remote windows, session_update_remote_window.
    //
    fn update_remote_window(self: *Session, stream_id: i32, datalen: usize) void {
        self.remote_window_size -= @intCast(datalen);
        const stream = self.get_stream(stream_id) orelse return;
        stream.remote_window_size -= @intCast(datalen);
    }

    //
    // Produces the next bytes to send into `out.*` and returns their length, 0 when there
    // is nothing to send, or a fatal error, nghttp2_session_mem_send_internal with the
    // fast callback path mem_send uses.
    //
    fn mem_send_internal(self: *Session, out: *[]const u8, fast_cb: bool) isize {
        while (true) {
            switch (self.aob_state) {
                .pop_item => {
                    const item = self.pop_next_ob_item() orelse return 0;
                    var result = self.prep_frame(item);
                    if (result == err_pause) return 0;
                    if (result == err_deferred) continue;
                    if (result < 0) {
                        var opened_stream_id: i32 = 0;
                        var error_code: u32 = internal_error;
                        var close_result: i32 = 0;
                        if (item.aux != .data and self.callbacks.on_frame_not_send != null and is_non_fatal(result)) {
                            if (item.hd.type != frame_window_update and
                                (item.hd.type != frame_rst_stream or result != err_stream_closed))
                            {
                                const frame = item_frame(item);
                                if (self.callbacks.on_frame_not_send.?(self, &frame, result, self.user_data) != 0) {
                                    self.free_item(item);
                                    return err_callback_failure;
                                }
                            }
                        }
                        switch (item.aux) {
                            .headers => |headers_aux| {
                                if (headers_aux.cat == .request) {
                                    opened_stream_id = item.hd.stream_id;
                                    error_code = if (headers_aux.canceled) headers_aux.error_code else refused_stream;
                                }
                            },
                            .push_promise => |push| opened_stream_id = push.promised_stream_id,
                            else => {},
                        }
                        if (opened_stream_id != 0) close_result = self.close_stream(opened_stream_id, error_code);
                        self.free_item(item);
                        self.aob_item = null;
                        self.active_outbound_item_reset();
                        if (is_fatal(close_result)) return close_result;
                        if (result == err_header_comp) result = self.terminate_session(internal_error);
                        if (is_fatal(result)) return result;
                        continue;
                    }

                    self.aob_item = item;
                    self.framebuf_cur = 0;
                    self.framebuf_pos = self.framebuf_chunks.items[0][0];

                    if (item.aux != .data) {
                        const frame = item_frame(item);
                        result = self.call_before_frame_send(&frame);
                        if (is_fatal(result)) return result;
                        if (result == err_cancel) {
                            var opened_stream_id: i32 = 0;
                            var error_code: u32 = internal_error;
                            if (self.callbacks.on_frame_not_send) |callback| {
                                if (callback(self, &frame, result, self.user_data) != 0) return err_callback_failure;
                            }
                            switch (item.aux) {
                                .headers => |headers_aux| {
                                    if (headers_aux.cat == .request) {
                                        opened_stream_id = item.hd.stream_id;
                                        error_code = refused_stream;
                                    }
                                },
                                .push_promise => |push| opened_stream_id = push.promised_stream_id,
                                else => {},
                            }
                            if (opened_stream_id != 0) {
                                const close_result = self.close_stream(opened_stream_id, error_code);
                                if (is_fatal(close_result)) return close_result;
                            }
                            self.active_outbound_item_reset();
                            continue;
                        }
                    } else if (item.aux.data.no_copy) {
                        self.aob_state = .send_no_copy;
                        continue;
                    }
                    self.aob_state = .send_data;
                },
                .send_data => {
                    const chunk = self.framebuf_chunks.items[self.framebuf_cur];
                    if (self.framebuf_pos == chunk[1]) {
                        if (fast_cb) {
                            self.after_frame_sent2();
                        } else {
                            const result = self.after_frame_sent1();
                            if (result < 0) {
                                assert(is_fatal(result));
                                return result;
                            }
                            self.after_frame_sent2();
                        }
                        continue;
                    }
                    out.* = self.framebuf.items[self.framebuf_pos..chunk[1]];
                    const length = chunk[1] - self.framebuf_pos;
                    self.framebuf_pos = chunk[1];
                    return @intCast(length);
                },
                .send_no_copy => {
                    const item = self.aob_item.?;
                    const stream = self.get_stream(item.hd.stream_id) orelse {
                        self.active_outbound_item_reset();
                        continue;
                    };
                    var result = self.call_send_data(item);
                    if (is_fatal(result)) return result;
                    if (result == err_temporal_callback_failure) {
                        self.detach_stream_item(stream);
                        result = self.add_rst_stream(item.hd.stream_id, internal_error);
                        if (is_fatal(result)) return result;
                        self.active_outbound_item_reset();
                        continue;
                    }
                    if (result == err_wouldblock) return 0;
                    self.update_remote_window(item.hd.stream_id, item.hd.length);
                    const pause = result == err_pause;
                    result = self.after_frame_sent1();
                    if (result < 0) {
                        assert(is_fatal(result));
                        return result;
                    }
                    self.after_frame_sent2();
                    if (pause) return 0;
                },
                .send_client_magic => {
                    const chunk = self.framebuf_chunks.items[self.framebuf_cur];
                    if (self.framebuf_pos == chunk[1]) {
                        self.active_outbound_item_reset();
                        continue;
                    }
                    out.* = self.framebuf.items[self.framebuf_pos..chunk[1]];
                    const length = chunk[1] - self.framebuf_pos;
                    self.framebuf_pos = chunk[1];
                    return @intCast(length);
                },
            }
        }
    }

    //
    // Returns in `out.*` the next serialized bytes to send to the peer and their length:
    // one frame (or one chunk of a header block) per call, 0 when nothing is left to
    // send now, or a fatal error. The bytes stay valid until the next call. Callbacks
    // for the frame (on_frame_send, on_stream_close) run before it returns, as in
    // nghttp2_session_mem_send2.
    //
    pub fn mem_send(self: *Session, out: *[]const u8) isize {
        out.* = &.{};
        const length = self.mem_send_internal(out, true);
        if (length <= 0) return length;
        if (self.aob_item) |item| {
            if (item.aux == .data and @as(usize, @intCast(length)) == frame_header_length + item.hd.length) {
                self.update_remote_window(item.hd.stream_id, item.hd.length);
            }
            const result = self.after_frame_sent1();
            if (result < 0) {
                assert(is_fatal(result));
                return result;
            }
        }
        return length;
    }

    // -----------------------------------------------------------------------------
    // Receiving: error handling.
    // -----------------------------------------------------------------------------

    //
    // Queues an RST_STREAM for `stream_id` with the HTTP/2 code of `lib_error_code` and
    // calls on_invalid_frame_recv when `frame` is given, session_handle_invalid_stream2.
    //
    fn handle_invalid_stream2(self: *Session, stream_id: i32, frame: ?*const Frame, lib_error_code: i32) i32 {
        const result = self.add_rst_stream(stream_id, error_code_from_lib_error_code(lib_error_code));
        if (result != 0) return result;
        if (frame) |subject| {
            if (self.callbacks.on_invalid_frame_recv) |callback| {
                if (callback(self, subject, lib_error_code, self.user_data) != 0) return err_callback_failure;
            }
        }
        return 0;
    }

    //
    // handle_invalid_stream2 for the frame's own stream, session_handle_invalid_stream.
    //
    fn handle_invalid_stream(self: *Session, frame: *const Frame, lib_error_code: i32) i32 {
        return self.handle_invalid_stream2(frame.hd.stream_id, frame, lib_error_code);
    }

    //
    // handle_invalid_stream for a header block, which is then ignored,
    // session_inflate_handle_invalid_stream.
    //
    fn inflate_handle_invalid_stream(self: *Session, frame: *const Frame, lib_error_code: i32) i32 {
        const result = self.handle_invalid_stream(frame, lib_error_code);
        if (is_fatal(result)) return result;
        return err_ign_header_block;
    }

    //
    // Calls on_invalid_frame_recv and ends the session with a GOAWAY of the HTTP/2 code
    // of `lib_error_code`, session_handle_invalid_connection.
    //
    fn handle_invalid_connection(self: *Session, frame: *const Frame, lib_error_code: i32, reason: ?[]const u8) i32 {
        if (self.callbacks.on_invalid_frame_recv) |callback| {
            if (callback(self, frame, lib_error_code, self.user_data) != 0) return err_callback_failure;
        }
        return self.terminate_session_internal(self.last_proc_stream_id, error_code_from_lib_error_code(lib_error_code), reason);
    }

    //
    // handle_invalid_connection for a header block, which is then ignored,
    // session_inflate_handle_invalid_connection.
    //
    fn inflate_handle_invalid_connection(self: *Session, frame: *const Frame, lib_error_code: i32, reason: []const u8) i32 {
        const result = self.handle_invalid_connection(frame, lib_error_code, reason);
        if (is_fatal(result)) return result;
        return err_ign_header_block;
    }

    //
    // Counts a glitch (a frame that is suspicious but allowed) and ends the session
    // with ENHANCE_YOUR_CALM when too many come too fast, session_update_glitch_ratelim.
    //
    fn update_glitch_ratelim(self: *Session) i32 {
        if ((self.goaway_flags & goaway_term_on_send) != 0) return 0;
        self.glitch_ratelim.update(self.now_seconds());
        if (self.glitch_ratelim.drain(1)) return 0;
        return self.terminate_session(enhance_your_calm);
    }

    // -----------------------------------------------------------------------------
    // Receiving header blocks.
    // -----------------------------------------------------------------------------

    //
    // Decodes the header block chunk `in` of `frame`, setting `readlen.*` to the bytes
    // decoded and, when `call_header_cb` is set, checking each field against HTTP
    // messaging and calling on_header or on_invalid_header, nghttp2's
    // inflate_header_block. Returns 0, err_pause, err_temporal_callback_failure,
    // err_header_comp (the session is then being terminated) or a fatal error.
    //
    fn inflate_header_block(self: *Session, frame: *const Frame, readlen: *usize, in_all: []const u8, final: bool, call_header_cb: bool) i32 {
        readlen.* = 0;
        var in = in_all;
        const stream = self.get_stream(frame.hd.stream_id);
        var subject_stream: ?*Stream = undefined;
        var trailer = false;
        if (frame.hd.type == frame_push_promise) {
            subject_stream = self.get_stream(frame.payload.push_promise.promised_stream_id);
        } else {
            subject_stream = stream;
            trailer = self.trailer_headers(stream, frame);
        }
        while (true) {
            var inflate_flags: u8 = 0;
            var nv: HdNv = undefined;
            const proclen = self.hd_inflater.inflate(&nv, &inflate_flags, in, final);
            if (is_fatal(@intCast(proclen))) return @intCast(proclen);
            if (proclen < 0) {
                if (self.iframe.state == .read_header_block) {
                    if (subject_stream) |subject| {
                        if (subject.state != .closing) {
                            const result = self.add_rst_stream(subject.stream_id, compression_error);
                            if (is_fatal(result)) return result;
                        }
                    }
                }
                const result = self.terminate_session(compression_error);
                if (is_fatal(result)) return result;
                return err_header_comp;
            }
            in = in[@intCast(proclen)..];
            readlen.* += @intCast(proclen);
            if (call_header_cb and (inflate_flags & hd_inflate_emit) != 0) {
                var result: i32 = 0;
                if (subject_stream) |subject| {
                    if (self.enforce_http_messaging()) {
                        result = self.http_on_header(subject, frame, &nv, trailer);
                        if (result == err_ign_http_header) {
                            var result2 = self.call_on_invalid_header(frame, &nv);
                            if (result2 == err_temporal_callback_failure) {
                                result = self.call_error_callback(err_http_header, "Invalid HTTP header field was received: frame type: {d}, stream: {d}, name: [{s}], value: [{s}]", .{ frame.hd.type, frame.hd.stream_id, nv.name, nv.value });
                                if (is_fatal(result)) return result;
                                result = self.handle_invalid_stream2(subject.stream_id, frame, err_http_header);
                                if (is_fatal(result)) return result;
                                return err_temporal_callback_failure;
                            } else {
                                if (result2 != 0) return result2;
                                result2 = self.call_error_callback(err_http_header, "Ignoring received invalid HTTP header field: frame type: {d}, stream: {d}, name: [{s}], value: [{s}]", .{ frame.hd.type, frame.hd.stream_id, nv.name, nv.value });
                                if (is_fatal(result2)) return result2;
                            }
                        }
                        if (result == err_http_header) {
                            result = self.call_error_callback(err_http_header, "Invalid HTTP header field was received: frame type: {d}, stream: {d}, name: [{s}], value: [{s}]", .{ frame.hd.type, frame.hd.stream_id, nv.name, nv.value });
                            if (is_fatal(result)) return result;
                            result = self.handle_invalid_stream2(subject.stream_id, frame, err_http_header);
                            if (is_fatal(result)) return result;
                            result = self.update_glitch_ratelim();
                            if (result != 0) return result;
                            if (self.iframe.state == .ign_all) return 0;
                            return err_temporal_callback_failure;
                        }
                    }
                    if (result == 0) {
                        result = self.call_on_header(frame, &nv);
                        if (result != 0) return result;
                    }
                }
            }
            if ((inflate_flags & hd_inflate_final) != 0) {
                self.hd_inflater.end_headers();
                break;
            }
            if ((inflate_flags & hd_inflate_emit) == 0 and in.len == 0) break;
        }
        return 0;
    }

    //
    // Handles END_STREAM on a completed HEADERS, and on a server applies the request's
    // RFC 9218 priority field, session_end_stream_headers_received.
    //
    fn end_stream_headers_received(self: *Session, frame: *const Frame, stream: *Stream) i32 {
        assert(frame.hd.type == frame_headers);
        if (self.server and self.enforce_http_messaging() and frame.payload.headers.cat == .request and
            (stream.flags & stream_flag_ignore_client_priorities) == 0 and
            (stream.http_flags & http_flag_priority) != 0)
        {
            const result = self.update_stream_priority(stream, stream.http_extpri);
            if (result != 0) {
                assert(is_fatal(result));
                return result;
            }
        }
        if ((frame.hd.flags & flag_end_stream) == 0) return 0;
        stream.shutdown(shut_rd);
        const result = self.close_stream_if_shut_rdwr(stream);
        if (is_fatal(result)) return result;
        return 0;
    }

    //
    // Finishes a received header block: checks the HTTP message it completes, resetting
    // the stream when it breaks the rules, then calls on_frame_recv,
    // session_after_header_block_received.
    //
    fn after_header_block_received(self: *Session) i32 {
        const frame = &self.iframe.frame;
        const stream = self.get_stream(frame.hd.stream_id) orelse return 0;
        if (stream.state == .closing) return 0;
        var result: i32 = 0;
        if (self.enforce_http_messaging()) {
            if (frame.hd.type == frame_push_promise) {
                if (self.get_stream(frame.payload.push_promise.promised_stream_id)) |subject| {
                    result = http_on_request_headers(subject, frame);
                }
            } else {
                assert(frame.hd.type == frame_headers);
                switch (frame.payload.headers.cat) {
                    .request => result = http_on_request_headers(stream, frame),
                    .response, .push_response => result = http_on_response_headers(stream),
                    .headers => {
                        if ((stream.http_flags & http_flag_expect_final_response) != 0) {
                            assert(!self.server);
                            result = http_on_response_headers(stream);
                        } else {
                            result = http_on_trailer_headers(stream, frame);
                        }
                    },
                }
                if (result == 0 and (frame.hd.flags & flag_end_stream) != 0) {
                    result = http_on_remote_end_stream(stream);
                }
            }
            if (result != 0) {
                const stream_id = if (frame.hd.type == frame_push_promise) frame.payload.push_promise.promised_stream_id else frame.hd.stream_id;
                result = self.handle_invalid_stream2(stream_id, frame, err_http_messaging);
                if (is_fatal(result)) return result;
                result = self.update_glitch_ratelim();
                if (result != 0) return result;
                if (self.iframe.state == .ign_all) return 0;
                if (frame.hd.type == frame_headers and (frame.hd.flags & flag_end_stream) != 0) {
                    stream.shutdown(shut_rd);
                }
                return 0;
            }
        }
        result = self.call_on_frame_received(frame);
        if (is_fatal(result)) return result;
        if (frame.hd.type != frame_headers) return 0;
        return self.end_stream_headers_received(frame, stream);
    }

    //
    // Handles a HEADERS that opens a stream: only a server accepts one, with a new odd
    // stream id within the concurrent stream limits,
    // nghttp2_session_on_request_headers_received.
    //
    fn on_request_headers_received(self: *Session, frame: *const Frame) i32 {
        if (frame.hd.stream_id == 0) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "request HEADERS: stream_id == 0");
        }
        if (!self.server) {
            if (self.detect_idle_stream(frame.hd.stream_id)) {
                return self.inflate_handle_invalid_connection(frame, err_proto, "request HEADERS: client received request");
            }
            return err_ign_header_block;
        }
        if (!self.is_new_peer_stream_id(frame.hd.stream_id)) {
            if (frame.hd.stream_id == 0 or self.is_my_stream_id(frame.hd.stream_id)) {
                return self.inflate_handle_invalid_connection(frame, err_proto, "request HEADERS: invalid stream_id");
            }
            if (self.get_stream_raw(frame.hd.stream_id)) |stream| {
                if ((stream.shut_flags & shut_rd) != 0) {
                    return self.inflate_handle_invalid_connection(frame, err_stream_closed, "HEADERS: stream closed");
                }
            }
            return err_ign_header_block;
        }
        self.last_recv_stream_id = frame.hd.stream_id;
        if (self.is_incoming_concurrent_streams_max()) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "request HEADERS: max concurrent streams exceeded");
        }
        if (!self.allow_incoming_new_stream()) return err_ign_header_block;
        if (frame.payload.headers.pri_spec.stream_id == frame.hd.stream_id) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "request HEADERS: depend on itself");
        }
        if (self.is_incoming_concurrent_streams_pending_max()) {
            return self.inflate_handle_invalid_stream(frame, err_refused_stream);
        }
        _ = self.open_stream(frame.hd.stream_id, stream_flag_none, .opening, null) orelse return err_nomem;
        self.last_proc_stream_id = self.last_recv_stream_id;
        return self.call_on_begin_headers(frame);
    }

    //
    // Handles the first response HEADERS on a stream this endpoint opened,
    // nghttp2_session_on_response_headers_received.
    //
    fn on_response_headers_received(self: *Session, frame: *const Frame, stream: *Stream) i32 {
        assert(stream.state == .opening and self.is_my_stream_id(frame.hd.stream_id));
        if (frame.hd.stream_id == 0) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "response HEADERS: stream_id == 0");
        }
        if ((stream.shut_flags & shut_rd) != 0) {
            return self.inflate_handle_invalid_connection(frame, err_stream_closed, "HEADERS: stream closed");
        }
        stream.state = .opened;
        return self.call_on_begin_headers(frame);
    }

    //
    // Handles the response HEADERS on a stream the server promised,
    // nghttp2_session_on_push_response_headers_received.
    //
    fn on_push_response_headers_received(self: *Session, frame: *const Frame, stream: *Stream) i32 {
        assert(stream.state == .reserved);
        if (frame.hd.stream_id == 0) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "push response HEADERS: stream_id == 0");
        }
        if (self.server) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "HEADERS: no HEADERS allowed from client in reserved state");
        }
        if (self.is_incoming_concurrent_streams_max()) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "push response HEADERS: max concurrent streams exceeded");
        }
        if (!self.allow_incoming_new_stream()) return err_ign_header_block;
        if (self.is_incoming_concurrent_streams_pending_max()) {
            return self.inflate_handle_invalid_stream(frame, err_refused_stream);
        }
        stream.promise_fulfilled();
        if (!self.is_my_stream_id(stream.stream_id)) self.num_incoming_reserved_streams -= 1;
        self.num_incoming_streams += 1;
        return self.call_on_begin_headers(frame);
    }

    //
    // Handles any other HEADERS (trailers, or a further response HEADERS),
    // nghttp2_session_on_headers_received.
    //
    fn on_headers_received(self: *Session, frame: *const Frame, stream: *Stream) i32 {
        if (frame.hd.stream_id == 0) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "HEADERS: stream_id == 0");
        }
        if ((stream.shut_flags & shut_rd) != 0) {
            return self.inflate_handle_invalid_connection(frame, err_stream_closed, "HEADERS: stream closed");
        }
        if ((stream.http_flags & http_flag_meth_connect) != 0 and (self.server or @divTrunc(stream.status_code, 100) == 2)) {
            const result = self.update_glitch_ratelim();
            if (result != 0) return result;
            if (self.iframe.state == .ign_all) return 0;
            return self.inflate_handle_invalid_stream(frame, err_proto);
        }
        if (self.is_my_stream_id(frame.hd.stream_id)) {
            if (stream.state == .opened) return self.call_on_begin_headers(frame);
            return err_ign_header_block;
        }
        if (stream.state != .closing) return self.call_on_begin_headers(frame);
        return err_ign_header_block;
    }

    //
    // Categorizes the received HEADERS and hands it to its handler,
    // session_process_headers_frame.
    //
    fn process_headers_frame(self: *Session) i32 {
        const iframe = &self.iframe;
        const frame = &iframe.frame;
        if ((frame.hd.flags & flag_priority) != 0) {
            frame.payload.headers.pri_spec = unpack_priority_spec(iframe.sbuf[0..priority_spec_length]);
        } else {
            frame.payload.headers.pri_spec = .{};
        }
        frame.payload.headers.nva = &.{};
        const stream = self.get_stream(frame.hd.stream_id) orelse {
            frame.payload.headers.cat = .request;
            return self.on_request_headers_received(frame);
        };
        if (stream.state == .reserved) {
            frame.payload.headers.cat = .push_response;
            return self.on_push_response_headers_received(frame, stream);
        }
        if (stream.state == .opening and self.is_my_stream_id(frame.hd.stream_id)) {
            frame.payload.headers.cat = .response;
            return self.on_response_headers_received(frame, stream);
        }
        frame.payload.headers.cat = .headers;
        return self.on_headers_received(frame, stream);
    }

    // -----------------------------------------------------------------------------
    // Receiving other frames.
    // -----------------------------------------------------------------------------

    //
    // Counts a received RST_STREAM on a server and queues a GOAWAY when the peer resets
    // streams too fast, session_update_stream_reset_ratelim.
    //
    fn update_stream_reset_ratelim(self: *Session) i32 {
        if (!self.server or (self.goaway_flags & goaway_submitted) != 0) return 0;
        self.stream_reset_ratelim.update(self.now_seconds());
        if (self.stream_reset_ratelim.drain(1)) return 0;
        return self.add_goaway(self.last_recv_stream_id, internal_error, "", goaway_aux_none);
    }

    //
    // Handles a received RST_STREAM: closes the stream, nghttp2_session_on_rst_stream_received.
    //
    fn on_rst_stream_received(self: *Session, frame: *const Frame) i32 {
        if (frame.hd.stream_id == 0) {
            return self.handle_invalid_connection(frame, err_proto, "RST_STREAM: stream_id == 0");
        }
        if (self.detect_idle_stream(frame.hd.stream_id)) {
            return self.handle_invalid_connection(frame, err_proto, "RST_STREAM: stream in idle");
        }
        if (self.get_stream(frame.hd.stream_id)) |stream| stream.shutdown(shut_rd);
        var result = self.call_on_frame_received(frame);
        if (result != 0) return result;
        result = self.close_stream(frame.hd.stream_id, frame.payload.rst_stream.error_code);
        if (is_fatal(result)) return result;
        return self.update_stream_reset_ratelim();
    }

    //
    // Applies the peer's new SETTINGS_INITIAL_WINDOW_SIZE to every stream's send window,
    // resuming DATA a window that turned positive allows,
    // session_update_remote_initial_window_size.
    //
    fn update_remote_initial_window_size(self: *Session, new_initial_window_size: i32) i32 {
        const old: i32 = @intCast(self.remote_settings.initial_window_size);
        var iterator = self.streams.valueIterator();
        while (iterator.next()) |stream_ptr| {
            const stream = stream_ptr.*;
            if (!update_initial_window_size(&stream.remote_window_size, new_initial_window_size, old)) return err_flow_control;
            if (stream.remote_window_size > 0 and stream.check_deferred_by_flow_control()) {
                const result = self.resume_deferred_stream_item(stream, stream_flag_deferred_flow_control);
                if (is_fatal(result)) return result;
            }
        }
        return 0;
    }

    //
    // Applies an acknowledged local SETTINGS_INITIAL_WINDOW_SIZE to every stream's
    // receive window, queueing WINDOW_UPDATEs it calls for,
    // session_update_local_initial_window_size.
    //
    fn update_local_initial_window_size(self: *Session, new_initial_window_size: i32, old_initial_window_size: i32) i32 {
        var iterator = self.streams.valueIterator();
        while (iterator.next()) |stream_ptr| {
            const stream = stream_ptr.*;
            if (!update_initial_window_size(&stream.local_window_size, new_initial_window_size, old_initial_window_size)) return err_flow_control;
            if (@as(i64, stream.local_window_size) - stream.recv_window_size > max_window_size) return err_flow_control;
            if (stream.window_update_queued) continue;
            if ((self.opt_flags & optmask_no_auto_window_update) != 0) {
                const result = self.update_stream_consumed_size(stream, 0);
                if (result != 0) return result;
                continue;
            }
            if (should_send_window_update(stream.local_window_size, stream.recv_window_size)) {
                const result = self.add_window_update(flag_none, stream.stream_id, stream.recv_window_size);
                if (result != 0) return result;
                stream.recv_window_size = 0;
            }
        }
        return 0;
    }

    //
    // Applies the local SETTINGS `iv` the peer acknowledged,
    // nghttp2_session_update_local_settings.
    //
    fn update_local_settings(self: *Session, iv: []const SettingsEntry) i32 {
        var new_initial_window_size: i32 = -1;
        var header_table_size: u32 = 0;
        var min_header_table_size: u32 = std.math.maxInt(u32);
        var header_table_size_seen = false;
        for (iv) |entry| {
            switch (entry.settings_id) {
                settings_header_table_size => {
                    header_table_size_seen = true;
                    header_table_size = entry.value;
                    min_header_table_size = @min(min_header_table_size, entry.value);
                },
                settings_initial_window_size => new_initial_window_size = @intCast(entry.value),
                else => {},
            }
        }
        if (header_table_size_seen) {
            if (min_header_table_size < header_table_size) {
                const result = self.hd_inflater.change_table_size(min_header_table_size);
                if (result != 0) return result;
            }
            const result = self.hd_inflater.change_table_size(header_table_size);
            if (result != 0) return result;
        }
        if (new_initial_window_size != -1) {
            const result = self.update_local_initial_window_size(new_initial_window_size, @intCast(self.local_settings.initial_window_size));
            if (result != 0) return result;
        }
        for (iv) |entry| {
            switch (entry.settings_id) {
                settings_header_table_size => self.local_settings.header_table_size = entry.value,
                settings_enable_push => self.local_settings.enable_push = entry.value,
                settings_max_concurrent_streams => self.local_settings.max_concurrent_streams = entry.value,
                settings_initial_window_size => self.local_settings.initial_window_size = entry.value,
                settings_max_frame_size => self.local_settings.max_frame_size = entry.value,
                settings_max_header_list_size => self.local_settings.max_header_list_size = entry.value,
                settings_enable_connect_protocol => self.local_settings.enable_connect_protocol = entry.value,
                settings_no_rfc7540_priorities => self.local_settings.no_rfc7540_priorities = entry.value,
                else => {},
            }
        }
        return 0;
    }

    //
    // Handles a received SETTINGS: an ACK applies the oldest SETTINGS in flight, any
    // other applies the peer's values and queues an ACK,
    // nghttp2_session_on_settings_received.
    //
    fn on_settings_received(self: *Session, frame: *const Frame, noack: bool) i32 {
        if (frame.hd.stream_id != 0) {
            return self.handle_invalid_connection(frame, err_proto, "SETTINGS: stream_id != 0");
        }
        const iv = frame.payload.settings.iv;
        if ((frame.hd.flags & flag_ack) != 0) {
            if (iv.len != 0) {
                return self.handle_invalid_connection(frame, err_frame_size_error, "SETTINGS: ACK and payload != 0");
            }
            if (self.inflight_settings.items.len == 0) {
                return self.handle_invalid_connection(frame, err_proto, "SETTINGS: unexpected ACK");
            }
            const inflight = self.inflight_settings.orderedRemove(0);
            const result = self.update_local_settings(inflight);
            self.allocator.free(inflight);
            if (result != 0) {
                if (is_fatal(result)) return result;
                return self.handle_invalid_connection(frame, result, null);
            }
            return self.call_on_frame_received(frame);
        }
        if (!self.remote_settings_received) {
            self.remote_settings.max_concurrent_streams = default_max_concurrent_streams;
            self.remote_settings_received = true;
        }
        for (iv) |entry| {
            switch (entry.settings_id) {
                settings_header_table_size => {
                    self.hd_deflater.change_table_size(entry.value);
                    self.remote_settings.header_table_size = entry.value;
                },
                settings_enable_push => {
                    if (entry.value != 0 and entry.value != 1) {
                        return self.handle_invalid_connection(frame, err_proto, "SETTINGS: invalid SETTINGS_ENBLE_PUSH");
                    }
                    if (!self.server and entry.value != 0) {
                        return self.handle_invalid_connection(frame, err_proto, "SETTINGS: server attempted to enable push");
                    }
                    self.remote_settings.enable_push = entry.value;
                },
                settings_max_concurrent_streams => self.remote_settings.max_concurrent_streams = entry.value,
                settings_initial_window_size => {
                    if (entry.value > @as(u32, @intCast(max_window_size))) {
                        return self.handle_invalid_connection(frame, err_flow_control, "SETTINGS: too large SETTINGS_INITIAL_WINDOW_SIZE");
                    }
                    const result = self.update_remote_initial_window_size(@intCast(entry.value));
                    if (is_fatal(result)) return result;
                    if (result != 0) return self.handle_invalid_connection(frame, err_flow_control, null);
                    self.remote_settings.initial_window_size = entry.value;
                },
                settings_max_frame_size => {
                    if (entry.value < max_frame_size_min or entry.value > max_frame_size_max) {
                        return self.handle_invalid_connection(frame, err_proto, "SETTINGS: invalid SETTINGS_MAX_FRAME_SIZE");
                    }
                    self.remote_settings.max_frame_size = entry.value;
                },
                settings_max_header_list_size => self.remote_settings.max_header_list_size = entry.value,
                settings_enable_connect_protocol => {
                    if (entry.value != 0 and entry.value != 1) {
                        return self.handle_invalid_connection(frame, err_proto, "SETTINGS: invalid SETTINGS_ENABLE_CONNECT_PROTOCOL");
                    }
                    if (!self.server and self.remote_settings.enable_connect_protocol != 0 and entry.value == 0) {
                        return self.handle_invalid_connection(frame, err_proto, "SETTINGS: server attempted to disable SETTINGS_ENABLE_CONNECT_PROTOCOL");
                    }
                    self.remote_settings.enable_connect_protocol = entry.value;
                },
                settings_no_rfc7540_priorities => {
                    if (entry.value != 0 and entry.value != 1) {
                        return self.handle_invalid_connection(frame, err_proto, "SETTINGS: invalid SETTINGS_NO_RFC7540_PRIORITIES");
                    }
                    if (self.remote_settings.no_rfc7540_priorities != std.math.maxInt(u32) and
                        self.remote_settings.no_rfc7540_priorities != entry.value)
                    {
                        return self.handle_invalid_connection(frame, err_proto, "SETTINGS: SETTINGS_NO_RFC7540_PRIORITIES cannot be changed");
                    }
                    self.remote_settings.no_rfc7540_priorities = entry.value;
                },
                else => {},
            }
        }
        if (self.remote_settings.no_rfc7540_priorities == std.math.maxInt(u32)) {
            self.remote_settings.no_rfc7540_priorities = 0;
        }
        if (!noack and !self.is_closing()) {
            const result = self.add_settings(flag_ack, &.{});
            if (result != 0) {
                if (is_fatal(result)) return result;
                return self.handle_invalid_connection(frame, err_internal, null);
            }
        }
        return self.call_on_frame_received(frame);
    }

    //
    // Finishes reading a SETTINGS frame: puts the smallest SETTINGS_HEADER_TABLE_SIZE
    // first so both changes reach the encoder, session_process_settings_frame.
    //
    fn process_settings_frame(self: *Session) i32 {
        const iframe = &self.iframe;
        if (iframe.max_niv != 0) {
            const min_header_size_entry = iframe.iv[iframe.max_niv - 1];
            if (min_header_size_entry.value < std.math.maxInt(u32)) {
                var index: usize = 0;
                while (index < iframe.niv) : (index += 1) {
                    if (iframe.iv[index].settings_id == settings_header_table_size) break;
                }
                assert(index < iframe.niv);
                if (min_header_size_entry.value != iframe.iv[index].value) {
                    iframe.iv[iframe.niv] = iframe.iv[index];
                    iframe.niv += 1;
                    iframe.iv[index] = min_header_size_entry;
                }
            }
        }
        iframe.frame.payload = .{ .settings = .{ .iv = iframe.iv[0..iframe.niv] } };
        return self.on_settings_received(&iframe.frame, false);
    }

    //
    // Stores one received SETTINGS entry, keeping the last value of each known
    // parameter and the smallest header table size, inbound_frame_set_settings_entry.
    //
    fn set_settings_entry(self: *Session) void {
        const iframe = &self.iframe;
        const entry = SettingsEntry{
            .settings_id = std.mem.readInt(u16, iframe.sbuf[0..2], .big),
            .value = std.mem.readInt(u32, iframe.sbuf[2..6], .big),
        };
        switch (entry.settings_id) {
            settings_header_table_size, settings_enable_push, settings_max_concurrent_streams, settings_initial_window_size, settings_max_frame_size, settings_max_header_list_size, settings_enable_connect_protocol, settings_no_rfc7540_priorities => {},
            else => {
                iframe.iv[iframe.niv] = entry;
                iframe.niv += 1;
                return;
            },
        }
        var index: usize = 0;
        while (index < iframe.niv) : (index += 1) {
            if (iframe.iv[index].settings_id == entry.settings_id) {
                iframe.iv[index] = entry;
                break;
            }
        }
        if (index == iframe.niv) {
            iframe.iv[iframe.niv] = entry;
            iframe.niv += 1;
        }
        if (entry.settings_id == settings_header_table_size) {
            const min_entry = &iframe.iv[iframe.max_niv - 1];
            if (entry.value < min_entry.value) min_entry.value = entry.value;
        }
    }

    //
    // Handles a received PUSH_PROMISE: only a client with push enabled accepts one,
    // reserving the promised stream, nghttp2_session_on_push_promise_received.
    //
    fn on_push_promise_received(self: *Session, frame: *const Frame) i32 {
        const promised_stream_id = frame.payload.push_promise.promised_stream_id;
        if (frame.hd.stream_id == 0) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "PUSH_PROMISE: stream_id == 0");
        }
        if (self.server or self.local_settings.enable_push == 0) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "PUSH_PROMISE: push disabled");
        }
        if (!self.is_my_stream_id(frame.hd.stream_id)) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "PUSH_PROMISE: invalid stream_id");
        }
        if (!self.allow_incoming_new_stream()) return err_ign_header_block;
        if (!self.is_new_peer_stream_id(promised_stream_id)) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "PUSH_PROMISE: invalid promised_stream_id");
        }
        if (self.detect_idle_stream(frame.hd.stream_id)) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "PUSH_PROMISE: stream in idle");
        }
        self.last_recv_stream_id = promised_stream_id;
        const stream = self.get_stream(frame.hd.stream_id);
        if (stream == null or stream.?.state == .closing or self.pending_enable_push == 0 or
            self.num_incoming_reserved_streams >= self.max_incoming_reserved_streams)
        {
            const result = self.handle_invalid_stream2(promised_stream_id, null, err_push_cancel);
            if (result != 0) return result;
            return err_ign_header_block;
        }
        const subject = stream.?;
        if ((subject.shut_flags & shut_rd) != 0) {
            return self.inflate_handle_invalid_connection(frame, err_stream_closed, "PUSH_PROMISE: stream closed");
        }
        if ((subject.http_flags & http_flag_meth_connect) != 0 and @divTrunc(subject.status_code, 100) == 2) {
            return self.inflate_handle_invalid_connection(frame, err_proto, "PUSH_PROMISE: not allowed in CONNECT stream");
        }
        _ = self.open_stream(promised_stream_id, stream_flag_none, .reserved, null) orelse return err_nomem;
        self.last_proc_stream_id = self.last_recv_stream_id;
        return self.call_on_begin_headers(frame);
    }

    //
    // Handles a received PING, queueing the ACK of a PING that is not one,
    // nghttp2_session_on_ping_received.
    //
    fn on_ping_received(self: *Session, frame: *const Frame) i32 {
        if (frame.hd.stream_id != 0) {
            return self.handle_invalid_connection(frame, err_proto, "PING: stream_id != 0");
        }
        if ((self.opt_flags & optmask_no_auto_ping_ack) == 0 and (frame.hd.flags & flag_ack) == 0 and !self.is_closing()) {
            const result = self.add_ping(flag_ack, &frame.payload.ping.opaque_data);
            if (result != 0) return result;
        }
        return self.call_on_frame_received(frame);
    }

    //
    // Handles a received GOAWAY: no new streams, and streams above its last stream id
    // close with REFUSED_STREAM, nghttp2_session_on_goaway_received.
    //
    fn on_goaway_received(self: *Session, frame: *const Frame) i32 {
        const last_stream_id = frame.payload.goaway.last_stream_id;
        if (frame.hd.stream_id != 0) {
            return self.handle_invalid_connection(frame, err_proto, "GOAWAY: stream_id != 0");
        }
        if ((last_stream_id > 0 and !self.is_my_stream_id(last_stream_id)) or self.remote_last_stream_id < last_stream_id) {
            return self.handle_invalid_connection(frame, err_proto, "GOAWAY: invalid last_stream_id");
        }
        self.goaway_flags |= goaway_recv;
        self.remote_last_stream_id = last_stream_id;
        const result = self.call_on_frame_received(frame);
        if (is_fatal(result)) return result;
        return self.close_stream_on_goaway(last_stream_id, false);
    }

    //
    // Handles a received connection-level WINDOW_UPDATE,
    // session_on_connection_window_update_received.
    //
    fn on_connection_window_update_received(self: *Session, frame: *const Frame) i32 {
        const increment = frame.payload.window_update.window_size_increment;
        if (increment == 0) {
            return self.handle_invalid_connection(frame, err_proto, "WINDOW_UPDATE: window_size_increment == 0");
        }
        if (max_window_size - increment < self.remote_window_size) {
            return self.handle_invalid_connection(frame, err_flow_control, null);
        }
        self.remote_window_size += increment;
        return self.call_on_frame_received(frame);
    }

    //
    // Handles a received stream-level WINDOW_UPDATE, resuming DATA it allows,
    // session_on_stream_window_update_received.
    //
    fn on_stream_window_update_received(self: *Session, frame: *const Frame) i32 {
        const increment = frame.payload.window_update.window_size_increment;
        if (self.detect_idle_stream(frame.hd.stream_id)) {
            return self.handle_invalid_connection(frame, err_proto, "WINDOW_UPDATE to idle stream");
        }
        const stream = self.get_stream(frame.hd.stream_id) orelse return 0;
        if (self.state_reserved_remote(stream)) {
            return self.handle_invalid_connection(frame, err_proto, "WINDOW_UPADATE to reserved stream");
        }
        if (increment == 0) {
            return self.handle_invalid_connection(frame, err_proto, "WINDOW_UPDATE: window_size_increment == 0");
        }
        if (max_window_size - increment < stream.remote_window_size) {
            return self.handle_invalid_connection(frame, err_flow_control, "WINDOW_UPDATE: window size overflow");
        }
        stream.remote_window_size += increment;
        if (stream.remote_window_size > 0 and stream.check_deferred_by_flow_control()) {
            const result = self.resume_deferred_stream_item(stream, stream_flag_deferred_flow_control);
            if (is_fatal(result)) return result;
        }
        return self.call_on_frame_received(frame);
    }

    //
    // Handles a received ALTSVC (client only), nghttp2_session_on_altsvc_received.
    //
    fn on_altsvc_received(self: *Session, frame: *const Frame) i32 {
        const received = frame.payload.altsvc;
        if (frame.hd.stream_id == 0) {
            if (received.origin.len == 0) return self.call_on_invalid_frame_recv(frame, err_proto);
        } else {
            if (received.origin.len > 0) return self.call_on_invalid_frame_recv(frame, err_proto);
            const stream = self.get_stream(frame.hd.stream_id) orelse return 0;
            if (stream.state == .closing) return 0;
        }
        if (received.field_value.len == 0) return self.call_on_invalid_frame_recv(frame, err_proto);
        return self.call_on_frame_received(frame);
    }

    //
    // Handles a received PRIORITY_UPDATE (server only), applying its RFC 9218 priority,
    // nghttp2_session_on_priority_update_received.
    //
    fn on_priority_update_received(self: *Session, frame: *const Frame, prioritized_stream_id: i32, field_value: []const u8) i32 {
        assert(self.server);
        if (frame.hd.stream_id != 0) {
            return self.handle_invalid_connection(frame, err_proto, "PRIORITY_UPDATE: stream_id == 0");
        }
        if (self.is_my_stream_id(prioritized_stream_id)) {
            if (self.detect_idle_stream(prioritized_stream_id)) {
                return self.handle_invalid_connection(frame, err_proto, "PRIORITY_UPDATE: prioritizing idle push is not allowed");
            }
            return self.call_on_frame_received(frame);
        }
        var stream = self.get_stream_raw(prioritized_stream_id);
        if (stream) |existing| {
            if ((existing.flags & stream_flag_ignore_client_priorities) != 0) return self.call_on_frame_received(frame);
        } else if (self.detect_idle_stream(prioritized_stream_id)) {
            if (self.num_idle_streams + self.num_incoming_streams >= self.local_settings.max_concurrent_streams) {
                return self.handle_invalid_connection(frame, err_proto, "PRIORITY_UPDATE: max concurrent streams exceeded");
            }
            if (self.num_idle_streams + self.num_incoming_streams >= self.pending_local_max_concurrent_stream) {
                return self.call_on_frame_received(frame);
            }
            stream = self.open_stream(prioritized_stream_id, flag_none, .idle, null) orelse return err_nomem;
        } else {
            return self.call_on_frame_received(frame);
        }
        var urgency: u8 = extpri_default_urgency;
        var inc = false;
        if (!http_parse_priority(&urgency, &inc, field_value)) return self.call_on_frame_received(frame);
        const result = self.update_stream_priority(stream.?, extpri_to_u8(urgency, inc));
        if (result != 0 and is_fatal(result)) return result;
        return self.call_on_frame_received(frame);
    }

    //
    // Handles the end of a received DATA frame: checks content-length at END_STREAM,
    // calls on_frame_recv and half-closes the stream, nghttp2_session_on_data_received.
    //
    fn on_data_received(self: *Session, frame: *const Frame) i32 {
        const stream = self.get_stream(frame.hd.stream_id) orelse return 0;
        if (stream.state == .closing) return 0;
        if (self.enforce_http_messaging() and (frame.hd.flags & flag_end_stream) != 0) {
            if (http_on_remote_end_stream(stream) != 0) {
                var result = self.handle_invalid_stream2(stream.stream_id, frame, err_http_messaging);
                if (is_fatal(result)) return result;
                result = self.update_glitch_ratelim();
                if (result != 0) return result;
                if (self.iframe.state == .ign_all) return 0;
                stream.shutdown(shut_rd);
                return 0;
            }
        }
        var result = self.call_on_frame_received(frame);
        if (is_fatal(result)) return result;
        if ((frame.hd.flags & flag_end_stream) != 0) {
            const live = self.get_stream(frame.hd.stream_id) orelse return 0;
            live.shutdown(shut_rd);
            result = self.close_stream_if_shut_rdwr(live);
            if (is_fatal(result)) return result;
        }
        return 0;
    }

    // -----------------------------------------------------------------------------
    // Receive flow control.
    // -----------------------------------------------------------------------------

    //
    // Counts `delta` received bytes against a stream's window, ending the session with
    // FLOW_CONTROL_ERROR when the peer overran it, and queues a WINDOW_UPDATE when half
    // the window is used, nghttp2_session_update_recv_stream_window_size.
    //
    fn update_recv_stream_window_size(self: *Session, stream: *Stream, delta: usize, send_window_update: bool) i32 {
        if (!adjust_recv_window_size(&stream.recv_window_size, delta, stream.local_window_size)) {
            return self.terminate_session(flow_control_error);
        }
        if (send_window_update and (self.opt_flags & optmask_no_auto_window_update) == 0 and
            !stream.window_update_queued and should_send_window_update(stream.local_window_size, stream.recv_window_size))
        {
            const result = self.add_window_update(flag_none, stream.stream_id, stream.recv_window_size);
            if (result != 0) return result;
            stream.recv_window_size = 0;
        }
        return 0;
    }

    //
    // Counts `delta` received bytes against the connection window, as
    // update_recv_stream_window_size does for a stream,
    // nghttp2_session_update_recv_connection_window_size.
    //
    fn update_recv_connection_window_size(self: *Session, delta: usize) i32 {
        if (!adjust_recv_window_size(&self.recv_window_size, delta, self.local_window_size)) {
            return self.terminate_session(flow_control_error);
        }
        if ((self.opt_flags & optmask_no_auto_window_update) == 0 and !self.window_update_queued and
            should_send_window_update(self.local_window_size, self.recv_window_size))
        {
            const result = self.add_window_update(flag_none, 0, self.recv_window_size);
            if (result != 0) return result;
            self.recv_window_size = 0;
        }
        return 0;
    }

    //
    // Counts `delta` bytes the application consumed and queues a WINDOW_UPDATE for them
    // once half the window is consumed, session_update_consumed_size.
    //
    fn update_consumed_size(self: *Session, consumed_size: *i32, recv_window_size: *i32, window_update_queued: bool, stream_id: i32, delta: usize, local_window_size: i32) i32 {
        if (delta > @as(usize, @intCast(max_window_size)) or
            @as(usize, @intCast(@max(0, consumed_size.*))) > @as(usize, @intCast(max_window_size)) - delta)
        {
            return self.terminate_session(flow_control_error);
        }
        consumed_size.* += @intCast(delta);
        if (!window_update_queued) {
            const recv_size = min_i32(consumed_size.*, recv_window_size.*);
            if (should_send_window_update(local_window_size, recv_size)) {
                const result = self.add_window_update(flag_none, stream_id, recv_size);
                if (result != 0) return result;
                recv_window_size.* -= recv_size;
                consumed_size.* -= recv_size;
            }
        }
        return 0;
    }

    //
    // update_consumed_size for a stream, session_update_stream_consumed_size.
    //
    fn update_stream_consumed_size(self: *Session, stream: *Stream, delta: usize) i32 {
        return self.update_consumed_size(&stream.consumed_size, &stream.recv_window_size, stream.window_update_queued, stream.stream_id, delta, stream.local_window_size);
    }

    //
    // update_consumed_size for the connection, session_update_connection_consumed_size.
    //
    fn update_connection_consumed_size(self: *Session, delta: usize) i32 {
        return self.update_consumed_size(&self.consumed_size, &self.recv_window_size, self.window_update_queued, 0, delta, self.local_window_size);
    }

    //
    // Checks whether a DATA frame may be received on its stream before reading it,
    // ending the session for a connection error, session_on_data_received_fail_fast.
    // Returns err_ign_payload when the payload is to be ignored.
    //
    fn on_data_received_fail_fast(self: *Session) i32 {
        const stream_id = self.iframe.frame.hd.stream_id;
        var failure_reason: []const u8 = undefined;
        var error_code: u32 = protocol_error;
        fail: {
            if (stream_id == 0) {
                failure_reason = "DATA: stream_id == 0";
                break :fail;
            }
            if (self.detect_idle_stream(stream_id)) {
                failure_reason = "DATA: stream in idle";
                error_code = protocol_error;
                break :fail;
            }
            const stream = self.get_stream(stream_id) orelse {
                if (self.get_stream_raw(stream_id)) |raw| {
                    if ((raw.shut_flags & shut_rd) != 0) {
                        failure_reason = "DATA: stream closed";
                        error_code = stream_closed;
                        break :fail;
                    }
                }
                return err_ign_payload;
            };
            if ((stream.shut_flags & shut_rd) != 0) {
                failure_reason = "DATA: stream in half-closed(remote)";
                error_code = stream_closed;
                break :fail;
            }
            if (self.is_my_stream_id(stream_id)) {
                if (stream.state == .closing) return err_ign_payload;
                if (stream.state != .opened) {
                    failure_reason = "DATA: stream not opened";
                    break :fail;
                }
                return 0;
            }
            if (stream.state == .reserved) {
                failure_reason = "DATA: stream in reserved";
                break :fail;
            }
            if (stream.state == .closing) return err_ign_payload;
            return 0;
        }
        const result = self.terminate_session_with_reason(error_code, failure_reason);
        if (is_fatal(result)) return result;
        return err_ign_payload;
    }

    //
    // Counts a DATA frame's whole length against the receive windows once its header is
    // read, session_update_recv_window_on_data_hd.
    //
    fn update_recv_window_on_data_hd(self: *Session) i32 {
        const hd = self.iframe.frame.hd;
        if (hd.length == 0) return 0;
        var result = self.update_recv_connection_window_size(hd.length);
        if (is_fatal(result)) return result;
        if (self.iframe.state == .ign_all) return 0;
        const stream = self.get_stream(hd.stream_id) orelse return 0;
        result = self.update_recv_stream_window_size(stream, hd.length, (hd.flags & flag_end_stream) == 0 and stream.state != .closing);
        if (is_fatal(result)) return result;
        return 0;
    }

    //
    // Returns the trailing padding of the frame being received, nghttp2_frame_trail_padlen:
    // the padding minus the Pad Length byte.
    //
    fn trail_padlen(self: *const Session) usize {
        const padlen = self.iframe.padlen;
        if (padlen == 0) return 0;
        return padlen - @intFromBool((self.iframe.frame.hd.flags & flag_padded) != 0);
    }

    //
    // Returns how much of `readlen` bytes read with `payloadleft` left after them is
    // data rather than padding, or -1 when all is padding started before them,
    // inbound_frame_effective_readlen.
    //
    fn effective_readlen(self: *const Session, payloadleft: usize, readlen: usize) isize {
        const trail = self.trail_padlen();
        if (trail > payloadleft) {
            const padlen = trail - payloadleft;
            if (readlen < padlen) return -1;
            return @intCast(readlen - padlen);
        }
        return @intCast(readlen);
    }

    //
    // Starts reading the Pad Length field when the frame is PADDED: returns 1, 0 when
    // it is not padded, or -1 when the frame is too short for it,
    // inbound_frame_handle_pad.
    //
    fn handle_pad(self: *Session) i32 {
        if ((self.iframe.frame.hd.flags & flag_padded) != 0) {
            if (self.iframe.frame.hd.length < 1) return -1;
            self.iframe.set_mark(1);
            return 1;
        }
        return 0;
    }

    //
    // Reads the Pad Length field into iframe.padlen (counting the field itself), or
    // returns -1 when the padding is longer than the payload left,
    // inbound_frame_compute_pad.
    //
    fn compute_pad(self: *Session) isize {
        const padlen: usize = @as(usize, self.iframe.sbuf[0]) + 1;
        if (padlen - 1 > self.iframe.payloadleft) return -1;
        self.iframe.padlen = padlen;
        return @intCast(padlen);
    }

    //
    // Ends the session with a frame size error, session_handle_frame_size_error.
    //
    fn handle_frame_size_error(self: *Session) i32 {
        return self.terminate_session(frame_size_error);
    }

    // -----------------------------------------------------------------------------
    // The inbound state machine, nghttp2_session_mem_recv2.
    // -----------------------------------------------------------------------------

    //
    // Reads the bytes `in` received from the peer, calling the callbacks for each frame
    // and queueing the frames that answer them. Returns the bytes processed, which is
    // all of `in` unless a callback paused reading (err_pause from on_header or
    // on_data_chunk_recv), or a fatal error such as err_bad_client_magic or err_flooded:
    // nghttp2_session_mem_recv2.
    //
    pub fn mem_recv(self: *Session, in: []const u8) isize {
        const nread = self.session_mem_recv(in);
        if (nread < 0 and is_fatal(@intCast(nread))) return nread;
        if (self.get_outbound_queue_size() > self.max_outbound_queue_size) return err_flooded;
        return nread;
    }

    //
    // The inbound state machine, nghttp2's session_mem_recv.
    //
    fn session_mem_recv(self: *Session, input: []const u8) isize {
        const iframe = &self.iframe;
        const inlen: isize = @intCast(input.len);
        const last = input.len;
        var pos: usize = 0;
        var busy = false;
        var rv: i32 = 0;

        if (!self.want_read()) return inlen;

        while (true) {
            state: {
                switch (iframe.state) {
                    .read_client_magic => {
                        const readlen = @min(last - pos, iframe.payloadleft);
                        const expected = client_magic[client_magic_len - iframe.payloadleft ..][0..readlen];
                        if (!std.mem.eql(u8, expected, input[pos..][0..readlen])) return err_bad_client_magic;
                        iframe.payloadleft -= readlen;
                        pos += readlen;
                        if (iframe.payloadleft == 0) {
                            self.inbound_frame_reset();
                            iframe.state = .read_first_settings;
                        }
                    },
                    .read_first_settings => {
                        pos += iframe.buf_read(input[pos..]);
                        if (iframe.mark_avail() != 0) return @intCast(pos);
                        if (iframe.sbuf[3] != frame_settings or (iframe.sbuf[4] & flag_ack) != 0) {
                            rv = self.call_error_callback(err_settings_expected, "Remote peer returned unexpected data while we expected SETTINGS frame.  Perhaps, peer does not support HTTP/2 properly.", .{});
                            if (is_fatal(rv)) return rv;
                            rv = self.terminate_session_with_reason(protocol_error, "SETTINGS expected");
                            if (is_fatal(rv)) return rv;
                            return inlen;
                        }
                        iframe.state = .read_head;
                        busy = true;
                    },
                    .read_head => {
                        var on_begin_frame_called = false;
                        pos += iframe.buf_read(input[pos..]);
                        if (iframe.mark_avail() != 0) return @intCast(pos);
                        iframe.frame.hd = unpack_frame_hd(iframe.sbuf[0..frame_header_length]);
                        iframe.payloadleft = iframe.frame.hd.length;
                        if (iframe.frame.hd.length > self.local_settings.max_frame_size) {
                            rv = self.terminate_session_with_reason(frame_size_error, "too large frame size");
                            if (is_fatal(rv)) return rv;
                            return inlen;
                        }
                        head: {
                            switch (iframe.frame.hd.type) {
                                frame_data => {
                                    iframe.frame.hd.flags &= flag_end_stream | flag_padded;
                                    iframe.frame.payload = .{ .data = .{ .padlen = 0 } };
                                    busy = true;
                                    rv = self.on_data_received_fail_fast();
                                    if (is_fatal(rv)) return rv;
                                    if (iframe.state == .ign_all) return inlen;
                                    if (rv == err_ign_payload) {
                                        rv = self.update_recv_window_on_data_hd();
                                        if (is_fatal(rv)) return rv;
                                        if (iframe.state == .ign_all) return inlen;
                                        iframe.state = .ign_data;
                                        break :head;
                                    }
                                    rv = self.update_recv_window_on_data_hd();
                                    if (is_fatal(rv)) return rv;
                                    if (iframe.state == .ign_all) return inlen;
                                    rv = self.handle_pad();
                                    if (rv < 0) {
                                        rv = self.terminate_session_with_reason(protocol_error, "DATA: insufficient padding space");
                                        if (is_fatal(rv)) return rv;
                                        return inlen;
                                    }
                                    if (rv == 1) {
                                        iframe.state = .read_pad_data;
                                        break :head;
                                    }
                                    if (iframe.payloadleft == 0 and (iframe.frame.hd.flags & flag_end_stream) == 0) {
                                        rv = self.update_glitch_ratelim();
                                        if (rv != 0) return rv;
                                        if (iframe.state == .ign_all) return inlen;
                                    }
                                    iframe.state = .read_data;
                                },
                                frame_headers => {
                                    iframe.frame.hd.flags &= flag_end_stream | flag_end_headers | flag_padded | flag_priority;
                                    iframe.frame.payload = .{ .headers = .{ .padlen = 0, .pri_spec = .{}, .nva = &.{}, .cat = .request } };
                                    rv = self.handle_pad();
                                    if (rv < 0) {
                                        rv = self.terminate_session_with_reason(protocol_error, "HEADERS: insufficient padding space");
                                        if (is_fatal(rv)) return rv;
                                        return inlen;
                                    }
                                    if (rv == 1) {
                                        iframe.state = .read_nbyte;
                                        break :head;
                                    }
                                    const pri_fieldlen = priority_len(iframe.frame.hd.flags);
                                    if (pri_fieldlen > 0) {
                                        if (iframe.payloadleft < pri_fieldlen) {
                                            busy = true;
                                            iframe.state = .frame_size_error;
                                            break :head;
                                        }
                                        iframe.state = .read_nbyte;
                                        iframe.set_mark(pri_fieldlen);
                                        break :head;
                                    }
                                    rv = self.call_on_begin_frame(&iframe.frame.hd);
                                    if (is_fatal(rv)) return rv;
                                    if (iframe.state == .ign_all) return inlen;
                                    on_begin_frame_called = true;
                                    rv = self.process_headers_frame();
                                    if (is_fatal(rv)) return rv;
                                    busy = true;
                                    if (iframe.state == .ign_all) return inlen;
                                    if (rv == err_temporal_callback_failure) {
                                        rv = self.handle_invalid_stream2(iframe.frame.hd.stream_id, null, err_internal);
                                        if (is_fatal(rv)) return rv;
                                        iframe.state = .ign_header_block;
                                        break :head;
                                    }
                                    if (rv == err_ign_header_block) {
                                        rv = self.update_glitch_ratelim();
                                        if (rv != 0) return rv;
                                        if (iframe.state == .ign_all) return inlen;
                                        iframe.state = .ign_header_block;
                                        break :head;
                                    }
                                    iframe.state = .read_header_block;
                                },
                                frame_priority => {
                                    iframe.frame.hd.flags = flag_none;
                                    iframe.frame.payload = .{ .priority = .{ .pri_spec = .{} } };
                                    if (iframe.payloadleft != priority_spec_length) {
                                        busy = true;
                                        iframe.state = .frame_size_error;
                                        break :head;
                                    }
                                    rv = self.update_glitch_ratelim();
                                    if (rv != 0) return rv;
                                    if (iframe.state == .ign_all) return inlen;
                                    iframe.state = .read_nbyte;
                                    iframe.set_mark(priority_spec_length);
                                },
                                frame_rst_stream, frame_window_update => {
                                    iframe.frame.hd.flags = flag_none;
                                    if (iframe.frame.hd.type == frame_rst_stream) {
                                        iframe.frame.payload = .{ .rst_stream = .{ .error_code = 0 } };
                                    } else {
                                        iframe.frame.payload = .{ .window_update = .{ .window_size_increment = 0 } };
                                    }
                                    if (iframe.payloadleft != 4) {
                                        busy = true;
                                        iframe.state = .frame_size_error;
                                        break :head;
                                    }
                                    iframe.state = .read_nbyte;
                                    iframe.set_mark(4);
                                },
                                frame_settings => {
                                    iframe.frame.hd.flags &= flag_ack;
                                    iframe.frame.payload = .{ .settings = .{ .iv = &.{} } };
                                    if ((iframe.frame.hd.length % settings_entry_length) != 0 or
                                        ((iframe.frame.hd.flags & flag_ack) != 0 and iframe.payloadleft > 0))
                                    {
                                        busy = true;
                                        iframe.state = .frame_size_error;
                                        break :head;
                                    }
                                    if (self.obq_flood_counter >= self.max_outbound_ack and (iframe.frame.hd.flags & flag_ack) == 0) {
                                        return err_flooded;
                                    }
                                    iframe.state = .read_settings;
                                    if (iframe.payloadleft != 0) {
                                        iframe.max_niv = iframe.frame.hd.length / settings_entry_length + 1;
                                        if (iframe.max_niv - 1 > self.max_settings) {
                                            rv = self.terminate_session_with_reason(enhance_your_calm, "SETTINGS: too many setting entries");
                                            if (is_fatal(rv)) return rv;
                                            return inlen;
                                        }
                                        iframe.iv = self.allocator.alloc(SettingsEntry, iframe.max_niv) catch return err_nomem;
                                        iframe.iv[iframe.max_niv - 1] = .{ .settings_id = settings_header_table_size, .value = std.math.maxInt(u32) };
                                        iframe.set_mark(settings_entry_length);
                                        break :head;
                                    }
                                    busy = true;
                                    iframe.set_mark(0);
                                },
                                frame_push_promise => {
                                    iframe.frame.hd.flags &= flag_end_headers | flag_padded;
                                    iframe.frame.payload = .{ .push_promise = .{ .padlen = 0, .nva = &.{}, .promised_stream_id = 0 } };
                                    rv = self.handle_pad();
                                    if (rv < 0) {
                                        rv = self.terminate_session_with_reason(protocol_error, "PUSH_PROMISE: insufficient padding space");
                                        if (is_fatal(rv)) return rv;
                                        return inlen;
                                    }
                                    if (rv == 1) {
                                        iframe.state = .read_nbyte;
                                        break :head;
                                    }
                                    if (iframe.payloadleft < 4) {
                                        busy = true;
                                        iframe.state = .frame_size_error;
                                        break :head;
                                    }
                                    iframe.state = .read_nbyte;
                                    iframe.set_mark(4);
                                },
                                frame_ping => {
                                    iframe.frame.hd.flags &= flag_ack;
                                    iframe.frame.payload = .{ .ping = .{ .opaque_data = [_]u8{0} ** 8 } };
                                    if (iframe.payloadleft != 8) {
                                        busy = true;
                                        iframe.state = .frame_size_error;
                                        break :head;
                                    }
                                    iframe.state = .read_nbyte;
                                    iframe.set_mark(8);
                                },
                                frame_goaway => {
                                    iframe.frame.hd.flags = flag_none;
                                    iframe.frame.payload = .{ .goaway = .{ .last_stream_id = 0, .error_code = 0, .opaque_data = &.{} } };
                                    if (iframe.payloadleft < 8) {
                                        busy = true;
                                        iframe.state = .frame_size_error;
                                        break :head;
                                    }
                                    iframe.state = .read_nbyte;
                                    iframe.set_mark(8);
                                },
                                frame_continuation => {
                                    rv = self.terminate_session_with_reason(protocol_error, "CONTINUATION: unexpected");
                                    if (is_fatal(rv)) return rv;
                                    return inlen;
                                },
                                frame_altsvc => {
                                    if ((self.builtin_recv_ext_types & typemask_altsvc) == 0) {
                                        rv = self.update_glitch_ratelim();
                                        if (rv != 0) return rv;
                                        if (iframe.state == .ign_all) return inlen;
                                        busy = true;
                                        iframe.state = .ign_payload;
                                        break :head;
                                    }
                                    iframe.frame.hd.flags = flag_none;
                                    iframe.frame.payload = .{ .altsvc = .{ .origin = &.{}, .field_value = &.{} } };
                                    if (self.server) {
                                        rv = self.update_glitch_ratelim();
                                        if (rv != 0) return rv;
                                        if (iframe.state == .ign_all) return inlen;
                                        busy = true;
                                        iframe.state = .ign_payload;
                                        break :head;
                                    }
                                    if (iframe.payloadleft < 2) {
                                        busy = true;
                                        iframe.state = .frame_size_error;
                                        break :head;
                                    }
                                    busy = true;
                                    iframe.state = .read_nbyte;
                                    iframe.set_mark(2);
                                },
                                frame_origin => {
                                    if ((self.builtin_recv_ext_types & typemask_origin) == 0) {
                                        rv = self.update_glitch_ratelim();
                                        if (rv != 0) return rv;
                                        if (iframe.state == .ign_all) return inlen;
                                        busy = true;
                                        iframe.state = .ign_payload;
                                        break :head;
                                    }
                                    iframe.frame.payload = .{ .origin = .{ .ov = &.{} } };
                                    if (self.server or iframe.frame.hd.stream_id != 0 or (iframe.frame.hd.flags & 0xf0) != 0) {
                                        rv = self.update_glitch_ratelim();
                                        if (rv != 0) return rv;
                                        if (iframe.state == .ign_all) return inlen;
                                        busy = true;
                                        iframe.state = .ign_payload;
                                        break :head;
                                    }
                                    iframe.frame.hd.flags = flag_none;
                                    if (iframe.payloadleft != 0) {
                                        iframe.lbuf.ensureTotalCapacity(self.allocator, iframe.payloadleft) catch return err_nomem;
                                    } else {
                                        busy = true;
                                    }
                                    iframe.state = .read_origin_payload;
                                },
                                frame_priority_update => {
                                    if ((self.builtin_recv_ext_types & typemask_priority_update) == 0) {
                                        rv = self.update_glitch_ratelim();
                                        if (rv != 0) return rv;
                                        if (iframe.state == .ign_all) return inlen;
                                        busy = true;
                                        iframe.state = .ign_payload;
                                        break :head;
                                    }
                                    iframe.frame.hd.flags = flag_none;
                                    iframe.frame.payload = .{ .other = {} };
                                    if (!self.server) {
                                        rv = self.terminate_session_with_reason(protocol_error, "PRIORITY_UPDATE is received from server");
                                        if (is_fatal(rv)) return rv;
                                        return inlen;
                                    }
                                    if (iframe.payloadleft < 4) {
                                        busy = true;
                                        iframe.state = .frame_size_error;
                                        break :head;
                                    }
                                    rv = self.update_glitch_ratelim();
                                    if (rv != 0) return rv;
                                    if (iframe.state == .ign_all) return inlen;
                                    if (iframe.payloadleft > iframe.sbuf.len) {
                                        busy = true;
                                        iframe.state = .ign_payload;
                                        break :head;
                                    }
                                    busy = true;
                                    iframe.state = .read_nbyte;
                                    iframe.set_mark(iframe.payloadleft);
                                },
                                else => {
                                    iframe.frame.payload = .{ .other = {} };
                                    rv = self.update_glitch_ratelim();
                                    if (rv != 0) return rv;
                                    if (iframe.state == .ign_all) return inlen;
                                    busy = true;
                                    iframe.state = .ign_payload;
                                },
                            }
                        }
                        if (!on_begin_frame_called) {
                            switch (iframe.state) {
                                .ign_header_block, .ign_payload, .frame_size_error, .ign_data, .ign_all => {},
                                else => {
                                    rv = self.call_on_begin_frame(&iframe.frame.hd);
                                    if (is_fatal(rv)) return rv;
                                    if (iframe.state == .ign_all) return inlen;
                                },
                            }
                        }
                    },
                    .read_nbyte => {
                        const readlen = iframe.buf_read(input[pos..]);
                        pos += readlen;
                        iframe.payloadleft -= readlen;
                        if (iframe.mark_avail() != 0) return @intCast(pos);
                        switch (iframe.frame.hd.type) {
                            frame_headers => {
                                if (iframe.padlen == 0 and (iframe.frame.hd.flags & flag_padded) != 0) {
                                    const pri_fieldlen = priority_len(iframe.frame.hd.flags);
                                    const padlen = self.compute_pad();
                                    if (padlen < 0 or @as(usize, @intCast(padlen)) + pri_fieldlen > 1 + iframe.payloadleft) {
                                        rv = self.terminate_session_with_reason(protocol_error, "HEADERS: invalid padding");
                                        if (is_fatal(rv)) return rv;
                                        return inlen;
                                    }
                                    iframe.frame.payload.headers.padlen = @intCast(padlen);
                                    if (pri_fieldlen > 0) {
                                        if (iframe.payloadleft < pri_fieldlen) {
                                            busy = true;
                                            iframe.state = .frame_size_error;
                                            break :state;
                                        }
                                        iframe.state = .read_nbyte;
                                        iframe.set_mark(pri_fieldlen);
                                        break :state;
                                    }
                                    iframe.set_mark(0);
                                }
                                rv = self.process_headers_frame();
                                if (is_fatal(rv)) return rv;
                                busy = true;
                                if (iframe.state == .ign_all) return inlen;
                                if (rv == err_temporal_callback_failure) {
                                    rv = self.handle_invalid_stream2(iframe.frame.hd.stream_id, null, err_internal);
                                    if (is_fatal(rv)) return rv;
                                    iframe.state = .ign_header_block;
                                    break :state;
                                }
                                if (rv == err_ign_header_block) {
                                    rv = self.update_glitch_ratelim();
                                    if (rv != 0) return rv;
                                    if (iframe.state == .ign_all) return inlen;
                                    iframe.state = .ign_header_block;
                                    break :state;
                                }
                                iframe.state = .read_header_block;
                            },
                            frame_priority => {
                                self.inbound_frame_reset();
                            },
                            frame_rst_stream => {
                                iframe.frame.payload = .{ .rst_stream = .{ .error_code = std.mem.readInt(u32, iframe.sbuf[0..4], .big) } };
                                rv = self.on_rst_stream_received(&iframe.frame);
                                if (is_fatal(rv)) return rv;
                                if (iframe.state == .ign_all) return inlen;
                                self.inbound_frame_reset();
                            },
                            frame_push_promise => {
                                if (iframe.padlen == 0 and (iframe.frame.hd.flags & flag_padded) != 0) {
                                    const padlen = self.compute_pad();
                                    if (padlen < 0 or @as(usize, @intCast(padlen)) + 4 > 1 + iframe.payloadleft) {
                                        rv = self.terminate_session_with_reason(protocol_error, "PUSH_PROMISE: invalid padding");
                                        if (is_fatal(rv)) return rv;
                                        return inlen;
                                    }
                                    iframe.frame.payload.push_promise.padlen = @intCast(padlen);
                                    if (iframe.payloadleft < 4) {
                                        busy = true;
                                        iframe.state = .frame_size_error;
                                        break :state;
                                    }
                                    iframe.state = .read_nbyte;
                                    iframe.set_mark(4);
                                    break :state;
                                }
                                iframe.frame.payload.push_promise.promised_stream_id = @intCast(std.mem.readInt(u32, iframe.sbuf[0..4], .big) & stream_id_mask);
                                iframe.frame.payload.push_promise.nva = &.{};
                                rv = self.on_push_promise_received(&iframe.frame);
                                if (is_fatal(rv)) return rv;
                                busy = true;
                                if (iframe.state == .ign_all) return inlen;
                                if (rv == err_temporal_callback_failure) {
                                    rv = self.handle_invalid_stream2(iframe.frame.payload.push_promise.promised_stream_id, null, err_internal);
                                    if (is_fatal(rv)) return rv;
                                    iframe.state = .ign_header_block;
                                    break :state;
                                }
                                if (rv == err_ign_header_block) {
                                    iframe.state = .ign_header_block;
                                    break :state;
                                }
                                iframe.state = .read_header_block;
                            },
                            frame_ping => {
                                iframe.frame.payload = .{ .ping = .{ .opaque_data = iframe.sbuf[0..8].* } };
                                rv = self.on_ping_received(&iframe.frame);
                                if (is_fatal(rv)) return rv;
                                if (iframe.state == .ign_all) return inlen;
                                self.inbound_frame_reset();
                            },
                            frame_goaway => {
                                const debuglen = iframe.frame.hd.length - 8;
                                if (debuglen > 0) {
                                    iframe.lbuf.ensureTotalCapacity(self.allocator, debuglen) catch return err_nomem;
                                }
                                busy = true;
                                iframe.state = .read_goaway_debug;
                            },
                            frame_window_update => {
                                iframe.frame.payload = .{ .window_update = .{ .window_size_increment = @intCast(std.mem.readInt(u32, iframe.sbuf[0..4], .big) & stream_id_mask) } };
                                rv = if (iframe.frame.hd.stream_id == 0)
                                    self.on_connection_window_update_received(&iframe.frame)
                                else
                                    self.on_stream_window_update_received(&iframe.frame);
                                if (is_fatal(rv)) return rv;
                                if (iframe.state == .ign_all) return inlen;
                                self.inbound_frame_reset();
                            },
                            frame_altsvc => {
                                const origin_len = std.mem.readInt(u16, iframe.sbuf[0..2], .big);
                                if (origin_len > iframe.payloadleft) {
                                    busy = true;
                                    iframe.state = .frame_size_error;
                                    break :state;
                                }
                                iframe.altsvc_origin_len = origin_len;
                                if (iframe.frame.hd.length > 2) {
                                    iframe.lbuf.ensureTotalCapacity(self.allocator, iframe.frame.hd.length - 2) catch return err_nomem;
                                }
                                busy = true;
                                iframe.state = .read_altsvc_payload;
                            },
                            frame_priority_update => {
                                const payload = iframe.sbuf[0..iframe.sbuf_last];
                                const prioritized_stream_id: i32 = @intCast(std.mem.readInt(u32, payload[0..4], .big) & stream_id_mask);
                                rv = self.on_priority_update_received(&iframe.frame, prioritized_stream_id, payload[4..]);
                                if (is_fatal(rv)) return rv;
                                if (iframe.state == .ign_all) return inlen;
                                self.inbound_frame_reset();
                            },
                            else => self.inbound_frame_reset(),
                        }
                    },
                    .read_header_block, .ign_header_block => {
                        const readlen = iframe.payload_readlen(input[pos..]);
                        var data_readlen = self.effective_readlen(iframe.payloadleft - readlen, readlen);
                        if (data_readlen == -1) data_readlen = 0;
                        const data_length: usize = @intCast(data_readlen);
                        const trail = self.trail_padlen();
                        const final = (iframe.frame.hd.flags & flag_end_headers) != 0 and iframe.payloadleft - data_length == trail;
                        if (data_length > 0 or final) {
                            var hd_proclen: usize = 0;
                            rv = self.inflate_header_block(&iframe.frame, &hd_proclen, input[pos..][0..data_length], final, iframe.state == .read_header_block);
                            if (is_fatal(rv)) return rv;
                            if (iframe.state == .ign_all) return inlen;
                            if (rv == err_pause) {
                                pos += hd_proclen;
                                iframe.payloadleft -= hd_proclen;
                                return @intCast(pos);
                            }
                            if (rv == err_temporal_callback_failure) {
                                pos += hd_proclen;
                                iframe.payloadleft -= hd_proclen;
                                const stream_id = if (iframe.frame.hd.type == frame_push_promise) iframe.frame.payload.push_promise.promised_stream_id else iframe.frame.hd.stream_id;
                                rv = self.handle_invalid_stream2(stream_id, null, err_internal);
                                if (is_fatal(rv)) return rv;
                                busy = true;
                                iframe.state = .ign_header_block;
                                break :state;
                            }
                            pos += readlen;
                            iframe.payloadleft -= readlen;
                            if (rv == err_header_comp) {
                                if (iframe.payloadleft == 0) {
                                    self.inbound_frame_reset();
                                } else {
                                    busy = true;
                                    iframe.state = .ign_payload;
                                }
                                break :state;
                            }
                        } else {
                            pos += readlen;
                            iframe.payloadleft -= readlen;
                        }
                        if (iframe.payloadleft != 0) break :state;
                        if ((iframe.frame.hd.flags & flag_end_headers) == 0) {
                            iframe.set_mark(frame_header_length);
                            iframe.padlen = 0;
                            iframe.state = if (iframe.state == .read_header_block) .expect_continuation else .ign_continuation;
                        } else {
                            if (iframe.state == .read_header_block) {
                                rv = self.after_header_block_received();
                                if (is_fatal(rv)) return rv;
                                if (iframe.state == .ign_all) return inlen;
                            }
                            self.inbound_frame_reset();
                            self.num_continuations = 0;
                        }
                    },
                    .ign_payload => {
                        const readlen = iframe.payload_readlen(input[pos..]);
                        iframe.payloadleft -= readlen;
                        pos += readlen;
                        if (iframe.payloadleft != 0) break :state;
                        switch (iframe.frame.hd.type) {
                            frame_headers, frame_push_promise, frame_continuation => self.hd_inflater.ctx.bad = true,
                            else => {},
                        }
                        self.inbound_frame_reset();
                    },
                    .frame_size_error => {
                        rv = self.handle_frame_size_error();
                        if (is_fatal(rv)) return rv;
                        assert(iframe.state == .ign_all);
                        return inlen;
                    },
                    .read_settings => {
                        const readlen = iframe.buf_read(input[pos..]);
                        iframe.payloadleft -= readlen;
                        pos += readlen;
                        if (iframe.mark_avail() != 0) break :state;
                        if (readlen > 0) self.set_settings_entry();
                        if (iframe.payloadleft != 0) {
                            iframe.set_mark(settings_entry_length);
                            break :state;
                        }
                        rv = self.process_settings_frame();
                        if (is_fatal(rv)) return rv;
                        if (iframe.state == .ign_all) return inlen;
                        self.inbound_frame_reset();
                    },
                    .read_goaway_debug => {
                        const readlen = iframe.payload_readlen(input[pos..]);
                        if (readlen > 0) {
                            iframe.lbuf.appendSlice(self.allocator, input[pos..][0..readlen]) catch return err_nomem;
                            iframe.payloadleft -= readlen;
                            pos += readlen;
                        }
                        if (iframe.payloadleft != 0) break :state;
                        iframe.frame.payload = .{ .goaway = .{
                            .last_stream_id = @intCast(std.mem.readInt(u32, iframe.sbuf[0..4], .big) & stream_id_mask),
                            .error_code = std.mem.readInt(u32, iframe.sbuf[4..8], .big),
                            .opaque_data = iframe.lbuf.items,
                        } };
                        rv = self.on_goaway_received(&iframe.frame);
                        if (is_fatal(rv)) return rv;
                        if (iframe.state == .ign_all) return inlen;
                        self.inbound_frame_reset();
                    },
                    .expect_continuation, .ign_continuation => {
                        pos += iframe.buf_read(input[pos..]);
                        if (iframe.mark_avail() != 0) return @intCast(pos);
                        const cont_hd = unpack_frame_hd(iframe.sbuf[0..frame_header_length]);
                        iframe.payloadleft = cont_hd.length;
                        if (cont_hd.type != frame_continuation or cont_hd.stream_id != iframe.frame.hd.stream_id) {
                            rv = self.terminate_session_with_reason(protocol_error, "unexpected non-CONTINUATION frame or stream_id is invalid");
                            if (is_fatal(rv)) return rv;
                            return inlen;
                        }
                        self.num_continuations += 1;
                        if (self.num_continuations > self.max_continuations) return err_too_many_continuations;
                        if (cont_hd.length > self.local_settings.max_frame_size) {
                            rv = self.terminate_session_with_reason(frame_size_error, "too large frame size");
                            if (is_fatal(rv)) return rv;
                            return inlen;
                        }
                        iframe.frame.hd.flags |= cont_hd.flags & flag_end_headers;
                        iframe.frame.hd.length += cont_hd.length;
                        busy = true;
                        if (iframe.state == .expect_continuation) {
                            iframe.state = .read_header_block;
                            rv = self.call_on_begin_frame(&cont_hd);
                            if (is_fatal(rv)) return rv;
                            if (iframe.state == .ign_all) return inlen;
                        } else {
                            iframe.state = .ign_header_block;
                        }
                    },
                    .read_pad_data => {
                        const readlen = iframe.buf_read(input[pos..]);
                        pos += readlen;
                        iframe.payloadleft -= readlen;
                        if (iframe.mark_avail() != 0) return @intCast(pos);
                        rv = self.consume(iframe.frame.hd.stream_id, readlen);
                        if (is_fatal(rv)) return rv;
                        if (iframe.state == .ign_all) return inlen;
                        busy = true;
                        const padlen = self.compute_pad();
                        if (padlen < 0) {
                            rv = self.terminate_session_with_reason(protocol_error, "DATA: invalid padding");
                            if (is_fatal(rv)) return rv;
                            return inlen;
                        }
                        iframe.frame.payload.data.padlen = @intCast(padlen);
                        if (iframe.payloadleft == 0 and (iframe.frame.hd.flags & flag_end_stream) == 0) {
                            rv = self.update_glitch_ratelim();
                            if (rv != 0) return rv;
                            if (iframe.state == .ign_all) return inlen;
                        }
                        iframe.state = .read_data;
                    },
                    .read_data => {
                        const stream = self.get_stream(iframe.frame.hd.stream_id) orelse {
                            busy = true;
                            iframe.state = .ign_data;
                            break :state;
                        };
                        const readlen = iframe.payload_readlen(input[pos..]);
                        iframe.payloadleft -= readlen;
                        pos += readlen;
                        if (readlen > 0) {
                            var data_readlen = self.effective_readlen(iframe.payloadleft, readlen);
                            if (data_readlen == -1) data_readlen = 0;
                            const data_length: usize = @intCast(data_readlen);
                            const padlen = readlen - data_length;
                            if (padlen > 0) {
                                rv = self.consume(iframe.frame.hd.stream_id, padlen);
                                if (is_fatal(rv)) return rv;
                                if (iframe.state == .ign_all) return inlen;
                            }
                            if (data_length > 0) {
                                if (self.enforce_http_messaging()) {
                                    if (http_on_data_chunk(stream, data_length) != 0) {
                                        if ((self.opt_flags & optmask_no_auto_window_update) != 0) {
                                            rv = self.update_connection_consumed_size(data_length);
                                            if (is_fatal(rv)) return rv;
                                            if (iframe.state == .ign_data) return inlen;
                                        }
                                        rv = self.handle_invalid_stream2(iframe.frame.hd.stream_id, &iframe.frame, err_proto);
                                        if (is_fatal(rv)) return rv;
                                        rv = self.update_glitch_ratelim();
                                        if (rv != 0) return rv;
                                        if (iframe.state == .ign_all) return inlen;
                                        busy = true;
                                        iframe.state = .ign_data;
                                        break :state;
                                    }
                                }
                                if (self.callbacks.on_data_chunk_recv) |callback| {
                                    const chunk = input[pos - readlen ..][0..data_length];
                                    rv = callback(self, iframe.frame.hd.flags, iframe.frame.hd.stream_id, chunk, self.user_data);
                                    if (is_fatal(rv)) return err_callback_failure;
                                    if (iframe.state == .ign_all) return inlen;
                                    if (rv == err_pause) return @intCast(pos);
                                }
                            }
                        }
                        if (iframe.payloadleft != 0) break :state;
                        rv = self.on_data_received(&iframe.frame);
                        if (is_fatal(rv)) return rv;
                        if (iframe.state == .ign_all) return inlen;
                        self.inbound_frame_reset();
                    },
                    .ign_data => {
                        const readlen = iframe.payload_readlen(input[pos..]);
                        iframe.payloadleft -= readlen;
                        pos += readlen;
                        if (readlen > 0 and (self.opt_flags & optmask_no_auto_window_update) != 0) {
                            rv = self.update_connection_consumed_size(readlen);
                            if (is_fatal(rv)) return rv;
                            if (iframe.state == .ign_all) return inlen;
                        }
                        if (iframe.payloadleft != 0) break :state;
                        self.inbound_frame_reset();
                    },
                    .ign_all => return inlen,
                    .read_extension_payload => {
                        const readlen = iframe.payload_readlen(input[pos..]);
                        iframe.payloadleft -= readlen;
                        pos += readlen;
                        if (iframe.payloadleft != 0) break :state;
                        self.inbound_frame_reset();
                    },
                    .read_altsvc_payload => {
                        const readlen = iframe.payload_readlen(input[pos..]);
                        if (readlen > 0) {
                            iframe.lbuf.appendSlice(self.allocator, input[pos..][0..readlen]) catch return err_nomem;
                            iframe.payloadleft -= readlen;
                            pos += readlen;
                        }
                        if (iframe.payloadleft != 0) break :state;
                        const payload = iframe.lbuf.items;
                        if (payload.len == 0) {
                            iframe.frame.payload = .{ .altsvc = .{ .origin = &.{}, .field_value = &.{} } };
                        } else {
                            const origin_len = @min(iframe.altsvc_origin_len, payload.len);
                            iframe.frame.payload = .{ .altsvc = .{ .origin = payload[0..origin_len], .field_value = payload[origin_len..] } };
                        }
                        rv = self.on_altsvc_received(&iframe.frame);
                        if (is_fatal(rv)) return rv;
                        if (iframe.state == .ign_all) return inlen;
                        self.inbound_frame_reset();
                    },
                    .read_origin_payload => {
                        const readlen = iframe.payload_readlen(input[pos..]);
                        if (readlen > 0) {
                            iframe.lbuf.appendSlice(self.allocator, input[pos..][0..readlen]) catch return err_nomem;
                            iframe.payloadleft -= readlen;
                            pos += readlen;
                        }
                        if (iframe.payloadleft != 0) break :state;
                        rv = self.process_origin_frame();
                        if (is_fatal(rv)) return rv;
                        if (iframe.state == .ign_all) return inlen;
                        self.inbound_frame_reset();
                    },
                }
            }
            if (!busy and pos == last) break;
            busy = false;
        }
        assert(pos == last);
        return @intCast(pos);
    }

    //
    // Parses a received ORIGIN payload and passes it on, ignoring one that does not
    // parse, session_process_origin_frame with nghttp2_frame_unpack_origin_payload.
    //
    fn process_origin_frame(self: *Session) i32 {
        const iframe = &self.iframe;
        const payload = iframe.lbuf.items;
        var at: usize = 0;
        while (at != payload.len) {
            if (payload.len - at < 2) {
                iframe.origin_list.clearRetainingCapacity();
                return 0;
            }
            const origin_len = std.mem.readInt(u16, payload[at..][0..2], .big);
            at += 2;
            if (origin_len == 0) continue;
            if (origin_len > payload.len - at) {
                iframe.origin_list.clearRetainingCapacity();
                return 0;
            }
            iframe.origin_list.append(self.allocator, payload[at..][0..origin_len]) catch return err_nomem;
            at += origin_len;
        }
        iframe.frame.payload = .{ .origin = .{ .ov = iframe.origin_list.items } };
        return self.call_on_frame_received(&iframe.frame);
    }

    // -----------------------------------------------------------------------------
    // State queries.
    // -----------------------------------------------------------------------------

    //
    // Returns the number of streams that are neither closed nor idle, including
    // reserved ones, session_get_num_active_streams.
    //
    fn get_num_active_streams(self: *const Session) usize {
        return self.streams.count() - self.num_closed_streams - self.num_idle_streams;
    }

    //
    // Returns whether the session still wants to read: until a terminating GOAWAY is
    // sent, and after any GOAWAY while streams remain, nghttp2_session_want_read.
    //
    pub fn want_read(self: *Session) bool {
        if ((self.goaway_flags & goaway_term_sent) != 0) return false;
        if (self.get_num_active_streams() > 0) return true;
        return (self.goaway_flags & (goaway_sent | goaway_recv)) == 0;
    }

    //
    // Returns whether the session has frames it can send now, nghttp2_session_want_write.
    //
    pub fn want_write(self: *Session) bool {
        if ((self.goaway_flags & goaway_term_sent) != 0) return false;
        return self.aob_item != null or self.ob_urgent.head != null or self.ob_reg.head != null or
            (!self.sched_empty() and self.remote_window_size > 0) or
            (self.ob_syn.head != null and !self.is_outgoing_concurrent_streams_max());
    }

    // -----------------------------------------------------------------------------
    // HTTP messaging, nghttp2_http.c.
    // -----------------------------------------------------------------------------

    //
    // Checks one received header field against HTTP messaging rules for `stream`,
    // nghttp2_http_on_header. Returns 0, err_http_header (reset the stream),
    // err_ign_http_header (drop the field and call on_invalid_header) or
    // err_remove_http_header (drop the field silently).
    //
    fn http_on_header(self: *Session, stream: *Stream, frame: *const Frame, nv: *const HdNv, trailer: bool) i32 {
        if (nv.name.len == 0) {
            stream.http_flags |= http_flag_pseudo_header_disallowed;
            return err_ign_http_header;
        }
        if (nv.name[0] == ':') {
            if (nv.token == -1 or trailer or (stream.http_flags & http_flag_pseudo_header_disallowed) != 0) {
                return err_http_header;
            }
        } else {
            stream.http_flags |= http_flag_pseudo_header_disallowed;
            switch (check_nonempty_header_name(nv.name)) {
                0 => return err_ign_http_header,
                2 => return err_http_header,
                else => {},
            }
        }
        assert(nv.name.len > 0);
        if (self.server or frame.hd.type == frame_push_promise) {
            return http_request_on_header(stream, nv, trailer, self.server and self.pending_enable_connect_protocol != 0);
        }
        return http_response_on_header(stream, nv);
    }

    // -----------------------------------------------------------------------------
    // The application API: submitting frames, nghttp2_submit.c.
    // -----------------------------------------------------------------------------

    //
    // Queues a HEADERS frame owning a copy of `nva`; a `stream_id` of -1 opens a new
    // stream and returns its id, nghttp2's submit_headers_shared_nva.
    //
    fn submit_headers_shared(self: *Session, flags: u8, stream_id_in: i32, nva: []const Nv, provider: ?DataProvider, stream_user_data: ?*anyopaque) i32 {
        var storage: []u8 = undefined;
        const nva_copy = nv_array_copy(self.allocator, nva, &storage) catch return err_nomem;
        const flags_copy = (flags & (flag_end_stream | flag_priority)) | flag_end_headers;
        var stream_id = stream_id_in;
        var cat: HeadersCategory = .headers;
        if (stream_id == -1) {
            if (self.next_stream_id > std.math.maxInt(i32)) {
                self.allocator.free(nva_copy);
                self.allocator.free(storage);
                return err_stream_id_not_available;
            }
            stream_id = @intCast(self.next_stream_id);
            self.next_stream_id += 2;
            cat = .request;
        }
        const item = self.create_item(.{
            .hd = .{ .length = 0, .stream_id = stream_id, .type = frame_headers, .flags = flags_copy },
            .aux = .{ .headers = .{
                .nva = nva_copy,
                .nva_storage = storage,
                .cat = cat,
                .provider = provider,
                .stream_user_data = stream_user_data,
            } },
        }) orelse {
            self.allocator.free(nva_copy);
            self.allocator.free(storage);
            return err_nomem;
        };
        const result = self.add_item(item);
        if (result != 0) {
            self.free_item(item);
            return result;
        }
        if (cat == .request) return stream_id;
        return 0;
    }

    //
    // Submits a request opening a new stream, with a body from `data_prd` or ending the
    // stream at once; returns the stream id. The priority is ignored, as nghttp2 1.71.0
    // does: nghttp2_submit_request2.
    //
    pub fn submit_request(self: *Session, pri_spec: ?*const PrioritySpec, nva: []const Nv, data_prd: ?*const DataProvider, stream_user_data: ?*anyopaque) i32 {
        _ = pri_spec;
        if (self.server) return err_proto;
        const flags: u8 = if (data_prd == null) flag_end_stream else flag_none;
        return self.submit_headers_shared(flags, -1, nva, if (data_prd) |provider| provider.* else null, stream_user_data);
    }

    //
    // Submits the response HEADERS on `stream_id`, with a body from `data_prd` or ending
    // the stream, nghttp2_submit_response2.
    //
    pub fn submit_response(self: *Session, stream_id: i32, nva: []const Nv, data_prd: ?*const DataProvider) i32 {
        if (stream_id <= 0) return err_invalid_argument;
        if (!self.server) return err_proto;
        const flags: u8 = if (data_prd == null) flag_end_stream else flag_none;
        return self.submit_headers_shared(flags, stream_id, nva, if (data_prd) |provider| provider.* else null, null);
    }

    //
    // Submits a HEADERS frame: a request when `stream_id` is -1, otherwise a response,
    // informational response or trailers as the stream's state decides; only
    // flag_end_stream of `flags` counts, nghttp2_submit_headers.
    //
    pub fn submit_headers(self: *Session, flags: u8, stream_id: i32, pri_spec: ?*const PrioritySpec, nva: []const Nv, stream_user_data: ?*anyopaque) i32 {
        _ = pri_spec;
        if (stream_id == -1) {
            if (self.server) return err_proto;
        } else if (stream_id <= 0) {
            return err_invalid_argument;
        }
        return self.submit_headers_shared(flags & flag_end_stream, stream_id, nva, null, stream_user_data);
    }

    //
    // Submits trailers, a HEADERS frame that ends the stream, nghttp2_submit_trailer.
    //
    pub fn submit_trailer(self: *Session, stream_id: i32, nva: []const Nv) i32 {
        if (stream_id <= 0) return err_invalid_argument;
        return self.submit_headers_shared(flag_end_stream, stream_id, nva, null, null);
    }

    //
    // Attaches a DATA item reading from `provider` to `stream_id`,
    // nghttp2_submit_data_shared.
    //
    fn submit_data_shared(self: *Session, flags: u8, stream_id: i32, provider: DataProvider) i32 {
        if (stream_id == 0) return err_invalid_argument;
        const item = self.create_item(.{
            .hd = .{ .length = 0, .stream_id = stream_id, .type = frame_data, .flags = flag_none },
            .aux = .{ .data = .{ .provider = provider, .flags = flags & flag_end_stream } },
        }) orelse return err_nomem;
        const result = self.add_item(item);
        if (result != 0) {
            self.free_item(item);
            return result;
        }
        return 0;
    }

    //
    // Submits DATA for `stream_id` read from `data_prd`, ending the stream at EOF when
    // `flags` has flag_end_stream, nghttp2_submit_data2.
    //
    pub fn submit_data(self: *Session, flags: u8, stream_id: i32, data_prd: *const DataProvider) i32 {
        return self.submit_data_shared(flags, stream_id, data_prd.*);
    }

    //
    // Submits a PUSH_PROMISE on `stream_id` reserving a new even stream, and returns the
    // promised stream id, nghttp2_submit_push_promise.
    //
    pub fn submit_push_promise(self: *Session, flags: u8, stream_id: i32, nva: []const Nv, promised_stream_user_data: ?*anyopaque) i32 {
        _ = flags;
        if (stream_id <= 0 or self.is_my_stream_id(stream_id)) return err_invalid_argument;
        if (!self.server) return err_proto;
        if (self.next_stream_id > std.math.maxInt(i32)) return err_stream_id_not_available;
        var storage: []u8 = undefined;
        const nva_copy = nv_array_copy(self.allocator, nva, &storage) catch return err_nomem;
        const promised_stream_id: i32 = @intCast(self.next_stream_id);
        self.next_stream_id += 2;
        const item = self.create_item(.{
            .hd = .{ .length = 0, .stream_id = stream_id, .type = frame_push_promise, .flags = flag_end_headers },
            .aux = .{ .push_promise = .{
                .nva = nva_copy,
                .nva_storage = storage,
                .promised_stream_id = promised_stream_id,
                .stream_user_data = promised_stream_user_data,
            } },
        }) orelse {
            self.allocator.free(nva_copy);
            self.allocator.free(storage);
            return err_nomem;
        };
        const result = self.add_item(item);
        if (result != 0) {
            self.free_item(item);
            return result;
        }
        return promised_stream_id;
    }

    //
    // Submits an RST_STREAM for `stream_id`, or cancels a request still queued,
    // nghttp2_submit_rst_stream.
    //
    pub fn submit_rst_stream(self: *Session, flags: u8, stream_id: i32, error_code: u32) i32 {
        _ = flags;
        if (stream_id == 0) return err_invalid_argument;
        return self.add_rst_stream_continue(stream_id, error_code, false);
    }

    //
    // Submits a PING with `opaque_data` (zeros when null); only flag_ack of `flags`
    // counts, nghttp2_submit_ping.
    //
    pub fn submit_ping(self: *Session, flags: u8, opaque_data: ?*const [8]u8) i32 {
        return self.add_ping(flags & flag_ack, opaque_data);
    }

    //
    // Submits a GOAWAY, unless the session is already terminating, nghttp2_submit_goaway.
    //
    pub fn submit_goaway(self: *Session, flags: u8, last_stream_id: i32, error_code: u32, opaque_data: []const u8) i32 {
        _ = flags;
        if ((self.goaway_flags & goaway_term_on_send) != 0) return 0;
        return self.add_goaway(last_stream_id, error_code, opaque_data, goaway_aux_none);
    }

    //
    // Submits a graceful shutdown notice: a GOAWAY with the largest stream id that
    // changes no state (server only), nghttp2_submit_shutdown_notice.
    //
    pub fn submit_shutdown_notice(self: *Session) i32 {
        if (!self.server) return err_invalid_state;
        if (self.goaway_flags != 0) return 0;
        return self.add_goaway(std.math.maxInt(i32), no_error, "", goaway_aux_shutdown_notice);
    }

    //
    // Submits a SETTINGS frame with `iv`, nghttp2_submit_settings.
    //
    pub fn submit_settings(self: *Session, flags: u8, iv: []const SettingsEntry) i32 {
        _ = flags;
        return self.add_settings(flag_none, iv);
    }

    //
    // Does nothing: nghttp2 1.71.0 no longer sends PRIORITY frames, nghttp2_submit_priority.
    //
    pub fn submit_priority(self: *Session, flags: u8, stream_id: i32, pri_spec: *const PrioritySpec) i32 {
        _ = self;
        _ = flags;
        _ = stream_id;
        _ = pri_spec;
        return 0;
    }

    //
    // Submits a WINDOW_UPDATE growing the local window of `stream_id` (0 for the
    // connection), or shrinks it for a negative increment, nghttp2_submit_window_update.
    //
    pub fn submit_window_update(self: *Session, flags: u8, stream_id: i32, window_size_increment_in: i32) i32 {
        _ = flags;
        var window_size_increment = window_size_increment_in;
        if (window_size_increment == 0) return 0;
        var stream: ?*Stream = null;
        if (stream_id == 0) {
            const result = adjust_local_window_size(&self.local_window_size, &self.recv_window_size, &self.recv_reduction, &window_size_increment);
            if (result != 0) return result;
        } else {
            stream = self.get_stream(stream_id) orelse return 0;
            const result = adjust_local_window_size(&stream.?.local_window_size, &stream.?.recv_window_size, &stream.?.recv_reduction, &window_size_increment);
            if (result != 0) return result;
        }
        if (window_size_increment > 0) {
            if (stream_id == 0) {
                self.consumed_size = @max(0, self.consumed_size - window_size_increment);
            } else {
                stream.?.consumed_size = @max(0, stream.?.consumed_size - window_size_increment);
            }
            return self.add_window_update(flag_none, stream_id, window_size_increment);
        }
        return 0;
    }

    //
    // Sets the local window of `stream_id` (0 for the connection) to `window_size`,
    // sending the WINDOW_UPDATE a larger window needs,
    // nghttp2_session_set_local_window_size.
    //
    pub fn set_local_window_size(self: *Session, flags: u8, stream_id: i32, window_size: i32) i32 {
        _ = flags;
        if (window_size < 0) return err_invalid_argument;
        if (stream_id == 0) {
            var window_size_increment = window_size - self.local_window_size;
            if (window_size_increment == 0) return 0;
            if (window_size_increment < 0) {
                return adjust_local_window_size(&self.local_window_size, &self.recv_window_size, &self.recv_reduction, &window_size_increment);
            }
            const result = increase_local_window_size(&self.local_window_size, &self.recv_window_size, &self.recv_reduction, &window_size_increment);
            if (result != 0) return result;
            if (window_size_increment > 0) return self.add_window_update(flag_none, stream_id, window_size_increment);
            return self.update_recv_connection_window_size(0);
        }
        const stream = self.get_stream(stream_id) orelse return 0;
        var window_size_increment = window_size - stream.local_window_size;
        if (window_size_increment == 0) return 0;
        if (window_size_increment < 0) {
            return adjust_local_window_size(&stream.local_window_size, &stream.recv_window_size, &stream.recv_reduction, &window_size_increment);
        }
        const result = increase_local_window_size(&stream.local_window_size, &stream.recv_window_size, &stream.recv_reduction, &window_size_increment);
        if (result != 0) return result;
        if (window_size_increment > 0) return self.add_window_update(flag_none, stream_id, window_size_increment);
        return self.update_recv_stream_window_size(stream, 0, true);
    }

    //
    // Submits an ALTSVC frame (server only): with an origin on stream 0, without one on
    // a stream, nghttp2_submit_altsvc.
    //
    pub fn submit_altsvc(self: *Session, flags: u8, stream_id: i32, origin_value: []const u8, field_value: []const u8) i32 {
        _ = flags;
        if (!self.server) return err_invalid_state;
        if (2 + origin_value.len + field_value.len > max_payload_length) return err_invalid_argument;
        if (stream_id == 0) {
            if (origin_value.len == 0) return err_invalid_argument;
        } else if (origin_value.len != 0) {
            return err_invalid_argument;
        }
        const origin_copy = self.allocator.dupe(u8, origin_value) catch return err_nomem;
        const field_value_copy = self.allocator.dupe(u8, field_value) catch {
            self.allocator.free(origin_copy);
            return err_nomem;
        };
        const item = self.create_item(.{
            .hd = .{ .length = 2 + origin_value.len + field_value.len, .stream_id = stream_id, .type = frame_altsvc, .flags = flag_none },
            .aux = .{ .altsvc = .{ .origin = origin_copy, .field_value = field_value_copy } },
        }) orelse {
            self.allocator.free(origin_copy);
            self.allocator.free(field_value_copy);
            return err_nomem;
        };
        const result = self.add_item(item);
        if (result != 0) {
            self.free_item(item);
            return result;
        }
        return 0;
    }

    //
    // Submits an ORIGIN frame listing `ov` (server only), nghttp2_submit_origin.
    //
    pub fn submit_origin(self: *Session, flags: u8, ov: []const []const u8) i32 {
        _ = flags;
        if (!self.server) return err_invalid_state;
        var total: usize = 0;
        for (ov) |entry| total += entry.len;
        if (ov.len != 0 and 2 * ov.len + total > max_payload_length) return err_invalid_argument;
        const storage = self.allocator.alloc(u8, total) catch return err_nomem;
        const entries = self.allocator.alloc([]const u8, ov.len) catch {
            self.allocator.free(storage);
            return err_nomem;
        };
        var at: usize = 0;
        for (ov, 0..) |entry, index| {
            @memcpy(storage[at..][0..entry.len], entry);
            entries[index] = storage[at..][0..entry.len];
            at += entry.len;
        }
        const item = self.create_item(.{
            .hd = .{ .length = 2 * ov.len + total, .stream_id = 0, .type = frame_origin, .flags = flag_none },
            .aux = .{ .origin = .{ .ov = entries, .storage = storage } },
        }) orelse {
            self.allocator.free(entries);
            self.allocator.free(storage);
            return err_nomem;
        };
        const result = self.add_item(item);
        if (result != 0) {
            self.free_item(item);
            return result;
        }
        return 0;
    }

    //
    // Sets the id the next request (or push) will use, which may only grow and must
    // keep the endpoint's parity, nghttp2_session_set_next_stream_id.
    //
    pub fn set_next_stream_id(self: *Session, next_stream_id: i32) i32 {
        if (next_stream_id <= 0 or self.next_stream_id > @as(u32, @intCast(next_stream_id))) return err_invalid_argument;
        if (self.server) {
            if (@mod(next_stream_id, 2) != 0) return err_invalid_argument;
        } else if (@mod(next_stream_id, 2) == 0) {
            return err_invalid_argument;
        }
        self.next_stream_id = @intCast(next_stream_id);
        return 0;
    }

    //
    // Resumes the DATA a read callback deferred with err_deferred,
    // nghttp2_session_resume_data.
    //
    pub fn resume_data(self: *Session, stream_id: i32) i32 {
        const stream = self.get_stream(stream_id) orelse return err_invalid_argument;
        if (!stream.check_deferred_item()) return err_invalid_argument;
        const result = self.resume_deferred_stream_item(stream, stream_flag_deferred_user);
        if (is_fatal(result)) return result;
        return 0;
    }

    //
    // Tells the session the application consumed `size` bytes of `stream_id`'s DATA, for
    // connection and stream WINDOW_UPDATEs when no_auto_window_update is set,
    // nghttp2_session_consume.
    //
    pub fn consume(self: *Session, stream_id: i32, size: usize) i32 {
        if (stream_id == 0) return err_invalid_argument;
        if ((self.opt_flags & optmask_no_auto_window_update) == 0) return err_invalid_state;
        var result = self.update_connection_consumed_size(size);
        if (is_fatal(result)) return result;
        const stream = self.get_stream(stream_id) orelse return 0;
        result = self.update_stream_consumed_size(stream, size);
        if (is_fatal(result)) return result;
        return 0;
    }

    //
    // consume for the connection window only, nghttp2_session_consume_connection.
    //
    pub fn consume_connection(self: *Session, size: usize) i32 {
        if ((self.opt_flags & optmask_no_auto_window_update) == 0) return err_invalid_state;
        const result = self.update_connection_consumed_size(size);
        if (is_fatal(result)) return result;
        return 0;
    }

    //
    // consume for one stream's window only, nghttp2_session_consume_stream.
    //
    pub fn consume_stream(self: *Session, stream_id: i32, size: usize) i32 {
        if (stream_id == 0) return err_invalid_argument;
        if ((self.opt_flags & optmask_no_auto_window_update) == 0) return err_invalid_state;
        const stream = self.get_stream(stream_id) orelse return 0;
        const result = self.update_stream_consumed_size(stream, size);
        if (is_fatal(result)) return result;
        return 0;
    }

    //
    // Does nothing: nghttp2 1.71.0 has no RFC 7540 priorities,
    // nghttp2_session_change_stream_priority.
    //
    pub fn change_stream_priority(self: *Session, stream_id: i32, pri_spec: *const PrioritySpec) i32 {
        _ = self;
        _ = stream_id;
        _ = pri_spec;
        return 0;
    }

    // -----------------------------------------------------------------------------
    // Getters.
    // -----------------------------------------------------------------------------

    //
    // Returns the user data of the open stream `stream_id`, or null,
    // nghttp2_session_get_stream_user_data.
    //
    pub fn get_stream_user_data(self: *Session, stream_id: i32) ?*anyopaque {
        const stream = self.get_stream(stream_id) orelse return null;
        return stream.stream_user_data;
    }

    //
    // Sets the user data of `stream_id`, also for a request still queued,
    // nghttp2_session_set_stream_user_data.
    //
    pub fn set_stream_user_data(self: *Session, stream_id: i32, stream_user_data: ?*anyopaque) i32 {
        if (self.get_stream(stream_id)) |stream| {
            stream.stream_user_data = stream_user_data;
            return 0;
        }
        if (self.server or !self.is_my_stream_id(stream_id)) return err_invalid_argument;
        const top = self.ob_syn.head orelse return err_invalid_argument;
        assert(top.hd.type == frame_headers);
        if (top.hd.stream_id > stream_id or @as(u32, @intCast(stream_id)) >= self.next_stream_id) return err_invalid_argument;
        var item = self.ob_syn.head;
        while (item) |current| : (item = current.qnext) {
            if (current.hd.stream_id < stream_id) continue;
            if (current.hd.stream_id > stream_id) break;
            current.aux.headers.stream_user_data = stream_user_data;
            return 0;
        }
        return err_invalid_argument;
    }

    //
    // Returns the stream object `stream_id` whatever its state, the root stream for 0,
    // or null, nghttp2_session_find_stream.
    //
    pub fn find_stream(self: *Session, stream_id: i32) ?*Stream {
        if (stream_id == 0) return &self.root_stream;
        return self.get_stream_raw(stream_id);
    }

    //
    // Returns a local SETTINGS value as acknowledged, nghttp2_session_get_local_settings.
    //
    pub fn get_local_settings(self: *Session, id: i32) u32 {
        return settings_value(&self.local_settings, id);
    }

    //
    // Returns a SETTINGS value the peer sent, nghttp2_session_get_remote_settings.
    //
    pub fn get_remote_settings(self: *Session, id: i32) u32 {
        return settings_value(&self.remote_settings, id);
    }

    //
    // Returns the connection's local window, nghttp2_session_get_effective_local_window_size.
    //
    pub fn get_effective_local_window_size(self: *Session) i32 {
        return self.local_window_size;
    }

    //
    // Returns the bytes received on the connection not yet returned by WINDOW_UPDATE,
    // nghttp2_session_get_effective_recv_data_length.
    //
    pub fn get_effective_recv_data_length(self: *Session) i32 {
        return if (self.recv_window_size < 0) 0 else self.recv_window_size;
    }

    //
    // Returns the id the next request or push will use, nghttp2_session_get_next_stream_id.
    //
    pub fn get_next_stream_id(self: *Session) u32 {
        return self.next_stream_id;
    }

    //
    // Returns how much more the peer may send on the connection,
    // nghttp2_session_get_local_window_size.
    //
    pub fn get_local_window_size(self: *Session) i32 {
        return self.local_window_size - self.recv_window_size;
    }

    //
    // Returns the largest stream id processed, nghttp2_session_get_last_proc_stream_id.
    //
    pub fn get_last_proc_stream_id(self: *Session) i32 {
        return self.last_proc_stream_id;
    }

    //
    // Returns the connection's send window, nghttp2_session_get_remote_window_size.
    //
    pub fn get_remote_window_size(self: *Session) i32 {
        return self.remote_window_size;
    }

    //
    // Returns the number of frames queued (DATA attached to streams aside),
    // nghttp2_session_get_outbound_queue_size.
    //
    pub fn get_outbound_queue_size(self: *Session) usize {
        return self.ob_urgent.n + self.ob_reg.n + self.ob_syn.n;
    }

    //
    // Returns the HPACK encoder's dynamic table size,
    // nghttp2_session_get_hd_deflate_dynamic_table_size.
    //
    pub fn get_hd_deflate_dynamic_table_size(self: *Session) usize {
        return self.hd_deflater.dynamic_table_size();
    }

    //
    // Returns the HPACK decoder's dynamic table size,
    // nghttp2_session_get_hd_inflate_dynamic_table_size.
    //
    pub fn get_hd_inflate_dynamic_table_size(self: *Session) usize {
        return self.hd_inflater.dynamic_table_size();
    }

    //
    // Returns 1 when `stream_id` is shut for sending, 0 when not, -1 when there is no
    // such stream, nghttp2_session_get_stream_local_close.
    //
    pub fn get_stream_local_close(self: *Session, stream_id: i32) i32 {
        const stream = self.get_stream(stream_id) orelse return -1;
        return @intFromBool((stream.shut_flags & shut_wr) != 0);
    }

    //
    // Returns 1 when `stream_id` is shut for receiving, 0 when not, -1 when there is no
    // such stream, nghttp2_session_get_stream_remote_close.
    //
    pub fn get_stream_remote_close(self: *Session, stream_id: i32) i32 {
        const stream = self.get_stream(stream_id) orelse return -1;
        return @intFromBool((stream.shut_flags & shut_rd) != 0);
    }

    //
    // Returns how much more the peer may send on `stream_id`, or -1,
    // nghttp2_session_get_stream_local_window_size.
    //
    pub fn get_stream_local_window_size(self: *Session, stream_id: i32) i32 {
        const stream = self.get_stream(stream_id) orelse return -1;
        const size: i64 = @as(i64, stream.local_window_size) - stream.recv_window_size;
        if (size < 0) return 0;
        if (size > max_window_size) return max_window_size;
        return @intCast(size);
    }

    //
    // Returns the local window of `stream_id`, or -1,
    // nghttp2_session_get_stream_effective_local_window_size.
    //
    pub fn get_stream_effective_local_window_size(self: *Session, stream_id: i32) i32 {
        const stream = self.get_stream(stream_id) orelse return -1;
        return stream.local_window_size;
    }

    //
    // Returns the bytes received on `stream_id` not yet returned by WINDOW_UPDATE, or
    // -1, nghttp2_session_get_stream_effective_recv_data_length.
    //
    pub fn get_stream_effective_recv_data_length(self: *Session, stream_id: i32) i32 {
        const stream = self.get_stream(stream_id) orelse return -1;
        return if (stream.recv_window_size < 0) 0 else stream.recv_window_size;
    }

    //
    // Returns the send window of `stream_id`, never below 0, or -1,
    // nghttp2_session_get_stream_remote_window_size.
    //
    pub fn get_stream_remote_window_size(self: *Session, stream_id: i32) i32 {
        const stream = self.get_stream(stream_id) orelse return -1;
        return @max(0, stream.remote_window_size);
    }
};

//
// Returns the SETTINGS value `id` of `settings`; an unknown id gives 0, where nghttp2
// aborts.
//
fn settings_value(storage: *const SettingsStorage, id: i32) u32 {
    return switch (id) {
        settings_header_table_size => storage.header_table_size,
        settings_enable_push => storage.enable_push,
        settings_max_concurrent_streams => storage.max_concurrent_streams,
        settings_initial_window_size => storage.initial_window_size,
        settings_max_frame_size => storage.max_frame_size,
        settings_max_header_list_size => storage.max_header_list_size,
        settings_enable_connect_protocol => storage.enable_connect_protocol,
        settings_no_rfc7540_priorities => storage.no_rfc7540_priorities,
        else => 0,
    };
}

//
// Returns the length of the priority fields a HEADERS frame with `flags` carries,
// nghttp2_frame_priority_len.
//
fn priority_len(flags: u8) usize {
    return if ((flags & flag_priority) != 0) priority_spec_length else 0;
}

//
// Reads an RFC 7540 priority spec, nghttp2_frame_unpack_priority_spec.
//
fn unpack_priority_spec(payload: []const u8) PrioritySpec {
    return .{
        .stream_id = @intCast(std.mem.readInt(u32, payload[0..4], .big) & stream_id_mask),
        .exclusive = (payload[0] & 0x80) != 0,
        .weight = @as(i32, payload[4]) + 1,
    };
}

//
// Counts `delta` received bytes against a receive window of `local_window_size`,
// failing when the peer overran it, nghttp2's adjust_recv_window_size.
//
fn adjust_recv_window_size(recv_window_size: *i32, delta: usize, local_window_size: i32) bool {
    const signed_delta: i64 = @intCast(delta);
    if (recv_window_size.* > @as(i64, local_window_size) - signed_delta or
        recv_window_size.* > @as(i64, max_window_size) - signed_delta)
    {
        return false;
    }
    recv_window_size.* += @intCast(delta);
    return true;
}

//
// Packs an RFC 9218 urgency and incremental flag into one byte, nghttp2_extpri_to_uint8.
//
fn extpri_to_u8(urgency: u8, inc: bool) u8 {
    return (if (inc) extpri_inc_mask else 0) | urgency;
}

//
// Parses an :status value: three digits, the first non-zero, or -1, nghttp2's
// parse_status_code.
//
fn parse_status_code(value: []const u8) i32 {
    if (value.len != 3 or value[0] < '1' or value[0] > '9' or value[1] < '0' or value[1] > '9' or value[2] < '0' or value[2] > '9') {
        return -1;
    }
    return @as(i32, value[0] - '0') * 100 + @as(i32, value[1] - '0') * 10 + @as(i32, value[2] - '0');
}

//
// Parses a content-length value: digits only, within int64, or -1, nghttp2's parse_uint.
//
fn parse_uint(value: []const u8) i64 {
    if (value.len == 0) return -1;
    var n: u64 = 0;
    for (value) |byte| {
        if (byte < '0' or byte > '9') return -1;
        const digit: u64 = byte - '0';
        if (n > (@as(u64, std.math.maxInt(i64)) - digit) / 10) return -1;
        n = n * 10 + digit;
    }
    return @intCast(n);
}

//
// Records the pseudo-header field `flag` as seen; fails when it was seen already or its
// value is empty, nghttp2's check_pseudo_header.
//
fn check_pseudo_header(stream: *Stream, nv: *const HdNv, flag: u32) bool {
    if ((stream.http_flags & flag) != 0 or nv.value.len == 0) return false;
    stream.http_flags |= flag;
    return true;
}

//
// Returns whether a response to `stream` has a body, nghttp2's expect_response_body.
//
fn expect_response_body(stream: *const Stream) bool {
    return (stream.http_flags & http_flag_meth_head) == 0 and @divTrunc(stream.status_code, 100) != 1 and
        stream.status_code != 304 and stream.status_code != 204;
}

//
// Returns whether :path fits the :scheme and :method: "/..." for http(s), or "*" for
// OPTIONS, nghttp2's check_path.
//
fn check_path_flags(stream: *const Stream) bool {
    return (stream.http_flags & http_flag_scheme_http) == 0 or
        ((stream.http_flags & http_flag_path_regular) != 0 or
            ((stream.http_flags & http_flag_meth_options) != 0 and (stream.http_flags & http_flag_path_asterisk) != 0));
}

//
// Returns whether `value` is a URI scheme, nghttp2's check_scheme.
//
fn check_scheme(value: []const u8) bool {
    if (value.len == 0) return false;
    if (!std.ascii.isAlphabetic(value[0])) return false;
    for (value[1..]) |byte| {
        if (!(std.ascii.isAlphanumeric(byte) or byte == '+' or byte == '-' or byte == '.')) return false;
    }
    return true;
}

//
// Returns whether `value` holds only spaces and tabs, nghttp2's lws.
//
fn lws(value: []const u8) bool {
    for (value) |byte| {
        if (byte != ' ' and byte != '\t') return false;
    }
    return true;
}

//
// Checks a field value as the stream's whitespace option asks, nghttp2's
// check_header_value.
//
fn check_stream_header_value(stream: *const Stream, value: []const u8) bool {
    if ((stream.flags & stream_flag_no_rfc9113_leading_and_trailing_ws_validation) != 0) {
        return check_header_value_bytes(value);
    }
    return check_header_value_rfc9113(value);
}

//
// Checks a field of a request header block (or a PUSH_PROMISE), nghttp2's
// http_request_on_header.
//
fn http_request_on_header(stream: *Stream, nv: *const HdNv, trailer: bool, connect_protocol: bool) i32 {
    const value = nv.value;
    switch (nv.token) {
        token_authority => {
            if (!check_authority(value) or !check_pseudo_header(stream, nv, http_flag_authority)) return err_http_header;
        },
        token_method => {
            if (!check_method(value) or !check_pseudo_header(stream, nv, http_flag_method)) return err_http_header;
            if (std.mem.eql(u8, value, "HEAD")) {
                stream.http_flags |= http_flag_meth_head;
            } else if (std.mem.eql(u8, value, "CONNECT")) {
                if (@mod(stream.stream_id, 2) == 0) return err_http_header;
                stream.http_flags |= http_flag_meth_connect;
            } else if (std.mem.eql(u8, value, "OPTIONS")) {
                stream.http_flags |= http_flag_meth_options;
            }
        },
        token_path => {
            if (!check_path_bytes(value) or !check_pseudo_header(stream, nv, http_flag_path)) return err_http_header;
            if (value[0] == '/') {
                stream.http_flags |= http_flag_path_regular;
            } else if (value.len == 1 and value[0] == '*') {
                stream.http_flags |= http_flag_path_asterisk;
            }
        },
        token_scheme => {
            if (!check_scheme(value) or !check_pseudo_header(stream, nv, http_flag_scheme)) return err_http_header;
            if (lstrieq("http", value) or lstrieq("https", value)) stream.http_flags |= http_flag_scheme_http;
        },
        token_protocol => {
            if (!connect_protocol or !check_pseudo_header(stream, nv, http_flag_protocol)) return err_http_header;
            if ((stream.flags & stream_flag_no_rfc9113_leading_and_trailing_ws_validation) != 0) {
                if (lws(value) or !check_header_value_bytes(value)) return err_http_header;
            } else if (!check_header_value_rfc9113(value)) {
                return err_http_header;
            }
        },
        token_host => {
            if (!check_authority(value)) return err_ign_http_header;
            if (!check_pseudo_header(stream, nv, http_flag_host)) return err_http_header;
        },
        token_content_length => {
            if (stream.content_length != -1) return err_http_header;
            stream.content_length = parse_uint(value);
            if (stream.content_length == -1) return err_http_header;
        },
        token_connection, token_keep_alive, token_proxy_connection, token_upgrade, token_transfer_encoding => return err_http_header,
        token_te => {
            if (!lstrieq("trailers", value)) return err_http_header;
        },
        token_priority => {
            if (!check_stream_header_value(stream, value)) {
                stream.http_flags &= ~http_flag_priority;
                stream.http_flags |= http_flag_bad_priority;
                return err_ign_http_header;
            }
            if (!trailer and (stream.stream_id & 1) != 0 and (stream.http_flags & http_flag_bad_priority) == 0) {
                var urgency: u8 = @intCast(extpri_urgency(stream.http_extpri));
                var inc = extpri_inc(stream.http_extpri);
                if (http_parse_priority(&urgency, &inc, value)) {
                    stream.http_extpri = extpri_to_u8(urgency, inc);
                    stream.http_flags |= http_flag_priority;
                } else {
                    stream.http_flags &= ~http_flag_priority;
                    stream.http_flags |= http_flag_bad_priority;
                }
            }
        },
        else => {
            if (nv.name[0] == ':') return err_http_header;
            if (!check_stream_header_value(stream, value)) return err_ign_http_header;
        },
    }
    return 0;
}

//
// Checks a field of a response header block, nghttp2's http_response_on_header.
//
fn http_response_on_header(stream: *Stream, nv: *const HdNv) i32 {
    const value = nv.value;
    switch (nv.token) {
        token_status => {
            if (!check_pseudo_header(stream, nv, http_flag_status)) return err_http_header;
            stream.status_code = parse_status_code(value);
            if (stream.status_code == -1 or stream.status_code == 101) return err_http_header;
        },
        token_content_length => {
            if (stream.status_code == 204) {
                if (stream.content_length != -1) return err_http_header;
                if (!lstrieq("0", value)) return err_http_header;
                stream.content_length = 0;
                return err_remove_http_header;
            }
            if (@divTrunc(stream.status_code, 100) == 1) return err_http_header;
            if (@divTrunc(stream.status_code, 100) == 2 and (stream.http_flags & http_flag_meth_connect) != 0) {
                return err_remove_http_header;
            }
            if (stream.content_length != -1) return err_http_header;
            stream.content_length = parse_uint(value);
            if (stream.content_length == -1) return err_http_header;
        },
        token_connection, token_keep_alive, token_proxy_connection, token_upgrade, token_transfer_encoding => return err_http_header,
        token_te => {
            if (!lstrieq("trailers", value)) return err_http_header;
        },
        else => {
            if (nv.name[0] == ':') return err_http_header;
            if (!check_stream_header_value(stream, value)) return err_ign_http_header;
        },
    }
    return 0;
}

//
// Checks a completed request header block, nghttp2_http_on_request_headers: the
// pseudo-header fields a request (or extended CONNECT) needs. A PUSH_PROMISE then
// clears the state for the pushed response. Returns 0 or -1.
//
fn http_on_request_headers(stream: *Stream, frame: *const Frame) i32 {
    if ((stream.http_flags & http_flag_protocol) == 0 and (stream.http_flags & http_flag_meth_connect) != 0) {
        if ((stream.http_flags & (http_flag_scheme | http_flag_path)) != 0 or (stream.http_flags & http_flag_authority) == 0) {
            return -1;
        }
        stream.content_length = -1;
    } else {
        if ((stream.http_flags & http_flag_req_headers) != http_flag_req_headers or
            (stream.http_flags & (http_flag_authority | http_flag_host)) == 0)
        {
            return -1;
        }
        if ((stream.http_flags & http_flag_protocol) != 0 and
            ((stream.http_flags & http_flag_meth_connect) == 0 or (stream.http_flags & http_flag_authority) == 0))
        {
            return -1;
        }
        if (!check_path_flags(stream)) return -1;
    }
    if (frame.hd.type == frame_push_promise) {
        stream.http_flags &= http_flag_meth_all;
        stream.content_length = -1;
    }
    return 0;
}

//
// Checks a completed response header block, nghttp2_http_on_response_headers: :status
// is required, and a 1xx response leaves the stream expecting the final one.
//
fn http_on_response_headers(stream: *Stream) i32 {
    if ((stream.http_flags & http_flag_status) == 0) return -1;
    if (@divTrunc(stream.status_code, 100) == 1) {
        stream.http_flags = (stream.http_flags & http_flag_meth_all) | http_flag_expect_final_response;
        stream.content_length = -1;
        stream.status_code = -1;
        return 0;
    }
    stream.http_flags &= ~http_flag_expect_final_response;
    if (!expect_response_body(stream)) {
        stream.content_length = 0;
    } else if ((stream.http_flags & (http_flag_meth_connect | http_flag_meth_upgrade_workaround)) != 0) {
        stream.content_length = -1;
    }
    return 0;
}

//
// Checks a completed trailer block, which must end the stream,
// nghttp2_http_on_trailer_headers.
//
fn http_on_trailer_headers(stream: *Stream, frame: *const Frame) i32 {
    _ = stream;
    if ((frame.hd.flags & flag_end_stream) == 0) return -1;
    return 0;
}

//
// Checks the end of a received message: no final response still expected, and the body
// length matching content-length, nghttp2_http_on_remote_end_stream.
//
fn http_on_remote_end_stream(stream: *Stream) i32 {
    if ((stream.http_flags & http_flag_expect_final_response) != 0) return -1;
    if (stream.content_length != -1 and stream.content_length != stream.recv_content_length) return -1;
    return 0;
}

//
// Counts received body bytes, failing when they exceed content-length or come before a
// final response, nghttp2_http_on_data_chunk.
//
fn http_on_data_chunk(stream: *Stream, n: usize) i32 {
    stream.recv_content_length += @intCast(n);
    if ((stream.http_flags & http_flag_expect_final_response) != 0 or
        (stream.content_length != -1 and stream.recv_content_length > stream.content_length))
    {
        return -1;
    }
    return 0;
}

//
// Records whether a request sent on `stream` is CONNECT or HEAD, for checking its
// response, nghttp2_http_record_request_method.
//
fn http_record_request_method(stream: *Stream, nva: []const Nv) void {
    for (nva) |nv| {
        if (!std.mem.eql(u8, nv.name, ":method")) continue;
        if (std.mem.eql(u8, nv.value, "CONNECT")) {
            stream.http_flags |= http_flag_meth_connect;
            return;
        }
        if (std.mem.eql(u8, nv.value, "HEAD")) {
            stream.http_flags |= http_flag_meth_head;
            return;
        }
        return;
    }
}

//
// Parses an RFC 9218 priority field value (an RFC 8941 dictionary) into `urgency.*` and
// `inc.*`, nghttp2_http_parse_priority: u must be an integer 0 to 7 and i a boolean;
// other members are skipped. Returns false when the value does not parse, leaving
// both unchanged.
//
fn http_parse_priority(urgency: *u8, inc: *bool, value: []const u8) bool {
    var parser = SfParser{ .input = value };
    var new_urgency = urgency.*;
    var new_inc = inc.*;
    parser.skip_spaces();
    if (parser.at_end()) {
        return true;
    }
    while (true) {
        const key = parser.parse_key() orelse return false;
        var item = SfItem{ .boolean = true };
        if (parser.peek() == '=') {
            parser.pos += 1;
            if (parser.peek() == '(') {
                if (!parser.skip_inner_list()) return false;
                item = .other;
            } else {
                item = parser.parse_bare_item() orelse return false;
            }
        }
        if (!parser.skip_parameters()) return false;
        if (key.len == 1) {
            switch (key[0]) {
                'i' => switch (item) {
                    .boolean => |boolean| new_inc = boolean,
                    else => return false,
                },
                'u' => switch (item) {
                    .integer => |integer| {
                        if (integer < extpri_urgency_high or integer > extpri_urgency_low) return false;
                        new_urgency = @intCast(integer);
                    },
                    else => return false,
                },
                else => {},
            }
        }
        parser.skip_ows();
        if (parser.at_end()) break;
        if (parser.peek() != ',') return false;
        parser.pos += 1;
        parser.skip_ows();
        if (parser.at_end()) return false;
    }
    urgency.* = new_urgency;
    inc.* = new_inc;
    return true;
}

//
// A structured field bare item as http_parse_priority needs it.
//
const SfItem = union(enum) { integer: i64, boolean: bool, other };

//
// A cursor over a structured field value (RFC 8941) for http_parse_priority.
//
const SfParser = struct {
    input: []const u8,
    pos: usize = 0,

    //
    // Returns whether the input is used up.
    //
    fn at_end(self: *const SfParser) bool {
        return self.pos >= self.input.len;
    }

    //
    // Returns the next byte, or 0 at the end.
    //
    fn peek(self: *const SfParser) u8 {
        return if (self.at_end()) 0 else self.input[self.pos];
    }

    //
    // Skips spaces.
    //
    fn skip_spaces(self: *SfParser) void {
        while (self.peek() == ' ') self.pos += 1;
    }

    //
    // Skips spaces and tabs.
    //
    fn skip_ows(self: *SfParser) void {
        while (self.peek() == ' ' or self.peek() == '\t') self.pos += 1;
    }

    //
    // Parses a key: lcalpha or "*", then lcalpha, digits, "_-.*".
    //
    fn parse_key(self: *SfParser) ?[]const u8 {
        const start = self.pos;
        const first = self.peek();
        if (!((first >= 'a' and first <= 'z') or first == '*')) return null;
        self.pos += 1;
        while (!self.at_end()) {
            const byte = self.peek();
            if ((byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or byte == '_' or byte == '-' or byte == '.' or byte == '*') {
                self.pos += 1;
            } else {
                break;
            }
        }
        return self.input[start..self.pos];
    }

    //
    // Parses a bare item: integer, decimal, string, token, byte sequence or boolean.
    //
    fn parse_bare_item(self: *SfParser) ?SfItem {
        const first = self.peek();
        if (first == '-' or (first >= '0' and first <= '9')) {
            var negative = false;
            if (first == '-') {
                negative = true;
                self.pos += 1;
            }
            const start = self.pos;
            var integer: i64 = 0;
            while (self.peek() >= '0' and self.peek() <= '9') : (self.pos += 1) {
                if (self.pos - start >= 15) return null;
                integer = integer * 10 + (self.peek() - '0');
            }
            if (self.pos == start) return null;
            if (self.peek() == '.') {
                if (self.pos - start > 12) return null;
                self.pos += 1;
                const fraction_start = self.pos;
                while (self.peek() >= '0' and self.peek() <= '9') self.pos += 1;
                const fraction = self.pos - fraction_start;
                if (fraction == 0 or fraction > 3) return null;
                return .other;
            }
            return .{ .integer = if (negative) -integer else integer };
        }
        if (first == '"') {
            self.pos += 1;
            while (!self.at_end()) {
                const byte = self.peek();
                self.pos += 1;
                if (byte == '\\') {
                    const escaped = self.peek();
                    if (escaped != '"' and escaped != '\\') return null;
                    self.pos += 1;
                } else if (byte == '"') {
                    return .other;
                } else if (byte < 0x20 or byte > 0x7e) {
                    return null;
                }
            }
            return null;
        }
        if (std.ascii.isAlphabetic(first) or first == '*') {
            self.pos += 1;
            while (!self.at_end()) {
                const byte = self.peek();
                if (valid_name_chars[byte] != 0 or byte == ':' or byte == '/') {
                    self.pos += 1;
                } else {
                    break;
                }
            }
            return .other;
        }
        if (first == ':') {
            self.pos += 1;
            while (!self.at_end() and self.peek() != ':') {
                const byte = self.peek();
                if (!(std.ascii.isAlphanumeric(byte) or byte == '+' or byte == '/' or byte == '=')) return null;
                self.pos += 1;
            }
            if (self.peek() != ':') return null;
            self.pos += 1;
            return .other;
        }
        if (first == '?') {
            self.pos += 1;
            const flag = self.peek();
            if (flag != '0' and flag != '1') return null;
            self.pos += 1;
            return .{ .boolean = flag == '1' };
        }
        return null;
    }

    //
    // Skips parameters: ";" key, optionally "=" bare item, any number of times.
    //
    fn skip_parameters(self: *SfParser) bool {
        while (self.peek() == ';') {
            self.pos += 1;
            self.skip_spaces();
            _ = self.parse_key() orelse return false;
            if (self.peek() == '=') {
                self.pos += 1;
                _ = self.parse_bare_item() orelse return false;
            }
        }
        return true;
    }

    //
    // Skips an inner list: "(" items with parameters separated by spaces ")" .
    //
    fn skip_inner_list(self: *SfParser) bool {
        self.pos += 1;
        while (true) {
            self.skip_spaces();
            if (self.peek() == ')') {
                self.pos += 1;
                return true;
            }
            _ = self.parse_bare_item() orelse return false;
            if (!self.skip_parameters()) return false;
            const next = self.peek();
            if (next != ' ' and next != ')') return false;
        }
    }
};

//
// Returns the HTTP/2 error code that answers the library error `lib_error_code`,
// nghttp2's get_error_code_from_lib_error_code.
//
fn error_code_from_lib_error_code(lib_error_code: i32) u32 {
    return switch (lib_error_code) {
        err_stream_closed => stream_closed,
        err_header_comp => compression_error,
        err_frame_size_error => frame_size_error,
        err_flow_control => flow_control_error,
        err_refused_stream => refused_stream,
        err_proto, err_http_header, err_http_messaging => protocol_error,
        err_internal => internal_error,
        err_push_cancel => cancel,
        else => internal_error,
    };
}

test {
    _ = @import("node-nghttp2.test.zig");
}
