//
// Parses the tokens of a jsn program into the tree in ast.zig, by recursive descent: one function
// for each rule of the grammar in docs/language.md, each reading the tokens its rule names.
//

const std = @import("std");
const ast = @import("ast.zig");
const diagnostic_module = @import("diagnostic.zig");
const tokenizer = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const SyntaxError = diagnostic_module.SyntaxError;
const Token = tokenizer.Token;

//
// Where the parser is in the token list. Every parse function takes it, so they share one place
// in the tokens.
//
pub const Parser = struct {
    //
    // The source the tokens came from, read for the text of identifiers and string literals.
    //
    source: []const u8,

    //
    // The tokens tokenize returned, ending with end_of_file.
    //
    tokens: []const Token,

    //
    // The index of the next token to read.
    //
    token_index: u32,
};

//
// Parses `tokens`, which tokenize made from `source`, into a Program for the code generator. The
// caller owns the Program and frees it with ast.free_program; its strings borrow `source`. When
// the tokens break the grammar, it fills in `diagnostic` and returns error.InvalidSyntax.
//
pub fn parse(
    gpa: Allocator,
    source: []const u8,
    tokens: []const Token,
    diagnostic: *Diagnostic,
) (Allocator.Error || SyntaxError)!ast.Program {
    assert(tokens.len >= 1);
    assert(tokens[tokens.len - 1].kind == .end_of_file);

    var parser: Parser = .{
        .source = source,
        .tokens = tokens,
        .token_index = 0,
    };

    const function = try __parse_function_declaration(gpa, &parser, diagnostic);
    errdefer gpa.free(function.body);

    const entry_call = try __parse_entry_call(&parser, function.name, diagnostic);
    _ = try __expect_token(
        &parser,
        .end_of_file,
        "Expected the end of the file after the call to the function.",
        diagnostic,
    );
    assert(parser.token_index == tokens.len);
    return .{
        .function = function,
        .entry_call = entry_call,
    };
}

//
// Parses `function_declaration`: the keyword, the name, an empty parameter list and a body of
// console.log calls. The caller owns the returned body.
//
pub fn __parse_function_declaration(
    gpa: Allocator,
    parser: *Parser,
    diagnostic: *Diagnostic,
) (Allocator.Error || SyntaxError)!ast.FunctionDeclaration {
    _ = try __expect_token(
        parser,
        .keyword_function,
        "Expected the keyword 'function' to start the program.",
        diagnostic,
    );
    const name_token = try __expect_token(
        parser,
        .identifier,
        "Expected the function name after 'function'.",
        diagnostic,
    );
    _ = try __expect_token(
        parser,
        .left_parenthesis,
        "Expected '(' after the function name.",
        diagnostic,
    );
    _ = try __expect_token(
        parser,
        .right_parenthesis,
        "Expected ')'. The function takes no parameters.",
        diagnostic,
    );
    _ = try __expect_token(
        parser,
        .left_brace,
        "Expected '{' to start the function body.",
        diagnostic,
    );

    var body: std.ArrayList(ast.LogCall) = .empty;
    errdefer body.deinit(gpa);

    while (parser.tokens[parser.token_index].kind != .right_brace) {
        //
        // Each call takes several tokens, so there are fewer calls than tokens.
        //
        assert(body.items.len < parser.tokens.len);
        const log_call = try __parse_log_call(parser, diagnostic);
        try body.append(gpa, log_call);
    }
    _ = try __expect_token(parser, .right_brace, "Expected '}'.", diagnostic);

    const name = parser.source[name_token.start..name_token.end];
    assert(name.len > 0);
    return .{
        .name = name,
        .body = try body.toOwnedSlice(gpa),
    };
}

//
// Parses `log_call`: console.log with one string literal. The message borrows the source.
//
pub fn __parse_log_call(parser: *Parser, diagnostic: *Diagnostic) SyntaxError!ast.LogCall {
    try __expect_identifier(parser, "console", "Expected 'console.log' or '}'.", diagnostic);
    _ = try __expect_token(parser, .period, "Expected '.' after 'console'.", diagnostic);
    try __expect_identifier(parser, "log", "Expected 'log' after 'console.'.", diagnostic);
    _ = try __expect_token(
        parser,
        .left_parenthesis,
        "Expected '(' after 'console.log'.",
        diagnostic,
    );
    const string_token = try __expect_token(
        parser,
        .string_literal,
        "Expected a string literal as the argument of 'console.log'.",
        diagnostic,
    );
    _ = try __expect_token(
        parser,
        .right_parenthesis,
        "Expected ')' to end the call to 'console.log'.",
        diagnostic,
    );

    //
    // The token covers both quotes; the message is the bytes between them.
    //
    assert(string_token.end - string_token.start >= 2);
    return .{
        .message = parser.source[string_token.start + 1 .. string_token.end - 1],
    };
}

//
// Parses `entry_call`: a call with no arguments to the function named `function_name`. When the
// call names another function, it fills in `diagnostic` and returns error.InvalidSyntax.
//
pub fn __parse_entry_call(
    parser: *Parser,
    function_name: []const u8,
    diagnostic: *Diagnostic,
) SyntaxError!ast.EntryCall {
    assert(function_name.len > 0);

    try __expect_identifier(
        parser,
        function_name,
        "Expected a call to the declared function after its declaration.",
        diagnostic,
    );
    _ = try __expect_token(
        parser,
        .left_parenthesis,
        "Expected '(' after the function name.",
        diagnostic,
    );
    _ = try __expect_token(
        parser,
        .right_parenthesis,
        "Expected ')'. The call passes no arguments.",
        diagnostic,
    );
    return .{
        .function_name = function_name,
    };
}

//
// Reads the next token when it is an identifier with the text `text`, so the parse functions can
// match `console`, `log` and the function name. Otherwise it points `diagnostic` at the token with
// `message` and returns error.InvalidSyntax.
//
pub fn __expect_identifier(
    parser: *Parser,
    text: []const u8,
    message: []const u8,
    diagnostic: *Diagnostic,
) SyntaxError!void {
    assert(text.len > 0);

    const token = try __expect_token(parser, .identifier, message, diagnostic);
    if (std.mem.eql(u8, parser.source[token.start..token.end], text)) {
        return;
    }
    diagnostic.* = .{
        .offset = token.start,
        .message = message,
    };
    return error.InvalidSyntax;
}

//
// Reads the next token when it is of kind `kind` and returns it, so the parse functions can check
// each token their rule names. Otherwise it points `diagnostic` at the token with `message` and
// returns error.InvalidSyntax.
//
pub fn __expect_token(
    parser: *Parser,
    kind: Token.Kind,
    message: []const u8,
    diagnostic: *Diagnostic,
) SyntaxError!Token {
    assert(parser.token_index < parser.tokens.len);
    assert(message.len > 0);

    const token = parser.tokens[parser.token_index];
    if (token.kind == kind) {
        parser.token_index += 1;
        return token;
    }
    diagnostic.* = .{
        .offset = token.start,
        .message = message,
    };
    return error.InvalidSyntax;
}

test {
    _ = @import("parser.test.zig");
}
