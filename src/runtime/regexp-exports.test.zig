//
// Tests for regexp-exports.zig.
//

const std = @import("std");
const regexp_exports = @import("regexp-exports.zig");

const testing = std.testing;

test "split_literal separates the pattern from the flags at the last slash" {
    const plain = regexp_exports.split_literal("/a+b/gi");
    try testing.expectEqualStrings("a+b", plain.pattern);
    try testing.expectEqualStrings("gi", plain.flags);
    const slashed = regexp_exports.split_literal("/a\\/b[/]/");
    try testing.expectEqualStrings("a\\/b[/]", slashed.pattern);
    try testing.expectEqualStrings("", slashed.flags);
}
