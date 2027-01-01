//
// Tests of the HTTP/2 engine in node-nghttp2.zig: HPACK against RFC 7541 Appendix C,
// and a client session and a server session wired together in memory (each one's
// mem_send output fed to the other's mem_recv), recording what the callbacks see, for
// requests and responses with bodies and trailers, flow control, SETTINGS, PING,
// GOAWAY, RST_STREAM, server push, padding, CONTINUATION and protocol errors.
//

const std = @import("std");
const h2 = @import("node-nghttp2.zig");

const testing = std.testing;
const allocator = testing.allocator;

// ---------------------------------------------------------------------------------
// Helpers.
// ---------------------------------------------------------------------------------

//
// Decodes the hex string `text` (spaces ignored) into bytes the caller frees.
//
fn hex(text: []const u8) ![]u8 {
    var digits: std.ArrayList(u8) = .empty;
    defer digits.deinit(allocator);
    for (text) |char| {
        if (char != ' ' and char != '\n') try digits.append(allocator, char);
    }
    const bytes = try allocator.alloc(u8, digits.items.len / 2);
    _ = try std.fmt.hexToBytes(bytes, digits.items);
    return bytes;
}

//
// Returns the name of a frame type for the logs.
//
fn type_name(frame_type: u8) []const u8 {
    return switch (frame_type) {
        h2.frame_data => "DATA",
        h2.frame_headers => "HEADERS",
        h2.frame_priority => "PRIORITY",
        h2.frame_rst_stream => "RST_STREAM",
        h2.frame_settings => "SETTINGS",
        h2.frame_push_promise => "PUSH_PROMISE",
        h2.frame_ping => "PING",
        h2.frame_goaway => "GOAWAY",
        h2.frame_window_update => "WINDOW_UPDATE",
        h2.frame_continuation => "CONTINUATION",
        h2.frame_altsvc => "ALTSVC",
        h2.frame_origin => "ORIGIN",
        else => "OTHER",
    };
}

//
// The body a DataProvider sends: the bytes, how many went out, trailers to submit at
// the end, and how many reads to defer first.
//
const BodySource = struct {
    data: []const u8,
    offset: usize = 0,
    trailers: ?[]const h2.Nv = null,
    defer_reads: usize = 0,
};

//
// The read callback of BodySource.
//
fn read_body(session: *h2.Session, stream_id: i32, buf: []u8, data_flags: *u32, source: ?*anyopaque, user_data: ?*anyopaque) isize {
    _ = user_data;
    const body: *BodySource = @ptrCast(@alignCast(source.?));
    if (body.defer_reads > 0) {
        body.defer_reads -= 1;
        return h2.err_deferred;
    }
    const length = @min(buf.len, body.data.len - body.offset);
    @memcpy(buf[0..length], body.data[body.offset..][0..length]);
    body.offset += length;
    if (body.offset == body.data.len) {
        data_flags.* |= h2.data_flag_eof;
        if (body.trailers) |trailers| {
            if (session.submit_trailer(stream_id, trailers) == 0) data_flags.* |= h2.data_flag_no_end_stream;
        }
    }
    return @intCast(length);
}

//
// Returns a DataProvider reading from `body`.
//
fn provider(body: *BodySource) h2.DataProvider {
    return .{ .source = body, .read_callback = read_body };
}

//
// One end of a test connection: its session and what its callbacks saw.
//
const Peer = struct {
    session: *h2.Session = undefined,
    log: std.ArrayList(u8) = .empty,
    body: std.ArrayList(u8) = .empty,
    consume_data: bool = false,
    pad: bool = false,
    pause_data: bool = false,
    outgoing: std.ArrayList(u8) = .empty,

    //
    // Frees the session and the logs.
    //
    fn deinit(self: *Peer) void {
        self.session.del();
        self.log.deinit(allocator);
        self.body.deinit(allocator);
        self.outgoing.deinit(allocator);
    }

    //
    // Returns whether the log holds `text`.
    //
    fn saw(self: *const Peer, text: []const u8) bool {
        return std.mem.indexOf(u8, self.log.items, text) != null;
    }

    //
    // Fails the test, printing the log, unless it holds `text`.
    //
    fn expect(self: *const Peer, text: []const u8) !void {
        if (!self.saw(text)) {
            std.debug.print("missing \"{s}\" in log:\n{s}\n", .{ text, self.log.items });
            return error.TestExpectedEqual;
        }
    }

    //
    // Fails the test, printing the log, when it holds `text`.
    //
    fn expect_not(self: *const Peer, text: []const u8) !void {
        if (self.saw(text)) {
            std.debug.print("unexpected \"{s}\" in log:\n{s}\n", .{ text, self.log.items });
            return error.TestUnexpectedResult;
        }
    }
};

//
// Returns the Peer a callback's user data points to.
//
fn peer_of(user_data: ?*anyopaque) *Peer {
    return @ptrCast(@alignCast(user_data.?));
}

//
// Appends a formatted line to a peer's log.
//
fn log_line(user_data: ?*anyopaque, comptime format: []const u8, args: anytype) void {
    const peer = peer_of(user_data);
    peer.log.print(allocator, format ++ "\n", args) catch unreachable;
}

//
// Logs the start of a header block and its category.
//
fn on_begin_headers(session: *h2.Session, frame: *const h2.Frame, user_data: ?*anyopaque) i32 {
    _ = session;
    const cat = if (frame.hd.type == h2.frame_headers) @tagName(frame.payload.headers.cat) else "push_promise";
    log_line(user_data, "begin_headers {d} {s}", .{ frame.hd.stream_id, cat });
    return 0;
}

//
// Logs a received header field, or a long value's length.
//
fn on_header(session: *h2.Session, frame: *const h2.Frame, name: []const u8, value: []const u8, flags: u8, user_data: ?*anyopaque) i32 {
    _ = session;
    if (value.len > 64) {
        log_line(user_data, "header {d} {s}: len={d} flags={d}", .{ frame.hd.stream_id, name, value.len, flags });
    } else {
        log_line(user_data, "header {d} {s}: {s} flags={d}", .{ frame.hd.stream_id, name, value, flags });
    }
    return 0;
}

//
// Logs a header field HTTP messaging rejected.
//
fn on_invalid_header(session: *h2.Session, frame: *const h2.Frame, name: []const u8, value: []const u8, flags: u8, user_data: ?*anyopaque) i32 {
    _ = session;
    _ = flags;
    log_line(user_data, "invalid_header {d} {s}: {s}", .{ frame.hd.stream_id, name, value });
    return 0;
}

//
// Logs a received frame with the fields of its payload that tests check.
//
fn on_frame_recv(session: *h2.Session, frame: *const h2.Frame, user_data: ?*anyopaque) i32 {
    _ = session;
    const peer = peer_of(user_data);
    peer.log.print(allocator, "recv {s} {d} flags={d}", .{ type_name(frame.hd.type), frame.hd.stream_id, frame.hd.flags }) catch unreachable;
    switch (frame.payload) {
        .headers => |headers| peer.log.print(allocator, " cat={s}", .{@tagName(headers.cat)}) catch unreachable,
        .rst_stream => |rst| peer.log.print(allocator, " error={d}", .{rst.error_code}) catch unreachable,
        .settings => |settings| {
            peer.log.print(allocator, " n={d}", .{settings.iv.len}) catch unreachable;
            for (settings.iv) |entry| peer.log.print(allocator, " {d}={d}", .{ entry.settings_id, entry.value }) catch unreachable;
        },
        .push_promise => |push| peer.log.print(allocator, " promised={d}", .{push.promised_stream_id}) catch unreachable,
        .ping => |ping| peer.log.print(allocator, " opaque={s}", .{ping.opaque_data}) catch unreachable,
        .goaway => |goaway| peer.log.print(allocator, " last={d} error={d} debug={s}", .{ goaway.last_stream_id, goaway.error_code, goaway.opaque_data }) catch unreachable,
        .window_update => |update| peer.log.print(allocator, " increment={d}", .{update.window_size_increment}) catch unreachable,
        .altsvc => |altsvc| peer.log.print(allocator, " origin={s} value={s}", .{ altsvc.origin, altsvc.field_value }) catch unreachable,
        .origin => |origin| {
            for (origin.ov) |entry| peer.log.print(allocator, " {s}", .{entry}) catch unreachable;
        },
        else => {},
    }
    peer.log.append(allocator, '\n') catch unreachable;
    return 0;
}

//
// Collects received DATA, consuming it or pausing once when the peer asks.
//
fn on_data_chunk_recv(session: *h2.Session, flags: u8, stream_id: i32, data: []const u8, user_data: ?*anyopaque) i32 {
    _ = flags;
    const peer = peer_of(user_data);
    peer.body.appendSlice(allocator, data) catch unreachable;
    if (peer.consume_data) _ = session.consume(stream_id, data.len);
    if (peer.pause_data) {
        peer.pause_data = false;
        return h2.err_pause;
    }
    return 0;
}

//
// Logs a stream's close and its error code.
//
fn on_stream_close(session: *h2.Session, stream_id: i32, error_code: u32, user_data: ?*anyopaque) i32 {
    _ = session;
    log_line(user_data, "close {d} {d}", .{ stream_id, error_code });
    return 0;
}

//
// Logs a sent frame's type, stream, flags and length.
//
fn on_frame_send(session: *h2.Session, frame: *const h2.Frame, user_data: ?*anyopaque) i32 {
    _ = session;
    log_line(user_data, "send {s} {d} flags={d} length={d}", .{ type_name(frame.hd.type), frame.hd.stream_id, frame.hd.flags, frame.hd.length });
    return 0;
}

//
// Logs a frame the session did not send, with the library error.
//
fn on_frame_not_send(session: *h2.Session, frame: *const h2.Frame, lib_error_code: i32, user_data: ?*anyopaque) i32 {
    _ = session;
    log_line(user_data, "not_send {s} {d} {d}", .{ type_name(frame.hd.type), frame.hd.stream_id, lib_error_code });
    return 0;
}

//
// Logs a received frame the session rejected, with the library error.
//
fn on_invalid_frame_recv(session: *h2.Session, frame: *const h2.Frame, lib_error_code: i32, user_data: ?*anyopaque) i32 {
    _ = session;
    log_line(user_data, "invalid {s} {d} {d}", .{ type_name(frame.hd.type), frame.hd.stream_id, lib_error_code });
    return 0;
}

//
// Logs the session's error messages.
//
fn error_callback(session: *h2.Session, lib_error_code: i32, message: []const u8, user_data: ?*anyopaque) i32 {
    _ = session;
    log_line(user_data, "error {d} {s}", .{ lib_error_code, message });
    return 0;
}

//
// Pads every frame to the most allowed when the peer asks for padding.
//
fn select_padding(session: *h2.Session, frame: *const h2.Frame, max_payloadlen: usize, user_data: ?*anyopaque) isize {
    _ = session;
    if (!peer_of(user_data).pad) return @intCast(frame.hd.length);
    return @intCast(max_payloadlen);
}

//
// The callbacks every test session uses.
//
const callbacks = h2.Callbacks{
    .on_begin_headers = on_begin_headers,
    .on_header = on_header,
    .on_invalid_header = on_invalid_header,
    .on_frame_recv = on_frame_recv,
    .on_data_chunk_recv = on_data_chunk_recv,
    .on_stream_close = on_stream_close,
    .on_frame_send = on_frame_send,
    .on_frame_not_send = on_frame_not_send,
    .on_invalid_frame_recv = on_invalid_frame_recv,
    .error_callback2 = error_callback,
    .select_padding = select_padding,
};

//
// Moves everything `from` has to send into `to`, returning whether anything moved.
//
fn transfer(from: *Peer, to: *Peer) !bool {
    var moved = false;
    while (true) {
        var out: []const u8 = undefined;
        const length = from.session.mem_send(&out);
        if (length < 0) {
            std.debug.print("mem_send failed: {s}\n", .{h2.strerror(@intCast(length))});
            return error.SendFailed;
        }
        if (length == 0) break;
        try testing.expectEqual(@as(usize, @intCast(length)), out.len);
        moved = true;
        var at: usize = 0;
        while (at < out.len) {
            const read = to.session.mem_recv(out[at..]);
            if (read < 0) {
                std.debug.print("mem_recv failed: {s}\n", .{h2.strerror(@intCast(read))});
                return error.RecvFailed;
            }
            at += @intCast(read);
        }
    }
    return moved;
}

//
// Exchanges frames between two peers until neither has anything to send.
//
fn pump(a: *Peer, b: *Peer) !void {
    var rounds: usize = 0;
    while (rounds < 100000) : (rounds += 1) {
        const moved_a = try transfer(a, b);
        const moved_b = try transfer(b, a);
        if (!moved_a and !moved_b) return;
    }
    return error.TooManyRounds;
}

//
// Starts a client and a server session with default SETTINGS submitted first.
//
fn start(client: *Peer, server: *Peer, client_option: h2.Option, server_option: h2.Option) !void {
    client.session = try h2.Session.client_new(allocator, callbacks, client, client_option);
    server.session = try h2.Session.server_new(allocator, callbacks, server, server_option);
    try testing.expectEqual(@as(i32, 0), client.session.submit_settings(h2.flag_none, &.{
        .{ .settings_id = h2.settings_max_concurrent_streams, .value = 100 },
        .{ .settings_id = h2.settings_enable_push, .value = 1 },
    }));
    try testing.expectEqual(@as(i32, 0), server.session.submit_settings(h2.flag_none, &.{
        .{ .settings_id = h2.settings_max_concurrent_streams, .value = 100 },
    }));
}

const get_request = [_]h2.Nv{
    .{ .name = ":method", .value = "GET" },
    .{ .name = ":scheme", .value = "https" },
    .{ .name = ":authority", .value = "localhost" },
    .{ .name = ":path", .value = "/" },
};

const ok_response = [_]h2.Nv{
    .{ .name = ":status", .value = "200" },
    .{ .name = "content-type", .value = "text/plain" },
};

//
// The frames in a byte stream a session sent, for checking raw output.
//
const RawFrame = struct { hd: h2.FrameHd, payload: []const u8 };

//
// Collects everything `session` sends now into `buffer` and splits it into frames,
// skipping a client's connection preface.
//
fn drain_frames(session: *h2.Session, buffer: *std.ArrayList(u8), frames: *std.ArrayList(RawFrame)) !void {
    while (true) {
        var out: []const u8 = undefined;
        const length = session.mem_send(&out);
        try testing.expect(length >= 0);
        if (length == 0) break;
        try buffer.appendSlice(allocator, out);
    }
    var at: usize = 0;
    if (std.mem.startsWith(u8, buffer.items, h2.client_magic)) at = h2.client_magic_len;
    while (at + 9 <= buffer.items.len) {
        const header = buffer.items[at..][0..9];
        const length = (@as(usize, header[0]) << 16) | (@as(usize, header[1]) << 8) | header[2];
        const hd = h2.FrameHd{
            .length = length,
            .type = header[3],
            .flags = header[4],
            .stream_id = @intCast(std.mem.readInt(u32, header[5..9], .big) & 0x7fffffff),
        };
        try frames.append(allocator, .{ .hd = hd, .payload = buffer.items[at + 9 ..][0..length] });
        at += 9 + length;
    }
    try testing.expectEqual(buffer.items.len, at);
}

//
// Returns the GOAWAY among `frames`, or fails.
//
fn find_goaway(frames: []const RawFrame) !RawFrame {
    for (frames) |frame| {
        if (frame.hd.type == h2.frame_goaway) return frame;
    }
    return error.NoGoaway;
}

//
// Feeds a server a client preface and an empty SETTINGS frame, then `extra`, and
// returns mem_recv's result for `extra`.
//
fn feed_server_after_preface(server: *h2.Session, extra: []const u8) !isize {
    const settings = [_]u8{ 0, 0, 0, h2.frame_settings, 0, 0, 0, 0, 0 };
    try testing.expectEqual(@as(isize, h2.client_magic_len), server.mem_recv(h2.client_magic));
    try testing.expectEqual(@as(isize, settings.len), server.mem_recv(&settings));
    return server.mem_recv(extra);
}

// ---------------------------------------------------------------------------------
// Library basics.
// ---------------------------------------------------------------------------------

test "strerror, is_fatal and pack_settings_payload match nghttp2" {
    try testing.expectEqualStrings("Invalid argument", h2.strerror(h2.err_invalid_argument));
    try testing.expectEqualStrings("Received bad client magic byte string", h2.strerror(h2.err_bad_client_magic));
    try testing.expectEqualStrings("Unknown error code", h2.strerror(-1));
    try testing.expectEqualStrings("Success", h2.strerror(0));
    try testing.expect(h2.is_fatal(h2.err_nomem));
    try testing.expect(h2.is_fatal(h2.err_flooded));
    try testing.expect(!h2.is_fatal(h2.err_deferred));
    try testing.expect(!h2.is_fatal(h2.err_fatal));

    var buf: [12]u8 = undefined;
    const length = h2.pack_settings_payload(&buf, &.{
        .{ .settings_id = h2.settings_max_concurrent_streams, .value = 100 },
        .{ .settings_id = h2.settings_initial_window_size, .value = 65535 },
    });
    try testing.expectEqual(@as(isize, 12), length);
    try testing.expectEqualSlices(u8, &.{ 0, 3, 0, 0, 0, 100, 0, 4, 0, 0, 0xff, 0xff }, &buf);
    try testing.expectEqual(@as(isize, h2.err_insuff_bufsize), h2.pack_settings_payload(buf[0..6], &.{
        .{ .settings_id = h2.settings_max_concurrent_streams, .value = 100 },
        .{ .settings_id = h2.settings_initial_window_size, .value = 65535 },
    }));
    try testing.expectEqual(@as(isize, h2.err_invalid_argument), h2.pack_settings_payload(&buf, &.{
        .{ .settings_id = h2.settings_enable_push, .value = 2 },
    }));
}

// ---------------------------------------------------------------------------------
// HPACK, RFC 7541 Appendix C.
// ---------------------------------------------------------------------------------

//
// Decodes one header block with `inflater` and checks the fields and the resulting
// dynamic table size.
//
fn expect_inflate(inflater: *h2.Inflater, block_hex: []const u8, expected: []const h2.Nv, table_size: usize) !void {
    const block = try hex(block_hex);
    defer allocator.free(block);
    var input: []const u8 = block;
    var index: usize = 0;
    while (true) {
        var nv: InflateNv = undefined;
        var flags: u8 = 0;
        const consumed = inflater.inflate(&nv, &flags, input, true);
        try testing.expect(consumed >= 0);
        input = input[@intCast(consumed)..];
        if ((flags & 0x2) != 0) {
            try testing.expect(index < expected.len);
            try testing.expectEqualStrings(expected[index].name, nv.name);
            try testing.expectEqualStrings(expected[index].value, nv.value);
            try testing.expectEqual(expected[index].flags, nv.flags);
            index += 1;
        }
        if ((flags & 0x1) != 0) {
            inflater.end_headers();
            break;
        }
    }
    try testing.expectEqual(expected.len, index);
    try testing.expectEqual(table_size, inflater.dynamic_table_size());
}

//
// The header field type the decoder emits.
//
const InflateNv = h2.HdNv;

test "HPACK decodes the RFC 7541 C.2 field representation examples" {
    {
        var inflater = h2.Inflater.init(allocator);
        defer inflater.deinit();
        try expect_inflate(&inflater, "400a 6375 7374 6f6d 2d6b 6579 0d63 7573 746f 6d2d 6865 6164 6572", &.{
            .{ .name = "custom-key", .value = "custom-header" },
        }, 55);
    }
    {
        var inflater = h2.Inflater.init(allocator);
        defer inflater.deinit();
        try expect_inflate(&inflater, "040c 2f73 616d 706c 652f 7061 7468", &.{
            .{ .name = ":path", .value = "/sample/path" },
        }, 0);
    }
    {
        var inflater = h2.Inflater.init(allocator);
        defer inflater.deinit();
        try expect_inflate(&inflater, "1008 7061 7373 776f 7264 0673 6563 7265 74", &.{
            .{ .name = "password", .value = "secret", .flags = h2.nv_flag_no_index },
        }, 0);
    }
    {
        var inflater = h2.Inflater.init(allocator);
        defer inflater.deinit();
        try expect_inflate(&inflater, "82", &.{.{ .name = ":method", .value = "GET" }}, 0);
    }
}

const c3_first = [_]h2.Nv{
    .{ .name = ":method", .value = "GET" },
    .{ .name = ":scheme", .value = "http" },
    .{ .name = ":path", .value = "/" },
    .{ .name = ":authority", .value = "www.example.com" },
};
const c3_second = [_]h2.Nv{
    .{ .name = ":method", .value = "GET" },
    .{ .name = ":scheme", .value = "http" },
    .{ .name = ":path", .value = "/" },
    .{ .name = ":authority", .value = "www.example.com" },
    .{ .name = "cache-control", .value = "no-cache" },
};
const c3_third = [_]h2.Nv{
    .{ .name = ":method", .value = "GET" },
    .{ .name = ":scheme", .value = "https" },
    .{ .name = ":path", .value = "/index.html" },
    .{ .name = ":authority", .value = "www.example.com" },
    .{ .name = "custom-key", .value = "custom-value" },
};

test "HPACK decodes the RFC 7541 C.3 requests without Huffman coding" {
    var inflater = h2.Inflater.init(allocator);
    defer inflater.deinit();
    try expect_inflate(&inflater, "8286 8441 0f77 7777 2e65 7861 6d70 6c65 2e63 6f6d", &c3_first, 57);
    try expect_inflate(&inflater, "8286 84be 5808 6e6f 2d63 6163 6865", &c3_second, 110);
    try expect_inflate(&inflater, "8287 85bf 400a 6375 7374 6f6d 2d6b 6579 0c63 7573 746f 6d2d 7661 6c75 65", &c3_third, 164);
}

const c4_first = "8286 8441 8cf1 e3c2 e5f2 3a6b a0ab 90f4 ff";
const c4_second = "8286 84be 5886 a8eb 1064 9cbf";
const c4_third = "8287 85bf 4088 25a8 49e9 5ba9 7d7f 8925 a849 e95b b8e8 b4bf";

test "HPACK decodes the RFC 7541 C.4 requests with Huffman coding" {
    var inflater = h2.Inflater.init(allocator);
    defer inflater.deinit();
    try expect_inflate(&inflater, c4_first, &c3_first, 57);
    try expect_inflate(&inflater, c4_second, &c3_second, 110);
    try expect_inflate(&inflater, c4_third, &c3_third, 164);
}

test "HPACK encodes the RFC 7541 C.4 requests byte for byte as nghttp2 does" {
    var deflater = h2.Deflater.init(allocator, 4096);
    defer deflater.deinit();
    const blocks = [_][]const h2.Nv{ &c3_first, &c3_second, &c3_third };
    const expected = [_][]const u8{ c4_first, c4_second, c4_third };
    for (blocks, expected) |nva, expected_hex| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try testing.expectEqual(@as(i32, 0), deflater.deflate(&out, nva));
        const want = try hex(expected_hex);
        defer allocator.free(want);
        try testing.expectEqualSlices(u8, want, out.items);
    }
    try testing.expectEqual(@as(usize, 164), deflater.dynamic_table_size());
}

const c5_first = [_]h2.Nv{
    .{ .name = ":status", .value = "302" },
    .{ .name = "cache-control", .value = "private" },
    .{ .name = "date", .value = "Mon, 21 Oct 2013 20:13:21 GMT" },
    .{ .name = "location", .value = "https://www.example.com" },
};
const c5_second = [_]h2.Nv{
    .{ .name = ":status", .value = "307" },
    .{ .name = "cache-control", .value = "private" },
    .{ .name = "date", .value = "Mon, 21 Oct 2013 20:13:21 GMT" },
    .{ .name = "location", .value = "https://www.example.com" },
};
const c5_third = [_]h2.Nv{
    .{ .name = ":status", .value = "200" },
    .{ .name = "cache-control", .value = "private" },
    .{ .name = "date", .value = "Mon, 21 Oct 2013 20:13:22 GMT" },
    .{ .name = "location", .value = "https://www.example.com" },
    .{ .name = "content-encoding", .value = "gzip" },
    .{ .name = "set-cookie", .value = "foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1" },
};

//
// Makes a decoder whose dynamic table holds at most 256 bytes, as RFC 7541 C.5 and
// C.6 assume.
//
fn inflater_256() h2.Inflater {
    var inflater = h2.Inflater.init(allocator);
    inflater.ctx.table_size_max = 256;
    inflater.settings_table_size_max = 256;
    return inflater;
}

test "HPACK decodes the RFC 7541 C.5 responses without Huffman coding, evicting entries" {
    var inflater = inflater_256();
    defer inflater.deinit();
    try expect_inflate(&inflater,
        \\4803 3330 3258 0770 7269 7661 7465 611d 4d6f 6e2c 2032 3120 4f63 7420 3230 3133 2032 303a
        \\3133 3a32 3120 474d 546e 1768 7474 7073 3a2f 2f77 7777 2e65 7861 6d70 6c65 2e63 6f6d
    , &c5_first, 222);
    try expect_inflate(&inflater, "4803 3330 37c1 c0bf", &c5_second, 222);
    try expect_inflate(&inflater,
        \\88c1 611d 4d6f 6e2c 2032 3120 4f63 7420 3230 3133 2032 303a 3133 3a32 3220 474d 54c0 5a04
        \\677a 6970 7738 666f 6f3d 4153 444a 4b48 514b 425a 584f 5157 454f 5049 5541 5851 5745 4f49
        \\553b 206d 6178 2d61 6765 3d33 3630 303b 2076 6572 7369 6f6e 3d31
    , &c5_third, 215);
}

test "HPACK decodes the RFC 7541 C.6 responses with Huffman coding, evicting entries" {
    var inflater = inflater_256();
    defer inflater.deinit();
    try expect_inflate(&inflater,
        \\4882 6402 5885 aec3 771a 4b61 96d0 7abe 9410 54d4 44a8 2005 9504 0b81 66e0 82a6 2d1b ff6e
        \\919d 29ad 1718 63c7 8f0b 97c8 e9ae 82ae 43d3
    , &c5_first, 222);
    try expect_inflate(&inflater, "4883 640e ffc1 c0bf", &c5_second, 222);
    try expect_inflate(&inflater,
        \\88c1 6196 d07a be94 1054 d444 a820 0595 040b 8166 e084 a62d 1bff c05a 839b d9ab 77ad 94e7
        \\821d d7f2 e6c7 b335 dfdf cd5b 3960 d5af 2708 7f36 72c1 ab27 0fb5 291f 9587 3160 65c0 03ed
        \\4ee5 b106 3d50 07
    , &c5_third, 215);
}

test "HPACK round trips header blocks, keeping both tables in step" {
    var deflater = h2.Deflater.init(allocator, 4096);
    defer deflater.deinit();
    var inflater = h2.Inflater.init(allocator);
    defer inflater.deinit();
    const long_value = "v" ** 3500;
    const blocks = [_][]const h2.Nv{
        &c3_first,
        &.{
            .{ .name = ":status", .value = "404" },
            .{ .name = "authorization", .value = "Basic secret", .flags = h2.nv_flag_none },
            .{ .name = "cookie", .value = "short" },
            .{ .name = "x-secret", .value = "token", .flags = h2.nv_flag_no_index },
            .{ .name = "x-binary", .value = "\x80\xff\x00\x01 tab\there" },
            .{ .name = "x-empty", .value = "" },
        },
        &.{
            .{ .name = "x-long", .value = long_value },
            .{ .name = "x-secret", .value = "token", .flags = h2.nv_flag_no_index },
            .{ .name = "content-length", .value = "12345" },
            .{ .name = "x-empty", .value = "" },
        },
        &c3_third,
    };
    for (blocks) |nva| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try testing.expectEqual(@as(i32, 0), deflater.deflate(&out, nva));
        var input: []const u8 = out.items;
        var index: usize = 0;
        while (true) {
            var nv: InflateNv = undefined;
            var flags: u8 = 0;
            // Feed the block in small pieces to exercise state carried across calls.
            const piece = @min(input.len, 3);
            const final = piece == input.len;
            const consumed = inflater.inflate(&nv, &flags, input[0..piece], final);
            try testing.expect(consumed >= 0);
            input = input[@intCast(consumed)..];
            if ((flags & 0x2) != 0) {
                try testing.expectEqualStrings(nva[index].name, nv.name);
                try testing.expectEqualStrings(nva[index].value, nv.value);
                const never = std.mem.eql(u8, nva[index].name, "authorization") or
                    (std.mem.eql(u8, nva[index].name, "cookie") and nva[index].value.len < 20) or
                    (nva[index].flags & h2.nv_flag_no_index) != 0;
                try testing.expectEqual(@as(u8, if (never) h2.nv_flag_no_index else 0), nv.flags);
                index += 1;
            }
            if ((flags & 0x1) != 0) {
                inflater.end_headers();
                break;
            }
        }
        try testing.expectEqual(nva.len, index);
        try testing.expectEqual(deflater.dynamic_table_size(), inflater.dynamic_table_size());
    }
}

test "HPACK signals a smaller table size and rejects a block that omits it" {
    var deflater = h2.Deflater.init(allocator, 4096);
    defer deflater.deinit();
    var inflater = h2.Inflater.init(allocator);
    defer inflater.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try testing.expectEqual(@as(i32, 0), deflater.deflate(&out, &c3_third));
    try expect_inflate_bytes(&inflater, out.items, c3_third.len);
    try testing.expect(inflater.dynamic_table_size() > 0);

    // The decoder's SETTINGS shrink the table to 0: the encoder must start its next
    // block with a size update, which empties the decoder's table.
    try testing.expectEqual(@as(i32, 0), inflater.change_table_size(0));
    deflater.change_table_size(0);
    out.clearRetainingCapacity();
    try testing.expectEqual(@as(i32, 0), deflater.deflate(&out, &c3_third));
    try testing.expectEqual(@as(u8, 0x20), out.items[0]);
    try expect_inflate_bytes(&inflater, out.items, c3_third.len);
    try testing.expectEqual(@as(usize, 0), inflater.dynamic_table_size());
    try testing.expectEqual(@as(usize, 0), deflater.dynamic_table_size());

    // A block without the required size update fails decoding.
    var strict = h2.Inflater.init(allocator);
    defer strict.deinit();
    try testing.expectEqual(@as(i32, 0), strict.change_table_size(100));
    var nv: InflateNv = undefined;
    var flags: u8 = 0;
    try testing.expectEqual(@as(isize, h2.err_header_comp), strict.inflate(&nv, &flags, &.{0x82}, true));
}

//
// Decodes a whole header block and checks the number of fields.
//
fn expect_inflate_bytes(inflater: *h2.Inflater, block: []const u8, count: usize) !void {
    var input = block;
    var index: usize = 0;
    while (true) {
        var nv: InflateNv = undefined;
        var flags: u8 = 0;
        const consumed = inflater.inflate(&nv, &flags, input, true);
        try testing.expect(consumed >= 0);
        input = input[@intCast(consumed)..];
        if ((flags & 0x2) != 0) index += 1;
        if ((flags & 0x1) != 0) {
            inflater.end_headers();
            break;
        }
    }
    try testing.expectEqual(count, index);
}

test "HPACK rejects bad Huffman padding, an EOS symbol and an index out of range" {
    var nv: InflateNv = undefined;
    var flags: u8 = 0;
    {
        // Literal without indexing, new name "a" Huffman-coded with 8 bits of padding.
        var inflater = h2.Inflater.init(allocator);
        defer inflater.deinit();
        try testing.expectEqual(@as(isize, h2.err_header_comp), inflater.inflate(&nv, &flags, &.{ 0x00, 0x82, 0x1f, 0xff, 0x01, 0x61 }, true));
    }
    {
        // Padding that is not all ones.
        var inflater = h2.Inflater.init(allocator);
        defer inflater.deinit();
        try testing.expectEqual(@as(isize, h2.err_header_comp), inflater.inflate(&nv, &flags, &.{ 0x00, 0x81, 0x18, 0x01, 0x61 }, true));
    }
    {
        // An explicit EOS symbol (30 ones).
        var inflater = h2.Inflater.init(allocator);
        defer inflater.deinit();
        try testing.expectEqual(@as(isize, h2.err_header_comp), inflater.inflate(&nv, &flags, &.{ 0x00, 0x84, 0xff, 0xff, 0xff, 0xff, 0x01, 0x61 }, true));
    }
    {
        // Index 62 with an empty dynamic table.
        var inflater = h2.Inflater.init(allocator);
        defer inflater.deinit();
        try testing.expectEqual(@as(isize, h2.err_header_comp), inflater.inflate(&nv, &flags, &.{0xbe}, true));
    }
    {
        // Index 0.
        var inflater = h2.Inflater.init(allocator);
        defer inflater.deinit();
        try testing.expectEqual(@as(isize, h2.err_header_comp), inflater.inflate(&nv, &flags, &.{0x80}, true));
    }
}

// ---------------------------------------------------------------------------------
// Sessions.
// ---------------------------------------------------------------------------------

test "the client's first mem_send is the connection preface, then its SETTINGS" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expect(client.session.want_write());
    var out: []const u8 = undefined;
    try testing.expectEqual(@as(isize, 24), client.session.mem_send(&out));
    try testing.expectEqualStrings(h2.client_magic, out);
    const length = client.session.mem_send(&out);
    try testing.expectEqual(@as(isize, 9 + 12), length);
    try testing.expectEqual(h2.frame_settings, out[3]);
    try client.expect("send SETTINGS 0 flags=0 length=12");
}

test "a request with a body, and a response with a body and trailers" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();

    var request_body = BodySource{ .data = "hello world" };
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "POST" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/upload" },
        .{ .name = "Content-Length", .value = "11" },
    };
    var user_data_marker: u8 = 0;
    const request_provider = provider(&request_body);
    const stream_id = client.session.submit_request(null, &request, &request_provider, &user_data_marker);
    try testing.expectEqual(@as(i32, 1), stream_id);
    try testing.expectEqual(@as(u32, 3), client.session.get_next_stream_id());
    try pump(&client, &server);

    try server.expect("begin_headers 1 request");
    try server.expect("header 1 :method: POST flags=0");
    try server.expect("header 1 content-length: 11 flags=0");
    try server.expect("recv HEADERS 1 flags=4 cat=request");
    try server.expect("recv DATA 1 flags=1");
    try testing.expectEqualStrings("hello world", server.body.items);
    try client.expect("recv SETTINGS 0 flags=1");
    try server.expect("recv SETTINGS 0 flags=1");
    try testing.expectEqual(@as(i32, 1), server.session.get_last_proc_stream_id());
    try testing.expectEqual(@as(?*anyopaque, &user_data_marker), client.session.get_stream_user_data(1));
    try testing.expectEqual(@as(i32, 1), client.session.get_stream_local_close(1));
    try testing.expectEqual(@as(i32, 0), client.session.get_stream_remote_close(1));
    try testing.expectEqual(h2.stream_state_half_closed_local, client.session.find_stream(1).?.get_state());
    try testing.expectEqual(h2.stream_state_half_closed_remote, server.session.find_stream(1).?.get_state());
    try testing.expectEqual(@as(i32, 16), server.session.find_stream(1).?.get_weight());
    try testing.expectEqual(@as(i32, 0), server.session.find_stream(1).?.get_sum_dependency_weight());
    try testing.expectEqual(h2.stream_state_idle, server.session.find_stream(0).?.get_state());

    const trailers = [_]h2.Nv{.{ .name = "x-checksum", .value = "abc" }};
    var response_body = BodySource{ .data = "response body", .trailers = &trailers };
    const response_provider = provider(&response_body);
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, &response_provider));
    try pump(&client, &server);

    try client.expect("begin_headers 1 response");
    try client.expect("header 1 :status: 200 flags=0");
    try client.expect("header 1 content-type: text/plain flags=0");
    try client.expect("recv HEADERS 1 flags=4 cat=response");
    try client.expect("recv DATA 1 flags=0");
    try client.expect("begin_headers 1 headers");
    try client.expect("header 1 x-checksum: abc flags=0");
    try client.expect("recv HEADERS 1 flags=5 cat=headers");
    try client.expect("close 1 0");
    try server.expect("send HEADERS 1 flags=5");
    try server.expect("close 1 0");
    try testing.expectEqualStrings("response body", client.body.items);
    try testing.expect(client.session.find_stream(1) == null);
    try testing.expect(server.session.find_stream(1) == null);
    try testing.expectEqual(@as(i32, -1), client.session.get_stream_local_close(1));
    try testing.expect(client.session.want_read());
    try testing.expect(!client.session.want_write());
}

test "flow control carries a body larger than the 64 KiB windows with automatic WINDOW_UPDATE" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();

    const big = try allocator.alloc(u8, 300000);
    defer allocator.free(big);
    for (big, 0..) |*byte, index| byte.* = @truncate(index *% 31);
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    var body = BodySource{ .data = big };
    const response_provider = provider(&body);
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, &response_provider));
    try pump(&client, &server);
    try testing.expectEqualSlices(u8, big, client.body.items);
    try client.expect("send WINDOW_UPDATE 0");
    try client.expect("send WINDOW_UPDATE 1");
    try server.expect("recv WINDOW_UPDATE 0");
    try client.expect("close 1 0");
    // No DATA frame payload exceeds 16384 bytes.
    try server.expect_not("send DATA 1 flags=0 length=16385");
    try server.expect("send DATA 1 flags=0 length=16384");
}

test "flow control with no_auto_window_update sends WINDOW_UPDATE only for consumed data" {
    var client = Peer{ .consume_data = true };
    var server = Peer{};
    try start(&client, &server, .{ .no_auto_window_update = true }, .{});
    defer client.deinit();
    defer server.deinit();

    const big = try allocator.alloc(u8, 200000);
    defer allocator.free(big);
    @memset(big, 'z');
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    var body = BodySource{ .data = big };
    const response_provider = provider(&body);
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, &response_provider));
    try pump(&client, &server);
    try testing.expectEqual(big.len, client.body.items.len);
    try client.expect("send WINDOW_UPDATE 0");
    try client.expect("close 1 0");
    try testing.expectEqual(@as(i32, h2.err_invalid_state), server.session.consume(1, 10));
}

test "flow control stops at a window the peer does not open, and consume opens it" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{ .no_auto_window_update = true }, .{});
    defer client.deinit();
    defer server.deinit();

    const big = try allocator.alloc(u8, 100000);
    defer allocator.free(big);
    @memset(big, 'q');
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    var body = BodySource{ .data = big };
    const response_provider = provider(&body);
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, &response_provider));
    try pump(&client, &server);
    try testing.expectEqual(@as(usize, 65535), client.body.items.len);
    try testing.expectEqual(@as(i32, 0), server.session.get_remote_window_size());
    try testing.expectEqual(@as(i32, 0), server.session.get_stream_remote_window_size(1));
    try testing.expectEqual(@as(i32, 65535), client.session.get_effective_recv_data_length());
    try testing.expectEqual(@as(i32, 0), client.session.get_local_window_size());

    try testing.expectEqual(@as(i32, 0), client.session.consume(1, client.body.items.len));
    try pump(&client, &server);
    try testing.expectEqual(@as(usize, 100000), client.body.items.len);
    try client.expect("close 1 0");
}

test "SETTINGS changes apply to the peer at once and locally on ACK" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try pump(&client, &server);

    try testing.expectEqual(@as(i32, 0), server.session.submit_settings(h2.flag_none, &.{
        .{ .settings_id = h2.settings_initial_window_size, .value = 1000 },
        .{ .settings_id = h2.settings_max_frame_size, .value = 20000 },
        .{ .settings_id = h2.settings_header_table_size, .value = 1024 },
    }));
    try testing.expectEqual(@as(u32, 65535), server.session.get_local_settings(h2.settings_initial_window_size));
    try pump(&client, &server);
    try client.expect("recv SETTINGS 0 flags=0 n=3 4=1000 5=20000 1=1024");
    try testing.expectEqual(@as(u32, 1000), client.session.get_remote_settings(h2.settings_initial_window_size));
    try testing.expectEqual(@as(u32, 20000), client.session.get_remote_settings(h2.settings_max_frame_size));
    try testing.expectEqual(@as(u32, 1000), server.session.get_local_settings(h2.settings_initial_window_size));
    try testing.expectEqual(@as(u32, 20000), server.session.get_local_settings(h2.settings_max_frame_size));
    try testing.expectEqual(@as(u32, 100), client.session.get_remote_settings(h2.settings_max_concurrent_streams));

    // The client now sends request DATA in pieces of at most 1000 bytes per window.
    const upload = try allocator.alloc(u8, 5000);
    defer allocator.free(upload);
    @memset(upload, 'u');
    var body = BodySource{ .data = upload };
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "PUT" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/" },
    };
    const request_provider = provider(&body);
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &request, &request_provider, null));
    try pump(&client, &server);
    try testing.expectEqual(@as(usize, 5000), server.body.items.len);
    try client.expect("send DATA 1 flags=0 length=1000");
    try client.expect_not("send DATA 1 flags=0 length=1001");

    // A client that shrinks its header table to 0 makes the server's encoder signal it.
    try testing.expectEqual(@as(i32, 0), client.session.submit_settings(h2.flag_none, &.{
        .{ .settings_id = h2.settings_header_table_size, .value = 0 },
    }));
    try pump(&client, &server);
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, null));
    try pump(&client, &server);
    try client.expect("header 1 :status: 200 flags=0");
    try client.expect("close 1 0");
    try testing.expectEqual(@as(usize, 0), client.session.get_hd_inflate_dynamic_table_size());
    try testing.expectEqual(@as(usize, 0), server.session.get_hd_deflate_dynamic_table_size());

    // Invalid SETTINGS values are refused when submitted.
    try testing.expectEqual(@as(i32, h2.err_invalid_argument), client.session.submit_settings(h2.flag_none, &.{
        .{ .settings_id = h2.settings_max_frame_size, .value = 100 },
    }));
}

test "PING is answered with a PING ACK carrying the same data" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 0), client.session.submit_ping(h2.flag_none, "12345678"));
    try pump(&client, &server);
    try server.expect("recv PING 0 flags=0 opaque=12345678");
    try server.expect("send PING 0 flags=1");
    try client.expect("recv PING 0 flags=1 opaque=12345678");
}

test "GOAWAY refuses streams above its last stream id and later requests" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try testing.expectEqual(@as(i32, 3), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    try server.expect("begin_headers 3 request");

    try testing.expectEqual(@as(i32, 0), server.session.submit_goaway(h2.flag_none, 1, h2.no_error, "bye"));
    try pump(&client, &server);
    try client.expect("recv GOAWAY 0 flags=0 last=1 error=0 debug=bye");
    try client.expect("close 3 7");
    try server.expect("close 3 7");
    try client.expect_not("close 1");
    try testing.expect(!client.session.check_request_allowed());

    // A request submitted after GOAWAY is not sent, and its stream closes refused.
    try testing.expectEqual(@as(i32, 5), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    try client.expect("not_send HEADERS 5 -516");
    try client.expect("close 5 7");

    // Stream 1 still completes.
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, null));
    try pump(&client, &server);
    try client.expect("close 1 0");
    try testing.expect(!client.session.want_read());
    try testing.expect(!server.session.want_read());
}

test "terminate_session sends GOAWAY with the error and stops the session" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    try testing.expectEqual(@as(i32, 0), server.session.terminate_session(h2.enhance_your_calm));
    try pump(&client, &server);
    try client.expect("recv GOAWAY 0 flags=0 last=1 error=11");
    try server.expect_not("close 1");
    try testing.expect(!server.session.want_read());
    try testing.expect(!server.session.want_write());
}

test "RST_STREAM closes the stream on both ends with its error code" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    try testing.expectEqual(@as(i32, 0), server.session.submit_rst_stream(h2.flag_none, 1, h2.cancel));
    try pump(&client, &server);
    try server.expect("send RST_STREAM 1");
    try server.expect("close 1 8");
    try client.expect("recv RST_STREAM 1 flags=0 error=8");
    try client.expect("close 1 8");
    try testing.expectEqual(@as(i32, h2.err_invalid_argument), client.session.submit_rst_stream(h2.flag_none, 0, h2.cancel));
}

test "a request reset while still queued is cancelled before it is sent" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try testing.expectEqual(@as(i32, 0), client.session.submit_rst_stream(h2.flag_none, 1, h2.cancel));
    try pump(&client, &server);
    try client.expect("not_send HEADERS 1 -511");
    try client.expect("close 1 8");
    try server.expect_not("begin_headers 1");
}

test "server push: PUSH_PROMISE reserves a stream the server then answers" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);

    const promise = [_]h2.Nv{
        .{ .name = ":method", .value = "GET" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/pushed.css" },
    };
    const promised = server.session.submit_push_promise(h2.flag_none, 1, &promise, null);
    try testing.expectEqual(@as(i32, 2), promised);
    try testing.expectEqual(h2.stream_state_reserved_local, server.session.find_stream(2).?.get_state());
    var pushed_body = BodySource{ .data = "pushed" };
    const pushed_provider = provider(&pushed_body);
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(2, &ok_response, &pushed_provider));
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, null));
    try pump(&client, &server);

    try client.expect("begin_headers 1 push_promise");
    try client.expect("header 1 :path: /pushed.css flags=0");
    try client.expect("recv PUSH_PROMISE 1 flags=4 promised=2");
    try client.expect("begin_headers 2 push_response");
    try client.expect("recv HEADERS 2 flags=4 cat=push_response");
    try client.expect("recv DATA 2 flags=1");
    try client.expect("close 2 0");
    try client.expect("close 1 0");
    try server.expect("send PUSH_PROMISE 1");
    try server.expect("close 2 0");
    try testing.expectEqualStrings("pushed", client.body.items);

    // A client may not push.
    try testing.expectEqual(@as(i32, h2.err_proto), client.session.submit_push_promise(h2.flag_none, 2, &promise, null));
}

test "a client that disabled push refuses PUSH_PROMISE" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 0), client.session.submit_settings(h2.flag_none, &.{
        .{ .settings_id = h2.settings_enable_push, .value = 0 },
    }));
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    const promise = [_]h2.Nv{
        .{ .name = ":method", .value = "GET" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/x" },
    };
    try testing.expectEqual(@as(i32, 2), server.session.submit_push_promise(h2.flag_none, 1, &promise, null));
    try pump(&client, &server);
    try server.expect("not_send PUSH_PROMISE 1 -528");
    try server.expect("close 2 2");
}

test "padding: padded HEADERS and DATA arrive intact" {
    var client = Peer{ .pad = true };
    var server = Peer{ .pad = true };
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();

    var request_body = BodySource{ .data = "padded request body" };
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "POST" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/pad" },
    };
    const request_provider = provider(&request_body);
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &request, &request_provider, null));
    try pump(&client, &server);
    try server.expect("recv HEADERS 1 flags=12 cat=request");
    try server.expect("header 1 :path: /pad flags=0");
    try server.expect("recv DATA 1 flags=9");
    try testing.expectEqualStrings("padded request body", server.body.items);
    try client.expect("send DATA 1 flags=9 length=275");

    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, null));
    try pump(&client, &server);
    try client.expect("recv HEADERS 1 flags=13 cat=response");
    try client.expect("close 1 0");
}

test "a header block larger than a frame is split into CONTINUATION frames" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    const big_value = try allocator.alloc(u8, 40000);
    defer allocator.free(big_value);
    for (big_value, 0..) |*byte, index| byte.* = "0123456789abcdefghij"[index % 20];
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "GET" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/" },
        .{ .name = "x-big", .value = big_value },
        .{ .name = "x-after", .value = "tail" },
    };
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &request, null, null));
    try pump(&client, &server);
    try server.expect("header 1 x-big: len=40000 flags=0");
    try server.expect("header 1 x-after: tail flags=0");
    try server.expect("recv HEADERS 1 flags=5 cat=request");

    // A header block over max_send_header_block_length is not sent.
    const huge = try allocator.alloc(u8, 70000);
    defer allocator.free(huge);
    @memset(huge, 'h');
    const huge_request = [_]h2.Nv{
        .{ .name = ":method", .value = "GET" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/" },
        .{ .name = "x-huge", .value = huge },
    };
    try testing.expectEqual(@as(i32, 3), client.session.submit_request(null, &huge_request, null, null));
    try pump(&client, &server);
    try client.expect("not_send HEADERS 3 -522");
    try client.expect("close 3 7");
}

test "DATA deferred by the read callback resumes with resume_data" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    var body = BodySource{ .data = "later", .defer_reads = 1 };
    const response_provider = provider(&body);
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, &response_provider));
    try pump(&client, &server);
    try client.expect("recv HEADERS 1 flags=4 cat=response");
    try testing.expectEqual(@as(usize, 0), client.body.items.len);
    try testing.expectEqual(@as(i32, 0), server.session.resume_data(1));
    try testing.expectEqual(@as(i32, h2.err_invalid_argument), server.session.resume_data(1));
    try pump(&client, &server);
    try testing.expectEqualStrings("later", client.body.items);
    try client.expect("close 1 0");
}

test "on_data_chunk_recv can pause mem_recv" {
    var client = Peer{ .pause_data = true };
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    var body = BodySource{ .data = "abc" };
    const response_provider = provider(&body);
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, &response_provider));
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(allocator);
    while (true) {
        var out: []const u8 = undefined;
        const length = server.session.mem_send(&out);
        if (length <= 0) break;
        try buffer.appendSlice(allocator, out);
    }
    const first = client.session.mem_recv(buffer.items);
    try testing.expect(first > 0 and @as(usize, @intCast(first)) <= buffer.items.len);
    try testing.expectEqualStrings("abc", client.body.items);
    try client.expect_not("close 1");
    const rest = client.session.mem_recv(buffer.items[@intCast(first)..]);
    try testing.expectEqual(@as(isize, @intCast(buffer.items.len - @as(usize, @intCast(first)))), rest);
    try client.expect("close 1 0");
}

test "max concurrent streams: a stream over the limit is refused with REFUSED_STREAM" {
    var client = Peer{};
    var server = Peer{};
    client.session = try h2.Session.client_new(allocator, callbacks, &client, .{});
    server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 0), client.session.submit_settings(h2.flag_none, &.{}));
    try testing.expectEqual(@as(i32, 0), server.session.submit_settings(h2.flag_none, &.{
        .{ .settings_id = h2.settings_max_concurrent_streams, .value = 1 },
    }));
    // The client sends both requests before it learns the server's limit.
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try testing.expectEqual(@as(i32, 3), client.session.submit_request(null, &get_request, null, null));
    _ = try transfer(&client, &server);
    try pump(&client, &server);
    try server.expect("begin_headers 1 request");
    try server.expect_not("begin_headers 3");
    try server.expect("send RST_STREAM 3");
    try client.expect("recv RST_STREAM 3 flags=0 error=7");
    try client.expect("close 3 7");
    try testing.expectEqual(@as(u32, 1), client.session.get_remote_settings(h2.settings_max_concurrent_streams));

    // Once the client knows the limit, a third request waits for stream 1 to close.
    try testing.expectEqual(@as(i32, 5), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    try server.expect_not("begin_headers 5");
    try testing.expectEqual(@as(usize, 1), client.session.get_outbound_queue_size());
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, null));
    try pump(&client, &server);
    try server.expect("begin_headers 5 request");
}

// ---------------------------------------------------------------------------------
// Protocol errors.
// ---------------------------------------------------------------------------------

test "a bad connection preface fails mem_recv with err_bad_client_magic" {
    var server = Peer{};
    server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
    defer server.deinit();
    try testing.expectEqual(@as(isize, h2.err_bad_client_magic), server.session.mem_recv("GET / HTTP/1.1\r\nHost: x\r\n\r\n"));
}

test "a first frame other than SETTINGS ends the session with GOAWAY PROTOCOL_ERROR" {
    var server = Peer{};
    server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
    defer server.deinit();
    try testing.expectEqual(@as(i32, 0), server.session.submit_settings(h2.flag_none, &.{}));
    try testing.expectEqual(@as(isize, 24), server.session.mem_recv(h2.client_magic));
    const ping = [_]u8{ 0, 0, 8, h2.frame_ping, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8 };
    try testing.expectEqual(@as(isize, ping.len), server.session.mem_recv(&ping));
    try server.expect("error -536 Remote peer returned unexpected data while we expected SETTINGS frame.");
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(allocator);
    var frames: std.ArrayList(RawFrame) = .empty;
    defer frames.deinit(allocator);
    try drain_frames(server.session, &buffer, &frames);
    const goaway = try find_goaway(frames.items);
    try testing.expectEqual(@as(u32, h2.protocol_error), std.mem.readInt(u32, goaway.payload[4..8], .big));
    try testing.expectEqualStrings("SETTINGS expected", goaway.payload[8..]);
    try testing.expect(!server.session.want_read());
}

test "DATA on stream 0 ends the session with GOAWAY PROTOCOL_ERROR" {
    var server = Peer{};
    server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
    defer server.deinit();
    const data = [_]u8{ 0, 0, 1, h2.frame_data, 0, 0, 0, 0, 0, 'x' };
    try testing.expectEqual(@as(isize, data.len), try feed_server_after_preface(server.session, &data));
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(allocator);
    var frames: std.ArrayList(RawFrame) = .empty;
    defer frames.deinit(allocator);
    try drain_frames(server.session, &buffer, &frames);
    const goaway = try find_goaway(frames.items);
    try testing.expectEqual(@as(u32, h2.protocol_error), std.mem.readInt(u32, goaway.payload[4..8], .big));
    try testing.expectEqualStrings("DATA: stream_id == 0", goaway.payload[8..]);
}

test "SETTINGS on a stream, and PING on a stream, are connection errors" {
    {
        var server = Peer{};
        server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
        defer server.deinit();
        const ping = [_]u8{ 0, 0, 8, h2.frame_ping, 0, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8 };
        _ = try feed_server_after_preface(server.session, &ping);
        try server.expect("invalid PING 1 -505");
        var buffer: std.ArrayList(u8) = .empty;
        defer buffer.deinit(allocator);
        var frames: std.ArrayList(RawFrame) = .empty;
        defer frames.deinit(allocator);
        try drain_frames(server.session, &buffer, &frames);
        const goaway = try find_goaway(frames.items);
        try testing.expectEqualStrings("PING: stream_id != 0", goaway.payload[8..]);
    }
    {
        var server = Peer{};
        server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
        defer server.deinit();
        const window_update = [_]u8{ 0, 0, 4, h2.frame_window_update, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
        _ = try feed_server_after_preface(server.session, &window_update);
        try server.expect("invalid WINDOW_UPDATE 0 -505");
    }
}

test "a frame larger than SETTINGS_MAX_FRAME_SIZE ends the session with FRAME_SIZE_ERROR" {
    var server = Peer{};
    server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
    defer server.deinit();
    const header = [_]u8{ 0, 0x40, 0x01, h2.frame_data, 0, 0, 0, 0, 1 };
    try testing.expectEqual(@as(isize, header.len), try feed_server_after_preface(server.session, &header));
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(allocator);
    var frames: std.ArrayList(RawFrame) = .empty;
    defer frames.deinit(allocator);
    try drain_frames(server.session, &buffer, &frames);
    const goaway = try find_goaway(frames.items);
    try testing.expectEqual(@as(u32, h2.frame_size_error), std.mem.readInt(u32, goaway.payload[4..8], .big));
    try testing.expectEqualStrings("too large frame size", goaway.payload[8..]);
}

test "a PING frame of the wrong length ends the session with FRAME_SIZE_ERROR" {
    var server = Peer{};
    server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
    defer server.deinit();
    const ping = [_]u8{ 0, 0, 4, h2.frame_ping, 0, 0, 0, 0, 0, 1, 2, 3, 4 };
    _ = try feed_server_after_preface(server.session, &ping);
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(allocator);
    var frames: std.ArrayList(RawFrame) = .empty;
    defer frames.deinit(allocator);
    try drain_frames(server.session, &buffer, &frames);
    const goaway = try find_goaway(frames.items);
    try testing.expectEqual(@as(u32, h2.frame_size_error), std.mem.readInt(u32, goaway.payload[4..8], .big));
}

test "a corrupt header block ends the session with COMPRESSION_ERROR" {
    var server = Peer{};
    server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
    defer server.deinit();
    const headers = [_]u8{ 0, 0, 1, h2.frame_headers, h2.flag_end_headers | h2.flag_end_stream, 0, 0, 0, 1, 0xff };
    _ = try feed_server_after_preface(server.session, &headers);
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(allocator);
    var frames: std.ArrayList(RawFrame) = .empty;
    defer frames.deinit(allocator);
    try drain_frames(server.session, &buffer, &frames);
    const goaway = try find_goaway(frames.items);
    try testing.expectEqual(@as(u32, h2.compression_error), std.mem.readInt(u32, goaway.payload[4..8], .big));
}

test "HEADERS on an even stream from a client, and CONTINUATION alone, are protocol errors" {
    {
        var server = Peer{};
        server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
        defer server.deinit();
        const headers = [_]u8{ 0, 0, 1, h2.frame_headers, h2.flag_end_headers, 0, 0, 0, 2, 0x82 };
        _ = try feed_server_after_preface(server.session, &headers);
        try server.expect("invalid HEADERS 2 -505");
    }
    {
        var server = Peer{};
        server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
        defer server.deinit();
        const continuation = [_]u8{ 0, 0, 1, h2.frame_continuation, h2.flag_end_headers, 0, 0, 0, 1, 0x82 };
        _ = try feed_server_after_preface(server.session, &continuation);
        var buffer: std.ArrayList(u8) = .empty;
        defer buffer.deinit(allocator);
        var frames: std.ArrayList(RawFrame) = .empty;
        defer frames.deinit(allocator);
        try drain_frames(server.session, &buffer, &frames);
        const goaway = try find_goaway(frames.items);
        try testing.expectEqualStrings("CONTINUATION: unexpected", goaway.payload[8..]);
    }
}

test "HTTP messaging: a connection-specific header resets the stream with PROTOCOL_ERROR" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "GET" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/" },
        .{ .name = "connection", .value = "keep-alive" },
    };
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &request, null, null));
    try pump(&client, &server);
    try server.expect("error -531 Invalid HTTP header field was received: frame type: 1, stream: 1, name: [connection], value: [keep-alive]");
    try server.expect("invalid HEADERS 1 -531");
    try server.expect("send RST_STREAM 1");
    try server.expect_not("recv HEADERS 1");
    try client.expect("recv RST_STREAM 1 flags=0 error=1");
    try client.expect("close 1 1");
}

test "HTTP messaging: an invalid header name is ignored through on_invalid_header" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "GET" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/" },
        .{ .name = "bad name", .value = "x" },
        .{ .name = "x-trailing-space", .value = "value " },
    };
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &request, null, null));
    try pump(&client, &server);
    try server.expect("invalid_header 1 bad name: x");
    try server.expect("invalid_header 1 x-trailing-space: value ");
    try server.expect("recv HEADERS 1 flags=5 cat=request");
    try server.expect_not("\nheader 1 bad name");
}

test "HTTP messaging: a request missing :path is reset" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "GET" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
    };
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &request, null, null));
    try pump(&client, &server);
    try server.expect("invalid HEADERS 1 -532");
    try client.expect("close 1 1");
}

test "HTTP messaging: a body shorter than content-length is reset at END_STREAM" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    var body = BodySource{ .data = "12345" };
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "POST" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/" },
        .{ .name = "content-length", .value = "10" },
    };
    const request_provider = provider(&body);
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &request, &request_provider, null));
    try pump(&client, &server);
    try server.expect("invalid DATA 1 -532");
    try server.expect("send RST_STREAM 1");
    try client.expect("close 1 1");
}

test "HTTP messaging: a 1xx response is followed by the final response" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    try testing.expectEqual(@as(i32, 0), server.session.submit_headers(h2.flag_none, 1, null, &.{.{ .name = ":status", .value = "103" }}, null));
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, null));
    try pump(&client, &server);
    try client.expect("header 1 :status: 103 flags=0");
    try client.expect("header 1 :status: 200 flags=0");
    try client.expect("recv HEADERS 1 flags=4 cat=response");
    try client.expect("recv HEADERS 1 flags=5 cat=headers");
    try client.expect("close 1 0");
}

test "ALTSVC and ORIGIN reach a client that enabled them" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{ .builtin_recv_extension_altsvc = true, .builtin_recv_extension_origin = true }, .{});
    defer client.deinit();
    defer server.deinit();
    try pump(&client, &server);
    try testing.expectEqual(@as(i32, 0), server.session.submit_altsvc(h2.flag_none, 0, "https://example.com", "h2=\":8000\""));
    try testing.expectEqual(@as(i32, 0), server.session.submit_origin(h2.flag_none, &.{ "https://a.example", "https://b.example" }));
    try pump(&client, &server);
    try client.expect("recv ALTSVC 0 flags=0 origin=https://example.com value=h2=\":8000\"");
    try client.expect("recv ORIGIN 0 flags=0 https://a.example https://b.example");
    try testing.expectEqual(@as(i32, h2.err_invalid_state), client.session.submit_altsvc(h2.flag_none, 0, "x", "y"));
    try testing.expectEqual(@as(i32, h2.err_invalid_argument), server.session.submit_altsvc(h2.flag_none, 0, "", "y"));
}

test "RST_STREAM floods trip the rate limit with GOAWAY" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{ .stream_reset_burst = 2, .stream_reset_rate = 0 });
    defer client.deinit();
    defer server.deinit();
    var stream_id: i32 = 1;
    while (stream_id <= 7) : (stream_id += 2) {
        try testing.expectEqual(stream_id, client.session.submit_request(null, &get_request, null, null));
        try pump(&client, &server);
        try testing.expectEqual(@as(i32, 0), client.session.submit_rst_stream(h2.flag_none, stream_id, h2.cancel));
        try pump(&client, &server);
    }
    try client.expect("recv GOAWAY 0 flags=0 last=");
    try client.expect("error=2");
}

test "the rate limit refills as the clock goes on" {
    const clock = struct {
        var now: u64 = 1;
        fn seconds(context: *const anyopaque) u64 {
            return @as(*const u64, @ptrCast(@alignCast(context))).*;
        }
    };
    clock.now = 1;
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{ .stream_reset_burst = 2, .stream_reset_rate = 1, .clock = .{ .context = &clock.now, .seconds = clock.seconds } });
    defer client.deinit();
    defer server.deinit();
    var stream_id: i32 = 1;
    while (stream_id <= 15) : (stream_id += 2) {
        try testing.expectEqual(stream_id, client.session.submit_request(null, &get_request, null, null));
        try pump(&client, &server);
        try testing.expectEqual(@as(i32, 0), client.session.submit_rst_stream(h2.flag_none, stream_id, h2.cancel));
        try pump(&client, &server);
        try client.expect_not("recv GOAWAY");
        clock.now += 1;
    }
}

test "set_next_stream_id, set_stream_user_data and window getters follow nghttp2" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, h2.err_invalid_argument), client.session.set_next_stream_id(4));
    try testing.expectEqual(@as(i32, 0), client.session.set_next_stream_id(11));
    try testing.expectEqual(@as(i32, 11), client.session.submit_request(null, &get_request, null, null));
    var marker: u8 = 0;
    try testing.expectEqual(@as(i32, 0), client.session.set_stream_user_data(11, &marker));
    try testing.expectEqual(@as(i32, h2.err_invalid_argument), client.session.set_stream_user_data(13, &marker));
    try pump(&client, &server);
    try testing.expectEqual(@as(?*anyopaque, &marker), client.session.get_stream_user_data(11));
    try testing.expectEqual(@as(i32, 65535), client.session.get_stream_remote_window_size(11));
    try testing.expectEqual(@as(i32, 65535), client.session.get_stream_local_window_size(11));
    try testing.expectEqual(@as(i32, 65535), client.session.get_stream_effective_local_window_size(11));
    try testing.expectEqual(@as(i32, 65535), client.session.get_effective_local_window_size());
    try testing.expectEqual(@as(i32, -1), client.session.get_stream_remote_window_size(99));

    // A bigger local window is announced with WINDOW_UPDATE.
    try testing.expectEqual(@as(i32, 0), client.session.set_local_window_size(h2.flag_none, 0, 1 << 20));
    try pump(&client, &server);
    try server.expect("recv WINDOW_UPDATE 0 flags=0 increment=983041");
    try testing.expectEqual(@as(i32, (1 << 20)), client.session.get_effective_local_window_size());
    try testing.expectEqual(@as(i32, 1 << 20), server.session.get_remote_window_size());
}

test "several streams share the connection window and all complete" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    const payload = try allocator.alloc(u8, 40000);
    defer allocator.free(payload);
    @memset(payload, 'm');
    var bodies: [5]BodySource = undefined;
    var providers: [5]h2.DataProvider = undefined;
    var stream_id: i32 = 1;
    for (0..5) |index| {
        try testing.expectEqual(stream_id, client.session.submit_request(null, &get_request, null, null));
        stream_id += 2;
        _ = index;
    }
    try pump(&client, &server);
    stream_id = 1;
    for (&bodies, &providers) |*body, *data_provider| {
        body.* = .{ .data = payload };
        data_provider.* = provider(body);
        try testing.expectEqual(@as(i32, 0), server.session.submit_response(stream_id, &ok_response, data_provider));
        stream_id += 2;
    }
    try pump(&client, &server);
    try testing.expectEqual(@as(usize, 5 * 40000), client.body.items.len);
    try client.expect("close 1 0");
    try client.expect("close 9 0");
    try testing.expect(!client.session.want_write());
    try testing.expect(!server.session.want_write());
}

test "HTTP messaging: a response body longer than its content-length is reset by the client" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
    try pump(&client, &server);
    var body = BodySource{ .data = "too long body" };
    const response = [_]h2.Nv{
        .{ .name = ":status", .value = "200" },
        .{ .name = "content-length", .value = "3" },
    };
    const response_provider = provider(&body);
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &response, &response_provider));
    try pump(&client, &server);
    try client.expect("invalid DATA 1 -505");
    try client.expect("send RST_STREAM 1");
    try client.expect("close 1 1");
    try testing.expectEqual(@as(usize, 0), client.body.items.len);
}

test "a HEAD response may announce a content-length with no body" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "HEAD" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/" },
    };
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &request, null, null));
    try pump(&client, &server);
    const response = [_]h2.Nv{
        .{ .name = ":status", .value = "200" },
        .{ .name = "content-length", .value = "1000" },
    };
    try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &response, null));
    try pump(&client, &server);
    try client.expect("recv HEADERS 1 flags=5 cat=response");
    try client.expect("close 1 0");
}

test "received HEADERS with padding and priority fields are parsed" {
    var server = Peer{};
    server.session = try h2.Session.server_new(allocator, callbacks, &server, .{});
    defer server.deinit();
    // HEADERS, END_STREAM | END_HEADERS | PADDED | PRIORITY, stream 1: pad length 2,
    // dependency 0 weight 16, then :method GET, :scheme https, :path /, :authority
    // (literal "a"), then 2 bytes of padding.
    const headers = [_]u8{ 0, 0, 14, h2.frame_headers, 0x2d, 0, 0, 0, 1, 2, 0, 0, 0, 0, 15, 0x82, 0x87, 0x84, 0x41, 0x01, 'a', 0, 0 };
    try testing.expectEqual(@as(isize, headers.len), try feed_server_after_preface(server.session, &headers));
    try server.expect("header 1 :authority: a flags=0");
    try server.expect("recv HEADERS 1 flags=45 cat=request");
}

test "SETTINGS with more entries than max_settings ends the session with ENHANCE_YOUR_CALM" {
    var server = Peer{};
    server.session = try h2.Session.server_new(allocator, callbacks, &server, .{ .max_settings = 2 });
    defer server.deinit();
    try testing.expectEqual(@as(isize, 24), server.session.mem_recv(h2.client_magic));
    const settings = [_]u8{ 0, 0, 18, h2.frame_settings, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 1, 0, 3, 0, 0, 0, 2, 0, 3, 0, 0, 0, 3 };
    try testing.expectEqual(@as(isize, settings.len), server.session.mem_recv(&settings));
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(allocator);
    var frames: std.ArrayList(RawFrame) = .empty;
    defer frames.deinit(allocator);
    try drain_frames(server.session, &buffer, &frames);
    const goaway = try find_goaway(frames.items);
    try testing.expectEqual(@as(u32, h2.enhance_your_calm), std.mem.readInt(u32, goaway.payload[4..8], .big));
}

test "frames split at every byte are received the same" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    var body = BodySource{ .data = "byte by byte body" };
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "POST" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/split" },
        .{ .name = "x-custom", .value = "custom value with some length to it" },
    };
    const request_provider = provider(&body);
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &request, &request_provider, null));
    try testing.expectEqual(@as(i32, 0), client.session.submit_ping(h2.flag_none, "abcdefgh"));
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(allocator);
    while (true) {
        var out: []const u8 = undefined;
        const length = client.session.mem_send(&out);
        try testing.expect(length >= 0);
        if (length == 0) break;
        try buffer.appendSlice(allocator, out);
    }
    for (0..buffer.items.len) |index| {
        try testing.expectEqual(@as(isize, 1), server.session.mem_recv(buffer.items[index..][0..1]));
    }
    try server.expect("header 1 x-custom: custom value with some length to it flags=0");
    try server.expect("recv PING 0 flags=0 opaque=abcdefgh");
    try server.expect("recv DATA 1 flags=1");
    try testing.expectEqualStrings("byte by byte body", server.body.items);
}

test "an RFC 9218 priority header on a request is accepted" {
    var client = Peer{};
    var server = Peer{};
    try start(&client, &server, .{}, .{});
    defer client.deinit();
    defer server.deinit();
    const request = [_]h2.Nv{
        .{ .name = ":method", .value = "GET" },
        .{ .name = ":scheme", .value = "https" },
        .{ .name = ":authority", .value = "localhost" },
        .{ .name = ":path", .value = "/" },
        .{ .name = "priority", .value = "u=1, i" },
    };
    try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &request, null, null));
    try pump(&client, &server);
    try server.expect("header 1 priority: u=1, i flags=0");
    try testing.expectEqual(@as(u8, 0x81), server.session.find_stream(1).?.extpri);
}

//
// A body sent the way node sends one: the read callback only counts bytes and asks for
// no copy, and send_data writes the frame header, padding and the bytes itself into
// the peer's outgoing buffer, as node's Http2Session::OnSendData does.
//
const NoCopySource = struct {
    data: []const u8,
    read_offset: usize = 0,
    send_offset: usize = 0,
};

//
// The read callback of NoCopySource: counts the bytes the frame will carry.
//
fn read_no_copy(session: *h2.Session, stream_id: i32, buf: []u8, data_flags: *u32, source: ?*anyopaque, user_data: ?*anyopaque) isize {
    _ = session;
    _ = stream_id;
    _ = user_data;
    const body: *NoCopySource = @ptrCast(@alignCast(source.?));
    const length = @min(buf.len, body.data.len - body.read_offset);
    body.read_offset += length;
    if (length > 0) data_flags.* |= h2.data_flag_no_copy;
    if (body.read_offset == body.data.len) data_flags.* |= h2.data_flag_eof;
    return @intCast(length);
}

//
// The send_data callback: writes a no-copy DATA frame into the sender's outgoing bytes.
//
fn send_no_copy(session: *h2.Session, frame: *const h2.Frame, framehd: []const u8, length: usize, source: ?*anyopaque, user_data: ?*anyopaque) i32 {
    _ = session;
    const peer = peer_of(user_data);
    const body: *NoCopySource = @ptrCast(@alignCast(source.?));
    peer.outgoing.appendSlice(allocator, framehd) catch unreachable;
    const padlen = frame.payload.data.padlen;
    if (padlen > 0) peer.outgoing.append(allocator, @intCast(padlen - 1)) catch unreachable;
    peer.outgoing.appendSlice(allocator, body.data[body.send_offset..][0..length]) catch unreachable;
    body.send_offset += length;
    if (padlen > 0) peer.outgoing.appendNTimes(allocator, 0, padlen - 1) catch unreachable;
    return 0;
}

//
// Moves what `from` sends, through mem_send and send_data alike, into `to`.
//
fn transfer_with_outgoing(from: *Peer, to: *Peer) !bool {
    while (true) {
        var out: []const u8 = undefined;
        const length = from.session.mem_send(&out);
        try testing.expect(length >= 0);
        if (length == 0) break;
        try from.outgoing.appendSlice(allocator, out);
    }
    if (from.outgoing.items.len == 0) return false;
    const bytes = try allocator.dupe(u8, from.outgoing.items);
    defer allocator.free(bytes);
    from.outgoing.clearRetainingCapacity();
    try testing.expectEqual(@as(isize, @intCast(bytes.len)), to.session.mem_recv(bytes));
    return true;
}

test "DATA sent without copying goes through send_data, padded or not" {
    for ([_]bool{ false, true }) |pad| {
        var client = Peer{};
        var server = Peer{ .pad = pad };
        var no_copy_callbacks = callbacks;
        no_copy_callbacks.send_data = send_no_copy;
        client.session = try h2.Session.client_new(allocator, callbacks, &client, .{});
        server.session = try h2.Session.server_new(allocator, no_copy_callbacks, &server, .{});
        defer client.deinit();
        defer server.deinit();
        try testing.expectEqual(@as(i32, 0), client.session.submit_settings(h2.flag_none, &.{}));
        try testing.expectEqual(@as(i32, 0), server.session.submit_settings(h2.flag_none, &.{}));
        try testing.expectEqual(@as(i32, 1), client.session.submit_request(null, &get_request, null, null));
        try pump(&client, &server);

        const big = try allocator.alloc(u8, 100000);
        defer allocator.free(big);
        for (big, 0..) |*byte, index| byte.* = @truncate(index *% 13);
        var body = NoCopySource{ .data = big };
        const no_copy_provider = h2.DataProvider{ .source = &body, .read_callback = read_no_copy };
        try testing.expectEqual(@as(i32, 0), server.session.submit_response(1, &ok_response, &no_copy_provider));
        var rounds: usize = 0;
        while (rounds < 1000) : (rounds += 1) {
            const moved_server = try transfer_with_outgoing(&server, &client);
            const moved_client = try transfer(&client, &server);
            if (!moved_server and !moved_client) break;
        }
        try testing.expectEqualSlices(u8, big, client.body.items);
        try client.expect("close 1 0");
        try server.expect("close 1 0");
        if (pad) try client.expect("recv DATA 1 flags=9");
    }
}

test "every public declaration compiles" {
    testing.refAllDecls(h2);
    testing.refAllDecls(h2.Session);
    testing.refAllDecls(h2.Stream);
    testing.refAllDecls(h2.Deflater);
    testing.refAllDecls(h2.Inflater);
}
