//
// Tests os-imports.zig: the grouping of the Windows imports by library.
//

const std = @import("std");
const os_imports = @import("os-imports.zig");

const testing = std.testing;

test "group_libraries splits the imports into runs of one library" {
    const libraries = comptime os_imports.group_libraries(&.{
        .{
            .library = "a.dll",
            .name = "f",
        },
        .{
            .library = "a.dll",
            .name = "g",
        },
        .{
            .library = "b.dll",
            .name = "h",
        },
        .{
            .library = "a.dll",
            .name = "i",
        },
    });
    try testing.expectEqual(@as(usize, 3), libraries.len);
    try testing.expectEqualStrings("a.dll", libraries[0].name);
    try testing.expectEqual(@as(u32, 2), libraries[0].count);
    try testing.expectEqual(@as(u32, 2), libraries[1].first);
    try testing.expectEqual(@as(u32, 3), libraries[2].first);
    try testing.expectEqualStrings("kernel32.dll", os_imports.windows_libraries[0].name);
    try testing.expectEqualStrings("bcryptprimitives.dll", os_imports.windows_libraries[1].name);
}
