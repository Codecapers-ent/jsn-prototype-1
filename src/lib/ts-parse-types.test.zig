//
// Tests ts-parse-types.zig: each function is called directly on a parser reading a short source,
// with the current token where the function expects it, and checked to move past the type and
// add no node to the tree. Each error case checks the line, column and message of the
// diagnostic. Each function is also run under checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("ts-parser.zig");
const parse_types = @import("ts-parse-types.zig");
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
    location: SourceLocation,
) Allocator.Error!void {
    _ = context;
    _ = gpa;
    _ = specifier;
    _ = location;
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
// Parses a type annotation with the allocator under test, for checkAllAllocationFailures.
//
fn parse_type_annotation_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, ": Date, b");
    defer deinit_test_parser(gpa, &test_parser);
    try parse_types.parse_type_annotation(gpa, &test_parser.parser);
}

//
// Parses a type with the allocator under test, for checkAllAllocationFailures.
//
fn parse_type_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "string)");
    defer deinit_test_parser(gpa, &test_parser);
    try parse_types.parse_type(gpa, &test_parser.parser);
}

//
// Parses a type reference with the allocator under test, for checkAllAllocationFailures.
//
fn parse_type_reference_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "Date {");
    defer deinit_test_parser(gpa, &test_parser);
    try parse_types.parse_type_reference(gpa, &test_parser.parser);
}

//
// Checks parse_type_annotation reads the `:` and the type after it, erases both, and stops at
// the token after the type, on one line or across lines.
//
test "parse_type_annotation reads a colon and a type and erases them" {
    try expect_erased(": string)", parse_types.parse_type_annotation, .right_parenthesis, 1, 9);
    try expect_erased(": Date, b", parse_types.parse_type_annotation, .comma, 1, 7);
    try expect_erased(":\n  number {", parse_types.parse_type_annotation, .left_brace, 2, 10);
    try expect_erased(": T = 1", parse_types.parse_type_annotation, .equal, 1, 5);
}

//
// Checks parse_type_annotation refuses a colon with no type after it, at the token where the
// type should be.
//
test "parse_type_annotation refuses a colon with no type" {
    try expect_type_error(": )", parse_types.parse_type_annotation, 1, 3, "Expected a type here.");
    try expect_type_error(
        ":\n  1",
        parse_types.parse_type_annotation,
        2,
        3,
        "Expected a type here.",
    );
    try expect_type_error(
        ": class",
        parse_types.parse_type_annotation,
        1,
        3,
        "This reserved word cannot name a type.",
    );
}

//
// Checks parse_type reads a type reference and erases it, stopping at the token after it.
//
test "parse_type reads a type reference and erases it" {
    try expect_erased("string)", parse_types.parse_type, .right_parenthesis, 1, 7);
    try expect_erased("Date {", parse_types.parse_type, .left_brace, 1, 6);
}

//
// Checks parse_type refuses a token that cannot start a type.
//
test "parse_type refuses what is not a type" {
    try expect_type_error("(", parse_types.parse_type, 1, 1, "Expected a type here.");
    try expect_type_error("\"a\"", parse_types.parse_type, 1, 1, "Expected a type here.");
}

//
// Checks parse_type_reference reads any name that is no reserved word, contextual keywords
// included, and erases it.
//
test "parse_type_reference reads a type's name and erases it" {
    try expect_erased("string)", parse_types.parse_type_reference, .right_parenthesis, 1, 7);
    try expect_erased("Date,", parse_types.parse_type_reference, .comma, 1, 5);
    try expect_erased("of {", parse_types.parse_type_reference, .left_brace, 1, 4);
    try expect_erased("_Point2D =", parse_types.parse_type_reference, .equal, 1, 10);
}

//
// Checks parse_type_reference refuses a token that is not a name, and a reserved word, with a
// message for each.
//
test "parse_type_reference refuses what cannot name a type" {
    try expect_type_error("1", parse_types.parse_type_reference, 1, 1, "Expected a type here.");
    try expect_type_error(")", parse_types.parse_type_reference, 1, 1, "Expected a type here.");
    try expect_type_error(
        "class",
        parse_types.parse_type_reference,
        1,
        1,
        "This reserved word cannot name a type.",
    );
    try expect_type_error(
        "await",
        parse_types.parse_type_reference,
        1,
        1,
        "This reserved word cannot name a type.",
    );
}

//
// Checks each function frees everything when an allocation fails while it reads a type.
//
test "ts-parse-types.zig frees everything when memory runs out" {
    const gpa = std.testing.allocator;
    try std.testing.checkAllAllocationFailures(gpa, parse_type_annotation_with_allocator, .{});
    try std.testing.checkAllAllocationFailures(gpa, parse_type_with_allocator, .{});
    try std.testing.checkAllAllocationFailures(gpa, parse_type_reference_with_allocator, .{});
}
