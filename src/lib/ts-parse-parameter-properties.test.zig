//
// Tests ts-parse-parameter-properties.zig: classes with parameter properties are read with
// parse_statement_list_item and their trees, in a compact text form, are compared with the trees
// of the JavaScript TypeScript emits, and each function is also called directly on a parser
// reading a short source. Each error case checks the line and column the diagnostic points at.
// The rules are also run under checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_parameter_properties = @import("ts-parse-parameter-properties.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_statements = @import("ts-parse-statements.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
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
// Parses the statement `source` and returns the dump of its node in `buffer`.
//
fn parse_class_source(gpa: Allocator, source: []const u8, buffer: []u8) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const node = try parse_statements.parse_statement_list_item(gpa, parser);
    try expectEqual(.end_of_file, parser.current.kind);
    try expectEqual(0, parser.parameter_properties.items.len);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_node(&writer, &test_parser.tree, node);
    return writer.buffered();
}

//
// Parses the statement `source` and checks that it fails at `line` and `column`.
//
fn expect_class_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const result = parse_statements.parse_statement_list_item(gpa, &test_parser.parser);
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, line, column);
}

//
// Returns the FunctionExpression of the constructor of the class declaration `class_node`.
//
fn constructor_function(tree: *const Tree, class_node: NodeIndex) !NodeIndex {
    const class = syntax_tree.node_at(tree, class_node).data.class_declaration;
    for (syntax_tree.node_list_items(tree, class.body)) |element| {
        const data = syntax_tree.node_at(tree, element).data;
        if (data == .method_definition and data.method_definition.kind == .constructor) {
            return data.method_definition.value;
        }
    }
    return error.TestUnexpectedResult;
}

//
// Returns the statements of the body of the FunctionExpression `function_node`.
//
fn body_statements(tree: *const Tree, function_node: NodeIndex) NodeList {
    const body = syntax_tree.node_at(tree, function_node).data.function_expression.body;
    return syntax_tree.node_at(tree, body).data.block_statement;
}

const field_a = "property_definition{ key=identifier:a } ";
const set_a = "expression_statement(assignment_expression{ operator== left=member_expression{ " ++
    "object=this_expression property=identifier:a } right=identifier:a }) ";

test "a parameter property becomes a field and a statement after the prologue" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:P body=[" ++ field_a ++
            "property_definition{ key=identifier:b } method_definition{ " ++
            "key=identifier:constructor value=function_expression{ params=[identifier:a " ++
            "identifier:b] body=block_statement[expression_statement(string_literal:use " ++
            "strict) " ++ set_a ++ "expression_statement(assignment_expression{ operator== " ++
            "left=member_expression{ object=this_expression property=identifier:b } " ++
            "right=identifier:b }) expression_statement(call_expression{ callee=identifier:f " ++
            "arguments=[] })] } kind=constructor }] }",
        try parse_class_source(
            gpa,
            "class P { constructor(public a: number, private readonly b) " ++
                "{ \"use strict\"; f(); } }",
            &buffer,
        ),
    );
}

test "a parameter property is set after the first `super(...)` call" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:D super_class=identifier:B body=[" ++ field_a ++
            "method_definition{ key=identifier:constructor value=function_expression{ " ++
            "params=[identifier:a] body=block_statement[expression_statement(call_expression{ " ++
            "callee=identifier:g arguments=[] }) expression_statement(call_expression{ " ++
            "callee=super arguments=[] }) " ++ set_a ++ "expression_statement(call_expression{ " ++
            "callee=identifier:h arguments=[] })] } kind=constructor } method_definition{ " ++
            "key=identifier:m value=function_expression{ params=[] body=block_statement[] } " ++
            "kind=method }] }",
        try parse_class_source(
            gpa,
            "class D extends B { constructor(override a) { g(); super(); h(); } m() {} }",
            &buffer,
        ),
    );
}

test "a modifier word followed by something else is the parameter's name" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:Q body=[method_definition{ " ++
            "key=identifier:constructor value=function_expression{ params=[identifier:readonly] " ++
            "body=block_statement[] } kind=constructor }] }",
        try parse_class_source(gpa, "class Q { constructor(readonly: number) {} }", &buffer),
    );
}

test "a parameter property with a pattern fails" {
    try expect_class_error("class R { constructor(public { a }) {} }", 1, 30);
    try expect_class_error("function f(public { a }) {}", 1, 19);
}

test "is_modifier_start and is_modifier_word read the word and what follows it" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, word: bool, start: bool }{
        .{ .source = "public x", .word = true, .start = true },
        .{ .source = "private {", .word = true, .start = true },
        .{ .source = "protected [", .word = true, .start = true },
        .{ .source = "readonly: 1", .word = true, .start = false },
        .{ .source = "override = 1", .word = true, .start = false },
        .{ .source = "\\u0070ublic x", .word = false, .start = false },
        .{ .source = "static x", .word = false, .start = false },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        const parser = &test_parser.parser;
        try expectEqual(case.word, parse_parameter_properties.is_modifier_word(parser));
        try expectEqual(case.start, try parse_parameter_properties.is_modifier_start(
            gpa,
            parser,
        ));
    }
}

test "parse_parameter_property skips every modifier and records the name" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "public readonly x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try parse_scopes.enter_scope(gpa, parser, .function);
    const name = try parse_parameter_properties.parse_parameter_property(gpa, parser, true);
    try parse_scopes.exit_scope(gpa, parser);
    try expect_tree(&test_parser, name, "identifier:x");
    try expectEqual(1, parser.parameter_properties.items.len);
    const property = parser.parameter_properties.items[0];
    try expectEqualStrings("x", syntax_tree.string_bytes(&test_parser.tree, property.name));
    try expectEqual(17, property.location.column);
}

//
// Checks that outside a class constructor the modifiers are erased and no property is made, as
// TypeScript's compiler emits such a parameter, which its checker reports as an error.
//
test "parse_parameter_property erases the modifiers where they make no property" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "public readonly x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try parse_scopes.enter_scope(gpa, parser, .function);
    const name = try parse_parameter_properties.parse_parameter_property(gpa, parser, false);
    try parse_scopes.exit_scope(gpa, parser);
    try expect_tree(&test_parser, name, "identifier:x");
    try expectEqual(0, parser.parameter_properties.items.len);
}

//
// Parses the class `source`, records a parameter property named `p` when `add` is set, and
// returns the dumps of the constructor's body and of the fields build_constructor_parts returns
// in `buffer`.
//
fn build_parts_source(gpa: Allocator, source: []const u8, add: bool, buffer: []u8) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const class_node = try parse_statements.parse_statement_list_item(gpa, parser);
    const function_node = try constructor_function(&test_parser.tree, class_node);
    if (add) {
        const name = try syntax_tree.add_string(gpa, &test_parser.tree, "p");
        try parser.parameter_properties.append(gpa, .{
            .name = name,
            .location = .{ .line = 1, .column = 1 },
        });
    }
    const fields = try parse_parameter_properties.build_constructor_parts(
        gpa,
        parser,
        0,
        function_node,
    );
    try expectEqual(0, parser.parameter_properties.items.len);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_value(&writer, &test_parser.tree, body_statements(&test_parser.tree, function_node));
    try writer.writeAll(" ");
    try dump_value(&writer, &test_parser.tree, fields);
    return writer.buffered();
}

test "build_constructor_parts adds the statements and returns the fields" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "[expression_statement(assignment_expression{ operator== left=member_expression{ " ++
            "object=this_expression property=identifier:p } right=identifier:p }) " ++
            "expression_statement(identifier:x)] [property_definition{ key=identifier:p }]",
        try build_parts_source(gpa, "class C { constructor() { x; } }", true, &buffer),
    );
    try expectEqualStrings(
        "[expression_statement(identifier:x)] []",
        try build_parts_source(gpa, "class C { constructor() { x; } }", false, &buffer),
    );
}

test "__build_constructor_parts_field builds a field with no value" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const name = try syntax_tree.add_string(gpa, &test_parser.tree, "q");
    const field = try parse_parameter_properties.__build_constructor_parts_field(gpa, parser, .{
        .name = name,
        .location = .{ .line = 2, .column = 3 },
    });
    try expect_tree(&test_parser, field, "property_definition{ key=identifier:q }");
    try expectEqual(2, syntax_tree.node_at(&test_parser.tree, field).location.line);
}

//
// Returns insert_position for the constructor of the class `source`.
//
fn insert_position_source(gpa: Allocator, source: []const u8) !u32 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const class_node = try parse_statements.parse_statement_list_item(gpa, parser);
    const function_node = try constructor_function(&test_parser.tree, class_node);
    const statements = body_statements(&test_parser.tree, function_node);
    return parse_parameter_properties.insert_position(parser, statements);
}

test "insert_position goes after `super(...)` or else after the prologue" {
    const gpa = std.testing.allocator;
    try expectEqual(0, try insert_position_source(gpa, "class C { constructor() {} }"));
    try expectEqual(0, try insert_position_source(gpa, "class C { constructor() { x; } }"));
    try expectEqual(2, try insert_position_source(
        gpa,
        "class C { constructor() { 'a'; 'b'; x; } }",
    ));
    try expectEqual(3, try insert_position_source(
        gpa,
        "class C extends B { constructor() { 'a'; x; super(); super(); } }",
    ));
}

test "is_super_call_statement accepts a `super(...)` call alone" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "class C extends B { constructor() { super(1); super.m(); f(); x; super() + 1; } }",
    );
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const class_node = try parse_statements.parse_statement_list_item(gpa, parser);
    const function_node = try constructor_function(&test_parser.tree, class_node);
    const statements = body_statements(&test_parser.tree, function_node);
    const items = syntax_tree.node_list_items(&test_parser.tree, statements);
    const expected = [_]bool{ true, false, false, false, false };
    for (items, expected) |statement, is_super| {
        try expectEqual(is_super, parse_parameter_properties.is_super_call_statement(
            parser,
            statement,
        ));
    }
}

//
// Pushes an Identifier node for each of `names` and returns their list.
//
fn identifier_list(gpa: Allocator, parser: *Parser, names: []const []const u8) !NodeList {
    const start = parser_module.begin_list(parser);
    for (names) |name| {
        const reference = try syntax_tree.add_string(gpa, parser.tree, name);
        const node = try parser_module.add_node(gpa, parser, .{ .line = 1, .column = 1 }, .{
            .identifier = reference,
        });
        try parser_module.push_list_item(gpa, parser, node);
    }
    return parser_module.finish_list(gpa, parser, start);
}

test "prepend_fields puts the fields first and returns the body when there are none" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const fields = try identifier_list(gpa, parser, &.{ "a", "b" });
    const body = try identifier_list(gpa, parser, &.{"m"});
    const empty = syntax_tree.empty_node_list;
    const same = try parse_parameter_properties.prepend_fields(gpa, parser, empty, body);
    try expectEqual(body.start, same.start);
    try expectEqual(body.count, same.count);
    const merged = try parse_parameter_properties.prepend_fields(gpa, parser, fields, body);
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try dump_value(&writer, &test_parser.tree, merged);
    try expectEqualStrings("[identifier:a identifier:b identifier:m]", writer.buffered());
}

//
// Parses classes with parameter properties with `gpa`, for checkAllAllocationFailures.
//
fn parse_properties_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "class A extends B { constructor(public a, private b = 1) { super(); f(); } m() {} } " ++
            "class C { constructor(readonly c) { 'use strict'; } }",
    );
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    while (parser.current.kind != .end_of_file) {
        _ = try parse_statements.parse_statement_list_item(gpa, parser);
    }
}

test "parameter properties free everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_properties_with_allocator,
        .{},
    );
}
