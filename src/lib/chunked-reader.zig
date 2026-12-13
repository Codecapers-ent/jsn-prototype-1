//
// A stream over bytes in memory that hands them out a few at a time, for the unit tests only: the
// tokenizer, parser and compiler tests read every source through it, so every token is tested
// across the edge of a read. It can also fail at a chosen byte, to test a file that cannot be
// read, and wait for an event before its first byte, to test that two files load at once. No
// code of the compiler imports this file.
//

const std = @import("std");

const assert = std.debug.assert;

//
// A std.Io.Reader over `bytes`. The tokenizer reads it through `interface`, as it reads a file on
// disk.
//
pub const ChunkedReader = struct {
    //
    // The reader the tokenizer is given.
    //
    interface: std.Io.Reader,

    //
    // The whole source, borrowed.
    //
    bytes: []const u8,

    //
    // How many bytes have been handed out.
    //
    position: u32,

    //
    // What init_chunked_reader was asked for.
    //
    options: ChunkedReaderOptions,
};

//
// How a ChunkedReader hands out its bytes. Every field is a count, so they are named to keep them
// apart at the call site.
//
pub const ChunkedReaderOptions = struct {
    //
    // The most bytes one read hands out.
    //
    chunk_size: u32,

    //
    // The byte at which reads fail with error.ReadFailed, or null for a stream that never fails.
    //
    failure_position: ?u32 = null,

    //
    // An event the first read waits for, with the Io to wait with, or null to read at once.
    //
    gate: ?ChunkedReaderGate = null,
};

//
// An event a ChunkedReader waits for before handing out its first byte. When the event is not set
// within the timeout, the read fails, so a test that waits for something that never happens fails
// instead of hanging.
//
pub const ChunkedReaderGate = struct {
    //
    // The Io to wait with.
    //
    io: std.Io,

    //
    // The event to wait for.
    //
    event: *std.Io.Event,

    //
    // How long to wait, in milliseconds.
    //
    timeout_milliseconds: u32,
};

//
// Sets up `chunked_reader` to hand out `bytes`, which it borrows, through `buffer`, as `options`
// says.
//
pub fn init_chunked_reader(
    chunked_reader: *ChunkedReader,
    bytes: []const u8,
    buffer: []u8,
    options: ChunkedReaderOptions,
) void {
    assert(options.chunk_size > 0);
    assert(buffer.len > 0);

    chunked_reader.* = .{
        .interface = .{
            .vtable = &.{
                .stream = __init_chunked_reader_stream,
            },
            .buffer = buffer,
            .seek = 0,
            .end = 0,
        },
        .bytes = bytes,
        .position = 0,
        .options = options,
    };
}

//
// Hands out the next few bytes to `writer`, as the std.Io.Reader stream function the reader of
// init_chunked_reader calls.
//
pub fn __init_chunked_reader_stream(
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    limit: std.Io.Limit,
) std.Io.Reader.StreamError!usize {
    const chunked_reader: *ChunkedReader = @fieldParentPtr("interface", reader);
    if (chunked_reader.options.gate) |gate| {
        if (chunked_reader.position == 0) {
            gate.event.waitTimeout(gate.io, .{
                .duration = .{
                    .raw = .fromMilliseconds(gate.timeout_milliseconds),
                    .clock = .awake,
                },
            }) catch return error.ReadFailed;
        }
    }
    var end: u32 = @intCast(chunked_reader.bytes.len);
    if (chunked_reader.options.failure_position) |failure_position| {
        if (chunked_reader.position >= failure_position) {
            return error.ReadFailed;
        }
        end = @min(end, failure_position);
    }
    if (chunked_reader.position == chunked_reader.bytes.len) {
        return error.EndOfStream;
    }
    const remaining = end - chunked_reader.position;
    const count: u32 = @intCast(limit.minInt(@min(remaining, chunked_reader.options.chunk_size)));
    assert(count > 0);
    const start = chunked_reader.position;
    try writer.writeAll(chunked_reader.bytes[start .. start + count]);
    chunked_reader.position += count;
    assert(chunked_reader.position <= end);
    return count;
}

test {
    _ = @import("chunked-reader.test.zig");
}
