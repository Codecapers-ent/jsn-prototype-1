//
// Tests the parser: that it builds the right tree for good modules of both kinds, that each parse
// function reads the tokens its grammar rule names, and that each kind of bad module gives a
// Diagnostic at the right token. Each test tokenizes its source with the real tokenizer first.
//

const std = @import("std");
const ast = @import("ast.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("parser.zig");
const tokenizer = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const ModuleKind = parser_module.ModuleKind;
const Parser = parser_module.Parser;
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
// An entry module with an import before its function and another after the entry call, so the
// tests cover imports wherever they stand.
//
const imports_anywhere_source =
    "import { b } from \"./b.js\"\n" ++
    "function main() { console.log(\"a\") b() }\n" ++
    "main()\n" ++
    "import { c, d } from \"../c.js\"\n";

//
// What parse_source found: the Module on success, or the Diagnostic on a syntax error.
//
const ParseResult = union(enum) {
    module: ast.Module,
    syntax_error: Diagnostic,
};

//
// Tokenizes and parses `source` as a module of kind `module_kind` with `gpa`. The caller frees a
// returned Module with ast.free_module.
//
fn parse_source(
    gpa: Allocator,
    source: []const u8,
    module_kind: ModuleKind,
) Allocator.Error!ParseResult {
    var diagnostic: Diagnostic = undefined;
    const tokens = tokenizer.tokenize(gpa, source, &diagnostic) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidSyntax => @panic("The test source must tokenize."),
    };
    defer gpa.free(tokens);

    const module = parser_module.parse(gpa, source, tokens, module_kind, &diagnostic) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSyntax => return .{
                .syntax_error = diagnostic,
            },
        }
    };
    return .{
        .module = module,
    };
}

//
// Parses `source` as a module of kind `module_kind`, expecting a syntax error, and checks it
// points at `expected_offset` with `expected_message`.
//
fn expect_syntax_error(
    source: []const u8,
    module_kind: ModuleKind,
    expected_offset: u32,
    expected_message: []const u8,
) !void {
    const result = try parse_source(std.testing.allocator, source, module_kind);
    switch (result) {
        .module => |module| {
            ast.free_module(std.testing.allocator, &module);
            return error.TestExpectedSyntaxError;
        },
        .syntax_error => |diagnostic| {
            try expectEqual(expected_offset, diagnostic.offset);
            try expectEqualStrings(expected_message, diagnostic.message);
        },
    }
}

//
// Tokenizes `source` with the testing allocator for a test that calls a parse function directly,
// and returns a Parser at the first token. The caller frees the Parser's tokens.
//
fn start_parser(source: []const u8) !Parser {
    var diagnostic: Diagnostic = undefined;
    const tokens = try tokenizer.tokenize(std.testing.allocator, source, &diagnostic);
    return .{
        .source = source,
        .tokens = tokens,
        .token_index = 0,
    };
}

//
// Checks parse builds the tree of the example program as an entry module.
//
test "parse builds the example program" {
    const result = try parse_source(std.testing.allocator, hello_source, .entry);
    const module = result.module;
    defer ast.free_module(std.testing.allocator, &module);

    try expectEqual(0, module.imports.len);
    try expectEqual(1, module.functions.len);
    try expectEqualStrings("main", module.functions[0].name);
    try expectEqual(9, module.functions[0].offset);
    try expect(!module.functions[0].is_exported);
    try expectEqual(1, module.functions[0].body.len);
    try expectEqualStrings("Hello, world!", module.functions[0].body[0].log_call.message);
    try expectEqualStrings("main", module.entry_call.?.function_name);
    try expectEqual(52, module.entry_call.?.offset);
}

//
// Checks parse collects the imports before the functions and after the entry call into one list
// in source order, and keeps log calls and function calls in the body in order.
//
test "parse collects imports wherever they stand" {
    const result = try parse_source(std.testing.allocator, imports_anywhere_source, .entry);
    const module = result.module;
    defer ast.free_module(std.testing.allocator, &module);

    try expectEqual(2, module.imports.len);
    try expectEqual(1, module.imports[0].names.len);
    try expectEqualStrings("b", module.imports[0].names[0].name);
    try expectEqual(9, module.imports[0].names[0].offset);
    try expectEqualStrings("./b.js", module.imports[0].module_path);
    try expectEqual(18, module.imports[0].module_path_offset);
    try expectEqual(2, module.imports[1].names.len);
    try expectEqualStrings("c", module.imports[1].names[0].name);
    try expectEqual(84, module.imports[1].names[0].offset);
    try expectEqualStrings("d", module.imports[1].names[1].name);
    try expectEqual(87, module.imports[1].names[1].offset);
    try expectEqualStrings("../c.js", module.imports[1].module_path);
    try expectEqual(96, module.imports[1].module_path_offset);

    try expectEqual(1, module.functions.len);
    const body = module.functions[0].body;
    try expectEqual(2, body.len);
    try expectEqualStrings("a", body[0].log_call.message);
    try expectEqualStrings("b", body[1].function_call.function_name);
    try expectEqual(62, body[1].function_call.offset);
    try expectEqualStrings("main", module.entry_call.?.function_name);
    try expectEqual(68, module.entry_call.?.offset);
}

//
// Checks parse reads an imported module, which has no entry call, and an empty imported module.
//
test "parse builds an imported module" {
    const source = "import { a } from \"./a.js\"\nexport function f() { a() }";
    const result = try parse_source(std.testing.allocator, source, .imported);
    const module = result.module;
    defer ast.free_module(std.testing.allocator, &module);

    try expectEqual(1, module.imports.len);
    try expectEqual(1, module.functions.len);
    try expectEqualStrings("f", module.functions[0].name);
    try expectEqual(43, module.functions[0].offset);
    try expect(module.functions[0].is_exported);
    try expectEqualStrings("a", module.functions[0].body[0].function_call.function_name);
    try expectEqual(49, module.functions[0].body[0].function_call.offset);
    try expectEqual(null, module.entry_call);

    const empty_result = try parse_source(std.testing.allocator, "", .imported);
    const empty_module = empty_result.module;
    defer ast.free_module(std.testing.allocator, &empty_module);
    try expectEqual(0, empty_module.imports.len);
    try expectEqual(0, empty_module.functions.len);
    try expectEqual(null, empty_module.entry_call);
}

//
// Checks parse accepts an entry module that is only the entry call, as the grammar allows.
//
test "parse reads an entry module with no items" {
    const result = try parse_source(std.testing.allocator, "start()", .entry);
    const module = result.module;
    defer ast.free_module(std.testing.allocator, &module);

    try expectEqual(0, module.imports.len);
    try expectEqual(0, module.functions.len);
    try expectEqualStrings("start", module.entry_call.?.function_name);
}

//
// Checks parse reports an entry module with no entry call, and tokens other than imports after
// the entry call.
//
test "parse reports what is wrong around the entry call" {
    try expect_syntax_error(
        "function f() {}",
        .entry,
        15,
        "Expected an import, a function or the call that starts the program.",
    );
    try expect_syntax_error(
        "",
        .entry,
        0,
        "Expected an import, a function or the call that starts the program.",
    );
    try expect_syntax_error(
        "function f() {} f() f()",
        .entry,
        20,
        "Expected an import or the end of the file after the call that starts the program.",
    );
    try expect_syntax_error(
        "f() function g() {}",
        .entry,
        4,
        "Expected an import or the end of the file after the call that starts the program.",
    );
}

//
// Checks parse reports a call outside a function in an imported module.
//
test "parse reports a call outside a function in an imported module" {
    try expect_syntax_error(
        "export function f() {} f()",
        .imported,
        23,
        "Expected an import or a function. Only the entry module has a call outside a function.",
    );
}

//
// Checks parse frees the imports and functions it built when a later token is wrong. The testing
// allocator fails the test on a leak.
//
test "parse frees what it built when the module ends badly" {
    try expect_syntax_error(
        "import { a } from \"./a.js\" function f() { console.log(\"a\") } g(",
        .entry,
        63,
        "Expected ')'. The call passes no arguments.",
    );
}

//
// Calls parse_source on the module with imports anywhere, freeing what it returns.
//
fn parse_example(gpa: Allocator) !void {
    const result = try parse_source(gpa, imports_anywhere_source, .entry);
    ast.free_module(gpa, &result.module);
}

//
// Checks parse leaks no memory when any of its allocations fails.
//
test "parse frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parse_example, .{});
}

//
// Checks __parse_module_item parses an import and a function onto their lists, then returns false
// without reading a token that starts neither.
//
test "__parse_module_item parses imports and functions until neither is next" {
    const gpa = std.testing.allocator;
    var parser = try start_parser("import {a} from \"./a.js\" export function f() {} x");
    defer gpa.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;
    var imports: std.ArrayList(ast.ImportDeclaration) = .empty;
    defer {
        for (imports.items) |import| {
            gpa.free(import.names);
        }
        imports.deinit(gpa);
    }
    var functions: std.ArrayList(ast.FunctionDeclaration) = .empty;
    defer {
        for (functions.items) |function| {
            gpa.free(function.body);
        }
        functions.deinit(gpa);
    }

    try expect(try parser_module.__parse_module_item(
        gpa,
        &parser,
        &imports,
        &functions,
        &diagnostic,
    ));
    try expectEqual(1, imports.items.len);
    try expectEqual(6, parser.token_index);

    try expect(try parser_module.__parse_module_item(
        gpa,
        &parser,
        &imports,
        &functions,
        &diagnostic,
    ));
    try expectEqual(1, functions.items.len);
    try expect(functions.items[0].is_exported);
    try expectEqual(13, parser.token_index);

    try expect(!try parser_module.__parse_module_item(
        gpa,
        &parser,
        &imports,
        &functions,
        &diagnostic,
    ));
    try expectEqual(13, parser.token_index);
}

//
// Checks __parse_import_declaration_append parses the import and appends it to the list.
//
test "__parse_import_declaration_append appends the import" {
    const gpa = std.testing.allocator;
    var parser = try start_parser("import { a, b } from \"./a.js\"");
    defer gpa.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;
    var imports: std.ArrayList(ast.ImportDeclaration) = .empty;
    defer {
        for (imports.items) |import| {
            gpa.free(import.names);
        }
        imports.deinit(gpa);
    }

    try parser_module.__parse_import_declaration_append(gpa, &parser, &imports, &diagnostic);
    try expectEqual(1, imports.items.len);
    try expectEqual(2, imports.items[0].names.len);
    try expectEqualStrings("./a.js", imports.items[0].module_path);
}

//
// Checks __parse_import_declaration reads every name, the path and their offsets.
//
test "__parse_import_declaration reads the names and the path" {
    const gpa = std.testing.allocator;
    var parser = try start_parser("import { a, b , c } from \"../x/y.js\"");
    defer gpa.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;

    const import = try parser_module.__parse_import_declaration(gpa, &parser, &diagnostic);
    defer gpa.free(import.names);
    try expectEqual(3, import.names.len);
    try expectEqualStrings("a", import.names[0].name);
    try expectEqual(9, import.names[0].offset);
    try expectEqualStrings("b", import.names[1].name);
    try expectEqual(12, import.names[1].offset);
    try expectEqualStrings("c", import.names[2].name);
    try expectEqual(16, import.names[2].offset);
    try expectEqualStrings("../x/y.js", import.module_path);
    try expectEqual(25, import.module_path_offset);
    try expectEqual(10, parser.token_index);
}

//
// Checks __parse_import_declaration reports each token of the import that is wrong or missing,
// and a module path of the wrong form.
//
test "__parse_import_declaration reports each wrong token" {
    try expect_syntax_error(
        "import a from \"./a.js\"",
        .imported,
        7,
        "Expected '{' after 'import'. An import names the functions it imports in braces.",
    );
    try expect_syntax_error(
        "import {} from \"./a.js\"",
        .imported,
        8,
        "Expected the name of a function to import.",
    );
    try expect_syntax_error(
        "import { a, } from \"./a.js\"",
        .imported,
        12,
        "Expected the name of a function to import.",
    );
    try expect_syntax_error(
        "import { a b } from \"./a.js\"",
        .imported,
        11,
        "Expected ',' or '}' after the imported name.",
    );
    try expect_syntax_error(
        "import { a } \"./a.js\"",
        .imported,
        13,
        "Expected 'from' after the imported names.",
    );
    try expect_syntax_error(
        "import { a } form \"./a.js\"",
        .imported,
        13,
        "Expected 'from' after the imported names.",
    );
    try expect_syntax_error(
        "import { a } from a",
        .imported,
        18,
        "Expected the module path as a string literal after 'from'.",
    );
    try expect_syntax_error(
        "import { a } from \"a.js\"",
        .imported,
        18,
        "A module path starts with './' or '../' and ends with '.js'.",
    );
    try expect_syntax_error(
        "import { a } from \"./a.ts\"",
        .imported,
        18,
        "A module path starts with './' or '../' and ends with '.js'.",
    );
}

//
// Parses an import whose path is wrong with the allocator checkAllAllocationFailures gives, and
// passes on only error.OutOfMemory.
//
fn parse_bad_import(gpa: Allocator) !void {
    var parser = try start_parser("import { a, b } from \"b.js\"");
    defer std.testing.allocator.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;
    const import = parser_module.__parse_import_declaration(gpa, &parser, &diagnostic) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSyntax => return,
        }
    };
    gpa.free(import.names);
    return error.TestExpectedSyntaxError;
}

//
// Checks __parse_import_declaration leaks no memory when an allocation fails or the path is
// wrong.
//
test "__parse_import_declaration frees the names on every error" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parse_bad_import, .{});
}

//
// Checks __parse_import_declaration_is_module_path accepts paths that start with `./` or `../`
// and end with `.js`, and nothing else.
//
test "__parse_import_declaration_is_module_path checks the start and the end" {
    try expect(parser_module.__parse_import_declaration_is_module_path("./a.js"));
    try expect(parser_module.__parse_import_declaration_is_module_path("../a.js"));
    try expect(parser_module.__parse_import_declaration_is_module_path("../../a/b.js"));
    try expect(!parser_module.__parse_import_declaration_is_module_path("a.js"));
    try expect(!parser_module.__parse_import_declaration_is_module_path("/a.js"));
    try expect(!parser_module.__parse_import_declaration_is_module_path(".../a.js"));
    try expect(!parser_module.__parse_import_declaration_is_module_path("./a"));
    try expect(!parser_module.__parse_import_declaration_is_module_path("./a.jsx"));
    try expect(!parser_module.__parse_import_declaration_is_module_path(""));
}

//
// Checks __parse_function_declaration reports each missing token of the declaration.
//
test "__parse_function_declaration reports each missing token" {
    try expect_syntax_error(
        "export f() {}",
        .imported,
        7,
        "Expected 'function'. Only a function can be exported.",
    );
    try expect_syntax_error(
        "function () {}",
        .imported,
        9,
        "Expected the function name after 'function'.",
    );
    try expect_syntax_error(
        "function f {}",
        .imported,
        11,
        "Expected '(' after the function name.",
    );
    try expect_syntax_error(
        "function f(x) {}",
        .imported,
        11,
        "Expected ')'. The function takes no parameters.",
    );
    try expect_syntax_error(
        "function f() f()",
        .imported,
        13,
        "Expected '{' to start the function body.",
    );
    try expect_syntax_error(
        "function f() {",
        .imported,
        14,
        "Expected 'console.log', a function call or '}'.",
    );
}

//
// Checks __parse_function_declaration reads `export`, the name and a body of both kinds of
// statement, and stops after the closing brace.
//
test "__parse_function_declaration reads the declaration" {
    const gpa = std.testing.allocator;
    var parser = try start_parser("export function go() { console.log(\"x\") helper() } go()");
    defer gpa.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;

    const function = try parser_module.__parse_function_declaration(gpa, &parser, &diagnostic);
    defer gpa.free(function.body);
    try expectEqualStrings("go", function.name);
    try expectEqual(16, function.offset);
    try expect(function.is_exported);
    try expectEqual(2, function.body.len);
    try expectEqualStrings("x", function.body[0].log_call.message);
    try expectEqualStrings("helper", function.body[1].function_call.function_name);
    try expectEqual(40, function.body[1].function_call.offset);
    try expectEqual(16, parser.token_index);
}

//
// Checks __parse_function_declaration reads a declaration without `export` and an empty body.
//
test "__parse_function_declaration reads an empty private function" {
    const gpa = std.testing.allocator;
    var parser = try start_parser("function idle() {}");
    defer gpa.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;

    const function = try parser_module.__parse_function_declaration(gpa, &parser, &diagnostic);
    defer gpa.free(function.body);
    try expect(!function.is_exported);
    try expectEqual(0, function.body.len);
}

//
// Checks __parse_statement reads console.log as a log call, and any other name, `console` without
// a period included, as a function call.
//
test "__parse_statement tells log calls from function calls" {
    const gpa = std.testing.allocator;
    var diagnostic: Diagnostic = undefined;

    var log_parser = try start_parser("console.log(\"a\")");
    defer gpa.free(log_parser.tokens);
    const log_statement = try parser_module.__parse_statement(&log_parser, &diagnostic);
    try expectEqualStrings("a", log_statement.log_call.message);

    var console_parser = try start_parser("console()");
    defer gpa.free(console_parser.tokens);
    const console_statement = try parser_module.__parse_statement(&console_parser, &diagnostic);
    try expectEqualStrings("console", console_statement.function_call.function_name);

    var call_parser = try start_parser("greet()");
    defer gpa.free(call_parser.tokens);
    const call_statement = try parser_module.__parse_statement(&call_parser, &diagnostic);
    try expectEqualStrings("greet", call_statement.function_call.function_name);
    try expectEqual(3, call_parser.token_index);
}

//
// Checks __parse_statement reports a token that starts no statement, and `console` at the end of
// the file, which it reads as a call.
//
test "__parse_statement reports a token that starts no statement" {
    const gpa = std.testing.allocator;
    var diagnostic: Diagnostic = undefined;

    var brace_parser = try start_parser("{");
    defer gpa.free(brace_parser.tokens);
    const brace_result = parser_module.__parse_statement(&brace_parser, &diagnostic);
    try expectError(error.InvalidSyntax, brace_result);
    try expectEqual(0, diagnostic.offset);
    try expectEqualStrings("Expected 'console.log', a function call or '}'.", diagnostic.message);

    var console_parser = try start_parser("console");
    defer gpa.free(console_parser.tokens);
    const console_result = parser_module.__parse_statement(&console_parser, &diagnostic);
    try expectError(error.InvalidSyntax, console_result);
    try expectEqual(7, diagnostic.offset);
    try expectEqualStrings("Expected '(' after the function name.", diagnostic.message);
}

//
// Checks __parse_log_call reports each token of the call that is wrong or missing.
//
test "__parse_log_call reports each wrong token" {
    try expect_syntax_error(
        "function f() { console.error(\"a\") } f()",
        .entry,
        23,
        "Expected 'log' after 'console.'.",
    );
    try expect_syntax_error(
        "function f() { console. } f()",
        .entry,
        24,
        "Expected 'log' after 'console.'.",
    );
    try expect_syntax_error(
        "function f() { console.log \"a\" } f()",
        .entry,
        27,
        "Expected '(' after 'console.log'.",
    );
    try expect_syntax_error(
        "function f() { console.log() } f()",
        .entry,
        27,
        "Expected a string literal as the argument of 'console.log'.",
    );
    try expect_syntax_error(
        "function f() { console.log(\"a\" } f()",
        .entry,
        31,
        "Expected ')' to end the call to 'console.log'.",
    );

    const gpa = std.testing.allocator;
    var diagnostic: Diagnostic = undefined;
    var print_parser = try start_parser("print(\"a\")");
    defer gpa.free(print_parser.tokens);
    const print_result = parser_module.__parse_log_call(&print_parser, &diagnostic);
    try expectError(error.InvalidSyntax, print_result);
    try expectEqual(0, diagnostic.offset);
    try expectEqualStrings("Expected 'console.log' or '}'.", diagnostic.message);

    var console_parser = try start_parser("console(\"a\")");
    defer gpa.free(console_parser.tokens);
    const console_result = parser_module.__parse_log_call(&console_parser, &diagnostic);
    try expectError(error.InvalidSyntax, console_result);
    try expectEqual(7, diagnostic.offset);
    try expectEqualStrings("Expected '.' after 'console'.", diagnostic.message);
}

//
// Checks __parse_log_call takes the message from between the quotes.
//
test "__parse_log_call reads the message" {
    var parser = try start_parser("console.log(\"hi there\")");
    defer std.testing.allocator.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;

    const log_call = try parser_module.__parse_log_call(&parser, &diagnostic);
    try expectEqualStrings("hi there", log_call.message);
    try expectEqual(6, parser.token_index);
}

//
// Checks __parse_function_call reads the name and its offset, and stops after the parentheses.
//
test "__parse_function_call reads the call" {
    var parser = try start_parser("  run()");
    defer std.testing.allocator.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;

    const call = try parser_module.__parse_function_call(&parser, "name", &diagnostic);
    try expectEqualStrings("run", call.function_name);
    try expectEqual(2, call.offset);
    try expectEqual(3, parser.token_index);
}

//
// Checks __parse_function_call reports each token of the call that is wrong or missing, with the
// caller's message for a missing name.
//
test "__parse_function_call reports each wrong token" {
    try expect_syntax_error(
        "function f() { print(\"a\") } f()",
        .entry,
        21,
        "Expected ')'. The call passes no arguments.",
    );
    try expect_syntax_error(
        "function f() {} f",
        .entry,
        17,
        "Expected '(' after the function name.",
    );

    var parser = try start_parser("(");
    defer std.testing.allocator.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;
    const result = parser_module.__parse_function_call(&parser, "caller message", &diagnostic);
    try expectError(error.InvalidSyntax, result);
    try expectEqual(0, diagnostic.offset);
    try expectEqualStrings("caller message", diagnostic.message);
}

//
// Checks __expect_identifier accepts the identifier with the given text, and reports another
// identifier or another kind of token without moving on.
//
test "__expect_identifier matches the text of the identifier" {
    var parser = try start_parser("console log (");
    defer std.testing.allocator.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;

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
    var parser = try start_parser("( )");
    defer std.testing.allocator.free(parser.tokens);
    var diagnostic: Diagnostic = undefined;

    const token = try parser_module.__expect_token(&parser, .left_parenthesis, "a", &diagnostic);
    try expectEqual(0, token.start);
    try expectEqual(1, parser.token_index);

    const result = parser_module.__expect_token(&parser, .left_brace, "b", &diagnostic);
    try expectError(error.InvalidSyntax, result);
    try expectEqual(2, diagnostic.offset);
    try expectEqualStrings("b", diagnostic.message);
    try expectEqual(1, parser.token_index);
}
