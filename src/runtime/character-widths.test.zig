//
// Tests character-widths.zig: characters of each width, and the ends of the ranges.
//

const std = @import("std");
const widths = @import("character-widths.zig");

test "characters take none, one or two columns" {
    const expected = [_]struct { u21, u32 }{
        .{ 'a', 1 },     .{ 0xad, 1 },    .{ 0x2ff, 1 },   .{ 0x300, 0 },   .{ 0x36f, 0 },    .{ 0x370, 1 },
        .{ 0x200b, 0 },  .{ 0x1100, 2 },  .{ 0x2605, 1 },  .{ 0x3042, 2 },  .{ 0xff01, 2 },   .{ 0xff71, 1 },
        .{ 0x1f600, 2 }, .{ 0x1f3fd, 2 }, .{ 0x20000, 2 }, .{ 0xe0001, 0 }, .{ 0x10ffff, 1 },
    };
    for (expected) |entry| {
        try std.testing.expectEqual(entry[1], widths.columns_of(entry[0]));
    }
}
