//
// Tests bun-yaml-core.zig against results of Bun 1.4.5: collections, block scalars, anchors, merge
// keys, tags and the resolution of plain scalars.
//

const std = @import("std");
const core = @import("bun-yaml-core.zig");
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
    var message: []const u8 = "";
    try testing.expectError(error.SyntaxError, core.parse(gpa, &tree, source, 0, &message));
    try testing.expectEqualStrings(expected, message);
}

test "YAML composes collections, block scalars and documents" {
    try expect_tree(
        "a: 1\nb:\n  - x\n  - {c: true}\nd: |\n  line\n  two\ne: ~\n",
        "{\"a\":1,\"b\":[\"x\",{\"c\":true}],\"d\":\"line\\ntwo\\n\",\"e\":null}",
    );
    try expect_tree("", "null");
    try expect_tree("--- a\n--- b\n", "[\"a\",\"b\"]");
    try expect_tree("1: a\ntrue: b\n", "{1:\"a\",true:\"b\"}");
}

test "YAML resolves plain scalars by the core schema as Bun does" {
    try expect_tree(
        "[1.5, .5, 5., +1, 0x1F, -0x1F, 0o17, 017, 1E-2]",
        "[1.5,0.5,5,1,31,-31,15,17,0.01]",
    );
    try expect_tree(
        "[0b11, 1_000, 1e, 0x, 12:30, 1.2.3, yes]",
        "[\"0b11\",\"1_000\",\"1e\",\"0x\",\"12:30\",\"1.2.3\",\"yes\"]",
    );
    try expect_tree(
        "[.inf, -.Inf, .NaN, -.nan, Null, ~, TRUE]",
        "[inf,-inf,nan,\"-.nan\",null,null,true]",
    );
    try expect_tree(
        "[!!str 5, !!int 5, !!int '5', !!bool 1, !x 5, !!str ]",
        "[\"5\",5,\"5\",\"1\",\"5\",\"\"]",
    );
}

test "YAML shares anchored nodes and merges mappings" {
    try expect_tree("x: &a {b: 1}\ny: *a", "{\"x\":{\"b\":1},\"y\":{\"b\":1}}");
    try expect_tree(
        "d: &d {a: 1, b: 2}\ne: {<<: [*d, {c: 3, a: 9}], f: 4}",
        "{\"d\":{\"a\":1,\"b\":2},\"e\":{\"b\":2,\"a\":1,\"c\":3,\"f\":4}}",
    );
    try expect_refused("x: *nope", "Unresolved alias");
    try expect_refused("&a {<<: *a}", "Merge key cannot reference an enclosing node");
}

test "YAML refuses an alias bomb and a malformed document" {
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    try source.appendSlice(testing.allocator, "- &l0 [x, x, x, x, x, x, x, x, x, x]\n");
    for (1..10) |level| {
        try source.print(testing.allocator, "- &l{d} [", .{level});
        for (0..9) |_| {
            try source.print(testing.allocator, "*l{d}, ", .{level - 1});
        }
        try source.print(testing.allocator, "*l{d}]\n", .{level - 1});
    }
    try expect_refused(source.items, "Excessive aliasing");
    try expect_refused("a: [1", "did not find expected ',' or ']'");
}
