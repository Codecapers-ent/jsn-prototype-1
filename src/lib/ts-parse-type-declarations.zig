//
// Parses TypeScript's type declarations, an interface or a type alias, which the program erases:
// each rule reads the declaration and adds no node for it, and the statement list that holds it
// puts an empty statement in its place. Each function is one rule of the TypeScript grammar in
// docs/language.md. It is part of the TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const parse_types = @import("ts-parse-types.zig");
const parser_module = @import("ts-parser.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;

//
// Returns whether the current token starts an interface or a type alias: `interface` or `type`
// followed on the same line by a name that is no reserved word. `type` alone is an ordinary
// name, as in `type = 1`. It peeks, so the caller calls it only where the current token is a
// name, after which no regular expression can start.
//
pub fn is_type_declaration_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    const is_interface = parser_module.is_keyword(parser, .interface);
    if (!is_interface and !parse_types.is_contextual_word(&parser.current, "type")) {
        return false;
    }
    assert(parser.current.kind == .identifier);

    const next = try parser_module.peek(gpa, parser);
    if (next.kind != .identifier or next.newline_before) {
        return false;
    }
    return !tokenizer_module.is_reserved_word(next.keyword);
}

//
// Parses an interface or a type alias from its first word, the current token, which
// is_type_declaration_start accepted, and erases it.
//
pub fn parse_type_declaration(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .identifier);

    const node_count = parser.tree.nodes.items.len;
    const start = parser.current.start;
    if (parser_module.is_keyword(parser, .interface)) {
        try parse_interface_declaration(gpa, parser);
    } else {
        try parse_type_alias_declaration(gpa, parser);
    }
    try parser_module.note_erased(gpa, parser, start);
    assert(parser.tree.nodes.items.len == node_count);
}

//
// Parses an interface declaration, `interface`, its name, type parameters, an `extends` list of
// type references and its body, an object type, and erases it.
//
pub fn parse_interface_declaration(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser_module.is_keyword(parser, .interface));

    try parser_module.advance(gpa, parser);
    try __parse_type_declaration_name(gpa, parser);
    if (try parser_module.eat_keyword(gpa, parser, .extends)) {
        try parse_types.parse_heritage_type_reference(gpa, parser);
        while (try parser_module.eat(gpa, parser, .comma)) {
            try parse_types.parse_heritage_type_reference(gpa, parser);
        }
    }
    if (parser.current.kind != .left_brace) {
        return parser_module.fail(parser, parser.current.location, "Expected `{` here.");
    }
    try parse_types.parse_object_type(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses a type alias declaration, `type`, its name, type parameters, `=`, a type and the `;`
// that ends it, and erases it.
//
pub fn parse_type_alias_declaration(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parse_types.is_contextual_word(&parser.current, "type"));

    try parser_module.advance(gpa, parser);
    try __parse_type_declaration_name(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .equal, "Expected `=` here.");
    try parse_types.parse_type(gpa, parser);
    try parser_module.consume_semicolon(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses the name of an interface or type alias for parse_type_declaration's rules, and its
// type parameters if `<` follows.
//
pub fn __parse_type_declaration_name(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .identifier);
    assert(!tokenizer_module.is_reserved_word(parser.current.keyword));

    try parser_module.advance(gpa, parser);
    if (parser.current.kind == .less) {
        try parse_type_parameters(gpa, parser);
    }
}

//
// Parses type parameters, type parameters between `<` and `>` separated by `,` with a `,` allowed
// after the last, and erases them.
//
pub fn parse_type_parameters(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .less);

    const start = parser.current.start;
    try parser_module.advance(gpa, parser);
    try parse_type_parameter(gpa, parser);
    while (try parser_module.eat(gpa, parser, .comma)) {
        if (parser.current.kind == .greater) {
            break;
        }
        try parse_type_parameter(gpa, parser);
    }
    _ = try parser_module.expect(gpa, parser, .greater, "Expected `,` or `>` here.");
    try parser_module.note_erased(gpa, parser, start);
}

//
// Parses one type parameter, an optional `const`, a name that is no reserved word, an optional
// constraint after `extends` and an optional default after `=`, and erases it.
//
pub fn parse_type_parameter(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.location.line >= 1);

    if (parser_module.is_keyword(parser, .@"const")) {
        try parser_module.advance(gpa, parser);
    }
    const token = parser.current;
    if (token.kind != .identifier or tokenizer_module.is_reserved_word(token.keyword)) {
        return parser_module.fail(parser, token.location, "Expected a type parameter here.");
    }
    try parser_module.advance(gpa, parser);
    if (try parser_module.eat_keyword(gpa, parser, .extends)) {
        try parse_types.parse_type(gpa, parser);
    }
    if (try parser_module.eat(gpa, parser, .equal)) {
        try parse_types.parse_type(gpa, parser);
    }
    assert(parser.previous_end >= token.end);
}

//
// Parses the `<`, a type and the `>` of a type assertion, `<T>value`, or the type parameters of a
// generic arrow function, `<T>(a: T) => a`, which read alike up to the `>`: a cover grammar, which
// works because the parser erases both. Each entry is a type, which is also how a type
// parameter's name reads, with an optional `const` before it and an optional constraint and
// default after it. Returns whether what it read can only be type parameters: more than one
// entry, a trailing `,`, a `const`, a constraint or a default. An entry is read as the type
// after a conditional type's `extends`, so its own `extends` starts a constraint, and a type
// assertion to a conditional type needs its type in brackets: `<(A extends B ? C : D)>value`.
//
pub fn parse_type_assertion_or_type_parameters(gpa: Allocator, parser: *Parser) ParseError!bool {
    assert(parser.current.kind == .less);

    const start = parser.current.start;
    try parser_module.advance(gpa, parser);
    var is_type_parameters = false;
    while (true) {
        if (try parser_module.eat_keyword(gpa, parser, .@"const")) {
            is_type_parameters = true;
        }
        parser.next_type_is_extends_operand = true;
        try parse_types.parse_type(gpa, parser);
        if (try parser_module.eat_keyword(gpa, parser, .extends)) {
            try parse_types.parse_type(gpa, parser);
            is_type_parameters = true;
        }
        if (try parser_module.eat(gpa, parser, .equal)) {
            try parse_types.parse_type(gpa, parser);
            is_type_parameters = true;
        }
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
        is_type_parameters = true;
        if (parser.current.kind == .greater) {
            break;
        }
    }
    try parse_types.expect_greater(gpa, parser);
    try parser_module.note_erased(gpa, parser, start);
    return is_type_parameters;
}

test {
    _ = @import("ts-parse-type-declarations.test.zig");
}
