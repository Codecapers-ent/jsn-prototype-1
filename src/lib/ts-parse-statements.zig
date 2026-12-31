//
// Parses statements, blocks and variable declarations: the items of a module, a block or a function
// body, and the single statement that is the body of an `if`, a loop or a label. It hands `if`,
// `switch`, loops, `break`, `continue` and `try` to ts-parse-control-flow.zig, and functions and
// classes to ts-parse-functions.zig and ts-parse-classes.zig. It is part of the TypeScript parser
// that ts-parser.zig describes.
//

const std = @import("std");
const stack_guard = @import("stack-guard.zig");
const parse_ambient = @import("ts-parse-ambient.zig");
const parse_classes = @import("ts-parse-classes.zig");
const parse_control_flow = @import("ts-parse-control-flow.zig");
const parse_decorators = @import("ts-parse-decorators.zig");
const parse_enums = @import("ts-parse-enums.zig");
const parse_functions = @import("ts-parse-functions.zig");
const parse_namespaces = @import("ts-parse-namespaces.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_patterns = @import("ts-parse-patterns.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_type_declarations = @import("ts-parse-type-declarations.zig");
const parse_types = @import("ts-parse-types.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const SourceLocation = @import("diagnostic.zig").SourceLocation;
const Token = tokenizer_module.Token;

//
// Parses one item of a statement list: a function, async function, class or abstract class
// declaration, a `let`, `const`, `using` or `await using` declaration, an interface or type
// alias, or any statement. A
// module item, a block and a function body are lists of these. An interface, a type alias and a
// function's overload signature are erased, and an empty statement takes their place in the tree.
//
pub fn parse_statement_list_item(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    const location = parser.current.location;
    if (parser_module.is_keyword(parser, .function)) {
        return parse_functions.parse_function(gpa, parser, .declaration, false, location);
    }
    if (parser_module.is_keyword(parser, .class)) {
        return parse_classes.parse_class(gpa, parser, .declaration);
    }
    if (parse_decorators.is_decorator_start(parser)) {
        return parse_decorators.parse_decorated_class(gpa, parser);
    }
    if (try parse_enums.is_enum_declaration_start(gpa, parser)) {
        return parse_enums.parse_enum_declaration(gpa, parser, null);
    }
    if (try is_let_declaration_start(gpa, parser) or parser_module.is_keyword(parser, .@"const")) {
        const declaration = try parse_variable_declaration(gpa, parser, true, false);
        try parser_module.consume_semicolon(gpa, parser);
        return declaration;
    }
    if (try is_async_function_start(gpa, parser)) {
        try parser_module.advance(gpa, parser);
        assert(parser_module.is_keyword(parser, .function));
        return parse_functions.parse_function(gpa, parser, .declaration, true, location);
    }
    if (try is_using_declaration_start(gpa, parser)) {
        const declaration = try parse_using_declaration(gpa, parser, location, .using);
        try parser_module.consume_semicolon(gpa, parser);
        return declaration;
    }
    if (try is_await_using_start(gpa, parser)) {
        return parse_await_using_statement(gpa, parser);
    }
    if (parser.current.kind == .identifier) {
        if (try parse_type_declarations.is_type_declaration_start(gpa, parser)) {
            try parse_type_declarations.parse_type_declaration(gpa, parser);
            return parser_module.add_node(gpa, parser, location, .empty_statement);
        }
        if (try is_abstract_class_start(gpa, parser)) {
            try parser_module.advance(gpa, parser);
            return parse_classes.parse_class(gpa, parser, .declaration);
        }
        if (try parse_ambient.is_ambient_declaration_start(gpa, parser)) {
            _ = try parse_ambient.parse_ambient_declaration(gpa, parser);
            return parser_module.add_node(gpa, parser, location, .empty_statement);
        }
        if (try parse_namespaces.is_namespace_declaration_start(gpa, parser)) {
            return parse_namespaces.parse_namespace_statement(gpa, parser);
        }
    }
    return parse_statement(gpa, parser);
}

//
// Returns whether the current token is `let` starting a `let` declaration. `let` is a reserved
// word in strict mode code, so there it always does. In non-strict code it is a name, and starts
// a declaration only when a binding follows it: a `[`, a `{` or a name, on the same line or not.
// It peeks, so the caller calls it only where the current token starts a statement or a `for`
// head.
//
pub fn is_let_declaration_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!parser_module.is_keyword(parser, .let)) {
        return false;
    }
    if (parser.context.is_strict) {
        return true;
    }
    const after = try parser_module.peek(gpa, parser);
    return switch (after.kind) {
        .left_bracket, .left_brace => true,
        .identifier => after.is_escaped or !parser_module.is_reserved_here(parser, after.keyword) or
            after.keyword == .let,
        else => false,
    };
}

//
// Returns whether the current token is `using` followed on the same line by a name that can be
// bound, which starts a `using` declaration. Any other `using` is the name of a variable. It
// peeks, so the caller calls it only where the current token starts a statement.
//
pub fn is_using_declaration_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!parser_module.is_keyword(parser, .using)) {
        return false;
    }
    const after = try parser_module.peek(gpa, parser);
    return __is_using_binding_start(after);
}

//
// Returns whether `token`, the token after `using`, starts the binding of a `using` declaration:
// a name that is no reserved word, on the same line.
//
pub fn __is_using_binding_start(token: *const Token) bool {
    if (token.kind != .identifier or token.newline_before) {
        return false;
    }
    return token.is_escaped or !tokenizer_module.is_reserved_word(token.keyword);
}

//
// Returns whether the current token is `await`, where it is a keyword, followed on the same line
// by `using`, which may start an `await using` declaration. Whether it does depends on the token
// after `using`, which parse_await_using_statement reads.
//
pub fn is_await_using_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!parser_module.is_keyword(parser, .@"await") or !parser.context.is_async) {
        return false;
    }
    const after = try parser_module.peek(gpa, parser);
    if (after.kind != .identifier or after.keyword != .using or after.is_escaped) {
        return false;
    }
    return !after.newline_before;
}

//
// Parses a statement that starts with `await using`: an `await using` declaration when a name
// that can be bound follows `using` on the same line, otherwise an expression statement that
// awaits the variable `using`, as in `await using;`. The parser has one token of lookahead, so it
// reads the `await` first and leaves it in parser.pending_await_location for the expression.
//
pub fn parse_await_using_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser_module.is_keyword(parser, .@"await"));
    assert(parser.pending_await_location == null);

    const location = parser.current.location;
    if (parser.context.in_parameters) {
        return parser_module.fail(
            parser,
            location,
            "An async function's parameters cannot hold an `await` expression.",
        );
    }
    try parser_module.advance(gpa, parser);
    if (try is_using_declaration_start(gpa, parser)) {
        const declaration = try parse_using_declaration(gpa, parser, location, .@"await using");
        try parser_module.consume_semicolon(gpa, parser);
        return declaration;
    }
    if (parser.yield_or_await_location == null) {
        parser.yield_or_await_location = location;
    }
    parser.pending_await_location = location;
    const expression = try parse_operators.parse_expression(gpa, parser, true);
    assert(parser.pending_await_location == null);
    try parser_module.consume_semicolon(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{ .expression_statement = expression });
}

//
// Parses a `using` or `await using` declaration, which starts at `location`, from its `using`, the
// current token, to the end of its last declarator, and leaves the `;` to the caller. Each
// declarator binds a name, not a pattern, with an optional type annotation, which is erased, and
// needs an initializer. The names are lexical and cannot be assigned.
//
pub fn parse_using_declaration(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    kind: syntax_tree.VariableKind,
) ParseError!NodeIndex {
    assert(parser_module.is_keyword(parser, .using));
    assert(kind == .using or kind == .@"await using");

    try parser_module.advance(gpa, parser);
    const start = parser_module.begin_list(parser);
    while (true) {
        const declarator_location = parser.current.location;
        if (parser.current.kind != .identifier) {
            return parser_module.fail(
                parser,
                declarator_location,
                "A `using` declaration binds a name, not a pattern.",
            );
        }
        const id = try parse_patterns.parse_binding_target(gpa, parser, .lexical);
        if (parser.current.kind == .colon) {
            try parse_types.parse_type_annotation(gpa, parser);
        }
        if (!try parser_module.eat(gpa, parser, .equal)) {
            return parser_module.fail(
                parser,
                declarator_location,
                "A `using` declaration needs an initializer, `= value`.",
            );
        }
        try note_class_name(parser, id);
        const init = try parse_operators.parse_assignment_expression(gpa, parser, true);
        const declarator = try parser_module.add_node(gpa, parser, declarator_location, .{
            .variable_declarator = .{
                .id = id,
                .init = init,
            },
        });
        try parser_module.push_list_item(gpa, parser, declarator);
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    const declarations = try parser_module.finish_list(gpa, parser, start);
    assert(declarations.count >= 1);
    return parser_module.add_node(gpa, parser, location, .{
        .variable_declaration = .{
            .kind = kind,
            .declarations = declarations,
        },
    });
}

//
// Returns whether the current token is `abstract` followed by `class` with no line terminator in
// between, which starts an abstract class, whose `abstract` is erased. It peeks, so the caller
// calls it only where the current token is a name, after which no regular expression can start.
//
pub fn is_abstract_class_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!parse_types.is_contextual_word(&parser.current, "abstract")) {
        return false;
    }
    const after = try parser_module.peek(gpa, parser);
    assert(parser.current.kind == .identifier);
    if (after.kind != .identifier or after.keyword != .class or after.is_escaped) {
        return false;
    }
    return !after.newline_before;
}

//
// Reads a definite assignment assertion, the `!` in `let x!: number`, after `id`, a declared
// name, when a type annotation follows it on the same line. It only tells TypeScript's checker
// that the variable is assigned before it is read, so it is erased like the type.
//
pub fn __parse_definite_assignment_assertion(gpa: Allocator, parser: *Parser, id: NodeIndex) ParseError!void {
    if (parser.current.kind != .bang or parser.current.newline_before) {
        return;
    }
    if (syntax_tree.node_at(parser.tree, id).data != .identifier) {
        return;
    }
    const after = try parser_module.peek(gpa, parser);
    if (after.kind == .colon) {
        try parser_module.advance(gpa, parser);
    }
}

//
// Returns whether the current token is `async` followed by `function` with no line terminator in
// between, which starts an async function rather than an expression. It peeks, so the caller calls
// it only where the current token is `async` or another name, after which no regular expression
// can start.
//
pub fn is_async_function_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!parser_module.is_keyword(parser, .@"async")) {
        return false;
    }
    const after = try parser_module.peek(gpa, parser);
    if (after.kind != .identifier or after.keyword != .function or after.is_escaped) {
        return false;
    }
    return !after.newline_before;
}

//
// Parses a statement, not a declaration, as the body of an `if`, a loop or a label requires: a
// block, `var`, an empty statement, an expression statement, a labeled statement, `return`,
// `throw`, `debugger`, or one of those ts-parse-control-flow.zig parses. A declaration here is a
// syntax error, and so is an import or export, which can only stand at the top level of the
// module.
//
pub fn parse_statement(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    const token = parser.current;
    if (token.kind == .left_brace) {
        return parse_block_statement(gpa, parser);
    }
    if (token.kind == .semicolon) {
        try parser_module.advance(gpa, parser);
        return parser_module.add_node(gpa, parser, token.location, .empty_statement);
    }
    if (token.kind != .identifier) {
        return parse_expression_statement(gpa, parser);
    }
    if (try is_typescript_declaration_start(gpa, parser)) {
        return parse_typescript_declaration_statement(gpa, parser);
    }
    if (!token.is_escaped) {
        switch (token.keyword) {
            .@"var" => {
                const declaration = try parse_variable_declaration(gpa, parser, true, false);
                try parser_module.consume_semicolon(gpa, parser);
                return declaration;
            },
            .@"if",
            .@"for",
            .@"while",
            .do,
            .@"switch",
            .@"try",
            .@"break",
            .@"continue",
            => return parse_control_flow.parse_control_flow_statement(gpa, parser),
            .@"return" => return parse_return_statement(gpa, parser),
            .throw => return parse_throw_statement(gpa, parser),
            .debugger => {
                try parser_module.advance(gpa, parser);
                try parser_module.consume_semicolon(gpa, parser);
                return parser_module.add_node(gpa, parser, token.location, .debugger_statement);
            },
            .with => {
                if (parser.context.is_strict) {
                    return parser_module.fail(
                        parser,
                        token.location,
                        "A module is strict mode code, which cannot use a `with` statement.",
                    );
                }
                return parse_with_statement(gpa, parser);
            },
            .function => {
                return parser_module.fail(
                    parser,
                    token.location,
                    "A function declaration cannot be the body of a statement. Put it in a block.",
                );
            },
            .class => {
                return parser_module.fail(
                    parser,
                    token.location,
                    "A class declaration cannot be the body of a statement. Put it in a block.",
                );
            },
            .let, .@"const" => {
                // In non-strict code `let` is a name, which can start an expression statement
                // unless `[` follows it.
                if (token.keyword == .let and !parser.context.is_strict) {
                    const after = try parser_module.peek(gpa, parser);
                    if (after.kind != .left_bracket) {
                        return parse_expression_statement(gpa, parser);
                    }
                }
                return parser_module.fail(
                    parser,
                    token.location,
                    "A `let` or `const` declaration cannot be the body of a statement. " ++
                        "Put it in a block.",
                );
            },
            .@"export" => {
                return parser_module.fail(
                    parser,
                    token.location,
                    "An export declaration can only stand at the top level of the module.",
                );
            },
            .import => {
                const after = try parser_module.peek(gpa, parser);
                if (after.kind != .left_parenthesis and after.kind != .period) {
                    return parser_module.fail(
                        parser,
                        token.location,
                        "An import declaration can only stand at the top level of the module.",
                    );
                }
                return parse_expression_statement(gpa, parser);
            },
            .@"async" => {
                if (try is_async_function_start(gpa, parser)) {
                    return parser_module.fail(
                        parser,
                        token.location,
                        "A function declaration cannot be the body of a statement. " ++
                            "Put it in a block.",
                    );
                }
            },
            else => {},
        }
    }
    //
    // A name can be a label only when it is no reserved word. After any other name a `/` is
    // division, so peeking for the `:` cannot misread a regular expression.
    //
    if (!parser_module.is_reserved_here(parser, token.keyword)) {
        const after = try parser_module.peek(gpa, parser);
        if (after.kind == .colon) {
            return parse_labeled_statement(gpa, parser);
        }
    }
    return parse_expression_statement(gpa, parser);
}

//
// Returns whether the current token starts a declaration of TypeScript's own that its parser
// reads where only a statement may stand, as the body of an `if`, a loop or a label: an enum, a
// namespace, an interface or type alias, or an ambient declaration. TypeScript's parseStatement
// reads every declaration there, and its grammar errors cover only JavaScript's, so these stay.
//
pub fn is_typescript_declaration_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (try parse_enums.is_enum_declaration_start(gpa, parser)) {
        return true;
    }
    if (parser.current.kind != .identifier) {
        return false;
    }
    return try parse_type_declarations.is_type_declaration_start(gpa, parser) or
        try parse_ambient.is_ambient_declaration_start(gpa, parser) or
        try parse_namespaces.is_namespace_declaration_start(gpa, parser);
}

//
// Parses a declaration is_typescript_declaration_start found where only a statement may stand
// and returns the block TypeScript's emit puts its JavaScript in, as it puts the two statements
// of an enum, `var E; (function (E) { ... })(E || (E = {}));`, in a block there. TypeScript
// declares the name with `var` when the nearest block around it is the module, which it then
// joins, and with `let` in a block of its own otherwise, as `parse_enum_declaration` and
// `parse_namespace_statement` choose by the scope they are in.
//
pub fn parse_typescript_declaration_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const is_module_scope = parse_scopes.current_scope_kind(parser) == .module;
    if (!is_module_scope) {
        try parse_scopes.enter_scope(gpa, parser, .block);
    }
    const declaration = try parse_statement_list_item(gpa, parser);
    if (!is_module_scope) {
        try parse_scopes.exit_scope(gpa, parser);
    }
    const start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, declaration);
    const body = try parser_module.finish_list(gpa, parser, start);
    return parser_module.add_node(gpa, parser, location, .{ .block_statement = body });
}

//
// Notes, for the class expression that may start the initializer about to be read, the name a
// declarator's binding `id` gives it: ECMA-262's NamedEvaluation names an anonymous class
// expression that is a declarator's initializer after the declarator's name. parse_class takes the
// name when the class is decorated and has none of its own, and clears it either way, so only a
// class that starts the initializer, `@` or `class` being the current token, can take it.
//
pub fn note_class_name(parser: *Parser, id: NodeIndex) ParseError!void {
    parser.class_context_name = null;
    const is_class_start = parser.current.kind == .at or parser_module.is_keyword(parser, .class);
    if (!is_class_start) {
        return;
    }
    const target = syntax_tree.node_at(parser.tree, id).data;
    if (target != .identifier) {
        return;
    }
    parser.class_context_name = target.identifier;
}

//
// Parses an expression statement: an expression and the `;` that ends it, or its absence where
// automatic semicolon insertion allows it. The callers have already ruled out the tokens an
// expression statement cannot start with.
//
pub fn parse_expression_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser.current.kind != .left_brace);

    const expression = try parse_operators.parse_expression(gpa, parser, true);
    try parser_module.consume_semicolon(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{ .expression_statement = expression });
}

//
// Parses one or more labels and the statement they label, `name: statement`, into nested
// LabeledStatement nodes, the outermost first. Each label goes on Parser.labels while the
// statement is parsed, marked as a loop's when the statement is a loop, so `break` and `continue`
// can check the labels they name. A label cannot be used twice around a statement, and cannot
// label a function declaration in strict mode code.
//
pub fn parse_labeled_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser.current.kind == .identifier);

    const labels_start = parser.labels.items.len;
    const list_start = parser_module.begin_list(parser);
    defer parser.labels.shrinkRetainingCapacity(labels_start);
    defer parser.scratch.shrinkRetainingCapacity(list_start);

    while (parser.current.kind == .identifier and
        !parser_module.is_reserved_here(parser, parser.current.keyword))
    {
        const after = try parser_module.peek(gpa, parser);
        if (after.kind != .colon) {
            break;
        }
        try parser_module.check_label_identifier(parser);
        const name_text = parser.current.text;
        const label_base = parser.context.label_base;
        for (parser.labels.items[label_base..]) |label| {
            if (std.mem.eql(u8, syntax_tree.string_bytes(parser.tree, label.name), name_text)) {
                return parser_module.fail(
                    parser,
                    parser.current.location,
                    "This label is already used by a statement around this one.",
                );
            }
        }
        const location = parser.current.location;
        const name = try parser_module.add_token_text(gpa, parser);
        const identifier = try parser_module.add_node(gpa, parser, location, .{
            .identifier = name,
        });
        try parser.labels.append(gpa, .{
            .name = name,
            .is_loop = false,
        });
        try parser_module.push_list_item(gpa, parser, identifier);
        try parser_module.advance(gpa, parser);
        _ = try parser_module.expect(gpa, parser, .colon, "Expected `:` here.");
    }
    assert(parser.scratch.items.len > list_start);

    const is_loop = parser_module.is_keyword(parser, .@"for") or
        parser_module.is_keyword(parser, .@"while") or
        parser_module.is_keyword(parser, .do);
    for (parser.labels.items[labels_start..]) |*label| {
        label.is_loop = is_loop;
    }
    if (parser_module.is_keyword(parser, .function)) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A label cannot label a function declaration in strict mode code.",
        );
    }
    var body = try parse_statement(gpa, parser);
    //
    // Wrap the statement in the labels from the innermost out.
    //
    var position = parser.scratch.items.len;
    while (position > list_start) {
        position -= 1;
        const label = parser.scratch.items[position];
        const location = parser_module.node_pointer(parser, label).location;
        body = try parser_module.add_node(gpa, parser, location, .{
            .labeled_statement = .{
                .label = label,
                .body = body,
            },
        });
    }
    return body;
}

//
// Parses `with ( expression ) statement`, which only non-strict code reaches: parse_statement
// refuses it in strict mode code first. The body is parsed as any statement's body is.
//
pub fn parse_with_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(!parser.context.is_strict);

    try parser_module.advance(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .left_parenthesis, "Expected `(` here.");
    const object = try parse_operators.parse_expression(gpa, parser, true);
    _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
    const body = try parse_statement(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{
        .with_statement = .{
            .object = object,
            .body = body,
        },
    });
}

//
// Parses `return` and the expression it returns, if any, which can stand only in a function. A
// line terminator after `return` ends the statement.
//
pub fn parse_return_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .@"return"));

    if (!parser.context.in_function) {
        return parser_module.fail(
            parser,
            location,
            "A `return` statement can only appear in a function.",
        );
    }
    try parser_module.advance(gpa, parser);
    var argument: ?NodeIndex = null;
    const kind = parser.current.kind;
    const ends = kind == .semicolon or kind == .right_brace or kind == .end_of_file or
        parser.current.newline_before;
    if (!ends) {
        argument = try parse_operators.parse_expression(gpa, parser, true);
    }
    try parser_module.consume_semicolon(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{ .return_statement = argument });
}

//
// Parses `throw` and the expression it throws, which must start on the same line.
//
pub fn parse_throw_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .throw));

    try parser_module.advance(gpa, parser);
    if (parser.current.newline_before) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "The expression a `throw` statement throws must start on the same line.",
        );
    }
    const argument = try parse_operators.parse_expression(gpa, parser, true);
    try parser_module.consume_semicolon(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{ .throw_statement = argument });
}

//
// Parses a block, `{ items }`, in a scope of its own.
//
pub fn parse_block_statement(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser.current.kind == .left_brace);

    try parse_scopes.enter_scope(gpa, parser, .block);
    const body = try parse_block_body(gpa, parser);
    try parse_scopes.exit_scope(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{ .block_statement = body });
}

//
// Parses `{`, statement list items up to the matching `}`, and the `}`, and returns the items,
// without starting a scope, so a catch clause can parse its block in the scope of its parameter.
//
pub fn parse_block_body(gpa: Allocator, parser: *Parser) ParseError!NodeList {
    _ = try parser_module.expect(gpa, parser, .left_brace, "Expected `{` here.");
    const start = parser_module.begin_list(parser);
    while (parser.current.kind != .right_brace) {
        if (parser.current.kind == .end_of_file) {
            return parser_module.fail(parser, parser.current.location, "Expected `}` here.");
        }
        const item = try parse_statement_list_item(gpa, parser);
        try parser_module.push_list_item(gpa, parser, item);
    }
    try parser_module.advance(gpa, parser);
    const items = try parser_module.finish_list(gpa, parser, start);
    assert(parser.scratch.items.len == start);
    return items;
}

//
// Parses a `var`, `let` or `const` declaration from its keyword, the current token, to the end of
// its last declarator, and leaves the `;` to the caller, since a `for` statement has none. Each
// name is declared as a `var` or as lexical, and a type annotation after it is erased. With
// `allow_in` false, as in the head of a `for` statement, the initializers cannot use the `in`
// operator outside parentheses. A `const` and a pattern need an initializer, except as the binding
// of a for-in or for-of statement, which `is_for_binding` allows when `in` or `of` follows the
// binding.
//
pub fn parse_variable_declaration(
    gpa: Allocator,
    parser: *Parser,
    allow_in: bool,
    is_for_binding: bool,
) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser.current.kind == .identifier);
    assert(!parser.current.is_escaped);

    var kind: syntax_tree.VariableKind = .@"var";
    var binding_kind: parse_scopes.BindingKind = .var_binding;
    switch (parser.current.keyword) {
        .@"var" => {},
        .let => {
            kind = .let;
            binding_kind = .lexical;
        },
        else => {
            assert(parser.current.keyword == .@"const");
            kind = .@"const";
            binding_kind = .lexical;
        },
    }
    try parser_module.advance(gpa, parser);
    const start = parser_module.begin_list(parser);
    while (true) {
        const declarator_location = parser.current.location;
        const id = try parse_patterns.parse_binding_target(gpa, parser, binding_kind);
        try __parse_definite_assignment_assertion(gpa, parser, id);
        if (parser.current.kind == .colon) {
            try parse_types.parse_type_annotation(gpa, parser);
        }
        var init: ?NodeIndex = null;
        if (try parser_module.eat(gpa, parser, .equal)) {
            try note_class_name(parser, id);
            init = try parse_operators.parse_assignment_expression(gpa, parser, allow_in);
        } else {
            try __parse_variable_declaration_check_missing_initializer(
                parser,
                kind,
                id,
                is_for_binding,
            );
        }
        const declarator = try parser_module.add_node(gpa, parser, declarator_location, .{
            .variable_declarator = .{
                .id = id,
                .init = init,
            },
        });
        try parser_module.push_list_item(gpa, parser, declarator);
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    const declarations = try parser_module.finish_list(gpa, parser, start);
    assert(declarations.count >= 1);
    return parser_module.add_node(gpa, parser, location, .{
        .variable_declaration = .{
            .kind = kind,
            .declarations = declarations,
        },
    });
}

//
// Reports a syntax error at the binding `id` when a declarator with that binding and no
// initializer needs one: a `const`, or a pattern, unless it is the binding of a for-in or for-of
// statement, which `in` or `of` after it shows. The error points at the binding, as node's does,
// since the token after it may be on a later line.
//
pub fn __parse_variable_declaration_check_missing_initializer(
    parser: *Parser,
    kind: syntax_tree.VariableKind,
    id: NodeIndex,
    is_for_binding: bool,
) ParseError!void {
    const is_pattern = parser_module.node_pointer(parser, id).data != .identifier;
    if (kind != .@"const" and !is_pattern) {
        return;
    }
    if (is_for_binding) {
        if (parser_module.is_keyword(parser, .in) or parser_module.is_keyword(parser, .of)) {
            return;
        }
    }
    const binding_location = parser_module.node_pointer(parser, id).location;
    if (is_pattern) {
        return parser_module.fail(
            parser,
            binding_location,
            "A declaration with a pattern needs an initializer, `= value`.",
        );
    }
    return parser_module.fail(
        parser,
        binding_location,
        "A `const` declaration needs an initializer, `= value`.",
    );
}

test {
    _ = @import("ts-parse-statements.test.zig");
}
