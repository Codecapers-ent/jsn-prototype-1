//
// Tests for node-zlib-core.zig: the checksums against node's values,
// deflate and inflate round trips at every level and wrapper, decoding
// streams node produced, the dictionary form, corrupt input, and zstd
// frames both ways.
//

const std = @import("std");
const core = @import("node-zlib-core.zig");

const testing = std.testing;

//
// Decodes hex text into bytes in a slice the caller frees, for the
// streams node produced that the tests hold as hex.
//
pub fn from_hex(allocator: std.mem.Allocator, hex: []const u8) ![]u8 {
    const made = try allocator.alloc(u8, hex.len / 2);
    errdefer allocator.free(made);
    _ = try std.fmt.hexToBytes(made, hex);
    return made;
}

test "checksums match node" {
    try testing.expectEqual(@as(u32, 907060870), core.crc32("hello", 0));
    try testing.expectEqual(@as(u32, 2591144780), core.crc32c("hello", 0));
    try testing.expectEqual(@as(u32, 0), core.crc32("", 0));
    try testing.expectEqual(@as(u32, 1), core.adler32("", 1));
    const continued = core.crc32("lo", core.crc32("hel", 0));
    try testing.expectEqual(core.crc32("hello", 0), continued);
    const continued_c = core.crc32c("lo", core.crc32c("hel", 0));
    try testing.expectEqual(core.crc32c("hello", 0), continued_c);
}

test "deflate round trips at every level and wrapper" {
    const allocator = testing.allocator;
    const inputs = [_][]const u8{
        "",
        "a",
        "compress me compress me compress me",
        "0123456789" ** 500,
    };
    const wrappers = [_]core.Wrapper{ .raw, .zlib, .gzip };
    for (inputs) |input| {
        for (wrappers) |wrapper| {
            var level: i32 = -1;
            while (level <= 9) : (level += 1) {
                const packed_bytes = try core.deflate(allocator, input, wrapper, .{
                    .level = level,
                });
                defer allocator.free(packed_bytes);
                const plain = try core.inflate(allocator, packed_bytes, wrapper, &.{}, null);
                defer allocator.free(plain);
                try testing.expectEqualSlices(u8, input, plain);
            }
        }
    }
}

test "inflate decodes streams node produced" {
    const allocator = testing.allocator;
    const text = "compress me " ** 20;
    const cases = [_]struct { hex: []const u8, wrapper: core.Wrapper }{
        .{
            .hex = "1f8b08000000000000034bcecf2d284a2d2e56c84d55481e016c00615b6255f0000000",
            .wrapper = .gzip,
        },
        .{ .hex = "789c4bcecf2d284a2d2e56c84d55481e016c007cd659d9", .wrapper = .zlib },
        .{ .hex = "4bcecf2d284a2d2e56c84d55481e016c00", .wrapper = .raw },
    };
    for (cases) |case| {
        const packed_bytes = try from_hex(allocator, case.hex);
        defer allocator.free(packed_bytes);
        const plain = try core.inflate(allocator, packed_bytes, case.wrapper, &.{}, null);
        defer allocator.free(plain);
        try testing.expectEqualStrings(text, plain);
        if (case.wrapper != .raw) {
            const unzipped = try core.unzip(allocator, packed_bytes, &.{}, null);
            defer allocator.free(unzipped);
            try testing.expectEqualStrings(text, unzipped);
        }
    }
}

test "dictionary streams decode with the dictionary" {
    const allocator = testing.allocator;
    const text = "compress me " ** 20;
    const packed_bytes = try from_hex(allocator, "78bb1f9c047f4b1e616c007cd659d9");
    defer allocator.free(packed_bytes);
    const plain = try core.inflate(allocator, packed_bytes, .zlib, "compress me ", null);
    defer allocator.free(plain);
    try testing.expectEqualStrings(text, plain);
    try testing.expectError(
        error.DictionaryMismatch,
        core.inflate(allocator, packed_bytes, .zlib, &.{}, null),
    );
    try testing.expectError(
        error.DictionaryMismatch,
        core.inflate(allocator, packed_bytes, .zlib, "other words", null),
    );
    const ours = try core.deflate(allocator, text, .zlib, .{
        .dictionary = "compress me ",
    });
    defer allocator.free(ours);
    const back = try core.inflate(allocator, ours, .zlib, "compress me ", null);
    defer allocator.free(back);
    try testing.expectEqualStrings(text, back);
}

test "corrupt and truncated streams are refused" {
    const allocator = testing.allocator;
    try testing.expectError(
        error.InvalidData,
        core.inflate(allocator, "not a stream", .zlib, &.{}, null),
    );
    try testing.expectError(
        error.InvalidData,
        core.inflate(allocator, "not a stream", .gzip, &.{}, null),
    );
    const packed_bytes = try core.deflate(allocator, "hello hello hello", .gzip, .{});
    defer allocator.free(packed_bytes);
    const cut = packed_bytes[0 .. packed_bytes.len - 4];
    try testing.expectError(
        error.InvalidData,
        core.inflate(allocator, cut, .gzip, &.{}, null),
    );
    var damaged = try allocator.dupe(u8, packed_bytes);
    defer allocator.free(damaged);
    damaged[damaged.len - 1] ^= 0xff;
    try testing.expectError(
        error.InvalidData,
        core.inflate(allocator, damaged, .gzip, &.{}, null),
    );
    try testing.expectError(
        error.OutputTooLarge,
        core.inflate(allocator, packed_bytes, .gzip, &.{}, 4),
    );
}

test "gzip members join and zero padding is allowed" {
    const allocator = testing.allocator;
    const first = try core.deflate(allocator, "one ", .gzip, .{});
    defer allocator.free(first);
    const second = try core.deflate(allocator, "two", .gzip, .{});
    defer allocator.free(second);
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(allocator);
    try joined.appendSlice(allocator, first);
    try joined.appendSlice(allocator, second);
    try joined.appendSlice(allocator, &[_]u8{ 0, 0, 0 });
    const plain = try core.inflate(allocator, joined.items, .gzip, &.{}, null);
    defer allocator.free(plain);
    try testing.expectEqualStrings("one two", plain);
}

test "zstd frames round trip and decode node's frame" {
    const allocator = testing.allocator;
    const text = "compress me " ** 20;
    const packed_bytes = try core.zstd_compress(allocator, text);
    defer allocator.free(packed_bytes);
    const plain = try core.zstd_decompress(allocator, packed_bytes, null);
    defer allocator.free(plain);
    try testing.expectEqualStrings(text, plain);
    const node_frame = try from_hex(
        allocator,
        "28b52ffd20f09d000060636f6d7072657373206d65200100e1532509",
    );
    defer allocator.free(node_frame);
    const node_plain = try core.zstd_decompress(allocator, node_frame, null);
    defer allocator.free(node_plain);
    try testing.expectEqualStrings(text, node_plain);
    const empty = try core.zstd_compress(allocator, "");
    defer allocator.free(empty);
    const empty_plain = try core.zstd_decompress(allocator, empty, null);
    defer allocator.free(empty_plain);
    try testing.expectEqualStrings("", empty_plain);
    try testing.expectError(
        error.InvalidData,
        core.zstd_decompress(allocator, "not a frame", null),
    );
    try testing.expectError(
        error.OutputTooLarge,
        core.zstd_decompress(allocator, packed_bytes, 4),
    );
}

test "allocation failure is reported" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{
        .fail_index = 0,
    });
    try testing.expectError(
        error.OutOfMemory,
        core.deflate(failing.allocator(), "hello", .gzip, .{}),
    );
}
