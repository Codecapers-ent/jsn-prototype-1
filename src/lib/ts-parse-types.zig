//
// Parses TypeScript's types, which the program erases: each rule reads a type and adds no node
// for it, so the syntax tree holds only the JavaScript that runs. Each function is one rule of
// the TypeScript grammar in docs/language.md. It is part of the TypeScript parser that
// ts-parser.zig describes.
//

const std = @import("std");
const parser_module = @import("ts-parser.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;

//
// Parses a type annotation, from the `:` to past its type, as after a parameter or the
// parameters of a function, and erases it.
//
pub fn parse_type_annotation(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .colon);

    const node_count = parser.tree.nodes.items.len;
    try parser_module.advance(gpa, parser);
    try parse_type(gpa, parser);
    assert(parser.tree.nodes.items.len == node_count);
}

//
// Parses a type, from its first token to past its last, and erases it. A type is a type
// reference.
//
pub fn parse_type(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.location.line >= 1);

    const node_count = parser.tree.nodes.items.len;
    try parse_type_reference(gpa, parser);
    assert(parser.tree.nodes.items.len == node_count);
}

//
// Parses a type reference, the name of a type such as `string` or `Date`, and erases it. The
// name is an identifier that is no reserved word.
//
pub fn parse_type_reference(gpa: Allocator, parser: *Parser) ParseError!void {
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
    assert(parser.previous_end == token.end);
}

test {
    _ = @import("ts-parse-types.test.zig");
}
