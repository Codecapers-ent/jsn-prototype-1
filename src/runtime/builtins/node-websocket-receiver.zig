//
// undici's lib/web/websocket/receiver.js, sender.js, frame.js and permessage-deflate.js, as
// node v26.15.0 bundles them (deps/undici 8.14.1): the ByteParser that reads frames off the
// socket, the SendQueue that writes them in order, WebsocketFrameSend that masks a frame,
// and PerMessageDeflate that inflates a compressed message. Each keeps undici's steps,
// checks and messages in undici's order. ByteParser's private fields are a record in a
// WeakMap, as the other undici classes keep theirs, and its methods sit on its prototype as
// undici's do.
//
const std = @import("std");
const define = @import("define.zig");
const fb = @import("node-fetch-body.zig");
const node_fetch_formdata_parser = @import("node-fetch-formdata-parser.zig");
const node_shared = @import("node-shared.zig");
const websocket = @import("node-websocket.zig");
const connection = @import("node-websocket-connection.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;
const opcodes = websocket.opcodes;
const send_hints = websocket.send_hints;

//
// constants.js's parserStates.
//
pub const parser_states = struct {
    pub const info: f64 = 0;
    pub const payloadlength_16: f64 = 2;
    pub const payloadlength_64: f64 = 3;
    pub const read_data: f64 = 4;
};

//
// core/constants.js's defaultWebSocketMaxFragments and defaultWebSocketMaxPayloadSize.
//
pub const default_max_fragments: f64 = 131072;
pub const default_max_payload_size: f64 = 128 * 1024 * 1024;

//
// frame.js's BUFFER_SIZE, the random bytes generateMask fills at once.
//
pub const mask_buffer_size: f64 = 8 * 1024;

//
// Makes ByteParser and keeps what the files share in the fetch state: Writable,
// constants.js's emptyBuffer, frame.js's mask buffer and permessage-deflate.js's tail.
//
pub fn setup(rt: *Runtime, state: Value) Thrown!void {
    const stream_module = try fb.held(rt, state, "streamModule");
    const writable = try u.get(rt, stream_module, "Writable");
    node_shared.state_set(rt, state, "Writable", writable);
    const buffer = try fb.held(rt, state, "Buffer");
    node_shared.state_set(rt, state, "websocketEmptyBuffer", try u.call(rt, buffer, "allocUnsafe", &.{u.number(0)}));
    node_shared.state_set(rt, state, "websocketMaskBuffer", null_value);
    node_shared.state_set(rt, state, "websocketMaskIndex", u.number(mask_buffer_size));
    const tail = u.array(rt);
    for ([_]f64{ 0x00, 0x00, 0xff, 0xff }) |byte| try u.push(rt, tail, u.number(byte));
    node_shared.state_set(rt, state, "websocketTail", try u.call(rt, buffer, "from", &.{tail}));
    node_shared.state_set(rt, state, "byteParsers", try node_shared.make_weak_map(rt));
    const class = try u.make_class(rt, state, construct_byte_parser, "ByteParser", 2, writable);
    try u.method(rt, state, class, "_write", byte_parser_write, 3);
    try u.method(rt, state, class, "run", byte_parser_run, 1);
    try u.method(rt, state, class, "consume", byte_parser_consume, 1);
    try u.method(rt, state, class, "writeFragments", byte_parser_write_fragments, 1);
    try u.method(rt, state, class, "consumeFragments", byte_parser_consume_fragments, 0);
    try u.method(rt, state, class, "parseCloseBody", byte_parser_parse_close_body, 1);
    try u.method(rt, state, class, "parseControlFrame", byte_parser_parse_control_frame, 1);
    try u.getter(rt, state, class, "closingInfo", byte_parser_closing_info);
    node_shared.state_set(rt, state, "ByteParser", class);
}

//
// constants.js's emptyBuffer.
//
pub fn empty_buffer(rt: *Runtime, state: Value) Thrown!Value {
    return fb.held(rt, state, "websocketEmptyBuffer");
}

//
// frame.js's generateMask(): four bytes of the random buffer, filled again with
// randomFillSync once all of it is used.
//
pub fn generate_mask(rt: *Runtime, state: Value) Thrown![4]u8 {
    var index = u.num(try fb.held(rt, state, "websocketMaskIndex"));
    var buffer = try fb.held(rt, state, "websocketMaskBuffer");
    if (index == mask_buffer_size) {
        index = 0;
        if (buffer == null_value) {
            buffer = try u.call(rt, try fb.held(rt, state, "Buffer"), "allocUnsafeSlow", &.{u.number(mask_buffer_size)});
            node_shared.state_set(rt, state, "websocketMaskBuffer", buffer);
        }
        const crypto = try fb.held(rt, state, "crypto");
        _ = try u.call(rt, crypto, "randomFillSync", &.{ buffer, u.number(0), u.number(mask_buffer_size) });
    }
    const bytes = node_fetch_formdata_parser.bytes_of(buffer);
    const at: usize = @intFromFloat(index);
    node_shared.state_set(rt, state, "websocketMaskIndex", u.number(index + 4));
    return .{ bytes[at], bytes[at + 1], bytes[at + 2], bytes[at + 3] };
}

//
// The writable bytes of a Buffer or other Uint8Array.
//
fn mutable_bytes(view: Value) []u8 {
    return @constCast(node_fetch_formdata_parser.bytes_of(view));
}

//
// new WebsocketFrameSend(data).createFrame(opcode): the header with FIN, the opcode, the
// length in 7, 16 or 64 bits and a fresh mask, then the masked body.
//
pub fn create_frame(rt: *Runtime, state: Value, frame_data: Value, opcode: u8) Thrown!Value {
    const mask_key = try generate_mask(rt, state);
    const body_length: usize = if (u.nullish(frame_data)) 0 else @intFromFloat(u.num(try u.get(rt, frame_data, "byteLength")));
    var payload_length: usize = body_length;
    var offset: usize = 6;
    if (body_length > websocket.max_unsigned_16_bit) {
        offset += 8;
        payload_length = 127;
    } else if (body_length > 125) {
        offset += 2;
        payload_length = 126;
    }
    const buffer_class = try fb.held(rt, state, "Buffer");
    const buffer = try u.call(rt, buffer_class, "allocUnsafe", &.{u.number(@floatFromInt(body_length + offset))});
    const bytes = mutable_bytes(buffer);
    bytes[0] = 0;
    bytes[1] = 0;
    bytes[0] |= 0x80;
    bytes[0] = (bytes[0] & 0xF0) + opcode;
    bytes[offset - 4] = mask_key[0];
    bytes[offset - 3] = mask_key[1];
    bytes[offset - 2] = mask_key[2];
    bytes[offset - 1] = mask_key[3];
    bytes[1] = @intCast(payload_length);
    if (payload_length == 126) {
        std.mem.writeInt(u16, bytes[2..4], @intCast(body_length), .big);
    } else if (payload_length == 127) {
        bytes[2] = 0;
        bytes[3] = 0;
        std.mem.writeInt(u48, bytes[4..10], @intCast(body_length), .big);
    }
    bytes[1] |= 0x80;
    if (body_length > 0) {
        const data = node_fetch_formdata_parser.bytes_of(frame_data);
        for (0..body_length) |i| {
            bytes[offset + i] = data[i] ^ mask_key[i & 3];
        }
    }
    return buffer;
}

//
// WebsocketFrameSend.createFastTextFrame(buffer): masks the buffer in place and returns the
// header and the buffer.
//
fn create_fast_text_frame(rt: *Runtime, state: Value, buffer: Value) Thrown!struct { head: Value, body: Value } {
    const mask_key = try generate_mask(rt, state);
    const body = mutable_bytes(buffer);
    const body_length = body.len;
    for (0..body_length) |i| {
        body[i] ^= mask_key[i & 3];
    }
    var payload_length: usize = body_length;
    var offset: usize = 6;
    if (body_length > websocket.max_unsigned_16_bit) {
        offset += 8;
        payload_length = 127;
    } else if (body_length > 125) {
        offset += 2;
        payload_length = 126;
    }
    const head = try u.call(rt, try fb.held(rt, state, "Buffer"), "allocUnsafeSlow", &.{u.number(@floatFromInt(offset))});
    const bytes = mutable_bytes(head);
    bytes[0] = 0x80 | opcodes.text;
    bytes[1] = @as(u8, @intCast(payload_length)) | 0x80;
    bytes[offset - 4] = mask_key[0];
    bytes[offset - 3] = mask_key[1];
    bytes[offset - 2] = mask_key[2];
    bytes[offset - 1] = mask_key[3];
    if (payload_length == 126) {
        std.mem.writeInt(u16, bytes[2..4], @intCast(body_length), .big);
    } else if (payload_length == 127) {
        bytes[2] = 0;
        bytes[3] = 0;
        std.mem.writeInt(u48, bytes[4..10], @intCast(body_length), .big);
    }
    return .{ .head = head, .body = buffer };
}

//
// new SendQueue(socket): its #queue, #running and #socket.
//
pub fn make_send_queue(rt: *Runtime, state: Value, socket: Value) Thrown!Value {
    const queue = u.plain(rt);
    try u.put(rt, queue, "queue", try u.construct(rt, try fb.held(rt, state, "FixedQueue"), &.{}));
    try u.put(rt, queue, "running", false_value);
    try u.put(rt, queue, "socket", socket);
    return queue;
}

//
// SendQueue's add(item, cb, hint): a text, typed array or ArrayBuffer is written at once when
// nothing runs, else queued; a Blob is read and queued, and the queue run.
//
pub fn send_queue_add(rt: *Runtime, state: Value, queue: Value, item: Value, callback: Value, hint: f64) Thrown!void {
    const socket = try u.get(rt, queue, "socket");
    const fixed = try u.get(rt, queue, "queue");
    if (hint != send_hints.blob) {
        if (!u.truthy(try u.get(rt, queue, "running"))) {
            if (hint == send_hints.text) {
                const frame = try create_fast_text_frame(rt, state, item);
                _ = try u.call(rt, socket, "cork", &.{});
                _ = try u.call(rt, socket, "write", &.{frame.head});
                _ = try u.call(rt, socket, "write", &.{ frame.body, callback });
                _ = try u.call(rt, socket, "uncork", &.{});
            } else {
                _ = try u.call(rt, socket, "write", &.{ try send_create_frame(rt, state, item, hint), callback });
            }
        } else {
            const node = u.plain(rt);
            try u.put(rt, node, "promise", null_value);
            try u.put(rt, node, "callback", callback);
            try u.put(rt, node, "frame", try send_create_frame(rt, state, item, hint));
            _ = try u.call(rt, fixed, "push", &.{node});
        }
        return;
    }
    const node = u.plain(rt);
    const context = u.plain(rt);
    try u.put(rt, context, "node", node);
    try u.put(rt, context, "hint", u.number(hint));
    const read = try u.call(rt, item, "arrayBuffer", &.{});
    try u.put(rt, node, "promise", try u.call(rt, read, "then", &.{fb.closure(rt, blob_read, "", 1, state, context)}));
    try u.put(rt, node, "callback", callback);
    try u.put(rt, node, "frame", null_value);
    _ = try u.call(rt, fixed, "push", &.{node});
    if (!u.truthy(try u.get(rt, queue, "running"))) {
        try send_queue_run(rt, state, queue);
    }
}

//
// (ab) => { node.promise = null; node.frame = createFrame(ab, hint) }.
//
fn blob_read(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = fb.context_of(call_info);
    const node = try u.get(rt, context, "node");
    try u.put(rt, node, "promise", null_value);
    try u.put(rt, node, "frame", try send_create_frame(rt, state, argument(call_info, 0), u.num(try u.get(rt, context, "hint"))));
    return undefined_value;
}

//
// async #run(): writes each queued frame in order, awaiting a node's pending promise first.
// It is an async function in undici, so its promise rejects when an await does, and nothing
// handles that rejection there either.
//
fn send_queue_run(rt: *Runtime, state: Value, queue: Value) Thrown!void {
    const frame = try u.make_frame(rt);
    try u.put(rt, frame, "queue", queue);
    try u.put(rt, queue, "running", true_value);
    try send_queue_loop(rt, state, frame);
}

//
// The loop of #run, from the top of `while (!queue.isEmpty())`.
//
fn send_queue_loop(rt: *Runtime, state: Value, frame: Value) Thrown!void {
    const queue = try u.get(rt, frame, "queue");
    const fixed = try u.get(rt, queue, "queue");
    while (!u.truthy(try u.call(rt, fixed, "isEmpty", &.{}))) {
        const node = try u.call(rt, fixed, "shift", &.{});
        const pending = try u.get(rt, node, "promise");
        if (pending != null_value) {
            try u.put(rt, frame, "node", node);
            try u.await_value(rt, state, pending, send_queue_resumed, send_queue_rejected, frame);
            return;
        }
        try send_queue_write(rt, queue, node);
    }
    try u.put(rt, queue, "running", false_value);
    try u.async_return(rt, frame, undefined_value);
}

//
// this.#socket.write(node.frame, node.callback), then node.callback = node.frame = null.
//
fn send_queue_write(rt: *Runtime, queue: Value, node: Value) Thrown!void {
    _ = try u.call(rt, try u.get(rt, queue, "socket"), "write", &.{ try u.get(rt, node, "frame"), try u.get(rt, node, "callback") });
    try u.put(rt, node, "callback", null_value);
    try u.put(rt, node, "frame", null_value);
}

//
// The await of a node's promise came back: write the node and go on with the loop.
//
fn send_queue_resumed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const frame = fb.context_of(call_info);
    const queue = try u.get(rt, frame, "queue");
    try send_queue_write(rt, queue, try u.get(rt, frame, "node"));
    try send_queue_loop(rt, state, frame);
    return undefined_value;
}

//
// The await threw: #run's promise rejects with it, and #running stays true, as in undici.
//
fn send_queue_rejected(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const frame = fb.context_of(call_info);
    promise.reject_promise(rt, try u.get(rt, frame, "promise"), argument(call_info, 0));
    return undefined_value;
}

//
// sender.js's createFrame(data, hint): the frame of toBuffer(data, hint), text or binary.
//
fn send_create_frame(rt: *Runtime, state: Value, data: Value, hint: f64) Thrown!Value {
    const opcode = if (hint == send_hints.text) opcodes.text else opcodes.binary;
    return create_frame(rt, state, try to_buffer(rt, data, hint), opcode);
}

//
// sender.js's toBuffer(data, hint): a Uint8Array over the view's bytes, or over the
// ArrayBuffer.
//
fn to_buffer(rt: *Runtime, data: Value, hint: f64) Thrown!Value {
    if (hint == send_hints.text or hint == send_hints.typed_array) {
        return u.construct_global(rt, "Uint8Array", &.{ try u.get(rt, data, "buffer"), try u.get(rt, data, "byteOffset"), try u.get(rt, data, "byteLength") });
    }
    if (hint == send_hints.array_buffer or hint == send_hints.blob) {
        return u.construct_global(rt, "Uint8Array", &.{data});
    }
    return undefined_value;
}

//
// The private record of a ByteParser.
//
fn parser_record(rt: *Runtime, state: Value, parser: Value) Thrown!Value {
    return node_shared.call_weak_map(rt, try fb.held(rt, state, "byteParsers"), "get", &.{parser});
}

//
// new ByteParser(handler, extensions, options): Writable's constructor, the fields, the
// limits from options or their defaults, and a PerMessageDeflate for the extension.
//
fn construct_byte_parser(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    try node_shared.require_new(rt, call_info, "ByteParser");
    const self = try u.super_construct(rt, try fb.held(rt, state, "Writable"), &.{}, call_info.new_target);
    const handler = argument(call_info, 0);
    const extensions_argument = argument(call_info, 1);
    var options = argument(call_info, 2);
    if (options == undefined_value) options = u.plain(rt);
    const record = u.plain(rt);
    try u.put(rt, record, "buffers", u.array(rt));
    try u.put(rt, record, "fragmentsBytes", u.number(0));
    try u.put(rt, record, "byteOffset", u.number(0));
    try u.put(rt, record, "loop", false_value);
    try u.put(rt, record, "state", u.number(parser_states.info));
    try u.put(rt, record, "info", u.plain(rt));
    try u.put(rt, record, "fragments", u.array(rt));
    try u.put(rt, record, "handler", handler);
    const extensions = if (u.nullish(extensions_argument)) try u.construct_global(rt, "Map", &.{}) else extensions_argument;
    try u.put(rt, record, "extensions", extensions);
    const max_fragments = try u.get(rt, options, "maxFragments");
    try u.put(rt, record, "maxFragments", if (u.nullish(max_fragments)) u.number(default_max_fragments) else max_fragments);
    const max_payload_size = try u.get(rt, options, "maxPayloadSize");
    try u.put(rt, record, "maxPayloadSize", if (u.nullish(max_payload_size)) u.number(default_max_payload_size) else max_payload_size);
    if (u.truthy(try u.call(rt, extensions, "has", &.{u.text(rt, "permessage-deflate")}))) {
        const deflate = try make_per_message_deflate(rt, extensions_argument, try u.get(rt, record, "maxPayloadSize"));
        _ = try u.call(rt, extensions, "set", &.{ u.text(rt, "permessage-deflate"), deflate });
    }
    _ = try node_shared.call_weak_map(rt, try fb.held(rt, state, "byteParsers"), "set", &.{ self, record });
    return self;
}

//
// _write(chunk, _, callback): buffers the chunk and runs the parser.
//
fn byte_parser_write(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try parser_record(rt, state, call_info.this);
    const chunk = argument(call_info, 0);
    try u.push(rt, try u.get(rt, record, "buffers"), chunk);
    try add_number(rt, record, "byteOffset", u.num(try u.get(rt, chunk, "length")));
    try u.put(rt, record, "loop", true_value);
    _ = try u.call(rt, call_info.this, "run", &.{argument(call_info, 2)});
    return undefined_value;
}

fn add_number(rt: *Runtime, target: Value, name: []const u8, amount: f64) Thrown!void {
    try u.put(rt, target, name, u.number(u.num(try u.get(rt, target, name)) + amount));
}

//
// #validatePayloadLength(): fails the connection with 1009 when a data frame would pass
// maxPayloadSize.
//
fn validate_payload_length(rt: *Runtime, state: Value, record: Value) Thrown!bool {
    const max = u.num(try u.get(rt, record, "maxPayloadSize"));
    const info = try u.get(rt, record, "info");
    const opcode: u8 = @intFromFloat(u.num(try u.get(rt, info, "opcode")));
    if (max > 0 and !websocket.is_control_frame(opcode) and
        u.num(try u.get(rt, info, "payloadLength")) + u.num(try u.get(rt, record, "fragmentsBytes")) > max)
    {
        try fail(rt, state, record, 1009, "Payload size exceeds maximum allowed size");
        return false;
    }
    return true;
}

//
// failWebsocketConnection(this.#handler, code, reason).
//
fn fail(rt: *Runtime, state: Value, record: Value, code: f64, reason: []const u8) Thrown!void {
    try connection.fail_websocket_connection(rt, state, try u.get(rt, record, "handler"), u.number(code), u.text(rt, reason), undefined_value);
}

//
// return callback(): calls the write callback.
//
fn call_back(rt: *Runtime, callback: Value) Thrown!Value {
    return u.invoke(rt, callback, undefined_value, &.{});
}

//
// run(callback): the frame parser's loop over undici's states, as receiver.js runs it.
//
fn byte_parser_run(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const self = call_info.this;
    const callback = argument(call_info, 0);
    const record = try parser_record(rt, state, self);
    const info = try u.get(rt, record, "info");
    const extensions = try u.get(rt, record, "extensions");
    const handler = try u.get(rt, record, "handler");
    while (u.truthy(try u.get(rt, record, "loop"))) {
        const parser_state = u.num(try u.get(rt, record, "state"));
        const byte_offset = u.num(try u.get(rt, record, "byteOffset"));
        if (parser_state == parser_states.info) {
            if (byte_offset < 2) return call_back(rt, callback);
            const buffer = try consume(rt, state, record, 2);
            const bytes = node_fetch_formdata_parser.bytes_of(buffer);
            const fin = (bytes[0] & 0x80) != 0;
            const opcode: u8 = bytes[0] & 0x0F;
            const masked = (bytes[1] & 0x80) == 0x80;
            const fragmented = !fin and opcode != opcodes.continuation;
            const payload_length: u8 = bytes[1] & 0x7F;
            const rsv1 = bytes[0] & 0x40;
            const rsv2 = bytes[0] & 0x20;
            const rsv3 = bytes[0] & 0x10;
            const fragments_length = try u.length_of(rt, try u.get(rt, record, "fragments"));
            if (!websocket.is_valid_opcode(opcode)) {
                try fail(rt, state, record, 1002, "Invalid opcode received");
                return call_back(rt, callback);
            }
            if (masked) {
                try fail(rt, state, record, 1002, "Frame cannot be masked");
                return call_back(rt, callback);
            }
            if (rsv1 != 0 and !u.truthy(try u.call(rt, extensions, "has", &.{u.text(rt, "permessage-deflate")}))) {
                try fail(rt, state, record, 1002, "Expected RSV1 to be clear.");
                return undefined_value;
            }
            if (rsv2 != 0 or rsv3 != 0) {
                try fail(rt, state, record, 1002, "RSV1, RSV2, RSV3 must be clear");
                return undefined_value;
            }
            if (fragmented and !websocket.is_text_binary_frame(opcode)) {
                try fail(rt, state, record, 1002, "Invalid frame type was fragmented.");
                return undefined_value;
            }
            if (websocket.is_text_binary_frame(opcode) and fragments_length > 0) {
                try fail(rt, state, record, 1002, "Expected continuation frame");
                return undefined_value;
            }
            if (u.truthy(try u.get(rt, info, "fragmented")) and fragmented) {
                try fail(rt, state, record, 1002, "Fragmented frame exceeded 125 bytes.");
                return undefined_value;
            }
            if ((payload_length > 125 or fragmented) and websocket.is_control_frame(opcode)) {
                try fail(rt, state, record, 1002, "Control frame either too large or fragmented");
                return undefined_value;
            }
            if (websocket.is_continuation_frame(opcode) and fragments_length == 0 and !u.truthy(try u.get(rt, info, "compressed"))) {
                try fail(rt, state, record, 1002, "Unexpected continuation frame");
                return undefined_value;
            }
            if (payload_length <= 125) {
                try u.put(rt, info, "payloadLength", u.number(@floatFromInt(payload_length)));
                try u.put(rt, record, "state", u.number(parser_states.read_data));
                if (!try validate_payload_length(rt, state, record)) return undefined_value;
            } else if (payload_length == 126) {
                try u.put(rt, record, "state", u.number(parser_states.payloadlength_16));
            } else if (payload_length == 127) {
                try u.put(rt, record, "state", u.number(parser_states.payloadlength_64));
            }
            if (websocket.is_text_binary_frame(opcode)) {
                try u.put(rt, info, "binaryType", u.number(@floatFromInt(opcode)));
                try u.put(rt, info, "compressed", u.boolean(rsv1 != 0));
            }
            try u.put(rt, info, "opcode", u.number(@floatFromInt(opcode)));
            try u.put(rt, info, "masked", u.boolean(masked));
            try u.put(rt, info, "fin", u.boolean(fin));
            try u.put(rt, info, "fragmented", u.boolean(fragmented));
        } else if (parser_state == parser_states.payloadlength_16) {
            if (byte_offset < 2) return call_back(rt, callback);
            const buffer = try consume(rt, state, record, 2);
            const bytes = node_fetch_formdata_parser.bytes_of(buffer);
            try u.put(rt, info, "payloadLength", u.number(@floatFromInt(std.mem.readInt(u16, bytes[0..2], .big))));
            try u.put(rt, record, "state", u.number(parser_states.read_data));
            if (!try validate_payload_length(rt, state, record)) return undefined_value;
        } else if (parser_state == parser_states.payloadlength_64) {
            if (byte_offset < 8) return call_back(rt, callback);
            const buffer = try consume(rt, state, record, 8);
            const bytes = node_fetch_formdata_parser.bytes_of(buffer);
            const upper = std.mem.readInt(u32, bytes[0..4], .big);
            const lower = std.mem.readInt(u32, bytes[4..8], .big);
            if (upper != 0 or lower > std.math.maxInt(i32)) {
                try fail(rt, state, record, 1009, "Received payload length > 2^31 bytes.");
                return undefined_value;
            }
            try u.put(rt, info, "payloadLength", u.number(@floatFromInt(lower)));
            try u.put(rt, record, "state", u.number(parser_states.read_data));
            if (!try validate_payload_length(rt, state, record)) return undefined_value;
        } else if (parser_state == parser_states.read_data) {
            const payload_length = u.num(try u.get(rt, info, "payloadLength"));
            if (byte_offset < payload_length) return call_back(rt, callback);
            const body = try consume(rt, state, record, payload_length);
            const opcode: u8 = @intFromFloat(u.num(try u.get(rt, info, "opcode")));
            if (websocket.is_control_frame(opcode)) {
                const keep_going = u.truthy(try u.call(rt, self, "parseControlFrame", &.{body}));
                try u.put(rt, record, "loop", u.boolean(keep_going));
                try u.put(rt, record, "state", u.number(parser_states.info));
                const socket = try u.get(rt, handler, "socket");
                if (keep_going and u.truthy(try u.get(rt, socket, "writableNeedDrain"))) {
                    try u.put(rt, record, "loop", false_value);
                    const context = u.plain(rt);
                    try u.put(rt, context, "parser", self);
                    try u.put(rt, context, "callback", callback);
                    _ = try u.call(rt, socket, "once", &.{ u.text(rt, "drain"), fb.closure(rt, drained, "", 0, state, context) });
                    return undefined_value;
                }
            } else {
                if (!u.truthy(try u.get(rt, info, "compressed"))) {
                    if (!u.truthy(try u.call(rt, self, "writeFragments", &.{body}))) return undefined_value;
                    if (!u.truthy(try u.get(rt, info, "fragmented")) and u.truthy(try u.get(rt, info, "fin"))) {
                        const message = try u.call(rt, self, "consumeFragments", &.{});
                        _ = try u.call(rt, handler, "onMessage", &.{ try u.get(rt, info, "binaryType"), message });
                    }
                    try u.put(rt, record, "state", u.number(parser_states.info));
                } else {
                    const context = u.plain(rt);
                    try u.put(rt, context, "parser", self);
                    try u.put(rt, context, "callback", callback);
                    const deflate = try u.call(rt, extensions, "get", &.{u.text(rt, "permessage-deflate")});
                    try decompress(rt, state, deflate, body, u.truthy(try u.get(rt, info, "fin")), fb.closure(rt, decompressed, "", 2, state, context));
                    try u.put(rt, record, "loop", false_value);
                    break;
                }
            }
        }
    }
    return undefined_value;
}

//
// socket.once('drain', () => { if (this.destroyed) return; this.#loop = true;
// this.run(callback) }).
//
fn drained(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = fb.context_of(call_info);
    const parser = try u.get(rt, context, "parser");
    if (u.truthy(try u.get(rt, parser, "destroyed"))) return undefined_value;
    try u.put(rt, try parser_record(rt, state, parser), "loop", true_value);
    _ = try u.call(rt, parser, "run", &.{try u.get(rt, context, "callback")});
    return undefined_value;
}

//
// The decompress callback (error, data): fails the connection on an error, else keeps the
// fragment, checks the total size, and gives the message once the frame is the last.
//
fn decompressed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = fb.context_of(call_info);
    const parser = try u.get(rt, context, "parser");
    const callback = try u.get(rt, context, "callback");
    const record = try parser_record(rt, state, parser);
    const info = try u.get(rt, record, "info");
    const failure = argument(call_info, 0);
    if (u.truthy(failure)) {
        const size_error = try fb.held(rt, state, "MessageSizeExceededError");
        const is_size = try @import("../operators.zig").instance_of(rt, failure, size_error);
        try connection.fail_websocket_connection(rt, state, try u.get(rt, record, "handler"), u.number(if (is_size) 1009 else 1007), try u.get(rt, failure, "message"), undefined_value);
        return undefined_value;
    }
    if (!u.truthy(try u.call(rt, parser, "writeFragments", &.{argument(call_info, 1)}))) return undefined_value;
    const max = u.num(try u.get(rt, record, "maxPayloadSize"));
    if (max > 0 and u.num(try u.get(rt, record, "fragmentsBytes")) > max) {
        const size_error = try fb.held(rt, state, "MessageSizeExceededError");
        const made = try u.construct(rt, size_error, &.{});
        try connection.fail_websocket_connection(rt, state, try u.get(rt, record, "handler"), u.number(1009), try u.get(rt, made, "message"), undefined_value);
        return undefined_value;
    }
    if (!u.truthy(try u.get(rt, info, "fin"))) {
        try u.put(rt, record, "state", u.number(parser_states.info));
        try u.put(rt, record, "loop", true_value);
        _ = try u.call(rt, parser, "run", &.{callback});
        return undefined_value;
    }
    const message = try u.call(rt, parser, "consumeFragments", &.{});
    _ = try u.call(rt, try u.get(rt, record, "handler"), "onMessage", &.{ try u.get(rt, info, "binaryType"), message });
    try u.put(rt, record, "loop", true_value);
    try u.put(rt, record, "state", u.number(parser_states.info));
    _ = try u.call(rt, parser, "run", &.{callback});
    return undefined_value;
}

//
// consume(n) as a method.
//
fn byte_parser_consume(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    return consume(rt, state, try parser_record(rt, state, call_info.this), u.num(argument(call_info, 0)));
}

//
// consume(n): n bytes from the buffered Buffers, a subarray of the first when it holds them
// all, else a new Buffer of the pieces.
//
fn consume(rt: *Runtime, state: Value, record: Value, n: f64) Thrown!Value {
    const byte_offset = u.num(try u.get(rt, record, "byteOffset"));
    if (n > byte_offset) {
        const error_class = runtime_state.intrinsic(rt, .error_constructor);
        return u.throw_value(rt, try @import("../function.zig").construct(rt, error_class, &.{u.text(rt, "Called consume() before buffers satiated.")}, error_class));
    } else if (n == 0) {
        return empty_buffer(rt, state);
    }
    try u.put(rt, record, "byteOffset", u.number(byte_offset - n));
    const buffers = try u.get(rt, record, "buffers");
    const first = try u.at(rt, buffers, 0);
    const first_length = u.num(try u.get(rt, first, "length"));
    if (first_length > n) {
        _ = try u.invoke(rt, try u.get(rt, try u.global(rt, "Reflect"), "set"), undefined_value, &.{ buffers, u.number(0), try u.call(rt, first, "subarray", &.{ u.number(n), u.number(first_length) }) });
        return u.call(rt, first, "subarray", &.{ u.number(0), u.number(n) });
    } else if (first_length == n) {
        return u.call(rt, buffers, "shift", &.{});
    }
    var offset: f64 = 0;
    const buffer = try u.call(rt, try fb.held(rt, state, "Buffer"), "allocUnsafeSlow", &.{u.number(n)});
    while (offset != n) {
        const next = try u.at(rt, buffers, 0);
        const length = u.num(try u.get(rt, next, "length"));
        if (length + offset == n) {
            _ = try u.call(rt, buffer, "set", &.{ try u.call(rt, buffers, "shift", &.{}), u.number(offset) });
            break;
        } else if (length + offset > n) {
            _ = try u.call(rt, buffer, "set", &.{ try u.call(rt, next, "subarray", &.{ u.number(0), u.number(n - offset) }), u.number(offset) });
            _ = try u.invoke(rt, try u.get(rt, try u.global(rt, "Reflect"), "set"), undefined_value, &.{ buffers, u.number(0), try u.call(rt, next, "subarray", &.{u.number(n - offset)}) });
            break;
        } else {
            _ = try u.call(rt, buffer, "set", &.{ try u.call(rt, buffers, "shift", &.{}), u.number(offset) });
            offset += length;
        }
    }
    return buffer;
}

//
// writeFragments(fragment): fails with 1008 past maxFragments, else keeps the fragment.
//
fn byte_parser_write_fragments(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try parser_record(rt, state, call_info.this);
    const fragment = argument(call_info, 0);
    const max = u.num(try u.get(rt, record, "maxFragments"));
    const fragments = try u.get(rt, record, "fragments");
    if (max > 0 and @as(f64, @floatFromInt(try u.length_of(rt, fragments))) == max) {
        try fail(rt, state, record, 1008, "Too many message fragments");
        return false_value;
    }
    try add_number(rt, record, "fragmentsBytes", u.num(try u.get(rt, fragment, "length")));
    try u.push(rt, fragments, fragment);
    return true_value;
}

//
// consumeFragments(): the one fragment, or all of them joined in a new Buffer.
//
fn byte_parser_consume_fragments(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try parser_record(rt, state, call_info.this);
    const fragments = try u.get(rt, record, "fragments");
    try u.put(rt, try u.get(rt, record, "info"), "compressed", false_value);
    const count = try u.length_of(rt, fragments);
    if (count == 1) {
        try u.put(rt, record, "fragmentsBytes", u.number(0));
        return u.call(rt, fragments, "shift", &.{});
    }
    var offset: f64 = 0;
    const output = try u.call(rt, try fb.held(rt, state, "Buffer"), "allocUnsafeSlow", &.{try u.get(rt, record, "fragmentsBytes")});
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const buffer = try u.at(rt, fragments, index);
        _ = try u.call(rt, output, "set", &.{ buffer, u.number(offset) });
        offset += u.num(try u.get(rt, buffer, "length"));
    }
    try u.put(rt, record, "fragments", u.array(rt));
    try u.put(rt, record, "fragmentsBytes", u.number(0));
    return output;
}

//
// parseCloseBody(data): the code and the reason, without a BOM, or { code, reason, error }
// for a code that is not valid or a reason that is not UTF-8.
//
fn byte_parser_parse_close_body(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const data = argument(call_info, 0);
    const bytes = node_fetch_formdata_parser.bytes_of(data);
    std.debug.assert(bytes.len != 1);
    var code = undefined_value;
    if (bytes.len >= 2) {
        code = u.number(@floatFromInt(std.mem.readInt(u16, bytes[0..2], .big)));
    }
    const result = u.plain(rt);
    if (code != undefined_value and !websocket.is_valid_status_code(u.num(code))) {
        try u.put(rt, result, "code", u.number(1002));
        try u.put(rt, result, "reason", u.text(rt, "Invalid status code"));
        try u.put(rt, result, "error", true_value);
        return result;
    }
    var reason = try u.call(rt, data, "subarray", &.{u.number(2)});
    const reason_bytes = node_fetch_formdata_parser.bytes_of(reason);
    if (reason_bytes.len >= 3 and reason_bytes[0] == 0xEF and reason_bytes[1] == 0xBB and reason_bytes[2] == 0xBF) {
        reason = try u.call(rt, reason, "subarray", &.{u.number(3)});
    }
    const decoded = websocket.utf8_decode(rt, state, reason) catch {
        _ = u.take_exception(rt);
        try u.put(rt, result, "code", u.number(1007));
        try u.put(rt, result, "reason", u.text(rt, "Invalid UTF-8"));
        try u.put(rt, result, "error", true_value);
        return result;
    };
    try u.put(rt, result, "code", code);
    try u.put(rt, result, "reason", decoded);
    try u.put(rt, result, "error", false_value);
    return result;
}

//
// parseControlFrame(body): a close frame answered and the closing handshake started, a ping
// answered with a pong, or a pong passed on. Returns whether to go on parsing.
//
fn byte_parser_parse_control_frame(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try parser_record(rt, state, call_info.this);
    const info = try u.get(rt, record, "info");
    const handler = try u.get(rt, record, "handler");
    const body = argument(call_info, 0);
    const opcode: u8 = @intFromFloat(u.num(try u.get(rt, info, "opcode")));
    const payload_length = u.num(try u.get(rt, info, "payloadLength"));
    const close_state = try u.get(rt, handler, "closeState");
    const sent = u.number(websocket.sent_close_frame_state.sent);
    const received = u.number(websocket.sent_close_frame_state.received);
    if (opcode == opcodes.close) {
        if (payload_length == 1) {
            try fail(rt, state, record, 1002, "Received close frame with a 1-byte body.");
            return false_value;
        }
        const close_info = try u.call(rt, call_info.this, "parseCloseBody", &.{body});
        try u.put(rt, info, "closeInfo", close_info);
        if (u.truthy(try u.get(rt, close_info, "error"))) {
            try connection.fail_websocket_connection(rt, state, handler, try u.get(rt, close_info, "code"), try u.get(rt, close_info, "reason"), undefined_value);
            return false_value;
        }
        if (!u.truthy(try u.call(rt, close_state, "has", &.{sent})) and !u.truthy(try u.call(rt, close_state, "has", &.{received}))) {
            var reply_body = try empty_buffer(rt, state);
            const code = try u.get(rt, close_info, "code");
            if (u.truthy(code)) {
                reply_body = try u.call(rt, try fb.held(rt, state, "Buffer"), "allocUnsafe", &.{u.number(2)});
                _ = try u.call(rt, reply_body, "writeUInt16BE", &.{ code, u.number(0) });
            }
            _ = try u.call(rt, try u.get(rt, handler, "socket"), "write", &.{try create_frame(rt, state, reply_body, opcodes.close)});
            _ = try u.call(rt, close_state, "add", &.{sent});
        }
        try u.put(rt, handler, "readyState", u.number(websocket.states.closing));
        _ = try u.call(rt, close_state, "add", &.{received});
        return false_value;
    } else if (opcode == opcodes.ping) {
        if (!u.truthy(try u.call(rt, close_state, "has", &.{received}))) {
            _ = try u.call(rt, try u.get(rt, handler, "socket"), "write", &.{try create_frame(rt, state, body, opcodes.pong)});
            _ = try u.call(rt, handler, "onPing", &.{body});
        }
    } else if (opcode == opcodes.pong) {
        _ = try u.call(rt, handler, "onPong", &.{body});
    }
    return true_value;
}

//
// get closingInfo(): the close frame's info.
//
fn byte_parser_closing_info(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const record = try parser_record(rt, state, call_info.this);
    return u.get(rt, try u.get(rt, record, "info"), "closeInfo");
}

//
// new PerMessageDeflate(extensions, options): server_no_context_takeover,
// server_max_window_bits and the payload limit.
//
fn make_per_message_deflate(rt: *Runtime, extensions: Value, max_payload_size: Value) Thrown!Value {
    const deflate = u.plain(rt);
    const options = u.plain(rt);
    try u.put(rt, options, "serverNoContextTakeover", try u.call(rt, extensions, "has", &.{u.text(rt, "server_no_context_takeover")}));
    try u.put(rt, options, "serverMaxWindowBits", try u.call(rt, extensions, "get", &.{u.text(rt, "server_max_window_bits")}));
    try u.put(rt, deflate, "options", options);
    try u.put(rt, deflate, "inflate", undefined_value);
    try u.put(rt, deflate, "maxPayloadSize", max_payload_size);
    return deflate;
}

//
// PerMessageDeflate's decompress(chunk, fin, callback): makes the raw inflater on first use,
// writes the chunk and the tail for the last frame, and flushes, giving the callback all the
// output since the last flush.
//
fn decompress(rt: *Runtime, state: Value, deflate: Value, chunk: Value, fin: bool, callback: Value) Thrown!void {
    var inflate = try u.get(rt, deflate, "inflate");
    if (!u.truthy(inflate)) {
        const zlib = try fb.held(rt, state, "zlib");
        var window_bits = try u.get(rt, zlib, "Z_DEFAULT_WINDOWBITS");
        const options = try u.get(rt, deflate, "options");
        const server_bits = try u.get(rt, options, "serverMaxWindowBits");
        if (u.truthy(server_bits)) {
            if (!websocket.is_valid_client_window_bits(rt, server_bits)) {
                const error_class = runtime_state.intrinsic(rt, .error_constructor);
                const made = try @import("../function.zig").construct(rt, error_class, &.{u.text(rt, "Invalid server_max_window_bits")}, error_class);
                _ = try u.invoke(rt, callback, undefined_value, &.{made});
                return;
            }
            window_bits = try u.call(rt, try u.global(rt, "Number"), "parseInt", &.{server_bits});
        }
        const inflate_options = u.plain(rt);
        try u.put(rt, inflate_options, "windowBits", window_bits);
        inflate = u.call(rt, zlib, "createInflateRaw", &.{inflate_options}) catch {
            _ = try u.invoke(rt, callback, undefined_value, &.{u.take_exception(rt)});
            return;
        };
        try u.put(rt, deflate, "inflate", inflate);
        try u.put(rt, deflate, "buffered", u.array(rt));
        try u.put(rt, deflate, "length", u.number(0));
        const context = u.plain(rt);
        try u.put(rt, context, "deflate", deflate);
        try u.put(rt, context, "callback", callback);
        try u.put(rt, deflate, "context", context);
        _ = try u.call(rt, inflate, "on", &.{ u.text(rt, "data"), fb.closure(rt, inflate_data, "", 1, state, context) });
        _ = try u.call(rt, inflate, "on", &.{ u.text(rt, "error"), fb.closure(rt, inflate_error, "", 1, state, context) });
    }
    // The listeners undici adds once close over the first call's callback, and so do these,
    // through the context the first call made.
    _ = try u.call(rt, inflate, "write", &.{chunk});
    if (fin) {
        _ = try u.call(rt, inflate, "write", &.{try fb.held(rt, state, "websocketTail")});
    }
    const flush_context = u.plain(rt);
    try u.put(rt, flush_context, "deflate", deflate);
    try u.put(rt, flush_context, "callback", callback);
    _ = try u.call(rt, inflate, "flush", &.{fb.closure(rt, inflate_flushed, "", 0, state, flush_context)});
}

//
// inflate.on('data'): counts and keeps the output, or fails with MessageSizeExceededError
// past the limit and stops the inflater.
//
fn inflate_data(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = fb.context_of(call_info);
    const deflate = try u.get(rt, context, "deflate");
    const inflate = try u.get(rt, deflate, "inflate");
    const data = argument(call_info, 0);
    try add_number(rt, deflate, "length", u.num(try u.get(rt, data, "length")));
    const max = u.num(try u.get(rt, deflate, "maxPayloadSize"));
    if (max > 0 and u.num(try u.get(rt, deflate, "length")) > max) {
        const made = try u.construct(rt, try fb.held(rt, state, "MessageSizeExceededError"), &.{});
        _ = try u.invoke(rt, try u.get(rt, context, "callback"), undefined_value, &.{made});
        _ = try u.call(rt, inflate, "removeAllListeners", &.{});
        _ = try u.call(rt, inflate, "destroy", &.{});
        try u.put(rt, deflate, "inflate", null_value);
        return undefined_value;
    }
    try u.push(rt, try u.get(rt, deflate, "buffered"), data);
    return undefined_value;
}

//
// inflate.on('error'): drops the inflater and gives the callback the error.
//
fn inflate_error(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const context = fb.context_of(call_info);
    try u.put(rt, try u.get(rt, context, "deflate"), "inflate", null_value);
    _ = try u.invoke(rt, try u.get(rt, context, "callback"), undefined_value, &.{argument(call_info, 0)});
    return undefined_value;
}

//
// inflate.flush's callback: the output since the last flush, joined, to the callback.
//
fn inflate_flushed(rt: *Runtime, call_info: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call_info);
    const context = fb.context_of(call_info);
    const deflate = try u.get(rt, context, "deflate");
    const inflate = try u.get(rt, deflate, "inflate");
    if (!u.truthy(inflate)) return undefined_value;
    const buffered = try u.get(rt, deflate, "buffered");
    const full = try u.call(rt, try fb.held(rt, state, "Buffer"), "concat", &.{ buffered, try u.get(rt, deflate, "length") });
    try u.put(rt, buffered, "length", u.number(0));
    try u.put(rt, deflate, "length", u.number(0));
    _ = try u.invoke(rt, try u.get(rt, context, "callback"), undefined_value, &.{ null_value, full });
    return undefined_value;
}

test {
    _ = @import("node-websocket-receiver.test.zig");
}
