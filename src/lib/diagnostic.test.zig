//
// Tests source_location: that it counts lines and columns from 1 and starts a new line after
// each line feed.
//

const std = @import("std");
const diagnostic = @import("diagnostic.zig");

const expectEqual = std.testing.expectEqual;

//
// Checks the first byte of the source is line 1, column 1.
//
test "source_location puts offset 0 at line 1 column 1" {
    const location = diagnostic.source_location("abc", 0);
    try expectEqual(1, location.line);
    try expectEqual(1, location.column);
}

//
// Checks a byte within the first line counts its column from 1.
//
test "source_location counts columns within a line" {
    const location = diagnostic.source_location("abc", 2);
    try expectEqual(1, location.line);
    try expectEqual(3, location.column);
}

//
// Checks each line feed before the offset starts a new line at column 1.
//
test "source_location starts a new line after each line feed" {
    const source = "ab\ncd\nef";
    const location = diagnostic.source_location(source, 7);
    try expectEqual(3, location.line);
    try expectEqual(2, location.column);
}

//
// Checks an offset equal to the source length points just past the last byte.
//
test "source_location accepts the offset at the end of the source" {
    const location = diagnostic.source_location("ab\n", 3);
    try expectEqual(2, location.line);
    try expectEqual(1, location.column);
}
