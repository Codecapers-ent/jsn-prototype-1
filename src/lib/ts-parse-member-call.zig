//
// Parses left-hand-side expressions: member access with `.name`, `.#name` and `[expression]`,
// calls, optional chains, tagged templates, `new` with and without arguments, `new.target`,
// `super.name`, `super[expression]` and `super(...)`, `import(...)` and `import.meta`, and the
// async arrow functions that start as a call of `async`. It also parses argument lists and template
// literals. It is part of the TypeScript parser that ts-parser.zig describes.
//
// An optional chain is wrapped in one ChainExpression node around the whole chain, as ESTree
// and acorn have it: `a?.b.c()` is a ChainExpression around the call.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const stack_guard = @import("stack-guard.zig");
const parser_module = @import("ts-parser.zig");
const parse_functions = @import("ts-parse-functions.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_primary = @import("ts-parse-primary.zig");
const parse_type_arguments = @import("ts-parse-type-arguments.zig");
const parse_types = @import("ts-parse-types.zig");
const syntax_tree = @import("syntax-tree.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const SourceLocation = diagnostic_module.SourceLocation;
const Token = @import("tokenizer.zig").Token;

//
// Parses a left-hand-side expression where no arrow function can start, as after `extends`, and
// returns its node. It reports a pending `{ a = 1 }` initializer in it, since nothing can turn
// the expression into a pattern afterwards.
//
pub fn parse_left_hand_side_expression(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    const saved_cover_initializer = parser.cover_initializer_location;
    parser.cover_initializer_location = null;
    const expression = try parse_left_hand_side_or_arrow(gpa, parser, false);
    try parse_operators.check_cover_initializer(parser);
    parser.cover_initializer_location = saved_cover_initializer;
    assert(expression < parser.tree.nodes.items.len);
    return expression;
}

//
// Parses a left-hand-side expression, or with `can_be_arrow`, set where an assignment expression
// starts, an arrow function, which it returns whole with no member access or call after it. A
// `{ a = 1 }` initializer in an object literal with nothing after it stays pending in
// parser.cover_initializer_location, as the literal can still turn into a pattern. A call
// `async\n(...)` followed on its line by `=>` is refused at the `async`, as node does, since no
// line break may come between `async` and an arrow function's parameters.
//
pub fn parse_left_hand_side_or_arrow(
    gpa: Allocator,
    parser: *Parser,
    can_be_arrow: bool,
) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    const location = parser.current.location;
    const saved_cover_initializer = parser.cover_initializer_location;
    parser.cover_initializer_location = null;
    const is_async_name = parser_module.is_keyword(parser, .@"async");
    var base: NodeIndex = undefined;
    if (parser_module.is_keyword(parser, .new)) {
        base = try parse_new_expression(gpa, parser);
    } else if (parser_module.is_keyword(parser, .super)) {
        base = try parse_super(gpa, parser);
    } else if (parser_module.is_keyword(parser, .import)) {
        base = try parse_import_expression(gpa, parser);
    } else {
        base = try parse_primary.parse_primary_or_arrow(gpa, parser, can_be_arrow);
    }
    const node = syntax_tree.node_at(parser.tree, base);
    var expression = base;
    if (node.data != .arrow_function_expression or node.is_parenthesized) {
        const maybe_async_arrow = can_be_arrow and is_async_name and node.data == .identifier and
            (parser.current.kind == .left_parenthesis or parser.current.kind == .less) and
            !parser.current.newline_before;
        expression = try parse_subscripts(gpa, parser, base, location, .{
            .maybe_async_arrow = maybe_async_arrow,
            .is_new_callee = false,
        });
        if (can_be_arrow and is_async_name and parser.current.kind == .arrow) {
            const data = syntax_tree.node_at(parser.tree, expression).data;
            if (data == .call_expression and data.call_expression.callee == base) {
                if (!parser.current.newline_before) {
                    return parser_module.fail(
                        parser,
                        location,
                        "No line break can come between `async` and an arrow function's " ++
                            "parameters.",
                    );
                }
            }
        }
    }
    if (saved_cover_initializer != null) {
        parser.cover_initializer_location = saved_cover_initializer;
    }
    return expression;
}

//
// What parse_subscripts may read after its base.
//
pub const SubscriptOptions = struct {
    //
    // Whether the base is the name `async` at the start of an assignment expression, followed on
    // the same line by `(` or by the `<` of type parameters, so the call may turn into the
    // parameters of an async arrow function.
    //
    maybe_async_arrow: bool,

    //
    // Whether the base is the callee of `new`, which takes member access and tagged templates but
    // no call, since the first arguments are `new`'s own, and no optional chain.
    //
    is_new_callee: bool,
};

//
// Parses the member accesses, calls, optional chains and tagged templates after `base`, which
// starts at `location`, and returns the whole expression's node, wrapped in a ChainExpression
// when it holds an optional chain. A pending `{ a = 1 }` initializer of the base is an error once
// anything follows it, since a pattern cannot have a member access or call after it.
//
pub fn parse_subscripts(
    gpa: Allocator,
    parser: *Parser,
    base: NodeIndex,
    location: SourceLocation,
    options: SubscriptOptions,
) ParseError!NodeIndex {
    assert(base < parser.tree.nodes.items.len);
    assert(!options.maybe_async_arrow or !options.is_new_callee);

    var expression = base;
    var is_chain = false;
    var maybe_async_arrow = options.maybe_async_arrow;
    while (true) {
        const kind = parser.current.kind;
        if (kind == .bang and !parser.current.newline_before) {
            //
            // TypeScript's non-null assertion, `value!`, which is erased.
            //
            try parse_operators.check_cover_initializer(parser);
            try parser_module.advance(gpa, parser);
            maybe_async_arrow = false;
            continue;
        }
        if (kind == .less and try parse_type_arguments.is_type_arguments_ahead(gpa, parser)) {
            //
            // TypeScript's type arguments of a call, a `new` expression or an instantiation
            // expression, `make<string>("a")`, which are erased. `async<T>(a: T) => a` stays a
            // possible async arrow function with type parameters.
            //
            try parse_operators.check_cover_initializer(parser);
            try parse_types.parse_type_arguments(gpa, parser);
            continue;
        }
        if (!__parse_subscripts_is_subscript(kind, options.is_new_callee)) {
            break;
        }
        try parse_operators.check_cover_initializer(parser);
        switch (kind) {
            .question_period => {
                if (options.is_new_callee) {
                    return parser_module.fail(
                        parser,
                        parser.current.location,
                        "An optional chain cannot be the callee of `new`.",
                    );
                }
                is_chain = true;
                expression = try __parse_subscripts_optional(gpa, parser, expression, location);
            },
            .period => {
                try parser_module.advance(gpa, parser);
                expression = try __parse_subscripts_property(
                    gpa,
                    parser,
                    expression,
                    location,
                    false,
                );
            },
            .left_bracket => {
                try parser_module.advance(gpa, parser);
                expression = try __parse_subscripts_computed(
                    gpa,
                    parser,
                    expression,
                    location,
                    false,
                );
            },
            .left_parenthesis => {
                if (maybe_async_arrow) {
                    expression = try __parse_subscripts_async_call(
                        gpa,
                        parser,
                        expression,
                        location,
                    );
                    if (syntax_tree.node_at(parser.tree, expression).data ==
                        .arrow_function_expression)
                    {
                        return expression;
                    }
                } else {
                    expression = try __parse_subscripts_call(
                        gpa,
                        parser,
                        expression,
                        location,
                        false,
                    );
                }
            },
            else => {
                if (is_chain) {
                    return parser_module.fail(
                        parser,
                        parser.current.location,
                        "A template cannot follow an optional chain.",
                    );
                }
                const quasi = try parse_template_literal(gpa, parser, true);
                expression = try parser_module.add_node(gpa, parser, location, .{
                    .tagged_template_expression = .{
                        .tag = expression,
                        .quasi = quasi,
                    },
                });
            },
        }
        maybe_async_arrow = false;
    }
    if (is_chain) {
        expression = try parser_module.add_node(gpa, parser, location, .{
            .chain_expression = expression,
        });
    }
    return expression;
}

//
// Returns whether a token of `kind` continues a left-hand-side expression, for parse_subscripts:
// a member access, an optional chain, a template, or a call unless `is_new_callee`.
//
pub fn __parse_subscripts_is_subscript(kind: Token.Kind, is_new_callee: bool) bool {
    switch (kind) {
        .question_period, .period, .left_bracket, .template_full, .template_head => return true,
        .left_parenthesis => return !is_new_callee,
        else => return false,
    }
}

//
// Parses one optional link, `?.name`, `?.#name`, `?.[expression]` or `?.(arguments)`, after
// `object`, from the `?.`, and returns the MemberExpression or CallExpression node marked
// optional. TypeScript's type arguments of an optional call, `?.<T>(arguments)`, are erased.
//
pub fn __parse_subscripts_optional(
    gpa: Allocator,
    parser: *Parser,
    object: NodeIndex,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.current.kind == .question_period);

    try parser_module.advance(gpa, parser);
    if (parser.current.kind == .less) {
        try parse_types.parse_type_arguments(gpa, parser);
        if (parser.current.kind != .left_parenthesis) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Expected `(` after the type arguments of an optional call.",
            );
        }
    }
    switch (parser.current.kind) {
        .left_parenthesis => return __parse_subscripts_call(gpa, parser, object, location, true),
        .left_bracket => {
            try parser_module.advance(gpa, parser);
            return __parse_subscripts_computed(gpa, parser, object, location, true);
        },
        .template_full, .template_head => {
            return parser_module.fail(
                parser,
                parser.current.location,
                "A template cannot follow an optional chain.",
            );
        },
        else => return __parse_subscripts_property(gpa, parser, object, location, true),
    }
}

//
// Parses the name after `.` or `?.`, an identifier name or a private name, and returns the
// MemberExpression of it on `object`. `super` has no private names.
//
pub fn __parse_subscripts_property(
    gpa: Allocator,
    parser: *Parser,
    object: NodeIndex,
    location: SourceLocation,
    is_optional: bool,
) ParseError!NodeIndex {
    assert(object < parser.tree.nodes.items.len);

    var property: NodeIndex = undefined;
    if (parser.current.kind == .private_name) {
        if (syntax_tree.node_at(parser.tree, object).data == .super) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "`super` has no private names.",
            );
        }
        const name_location = parser.current.location;
        const name = try parser_module.add_token_text(gpa, parser);
        try parser_module.advance(gpa, parser);
        property = try parser_module.add_node(gpa, parser, name_location, .{
            .private_identifier = name,
        });
    } else {
        property = try parser_module.parse_identifier_name(gpa, parser);
    }
    assert(property > object);
    return parser_module.add_node(gpa, parser, location, .{
        .member_expression = .{
            .object = object,
            .property = property,
            .is_computed = false,
            .is_optional = is_optional,
        },
    });
}

//
// Parses the expression and `]` after `[` or `?.[` and returns the computed MemberExpression of
// it on `object`.
//
pub fn __parse_subscripts_computed(
    gpa: Allocator,
    parser: *Parser,
    object: NodeIndex,
    location: SourceLocation,
    is_optional: bool,
) ParseError!NodeIndex {
    assert(object < parser.tree.nodes.items.len);

    const property = try parse_operators.parse_expression(gpa, parser, true);
    _ = try parser_module.expect(gpa, parser, .right_bracket, "Expected `]` here.");
    assert(property > object);
    return parser_module.add_node(gpa, parser, location, .{
        .member_expression = .{
            .object = object,
            .property = property,
            .is_computed = true,
            .is_optional = is_optional,
        },
    });
}

//
// The message of the error a direct eval call reports, at compile time here and at run time from
// the global eval function.
//
pub const eval_not_supported_message = "eval is not supported: jsn compiles programs ahead of time";

//
// Parses the arguments from the `(` and returns the CallExpression of `callee` with them. A
// direct eval, a call that is not optional of the name `eval`, is an error: jsn compiles ahead
// of time, so it has no compiler at run time for source text in the caller's scope.
//
pub fn __parse_subscripts_call(
    gpa: Allocator,
    parser: *Parser,
    callee: NodeIndex,
    location: SourceLocation,
    is_optional: bool,
) ParseError!NodeIndex {
    assert(parser.current.kind == .left_parenthesis);

    if (!is_optional and __is_eval_name(parser, callee)) {
        return parser_module.fail(parser, location, eval_not_supported_message);
    }
    const arguments = try parse_arguments(gpa, parser, false);
    assert(callee < parser.tree.nodes.items.len);
    return parser_module.add_node(gpa, parser, location, .{
        .call_expression = .{
            .callee = callee,
            .arguments = arguments,
            .is_optional = is_optional,
        },
    });
}

//
// Whether `node` is the name `eval`, the callee of a direct eval.
//
pub fn __is_eval_name(parser: *const Parser, node: NodeIndex) bool {
    assert(node < parser.tree.nodes.items.len);

    return switch (syntax_tree.node_at(parser.tree, node).data) {
        .identifier => |name| std.mem.eql(u8, syntax_tree.string_bytes(parser.tree, name), "eval"),
        else => false,
    };
}

//
// Parses `async(...)` from the `(`, where `callee` is the name `async` at `location`: an async
// arrow function's parameters when `=>` follows on the same line, which may hold no `await` or
// `yield` expression, or else a call of `async`. Returns the ArrowFunctionExpression or the
// CallExpression node.
//
pub fn __parse_subscripts_async_call(
    gpa: Allocator,
    parser: *Parser,
    callee: NodeIndex,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.current.kind == .left_parenthesis);
    assert(syntax_tree.node_at(parser.tree, callee).data == .identifier);

    const saved_yield_or_await = parser.yield_or_await_location;
    const saved_await_name = parser.await_name_location;
    parser.await_name_location = null;
    const saved_parameter_type = parser.parameter_type_location;
    defer parser.parameter_type_location = saved_parameter_type;
    parser.yield_or_await_location = null;
    parser.parameter_type_location = null;
    const arguments = try parse_arguments(gpa, parser, true);
    const start = parser_module.source_offset(parser, location);
    const may_have_return_type = parser.arrow_return_type_barred_at != start;
    const is_arrow_only = parser.parameter_type_location != null;
    if (parser.current.kind == .colon and (may_have_return_type or is_arrow_only)) {
        try parse_primary.parse_arrow_return_type(gpa, parser);
    }
    if (parser.current.kind == .arrow and !parser.current.newline_before) {
        if (parser.yield_or_await_location) |where| {
            return parser_module.fail(
                parser,
                where,
                "The parameters of an arrow function cannot hold `await` or `yield`.",
            );
        }
        if (parser.await_name_location) |where| {
            return parser_module.fail(parser, where, "An async arrow function's parameters cannot use `await` as a name.");
        }
        parser.yield_or_await_location = saved_yield_or_await;
        parser.await_name_location = saved_await_name;
        return parse_functions.parse_arrow_function(gpa, parser, arguments, true, location);
    }
    if (parser.parameter_type_location) |where| {
        return parser_module.fail(
            parser,
            where,
            "A `?` or type annotation in an async call needs `=>` after its arguments.",
        );
    }
    try parse_operators.check_cover_initializer(parser);
    if (saved_yield_or_await != null) {
        parser.yield_or_await_location = saved_yield_or_await;
    }
    if (saved_await_name != null) {
        parser.await_name_location = saved_await_name;
    }
    return parser_module.add_node(gpa, parser, location, .{
        .call_expression = .{
            .callee = callee,
            .arguments = arguments,
            .is_optional = false,
        },
    });
}

//
// Parses `new` and what follows it, from the `new`: `new.target`, which can stand only where
// Context.allow_new_target is set, or a member expression and its optional arguments. Returns the
// MetaProperty or NewExpression node. Each `new` takes the arguments right after its member
// expression, so `new new a()()` is `new (new a())()`.
//
pub fn parse_new_expression(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    assert(parser_module.is_keyword(parser, .new));

    const location = parser.current.location;
    try parser_module.advance(gpa, parser);
    if (parser.current.kind == .period) {
        try parser_module.advance(gpa, parser);
        if (!parser_module.is_keyword(parser, .target)) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Expected `target` after `new.`.",
            );
        }
        if (!parser.context.allow_new_target) {
            return parser_module.fail(
                parser,
                location,
                "`new.target` is only valid in a function or a class.",
            );
        }
        return __parse_meta_property(gpa, parser, "new", location);
    }
    const callee_location = parser.current.location;
    const saved_cover_initializer = parser.cover_initializer_location;
    parser.cover_initializer_location = null;
    var callee: NodeIndex = undefined;
    if (parser_module.is_keyword(parser, .new)) {
        callee = try parse_new_expression(gpa, parser);
    } else if (parser_module.is_keyword(parser, .super)) {
        callee = try parse_super(gpa, parser);
    } else if (parser_module.is_keyword(parser, .import)) {
        const after = try parser_module.peek(gpa, parser);
        if (after.kind == .left_parenthesis) {
            return parser_module.fail(parser, callee_location, "`import()` cannot follow `new`.");
        }
        callee = try parse_import_expression(gpa, parser);
        if (syntax_tree.node_at(parser.tree, callee).data == .import_expression) {
            return parser_module.fail(
                parser,
                callee_location,
                "`import.source()` cannot follow `new`.",
            );
        }
    } else {
        callee = try parse_primary.parse_primary_expression(gpa, parser);
    }
    callee = try parse_subscripts(gpa, parser, callee, callee_location, .{
        .maybe_async_arrow = false,
        .is_new_callee = true,
    });
    try parse_operators.check_cover_initializer(parser);
    if (syntax_tree.node_at(parser.tree, callee).data == .super) {
        return parser_module.fail(parser, callee_location, "`super(...)` cannot follow `new`.");
    }
    var arguments = syntax_tree.empty_node_list;
    if (parser.current.kind == .left_parenthesis) {
        arguments = try parse_arguments(gpa, parser, false);
    }
    parser.cover_initializer_location = saved_cover_initializer;
    return parser_module.add_node(gpa, parser, location, .{
        .new_expression = .{
            .callee = callee,
            .arguments = arguments,
        },
    });
}

//
// Parses the property name of `new.target` or `import.meta`, the current token, and returns the
// MetaProperty node at `location` whose meta is an Identifier of `meta_name`.
//
pub fn __parse_meta_property(
    gpa: Allocator,
    parser: *Parser,
    meta_name: []const u8,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.current.kind == .identifier);
    assert(meta_name.len > 0);

    const name = try syntax_tree.add_string(gpa, parser.tree, meta_name);
    const meta = try parser_module.add_node(gpa, parser, location, .{ .identifier = name });
    const property = try parser_module.parse_identifier_name(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{
        .meta_property = .{
            .meta = meta,
            .property = property,
        },
    });
}

//
// Parses `super` and checks the token after it: `.` or `[` for a super property, which needs
// Context.allow_super_property, or `(` for a super call, which needs Context.allow_super_call.
// Returns the Super node, which the caller's member access or call takes as its object or callee.
//
pub fn parse_super(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser_module.is_keyword(parser, .super));

    const location = parser.current.location;
    try parser_module.advance(gpa, parser);
    switch (parser.current.kind) {
        .left_parenthesis => {
            if (!parser.context.allow_super_call) {
                return parser_module.fail(
                    parser,
                    location,
                    "`super(...)` is only valid in the constructor of a class with `extends`.",
                );
            }
        },
        .period, .left_bracket => {
            if (!parser.context.allow_super_property) {
                return parser_module.fail(
                    parser,
                    location,
                    "`super` is only valid in a method or a class.",
                );
            }
        },
        else => {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Expected `.`, `[` or `(` after `super`.",
            );
        },
    }
    return parser_module.add_node(gpa, parser, location, .super);
}

//
// Parses `import.meta`, or `import(source)` and `import(source, options)` with an optional
// trailing comma, from the `import`, and returns the MetaProperty or ImportExpression node.
//
pub fn parse_import_expression(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser_module.is_keyword(parser, .import));

    const location = parser.current.location;
    try parser_module.advance(gpa, parser);
    if (parser.current.kind == .period) {
        try parser_module.advance(gpa, parser);
        if (parser.allows_internal_syntax and parser.current.kind == .identifier and
            std.mem.eql(u8, parser.current.text, "require"))
        {
            return __parse_require_index(gpa, parser, location);
        }
        if (parser_module.is_keyword(parser, .source)) {
            return __parse_import_source_call(gpa, parser, location);
        }
        if (!parser_module.is_keyword(parser, .meta)) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Expected `meta` or `source` after `import.`.",
            );
        }
        return __parse_meta_property(gpa, parser, "import", location);
    }
    _ = try parser_module.expect(
        gpa,
        parser,
        .left_parenthesis,
        "Expected `(` or `.` after `import`.",
    );
    const source = try parse_operators.parse_assignment_expression(gpa, parser, true);
    var options: ?NodeIndex = null;
    if (try parser_module.eat(gpa, parser, .comma)) {
        if (parser.current.kind != .right_parenthesis) {
            options = try parse_operators.parse_assignment_expression(gpa, parser, true);
            _ = try parser_module.eat(gpa, parser, .comma);
        }
    }
    _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
    return parser_module.add_node(gpa, parser, location, .{
        .import_expression = .{
            .source = source,
            .options = options,
        },
    });
}

//
// Parses a source phase import call, `import.source(source)`, from the `source`, with `location`
// the location of the `import`, and returns its ImportExpression node. Its grammar is `import .
// source ( AssignmentExpression )`: one argument, with no options and no trailing comma.
//
pub fn __parse_import_source_call(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser_module.is_keyword(parser, .source));

    try parser_module.advance(gpa, parser);
    _ = try parser_module.expect(
        gpa,
        parser,
        .left_parenthesis,
        "Expected `(` after `import.source`.",
    );
    const source = try parse_operators.parse_assignment_expression(gpa, parser, true);
    _ = try parser_module.expect(
        gpa,
        parser,
        .right_parenthesis,
        "Expected `)` here: `import.source(...)` takes one argument.",
    );
    return parser_module.add_node(gpa, parser, location, .{
        .import_expression = .{
            .source = source,
            .options = null,
            .is_source_phase = true,
        },
    });
}

//
// Parses `import.require("...")` from past the `.`, with `location` the location of the
// `import`: the name `require`, then one string literal in parentheses. Only the source the
// compiler writes around a CommonJS module may use it, so a parser with allows_internal_syntax
// is the only one that calls this.
//
pub fn __parse_require_index(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.allows_internal_syntax);
    assert(parser.current.kind == .identifier);

    try parser_module.advance(gpa, parser);
    _ = try parser_module.expect(
        gpa,
        parser,
        .left_parenthesis,
        "Expected `(` after `import.require`.",
    );
    if (parser.current.kind != .string_literal) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "Expected a string literal in `import.require(...)`.",
        );
    }
    const source = try parse_operators.parse_assignment_expression(gpa, parser, true);
    _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
    return parser_module.add_node(gpa, parser, location, .{
        .import_expression = .{
            .source = source,
            .options = null,
            .is_require_index = true,
        },
    });
}

//
// Parses an argument list, from the `(` to past the `)`: assignment expressions and spread
// elements, with an optional trailing comma. With `is_cover`, the list may still turn into the
// parameters of an async arrow function, so a `{ a = 1 }` initializer in it stays pending in
// parser.cover_initializer_location; otherwise each argument is checked.
//
pub fn parse_arguments(gpa: Allocator, parser: *Parser, is_cover: bool) ParseError!NodeList {
    assert(parser.current.kind == .left_parenthesis);

    const saved_parameter_start = parser.cover_parameter_start;
    defer parser.cover_parameter_start = saved_parameter_start;
    try parser_module.advance(gpa, parser);
    const start = parser_module.begin_list(parser);
    while (parser.current.kind != .right_parenthesis) {
        var argument: NodeIndex = undefined;
        if (parser.current.kind == .ellipsis) {
            parser.cover_parameter_start = null;
            argument = try parse_primary.parse_spread_element(gpa, parser, is_cover);
            if (is_cover and parser.current.kind == .colon) {
                argument = try parse_primary.parse_cover_parameter_type(gpa, parser, argument);
            }
        } else if (is_cover) {
            // The argument may turn into an async arrow function's parameter, with a `?`, a
            // type annotation and a default.
            parser.cover_parameter_start = parser.current.start;
            argument = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
            parser.cover_parameter_start = null;
            argument = try parse_primary.parse_cover_parameter_type(gpa, parser, argument);
        } else {
            parser.cover_parameter_start = null;
            argument = try parse_operators.parse_assignment_expression(gpa, parser, true);
        }
        try parser_module.push_list_item(gpa, parser, argument);
        if (parser.current.kind != .right_parenthesis) {
            _ = try parser_module.expect(gpa, parser, .comma, "Expected `,` or `)` here.");
        }
    }
    try parser_module.advance(gpa, parser);
    const arguments = try parser_module.finish_list(gpa, parser, start);
    assert(parser.scratch.items.len == start);
    return arguments;
}

//
// Parses a template literal, from its template_full or template_head token to past the closing
// backtick, and returns its TemplateLiteral node. Each substitution is an expression ended by the
// `}`, which the tokenizer reads again as the next part of the template. A part with an invalid
// escape is an error unless the template is `is_tagged`, where its TemplateElement has no
// cooked value.
//
pub fn parse_template_literal(
    gpa: Allocator,
    parser: *Parser,
    is_tagged: bool,
) ParseError!NodeIndex {
    const kind = parser.current.kind;
    assert(kind == .template_full or kind == .template_head);

    const location = parser.current.location;
    const start = parser_module.begin_list(parser);
    while (true) {
        const element = try __parse_template_literal_element(gpa, parser, is_tagged);
        try parser_module.push_list_item(gpa, parser, element);
        if (syntax_tree.node_at(parser.tree, element).data.template_element.is_tail) {
            break;
        }
        const expression = try parse_operators.parse_expression(gpa, parser, true);
        try parser_module.push_list_item(gpa, parser, expression);
        if (parser.current.kind != .right_brace) {
            return parser_module.fail(parser, parser.current.location, "Expected `}` here.");
        }
        try parser_module.rescan_template_continuation(gpa, parser);
    }
    return __parse_template_literal_finish(gpa, parser, start, location);
}

//
// Reads the current template part into a TemplateElement node, moves past it and returns the
// node, for parse_template_literal.
//
pub fn __parse_template_literal_element(
    gpa: Allocator,
    parser: *Parser,
    is_tagged: bool,
) ParseError!NodeIndex {
    const token = parser.current;
    assert(token.kind == .template_full or token.kind == .template_head or
        token.kind == .template_middle or token.kind == .template_tail);

    var cooked: ?syntax_tree.StringReference = null;
    if (token.invalid_escape) {
        if (!is_tagged) {
            return parser_module.fail(
                parser,
                token.location,
                "This template has an invalid escape, which only a tagged template can hold.",
            );
        }
    } else {
        cooked = try syntax_tree.add_string(gpa, parser.tree, token.text);
    }
    const raw = try syntax_tree.add_string(gpa, parser.tree, token.raw);
    try parser_module.advance(gpa, parser);
    return parser_module.add_node(gpa, parser, token.location, .{
        .template_element = .{
            .cooked = cooked,
            .raw = raw,
            .is_tail = token.kind == .template_full or token.kind == .template_tail,
        },
    });
}

//
// Splits the template parts and substitutions parse_template_literal pushed onto the scratch
// stack from `start`, one after the other, into the TemplateLiteral's two lists, and returns its
// node at `location`.
//
pub fn __parse_template_literal_finish(
    gpa: Allocator,
    parser: *Parser,
    start: u32,
    location: SourceLocation,
) ParseError!NodeIndex {
    const end: u32 = @intCast(parser.scratch.items.len);
    assert(end > start);
    assert((end - start) % 2 == 1);

    var index = start;
    while (index < end) : (index += 2) {
        try parser.scratch.append(gpa, parser.scratch.items[index]);
    }
    index = start + 1;
    while (index < end) : (index += 2) {
        try parser.scratch.append(gpa, parser.scratch.items[index]);
    }
    const count = end - start;
    const quasi_count = @divExact(count + 1, 2);
    const quasis = try syntax_tree.add_node_list(
        gpa,
        parser.tree,
        parser.scratch.items[end..][0..quasi_count],
    );
    const expressions = try syntax_tree.add_node_list(
        gpa,
        parser.tree,
        parser.scratch.items[end + quasi_count ..][0 .. count - quasi_count],
    );
    parser.scratch.shrinkRetainingCapacity(start);
    return parser_module.add_node(gpa, parser, location, .{
        .template_literal = .{
            .quasis = quasis,
            .expressions = expressions,
        },
    });
}

test {
    _ = @import("ts-parse-member-call.test.zig");
}
