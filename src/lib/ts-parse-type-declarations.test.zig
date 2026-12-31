//
// Tests ts-parse-type-declarations.zig: each function is called directly on a parser reading a
// short source, with the current token where the function expects it, and checked to move past
// the declaration and add no node to the tree. Each error case checks the line, column and
// message of the diagnostic. The rules are also run under checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("ts-parser.zig");
const parse_type_declarations = @import("ts-parse-type-declarations.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const Parser = parser_module.Parser;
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
// Calls `function`, as function(gpa, parser), on `source` and checks that it moves past the type
// to a current token of `kind` at `line` and `column`, and adds no node to the tree.
//
fn expect_erased(
    source: []const u8,
    comptime function: anytype,
    kind: tokenizer_module.Token.Kind,
    line: u64,
    column: u64,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try function(gpa, &test_parser.parser);
    try expectEqual(kind, test_parser.parser.current.kind);
    try expectEqual(line, test_parser.parser.current.location.line);
    try expectEqual(column, test_parser.parser.current.location.column);
    try expectEqual(0, test_parser.tree.nodes.items.len);
}

//
// Calls `function`, as function(gpa, parser), on `source` and checks that it fails with
// `message` at `line` and `column`.
//
fn expect_type_error(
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
    try expectEqual(0, test_parser.tree.nodes.items.len);
}

//
// Parses `source` as a type declaration with the allocator under test, for
// checkAllAllocationFailures.
//
fn parse_type_declaration_with_allocator(gpa: Allocator, source: []const u8) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    try parse_type_declarations.parse_type_declaration(gpa, &test_parser.parser);
}

//
// Sets up a parser on `source` and checks what is_type_declaration_start returns for it.
//
fn expect_declaration_start(source: []const u8, expected: bool) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    try expectEqual(expected, try parse_type_declarations.is_type_declaration_start(gpa, parser));
}

test "is_type_declaration_start needs `interface` or `type` and a name on one line" {
    try expect_declaration_start("interface A {}", true);
    try expect_declaration_start("type A = B", true);
    try expect_declaration_start("type = 1", false);
    try expect_declaration_start("type\nA = B", false);
    try expect_declaration_start("interface\nA {}", false);
    try expect_declaration_start("type class", false);
    try expect_declaration_start("types A", false);
    try expect_declaration_start("t\\u0079pe A = B", false);
    try expect_declaration_start("a", false);
}

test "parse_type_declaration reads an interface or a type alias and erases it" {
    const function = parse_type_declarations.parse_type_declaration;
    try expect_erased("interface A { a: T }\nb", function, .identifier, 2, 1);
    try expect_erased("type A = B | C;\nb", function, .identifier, 2, 1);
}

test "parse_interface_declaration reads a name, type parameters, extends and a body" {
    const function = parse_type_declarations.parse_interface_declaration;
    try expect_erased("interface A {} b", function, .identifier, 1, 16);
    try expect_erased("interface A<T> { a: T; b(): void } c", function, .identifier, 1, 36);
    try expect_erased("interface A extends B, C<D> {}\n", function, .end_of_file, 2, 1);
    try expect_type_error("interface A", function, 1, 12, "Expected `{` here.");
    try expect_type_error("interface A extends {}", function, 1, 21, "Expected a type here.");
    try expect_type_error("interface A extends B C {}", function, 1, 23, "Expected `{` here.");
}

test "parse_type_alias_declaration reads a name, type parameters, `=`, a type and `;`" {
    const function = parse_type_declarations.parse_type_alias_declaration;
    try expect_erased("type A = string; b", function, .identifier, 1, 18);
    try expect_erased("type A<T, U = T> = [T, U]\nb", function, .identifier, 2, 1);
    try expect_erased("type A = { a: string }\n}", function, .right_brace, 2, 1);
    try expect_type_error("type A string", function, 1, 8, "Expected `=` here.");
    try expect_type_error("type A = ;", function, 1, 10, "Expected a type here.");
    try expect_type_error(
        "type A = B C",
        function,
        1,
        12,
        "Expected `;` or a new line here.",
    );
}

test "__parse_type_declaration_name reads a name and any type parameters" {
    const function = parse_type_declarations.__parse_type_declaration_name;
    try expect_erased("A =", function, .equal, 1, 3);
    try expect_erased("A<T> =", function, .equal, 1, 6);
    try expect_type_error("A<> =", function, 1, 3, "Expected a type parameter here.");
}

test "parse_type_parameters reads parameters between angle brackets" {
    const function = parse_type_declarations.parse_type_parameters;
    try expect_erased("<T> =", function, .equal, 1, 5);
    try expect_erased("<T, U,> =", function, .equal, 1, 9);
    try expect_erased("<T extends Array<U>> =", function, .equal, 1, 22);
    try expect_type_error("<T U>", function, 1, 4, "Expected `,` or `>` here.");
    try expect_type_error("<T", function, 1, 3, "Expected `,` or `>` here.");
}

test "parse_type_parameter reads const, a name, a constraint and a default" {
    const function = parse_type_declarations.parse_type_parameter;
    try expect_erased("T>", function, .greater, 1, 2);
    try expect_erased("const T>", function, .greater, 1, 8);
    try expect_erased("T extends string = \"a\">", function, .greater, 1, 23);
    try expect_erased("T = number,", function, .comma, 1, 11);
    try expect_type_error("1", function, 1, 1, "Expected a type parameter here.");
    try expect_type_error("class", function, 1, 1, "Expected a type parameter here.");
    try expect_type_error("T extends >", function, 1, 11, "Expected a type here.");
}

//
// Sets up a parser on `source`, runs parse_type_assertion_or_type_parameters on it and checks
// what it returns, that it moves past the `>` to a current token at `column` of line 1, and that
// it adds no node to the tree.
//
fn expect_assertion_or_parameters(source: []const u8, expected: bool, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    const function = parse_type_declarations.parse_type_assertion_or_type_parameters;
    try expectEqual(expected, try function(gpa, parser));
    try expectEqual(1, parser.current.location.line);
    try expectEqual(column, parser.current.location.column);
    try expectEqual(0, test_parser.tree.nodes.items.len);
}

//
// Calls parse_type_assertion_or_type_parameters and drops its result, so expect_type_error can
// check its errors.
//
fn parse_assertion_or_parameters(gpa: Allocator, parser: *Parser) !void {
    _ = try parse_type_declarations.parse_type_assertion_or_type_parameters(gpa, parser);
}

test "parse_type_assertion_or_type_parameters tells type parameters from a type" {
    try expect_assertion_or_parameters("<number>x", false, 9);
    try expect_assertion_or_parameters("<Array<T>>x", false, 11);
    try expect_assertion_or_parameters("<T,>(x) => x", true, 5);
    try expect_assertion_or_parameters("<T, U>(x) => x", true, 7);
    try expect_assertion_or_parameters("<const T>(x) => x", true, 10);
    try expect_assertion_or_parameters("<T extends object>(x) => x", true, 19);
    try expect_assertion_or_parameters("<T = string>(x) => x", true, 13);
    try expect_type_error("<>x", parse_assertion_or_parameters, 1, 2, "Expected a type here.");
    try expect_type_error("<T U>", parse_assertion_or_parameters, 1, 4, "Expected `>` here.");
}

test "ts-parse-type-declarations.zig frees everything when memory runs out" {
    const gpa = std.testing.allocator;
    try std.testing.checkAllAllocationFailures(gpa, parse_type_declaration_with_allocator, .{
        "interface A<T extends B = C> extends D<T>, E { a: T; m(): Array<Array<T>> }",
    });
    try std.testing.checkAllAllocationFailures(gpa, parse_type_declaration_with_allocator, .{
        "type F<const T> = (value: T) => value is T;",
    });
    try std.testing.checkAllAllocationFailures(gpa, parse_assertion_with_allocator, .{
        "<const T extends Array<U> = V, W,>",
    });
}

//
// Parses `source` as a type assertion or type parameters with the allocator under test, for
// checkAllAllocationFailures.
//
fn parse_assertion_with_allocator(gpa: Allocator, source: []const u8) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    try parse_assertion_or_parameters(gpa, &test_parser.parser);
}
