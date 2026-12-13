//
// Parses one jsn module into the tree in ast.zig, by recursive descent: one function for each rule
// of the grammar in docs/language.md, each reading the tokens its rule names. It reads the tokens
// one at a time from a Tokenizer and keeps only the current token and, when a rule needs it, the
// one after, so no list of tokens is ever built.
//

const std = @import("std");
const ast = @import("ast.zig");
const diagnostic_module = @import("diagnostic.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const Token = tokenizer_module.Token;
const Tokenizer = tokenizer_module.Tokenizer;

//
// The errors parse returns: those of the tokenizer, and those of the import listener, which can
// only run out of memory.
//
pub const ParseError = tokenizer_module.TokenizeError;

//
// Where the parser is in the module. Every parse function takes it, so they share one place in
// the tokens.
//
pub const Parser = struct {
    //
    // The tokenizer the tokens come from.
    //
    tokenizer: *Tokenizer,

    //
    // The next token to read. Its text borrows the tokenizer.
    //
    current: Token,

    //
    // The token after `current`, once __peek_token has read it, so __parse_statement can tell
    // `console.` from a call. Its text borrows the tokenizer.
    //
    peeked: ?Token,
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
// Hears about each import declaration as soon as the parser has read it, so the compiler can start
// loading the imported module while the parser carries on with the rest of the file.
//
pub const ImportListener = struct {
    //
    // The state on_import needs, passed back to it on every call.
    //
    context: *anyopaque,

    //
    // Takes note of `import`, which the parser still owns and frees later. It can only run out of
    // memory.
    //
    on_import: *const fn (
        context: *anyopaque,
        gpa: Allocator,
        import: *const ast.ImportDeclaration,
    ) Allocator.Error!void,
};

//
// Parses the module `tokenizer` reads into a Module for the compiler, with the grammar rule
// `module_kind` names, and passes each import declaration to `import_listener` as soon as it is
// read. The caller owns the Module and frees it with ast.free_module. When the source breaks the
// grammar, it fills in `diagnostic` and returns error.InvalidSyntax, after passing on every import
// before the error.
//
pub fn parse(
    gpa: Allocator,
    tokenizer: *Tokenizer,
    module_kind: ModuleKind,
    diagnostic: *Diagnostic,
    import_listener: ImportListener,
) ParseError!ast.Module {
    var parser: Parser = .{
        .tokenizer = tokenizer,
        .current = try tokenizer_module.next_token(gpa, tokenizer, diagnostic),
        .peeked = null,
    };

    var imports: std.ArrayList(ast.ImportDeclaration) = .empty;
    errdefer {
        for (imports.items) |*import| {
            ast.free_import_declaration(gpa, import);
        }
        imports.deinit(gpa);
    }
    var functions: std.ArrayList(ast.FunctionDeclaration) = .empty;
    errdefer {
        for (functions.items) |*function| {
            ast.free_function_declaration(gpa, function);
        }
        functions.deinit(gpa);
    }

    while (try __parse_module_item(
        gpa,
        &parser,
        &imports,
        &functions,
        diagnostic,
        import_listener,
    )) {
        assert(parser.current.location.line >= 1);
    }

    var entry_call: ?ast.FunctionCall = null;
    errdefer {
        if (entry_call) |call| {
            gpa.free(call.function_name);
        }
    }
    switch (module_kind) {
        .entry => {
            entry_call = try __parse_function_call(
                gpa,
                &parser,
                "Expected an import, a function or the call that starts the program.",
                diagnostic,
            );
            while (parser.current.kind == .keyword_import) {
                try __parse_import_declaration_append(
                    gpa,
                    &parser,
                    &imports,
                    diagnostic,
                    import_listener,
                );
            }
            _ = try __expect_token(
                gpa,
                &parser,
                .end_of_file,
                "Expected an import or the end of the file after the call that starts the program.",
                diagnostic,
            );
        },
        .imported => {
            _ = try __expect_token(
                gpa,
                &parser,
                .end_of_file,
                "Expected an import or a function. Only the entry module has a call outside a " ++
                    "function.",
                diagnostic,
            );
        },
    }
    assert(parser.peeked == null);

    const owned_functions = try functions.toOwnedSlice(gpa);
    errdefer {
        for (owned_functions) |*function| {
            ast.free_function_declaration(gpa, function);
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
// `imports` and to `import_listener`, and a function declaration on `functions`. Returns true when
// it parsed an item and false, reading nothing, when the next token starts neither, so parse knows
// the items have ended.
//
pub fn __parse_module_item(
    gpa: Allocator,
    parser: *Parser,
    imports: *std.ArrayList(ast.ImportDeclaration),
    functions: *std.ArrayList(ast.FunctionDeclaration),
    diagnostic: *Diagnostic,
    import_listener: ImportListener,
) ParseError!bool {
    switch (parser.current.kind) {
        .keyword_import => {
            try __parse_import_declaration_append(
                gpa,
                parser,
                imports,
                diagnostic,
                import_listener,
            );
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
// Parses an import declaration, appends it to `imports` and passes it to `import_listener`, then
// reads the token after it. The import reaches the listener before that token is read, so an
// error in the next token never hides an import the file declared before it.
//
pub fn __parse_import_declaration_append(
    gpa: Allocator,
    parser: *Parser,
    imports: *std.ArrayList(ast.ImportDeclaration),
    diagnostic: *Diagnostic,
    import_listener: ImportListener,
) ParseError!void {
    assert(parser.current.kind == .keyword_import);

    try imports.ensureUnusedCapacity(gpa, 1);
    const import = try __parse_import_declaration(gpa, parser, diagnostic);
    imports.appendAssumeCapacity(import);
    assert(parser.current.kind == .string_literal);
    try import_listener.on_import(import_listener.context, gpa, &import);
    try __advance_parser(gpa, parser, diagnostic);
}

//
// Parses `import_declaration`: the keyword, the names in braces separated by commas, `from` and
// the module path. It stops with the module path as the current token, so
// __parse_import_declaration_append can pass the import on before reading further. The caller owns
// the returned import. When the module path does not start with `./` or `../` or does not end with
// `.js`, it points `diagnostic` at the path and returns error.InvalidSyntax.
//
pub fn __parse_import_declaration(
    gpa: Allocator,
    parser: *Parser,
    diagnostic: *Diagnostic,
) ParseError!ast.ImportDeclaration {
    _ = try __expect_token(gpa, parser, .keyword_import, "Expected 'import'.", diagnostic);
    _ = try __expect_token(
        gpa,
        parser,
        .left_brace,
        "Expected '{' after 'import'. An import names the functions it imports in braces.",
        diagnostic,
    );

    var names: std.ArrayList(ast.ImportedName) = .empty;
    errdefer {
        for (names.items) |imported_name| {
            gpa.free(imported_name.name);
        }
        names.deinit(gpa);
    }

    while (true) {
        try names.ensureUnusedCapacity(gpa, 1);
        const name_token = try __expect_token(
            gpa,
            parser,
            .identifier,
            "Expected the name of a function to import.",
            diagnostic,
        );

        //
        // The name's text is overwritten once two more tokens are read, so it is copied now.
        //
        names.appendAssumeCapacity(.{
            .name = try gpa.dupe(u8, name_token.text),
            .location = name_token.location,
        });
        if (parser.current.kind != .comma) {
            break;
        }
        try __advance_parser(gpa, parser, diagnostic);
    }
    _ = try __expect_token(
        gpa,
        parser,
        .right_brace,
        "Expected ',' or '}' after the imported name.",
        diagnostic,
    );
    try __expect_identifier(
        gpa,
        parser,
        "from",
        "Expected 'from' after the imported names.",
        diagnostic,
    );

    const path_token = parser.current;
    if (path_token.kind != .string_literal) {
        diagnostic.* = .{
            .location = path_token.location,
            .message = "Expected the module path as a string literal after 'from'.",
        };
        return error.InvalidSyntax;
    }
    if (!__parse_import_declaration_is_module_path(path_token.text)) {
        diagnostic.* = .{
            .location = path_token.location,
            .message = "A module path starts with './' or '../' and ends with '.js'.",
        };
        return error.InvalidSyntax;
    }
    const module_path = try gpa.dupe(u8, path_token.text);
    errdefer gpa.free(module_path);
    return .{
        .names = try names.toOwnedSlice(gpa),
        .module_path = module_path,
        .module_path_location = path_token.location,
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
// parameter list and a body of statements. The caller owns the returned declaration.
//
pub fn __parse_function_declaration(
    gpa: Allocator,
    parser: *Parser,
    diagnostic: *Diagnostic,
) ParseError!ast.FunctionDeclaration {
    var is_exported = false;
    if (parser.current.kind == .keyword_export) {
        try __advance_parser(gpa, parser, diagnostic);
        is_exported = true;
    }
    _ = try __expect_token(
        gpa,
        parser,
        .keyword_function,
        "Expected 'function'. Only a function can be exported.",
        diagnostic,
    );
    const name_token = try __expect_token(
        gpa,
        parser,
        .identifier,
        "Expected the function name after 'function'.",
        diagnostic,
    );
    const name = try gpa.dupe(u8, name_token.text);
    errdefer gpa.free(name);
    const location = name_token.location;

    _ = try __expect_token(
        gpa,
        parser,
        .left_parenthesis,
        "Expected '(' after the function name.",
        diagnostic,
    );
    _ = try __expect_token(
        gpa,
        parser,
        .right_parenthesis,
        "Expected ')'. The function takes no parameters.",
        diagnostic,
    );
    _ = try __expect_token(
        gpa,
        parser,
        .left_brace,
        "Expected '{' to start the function body.",
        diagnostic,
    );

    var body: std.ArrayList(ast.Statement) = .empty;
    errdefer {
        for (body.items) |*statement| {
            ast.free_statement(gpa, statement);
        }
        body.deinit(gpa);
    }

    while (parser.current.kind != .right_brace) {
        try body.ensureUnusedCapacity(gpa, 1);
        const statement = try __parse_statement(gpa, parser, diagnostic);
        body.appendAssumeCapacity(statement);
    }
    _ = try __expect_token(gpa, parser, .right_brace, "Expected '}'.", diagnostic);

    assert(name.len > 0);
    return .{
        .name = name,
        .location = location,
        .is_exported = is_exported,
        .body = try body.toOwnedSlice(gpa),
    };
}

//
// Parses `statement`: a log_call when the next tokens are `console` and `.`, and a function_call
// otherwise, as docs/language.md says. It reads the token after `console` only when the current
// token is `console`, so every other statement is parsed with one token of lookahead. The caller
// owns the returned statement.
//
pub fn __parse_statement(
    gpa: Allocator,
    parser: *Parser,
    diagnostic: *Diagnostic,
) ParseError!ast.Statement {
    const token = parser.current;
    if (token.kind == .identifier) {
        if (std.mem.eql(u8, token.text, "console")) {
            const next = try __peek_token(gpa, parser, diagnostic);
            if (next.kind == .period) {
                return .{
                    .log_call = try __parse_log_call(gpa, parser, diagnostic),
                };
            }
        }
    }
    return .{
        .function_call = try __parse_function_call(
            gpa,
            parser,
            "Expected 'console.log', a function call or '}'.",
            diagnostic,
        ),
    };
}

//
// Parses `log_call`: console.log with one string literal. The caller owns the returned message.
//
pub fn __parse_log_call(
    gpa: Allocator,
    parser: *Parser,
    diagnostic: *Diagnostic,
) ParseError!ast.LogCall {
    const location = parser.current.location;
    try __expect_identifier(gpa, parser, "console", "Expected 'console.log' or '}'.", diagnostic);
    _ = try __expect_token(gpa, parser, .period, "Expected '.' after 'console'.", diagnostic);
    try __expect_identifier(gpa, parser, "log", "Expected 'log' after 'console.'.", diagnostic);
    _ = try __expect_token(
        gpa,
        parser,
        .left_parenthesis,
        "Expected '(' after 'console.log'.",
        diagnostic,
    );
    const string_token = try __expect_token(
        gpa,
        parser,
        .string_literal,
        "Expected a string literal as the argument of 'console.log'.",
        diagnostic,
    );
    const message = try gpa.dupe(u8, string_token.text);
    errdefer gpa.free(message);

    _ = try __expect_token(
        gpa,
        parser,
        .right_parenthesis,
        "Expected ')' to end the call to 'console.log'.",
        diagnostic,
    );
    return .{
        .message = message,
        .location = location,
    };
}

//
// Parses `function_call`: a name and an empty argument list. When the next token is not an
// identifier, it points `diagnostic` at it with `name_message`, which says what the caller
// expected there. The caller owns the returned name.
//
pub fn __parse_function_call(
    gpa: Allocator,
    parser: *Parser,
    name_message: []const u8,
    diagnostic: *Diagnostic,
) ParseError!ast.FunctionCall {
    assert(name_message.len > 0);

    const name_token = try __expect_token(gpa, parser, .identifier, name_message, diagnostic);
    const function_name = try gpa.dupe(u8, name_token.text);
    errdefer gpa.free(function_name);
    const location = name_token.location;

    _ = try __expect_token(
        gpa,
        parser,
        .left_parenthesis,
        "Expected '(' after the function name.",
        diagnostic,
    );
    _ = try __expect_token(
        gpa,
        parser,
        .right_parenthesis,
        "Expected ')'. The call passes no arguments.",
        diagnostic,
    );
    assert(function_name.len > 0);
    return .{
        .function_name = function_name,
        .location = location,
    };
}

//
// Reads the next token when it is an identifier with the text `text`, so the parse functions can
// match `console`, `log` and `from`. Otherwise it points `diagnostic` at the token with `message`
// and returns error.InvalidSyntax.
//
pub fn __expect_identifier(
    gpa: Allocator,
    parser: *Parser,
    text: []const u8,
    message: []const u8,
    diagnostic: *Diagnostic,
) ParseError!void {
    assert(text.len > 0);
    assert(message.len > 0);

    const token = parser.current;
    if (token.kind == .identifier) {
        if (std.mem.eql(u8, token.text, text)) {
            try __advance_parser(gpa, parser, diagnostic);
            return;
        }
    }
    diagnostic.* = .{
        .location = token.location,
        .message = message,
    };
    return error.InvalidSyntax;
}

//
// Reads the next token when it is of kind `kind` and returns it, so the parse functions can check
// each token their rule names. Its text stays valid until the parser reads one more token.
// Otherwise it points `diagnostic` at the token with `message` and returns error.InvalidSyntax.
//
pub fn __expect_token(
    gpa: Allocator,
    parser: *Parser,
    kind: Token.Kind,
    message: []const u8,
    diagnostic: *Diagnostic,
) ParseError!Token {
    assert(message.len > 0);

    const token = parser.current;
    if (token.kind != kind) {
        diagnostic.* = .{
            .location = token.location,
            .message = message,
        };
        return error.InvalidSyntax;
    }
    if (kind != .end_of_file) {
        try __advance_parser(gpa, parser, diagnostic);
    }
    return token;
}

//
// Moves to the next token: the one __peek_token already read, or a new one from the tokenizer.
//
pub fn __advance_parser(gpa: Allocator, parser: *Parser, diagnostic: *Diagnostic) ParseError!void {
    assert(parser.current.kind != .end_of_file);

    if (parser.peeked) |peeked| {
        parser.current = peeked;
        parser.peeked = null;
        return;
    }
    parser.current = try tokenizer_module.next_token(gpa, parser.tokenizer, diagnostic);
    assert(parser.peeked == null);
}

//
// Returns the token after the current one, reading it from the tokenizer the first time, so
// __parse_statement can look one token ahead.
//
pub fn __peek_token(gpa: Allocator, parser: *Parser, diagnostic: *Diagnostic) ParseError!Token {
    assert(parser.current.kind != .end_of_file);

    if (parser.peeked) |peeked| {
        return peeked;
    }
    const token = try tokenizer_module.next_token(gpa, parser.tokenizer, diagnostic);
    parser.peeked = token;
    return token;
}

test {
    _ = @import("parser.test.zig");
}
