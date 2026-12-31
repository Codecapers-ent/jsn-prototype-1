//
// Tests syntax-tree.zig: that a tree starts empty, keeps the nodes, lists and strings added to it
// where the indexes and references it returns say, empties for the next item while keeping its
// memory, and frees everything whichever allocation fails.
//

const std = @import("std");
const syntax_tree = @import("syntax-tree.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const Allocator = std.mem.Allocator;
const Node = syntax_tree.Node;
const NodeIndex = syntax_tree.NodeIndex;
const Tree = syntax_tree.Tree;

//
// Builds a node of `data` at line 1, column `column`.
//
fn test_node(column: u64, data: syntax_tree.Data) Node {
    return .{
        .location = .{
            .line = 1,
            .column = column,
        },
        .is_parenthesized = false,
        .data = data,
    };
}

//
// Checks init_tree sets up a tree with no nodes, lists or strings.
//
test "init_tree sets up an empty tree" {
    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    try expectEqual(0, tree.nodes.items.len);
    try expectEqual(0, tree.extra.items.len);
    try expectEqual(0, tree.strings.items.len);
}

//
// Checks deinit_tree frees a tree that holds nodes, lists and strings, which the testing
// allocator reports as a leak otherwise.
//
test "deinit_tree frees every list of the tree" {
    const gpa = std.testing.allocator;
    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    _ = try syntax_tree.add_node(gpa, &tree, test_node(1, .this_expression));
    _ = try syntax_tree.add_node_list(gpa, &tree, &.{0});
    _ = try syntax_tree.add_string(gpa, &tree, "name");
    syntax_tree.deinit_tree(gpa, &tree);
}

//
// Checks add_node returns the index of each node in the order added, and node_at returns the node
// at that index with its location, parentheses and data.
//
test "add_node and node_at keep each node at its index" {
    const gpa = std.testing.allocator;
    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    const first = try syntax_tree.add_node(gpa, &tree, test_node(3, .null_literal));
    var parenthesized = test_node(7, .{
        .boolean_literal = true,
    });
    parenthesized.is_parenthesized = true;
    const second = try syntax_tree.add_node(gpa, &tree, parenthesized);
    try expectEqual(0, first);
    try expectEqual(1, second);

    const first_node = syntax_tree.node_at(&tree, first);
    try expectEqual(3, first_node.location.column);
    try expectEqual(false, first_node.is_parenthesized);
    try expectEqual(.null_literal, std.meta.activeTag(first_node.data));
    const second_node = syntax_tree.node_at(&tree, second);
    try expectEqual(7, second_node.location.column);
    try expectEqual(true, second_node.is_parenthesized);
    try expectEqual(true, second_node.data.boolean_literal);
}

//
// Checks add_node_list keeps each list's indexes one after another, and node_list_items returns
// each list's own indexes, an empty list included.
//
test "add_node_list and node_list_items keep each list's indexes" {
    const gpa = std.testing.allocator;
    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    const first = try syntax_tree.add_node_list(gpa, &tree, &.{ 4, 5, 6 });
    const empty = try syntax_tree.add_node_list(gpa, &tree, &.{});
    const second = try syntax_tree.add_node_list(gpa, &tree, &.{9});
    try expectEqual(0, first.start);
    try expectEqual(3, first.count);
    try expectEqual(3, empty.start);
    try expectEqual(0, empty.count);
    try expectEqual(3, second.start);
    try expectEqual(1, second.count);
    try expectEqualSlices(NodeIndex, &.{ 4, 5, 6 }, syntax_tree.node_list_items(&tree, first));
    try expectEqualSlices(NodeIndex, &.{}, syntax_tree.node_list_items(&tree, empty));
    try expectEqualSlices(NodeIndex, &.{9}, syntax_tree.node_list_items(&tree, second));
    try expectEqualSlices(
        NodeIndex,
        &.{},
        syntax_tree.node_list_items(&tree, syntax_tree.empty_node_list),
    );
}

//
// Checks add_string keeps a copy of each string, so the caller's bytes can change, and
// string_bytes returns each one's own bytes, an empty string included.
//
test "add_string and string_bytes keep a copy of each string" {
    const gpa = std.testing.allocator;
    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    var source = "café".*;
    const first = try syntax_tree.add_string(gpa, &tree, &source);
    const empty = try syntax_tree.add_string(gpa, &tree, "");
    const second = try syntax_tree.add_string(gpa, &tree, "\xed\xa0\x80");
    source[0] = 'X';
    try expectEqual(0, first.start);
    try expectEqual(5, first.length);
    try expectEqual(5, empty.start);
    try expectEqual(0, empty.length);
    try expectEqual(5, second.start);
    try expectEqualStrings("café", syntax_tree.string_bytes(&tree, first));
    try expectEqualStrings("", syntax_tree.string_bytes(&tree, empty));
    try expectEqualStrings("\xed\xa0\x80", syntax_tree.string_bytes(&tree, second));
}

//
// Checks clear_tree empties the tree and keeps its memory, so the next item's nodes start at
// index 0 again without new allocations.
//
//
// Checks request_attributes gives the attributes in the order of their keys, whether a key is a
// name or a string, frees what it made when it runs out of memory, and that type_attribute finds
// the type.
//
test "request_attributes sorts import attributes by key" {
    const gpa = std.testing.allocator;
    const Example = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var tree: Tree = undefined;
            syntax_tree.init_tree(&tree);
            defer syntax_tree.deinit_tree(allocator, &tree);
            const place: @FieldType(Node, "location") = .{
                .line = 1,
                .column = 1,
            };
            const type_key = try syntax_tree.add_string(allocator, &tree, "type");
            const type_text = try syntax_tree.add_string(allocator, &tree, "json");
            const mode_key = try syntax_tree.add_string(allocator, &tree, "mode");
            const mode_text = try syntax_tree.add_string(allocator, &tree, "fast");
            const type_attribute = try syntax_tree.add_node(allocator, &tree, .{
                .location = place,
                .is_parenthesized = false,
                .data = .{ .import_attribute = .{
                    .key = try syntax_tree.add_node(allocator, &tree, .{
                        .location = place,
                        .is_parenthesized = false,
                        .data = .{ .identifier = type_key },
                    }),
                    .value = try syntax_tree.add_node(allocator, &tree, .{
                        .location = place,
                        .is_parenthesized = false,
                        .data = .{ .string_literal = type_text },
                    }),
                } },
            });
            const mode_attribute = try syntax_tree.add_node(allocator, &tree, .{
                .location = place,
                .is_parenthesized = false,
                .data = .{ .import_attribute = .{
                    .key = try syntax_tree.add_node(allocator, &tree, .{
                        .location = place,
                        .is_parenthesized = false,
                        .data = .{ .string_literal = mode_key },
                    }),
                    .value = try syntax_tree.add_node(allocator, &tree, .{
                        .location = place,
                        .is_parenthesized = false,
                        .data = .{ .string_literal = mode_text },
                    }),
                } },
            });
            const list = try syntax_tree.add_node_list(allocator, &tree, &.{ type_attribute, mode_attribute });
            const attributes = try syntax_tree.request_attributes(allocator, &tree, list);
            defer allocator.free(attributes);
            try expectEqual(@as(usize, 2), attributes.len);
            try std.testing.expectEqualStrings("mode", attributes[0].key);
            try std.testing.expectEqualStrings("fast", attributes[0].value);
            try std.testing.expectEqualStrings("json", syntax_tree.type_attribute(attributes).?);
            try std.testing.expect(syntax_tree.type_attribute(attributes[0..1]) == null);
        }
    };
    try std.testing.checkAllAllocationFailures(gpa, Example.run, .{});
}

test "clear_tree empties the tree and keeps its memory" {
    const gpa = std.testing.allocator;
    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    _ = try syntax_tree.add_node(gpa, &tree, test_node(1, .super));
    _ = try syntax_tree.add_node_list(gpa, &tree, &.{ 0, 0 });
    _ = try syntax_tree.add_string(gpa, &tree, "abc");
    const node_capacity = tree.nodes.capacity;
    const extra_capacity = tree.extra.capacity;
    const string_capacity = tree.strings.capacity;
    syntax_tree.clear_tree(&tree);
    try expectEqual(0, tree.nodes.items.len);
    try expectEqual(0, tree.extra.items.len);
    try expectEqual(0, tree.strings.items.len);
    try expectEqual(node_capacity, tree.nodes.capacity);
    try expectEqual(extra_capacity, tree.extra.capacity);
    try expectEqual(string_capacity, tree.strings.capacity);
    try expectEqual(0, try syntax_tree.add_node(gpa, &tree, test_node(2, .super)));
}

//
// Adds a node, a list and a string with the allocator checkAllAllocationFailures gives, then
// frees the tree.
//
fn add_everything(gpa: Allocator) !void {
    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    const index = try syntax_tree.add_node(gpa, &tree, test_node(1, .empty_statement));
    _ = try syntax_tree.add_node_list(gpa, &tree, &.{ index, index });
    _ = try syntax_tree.add_string(gpa, &tree, "name");
}

//
// Checks add_node, add_node_list and add_string return error.OutOfMemory and leave the tree
// freeable whichever allocation fails.
//
test "the add functions free everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, add_everything, .{});
}
