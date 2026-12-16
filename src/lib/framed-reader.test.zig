//
// Tests framed-reader.zig.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const framed_reader = @import("framed-reader.zig");

const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;

//
// Reads all of a FramedReader over `body`, handed out `chunk_size` bytes at a time, with a
// one-byte buffer, so every part is read across the edge of a read.
//
fn read_framed(gpa: std.mem.Allocator, head: []const u8, body: []const u8, tail: []const u8, chunk_size: u32) ![]u8 {
    var chunked: chunked_reader_module.ChunkedReader = undefined;
    var body_buffer: [4]u8 = undefined;
    chunked_reader_module.init_chunked_reader(&chunked, body, &body_buffer, .{ .chunk_size = chunk_size });
    var framed: framed_reader.FramedReader = undefined;
    var buffer: [1]u8 = undefined;
    framed_reader.init_framed_reader(&framed, head, &chunked.interface, tail, &buffer);
    return framed.interface.allocRemaining(gpa, .unlimited);
}

//
// Checks a FramedReader gives the head, the body and the tail in order, with a `#!` at the
// start of the body read as `//`, and only there.
//
test "a FramedReader reads the head, the body and the tail" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, []const u8, []const u8, []const u8 }{
        .{ "(", "a + b", ")", "(a + b)" },
        .{ "(", "#!node\nx", ")", "(//node\nx)" },
        .{ "", "#", "", "#" },
        .{ "h", "", "t", "ht" },
        .{ "", "x #! y", "", "x #! y" },
        .{ "", "#!", "", "//" },
    };
    for (cases) |case| {
        for ([_]u32{ 1, 3, 64 }) |chunk_size| {
            const read = try read_framed(gpa, case[0], case[1], case[2], chunk_size);
            defer gpa.free(read);
            try expectEqualStrings(case[3], read);
        }
    }
}

//
// Checks a read that fails in the body, at its start or later, fails the FramedReader.
//
test "a FramedReader fails when its body fails" {
    for ([_]u32{ 0, 1, 3 }) |failure_position| {
        var chunked: chunked_reader_module.ChunkedReader = undefined;
        var body_buffer: [4]u8 = undefined;
        chunked_reader_module.init_chunked_reader(&chunked, "#!abc", &body_buffer, .{
            .chunk_size = 1,
            .failure_position = failure_position,
        });
        var framed: framed_reader.FramedReader = undefined;
        var buffer: [1]u8 = undefined;
        framed_reader.init_framed_reader(&framed, "(", &chunked.interface, ")", &buffer);
        try expectError(error.ReadFailed, framed.interface.allocRemaining(std.testing.allocator, .unlimited));
    }
}
