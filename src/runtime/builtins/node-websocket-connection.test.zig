//
// Tests of node-websocket-connection.zig, undici's connection.js. The handshake, the closing
// handshake and failing a connection run in node-websocket.test.zig's tests against a server,
// since each needs a socket; this file checks what they share with no socket.
//

const std = @import("std");
const connection = @import("node-websocket-connection.zig");
const websocket = @import("node-websocket.zig");

const testing = std.testing;

test "the connection module uses undici's GUID and close frame states" {
    _ = connection;
    try testing.expectEqualStrings("258EAFA5-E914-47DA-95CA-C5AB0DC85B11", websocket.uid);
    try testing.expectEqual(@as(f64, 1), websocket.sent_close_frame_state.sent);
    try testing.expectEqual(@as(f64, 2), websocket.sent_close_frame_state.received);
}
