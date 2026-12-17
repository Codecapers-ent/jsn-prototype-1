//
// Tests for the web streams and Blob module's record helpers. The stream behaviour
// itself is covered by the examples and smoke tests, which run compiled programs
// against node; these tests cover the helpers a unit test can reach directly.
//

const std = @import("std");
const node_web_streams = @import("node-web-streams.zig");

const assert = std.debug.assert;

test "class names are the nineteen globals in order" {
    assert(node_web_streams.class_names.len == 19);
    try std.testing.expectEqualStrings("ReadableStream", node_web_streams.class_names[0]);
    try std.testing.expectEqualStrings("File", node_web_streams.class_names[16]);
    try std.testing.expectEqualStrings(
        "CompressionStream",
        node_web_streams.class_names[17],
    );
    try std.testing.expectEqualStrings(
        "DecompressionStream",
        node_web_streams.class_names[18],
    );
}
