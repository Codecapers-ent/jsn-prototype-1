//
// Tests module-resolution.zig's check of a file's extension. exports-elements.test.zig checks what
// import() gives for each kind of specifier, and the programs in examples/modules check them against
// node.
//

const std = @import("std");
const module_resolution = @import("module-resolution.zig");

const testing = std.testing;

test "unknown_extension finds the extension node's loader refuses" {
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "/work/a.js", null },
        .{ "/work/a.mts", null },
        .{ "/work/a.tsx", null },
        .{ "/work/data.json", null },
        .{ "/work/readme.txt", ".txt" },
        .{ "C:\\work\\readme.md", ".md" },
        .{ "/work/a.b/plain", null },
        .{ "/work/.hidden", null },
        .{ "/work/.hidden.css", ".css" },
        .{ "/work/a.", "." },
        .{ "plain", null },
    };
    for (cases) |case| {
        const found = module_resolution.unknown_extension(case[0]);
        if (case[1]) |extension| {
            try testing.expectEqualStrings(extension, found.?);
        } else {
            try testing.expectEqual(null, found);
        }
    }
}
