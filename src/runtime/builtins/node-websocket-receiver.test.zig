//
// Tests of node-websocket-receiver.zig, undici's receiver.js, sender.js, frame.js and
// permessage-deflate.js. The parser and the send queue run in node-websocket.test.zig's tests
// against a server; this file checks the parser's states and limits.
//

const std = @import("std");
const receiver = @import("node-websocket-receiver.zig");

const testing = std.testing;

test "the parser's states and limits are undici's" {
    try testing.expectEqual(@as(f64, 0), receiver.parser_states.info);
    try testing.expectEqual(@as(f64, 2), receiver.parser_states.payloadlength_16);
    try testing.expectEqual(@as(f64, 3), receiver.parser_states.payloadlength_64);
    try testing.expectEqual(@as(f64, 4), receiver.parser_states.read_data);
    try testing.expectEqual(@as(f64, 131072), receiver.default_max_fragments);
    try testing.expectEqual(@as(f64, 128 * 1024 * 1024), receiver.default_max_payload_size);
}
