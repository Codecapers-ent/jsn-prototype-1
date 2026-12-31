//
// Tests ts-parse-import-aliases.zig: each function is called directly on a parser reading a short
// source, with the current token where the function expects it, and the tree it builds is
// compared, in a compact text form, with the tree of the JavaScript TypeScript emits for the
// alias. Each error case checks the line, column and message of the diagnostic. The rules are
// also run under checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_import_aliases = @import("ts-parse-import-aliases.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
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
// Sets up a parser on `source` and checks is_import_alias_start on its first token, an `import`.
//
fn expect_start(source: []const u8, expected: bool) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try expectEqual(expected, try parse_import_aliases.is_import_alias_start(
        gpa,
        &test_parser.parser,
    ));
    try expectEqual(.import, test_parser.parser.current.keyword);
}

//
// Calls `function`, as function(gpa, parser), on `source` in a scope of a function, checks that
// it reads the whole source and that its node dumps as `expected`, and returns whether the scope
// then declares `a`.
//
fn expect_parsed(source: []const u8, comptime function: anytype, expected: []const u8) !bool {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try parse_scopes.enter_scope(gpa, parser, .function);
    const node = try function(gpa, parser);
    try expectEqual(.end_of_file, parser.current.kind);
    try expect_tree(&test_parser, node, expected);
    const is_declared = parse_scopes.is_declared_in_current_scope(parser, "a");
    try parse_scopes.exit_scope(gpa, parser);
    return is_declared;
}

//
// Calls `function`, as function(gpa, parser), on `source` and checks that it fails with
// `message` at `line` and `column`.
//
fn expect_failure(
    source: []const u8,
    comptime function: anytype,
    line: u64,
    column: u64,
    message: []const u8,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try expectError(error.InvalidSyntax, function(gpa, &test_parser.parser));
    try expectEqual(line, test_parser.diagnostic.location.line);
    try expectEqual(column, test_parser.diagnostic.location.column);
    try expectEqualStrings(message, test_parser.diagnostic.message);
}

test "is_import_alias_start needs a name and `=` after `import`" {
    try expect_start("import a = A;", true);
    try expect_start("import type = A;", true);
    try expect_start("import a from \"m\";", false);
    try expect_start("import { a } from \"m\";", false);
    try expect_start("import(\"m\");", false);
    try expect_start("import a, { b } from \"m\";", false);
}

test "parse_import_alias declares the name and builds `var name = A.B;`" {
    const function = parse_import_aliases.parse_import_alias;
    try expect(try expect_parsed(
        "import a = A;",
        function,
        "variable_declaration{ kind=var declarations=[variable_declarator{ id=identifier:a " ++
            "init=identifier:A }] }",
    ));
    try expect(try expect_parsed(
        "import a = A.B.C",
        function,
        "variable_declaration{ kind=var declarations=[variable_declarator{ id=identifier:a " ++
            "init=member_expression{ object=member_expression{ object=identifier:A " ++
            "property=identifier:B } property=identifier:C } }] }",
    ));
    try expect_failure("import class = A;", function, 1, 8, "This reserved word cannot be a name.");
    try expect_failure("import a A;", function, 1, 10, "Expected `=` here.");
    try expect_failure("import a = A B", function, 1, 14, "Expected `;` or a new line here.");
}

test "parse_import_alias_target reads a dotted name and refuses `require(...)`" {
    const function = parse_import_aliases.parse_import_alias_target;
    try expect(!try expect_parsed("A", function, "identifier:A"));
    try expect(!try expect_parsed(
        "require.B",
        function,
        "member_expression{ object=identifier:require property=identifier:B }",
    ));
    try expect(!try expect_parsed(
        "A.default",
        function,
        "member_expression{ object=identifier:A property=identifier:default }",
    ));
    try expect_failure(
        "require(\"m\")",
        function,
        1,
        1,
        "An import alias of `require(...)` loads a CommonJS module, " ++
            "which jsn does not compile. Use an import declaration.",
    );
    try expect_failure("A.[b]", function, 1, 3, "Expected a name here.");
    try expect_failure("1", function, 1, 1, "Expected a name here.");
}

//
// Parses import aliases that use every rule with `gpa`, for checkAllAllocationFailures.
//
fn parse_aliases_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "import a = A.B.C; import b = A; import c = require.d;",
    );
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try parse_scopes.enter_scope(gpa, parser, .function);
    while (parser.current.kind != .end_of_file) {
        _ = try parse_import_aliases.is_import_alias_start(gpa, parser);
        _ = try parse_import_aliases.parse_import_alias(gpa, parser);
    }
    try parse_scopes.exit_scope(gpa, parser);
}

test "ts-parse-import-aliases.zig frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_aliases_with_allocator,
        .{},
    );
}
