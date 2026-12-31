//
// Tests ts-parse-namespaces.zig: each function is called directly on a parser reading a short
// source, with the current token where the function expects it, and the tree it builds is
// compared, in a compact text form, with the tree of the JavaScript TypeScript emits for the
// namespace. Each error case checks the line and column the diagnostic points at. The rules are
// also run under checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_namespaces = @import("ts-parse-namespaces.zig");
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
const NamespaceName = parse_namespaces.NamespaceName;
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
// The dump of `var name = (function (name) { body })(argument);`, with `body` the dumps of the
// statements before `return name;`.
//
fn namespace_var(
    comptime name: []const u8,
    comptime body: []const u8,
    comptime argument: []const u8,
) []const u8 {
    return "variable_declaration{ kind=var declarations=[variable_declarator{ id=identifier:" ++
        name ++ " init=call_expression{ callee=function_expression{ params=[identifier:" ++ name ++
        "] body=block_statement[" ++ body ++ "return_statement(identifier:" ++ name ++
        ")] } arguments=[" ++ argument ++ "] } }] }";
}

//
// The dump of `namespace.name = value;` with `value` already dumped.
//
fn property_set(
    comptime namespace: []const u8,
    comptime name: []const u8,
    comptime value: []const u8,
) []const u8 {
    return "expression_statement(assignment_expression{ operator== left=member_expression{ " ++
        "object=identifier:" ++ namespace ++ " property=identifier:" ++ name ++ " } right=" ++
        value ++ " }) ";
}

//
// Parses the first `skip` statements of `source`, then the statement after them with
// parse_namespace_statement, and returns the dump of its node in `buffer`.
//
fn parse_namespace_source(
    gpa: Allocator,
    source: []const u8,
    skip: u32,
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
    const node = try parse_namespaces.parse_namespace_statement(gpa, parser);
    try expectEqual(.end_of_file, parser.current.kind);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_node(&writer, &test_parser.tree, node);
    return writer.buffered();
}

//
// Parses the namespace `source` with parse_namespace_statement and checks that it fails at
// `line` and `column`.
//
fn expect_namespace_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const result = parse_namespaces.parse_namespace_statement(gpa, &test_parser.parser);
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, line, column);
}

test "is_namespace_declaration_start needs the word and a name on its line" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, expected: bool }{
        .{ .source = "namespace N {}", .expected = true },
        .{ .source = "module M {}", .expected = true },
        .{ .source = "namespace = 1", .expected = false },
        .{ .source = "namespace\nN", .expected = false },
        .{ .source = "\\u006eamespace N {}", .expected = false },
        .{ .source = "space N", .expected = false },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        const parser = &test_parser.parser;
        try expectEqual(case.expected, try parse_namespaces.is_namespace_declaration_start(
            gpa,
            parser,
        ));
    }
}

test "parse_namespace_statement makes exported variables properties of the object" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        comptime namespace_var(
            "N",
            property_set("N", "x", "numeric_literal:1") ++ "expression_statement(" ++
                "member_expression{ object=identifier:N property=identifier:x }) ",
            "object_expression[]",
        ),
        try parse_namespace_source(gpa, "namespace N { export const x = 1; x; }", 0, &buffer),
    );
    try expectEqualStrings(
        comptime namespace_var("N", "", "object_expression[]"),
        try parse_namespace_source(gpa, "namespace N { export var a; }", 0, &buffer),
    );
}

test "parse_namespace_statement leaves an empty statement for a namespace of types" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "empty_statement",
        try parse_namespace_source(gpa, "namespace N { interface I {} type T = 1; }", 0, &buffer),
    );
    try expectEqualStrings(
        "empty_statement",
        try parse_namespace_source(gpa, "module M.I { export type T = 1; }", 0, &buffer),
    );
}

test "parse_namespace_statement keeps exported functions and classes and sets them" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        comptime namespace_var(
            "M",
            "function_declaration{ id=identifier:f params=[] body=block_statement[] } " ++
                property_set("M", "f", "identifier:f") ++ "empty_statement " ++
                "class_declaration{ id=identifier:C body=[] } " ++
                property_set("M", "C", "identifier:C"),
            "object_expression[]",
        ),
        try parse_namespace_source(
            gpa,
            "module M { export function f() {} export function f(); export class C {} }",
            0,
            &buffer,
        ),
    );
}

test "parse_namespace_statement nests each name of a dotted name" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        comptime namespace_var(
            "A",
            "variable_declaration{ kind=let declarations=[variable_declarator{ id=identifier:B " ++
                "init=call_expression{ callee=function_expression{ params=[identifier:B] " ++
                "body=block_statement[return_statement(identifier:B)] } " ++
                "arguments=[logical_expression{ operator=|| left=member_expression{ " ++
                "object=identifier:A property=identifier:B } right=assignment_expression{ " ++
                "operator== left=member_expression{ object=identifier:A property=identifier:B } " ++
                "right=object_expression[] } }] } }] } ",
            "object_expression[]",
        ),
        try parse_namespace_source(gpa, "namespace A.B { export var y; }", 0, &buffer),
    );
}

test "parse_namespace_statement declares a dotted namespace's name after a long body" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    // The body adds many strings to the tree, which moves them, so the name must be read again
    // before it is declared.
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    try source.appendSlice(gpa, "namespace M6.A { export enum Color { Red } ");
    var index: u32 = 0;
    while (index < 200) : (index += 1) {
        try source.print(gpa, "export var long_name_number_{d} = {d}; ", .{ index, index });
    }
    try source.appendSlice(gpa, "}");
    try init_test_parser(gpa, &test_parser, source.items);
    defer deinit_test_parser(gpa, &test_parser);
    _ = try parse_namespaces.parse_namespace_statement(gpa, &test_parser.parser);
    try expect(parse_scopes.is_declared_in_current_scope(&test_parser.parser, "M6"));
}

test "parse_namespace_statement merges with a name the scope declares" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "expression_statement(call_expression{ callee=function_expression{ " ++
            "params=[identifier:N] body=block_statement[expression_statement(member_expression{ " ++
            "object=identifier:N property=identifier:a }) expression_statement(identifier:b)] } " ++
            "arguments=[logical_expression{ operator=|| left=identifier:N " ++
            "right=assignment_expression{ operator== left=identifier:N " ++
            "right=object_expression[] } }] })",
        try parse_namespace_source(
            gpa,
            "namespace N { export var a; } namespace N { a; b; }",
            1,
            &buffer,
        ),
    );
}

test "parse_namespace_statement leaves a name the body declares again alone" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "expression_statement(call_expression{ callee=function_expression{ " ++
            "params=[identifier:N] body=block_statement[variable_declaration{ kind=let " ++
            "declarations=[variable_declarator{ id=identifier:a }] } " ++
            "expression_statement(identifier:a)] } arguments=[logical_expression{ operator=|| " ++
            "left=identifier:N right=assignment_expression{ operator== left=identifier:N " ++
            "right=object_expression[] } }] })",
        try parse_namespace_source(
            gpa,
            "namespace N { export var a; } namespace N { let a; a; }",
            1,
            &buffer,
        ),
    );
}

test "parse_namespace_statement renames the object when the body declares the namespace's name" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "variable_declaration{ kind=var declarations=[variable_declarator{ id=identifier:A " ++
            "init=call_expression{ callee=function_expression{ params=[identifier:A_2] " ++
            "body=block_statement[class_declaration{ id=identifier:A body=[] } " ++
            "expression_statement(assignment_expression{ operator== " ++
            "left=member_expression{ object=identifier:A_2 property=identifier:A } " ++
            "right=identifier:A }) expression_statement(identifier:A_1) " ++
            "return_statement(identifier:A_2)] } arguments=[object_expression[]] } }] }",
        try parse_namespace_source(
            gpa,
            "namespace A { export class A {} A_1; }",
            0,
            &buffer,
        ),
    );
    var nested_buffer: [4096]u8 = undefined;
    const nested = try parse_namespace_source(
        gpa,
        "namespace B { function f() { let B; } }",
        0,
        &nested_buffer,
    );
    try std.testing.expect(std.mem.indexOf(u8, nested, "params=[identifier:B_1]") != null);
}

test "parse_namespace_declaration declares the name, a `let` in a function" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "namespace N { f(); }");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try parse_scopes.enter_scope(gpa, parser, .function);
    const node = (try parse_namespaces.parse_namespace_declaration(gpa, parser, null)).?;
    try expect(parse_scopes.is_declared_in_current_scope(parser, "N"));
    const declaration = syntax_tree.node_at(&test_parser.tree, node).data.variable_declaration;
    try expectEqual(.let, declaration.kind);
    try parse_scopes.exit_scope(gpa, parser);
}

test "parse_namespace_declaration exported from a namespace uses its property" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "namespace I { f(); }");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const outer = try syntax_tree.add_string(gpa, &test_parser.tree, "N");
    const node = (try parse_namespaces.parse_namespace_declaration(gpa, parser, outer)).?;
    const declaration = syntax_tree.node_at(&test_parser.tree, node).data.variable_declaration;
    const declarator = syntax_tree.node_list_items(&test_parser.tree, declaration.declarations)[0];
    const call = syntax_tree.node_at(&test_parser.tree, declarator).data.variable_declarator.init.?;
    const arguments = syntax_tree.node_at(&test_parser.tree, call).data.call_expression.arguments;
    const argument = syntax_tree.node_list_items(&test_parser.tree, arguments)[0];
    try expect_tree(&test_parser, argument, "logical_expression{ operator=|| " ++
        "left=member_expression{ object=identifier:N property=identifier:I } " ++
        "right=assignment_expression{ operator== left=member_expression{ object=identifier:N " ++
        "property=identifier:I } right=object_expression[] } }");
}

test "parse_namespace_statement refuses bad names, bodies and exports" {
    try expect_namespace_error("namespace 1 {}", 1, 11);
    try expect_namespace_error("namespace N", 1, 12);
    try expect_namespace_error("namespace A. {}", 1, 14);
    try expect_namespace_error("namespace N { export 1; }", 1, 22);
    try expect_namespace_error("namespace N { export default 1; }", 1, 22);
    try expect_namespace_error("namespace N { return; }", 1, 15);
}

//
// Parses the namespace `source` with parse_namespace_body called directly, after the word and the
// name, and returns the dump of its node in `buffer`, or "null".
//
fn parse_body_source(gpa: Allocator, source: []const u8, buffer: []u8) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const location = parser.current.location;
    const names = [_]NamespaceName{.{
        .name = try syntax_tree.add_string(gpa, &test_parser.tree, "N"),
        .location = location,
    }};
    const node = try parse_namespaces.parse_namespace_body(gpa, parser, location, &names, null);
    var writer: std.Io.Writer = .fixed(buffer);
    if (node) |index| {
        try dump_node(&writer, &test_parser.tree, index);
    } else {
        try writer.writeAll("null");
    }
    return writer.buffered();
}

test "parse_namespace_body returns null for a body of types and the call otherwise" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings("null", try parse_body_source(gpa, "{ type T = 1; }", &buffer));
    try expectEqualStrings(
        comptime namespace_var("N", "expression_statement(identifier:x) ", "object_expression[]"),
        try parse_body_source(gpa, "{ x; }", &buffer),
    );
}

//
// Reads the elements of the namespace body `source` with parse_namespace_element, one by one, and
// returns the dumps of the statements they push, the sum of their counts and the names they
// collect in `buffer`.
//
fn parse_elements_source(gpa: Allocator, source: []const u8, buffer: []u8) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const namespace = try syntax_tree.add_string(gpa, &test_parser.tree, "N");
    var exported: std.ArrayList(StringReference) = .empty;
    defer exported.deinit(gpa);
    var members: std.ArrayList(StringReference) = .empty;
    defer members.deinit(gpa);
    try parse_scopes.enter_scope(gpa, parser, .function);
    const start = parser_module.begin_list(parser);
    var count: u32 = 0;
    while (parser.current.kind != .end_of_file) {
        count += try parse_namespaces.parse_namespace_element(
            gpa,
            parser,
            namespace,
            &exported,
            &members,
        );
    }
    try parse_scopes.exit_scope(gpa, parser);
    const statements = try parser_module.finish_list(gpa, parser, start);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_value(&writer, &test_parser.tree, statements);
    try writer.print(" {d}", .{count});
    for (exported.items) |name| {
        try writer.print(" {s}", .{syntax_tree.string_bytes(&test_parser.tree, name)});
    }
    try writer.writeAll(" |");
    for (members.items) |name| {
        try writer.print(" {s}", .{syntax_tree.string_bytes(&test_parser.tree, name)});
    }
    return writer.buffered();
}

test "parse_namespace_element counts what runs code and collects exported names" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "[empty_statement] 0 |",
        try parse_elements_source(gpa, "interface I {} export type T = 1;", &buffer),
    );
    try expectEqualStrings(
        "[] 1 |",
        try parse_elements_source(gpa, "export declare const d: number;", &buffer),
    );
    try expectEqualStrings(
        "[] 1 |",
        try parse_elements_source(gpa, "declare function f(): void;", &buffer),
    );
    try expectEqualStrings(
        "[] 0 |",
        try parse_elements_source(gpa, "declare namespace I { type T = 1; }", &buffer),
    );
    try expectEqualStrings(
        "[] 1 a b |",
        try parse_elements_source(gpa, "export let a, b;", &buffer),
    );
    try expectEqualStrings(
        "[] 0 |",
        try parse_elements_source(gpa, "export namespace I {}", &buffer),
    );
}

test "parse_namespace_element counts a function's overload signature as running code" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "[empty_statement] 1 |",
        try parse_elements_source(gpa, "function foo();", &buffer),
    );
    try expectEqualStrings(
        "[empty_statement] 1 |",
        try parse_elements_source(gpa, "async function foo();", &buffer),
    );
    try expectEqualStrings(
        "[empty_statement] 1 |",
        try parse_elements_source(gpa, "export function foo();", &buffer),
    );
}

test "parse_namespace_element declares no variable for an exported one, so a class can share its name" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const result = try parse_elements_source(
        gpa,
        "export class Point {} export var Point = 1; export const Q = 2; class Q {}",
        &buffer,
    );
    try expect(std.mem.endsWith(u8, result, " 4 Point Q | Point"));
}

test "parse_namespace_element reads import aliases, exported or not" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "[variable_declaration{ kind=var declarations=[variable_declarator{ id=identifier:a " ++
            "init=identifier:A }] } " ++ comptime std.mem.trimEnd(u8, property_set(
                "N",
                "b",
                "member_expression{ object=identifier:A property=identifier:C }",
            ), " ") ++ "] 1 b |",
        try parse_elements_source(gpa, "import a = A; export import b = A.C;", &buffer),
    );
}

test "parse_namespace_element collects exported enums and namespaces as members" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const result = try parse_elements_source(
        gpa,
        "export enum E {} export namespace I { f(); } export abstract class C {}",
        &buffer,
    );
    try expect(std.mem.endsWith(u8, result, " 3 | E I C"));
}

test "parse_namespace_exported_variables sets each declarator with a value" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "[" ++ comptime property_set("N", "a", "numeric_literal:1") ++
            "expression_statement(assignment_expression{ operator== left=object_pattern[" ++
            "property{ key=identifier:p value=member_expression{ object=identifier:N " ++
            "property=identifier:p } kind=init } property{ key=identifier:q " ++
            "value=array_pattern[member_expression{ object=identifier:N " ++
            "property=identifier:r }] " ++
            "kind=init } rest_element(member_expression{ object=identifier:N " ++
            "property=identifier:s })] right=identifier:o })] 1 a b p r s |",
        try parse_elements_source(gpa, "export var a = 1, b, { p, q: [r], ...s } = o;", &buffer),
    );
}

test "push_exported_declarators sets a property for each declarator with a value" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "var a = 1, b;");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const namespace = try syntax_tree.add_string(gpa, &test_parser.tree, "N");
    var exported: std.ArrayList(StringReference) = .empty;
    defer exported.deinit(gpa);
    const declaration = try parse_statements.parse_variable_declaration(gpa, parser, true, false);
    const start = parser_module.begin_list(parser);
    try parse_namespaces.push_exported_declarators(gpa, parser, declaration, namespace, &exported);
    const statements = try parser_module.finish_list(gpa, parser, start);
    try expectEqual(1, statements.count);
    try expectEqual(2, exported.items.len);
    try expect_tree(&test_parser, syntax_tree.node_list_items(&test_parser.tree, statements)[0],
        std.mem.trimEnd(u8, property_set("N", "a", "numeric_literal:1"), " "));
}

test "to_namespace_target reaches the names of defaults and leaves holes alone" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "[expression_statement(assignment_expression{ operator== left=array_pattern[" ++
            "assignment_pattern{ left=member_expression{ object=identifier:N " ++
            "property=identifier:a } right=numeric_literal:1 } array_hole member_expression{ " ++
            "object=identifier:N property=identifier:b }] right=identifier:o })] 1 a b |",
        try parse_elements_source(gpa, "export const [a = 1, , b] = o;", &buffer),
    );
}

test "__runs_code counts every statement but the empty one" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "; x;");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const empty = try parse_statements.parse_statement_list_item(gpa, parser);
    const expression = try parse_statements.parse_statement_list_item(gpa, parser);
    try expectEqual(0, parse_namespaces.__runs_code(parser, empty));
    try expectEqual(1, parse_namespaces.__runs_code(parser, expression));
}

test "__declared_name and __add_declared_name find the name a statement declares" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "function f() {} class C {} let v = 1; let [w] = o; x;",
    );
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    var members: std.ArrayList(StringReference) = .empty;
    defer members.deinit(gpa);
    while (parser.current.kind != .end_of_file) {
        const statement = try parse_statements.parse_statement_list_item(gpa, parser);
        try parse_namespaces.__add_declared_name(gpa, parser, statement, &members);
    }
    try expectEqual(3, members.items.len);
    try expectEqualStrings("f", syntax_tree.string_bytes(&test_parser.tree, members.items[0]));
    try expectEqualStrings("C", syntax_tree.string_bytes(&test_parser.tree, members.items[1]));
    try expectEqualStrings("v", syntax_tree.string_bytes(&test_parser.tree, members.items[2]));
}

test "__first_declared_id returns a name and null for a pattern" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "var a, b; var { c } = o;");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const first = try parse_statements.parse_statement_list_item(gpa, parser);
    const second = try parse_statements.parse_statement_list_item(gpa, parser);
    const name_declaration = syntax_tree.node_at(&test_parser.tree, first).data;
    const id = parse_namespaces.__first_declared_id(parser, name_declaration.variable_declaration);
    try expect_tree(&test_parser, id.?, "identifier:a");
    const pattern_declaration = syntax_tree.node_at(&test_parser.tree, second).data;
    try expect(parse_namespaces.__first_declared_id(
        parser,
        pattern_declaration.variable_declaration,
    ) == null);
}

test "__build_export_property builds `namespace.name = name;`" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const namespace = try syntax_tree.add_string(gpa, &test_parser.tree, "N");
    const name = try syntax_tree.add_string(gpa, &test_parser.tree, "f");
    const location: SourceLocation = .{ .line = 1, .column = 1 };
    const node = try parse_namespaces.__build_export_property(
        gpa,
        parser,
        location,
        namespace,
        name,
    );
    try expect_tree(&test_parser, node, std.mem.trimEnd(u8, property_set(
        "N",
        "f",
        "identifier:f",
    ), " "));
}

//
// Parses namespaces that use every rule with `gpa`, for checkAllAllocationFailures.
//
fn parse_namespaces_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "namespace A.B { export var { x, y: [z] } = o; export function f() {} } " ++
            "namespace A { export enum E { K } export namespace C { f(); } x; " ++
            "import a = A.E; export import b = C; } " ++
            "namespace T { type U = 1; }",
    );
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    while (parser.current.kind != .end_of_file) {
        _ = try parse_namespaces.parse_namespace_statement(gpa, parser);
    }
}

test "parse_namespace_statement frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_namespaces_with_allocator,
        .{},
    );
}
