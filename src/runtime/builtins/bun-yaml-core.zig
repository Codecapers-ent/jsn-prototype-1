//
// Composes the events of libyaml 0.2.5, built unmodified (build.zig's link_yaml), into the tree of
// plain values Bun.YAML.parse gives: documents, anchors and aliases, merge keys and tags, with the
// plain scalars resolved as src/parsers/yaml.rs of Bun 1.4.5 resolves them. libyaml reads the YAML;
// what is here is the layer above its events, whose functions are ports of the ones in yaml.rs that
// each comment names. This file knows nothing of the runtime.
//

const std = @import("std");
const data_tree = @import("bun-data-tree.zig");
const libyaml = @import("bun-libyaml.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const ParseError = data_tree.ParseError;
const Property = data_tree.Property;
const Tree = data_tree.Tree;
const assert = std.debug.assert;

//
// How many nodes the aliases of a stream may reach, which refuses a document that expands
// exponentially (yaml.rs's MAX_ALIAS_EXPANSION).
//
pub const max_alias_expansion: u64 = 16 * 1024 * 1024;

//
// How many properties merge keys may add in a stream (yaml.rs's MAX_MERGED_PROPERTIES).
//
pub const max_merged_properties: u64 = 1024 * 1024;

//
// What a tag asks of a scalar (yaml.rs's NodeTag).
//
pub const Tag = enum { none, non_specific, bool, int, float, null, str, unknown };

//
// An anchor and the node it names. The name is owned by the list that holds it.
//
pub const Anchor = struct {
    name: []u8,
    node: u32,
};

//
// The state of composing one stream.
//
pub const Composer = struct {
    parser: *libyaml.Parser,
    event: libyaml.Event = .{},

    //
    // The anchors of this document whose nodes are complete.
    //
    anchors: ArrayList(Anchor) = .empty,

    //
    // The anchored collections whose entries are being read, the innermost last. An alias to one of
    // them makes a cycle.
    //
    open: ArrayList(Anchor) = .empty,
    alias_budget: u64 = max_alias_expansion,
    merge_budget: u64 = max_merged_properties,
    stack_floor: usize,
    message: []const u8 = "",
};

//
// Parses a stream into `tree` and returns its root: null for no document, the document's node for
// one, and an array of them for more (YAML::parse). On a syntax error `message` is set to the
// message, which is Bun's for an error of this layer and libyaml's for one it found.
//
pub fn parse(
    gpa: Allocator,
    tree: *Tree,
    source: []const u8,
    stack_floor: usize,
    message: *[]const u8,
) ParseError!u32 {
    var parser: libyaml.Parser = undefined;
    if (libyaml.yaml_parser_initialize(&parser) == 0) {
        return error.OutOfMemory;
    }
    defer libyaml.yaml_parser_delete(&parser);
    libyaml.yaml_parser_set_encoding(&parser, libyaml.utf8_encoding);
    libyaml.yaml_parser_set_input_string(&parser, source.ptr, source.len);
    var composer: Composer = .{ .parser = &parser, .stack_floor = stack_floor };
    defer free_composer(gpa, &composer);
    return compose_stream(gpa, &composer, tree) catch |err| {
        message.* = composer.message;
        return err;
    };
}

//
// Frees what the composer holds.
//
pub fn free_composer(gpa: Allocator, composer: *Composer) void {
    libyaml.yaml_event_delete(&composer.event);
    clear_anchors(gpa, &composer.anchors);
    composer.anchors.deinit(gpa);
    clear_anchors(gpa, &composer.open);
    composer.open.deinit(gpa);
}

//
// Empties a list of anchors, freeing their names.
//
pub fn clear_anchors(gpa: Allocator, anchors: *ArrayList(Anchor)) void {
    for (anchors.items) |anchor| {
        gpa.free(anchor.name);
    }
    anchors.clearRetainingCapacity();
}

//
// Keeps the message of a syntax error and returns the error.
//
pub fn fail(composer: *Composer, message: []const u8) ParseError {
    assert(message.len > 0);
    composer.message = message;
    return error.SyntaxError;
}

//
// Reads the next event into composer.event, freeing the one before it.
//
pub fn next_event(composer: *Composer) ParseError!void {
    libyaml.yaml_event_delete(&composer.event);
    if (libyaml.yaml_parser_parse(composer.parser, &composer.event) != 0) {
        return;
    }
    if (composer.parser.failure == libyaml.memory_error) {
        return error.OutOfMemory;
    }
    const problem = composer.parser.problem orelse "Unable to parse YAML string";
    return fail(composer, std.mem.span(problem));
}

//
// Composes every document of the stream.
//
pub fn compose_stream(gpa: Allocator, composer: *Composer, tree: *Tree) ParseError!u32 {
    var documents: ArrayList(u32) = .empty;
    defer documents.deinit(gpa);
    try next_event(composer);
    while (composer.event.kind != .stream_end) {
        if (composer.event.kind == .document_start) {
            clear_anchors(gpa, &composer.anchors);
            try next_event(composer);
            const root = try compose_node(gpa, composer, tree);
            assert(composer.open.items.len == 0);
            try documents.append(gpa, root);
        }
        try next_event(composer);
    }
    if (documents.items.len == 0) {
        return data_tree.add_node(gpa, tree, .null);
    }
    if (documents.items.len == 1) {
        return documents.items[0];
    }
    const list = try data_tree.add_node(gpa, tree, .{ .array = .empty });
    for (documents.items) |document| {
        try data_tree.add_item(gpa, tree, list, document);
    }
    return list;
}

//
// Composes the node that starts with the current event, and leaves the node's last event current.
//
pub fn compose_node(gpa: Allocator, composer: *Composer, tree: *Tree) ParseError!u32 {
    if (data_tree.stack_is_exhausted(composer.stack_floor)) {
        return error.StackOverflow;
    }
    switch (composer.event.kind) {
        .alias => return resolve_alias(gpa, composer, tree),
        .scalar => {
            const scalar = composer.event.data.scalar;
            const node = try compose_scalar(gpa, tree, &scalar);
            if (scalar.anchor) |name| {
                try bind_anchor(gpa, &composer.anchors, std.mem.span(name), node);
            }
            return node;
        },
        .sequence_start, .mapping_start => return compose_collection(gpa, composer, tree),
        else => unreachable,
    }
}

//
// Names a node, in place of the node the name had before (Parser::bind_anchor).
//
pub fn bind_anchor(
    gpa: Allocator,
    anchors: *ArrayList(Anchor),
    name: []const u8,
    node: u32,
) ParseError!void {
    for (anchors.items) |*anchor| {
        if (std.mem.eql(u8, anchor.name, name)) {
            anchor.node = node;
            return;
        }
    }
    const copy = try gpa.dupe(u8, name);
    errdefer gpa.free(copy);
    try anchors.append(gpa, .{ .name = copy, .node = node });
}

//
// Composes a sequence or a mapping. Its node is made before its entries are read, so an alias in it
// can name it (Parser::parse_collection).
//
pub fn compose_collection(gpa: Allocator, composer: *Composer, tree: *Tree) ParseError!u32 {
    const is_mapping = composer.event.kind == .mapping_start;
    var node: data_tree.Node = .{ .array = .empty };
    if (is_mapping) {
        node = .{ .object = .empty };
    }
    const collection = try data_tree.add_node(gpa, tree, node);
    const anchor = composer.event.data.collection_start.anchor;
    if (anchor) |name| {
        const copy = try gpa.dupe(u8, std.mem.span(name));
        errdefer gpa.free(copy);
        try composer.open.append(gpa, .{ .name = copy, .node = collection });
    }
    try next_event(composer);
    while (composer.event.kind != .sequence_end and composer.event.kind != .mapping_end) {
        const first = try compose_node(gpa, composer, tree);
        try next_event(composer);
        if (is_mapping) {
            const value = try compose_node(gpa, composer, tree);
            try append_entry(gpa, composer, tree, collection, first, value);
            try next_event(composer);
        } else {
            try data_tree.add_item(gpa, tree, collection, first);
        }
    }
    if (anchor != null) {
        const closed = composer.open.pop().?;
        defer gpa.free(closed.name);
        try bind_anchor(gpa, &composer.anchors, closed.name, collection);
    }
    return collection;
}

//
// Returns the node an alias names: the last one bound to the name, or else the innermost collection
// of that name around the alias (Parser::resolve_alias).
//
pub fn resolve_alias(gpa: Allocator, composer: *Composer, tree: *const Tree) ParseError!u32 {
    const name = std.mem.span(composer.event.data.alias.anchor);
    for (composer.anchors.items) |anchor| {
        if (std.mem.eql(u8, anchor.name, name)) {
            try charge_alias_expansion(gpa, composer, tree, anchor.node);
            return anchor.node;
        }
    }
    var index = composer.open.items.len;
    while (index > 0) {
        index -= 1;
        if (std.mem.eql(u8, composer.open.items[index].name, name)) {
            return composer.open.items[index].node;
        }
    }
    return fail(composer, "Unresolved alias");
}

//
// Takes every node reachable from `root` out of the alias budget, once for each path to it, where
// an edge back to a collection on the path counts once (Parser::charge_alias_expansion).
//
pub fn charge_alias_expansion(
    gpa: Allocator,
    composer: *Composer,
    tree: *const Tree,
    root: u32,
) ParseError!void {
    const Visit = struct { node: u32, is_exit: bool };
    var stack: ArrayList(Visit) = .empty;
    defer stack.deinit(gpa);
    var on_path: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer on_path.deinit(gpa);
    try stack.append(gpa, .{ .node = root, .is_exit = false });
    while (stack.pop()) |visit| {
        if (visit.is_exit) {
            _ = on_path.remove(visit.node);
            continue;
        }
        if (composer.alias_budget == 0) {
            return fail(composer, "Excessive aliasing");
        }
        composer.alias_budget -= 1;
        const node = &tree.nodes.items[visit.node];
        if (node.* != .array and node.* != .object) {
            continue;
        }
        const entry = try on_path.getOrPut(gpa, visit.node);
        if (entry.found_existing) {
            continue;
        }
        try stack.append(gpa, .{ .node = visit.node, .is_exit = true });
        if (node.* == .array) {
            for (node.array.items) |item| {
                try stack.append(gpa, .{ .node = item, .is_exit = false });
            }
        } else {
            for (node.object.items) |property| {
                try stack.append(gpa, .{ .node = property.key, .is_exit = false });
                try stack.append(gpa, .{ .node = property.value, .is_exit = false });
            }
        }
    }
}

//
// Adds `key: value` to the mapping `object`. The key `<<` adds the properties of the mapping it has
// as its value, or of each mapping in the sequence it has (Parser::append_entry).
//
pub fn append_entry(
    gpa: Allocator,
    composer: *Composer,
    tree: *Tree,
    object: u32,
    key: u32,
    value: u32,
) ParseError!void {
    const key_node = tree.nodes.items[key];
    const is_merge = key_node == .text and std.mem.eql(u8, key_node.text, "<<");
    const value_node = tree.nodes.items[value];
    if (is_merge and value_node == .object) {
        return merge(gpa, composer, tree, object, value);
    }
    if (is_merge and value_node == .array) {
        try reject_open_source(composer, value);
        for (value_node.array.items) |item| {
            if (tree.nodes.items[item] == .object) {
                try merge(gpa, composer, tree, object, item);
            }
        }
        return;
    }
    try data_tree.add_property(gpa, tree, object, key, value);
}

//
// Refuses to merge from a collection whose entries are not all read
// (Parser::reject_open_merge_source).
//
pub fn reject_open_source(composer: *Composer, node: u32) ParseError!void {
    for (composer.open.items) |open| {
        if (open.node == node) {
            return fail(composer, "Merge key cannot reference an enclosing node");
        }
    }
}

//
// Adds to `object` the properties of `source` whose keys it does not have, the last first
// (MappingProps::merge).
//
pub fn merge(
    gpa: Allocator,
    composer: *Composer,
    tree: *Tree,
    object: u32,
    source: u32,
) ParseError!void {
    try reject_open_source(composer, source);
    const properties = tree.nodes.items[source].object.items;
    var index = properties.len;
    while (index > 0) {
        index -= 1;
        const property = properties[index];
        if (has_key(tree, tree.nodes.items[object].object.items, property.key)) {
            continue;
        }
        if (composer.merge_budget == 0) {
            return error.OutOfMemory;
        }
        composer.merge_budget -= 1;
        try data_tree.add_property(gpa, tree, object, property.key, property.value);
    }
}

//
// Returns whether one of the properties has a key equal to `key`.
//
pub fn has_key(tree: *const Tree, properties: []const Property, key: u32) bool {
    for (properties) |property| {
        if (keys_are_equal(tree, property.key, key)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether two keys are the same value. Collections are equal only when they are one node
// (yaml_merge_key_expr_eql).
//
pub fn keys_are_equal(tree: *const Tree, left: u32, right: u32) bool {
    if (left == right) {
        return true;
    }
    const a = tree.nodes.items[left];
    const b = tree.nodes.items[right];
    return switch (a) {
        .null => b == .null,
        .boolean => |value| b == .boolean and b.boolean == value,
        .number => |value| b == .number and b.number == value,
        .text => |value| b == .text and std.mem.eql(u8, b.text, value),
        .array, .object => false,
    };
}

//
// Returns what the tag of a scalar asks of it (Parser::shorthand_to_tag). libyaml gives a tag with
// its handle resolved.
//
pub fn tag_of(tag: ?[*:0]const u8) Tag {
    const text = std.mem.span(tag orelse return .none);
    if (std.mem.eql(u8, text, "!")) {
        return .non_specific;
    }
    const prefix = "tag:yaml.org,2002:";
    if (!std.mem.startsWith(u8, text, prefix)) {
        return .unknown;
    }
    const name = text[prefix.len..];
    const known = [_]Tag{ .bool, .int, .float, .null, .str };
    for (known) |candidate| {
        if (std.mem.eql(u8, name, @tagName(candidate))) {
            return candidate;
        }
    }
    return .unknown;
}

//
// Adds the node of a scalar: the value a plain one resolves to, when its tag allows that value, and
// otherwise its text (ScalarResolverCtx::resolve and done, NodeTag::resolve_null).
//
pub fn compose_scalar(
    gpa: Allocator,
    tree: *Tree,
    scalar: *const libyaml.ScalarData,
) ParseError!u32 {
    const text = scalar.value[0..scalar.length];
    const tag = tag_of(scalar.tag);
    if (scalar.style != libyaml.plain_style) {
        return data_tree.add_text(gpa, tree, text);
    }
    if (text.len == 0) {
        if (tag == .non_specific or tag == .str) {
            return data_tree.add_text(gpa, tree, text);
        }
        return data_tree.add_node(gpa, tree, .null);
    }
    const resolved = resolve_plain(text) orelse {
        return data_tree.add_text(gpa, tree, text);
    };
    const is_allowed = switch (tag) {
        .none => true,
        .bool => resolved == .boolean,
        .int, .float => resolved == .number,
        .null => resolved == .null,
        .non_specific, .str, .unknown => false,
    };
    if (!is_allowed) {
        return data_tree.add_text(gpa, tree, text);
    }
    return data_tree.add_node(gpa, tree, resolved);
}

//
// The words that resolve to a value (Parser::scan_plain_scalar and the signless part of
// ScalarResolverCtx::try_resolve_number).
//
pub const words = [_]struct { text: []const u8, node: data_tree.Node }{
    .{ .text = "null", .node = .null },
    .{ .text = "Null", .node = .null },
    .{ .text = "NULL", .node = .null },
    .{ .text = "~", .node = .null },
    .{ .text = "true", .node = .{ .boolean = true } },
    .{ .text = "True", .node = .{ .boolean = true } },
    .{ .text = "TRUE", .node = .{ .boolean = true } },
    .{ .text = "false", .node = .{ .boolean = false } },
    .{ .text = "False", .node = .{ .boolean = false } },
    .{ .text = "FALSE", .node = .{ .boolean = false } },
    .{ .text = ".nan", .node = .{ .number = std.math.nan(f64) } },
    .{ .text = ".NaN", .node = .{ .number = std.math.nan(f64) } },
    .{ .text = ".NAN", .node = .{ .number = std.math.nan(f64) } },
};

//
// Returns the value the whole of a plain scalar resolves to, or null when it is a string. Bun
// resolves a scalar as it scans it and takes the value only when nothing follows it, which a test
// of the whole text is too.
//
pub fn resolve_plain(text: []const u8) ?data_tree.Node {
    assert(text.len > 0);
    for (words) |word| {
        if (std.mem.eql(u8, text, word.text)) {
            return word.node;
        }
    }
    var unsigned = text;
    if (text[0] == '-' or text[0] == '+') {
        unsigned = text[1..];
    }
    var value = resolve_infinity(unsigned) orelse resolve_number(unsigned) orelse {
        return null;
    };
    if (text[0] == '-') {
        value = -value;
    }
    return .{ .number = value };
}

//
// Returns infinity for a word of it.
//
pub fn resolve_infinity(text: []const u8) ?f64 {
    const names = [_][]const u8{ ".inf", ".Inf", ".INF" };
    for (names) |name| {
        if (std.mem.eql(u8, text, name)) {
            return std.math.inf(f64);
        }
    }
    return null;
}

//
// Returns the value of an unsigned number, or null when the text is not all a number
// (ScalarResolverCtx::try_resolve_number). A number with a radix has 0x or 0o before its digits.
//
pub fn resolve_number(text: []const u8) ?f64 {
    if (is_core_schema_number(text)) {
        return std.fmt.parseFloat(f64, text) catch null;
    }
    const has_radix = std.mem.startsWith(u8, text, "0x") or std.mem.startsWith(u8, text, "0o");
    if (!has_radix or std.mem.indexOfScalar(u8, text, '_') != null) {
        return null;
    }
    const value = std.fmt.parseUnsigned(u64, text, 0) catch return null;
    return @floatFromInt(value);
}

//
// Returns where the decimal digits at `start` end.
//
pub fn end_of_digits(text: []const u8, start: usize) usize {
    var index = start;
    while (index < text.len and std.ascii.isDigit(text[index])) {
        index += 1;
    }
    return index;
}

//
// Returns whether the text is `( \. [0-9]+ | [0-9]+ ( \. [0-9]* )? ) ( [eE] [-+]? [0-9]+ )?`, the
// unsigned number of the YAML core schema (is_core_schema_number).
//
pub fn is_core_schema_number(text: []const u8) bool {
    var index: usize = 0;
    if (index < text.len and text[index] == '.') {
        index = end_of_digits(text, 1);
        if (index == 1) {
            return false;
        }
    } else {
        index = end_of_digits(text, 0);
        if (index == 0) {
            return false;
        }
        if (index < text.len and text[index] == '.') {
            index = end_of_digits(text, index + 1);
        }
    }
    if (index < text.len and (text[index] == 'e' or text[index] == 'E')) {
        index += 1;
        if (index < text.len and (text[index] == '+' or text[index] == '-')) {
            index += 1;
        }
        const end = end_of_digits(text, index);
        if (end == index) {
            return false;
        }
        index = end;
    }
    return index == text.len;
}

test {
    _ = @import("bun-yaml-core.test.zig");
}
