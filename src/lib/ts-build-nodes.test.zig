//
// Tests ts-build-nodes.zig: each builder is called on a parser set up on a short source, so the
// tree and the parser's scratch stack are in place, and the node it builds is compared, in a
// compact text form, with the tree of the JavaScript it stands for. The recording of references
// is checked by reading identifiers with parse_identifier_reference. The builders are also run
// under checkAllAllocationFailures.
//

const std = @import("std");
const build_nodes = @import("ts-build-nodes.zig");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Allocator = std.mem.Allocator;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const Parser = parser_module.Parser;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const StringReference = syntax_tree.StringReference;
const Tree = syntax_tree.Tree;
const Tokenizer = tokenizer_module.Tokenizer;

//
// A parser reading a source in memory three bytes at a time, with the stream, tokenizer, tree and
// diagnostic it uses, so a test can set one up in two lines. It must not move once set up.
//
const TestParser = struct {
    buffer: [8]u8,
    chunked_reader: ChunkedReader,
    tokenizer: Tokenizer,
    tree: Tree,
    diagnostic: Diagnostic,
    parser: Parser,
};

//
// Takes no note of a module request, as the parser's listener in these tests.
//
fn ignore_module_request(
    context: *anyopaque,
    gpa: Allocator,
    specifier: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
    location: SourceLocation,
) Allocator.Error!void {
    _ = context;
    _ = gpa;
    _ = specifier;
    _ = location;
    _ = attributes;
}

//
// Sets up `test_parser` to read `source`, at its first token. The caller frees it with
// deinit_test_parser.
//
fn init_test_parser(gpa: Allocator, test_parser: *TestParser, source: []const u8) !void {
    chunked_reader_module.init_chunked_reader(
        &test_parser.chunked_reader,
        source,
        &test_parser.buffer,
        .{
            .chunk_size = 3,
        },
    );
    tokenizer_module.init_tokenizer(&test_parser.tokenizer, &test_parser.chunked_reader.interface);
    errdefer tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);
    syntax_tree.init_tree(&test_parser.tree);
    errdefer syntax_tree.deinit_tree(gpa, &test_parser.tree);
    test_parser.diagnostic = .{
        .location = .{
            .line = 1,
            .column = 1,
        },
        .message = "",
    };
    try parser_module.init_parser(
        gpa,
        &test_parser.parser,
        &test_parser.tokenizer,
        &test_parser.tree,
        &test_parser.diagnostic,
        .{
            .context = test_parser,
            .on_module_request = ignore_module_request,
        },
    );
}

//
// Frees what init_test_parser set up.
//
fn deinit_test_parser(gpa: Allocator, test_parser: *TestParser) void {
    parser_module.deinit_parser(gpa, &test_parser.parser);
    syntax_tree.deinit_tree(gpa, &test_parser.tree);
    tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);
}

//
// Writes the node at `index` and its children in a compact form: the node type, then its fields
// in braces, a list in square brackets, a name or value after a colon and a flag as its name.
//
fn dump_node(
    writer: *std.Io.Writer,
    tree: *const Tree,
    index: NodeIndex,
) std.Io.Writer.Error!void {
    const node = syntax_tree.node_at(tree, index);
    switch (node.data) {
        inline else => |payload, tag| {
            try writer.writeAll(@tagName(tag));
            try dump_value(writer, tree, payload);
        },
    }
}

//
// Writes `value`, a node's data or a field of it, for dump_node.
//
fn dump_value(
    writer: *std.Io.Writer,
    tree: *const Tree,
    value: anytype,
) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    if (T == void) {
        return;
    }
    if (T == NodeIndex) {
        try writer.writeAll("(");
        try dump_node(writer, tree, value);
        try writer.writeAll(")");
        return;
    }
    if (T == ?NodeIndex) {
        if (value) |child| {
            try dump_value(writer, tree, child);
        }
        return;
    }
    if (T == NodeList) {
        try writer.writeAll("[");
        for (syntax_tree.node_list_items(tree, value), 0..) |item, position| {
            if (position > 0) {
                try writer.writeAll(" ");
            }
            try dump_node(writer, tree, item);
        }
        try writer.writeAll("]");
        return;
    }
    if (T == StringReference) {
        try writer.print(":{s}", .{syntax_tree.string_bytes(tree, value)});
        return;
    }
    if (T == bool) {
        try writer.print(":{}", .{value});
        return;
    }
    const info = @typeInfo(T).@"struct";
    try writer.writeAll("{");
    inline for (info.fields) |field| {
        // The byte offsets of the source text are no nodes.
        if (comptime std.mem.startsWith(u8, field.name, "source_")) {
            continue;
        }
        try dump_field(writer, tree, field.name, @field(value, field.name));
    }
    try writer.writeAll(" }");
}

//
// Writes the field `name` of a node's data, holding `value`, for dump_value: a child node or list
// after `name=`, a set flag as its name, a name after `name:` and an enum after `name=`. A
// missing child, a flag that is not set and a location write nothing.
//
fn dump_field(
    writer: *std.Io.Writer,
    tree: *const Tree,
    name: []const u8,
    value: anytype,
) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    if (T == NodeIndex) {
        try writer.print(" {s}=", .{name});
        try dump_node(writer, tree, value);
        return;
    }
    if (T == ?NodeIndex) {
        if (value) |child| {
            try writer.print(" {s}=", .{name});
            try dump_node(writer, tree, child);
        }
        return;
    }
    if (T == NodeList) {
        try writer.print(" {s}=", .{name});
        try dump_value(writer, tree, value);
        return;
    }
    if (T == bool) {
        if (value) {
            try writer.print(" {s}", .{name});
        }
        return;
    }
    if (T == StringReference) {
        try writer.print(" {s}:{s}", .{ name, syntax_tree.string_bytes(tree, value) });
        return;
    }
    if (T == ?StringReference) {
        if (value) |reference| {
            try writer.print(" {s}:{s}", .{ name, syntax_tree.string_bytes(tree, reference) });
        }
        return;
    }
    if (@typeInfo(T) == .@"enum") {
        try writer.print(" {s}={s}", .{ name, @tagName(value) });
    }
}

//
// Checks that the node at `index` dumps as `expected`.
//
fn expect_tree(test_parser: *TestParser, index: NodeIndex, expected: []const u8) !void {
    var buffer: [8192]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try dump_node(&writer, &test_parser.tree, index);
    try expectEqualStrings(expected, writer.buffered());
}

//
// Checks that the diagnostic points at `line` and `column`.
//
fn expect_location(test_parser: *const TestParser, line: u64, column: u64) !void {
    try expectEqual(line, test_parser.diagnostic.location.line);
    try expectEqual(column, test_parser.diagnostic.location.column);
}

//
// The location the builders are given in these tests.
//
const here: SourceLocation = .{
    .line = 1,
    .column = 1,
};

//
// Adds `text` to the test parser's tree and returns its reference.
//
fn add(gpa: Allocator, test_parser: *TestParser, text: []const u8) !StringReference {
    return syntax_tree.add_string(gpa, &test_parser.tree, text);
}

test "build_identifier, build_string_literal and build_numeric_literal build leaves" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const name = try add(gpa, &test_parser, "E");
    const identifier = try build_nodes.build_identifier(gpa, parser, here, name);
    try expect_tree(&test_parser, identifier, "identifier:E");
    const text = try add(gpa, &test_parser, "a b");
    const string = try build_nodes.build_string_literal(gpa, parser, here, text);
    try expect_tree(&test_parser, string, "string_literal:a b");
    const number = try build_nodes.build_numeric_literal(gpa, parser, here, "0");
    try expect_tree(&test_parser, number, "numeric_literal:0");
    try expectEqual(1, syntax_tree.node_at(&test_parser.tree, number).location.line);
}

test "build_member and build_computed_member build member expressions" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const name = try add(gpa, &test_parser, "N");
    const member_name = try add(gpa, &test_parser, "x");
    const object = try build_nodes.build_identifier(gpa, parser, here, name);
    const member = try build_nodes.build_member(gpa, parser, here, object, member_name);
    try expect_tree(&test_parser, member, "member_expression{ object=identifier:N " ++
        "property=identifier:x }");
    const key = try build_nodes.build_string_literal(gpa, parser, here, member_name);
    const computed = try build_nodes.build_computed_member(gpa, parser, here, object, key);
    try expect_tree(&test_parser, computed, "member_expression{ object=identifier:N " ++
        "property=string_literal:x is_computed }");
}

test "build_assignment, build_logical_or and build_addition build binary forms" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const a_name = try add(gpa, &test_parser, "a");
    const a = try build_nodes.build_identifier(gpa, parser, here, a_name);
    const one = try build_nodes.build_numeric_literal(gpa, parser, here, "1");
    const assignment = try build_nodes.build_assignment(gpa, parser, here, a, one);
    try expect_tree(&test_parser, assignment, "assignment_expression{ operator== " ++
        "left=identifier:a right=numeric_literal:1 }");
    const either = try build_nodes.build_logical_or(gpa, parser, here, a, one);
    try expect_tree(&test_parser, either, "logical_expression{ operator=|| " ++
        "left=identifier:a right=numeric_literal:1 }");
    const sum = try build_nodes.build_addition(gpa, parser, here, a, one);
    try expect_tree(&test_parser, sum, "binary_expression{ operator=+ " ++
        "left=identifier:a right=numeric_literal:1 }");
}

test "build_expression_statement and build_variable_declaration build statements" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const name = try add(gpa, &test_parser, "E");
    const value = try build_nodes.build_empty_object(gpa, parser, here);
    try expect_tree(&test_parser, value, "object_expression[]");
    const statement = try build_nodes.build_expression_statement(gpa, parser, here, value);
    try expect_tree(&test_parser, statement, "expression_statement(object_expression[])");
    const declared = try build_nodes.build_variable_declaration(
        gpa,
        parser,
        here,
        .@"var",
        name,
        value,
    );
    try expect_tree(&test_parser, declared, "variable_declaration{ kind=var declarations=" ++
        "[variable_declarator{ id=identifier:E init=object_expression[] }] }");
    const bare = try build_nodes.build_variable_declaration(gpa, parser, here, .let, name, null);
    try expect_tree(&test_parser, bare, "variable_declaration{ kind=let declarations=" ++
        "[variable_declarator{ id=identifier:E }] }");
}

test "build_function_call and build_existing_or_assign build an enum's call" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const name = try add(gpa, &test_parser, "E");
    const fallback = try build_nodes.build_empty_object(gpa, parser, here);
    const argument = try build_nodes.build_existing_or_assign(gpa, parser, here, name, fallback);
    try expect_tree(&test_parser, argument, "logical_expression{ operator=|| " ++
        "left=identifier:E right=assignment_expression{ operator== left=identifier:E " ++
        "right=object_expression[] } }");
    const right = syntax_tree.node_at(&test_parser.tree, argument).data.logical_expression.right;
    try expect(syntax_tree.node_at(&test_parser.tree, right).is_parenthesized);
    const statement = try build_nodes.build_expression_statement(gpa, parser, here, fallback);
    const start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, statement);
    const statements = try parser_module.finish_list(gpa, parser, start);
    const call = try build_nodes.build_function_call(gpa, parser, here, name, statements, argument);
    const callee = syntax_tree.node_at(&test_parser.tree, call).data.call_expression.callee;
    try expect(syntax_tree.node_at(&test_parser.tree, callee).is_parenthesized);
    try expectEqual(0, parser.scratch.items.len);
}

test "is_one_of compares the bytes of the names" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const names = [_]StringReference{
        try add(gpa, &test_parser, "a"),
        try add(gpa, &test_parser, "b"),
    };
    try expect(build_nodes.is_one_of(parser, try add(gpa, &test_parser, "b"), &names));
    try expect(!build_nodes.is_one_of(parser, try add(gpa, &test_parser, "c"), &names));
    try expect(!build_nodes.is_one_of(parser, names[0], &.{}));
}

test "begin_recording and end_recording count the rules that record" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a b");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    _ = try parser_module.parse_identifier_reference(gpa, parser);
    try expectEqual(0, parser.references.items.len);
    const outer = build_nodes.begin_recording(parser);
    try expectEqual(0, outer);
    try expectEqual(1, parser.records_references);
    const inner = build_nodes.begin_recording(parser);
    try expectEqual(2, parser.records_references);
    _ = try parser_module.parse_identifier_reference(gpa, parser);
    try expectEqual(1, parser.references.items.len);
    try expectEqual(0, inner);
    build_nodes.end_recording(parser);
    build_nodes.end_recording(parser);
    try expectEqual(0, parser.records_references);
    try expectEqual(1, parser.references.items.len);
}

//
// Reads the identifiers of `source`, separated by commas, while recording, then rewrites those
// named `x` or `y` declared no deeper than `depth` to `N.name` and returns the dump of the
// identifiers in `buffer`, `outer` saying whether an outer rule records too.
//
fn rewrite_source(
    gpa: Allocator,
    source: []const u8,
    depth: u32,
    outer: bool,
    buffer: []u8,
) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    if (outer) {
        _ = build_nodes.begin_recording(parser);
    }
    const start = build_nodes.begin_recording(parser);
    var nodes: [8]NodeIndex = undefined;
    var count: usize = 0;
    while (parser.current.kind == .identifier) {
        nodes[count] = try parser_module.parse_identifier_reference(gpa, parser);
        count += 1;
        _ = try parser_module.eat(gpa, parser, .comma);
    }
    build_nodes.end_recording(parser);
    const names = [_]StringReference{
        try add(gpa, &test_parser, "x"),
        try add(gpa, &test_parser, "y"),
    };
    const object = try add(gpa, &test_parser, "N");
    try build_nodes.rewrite_references(gpa, parser, start, depth, &names, object);
    var writer: std.Io.Writer = .fixed(buffer);
    for (nodes[0..count]) |node| {
        try dump_node(&writer, &test_parser.tree, node);
        try writer.writeAll(" ");
    }
    try writer.print("{d}", .{parser.references.items.len});
    if (outer) {
        build_nodes.end_recording(parser);
    }
    return writer.buffered();
}

test "rewrite_references turns the named references into members of the object" {
    const gpa = std.testing.allocator;
    var buffer: [1024]u8 = undefined;
    try expectEqualStrings(
        "member_expression{ object=identifier:N property=identifier:x } identifier:z " ++
            "member_expression{ object=identifier:N property=identifier:y } 0",
        try rewrite_source(gpa, "x, z, y", 0, false, &buffer),
    );
    try expectEqualStrings(
        "member_expression{ object=identifier:N property=identifier:x } identifier:z 1",
        try rewrite_source(gpa, "x, z", 0, true, &buffer),
    );
}

test "rewrite_references leaves a name declared deeper than the depth alone" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_scopes.declare(gpa, parser, "x", .lexical, here);
    const start = build_nodes.begin_recording(parser);
    const node = try parser_module.parse_identifier_reference(gpa, parser);
    build_nodes.end_recording(parser);
    try expectEqual(1, parser.references.items[0].declared_depth);
    const names = [_]StringReference{try add(gpa, &test_parser, "x")};
    const object = try add(gpa, &test_parser, "N");
    try build_nodes.rewrite_references(gpa, parser, start, 0, &names, object);
    try expect_tree(&test_parser, node, "identifier:x");
    try expectEqual(0, parser.references.items.len);
    try parse_scopes.exit_scope(gpa, parser);
}

//
// Builds each kind of node once with `gpa`, for checkAllAllocationFailures.
//
fn build_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const name = try add(gpa, &test_parser, "E");
    const fallback = try build_nodes.build_empty_object(gpa, parser, here);
    const argument = try build_nodes.build_existing_or_assign(gpa, parser, here, name, fallback);
    const number = try build_nodes.build_numeric_literal(gpa, parser, here, "1");
    const sum = try build_nodes.build_addition(gpa, parser, here, number, number);
    const key = try build_nodes.build_string_literal(gpa, parser, here, name);
    const target = try build_nodes.build_computed_member(gpa, parser, here, argument, key);
    const assignment = try build_nodes.build_assignment(gpa, parser, here, target, sum);
    const statement = try build_nodes.build_expression_statement(gpa, parser, here, assignment);
    const start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, statement);
    const statements = try parser_module.finish_list(gpa, parser, start);
    const call = try build_nodes.build_function_call(gpa, parser, here, name, statements, argument);
    _ = try build_nodes.build_variable_declaration(gpa, parser, here, .@"var", name, call);
    const recording = build_nodes.begin_recording(parser);
    _ = try parser_module.parse_identifier_reference(gpa, parser);
    build_nodes.end_recording(parser);
    const names = [_]StringReference{try add(gpa, &test_parser, "x")};
    try build_nodes.rewrite_references(gpa, parser, recording, 0, &names, name);
}

test "the builders free everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, build_with_allocator, .{});
}
