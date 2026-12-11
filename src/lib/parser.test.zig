//
// Tests the parser: that it builds the right tree for good programs, that each parse function
// reads the tokens its grammar rule names, and that each kind of bad program gives a Diagnostic
// at the right token. Each test tokenizes its source with the real tokenizer first.
//

const std = @import("std");
const ast = @import("ast.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("parser.zig");
const tokenizer = @import("tokenizer.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const Parser = parser_module.Parser;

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
// What parse_source found: the Program on success, or the Diagnostic on a syntax error.
//
const ParseResult = union(enum) {
    program: ast.Program,
    syntax_error: Diagnostic,
};

//
// Tokenizes and parses `source` with `gpa`. The caller frees a returned Program with
// ast.free_program.
//
fn parse_source(gpa: Allocator, source: []const u8) Allocator.Error!ParseResult {
    var diagnostic: Diagnostic = undefined;
    const tokens = tokenizer.tokenize(gpa, source, &diagnostic) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax => @panic("The test source must tokenize."),
    };
    defer gpa.free(tokens);

    const program = parser_module.parse(gpa, source, tokens, &diagnostic) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSyntax => return .{
                .syntax_error = diagnostic,
            },
        }
    };
    return .{
        .program = program,
    };
}

//
// Parses `source`, expecting a syntax error, and checks it points at `expected_offset` with
// `expected_message`.
//
fn expect_syntax_error(
    source: []const u8,
    expected_offset: u32,
    expected_message: []const u8,
) !void {
    const result = try parse_source(std.testing.allocator, source);
    switch (result) {
        .program => |program| {
            ast.free_program(std.testing.allocator, &program);
            return error.TestExpectedSyntaxError;
        },
        .syntax_error => |diagnostic| {
            try expectEqual(expected_offset, diagnostic.offset);
            try expectEqualStrings(expected_message, diagnostic.message);
        },
    }
}

//
// Checks parse builds the tree of the example program.
//
test "parse builds the example program" {
    const result = try parse_source(std.testing.allocator, hello_source);
    const program = result.program;
    defer ast.free_program(std.testing.allocator, &program);

    try expectEqualStrings("main", program.function.name);
    try expectEqual(1, program.function.body.len);
    try expectEqualStrings("Hello, world!", program.function.body[0].message);
    try expectEqualStrings("main", program.entry_call.function_name);
}

//
// Checks parse keeps several calls in source order, and accepts an empty body.
//
test "parse reads a body of any length" {
    const source = "function f(){console.log(\"a\") console.log(\"\")}f()";
    const result = try parse_source(std.testing.allocator, source);
    const program = result.program;
    defer ast.free_program(std.testing.allocator, &program);

    try expectEqual(2, program.function.body.len);
    try expectEqualStrings("a", program.function.body[0].message);
    try expectEqualStrings("", program.function.body[1].message);

    const empty_result = try parse_source(std.testing.allocator, "function f() {} f()");
    const empty_program = empty_result.program;
    defer ast.free_program(std.testing.allocator, &empty_program);
    try expectEqual(0, empty_program.function.body.len);
}

//
// Checks parse reports tokens after the entry call.
//
test "parse reports tokens after the entry call" {
    try expect_syntax_error(
        "function f() {} f() f()",
        20,
        "Expected the end of the file after the call to the function.",
    );
}

//
// Checks parse frees the function body when the entry call is wrong.
//
test "parse frees the body when the entry call is wrong" {
    try expect_syntax_error(
        "function f() { console.log(\"a\") } g()",
        34,
        "Expected a call to the declared function after its declaration.",
    );
}

//
// Calls parse_source on a program with several calls, freeing what it returns.
//
fn parse_example(gpa: Allocator) !void {
    const source = "function f() { console.log(\"a\") console.log(\"b\") console.log(\"c\") } f()";
    const result = try parse_source(gpa, source);
    ast.free_program(gpa, &result.program);
}

//
// Checks parse leaks no memory when any of its allocations fails.
//
test "parse frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parse_example, .{});
}

//
// Checks __parse_function_declaration reports each token of the declaration that is missing.
//
test "__parse_function_declaration reports each missing token" {
    try expect_syntax_error(
        "main()",
        0,
        "Expected the keyword 'function' to start the program.",
    );
    try expect_syntax_error(
        "function () {}",
        9,
        "Expected the function name after 'function'.",
    );
    try expect_syntax_error("function f {}", 11, "Expected '(' after the function name.");
    try expect_syntax_error(
        "function f(x) {}",
        11,
        "Expected ')'. The function takes no parameters.",
    );
    try expect_syntax_error("function f() f()", 13, "Expected '{' to start the function body.");
    try expect_syntax_error("function f() {", 14, "Expected 'console.log' or '}'.");
}

//
// Checks __parse_function_declaration reads the name and stops after the closing brace.
//
test "__parse_function_declaration reads the declaration" {
    const source = "function go() { console.log(\"x\") } go()";
    var diagnostic: Diagnostic = undefined;
    const tokens = try tokenizer.tokenize(std.testing.allocator, source, &diagnostic);
    defer std.testing.allocator.free(tokens);
    var parser: Parser = .{
        .source = source,
        .tokens = tokens,
        .token_index = 0,
    };

    const function = try parser_module.__parse_function_declaration(
        std.testing.allocator,
        &parser,
        &diagnostic,
    );
    defer std.testing.allocator.free(function.body);
    try expectEqualStrings("go", function.name);
    try expectEqual(1, function.body.len);
    try expectEqual(12, parser.token_index);
}

//
// Checks __parse_log_call reports each token of the call that is wrong or missing.
//
test "__parse_log_call reports each wrong token" {
    try expect_syntax_error(
        "function f() { print(\"a\") } f()",
        15,
        "Expected 'console.log' or '}'.",
    );
    try expect_syntax_error(
        "function f() { console(\"a\") } f()",
        22,
        "Expected '.' after 'console'.",
    );
    try expect_syntax_error(
        "function f() { console.error(\"a\") } f()",
        23,
        "Expected 'log' after 'console.'.",
    );
    try expect_syntax_error(
        "function f() { console. } f()",
        24,
        "Expected 'log' after 'console.'.",
    );
    try expect_syntax_error(
        "function f() { console.log \"a\" } f()",
        27,
        "Expected '(' after 'console.log'.",
    );
    try expect_syntax_error(
        "function f() { console.log() } f()",
        27,
        "Expected a string literal as the argument of 'console.log'.",
    );
    try expect_syntax_error(
        "function f() { console.log(\"a\" } f()",
        31,
        "Expected ')' to end the call to 'console.log'.",
    );
}

//
// Checks __parse_log_call takes the message from between the quotes.
//
test "__parse_log_call reads the message" {
    const source = "console.log(\"hi there\")";
    var diagnostic: Diagnostic = undefined;
    const tokens = try tokenizer.tokenize(std.testing.allocator, source, &diagnostic);
    defer std.testing.allocator.free(tokens);
    var parser: Parser = .{
        .source = source,
        .tokens = tokens,
        .token_index = 0,
    };

    const log_call = try parser_module.__parse_log_call(&parser, &diagnostic);
    try expectEqualStrings("hi there", log_call.message);
    try expectEqual(6, parser.token_index);
}

//
// Checks __parse_entry_call reports each token of the call that is wrong or missing.
//
test "__parse_entry_call reports each wrong token" {
    try expect_syntax_error(
        "function f() {}",
        15,
        "Expected a call to the declared function after its declaration.",
    );
    try expect_syntax_error("function f() {} f", 17, "Expected '(' after the function name.");
    try expect_syntax_error(
        "function f() {} f(x",
        18,
        "Expected ')'. The call passes no arguments.",
    );
}

//
// Checks __parse_entry_call reads a call to the named function.
//
test "__parse_entry_call reads the call" {
    const source = "run()";
    var diagnostic: Diagnostic = undefined;
    const tokens = try tokenizer.tokenize(std.testing.allocator, source, &diagnostic);
    defer std.testing.allocator.free(tokens);
    var parser: Parser = .{
        .source = source,
        .tokens = tokens,
        .token_index = 0,
    };

    const entry_call = try parser_module.__parse_entry_call(&parser, "run", &diagnostic);
    try expectEqualStrings("run", entry_call.function_name);
    try expectEqual(3, parser.token_index);
}

//
// Checks __expect_identifier accepts the identifier with the given text, and reports another
// identifier or another kind of token without moving on.
//
test "__expect_identifier matches the text of the identifier" {
    const source = "console log (";
    var diagnostic: Diagnostic = undefined;
    const tokens = try tokenizer.tokenize(std.testing.allocator, source, &diagnostic);
    defer std.testing.allocator.free(tokens);
    var parser: Parser = .{
        .source = source,
        .tokens = tokens,
        .token_index = 0,
    };

    try parser_module.__expect_identifier(&parser, "console", "first", &diagnostic);
    try expectEqual(1, parser.token_index);

    const wrong_text = parser_module.__expect_identifier(&parser, "console", "second", &diagnostic);
    try expectError(error.InvalidSyntax, wrong_text);
    try expectEqual(8, diagnostic.offset);
    try expectEqualStrings("second", diagnostic.message);

    parser.token_index = 2;
    const wrong_kind = parser_module.__expect_identifier(&parser, "log", "third", &diagnostic);
    try expectError(error.InvalidSyntax, wrong_kind);
    try expectEqual(12, diagnostic.offset);
    try expectEqual(2, parser.token_index);
}

//
// Checks __expect_token returns a token of the expected kind and moves on, and reports another
// kind without moving on.
//
test "__expect_token checks the kind of the next token" {
    const source = "( )";
    var diagnostic: Diagnostic = undefined;
    const tokens = try tokenizer.tokenize(std.testing.allocator, source, &diagnostic);
    defer std.testing.allocator.free(tokens);
    var parser: Parser = .{
        .source = source,
        .tokens = tokens,
        .token_index = 0,
    };

    const token = try parser_module.__expect_token(&parser, .left_parenthesis, "a", &diagnostic);
    try expectEqual(0, token.start);
    try expectEqual(1, parser.token_index);

    const result = parser_module.__expect_token(&parser, .left_brace, "b", &diagnostic);
    try expectError(error.InvalidSyntax, result);
    try expectEqual(2, diagnostic.offset);
    try expectEqualStrings("b", diagnostic.message);
    try expectEqual(1, parser.token_index);
}
