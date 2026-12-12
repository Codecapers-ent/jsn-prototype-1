//
// Tests the tokenizer: that it splits the example program into the right tokens, that each helper
// finds the right token boundaries and that each kind of bad input gives a Diagnostic at the right
// offset.
//

const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const diagnostic_module = @import("diagnostic.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Diagnostic = diagnostic_module.Diagnostic;
const Token = tokenizer.Token;

//
// The example program from examples/hello.js.
//
const hello_source =
    \\function main() {
    \\  console.log("Hello, world!")
    \\}
    \\
    \\main()
    \\
;

//
// Checks the example program splits into the tokens the grammar expects, with the right text.
//
test "tokenize splits the example program" {
    var diagnostic: Diagnostic = undefined;
    const tokens = try tokenizer.tokenize(std.testing.allocator, hello_source, &diagnostic);
    defer std.testing.allocator.free(tokens);

    const expected_kinds = [_]Token.Kind{
        .keyword_function,
        .identifier,
        .left_parenthesis,
        .right_parenthesis,
        .left_brace,
        .identifier,
        .period,
        .identifier,
        .left_parenthesis,
        .string_literal,
        .right_parenthesis,
        .right_brace,
        .identifier,
        .left_parenthesis,
        .right_parenthesis,
        .end_of_file,
    };
    try expectEqual(expected_kinds.len, tokens.len);
    for (expected_kinds, tokens) |expected_kind, token| {
        try expectEqual(expected_kind, token.kind);
    }
    try expectEqualStrings("main", hello_source[tokens[1].start..tokens[1].end]);
    try expectEqualStrings("console", hello_source[tokens[5].start..tokens[5].end]);
    try expectEqualStrings("\"Hello, world!\"", hello_source[tokens[9].start..tokens[9].end]);
    try expectEqual(hello_source.len, tokens[15].start);
}

//
// Checks an empty source gives only the end_of_file token.
//
test "tokenize gives end_of_file alone for an empty source" {
    var diagnostic: Diagnostic = undefined;
    const tokens = try tokenizer.tokenize(std.testing.allocator, "", &diagnostic);
    defer std.testing.allocator.free(tokens);

    try expectEqual(1, tokens.len);
    try expectEqual(Token.Kind.end_of_file, tokens[0].kind);
}

//
// Checks a bad byte stops tokenize with a Diagnostic and frees what it had built.
//
test "tokenize reports a byte that starts no token" {
    var diagnostic: Diagnostic = undefined;
    const result = tokenizer.tokenize(std.testing.allocator, "main();", &diagnostic);
    try expectError(error.InvalidSyntax, result);
    try expectEqual(6, diagnostic.offset);
}

//
// Calls tokenize with the allocator checkAllAllocationFailures gives, freeing the tokens.
//
fn tokenize_example(gpa: std.mem.Allocator) !void {
    var diagnostic: Diagnostic = undefined;
    const tokens = try tokenizer.tokenize(gpa, hello_source, &diagnostic);
    gpa.free(tokens);
}

//
// Checks tokenize leaks no memory when any of its allocations fails.
//
test "tokenize frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, tokenize_example, .{});
}

//
// Checks read_token reads each single-byte punctuator.
//
test "read_token reads each punctuator" {
    var diagnostic: Diagnostic = undefined;
    const source = "(){}.,";
    const expected_kinds = [_]Token.Kind{
        .left_parenthesis,
        .right_parenthesis,
        .left_brace,
        .right_brace,
        .period,
        .comma,
    };
    for (expected_kinds, 0..) |expected_kind, offset| {
        const token = try tokenizer.read_token(source, @intCast(offset), &diagnostic);
        try expectEqual(expected_kind, token.kind);
        try expectEqual(offset, token.start);
        try expectEqual(offset + 1, token.end);
    }
}

//
// Checks read_token skips whitespace before a token and gives end_of_file after trailing
// whitespace.
//
test "read_token skips whitespace" {
    var diagnostic: Diagnostic = undefined;
    const token = try tokenizer.read_token(" \t\r\n(", 0, &diagnostic);
    try expectEqual(Token.Kind.left_parenthesis, token.kind);
    try expectEqual(4, token.start);

    const end = try tokenizer.read_token("(  ", 1, &diagnostic);
    try expectEqual(Token.Kind.end_of_file, end.kind);
    try expectEqual(3, end.start);
    try expectEqual(3, end.end);
}

//
// Checks read_token reports a byte that starts no token at that byte.
//
test "read_token reports a byte that starts no token" {
    var diagnostic: Diagnostic = undefined;
    try expectError(error.InvalidSyntax, tokenizer.read_token("  ;", 0, &diagnostic));
    try expectEqual(2, diagnostic.offset);
    try expectEqualStrings("This character starts no token of the language.", diagnostic.message);
}

//
// Checks read_token hands string literals and identifiers to their readers.
//
test "read_token reads a string literal and an identifier" {
    var diagnostic: Diagnostic = undefined;
    const string_literal = try tokenizer.read_token("\"hi\"", 0, &diagnostic);
    try expectEqual(Token.Kind.string_literal, string_literal.kind);
    try expectEqual(4, string_literal.end);

    const identifier = try tokenizer.read_token("$x_1 ", 0, &diagnostic);
    try expectEqual(Token.Kind.identifier, identifier.kind);
    try expectEqual(4, identifier.end);
}

//
// Checks __read_token_whitespace_end stops at the first byte that is not whitespace, and at the
// end of the source.
//
test "__read_token_whitespace_end finds the first byte after whitespace" {
    try expectEqual(0, tokenizer.__read_token_whitespace_end("a", 0));
    try expectEqual(3, tokenizer.__read_token_whitespace_end(" \n a", 0));
    try expectEqual(2, tokenizer.__read_token_whitespace_end("a b", 1));
    try expectEqual(3, tokenizer.__read_token_whitespace_end("a  ", 1));
    try expectEqual(0, tokenizer.__read_token_whitespace_end("", 0));
}

//
// Checks __read_token_string_literal covers both quotes and keeps bytes that are not ASCII.
//
test "__read_token_string_literal reads to the closing quote" {
    var diagnostic: Diagnostic = undefined;
    const source = "x\"héllo, wörld\" y";
    const token = try tokenizer.__read_token_string_literal(source, 1, &diagnostic);
    try expectEqual(Token.Kind.string_literal, token.kind);
    try expectEqualStrings("\"héllo, wörld\"", source[token.start..token.end]);
}

//
// Checks __read_token_string_literal reads an empty string literal.
//
test "__read_token_string_literal reads an empty string literal" {
    var diagnostic: Diagnostic = undefined;
    const token = try tokenizer.__read_token_string_literal("\"\"", 0, &diagnostic);
    try expectEqual(0, token.start);
    try expectEqual(2, token.end);
}

//
// Checks __read_token_string_literal reports a backslash at the backslash.
//
test "__read_token_string_literal reports a backslash" {
    var diagnostic: Diagnostic = undefined;
    const result = tokenizer.__read_token_string_literal("\"a\\n\"", 0, &diagnostic);
    try expectError(error.InvalidSyntax, result);
    try expectEqual(2, diagnostic.offset);
    try expectEqualStrings("A string literal cannot hold a backslash.", diagnostic.message);
}

//
// Checks __read_token_string_literal reports a literal cut off by a line feed at its opening
// quote.
//
test "__read_token_string_literal reports a line feed before the closing quote" {
    var diagnostic: Diagnostic = undefined;
    const result = tokenizer.__read_token_string_literal("a \"bc\nd\"", 2, &diagnostic);
    try expectError(error.InvalidSyntax, result);
    try expectEqual(2, diagnostic.offset);
    try expectEqualStrings(
        "This string literal has no closing quote on its line.",
        diagnostic.message,
    );
}

//
// Checks __read_token_string_literal reports a literal cut off by the end of the source.
//
test "__read_token_string_literal reports the end of the source before the closing quote" {
    var diagnostic: Diagnostic = undefined;
    const result = tokenizer.__read_token_string_literal("\"abc", 0, &diagnostic);
    try expectError(error.InvalidSyntax, result);
    try expectEqual(0, diagnostic.offset);
}

//
// Checks __read_token_identifier reads letters, digits, underscores and dollar signs, and stops at
// the first other byte.
//
test "__read_token_identifier reads to the end of the identifier" {
    const source = "a_B$9(";
    const token = tokenizer.__read_token_identifier(source, 0);
    try expectEqual(Token.Kind.identifier, token.kind);
    try expectEqual(5, token.end);

    const at_end = tokenizer.__read_token_identifier("main", 0);
    try expectEqual(4, at_end.end);
}

//
// Checks __read_token_identifier gives the keyword kind for `function` only, and the identifier
// kind for a longer name that starts with it.
//
test "__read_token_identifier recognises the keyword function" {
    const keyword = tokenizer.__read_token_identifier("function main", 0);
    try expectEqual(Token.Kind.keyword_function, keyword.kind);
    try expectEqual(8, keyword.end);

    const identifier = tokenizer.__read_token_identifier("functions", 0);
    try expectEqual(Token.Kind.identifier, identifier.kind);
}

//
// Checks __read_token_identifier gives the keyword kinds for `import` and `export`, and the
// identifier kind for `from`, which the parser checks by its text.
//
test "__read_token_identifier recognises the keywords import and export" {
    const import_keyword = tokenizer.__read_token_identifier("import {", 0);
    try expectEqual(Token.Kind.keyword_import, import_keyword.kind);
    try expectEqual(6, import_keyword.end);

    const export_keyword = tokenizer.__read_token_identifier("export function", 0);
    try expectEqual(Token.Kind.keyword_export, export_keyword.kind);
    try expectEqual(6, export_keyword.end);

    const from = tokenizer.__read_token_identifier("from", 0);
    try expectEqual(Token.Kind.identifier, from.kind);

    const longer = tokenizer.__read_token_identifier("imports", 0);
    try expectEqual(Token.Kind.identifier, longer.kind);
}
