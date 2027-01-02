//
// Tests bun-json5-core.zig: documents with what JSON5 adds to JSON, and the messages Bun 1.4.5
// gives for documents it refuses.
//

const std = @import("std");
const core = @import("bun-json5-core.zig");
const data_tree = @import("bun-data-tree.zig");

const testing = std.testing;

//
// Checks that `source` parses to the tree written as `expected`.
//
fn expect_tree(source: []const u8, expected: []const u8) !void {
    const gpa = testing.allocator;
    var tree: data_tree.Tree = .{};
    defer data_tree.free_tree(gpa, &tree);
    var message: []const u8 = "";
    const root = core.parse(gpa, &tree, source, 0, &message) catch |err| {
        std.debug.print("{s}: {s}\n", .{ source, message });
        return err;
    };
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
    var message: []const u8 = "";
    try testing.expectError(error.SyntaxError, core.parse(gpa, &tree, source, 0, &message));
    try testing.expectEqualStrings(expected, message);
}

test "JSON5 reads comments, unquoted keys, both quotes, trailing commas and every number form" {
    try expect_tree(
        "{a: 'x', b: [1, .5, 0x10,], /* c */ c: 2}",
        "{\"a\":\"x\",\"b\":[1,0.5,16],\"c\":2}",
    );
    try expect_tree(
        "// c\n[+1, -2., 1e3, Infinity, -Infinity, null, true]",
        "[1,-2,1000,inf,-inf,null,true]",
    );
    try expect_tree(
        "{$_1: 1, 'q\\'': \"a\\\nb\", \\u0061b: 3}",
        "{\"$_1\":1,\"q'\":\"ab\",\"ab\":3}",
    );
    try expect_tree("'\\x41\\u0042\\uD83D\\uDE00\\v\\0'", "\"AB\\xf0\\x9f\\x98\\x80\\x0b\\x00\"");
    try expect_tree("{true: 1, null: 2, \xc3\xa9: 3}", "{true:1,null:2,\"\\xc3\\xa9\":3}");
}

test "JSON5 refuses a malformed document with Bun's message" {
    try expect_refused("", "Unexpected end of input");
    try expect_refused("{a", "Expected ':' after object key");
    try expect_refused("{a: 1", "Unterminated object");
    try expect_refused("[1 2]", "Expected ','");
    try expect_refused("[1}", "Expected ']'");
    try expect_refused("010", "Leading zeros are not allowed in JSON5");
    try expect_refused("'a\nb'", "Unterminated string");
    try expect_refused("'\\1'", "Octal escape sequences are not allowed in JSON5");
    try expect_refused("/* a", "Unterminated multi-line comment");
    try expect_refused("1 2", "Unexpected token after JSON5 value");
    try expect_refused("[+", "Unexpected token");
    try expect_refused("{1: 2}", "Invalid identifier start character");
}

test "JSON5 stops at the lowest stack address it is given" {
    const gpa = testing.allocator;
    var tree: data_tree.Tree = .{};
    defer data_tree.free_tree(gpa, &tree);
    var message: []const u8 = "";
    const result = core.parse(gpa, &tree, "[1]", std.math.maxInt(usize), &message);
    try testing.expectError(error.StackOverflow, result);
}
