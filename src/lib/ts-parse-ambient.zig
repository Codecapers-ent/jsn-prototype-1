//
// Parses TypeScript's ambient declarations, which describe values that exist elsewhere and which
// the program erases: `declare var x: T;`, `declare function f(): T;`, `declare class C {}`,
// `declare enum E {}`, `declare namespace N {}`, `declare module "m" {}` and `declare global {}`.
// Each rule reads the declaration, declares no name and tells the module request listener
// nothing, and the statement list that holds it puts an empty statement in its place. A class's
// heritage and members are read by parse_class, which leaves their nodes unused. Each function is
// one rule of the TypeScript grammar in docs/language.md. It is part of the TypeScript parser that
// ts-parser.zig describes.
//

const std = @import("std");
const stack_guard = @import("stack-guard.zig");
const parse_classes = @import("ts-parse-classes.zig");
const parse_modules = @import("ts-parse-modules.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_type_declarations = @import("ts-parse-type-declarations.zig");
const parse_types = @import("ts-parse-types.zig");
const parser_module = @import("ts-parser.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const is_contextual_word = parse_types.is_contextual_word;
const Allocator = std.mem.Allocator;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const Token = tokenizer_module.Token;

//
// The words that can follow `declare` to start an ambient declaration.
//
const declaration_words = [_][]const u8{
    "var",       "let",    "const",     "function", "class", "abstract", "enum",
    "namespace", "module", "interface", "type",     "global",
};

//
// Returns whether the current token is the `declare` of an ambient declaration: an unescaped
// `declare` followed on the same line by a word that starts a declaration. `declare` alone is an
// ordinary name, as in `declare = 1`. It peeks, so the caller calls it only where the current
// token is a name, after which no regular expression can start.
//
pub fn is_ambient_declaration_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!is_contextual_word(&parser.current, "declare")) {
        return false;
    }
    assert(parser.current.kind == .identifier);

    const next = try parser_module.peek(gpa, parser);
    if (next.newline_before) {
        return false;
    }
    return is_declaration_word(next);
}

//
// Returns whether `token` is a word that starts an ambient declaration after `declare`.
//
pub fn is_declaration_word(token: *const Token) bool {
    if (token.kind != .identifier or token.is_escaped) {
        return false;
    }
    for (declaration_words) |word| {
        if (is_contextual_word(token, word)) {
            return true;
        }
    }
    assert(token.kind == .identifier);
    return false;
}

//
// Parses an ambient declaration from its `declare`, the current token, which
// is_ambient_declaration_start accepted, and erases it. Returns whether it declares a value, as
// parse_ambient_element does.
//
pub fn parse_ambient_declaration(gpa: Allocator, parser: *Parser) ParseError!bool {
    assert(is_contextual_word(&parser.current, "declare"));

    const start = parser.current.start;
    try parser_module.advance(gpa, parser);
    const declares_value = try parse_ambient_element(gpa, parser);
    try parser_module.note_erased(gpa, parser, start);
    return declares_value;
}

//
// Parses the declaration that follows `declare`, or that stands in an ambient namespace or module,
// and erases it: a variable, function, class, enum, namespace, module or global declaration, an
// interface or a type alias. Returns whether it declares a value: a variable, function, class or
// enum, or a namespace, module or global whose body declares one. TypeScript counts such a
// declaration as instantiating the namespace that holds it, as its getModuleInstanceState does,
// so that namespace still gets its object. jsn reads one file at a time, as transpileModule does,
// so a `const enum` counts too.
//
pub fn parse_ambient_element(gpa: Allocator, parser: *Parser) ParseError!bool {
    try stack_guard.check(parser.current.location);
    const token = &parser.current;
    if (parser_module.is_keyword(parser, .@"const")) {
        const next = try parser_module.peek(gpa, parser);
        if (is_contextual_word(next, "enum")) {
            try parse_ambient_enum_declaration(gpa, parser);
            return true;
        }
    }
    const is_variable = parser_module.is_keyword(parser, .@"var") or
        parser_module.is_keyword(parser, .let) or parser_module.is_keyword(parser, .@"const");
    if (is_variable) {
        try parse_ambient_variable_declaration(gpa, parser);
        return true;
    }
    if (parser_module.is_keyword(parser, .function)) {
        try parse_ambient_function_declaration(gpa, parser);
        return true;
    }
    if (parser_module.is_keyword(parser, .class) or is_contextual_word(token, "abstract")) {
        try parse_ambient_class_declaration(gpa, parser);
        return true;
    }
    if (is_contextual_word(token, "enum")) {
        try parse_ambient_enum_declaration(gpa, parser);
        return true;
    }
    if (is_contextual_word(token, "namespace") or is_contextual_word(token, "module")) {
        return parse_ambient_module_declaration(gpa, parser);
    }
    if (is_contextual_word(token, "global")) {
        try parser_module.advance(gpa, parser);
        return parse_ambient_module_body(gpa, parser);
    }
    if (token.kind == .identifier) {
        if (try parse_type_declarations.is_type_declaration_start(gpa, parser)) {
            try parse_type_declarations.parse_type_declaration(gpa, parser);
            return false;
        }
    }
    return parser_module.fail(parser, token.location, "Expected a declaration here.");
}

//
// Parses an ambient variable declaration, `var`, `let` or `const` and a list of names or binding
// patterns, each with an optional type annotation and an optional `=` and a string or a number,
// then the `;`, and erases it. TypeScript reports a binding pattern here as an error but emits
// nothing for it, as for any ambient declaration.
//
pub fn parse_ambient_variable_declaration(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .identifier);

    try parser_module.advance(gpa, parser);
    while (true) {
        try parse_ambient_binding_target(gpa, parser);
        if (parser.current.kind == .colon) {
            try parse_types.parse_type_annotation(gpa, parser);
        }
        if (try parser_module.eat(gpa, parser, .equal)) {
            try parse_types.parse_literal_type(gpa, parser);
        }
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    try parser_module.consume_semicolon(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses what an ambient variable binds, a name or an array or object binding pattern, and
// erases it.
//
pub fn parse_ambient_binding_target(gpa: Allocator, parser: *Parser) ParseError!void {
    try stack_guard.check(parser.current.location);
    assert(parser.current.location.line >= 1);

    switch (parser.current.kind) {
        .left_bracket => try parse_ambient_array_pattern(gpa, parser),
        .left_brace => try parse_ambient_object_pattern(gpa, parser),
        else => try __parse_ambient_name(gpa, parser),
    }
    assert(parser.previous_end > 0);
}

//
// Parses an array binding pattern of an ambient variable, `[a, , ...rest]`, and erases it.
//
pub fn parse_ambient_array_pattern(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .left_bracket);

    try parser_module.advance(gpa, parser);
    while (parser.current.kind != .right_bracket) {
        if (try parser_module.eat(gpa, parser, .comma)) {
            continue;
        }
        _ = try parser_module.eat(gpa, parser, .ellipsis);
        try parse_ambient_binding_target(gpa, parser);
        if (parser.current.kind != .right_bracket) {
            _ = try parser_module.expect(gpa, parser, .comma, "Expected `,` or `]` here.");
        }
    }
    try parser_module.advance(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses an object binding pattern of an ambient variable, `{ a, b: c, ...rest }`, and erases
// it. A property's name is an identifier name, a string or a number, and a name that stands
// alone must be an identifier.
//
pub fn parse_ambient_object_pattern(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .left_brace);

    try parser_module.advance(gpa, parser);
    while (parser.current.kind != .right_brace) {
        if (try parser_module.eat(gpa, parser, .ellipsis)) {
            try __parse_ambient_name(gpa, parser);
        } else {
            try __parse_ambient_object_pattern_property(gpa, parser);
        }
        if (parser.current.kind != .right_brace) {
            _ = try parser_module.expect(gpa, parser, .comma, "Expected `,` or `}` here.");
        }
    }
    try parser_module.advance(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses one property of an ambient object binding pattern, a name with `:` and what it binds,
// or a name alone, and erases it.
//
pub fn __parse_ambient_object_pattern_property(
    gpa: Allocator,
    parser: *Parser,
) ParseError!void {
    assert(parser.current.kind != .right_brace);

    const token = parser.current;
    const is_name = token.kind == .identifier or token.kind == .string_literal or
        token.kind == .numeric_literal;
    if (!is_name) {
        return parser_module.fail(parser, token.location, "Expected a property name here.");
    }
    const next = try parser_module.peek(gpa, parser);
    if (next.kind != .colon) {
        try __parse_ambient_name(gpa, parser);
        return;
    }
    try parser_module.advance(gpa, parser);
    try parser_module.advance(gpa, parser);
    try parse_ambient_binding_target(gpa, parser);
}

//
// Reads the name of an ambient declaration, a name that is no reserved word.
//
pub fn __parse_ambient_name(gpa: Allocator, parser: *Parser) ParseError!void {
    const token = parser.current;
    if (token.kind != .identifier) {
        return parser_module.fail(parser, token.location, "Expected a name here.");
    }
    if (tokenizer_module.is_reserved_word(token.keyword)) {
        return parser_module.fail(
            parser,
            token.location,
            "This reserved word cannot name a declaration.",
        );
    }
    try parser_module.advance(gpa, parser);
    assert(parser.previous_end == token.end);
}

//
// Parses an ambient function declaration, `function`, its name, type parameters, parameters, an
// optional return type and the `;`, and erases it. It has no body.
//
pub fn parse_ambient_function_declaration(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser_module.is_keyword(parser, .function));

    try parser_module.advance(gpa, parser);
    try __parse_ambient_name(gpa, parser);
    if (parser.current.kind != .left_parenthesis and parser.current.kind != .less) {
        return parser_module.fail(parser, parser.current.location, "Expected `(` here.");
    }
    try parse_types.parse_call_signature(gpa, parser);
    if (parser.current.kind == .left_brace) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "An ambient function cannot have a body.",
        );
    }
    try parser_module.consume_semicolon(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses an ambient class declaration, an optional `abstract`, then `class` and the rest of a
// class, which parse_class reads without declaring its name, and erases it.
//
pub fn parse_ambient_class_declaration(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .identifier);

    if (is_contextual_word(&parser.current, "abstract")) {
        try parser_module.advance(gpa, parser);
        if (!parser_module.is_keyword(parser, .class)) {
            return parser_module.fail(parser, parser.current.location, "Expected `class` here.");
        }
    }
    _ = try parse_classes.parse_class(gpa, parser, .ambient);
    assert(parser.previous_end > 0);
}

//
// Parses an ambient enum declaration, an optional `const`, `enum`, its name and its members
// between `{` and `}`, each a name or a string with an optional `=` and an expression, separated
// by `,` with a `,` allowed after the last, and erases it.
//
pub fn parse_ambient_enum_declaration(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .identifier);

    _ = try parser_module.eat_keyword(gpa, parser, .@"const");
    assert(is_contextual_word(&parser.current, "enum"));
    try parser_module.advance(gpa, parser);
    try __parse_ambient_name(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .left_brace, "Expected `{` here.");
    while (parser.current.kind != .right_brace) {
        const kind = parser.current.kind;
        if (kind != .identifier and kind != .string_literal) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Expected an enum member here.",
            );
        }
        try parser_module.advance(gpa, parser);
        if (try parser_module.eat(gpa, parser, .equal)) {
            _ = try parse_operators.parse_assignment_expression(gpa, parser, true);
        }
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    _ = try parser_module.expect(gpa, parser, .right_brace, "Expected `,` or `}` here.");
    assert(parser.previous_end > 0);
}

//
// Parses an ambient namespace or module declaration, `namespace` or `module` and a name with any
// number of `.` and names, then its body, or `module` and a string with a body or a `;`, and
// erases it. Returns whether its body declares a value.
//
pub fn parse_ambient_module_declaration(gpa: Allocator, parser: *Parser) ParseError!bool {
    assert(parser.current.kind == .identifier);

    const is_module = is_contextual_word(&parser.current, "module");
    try parser_module.advance(gpa, parser);
    if (is_module and parser.current.kind == .string_literal) {
        try parser_module.advance(gpa, parser);
        if (parser.current.kind != .left_brace) {
            try parser_module.consume_semicolon(gpa, parser);
            return false;
        }
        return parse_ambient_module_body(gpa, parser);
    }
    try __parse_ambient_name(gpa, parser);
    while (try parser_module.eat(gpa, parser, .period)) {
        _ = try parser_module.expect(gpa, parser, .identifier, "Expected a name here.");
    }
    const declares_value = try parse_ambient_module_body(gpa, parser);
    assert(parser.previous_end > 0);
    return declares_value;
}

//
// Parses the body of an ambient namespace, module or global declaration, its elements between
// `{` and `}`, and erases it. Returns whether any element declares a value.
//
pub fn parse_ambient_module_body(gpa: Allocator, parser: *Parser) ParseError!bool {
    try stack_guard.check(parser.current.location);
    if (parser.current.kind != .left_brace) {
        return parser_module.fail(parser, parser.current.location, "Expected `{` here.");
    }
    try parser_module.advance(gpa, parser);
    var declares_value = false;
    while (parser.current.kind != .right_brace) {
        if (parser.current.kind == .end_of_file) {
            return parser_module.fail(parser, parser.current.location, "Expected `}` here.");
        }
        if (try parser_module.eat(gpa, parser, .semicolon)) {
            continue;
        }
        if (try parse_ambient_module_element(gpa, parser)) {
            declares_value = true;
        }
    }
    try parser_module.advance(gpa, parser);
    assert(parser.previous_end > 0);
    return declares_value;
}

//
// Parses one element of an ambient namespace or module body and erases it: an import, an export
// of names, `export =` or `export as namespace`, or a declaration with an optional `export`,
// `default` and `declare` before it. Returns whether it declares a value; an import or an export
// that is no declaration declares none.
//
pub fn parse_ambient_module_element(gpa: Allocator, parser: *Parser) ParseError!bool {
    assert(parser.current.kind != .right_brace);

    if (parser_module.is_keyword(parser, .import)) {
        try parse_ambient_import(gpa, parser);
        return false;
    }
    if (try parser_module.eat_keyword(gpa, parser, .@"export")) {
        if (try __parse_ambient_module_element_export(gpa, parser)) {
            return false;
        }
    }
    if (try is_ambient_declaration_start(gpa, parser)) {
        try parser_module.advance(gpa, parser);
    }
    const declares_value = try parse_ambient_element(gpa, parser);
    assert(parser.previous_end > 0);
    return declares_value;
}

//
// Parses what follows `export` in an ambient namespace or module body when it is no declaration,
// for parse_ambient_module_element: `= name;`, `as namespace name;`, `* from "m";`, names between
// `{` and `}` with an optional `from`, or `default` and a name, and erases it. Returns whether it
// read one; otherwise it moved past `default` if there was one, and a declaration follows.
//
pub fn __parse_ambient_module_element_export(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (try parser_module.eat(gpa, parser, .equal)) {
        try parse_types.parse_type_name(gpa, parser);
        try parser_module.consume_semicolon(gpa, parser);
        return true;
    }
    if (parser.current.kind == .left_brace or parser.current.kind == .star) {
        try parse_modules.__parse_export_declaration_type_only(gpa, parser);
        return true;
    }
    if (parser_module.is_keyword(parser, .as)) {
        try parser_module.advance(gpa, parser);
        if (!is_contextual_word(&parser.current, "namespace")) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "Expected `namespace` here.",
            );
        }
        try parser_module.advance(gpa, parser);
        try __parse_ambient_name(gpa, parser);
        try parser_module.consume_semicolon(gpa, parser);
        return true;
    }
    if (try parser_module.eat_keyword(gpa, parser, .default)) {
        const token = &parser.current;
        const is_declaration = parser_module.is_keyword(parser, .function) or
            parser_module.is_keyword(parser, .class) or
            is_contextual_word(token, "abstract") or
            parser_module.is_keyword(parser, .interface);
        if (!is_declaration) {
            try parse_types.parse_type_name(gpa, parser);
            try parser_module.consume_semicolon(gpa, parser);
            return true;
        }
    }
    assert(parser.current.location.line >= 1);
    return false;
}

//
// Parses an import in an ambient namespace or module body from its `import` and erases it:
// `import name = require("m");`, `import name = A.B;`, `import "m";` or an import of bindings.
// It declares no name and tells the module request listener nothing.
//
pub fn parse_ambient_import(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser_module.is_keyword(parser, .import));

    try parser_module.advance(gpa, parser);
    if (parser.current.kind == .string_literal) {
        try parser_module.advance(gpa, parser);
        return parser_module.consume_semicolon(gpa, parser);
    }
    if (parser.current.kind == .identifier) {
        const next = try parser_module.peek(gpa, parser);
        if (next.kind == .equal) {
            try __parse_ambient_name(gpa, parser);
            try parser_module.advance(gpa, parser);
            try __parse_ambient_import_target(gpa, parser);
            return parser_module.consume_semicolon(gpa, parser);
        }
    }
    try parse_modules.__parse_import_declaration_type_only(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses what an import alias in an ambient body names, after its `=`: `require("m")` or a name
// with any number of `.` and names, and erases it.
//
pub fn __parse_ambient_import_target(gpa: Allocator, parser: *Parser) ParseError!void {
    if (is_contextual_word(&parser.current, "require")) {
        const next = try parser_module.peek(gpa, parser);
        if (next.kind == .left_parenthesis) {
            try parser_module.advance(gpa, parser);
            try parser_module.advance(gpa, parser);
            try parse_modules.skip_module_specifier(gpa, parser);
            _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)` here.");
            return;
        }
    }
    try parse_types.parse_type_name(gpa, parser);
    assert(parser.previous_end > 0);
}

test {
    _ = @import("ts-parse-ambient.test.zig");
}
