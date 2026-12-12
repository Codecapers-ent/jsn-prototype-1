//
// Parses the tokens of one jsn module into the tree in ast.zig, by recursive descent: one function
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
// Which grammar rule a module is parsed with: the file given to the compiler is an entry_module,
// which ends with the call that starts the program, and every file it imports is an
// imported_module, which has no call outside a function.
//
pub const ModuleKind = enum {
    entry,
    imported,
};

//
// Parses `tokens`, which tokenize made from `source`, into a Module for the compiler, with the
// grammar rule `module_kind` names. The caller owns the Module and frees it with ast.free_module;
// its strings borrow `source`. When the tokens break the grammar, it fills in `diagnostic` and
// returns error.InvalidSyntax.
//
pub fn parse(
    gpa: Allocator,
    source: []const u8,
    tokens: []const Token,
    module_kind: ModuleKind,
    diagnostic: *Diagnostic,
) (Allocator.Error || SyntaxError)!ast.Module {
    assert(tokens.len >= 1);
    assert(tokens[tokens.len - 1].kind == .end_of_file);

    var parser: Parser = .{
        .source = source,
        .tokens = tokens,
        .token_index = 0,
    };

    var imports: std.ArrayList(ast.ImportDeclaration) = .empty;
    errdefer {
        for (imports.items) |import| {
            gpa.free(import.names);
        }
        imports.deinit(gpa);
    }
    var functions: std.ArrayList(ast.FunctionDeclaration) = .empty;
    errdefer {
        for (functions.items) |function| {
            gpa.free(function.body);
        }
        functions.deinit(gpa);
    }

    //
    // Each module item takes several tokens, so there are fewer items than tokens.
    //
    while (try __parse_module_item(gpa, &parser, &imports, &functions, diagnostic)) {
        assert(imports.items.len + functions.items.len < tokens.len);
    }

    var entry_call: ?ast.FunctionCall = null;
    switch (module_kind) {
        .entry => {
            entry_call = try __parse_function_call(
                &parser,
                "Expected an import, a function or the call that starts the program.",
                diagnostic,
            );
            while (parser.tokens[parser.token_index].kind == .keyword_import) {
                assert(imports.items.len < tokens.len);
                try __parse_import_declaration_append(gpa, &parser, &imports, diagnostic);
            }
            _ = try __expect_token(
                &parser,
                .end_of_file,
                "Expected an import or the end of the file after the call that starts the program.",
                diagnostic,
            );
        },
        .imported => {
            _ = try __expect_token(
                &parser,
                .end_of_file,
                "Expected an import or a function. Only the entry module has a call outside a " ++
                    "function.",
                diagnostic,
            );
        },
    }
    assert(parser.token_index == tokens.len);

    const owned_functions = try functions.toOwnedSlice(gpa);
    errdefer {
        for (owned_functions) |function| {
            gpa.free(function.body);
        }
        gpa.free(owned_functions);
    }
    const owned_imports = try imports.toOwnedSlice(gpa);
    return .{
        .imports = owned_imports,
        .functions = owned_functions,
        .entry_call = entry_call,
    };
}

//
// Parses one `module_item` when the next token starts one: an import declaration goes on
// `imports` and a function declaration on `functions`. Returns true when it parsed an item and
// false, reading nothing, when the next token starts neither, so parse knows the items have ended.
//
pub fn __parse_module_item(
    gpa: Allocator,
    parser: *Parser,
    imports: *std.ArrayList(ast.ImportDeclaration),
    functions: *std.ArrayList(ast.FunctionDeclaration),
    diagnostic: *Diagnostic,
) (Allocator.Error || SyntaxError)!bool {
    assert(parser.token_index < parser.tokens.len);

    switch (parser.tokens[parser.token_index].kind) {
        .keyword_import => {
            try __parse_import_declaration_append(gpa, parser, imports, diagnostic);
            return true;
        },
        .keyword_export, .keyword_function => {
            try functions.ensureUnusedCapacity(gpa, 1);
            const function = try __parse_function_declaration(gpa, parser, diagnostic);
            functions.appendAssumeCapacity(function);
            return true;
        },
        else => {
            return false;
        },
    }
}

//
// Parses an import declaration and appends it to `imports`, so the list owns its names even when
// the append is what fails.
//
pub fn __parse_import_declaration_append(
    gpa: Allocator,
    parser: *Parser,
    imports: *std.ArrayList(ast.ImportDeclaration),
    diagnostic: *Diagnostic,
) (Allocator.Error || SyntaxError)!void {
    assert(parser.tokens[parser.token_index].kind == .keyword_import);

    try imports.ensureUnusedCapacity(gpa, 1);
    const import = try __parse_import_declaration(gpa, parser, diagnostic);
    imports.appendAssumeCapacity(import);
    assert(import.names.len > 0);
}

//
// Parses `import_declaration`: the keyword, the names in braces separated by commas, `from` and
// the module path. The caller owns the returned names. When the module path does not start with
// `./` or `../` or does not end with `.js`, it points `diagnostic` at the path and returns
// error.InvalidSyntax.
//
pub fn __parse_import_declaration(
    gpa: Allocator,
    parser: *Parser,
    diagnostic: *Diagnostic,
) (Allocator.Error || SyntaxError)!ast.ImportDeclaration {
    _ = try __expect_token(parser, .keyword_import, "Expected 'import'.", diagnostic);
    _ = try __expect_token(
        parser,
        .left_brace,
        "Expected '{' after 'import'. An import names the functions it imports in braces.",
        diagnostic,
    );

    var names: std.ArrayList(ast.ImportedName) = .empty;
    errdefer names.deinit(gpa);

    while (true) {
        //
        // Each name takes at least one token, so there are fewer names than tokens.
        //
        assert(names.items.len < parser.tokens.len);
        const name_token = try __expect_token(
            parser,
            .identifier,
            "Expected the name of a function to import.",
            diagnostic,
        );
        try names.append(gpa, .{
            .name = parser.source[name_token.start..name_token.end],
            .offset = name_token.start,
        });
        if (parser.tokens[parser.token_index].kind == .comma) {
            parser.token_index += 1;
        } else {
            break;
        }
    }
    _ = try __expect_token(
        parser,
        .right_brace,
        "Expected ',' or '}' after the imported name.",
        diagnostic,
    );
    try __expect_identifier(
        parser,
        "from",
        "Expected 'from' after the imported names.",
        diagnostic,
    );
    const path_token = try __expect_token(
        parser,
        .string_literal,
        "Expected the module path as a string literal after 'from'.",
        diagnostic,
    );

    //
    // The token covers both quotes; the path is the bytes between them.
    //
    assert(path_token.end - path_token.start >= 2);
    const module_path = parser.source[path_token.start + 1 .. path_token.end - 1];
    if (!__parse_import_declaration_is_module_path(module_path)) {
        diagnostic.* = .{
            .offset = path_token.start,
            .message = "A module path starts with './' or '../' and ends with '.js'.",
        };
        return error.InvalidSyntax;
    }
    return .{
        .names = try names.toOwnedSlice(gpa),
        .module_path = module_path,
        .module_path_offset = path_token.start,
    };
}

//
// Returns whether `path` has the form docs/language.md gives a module path: it starts with `./`
// or `../` and ends with `.js`, so __parse_import_declaration can reject any other path.
//
pub fn __parse_import_declaration_is_module_path(path: []const u8) bool {
    if (!std.mem.endsWith(u8, path, ".js")) {
        return false;
    }
    if (std.mem.startsWith(u8, path, "./")) {
        return true;
    }
    return std.mem.startsWith(u8, path, "../");
}

//
// Parses `function_declaration`: an optional `export`, the keyword `function`, the name, an empty
// parameter list and a body of statements. The caller owns the returned body.
//
pub fn __parse_function_declaration(
    gpa: Allocator,
    parser: *Parser,
    diagnostic: *Diagnostic,
) (Allocator.Error || SyntaxError)!ast.FunctionDeclaration {
    var is_exported = false;
    if (parser.tokens[parser.token_index].kind == .keyword_export) {
        parser.token_index += 1;
        is_exported = true;
    }
    _ = try __expect_token(
        parser,
        .keyword_function,
        "Expected 'function'. Only a function can be exported.",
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

    var body: std.ArrayList(ast.Statement) = .empty;
    errdefer body.deinit(gpa);

    while (parser.tokens[parser.token_index].kind != .right_brace) {
        //
        // Each statement takes several tokens, so there are fewer statements than tokens.
        //
        assert(body.items.len < parser.tokens.len);
        const statement = try __parse_statement(parser, diagnostic);
        try body.append(gpa, statement);
    }
    _ = try __expect_token(parser, .right_brace, "Expected '}'.", diagnostic);

    const name = parser.source[name_token.start..name_token.end];
    assert(name.len > 0);
    return .{
        .name = name,
        .offset = name_token.start,
        .is_exported = is_exported,
        .body = try body.toOwnedSlice(gpa),
    };
}

//
// Parses `statement`: a log_call when the next tokens are `console` and `.`, and a function_call
// otherwise, as docs/language.md says.
//
pub fn __parse_statement(parser: *Parser, diagnostic: *Diagnostic) SyntaxError!ast.Statement {
    assert(parser.token_index < parser.tokens.len);

    const token = parser.tokens[parser.token_index];
    if (token.kind == .identifier) {
        //
        // An identifier is never the last token, because end_of_file is.
        //
        assert(parser.token_index + 1 < parser.tokens.len);
        const is_console = std.mem.eql(u8, parser.source[token.start..token.end], "console");
        if (is_console) {
            if (parser.tokens[parser.token_index + 1].kind == .period) {
                return .{
                    .log_call = try __parse_log_call(parser, diagnostic),
                };
            }
        }
    }
    return .{
        .function_call = try __parse_function_call(
            parser,
            "Expected 'console.log', a function call or '}'.",
            diagnostic,
        ),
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
// Parses `function_call`: a name and an empty argument list. When the next token is not an
// identifier, it points `diagnostic` at it with `name_message`, which says what the caller
// expected there.
//
pub fn __parse_function_call(
    parser: *Parser,
    name_message: []const u8,
    diagnostic: *Diagnostic,
) SyntaxError!ast.FunctionCall {
    assert(name_message.len > 0);

    const name_token = try __expect_token(parser, .identifier, name_message, diagnostic);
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
    assert(name_token.end > name_token.start);
    return .{
        .function_name = parser.source[name_token.start..name_token.end],
        .offset = name_token.start,
    };
}

//
// Reads the next token when it is an identifier with the text `text`, so the parse functions can
// match `console`, `log` and `from`. Otherwise it points `diagnostic` at the token with `message`
// and returns error.InvalidSyntax.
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
