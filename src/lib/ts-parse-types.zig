//
// Parses TypeScript's types, which the program erases: each rule reads a type and adds no node
// for it, so the syntax tree holds only the JavaScript that runs. Each function is one rule of
// the TypeScript grammar in docs/language.md. It is part of the TypeScript parser that
// ts-parser.zig describes.
//
// A function type and a parenthesized type both start with `(`, and the parameters of a function
// type can be patterns, which read like object and tuple types. Since the parser erases both, it
// reads the parenthesized part as a list of signature parameters, a cover grammar, and decides
// which it was by whether `=>` follows.
//

const std = @import("std");
const stack_guard = @import("stack-guard.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_parameter_properties = @import("ts-parse-parameter-properties.zig");
const parse_type_declarations = @import("ts-parse-type-declarations.zig");
const parser_module = @import("ts-parser.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const Token = tokenizer_module.Token;

//
// Parses a type annotation, from the `:` to past its type, as after a parameter or a variable,
// and erases it.
//
pub fn parse_type_annotation(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .colon);

    const node_count = parser.tree.nodes.items.len;
    const start = parser.current.start;
    try parser_module.advance(gpa, parser);
    try parse_type(gpa, parser);
    try parser_module.note_erased(gpa, parser, start);
    assert(parser.tree.nodes.items.len == node_count);
}

//
// Parses the type annotation of what a function returns, from the `:` to past its type or type
// predicate, and erases it.
//
pub fn parse_return_type_annotation(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .colon);

    const node_count = parser.tree.nodes.items.len;
    const start = parser.current.start;
    try parser_module.advance(gpa, parser);
    try parse_return_type(gpa, parser);
    try parser_module.note_erased(gpa, parser, start);
    assert(parser.tree.nodes.items.len == node_count);
}

//
// Parses what a function or function type returns, a type predicate, `name is type`, an
// assertion predicate, `asserts name` or `asserts name is type`, or a type, and erases it. The
// name of a predicate is a parameter's name or `this`. `asserts` starts an assertion predicate
// only when a name follows it on its line, and is a type's name otherwise.
//
pub fn parse_return_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.location.line >= 1);

    const node_count = parser.tree.nodes.items.len;
    if (parser.current.kind == .identifier and !parser.current.is_escaped) {
        const next = try parser_module.peek(gpa, parser);
        if (is_contextual_word(next, "is") and !next.newline_before) {
            try parser_module.advance(gpa, parser);
            try parser_module.advance(gpa, parser);
        } else if (is_contextual_word(&parser.current, "asserts") and
            next.kind == .identifier and !next.newline_before)
        {
            try __parse_return_type_asserts(gpa, parser);
            assert(parser.tree.nodes.items.len == node_count);
            return;
        }
    }
    try parse_type(gpa, parser);
    assert(parser.tree.nodes.items.len == node_count);
}

//
// Parses an assertion predicate, `asserts name` with `is type` after it when `is` follows on
// the name's line, from the `asserts`, and erases it.
//
pub fn __parse_return_type_asserts(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(is_contextual_word(&parser.current, "asserts"));

    try parser_module.advance(gpa, parser);
    assert(parser.current.kind == .identifier);
    try parser_module.advance(gpa, parser);
    if (is_contextual_word(&parser.current, "is") and !parser.current.newline_before) {
        try parser_module.advance(gpa, parser);
        try parse_type(gpa, parser);
    }
}

//
// Returns whether `token` is the identifier `word`, written with no escape, as TypeScript's
// contextual keywords such as `is` and `keyof` are, which the tokenizer does not tell apart.
//
pub fn is_contextual_word(token: *const Token, word: []const u8) bool {
    assert(word.len > 0);

    if (token.kind != .identifier or token.is_escaped) {
        return false;
    }
    return std.mem.eql(u8, token.text, word);
}

//
// Parses a type, from its first token to past its last, and erases it. A type is a union type,
// which may be the checked type of a conditional type, `checked extends type ? type : type`, or
// a function type, which starts with `(` like a parenthesized type and so is read by
// parse_primary_type. The type after `extends` cannot be a conditional type itself, unless it is
// in brackets, and parser.next_type_is_extends_operand says when the type is that one.
//
pub fn parse_type(gpa: Allocator, parser: *Parser) ParseError!void {
    try stack_guard.check(parser.current.location);
    assert(parser.current.location.line >= 1);

    const node_count = parser.tree.nodes.items.len;
    const saved = parser.type_is_extends_operand;
    defer parser.type_is_extends_operand = saved;
    parser.type_is_extends_operand = parser.next_type_is_extends_operand;
    parser.next_type_is_extends_operand = false;
    try parse_union_type(gpa, parser);
    const is_conditional = !parser.type_is_extends_operand and
        parser_module.is_keyword(parser, .extends) and !parser.current.newline_before;
    if (is_conditional) {
        try __parse_type_conditional_rest(gpa, parser);
    }
    assert(parser.tree.nodes.items.len == node_count);
}

//
// Parses the rest of a conditional type after its checked type, from `extends` to past the type
// after the `:`, and erases it.
//
pub fn __parse_type_conditional_rest(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser_module.is_keyword(parser, .extends));

    try parser_module.advance(gpa, parser);
    parser.next_type_is_extends_operand = true;
    try parse_type(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .question, "Expected `?` here.");
    try parse_type(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .colon, "Expected `:` here.");
    try parse_type(gpa, parser);
    assert(!parser.next_type_is_extends_operand);
}

//
// Parses a union type, intersection types between `|`, with a `|` allowed before the first, and
// erases it.
//
pub fn parse_union_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.location.line >= 1);

    _ = try parser_module.eat(gpa, parser, .pipe);
    try parse_intersection_type(gpa, parser);
    while (try parser_module.eat(gpa, parser, .pipe)) {
        try parse_intersection_type(gpa, parser);
    }
    assert(parser.current.kind != .pipe);
}

//
// Parses an intersection type, type operators between `&`, with a `&` allowed before the first,
// and erases it.
//
pub fn parse_intersection_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.location.line >= 1);

    _ = try parser_module.eat(gpa, parser, .ampersand);
    try parse_type_operator(gpa, parser);
    while (try parser_module.eat(gpa, parser, .ampersand)) {
        try parse_type_operator(gpa, parser);
    }
    assert(parser.current.kind != .ampersand);
}

//
// Parses a type operator, `keyof`, `readonly` or `unique` before a type operator, an `infer`
// type, or a postfix type, and erases it. Each word is an operator only when a type follows it on
// the same line, since it can also name a type.
//
pub fn parse_type_operator(gpa: Allocator, parser: *Parser) ParseError!void {
    try stack_guard.check(parser.current.location);
    assert(parser.current.location.line >= 1);

    const is_operator = is_contextual_word(&parser.current, "keyof") or
        is_contextual_word(&parser.current, "readonly") or
        is_contextual_word(&parser.current, "unique");
    if (is_operator) {
        const next = try parser_module.peek(gpa, parser);
        if (!next.newline_before and is_type_start(next)) {
            try parser_module.advance(gpa, parser);
            return parse_type_operator(gpa, parser);
        }
    }
    if (is_contextual_word(&parser.current, "infer")) {
        const next = try parser_module.peek(gpa, parser);
        if (!next.newline_before and next.kind == .identifier) {
            return parse_infer_type(gpa, parser);
        }
    }
    try parse_postfix_type(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses an `infer` type, `infer`, the name of a type it declares and an optional constraint,
// `extends type`, and erases it. The constraint cannot be a conditional type unless it is in
// brackets. Where a conditional type may stand, a `?` after the constraint makes the `infer`
// type the checked type of a conditional type, `infer U extends number ? 1 : 0`, as TypeScript
// reads it, so the rest of the conditional type is read too.
//
pub fn parse_infer_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(is_contextual_word(&parser.current, "infer"));

    try parser_module.advance(gpa, parser);
    if (tokenizer_module.is_reserved_word(parser.current.keyword)) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "This reserved word cannot name a type.",
        );
    }
    try parser_module.advance(gpa, parser);
    if (parser_module.is_keyword(parser, .extends)) {
        try parser_module.advance(gpa, parser);
        parser.next_type_is_extends_operand = true;
        try parse_type(gpa, parser);
        if (parser.current.kind == .question and !parser.type_is_extends_operand) {
            try parser_module.advance(gpa, parser);
            try parse_type(gpa, parser);
            _ = try parser_module.expect(gpa, parser, .colon, "Expected `:` here.");
            try parse_type(gpa, parser);
        }
    }
    assert(!parser.next_type_is_extends_operand);
}

//
// Returns whether `token` can start a type.
//
pub fn is_type_start(token: *const Token) bool {
    assert(token.location.line >= 1);

    return switch (token.kind) {
        .identifier,
        .left_parenthesis,
        .left_brace,
        .left_bracket,
        .string_literal,
        .numeric_literal,
        .bigint_literal,
        .minus,
        .less,
        .template_full,
        .template_head,
        => true,
        else => false,
    };
}

//
// Parses a postfix type, a primary type followed by `[]` for an array type or `[type]` for an
// indexed access type, any number of times, and erases it. No line break comes before the `[`.
//
pub fn parse_postfix_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.location.line >= 1);

    try parse_primary_type(gpa, parser);
    while (parser.current.kind == .left_bracket and !parser.current.newline_before) {
        try parser_module.advance(gpa, parser);
        if (parser.current.kind != .right_bracket) {
            try parse_type(gpa, parser);
        }
        _ = try parser_module.expect(gpa, parser, .right_bracket, "Expected `]` here.");
    }
    assert(parser.current.kind != .left_bracket or parser.current.newline_before);
}

//
// Parses a primary type and erases it: a parenthesized or function type, a generic function
// type, a constructor type, an object type, a tuple type, a literal type, `typeof` with a name,
// an import type, `void`, `null`, `this`, `true`, `false` or a type reference.
//
pub fn parse_primary_type(gpa: Allocator, parser: *Parser) ParseError!void {
    const token = parser.current;
    assert(token.location.line >= 1);

    switch (token.kind) {
        .left_parenthesis => return parse_parenthesized_type(gpa, parser),
        .left_brace => return parse_object_type(gpa, parser),
        .left_bracket => return parse_tuple_type(gpa, parser),
        .less => return parse_generic_function_type(gpa, parser),
        .string_literal, .numeric_literal, .bigint_literal, .minus => {
            return parse_literal_type(gpa, parser);
        },
        .template_full, .template_head => return parse_template_literal_type(gpa, parser),
        .identifier => {},
        else => return parser_module.fail(parser, token.location, "Expected a type here."),
    }
    if (parser_module.is_keyword(parser, .typeof)) {
        return parse_type_query(gpa, parser);
    }
    if (parser_module.is_keyword(parser, .import)) {
        return parse_import_type(gpa, parser);
    }
    if (parser_module.is_keyword(parser, .new)) {
        return parse_constructor_type(gpa, parser);
    }
    if (is_contextual_word(&parser.current, "abstract")) {
        const next = try parser_module.peek(gpa, parser);
        if (next.keyword == .new and !next.newline_before) {
            return parse_constructor_type(gpa, parser);
        }
    }
    const is_word_type = parser_module.is_keyword(parser, .void) or
        parser_module.is_keyword(parser, .null) or parser_module.is_keyword(parser, .this) or
        parser_module.is_keyword(parser, .true) or parser_module.is_keyword(parser, .false);
    if (is_word_type) {
        try parser_module.advance(gpa, parser);
        assert(parser.previous_end == token.end);
        return;
    }
    try parse_type_reference(gpa, parser);
}

//
// Parses a literal type, a string, a number or a BigInt, the last two with an optional `-`, and
// erases it.
//
pub fn parse_literal_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.location.line >= 1);

    if (parser.current.kind == .string_literal) {
        try parser_module.advance(gpa, parser);
        return;
    }
    _ = try parser_module.eat(gpa, parser, .minus);
    const token = parser.current;
    if (token.kind != .numeric_literal and token.kind != .bigint_literal) {
        return parser_module.fail(parser, token.location, "Expected a number here.");
    }
    try parser_module.advance(gpa, parser);
    assert(parser.previous_end == token.end);
}

//
// Parses a template literal type, such as `${Prefix}_${number}`, and erases it: the parts of the
// template with a type in each substitution. The tokenizer reads the `}` that ends a substitution
// again as the next part of the template.
//
pub fn parse_template_literal_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .template_full or parser.current.kind == .template_head);

    while (parser.current.kind != .template_full and parser.current.kind != .template_tail) {
        try parser_module.advance(gpa, parser);
        try parse_type(gpa, parser);
        if (parser.current.kind != .right_brace) {
            return parser_module.fail(parser, parser.current.location, "Expected `}` here.");
        }
        try parser_module.rescan_template_continuation(gpa, parser);
    }
    try parser_module.advance(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses a type reference, the name of a type such as `string` or `Map` with its type arguments
// if any, and erases it. No line break comes before the `<` of the arguments. The first name may
// be a reserved word, `x: break`, as TypeScript's parseTypeReference reads its name with
// parseIdentifierName: its checker reports that no such type exists, but its compiler erases the
// type and makes the JavaScript.
//
pub fn parse_type_reference(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.location.line >= 1);

    if (parser.current.kind == .identifier and
        tokenizer_module.is_reserved_word(parser.current.keyword))
    {
        try parser_module.advance(gpa, parser);
        while (try parser_module.eat(gpa, parser, .period)) {
            _ = try parser_module.expect(gpa, parser, .identifier, "Expected a name here.");
        }
    } else {
        try parse_type_name(gpa, parser);
    }
    if (parser.current.kind == .less and !parser.current.newline_before) {
        try parse_type_arguments(gpa, parser);
    }
    assert(parser.current.kind != .period);
}

//
// Parses one type reference of an `implements` list or an interface's `extends` list and erases
// it. TypeScript's own parser reads such a reference as an expression with type arguments, so it
// also takes `?.` between the names, as in `implements A?.B`. Its checker reports that as an
// error, but its compiler erases the reference and makes the JavaScript, which node runs, so jsn
// takes the `?.` too.
//
pub fn parse_heritage_type_reference(gpa: Allocator, parser: *Parser) ParseError!void {
    const start = parser.current.end;
    try parse_type_name(gpa, parser);
    while (try parser_module.eat(gpa, parser, .question_period)) {
        _ = try parser_module.expect(gpa, parser, .identifier, "Expected a name here.");
        while (try parser_module.eat(gpa, parser, .period)) {
            _ = try parser_module.expect(gpa, parser, .identifier, "Expected a name here.");
        }
    }
    if (parser.current.kind == .less and !parser.current.newline_before) {
        try parse_type_arguments(gpa, parser);
    }
    assert(parser.previous_end >= start);
}

//
// Parses the name of a type, an identifier that is no reserved word followed by any number of
// `.` and identifier names, such as `Intl.Locale`, and erases it.
//
pub fn parse_type_name(gpa: Allocator, parser: *Parser) ParseError!void {
    const token = parser.current;
    if (token.kind != .identifier) {
        return parser_module.fail(parser, token.location, "Expected a type here.");
    }
    if (tokenizer_module.is_reserved_word(token.keyword)) {
        return parser_module.fail(
            parser,
            token.location,
            "This reserved word cannot name a type.",
        );
    }
    assert(token.text.len > 0);

    try parser_module.advance(gpa, parser);
    while (try parser_module.eat(gpa, parser, .period)) {
        _ = try parser_module.expect(gpa, parser, .identifier, "Expected a name here.");
    }
    assert(parser.previous_end >= token.end);
}

//
// Parses type arguments, types between `<` and `>` separated by `,` with a `,` allowed after the
// last, and erases them.
//
pub fn parse_type_arguments(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .less);

    const start = parser.current.start;
    try parser_module.advance(gpa, parser);
    try parse_type(gpa, parser);
    while (try parser_module.eat(gpa, parser, .comma)) {
        if (is_greater(parser.current.kind)) {
            break;
        }
        try parse_type(gpa, parser);
    }
    try expect_greater(gpa, parser);
    try parser_module.note_erased(gpa, parser, start);
    assert(parser.current.location.line >= 1);
}

//
// Returns whether a token of `kind` starts with `>`, as the end of type arguments does when the
// tokenizer reads it together with what follows, such as `>>` after `Array<Array<T>>`.
//
pub fn is_greater(kind: Token.Kind) bool {
    return switch (kind) {
        .greater,
        .greater_equal,
        .greater_greater,
        .greater_greater_equal,
        .greater_greater_greater,
        .greater_greater_greater_equal,
        => true,
        else => false,
    };
}

//
// Moves past the `>` that ends type arguments. When the tokenizer read it together with more
// characters, such as `>>`, the current token becomes what is left after the first `>`, one
// column on, so the next rule reads the rest. The tokenizer is not touched.
//
pub fn expect_greater(gpa: Allocator, parser: *Parser) ParseError!void {
    const kind = parser.current.kind;
    if (!is_greater(kind)) {
        return parser_module.fail(parser, parser.current.location, "Expected `>` here.");
    }
    if (kind == .greater) {
        try parser_module.advance(gpa, parser);
        return;
    }
    assert(parser.lookahead.items.len == 0 or parser.peeked != null);
    assert(parser.current.end - parser.current.start >= 2);

    const rest: Token.Kind = switch (kind) {
        .greater_equal => .equal,
        .greater_greater => .greater,
        .greater_greater_equal => .greater_equal,
        .greater_greater_greater => .greater_greater,
        else => .greater_greater_equal,
    };
    parser.previous_end = parser.current.start + 1;
    parser.current.kind = rest;
    parser.current.start += 1;
    parser.current.location.column += 1;
    parser.current.newline_before = false;
}

//
// Parses a type query, `typeof` and the name of a value with any type arguments, or `typeof`
// and an import type, and erases it.
//
pub fn parse_type_query(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser_module.is_keyword(parser, .typeof));

    try parser_module.advance(gpa, parser);
    const token = parser.current;
    if (token.kind != .identifier) {
        return parser_module.fail(parser, token.location, "Expected a name here.");
    }
    if (parser_module.is_keyword(parser, .import)) {
        return parse_import_type(gpa, parser);
    }
    try parser_module.advance(gpa, parser);
    while (try parser_module.eat(gpa, parser, .period)) {
        _ = try parser_module.expect(gpa, parser, .identifier, "Expected a name here.");
    }
    if (parser.current.kind == .less and !parser.current.newline_before) {
        try parse_type_arguments(gpa, parser);
    }
    assert(parser.previous_end >= token.end);
}

//
// Parses an import type, `import("module")` with an optional second argument for import
// attributes, as in `import("module", { with: { "resolution-mode": "import" } })`, then any
// number of `.` and names and optional type arguments, and erases it. It names a type a module
// exports, and loads no module: TypeScript erases it with the rest of the type, so jsn reads the
// module path as text and never resolves it. The attributes read as an object type.
//
pub fn parse_import_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser_module.is_keyword(parser, .import));

    const start = parser.current.end;
    try parser_module.advance(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .left_parenthesis, "Expected `(` here.");
    if (parser.current.kind != .string_literal) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "Expected the module's path as a string here.",
        );
    }
    try parser_module.advance(gpa, parser);
    if (try parser_module.eat(gpa, parser, .comma)) {
        if (parser.current.kind != .right_parenthesis) {
            try parse_type(gpa, parser);
            _ = try parser_module.eat(gpa, parser, .comma);
        }
    }
    _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
    while (try parser_module.eat(gpa, parser, .period)) {
        _ = try parser_module.expect(gpa, parser, .identifier, "Expected a name here.");
    }
    if (parser.current.kind == .less and !parser.current.newline_before) {
        try parse_type_arguments(gpa, parser);
    }
    assert(parser.previous_end > start);
}

//
// Parses a parenthesized type, `(type)`, or a function type, signature parameters, `=>` and what
// the function returns, and erases it. Both are read as signature parameters first, and `=>`
// after them makes them a function type's.
//
pub fn parse_parenthesized_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .left_parenthesis);

    const is_type = try parse_signature_parameters(gpa, parser);
    if (parser.current.kind != .arrow) {
        if (is_type) {
            return;
        }
        return parser_module.fail(parser, parser.current.location, "Expected `=>` here.");
    }
    try parser_module.advance(gpa, parser);
    try parse_return_type(gpa, parser);
    assert(parser.current.location.line >= 1);
}

//
// Parses a generic function type, type parameters, signature parameters, `=>` and what the
// function returns, and erases it.
//
pub fn parse_generic_function_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .less);

    try parse_type_declarations.parse_type_parameters(gpa, parser);
    try __parse_function_type_rest(gpa, parser);
    assert(parser.current.location.line >= 1);
}

//
// Parses a constructor type, an optional `abstract`, `new`, optional type parameters, signature
// parameters, `=>` and the type of what the constructor makes, and erases it.
//
pub fn parse_constructor_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .identifier);

    if (is_contextual_word(&parser.current, "abstract")) {
        try parser_module.advance(gpa, parser);
    }
    assert(parser_module.is_keyword(parser, .new));
    try parser_module.advance(gpa, parser);
    if (parser.current.kind == .less) {
        try parse_type_declarations.parse_type_parameters(gpa, parser);
    }
    try __parse_function_type_rest(gpa, parser);
}

//
// Parses the end of a generic function type or a constructor type, from the `(` of its signature
// parameters past the type after `=>`, and erases it.
//
pub fn __parse_function_type_rest(gpa: Allocator, parser: *Parser) ParseError!void {
    if (parser.current.kind != .left_parenthesis) {
        return parser_module.fail(parser, parser.current.location, "Expected `(` here.");
    }
    _ = try parse_signature_parameters(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .arrow, "Expected `=>` here.");
    try parse_return_type(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses the parameters of a signature, between `(` and `)`, and erases them. Each parameter is
// optional modifiers, which skip_signature_modifiers erases, an optional `...`, a name, `this` or
// a pattern, an optional `?`, an optional type annotation and an optional initializer. A pattern reads like an object or tuple type, so each parameter is read as a type.
// Returns whether the parameters could also be a parenthesized type: one type with nothing else.
//
pub fn parse_signature_parameters(gpa: Allocator, parser: *Parser) ParseError!bool {
    assert(parser.current.kind == .left_parenthesis);

    try parser_module.advance(gpa, parser);
    var count: u32 = 0;
    var is_type = true;
    while (parser.current.kind != .right_parenthesis) {
        if (count > 0) {
            _ = try parser_module.expect(gpa, parser, .comma, "Expected `,` or `)` here.");
            is_type = false;
            if (parser.current.kind == .right_parenthesis) {
                break;
            }
        }
        if (!try __parse_signature_parameters_one(gpa, parser)) {
            is_type = false;
        }
        count += 1;
    }
    try parser_module.advance(gpa, parser);
    assert(!is_type or count <= 1);
    return is_type and count == 1;
}

//
// Parses one signature parameter for parse_signature_parameters and returns whether it was a
// type with nothing else, no modifier, `...`, `?` or type annotation.
//
pub fn __parse_signature_parameters_one(gpa: Allocator, parser: *Parser) ParseError!bool {
    assert(parser.current.kind != .right_parenthesis);

    var is_type = true;
    if (try parse_parameter_properties.skip_signature_modifiers(gpa, parser)) {
        is_type = false;
    }
    if (try parser_module.eat(gpa, parser, .ellipsis)) {
        is_type = false;
    }
    try parse_type(gpa, parser);
    if (try parser_module.eat(gpa, parser, .question)) {
        is_type = false;
    }
    if (parser.current.kind == .colon) {
        try parse_type_annotation(gpa, parser);
        is_type = false;
    }
    // TypeScript's parseParameter reads an initializer in a signature too, `(x = 1);` in an
    // interface, and its checker reports it, so the compiler still erases the signature. A type
    // adds no node to the tree, so the nodes the initializer added are taken out again.
    if (try parser_module.eat(gpa, parser, .equal)) {
        const node_count = parser.tree.nodes.items.len;
        const extra_count = parser.tree.extra.items.len;
        const reference_count = parser.references.items.len;
        _ = try parse_operators.parse_assignment_expression(gpa, parser, true);
        parser.tree.nodes.shrinkRetainingCapacity(node_count);
        parser.tree.extra.shrinkRetainingCapacity(extra_count);
        parser.references.shrinkRetainingCapacity(reference_count);
        is_type = false;
    }
    assert(parser.current.kind != .colon);
    return is_type;
}

//
// Parses an object type, type members between `{` and `}`, and erases it. Each member ends with
// `;`, `,` or a line break, and the last needs none.
//
pub fn parse_object_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .left_brace);

    try parser_module.advance(gpa, parser);
    var member_count: u32 = 0;
    while (parser.current.kind != .right_brace) {
        const member_location = parser.current.location;
        const is_mapped = try parse_type_member(gpa, parser);
        member_count += 1;
        if (is_mapped and member_count > 1) {
            return parser_module.fail(
                parser,
                member_location,
                "A mapped type cannot stand beside other members.",
            );
        }
        if (is_mapped) {
            if (!try parser_module.eat(gpa, parser, .semicolon)) {
                _ = try parser_module.eat(gpa, parser, .comma);
            }
            if (parser.current.kind != .right_brace) {
                return parser_module.fail(
                    parser,
                    parser.current.location,
                    "A mapped type cannot stand beside other members.",
                );
            }
            break;
        }
        var ends = try parser_module.eat(gpa, parser, .semicolon);
        if (!ends) {
            ends = try parser_module.eat(gpa, parser, .comma);
        }
        if (!ends and parser.current.kind != .right_brace and !parser.current.newline_before) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Expected `;`, `,` or `}` here.",
            );
        }
    }
    try parser_module.advance(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Returns whether the current token is the `get` or `set` of an accessor signature in an object
// type: a name or a `[` follows it on its line.
//
pub fn __parse_type_member_is_accessor(gpa: Allocator, parser: *Parser) ParseError!bool {
    assert(parser.current.kind != .right_brace);

    if (!is_contextual_word(&parser.current, "get") and
        !is_contextual_word(&parser.current, "set"))
    {
        return false;
    }
    const next = try parser_module.peek(gpa, parser);
    if (next.newline_before) {
        return false;
    }
    return __parse_type_member_is_name(next) or next.kind == .left_bracket;
}

//
// Parses one member of an object type and erases it: an index signature, `[name: type]: type`,
// the one member of a mapped type, `[name in type]: type`, a call signature, a construct
// signature with `new`, a property signature or a method signature. A property or method may be
// `readonly`, its name may be computed, `[name.name]`, and may be followed by `?`. A `get` or
// `set` with a name after it on its line makes a get or set accessor signature,
// `get size(): number`, which must have parameters. Returns whether the member is a mapped
// type's.
//
pub fn parse_type_member(gpa: Allocator, parser: *Parser) ParseError!bool {
    assert(parser.current.kind != .right_brace);

    if (parser.current.kind == .left_parenthesis or parser.current.kind == .less) {
        try parse_call_signature(gpa, parser);
        return false;
    }
    if (parser_module.is_keyword(parser, .new)) {
        const next = try parser_module.peek(gpa, parser);
        if (next.kind == .left_parenthesis or next.kind == .less) {
            try parser_module.advance(gpa, parser);
            try parse_call_signature(gpa, parser);
            return false;
        }
    }
    // A `+` or `-` before `readonly` adds or removes it in a mapped type.
    const has_sign = parser.current.kind == .plus or parser.current.kind == .minus;
    if (has_sign) {
        try parser_module.advance(gpa, parser);
        if (!is_contextual_word(&parser.current, "readonly")) {
            return parser_module.fail(parser, parser.current.location, "Expected `readonly` here.");
        }
    }
    if (is_contextual_word(&parser.current, "readonly")) {
        const next = try parser_module.peek(gpa, parser);
        if (__parse_type_member_is_name(next) or next.kind == .left_bracket) {
            try parser_module.advance(gpa, parser);
        }
    }
    const is_accessor = !has_sign and try __parse_type_member_is_accessor(gpa, parser);
    if (is_accessor) {
        try parser_module.advance(gpa, parser);
    }
    const name_location = parser.current.location;
    var member: BracketMember = .computed_name;
    if (parser.current.kind == .left_bracket) {
        member = try __parse_type_member_bracket(gpa, parser);
    } else if (__parse_type_member_is_name(&parser.current)) {
        try parser_module.advance(gpa, parser);
    } else {
        return parser_module.fail(parser, name_location, "Expected a type member here.");
    }
    if (has_sign and member != .mapped) {
        return parser_module.fail(
            parser,
            name_location,
            "Only a mapped type's member can add or remove `readonly`.",
        );
    }
    if (member != .computed_name) {
        if (is_accessor) {
            return parser_module.fail(parser, name_location, "Expected the accessor's name here.");
        }
        return member == .mapped;
    }
    _ = try parser_module.eat(gpa, parser, .question);
    if (is_accessor and parser.current.kind != .left_parenthesis) {
        return parser_module.fail(parser, parser.current.location, "Expected `(` here.");
    }
    if (parser.current.kind == .left_parenthesis or parser.current.kind == .less) {
        try parse_call_signature(gpa, parser);
        return false;
    }
    if (parser.current.kind == .colon) {
        try parse_type_annotation(gpa, parser);
    }
    assert(parser.current.kind != .colon);
    return false;
}

//
// What a type member that starts with `[` turned out to be, for parse_type_member.
//
pub const BracketMember = enum {
    //
    // An index signature, which __parse_type_member_bracket read whole.
    //
    index_signature,

    //
    // The member of a mapped type, which __parse_type_member_bracket read whole.
    //
    mapped,

    //
    // A computed property name, which __parse_type_member_bracket read up to past its `]`.
    //
    computed_name,
};

//
// Parses a type member that starts with `[` for parse_type_member: an index signature or a
// mapped type's member, whole, or a computed property name up to past its `]`, and erases it. A
// name followed by `:` starts an index signature and a name followed by `in` a mapped type's
// member; otherwise the name, a string, a number or a name with properties, `[Symbol.iterator]`,
// is a computed property name.
//
pub fn __parse_type_member_bracket(gpa: Allocator, parser: *Parser) ParseError!BracketMember {
    assert(parser.current.kind == .left_bracket);

    const next = try parser_module.peek(gpa, parser);
    if (next.kind == .string_literal or next.kind == .numeric_literal) {
        try parser_module.advance(gpa, parser);
        try parser_module.advance(gpa, parser);
        _ = try parser_module.expect(gpa, parser, .right_bracket, "Expected `]` here.");
        return .computed_name;
    }
    if (next.kind != .identifier) {
        return parser_module.fail(parser, next.location, "Expected a name here.");
    }
    try parser_module.advance(gpa, parser);
    const after = try parser_module.peek(gpa, parser);
    if (after.kind == .colon) {
        try parse_index_signature_rest(gpa, parser);
        return .index_signature;
    }
    if (after.kind == .identifier and after.keyword == .in and !after.is_escaped) {
        try parse_mapped_type_member_rest(gpa, parser);
        return .mapped;
    }
    try parse_type_name(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .right_bracket, "Expected `]` here.");
    assert(parser.previous_end > 0);
    return .computed_name;
}

//
// Parses the member of a mapped type after its `[`, from the name of the type parameter it
// declares: `in` and a type, an optional `as` and a type, the `]`, an optional `?` with an
// optional `+` or `-` before it, and an optional type annotation, and erases it.
//
pub fn parse_mapped_type_member_rest(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .identifier);

    if (tokenizer_module.is_reserved_word(parser.current.keyword)) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "This reserved word cannot name a type.",
        );
    }
    try parser_module.advance(gpa, parser);
    assert(parser_module.is_keyword(parser, .in));
    try parser_module.advance(gpa, parser);
    try parse_type(gpa, parser);
    if (is_contextual_word(&parser.current, "as")) {
        try parser_module.advance(gpa, parser);
        try parse_type(gpa, parser);
    }
    _ = try parser_module.expect(gpa, parser, .right_bracket, "Expected `]` here.");
    if (parser.current.kind == .plus or parser.current.kind == .minus) {
        try parser_module.advance(gpa, parser);
        _ = try parser_module.expect(gpa, parser, .question, "Expected `?` here.");
    } else {
        _ = try parser_module.eat(gpa, parser, .question);
    }
    if (parser.current.kind == .colon) {
        try parse_type_annotation(gpa, parser);
    }
    assert(parser.current.kind != .colon);
}

//
// Returns whether `token` can be the name of a property or method signature: an identifier name,
// reserved word or not, a string or a number.
//
pub fn __parse_type_member_is_name(token: *const Token) bool {
    assert(token.location.line >= 1);

    return token.kind == .identifier or token.kind == .string_literal or
        token.kind == .numeric_literal;
}

//
// Parses a call signature, optional type parameters, signature parameters and an optional type
// annotation of what the call returns, and erases it.
//
pub fn parse_call_signature(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .left_parenthesis or parser.current.kind == .less);

    if (parser.current.kind == .less) {
        try parse_type_declarations.parse_type_parameters(gpa, parser);
        if (parser.current.kind != .left_parenthesis) {
            return parser_module.fail(parser, parser.current.location, "Expected `(` here.");
        }
    }
    _ = try parse_signature_parameters(gpa, parser);
    if (parser.current.kind == .colon) {
        try parse_return_type_annotation(gpa, parser);
    }
    assert(parser.current.kind != .colon);
}

//
// Parses an index signature after its `[`, from its name: a type annotation, `]` and a type
// annotation, and erases it. A class's index signature ends here too.
//
pub fn parse_index_signature_rest(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .identifier);

    try parser_module.advance(gpa, parser);
    if (parser.current.kind != .colon) {
        return parser_module.fail(parser, parser.current.location, "Expected `:` here.");
    }
    try parse_type_annotation(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .right_bracket, "Expected `]` here.");
    if (parser.current.kind != .colon) {
        return parser_module.fail(parser, parser.current.location, "Expected `:` here.");
    }
    try parse_type_annotation(gpa, parser);
    assert(parser.current.kind != .colon);
}

//
// Parses a tuple type, elements between `[` and `]` separated by `,` with a `,` allowed after the
// last, and erases it. Each element is an optional `...`, a type and an optional `?`, or with a
// label, a name, an optional `?`, `:` and a type. A label reads like a type, so each element is
// read as a type first.
//
pub fn parse_tuple_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .left_bracket);

    try parser_module.advance(gpa, parser);
    while (parser.current.kind != .right_bracket) {
        _ = try parser_module.eat(gpa, parser, .ellipsis);
        try parse_type(gpa, parser);
        _ = try parser_module.eat(gpa, parser, .question);
        if (parser.current.kind == .colon) {
            try parse_type_annotation(gpa, parser);
        }
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    _ = try parser_module.expect(gpa, parser, .right_bracket, "Expected `,` or `]` here.");
    assert(parser.previous_end > 0);
}

test {
    _ = @import("ts-parse-types.test.zig");
}
