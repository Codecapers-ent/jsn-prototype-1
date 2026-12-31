//
// Parses expressions from the comma operator down to unary and update expressions: sequences,
// assignments, `yield`, conditionals, binary and logical operators by precedence climbing, `**`,
// unary operators, `await`, and prefix and postfix `++` and `--`. Left-hand-side expressions below
// them are in ts-parse-member-call.zig. It is part of the TypeScript parser that ts-parser.zig
// describes.
//
// Each expression comes in two forms. The checked form, such as parse_assignment_expression,
// reports a `{ a = 1 }` initializer or a second `__proto__` left pending in
// parser.cover_initializer_location, as nothing can turn the expression into a pattern any more.
// The cover form, such as parse_assignment_expression_cover, leaves it pending for an array or
// object literal, parentheses or arguments around it that may still turn into a pattern or into
// parameters.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const stack_guard = @import("stack-guard.zig");
const parse_jsx = @import("ts-parse-jsx.zig");
const parser_module = @import("ts-parser.zig");
const parse_member_call = @import("ts-parse-member-call.zig");
const parse_patterns = @import("ts-parse-patterns.zig");
const parse_type_declarations = @import("ts-parse-type-declarations.zig");
const parse_types = @import("ts-parse-types.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const SourceLocation = diagnostic_module.SourceLocation;
const SyntaxError = diagnostic_module.SyntaxError;
const Token = tokenizer_module.Token;

//
// Parses an expression, assignment expressions separated by commas, and returns its node, a
// SequenceExpression when there is more than one. With `allow_in` false, as in the head of a
// `for` statement, `in` is not an operator outside brackets. It reports a pending `{ a = 1 }`
// initializer.
//
pub fn parse_expression(gpa: Allocator, parser: *Parser, allow_in: bool) ParseError!NodeIndex {
    const saved_cover_initializer = parser.cover_initializer_location;
    parser.cover_initializer_location = null;
    const expression = try parse_expression_cover(gpa, parser, allow_in);
    try check_cover_initializer(parser);
    parser.cover_initializer_location = saved_cover_initializer;
    assert(expression < parser.tree.nodes.items.len);
    return expression;
}

//
// Parses an expression like parse_expression, but leaves a `{ a = 1 }` initializer pending in
// parser.cover_initializer_location, for the head of a for-in or for-of statement, whose left side
// turns into a pattern once the parser reaches the `in` or `of`. The caller reports it with
// check_cover_initializer or consumes it with to_assignment_target.
//
pub fn parse_expression_cover(
    gpa: Allocator,
    parser: *Parser,
    allow_in: bool,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const first = try parse_assignment_expression_cover(gpa, parser, allow_in);
    if (parser.current.kind != .comma) {
        return first;
    }
    const start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, first);
    while (try parser_module.eat(gpa, parser, .comma)) {
        const expression = try parse_assignment_expression_cover(gpa, parser, allow_in);
        try parser_module.push_list_item(gpa, parser, expression);
    }
    const expressions = try parser_module.finish_list(gpa, parser, start);
    assert(expressions.count >= 2);
    return parser_module.add_node(gpa, parser, location, .{ .sequence_expression = expressions });
}

//
// Parses an assignment expression and returns its node, reporting a pending `{ a = 1 }`
// initializer.
//
pub fn parse_assignment_expression(
    gpa: Allocator,
    parser: *Parser,
    allow_in: bool,
) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    const saved_cover_initializer = parser.cover_initializer_location;
    parser.cover_initializer_location = null;
    const expression = try parse_assignment_expression_cover(gpa, parser, allow_in);
    try check_cover_initializer(parser);
    parser.cover_initializer_location = saved_cover_initializer;
    assert(expression < parser.tree.nodes.items.len);
    return expression;
}

//
// Parses an assignment expression and returns its node: a `yield` expression, an arrow function,
// a conditional expression, or a target, an assignment operator and an assignment expression.
// `=` turns an object or array literal target into a pattern; the other operators need a simple
// target. A `{ a = 1 }` initializer that no `=` consumed stays pending in
// parser.cover_initializer_location, for an enclosing literal or parameter list to consume.
//
pub fn parse_assignment_expression_cover(
    gpa: Allocator,
    parser: *Parser,
    allow_in: bool,
) ParseError!NodeIndex {
    if (parser_module.is_keyword(parser, .yield) and parser.context.is_generator) {
        return parse_yield_expression(gpa, parser, allow_in);
    }
    const location = parser.current.location;
    const saved_barred_at = parser.arrow_return_type_barred_at;
    defer parser.arrow_return_type_barred_at = saved_barred_at;
    parser.arrow_return_type_barred_at = null;
    if (parser.forbids_arrow_return_type) {
        parser.arrow_return_type_barred_at = parser.current.start;
        parser.forbids_arrow_return_type = false;
    }
    const saved_cover_initializer = parser.cover_initializer_location;
    parser.cover_initializer_location = null;
    var expression = try parse_conditional_expression(gpa, parser, .{
        .allow_in = allow_in,
        .can_be_arrow = true,
    });
    expression = try __parse_assignment_expression_operator(
        gpa,
        parser,
        expression,
        location,
        allow_in,
    );
    if (saved_cover_initializer != null) {
        parser.cover_initializer_location = saved_cover_initializer;
    }
    return expression;
}

//
// Parses the assignment operator and the value after `expression`, which starts at `location`,
// and returns the assignment, or returns `expression` when no assignment operator follows it.
//
pub fn __parse_assignment_expression_operator(
    gpa: Allocator,
    parser: *Parser,
    expression: NodeIndex,
    location: SourceLocation,
    allow_in: bool,
) ParseError!NodeIndex {
    if (assignment_operator_of(parser.current.kind)) |operator| {
        const is_logical = operator == .@"&&=" or operator == .@"||=" or operator == .@"??=";
        try parse_patterns.to_assignment_or_call_target(
            gpa,
            parser,
            expression,
            operator == .@"=",
            is_logical,
        );
        try parser_module.advance(gpa, parser);
        const value = try parse_assignment_expression(gpa, parser, allow_in);
        return parser_module.add_node(gpa, parser, location, .{
            .assignment_expression = .{
                .operator = operator,
                .left = expression,
                .right = value,
            },
        });
    }
    return expression;
}

//
// Reports the `{ a = 1 }` initializer or second `__proto__` pending in
// parser.cover_initializer_location, which is only valid in an object literal that turns into a
// pattern, for a caller whose expression no longer can.
//
pub fn check_cover_initializer(parser: *Parser) SyntaxError!void {
    if (parser.cover_initializer_location) |location| {
        assert(location.line >= 1);
        return parser_module.fail(
            parser,
            location,
            "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
        );
    }
}

//
// Returns the operator of an assignment written with a token of `kind`, or null for any other
// token.
//
pub fn assignment_operator_of(kind: Token.Kind) ?syntax_tree.AssignmentOperator {
    switch (kind) {
        .equal => return .@"=",
        .plus_equal => return .@"+=",
        .minus_equal => return .@"-=",
        .star_equal => return .@"*=",
        .slash_equal => return .@"/=",
        .percent_equal => return .@"%=",
        .star_star_equal => return .@"**=",
        .less_less_equal => return .@"<<=",
        .greater_greater_equal => return .@">>=",
        .greater_greater_greater_equal => return .@">>>=",
        .pipe_equal => return .@"|=",
        .caret_equal => return .@"^=",
        .ampersand_equal => return .@"&=",
        .pipe_pipe_equal => return .@"||=",
        .ampersand_ampersand_equal => return .@"&&=",
        .question_question_equal => return .@"??=",
        else => return null,
    }
}

//
// Parses a `yield` expression, from the `yield`, in a generator, and returns its YieldExpression
// node: `yield` alone, `yield value` or `yield* value`, where the value starts on the same line.
// It notes the first `yield` in parser.yield_or_await_location, which arrow parameters cannot
// hold, and refuses one in the generator's own parameters.
//
pub fn parse_yield_expression(
    gpa: Allocator,
    parser: *Parser,
    allow_in: bool,
) ParseError!NodeIndex {
    assert(parser_module.is_keyword(parser, .yield));
    assert(parser.context.is_generator);

    const location = parser.current.location;
    if (parser.context.in_parameters) {
        return parser_module.fail(
            parser,
            location,
            "A generator's parameters cannot hold a `yield` expression.",
        );
    }
    if (parser.yield_or_await_location == null) {
        parser.yield_or_await_location = location;
    }
    try parser_module.advance(gpa, parser);
    var argument: ?NodeIndex = null;
    var is_delegate = false;
    if (!parser.current.newline_before) {
        if (parser.current.kind == .star) {
            try parser_module.advance(gpa, parser);
            is_delegate = true;
            argument = try parse_assignment_expression(gpa, parser, allow_in);
        } else if (is_expression_start(parser.current.kind)) {
            argument = try parse_assignment_expression(gpa, parser, allow_in);
        }
    }
    return parser_module.add_node(gpa, parser, location, .{
        .yield_expression = .{
            .argument = argument,
            .is_delegate = is_delegate,
        },
    });
}

//
// Returns whether a token of `kind` can start an expression, so a `yield` before it takes it as
// its value. A `/` or `/=` there starts a regular expression.
//
pub fn is_expression_start(kind: Token.Kind) bool {
    switch (kind) {
        .identifier,
        .private_name,
        .string_literal,
        .numeric_literal,
        .bigint_literal,
        .regular_expression,
        .template_full,
        .template_head,
        .left_brace,
        .left_parenthesis,
        .left_bracket,
        .plus,
        .minus,
        .bang,
        .tilde,
        .plus_plus,
        .minus_minus,
        .slash,
        .slash_equal,
        => return true,
        else => return false,
    }
}

//
// What the operands of an expression allow, passed down from the assignment expression.
//
pub const OperandOptions = struct {
    //
    // Whether `in` is an operator here, which it is everywhere but the head of a `for` statement.
    //
    allow_in: bool,

    //
    // Whether the expression starts an assignment expression, where an arrow function can start.
    //
    can_be_arrow: bool,
};

//
// Parses a conditional expression, `test ? consequent : alternate`, or the binary expression it
// starts with, and returns its node. An arrow function returned from its start takes no `?`.
// The consequent cannot be an arrow function with a return type annotation, since its `:` would
// read as the conditional's, and the alternate can be one only where the conditional can. A
// `?` followed by `:`, `,` or `)` after the start of an element that may turn into an arrow
// function's parameter is the `?` of an optional parameter, noted in
// parser.parameter_type_location, and the test is returned.
//
pub fn parse_conditional_expression(
    gpa: Allocator,
    parser: *Parser,
    options: OperandOptions,
) ParseError!NodeIndex {
    var condition: Condition = .{
        .location = parser.current.location,
        .start = parser.current.start,
        .test_expression = undefined,
        .consequent = undefined,
    };
    condition.test_expression = try parse_binary_expression(gpa, parser, 0, options);
    if (!try __parse_conditional_expression_question(gpa, parser, &condition)) {
        return condition.test_expression;
    }

    //
    // The conditions of the chain, first to last. The alternate of each but the last is the next.
    //
    var chain: std.ArrayList(Condition) = .empty;
    defer chain.deinit(gpa);
    var alternate: NodeIndex = undefined;
    while (true) {
        parser.forbids_arrow_return_type = true;
        condition.consequent = try parse_assignment_expression(gpa, parser, true);
        _ = try parser_module.expect(gpa, parser, .colon, "Expected `:` here.");
        if (parser.arrow_return_type_barred_at == condition.start) {
            parser.forbids_arrow_return_type = true;
        }
        try chain.append(gpa, condition);
        if (parser_module.is_keyword(parser, .yield) and parser.context.is_generator) {
            alternate = try parse_assignment_expression(gpa, parser, options.allow_in);
            break;
        }

        //
        // The alternate is read as parse_assignment_expression reads it, up to its `?`.
        //
        parser.arrow_return_type_barred_at = null;
        if (parser.forbids_arrow_return_type) {
            parser.arrow_return_type_barred_at = parser.current.start;
            parser.forbids_arrow_return_type = false;
        }
        condition.location = parser.current.location;
        condition.start = parser.current.start;
        const saved_cover_initializer = parser.cover_initializer_location;
        parser.cover_initializer_location = null;
        condition.test_expression = try parse_binary_expression(gpa, parser, 0, .{
            .allow_in = options.allow_in,
            .can_be_arrow = true,
        });
        const goes_on = try __parse_conditional_expression_question(gpa, parser, &condition);
        if (!goes_on) {
            alternate = try __parse_assignment_expression_operator(
                gpa,
                parser,
                condition.test_expression,
                condition.location,
                options.allow_in,
            );
        }
        try check_cover_initializer(parser);
        parser.cover_initializer_location = saved_cover_initializer;
        if (!goes_on) {
            break;
        }
    }
    while (chain.pop()) |link| {
        assert(alternate > link.consequent);
        alternate = try parser_module.add_node(gpa, parser, link.location, .{
            .conditional_expression = .{
                .test_expression = link.test_expression,
                .consequent = link.consequent,
                .alternate = alternate,
            },
        });
    }
    return alternate;
}

//
// One condition of a chain that parse_conditional_expression reads: `test ? consequent :`.
//
pub const Condition = struct {
    //
    // The place of the first token of the test, where the conditional expression starts.
    //
    location: SourceLocation,

    //
    // Where the first token of the test starts in the source.
    //
    start: u32,

    //
    // The expression before the `?`.
    //
    test_expression: NodeIndex,

    //
    // The expression between the `?` and the `:`.
    //
    consequent: NodeIndex,
};

//
// Whether `condition`, whose test has been read, goes on with a `?`, which it moves past.
//
pub fn __parse_conditional_expression_question(
    gpa: Allocator,
    parser: *Parser,
    condition: *const Condition,
) ParseError!bool {
    if (is_bare_arrow(parser, condition.test_expression) or parser.current.kind != .question) {
        return false;
    }
    const question_location = parser.current.location;
    try parser_module.advance(gpa, parser);
    if (__parse_conditional_expression_is_optional_parameter(parser, condition.start)) {
        if (parser.parameter_type_location == null) {
            parser.parameter_type_location = question_location;
        }
        return false;
    }
    return true;
}

//
// Returns whether the `?` just read after an expression that starts at the byte offset `start`
// is the `?` of an optional parameter: the expression starts an element that may turn into an
// arrow function's parameter, and a `:`, `,` or `)` follows the `?`, where no consequent can
// start.
//
pub fn __parse_conditional_expression_is_optional_parameter(
    parser: *const Parser,
    start: u32,
) bool {
    const parameter_start = parser.cover_parameter_start orelse return false;
    if (parameter_start != start) {
        return false;
    }
    const kind = parser.current.kind;
    assert(parser.current.start > start);
    return kind == .colon or kind == .comma or kind == .right_parenthesis;
}

//
// Returns whether `node` is an arrow function not in parentheses, which only the start of an
// assignment expression returns and which no operator, member access or call can follow.
//
pub fn is_bare_arrow(parser: *const Parser, node: NodeIndex) bool {
    const expression = syntax_tree.node_at(parser.tree, node);
    return expression.data == .arrow_function_expression and !expression.is_parenthesized;
}

//
// A binary or logical operator, which decides which node it builds.
//
pub const BinaryOperation = union(enum) {
    //
    // An operator of a BinaryExpression.
    //
    binary: syntax_tree.BinaryOperator,

    //
    // `||`, `&&` or `??`, the operators of a LogicalExpression.
    //
    logical: syntax_tree.LogicalOperator,
};

//
// Returns the binary or logical operator the current token is, or null when it is none. `in` is
// one only with `allow_in`. `**` is left to parse_unary_expression, which gives it its operands.
//
pub fn binary_operation_of(parser: *const Parser, allow_in: bool) ?BinaryOperation {
    switch (parser.current.kind) {
        .question_question => return .{ .logical = .@"??" },
        .pipe_pipe => return .{ .logical = .@"||" },
        .ampersand_ampersand => return .{ .logical = .@"&&" },
        .pipe => return .{ .binary = .@"|" },
        .caret => return .{ .binary = .@"^" },
        .ampersand => return .{ .binary = .@"&" },
        .equal_equal => return .{ .binary = .@"==" },
        .bang_equal => return .{ .binary = .@"!=" },
        .equal_equal_equal => return .{ .binary = .@"===" },
        .bang_equal_equal => return .{ .binary = .@"!==" },
        .less => return .{ .binary = .@"<" },
        .greater => return .{ .binary = .@">" },
        .less_equal => return .{ .binary = .@"<=" },
        .greater_equal => return .{ .binary = .@">=" },
        .less_less => return .{ .binary = .@"<<" },
        .greater_greater => return .{ .binary = .@">>" },
        .greater_greater_greater => return .{ .binary = .@">>>" },
        .plus => return .{ .binary = .@"+" },
        .minus => return .{ .binary = .@"-" },
        .star => return .{ .binary = .@"*" },
        .slash => return .{ .binary = .@"/" },
        .percent => return .{ .binary = .@"%" },
        .identifier => {
            if (parser_module.is_keyword(parser, .instanceof)) {
                return .{ .binary = .instanceof };
            }
            if (allow_in and parser_module.is_keyword(parser, .in)) {
                return .{ .binary = .in };
            }
            return null;
        },
        else => return null,
    }
}

//
// Returns how tightly `operation` binds, from 1 for `??` and `||` to 11 for `**`, as the
// precedence table of docs/language.md orders them. parse_unary_expression parses `**` itself,
// so parse_binary_operators never meets it.
//
pub fn binary_precedence(operation: BinaryOperation) u8 {
    switch (operation) {
        .logical => |operator| {
            switch (operator) {
                .@"??", .@"||" => return 1,
                .@"&&" => return 2,
            }
        },
        .binary => |operator| {
            switch (operator) {
                .@"|" => return 3,
                .@"^" => return 4,
                .@"&" => return 5,
                .@"==", .@"!=", .@"===", .@"!==" => return 6,
                .@"<", .@">", .@"<=", .@">=", .instanceof, .in => return relational_precedence,
                .@"<<", .@">>", .@">>>" => return 8,
                .@"+", .@"-" => return 9,
                .@"*", .@"/", .@"%" => return 10,
                .@"**" => return 11,
            }
        },
    }
}

//
// Parses a unary expression and every binary operator after it that binds tighter than
// `minimum_precedence`, and returns the node, so a caller can parse the right operand of an
// operator with that operator's precedence.
//
pub fn parse_binary_expression(
    gpa: Allocator,
    parser: *Parser,
    minimum_precedence: u8,
    options: OperandOptions,
) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    const location = parser.current.location;
    const left = try parse_unary_expression(gpa, parser, .{
        .allow_in = options.allow_in,
        .can_be_arrow = options.can_be_arrow,
        .saw_unary = false,
        .is_update_operand = false,
    });
    if (is_bare_arrow(parser, left)) {
        return left;
    }
    return parse_binary_operators(
        gpa,
        parser,
        left,
        location,
        minimum_precedence,
        options.allow_in,
    );
}

//
// Parses the binary operators after `left`, which starts at `location`, while they bind tighter
// than `minimum_precedence`, grouping each left to right, and returns the node. `??` cannot mix
// with `||` or `&&` without parentheses, and a private name can only be the left operand of `in`.
//
pub fn parse_binary_operators(
    gpa: Allocator,
    parser: *Parser,
    left: NodeIndex,
    location: SourceLocation,
    minimum_precedence: u8,
    allow_in: bool,
) ParseError!NodeIndex {
    assert(left < parser.tree.nodes.items.len);

    var expression = left;
    while (true) {
        //
        // `as` and `satisfies` bind like the relational operators and are erased with their
        // type, so the expression before them is what is left.
        //
        if (__parse_binary_operators_is_type_operator(parser) and
            relational_precedence > minimum_precedence)
        {
            try __parse_binary_operators_type_operator(gpa, parser);
            continue;
        }
        const operation = binary_operation_of(parser, allow_in) orelse break;
        const precedence = binary_precedence(operation);
        if (precedence <= minimum_precedence) {
            break;
        }
        try parser_module.advance(gpa, parser);
        var right_precedence = precedence;
        if (operation == .logical and operation.logical == .@"??") {
            right_precedence = 2;
        }
        const right = try parse_binary_expression(gpa, parser, right_precedence, .{
            .allow_in = allow_in,
            .can_be_arrow = false,
        });
        const right_node = syntax_tree.node_at(parser.tree, right);
        if (right_node.data == .private_identifier) {
            return parser_module.fail(
                parser,
                right_node.location,
                "A private name can only stand before `in`.",
            );
        }
        switch (operation) {
            .binary => |operator| {
                expression = try parser_module.add_node(gpa, parser, location, .{
                    .binary_expression = .{
                        .operator = operator,
                        .left = expression,
                        .right = right,
                    },
                });
            },
            .logical => |operator| {
                expression = try parser_module.add_node(gpa, parser, location, .{
                    .logical_expression = .{
                        .operator = operator,
                        .left = expression,
                        .right = right,
                    },
                });
                try __parse_binary_operators_check_mixing(parser, operator, allow_in);
            },
        }
    }
    return expression;
}

//
// How tightly the relational operators bind, and with them TypeScript's `as` and `satisfies`.
//
pub const relational_precedence: u8 = 7;

//
// Returns whether the current token is TypeScript's `as` or `satisfies` after an expression, with
// no escape and no line terminator before it.
//
pub fn __parse_binary_operators_is_type_operator(parser: *const Parser) bool {
    const token = &parser.current;
    if (token.newline_before) {
        return false;
    }
    const is_as = parse_types.is_contextual_word(token, "as");
    assert(!is_as or token.kind == .identifier);
    return is_as or parse_types.is_contextual_word(token, "satisfies");
}

//
// Parses TypeScript's `as` or `satisfies` and the type after it, or the `const` of `as const`,
// and erases them.
//
pub fn __parse_binary_operators_type_operator(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(__parse_binary_operators_is_type_operator(parser));

    const is_as = parse_types.is_contextual_word(&parser.current, "as");
    const start = parser.current.start;
    try parser_module.advance(gpa, parser);
    if (!is_as or !try parser_module.eat_keyword(gpa, parser, .@"const")) {
        try parse_types.parse_type(gpa, parser);
    }
    try parser_module.note_erased(gpa, parser, start);
}

//
// Reports `??` next to `||` or `&&` with no parentheses between them, after the logical
// expression of `operator` that parse_binary_operators just built.
//
pub fn __parse_binary_operators_check_mixing(
    parser: *Parser,
    operator: syntax_tree.LogicalOperator,
    allow_in: bool,
) SyntaxError!void {
    const next = binary_operation_of(parser, allow_in) orelse return;
    //
    // The right operand of `operator` took every binary operator that binds tighter, so only
    // a logical operator can follow it.
    //
    assert(next == .logical);
    const is_coalesce = operator == .@"??";
    const is_next_coalesce = next.logical == .@"??";
    if (is_coalesce != is_next_coalesce) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "`??` cannot mix with `||` or `&&` without parentheses.",
        );
    }
}

//
// What parse_unary_expression is parsing, passed down from its caller.
//
pub const UnaryOptions = struct {
    //
    // Whether `in` is an operator here.
    //
    allow_in: bool,

    //
    // Whether the expression starts an assignment expression, where an arrow function can start.
    //
    can_be_arrow: bool,

    //
    // Whether the expression is the operand of a unary operator, so it cannot be the left
    // operand of `**`.
    //
    saw_unary: bool,

    //
    // Whether the expression is the operand of a prefix `++` or `--`, which takes no `**` after
    // it, so `++a ** 2` is `(++a) ** 2`.
    //
    is_update_operand: bool,
};

//
// Parses a unary expression and returns its node: a unary operator, `await` or prefix `++` or
// `--` and its operand, or a left-hand-side expression with an optional postfix `++` or `--` on
// the same line, or a private name before `in`. A `**` after it takes it as the left operand,
// unless it is a unary expression, and groups right to left. An `await` the statement parser has
// already read, at parser.pending_await_location, takes the unary expression as its operand.
//
pub fn parse_unary_expression(
    gpa: Allocator,
    parser: *Parser,
    options: UnaryOptions,
) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    const location = parser.current.location;
    var saw_unary = options.saw_unary;
    const operand_options: UnaryOptions = .{
        .allow_in = options.allow_in,
        .can_be_arrow = false,
        .saw_unary = true,
        .is_update_operand = false,
    };
    var expression: NodeIndex = undefined;
    if (parser.pending_await_location) |await_location| {
        parser.pending_await_location = null;
        const argument = try parse_unary_expression(gpa, parser, operand_options);
        expression = try parser_module.add_node(gpa, parser, await_location, .{
            .await_expression = argument,
        });
        saw_unary = true;
    } else if (parser_module.is_keyword(parser, .@"await") and parser.context.is_async) {
        expression = try parse_await_expression(gpa, parser, operand_options);
        saw_unary = true;
    } else if (unary_operator_of(parser)) |operator| {
        try parser_module.advance(gpa, parser);
        const argument = try parse_unary_expression(gpa, parser, operand_options);
        if (operator == .delete) {
            try check_delete_operand(parser, argument, location);
        }
        expression = try parser_module.add_node(gpa, parser, location, .{
            .unary_expression = .{
                .operator = operator,
                .argument = argument,
            },
        });
        saw_unary = true;
    } else if (update_operator_of(parser.current.kind)) |operator| {
        try parser_module.advance(gpa, parser);
        var update_operand_options = operand_options;
        update_operand_options.is_update_operand = true;
        const argument = try parse_unary_expression(gpa, parser, update_operand_options);
        try parse_patterns.check_update_target(parser, argument);
        expression = try parser_module.add_node(gpa, parser, location, .{
            .update_expression = .{
                .operator = operator,
                .argument = argument,
                .is_prefix = true,
            },
        });
    } else if (parse_jsx.is_jsx_start(parser) and
        !(options.can_be_arrow and try parse_jsx.is_arrow_type_parameters(parser)))
    {
        expression = try parse_jsx.parse_jsx_element(gpa, parser);
    } else if (parser.current.kind == .less) {
        return __parse_unary_expression_type_assertion(gpa, parser, options);
    } else if (parser.current.kind == .private_name and !saw_unary) {
        return parse_private_name_before_in(gpa, parser, options.allow_in);
    } else {
        expression = try parse_member_call.parse_left_hand_side_or_arrow(
            gpa,
            parser,
            options.can_be_arrow,
        );
        if (is_bare_arrow(parser, expression)) {
            if (!options.allow_in) {
                try check_arrow_body_without_in(parser, expression);
            }
            return expression;
        }
        expression = try __parse_unary_expression_postfix(gpa, parser, expression, location);
    }
    if (options.is_update_operand or parser.current.kind != .star_star) {
        return expression;
    }
    if (saw_unary) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A unary expression before `**` needs parentheses.",
        );
    }
    try parser_module.advance(gpa, parser);
    var right_options = operand_options;
    right_options.saw_unary = false;
    const right = try parse_unary_expression(gpa, parser, right_options);
    return parser_module.add_node(gpa, parser, location, .{
        .binary_expression = .{
            .operator = .@"**",
            .left = expression,
            .right = right,
        },
    });
}

//
// Parses TypeScript's type assertion, `<T>value`, from the `<`, for parse_unary_expression, and
// erases the type, so its node is the operand's: a unary expression, which a `**` cannot follow.
// The type parameters of a generic arrow function, `<T>(a: T) => a`, read the same up to the
// `>`, so where `options` allow an arrow function the operand can be one, and type parameters
// that can be nothing else must be followed by one.
//
pub fn __parse_unary_expression_type_assertion(
    gpa: Allocator,
    parser: *Parser,
    options: UnaryOptions,
) ParseError!NodeIndex {
    assert(parser.current.kind == .less);

    const is_type_parameters =
        try parse_type_declarations.parse_type_assertion_or_type_parameters(gpa, parser);
    const operand_location = parser.current.location;
    const expression = try parse_unary_expression(gpa, parser, .{
        .allow_in = options.allow_in,
        .can_be_arrow = options.can_be_arrow,
        .saw_unary = true,
        .is_update_operand = false,
    });
    if (is_bare_arrow(parser, expression)) {
        return expression;
    }
    if (is_type_parameters) {
        return parser_module.fail(
            parser,
            operand_location,
            "Expected an arrow function after type parameters.",
        );
    }
    assert(expression < parser.tree.nodes.items.len);
    return expression;
}

//
// Refuses an `in` operator that the expression body of the arrow function `node` holds outside
// parentheses and outside any part of the body that allows `in` again, such as the middle of a
// conditional, when the arrow stands where `in` is no operator, as in the head of a `for`. The
// body is parsed with `in` allowed, and there such an `in` would end the arrow function, which
// leaves an `in` that no grammar allows after it.
//
pub fn check_arrow_body_without_in(parser: *Parser, node: NodeIndex) SyntaxError!void {
    assert(node < parser.tree.nodes.items.len);

    var current: ?NodeIndex = node;
    while (current) |index| {
        current = null;
        const expression = syntax_tree.node_at(parser.tree, index);
        if (expression.is_parenthesized) {
            return;
        }
        switch (expression.data) {
            .arrow_function_expression => |arrow| {
                if (arrow.is_expression) {
                    current = arrow.body;
                }
            },
            .binary_expression => |binary| {
                if (binary.operator == .in) {
                    return parser_module.fail(
                        parser,
                        expression.location,
                        "An arrow function here cannot hold `in` outside parentheses.",
                    );
                }
                try check_arrow_body_without_in(parser, binary.left);
                current = binary.right;
            },
            .logical_expression => |logical| {
                try check_arrow_body_without_in(parser, logical.left);
                current = logical.right;
            },
            .conditional_expression => |conditional| {
                try check_arrow_body_without_in(parser, conditional.test_expression);
                current = conditional.alternate;
            },
            .assignment_expression => |assignment| {
                current = assignment.right;
            },
            else => {},
        }
    }
}

//
// Parses a postfix `++` or `--` after `argument`, which starts at `location`, when one follows on
// the same line, and returns the UpdateExpression node, or `argument` when none follows.
//
pub fn __parse_unary_expression_postfix(
    gpa: Allocator,
    parser: *Parser,
    argument: NodeIndex,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(argument < parser.tree.nodes.items.len);

    if (parser.current.newline_before) {
        return argument;
    }
    const operator = update_operator_of(parser.current.kind) orelse return argument;
    try parse_patterns.check_update_target(parser, argument);
    try parser_module.advance(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{
        .update_expression = .{
            .operator = operator,
            .argument = argument,
            .is_prefix = false,
        },
    });
}

//
// Parses an `await` expression, from the `await`, where Context.is_async allows one, and returns
// its AwaitExpression node. Its operand is parsed with `operand_options`. It notes the first
// `await` in parser.yield_or_await_location, which arrow parameters cannot hold, and refuses one
// in the async function's own parameters.
//
pub fn parse_await_expression(
    gpa: Allocator,
    parser: *Parser,
    operand_options: UnaryOptions,
) ParseError!NodeIndex {
    assert(parser_module.is_keyword(parser, .@"await"));
    assert(operand_options.saw_unary);

    const location = parser.current.location;
    if (parser.context.in_parameters) {
        return parser_module.fail(
            parser,
            location,
            "An async function's parameters cannot hold an `await` expression.",
        );
    }
    if (parser.yield_or_await_location == null) {
        parser.yield_or_await_location = location;
    }
    try parser_module.advance(gpa, parser);
    const argument = try parse_unary_expression(gpa, parser, operand_options);
    return parser_module.add_node(gpa, parser, location, .{ .await_expression = argument });
}

//
// Returns the unary operator the current token is, or null: `+`, `-`, `!`, `~`, or the keywords
// `typeof`, `void` and `delete` written with no escape.
//
pub fn unary_operator_of(parser: *const Parser) ?syntax_tree.UnaryOperator {
    switch (parser.current.kind) {
        .plus => return .@"+",
        .minus => return .@"-",
        .bang => return .@"!",
        .tilde => return .@"~",
        .identifier => {
            if (parser_module.is_keyword(parser, .typeof)) {
                return .typeof;
            }
            if (parser_module.is_keyword(parser, .void)) {
                return .void;
            }
            if (parser_module.is_keyword(parser, .delete)) {
                return .delete;
            }
            return null;
        },
        else => return null,
    }
}

//
// Returns the update operator a token of `kind` is, or null.
//
pub fn update_operator_of(kind: Token.Kind) ?syntax_tree.UpdateOperator {
    switch (kind) {
        .plus_plus => return .@"++",
        .minus_minus => return .@"--",
        else => return null,
    }
}

//
// Reports a `delete` at `location` whose operand, `argument`, is a name, which strict mode code
// cannot delete though non-strict code can, or a private member such as `this.#x`, which no code can, in parentheses or an
// optional chain or not.
//
pub fn check_delete_operand(
    parser: *Parser,
    argument: NodeIndex,
    location: SourceLocation,
) SyntaxError!void {
    assert(location.line >= 1);

    var node = syntax_tree.node_at(parser.tree, argument);
    if (node.data == .identifier and parser.context.is_strict) {
        return parser_module.fail(parser, location, "A module cannot delete a name.");
    }
    if (node.data == .chain_expression) {
        node = syntax_tree.node_at(parser.tree, node.data.chain_expression);
    }
    if (node.data != .member_expression) {
        return;
    }
    const property = syntax_tree.node_at(parser.tree, node.data.member_expression.property);
    if (property.data == .private_identifier) {
        return parser_module.fail(parser, location, "A private member cannot be deleted.");
    }
}

//
// Parses a private name that stands before `in`, `#name in object`, and returns its
// PrivateIdentifier node. A private name can stand nowhere else in an expression, and not where
// `in` is no operator.
//
pub fn parse_private_name_before_in(
    gpa: Allocator,
    parser: *Parser,
    allow_in: bool,
) ParseError!NodeIndex {
    assert(parser.current.kind == .private_name);

    const location = parser.current.location;
    const after = try parser_module.peek(gpa, parser);
    const is_before_in = after.kind == .identifier and after.keyword == .in and !after.is_escaped;
    if (!allow_in or !is_before_in) {
        return parser_module.fail(
            parser,
            location,
            "A private name can only stand before `in`.",
        );
    }
    const name = try parser_module.add_token_text(gpa, parser);
    try parser_module.advance(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{ .private_identifier = name });
}

test {
    _ = @import("ts-parse-operators.test.zig");
}
