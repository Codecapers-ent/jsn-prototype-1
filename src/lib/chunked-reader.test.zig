//
// Tests the ChunkedReader the other unit tests read their sources through: that it hands out its
// bytes a few at a time, ends the stream at the end of its bytes, fails at the chosen byte and
// waits for its gate.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const ChunkedReader = chunked_reader_module.ChunkedReader;

//
// Checks init_chunked_reader starts at the first byte with an empty buffer.
//
test "init_chunked_reader starts at the first byte" {
    var buffer: [8]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, "abc", &buffer, .{
        .chunk_size = 2,
    });
    try expectEqual(0, chunked_reader.position);
    try expectEqual(0, chunked_reader.interface.bufferedLen());
    try expectEqual(8, chunked_reader.interface.buffer.len);
    try expectEqualStrings("abc", chunked_reader.bytes);
}

//
// Checks a read through the interface gets every byte in order and then the end of the stream.
//
test "init_chunked_reader hands out every byte" {
    var buffer: [4]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, "hello, world", &buffer, .{
        .chunk_size = 3,
    });
    var output: [32]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&output);
    const count = try chunked_reader.interface.streamRemaining(&writer);
    try expectEqual(12, count);
    try expectEqualStrings("hello, world", writer.buffered());
}

//
// Checks __init_chunked_reader_stream hands out at most one chunk, and no more than the limit.
//
test "__init_chunked_reader_stream hands out one chunk within the limit" {
    var buffer: [4]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, "abcdef", &buffer, .{
        .chunk_size = 4,
    });
    var output: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&output);
    const stream = chunked_reader_module.__init_chunked_reader_stream;
    try expectEqual(4, try stream(&chunked_reader.interface, &writer, .unlimited));
    try expectEqual(1, try stream(&chunked_reader.interface, &writer, .limited(1)));
    try expectEqual(1, try stream(&chunked_reader.interface, &writer, .unlimited));
    try expectEqualStrings("abcdef", writer.buffered());
    try expectError(
        error.EndOfStream,
        stream(&chunked_reader.interface, &writer, .unlimited),
    );
}

//
// Checks __init_chunked_reader_stream hands out the bytes before the failure position, then fails.
//
test "__init_chunked_reader_stream fails at the failure position" {
    var buffer: [4]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, "abcdef", &buffer, .{
        .chunk_size = 4,
        .failure_position = 2,
    });
    var output: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&output);
    const stream = chunked_reader_module.__init_chunked_reader_stream;
    try expectEqual(2, try stream(&chunked_reader.interface, &writer, .unlimited));
    try expectError(error.ReadFailed, stream(&chunked_reader.interface, &writer, .unlimited));
    try expectEqualStrings("ab", writer.buffered());
}

//
// Checks __init_chunked_reader_stream reads at once when its gate is already set.
//
test "__init_chunked_reader_stream passes a gate that is set" {
    var event: std.Io.Event = .unset;
    event.set(std.testing.io);
    var buffer: [4]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, "ab", &buffer, .{
        .chunk_size = 4,
        .gate = .{
            .io = std.testing.io,
            .event = &event,
            .timeout_milliseconds = 1000,
        },
    });
    var output: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&output);
    const stream = chunked_reader_module.__init_chunked_reader_stream;
    try expectEqual(2, try stream(&chunked_reader.interface, &writer, .unlimited));
    try expectEqualStrings("ab", writer.buffered());
}

//
// Checks __init_chunked_reader_stream fails when its gate is not set within the timeout.
//
test "__init_chunked_reader_stream fails when its gate times out" {
    var event: std.Io.Event = .unset;
    var buffer: [4]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, "ab", &buffer, .{
        .chunk_size = 4,
        .gate = .{
            .io = std.testing.io,
            .event = &event,
            .timeout_milliseconds = 1,
        },
    });
    var output: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&output);
    const stream = chunked_reader_module.__init_chunked_reader_stream;
    try expectError(error.ReadFailed, stream(&chunked_reader.interface, &writer, .unlimited));
}

//
// Checks __init_chunked_reader_stream ends the stream at the end of its bytes when the failure
// position is past them, so a reader that fails late still reads a short source whole.
//
test "__init_chunked_reader_stream ends before a failure position past the bytes" {
    var buffer: [4]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, "abc", &buffer, .{
        .chunk_size = 2,
        .failure_position = 10,
    });
    var output: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&output);
    const stream = chunked_reader_module.__init_chunked_reader_stream;
    try expectEqual(2, try stream(&chunked_reader.interface, &writer, .unlimited));
    try expectEqual(1, try stream(&chunked_reader.interface, &writer, .unlimited));
    try expectError(
        error.EndOfStream,
        stream(&chunked_reader.interface, &writer, .unlimited),
    );
    try expectEqualStrings("abc", writer.buffered());
}

//
// Checks __init_chunked_reader_stream waits for its gate only before the first byte: once the
// first chunk is out, a gate that is unset again does not stop the next read.
//
test "__init_chunked_reader_stream waits for its gate only before the first byte" {
    var event: std.Io.Event = .unset;
    event.set(std.testing.io);
    var buffer: [4]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, "abcd", &buffer, .{
        .chunk_size = 2,
        .gate = .{
            .io = std.testing.io,
            .event = &event,
            .timeout_milliseconds = 1,
        },
    });
    var output: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&output);
    const stream = chunked_reader_module.__init_chunked_reader_stream;
    try expectEqual(2, try stream(&chunked_reader.interface, &writer, .unlimited));
    event.reset();
    try expectEqual(2, try stream(&chunked_reader.interface, &writer, .unlimited));
    try expectEqualStrings("abcd", writer.buffered());
}
