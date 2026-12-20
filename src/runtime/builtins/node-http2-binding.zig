//
// The Http2Session and Http2Stream handles of internalBinding('http2'), in Zig: what node
// v26.15.0's src/node_http2.cc does, translated function by function over the protocol
// engine in node-nghttp2.zig, which does what nghttp2 1.71.0 does. Each native function
// below names the C++ function it translates. setup_binding adds to the `binding` object
// node-http2-util.zig made (standing for internalBinding('http2')) the Http2Session and
// Http2Stream classes, with every method, accessor and field node's C++ gives them, and
// setCallbackFunctions; and it puts in the shared state the pieces of
// internalBinding('stream_wrap') that core.js and stream_base_commons.js read:
// streamBaseState, WriteWrap, ShutdownWrap, kReadBytesOrError, kArrayBufferOffset,
// kBytesWritten, kLastWriteWasAsync, kLastWriteErr, and internalBinding('uv')'s UV_EOF.
//
// A session or stream handle is a JavaScript object JavaScript code holds, like the
// object a V8 BaseObject wraps. Its native state is a Zig record, Session or Stream,
// allocated from the system allocator, whose address a hidden record (a null-prototype
// object kept in a WeakMap keyed by the handle) holds, with the JavaScript values the
// native state needs kept alive: a session's streams by id, the writes on their way to
// the socket, the outstanding pings and SETTINGS, the socket's holder; a stream's queue
// of writes and its onread function. The garbage collector never scans native memory,
// so every value the Zig records name is also held by a hidden record. When a handle
// is collected, a FinalizationRegistry the state holds frees its native record, as a
// weak BaseObject is deleted in node.
//
// Reading and writing go straight between the session and the socket, as node's
// Http2Session is a StreamListener of the socket's StreamBase. consume(socket._handle)
// looks up the socket's holder in node:net (node-net.zig maps each handle object it
// gives to its holder) and makes the session the holder's consumer: the poll hook then
// hands each chunk the socket reads to socket_consumer_read here instead of pushing it
// into the socket (Http2Session::OnStreamRead), while the end of the stream and read
// errors still go the socket's own way, as PassReadErrorToPreviousListener sends them.
// SendPendingData gathers what nghttp2 serializes and writes it with socket_write here,
// which writes what the socket takes at once and leaves the rest in the holder for the
// poll hook to write when the socket is writable (libuv's uv_try_write and uv_write); the
// poll hook calls socket_consumer_written when it is all written, as
// Http2Session::OnStreamAfterWrite is called.
//
// Calls into JavaScript go through make_callback, which does what node's MakeCallback
// does for these handles: it calls the function with the handle as `this`, and when no
// callback scope is open below it (the call came from the event loop, not from a binding
// method JavaScript called), it runs the tick queue and the microtasks afterwards, as
// InternalCallbackScope does. The scope depth is a number in the state.
//
// The departures from node, each noted where it is made:
// - An exception a callback throws is kept and thrown on when the binding returns to
//   its caller (the JavaScript method that was called, or the poll hook, whose event
//   loop then reports it), where node reports it as an uncaught exception at once; the
//   native code goes on as node's does when MakeCallback returns an empty value.
// - The rate limiters of the protocol engine have no clock (its Option.clock_seconds
//   takes no context and the runtime keeps no global state), so they never refill, as
//   node-nghttp2.zig notes.
// - nghttp2's own memory is counted through an Allocator wrapper around the engine's
//   allocations, which are not nghttp2's, and the sizes node charges for its C++
//   objects (sizeof(Http2Stream) and the others) are approximations; both only move
//   where maxSessionMemory starts refusing.
// - No performance entries are emitted (EmitStatistics), as jsn has no 'http2'
//   performance observer.
// - Native immediates (SetImmediate) are queued on the runtime's immediate queue with
//   the JavaScript ones, where node runs its native immediates before them.
// - jsn's node:net socket does not start reading when a client connects, as node's
//   afterConnect does with read(0), so consume starts reading the socket.
// - A CHECK node's C++ makes on arguments core.js always gives right throws a TypeError
//   here instead of stopping the process.
// - Handles get async ids from the runtime's counter, which tells the enabled async
//   hooks' init callbacks, but the callbacks are not run in their async context.
// - _externalStream is undefined, as jsn has no External values.
// - A stream keeps its session alive (its hidden record holds the session's handle),
//   where node's stream holds its session weakly; a session's native state is freed
//   only once its handle and those of all its streams are collected.
// - The writes on their way to the socket are gathered into one copy for the socket's
//   write, where node hands libuv the buffers themselves; the bytes are the same.
// - Header field names and values are copied out of nghttp2's buffers, where node keeps
//   nghttp2's reference-counted buffers as external strings.
//

const std = @import("std");
const array = @import("../array.zig");
const async_context = @import("../async-context.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const http2_util = @import("node-http2-util.zig");
const net = @import("node-net.zig");
const nghttp2 = @import("node-nghttp2.zig");
const node_buffer = @import("node-buffer.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const typed_array_elements = @import("../typed-array-elements.zig");
const typed_array_object = @import("../typed-array-object.zig");
const udp_wrap = @import("node-udp-wrap.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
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

// -----------------------------------------------------------------------------------
// Constants of node_http2.h, node_http_common.h and stream_base.h.
// -----------------------------------------------------------------------------------

//
// node_http2.h's kDefaultMaxPings, kDefaultMaxSettings, kDefaultMaxSessionMemory,
// kHttp2SessionDataChunkOverhead and kDefaultConnectionWindowSize.
//
const default_max_pings: usize = 10;
const default_max_settings: usize = 10;
const default_max_session_memory: u64 = 10000000;
const data_chunk_overhead: u64 = 128;
const default_connection_window_size: i32 = 65535;

//
// node_http_common.h's DEFAULT_MAX_HEADER_LIST_PAIRS and MAX_MAX_HEADER_LIST_SIZE.
//
const default_max_header_list_pairs: u32 = 128;
const max_max_header_list_size: u32 = 16777215;

//
// The stream options a request, response or push promise takes: STREAM_OPTION_EMPTY_PAYLOAD
// and STREAM_OPTION_GET_TRAILERS.
//
const stream_option_empty_payload: i32 = 0x1;
const stream_option_get_trailers: i32 = 0x2;

//
// The Http2Stream internal state flags, kStreamState*.
//
const stream_state_shut: u32 = 0x1;
const stream_state_read_start: u32 = 0x2;
const stream_state_read_paused: u32 = 0x4;
const stream_state_closed: u32 = 0x8;
const stream_state_destroyed: u32 = 0x10;
const stream_state_trailers: u32 = 0x20;
const stream_state_peer_reset: u32 = 0x40;

//
// The Http2Session internal state flags, kSessionState*.
//
const session_state_has_scope: u32 = 0x1;
const session_state_write_scheduled: u32 = 0x2;
const session_state_closed: u32 = 0x4;
const session_state_closing: u32 = 0x8;
const session_state_sending: u32 = 0x10;
const session_state_write_in_progress: u32 = 0x20;
const session_state_reading_stopped: u32 = 0x40;
const session_state_receiving: u32 = 0x80;
const session_state_close_pending: u32 = 0x100;

//
// The padding strategies, PaddingStrategy: none, aligned (also the callback strategy) and
// max.
//
const padding_strategy_none: u32 = 0;
const padding_strategy_aligned: u32 = 1;
const padding_strategy_max: u32 = 2;

//
// SessionType: the values `new Http2Session(type)` takes.
//
const session_type_server: i32 = 0;
const session_type_client: i32 = 1;

//
// SessionJSFields' layout: the bitfield and the two listener counts are bytes, the two
// limits 32-bit numbers at offsets 4 and 8, in 12 bytes; and SessionBitfieldFlags.
//
const fields_byte_length: u64 = 12;
const field_bitfield: usize = 0;
const field_priority_listener_count: usize = 1;
const field_frame_error_listener_count: usize = 2;
const field_max_invalid_frames: usize = 4;
const field_max_rejected_streams: usize = 8;
const bit_has_remote_settings_listeners: u5 = 0;
const bit_remote_settings_is_up_to_date: u5 = 1;
const bit_has_ping_listeners: u5 = 2;
const bit_has_altsvc_listeners: u5 = 3;

//
// stream_base.h's StreamBaseStateFields: the slots of streamBaseState.
//
const k_read_bytes_or_error: usize = 0;
const k_array_buffer_offset: usize = 1;
const k_bytes_written: usize = 2;
const k_last_write_was_async: usize = 3;
const k_last_write_err: usize = 4;
const stream_base_state_count: usize = 5;

//
// StreamBase's kReturnValueSet: the sentinel a method returns when it set its own result.
//
const return_value_set: i32 = std.math.minInt(i32);

//
// libuv error codes in Linux's numbering, which udp_wrap.uv_code turns into the running
// system's: EOF (the same everywhere), EPIPE, EINVAL, EBUSY, EBADF, ENOBUFS and ECANCELED.
//
const uv_eof: i32 = -4095;
const linux_epipe: i32 = -32;
const linux_einval: i32 = -22;
const linux_ebusy: i32 = -16;
const linux_ebadf: i32 = -9;
const linux_enobufs: i32 = -105;
const linux_ecanceled: i32 = -125;

//
// The async_wrap providers of these handles, their positions in node's provider list.
//
const provider_http2session: f64 = 13;
const provider_http2stream: f64 = 14;
const provider_http2ping: f64 = 15;
const provider_http2settings: f64 = 16;
const provider_shutdownwrap: f64 = 35;
const provider_writewrap: f64 = 52;

//
// The sizes node charges against maxSessionMemory for its C++ objects: sizeof(Http2Session),
// sizeof(Http2Stream), sizeof(Http2Ping) and sizeof(Http2Settings). These are approximations
// of node's x64 sizes, which jsn has no C++ objects to measure.
//
const sizeof_http2_session: u64 = 1056;
const sizeof_http2_stream: u64 = 448;
const sizeof_http2_ping: u64 = 88;
const sizeof_http2_settings: u64 = 232;

//
// 256 zero bytes, node's zero_bytes_256, the padding of a padded DATA frame.
//
const zero_bytes_256 = [_]u8{0} ** 256;

//
// The most custom settings and the settings entries a SETTINGS frame takes.
//
const max_additional_settings = http2_util.max_additional_settings;
const settings_entry_capacity = http2_util.idx_settings_count + max_additional_settings;

// -----------------------------------------------------------------------------------
// Native records.
// -----------------------------------------------------------------------------------

//
// Http2Session::custom_settings_state: the custom settings, those nghttp2 does not
// implement, a session sent or allows to be received.
//
const CustomSettings = struct {
    number: usize = 0,
    entries: [max_additional_settings]nghttp2.SettingsEntry = undefined,
};

//
// Http2Session::Statistics.
//
const SessionStatistics = struct {
    start_time: u64 = 0,
    end_time: u64 = 0,
    ping_rtt: u64 = 0,
    data_sent: u64 = 0,
    data_received: u64 = 0,
    frame_count: u32 = 0,
    frame_sent: u32 = 0,
    stream_count: i32 = 0,
    max_concurrent_streams: usize = 0,
    stream_average_duration: f64 = 0,
    session_type: i32 = 0,
};

//
// Http2Stream::Statistics.
//
const StreamStatistics = struct {
    start_time: u64 = 0,
    end_time: u64 = 0,
    first_header: u64 = 0,
    first_byte: u64 = 0,
    first_byte_sent: u64 = 0,
    sent_bytes: u64 = 0,
    received_bytes: u64 = 0,
    id: u64 = 0,
};

//
// The native state of an Http2Session handle: the fields node's Http2Session keeps, the
// nghttp2 session and the allocator that counts nghttp2's memory. The JavaScript values
// it names are held by its hidden record, `record`.
//
const Session = struct {
    rt: *Runtime,
    state: Value,
    record: Value,
    handle: Value,
    fields: Value,
    gpa: Allocator,
    ng: ?*nghttp2.Session = null,
    session_type: i32,
    flags: u32 = 0,
    max_header_pairs: u32 = default_max_header_list_pairs,
    max_session_memory: u64 = default_max_session_memory,
    current_session_memory: u64 = 0,
    inbound_queued_data_memory: u64 = 0,
    queued_outbound_memory: u64 = 0,
    current_nghttp2_memory: u64 = 0,
    streams: std.AutoHashMapUnmanaged(i32, *Stream) = .empty,
    all_streams: std.AutoHashMapUnmanaged(*Stream, void) = .empty,
    padding_strategy: u32 = padding_strategy_none,
    chunks_sent_since_last_write: u32 = 0,
    stream_buf: ?[]const u8 = null,
    custom_recv_error_code: ?[]const u8 = null,
    max_outstanding_pings: usize = default_max_pings,
    max_outstanding_settings: usize = default_max_settings,
    local_custom_settings: CustomSettings = .{},
    remote_custom_settings: CustomSettings = .{},
    outgoing_storage: std.ArrayList(u8) = .empty,
    outgoing_length: usize = 0,
    pending_rst_streams: std.ArrayList(i32) = .empty,
    pending_close_code: u32 = 0,
    pending_close_socket_closed: bool = false,
    rejected_stream_count: u32 = 0,
    invalid_frame_count: u32 = 0,
    graceful_close_initiated: bool = false,
    pending_goaway_count: usize = 0,
    internal_goaway_sent: bool = false,
    receive_aborted: bool = false,
    statistics: SessionStatistics = .{},
    async_id: i64 = -1,

    fn is_flag(self: *const Session, flag: u32) bool {
        return self.flags & flag != 0;
    }

    fn set_flag(self: *Session, flag: u32, on: bool) void {
        if (on) {
            self.flags |= flag;
        } else {
            self.flags &= ~flag;
        }
    }

    //
    // is_destroyed(): closed, or the nghttp2 session gone.
    //
    fn is_destroyed(self: *const Session) bool {
        return self.is_flag(session_state_closed) or self.ng == null;
    }

    //
    // The Allocator the nghttp2 session allocates through: the system allocator, counting
    // what it holds into current_nghttp2_memory, as node's NgLibMemoryManager does.
    //
    fn counting_allocator(self: *Session) Allocator {
        return .{ .ptr = self, .vtable = &counting_vtable };
    }
};

//
// One header field of a block being received: the bytes nghttp2 gave, copied, with its
// flags, as node's Http2Header holds the rcbufs.
//
const Header = struct {
    name: []u8,
    value: []u8,
    flags: u8,
};

//
// The native state of an Http2Stream handle: the fields node's Http2Stream keeps. Its
// session is null once the session's native state was freed, as node's weak session
// pointer is.
//
const Stream = struct {
    session: ?*Session,
    gpa: Allocator,
    record: Value,
    handle: Value,
    id: i32,
    code: u32 = nghttp2.no_error,
    flags: u32 = 0,
    max_header_pairs: u32 = default_max_header_list_pairs,
    max_header_length: u32 = http2_util.default_settings_max_header_list_size,
    current_headers_category: nghttp2.HeadersCategory = .headers,
    current_headers_length: u32 = 0,
    retained_headers_length: u64 = 0,
    current_headers: std.ArrayList(Header) = .empty,
    inbound_consumed_data: u64 = 0,
    inbound_data_chunks: std.ArrayList(u64) = .empty,
    inbound_consumed_data_while_paused: u64 = 0,
    inbound_consumed_data_memory: u64 = 0,
    available_outbound_length: usize = 0,
    statistics: StreamStatistics = .{},
    async_id: i64 = -1,
    bytes_read: u64 = 0,
    bytes_written: u64 = 0,

    fn is_destroyed(self: *const Stream) bool {
        return self.flags & stream_state_destroyed != 0;
    }

    fn is_writable(self: *const Stream) bool {
        return self.flags & stream_state_shut == 0;
    }

    fn is_paused(self: *const Stream) bool {
        return self.flags & stream_state_read_paused != 0;
    }

    fn is_closed(self: *const Stream) bool {
        return self.flags & stream_state_closed != 0;
    }

    fn peer_reset(self: *const Stream) bool {
        return self.flags & stream_state_peer_reset != 0;
    }

    fn has_trailers(self: *const Stream) bool {
        return self.flags & stream_state_trailers != 0;
    }

    fn set_has_trailers(self: *Stream, on: bool) void {
        if (on) {
            self.flags |= stream_state_trailers;
        } else {
            self.flags &= ~stream_state_trailers;
        }
    }

    //
    // set_reading(): reading started and not paused.
    //
    fn set_reading(self: *Stream) void {
        self.flags |= stream_state_read_start;
        self.flags &= ~stream_state_read_paused;
    }

    //
    // is_reading(): reading started and not paused.
    //
    fn is_reading(self: *const Stream) bool {
        return self.flags & stream_state_read_start != 0 and !self.is_paused();
    }
};

// -----------------------------------------------------------------------------------
// The allocator that counts nghttp2's memory.
// -----------------------------------------------------------------------------------

const counting_vtable = Allocator.VTable{
    .alloc = counting_alloc,
    .resize = counting_resize,
    .remap = counting_remap,
    .free = counting_free,
};

//
// NgLibMemoryManager's malloc: allocates and counts the bytes (IncreaseAllocatedSize).
//
fn counting_alloc(context: *anyopaque, length: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
    const session: *Session = @ptrCast(@alignCast(context));
    const made = session.gpa.rawAlloc(length, alignment, return_address) orelse return null;
    session.current_nghttp2_memory += length;
    return made;
}

//
// NgLibMemoryManager's realloc in place: counts the new size for the old.
//
fn counting_resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_length: usize, return_address: usize) bool {
    const session: *Session = @ptrCast(@alignCast(context));
    if (!session.gpa.rawResize(memory, alignment, new_length, return_address)) {
        return false;
    }
    session.current_nghttp2_memory = session.current_nghttp2_memory + new_length - memory.len;
    return true;
}

//
// NgLibMemoryManager's realloc: counts the new size for the old.
//
fn counting_remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_length: usize, return_address: usize) ?[*]u8 {
    const session: *Session = @ptrCast(@alignCast(context));
    const made = session.gpa.rawRemap(memory, alignment, new_length, return_address) orelse return null;
    session.current_nghttp2_memory = session.current_nghttp2_memory + new_length - memory.len;
    return made;
}

//
// NgLibMemoryManager's free: frees and uncounts the bytes (DecreaseAllocatedSize).
//
fn counting_free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, return_address: usize) void {
    const session: *Session = @ptrCast(@alignCast(context));
    assert(session.current_nghttp2_memory >= memory.len);
    session.current_nghttp2_memory -= memory.len;
    session.gpa.rawFree(memory, alignment, return_address);
}

// -----------------------------------------------------------------------------------
// Values, records and buffers.
// -----------------------------------------------------------------------------------

fn number(held: f64) Value {
    return value_module.from_number(held);
}

fn int_value(held: anytype) Value {
    return value_module.from_number(@floatFromInt(held));
}

fn bool_value(held: bool) Value {
    if (held) {
        return true_value;
    }
    return false_value;
}

//
// uv_hrtime: the monotonic clock in nanoseconds.
//
fn hrtime(rt: *Runtime) u64 {
    return platform_module.monotonic_nanoseconds(&rt.platform);
}

//
// The libuv code of `linux_code` on the running system.
//
fn uv(rt: *Runtime, linux_code: i32) i32 {
    return udp_wrap.uv_code(rt, linux_code);
}

//
// Returns the native Session a session record names.
//
fn session_of_record(rt: *Runtime, record: Value) *Session {
    const address: usize = @intFromFloat(net.field_number(rt, record, "address"));
    assert(address != 0);
    return @ptrFromInt(address);
}

//
// Returns the native Stream a stream record names.
//
fn stream_of_record(rt: *Runtime, record: Value) *Stream {
    const address: usize = @intFromFloat(net.field_number(rt, record, "address"));
    assert(address != 0);
    return @ptrFromInt(address);
}

//
// Returns the record the WeakMap `map_name` holds for `this`, or null when `this` is not
// a handle of that kind, as ASSIGN_OR_RETURN_UNWRAP finds no wrapped object.
//
fn record_of(rt: *Runtime, state: Value, map_name: []const u8, this: Value) Thrown!?Value {
    if (!value_module.is_object(this)) {
        return null;
    }
    const map = try node_shared.state_get(rt, state, map_name);
    const held = try node_shared.call_weak_map(rt, map, "get", &.{this});
    if (!value_module.is_object(held)) {
        return null;
    }
    if (net.field_number(rt, held, "address") == 0) {
        return null;
    }
    return held;
}

//
// The Session `this` is the handle of, or null.
//
fn this_session(rt: *Runtime, call: *const NativeCall) Thrown!?*Session {
    const record = try record_of(rt, node_shared.state_of(call), "http2SessionRecords", call.this) orelse return null;
    return session_of_record(rt, record);
}

//
// The Stream `this` is the handle of, or null.
//
fn this_stream(rt: *Runtime, call: *const NativeCall) Thrown!?*Stream {
    const record = try record_of(rt, node_shared.state_of(call), "http2StreamRecords", call.this) orelse return null;
    return stream_of_record(rt, record);
}

//
// The bytes an ArrayBuffer view holds, or null for any other value.
//
fn view_bytes(rt: *Runtime, value: Value) ?[]u8 {
    if (!value_module.is_object(value)) {
        return null;
    }
    switch (object_layout.class_of(value)) {
        .typed_array, .data_view => {},
        else => return null,
    }
    return node_buffer.bytes_argument(rt, value) catch {
        _ = promise.take_exception(rt);
        return null;
    };
}

//
// Whether `value` is an ArrayBuffer view, a typed array or a DataView, as V8's
// IsArrayBufferView and node's Buffer::HasInstance answer.
//
fn is_view(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    return switch (object_layout.class_of(value)) {
        .typed_array, .data_view => true,
        else => false,
    };
}

//
// Whether `value` is a Uint8Array, as V8's IsUint8Array answers.
//
fn is_uint8_array(value: Value) bool {
    if (!value_module.is_object(value) or object_layout.class_of(value) != .typed_array) {
        return false;
    }
    return typed_array_object.element_type_of(typed_array_object.typed_array_of(value)) == .uint8;
}

//
// Makes an ArrayBuffer holding a copy of `bytes`.
//
fn make_array_buffer(rt: *Runtime, bytes: []const u8) Value {
    const prototype = runtime_state.intrinsic(rt, .array_buffer_prototype);
    const made = typed_array_buffer.create_buffer(rt, prototype, bytes.len, bytes.len, 0) catch {
        net.out_of_memory(rt);
    };
    @memcpy(typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(made))[0..bytes.len], bytes);
    return made;
}

//
// Returns the bytes of an ArrayBuffer.
//
fn array_buffer_bytes(buffer: Value) []u8 {
    return typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(buffer));
}

//
// Buffer::Copy: a Buffer (a FastBuffer) holding a copy of `bytes`.
//
fn buffer_copy(rt: *Runtime, state: Value, bytes: []const u8) Thrown!Value {
    const fast_buffer = try node_shared.state_get(rt, state, "FastBuffer");
    const made = try function.construct(rt, fast_buffer, &.{int_value(bytes.len)}, fast_buffer);
    const held = view_bytes(rt, made).?;
    assert(held.len == bytes.len);
    @memcpy(held, bytes);
    return made;
}

//
// The live elements of streamBaseState, the Int32Array the state holds.
//
fn stream_base_state(rt: *Runtime, state: Value) []i32 {
    const typed = node_shared.state_get(rt, state, "streamBaseState") catch unreachable;
    const bytes = view_bytes(rt, typed).?;
    const start: [*]i32 = @ptrCast(@alignCast(bytes.ptr));
    return start[0..stream_base_state_count];
}

//
// The bytes of a session's fields Uint8Array, SessionJSFields.
//
fn js_fields(session: *Session) []u8 {
    const bytes = view_bytes(session.rt, session.fields).?;
    assert(bytes.len == fields_byte_length);
    return bytes;
}

fn js_field_u32(session: *Session, offset: usize) u32 {
    const bytes = js_fields(session);
    return std.mem.readInt(u32, bytes[offset..][0..4], @import("builtin").cpu.arch.endian());
}

fn js_bitfield_has(session: *Session, bit: u5) bool {
    return js_fields(session)[field_bitfield] & (@as(u8, 1) << @intCast(bit)) != 0;
}

//
// Latin-1 bytes of a string, as StringBytes::Write with LATIN1 and WriteOneByte give
// them: each unit's low byte. The caller frees the list.
//
fn latin1_bytes(rt: *Runtime, value: Value) std.ArrayList(u8) {
    assert(value_module.is_string(value));
    const gpa = runtime_state.system_allocator(rt);
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    var bytes: std.ArrayList(u8) = .empty;
    bytes.resize(gpa, length) catch net.out_of_memory(rt);
    const written = node_buffer.encode(units, .latin1, bytes.items);
    assert(written == length);
    return bytes;
}

// -----------------------------------------------------------------------------------
// Callback scopes and MakeCallback.
// -----------------------------------------------------------------------------------

//
// The depth of the callback scopes open now, as Environment's async_callback_scope_depth.
//
fn scope_depth(rt: *Runtime, state: Value) u32 {
    const value = node_shared.state_get(rt, state, "http2ScopeDepth") catch unreachable;
    if (!value_module.is_number(value)) {
        return 0;
    }
    return @intFromFloat(value_module.to_number_unchecked(value));
}

fn set_scope_depth(rt: *Runtime, state: Value, depth: u32) void {
    node_shared.state_set(rt, state, "http2ScopeDepth", int_value(depth));
}

//
// Keeps the first exception a callback threw, to throw on when the binding returns.
//
fn keep_exception(rt: *Runtime, state: Value, thrown: Value) void {
    const held = node_shared.state_get(rt, state, "http2HasPendingException") catch unreachable;
    if (held == true_value) {
        return;
    }
    node_shared.state_set(rt, state, "http2HasPendingException", true_value);
    node_shared.state_set(rt, state, "http2PendingException", thrown);
}

//
// Throws the exception a callback threw, if any, now the binding returns to its caller.
//
fn rethrow_pending(rt: *Runtime, state: Value) Thrown!void {
    const held = node_shared.state_get(rt, state, "http2HasPendingException") catch unreachable;
    if (held != true_value) {
        return;
    }
    const thrown = try node_shared.state_get(rt, state, "http2PendingException");
    node_shared.state_set(rt, state, "http2HasPendingException", false_value);
    node_shared.state_set(rt, state, "http2PendingException", undefined_value);
    return runtime_state.throw_value(rt, thrown);
}

//
// Closes a callback scope opened at depth zero: runs the tick queue and the microtasks,
// as InternalCallbackScope::Close does for the outermost scope.
//
fn close_outer_scope(rt: *Runtime, state: Value) void {
    switch (event_loop.drain_microtasks(rt)) {
        .completed => {},
        .uncaught => |thrown| keep_exception(rt, state, thrown),
        // The event loop reports an unhandled rejection after the poll hook returns.
        .unhandled_rejection => {},
    }
}

//
// AsyncWrap::MakeCallback: calls `callee` with `this` and `arguments` in a callback
// scope, and returns what it returned, or null when it threw (an empty MaybeLocal). The
// exception is kept for the binding to throw on.
//
fn make_callback(rt: *Runtime, state: Value, callee: Value, this: Value, arguments: []const Value) ?Value {
    if (!net.is_function(callee)) {
        return null;
    }
    const depth = scope_depth(rt, state);
    set_scope_depth(rt, state, depth + 1);
    const result = function.call(rt, callee, this, arguments) catch blk: {
        keep_exception(rt, state, promise.take_exception(rt));
        break :blk null;
    };
    set_scope_depth(rt, state, depth);
    if (depth == 0) {
        close_outer_scope(rt, state);
    }
    return result;
}

//
// MakeCallback(name, ...): calls the function `object` holds under `name`, as
// AsyncWrap::MakeCallback(symbol) does; nothing when it holds none.
//
fn make_named_callback(rt: *Runtime, state: Value, target: Value, name: []const u8, arguments: []const Value) ?Value {
    const callee = node_shared.property(rt, target, name) catch {
        keep_exception(rt, state, promise.take_exception(rt));
        return null;
    };
    return make_callback(rt, state, callee, target, arguments);
}

//
// Calls the session callback setCallbackFunctions stored under `name` with the handle
// `this`, as env->http2session_on_*_function() is called through MakeCallback.
//
fn make_session_callback(rt: *Runtime, state: Value, name: []const u8, this: Value, arguments: []const Value) ?Value {
    const callee = node_shared.state_get(rt, state, name) catch unreachable;
    return make_callback(rt, state, callee, this, arguments);
}

//
// Wraps a binding method: JavaScript called it, so a callback scope is open below it and
// the callbacks it makes run no ticks, and the exception a callback threw is thrown on
// to the caller when it returns.
//
fn js_method(comptime body: define.NativeBody) define.NativeBody {
    return struct {
        fn run(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call);
            const depth = scope_depth(rt, state);
            set_scope_depth(rt, state, depth + 1);
            const result = body(rt, call);
            set_scope_depth(rt, state, depth);
            try rethrow_pending(rt, state);
            return result;
        }
    }.run;
}

//
// Queues a native immediate, env()->SetImmediate: `body` runs with `held` in the second
// slot of its function and the state in the first, inside a callback scope, as node runs
// native immediates.
//
fn set_immediate(rt: *Runtime, state: Value, comptime body: define.NativeBody, held: Value) void {
    const made = define.create_function(rt, immediate_body(body), text(rt, "http2Immediate"), 0);
    define.slots_of(made)[0] = state;
    define.slots_of(made)[1] = held;
    _ = event_loop.queue_immediate(rt, made, array.create_array_from(rt, &.{}));
}

//
// Runs a native immediate's body in a callback scope, then the ticks and microtasks the
// scope's close runs, and throws on what a callback threw.
//
fn immediate_body(comptime body: define.NativeBody) define.NativeBody {
    return struct {
        fn run(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call);
            const depth = scope_depth(rt, state);
            set_scope_depth(rt, state, depth + 1);
            const result = body(rt, call);
            set_scope_depth(rt, state, depth);
            if (depth == 0) {
                close_outer_scope(rt, state);
            }
            try rethrow_pending(rt, state);
            return result;
        }
    }.run;
}

//
// The value a native immediate holds.
//
fn immediate_held(call: *const NativeCall) Value {
    return define.slots_of(call.callee)[1];
}

//
// Runs work that came from the event loop rather than from JavaScript, such as a socket
// read: callbacks it makes at depth zero run the ticks themselves; then the exception a
// callback threw is thrown on to the poll hook.
//
fn finish_loop_entry(rt: *Runtime, state: Value) Thrown!void {
    try rethrow_pending(rt, state);
}

// -----------------------------------------------------------------------------------
// Http2Scope.
// -----------------------------------------------------------------------------------

//
// Http2Scope's constructor: opens the scope unless one is open further down the stack or
// a write is scheduled; returns whether it opened one.
//
fn scope_enter(session: *Session) bool {
    if (session.is_flag(session_state_has_scope) or session.is_flag(session_state_write_scheduled)) {
        return false;
    }
    session.set_flag(session_state_has_scope, true);
    return true;
}

//
// Http2Scope's destructor: closes the scope and schedules a write if nghttp2 wants one.
//
fn scope_exit(session: *Session, entered: bool) void {
    if (!entered) {
        return;
    }
    session.set_flag(session_state_has_scope, false);
    if (!session.is_flag(session_state_write_scheduled)) {
        maybe_schedule_write(session);
    }
}

// -----------------------------------------------------------------------------------
// Session memory, streams and the socket.
// -----------------------------------------------------------------------------------

fn increment_session_memory(session: *Session, amount: u64) void {
    session.current_session_memory += amount;
}

fn decrement_session_memory(session: *Session, amount: u64) void {
    assert(amount <= session.current_session_memory);
    session.current_session_memory -= amount;
}

fn increment_queued_outbound_memory(session: *Session, amount: u64) void {
    session.queued_outbound_memory += amount;
    increment_session_memory(session, amount);
}

fn decrement_queued_outbound_memory(session: *Session, amount: u64) void {
    assert(amount <= session.queued_outbound_memory);
    session.queued_outbound_memory -= amount;
    decrement_session_memory(session, amount);
}

//
// current_session_memory(): the session's own memory, nghttp2's and the outgoing storage.
//
fn current_session_memory(session: *const Session) u64 {
    var total = session.current_session_memory + sizeof_http2_session;
    total += session.current_nghttp2_memory;
    total += session.outgoing_storage.items.len;
    return total;
}

//
// has_available_session_memory(amount, exclude_outbound).
//
fn has_available_session_memory(session: *const Session, amount: u64, exclude_outbound: bool) bool {
    var memory = current_session_memory(session);
    if (exclude_outbound) {
        assert(session.queued_outbound_memory <= memory);
        memory -= session.queued_outbound_memory;
    }
    return memory + amount <= session.max_session_memory;
}

//
// FindStream: the stream of `id` the session tracks, or null.
//
fn find_stream(session: *Session, id: i32) ?*Stream {
    return session.streams.get(id);
}

//
// CanAddStream: fewer streams than SETTINGS_MAX_CONCURRENT_STREAMS allows, and memory for
// one more.
//
fn can_add_stream(session: *Session) bool {
    const max_concurrent = session.ng.?.get_local_settings(nghttp2.settings_max_concurrent_streams);
    const max_size: usize = max_concurrent;
    return session.streams.count() < max_size and
        has_available_session_memory(session, sizeof_http2_stream, false);
}

//
// AddStream: tracks a new stream, counting it in the statistics and the session memory.
//
fn add_stream(session: *Session, stream: *Stream) void {
    const rt = session.rt;
    session.statistics.stream_count += 1;
    assert(session.statistics.stream_count >= 0);
    session.streams.put(session.gpa, stream.id, stream) catch net.out_of_memory(rt);
    const map = net.field(rt, session.record, "streams");
    _ = node_shared.call_map(rt, map, "set", &.{ int_value(stream.id), stream.handle }) catch unreachable;
    const size = session.streams.count();
    if (size > session.statistics.max_concurrent_streams) {
        session.statistics.max_concurrent_streams = size;
    }
    increment_session_memory(session, sizeof_http2_stream);
}

//
// RemoveStream: stops tracking the stream of `id` and releases the memory its headers and
// unconsumed DATA held, then restarts reading if that lets the session go on. Returns the
// stream, or null when the session did not track it.
//
fn remove_stream(session: *Session, id: i32) ?*Stream {
    const rt = session.rt;
    if (session.streams.count() == 0) {
        return null;
    }
    const stream = find_stream(session, id);
    if (stream) |found| {
        _ = session.streams.remove(id);
        const map = net.field(rt, session.record, "streams");
        _ = node_shared.call_map(rt, map, "delete", &.{int_value(id)}) catch unreachable;
        clear_headers(found);
        if (found.current_headers_length > 0) {
            decrement_session_memory(session, found.current_headers_length);
            found.current_headers_length = 0;
        }
        if (found.retained_headers_length > 0) {
            decrement_session_memory(session, found.retained_headers_length);
            found.retained_headers_length = 0;
        }
        if (found.inbound_consumed_data_memory > 0) {
            decrement_session_memory(session, found.inbound_consumed_data_memory);
            session.inbound_queued_data_memory -= found.inbound_consumed_data_memory;
            found.inbound_consumed_data_memory = 0;
        }
        found.inbound_consumed_data = 0;
        found.inbound_consumed_data_while_paused = 0;
        found.inbound_data_chunks.clearRetainingCapacity();
        decrement_session_memory(session, sizeof_http2_stream);
    }
    maybe_start_reading(session);
    return stream;
}

//
// The holder of the socket the session consumes, its StreamBase stream_, or null when it
// consumes none or the socket's handle is closed (the TCPWrap is gone).
//
fn socket_holder(session: *Session) ?Value {
    const holder = net.field(session.rt, session.record, "holder");
    if (!value_module.is_object(holder)) {
        return null;
    }
    if (net.field_bool(session.rt, holder, "closed")) {
        return null;
    }
    return holder;
}

//
// stream_->IsClosing(): the socket's handle is closing or closed.
//
fn socket_is_closing(session: *Session) bool {
    return socket_holder(session) == null;
}

//
// stream_->ReadStart() and ReadStop(): the socket's reading, which the poll hook serves.
//
fn socket_read_start(session: *Session) void {
    const holder = socket_holder(session) orelse return;
    net.set_field_bool(session.rt, holder, "wantRead", true);
}

fn socket_read_stop(session: *Session) void {
    const holder = socket_holder(session) orelse return;
    net.set_field_bool(session.rt, holder, "wantRead", false);
}

//
// stream_->RemoveStreamListener(this): the session no longer consumes the socket, whose
// reads go to its own JavaScript again.
//
fn remove_stream_listener(session: *Session) void {
    const rt = session.rt;
    const holder = net.field(rt, session.record, "holder");
    if (value_module.is_object(holder)) {
        if (net.field(rt, holder, "consumer") == session.record) {
            net.set_field(rt, holder, "consumer", undefined_value);
        }
    }
    net.set_field(rt, session.record, "holder", undefined_value);
}

//
// The outcome of a write to the socket, StreamWriteResult's async and err.
//
const WriteResult = struct { is_async: bool, err: i32 };

//
// underlying_stream()->Write(bufs, count): StreamBase::Write counts the bytes as the
// socket's bytesWritten, and LibuvStreamWrap writes what the socket takes now
// (DoTryWrite, uv_try_write) and leaves the rest for the poll hook to write when the
// socket is writable (DoWrite, uv_write), which makes the write asynchronous.
//
fn socket_write(session: *Session, bytes: []const u8) WriteResult {
    const rt = session.rt;
    const holder = net.field(rt, session.record, "holder");
    assert(value_module.is_object(holder));
    const written = net.field_number(rt, holder, "bytesWritten") + @as(f64, @floatFromInt(bytes.len));
    net.set_field_number(rt, holder, "bytesWritten", written);
    const handle: i64 = @intFromFloat(net.field_number(rt, holder, "handle"));
    if (net.field_bool(rt, holder, "closed") or handle < 0) {
        return .{ .is_async = false, .err = uv(rt, linux_ebadf) };
    }
    assert(!value_module.is_object(net.field(rt, holder, "consumerChunk")));
    var offset: usize = 0;
    if (net.field_bool(rt, holder, "connected") and bytes.len > 0) {
        const sent = platform_module.socket_write(&rt.platform, handle, bytes);
        if (sent < 0) {
            if (net.errno_number(rt, @intCast(-sent)) != 11) {
                return .{ .is_async = false, .err = udp_wrap.platform_code(rt, sent) };
            }
        } else {
            offset = @intCast(sent);
            if (sent > 0) {
                net.kqueue_note_written(rt, holder);
            }
        }
    }
    if (offset == bytes.len) {
        return .{ .is_async = false, .err = 0 };
    }
    net.set_field(rt, holder, "consumerChunk", make_array_buffer(rt, bytes[offset..]));
    net.set_field_number(rt, holder, "consumerOffset", 0);
    return .{ .is_async = true, .err = 0 };
}

//
// Writes what the socket takes of the bytes a consuming session left in `holder`, when the
// poll hook finds the socket writable, and reports the write done when they are all
// written, as libuv's uv__write and its callback do.
//
pub fn socket_consumer_flush(rt: *Runtime, holder: Value) Thrown!void {
    const chunk = net.field(rt, holder, "consumerChunk");
    if (!value_module.is_object(chunk)) {
        return;
    }
    if (!net.field_bool(rt, holder, "connected") or net.field_bool(rt, holder, "closed")) {
        return;
    }
    const bytes = array_buffer_bytes(chunk);
    const offset: usize = @intFromFloat(net.field_number(rt, holder, "consumerOffset"));
    assert(offset < bytes.len);
    const handle: i64 = @intFromFloat(net.field_number(rt, holder, "handle"));
    const sent = platform_module.socket_write(&rt.platform, handle, bytes[offset..]);
    if (sent < 0) {
        if (net.errno_number(rt, @intCast(-sent)) == 11) {
            return;
        }
        net.set_field(rt, holder, "consumerChunk", undefined_value);
        return socket_consumer_written(rt, holder, udp_wrap.platform_code(rt, sent));
    }
    if (sent > 0) {
        net.kqueue_note_written(rt, holder);
    }
    const next = offset + @as(usize, @intCast(sent));
    if (next < bytes.len) {
        net.set_field_number(rt, holder, "consumerOffset", @floatFromInt(next));
        return;
    }
    net.set_field(rt, holder, "consumerChunk", undefined_value);
    return socket_consumer_written(rt, holder, 0);
}

//
// The socket's handle closed with a consuming session's write still pending: libuv cancels
// the write, calling its callback with UV_ECANCELED in a later phase of the loop.
//
pub fn socket_consumer_closed(rt: *Runtime, holder: Value) Thrown!void {
    if (!value_module.is_object(net.field(rt, holder, "consumerChunk"))) {
        return;
    }
    net.set_field(rt, holder, "consumerChunk", undefined_value);
    const consumer = net.field(rt, holder, "consumer");
    if (!value_module.is_object(consumer)) {
        return;
    }
    const state = net.field(rt, consumer, "state");
    set_immediate(rt, state, cancelled_write_body, holder);
}

//
// The immediate socket_consumer_closed queues: reports the write cancelled.
//
fn cancelled_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = immediate_held(call);
    const consumer = net.field(rt, holder, "consumer");
    if (!value_module.is_object(consumer)) {
        return undefined_value;
    }
    on_stream_after_write(session_of_record(rt, consumer), uv(rt, linux_ecanceled));
    return undefined_value;
}

//
// The socket finished a consuming session's write: Http2Session::OnStreamAfterWrite, then
// the exception a callback threw is thrown on to the poll hook.
//
pub fn socket_consumer_written(rt: *Runtime, holder: Value, status: i32) Thrown!void {
    const consumer = net.field(rt, holder, "consumer");
    if (!value_module.is_object(consumer)) {
        return;
    }
    const session = session_of_record(rt, consumer);
    on_stream_after_write(session, status);
    return finish_loop_entry(rt, session.state);
}

//
// The socket read `bytes` for a consuming session: Http2Session::OnStreamRead, then the
// exception a callback threw is thrown on to the poll hook.
//
pub fn socket_consumer_read(rt: *Runtime, holder: Value, bytes: []const u8) Thrown!void {
    const consumer = net.field(rt, holder, "consumer");
    assert(value_module.is_object(consumer));
    const session = session_of_record(rt, consumer);
    on_stream_read(session, bytes);
    return finish_loop_entry(rt, session.state);
}

// -----------------------------------------------------------------------------------
// Outgoing data.
// -----------------------------------------------------------------------------------

//
// Makes the record of one buffer of a write, NgHttp2StreamWrite: the WriteWrap to complete
// once it is written (`req`, or null), the WriteWrap that owns the bytes, the stream it
// belongs to on the socket, the stream the WriteWrap was made by, and the bytes: `length`
// bytes from `offset` of the view `buffer`, or of the session's outgoing storage when
// `buffer` is null.
//
fn make_write(rt: *Runtime, req: Value, owner: Value, req_stream: Value, buffer: Value, offset: usize, length: usize) Value {
    const made = net.make_record(rt);
    net.set_field(rt, made, "req", req);
    net.set_field(rt, made, "owner", owner);
    net.set_field(rt, made, "stream", undefined_value);
    net.set_field(rt, made, "reqStream", req_stream);
    net.set_field(rt, made, "buffer", buffer);
    net.set_field_number(rt, made, "offset", @floatFromInt(offset));
    net.set_field_number(rt, made, "length", @floatFromInt(length));
    return made;
}

fn write_length(rt: *Runtime, write: Value) usize {
    return @intFromFloat(net.field_number(rt, write, "length"));
}

fn write_offset(rt: *Runtime, write: Value) usize {
    return @intFromFloat(net.field_number(rt, write, "offset"));
}

//
// The bytes a write record names that live in a view.
//
fn write_bytes(rt: *Runtime, write: Value) []const u8 {
    const buffer = net.field(rt, write, "buffer");
    const all = view_bytes(rt, buffer) orelse array_buffer_bytes(buffer);
    const offset = write_offset(rt, write);
    const length = write_length(rt, write);
    return all[offset..][0..length];
}

//
// PushOutgoingBuffer: queues a write for the socket.
//
fn push_outgoing_buffer(session: *Session, write: Value) void {
    const rt = session.rt;
    session.outgoing_length += write_length(rt, write);
    const outgoing = net.field(rt, session.record, "outgoing");
    _ = node_shared.array_push(rt, outgoing, write) catch unreachable;
}

//
// CopyDataIntoOutgoing: copies bytes nghttp2 gave into the session's outgoing storage and
// queues them.
//
fn copy_data_into_outgoing(session: *Session, bytes: []const u8) void {
    const rt = session.rt;
    session.outgoing_storage.appendSlice(session.gpa, bytes) catch net.out_of_memory(rt);
    push_outgoing_buffer(session, make_write(rt, null_value, null_value, undefined_value, null_value, 0, bytes.len));
}

//
// WriteWrap::Done(status): StreamReq::Done, which tells the listeners of the stream the
// request was made by (EmitAfterWrite); ReportWritesToJSStreamListener calls the
// request's oncomplete with the status, the stream handle and no error, or, when no
// oncomplete is attached yet, records the status as writeStatus for JavaScript to replay.
//
fn write_wrap_done(rt: *Runtime, state: Value, req: Value, req_stream: Value, status: i32) void {
    const oncomplete = node_shared.property(rt, req, "oncomplete") catch {
        keep_exception(rt, state, promise.take_exception(rt));
        return;
    };
    if (!net.is_function(oncomplete)) {
        node_shared.set_property(rt, req, "writeStatus", int_value(status)) catch {
            keep_exception(rt, state, promise.take_exception(rt));
        };
        return;
    }
    _ = make_callback(rt, state, oncomplete, req, &.{ int_value(status), req_stream, undefined_value });
}

//
// ClearOutgoing: ends the sending state, completes the writes that were on the socket,
// clears the storage, then sends the RST_STREAM frames that waited for the write.
//
fn clear_outgoing(session: *Session, status: i32) void {
    _ = status;
    const rt = session.rt;
    assert(session.is_flag(session_state_sending));
    session.set_flag(session_state_sending, false);
    const outgoing = net.field(rt, session.record, "outgoing");
    const count = node_shared.array_length(rt, outgoing) catch unreachable;
    if (count > 0) {
        session.outgoing_storage.clearRetainingCapacity();
        session.outgoing_length = 0;
        net.set_field(rt, session.record, "outgoing", node_shared.make_array(rt));
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const write = node_shared.array_at(rt, outgoing, index) catch unreachable;
            const req = net.field(rt, write, "req");
            if (value_module.is_object(req)) {
                // node passes 0 here, not the write's status (its TODO).
                write_wrap_done(rt, session.state, req, net.field(rt, write, "reqStream"), 0);
            }
        }
    }
    if (session.pending_rst_streams.items.len > 0) {
        var current = session.pending_rst_streams;
        session.pending_rst_streams = .empty;
        defer current.deinit(session.gpa);
        _ = send_pending_data(session);
        for (current.items) |stream_id| {
            if (find_stream(session, stream_id)) |stream| {
                flush_rst_stream(stream);
            }
        }
    }
}

//
// SendPendingData: gathers what nghttp2 has to send and writes it to the socket. Returns
// non-zero when a send is already under way further up the stack.
//
fn send_pending_data(session: *Session) u8 {
    const rt = session.rt;
    if (session.is_destroyed()) {
        return 0;
    }
    session.set_flag(session_state_write_scheduled, false);
    if (session.is_flag(session_state_sending)) {
        return 1;
    }
    session.set_flag(session_state_sending, true);
    const outgoing_before = net.field(rt, session.record, "outgoing");
    assert(node_shared.array_length(rt, outgoing_before) catch unreachable == 0);
    assert(session.outgoing_storage.items.len == 0);
    // Part one: gather what nghttp2 serializes.
    while (true) {
        var source: []const u8 = &.{};
        const length = session.ng.?.mem_send(&source);
        assert(length != nghttp2.err_nomem);
        if (length <= 0) {
            break;
        }
        copy_data_into_outgoing(session, source[0..@intCast(length)]);
    }
    if (socket_holder(session) == null) {
        // nghttp2_session_mem_send closes the streams of a torn-down socket, so it runs
        // even with no socket.
        clear_outgoing(session, uv(rt, linux_ecanceled));
        return 0;
    }
    // Part two: pass the data to the socket.
    const outgoing = net.field(rt, session.record, "outgoing");
    const count = node_shared.array_length(rt, outgoing) catch unreachable;
    if (count == 0) {
        clear_outgoing(session, 0);
        return 0;
    }
    var gathered: std.ArrayList(u8) = .empty;
    defer gathered.deinit(session.gpa);
    var offset: usize = 0;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const write = node_shared.array_at(rt, outgoing, index) catch unreachable;
        const length = write_length(rt, write);
        session.statistics.data_sent += length;
        if (net.field(rt, write, "buffer") == null_value) {
            gathered.appendSlice(session.gpa, session.outgoing_storage.items[offset..][0..length]) catch net.out_of_memory(rt);
            offset += length;
        } else {
            gathered.appendSlice(session.gpa, write_bytes(rt, write)) catch net.out_of_memory(rt);
        }
    }
    session.chunks_sent_since_last_write += 1;
    assert(!session.is_flag(session_state_write_in_progress));
    session.set_flag(session_state_write_in_progress, true);
    const result = socket_write(session, gathered.items);
    if (!result.is_async) {
        session.set_flag(session_state_write_in_progress, false);
        clear_outgoing(session, result.err);
        maybe_notify_graceful_close_complete(session);
    }
    maybe_stop_reading(session);
    // nghttp2 tore the session down itself while it serialized (OnFrameSent saw its
    // GOAWAY, or it no longer wants to read or write with streams still open).
    if (session.internal_goaway_sent or has_streams_abandoned_by_nghttp2(session)) {
        session.internal_goaway_sent = false;
        if (!session.is_flag(session_state_closing) and !session.is_destroyed()) {
            _ = make_session_callback(rt, session.state, "http2SessionOnError", session.handle, &.{int_value(nghttp2.err_proto)});
        }
    }
    return 0;
}

//
// MaybeScheduleWrite: when nghttp2 wants to write, schedules a SendPendingData for the
// next turn of the loop, once.
//
fn maybe_schedule_write(session: *Session) void {
    assert(!session.is_flag(session_state_write_scheduled));
    const ng = session.ng orelse return;
    if (ng.want_write()) {
        session.set_flag(session_state_write_scheduled, true);
        set_immediate(session.rt, session.state, scheduled_write_body, session.record);
    }
}

//
// The scheduled write: sends the pending data unless the session is gone or the write
// was made early, in a callback scope of its own.
//
fn scheduled_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = session_of_record(rt, immediate_held(call));
    if (session.ng == null or !session.is_flag(session_state_write_scheduled)) {
        return undefined_value;
    }
    _ = send_pending_data(session);
    return undefined_value;
}

//
// HasPendingData: nghttp2 wants to read or write.
//
fn has_pending_data(session: *Session) bool {
    const ng = session.ng.?;
    return ng.want_write() or ng.want_read();
}

//
// HasStreamsAbandonedByNghttp2: nghttp2 wants neither to read nor to write while streams
// the session tracks are still open.
//
fn has_streams_abandoned_by_nghttp2(session: *Session) bool {
    if (has_pending_data(session)) {
        return false;
    }
    var iterator = session.streams.valueIterator();
    while (iterator.next()) |stream| {
        if (!stream.*.is_closed() and !stream.*.is_destroyed()) {
            return true;
        }
    }
    return false;
}

//
// IsFlushingBeforeClose: a graceful close is under way, nghttp2 no longer reads and it
// still has frames to write.
//
fn is_flushing_before_close(session: *Session) bool {
    const ng = session.ng.?;
    return session.graceful_close_initiated and !ng.want_read() and
        (ng.want_write() or session.is_flag(session_state_write_in_progress));
}

//
// MaybeStopReading: stops reading the socket while flushing before a graceful close, or
// while the inbound DATA held exceeds the memory budget.
//
fn maybe_stop_reading(session: *Session) void {
    if (net.field(session.rt, session.record, "holder") == undefined_value) {
        return;
    }
    if (session.is_flag(session_state_reading_stopped) or session.is_flag(session_state_closing)) {
        return;
    }
    if (is_flushing_before_close(session) or
        session.inbound_queued_data_memory >= session.max_session_memory)
    {
        session.set_flag(session_state_reading_stopped, true);
        socket_read_stop(session);
    }
}

//
// MaybeStartReading: restarts reading once the session can make progress again.
//
fn maybe_start_reading(session: *Session) void {
    if (net.field(session.rt, session.record, "holder") == undefined_value) {
        return;
    }
    if (!session.is_flag(session_state_reading_stopped) or session.is_flag(session_state_closing) or session.is_destroyed()) {
        return;
    }
    if (!is_flushing_before_close(session) and !session.is_flag(session_state_write_in_progress) and
        session.inbound_queued_data_memory < session.max_session_memory)
    {
        session.set_flag(session_state_reading_stopped, false);
        socket_read_start(session);
    }
}

//
// OnStreamAfterWrite: the socket wrote what SendPendingData gave it; completes the writes
// and goes on, or finishes a destroyed session.
//
fn on_stream_after_write(session: *Session, status: i32) void {
    const rt = session.rt;
    maybe_notify_graceful_close_complete(session);
    assert(session.is_flag(session_state_write_in_progress));
    session.set_flag(session_state_write_in_progress, false);
    clear_outgoing(session, status);
    maybe_start_reading(session);
    if (session.is_destroyed()) {
        _ = make_named_callback(rt, session.state, session.handle, "ondone", &.{});
        if (socket_holder(session) != null) {
            // Start reading again to see the other end finish.
            session.set_flag(session_state_reading_stopped, false);
            socket_read_start(session);
        }
        return;
    }
    if (!session.is_flag(session_state_write_scheduled) and !session.is_destroyed()) {
        maybe_schedule_write(session);
    }
}

//
// MaybeNotifyGracefulCloseComplete: during a graceful close, once nghttp2 wants neither to
// read nor to write, calls the handle's ongracefulclosecomplete.
//
fn maybe_notify_graceful_close_complete(session: *Session) void {
    if (!session.graceful_close_initiated or session.internal_goaway_sent) {
        return;
    }
    const ng = session.ng orelse return;
    if (!ng.want_write() and !ng.want_read()) {
        _ = make_named_callback(session.rt, session.state, session.handle, "ongracefulclosecomplete", &.{});
    }
}

// -----------------------------------------------------------------------------------
// Reading.
// -----------------------------------------------------------------------------------

//
// Http2Session::OnStreamRead: feeds a chunk the socket read to nghttp2.
//
fn on_stream_read(session: *Session, bytes: []const u8) void {
    const rt = session.rt;
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    if (bytes.len == 0) {
        return;
    }
    if (session.receive_aborted or socket_is_closing(session)) {
        return;
    }
    session.statistics.data_received += bytes.len;
    assert(session.stream_buf == null);
    increment_session_memory(session, bytes.len);
    // The chunk becomes the ArrayBuffer DATA frames are emitted as slices of.
    const buffer = make_array_buffer(rt, bytes);
    net.set_field(rt, session.record, "streamBufAb", buffer);
    session.stream_buf = array_buffer_bytes(buffer);
    consume_http2_data(session);
    maybe_stop_reading(session);
}

//
// ConsumeHTTP2Data: hands the current chunk to nghttp2, which calls the callbacks, then
// finishes a close deferred while it ran, sends what it queued, and reports a fatal error.
//
fn consume_http2_data(session: *Session) void {
    const rt = session.rt;
    const chunk = session.stream_buf.?;
    session.custom_recv_error_code = null;
    session.set_flag(session_state_receiving, true);
    const result = session.ng.?.mem_recv(chunk);
    session.set_flag(session_state_receiving, false);
    assert(result != nghttp2.err_nomem);
    assert(session.custom_recv_error_code == null or result < 0);
    decrement_session_memory(session, chunk.len);
    net.set_field(rt, session.record, "streamBufAb", undefined_value);
    session.stream_buf = null;
    maybe_finish_pending_close(session);
    if (session.receive_aborted) {
        return;
    }
    if (result >= 0 and !session.is_destroyed()) {
        _ = send_pending_data(session);
    }
    if (result < 0) {
        var code = null_value;
        if (session.custom_recv_error_code) |custom| {
            code = text(rt, custom);
        }
        _ = make_session_callback(rt, session.state, "http2SessionOnError", session.handle, &.{ int_value(result), code });
    }
}

// -----------------------------------------------------------------------------------
// Closing.
// -----------------------------------------------------------------------------------

//
// Http2Session::Close: closes the session, or defers the close while nghttp2 is receiving.
//
fn close_session(session: *Session, code: u32, socket_closed: bool) void {
    if (session.is_flag(session_state_closing)) {
        return;
    }
    session.set_flag(session_state_closing, true);
    if (session.is_flag(session_state_receiving)) {
        session.set_flag(session_state_close_pending, true);
        session.pending_close_code = code;
        session.pending_close_socket_closed = socket_closed;
        return;
    }
    finish_close(session, code, socket_closed);
}

//
// FinishClose: stops reading, sends a closing GOAWAY unless the socket is closed, marks the
// session destroyed, calls ondone unless a write is in flight, and cancels the pings.
//
fn finish_close(session: *Session, code: u32, socket_closed: bool) void {
    const rt = session.rt;
    assert(session.is_flag(session_state_closing));
    if (net.field(rt, session.record, "holder") != undefined_value) {
        session.set_flag(session_state_reading_stopped, true);
        socket_read_stop(session);
    }
    if (!socket_closed) {
        const result = session.ng.?.terminate_session(code);
        assert(result == 0);
        _ = send_pending_data(session);
    } else if (net.field(rt, session.record, "holder") != undefined_value) {
        // The socket's own JavaScript hears what happens on it from now on.
        remove_stream_listener(session);
    }
    session.set_flag(session_state_closed, true);
    // A write in flight makes the callback in OnStreamAfterWrite.
    if (!session.is_flag(session_state_write_in_progress) or net.field(rt, session.record, "holder") == undefined_value) {
        _ = make_named_callback(rt, session.state, session.handle, "ondone", &.{});
        if (socket_holder(session) != null) {
            session.set_flag(session_state_reading_stopped, false);
            socket_read_start(session);
        }
    }
    // Outstanding pings are cancelled on the next turn of the loop.
    while (pop_ping(session)) |ping| {
        set_immediate(rt, session.state, cancelled_ping_body, ping);
    }
    session.statistics.end_time = hrtime(rt);
}

//
// The immediate that tells a cancelled ping's callback it was not acknowledged.
//
fn cancelled_ping_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const ping = immediate_held(call);
    ping_done(rt, node_shared.state_of(call), null, ping, false, null);
    return undefined_value;
}

//
// MaybeFinishPendingClose: finishes a close Close deferred while nghttp2 was receiving.
//
fn maybe_finish_pending_close(session: *Session) void {
    if (!session.is_flag(session_state_close_pending) or session.is_destroyed()) {
        return;
    }
    session.set_flag(session_state_close_pending, false);
    finish_close(session, session.pending_close_code, session.pending_close_socket_closed);
}

// -----------------------------------------------------------------------------------
// The nghttp2 callbacks.
// -----------------------------------------------------------------------------------

//
// The callbacks node sets in Http2Session::Callbacks; select_padding only when the
// session has a padding strategy.
//
const callbacks_without_padding = nghttp2.Callbacks{
    .on_begin_frame = on_begin_frame,
    .on_begin_headers = on_begin_headers_callback,
    .on_header = on_header_callback,
    .on_frame_recv = on_frame_receive,
    .on_stream_close = on_stream_close,
    .on_data_chunk_recv = on_data_chunk_received,
    .on_frame_not_send = on_frame_not_sent,
    .on_invalid_header = on_invalid_header,
    .error_callback2 = on_nghttp_error,
    .send_data = on_send_data,
    .on_invalid_frame_recv = on_invalid_frame,
    .on_frame_send = on_frame_sent,
};

const callbacks_with_padding = blk: {
    var made = callbacks_without_padding;
    made.select_padding = on_select_padding;
    break :blk made;
};

fn session_of_user_data(user_data: ?*anyopaque) *Session {
    return @ptrCast(@alignCast(user_data.?));
}

//
// GetFrameID: the promised stream of a PUSH_PROMISE, else the frame's stream.
//
fn frame_id(frame: *const nghttp2.Frame) i32 {
    if (frame.hd.type == nghttp2.frame_push_promise) {
        return frame.payload.push_promise.promised_stream_id;
    }
    return frame.hd.stream_id;
}

//
// The header category of a HEADERS frame, frame->headers.cat. A PUSH_PROMISE has none of
// its own, and node reads the union's bytes there; its promised stream's category is set
// by the HEADERS that follow, so HCAT_REQUEST stands for it here.
//
fn frame_category(frame: *const nghttp2.Frame) nghttp2.HeadersCategory {
    return switch (frame.payload) {
        .headers => |headers| headers.cat,
        else => .request,
    };
}

//
// OnBeginFrame: stops processing input once the socket is closing.
//
fn on_begin_frame(handle: *nghttp2.Session, hd: *const nghttp2.FrameHd, user_data: ?*anyopaque) i32 {
    _ = handle;
    _ = hd;
    const session = session_of_user_data(user_data);
    if (net.field(session.rt, session.record, "holder") == undefined_value or socket_is_closing(session)) {
        session.receive_aborted = true;
        return nghttp2.err_callback_failure;
    }
    return 0;
}

//
// OnBeginHeadersCallback: makes the stream a new HEADERS block opens, refusing it when the
// session is closing or full, or starts a new block of headers on a known stream.
//
fn on_begin_headers_callback(handle: *nghttp2.Session, frame: *const nghttp2.Frame, user_data: ?*anyopaque) i32 {
    _ = handle;
    const session = session_of_user_data(user_data);
    const id = frame_id(frame);
    const found = find_stream(session, id);
    if (found == null) {
        // A Close deferred while receiving: refuse the stream, as its JavaScript side
        // would never be made.
        if (session.is_flag(session_state_closing)) {
            _ = session.ng.?.submit_rst_stream(nghttp2.flag_none, id, nghttp2.refused_stream);
            return nghttp2.err_temporal_callback_failure;
        }
        if (!can_add_stream(session) or new_stream(session, id, frame_category(frame), 0) == null) {
            const rejected = session.rejected_stream_count;
            session.rejected_stream_count += 1;
            if (rejected > js_field_u32(session, field_max_rejected_streams)) {
                return nghttp2.err_callback_failure;
            }
            _ = session.ng.?.submit_rst_stream(nghttp2.flag_none, id, nghttp2.enhance_your_calm);
            return nghttp2.err_temporal_callback_failure;
        }
        session.rejected_stream_count = 0;
    } else if (!found.?.is_destroyed()) {
        start_headers(found.?, frame_category(frame));
    }
    return 0;
}

//
// OnHeaderCallback: adds a header to the stream's block, resetting the stream when it
// holds too many.
//
fn on_header_callback(
    handle: *nghttp2.Session,
    frame: *const nghttp2.Frame,
    name: []const u8,
    value: []const u8,
    flags: u8,
    user_data: ?*anyopaque,
) i32 {
    _ = handle;
    const session = session_of_user_data(user_data);
    const id = frame_id(frame);
    const stream = find_stream(session, id) orelse return nghttp2.err_temporal_callback_failure;
    if (!stream.is_destroyed() and !add_header(stream, name, value, flags)) {
        submit_rst_stream(stream, nghttp2.enhance_your_calm);
        return nghttp2.err_temporal_callback_failure;
    }
    return 0;
}

//
// OnFrameReceive: counts the frame and handles the kinds node cares about.
//
fn on_frame_receive(handle: *nghttp2.Session, frame: *const nghttp2.Frame, user_data: ?*anyopaque) i32 {
    _ = handle;
    const session = session_of_user_data(user_data);
    session.statistics.frame_count +%= 1;
    switch (frame.hd.type) {
        nghttp2.frame_data => return handle_data_frame(session, frame),
        nghttp2.frame_push_promise, nghttp2.frame_headers => handle_headers_frame(session, frame),
        nghttp2.frame_rst_stream => {
            // Tells a peer reset from a close with the same code.
            if (find_stream(session, frame.hd.stream_id)) |stream| {
                stream.flags |= stream_state_peer_reset;
            }
        },
        nghttp2.frame_settings => handle_settings_frame(session, frame),
        nghttp2.frame_priority => handle_priority_frame(session, frame),
        nghttp2.frame_goaway => handle_goaway_frame(session, frame),
        nghttp2.frame_ping => handle_ping_frame(session, frame),
        nghttp2.frame_altsvc => handle_alt_svc_frame(session, frame),
        nghttp2.frame_origin => handle_origin_frame(session, frame),
        else => {},
    }
    return 0;
}

//
// OnInvalidFrame: counts invalid frames, failing the session past the limit, and reports
// the fatal ones and those that leave the session to be destroyed.
//
fn on_invalid_frame(handle: *nghttp2.Session, frame: *const nghttp2.Frame, lib_error_code: i32, user_data: ?*anyopaque) i32 {
    _ = handle;
    _ = frame;
    const session = session_of_user_data(user_data);
    const max_invalid_frames = js_field_u32(session, field_max_invalid_frames);
    const count = session.invalid_frame_count;
    session.invalid_frame_count += 1;
    if (count > max_invalid_frames) {
        session.custom_recv_error_code = "ERR_HTTP2_TOO_MANY_INVALID_FRAMES";
        return 1;
    }
    if (nghttp2.is_fatal(lib_error_code) or
        lib_error_code == nghttp2.err_stream_closed or
        lib_error_code == nghttp2.err_flow_control or
        lib_error_code == nghttp2.err_proto)
    {
        _ = make_session_callback(session.rt, session.state, "http2SessionOnError", session.handle, &.{int_value(lib_error_code)});
    }
    return 0;
}

//
// DecrefHeaders: drops the headers a frame that could not be sent left on its stream.
//
fn decref_headers(session: *Session, frame: *const nghttp2.Frame) void {
    const id = frame_id(frame);
    const stream = find_stream(session, id) orelse return;
    if (!stream.is_destroyed() and stream.current_headers.items.len > 0) {
        clear_headers(stream);
        decrement_session_memory(session, stream.current_headers_length);
        stream.current_headers_length = 0;
    }
}

//
// TranslateNghttp2ErrorCode: the HTTP/2 error code for an nghttp2 library error.
//
fn translate_nghttp2_error_code(lib_error_code: i32) u32 {
    return switch (lib_error_code) {
        nghttp2.err_stream_closed => nghttp2.stream_closed,
        nghttp2.err_header_comp => nghttp2.compression_error,
        nghttp2.err_frame_size_error => nghttp2.frame_size_error,
        nghttp2.err_flow_control => nghttp2.flow_control_error,
        nghttp2.err_refused_stream => nghttp2.refused_stream,
        nghttp2.err_proto, nghttp2.err_http_header, nghttp2.err_http_messaging => nghttp2.protocol_error,
        else => nghttp2.internal_error,
    };
}

//
// OnFrameNotSent: ignores frames dropped because the session or stream is closing
// (dropping their headers), except a GOAWAY, and reports the others to JavaScript.
//
fn on_frame_not_sent(handle: *nghttp2.Session, frame: *const nghttp2.Frame, error_code: i32, user_data: ?*anyopaque) i32 {
    _ = handle;
    const session = session_of_user_data(user_data);
    if (error_code == nghttp2.err_session_closing or
        error_code == nghttp2.err_stream_closed or
        error_code == nghttp2.err_stream_closing)
    {
        decref_headers(session, frame);
        if (frame.hd.type != nghttp2.frame_goaway) {
            return 0;
        }
    }
    _ = make_session_callback(session.rt, session.state, "http2SessionOnFrameError", session.handle, &.{
        int_value(frame.hd.stream_id),
        int_value(frame.hd.type),
        int_value(translate_nghttp2_error_code(error_code)),
    });
    return 0;
}

//
// OnFrameSent: counts the frame, and notes a GOAWAY nghttp2 queued itself when it
// terminated the session, for SendPendingData to report.
//
fn on_frame_sent(handle: *nghttp2.Session, frame: *const nghttp2.Frame, user_data: ?*anyopaque) i32 {
    _ = handle;
    const session = session_of_user_data(user_data);
    session.statistics.frame_sent +%= 1;
    if (frame.hd.type == nghttp2.frame_goaway) {
        if (session.pending_goaway_count > 0) {
            session.pending_goaway_count -= 1;
        } else if (!session.is_flag(session_state_closing) and !session.is_destroyed()) {
            session.internal_goaway_sent = true;
        }
    }
    return 0;
}

//
// OnStreamClose: closes the stream and tells JavaScript, destroying the stream when the
// callback throws or answers false.
//
fn on_stream_close(handle: *nghttp2.Session, id: i32, code: u32, user_data: ?*anyopaque) i32 {
    _ = handle;
    const session = session_of_user_data(user_data);
    const stream = find_stream(session, id) orelse return 0;
    if (stream.is_destroyed()) {
        return 0;
    }
    stream_close(stream, code);
    const answer = make_session_callback(session.rt, session.state, "http2SessionOnStreamClose", stream.handle, &.{
        int_value(code),
        bool_value(stream.peer_reset()),
    });
    if (answer == null or answer.? == false_value) {
        stream_destroy(stream);
    }
    return 0;
}

//
// OnInvalidHeader: ignores an invalid header field, which keeps nghttp2 from resetting the
// stream for it.
//
fn on_invalid_header(
    handle: *nghttp2.Session,
    frame: *const nghttp2.Frame,
    name: []const u8,
    value: []const u8,
    flags: u8,
    user_data: ?*anyopaque,
) i32 {
    _ = handle;
    _ = frame;
    _ = name;
    _ = value;
    _ = flags;
    _ = user_data;
    return 0;
}

//
// OnDataChunkReceived: gives a chunk of DATA to the stream's JavaScript, as a slice of the
// socket's read, charging it against maxSessionMemory until JavaScript consumes it, and
// returns flow-control credit while the stream reads.
//
fn on_data_chunk_received(handle: *nghttp2.Session, flags: u8, id: i32, data: []const u8, user_data: ?*anyopaque) i32 {
    _ = flags;
    const session = session_of_user_data(user_data);
    if (data.len == 0) {
        return 0;
    }
    // Tells nghttp2 the connection consumed the chunk, so it can send WINDOW_UPDATE.
    const consumed = handle.consume_connection(data.len);
    assert(consumed == 0);
    const stream = find_stream(session, id) orelse return 0;
    if (stream.is_destroyed()) {
        return 0;
    }
    stream.statistics.received_bytes += data.len;
    var remaining = data;
    while (true) {
        const user_buffer = net.field(session.rt, stream.record, "userBuffer");
        var avail = remaining.len;
        var custom: ?[]u8 = null;
        // EmitAlloc: the stream listener asks for the original bytes; a user buffer
        // listener gives its own buffer to copy into.
        if (view_bytes(session.rt, user_buffer)) |into| {
            if (into.len < avail) {
                avail = into.len;
            }
            @memcpy(into[0..avail], remaining[0..avail]);
            custom = into[0..avail];
        }
        const chunk = remaining[0..avail];
        remaining = remaining[avail..];
        stream.inbound_consumed_data += avail;
        stream.inbound_data_chunks.append(session.gpa, avail) catch net.out_of_memory(session.rt);
        const memory: u64 = @as(u64, avail) + data_chunk_overhead;
        stream.inbound_consumed_data_memory += memory;
        session.inbound_queued_data_memory += memory;
        increment_session_memory(session, memory);
        emit_read_data(stream, chunk, custom != null);
        // JavaScript may have destroyed the stream from inside onread.
        if (stream.is_destroyed()) {
            break;
        }
        if (stream.is_reading()) {
            _ = handle.consume_stream(id, avail);
        } else {
            stream.inbound_consumed_data_while_paused += avail;
        }
        if (session.outgoing_length > 4096 or stream.available_outbound_length > 4096) {
            _ = send_pending_data(session);
        }
        if (remaining.len == 0) {
            break;
        }
    }
    return 0;
}

//
// OnSelectPadding: the padding of a DATA or HEADERS frame under the session's strategy.
//
fn on_select_padding(handle: *nghttp2.Session, frame: *const nghttp2.Frame, max_payload_length: usize, user_data: ?*anyopaque) isize {
    _ = handle;
    const session = session_of_user_data(user_data);
    var padding: usize = frame.hd.length;
    switch (session.padding_strategy) {
        padding_strategy_max => padding = max_payload_length,
        padding_strategy_aligned => padding = dword_aligned_padding(padding, max_payload_length),
        else => {},
    }
    return @intCast(padding);
}

//
// OnDWordAlignedPadding: pads the frame, with its 9-byte header, to a multiple of 8, or to
// the most nghttp2 allows.
//
fn dword_aligned_padding(frame_length: usize, max_payload_length: usize) usize {
    const remainder = (frame_length + 9) % 8;
    if (remainder == 0) {
        return frame_length;
    }
    const pad = frame_length + (8 - remainder);
    return @min(max_payload_length, pad);
}

//
// OnNghttpError: a peer that sends no SETTINGS first is not an HTTP/2 peer, which is
// reported as a protocol error.
//
fn on_nghttp_error(handle: *nghttp2.Session, lib_error_code: i32, message: []const u8, user_data: ?*anyopaque) i32 {
    _ = handle;
    _ = message;
    const session = session_of_user_data(user_data);
    if (lib_error_code == nghttp2.err_settings_expected) {
        _ = make_session_callback(session.rt, session.state, "http2SessionOnError", session.handle, &.{int_value(nghttp2.err_proto)});
    }
    return 0;
}

//
// HandleHeadersFrame: passes a complete block of headers to JavaScript as a flat array
// of names and values, with the names of those sent never-indexed, keeping the block
// charged against maxSessionMemory while JavaScript holds it.
//
fn handle_headers_frame(session: *Session, frame: *const nghttp2.Frame) void {
    const rt = session.rt;
    const id = frame_id(frame);
    const stream = find_stream(session, id) orelse return;
    if (stream.is_destroyed()) {
        return;
    }
    const gpa = session.gpa;
    var headers: std.ArrayList(Value) = .empty;
    defer headers.deinit(gpa);
    var sensitive: std.ArrayList(Value) = .empty;
    defer sensitive.deinit(gpa);
    for (stream.current_headers.items) |header| {
        const name = string.string_from_latin1(rt, header.name);
        headers.append(gpa, name) catch net.out_of_memory(rt);
        headers.append(gpa, string.string_from_latin1(rt, header.value)) catch net.out_of_memory(rt);
        if (header.flags & nghttp2.nv_flag_no_index != 0) {
            sensitive.append(gpa, name) catch net.out_of_memory(rt);
        }
    }
    const headers_array = array.create_array_from(rt, headers.items);
    const sensitive_array = array.create_array_from(rt, sensitive.items);
    clear_headers(stream);
    assert(stream.current_headers.items.len == 0);
    stream.retained_headers_length += stream.current_headers_length;
    stream.current_headers_length = 0;
    _ = make_session_callback(rt, session.state, "http2SessionOnHeaders", session.handle, &.{
        stream.handle,
        int_value(id),
        int_value(@intFromEnum(stream.current_headers_category)),
        int_value(frame.hd.flags),
        headers_array,
        sensitive_array,
    });
}

//
// HandlePriorityFrame: passes a PRIORITY frame on when a 'priority' listener is there.
//
fn handle_priority_frame(session: *Session, frame: *const nghttp2.Frame) void {
    if (js_fields(session)[field_priority_listener_count] == 0) {
        return;
    }
    const spec = frame.payload.priority.pri_spec;
    _ = make_session_callback(session.rt, session.state, "http2SessionOnPriority", session.handle, &.{
        int_value(frame_id(frame)),
        int_value(spec.stream_id),
        int_value(spec.weight),
        bool_value(spec.exclusive),
    });
}

//
// HandleDataFrame: ends the stream's readable side at END_STREAM, and counts a flood of
// empty DATA frames without it as invalid.
//
fn handle_data_frame(session: *Session, frame: *const nghttp2.Frame) i32 {
    const id = frame_id(frame);
    const stream = find_stream(session, id);
    if (stream != null and !stream.?.is_destroyed() and frame.hd.flags & nghttp2.flag_end_stream != 0) {
        emit_read_end(stream.?, uv_eof);
    } else if (frame.hd.length == 0) {
        const count = session.invalid_frame_count;
        session.invalid_frame_count += 1;
        if (count > js_field_u32(session, field_max_invalid_frames)) {
            session.custom_recv_error_code = "ERR_HTTP2_TOO_MANY_INVALID_FRAMES";
            return 1;
        }
    }
    return 0;
}

//
// HandleGoawayFrame: passes a GOAWAY's code, last stream and opaque data on.
//
fn handle_goaway_frame(session: *Session, frame: *const nghttp2.Frame) void {
    const rt = session.rt;
    const goaway = frame.payload.goaway;
    var data = undefined_value;
    if (goaway.opaque_data.len > 0) {
        data = buffer_copy(rt, session.state, goaway.opaque_data) catch blk: {
            _ = promise.take_exception(rt);
            break :blk undefined_value;
        };
    }
    _ = make_session_callback(rt, session.state, "http2SessionOnGoawayData", session.handle, &.{
        int_value(goaway.error_code),
        int_value(goaway.last_stream_id),
        data,
    });
}

//
// HandleAltSvcFrame: passes an ALTSVC frame on when an 'altsvc' listener is there.
//
fn handle_alt_svc_frame(session: *Session, frame: *const nghttp2.Frame) void {
    if (!js_bitfield_has(session, bit_has_altsvc_listeners)) {
        return;
    }
    const rt = session.rt;
    const altsvc = frame.payload.altsvc;
    _ = make_session_callback(rt, session.state, "http2SessionOnAltsvc", session.handle, &.{
        int_value(frame_id(frame)),
        string.string_from_latin1(rt, altsvc.origin),
        string.string_from_latin1(rt, altsvc.field_value),
    });
}

//
// HandleOriginFrame: passes an ORIGIN frame's origins on.
//
fn handle_origin_frame(session: *Session, frame: *const nghttp2.Frame) void {
    const rt = session.rt;
    const origins = frame.payload.origin.ov;
    var values: std.ArrayList(Value) = .empty;
    defer values.deinit(session.gpa);
    for (origins) |entry| {
        values.append(session.gpa, string.string_from_latin1(rt, entry)) catch net.out_of_memory(rt);
    }
    _ = make_session_callback(rt, session.state, "http2SessionOnOrigin", session.handle, &.{array.create_array_from(rt, values.items)});
}

//
// HandlePingFrame: completes the oldest outstanding ping on an ACK, failing the session on
// an unsolicited one, and passes a peer's PING on when a 'ping' listener is there.
//
fn handle_ping_frame(session: *Session, frame: *const nghttp2.Frame) void {
    const rt = session.rt;
    const payload = frame.payload.ping.opaque_data;
    if (frame.hd.flags & nghttp2.flag_ack != 0) {
        const ping = pop_ping(session) orelse {
            _ = make_session_callback(rt, session.state, "http2SessionOnError", session.handle, &.{int_value(nghttp2.err_proto)});
            return;
        };
        ping_done(rt, session.state, session, ping, true, &payload);
        return;
    }
    if (!js_bitfield_has(session, bit_has_ping_listeners)) {
        return;
    }
    const data = buffer_copy(rt, session.state, &payload) catch {
        keep_exception(rt, session.state, promise.take_exception(rt));
        return;
    };
    _ = make_session_callback(rt, session.state, "http2SessionOnPing", session.handle, &.{data});
}

//
// HandleSettingsFrame: records the custom settings a peer's SETTINGS gave and tells a
// 'remoteSettings' listener; completes the oldest outstanding SETTINGS on an ACK.
//
fn handle_settings_frame(session: *Session, frame: *const nghttp2.Frame) void {
    const rt = session.rt;
    if (frame.hd.flags & nghttp2.flag_ack == 0) {
        js_fields(session)[field_bitfield] &= ~(@as(u8, 1) << bit_remote_settings_is_up_to_date);
        if (session.remote_custom_settings.number > 0) {
            const iv = frame.payload.settings.iv;
            const count = session.remote_custom_settings.number;
            for (iv) |entry| {
                const settings_id = entry.settings_id;
                if (settings_id >= http2_util.idx_settings_count) {
                    for (session.remote_custom_settings.entries[0..count]) |*custom| {
                        if ((custom.settings_id & 0xFFFF) == settings_id) {
                            custom.settings_id = settings_id;
                            custom.value = entry.value;
                            break;
                        }
                    }
                }
            }
        }
        if (!js_bitfield_has(session, bit_has_remote_settings_listeners)) {
            return;
        }
        _ = make_session_callback(rt, session.state, "http2SessionOnSettings", session.handle, &.{});
        return;
    }
    if (pop_settings(session)) |settings| {
        settings_done(rt, session.state, settings, true);
        return;
    }
    // An unsolicited SETTINGS ACK, which nghttp2 already refuses.
    _ = make_session_callback(rt, session.state, "http2SessionOnError", session.handle, &.{int_value(nghttp2.err_proto)});
}

//
// OnSendData: writes a DATA frame whose read asked for no copy: its header and pad length
// byte copied, then the stream's queued buffers themselves, sliced as the frame needs,
// then the padding.
//
fn on_send_data(
    handle: *nghttp2.Session,
    frame: *const nghttp2.Frame,
    framehd: []const u8,
    length_in: usize,
    source: ?*anyopaque,
    user_data: ?*anyopaque,
) i32 {
    _ = handle;
    _ = source;
    const session = session_of_user_data(user_data);
    const rt = session.rt;
    const stream = find_stream(session, frame.hd.stream_id) orelse return 0;
    const padlen = frame.payload.data.padlen;
    copy_data_into_outgoing(session, framehd[0..9]);
    if (padlen > 0) {
        const padding_byte: u8 = @intCast(padlen - 1);
        copy_data_into_outgoing(session, &.{padding_byte});
    }
    var length = length_in;
    const queue = net.field(rt, stream.record, "queue");
    while (length > 0) {
        // nghttp2 was told there is data, so the queue holds some.
        assert(node_shared.array_length(rt, queue) catch unreachable > 0);
        const write = node_shared.array_at(rt, queue, 0) catch unreachable;
        const write_len = write_length(rt, write);
        if (write_len <= length) {
            length -= write_len;
            net.set_field(rt, write, "stream", stream.handle);
            push_outgoing_buffer(session, write);
            _ = node_shared.array_remove_at(rt, queue, 0) catch unreachable;
            continue;
        }
        // Slices `length` bytes off the first write, keeping its owner until the socket
        // is done with the slice.
        const offset = write_offset(rt, write);
        const slice = make_write(rt, null_value, net.field(rt, write, "owner"), net.field(rt, write, "reqStream"), net.field(rt, write, "buffer"), offset, length);
        net.set_field(rt, slice, "stream", stream.handle);
        push_outgoing_buffer(session, slice);
        net.set_field_number(rt, write, "offset", @floatFromInt(offset + length));
        net.set_field_number(rt, write, "length", @floatFromInt(write_len - length));
        break;
    }
    if (padlen > 0) {
        copy_data_into_outgoing(session, zero_bytes_256[0 .. padlen - 1]);
    }
    return 0;
}

// -----------------------------------------------------------------------------------
// Http2Stream.
// -----------------------------------------------------------------------------------

//
// Throws for a CHECK node's C++ makes, which stops node's process.
//
fn check_failed(rt: *Runtime, message: []const u8) Thrown {
    const errors = @import("../errors.zig");
    return errors.throw_type_error(rt, message);
}

//
// Gives a handle object its async id and provider, as AsyncWrap's constructor does, which
// tells the enabled async hooks' init callbacks.
//
fn assign_async_id(rt: *Runtime, state: Value, target: Value, type_name: []const u8, provider: f64) i64 {
    const id = async_context.allocate_id(rt, type_name, target);
    const ids = node_shared.state_get(rt, state, "http2AsyncIds") catch unreachable;
    _ = node_shared.call_weak_map(rt, ids, "set", &.{ target, int_value(id) }) catch unreachable;
    const providers = node_shared.state_get(rt, state, "http2Providers") catch unreachable;
    _ = node_shared.call_weak_map(rt, providers, "set", &.{ target, number(provider) }) catch unreachable;
    return id;
}

//
// Http2Stream::New and the Http2Stream constructor: makes the stream handle and its native
// state for stream `id` of `session`, with its limits from the session, and tracks it.
// Returns null when the handle cannot be made.
//
fn new_stream(session: *Session, id: i32, category: nghttp2.HeadersCategory, options: i32) ?*Stream {
    const rt = session.rt;
    const state = session.state;
    const prototype = node_shared.state_get(rt, state, "http2StreamPrototype") catch return null;
    const handle = object.create_object(rt, prototype);
    const record = net.make_record(rt);
    const stream = session.gpa.create(Stream) catch net.out_of_memory(rt);
    stream.* = .{
        .session = session,
        .gpa = session.gpa,
        .record = record,
        .handle = handle,
        .id = id,
        .current_headers_category = category,
    };
    net.set_field_number(rt, record, "address", @floatFromInt(@intFromPtr(stream)));
    net.set_field(rt, record, "handle", handle);
    net.set_field(rt, record, "state", state);
    // The session stays alive while its streams do, where node's stream holds it weakly:
    // the stream's native state names it.
    net.set_field(rt, record, "session", session.handle);
    net.set_field(rt, record, "queue", node_shared.make_array(rt));
    net.set_field(rt, record, "onread", undefined_value);
    net.set_field(rt, record, "userBuffer", undefined_value);
    const records = node_shared.state_get(rt, state, "http2StreamRecords") catch unreachable;
    _ = node_shared.call_weak_map(rt, records, "set", &.{ handle, record }) catch unreachable;
    const registry = node_shared.state_get(rt, state, "http2StreamRegistry") catch unreachable;
    _ = registry_register(rt, registry, handle, net.field(rt, record, "address"));
    session.all_streams.put(session.gpa, stream, {}) catch net.out_of_memory(rt);
    stream.async_id = assign_async_id(rt, state, handle, "HTTP2STREAM", provider_http2stream);
    stream.statistics.id = @intCast(id);
    stream.statistics.start_time = hrtime(rt);
    stream.max_header_pairs = session.max_header_pairs;
    if (stream.max_header_pairs == 0) {
        stream.max_header_pairs = default_max_header_list_pairs;
    }
    stream.max_header_length = @min(
        session.ng.?.get_local_settings(nghttp2.settings_max_header_list_size),
        max_max_header_list_size,
    );
    if (options & stream_option_get_trailers != 0) {
        stream.set_has_trailers(true);
    }
    if (options & stream_option_empty_payload != 0) {
        _ = do_shutdown(stream);
    }
    add_stream(session, stream);
    return stream;
}

//
// Calls FinalizationRegistry.prototype.register on `registry` for `target` with `held`.
//
fn registry_register(rt: *Runtime, registry: Value, target: Value, held: Value) Value {
    const prototype = runtime_state.intrinsic(rt, .finalization_registry_prototype);
    const method = object.get_property(rt, prototype, define.key_of(rt, "register")) catch unreachable;
    return function.call(rt, method, registry, &.{ target, held }) catch unreachable;
}

//
// StartHeaders: a new block of headers begins on the stream.
//
fn start_headers(stream: *Stream, category: nghttp2.HeadersCategory) void {
    assert(!stream.is_destroyed());
    const session = stream.session.?;
    decrement_session_memory(session, stream.current_headers_length);
    stream.current_headers_length = 0;
    clear_headers(stream);
    stream.current_headers_category = category;
}

//
// ClearHeaders: drops the block of headers being received.
//
fn clear_headers(stream: *Stream) void {
    const gpa = stream_allocator(stream);
    for (stream.current_headers.items) |header| {
        gpa.free(header.name);
        gpa.free(header.value);
    }
    stream.current_headers.clearRetainingCapacity();
}

fn stream_allocator(stream: *Stream) Allocator {
    return stream.gpa;
}

//
// AddHeader: adds a header to the block being received, ignoring an empty name, and
// refuses it when the block or the session would hold too much.
//
fn add_header(stream: *Stream, name: []const u8, value: []const u8, flags: u8) bool {
    assert(!stream.is_destroyed());
    const session = stream.session.?;
    if (name.len == 0) {
        return true;
    }
    const length: u64 = name.len + value.len + 32;
    // Queued request bodies must not block response headers on local streams; push
    // streams have even ids and keep the full check.
    const exclude_outbound = session.session_type == session_type_client and (stream.id & 1) != 0;
    if (!has_available_session_memory(session, length, exclude_outbound) or
        stream.current_headers.items.len == stream.max_header_pairs or
        stream.current_headers_length + length > stream.max_header_length)
    {
        return false;
    }
    if (stream.statistics.first_header == 0) {
        stream.statistics.first_header = hrtime(session.rt);
    }
    const gpa = stream_allocator(stream);
    const name_copy = gpa.dupe(u8, name) catch net.out_of_memory(session.rt);
    const value_copy = gpa.dupe(u8, value) catch net.out_of_memory(session.rt);
    stream.current_headers.append(session.gpa, .{ .name = name_copy, .value = value_copy, .flags = flags }) catch {
        net.out_of_memory(session.rt);
    };
    stream.current_headers_length += @intCast(length);
    increment_session_memory(session, length);
    return true;
}

//
// Http2Stream::Close: nghttp2 closed the stream with `code`.
//
fn stream_close(stream: *Stream, code: u32) void {
    assert(!stream.is_destroyed());
    stream.flags |= stream_state_closed;
    stream.code = code;
}

//
// Http2Stream::Destroy: marks the stream destroyed and frees what it holds, on the next
// turn when nghttp2 is receiving.
//
fn stream_destroy(stream: *Stream) void {
    if (stream.is_destroyed()) {
        return;
    }
    const session = stream.session orelse {
        stream.flags |= stream_state_destroyed;
        return;
    };
    stream.flags |= stream_state_destroyed;
    // While nghttp2 is receiving, the RST_STREAM and the removal wait until it returns.
    if (session.is_flag(session_state_receiving)) {
        set_immediate(session.rt, session.state, complete_destroy_body, stream.record);
        return;
    }
    if (has_pending_rst_stream(session, stream.id)) {
        flush_rst_stream(stream);
    }
    complete_destroy_cleanup(stream);
}

//
// The immediate stream_destroy queues while nghttp2 is receiving.
//
fn complete_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    complete_destroy_cleanup(stream_of_record(rt, immediate_held(call)));
    return undefined_value;
}

//
// CompleteDestroyCleanup: sends a pending RST_STREAM, stops tracking the stream and, on
// the next turn, cancels its queued writes.
//
fn complete_destroy_cleanup(stream: *Stream) void {
    const session = stream.session orelse return;
    assert(stream.is_destroyed());
    if (has_pending_rst_stream(session, stream.id)) {
        flush_rst_stream(stream);
    }
    if (remove_stream(session, stream.id) != null) {
        set_immediate(session.rt, session.state, destroyed_writes_body, stream.record);
    }
    stream.statistics.end_time = hrtime(session.rt);
    const duration: f64 = @floatFromInt(stream.statistics.end_time - stream.statistics.start_time);
    const count: f64 = @floatFromInt(session.statistics.stream_count);
    session.statistics.stream_average_duration = (duration / count) / 1e6;
}

//
// The immediate complete_destroy_cleanup queues: releases the stream's outbound memory and
// completes its queued writes with UV_ECANCELED.
//
fn destroyed_writes_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = immediate_held(call);
    const stream = stream_of_record(rt, record);
    if (stream.session != null) {
        decrement_available_outbound_length(stream, stream.available_outbound_length);
    }
    const state = node_shared.state_of(call);
    const queue = net.field(rt, record, "queue");
    net.set_field(rt, record, "queue", node_shared.make_array(rt));
    const count = try node_shared.array_length(rt, queue);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const write = try node_shared.array_at(rt, queue, index);
        const req = net.field(rt, write, "req");
        if (value_module.is_object(req)) {
            write_wrap_done(rt, state, req, net.field(rt, write, "reqStream"), uv(rt, linux_ecanceled));
        }
    }
    // A StreamPipe writing into this stream is told the sink is gone, as node's
    // WritableListener::OnStreamDestroy is: node-http2-stream.zig's StreamPipe sets the
    // handle's pipeSource and gives streamPipeSinkDestroyed to unpipe it.
    const handle = net.field(rt, record, "handle");
    if (value_module.is_object(handle)) {
        const pipe = try node_shared.property(rt, handle, "pipeSource");
        if (value_module.is_object(pipe)) {
            const sink_destroyed = try node_shared.state_get(rt, state, "streamPipeSinkDestroyed");
            _ = try net.call_value(rt, sink_destroyed, undefined_value, &.{pipe});
        }
    }
    return undefined_value;
}

fn has_pending_rst_stream(session: *Session, id: i32) bool {
    for (session.pending_rst_streams.items) |pending| {
        if (pending == id) {
            return true;
        }
    }
    return false;
}

fn remove_pending_rst_stream(session: *Session, id: i32) void {
    var index: usize = 0;
    while (index < session.pending_rst_streams.items.len) {
        if (session.pending_rst_streams.items[index] == id) {
            _ = session.pending_rst_streams.orderedRemove(index);
            continue;
        }
        index += 1;
    }
}

fn add_pending_rst_stream(session: *Session, id: i32) void {
    session.pending_rst_streams.append(session.gpa, id) catch net.out_of_memory(session.rt);
}

//
// The data provider of a stream's DATA, Http2Stream::Provider::Stream: none for a stream
// with no payload.
//
fn stream_provider(stream: ?*Stream, options: i32) ?nghttp2.DataProvider {
    if (options & stream_option_empty_payload != 0) {
        return null;
    }
    var source: ?*anyopaque = null;
    if (stream) |held| {
        source = held;
    }
    return .{ .source = source, .read_callback = provider_on_read };
}

//
// SubmitResponse: submits the response HEADERS, with the stream's queued writes as its
// DATA unless it has no payload.
//
fn submit_response(stream: *Stream, nva: []const nghttp2.Nv, options_in: i32) i32 {
    const session = stream.session.?;
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    var options = options_in;
    if (options & stream_option_get_trailers != 0) {
        stream.set_has_trailers(true);
    }
    if (!stream.is_writable()) {
        options |= stream_option_empty_payload;
    }
    const provider = stream_provider(stream, options);
    const result = session.ng.?.submit_response(stream.id, nva, if (provider) |*held| held else null);
    assert(result != nghttp2.err_nomem);
    return result;
}

//
// SubmitInfo: submits informational HEADERS.
//
fn submit_info(stream: *Stream, nva: []const nghttp2.Nv) i32 {
    const session = stream.session.?;
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    const result = session.ng.?.submit_headers(nghttp2.flag_none, stream.id, null, nva, null);
    assert(result != nghttp2.err_nomem);
    return result;
}

//
// SubmitTrailers: submits trailing HEADERS, or, for no trailers, an empty DATA frame with
// END_STREAM, as an empty trailers frame troubles some browsers.
//
fn submit_trailers(stream: *Stream, nva: []const nghttp2.Nv) i32 {
    const session = stream.session.?;
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    var result: i32 = 0;
    if (nva.len == 0) {
        const provider = stream_provider(stream, 0).?;
        result = session.ng.?.submit_data(nghttp2.flag_end_stream, stream.id, &provider);
    } else {
        result = session.ng.?.submit_trailer(stream.id, nva);
    }
    assert(result != nghttp2.err_nomem);
    return result;
}

//
// SubmitPriority: a PRIORITY frame, or a silent change of the stream's priority.
//
fn submit_priority(stream: *Stream, spec: *const nghttp2.PrioritySpec, silent: bool) i32 {
    const session = stream.session.?;
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    var result: i32 = 0;
    if (silent) {
        result = session.ng.?.change_stream_priority(stream.id, spec);
    } else {
        result = session.ng.?.submit_priority(nghttp2.flag_none, stream.id, spec);
    }
    assert(result != nghttp2.err_nomem);
    return result;
}

//
// SubmitRstStream: closes the stream with RST_STREAM `code`, first sending what is pending
// for it when that can be done now, else after the write in flight.
//
fn submit_rst_stream(stream: *Stream, code: u32) void {
    assert(!stream.is_destroyed());
    const session = stream.session.?;
    stream.code = code;
    // mem_send must not run while nghttp2 is receiving.
    if (session.is_flag(session_state_receiving) and stream.available_outbound_length == 0) {
        if (code == nghttp2.cancel) {
            add_pending_rst_stream(session, stream.id);
            return;
        }
        flush_rst_stream(stream);
        return;
    }
    // A CANCEL from a scope below on the stack waits, to avoid nghttp2 freeing twice.
    if (session.is_flag(session_state_has_scope) and code == nghttp2.cancel) {
        add_pending_rst_stream(session, stream.id);
        return;
    }
    // A refused stream reset while nghttp2 runs callbacks must not send now.
    if (session.is_flag(session_state_has_scope) and code == nghttp2.refused_stream) {
        flush_rst_stream(stream);
        return;
    }
    if (send_pending_data(session) != 0) {
        add_pending_rst_stream(session, stream.id);
        return;
    }
    flush_rst_stream(stream);
}

//
// FlushRstStream: submits the stream's RST_STREAM now.
//
fn flush_rst_stream(stream: *Stream) void {
    const session = stream.session orelse return;
    remove_pending_rst_stream(session, stream.id);
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    const result = session.ng.?.submit_rst_stream(nghttp2.flag_none, stream.id, stream.code);
    assert(result == 0);
}

//
// SubmitPushPromise: submits a PUSH_PROMISE on the stream and makes the promised stream.
//
fn submit_push_promise(stream: *Stream, nva: []const nghttp2.Nv, result: *i32, options: i32) ?*Stream {
    const session = stream.session.?;
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    result.* = session.ng.?.submit_push_promise(nghttp2.flag_none, stream.id, nva, null);
    assert(result.* != nghttp2.err_nomem);
    if (result.* > 0) {
        return new_stream(session, result.*, .headers, options);
    }
    return null;
}

//
// Http2Stream::ReadStart: flows the stream, returning the flow-control credit of the DATA
// delivered while it was paused.
//
fn stream_read_start(stream: *Stream) i32 {
    const session = stream.session.?;
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    assert(!stream.is_destroyed());
    stream.set_reading();
    _ = session.ng.?.consume_stream(stream.id, stream.inbound_consumed_data_while_paused);
    stream.inbound_consumed_data_while_paused = 0;
    maybe_start_reading(session);
    return 0;
}

//
// Http2Stream::ReadStop: pauses the stream.
//
fn stream_read_stop(stream: *Stream) i32 {
    assert(!stream.is_destroyed());
    if (!stream.is_reading()) {
        return 0;
    }
    stream.flags |= stream_state_read_paused;
    return 0;
}

//
// Http2Stream::DoShutdown: ends the writable side, so nghttp2 sends END_STREAM once the
// queued writes are sent. Finishes synchronously, returning 1.
//
fn do_shutdown(stream: *Stream) i32 {
    if (stream.is_destroyed()) {
        return uv(stream.session.?.rt, linux_epipe);
    }
    const session = stream.session.?;
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    stream.flags |= stream_state_shut;
    const result = session.ng.?.resume_data(stream.id);
    assert(result != nghttp2.err_nomem);
    return 1;
}

//
// One buffer of a write: `length` bytes from `offset` of the view or ArrayBuffer `buffer`.
//
const WriteBuffer = struct { buffer: Value, offset: usize, length: usize };

//
// Http2Stream::DoWrite: queues the buffers for the stream's DATA frames, the request
// completing once the last of them is on the socket.
//
fn do_write(stream: *Stream, req: Value, buffers: []const WriteBuffer) i32 {
    const session = stream.session orelse return uv_eof;
    const rt = session.rt;
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    if (!stream.is_writable() or stream.is_destroyed()) {
        return uv_eof;
    }
    const queue = net.field(rt, stream.record, "queue");
    for (buffers, 0..) |buffer, index| {
        var completes = null_value;
        if (index == buffers.len - 1) {
            completes = req;
        }
        const write = make_write(rt, completes, req, stream.handle, buffer.buffer, buffer.offset, buffer.length);
        _ = node_shared.array_push(rt, queue, write) catch unreachable;
        increment_available_outbound_length(stream, buffer.length);
    }
    const result = session.ng.?.resume_data(stream.id);
    assert(result != nghttp2.err_nomem);
    return 0;
}

fn increment_available_outbound_length(stream: *Stream, amount: usize) void {
    stream.available_outbound_length += amount;
    increment_queued_outbound_memory(stream.session.?, amount);
}

fn decrement_available_outbound_length(stream: *Stream, amount: usize) void {
    assert(amount <= stream.available_outbound_length);
    stream.available_outbound_length -= amount;
    decrement_queued_outbound_memory(stream.session.?, amount);
}

//
// Http2Stream::Provider::Stream::OnRead: tells nghttp2 how much of the stream's queued
// data the next DATA frame takes, for OnSendData to write without a copy; defers the
// stream while it has no data and is writable; and ends it, or asks for trailers, once
// it is shut and drained.
//
fn provider_on_read(
    handle: *nghttp2.Session,
    id: i32,
    buf: []u8,
    data_flags: *u32,
    source: ?*anyopaque,
    user_data: ?*anyopaque,
) isize {
    const session = session_of_user_data(user_data);
    const rt = session.rt;
    // A stream destroyed without nghttp2 being told: reset it, rather than send empty DATA
    // frames forever.
    const stream = find_stream(session, id) orelse return nghttp2.err_temporal_callback_failure;
    if (stream.statistics.first_byte_sent == 0) {
        stream.statistics.first_byte_sent = hrtime(rt);
    }
    assert(id == stream.id);
    const length = buf.len;
    var amount: usize = 0;
    const queue = net.field(rt, stream.record, "queue");
    // Empty chunks at the head complete at once, so write('', cb) still tells when the
    // stream wants data.
    while (node_shared.array_length(rt, queue) catch unreachable > 0) {
        const head = node_shared.array_at(rt, queue, 0) catch unreachable;
        if (write_length(rt, head) != 0) {
            break;
        }
        const finished = net.field(rt, head, "req");
        _ = node_shared.array_remove_at(rt, queue, 0) catch unreachable;
        if (value_module.is_object(finished)) {
            write_wrap_done(rt, session.state, finished, net.field(rt, head, "reqStream"), 0);
        }
    }
    if (node_shared.array_length(rt, queue) catch unreachable > 0) {
        amount = @min(stream.available_outbound_length, length);
        if (amount > 0) {
            data_flags.* |= nghttp2.data_flag_no_copy;
            decrement_available_outbound_length(stream, amount);
        }
    }
    if (amount == 0 and stream.is_writable()) {
        assert(node_shared.array_length(rt, queue) catch unreachable == 0);
        // EmitWantsWrite: no listener of a stream here acts on it (StreamPipe would).
        if (stream.available_outbound_length > 0 or !stream.is_writable()) {
            return provider_on_read(handle, id, buf, data_flags, source, user_data);
        }
        return nghttp2.err_deferred;
    }
    if (stream.available_outbound_length == 0 and !stream.is_writable()) {
        data_flags.* |= nghttp2.data_flag_eof;
        if (stream.has_trailers()) {
            data_flags.* |= nghttp2.data_flag_no_end_stream;
            on_trailers(stream);
        }
    }
    stream.statistics.sent_bytes += amount;
    return @intCast(amount);
}

//
// Http2Stream::OnTrailers: asks JavaScript for the trailers.
//
fn on_trailers(stream: *Stream) void {
    assert(!stream.is_destroyed());
    const session = stream.session.?;
    stream.set_has_trailers(false);
    _ = make_session_callback(session.rt, session.state, "http2SessionOnStreamTrailers", stream.handle, &.{});
}

//
// StreamBase::CallJSOnreadMethod: sets streamBaseState's read result and offset and calls
// the stream's onread with the ArrayBuffer, or undefined.
//
fn call_onread(stream: *Stream, nread: i64, buffer: Value, offset: usize) ?Value {
    const session = stream.session.?;
    const rt = session.rt;
    const slots = stream_base_state(rt, session.state);
    slots[k_read_bytes_or_error] = @intCast(nread);
    slots[k_array_buffer_offset] = @intCast(offset);
    const onread = net.field(rt, stream.record, "onread");
    if (!net.is_function(onread)) {
        return null;
    }
    return make_callback(rt, session.state, onread, stream.handle, &.{buffer});
}

//
// EmitRead with data: the stream listener gives JavaScript the bytes as a slice of the
// socket read's ArrayBuffer (Http2StreamListener::OnStreamRead), or a user buffer listener
// tells it the bytes are in its buffer and takes the next buffer it returns
// (CustomBufferJSListener::OnStreamRead).
//
fn emit_read_data(stream: *Stream, chunk: []const u8, custom: bool) void {
    const session = stream.session.?;
    const rt = session.rt;
    stream.bytes_read += chunk.len;
    if (custom) {
        const next = call_onread(stream, @intCast(chunk.len), undefined_value, 0);
        if (next) |given| {
            if (given != undefined_value and view_bytes(rt, given) != null) {
                net.set_field(rt, stream.record, "userBuffer", given);
            }
        }
        return;
    }
    var buffer = net.field(rt, session.record, "streamBufAb");
    var offset: usize = 0;
    const within = if (session.stream_buf) |whole|
        @intFromPtr(chunk.ptr) >= @intFromPtr(whole.ptr) and
            @intFromPtr(chunk.ptr) + chunk.len <= @intFromPtr(whole.ptr) + whole.len
    else
        false;
    if (within) {
        offset = @intFromPtr(chunk.ptr) - @intFromPtr(session.stream_buf.?.ptr);
    } else {
        buffer = make_array_buffer(rt, chunk);
    }
    _ = call_onread(stream, @intCast(chunk.len), buffer, offset);
}

//
// EmitRead with a negative result, such as UV_EOF: passed down to the stream's default
// listener, which calls onread with no buffer.
//
fn emit_read_end(stream: *Stream, nread: i32) void {
    _ = call_onread(stream, nread, undefined_value, 0);
}

// -----------------------------------------------------------------------------------
// Pings and SETTINGS.
// -----------------------------------------------------------------------------------

//
// Makes an instance of one of the binding's internal AsyncWrap classes, Http2Ping or
// Http2Settings, from the prototype the state holds under `prototype_name`.
//
fn make_async_object(rt: *Runtime, state: Value, prototype_name: []const u8, type_name: []const u8, provider: f64) Value {
    const prototype = node_shared.state_get(rt, state, prototype_name) catch unreachable;
    const made = object.create_object(rt, prototype);
    _ = assign_async_id(rt, state, made, type_name, provider);
    return made;
}

//
// PopPing: takes the oldest outstanding ping, or null.
//
fn pop_ping(session: *Session) ?Value {
    const rt = session.rt;
    const pings = net.field(rt, session.record, "pings");
    if (node_shared.array_length(rt, pings) catch unreachable == 0) {
        return null;
    }
    const ping = node_shared.array_remove_at(rt, pings, 0) catch unreachable;
    decrement_session_memory(session, sizeof_http2_ping);
    return ping;
}

//
// The start time of a ping record, its startTime_.
//
fn ping_start(rt: *Runtime, ping: Value) u64 {
    const high: u64 = @intFromFloat(net.field_number(rt, ping, "startHigh"));
    const low: u64 = @intFromFloat(net.field_number(rt, ping, "startLow"));
    return (high << 32) | low;
}

//
// AddPing: sends a PING with `payload`, or the start time when there is none, and keeps
// it until its ACK; refuses it (calling back unacknowledged) when too many are out.
//
fn add_ping(session: *Session, payload: ?*const [8]u8, callback: Value) bool {
    const rt = session.rt;
    const made = make_async_object(rt, session.state, "http2PingPrototype", "HTTP2PING", provider_http2ping);
    const ping = net.make_record(rt);
    net.set_field(rt, ping, "callback", callback);
    net.set_field(rt, ping, "object", made);
    const start = hrtime(rt);
    net.set_field_number(rt, ping, "startHigh", @floatFromInt(start >> 32));
    net.set_field_number(rt, ping, "startLow", @floatFromInt(start & 0xffffffff));
    const pings = net.field(rt, session.record, "pings");
    if (node_shared.array_length(rt, pings) catch unreachable == session.max_outstanding_pings) {
        ping_done(rt, session.state, session, ping, false, null);
        return false;
    }
    increment_session_memory(session, sizeof_http2_ping);
    // Http2Ping::Send.
    var data: [8]u8 = undefined;
    var sent: *const [8]u8 = undefined;
    if (payload) |given| {
        sent = given;
    } else {
        data = std.mem.toBytes(start);
        sent = &data;
    }
    const entered = scope_enter(session);
    const result = session.ng.?.submit_ping(nghttp2.flag_none, sent);
    assert(result == 0);
    scope_exit(session, entered);
    _ = node_shared.array_push(rt, pings, ping) catch unreachable;
    return true;
}

//
// Http2Ping::Done: calls the ping's callback with whether it was acknowledged, the round
// trip in milliseconds and the ACK's payload, recording the round trip on the session.
//
fn ping_done(rt: *Runtime, state: Value, session: ?*Session, ping: Value, ack: bool, payload: ?*const [8]u8) void {
    const duration = hrtime(rt) - ping_start(rt, ping);
    const duration_ms = @as(f64, @floatFromInt(duration)) / 1e6;
    // A ping FinishClose detached from its session comes with no session.
    if (session) |held| {
        held.statistics.ping_rtt = duration;
    }
    var buffer = undefined_value;
    if (payload) |bytes| {
        buffer = buffer_copy(rt, state, bytes) catch blk: {
            keep_exception(rt, state, promise.take_exception(rt));
            break :blk undefined_value;
        };
    }
    _ = make_callback(rt, state, net.field(rt, ping, "callback"), net.field(rt, ping, "object"), &.{
        bool_value(ack),
        number(duration_ms),
        buffer,
    });
}

//
// PopSettings: takes the oldest outstanding SETTINGS, or null.
//
fn pop_settings(session: *Session) ?Value {
    const rt = session.rt;
    const list = net.field(rt, session.record, "settings");
    if (node_shared.array_length(rt, list) catch unreachable == 0) {
        return null;
    }
    const settings = node_shared.array_remove_at(rt, list, 0) catch unreachable;
    decrement_session_memory(session, sizeof_http2_settings);
    return settings;
}

//
// AddSettings: sends a SETTINGS frame of what the settings buffer holds and keeps it until
// its ACK; refuses it (calling back unacknowledged) when too many are out. node makes this
// Http2Settings with a start time of zero, so its duration is the time since the clock's
// origin.
//
fn add_settings(session: *Session, callback: Value) bool {
    const rt = session.rt;
    const made = make_async_object(rt, session.state, "http2SettingsPrototype", "HTTP2SETTINGS", provider_http2settings);
    const settings = net.make_record(rt);
    net.set_field(rt, settings, "callback", callback);
    net.set_field(rt, settings, "object", made);
    var entries: [settings_entry_capacity]nghttp2.SettingsEntry = undefined;
    const count = http2_util.settings_entries(rt, session.state, &entries);
    const list = net.field(rt, session.record, "settings");
    if (node_shared.array_length(rt, list) catch unreachable == session.max_outstanding_settings) {
        settings_done(rt, session.state, settings, false);
        return false;
    }
    increment_session_memory(session, sizeof_http2_settings);
    // Http2Settings::Send.
    const entered = scope_enter(session);
    update_local_custom_settings(session, entries[0..count]);
    const result = session.ng.?.submit_settings(nghttp2.flag_none, entries[0..count]);
    assert(result == 0);
    scope_exit(session, entered);
    _ = node_shared.array_push(rt, list, settings) catch unreachable;
    return true;
}

//
// Http2Settings::Done: calls the SETTINGS callback with whether it was acknowledged and
// the time since its start (zero) in milliseconds.
//
fn settings_done(rt: *Runtime, state: Value, settings: Value, ack: bool) void {
    const duration = @as(f64, @floatFromInt(hrtime(rt))) / 1e6;
    _ = make_callback(rt, state, net.field(rt, settings, "callback"), net.field(rt, settings, "object"), &.{
        bool_value(ack),
        number(duration),
    });
}

//
// UpdateLocalCustomSettings: records the custom settings a SETTINGS frame sends. node
// counts every id from IDX_SETTINGS_COUNT (7) up as custom.
//
fn update_local_custom_settings(session: *Session, entries: []const nghttp2.SettingsEntry) void {
    var count = session.local_custom_settings.number;
    for (entries) |source| {
        if (source.settings_id >= http2_util.idx_settings_count) {
            var index: usize = 0;
            while (index < count) : (index += 1) {
                const destination = &session.local_custom_settings.entries[index];
                if (destination.settings_id == source.settings_id) {
                    destination.value = source.value;
                    break;
                }
            }
            if (index == count and count < max_additional_settings) {
                session.local_custom_settings.entries[count] = source;
                count += 1;
            }
        }
    }
    session.local_custom_settings.number = count;
}

//
// FetchAllowedRemoteCustomSettings: the custom settings the session accepts from its peer,
// from the settings buffer, each flagged as not received yet with bit 16.
//
fn fetch_allowed_remote_custom_settings(session: *Session) void {
    const buffer = http2_util.settings_buffer(session.rt, session.state);
    const additional = buffer[http2_util.idx_settings_count + 1];
    if (additional == 0) {
        return;
    }
    const offset = http2_util.idx_settings_count + 1 + 1;
    var count: usize = 0;
    var index: usize = 0;
    // node trusts the count util.js wrote, which it keeps at MAX_ADDITIONAL_SETTINGS.
    while (index < additional and index < max_additional_settings) : (index += 1) {
        const key = (buffer[offset + index * 2] & 0xffff) | (1 << 16);
        session.remote_custom_settings.entries[count] = .{ .settings_id = @bitCast(key), .value = 0 };
        count += 1;
    }
    session.remote_custom_settings.number = count;
}

//
// Http2Settings::Update: writes the session's local or remote settings, and the custom
// settings it sent or received, into the settings buffer.
//
fn update_settings_buffer(session: *Session, local: bool) void {
    const buffer = http2_util.settings_buffer(session.rt, session.state);
    const ng = session.ng.?;
    for (http2_util.http2_settings) |setting| {
        if (local) {
            buffer[setting.index] = ng.get_local_settings(setting.id);
        } else {
            buffer[setting.index] = ng.get_remote_settings(setting.id);
        }
    }
    const custom = if (local) &session.local_custom_settings else &session.remote_custom_settings;
    const base = http2_util.idx_settings_count + 1;
    var count: usize = 0;
    const limit = @min(custom.number, max_additional_settings);
    for (custom.entries[0..limit]) |entry| {
        // Bit 16 and above flag a setting not received.
        if (entry.settings_id & ~@as(i32, 0xffff) != 0) {
            continue;
        }
        const settings_id: u32 = @intCast(entry.settings_id & 0xffff);
        var index: usize = 0;
        while (index < count) : (index += 1) {
            if ((buffer[base + index * 2 + 1] & 0xffff) == settings_id) {
                buffer[base + index * 2 + 1] = settings_id;
                buffer[base + index * 2 + 2] = entry.value;
                break;
            }
        }
        if (index == count and count < max_additional_settings) {
            buffer[base + count * 2 + 1] = settings_id;
            buffer[base + count * 2 + 2] = entry.value;
            count += 1;
        }
    }
    buffer[base] = @intCast(count);
}

// -----------------------------------------------------------------------------------
// Headers and origins from JavaScript.
// -----------------------------------------------------------------------------------

//
// The header fields NgHeaders makes of the [string, count] pair buildNgHeaderString
// gives: the Latin-1 bytes of the string and the fields over them.
//
const Headers = struct {
    storage: std.ArrayList(u8),
    nva: std.ArrayList(nghttp2.Nv),

    fn deinit(self: *Headers, gpa: Allocator) void {
        self.storage.deinit(gpa);
        self.nva.deinit(gpa);
    }
};

const zero_byte = [_]u8{0};

//
// The bytes from `start` up to the next NUL or the end, as strlen reads them.
//
fn until_nul(bytes: []const u8, start: usize) []const u8 {
    var end = start;
    while (end < bytes.len and bytes[end] != 0) {
        end += 1;
    }
    return bytes[start..end];
}

//
// NgHeaders: splits the header string, NUL-separated names and values each followed by a
// flags byte, into `count` fields. A string with more fields than the count gives the one
// field "\0": "\0", as node's guard does.
//
fn parse_headers(rt: *Runtime, headers: Value) Thrown!Headers {
    const gpa = runtime_state.system_allocator(rt);
    if (!value_module.is_object(headers)) {
        return check_failed(rt, "The headers must be an array");
    }
    const header_string = try node_shared.array_at(rt, headers, 0);
    const header_count = try node_shared.array_at(rt, headers, 1);
    if (!value_module.is_string(header_string) or !value_module.is_number(header_count)) {
        return check_failed(rt, "The headers must hold a string and a count");
    }
    const count_number = value_module.to_number_unchecked(header_count);
    if (count_number < 0 or count_number > 4294967295 or @floor(count_number) != count_number) {
        return check_failed(rt, "The header count must be a uint32");
    }
    const count: usize = @intFromFloat(count_number);
    var made: Headers = .{ .storage = latin1_bytes(rt, header_string), .nva = .empty };
    errdefer made.deinit(gpa);
    if (count == 0) {
        if (made.storage.items.len != 0) {
            return check_failed(rt, "An empty header count must come with an empty string");
        }
        return made;
    }
    const bytes = made.storage.items;
    var position: usize = 0;
    while (position < bytes.len) {
        if (made.nva.items.len >= count) {
            made.nva.clearRetainingCapacity();
            made.nva.append(gpa, .{ .name = &zero_byte, .value = &zero_byte }) catch net.out_of_memory(rt);
            return made;
        }
        const name = until_nul(bytes, position);
        position += name.len + 1;
        const value = until_nul(bytes, @min(position, bytes.len));
        position += value.len + 1;
        var flags: u8 = 0;
        if (position < bytes.len) {
            flags = bytes[position];
        }
        position += 1;
        made.nva.append(gpa, .{ .name = name, .value = value, .flags = flags }) catch net.out_of_memory(rt);
    }
    return made;
}

//
// Origins: splits the NUL-terminated origins of the string core.js gives into `count`
// origins, with node's guard for a string holding more.
//
fn parse_origins(rt: *Runtime, origin_string: Value, count: usize, storage: *std.ArrayList(u8), list: *std.ArrayList([]const u8)) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    if (!value_module.is_string(origin_string)) {
        return check_failed(rt, "The origins must be a string");
    }
    storage.* = latin1_bytes(rt, origin_string);
    if (count == 0) {
        if (storage.items.len != 0) {
            return check_failed(rt, "An empty origin count must come with an empty string");
        }
        return;
    }
    const bytes = storage.items;
    var position: usize = 0;
    while (position < bytes.len) {
        if (list.items.len >= count) {
            list.clearRetainingCapacity();
            list.append(gpa, &zero_byte) catch net.out_of_memory(rt);
            return;
        }
        const origin_text = until_nul(bytes, position);
        list.append(gpa, origin_text) catch net.out_of_memory(rt);
        position += origin_text.len + 1;
    }
}

//
// Http2Priority: the priority spec of a request or PRIORITY frame, all zeros when the
// parent or weight do not convert.
//
fn priority_of(rt: *Runtime, parent: Value, weight: Value, exclusive: Value) Thrown!nghttp2.PrioritySpec {
    const parent_id = try conversions.to_int32(rt, parent);
    const weight_value = try conversions.to_int32(rt, weight);
    return .{ .stream_id = parent_id, .weight = weight_value, .exclusive = exclusive == true_value };
}

// -----------------------------------------------------------------------------------
// Making and freeing sessions.
// -----------------------------------------------------------------------------------

//
// What Http2Options reads besides the nghttp2 options.
//
const SessionOptions = struct {
    option: nghttp2.Option,
    max_session_memory: u64 = default_max_session_memory,
    connection_window_size: i32 = default_connection_window_size,
    max_header_pairs: u32 = default_max_header_list_pairs,
    padding_strategy: u32 = padding_strategy_none,
    max_outstanding_pings: usize = default_max_pings,
    max_outstanding_settings: usize = default_max_settings,
};

//
// Http2Options: the session options the options buffer holds, over nghttp2's defaults
// and node's own: no closed streams kept, no automatic WINDOW_UPDATE (node sends them as
// JavaScript consumes the data), and ALTSVC and ORIGIN frames received by clients.
//
fn session_options(rt: *Runtime, state: Value, session_type: i32) SessionOptions {
    var made: SessionOptions = .{ .option = .{} };
    made.option.no_closed_streams = true;
    made.option.no_auto_window_update = true;
    if (session_type == session_type_client) {
        made.option.builtin_recv_extension_altsvc = true;
        made.option.builtin_recv_extension_origin = true;
    }
    const buffer = http2_util.options_buffer(rt, state);
    const flags = buffer[http2_util.idx_options_flags];
    const has = struct {
        fn f(all: u32, index: usize) bool {
            return all & (@as(u32, 1) << @intCast(index)) != 0;
        }
    }.f;
    if (has(flags, http2_util.idx_options_max_deflate_dynamic_table_size)) {
        made.option.max_deflate_dynamic_table_size = buffer[http2_util.idx_options_max_deflate_dynamic_table_size];
    }
    if (has(flags, http2_util.idx_options_max_reserved_remote_streams)) {
        made.option.max_reserved_remote_streams = buffer[http2_util.idx_options_max_reserved_remote_streams];
    }
    if (has(flags, http2_util.idx_options_max_send_header_block_length)) {
        made.option.max_send_header_block_length = buffer[http2_util.idx_options_max_send_header_block_length];
    }
    // The recommended default.
    made.option.peer_max_concurrent_streams = 100;
    if (has(flags, http2_util.idx_options_peer_max_concurrent_streams)) {
        made.option.peer_max_concurrent_streams = buffer[http2_util.idx_options_peer_max_concurrent_streams];
    }
    if (has(flags, http2_util.idx_options_strict_http_field_whitespace_validation)) {
        made.option.no_rfc9113_leading_and_trailing_ws_validation =
            buffer[http2_util.idx_options_strict_http_field_whitespace_validation] != 0;
    }
    if (has(flags, http2_util.idx_options_padding_strategy)) {
        made.padding_strategy = buffer[http2_util.idx_options_padding_strategy];
    }
    if (has(flags, http2_util.idx_options_max_header_list_pairs)) {
        made.max_header_pairs = buffer[http2_util.idx_options_max_header_list_pairs];
    }
    if (has(flags, http2_util.idx_options_max_outstanding_pings)) {
        made.max_outstanding_pings = buffer[http2_util.idx_options_max_outstanding_pings];
    }
    if (has(flags, http2_util.idx_options_max_outstanding_settings)) {
        made.max_outstanding_settings = buffer[http2_util.idx_options_max_outstanding_settings];
    }
    // maxSessionMemory is in megabytes.
    if (has(flags, http2_util.idx_options_max_session_memory)) {
        made.max_session_memory = @as(u64, buffer[http2_util.idx_options_max_session_memory]) * 1000000;
    }
    if (has(flags, http2_util.idx_options_max_settings)) {
        made.option.max_settings = buffer[http2_util.idx_options_max_settings];
    }
    if (has(flags, http2_util.idx_options_connection_window_size)) {
        made.connection_window_size = @bitCast(buffer[http2_util.idx_options_connection_window_size]);
    }
    if (has(flags, http2_util.idx_options_stream_reset_burst) and has(flags, http2_util.idx_options_stream_reset_rate)) {
        made.option.stream_reset_burst = buffer[http2_util.idx_options_stream_reset_burst];
        made.option.stream_reset_rate = buffer[http2_util.idx_options_stream_reset_rate];
    }
    return made;
}

//
// The Http2Session constructor: makes the native session of `handle` with the options
// the options buffer holds, its nghttp2 session and its fields, and tracks it.
//
fn make_session(rt: *Runtime, state: Value, handle: Value, session_type: i32) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    const record = net.make_record(rt);
    const session = gpa.create(Session) catch net.out_of_memory(rt);
    session.* = .{
        .rt = rt,
        .state = state,
        .record = record,
        .handle = handle,
        .fields = undefined_value,
        .gpa = gpa,
        .session_type = session_type,
    };
    net.set_field_number(rt, record, "address", @floatFromInt(@intFromPtr(session)));
    net.set_field(rt, record, "handle", handle);
    net.set_field(rt, record, "state", state);
    net.set_field(rt, record, "streams", try node_shared.make_map(rt));
    net.set_field(rt, record, "outgoing", node_shared.make_array(rt));
    net.set_field(rt, record, "pings", node_shared.make_array(rt));
    net.set_field(rt, record, "settings", node_shared.make_array(rt));
    net.set_field(rt, record, "holder", undefined_value);
    net.set_field(rt, record, "streamBufAb", undefined_value);
    const records = try node_shared.state_get(rt, state, "http2SessionRecords");
    _ = try node_shared.call_weak_map(rt, records, "set", &.{ handle, record });
    const registry = try node_shared.state_get(rt, state, "http2SessionRegistry");
    _ = registry_register(rt, registry, handle, net.field(rt, record, "address"));
    session.async_id = assign_async_id(rt, state, handle, "HTTP2SESSION", provider_http2session);
    session.statistics.session_type = session_type;
    session.statistics.start_time = hrtime(rt);
    const options = session_options(rt, state, session_type);
    session.max_session_memory = options.max_session_memory;
    if (session_type == session_type_server) {
        session.max_header_pairs = @max(options.max_header_pairs, 4);
    } else {
        session.max_header_pairs = @max(options.max_header_pairs, 1);
    }
    session.max_outstanding_pings = options.max_outstanding_pings;
    session.max_outstanding_settings = options.max_outstanding_settings;
    fetch_allowed_remote_custom_settings(session);
    session.padding_strategy = options.padding_strategy;
    var callbacks = callbacks_without_padding;
    if (session.padding_strategy != padding_strategy_none) {
        callbacks = callbacks_with_padding;
    }
    if (session_type == session_type_server) {
        session.ng = nghttp2.Session.server_new(session.counting_allocator(), callbacks, session, options.option) catch {
            net.out_of_memory(rt);
        };
    } else {
        session.ng = nghttp2.Session.client_new(session.counting_allocator(), callbacks, session, options.option) catch {
            net.out_of_memory(rt);
        };
    }
    // The connection window is set now, as an advertised window cannot shrink.
    const window = session.ng.?.set_local_window_size(nghttp2.flag_none, 0, options.connection_window_size);
    if (window != 0) {
        return check_failed(rt, "The connection window size is out of range");
    }
    // SessionJSFields: the bitfield and counts zero, maxSessionInvalidFrames 1000 and
    // maxSessionRejectedStreams 100.
    const buffer = make_array_buffer(rt, &([_]u8{0} ** fields_byte_length));
    const bytes = array_buffer_bytes(buffer);
    const endian = @import("builtin").cpu.arch.endian();
    std.mem.writeInt(u32, bytes[field_max_invalid_frames..][0..4], 1000, endian);
    std.mem.writeInt(u32, bytes[field_max_rejected_streams..][0..4], 100, endian);
    const prototype = runtime_state.intrinsic(rt, .uint8_array_prototype);
    session.fields = typed_array_object.create_typed_array(rt, prototype, .uint8, buffer, 0, fields_byte_length, false);
    net.set_field(rt, record, "fields", session.fields);
    try node_shared.set_property(rt, handle, "fields", session.fields);
}

//
// Frees a session's native state once its handle is collected, as ~Http2Session does:
// its streams lose their session, and the nghttp2 session is freed.
//
fn free_session(session: *Session) void {
    var iterator = session.all_streams.keyIterator();
    while (iterator.next()) |stream| {
        stream.*.session = null;
    }
    session.all_streams.deinit(session.gpa);
    session.streams.deinit(session.gpa);
    if (session.ng) |ng| {
        ng.del();
        session.ng = null;
    }
    session.outgoing_storage.deinit(session.gpa);
    session.pending_rst_streams.deinit(session.gpa);
    const gpa = session.gpa;
    gpa.destroy(session);
}

//
// Frees a stream's native state once its handle is collected.
//
fn free_stream(stream: *Stream) void {
    if (stream.session) |session| {
        if (session.streams.get(stream.id) == stream) {
            _ = session.streams.remove(stream.id);
        }
        _ = session.all_streams.remove(stream);
    }
    clear_headers(stream);
    stream.current_headers.deinit(stream.gpa);
    stream.inbound_data_chunks.deinit(stream.gpa);
    const gpa = stream.gpa;
    gpa.destroy(stream);
}

//
// The cleanup callback of the sessions' FinalizationRegistry: frees the native session
// whose address it holds.
//
fn session_cleanup_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const address: usize = @intFromFloat(value_module.to_number_unchecked(argument(call, 0)));
    free_session(@ptrFromInt(address));
    return undefined_value;
}

//
// The cleanup callback of the streams' FinalizationRegistry.
//
fn stream_cleanup_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    const address: usize = @intFromFloat(value_module.to_number_unchecked(argument(call, 0)));
    free_stream(@ptrFromInt(address));
    return undefined_value;
}

// -----------------------------------------------------------------------------------
// Http2Session's JavaScript methods.
// -----------------------------------------------------------------------------------

//
// Http2Session::New: `new Http2Session(type)`.
//
fn session_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Http2Session");
    const state = node_shared.state_of(call);
    const session_type = try conversions.to_int32(rt, argument(call, 0));
    const fallback = try node_shared.property(rt, call.callee, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const handle = object.create_object(rt, prototype);
    try make_session(rt, state, handle, session_type);
    return handle;
}

//
// Http2Session::Origin: origin(originString, count) submits an ORIGIN frame.
//
fn session_origin_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const count = try conversions.to_int32(rt, argument(call, 1));
    const gpa = session.gpa;
    var storage: std.ArrayList(u8) = .empty;
    defer storage.deinit(gpa);
    var list: std.ArrayList([]const u8) = .empty;
    defer list.deinit(gpa);
    try parse_origins(rt, argument(call, 0), @intCast(@max(count, 0)), &storage, &list);
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    const result = session.ng.?.submit_origin(nghttp2.flag_none, list.items);
    if (result != 0) {
        return check_failed(rt, "nghttp2_submit_origin failed");
    }
    return undefined_value;
}

//
// Http2Session::AltSvc: altsvc(id, origin, value) submits an ALTSVC frame.
//
fn session_altsvc_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const id = try conversions.to_int32(rt, argument(call, 0));
    const origin_value = try conversions.to_string(rt, argument(call, 1));
    const field_value = try conversions.to_string(rt, argument(call, 2));
    var origin_bytes = latin1_bytes(rt, origin_value);
    defer origin_bytes.deinit(session.gpa);
    var value_bytes = latin1_bytes(rt, field_value);
    defer value_bytes.deinit(session.gpa);
    if (origin_bytes.items.len + value_bytes.items.len > 16382) {
        return check_failed(rt, "The ALTSVC frame is too long");
    }
    if (!((origin_bytes.items.len != 0 and id == 0) or (origin_bytes.items.len == 0 and id != 0))) {
        return check_failed(rt, "The ALTSVC origin does not fit the stream");
    }
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    const result = session.ng.?.submit_altsvc(nghttp2.flag_none, id, origin_bytes.items, value_bytes.items);
    if (result != 0) {
        return check_failed(rt, "nghttp2_submit_altsvc failed");
    }
    return undefined_value;
}

//
// Http2Session::Ping: ping(payload, callback) sends a PING, with the 8-byte payload given
// or the start time.
//
fn session_ping_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    var payload: ?*const [8]u8 = null;
    var held: [8]u8 = undefined;
    if (is_view(argument(call, 0))) {
        const bytes = view_bytes(rt, argument(call, 0)).?;
        if (bytes.len != 8) {
            return check_failed(rt, "The PING payload must be 8 bytes");
        }
        @memcpy(&held, bytes);
        payload = &held;
    }
    if (!net.is_function(argument(call, 1))) {
        return check_failed(rt, "The PING callback must be a function");
    }
    return bool_value(add_ping(session, payload, argument(call, 1)));
}

//
// Http2Session::Consume: consume(socketHandle) binds the session to the socket: it reads
// and writes the socket's bytes itself from now on.
//
fn session_consume_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const given = argument(call, 0);
    if (!value_module.is_object(given)) {
        return check_failed(rt, "The stream to consume must be an object");
    }
    const net_state = try node_shared.state_get(rt, session.state, "netState");
    const holders = try node_shared.state_get(rt, net_state, "streamHandleHolders");
    var holder = undefined_value;
    if (value_module.is_object(holders)) {
        holder = try node_shared.call_weak_map(rt, holders, "get", &.{given});
    }
    if (!value_module.is_object(holder)) {
        return check_failed(rt, "The stream to consume is not a StreamBase");
    }
    // stream->PushStreamListener(this).
    net.set_field(rt, holder, "consumer", session.record);
    net.set_field(rt, session.record, "holder", holder);
    // node's socket is already reading (its afterConnect called read(0)); jsn's client
    // socket is not, so the consumed socket starts reading here.
    net.set_field_bool(rt, holder, "wantRead", true);
    return undefined_value;
}

//
// Http2Session::Receive: receive(buffer) feeds bytes the socket read before the session
// consumed it.
//
fn session_receive_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const bytes = view_bytes(rt, argument(call, 0)) orelse {
        return check_failed(rt, "The received data must be an ArrayBufferView");
    };
    const gpa = session.gpa;
    const copy = gpa.dupe(u8, bytes) catch net.out_of_memory(rt);
    defer gpa.free(copy);
    on_stream_read(session, copy);
    return undefined_value;
}

//
// Http2Session::Destroy: destroy(code, socketClosed) closes the session.
//
fn session_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const code = try conversions.to_uint32(rt, argument(call, 0));
    close_session(session, code, argument(call, 1) == true_value);
    return undefined_value;
}

//
// Http2Session::Goaway: goaway(code, lastStreamID, opaqueData) submits a GOAWAY, counting
// it when nghttp2 queued it.
//
fn session_goaway_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const code = try conversions.to_uint32(rt, argument(call, 0));
    var last_stream_id = try conversions.to_int32(rt, argument(call, 1));
    var opaque_data: []const u8 = &.{};
    if (view_bytes(rt, argument(call, 2))) |bytes| {
        opaque_data = bytes;
    }
    if (session.is_destroyed()) {
        return undefined_value;
    }
    const entered = scope_enter(session);
    defer scope_exit(session, entered);
    const ng = session.ng.?;
    // The last processed stream is the most recently made one.
    if (last_stream_id <= 0) {
        last_stream_id = ng.get_last_proc_stream_id();
    }
    // nghttp2 drops the frame when it is already terminating the session.
    const queued = ng.get_outbound_queue_size();
    if (ng.submit_goaway(nghttp2.flag_none, last_stream_id, code, opaque_data) == 0 and
        ng.get_outbound_queue_size() > queued)
    {
        session.pending_goaway_count += 1;
    }
    return undefined_value;
}

//
// Http2Session::HasPendingData.
//
fn session_has_pending_data_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    return bool_value(has_pending_data(session));
}

//
// Http2Session::Settings: settings(callback) sends the SETTINGS the settings buffer holds.
//
fn session_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    if (!net.is_function(argument(call, 0))) {
        return check_failed(rt, "The SETTINGS callback must be a function");
    }
    return bool_value(add_settings(session, argument(call, 0)));
}

//
// Http2Session::Request: request(headers, options, parent, weight, exclusive) submits a
// request and returns its stream handle, or nghttp2's error code.
//
fn session_request_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const options = try conversions.to_int32(rt, argument(call, 1));
    const priority = try priority_of(rt, argument(call, 2), argument(call, 3), argument(call, 4));
    var headers = try parse_headers(rt, argument(call, 0));
    defer headers.deinit(session.gpa);
    // SubmitRequest.
    const entered = scope_enter(session);
    const provider = stream_provider(null, options);
    const result = session.ng.?.submit_request(&priority, headers.nva.items, if (provider) |*held| held else null, null);
    assert(result != nghttp2.err_nomem);
    var stream: ?*Stream = null;
    if (result > 0) {
        stream = new_stream(session, result, .headers, options);
    }
    scope_exit(session, entered);
    if (result <= 0 or stream == null) {
        return int_value(result);
    }
    return stream.?.handle;
}

//
// Http2Session::SetNextStreamID.
//
fn session_set_next_stream_id_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const id = try conversions.to_int32(rt, argument(call, 0));
    if (session.ng.?.set_next_stream_id(id) < 0) {
        return false_value;
    }
    return true_value;
}

//
// Http2Session::SetLocalWindowSize: sets the connection's local window, returning
// nghttp2's result.
//
fn session_set_local_window_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const window_size = try conversions.to_int32(rt, argument(call, 0));
    const result = session.ng.?.set_local_window_size(nghttp2.flag_none, 0, window_size);
    return int_value(result);
}

//
// Http2Session::UpdateChunksSent: stores and returns the chunks sent since the last write.
//
fn session_update_chunks_sent_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const length = session.chunks_sent_since_last_write;
    try node_shared.set_property(rt, session.handle, "chunksSentSinceLastWrite", int_value(length));
    return int_value(length);
}

//
// Http2Session::RefreshState: writes the session's state into the sessionState buffer.
//
fn session_refresh_state_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    const buffer = http2_util.session_state(rt, session.state);
    const ng = session.ng.?;
    buffer[http2_util.idx_session_state_effective_local_window_size] = @floatFromInt(ng.get_effective_local_window_size());
    buffer[http2_util.idx_session_state_effective_recv_data_length] = @floatFromInt(ng.get_effective_recv_data_length());
    buffer[http2_util.idx_session_state_next_stream_id] = @floatFromInt(ng.get_next_stream_id());
    buffer[http2_util.idx_session_state_local_window_size] = @floatFromInt(ng.get_local_window_size());
    buffer[http2_util.idx_session_state_last_proc_stream_id] = @floatFromInt(ng.get_last_proc_stream_id());
    buffer[http2_util.idx_session_state_remote_window_size] = @floatFromInt(ng.get_remote_window_size());
    buffer[http2_util.idx_session_state_outbound_queue_size] = @floatFromInt(ng.get_outbound_queue_size());
    buffer[http2_util.idx_session_state_hd_deflate_dynamic_table_size] = @floatFromInt(ng.get_hd_deflate_dynamic_table_size());
    buffer[http2_util.idx_session_state_hd_inflate_dynamic_table_size] = @floatFromInt(ng.get_hd_inflate_dynamic_table_size());
    return undefined_value;
}

//
// Http2Session::RefreshSettings for the local settings.
//
fn session_local_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    update_settings_buffer(session, true);
    return undefined_value;
}

//
// Http2Session::RefreshSettings for the remote settings.
//
fn session_remote_settings_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    update_settings_buffer(session, false);
    return undefined_value;
}

//
// Http2Session::SetGracefulClose: a graceful close is under way.
//
fn session_set_graceful_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const session = try this_session(rt, call) orelse return undefined_value;
    session.graceful_close_initiated = true;
    return undefined_value;
}

// -----------------------------------------------------------------------------------
// Http2Stream's JavaScript methods.
// -----------------------------------------------------------------------------------

//
// `new Http2Stream()`: node's stream template has no constructor body, so this makes a
// bare object no native stream backs.
//
fn stream_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return undefined_value;
    }
    const fallback = try node_shared.property(rt, call.callee, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    return object.create_object(rt, prototype);
}

//
// The Stream `this` is the handle of, live: node's C++ CHECKs it is not destroyed and has
// its session.
//
fn this_live_stream(rt: *Runtime, call: *const NativeCall) Thrown!?*Stream {
    const stream = try this_stream(rt, call) orelse return null;
    if (stream.is_destroyed() or stream.session == null) {
        return check_failed(rt, "The Http2Stream is destroyed");
    }
    return stream;
}

//
// Http2Stream::GetID.
//
fn stream_id_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return undefined_value;
    return int_value(stream.id);
}

//
// Http2Stream::Destroy.
//
fn stream_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return undefined_value;
    stream_destroy(stream);
    return undefined_value;
}

//
// Http2Stream::Priority: priority(parent, weight, exclusive, silent).
//
fn stream_priority_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_live_stream(rt, call) orelse return undefined_value;
    const spec = try priority_of(rt, argument(call, 0), argument(call, 1), argument(call, 2));
    if (submit_priority(stream, &spec, argument(call, 3) == true_value) != 0) {
        return check_failed(rt, "nghttp2 refused the priority");
    }
    return undefined_value;
}

//
// Http2Stream::PushPromise: pushPromise(headers, options) returns the promised stream's
// handle, or nghttp2's error code.
//
fn stream_push_promise_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_live_stream(rt, call) orelse return undefined_value;
    const options = try conversions.to_int32(rt, argument(call, 1));
    var headers = try parse_headers(rt, argument(call, 0));
    defer headers.deinit(stream.gpa);
    var result: i32 = 0;
    const pushed = submit_push_promise(stream, headers.nva.items, &result, options);
    if (result <= 0 or pushed == null) {
        return int_value(result);
    }
    return pushed.?.handle;
}

//
// Http2Stream::Info: info(headers) submits informational headers.
//
fn stream_info_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_live_stream(rt, call) orelse return undefined_value;
    var headers = try parse_headers(rt, argument(call, 0));
    defer headers.deinit(stream.gpa);
    return int_value(submit_info(stream, headers.nva.items));
}

//
// Http2Stream::Trailers: trailers(headers) submits the trailers.
//
fn stream_trailers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_live_stream(rt, call) orelse return undefined_value;
    var headers = try parse_headers(rt, argument(call, 0));
    defer headers.deinit(stream.gpa);
    return int_value(submit_trailers(stream, headers.nva.items));
}

//
// Http2Stream::Respond: respond(headers, options) submits the response.
//
fn stream_respond_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_live_stream(rt, call) orelse return undefined_value;
    const options = try conversions.to_int32(rt, argument(call, 1));
    var headers = try parse_headers(rt, argument(call, 0));
    defer headers.deinit(stream.gpa);
    return int_value(submit_response(stream, headers.nva.items, options));
}

//
// Http2Stream::RstStream: rstStream(code) resets the stream.
//
fn stream_rst_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return undefined_value;
    const code = try conversions.to_uint32(rt, argument(call, 0));
    if (stream.is_destroyed() or stream.session == null) {
        return check_failed(rt, "The Http2Stream is destroyed");
    }
    submit_rst_stream(stream, code);
    return undefined_value;
}

//
// Http2Stream::RefreshState: writes the stream's state into the streamState buffer, or
// idle and zeros when nghttp2 no longer has the stream.
//
fn stream_refresh_state_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return undefined_value;
    const session = stream.session orelse return check_failed(rt, "The Http2Stream has no session");
    const buffer = http2_util.stream_state(rt, session.state);
    const ng = session.ng.?;
    if (ng.find_stream(stream.id)) |found| {
        buffer[http2_util.idx_stream_state] = @floatFromInt(found.get_state());
        buffer[http2_util.idx_stream_state_weight] = @floatFromInt(found.get_weight());
        buffer[http2_util.idx_stream_state_sum_dependency_weight] = @floatFromInt(found.get_sum_dependency_weight());
        buffer[http2_util.idx_stream_state_local_close] = @floatFromInt(ng.get_stream_local_close(stream.id));
        buffer[http2_util.idx_stream_state_remote_close] = @floatFromInt(ng.get_stream_remote_close(stream.id));
        buffer[http2_util.idx_stream_state_local_window_size] = @floatFromInt(ng.get_stream_local_window_size(stream.id));
    } else {
        buffer[http2_util.idx_stream_state] = @floatFromInt(nghttp2.stream_state_idle);
        buffer[http2_util.idx_stream_state_weight] = 0;
        buffer[http2_util.idx_stream_state_sum_dependency_weight] = 0;
        buffer[http2_util.idx_stream_state_local_close] = 0;
        buffer[http2_util.idx_stream_state_remote_close] = 0;
        buffer[http2_util.idx_stream_state_local_window_size] = 0;
    }
    return undefined_value;
}

//
// Http2Stream::ConsumeInbound: consumeInbound(remaining) releases the session memory of
// the DATA JavaScript consumed, `remaining` being what it still holds unreported, and
// restarts reading the socket if that lets the session go on.
//
fn stream_consume_inbound_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return undefined_value;
    const session = stream.session orelse return undefined_value;
    if (stream.is_destroyed() or session.ng == null) {
        return undefined_value;
    }
    const given = argument(call, 0);
    if (!value_module.is_number(given)) {
        return check_failed(rt, "The remaining length must be a number");
    }
    const value = value_module.to_number_unchecked(given);
    if (!std.math.isFinite(value) or value < 0 or @floor(value) != value or value > 9007199254740991) {
        return undefined_value;
    }
    const remaining: u64 = @intFromFloat(value);
    if (remaining >= stream.inbound_consumed_data) {
        return undefined_value;
    }
    const consumed = stream.inbound_consumed_data - remaining;
    var memory = consumed;
    var to_consume = consumed;
    while (to_consume > 0) {
        assert(stream.inbound_data_chunks.items.len > 0);
        const chunk = &stream.inbound_data_chunks.items[0];
        if (to_consume < chunk.*) {
            chunk.* -= to_consume;
            break;
        }
        to_consume -= chunk.*;
        _ = stream.inbound_data_chunks.orderedRemove(0);
        memory += data_chunk_overhead;
    }
    stream.inbound_consumed_data = remaining;
    assert(memory <= stream.inbound_consumed_data_memory);
    stream.inbound_consumed_data_memory -= memory;
    decrement_session_memory(session, memory);
    session.inbound_queued_data_memory -= memory;
    maybe_start_reading(session);
    return undefined_value;
}

//
// StreamBase::JSMethod<ReadStartJS>: Http2Stream::ReadStart.
//
fn stream_read_start_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_live_stream(rt, call) orelse return undefined_value;
    return int_value(stream_read_start(stream));
}

//
// StreamBase::JSMethod<ReadStopJS>: Http2Stream::ReadStop.
//
fn stream_read_stop_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_live_stream(rt, call) orelse return undefined_value;
    return int_value(stream_read_stop(stream));
}

//
// StreamBase::Shutdown(req): an Http2Stream makes no ShutdownWrap of its own and shuts
// down synchronously, returning 1.
//
fn stream_shutdown_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return undefined_value;
    if (!value_module.is_object(argument(call, 0))) {
        return check_failed(rt, "The shutdown request must be an object");
    }
    if (stream.session == null) {
        return int_value(uv(rt, linux_epipe));
    }
    return int_value(do_shutdown(stream));
}

//
// StreamBase::UseUserBuffer: useUserBuffer(buffer) reads into the given buffer from now on.
//
fn stream_use_user_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return undefined_value;
    if (!is_view(argument(call, 0))) {
        return check_failed(rt, "The user buffer must be a Buffer");
    }
    net.set_field(rt, stream.record, "userBuffer", argument(call, 0));
    return int_value(0);
}

//
// Makes a WriteWrap the way StreamBase::Write makes one for a write JavaScript passed no
// request for, from the WriteWrap template.
//
fn new_write_wrap(rt: *Runtime, state: Value) Thrown!Value {
    const constructor = try node_shared.state_get(rt, state, "WriteWrap");
    return function.construct(rt, constructor, &.{}, constructor);
}

//
// StreamWriteResult.
//
const StreamWriteResult = struct { is_async: bool, err: i32, req: Value, bytes: usize };

//
// StreamBase::Write for an Http2Stream: counts the bytes, makes the request when none was
// given (attaching it, CreateWriteWrap), and queues the buffers (DoWrite). Http2Stream
// has no DoTryWrite, so a queued write is asynchronous.
//
fn stream_base_write(rt: *Runtime, stream: *Stream, state: Value, buffers: []const WriteBuffer, given: Value) Thrown!StreamWriteResult {
    var total: usize = 0;
    for (buffers) |buffer| {
        total += buffer.length;
    }
    stream.bytes_written += total;
    var req = given;
    if (!value_module.is_object(req)) {
        req = try new_write_wrap(rt, state);
    }
    _ = assign_async_id(rt, state, req, "WRITEWRAP", provider_writewrap);
    const err = do_write(stream, req, buffers);
    return .{ .is_async = err == 0, .err = err, .req = req, .bytes = total };
}

//
// StreamBase::FinishWrite: records the write's bytes, whether it is asynchronous and its
// error in streamBaseState, and returns the request when JavaScript passed none, else the
// error.
//
fn finish_write(rt: *Runtime, state: Value, result: StreamWriteResult, lazy: bool) Value {
    const slots = stream_base_state(rt, state);
    slots[k_bytes_written] = @truncate(@as(i64, @intCast(result.bytes)));
    slots[k_last_write_was_async] = @intFromBool(result.is_async);
    slots[k_last_write_err] = result.err;
    if (lazy) {
        return result.req;
    }
    return int_value(result.err);
}

//
// ParseEncoding: the encoding a writev chunk names, Latin-1 when it names none jsn knows.
//
fn parse_encoding(rt: *Runtime, value: Value) node_buffer.Encoding {
    if (!value_module.is_string(value)) {
        return .latin1;
    }
    var bytes = latin1_bytes(rt, value);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const lowered = bytes.items;
    for (lowered) |*byte| {
        byte.* = std.ascii.toLower(byte.*);
    }
    const table = [_]struct { name: []const u8, encoding: node_buffer.Encoding }{
        .{ .name = "utf8", .encoding = .utf8 },       .{ .name = "utf-8", .encoding = .utf8 },
        .{ .name = "buffer", .encoding = .utf8 },     .{ .name = "ucs2", .encoding = .ucs2 },
        .{ .name = "ucs-2", .encoding = .ucs2 },      .{ .name = "utf16le", .encoding = .ucs2 },
        .{ .name = "utf-16le", .encoding = .ucs2 },   .{ .name = "latin1", .encoding = .latin1 },
        .{ .name = "binary", .encoding = .latin1 },   .{ .name = "ascii", .encoding = .ascii },
        .{ .name = "base64", .encoding = .base64 },   .{ .name = "base64url", .encoding = .base64url },
        .{ .name = "hex", .encoding = .hex },
    };
    for (table) |entry| {
        if (std.mem.eql(u8, lowered, entry.name)) {
            return entry.encoding;
        }
    }
    return .latin1;
}

//
// StringBytes::Write: the bytes of a string in an encoding, appended to `out`.
//
fn append_encoded(rt: *Runtime, out: *std.ArrayList(u8), value: Value, encoding: node_buffer.Encoding) void {
    const gpa = runtime_state.system_allocator(rt);
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    const capacity: usize = switch (encoding) {
        .latin1, .ascii => length,
        .ucs2 => length * 2,
        .utf8 => @intCast(node_buffer.utf8_byte_length(units)),
        .hex => length / 2,
        .base64, .base64url => (length * 3) / 4 + 3,
    };
    const start = out.items.len;
    out.resize(gpa, start + capacity) catch net.out_of_memory(rt);
    const written = node_buffer.encode(units, encoding, out.items[start..]);
    out.shrinkRetainingCapacity(start + written);
}

//
// StreamBase::Writev: writev(req, chunks, allBuffers) writes buffers, or pairs of a chunk
// and its encoding, the strings flattened into one storage the request keeps.
//
fn stream_writev_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return undefined_value;
    const state = node_shared.state_of(call);
    const gpa = stream.gpa;
    const lazy = !value_module.is_object(argument(call, 0));
    const chunks = argument(call, 1);
    if (!value_module.is_object(chunks)) {
        return check_failed(rt, "The chunks must be an array");
    }
    const all_buffers = argument(call, 2) == true_value;
    const length = try node_shared.array_length(rt, chunks);
    const count: usize = if (all_buffers) @intCast(length) else @intCast(length >> 1);
    var buffers: std.ArrayList(WriteBuffer) = .empty;
    defer buffers.deinit(gpa);
    if (all_buffers) {
        var index: usize = 0;
        while (index < count) : (index += 1) {
            const chunk = try node_shared.array_at(rt, chunks, index);
            const bytes = view_bytes(rt, chunk) orelse return check_failed(rt, "A chunk must be a Buffer");
            buffers.append(gpa, .{ .buffer = chunk, .offset = 0, .length = bytes.len }) catch net.out_of_memory(rt);
        }
    } else {
        var storage: std.ArrayList(u8) = .empty;
        defer storage.deinit(gpa);
        var pending: std.ArrayList(struct { index: usize, offset: usize, length: usize }) = .empty;
        defer pending.deinit(gpa);
        var index: usize = 0;
        while (index < count) : (index += 1) {
            const chunk = try node_shared.array_at(rt, chunks, index * 2);
            if (view_bytes(rt, chunk)) |bytes| {
                buffers.append(gpa, .{ .buffer = chunk, .offset = 0, .length = bytes.len }) catch net.out_of_memory(rt);
                continue;
            }
            const string_value = try conversions.to_string(rt, chunk);
            const encoding = parse_encoding(rt, try node_shared.array_at(rt, chunks, index * 2 + 1));
            const start = storage.items.len;
            append_encoded(rt, &storage, string_value, encoding);
            pending.append(gpa, .{ .index = buffers.items.len, .offset = start, .length = storage.items.len - start }) catch net.out_of_memory(rt);
            buffers.append(gpa, .{ .buffer = undefined_value, .offset = start, .length = storage.items.len - start }) catch net.out_of_memory(rt);
        }
        if (storage.items.len > std.math.maxInt(i32)) {
            return int_value(uv(rt, linux_enobufs));
        }
        if (pending.items.len > 0) {
            const held = make_array_buffer(rt, storage.items);
            for (pending.items) |entry| {
                buffers.items[entry.index].buffer = held;
            }
        }
    }
    const result = try stream_base_write(rt, stream, state, buffers.items, argument(call, 0));
    return finish_write(rt, state, result, lazy);
}

//
// StreamBase::WriteBuffer: writeBuffer(req, buffer) writes a Uint8Array.
//
fn stream_write_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return undefined_value;
    const state = node_shared.state_of(call);
    const buffer = argument(call, 1);
    if (!is_uint8_array(buffer)) {
        return check_failed(rt, "The data must be a Uint8Array");
    }
    const lazy = !value_module.is_object(argument(call, 0));
    const bytes = view_bytes(rt, buffer).?;
    const result = try stream_base_write(rt, stream, state, &.{.{ .buffer = buffer, .offset = 0, .length = bytes.len }}, argument(call, 0));
    return finish_write(rt, state, result, lazy);
}

//
// StreamBase::WriteString<encoding>: writes a string's bytes in an encoding, from storage
// the request keeps.
//
fn write_string(comptime encoding: node_buffer.Encoding) define.NativeBody {
    return struct {
        fn run(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const stream = try this_stream(rt, call) orelse return undefined_value;
            const state = node_shared.state_of(call);
            const given = argument(call, 1);
            if (!value_module.is_string(given)) {
                return check_failed(rt, "The data must be a string");
            }
            const lazy = !value_module.is_object(argument(call, 0));
            var storage: std.ArrayList(u8) = .empty;
            defer storage.deinit(stream.gpa);
            append_encoded(rt, &storage, given, encoding);
            if (storage.items.len > std.math.maxInt(i32)) {
                return int_value(uv(rt, linux_enobufs));
            }
            const held = make_array_buffer(rt, storage.items);
            const result = try stream_base_write(rt, stream, state, &.{.{ .buffer = held, .offset = 0, .length = storage.items.len }}, argument(call, 0));
            return finish_write(rt, state, result, lazy);
        }
    }.run;
}

//
// StreamBase::GetFD: an Http2Stream has no descriptor.
//
fn stream_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_stream(rt, call) orelse return int_value(uv(rt, linux_einval));
    return int_value(-1);
}

//
// StreamBase::GetExternal: jsn has no External values, so undefined.
//
fn stream_external_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// StreamBase::GetBytesRead.
//
fn stream_bytes_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return int_value(0);
    return number(@floatFromInt(stream.bytes_read));
}

//
// StreamBase::GetBytesWritten.
//
fn stream_bytes_written_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stream = try this_stream(rt, call) orelse return int_value(0);
    return number(@floatFromInt(stream.bytes_written));
}

//
// The onread getter: the function in the stream's onread field.
//
fn stream_onread_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try record_of(rt, node_shared.state_of(call), "http2StreamRecords", call.this) orelse return undefined_value;
    return net.field(rt, record, "onread");
}

//
// The onread setter, which CHECKs it is given a function.
//
fn stream_onread_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const record = try record_of(rt, node_shared.state_of(call), "http2StreamRecords", call.this) orelse return undefined_value;
    if (!net.is_function(argument(call, 0))) {
        return check_failed(rt, "onread must be a function");
    }
    net.set_field(rt, record, "onread", argument(call, 0));
    return undefined_value;
}

// -----------------------------------------------------------------------------------
// AsyncWrap's methods, WriteWrap, ShutdownWrap and setCallbackFunctions.
// -----------------------------------------------------------------------------------

//
// AsyncWrap::GetAsyncId: the handle's async id, or -1 for an object no handle backs.
//
fn get_async_id_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const ids = try node_shared.state_get(rt, node_shared.state_of(call), "http2AsyncIds");
    if (!value_module.is_object(call.this)) {
        return int_value(-1);
    }
    const id = try node_shared.call_weak_map(rt, ids, "get", &.{call.this});
    if (!value_module.is_number(id)) {
        return int_value(-1);
    }
    return id;
}

//
// AsyncWrap::GetProviderType: the handle's provider, or -1.
//
fn get_provider_type_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const providers = try node_shared.state_get(rt, node_shared.state_of(call), "http2Providers");
    if (!value_module.is_object(call.this)) {
        return int_value(-1);
    }
    const provider = try node_shared.call_weak_map(rt, providers, "get", &.{call.this});
    if (!value_module.is_number(provider)) {
        return int_value(-1);
    }
    return provider;
}

//
// AsyncWrap::AsyncReset: gives the handle a new async id, telling the destroy hooks the
// old one is gone.
//
fn async_reset_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (!value_module.is_object(call.this)) {
        return undefined_value;
    }
    const providers = try node_shared.state_get(rt, state, "http2Providers");
    const provider = try node_shared.call_weak_map(rt, providers, "get", &.{call.this});
    if (!value_module.is_number(provider)) {
        return undefined_value;
    }
    const ids = try node_shared.state_get(rt, state, "http2AsyncIds");
    const old = try node_shared.call_weak_map(rt, ids, "get", &.{call.this});
    if (value_module.is_number(old)) {
        async_context.queue_destroy(rt, @intFromFloat(value_module.to_number_unchecked(old)));
    }
    const names = [_][]const u8{ "HTTP2SESSION", "HTTP2STREAM", "HTTP2PING", "HTTP2SETTINGS" };
    const index: usize = @intFromFloat(value_module.to_number_unchecked(provider));
    var type_name: []const u8 = "WRITEWRAP";
    if (index >= 13 and index <= 16) {
        type_name = names[index - 13];
    } else if (index == 35) {
        type_name = "SHUTDOWNWRAP";
    }
    _ = assign_async_id(rt, state, call.this, type_name, value_module.to_number_unchecked(provider));
    return undefined_value;
}

//
// `new WriteWrap()`: a write request with the fields the WriteWrap template makes, so its
// shape stays the same: oncomplete, callback, handle, async, bytes, buffer, writeStatus.
//
fn write_wrap_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "WriteWrap");
    const fallback = try node_shared.property(rt, call.callee, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const fields = [_]struct { name: []const u8, value: Value }{
        .{ .name = "oncomplete", .value = null_value },
        .{ .name = "callback", .value = null_value },
        .{ .name = "handle", .value = null_value },
        .{ .name = "async", .value = false_value },
        .{ .name = "bytes", .value = int_value(0) },
        .{ .name = "buffer", .value = null_value },
        .{ .name = "writeStatus", .value = null_value },
    };
    for (fields) |entry| {
        node_shared.define_data(rt, made, entry.name, entry.value, attribute.default_data);
    }
    return made;
}

//
// `new ShutdownWrap()`: a shutdown request with the template's oncomplete, callback and
// handle fields.
//
fn shutdown_wrap_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "ShutdownWrap");
    const fallback = try node_shared.property(rt, call.callee, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    node_shared.define_data(rt, made, "oncomplete", null_value, attribute.default_data);
    node_shared.define_data(rt, made, "callback", null_value, attribute.default_data);
    node_shared.define_data(rt, made, "handle", null_value, attribute.default_data);
    return made;
}

//
// The names setCallbackFunctions stores its 11 functions under in the state, in node's
// argument order: env's http2session_on_*_function.
//
const callback_names = [_][]const u8{
    "http2SessionOnError",       "http2SessionOnPriority",   "http2SessionOnSettings",
    "http2SessionOnPing",        "http2SessionOnHeaders",    "http2SessionOnFrameError",
    "http2SessionOnGoawayData",  "http2SessionOnAltsvc",     "http2SessionOnOrigin",
    "http2SessionOnStreamTrailers", "http2SessionOnStreamClose",
};

//
// SetCallbackFunctions: stores the session callbacks core.js gives.
//
fn set_callback_functions_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (call.arguments.len != callback_names.len) {
        return check_failed(rt, "setCallbackFunctions takes 11 functions");
    }
    for (call.arguments) |given| {
        if (!net.is_function(given)) {
            return check_failed(rt, "setCallbackFunctions takes 11 functions");
        }
    }
    for (callback_names, call.arguments) |name, given| {
        node_shared.state_set(rt, state, name, given);
    }
    return undefined_value;
}

// -----------------------------------------------------------------------------------
// Setting the binding up.
// -----------------------------------------------------------------------------------

//
// Defines a binding method on a class prototype, as SetProtoMethod does: enumerable,
// writable and configurable, of length 0, run in a binding method's callback scope.
//
fn proto_method(rt: *Runtime, prototype: Value, name: []const u8, comptime body: define.NativeBody, state: Value) void {
    _ = node_shared.define_method_on(rt, prototype, name, js_method(body), 0, state, true);
}

//
// Defines a getter-only accessor on the Http2Stream prototype, as StreamBase::AddMethod
// does: read-only, not deletable, not enumerable.
//
fn stream_getter(rt: *Runtime, prototype: Value, name: []const u8, comptime body: define.NativeBody, state: Value) void {
    node_shared.define_accessor_on(rt, prototype, name, body, null, state, false);
}

//
// Makes the AsyncWrap prototype the handle classes inherit: getAsyncId, asyncReset and
// getProviderType.
//
fn make_async_wrap_prototype(rt: *Runtime, state: Value) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    proto_method(rt, prototype, "getAsyncId", get_async_id_body, state);
    proto_method(rt, prototype, "asyncReset", async_reset_body, state);
    proto_method(rt, prototype, "getProviderType", get_provider_type_body, state);
    return prototype;
}

//
// Makes a FinalizationRegistry whose cleanup callback is `body`.
//
fn make_registry(rt: *Runtime, state: Value, comptime body: define.NativeBody) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .finalization_registry_constructor);
    const cleanup = net.make_closure(rt, body, "", 1, state);
    return function.construct(rt, constructor, &.{cleanup}, constructor);
}

//
// Sets up the session handles of internalBinding('http2') as node_http2.cc's Initialize
// does, and the pieces of internalBinding('stream_wrap') and internalBinding('uv') core.js
// reads, in the state node-http2.zig shares between the node:http2 files.
//
pub fn setup_binding(rt: *Runtime, state: Value) Thrown!void {
    const binding = try node_shared.state_get(rt, state, "binding");
    assert(value_module.is_object(binding));
    node_shared.state_set(rt, state, "http2SessionRecords", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "http2StreamRecords", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "http2AsyncIds", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "http2Providers", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "http2SessionRegistry", try make_registry(rt, state, session_cleanup_body));
    node_shared.state_set(rt, state, "http2StreamRegistry", try make_registry(rt, state, stream_cleanup_body));
    node_shared.state_set(rt, state, "http2ScopeDepth", int_value(0));
    node_shared.state_set(rt, state, "http2HasPendingException", false_value);
    node_shared.state_set(rt, state, "http2PendingException", undefined_value);
    for (callback_names) |name| {
        node_shared.state_set(rt, state, name, undefined_value);
    }
    const async_wrap_prototype = make_async_wrap_prototype(rt, state);
    node_shared.state_set(rt, state, "http2PingPrototype", object.create_object(rt, async_wrap_prototype));
    node_shared.state_set(rt, state, "http2SettingsPrototype", object.create_object(rt, async_wrap_prototype));

    const set_callbacks = define.create_function(rt, set_callback_functions_body, text(rt, "setCallbackFunctions"), 0);
    define.slots_of(set_callbacks)[0] = state;
    node_shared.define_data(rt, binding, "setCallbackFunctions", set_callbacks, attribute.default_data);

    // Http2Stream, with its methods and StreamBase's.
    const stream_prototype = object.create_object(rt, async_wrap_prototype);
    const stream_class = node_shared.create_class(rt, stream_constructor_body, "Http2Stream", 0, stream_prototype, 0, state);
    proto_method(rt, stream_prototype, "id", stream_id_body, state);
    proto_method(rt, stream_prototype, "destroy", stream_destroy_body, state);
    proto_method(rt, stream_prototype, "priority", stream_priority_body, state);
    proto_method(rt, stream_prototype, "pushPromise", stream_push_promise_body, state);
    proto_method(rt, stream_prototype, "info", stream_info_body, state);
    proto_method(rt, stream_prototype, "trailers", stream_trailers_body, state);
    proto_method(rt, stream_prototype, "respond", stream_respond_body, state);
    proto_method(rt, stream_prototype, "rstStream", stream_rst_stream_body, state);
    proto_method(rt, stream_prototype, "refreshState", stream_refresh_state_body, state);
    proto_method(rt, stream_prototype, "consumeInbound", stream_consume_inbound_body, state);
    stream_getter(rt, stream_prototype, "fd", stream_fd_body, state);
    stream_getter(rt, stream_prototype, "_externalStream", stream_external_body, state);
    stream_getter(rt, stream_prototype, "bytesRead", stream_bytes_read_body, state);
    stream_getter(rt, stream_prototype, "bytesWritten", stream_bytes_written_body, state);
    proto_method(rt, stream_prototype, "readStart", stream_read_start_body, state);
    proto_method(rt, stream_prototype, "readStop", stream_read_stop_body, state);
    proto_method(rt, stream_prototype, "shutdown", stream_shutdown_body, state);
    proto_method(rt, stream_prototype, "useUserBuffer", stream_use_user_buffer_body, state);
    proto_method(rt, stream_prototype, "writev", stream_writev_body, state);
    proto_method(rt, stream_prototype, "writeBuffer", stream_write_buffer_body, state);
    proto_method(rt, stream_prototype, "writeAsciiString", write_string(.ascii), state);
    proto_method(rt, stream_prototype, "writeUtf8String", write_string(.utf8), state);
    proto_method(rt, stream_prototype, "writeUcs2String", write_string(.ucs2), state);
    proto_method(rt, stream_prototype, "writeLatin1String", write_string(.latin1), state);
    node_shared.define_data(rt, stream_prototype, "isStreamBase", true_value, attribute.default_data);
    node_shared.define_accessor_on(rt, stream_prototype, "onread", stream_onread_get_body, stream_onread_set_body, state, false);
    node_shared.state_set(rt, state, "http2StreamPrototype", stream_prototype);
    node_shared.define_data(rt, binding, "Http2Stream", stream_class, attribute.default_data);

    // Http2Session.
    const session_prototype = object.create_object(rt, async_wrap_prototype);
    const session_class = node_shared.create_class(rt, session_constructor_body, "Http2Session", 0, session_prototype, 0, state);
    proto_method(rt, session_prototype, "origin", session_origin_body, state);
    proto_method(rt, session_prototype, "altsvc", session_altsvc_body, state);
    proto_method(rt, session_prototype, "ping", session_ping_body, state);
    proto_method(rt, session_prototype, "consume", session_consume_body, state);
    proto_method(rt, session_prototype, "receive", session_receive_body, state);
    proto_method(rt, session_prototype, "destroy", session_destroy_body, state);
    proto_method(rt, session_prototype, "goaway", session_goaway_body, state);
    proto_method(rt, session_prototype, "hasPendingData", session_has_pending_data_body, state);
    proto_method(rt, session_prototype, "settings", session_settings_body, state);
    proto_method(rt, session_prototype, "request", session_request_body, state);
    proto_method(rt, session_prototype, "setNextStreamID", session_set_next_stream_id_body, state);
    proto_method(rt, session_prototype, "setLocalWindowSize", session_set_local_window_size_body, state);
    proto_method(rt, session_prototype, "updateChunksSent", session_update_chunks_sent_body, state);
    proto_method(rt, session_prototype, "refreshState", session_refresh_state_body, state);
    proto_method(rt, session_prototype, "localSettings", session_local_settings_body, state);
    proto_method(rt, session_prototype, "remoteSettings", session_remote_settings_body, state);
    proto_method(rt, session_prototype, "setGracefulClose", session_set_graceful_close_body, state);
    node_shared.define_data(rt, binding, "Http2Session", session_class, attribute.default_data);

    // internalBinding('stream_wrap') and internalBinding('uv').
    const stream_state_buffer = make_array_buffer(rt, &([_]u8{0} ** (stream_base_state_count * 4)));
    const int32_prototype = runtime_state.intrinsic(rt, .int32_array_prototype);
    const stream_base_state_value = typed_array_object.create_typed_array(rt, int32_prototype, .int32, stream_state_buffer, 0, stream_base_state_count, false);
    node_shared.state_set(rt, state, "streamBaseState", stream_base_state_value);
    const write_wrap_prototype = object.create_object(rt, async_wrap_prototype);
    const write_wrap = node_shared.create_class(rt, write_wrap_constructor_body, "WriteWrap", 0, write_wrap_prototype, 0, state);
    node_shared.state_set(rt, state, "WriteWrap", write_wrap);
    const shutdown_wrap_prototype = object.create_object(rt, async_wrap_prototype);
    const shutdown_wrap = node_shared.create_class(rt, shutdown_wrap_constructor_body, "ShutdownWrap", 0, shutdown_wrap_prototype, 0, state);
    node_shared.state_set(rt, state, "ShutdownWrap", shutdown_wrap);
    node_shared.state_set(rt, state, "kReadBytesOrError", int_value(k_read_bytes_or_error));
    node_shared.state_set(rt, state, "kArrayBufferOffset", int_value(k_array_buffer_offset));
    node_shared.state_set(rt, state, "kBytesWritten", int_value(k_bytes_written));
    node_shared.state_set(rt, state, "kLastWriteWasAsync", int_value(k_last_write_was_async));
    node_shared.state_set(rt, state, "kLastWriteErr", int_value(k_last_write_err));
    node_shared.state_set(rt, state, "UV_EOF", int_value(uv_eof));
}

test {
    _ = @import("node-http2-binding.test.zig");
}
