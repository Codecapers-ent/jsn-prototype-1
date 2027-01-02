//
// Tests bun-jsonc-core.zig: documents with comments, trailing commas and the other forms Bun
// accepts, and the messages Bun 1.4.5 gives for documents it refuses.
//

const std = @import("std");
const core = @import("bun-jsonc-core.zig");
const data_tree = @import("bun-data-tree.zig");

const testing = std.testing;

//
// Checks that `source` parses to the tree written as `expected`.
//
fn expect_tree(source: []const u8, expected: []const u8) !void {
    const gpa = testing.allocator;
    var tree: data_tree.Tree = .{};
    defer data_tree.free_tree(gpa, &tree);
    var message: []u8 = &.{};
    defer gpa.free(message);
    const root = try core.parse(gpa, &tree, source, 0, &message);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try data_tree.write_json(gpa, &tree, root, &out);
    try testing.expectEqualStrings(expected, out.items);
}

//
// Checks that `source` is refused with `expected` as the message.
//
fn expect_refused(source: []const u8, expected: []const u8) !void {
    const gpa = testing.allocator;
    var tree: data_tree.Tree = .{};
    defer data_tree.free_tree(gpa, &tree);
    var message: []u8 = &.{};
    defer gpa.free(message);
    try testing.expectError(error.SyntaxError, core.parse(gpa, &tree, source, 0, &message));
    try testing.expectEqualStrings(expected, message);
}

test "JSONC reads comments, trailing commas, single quotes and JavaScript's numbers" {
    try expect_tree("{\"a\": 1, // comment\n \"b\": [2,],}", "{\"a\":1,\"b\":[2]}");
    try expect_tree("/* c */ {'a': null}", "{\"a\":null}");
    try expect_tree("[01, 1_000, 0x1F, 0b11, 08, .5, -  5]", "[1,1000,31,3,8,0.5,-5]");
    try expect_tree("[\"\\u0041\\n\\x42\", \\u0074rue]", "[\"A\\nB\",true]");
    try expect_tree("1 2", "1");
}

test "JSONC refuses a malformed document with Bun's message" {
    try expect_refused("{", "Expected \"}\" but found end of file");
    try expect_refused("[1 2]", "Expected \",\" but found \"2\"");
    try expect_refused("{a:1}", "Expected string but found \"a\"");
    try expect_refused("[1,,2]", "Unexpected ,");
    try expect_refused("/* x", "Expected \"*/\" to terminate multi-line comment");
    try expect_refused("[1;2]", "Unsupported syntax: Semicolons are not allowed in JSON");
    try expect_refused("\"a", "Unterminated string literal");
    try expect_refused("1__0", "Syntax Error");
    try expect_refused("// c\n", "Unexpected end of file");
}
