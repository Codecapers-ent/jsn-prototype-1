//
// Parses the statements that steer control: `if`, `switch`, the `while`, `do`-`while` and `for`
// loops in all their forms, `break`, `continue` and `try`. It sets the context and the scopes these
// statements open, so the statements inside them can check where `break` and `continue` stand and
// which names they may declare. It is part of the TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const parse_operators = @import("ts-parse-operators.zig");
const parse_patterns = @import("ts-parse-patterns.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_statements = @import("ts-parse-statements.zig");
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
const SyntaxError = @import("diagnostic.zig").SyntaxError;

//
// Parses the statement that starts with the current keyword, which is `if`, `switch`, `while`,
// `do`, `for`, `break`, `continue` or `try`, so parse_statement can hand all of them here.
//
pub fn parse_control_flow_statement(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    assert(parser.current.kind == .identifier);
    assert(!parser.current.is_escaped);

    switch (parser.current.keyword) {
        .@"if" => return parse_if_statement(gpa, parser),
        .@"switch" => return parse_switch_statement(gpa, parser),
        .@"while" => return parse_while_statement(gpa, parser),
        .do => return parse_do_while_statement(gpa, parser),
        .@"for" => return parse_for_statement(gpa, parser),
        .@"break", .@"continue" => return parse_break_or_continue_statement(gpa, parser),
        else => {
            assert(parser.current.keyword == .@"try");
            return parse_try_statement(gpa, parser);
        },
    }
}

//
// Parses `( expression )`, the condition of an `if`, `while`, `do`-`while` or `switch`, and
// returns the expression.
//
pub fn parse_condition(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    _ = try parser_module.expect(gpa, parser, .left_parenthesis, "Expected `(` here.");
    const expression = try parse_operators.parse_expression(gpa, parser, true);
    _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
    assert(expression < parser.tree.nodes.items.len);
    return expression;
}

//
// Parses `if ( condition ) statement` and an optional `else statement`.
//
pub fn parse_if_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .@"if"));

    try parser_module.advance(gpa, parser);
    const test_expression = try parse_condition(gpa, parser);
    const consequent = try parse_statements.parse_statement(gpa, parser);
    var alternate: ?NodeIndex = null;
    if (try parser_module.eat_keyword(gpa, parser, .@"else")) {
        alternate = try parse_statements.parse_statement(gpa, parser);
    }
    return parser_module.add_node(gpa, parser, location, .{
        .if_statement = .{
            .test_expression = test_expression,
            .consequent = consequent,
            .alternate = alternate,
        },
    });
}

//
// Parses the statement that is a loop's body, with the context marking it as in a loop, so
// `break` and `continue` can appear in it.
//
pub fn parse_loop_body(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    var context = parser.context;
    context.in_iteration = true;
    const body = try parser_module.with_context(
        gpa,
        parser,
        context,
        parse_statements.parse_statement,
        .{},
    );
    assert(!parser.context.in_iteration or context.in_iteration);
    return body;
}

//
// Parses `while ( condition ) statement`.
//
pub fn parse_while_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .@"while"));

    try parser_module.advance(gpa, parser);
    const test_expression = try parse_condition(gpa, parser);
    const body = try parse_loop_body(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{
        .while_statement = .{
            .test_expression = test_expression,
            .body = body,
        },
    });
}

//
// Parses `do statement while ( condition )` and the `;` after it, which may be left out before
// any token.
//
pub fn parse_do_while_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .do));

    try parser_module.advance(gpa, parser);
    const body = try parse_loop_body(gpa, parser);
    _ = try parser_module.expect_keyword(gpa, parser, .@"while", "Expected `while` here.");
    const test_expression = try parse_condition(gpa, parser);
    _ = try parser_module.eat(gpa, parser, .semicolon);
    return parser_module.add_node(gpa, parser, location, .{
        .do_while_statement = .{
            .body = body,
            .test_expression = test_expression,
        },
    });
}

//
// Parses `switch ( discriminant ) { cases }`. The cases share one block scope, and a `break` can
// appear in them.
//
pub fn parse_switch_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .@"switch"));

    try parser_module.advance(gpa, parser);
    const discriminant = try parse_condition(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .left_brace, "Expected `{` here.");
    try parse_scopes.enter_scope(gpa, parser, .block);
    var context = parser.context;
    context.in_switch = true;
    const cases = try parser_module.with_context(
        gpa,
        parser,
        context,
        __parse_switch_statement_cases,
        .{},
    );
    try parse_scopes.exit_scope(gpa, parser);
    try parser_module.advance(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{
        .switch_statement = .{
            .discriminant = discriminant,
            .cases = cases,
        },
    });
}

//
// Parses the `case` and `default` clauses of a switch up to its `}`, which stays the current
// token, for parse_switch_statement. A switch has at most one `default`.
//
pub fn __parse_switch_statement_cases(gpa: Allocator, parser: *Parser) ParseError!NodeList {
    const start = parser_module.begin_list(parser);
    var has_default = false;
    while (parser.current.kind != .right_brace) {
        const location = parser.current.location;
        var test_expression: ?NodeIndex = null;
        if (parser_module.is_keyword(parser, .case)) {
            try parser_module.advance(gpa, parser);
            // The `:` after the test is the clause's, so `case (a):` is no arrow function.
            parser.forbids_arrow_return_type = true;
            test_expression = try parse_operators.parse_expression(gpa, parser, true);
        } else if (parser_module.is_keyword(parser, .default)) {
            if (has_default) {
                return parser_module.fail(
                    parser,
                    location,
                    "A `switch` statement can have only one `default` clause.",
                );
            }
            has_default = true;
            try parser_module.advance(gpa, parser);
        } else {
            return parser_module.fail(parser, location, "Expected `case`, `default` or `}` here.");
        }
        _ = try parser_module.expect(gpa, parser, .colon, "Expected `:` here.");
        const consequent_start = parser_module.begin_list(parser);
        while (parser.current.kind != .right_brace and
            !parser_module.is_keyword(parser, .case) and
            !parser_module.is_keyword(parser, .default))
        {
            if (parser.current.kind == .end_of_file) {
                return parser_module.fail(parser, parser.current.location, "Expected `}` here.");
            }
            const item = try parse_statements.parse_statement_list_item(gpa, parser);
            try __parse_switch_check_using(parser, item);
            try parser_module.push_list_item(gpa, parser, item);
        }
        const consequent = try parser_module.finish_list(gpa, parser, consequent_start);
        const case = try parser_module.add_node(gpa, parser, location, .{
            .switch_case = .{
                .test_expression = test_expression,
                .consequent = consequent,
            },
        });
        try parser_module.push_list_item(gpa, parser, case);
    }
    return parser_module.finish_list(gpa, parser, start);
}

//
// Parses a `for` statement in any of its forms: `for ( init ; test ; update )`, for-in, for-of
// and `for await ( ... of ... )`, which only an async function or the top level of the module
// allows. The head and the body share a block scope, so the names a `let` or `const` in the head
// declares clash with a `var` of the same name in the body.
//
pub fn parse_for_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .@"for"));

    try parser_module.advance(gpa, parser);
    var await_location: ?SourceLocation = null;
    if (parser_module.is_keyword(parser, .@"await")) {
        if (!parser.context.is_async) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "`for await` can only appear in an async function or at the top level of a module.",
            );
        }
        await_location = parser.current.location;
        try parser_module.advance(gpa, parser);
    }
    _ = try parser_module.expect(gpa, parser, .left_parenthesis, "Expected `(` here.");
    try parse_scopes.enter_scope(gpa, parser, .block);
    const statement = try __parse_for_statement_after_parenthesis(
        gpa,
        parser,
        location,
        await_location,
    );
    try parse_scopes.exit_scope(gpa, parser);
    return statement;
}

//
// Parses a `for` statement from just after its `(` to the end of its body, for
// parse_for_statement. `await_location` is where its `await` is, or null.
//
pub fn __parse_for_statement_after_parenthesis(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    await_location: ?SourceLocation,
) ParseError!NodeIndex {
    assert(location.line >= 1);

    if (parser.current.kind == .semicolon) {
        if (await_location) |where| {
            return __parse_for_statement_fail_await(parser, where);
        }
        return parse_for_rest(gpa, parser, location, null);
    }
    const is_declaration = parser_module.is_keyword(parser, .@"var") or
        try parse_statements.is_let_declaration_start(gpa, parser) or
        parser_module.is_keyword(parser, .@"const");
    if (is_declaration) {
        const declaration = try parse_statements.parse_variable_declaration(
            gpa,
            parser,
            false,
            true,
        );
        if (parser_module.is_keyword(parser, .in) or parser_module.is_keyword(parser, .of)) {
            try __parse_for_statement_check_declaration(parser, declaration);
            return parse_for_in_or_of_rest(gpa, parser, location, declaration, await_location);
        }
        if (await_location) |where| {
            return __parse_for_statement_fail_await(parser, where);
        }
        return parse_for_rest(gpa, parser, location, declaration);
    }
    if (try parse_statements.is_await_using_start(gpa, parser)) {
        //
        // `await using` followed by a name that can be bound on the same line declares it;
        // otherwise the head starts with an await expression of the name `using`, which the
        // parser has one token of lookahead to read after the `await` it took.
        //
        const await_using_location = parser.current.location;
        if (parser.context.in_parameters) {
            return parser_module.fail(
                parser,
                await_using_location,
                "An async function's parameters cannot hold an `await` expression.",
            );
        }
        try parser_module.advance(gpa, parser);
        if (try parse_statements.is_using_declaration_start(gpa, parser)) {
            try parser_module.advance(gpa, parser);
            return __parse_for_using(gpa, parser, location, await_using_location, .@"await using", await_location);
        }
        if (parser.yield_or_await_location == null) {
            parser.yield_or_await_location = await_using_location;
        }
        parser.pending_await_location = await_using_location;
    } else if (try parse_statements.is_using_declaration_start(gpa, parser)) {
        const using_location = parser.current.location;
        const after = try parser_module.peek(gpa, parser);
        if (after.keyword != .of or after.is_escaped) {
            try parser_module.advance(gpa, parser);
            return __parse_for_using(gpa, parser, location, using_location, .using, await_location);
        }
        //
        // `using of` declares `of` when `=` follows, as in `for (using of = x;;)`. Otherwise it
        // is a for-of statement over the name `using`, since a for-of statement cannot start a
        // `using` declaration with `using of`.
        //
        const name = try parser_module.add_token_text(gpa, parser);
        try parser_module.advance(gpa, parser);
        const next = try parser_module.peek(gpa, parser);
        if (next.kind == .equal) {
            return __parse_for_using(gpa, parser, location, using_location, .using, await_location);
        }
        const left = try parser_module.add_node(gpa, parser, using_location, .{ .identifier = name });
        return parse_for_in_or_of_rest(gpa, parser, location, left, await_location);
    }
    if (await_location != null and parser_module.is_keyword(parser, .@"async")) {
        //
        // `for await (async of x)` iterates into the name `async`, where an ordinary for-of would
        // read `async of` as the start of an arrow function.
        //
        const after = try parser_module.peek(gpa, parser);
        if (after.kind == .identifier and after.keyword == .of and !after.is_escaped) {
            const left = try parser_module.parse_identifier_reference(gpa, parser);
            return parse_for_in_or_of_rest(gpa, parser, location, left, await_location);
        }
    }
    if (await_location == null and parser_module.is_keyword(parser, .@"async")) {
        //
        // `for (async in o)` iterates into the name `async`, where an expression would read
        // `async in` as the start of an arrow function with the parameter `in`.
        //
        const after = try parser_module.peek(gpa, parser);
        if (after.kind == .identifier and after.keyword == .in and !after.is_escaped) {
            const left = try parser_module.parse_identifier_reference(gpa, parser);
            return parse_for_in_or_of_rest(gpa, parser, location, left, null);
        }
    }
    const start = parser.current;
    const saved_cover_initializer = parser.cover_initializer_location;
    defer parser.cover_initializer_location = saved_cover_initializer;
    parser.cover_initializer_location = null;
    const init = try parse_operators.parse_expression_cover(gpa, parser, false);
    if (parser_module.is_keyword(parser, .in) or parser_module.is_keyword(parser, .of)) {
        if (await_location == null and parser_module.is_keyword(parser, .of)) {
            try __parse_for_statement_check_async_of(parser, start, init);
        }
        // A call can stand here, as is_call_target explains, but not in for-await, which V8
        // refuses.
        try parse_patterns.to_assignment_or_call_target(gpa, parser, init, true, await_location != null);
        return parse_for_in_or_of_rest(gpa, parser, location, init, await_location);
    }
    try parse_operators.check_cover_initializer(parser);
    if (await_location) |where| {
        return __parse_for_statement_fail_await(parser, where);
    }
    return parse_for_rest(gpa, parser, location, init);
}

//
// Reports the left side of a for-of statement that is the name `async`, written with no escape
// and no parentheses, which the grammar rules out so `for (async of` can only start an arrow
// function. `start` is the left side's first token and `left` its node.
//
pub fn __parse_for_statement_check_async_of(
    parser: *Parser,
    start: tokenizer_module.Token,
    left: NodeIndex,
) SyntaxError!void {
    const node = parser_module.node_pointer(parser, left);
    assert(node.location.line >= 1);

    if (start.kind != .identifier or start.keyword != .@"async" or start.is_escaped) {
        return;
    }
    if (node.data != .identifier or node.is_parenthesized) {
        return;
    }
    return parser_module.fail(
        parser,
        start.location,
        "A for-of statement cannot start with `async of`. Put `async` in parentheses.",
    );
}

//
// Reports `for await` on a `for` statement that is not a for-of statement.
//
pub fn __parse_for_statement_fail_await(
    parser: *Parser,
    location: SourceLocation,
) SyntaxError {
    assert(location.line >= 1);
    return parser_module.fail(parser, location, "Only a for-of statement can use `for await`.");
}

//
// Reports a syntax error unless the declaration before the `in` or `of` of a for-in or for-of
// statement has one declarator with no initializer.
//
pub fn __parse_for_statement_check_declaration(
    parser: *Parser,
    declaration: NodeIndex,
) ParseError!void {
    const node = parser_module.node_pointer(parser, declaration);
    const declarations = node.data.variable_declaration.declarations;
    assert(declarations.count >= 1);

    const items = syntax_tree.node_list_items(parser.tree, declarations);
    if (items.len > 1) {
        return parser_module.fail(
            parser,
            parser_module.node_pointer(parser, items[1]).location,
            "A for-in or for-of statement can declare only one binding.",
        );
    }
    const declarator = parser_module.node_pointer(parser, items[0]);
    if (declarator.data.variable_declarator.init != null) {
        return parser_module.fail(
            parser,
            declarator.location,
            "The binding of a for-in or for-of statement cannot have an initializer.",
        );
    }
}

//
// Parses the rest of `for ( init ; test ; update ) statement` from the first `;`, where `init` is
// the declaration or expression before it, or null.
//
pub fn parse_for_rest(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    init: ?NodeIndex,
) ParseError!NodeIndex {
    _ = try parser_module.expect(gpa, parser, .semicolon, "Expected `;` here.");
    var test_expression: ?NodeIndex = null;
    if (parser.current.kind != .semicolon) {
        test_expression = try parse_operators.parse_expression(gpa, parser, true);
    }
    _ = try parser_module.expect(gpa, parser, .semicolon, "Expected `;` here.");
    var update: ?NodeIndex = null;
    if (parser.current.kind != .right_parenthesis) {
        update = try parse_operators.parse_expression(gpa, parser, true);
    }
    _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
    const body = try parse_loop_body(gpa, parser);
    assert(location.line >= 1);
    return parser_module.add_node(gpa, parser, location, .{
        .for_statement = .{
            .init = init,
            .test_expression = test_expression,
            .update = update,
            .body = body,
        },
    });
}

//
// Parses the rest of a for-in or for-of statement from its `in` or `of`, the current token, where
// `left` is the binding or assignment target before it and `await_location` is where the `await`
// of `for await` is, or null. A for-in statement takes any expression on its right, a for-of
// statement an assignment expression.
//
pub fn parse_for_in_or_of_rest(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    left: NodeIndex,
    await_location: ?SourceLocation,
) ParseError!NodeIndex {
    if (parser_module.is_keyword(parser, .in)) {
        if (await_location) |where| {
            return __parse_for_statement_fail_await(parser, where);
        }
        try parser_module.advance(gpa, parser);
        const right = try parse_operators.parse_expression(gpa, parser, true);
        _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
        const body = try parse_loop_body(gpa, parser);
        return parser_module.add_node(gpa, parser, location, .{
            .for_in_statement = .{
                .left = left,
                .right = right,
                .body = body,
            },
        });
    }
    assert(parser_module.is_keyword(parser, .of));
    try parser_module.advance(gpa, parser);
    const right = try parse_operators.parse_assignment_expression(gpa, parser, true);
    _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
    const body = try parse_loop_body(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{
        .for_of_statement = .{
            .left = left,
            .right = right,
            .body = body,
            .is_await = await_location != null,
        },
    });
}

//
// Parses `break` or `continue` and the label it may name on the same line. With no label, `break`
// can stand only in a loop or a `switch` and `continue` only in a loop. A label must be on a
// statement around this one in the same function, and for `continue`, on a loop.
//
pub fn parse_break_or_continue_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const is_break = parser_module.is_keyword(parser, .@"break");
    assert(is_break or parser_module.is_keyword(parser, .@"continue"));

    try parser_module.advance(gpa, parser);
    var label: ?NodeIndex = null;
    if (parser.current.kind == .identifier and !parser.current.newline_before) {
        try parser_module.check_label_identifier(parser);
        const name_location = parser.current.location;
        const target = __parse_break_or_continue_statement_find_label(parser) orelse {
            return parser_module.fail(
                parser,
                name_location,
                "No statement around this one in the same function has this label.",
            );
        };
        if (!is_break and !target.is_loop) {
            return parser_module.fail(
                parser,
                name_location,
                "`continue` can only name the label of a loop.",
            );
        }
        label = try parser_module.add_node(gpa, parser, name_location, .{
            .identifier = target.name,
        });
        try parser_module.advance(gpa, parser);
    } else {
        if (is_break) {
            if (!parser.context.in_iteration and !parser.context.in_switch) {
                return parser_module.fail(
                    parser,
                    location,
                    "`break` can only appear in a loop or a `switch` statement.",
                );
            }
        } else {
            if (!parser.context.in_iteration) {
                return parser_module.fail(
                    parser,
                    location,
                    "`continue` can only appear in a loop.",
                );
            }
        }
    }
    try parser_module.consume_semicolon(gpa, parser);
    if (is_break) {
        return parser_module.add_node(gpa, parser, location, .{ .break_statement = label });
    }
    return parser_module.add_node(gpa, parser, location, .{ .continue_statement = label });
}

//
// Returns the innermost label of the current function named by the current token, or null.
//
pub fn __parse_break_or_continue_statement_find_label(parser: *const Parser) ?parser_module.Label {
    const labels = parser.labels.items[parser.context.label_base..];
    assert(parser.current.kind == .identifier);

    var position = labels.len;
    while (position > 0) {
        position -= 1;
        const label = labels[position];
        const name = syntax_tree.string_bytes(parser.tree, label.name);
        if (std.mem.eql(u8, name, parser.current.text)) {
            return label;
        }
    }
    return null;
}

//
// Parses `try` with its block and a catch clause, a finally clause or both. The catch clause's
// parameter, which can be left out, and its block share one scope, so a name the parameter binds
// clashes with a lexical declaration of the block, and with a `var` of the block when the
// parameter is a pattern.
//
pub fn parse_try_statement(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .@"try"));

    try parser_module.advance(gpa, parser);
    if (parser.current.kind != .left_brace) {
        return parser_module.fail(parser, parser.current.location, "Expected `{` here.");
    }
    const block = try parse_statements.parse_block_statement(gpa, parser);
    var handler: ?NodeIndex = null;
    if (parser_module.is_keyword(parser, .@"catch")) {
        handler = try parse_catch_clause(gpa, parser);
    }
    var finalizer: ?NodeIndex = null;
    if (try parser_module.eat_keyword(gpa, parser, .finally)) {
        if (parser.current.kind != .left_brace) {
            return parser_module.fail(parser, parser.current.location, "Expected `{` here.");
        }
        finalizer = try parse_statements.parse_block_statement(gpa, parser);
    }
    if (handler == null and finalizer == null) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A `try` statement needs a `catch` or a `finally` clause.",
        );
    }
    return parser_module.add_node(gpa, parser, location, .{
        .try_statement = .{
            .block = block,
            .handler = handler,
            .finalizer = finalizer,
        },
    });
}

//
// Parses `catch`, its parameter in parentheses if there is one, and its block, in one scope of the
// catch clause.
//
pub fn parse_catch_clause(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .@"catch"));

    try parser_module.advance(gpa, parser);
    try parse_scopes.enter_scope(gpa, parser, .catch_clause);
    var param: ?NodeIndex = null;
    if (try parser_module.eat(gpa, parser, .left_parenthesis)) {
        if (parser.current.kind == .identifier) {
            const name_location = parser.current.location;
            const identifier = try parser_module.parse_binding_identifier(gpa, parser);
            const reference = parser_module.node_pointer(parser, identifier).data.identifier;
            const name = syntax_tree.string_bytes(parser.tree, reference);
            try parse_scopes.declare(gpa, parser, name, .catch_parameter, name_location);
            param = identifier;
        } else {
            param = try parse_patterns.parse_binding_target(gpa, parser, .lexical);
        }
        _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
    }
    const body_location = parser.current.location;
    const items = try parse_statements.parse_block_body(gpa, parser);
    try parse_scopes.exit_scope(gpa, parser);
    const body = try parser_module.add_node(gpa, parser, body_location, .{
        .block_statement = items,
    });
    return parser_module.add_node(gpa, parser, location, .{
        .catch_clause = .{
            .param = param,
            .body = body,
        },
    });
}

//
// Refuses `item`, a statement of a case or default clause, when it is a `using` or `await using`
// declaration, which cannot stand directly in a clause, since a clause has no block of its own to
// dispose of the value at the end of. A block in the clause can hold one.
//
pub fn __parse_switch_check_using(parser: *Parser, item: NodeIndex) SyntaxError!void {
    const node = parser_module.node_pointer(parser, item);
    if (node.data != .variable_declaration) {
        return;
    }
    const kind = node.data.variable_declaration.kind;
    if (kind != .using and kind != .@"await using") {
        return;
    }
    return parser_module.fail(
        parser,
        node.location,
        "A `using` declaration cannot stand directly in a `case` or `default` clause. " ++
            "Put it in a block.",
    );
}

//
// Parses a `for` statement whose head starts with a `using` or `await using` declaration, which
// starts at `declaration_location`, from its first binding, the current token, to the end of the
// statement, which starts at `location`. One name followed by `of` makes a for-of statement whose
// binding takes each value, disposed of at the end of each iteration; otherwise every declarator
// needs an initializer and the statement is `for ( declaration ; test ; update )`, whose values
// are disposed of when the loop ends. A for-in statement cannot declare a `using` binding, and
// `for await` is a for-of statement only.
//
pub fn __parse_for_using(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    declaration_location: SourceLocation,
    kind: syntax_tree.VariableKind,
    await_location: ?SourceLocation,
) ParseError!NodeIndex {
    assert(kind == .using or kind == .@"await using");
    assert(parser.current.kind == .identifier);

    const start = parser_module.begin_list(parser);
    var declarator_location = parser.current.location;
    var id = try parse_patterns.parse_binding_target(gpa, parser, .lexical);
    if (parser_module.is_keyword(parser, .of)) {
        const declarator = try parser_module.add_node(gpa, parser, declarator_location, .{
            .variable_declarator = .{
                .id = id,
                .init = null,
            },
        });
        try parser_module.push_list_item(gpa, parser, declarator);
        const declarations = try parser_module.finish_list(gpa, parser, start);
        const declaration = try parser_module.add_node(gpa, parser, declaration_location, .{
            .variable_declaration = .{
                .kind = kind,
                .declarations = declarations,
            },
        });
        return parse_for_in_or_of_rest(gpa, parser, location, declaration, await_location);
    }
    if (parser_module.is_keyword(parser, .in)) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A for-in statement cannot declare a `using` binding.",
        );
    }
    if (await_location) |where| {
        return __parse_for_statement_fail_await(parser, where);
    }
    while (true) {
        if (!try parser_module.eat(gpa, parser, .equal)) {
            return parser_module.fail(
                parser,
                declarator_location,
                "A `using` declaration needs an initializer, `= value`.",
            );
        }
        const init = try parse_operators.parse_assignment_expression(gpa, parser, false);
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
        declarator_location = parser.current.location;
        if (parser.current.kind != .identifier) {
            return parser_module.fail(
                parser,
                declarator_location,
                "A `using` declaration binds a name, not a pattern.",
            );
        }
        id = try parse_patterns.parse_binding_target(gpa, parser, .lexical);
    }
    const declarations = try parser_module.finish_list(gpa, parser, start);
    const declaration = try parser_module.add_node(gpa, parser, declaration_location, .{
        .variable_declaration = .{
            .kind = kind,
            .declarations = declarations,
        },
    });
    return parse_for_rest(gpa, parser, location, declaration);
}

test {
    _ = @import("ts-parse-control-flow.test.zig");
}
