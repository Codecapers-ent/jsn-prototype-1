//
// A stream that reads a module's source from another stream with text before and after it, the
// way the compiler writes an ES module around a CommonJS module, without holding the source in
// memory. A `#!` line at the start of the source reads as a `//` comment, since it is no longer
// the start of the text. See docs/module-formats.md.
//

const std = @import("std");

const assert = std.debug.assert;

//
// A std.Io.Reader that gives `head`, then what `body` reads, then `tail`.
//
pub const FramedReader = struct {
    //
    // The reader the tokenizer is given.
    //
    interface: std.Io.Reader,

    //
    // The text before the source, borrowed.
    //
    head: []const u8,

    //
    // The stream of the source, borrowed.
    //
    body: *std.Io.Reader,

    //
    // The text after the source, borrowed.
    //
    tail: []const u8,

    //
    // Which part the next read comes from.
    //
    part: Part,

    //
    // How many bytes of `head`, `tail` or comment_start have been read.
    //
    position: usize,
};

//
// The parts of a FramedReader, in the order it reads them.
//
pub const Part = enum {
    head,
    body_start,
    hashbang,
    body,
    tail,
    done,
};

//
// What a `#!` at the start of the source reads as.
//
pub const comment_start = "//";

//
// Sets up `framed` to read `head`, then `body`, then `tail`, through `buffer`. It borrows all
// three, which must outlive it.
//
pub fn init_framed_reader(
    framed: *FramedReader,
    head: []const u8,
    body: *std.Io.Reader,
    tail: []const u8,
    buffer: []u8,
) void {
    assert(buffer.len > 0);

    framed.* = .{
        .interface = .{
            .vtable = &.{
                .stream = __framed_stream,
            },
            .buffer = buffer,
            .seek = 0,
            .end = 0,
        },
        .head = head,
        .body = body,
        .tail = tail,
        .part = .head,
        .position = 0,
    };
}

//
// Hands out the next bytes to `writer`, as the std.Io.Reader stream function of a FramedReader.
//
pub fn __framed_stream(
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    limit: std.Io.Limit,
) std.Io.Reader.StreamError!usize {
    const framed: *FramedReader = @fieldParentPtr("interface", reader);
    while (true) {
        switch (framed.part) {
            .head => {
                if (framed.position < framed.head.len) {
                    return __framed_write_text(framed, writer, limit, framed.head);
                }
                framed.part = .body_start;
                framed.position = 0;
            },
            .body_start => {
                framed.part = .body;
                const start = framed.body.peek(2) catch |err| switch (err) {
                    error.EndOfStream => continue,
                    error.ReadFailed => return error.ReadFailed,
                };
                if (std.mem.eql(u8, start, "#!")) {
                    framed.body.toss(2);
                    framed.part = .hashbang;
                    framed.position = 0;
                }
            },
            .hashbang => {
                if (framed.position < comment_start.len) {
                    return __framed_write_text(framed, writer, limit, comment_start);
                }
                framed.part = .body;
            },
            .body => {
                const count = framed.body.stream(writer, limit) catch |err| switch (err) {
                    error.EndOfStream => {
                        framed.part = .tail;
                        framed.position = 0;
                        continue;
                    },
                    else => return err,
                };
                return count;
            },
            .tail => {
                if (framed.position < framed.tail.len) {
                    return __framed_write_text(framed, writer, limit, framed.tail);
                }
                framed.part = .done;
            },
            .done => return error.EndOfStream,
        }
    }
}

//
// Writes what is left of `text` from the reader's position to `writer`, at most `limit` bytes,
// and moves the position on.
//
pub fn __framed_write_text(
    framed: *FramedReader,
    writer: *std.Io.Writer,
    limit: std.Io.Limit,
    text: []const u8,
) std.Io.Writer.Error!usize {
    const rest = text[framed.position..];
    const length = @min(rest.len, limit.minInt(rest.len));
    const count = try writer.write(rest[0..length]);
    framed.position += count;
    return count;
}

test {
    _ = @import("framed-reader.test.zig");
}
