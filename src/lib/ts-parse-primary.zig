//
// Parses primary expressions: `this`, names, literals, regular expressions, templates, array and
// object literals, expressions in parentheses, function and class expressions, and arrow functions,
// whose parameters it reads as expressions first and hands to ts-parse-functions.zig. It also
// parses property names, which object literals and classes share. It is part of the TypeScript
// parser that ts-parser.zig describes.
//
// An object or array literal can turn out to be a pattern once the parser reaches the `=` or `=>`
// after it, so its parts are read with parse_assignment_expression_cover, which leaves a
// `{ a = 1 }` initializer pending in parser.cover_initializer_location for the pattern to consume
// or the expression around it to report. A second `__proto__: value` in one object literal is
// pending there the same way, since a pattern may name `__proto__` twice.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("ts-parser.zig");
const parse_classes = @import("ts-parse-classes.zig");
const parse_decorators = @import("ts-parse-decorators.zig");
const parse_functions = @import("ts-parse-functions.zig");
const parse_member_call = @import("ts-parse-member-call.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_parameter_properties = @import("ts-parse-parameter-properties.zig");
const parse_patterns = @import("ts-parse-patterns.zig");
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
const Token = tokenizer_module.Token;

//
// A property name: its key node and whether it is computed.
//
pub const PropertyName = struct {
    //
    // The key: an Identifier, a string or numeric Literal, or the expression in square brackets.
    //
    key: NodeIndex,

    //
    // Whether the key is in square brackets.
    //
    is_computed: bool,
};

//
// Parses a primary expression where an arrow function cannot start, as after `new`, and returns
// its node.
//
pub fn parse_primary_expression(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const count = parser.tree.nodes.items.len;
    const expression = try parse_primary_or_arrow(gpa, parser, false);
    assert(expression >= count);
    assert(parser.tree.nodes.items.len > count);
    return expression;
}

//
// Parses a primary expression and returns its node. With `can_be_arrow`, set when the expression
// starts an assignment expression, a name or a parenthesized list followed by `=>`, and `async`
// followed by a name, start an arrow function, which it parses whole.
//
pub fn parse_primary_or_arrow(
    gpa: Allocator,
    parser: *Parser,
    can_be_arrow: bool,
) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(location.line >= 1);

    switch (parser.current.kind) {
        .identifier => return __parse_primary_or_arrow_word(gpa, parser, can_be_arrow),
        .string_literal => {
            const text = try parser_module.add_token_text(gpa, parser);
            try parser_module.advance(gpa, parser);
            return parser_module.add_node(gpa, parser, location, .{ .string_literal = text });
        },
        .numeric_literal => {
            const text = try parser_module.add_token_text(gpa, parser);
            try parser_module.advance(gpa, parser);
            return parser_module.add_node(gpa, parser, location, .{ .numeric_literal = text });
        },
        .bigint_literal => {
            const text = try parser_module.add_token_text(gpa, parser);
            try parser_module.advance(gpa, parser);
            return parser_module.add_node(gpa, parser, location, .{ .bigint_literal = text });
        },
        .slash, .slash_equal => {
            try parser_module.rescan_regular_expression(gpa, parser);
            assert(parser.current.kind == .regular_expression);
            const text = try parser_module.add_token_text(gpa, parser);
            try parser_module.advance(gpa, parser);
            return parser_module.add_node(gpa, parser, location, .{
                .regular_expression_literal = text,
            });
        },
        .template_full, .template_head => {
            return parse_member_call.parse_template_literal(gpa, parser, false);
        },
        .left_bracket => return parse_array_literal(gpa, parser),
        .left_brace => return parse_object_literal(gpa, parser),
        .left_parenthesis => return parse_parenthesized_or_arrow(gpa, parser, can_be_arrow),
        .at => return parse_decorators.parse_decorated_class_expression(gpa, parser),
        else => {
            return parser_module.fail(parser, location, "Expected an expression here.");
        },
    }
}

//
// Parses a primary expression that starts with a word, for parse_primary_or_arrow: `this`,
// `null`, `true`, `false`, a function or class expression, an async function, an arrow function
// with one parameter and no parentheses, which may be the name `async`, or a name.
//
pub fn __parse_primary_or_arrow_word(
    gpa: Allocator,
    parser: *Parser,
    can_be_arrow: bool,
) ParseError!NodeIndex {
    assert(parser.current.kind == .identifier);

    const location = parser.current.location;
    if (parser_module.is_keyword(parser, .this)) {
        try parser_module.advance(gpa, parser);
        return parser_module.add_node(gpa, parser, location, .this_expression);
    }
    if (parser_module.is_keyword(parser, .null)) {
        try parser_module.advance(gpa, parser);
        return parser_module.add_node(gpa, parser, location, .null_literal);
    }
    if (parser_module.is_keyword(parser, .true) or parser_module.is_keyword(parser, .false)) {
        const value = parser_module.is_keyword(parser, .true);
        try parser_module.advance(gpa, parser);
        return parser_module.add_node(gpa, parser, location, .{ .boolean_literal = value });
    }
    if (parser_module.is_keyword(parser, .function)) {
        return parse_functions.parse_function(gpa, parser, .expression, false, location);
    }
    if (parser_module.is_keyword(parser, .class)) {
        return parse_classes.parse_class(gpa, parser, .expression);
    }
    if (parser_module.is_keyword(parser, .@"async")) {
        const after = try parser_module.peek(gpa, parser);
        if (__is_unescaped_keyword(after, .function) and !after.newline_before) {
            try parser_module.advance(gpa, parser);
            return parse_functions.parse_function(gpa, parser, .expression, true, location);
        }
        if (can_be_arrow and after.kind == .identifier and !after.newline_before) {
            //
            // An unescaped `in` or `instanceof` after `async` is the operator, with `async` the
            // name on its left. Any other word is the parameter, and a reserved one is refused
            // there.
            //
            const is_operator = __is_unescaped_keyword(after, .in) or
                __is_unescaped_keyword(after, .instanceof);
            if (!is_operator) {
                try parser_module.advance(gpa, parser);
                return __parse_primary_or_arrow_name_arrow(gpa, parser, true, location);
            }
        }
        if (can_be_arrow and after.kind == .arrow and !after.newline_before) {
            return __parse_primary_or_arrow_name_arrow(gpa, parser, false, location);
        }
        return parser_module.parse_identifier_reference(gpa, parser);
    }
    if (can_be_arrow and !parser_module.is_reserved_here(parser, parser.current.keyword)) {
        const after = try parser_module.peek(gpa, parser);
        if (after.kind == .arrow and !after.newline_before) {
            return __parse_primary_or_arrow_name_arrow(gpa, parser, false, location);
        }
    }
    return parser_module.parse_identifier_reference(gpa, parser);
}

//
// Returns whether `token` is the keyword `keyword` written with no escape.
//
pub fn __is_unescaped_keyword(token: *const Token, keyword: tokenizer_module.Keyword) bool {
    assert(keyword != .none);
    return token.kind == .identifier and token.keyword == keyword and !token.is_escaped;
}

//
// Parses an arrow function whose one parameter is the name that is the current token, `a => b`,
// or after `async`, `async a => b`, starting at `location`. The `=>` must follow the name on the
// same line.
//
pub fn __parse_primary_or_arrow_name_arrow(
    gpa: Allocator,
    parser: *Parser,
    is_async: bool,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.current.kind == .identifier);

    const name_location = parser.current.location;
    const is_await = parser_module.is_keyword(parser, .@"await");
    const parameter = try parser_module.parse_identifier_reference(gpa, parser);
    if (is_async and is_await) {
        return parser_module.fail(parser, name_location, "An async arrow function's parameters cannot use `await` as a name.");
    }
    if (parser.current.kind != .arrow or parser.current.newline_before) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "Expected `=>` on the same line after the parameter.",
        );
    }
    const start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, parameter);
    const parameters = try parser_module.finish_list(gpa, parser, start);
    assert(parameters.count == 1);
    return parse_functions.parse_arrow_function(gpa, parser, parameters, is_async, location);
}

//
// Parses an array literal, from the `[` to past the `]`: elements, holes and spread elements, each
// read so it can still turn into a pattern. Returns the ArrayExpression node, with an array_hole
// node for each hole.
//
pub fn parse_array_literal(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser.current.kind == .left_bracket);

    const location = parser.current.location;
    try parser_module.advance(gpa, parser);
    const start = parser_module.begin_list(parser);
    while (parser.current.kind != .right_bracket) {
        if (parser.current.kind == .comma) {
            const hole_location = parser.current.location;
            const hole = try parser_module.add_node(gpa, parser, hole_location, .array_hole);
            try parser_module.push_list_item(gpa, parser, hole);
            try parser_module.advance(gpa, parser);
            continue;
        }
        var element: NodeIndex = undefined;
        if (parser.current.kind == .ellipsis) {
            element = try parse_spread_element(gpa, parser, true);
        } else {
            element = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
        }
        try parser_module.push_list_item(gpa, parser, element);
        if (parser.current.kind != .right_bracket) {
            _ = try parser_module.expect(gpa, parser, .comma, "Expected `,` or `]` here.");
        }
    }
    try parser_module.advance(gpa, parser);
    const elements = try parser_module.finish_list(gpa, parser, start);
    assert(parser.scratch.items.len == start);
    return parser_module.add_node(gpa, parser, location, .{ .array_expression = elements });
}

//
// Parses a spread element, `...` and an assignment expression, and returns its SpreadElement
// node. With `is_cover`, the argument is read so it can still turn into a rest element's target,
// leaving a `{ a = 1 }` initializer in it pending. When a comma follows it, it sets the node's
// is_parenthesized, which no spread element has otherwise, so a rest element made from it can be
// refused.
//
pub fn parse_spread_element(gpa: Allocator, parser: *Parser, is_cover: bool) ParseError!NodeIndex {
    assert(parser.current.kind == .ellipsis);

    const location = parser.current.location;
    try parser_module.advance(gpa, parser);
    var argument: NodeIndex = undefined;
    if (is_cover) {
        argument = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
    } else {
        argument = try parse_operators.parse_assignment_expression(gpa, parser, true);
    }
    const spread = try parser_module.add_node(gpa, parser, location, .{
        .spread_element = argument,
    });
    if (parser.current.kind == .comma) {
        parser_module.node_pointer(parser, spread).is_parenthesized = true;
    }
    assert(spread > argument);
    return spread;
}

//
// Parses an object literal, from the `{` to past the `}`, and returns its ObjectExpression node.
//
pub fn parse_object_literal(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser.current.kind == .left_brace);

    const location = parser.current.location;
    try parser_module.advance(gpa, parser);
    const start = parser_module.begin_list(parser);
    var has_proto = false;
    while (parser.current.kind != .right_brace) {
        const property = try parse_property_definition(gpa, parser, &has_proto);
        try parser_module.push_list_item(gpa, parser, property);
        if (parser.current.kind != .right_brace) {
            _ = try parser_module.expect(gpa, parser, .comma, "Expected `,` or `}` here.");
        }
    }
    try parser_module.advance(gpa, parser);
    const properties = try parser_module.finish_list(gpa, parser, start);
    assert(parser.scratch.items.len == start);
    return parser_module.add_node(gpa, parser, location, .{ .object_expression = properties });
}

//
// Parses one entry of an object literal and returns its node: a SpreadElement, or a Property for
// a name alone, a name with a `{ a = 1 }` initializer, `name: value`, a method, a getter or a
// setter. `has_proto` is whether an earlier entry of the literal set `__proto__`, so a second one
// can be held pending as an error.
//
pub fn parse_property_definition(
    gpa: Allocator,
    parser: *Parser,
    has_proto: *bool,
) ParseError!NodeIndex {
    const location = parser.current.location;
    if (parser.current.kind == .ellipsis) {
        return parse_spread_element(gpa, parser, true);
    }
    if (parser.current.kind == .star) {
        try parser_module.advance(gpa, parser);
        const name = try parse_property_name(gpa, parser);
        return __parse_property_definition_method(gpa, parser, name, .{
            .kind = .object_method,
            .is_async = false,
            .is_generator = true,
        }, location);
    }
    if (parser.current.kind == .identifier) {
        const after = try parser_module.peek(gpa, parser);
        const ends_name = after.kind == .left_parenthesis or after.kind == .less or
            after.kind == .comma or after.kind == .right_brace or after.kind == .colon or
            after.kind == .equal;
        if (!ends_name and !parser.current.is_escaped) {
            const keyword = parser.current.keyword;
            if (keyword == .get or keyword == .set or
                (keyword == .@"async" and !after.newline_before))
            {
                return __parse_property_definition_modified(gpa, parser, location);
            }
        }
        const is_shorthand = after.kind == .comma or after.kind == .right_brace or
            after.kind == .equal;
        if (is_shorthand) {
            return __parse_property_definition_shorthand(gpa, parser, location);
        }
    }
    const name = try parse_property_name(gpa, parser);
    if (parser.current.kind == .left_parenthesis or parser.current.kind == .less) {
        return __parse_property_definition_method(gpa, parser, name, .{
            .kind = .object_method,
            .is_async = false,
            .is_generator = false,
        }, location);
    }
    _ = try parser_module.expect(gpa, parser, .colon, "Expected `:` here.");
    if (!name.is_computed and __is_proto_key(parser, name.key)) {
        if (has_proto.* and parser.cover_initializer_location == null) {
            const key_location = syntax_tree.node_at(parser.tree, name.key).location;
            parser.cover_initializer_location = key_location;
        }
        has_proto.* = true;
    }
    const value = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
    return parser_module.add_node(gpa, parser, location, .{
        .property = .{
            .key = name.key,
            .value = value,
            .kind = .init,
            .is_method = false,
            .is_shorthand = false,
            .is_computed = name.is_computed,
        },
    });
}

//
// Returns whether `key`, the key of an entry that is not computed, is the name `__proto__` or the
// string "__proto__", which an object literal can set only once.
//
pub fn __is_proto_key(parser: *const Parser, key: NodeIndex) bool {
    const node = syntax_tree.node_at(parser.tree, key);
    assert(node.location.line >= 1);

    switch (node.data) {
        .identifier, .string_literal => |text| {
            return std.mem.eql(u8, syntax_tree.string_bytes(parser.tree, text), "__proto__");
        },
        else => return false,
    }
}

//
// Parses an entry of an object literal that starts with `get`, `set` or `async` followed by a
// property name, from that word, for parse_property_definition: a getter, a setter, or an async
// method or async generator method, `async *name() {}`. Returns the Property node.
//
pub fn __parse_property_definition_modified(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    const keyword = parser.current.keyword;
    assert(keyword == .get or keyword == .set or keyword == .@"async");
    assert(!parser.current.is_escaped);

    try parser_module.advance(gpa, parser);
    var options: MethodOptions = .{
        .kind = .object_method,
        .is_async = false,
        .is_generator = false,
    };
    switch (keyword) {
        .get => options.kind = .object_get,
        .set => options.kind = .object_set,
        else => {
            options.is_async = true;
            options.is_generator = try parser_module.eat(gpa, parser, .star);
        },
    }
    const name = try parse_property_name(gpa, parser);
    return __parse_property_definition_method(gpa, parser, name, options, location);
}

//
// What kind of method an object literal entry is, for __parse_property_definition_method.
//
pub const MethodOptions = struct {
    //
    // A method, a getter or a setter.
    //
    kind: parse_functions.MethodKind,

    //
    // Whether it is an async method.
    //
    is_async: bool,

    //
    // Whether it is a generator method.
    //
    is_generator: bool,
};

//
// Parses the parameters and body of a method of an object literal named `name`, from the `(`,
// and returns the Property node of the entry that starts at `location`. A getter or setter is a
// Property of that kind; a method is a Property with is_method set.
//
pub fn __parse_property_definition_method(
    gpa: Allocator,
    parser: *Parser,
    name: PropertyName,
    options: MethodOptions,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(location.line >= 1);

    if (parser.current.kind != .left_parenthesis and parser.current.kind != .less) {
        return parser_module.fail(parser, parser.current.location, "Expected `(` here.");
    }
    // A method of an object literal always has a body, so it is never null.
    const value = (try parse_functions.parse_method(
        gpa,
        parser,
        options.kind,
        options.is_async,
        options.is_generator,
        parser.current.location,
    )).?;
    parser_module.node_pointer(parser, value).data.function_expression.source_start =
        parser_module.source_offset(parser, location);
    var kind: syntax_tree.PropertyKind = .init;
    switch (options.kind) {
        .object_get => kind = .get,
        .object_set => kind = .set,
        else => assert(options.kind == .object_method),
    }
    return parser_module.add_node(gpa, parser, location, .{
        .property = .{
            .key = name.key,
            .value = value,
            .kind = kind,
            .is_method = kind == .init,
            .is_shorthand = false,
            .is_computed = name.is_computed,
        },
    });
}

//
// Parses an entry of an object literal that is a name alone, `{ a }`, or a name with an
// initializer, `{ a = 1 }`, for parse_property_definition, and returns its Property node. The
// name must be one that can be referred to. An initializer is only valid once the literal turns
// into a pattern, so its location is held pending in parser.cover_initializer_location, and the
// value is already the AssignmentPattern the pattern needs.
//
pub fn __parse_property_definition_shorthand(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.current.kind == .identifier);

    const value = try parser_module.parse_identifier_reference(gpa, parser);
    const name = syntax_tree.node_at(parser.tree, value).data;
    const key = try parser_module.add_node(gpa, parser, location, name);
    var pattern = value;
    if (parser.current.kind == .equal) {
        if (parser.cover_initializer_location == null) {
            parser.cover_initializer_location = parser.current.location;
        }
        try parser_module.advance(gpa, parser);
        const default = try parse_operators.parse_assignment_expression(gpa, parser, true);
        pattern = try parser_module.add_node(gpa, parser, location, .{
            .assignment_pattern = .{
                .left = value,
                .right = default,
            },
        });
    }
    assert(key > value);
    return parser_module.add_node(gpa, parser, location, .{
        .property = .{
            .key = key,
            .value = pattern,
            .kind = .init,
            .is_method = false,
            .is_shorthand = true,
            .is_computed = false,
        },
    });
}

//
// Parses a property name, as of an object literal entry or a class element: any identifier name,
// reserved words included, a string literal, a numeric or BigInt literal, or an expression in
// square brackets. A private name is a class element name, which ts-parse-classes.zig reads itself.
//
pub fn parse_property_name(gpa: Allocator, parser: *Parser) ParseError!PropertyName {
    const location = parser.current.location;
    var name: PropertyName = .{
        .key = undefined,
        .is_computed = false,
    };
    switch (parser.current.kind) {
        .left_bracket => {
            try parser_module.advance(gpa, parser);
            name.key = try parse_operators.parse_assignment_expression(gpa, parser, true);
            name.is_computed = true;
            _ = try parser_module.expect(gpa, parser, .right_bracket, "Expected `]` here.");
        },
        .string_literal, .numeric_literal, .bigint_literal => {
            name.key = try parse_primary_or_arrow(gpa, parser, false);
        },
        .identifier => {
            name.key = try parser_module.parse_identifier_name(gpa, parser);
        },
        else => {
            return parser_module.fail(parser, location, "Expected a property name here.");
        },
    }
    assert(name.key < parser.tree.nodes.items.len);
    return name;
}

//
// Parses an expression in parentheses, or the parameters of an arrow function, `(a, b) => c`,
// when `can_be_arrow` and `=>` follows the `)` on the same line. The parser reads the list as
// expressions first, with a trailing comma, `()` and a rest element `...a` allowed only in an
// arrow function's parameters, which may hold no `await` or `yield` expression. Returns the
// arrow function's node, or the expression's node with is_parenthesized set, a
// SequenceExpression when the list has more than one.
//
pub fn parse_parenthesized_or_arrow(
    gpa: Allocator,
    parser: *Parser,
    can_be_arrow: bool,
) ParseError!NodeIndex {
    assert(parser.current.kind == .left_parenthesis);

    const location = parser.current.location;
    const may_have_return_type = parser.arrow_return_type_barred_at != parser.current.start;
    const saved_cover_initializer = parser.cover_initializer_location;
    const saved_yield_or_await = parser.yield_or_await_location;
    const saved_parameter_start = parser.cover_parameter_start;
    const saved_parameter_type = parser.parameter_type_location;
    defer parser.cover_parameter_start = saved_parameter_start;
    defer parser.parameter_type_location = saved_parameter_type;
    parser.cover_initializer_location = null;
    parser.yield_or_await_location = null;
    parser.parameter_type_location = null;
    try parser_module.advance(gpa, parser);
    const start = parser_module.begin_list(parser);
    var arrow_only_location: ?SourceLocation = null;
    var modifier_location: ?SourceLocation = null;
    while (parser.current.kind != .right_parenthesis) {
        if (parser.current.kind == .ellipsis) {
            arrow_only_location = parser.current.location;
            parser.cover_parameter_start = null;
            const rest = try parse_spread_element(gpa, parser, true);
            try parser_module.push_list_item(gpa, parser, rest);
            if (parser.current.kind == .colon) {
                try parse_types.parse_type_annotation(gpa, parser);
            }
            if (parser.current.kind != .right_parenthesis) {
                return parser_module.fail(
                    parser,
                    parser.current.location,
                    "A rest parameter must be last, with no comma or default after it.",
                );
            }
            break;
        }
        // Modifiers, as in `(public x) => x`, make the parentheses an arrow function's
        // parameters. They make no property there and are erased, as TypeScript's compiler
        // erases them.
        const element_location = parser.current.location;
        if (try parse_parameter_properties.skip_signature_modifiers(gpa, parser)) {
            modifier_location = modifier_location orelse element_location;
        }
        parser.cover_parameter_start = parser.current.start;
        const element = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
        parser.cover_parameter_start = null;
        const parameter = try parse_cover_parameter_type(gpa, parser, element);
        try parser_module.push_list_item(gpa, parser, parameter);
        if (parser.current.kind == .right_parenthesis) {
            break;
        }
        const comma_location = try parser_module.expect(
            gpa,
            parser,
            .comma,
            "Expected `,` or `)` here.",
        );
        if (parser.current.kind == .right_parenthesis) {
            arrow_only_location = comma_location;
        }
    }
    const close_location = parser.current.location;
    try parser_module.advance(gpa, parser);
    // Where a `:` after `)` may end a conditional's consequent, it starts a return type only
    // when the parentheses can only be an arrow function's parameters.
    const is_arrow_only = arrow_only_location != null or modifier_location != null or
        parser.parameter_type_location != null;
    const may_read_return_type = may_have_return_type or is_arrow_only;
    if (can_be_arrow and may_read_return_type and parser.current.kind == .colon) {
        try parse_arrow_return_type(gpa, parser);
    }
    if (can_be_arrow and parser.current.kind == .arrow and !parser.current.newline_before) {
        if (parser.yield_or_await_location) |where| {
            return parser_module.fail(
                parser,
                where,
                "The parameters of an arrow function cannot hold `await` or `yield`.",
            );
        }
        const parameters = try parser_module.finish_list(gpa, parser, start);
        const arrow = try parse_functions.parse_arrow_function(
            gpa,
            parser,
            parameters,
            false,
            location,
        );
        parser.cover_initializer_location = saved_cover_initializer;
        parser.yield_or_await_location = saved_yield_or_await;
        return arrow;
    }
    if (parser.scratch.items.len == start) {
        return parser_module.fail(parser, close_location, "Expected an expression here.");
    }
    if (arrow_only_location) |where| {
        return parser_module.fail(
            parser,
            where,
            "A trailing comma or rest element in parentheses needs `=>` after them.",
        );
    }
    if (modifier_location) |where| {
        return parser_module.fail(
            parser,
            where,
            "A parameter modifier in parentheses needs `=>` after it.",
        );
    }
    if (parser.parameter_type_location) |where| {
        return parser_module.fail(
            parser,
            where,
            "A `?` or type annotation in parentheses needs `=>` after them.",
        );
    }
    try parse_operators.check_cover_initializer(parser);
    parser.cover_initializer_location = saved_cover_initializer;
    if (saved_yield_or_await != null) {
        parser.yield_or_await_location = saved_yield_or_await;
    }
    return __parse_parenthesized_or_arrow_finish(gpa, parser, start);
}

//
// Reads what may follow `element`, an element of a parenthesized expression or an async call's
// arguments, when it turns into an arrow function's parameter: a type annotation, which is
// erased, and then a default, `= value`. It notes the first such annotation, or the `?` of an
// optional parameter that parse_conditional_expression read, in parser.parameter_type_location,
// so the caller can refuse it when no `=>` follows. Returns the element's node, or an
// AssignmentExpression node for an element with a type and a default.
//
pub fn parse_cover_parameter_type(
    gpa: Allocator,
    parser: *Parser,
    element: NodeIndex,
) ParseError!NodeIndex {
    assert(element < parser.tree.nodes.items.len);

    // A default comes after the type, so an element that already has one takes no type.
    const is_assignment = syntax_tree.node_at(parser.tree, element).data == .assignment_expression;
    if (parser.current.kind != .colon or is_assignment) {
        return element;
    }
    if (parser.parameter_type_location == null) {
        parser.parameter_type_location = parser.current.location;
    }
    try parse_types.parse_type_annotation(gpa, parser);
    if (parser.current.kind != .equal) {
        return element;
    }
    const location = syntax_tree.node_at(parser.tree, element).location;
    try parse_patterns.to_assignment_target(gpa, parser, element, true);
    try parser_module.advance(gpa, parser);
    const value = try parse_operators.parse_assignment_expression(gpa, parser, true);
    assert(value > element);
    return parser_module.add_node(gpa, parser, location, .{
        .assignment_expression = .{
            .operator = .@"=",
            .left = element,
            .right = value,
        },
    });
}

//
// Reads the return type annotation of an arrow function after its parameters, from the `:`,
// and erases it. The `=>` must follow on the same line.
//
pub fn parse_arrow_return_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .colon);

    try parse_types.parse_return_type_annotation(gpa, parser);
    if (parser.current.kind != .arrow or parser.current.newline_before) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "Expected `=>` after the return type.",
        );
    }
    assert(parser.previous_end > 0);
}

//
// Turns the expressions parse_parenthesized_or_arrow pushed onto the scratch stack from `start`
// into the parenthesized expression: the one expression, or a SequenceExpression of them, with
// is_parenthesized set. Returns its node.
//
pub fn __parse_parenthesized_or_arrow_finish(
    gpa: Allocator,
    parser: *Parser,
    start: u32,
) ParseError!NodeIndex {
    assert(parser.scratch.items.len > start);

    var expression = parser.scratch.items[start];
    if (parser.scratch.items.len == start + 1) {
        parser.scratch.shrinkRetainingCapacity(start);
    } else {
        const location = syntax_tree.node_at(parser.tree, expression).location;
        const expressions = try parser_module.finish_list(gpa, parser, start);
        expression = try parser_module.add_node(gpa, parser, location, .{
            .sequence_expression = expressions,
        });
    }
    parser_module.node_pointer(parser, expression).is_parenthesized = true;
    assert(parser.scratch.items.len == start);
    return expression;
}

test {
    _ = @import("ts-parse-primary.test.zig");
}
