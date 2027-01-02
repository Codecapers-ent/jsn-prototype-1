//
// The tree of plain values that Bun's text formats (YAML, JSON5 and JSONC) are parsed into, before
// any JavaScript value is made: null, booleans, numbers, UTF-8 texts, arrays and objects. A node is
// named by its index, so two places can share one collection, as a YAML alias shares its anchor's.
// The parsers fill a tree and bun-data-values.zig turns it into JavaScript values. This file knows
// nothing of the runtime.
//

const std = @import("std");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const assert = std.debug.assert;

//
// What a parser fails with. A syntax error has its message in the parser's own state.
//
pub const ParseError = error{ OutOfMemory, StackOverflow, SyntaxError };

//
// One `key: value` of an object, as the indexes of the two nodes.
//
pub const Property = struct {
    key: u32,
    value: u32,
};

//
// A value: a leaf, or a collection of the indexes of other nodes. The tree owns the texts.
//
pub const Node = union(enum) {
    null,
    boolean: bool,
    number: f64,
    text: []u8,
    array: ArrayList(u32),
    object: ArrayList(Property),
};

//
// Every node of a document.
//
pub const Tree = struct {
    nodes: ArrayList(Node) = .empty,
};

//
// Frees a tree with every text and collection in it.
//
pub fn free_tree(gpa: Allocator, tree: *Tree) void {
    for (tree.nodes.items) |*node| {
        switch (node.*) {
            .null, .boolean, .number => {},
            .text => |text| gpa.free(text),
            .array => |*items| items.deinit(gpa),
            .object => |*properties| properties.deinit(gpa),
        }
    }
    tree.nodes.deinit(gpa);
    tree.* = .{};
}

//
// Adds a node and returns its index. The tree takes what the node owns only when this succeeds.
//
pub fn add_node(gpa: Allocator, tree: *Tree, node: Node) Allocator.Error!u32 {
    const index: u32 = @intCast(tree.nodes.items.len);
    try tree.nodes.append(gpa, node);
    assert(tree.nodes.items.len == @as(usize, index) + 1);
    return index;
}

//
// Adds a text node with a copy of `text`.
//
pub fn add_text(gpa: Allocator, tree: *Tree, text: []const u8) Allocator.Error!u32 {
    const copy = try gpa.dupe(u8, text);
    errdefer gpa.free(copy);
    return add_node(gpa, tree, .{ .text = copy });
}

//
// Adds the node `item` to the array node `array`.
//
pub fn add_item(gpa: Allocator, tree: *Tree, array: u32, item: u32) Allocator.Error!void {
    assert(item < tree.nodes.items.len);
    try tree.nodes.items[array].array.append(gpa, item);
}

//
// Adds the property `key: value` to the object node `object`.
//
pub fn add_property(
    gpa: Allocator,
    tree: *Tree,
    object: u32,
    key: u32,
    value: u32,
) Allocator.Error!void {
    assert(key < tree.nodes.items.len);
    assert(value < tree.nodes.items.len);
    try tree.nodes.items[object].object.append(gpa, .{ .key = key, .value = value });
}

//
// Returns whether the stack has run down to `stack_floor`, the lowest address a recursive parser
// may reach. Zero means no limit, as the unit tests have it.
//
pub fn stack_is_exhausted(stack_floor: usize) bool {
    return @frameAddress() < stack_floor;
}

//
// Writes a node as JSON text, for the unit tests of the parsers. A number JSON has no form for is
// written as Zig writes it.
//
pub fn write_json(gpa: Allocator, tree: *const Tree, index: u32, out: *ArrayList(u8)) !void {
    switch (tree.nodes.items[index]) {
        .null => try out.appendSlice(gpa, "null"),
        .boolean => |value| try out.print(gpa, "{}", .{value}),
        .number => |value| try out.print(gpa, "{d}", .{value}),
        .text => |text| try out.print(gpa, "\"{f}\"", .{std.zig.fmtString(text)}),
        .array => |items| {
            try out.append(gpa, '[');
            for (items.items, 0..) |item, position| {
                if (position > 0) {
                    try out.append(gpa, ',');
                }
                try write_json(gpa, tree, item, out);
            }
            try out.append(gpa, ']');
        },
        .object => |properties| {
            try out.append(gpa, '{');
            for (properties.items, 0..) |property, position| {
                if (position > 0) {
                    try out.append(gpa, ',');
                }
                try write_json(gpa, tree, property.key, out);
                try out.append(gpa, ':');
                try write_json(gpa, tree, property.value, out);
            }
            try out.append(gpa, '}');
        },
    }
}
