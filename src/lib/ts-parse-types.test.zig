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
// Calls parse_type_member on `source` and checks that it moves past the member to a current
// token of `kind` at `column` on line 1 and returns `is_mapped`.
//
fn expect_member(
    source: []const u8,
    is_mapped: bool,
    kind: tokenizer_module.Token.Kind,
    column: u64,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try expectEqual(is_mapped, try parse_types.parse_type_member(gpa, &test_parser.parser));
    try expectEqual(kind, test_parser.parser.current.kind);
    try expectEqual(1, test_parser.parser.current.location.line);
    try expectEqual(column, test_parser.parser.current.location.column);
    try expectEqual(0, test_parser.tree.nodes.items.len);
}

//
// Calls parse_type_member on `source`, for expect_type_error, which needs a function that
// returns nothing.
//
fn parse_type_member_only(gpa: Allocator, parser: *Parser) parser_module.ParseError!void {
    _ = try parse_types.parse_type_member(gpa, parser);
}

//
// Calls __parse_type_member_bracket on `source` and checks that it returns `expected` and moves
// to a current token of `kind` at `column` on line 1.
//
fn expect_bracket(
    source: []const u8,
    expected: parse_types.BracketMember,
    kind: tokenizer_module.Token.Kind,
    column: u64,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const member = try parse_types.__parse_type_member_bracket(gpa, &test_parser.parser);
    try expectEqual(expected, member);
    try expectEqual(kind, test_parser.parser.current.kind);
    try expectEqual(column, test_parser.parser.current.location.column);
    try expectEqual(0, test_parser.tree.nodes.items.len);
}

//
// Calls __parse_type_member_bracket on `source`, for expect_type_error.
//
fn parse_bracket_only(gpa: Allocator, parser: *Parser) parser_module.ParseError!void {
    _ = try parse_types.__parse_type_member_bracket(gpa, parser);
}

//
// Parses `source` as a type with the allocator under test, for checkAllAllocationFailures.
//
fn parse_type_with_allocator(gpa: Allocator, source: []const u8) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    try parse_types.parse_type(gpa, &test_parser.parser);
}

//
// Parses `source` as a type annotation of what a function returns, with the allocator under
// test, for checkAllAllocationFailures.
//
fn parse_return_type_annotation_with_allocator(gpa: Allocator, source: []const u8) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    try parse_types.parse_return_type_annotation(gpa, &test_parser.parser);
}

//
// Sets up a parser on `source` and checks is_type_start on its first token.
//
fn expect_type_start(source: []const u8, expected: bool) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    try expectEqual(expected, parse_types.is_type_start(&test_parser.parser.current));
}

//
// Sets up a parser on `source` and checks is_contextual_word on its first token and `word`.
//
fn expect_contextual_word(source: []const u8, word: []const u8, expected: bool) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    try expectEqual(expected, parse_types.is_contextual_word(&test_parser.parser.current, word));
}

//
// Sets up a parser on `source` and checks __parse_type_member_is_name on its first token.
//
fn expect_member_name(source: []const u8, expected: bool) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const token = &test_parser.parser.current;
    try expectEqual(expected, parse_types.__parse_type_member_is_name(token));
}

//
// Calls parse_signature_parameters on `source` and checks what it returns and that it stops at
// a token of `kind` at `column` of the first line with no node added.
//
fn expect_signature_parameters(
    source: []const u8,
    is_type: bool,
    kind: tokenizer_module.Token.Kind,
    column: u64,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    try expectEqual(is_type, try parse_types.parse_signature_parameters(gpa, &test_parser.parser));
    try expectEqual(kind, test_parser.parser.current.kind);
    try expectEqual(column, test_parser.parser.current.location.column);
    try expectEqual(0, test_parser.tree.nodes.items.len);
}

//
// Calls __parse_signature_parameters_one on `source` and checks what it returns and that it
// stops at a token of `kind` at `column` of the first line.
//
fn expect_signature_parameter(
    source: []const u8,
    is_type: bool,
    kind: tokenizer_module.Token.Kind,
    column: u64,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    try expectEqual(is_type, try parse_types.__parse_signature_parameters_one(gpa, parser));
    try expectEqual(kind, test_parser.parser.current.kind);
    try expectEqual(column, test_parser.parser.current.location.column);
}

test "parse_type_annotation reads a colon and a type and erases them" {
    try expect_erased(": string)", parse_types.parse_type_annotation, .right_parenthesis, 1, 9);
    try expect_erased(": Date, b", parse_types.parse_type_annotation, .comma, 1, 7);
    try expect_erased(":\n  number {", parse_types.parse_type_annotation, .left_brace, 2, 10);
    try expect_erased(": A | B[] = 1", parse_types.parse_type_annotation, .equal, 1, 11);
}

test "parse_type_annotation refuses a colon with no type" {
    try expect_type_error(": )", parse_types.parse_type_annotation, 1, 3, "Expected a type here.");
    try expect_type_error(
        ":\n  =",
        parse_types.parse_type_annotation,
        2,
        3,
        "Expected a type here.",
    );
    try expect_type_error(
        ": ;",
        parse_types.parse_type_annotation,
        1,
        3,
        "Expected a type here.",
    );
}

test "parse_type_annotation reads a reserved word as a type's name, as TypeScript does" {
    try expect_erased(": class)", parse_types.parse_type_annotation, .right_parenthesis, 1, 8);
}

test "parse_return_type_annotation reads a type or a type predicate" {
    const function = parse_types.parse_return_type_annotation;
    try expect_erased(": string {", function, .left_brace, 1, 10);
    try expect_erased(": x is string {", function, .left_brace, 1, 15);
    try expect_erased(": this is T;", function, .semicolon, 1, 12);
    try expect_erased(": x\nis", function, .identifier, 2, 1);
    try expect_type_error(": x is )", function, 1, 8, "Expected a type here.");
}

test "parse_return_type reads a predicate only with `is` on the name's line" {
    const function = parse_types.parse_return_type;
    try expect_erased("value is Date)", function, .right_parenthesis, 1, 14);
    try expect_erased("is is T)", function, .right_parenthesis, 1, 8);
    try expect_erased("void {", function, .left_brace, 1, 6);
    try expect_erased("(a: T) => a is U;", function, .semicolon, 1, 17);
    try expect_erased("\\u0078 is", function, .identifier, 1, 8);
}

test "parse_return_type reads an assertion predicate with a name on the line of `asserts`" {
    const function = parse_types.parse_return_type;
    try expect_erased("asserts value is string {", function, .left_brace, 1, 25);
    try expect_erased("asserts this;", function, .semicolon, 1, 13);
    try expect_erased("asserts value\nis", function, .identifier, 2, 1);
    try expect_erased("asserts\nvalue", function, .identifier, 2, 1);
    try expect_erased("asserts is string;", function, .semicolon, 1, 18);
    try expect_erased("asserts;", function, .semicolon, 1, 8);
}

test "__parse_return_type_asserts reads `asserts`, a name and any `is type`" {
    const function = parse_types.__parse_return_type_asserts;
    try expect_erased("asserts v is T)", function, .right_parenthesis, 1, 15);
    try expect_erased("asserts v)", function, .right_parenthesis, 1, 10);
    try expect_type_error("asserts v is )", function, 1, 14, "Expected a type here.");
}

test "is_contextual_word matches an unescaped identifier spelling the word" {
    try expect_contextual_word("is", "is", true);
    try expect_contextual_word("keyof T", "keyof", true);
    try expect_contextual_word("is", "keyof", false);
    try expect_contextual_word("\\u0069s", "is", false);
    try expect_contextual_word("\"is\"", "is", false);
}

test "parse_type reads every kind of type and erases it" {
    const function = parse_types.parse_type;
    try expect_erased("string)", function, .right_parenthesis, 1, 7);
    try expect_erased("Map<string, number[]> {", function, .left_brace, 1, 23);
    try expect_erased("\"a\" | \"b\" | 1 | -2 | true | null;", function, .semicolon, 1, 33);
    try expect_erased("{ a: string; b?: number }[] =", function, .equal, 1, 29);
    try expect_erased("[number, string?, ...boolean[]],", function, .comma, 1, 32);
    try expect_erased("(a: number) => void;", function, .semicolon, 1, 20);
    try expect_erased("keyof typeof value;", function, .semicolon, 1, 19);
}

test "parse_type reads import types and erases them without loading the module" {
    const function = parse_types.parse_type;
    try expect_erased("import(\"m\");", function, .semicolon, 1, 12);
    try expect_erased("import(\"m\").A.B<string>;", function, .semicolon, 1, 24);
    try expect_erased(
        "import(\"m\", { with: { \"resolution-mode\": \"import\" } }).A;",
        function,
        .semicolon,
        1,
        57,
    );
    try expect_erased("typeof import(\"m\").A;", function, .semicolon, 1, 21);
    try expect_type_error(
        "import(m)",
        function,
        1,
        8,
        "Expected the module's path as a string here.",
    );
    try expect_type_error("import \"m\"", function, 1, 8, "Expected `(` here.");
}

test "parse_type erases parameter modifiers in function and constructor types" {
    const function = parse_types.parse_type;
    try expect_erased("(public x, private y: T) => void;", function, .semicolon, 1, 33);
    try expect_erased("(readonly x: string) => void;", function, .semicolon, 1, 29);
    try expect_erased("new (protected x) => C;", function, .semicolon, 1, 23);
    try expect_erased("(override readonly x?) => void;", function, .semicolon, 1, 31);
    // `readonly` before a type with no `:`, `,`, `?`, `=` or `)` after its name is the readonly
    // type operator, so the parentheses hold a type.
    try expect_erased("(readonly string[]);", function, .semicolon, 1, 20);
    try expect_type_error("(public x);", function, 1, 11, "Expected `=>` here.");
}

test "parse_heritage_type_reference takes `?.` between names, as TypeScript's parser does" {
    const function = parse_types.parse_heritage_type_reference;
    try expect_erased("A.B {", function, .left_brace, 1, 5);
    try expect_erased("A?.B.C<T> {", function, .left_brace, 1, 11);
    try expect_type_error("A?. {", function, 1, 5, "Expected a name here.");
    try expect_type_error("class {", function, 1, 1, "This reserved word cannot name a type.");
}

test "parse_type refuses what is not a type" {
    try expect_type_error(")", parse_types.parse_type, 1, 1, "Expected a type here.");
    try expect_type_error("=>", parse_types.parse_type, 1, 1, "Expected a type here.");
    try expect_type_error("A |", parse_types.parse_type, 1, 4, "Expected a type here.");
}

test "parse_union_type reads members between bars, with one allowed first" {
    const function = parse_types.parse_union_type;
    try expect_erased("A | B | C)", function, .right_parenthesis, 1, 10);
    try expect_erased("| A | B)", function, .right_parenthesis, 1, 8);
    try expect_erased("A & B | C)", function, .right_parenthesis, 1, 10);
    try expect_type_error("A | )", function, 1, 5, "Expected a type here.");
}

test "parse_intersection_type reads members between ampersands, with one allowed first" {
    const function = parse_types.parse_intersection_type;
    try expect_erased("A & B)", function, .right_parenthesis, 1, 6);
    try expect_erased("& A & B |", function, .pipe, 1, 9);
    try expect_type_error("A & |", function, 1, 5, "Expected a type here.");
}

test "parse_type_operator reads keyof and readonly only before a type on their line" {
    const function = parse_types.parse_type_operator;
    try expect_erased("keyof T)", function, .right_parenthesis, 1, 8);
    try expect_erased("readonly string[])", function, .right_parenthesis, 1, 18);
    try expect_erased("keyof keyof T)", function, .right_parenthesis, 1, 14);
    try expect_erased("keyof\nT", function, .identifier, 2, 1);
    try expect_erased("readonly)", function, .right_parenthesis, 1, 9);
    try expect_erased("keyof =", function, .equal, 1, 7);
}

test "is_type_start is true for each token a type can start with" {
    try expect_type_start("T", true);
    try expect_type_start("(", true);
    try expect_type_start("{", true);
    try expect_type_start("[", true);
    try expect_type_start("\"a\"", true);
    try expect_type_start("1", true);
    try expect_type_start("1n", true);
    try expect_type_start("-", true);
    try expect_type_start("<", true);
    try expect_type_start(")", false);
    try expect_type_start("=", false);
    try expect_type_start("|", false);
}

test "parse_postfix_type reads array and indexed access types on the type's line" {
    const function = parse_types.parse_postfix_type;
    try expect_erased("T[][])", function, .right_parenthesis, 1, 6);
    try expect_erased("T[\"a\"][K])", function, .right_parenthesis, 1, 10);
    try expect_erased("T\n[]", function, .left_bracket, 2, 1);
    try expect_type_error("T[K", function, 1, 4, "Expected `]` here.");
}

test "parse_primary_type reads each primary type" {
    const function = parse_types.parse_primary_type;
    try expect_erased("(A))", function, .right_parenthesis, 1, 4);
    try expect_erased("{}[]", function, .left_bracket, 1, 3);
    try expect_erased("[A][]", function, .left_bracket, 1, 4);
    try expect_erased("'a')", function, .right_parenthesis, 1, 4);
    try expect_erased("-1)", function, .right_parenthesis, 1, 3);
    try expect_erased("typeof a)", function, .right_parenthesis, 1, 9);
    try expect_erased("void)", function, .right_parenthesis, 1, 5);
    try expect_erased("null)", function, .right_parenthesis, 1, 5);
    try expect_erased("this)", function, .right_parenthesis, 1, 5);
    try expect_erased("true)", function, .right_parenthesis, 1, 5);
    try expect_erased("false)", function, .right_parenthesis, 1, 6);
    try expect_erased("Date)", function, .right_parenthesis, 1, 5);
    try expect_erased("<T>() => T)", function, .right_parenthesis, 1, 11);
    try expect_erased("new () => T)", function, .right_parenthesis, 1, 12);
    try expect_erased("abstract new () => T)", function, .right_parenthesis, 1, 21);
    try expect_erased("abstract)", function, .right_parenthesis, 1, 9);
    try expect_erased("abstract\nnew", function, .identifier, 2, 1);
    try expect_type_error("=", function, 1, 1, "Expected a type here.");
    try expect_erased("delete)", function, .right_parenthesis, 1, 7);
}

test "parse_generic_function_type reads type parameters, parameters and a return type" {
    const function = parse_types.parse_generic_function_type;
    try expect_erased("<T>(a: T) => a is T;", function, .semicolon, 1, 20);
    try expect_erased("<T, U extends T = T>() => U;", function, .semicolon, 1, 28);
    try expect_type_error("<>() => T", function, 1, 2, "Expected a type parameter here.");
    try expect_type_error("<T>() T", function, 1, 7, "Expected `=>` here.");
}

test "parse_constructor_type reads `abstract`, `new`, type parameters and parameters" {
    const function = parse_types.parse_constructor_type;
    try expect_erased("new (...a: any[]) => T;", function, .semicolon, 1, 23);
    try expect_erased("new <T>(a: T) => T;", function, .semicolon, 1, 19);
    try expect_erased("abstract new () => object;", function, .semicolon, 1, 26);
    try expect_type_error("new T", function, 1, 5, "Expected `(` here.");
    try expect_type_error("new <T> => T", function, 1, 9, "Expected `(` here.");
}

test "__parse_function_type_rest reads parameters, `=>` and a return type" {
    const function = parse_types.__parse_function_type_rest;
    try expect_erased("(a: T, b?: U) => void;", function, .semicolon, 1, 22);
    try expect_type_error("=> T", function, 1, 1, "Expected `(` here.");
    try expect_type_error("(a)", function, 1, 4, "Expected `=>` here.");
    try expect_type_error("() =>", function, 1, 6, "Expected a type here.");
}

test "parse_literal_type reads strings, numbers and BigInts" {
    const function = parse_types.parse_literal_type;
    try expect_erased("\"a\")", function, .right_parenthesis, 1, 4);
    try expect_erased("1.5)", function, .right_parenthesis, 1, 4);
    try expect_erased("-1)", function, .right_parenthesis, 1, 3);
    try expect_erased("10n)", function, .right_parenthesis, 1, 4);
    try expect_erased("- 2n)", function, .right_parenthesis, 1, 5);
    try expect_type_error("-a", function, 1, 2, "Expected a number here.");
    try expect_type_error("-\"a\"", function, 1, 2, "Expected a number here.");
}

test "parse_type_reference reads a name and type arguments on its line" {
    const function = parse_types.parse_type_reference;
    try expect_erased("string)", function, .right_parenthesis, 1, 7);
    try expect_erased("of {", function, .left_brace, 1, 4);
    try expect_erased("Map<K, V>)", function, .right_parenthesis, 1, 10);
    try expect_erased("Intl.Locale)", function, .right_parenthesis, 1, 12);
    try expect_erased("Array<Array<T>>)", function, .right_parenthesis, 1, 16);
    try expect_erased("A\n<B>", function, .less, 2, 1);
}

test "parse_type_reference refuses what cannot name a type" {
    const function = parse_types.parse_type_reference;
    try expect_type_error("1", function, 1, 1, "Expected a type here.");
    try expect_type_error("Map<K", function, 1, 6, "Expected `>` here.");
    try expect_type_error("break.)", function, 1, 7, "Expected a name here.");
}

test "parse_type_reference reads a reserved word as a name, as TypeScript's parser does" {
    const function = parse_types.parse_type_reference;
    try expect_erased("class)", function, .right_parenthesis, 1, 6);
    try expect_erased("await)", function, .right_parenthesis, 1, 6);
    try expect_erased("break.a<T>)", function, .right_parenthesis, 1, 11);
}

test "parse_type_name reads names joined by periods" {
    const function = parse_types.parse_type_name;
    try expect_erased("a.b.c)", function, .right_parenthesis, 1, 6);
    try expect_erased("a.class)", function, .right_parenthesis, 1, 8);
    try expect_erased("a<", function, .less, 1, 2);
    try expect_type_error("a.)", function, 1, 3, "Expected a name here.");
    try expect_type_error("(", function, 1, 1, "Expected a type here.");
    try expect_type_error("void", function, 1, 1, "This reserved word cannot name a type.");
}

test "parse_type_arguments reads types between angle brackets" {
    const function = parse_types.parse_type_arguments;
    try expect_erased("<A>)", function, .right_parenthesis, 1, 4);
    try expect_erased("<A, B,>)", function, .right_parenthesis, 1, 8);
    try expect_erased("<A>= 1", function, .equal, 1, 4);
    try expect_erased("<A>> 1", function, .greater, 1, 4);
    try expect_erased("<A>>= 1", function, .greater_equal, 1, 4);
    try expect_erased("<A>>> 1", function, .greater_greater, 1, 4);
    try expect_erased("<A>>>= 1", function, .greater_greater_equal, 1, 4);
    try expect_type_error("<A B>", function, 1, 4, "Expected `>` here.");
    try expect_type_error("<>", function, 1, 2, "Expected a type here.");
}

test "is_greater is true for each token that starts with `>`" {
    try expectEqual(true, parse_types.is_greater(.greater));
    try expectEqual(true, parse_types.is_greater(.greater_equal));
    try expectEqual(true, parse_types.is_greater(.greater_greater));
    try expectEqual(true, parse_types.is_greater(.greater_greater_equal));
    try expectEqual(true, parse_types.is_greater(.greater_greater_greater));
    try expectEqual(true, parse_types.is_greater(.greater_greater_greater_equal));
    try expectEqual(false, parse_types.is_greater(.less));
    try expectEqual(false, parse_types.is_greater(.arrow));
}

test "expect_greater moves past one `>` and leaves the rest of the token" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, ">>> a");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try parse_types.expect_greater(gpa, parser);
    try expectEqual(.greater_greater, parser.current.kind);
    try expectEqual(1, parser.previous_end);
    try parse_types.expect_greater(gpa, parser);
    try expectEqual(.greater, parser.current.kind);
    try expectEqual(3, parser.current.location.column);
    try parse_types.expect_greater(gpa, parser);
    try expectEqual(.identifier, parser.current.kind);
    try expectEqual(3, parser.previous_end);
    try expectError(error.InvalidSyntax, parse_types.expect_greater(gpa, parser));
    try expectEqualStrings("Expected `>` here.", test_parser.diagnostic.message);
}

test "expect_greater splits a `>>` while tokens wait in the lookahead" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, ">> (a)");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    _ = try parser_module.peek_at(gpa, parser, 3);
    try parse_types.expect_greater(gpa, parser);
    try expectEqual(.greater, parser.current.kind);
    try expectEqual(.left_parenthesis, parser.peeked.?.kind);
    try parse_types.expect_greater(gpa, parser);
    try expectEqual(.left_parenthesis, parser.current.kind);
    try expectEqual(.identifier, parser.peeked.?.kind);
}

test "parse_type_query reads typeof, a name and type arguments" {
    const function = parse_types.parse_type_query;
    try expect_erased("typeof a)", function, .right_parenthesis, 1, 9);
    try expect_erased("typeof a.b.c)", function, .right_parenthesis, 1, 13);
    try expect_erased("typeof f<T>)", function, .right_parenthesis, 1, 12);
    try expect_erased("typeof f\n<T>", function, .less, 2, 1);
    try expect_type_error("typeof 1", function, 1, 8, "Expected a name here.");
    try expect_type_error("typeof a.)", function, 1, 10, "Expected a name here.");
}

test "parse_parenthesized_type reads a parenthesized type or a function type" {
    const function = parse_types.parse_parenthesized_type;
    try expect_erased("(A | B)[]", function, .left_bracket, 1, 8);
    try expect_erased("() => void;", function, .semicolon, 1, 11);
    try expect_erased("(a: T, b?: U) => R;", function, .semicolon, 1, 19);
    try expect_erased("(...a: T[]) => R;", function, .semicolon, 1, 17);
    try expect_erased("({ a }: T, [b]: U) => R;", function, .semicolon, 1, 24);
    try expect_erased("(x) => x is T;", function, .semicolon, 1, 14);
    try expect_erased("(this: T, a,) => R;", function, .semicolon, 1, 19);
}

test "parse_parenthesized_type refuses parameters with no `=>` after them" {
    const function = parse_types.parse_parenthesized_type;
    try expect_type_error("(a, b);", function, 1, 7, "Expected `=>` here.");
    try expect_type_error("(a: T);", function, 1, 7, "Expected `=>` here.");
    try expect_type_error("();", function, 1, 3, "Expected `=>` here.");
    try expect_type_error("(a b)", function, 1, 4, "Expected `,` or `)` here.");
    try expect_type_error("() =>", function, 1, 6, "Expected a type here.");
}

test "parse_signature_parameters returns whether the parameters could be a type" {
    try expect_signature_parameters("(A);", true, .semicolon, 4);
    try expect_signature_parameters("();", false, .semicolon, 3);
    try expect_signature_parameters("(A,);", false, .semicolon, 5);
    try expect_signature_parameters("(a, b);", false, .semicolon, 7);
    try expect_signature_parameters("(a?);", false, .semicolon, 5);
    try expect_signature_parameters("(...a);", false, .semicolon, 7);
    try expect_signature_parameters("(a: T);", false, .semicolon, 7);
}

test "__parse_signature_parameters_one returns whether the parameter was a type alone" {
    try expect_signature_parameter("A)", true, .right_parenthesis, 2);
    try expect_signature_parameter("...a)", false, .right_parenthesis, 5);
    try expect_signature_parameter("a?)", false, .right_parenthesis, 3);
    try expect_signature_parameter("a: T,", false, .comma, 5);
    try expect_signature_parameter("a?: T)", false, .right_parenthesis, 6);
    try expect_signature_parameter("a = 1)", false, .right_parenthesis, 6);
    try expect_signature_parameter("a: T = f(b))", false, .right_parenthesis, 12);
}

test "parse_object_type erases a signature's parameter initializers with no node left" {
    const function = parse_types.parse_object_type;
    try expect_erased("{ (x = 1); foo(x: number, y = f(1)); };", function, .semicolon, 1, 39);
}

test "parse_object_type refuses a mapped type's member beside other members" {
    const function = parse_types.parse_object_type;
    const message = "A mapped type cannot stand beside other members.";
    try expect_type_error("{ a: T; [K in U]: V }", function, 1, 9, message);
    try expect_type_error("{ [K in U]: V; a: T }", function, 1, 16, message);
}

test "parse_object_type reads members separated by semicolons, commas or line breaks" {
    const function = parse_types.parse_object_type;
    try expect_erased("{})", function, .right_parenthesis, 1, 3);
    try expect_erased("{ a: T; b?: U, c\n d })", function, .right_parenthesis, 2, 5);
    try expect_erased("{ m(): void; }[]", function, .left_bracket, 1, 15);
    try expect_type_error("{ a b }", function, 1, 5, "Expected `;`, `,` or `}` here.");
    try expect_type_error("{ a: T", function, 1, 7, "Expected `;`, `,` or `}` here.");
}

test "parse_type_member reads get and set accessor signatures" {
    const function = parse_type_member_only;
    try expect_member("get size(): number;", false, .semicolon, 19);
    try expect_member("set size(value: number),", false, .comma, 24);
    try expect_member("get [key]?(): T }", false, .right_brace, 17);
    try expect_member("get(): T;", false, .semicolon, 9);
    try expect_member("set: T;", false, .semicolon, 7);
    try expect_erased("get\nsize: T;", function, .identifier, 2, 1);
    try expect_type_error("get size: number;", function, 1, 9, "Expected `(` here.");
    try expect_type_error(
        "get [key: string]: T;",
        function,
        1,
        5,
        "Expected the accessor's name here.",
    );
}

test "__parse_type_member_is_accessor finds `get` or `set` before a name on its line" {
    try expect_type_member_accessor("get size()", true);
    try expect_type_member_accessor("set [key]()", true);
    try expect_type_member_accessor("set \"a\"()", true);
    try expect_type_member_accessor("get()", false);
    try expect_type_member_accessor("get\nsize", false);
    try expect_type_member_accessor("size()", false);
}

//
// Sets up a parser on `source` and checks __parse_type_member_is_accessor on its first token.
//
fn expect_type_member_accessor(source: []const u8, expected: bool) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const result = try parse_types.__parse_type_member_is_accessor(gpa, &test_parser.parser);
    try expectEqual(expected, result);
}

test "parse_type_member reads each kind of member" {
    try expect_member("(a: T): R;", false, .semicolon, 10);
    try expect_member("new (a: T): R;", false, .semicolon, 14);
    try expect_member("new: T;", false, .semicolon, 7);
    try expect_member("readonly a: T;", false, .semicolon, 14);
    try expect_member("readonly: T;", false, .semicolon, 12);
    try expect_member("readonly [k: string]: T;", false, .semicolon, 24);
    try expect_member("[k: string]: T;", false, .semicolon, 15);
    try expect_member("\"a b\": T;", false, .semicolon, 9);
    try expect_member("1?: T;", false, .semicolon, 6);
    try expect_member("m?<T>(a: T): T;", false, .semicolon, 15);
    try expect_member("<T>(a: T): T;", false, .semicolon, 13);
    try expect_member("new <T>(): T;", false, .semicolon, 13);
    try expect_member("m?(): T;", false, .semicolon, 8);
    try expect_member("class;", false, .semicolon, 6);
    try expect_member("[Symbol.iterator](): T;", false, .semicolon, 23);
    try expect_member("[\"a\"]?: T;", false, .semicolon, 10);
    try expect_member("[K in keyof T]: T[K] }", true, .right_brace, 22);
    try expect_member("-readonly [K in A]-?: B }", true, .right_brace, 25);
    try expect_member("+readonly [K in A]+?: B }", true, .right_brace, 25);
    const function = parse_type_member_only;
    try expect_type_error("m<T>;", function, 1, 5, "Expected `(` here.");
    try expect_type_error(")", function, 1, 1, "Expected a type member here.");
    try expect_type_error("a: ;", function, 1, 4, "Expected a type here.");
    try expect_type_error("-a: T", function, 1, 2, "Expected `readonly` here.");
    try expect_type_error(
        "-readonly a: T",
        function,
        1,
        11,
        "Only a mapped type's member can add or remove `readonly`.",
    );
    try expect_type_error(
        "+readonly [k: T]: U",
        function,
        1,
        11,
        "Only a mapped type's member can add or remove `readonly`.",
    );
}

test "__parse_type_member_bracket tells index signatures, mapped types and names apart" {
    try expect_bracket("[k: string]: T;", .index_signature, .semicolon, 15);
    try expect_bracket("[K in A]: B }", .mapped, .right_brace, 13);
    try expect_bracket("[Symbol.iterator]()", .computed_name, .left_parenthesis, 18);
    try expect_bracket("[a]: T", .computed_name, .colon, 4);
    try expect_bracket("[\"a\"]: T", .computed_name, .colon, 6);
    try expect_bracket("[1]: T", .computed_name, .colon, 4);
    const function = parse_bracket_only;
    try expect_type_error("[(a)]", function, 1, 2, "Expected a name here.");
    try expect_type_error("[a.b: T]", function, 1, 5, "Expected `]` here.");
    try expect_type_error("[1 : T]", function, 1, 4, "Expected `]` here.");
    try expect_type_error("[class]", function, 1, 2, "This reserved word cannot name a type.");
}

test "parse_mapped_type_member_rest reads the keys, `as`, `?` and the type" {
    const function = parse_types.parse_mapped_type_member_rest;
    try expect_erased("K in keyof T]: T[K] }", function, .right_brace, 1, 21);
    try expect_erased("K in A as `x${K}`]?: B }", function, .right_brace, 1, 24);
    try expect_erased("K in A] }", function, .right_brace, 1, 9);
    try expect_erased("K in A]-?: B }", function, .right_brace, 1, 14);
    try expect_type_error("K in A]-: B", function, 1, 9, "Expected `?` here.");
    try expect_type_error("K in A: B", function, 1, 7, "Expected `]` here.");
    try expect_type_error("in in A]", function, 1, 1, "This reserved word cannot name a type.");
}

test "__parse_type_member_is_name is true for names, strings and numbers" {
    try expect_member_name("a", true);
    try expect_member_name("delete", true);
    try expect_member_name("\"a\"", true);
    try expect_member_name("1", true);
    try expect_member_name("[", false);
    try expect_member_name("(", false);
}

test "parse_call_signature reads parameters and what the call returns" {
    const function = parse_types.parse_call_signature;
    try expect_erased("();", function, .semicolon, 1, 3);
    try expect_erased("(a: T): R;", function, .semicolon, 1, 10);
    try expect_erased("(a): a is T;", function, .semicolon, 1, 12);
    try expect_type_error("(a: T): ;", function, 1, 9, "Expected a type here.");
    try expect_erased("<T, U>(a: T): U;", function, .semicolon, 1, 16);
    try expect_type_error("<T>: R", function, 1, 4, "Expected `(` here.");
}

test "parse_index_signature_rest reads a name, its type and the type of the values" {
    const function = parse_types.parse_index_signature_rest;
    try expect_erased("key: string]: unknown;", function, .semicolon, 1, 22);
    try expect_type_error("k]: T", function, 1, 2, "Expected `:` here.");
    try expect_type_error("k: T: T", function, 1, 5, "Expected `]` here.");
    try expect_type_error("k: T];", function, 1, 6, "Expected `:` here.");
}

test "parse_type reads conditional types, with `extends` on the checked type's line" {
    const function = parse_types.parse_type;
    try expect_erased("T extends U ? X : Y)", function, .right_parenthesis, 1, 20);
    try expect_erased("A | B extends C ? D : E)", function, .right_parenthesis, 1, 24);
    try expect_erased(
        "T extends A ? B : T extends C ? D : E)",
        function,
        .right_parenthesis,
        1,
        38,
    );
    try expect_erased(
        "T extends (A extends B ? C : D) ? E : F)",
        function,
        .right_parenthesis,
        1,
        40,
    );
    try expect_erased(
        "T extends A ? B extends C ? D : E : F)",
        function,
        .right_parenthesis,
        1,
        38,
    );
    try expect_erased("T\nextends", function, .identifier, 2, 1);
    try expect_type_error("T extends A extends B ? C : D", function, 1, 13, "Expected `?` here.");
    try expect_type_error("T extends A ? B ;", function, 1, 17, "Expected `:` here.");
}

test "__parse_type_conditional_rest reads `extends`, `?` and `:` with a type after each" {
    const function = parse_types.__parse_type_conditional_rest;
    try expect_erased("extends U ? X : Y)", function, .right_parenthesis, 1, 18);
    try expect_erased("extends (infer E)[] ? E : never)", function, .right_parenthesis, 1, 32);
    try expect_type_error("extends U : X", function, 1, 11, "Expected `?` here.");
}

test "parse_infer_type reads `infer`, a name and a constraint" {
    const function = parse_types.parse_infer_type;
    try expect_erased("infer E)", function, .right_parenthesis, 1, 8);
    try expect_erased("infer E extends string)", function, .right_parenthesis, 1, 23);
    try expect_erased("infer E extends A ? B : C;", function, .semicolon, 1, 26);
    try expect_type_error("infer E extends A ? B C", function, 1, 23, "Expected `:` here.");
    try expect_type_error("infer class", function, 1, 7, "This reserved word cannot name a type.");
}

test "parse_infer_type leaves a `?` to a conditional type around an `extends` operand" {
    const function = parse_types.parse_type;
    try expect_erased("T extends infer U extends number ? 1 : 0;", function, .semicolon, 1, 41);
    try expect_erased(
        "T extends (infer U extends number ? 1 : 0) ? 1 : 0;",
        function,
        .semicolon,
        1,
        51,
    );
}

test "parse_type_operator reads `infer` and `unique` before a type on their line" {
    const function = parse_types.parse_type_operator;
    try expect_erased("unique symbol;", function, .semicolon, 1, 14);
    try expect_erased("infer U;", function, .semicolon, 1, 8);
    try expect_erased("infer;", function, .semicolon, 1, 6);
    try expect_erased("infer\nU", function, .identifier, 2, 1);
    try expect_erased("unique\nU", function, .identifier, 2, 1);
}

test "parse_template_literal_type reads each part and the type in each substitution" {
    const function = parse_types.parse_template_literal_type;
    try expect_erased("`a`;", function, .semicolon, 1, 4);
    try expect_erased("`a${T}b`;", function, .semicolon, 1, 9);
    try expect_erased("`${A}-${B | C}`;", function, .semicolon, 1, 16);
    try expect_erased("`${`${A}`}`;", function, .semicolon, 1, 12);
    try expect_type_error("`${A B}`", function, 1, 6, "Expected `}` here.");
}

test "parse_tuple_type reads elements with and without labels" {
    const function = parse_types.parse_tuple_type;
    try expect_erased("[])", function, .right_parenthesis, 1, 3);
    try expect_erased("[A, B?, ...C[]])", function, .right_parenthesis, 1, 16);
    try expect_erased("[a: A, b?: B, ...c: C[]])", function, .right_parenthesis, 1, 25);
    try expect_erased("[A,])", function, .right_parenthesis, 1, 5);
    try expect_type_error("[A B]", function, 1, 4, "Expected `,` or `]` here.");
    try expect_type_error("[A,,]", function, 1, 4, "Expected a type here.");
}

test "ts-parse-types.zig frees everything when memory runs out" {
    const gpa = std.testing.allocator;
    try std.testing.checkAllAllocationFailures(gpa, parse_type_with_allocator, .{
        "{ a: Map<string, T[]>; [k: string]: [x: A, ...B[]] } | ((a?: T) => typeof b)" ++
            " | (T extends (infer E extends A)[] ? `a${E}` : unique symbol)" ++
            " | { -readonly [K in keyof T as `k${K}`]-?: T[K] } | { [Symbol.iterator](): T }" ++
            " | { <U>(a: U): U; new <V = T>(): V } | (<W extends T>(w: W) => W)" ++
            " | (abstract new () => T)",
    });
    try std.testing.checkAllAllocationFailures(gpa, parse_return_type_annotation_with_allocator, .{
        ": value is Array<Array<string>>",
    });
}
