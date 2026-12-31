//
// Tests ts-parse-enums.zig: each function is called directly on a parser reading a short source,
// with the current token where the function expects it, and the tree it builds is compared, in a
// compact text form, with the tree of the JavaScript TypeScript emits for the enum. Each error
// case checks the line and column the diagnostic points at. The rules are also run under
// checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_enums = @import("ts-parse-enums.zig");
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
const EnumMember = parse_enums.EnumMember;
const EnumMembers = parse_enums.EnumMembers;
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
// The dump of `E[E["A"] = value] = "A"` for the enum E and the member A, with `value` the dump of
// its value.
//
fn numeric_member(comptime name: []const u8, comptime value: []const u8) []const u8 {
    return "expression_statement(assignment_expression{ operator== left=member_expression{ " ++
        "object=identifier:E property=assignment_expression{ operator== left=member_expression{ " ++
        "object=identifier:E property=string_literal:" ++ name ++ " is_computed } right=" ++
        value ++ " } is_computed } right=string_literal:" ++ name ++ " })";
}

//
// Parses the first `skip` statements of `source`, then the enum declaration after them with
// parse_enum_declaration as one exported from `namespace` when it is not null, and returns the
// dump of its node in `buffer`.
//
fn parse_enum_source(
    gpa: Allocator,
    source: []const u8,
    skip: u32,
    namespace: ?[]const u8,
    buffer: []u8,
) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    var skipped: u32 = 0;
    while (skipped < skip) : (skipped += 1) {
        _ = try parse_statements.parse_statement_list_item(gpa, parser);
    }
    var namespace_name: ?StringReference = null;
    if (namespace) |text| {
        namespace_name = try syntax_tree.add_string(gpa, &test_parser.tree, text);
    }
    const node = try parse_enums.parse_enum_declaration(gpa, parser, namespace_name);
    try expectEqual(.end_of_file, parser.current.kind);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_node(&writer, &test_parser.tree, node);
    return writer.buffered();
}

//
// Parses the enum declaration `source` with parse_enum_declaration and checks that it fails at
// `line` and `column`.
//
fn expect_enum_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const result = parse_enums.parse_enum_declaration(gpa, &test_parser.parser, null);
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, line, column);
}

test "EnumMembers.deinit frees both lists" {
    const gpa = std.testing.allocator;
    var enum_members: EnumMembers = .{};
    defer enum_members.deinit(gpa);
    try enum_members.names.append(gpa, .{ .start = 0, .length = 1 });
    try enum_members.members.append(gpa, .{
        .name = .{ .start = 0, .length = 1 },
        .location = .{ .line = 1, .column = 1 },
        .initializer = null,
    });
    try expectEqual(1, enum_members.members.items.len);
}

test "is_enum_declaration_start accepts `enum` and `const enum` only" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, expected: bool }{
        .{ .source = "enum E {}", .expected = true },
        .{ .source = "const enum E {}", .expected = true },
        .{ .source = "const x = 1", .expected = false },
        .{ .source = "const \\u0065num E {}", .expected = false },
        .{ .source = "let x", .expected = false },
        .{ .source = "x", .expected = false },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        try expectEqual(
            case.expected,
            try parse_enums.is_enum_declaration_start(gpa, &test_parser.parser),
        );
    }
}

test "parse_enum_declaration builds a `var` of the object the function fills in" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "variable_declaration{ kind=var declarations=[variable_declarator{ id=identifier:E " ++
            "init=call_expression{ callee=function_expression{ params=[identifier:E] " ++
            "body=block_statement[" ++ comptime numeric_member("A", "numeric_literal:0") ++
            " return_statement(identifier:E)] } arguments=[object_expression[]] } }] }",
        try parse_enum_source(gpa, "enum E { A }", 0, null, &buffer),
    );
    try expectEqualStrings(
        "variable_declaration{ kind=var declarations=[variable_declarator{ id=identifier:E " ++
            "init=call_expression{ callee=function_expression{ params=[identifier:E] " ++
            "body=block_statement[return_statement(identifier:E)] } " ++
            "arguments=[object_expression[]] } }] }",
        try parse_enum_source(gpa, "const enum E {}", 0, null, &buffer),
    );
}

test "parse_enum_declaration declares the name, a `let` in a function" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "enum E {}");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try parse_scopes.enter_scope(gpa, parser, .function);
    const node = try parse_enums.parse_enum_declaration(gpa, parser, null);
    try expect(parse_scopes.is_declared_in_current_scope(parser, "E"));
    const declaration = syntax_tree.node_at(&test_parser.tree, node).data.variable_declaration;
    try expectEqual(.let, declaration.kind);
    try parse_scopes.exit_scope(gpa, parser);
}

test "parse_enum_declaration adds to the object of a name the scope declares" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "expression_statement(call_expression{ callee=function_expression{ " ++
            "params=[identifier:E] body=block_statement[" ++
            comptime numeric_member(
                "B",
                "member_expression{ object=identifier:E property=identifier:A }",
            ) ++
            "] } arguments=[logical_expression{ operator=|| left=identifier:E " ++
            "right=assignment_expression{ operator== left=identifier:E " ++
            "right=object_expression[] } }] })",
        try parse_enum_source(gpa, "enum E { A } enum E { B = A }", 1, null, &buffer),
    );
}

test "parse_enum_declaration makes an enum a namespace exports its property" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "variable_declaration{ kind=var declarations=[variable_declarator{ id=identifier:E " ++
            "init=call_expression{ callee=function_expression{ params=[identifier:E] " ++
            "body=block_statement[return_statement(identifier:E)] } " ++
            "arguments=[logical_expression{ operator=|| left=member_expression{ " ++
            "object=identifier:N property=identifier:E } right=assignment_expression{ " ++
            "operator== left=member_expression{ object=identifier:N property=identifier:E } " ++
            "right=object_expression[] } }] } }] }",
        try parse_enum_source(gpa, "enum E {}", 0, "N", &buffer),
    );
}

test "parse_enum_declaration refuses a bad name and a missing body" {
    try expect_enum_error("enum", 1, 5);
    try expect_enum_error("enum 1 {}", 1, 6);
    try expect_enum_error("enum E", 1, 7);
    try expect_enum_error("const enum E;", 1, 13);
}

test "parse_enum_members reads the members and rewrites references to them" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "{ A, B = A, C = x, }");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const name = try syntax_tree.add_string(gpa, &test_parser.tree, "E");
    var enum_members: EnumMembers = .{};
    defer enum_members.deinit(gpa);
    try parse_enums.parse_enum_members(gpa, parser, name, &enum_members);
    try expectEqual(.end_of_file, parser.current.kind);
    try expectEqual(3, enum_members.members.items.len);
    try expectEqual(3, enum_members.names.items.len);
    try expect(enum_members.members.items[0].initializer == null);
    try expect_tree(
        &test_parser,
        enum_members.members.items[1].initializer.?,
        "member_expression{ object=identifier:E property=identifier:A }",
    );
    try expect_tree(&test_parser, enum_members.members.items[2].initializer.?, "identifier:x");
    try expectEqual(0, parser.references.items.len);
}

test "parse_enum_members refuses what is no list of members" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, line: u64, column: u64 }{
        .{ .source = "A }", .line = 1, .column = 1 },
        .{ .source = "{ A B }", .line = 1, .column = 5 },
        .{ .source = "{ A", .line = 1, .column = 4 },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        const name = try syntax_tree.add_string(gpa, &test_parser.tree, "E");
        var enum_members: EnumMembers = .{};
        defer enum_members.deinit(gpa);
        const parser = &test_parser.parser;
        const result = parse_enums.parse_enum_members(gpa, parser, name, &enum_members);
        try expectError(error.InvalidSyntax, result);
        try expect_location(&test_parser, case.line, case.column);
    }
}

test "parse_enum_member reads names, strings and strings in brackets" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "A = 1, \"b c\", [\"d\"] = 2");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const first = try parse_enums.parse_enum_member(gpa, parser);
    try expectEqualStrings("A", syntax_tree.string_bytes(&test_parser.tree, first.name));
    try expect_tree(&test_parser, first.initializer.?, "numeric_literal:1");
    try expectEqual(1, first.location.column);
    try parser_module.advance(gpa, parser);
    const second = try parse_enums.parse_enum_member(gpa, parser);
    try expectEqualStrings("b c", syntax_tree.string_bytes(&test_parser.tree, second.name));
    try expect(second.initializer == null);
    try parser_module.advance(gpa, parser);
    const third = try parse_enums.parse_enum_member(gpa, parser);
    try expectEqualStrings("d", syntax_tree.string_bytes(&test_parser.tree, third.name));
    try expectEqual(.end_of_file, parser.current.kind);
}

test "parse_enum_member reads a number as a name, as TypeScript's parser does" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "1 = 2");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const member = try parse_enums.parse_enum_member(gpa, parser);
    try expectEqualStrings("1", syntax_tree.string_bytes(&test_parser.tree, member.name));
    try expect(member.is_numeric);
    try expect_tree(&test_parser, member.initializer.?, "numeric_literal:2");
}

test "build_enum_body keys a member named by an empty string with that string" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const body = try build_body_source(gpa, "{ \"\" }", false, &buffer);
    try expect(std.mem.indexOf(u8, body, "property=string_literal: is_computed") != null);
}

test "build_enum_body keys a member named by a number with that number" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "[expression_statement(assignment_expression{ operator== left=member_expression{ " ++
            "object=identifier:E property=assignment_expression{ operator== " ++
            "left=member_expression{ object=identifier:E property=numeric_literal:1 " ++
            "is_computed } right=numeric_literal:0 } is_computed } right=numeric_literal:1 })]",
        try build_body_source(gpa, "{ 1 }", false, &buffer),
    );
}

test "parse_enum_member refuses a computed name and an unclosed bracket" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, column: u64 }{
        .{ .source = "[1]", .column = 2 },
        .{ .source = "[\"a\"", .column = 5 },
        .{ .source = "A = ", .column = 5 },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        const result = parse_enums.parse_enum_member(gpa, &test_parser.parser);
        try expectError(error.InvalidSyntax, result);
        try expect_location(&test_parser, 1, case.column);
    }
}

//
// Parses the members `source` of the enum E and returns the dump of the body build_enum_body
// builds from them in `buffer`, with `return E;` when `returns_object`.
//
fn build_body_source(
    gpa: Allocator,
    source: []const u8,
    returns_object: bool,
    buffer: []u8,
) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const name = try syntax_tree.add_string(gpa, &test_parser.tree, "E");
    var enum_members: EnumMembers = .{};
    defer enum_members.deinit(gpa);
    try parse_enums.parse_enum_members(gpa, parser, name, &enum_members);
    const members = enum_members.members.items;
    const body = try parse_enums.build_enum_body(gpa, parser, name, members, returns_object);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_value(&writer, &test_parser.tree, body);
    return writer.buffered();
}

test "build_enum_body counts on from the member before and keeps strings one way" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "[" ++ comptime numeric_member("A", "numeric_literal:0") ++ " " ++
            numeric_member("B", "binary_expression{ operator=+ left=member_expression{ " ++
            "object=identifier:E property=string_literal:A is_computed } " ++
            "right=numeric_literal:1 }") ++ " return_statement(identifier:E)]",
        try build_body_source(gpa, "{ A, B }", true, &buffer),
    );
    try expectEqualStrings(
        "[expression_statement(assignment_expression{ operator== left=member_expression{ " ++
            "object=identifier:E property=string_literal:S is_computed } " ++
            "right=string_literal:s })]",
        try build_body_source(gpa, "{ S = \"s\" }", false, &buffer),
    );
    try expectEqualStrings("[]", try build_body_source(gpa, "{}", false, &buffer));
}

test "build_enum_member builds a reverse entry for a number only" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const name = try syntax_tree.add_string(gpa, &test_parser.tree, "E");
    const member_name = try syntax_tree.add_string(gpa, &test_parser.tree, "A");
    const member: EnumMember = .{
        .name = member_name,
        .location = .{ .line = 1, .column = 1 },
        .initializer = null,
    };
    const first = try parse_enums.build_enum_member(gpa, parser, name, member, null, false);
    try expect_tree(&test_parser, first, comptime numeric_member("A", "numeric_literal:0"));
    var with_value = member;
    with_value.initializer = try parser_module.add_node(gpa, parser, member.location, .{
        .string_literal = member_name,
    });
    const string = try parse_enums.build_enum_member(gpa, parser, name, with_value, null, true);
    try expect_tree(&test_parser, string, "expression_statement(assignment_expression{ " ++
        "operator== left=member_expression{ object=identifier:E property=string_literal:A " ++
        "is_computed } right=string_literal:A })");
}

//
// Parses the expression `source` and returns whether is_string_valued takes it for a string in
// the enum E whose members named in `strings` are strings.
//
fn is_string_source(gpa: Allocator, source: []const u8, strings: []const []const u8) !bool {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const statement = try parse_statements.parse_statement_list_item(gpa, parser);
    const node = syntax_tree.node_at(&test_parser.tree, statement).data.expression_statement;
    const name = try syntax_tree.add_string(gpa, &test_parser.tree, "E");
    var string_names: [4]StringReference = undefined;
    for (strings, 0..) |text, index| {
        string_names[index] = try syntax_tree.add_string(gpa, &test_parser.tree, text);
    }
    return parse_enums.is_string_valued(parser, node, name, string_names[0..strings.len]);
}

test "is_string_valued tells strings TypeScript knows from other values" {
    const gpa = std.testing.allocator;
    try expect(try is_string_source(gpa, "\"a\"", &.{}));
    try expect(try is_string_source(gpa, "`a`", &.{}));
    try expect(try is_string_source(gpa, "`a${b}`", &.{}));
    try expect(try is_string_source(gpa, "1 + \"a\"", &.{}));
    try expect(try is_string_source(gpa, "\"a\" + 1", &.{}));
    try expect(!try is_string_source(gpa, "1 - \"a\"", &.{}));
    try expect(!try is_string_source(gpa, "1 + 2", &.{}));
    try expect(try is_string_source(gpa, "E.S", &.{"S"}));
    try expect(!try is_string_source(gpa, "E.N", &.{"S"}));
    try expect(!try is_string_source(gpa, "F.S", &.{"S"}));
    try expect(!try is_string_source(gpa, "E[\"S\"]", &.{"S"}));
    try expect(!try is_string_source(gpa, "E.S.T", &.{"S"}));
    try expect(!try is_string_source(gpa, "f()", &.{}));
}

test "build_namespace_property builds the namespace's property or a new object" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const namespace = try syntax_tree.add_string(gpa, &test_parser.tree, "N");
    const name = try syntax_tree.add_string(gpa, &test_parser.tree, "E");
    const location: SourceLocation = .{ .line = 1, .column = 1 };
    const node = try parse_enums.build_namespace_property(gpa, parser, location, namespace, name);
    try expect_tree(&test_parser, node, "logical_expression{ operator=|| " ++
        "left=member_expression{ object=identifier:N property=identifier:E } " ++
        "right=assignment_expression{ operator== " ++
        "left=member_expression{ object=identifier:N property=identifier:E } " ++
        "right=object_expression[] } }");
}

//
// Parses two enums of one name, a string member and a member with no value with `gpa`, for
// checkAllAllocationFailures.
//
fn parse_enums_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "enum E { A = \"a\", B = 1, C } enum E { D = A }");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    _ = try parse_enums.parse_enum_declaration(gpa, parser, null);
    const namespace = try syntax_tree.add_string(gpa, &test_parser.tree, "N");
    _ = try parse_enums.parse_enum_declaration(gpa, parser, namespace);
}

test "parse_enum_declaration frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_enums_with_allocator,
        .{},
    );
}
