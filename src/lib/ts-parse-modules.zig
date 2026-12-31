//
// Parses import and export declarations, which stand only at the top level of a module. It declares
// each imported name in the module scope, notes each exported name so an export name is never used
// twice, and passes each module specifier to the parser's module request listener while it is the
// current token, so the compiler can start loading that module at once. It is part of the
// TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const commonjs = @import("commonjs.zig");
const parse_ambient = @import("ts-parse-ambient.zig");
const parse_classes = @import("ts-parse-classes.zig");
const parse_decorators = @import("ts-parse-decorators.zig");
const parse_elision = @import("ts-parse-elision.zig");
const parse_enums = @import("ts-parse-enums.zig");
const parse_functions = @import("ts-parse-functions.zig");
const parse_namespaces = @import("ts-parse-namespaces.zig");
const parse_import_aliases = @import("ts-parse-import-aliases.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_statements = @import("ts-parse-statements.zig");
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

//
// Parses an import declaration from its `import`, the current token: a default binding, a
// namespace binding, named bindings or none, the module specifier, its attributes and the `;`.
// TypeScript erases a type-only import, `import type ...`, and one whose named bindings are all
// marked `type`, as in `import { type A } from "m"`: an empty statement takes its place and the
// module is never loaded.
//
pub fn parse_import_declaration(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .import));

    parser.elision.has_module_syntax = true;
    try parser_module.advance(gpa, parser);
    if (try is_type_only_start(gpa, parser)) {
        try parser_module.advance(gpa, parser);
        try __parse_import_declaration_type_only(gpa, parser);
        return parser_module.add_node(gpa, parser, location, .empty_statement);
    }
    const bindings_start: u32 = @intCast(parser.elision.import_bindings.items.len);
    const start = parser_module.begin_list(parser);
    var is_erased = false;
    var is_source_phase = false;
    if (parser.current.kind != .string_literal) {
        switch (try __parse_import_source_binding(gpa, parser)) {
            .not_source => is_erased = try __parse_import_declaration_clause(gpa, parser),
            .source_phase => is_source_phase = true,
            .default_source => {},
        }
        _ = try parser_module.expect_keyword(gpa, parser, .from, "Expected `from` here.");
    }
    if (is_erased) {
        _ = try parser_module.finish_list(gpa, parser, start);
        try skip_module_specifier(gpa, parser);
        _ = try parse_import_attributes(gpa, parser);
        try parser_module.consume_semicolon(gpa, parser);
        return parser_module.add_node(gpa, parser, location, .empty_statement);
    }
    const specifier_location = parser.current.location;
    const source = try parse_module_specifier(gpa, parser);
    const specifiers = try parser_module.finish_list(gpa, parser, start);
    const attributes = try parse_import_attributes(gpa, parser);
    try note_module_request(gpa, parser, source, attributes);
    try parser_module.consume_semicolon(gpa, parser);
    const node = try parser_module.add_node(gpa, parser, location, .{
        .import_declaration = .{
            .specifiers = specifiers,
            .source = source,
            .attributes = attributes,
            .is_source_phase = is_source_phase,
        },
    });
    try parse_elision.note_import_declaration(gpa, parser, node, specifier_location, bindings_start);
    return node;
}

//
// Erases the import or export of types at the current token, an `import` or `export` at the top
// level of a CommonJS module's code, and returns the empty statement that takes its place:
// `import type ... from "m"`, `export type { A }`, `export type A = ...`, `export interface` and
// `export declare`. Node.js takes these out of a CommonJS TypeScript file and still runs it as
// CommonJS, since no import or export is left. Returns null, with nothing read, for any other
// import or export, which only an ES module may have. parse_function_body calls it in the
// function the compiler wraps a CommonJS module in, and nowhere else.
//
pub fn parse_commonjs_type_declaration(gpa: Allocator, parser: *Parser) ParseError!?NodeIndex {
    assert(parser.commonjs_body != null);

    const is_import = parser_module.is_keyword(parser, .import);
    if (!is_import and !parser_module.is_keyword(parser, .@"export")) {
        return null;
    }
    const word = try parser_module.peek_at(gpa, parser, 1);
    if (is_import) {
        if (!parse_types.is_contextual_word(&word, "type")) {
            return null;
        }
        // `import type from "m"` imports a value named `type`, and `import type = a.b` declares an
        // import alias, so only what is_type_only_start takes for a type-only import counts here.
        const next = try parser_module.peek_at(gpa, parser, 2);
        const is_binding = next.kind == .identifier and
            (next.is_escaped or (next.keyword != .from and next.keyword != .as));
        if (next.kind != .left_brace and next.kind != .star and !is_binding) {
            return null;
        }
    } else if (!parse_types.is_contextual_word(&word, "type") and
        !parse_types.is_contextual_word(&word, "interface") and
        !parse_types.is_contextual_word(&word, "declare"))
    {
        return null;
    }
    // The module stays a CommonJS module, so its import aliases are kept or left out as one's.
    const has_module_syntax = parser.elision.has_module_syntax;
    defer parser.elision.has_module_syntax = has_module_syntax;
    const statement = if (is_import)
        try parse_import_declaration(gpa, parser)
    else
        try parse_export_declaration(gpa, parser);
    assert(syntax_tree.node_at(parser.tree, statement).data == .empty_statement);
    return statement;
}

//
// Returns whether the current token is the `type` that makes an import, an export or one named
// binding of either type-only: an unescaped `type` followed by `{`, `*`, a string or a name other
// than `from` and `as`. `import type from "m"` imports a default binding named `type`, and
// `{ type as b }` a binding named `type`.
//
pub fn is_type_only_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!parse_types.is_contextual_word(&parser.current, "type")) {
        return false;
    }
    const next = try parser_module.peek(gpa, parser);
    if (next.kind == .left_brace or next.kind == .star or next.kind == .string_literal) {
        return true;
    }
    const is_word = next.kind == .identifier and next.is_escaped == false;
    const is_from_or_as = is_word and (next.keyword == .from or next.keyword == .as);
    assert(parser.current.kind == .identifier);
    return next.kind == .identifier and !is_from_or_as;
}

//
// Parses the rest of a type-only import after its `type`, which TypeScript erases: a default
// binding, `* as` and a name or named bindings, `from`, the module specifier, its attributes and
// the `;`. It declares no name and tells the module request listener nothing.
//
pub fn __parse_import_declaration_type_only(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.location.line >= 1);

    if (parser.current.kind == .star) {
        try parser_module.advance(gpa, parser);
        _ = try parser_module.expect_keyword(gpa, parser, .as, "Expected `as` here.");
        _ = try parser_module.expect(gpa, parser, .identifier, "Expected a name here.");
    } else if (parser.current.kind == .left_brace) {
        try skip_type_only_specifiers(gpa, parser);
    } else {
        _ = try parser_module.expect(gpa, parser, .identifier, "Expected a name here.");
    }
    _ = try parser_module.expect_keyword(gpa, parser, .from, "Expected `from` here.");
    try skip_module_specifier(gpa, parser);
    _ = try parse_import_attributes(gpa, parser);
    try parser_module.consume_semicolon(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Reads the names between `{` and `}` of a type-only import or export, each a name or a string
// with an optional `as` and a name or a string, and erases them.
//
pub fn skip_type_only_specifiers(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .left_brace);

    try parser_module.advance(gpa, parser);
    while (parser.current.kind != .right_brace) {
        try skip_module_export_name(gpa, parser);
        if (try parser_module.eat_keyword(gpa, parser, .as)) {
            try skip_module_export_name(gpa, parser);
        }
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    _ = try parser_module.expect(gpa, parser, .right_brace, "Expected `,` or `}` here.");
    assert(parser.previous_end > 0);
}

//
// Reads one name of a type-only import or export specifier, an identifier name or a string, and
// erases it.
//
pub fn skip_module_export_name(gpa: Allocator, parser: *Parser) ParseError!void {
    const location = parser.current.location;
    if (parser.current.kind != .identifier and parser.current.kind != .string_literal) {
        return parser_module.fail(parser, location, "Expected a name or a string here.");
    }
    try parser_module.advance(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Reads the module specifier of an erased import or export, a string, without telling the module
// request listener, so the module is never loaded.
//
pub fn skip_module_specifier(gpa: Allocator, parser: *Parser) ParseError!void {
    const location = parser.current.location;
    if (parser.current.kind != .string_literal) {
        return parser_module.fail(parser, location, "Expected the module's path as a string here.");
    }
    try parser_module.advance(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses the bindings of an import declaration up to its `from`, pushing each specifier onto the
// scratch stack and declaring each name it binds, for parse_import_declaration. A named binding
// marked `type` is erased. Returns whether the whole import is erased: it has named bindings,
// every one marked `type`, and no default or namespace binding.
//
pub fn __parse_import_declaration_clause(gpa: Allocator, parser: *Parser) ParseError!bool {
    const list_start = parser.scratch.items.len;

    if (parser.current.kind == .identifier) {
        const location = parser.current.location;
        const local = try parse_imported_binding(gpa, parser);
        const specifier = try parser_module.add_node(gpa, parser, location, .{
            .import_default_specifier = local,
        });
        try parser_module.push_list_item(gpa, parser, specifier);
        if (!try parser_module.eat(gpa, parser, .comma)) {
            return false;
        }
    }
    if (parser.current.kind == .star) {
        const location = parser.current.location;
        try parser_module.advance(gpa, parser);
        _ = try parser_module.expect_keyword(gpa, parser, .as, "Expected `as` here.");
        const local = try parse_imported_binding(gpa, parser);
        const specifier = try parser_module.add_node(gpa, parser, location, .{
            .import_namespace_specifier = local,
        });
        try parser_module.push_list_item(gpa, parser, specifier);
        return false;
    }
    if (parser.current.kind != .left_brace) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "Expected a name, `*` or `{` here.",
        );
    }
    const has_default = parser.scratch.items.len > list_start;
    var type_only_count: u32 = 0;
    try parser_module.advance(gpa, parser);
    while (parser.current.kind != .right_brace) {
        if (try parse_import_specifier(gpa, parser)) |specifier| {
            try parser_module.push_list_item(gpa, parser, specifier);
        } else {
            type_only_count += 1;
        }
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    _ = try parser_module.expect(gpa, parser, .right_brace, "Expected `,` or `}` here.");
    assert(parser.scratch.items.len >= list_start);
    return type_only_count > 0 and !has_default and parser.scratch.items.len == list_start;
}

//
// What __parse_import_source_binding read at the start of an import's bindings.
//
pub const ImportSourceBinding = enum {
    //
    // The bindings do not start with `source`, or the `source` starts ordinary bindings, such as
    // `import source, { a } from "m"`, and nothing was read.
    //
    not_source,

    //
    // A source phase import, `import source name from "m"`: the binding was read and declared,
    // and the `from` is next.
    //
    source_phase,

    //
    // An ordinary default import named `source`, `import source from "m"`: the binding was read
    // and declared, and the `from` is next.
    //
    default_source,
};

//
// Reads a source phase import's binding, `import source name from "m"`, when the bindings of an
// import start with `source`, pushing its ImportDefaultSpecifier onto the scratch stack and
// declaring the name. `source` followed by `from` is a default import named `source`, unless a
// second `from` follows, which makes the first one the name of a source phase import: `import
// source from from "m"`. One token of lookahead tells them apart, since the name, `from`, is the
// token after `source` either way.
//
pub fn __parse_import_source_binding(gpa: Allocator, parser: *Parser) ParseError!ImportSourceBinding {
    if (!parser_module.is_keyword(parser, .source)) {
        return .not_source;
    }
    const location = parser.current.location;
    const after = try parser_module.peek(gpa, parser);
    if (after.kind != .identifier) {
        return .not_source;
    }
    if (after.keyword == .from and !after.is_escaped) {
        try parser_module.advance(gpa, parser);
        const next = try parser_module.peek(gpa, parser);
        if (next.kind != .identifier or next.keyword != .from or next.is_escaped) {
            const name = try syntax_tree.add_string(gpa, parser.tree, "source");
            const local = try parser_module.add_node(gpa, parser, location, .{ .identifier = name });
            try parse_scopes.declare(gpa, parser, "source", .import, location);
            try parse_elision.note_import_binding(gpa, parser, "source");
            const specifier = try parser_module.add_node(gpa, parser, location, .{
                .import_default_specifier = local,
            });
            try parser_module.push_list_item(gpa, parser, specifier);
            return .default_source;
        }
    } else {
        try parser_module.advance(gpa, parser);
    }
    const binding_location = parser.current.location;
    const local = try parse_imported_binding(gpa, parser);
    const specifier = try parser_module.add_node(gpa, parser, binding_location, .{
        .import_default_specifier = local,
    });
    try parser_module.push_list_item(gpa, parser, specifier);
    return .source_phase;
}

//
// Parses the name an import binds, as a binding identifier, and declares it in the module scope.
//
pub fn parse_imported_binding(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const local = try parser_module.parse_binding_identifier(gpa, parser);
    const reference = parser_module.node_pointer(parser, local).data.identifier;
    const name = syntax_tree.string_bytes(parser.tree, reference);
    assert(name.len > 0);
    try parse_scopes.declare(gpa, parser, name, .import, location);
    try parse_elision.note_import_binding(gpa, parser, syntax_tree.string_bytes(parser.tree, reference));
    return local;
}

//
// Parses one specifier of an import's `{ }`: `name`, or `exported as name` where `exported` is any
// identifier name or a string. A specifier marked `type`, `type name`, is erased and declares
// nothing, and then it returns null.
//
pub fn parse_import_specifier(gpa: Allocator, parser: *Parser) ParseError!?NodeIndex {
    const location = parser.current.location;
    if (try is_type_only_start(gpa, parser)) {
        try parser_module.advance(gpa, parser);
        try skip_module_export_name(gpa, parser);
        if (try parser_module.eat_keyword(gpa, parser, .as)) {
            try skip_module_export_name(gpa, parser);
        }
        return null;
    }
    var imported: NodeIndex = undefined;
    if (parser.current.kind == .string_literal) {
        imported = try parse_module_export_name(gpa, parser);
        _ = try parser_module.expect_keyword(gpa, parser, .as, "Expected `as` here.");
    } else {
        if (parser.current.kind != .identifier) {
            return parser_module.fail(parser, location, "Expected a name or a string here.");
        }
        //
        // A name after `{` is an identifier, after which no regular expression can start.
        //
        const after = try parser_module.peek(gpa, parser);
        if (after.kind != .identifier or after.keyword != .as or after.is_escaped) {
            const local = try parse_imported_binding(gpa, parser);
            return try parser_module.add_node(gpa, parser, location, .{
                .import_specifier = .{
                    .imported = local,
                    .local = local,
                },
            });
        }
        imported = try parser_module.parse_identifier_name(gpa, parser);
        try parser_module.advance(gpa, parser);
    }
    const local = try parse_imported_binding(gpa, parser);
    return try parser_module.add_node(gpa, parser, location, .{
        .import_specifier = .{
            .imported = imported,
            .local = local,
        },
    });
}

//
// Returns whether the specifier the parser is reading is the CommonJS loader's import that the
// compiler writes at the start of a module it wrote source around: the parser allows internal
// syntax for such a module, the specifier stands where that import's stands, and it names the
// loader. A module's own code comes later, so its specifiers never qualify.
//
pub fn __is_loader_import(parser: *Parser, location: SourceLocation) bool {
    assert(parser.current.kind == .string_literal);
    assert(location.line > 0);

    if (!parser.allows_internal_syntax) {
        return false;
    }
    if (!commonjs.is_loader_import(location)) {
        return false;
    }
    return std.mem.eql(u8, parser.current.text, commonjs.loader_specifier);
}

//
// Parses the string literal of a module specifier into a Literal node. Once the import attributes
// after it are read, note_module_request tells the module request listener about both.
//
pub fn parse_module_specifier(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    if (parser.current.kind != .string_literal) {
        return parser_module.fail(parser, location, "Expected the module's path as a string here.");
    }
    if (std.mem.startsWith(u8, parser.current.text, "node:internal/") and
        !__is_loader_import(parser, location))
    {
        return parser_module.fail(
            parser,
            location,
            "Only jsn's own built-in modules can import a `node:internal/` module.",
        );
    }
    const value = try parser_module.add_token_text(gpa, parser);
    try parser_module.advance(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{ .string_literal = value });
}

//
// Tells the module request listener about the module specifier `source`, a string Literal, and
// `attributes`, the import attributes after it.
//
pub fn note_module_request(
    gpa: Allocator,
    parser: *Parser,
    source: NodeIndex,
    attributes: NodeList,
) Allocator.Error!void {
    const node = syntax_tree.node_at(parser.tree, source);
    const specifier = syntax_tree.string_bytes(parser.tree, node.data.string_literal);
    const request_attributes = try syntax_tree.request_attributes(gpa, parser.tree, attributes);
    defer gpa.free(request_attributes);
    const listener = parser.module_request_listener;
    try listener.on_module_request(listener.context, gpa, specifier, request_attributes, node.location);
}

//
// Parses the attributes of an import or a re-export, `with { key: "value", ... }`, if there are
// any, into ImportAttribute nodes. A key can be any identifier name or a string, and a key used
// twice is a syntax error.
//
pub fn parse_import_attributes(gpa: Allocator, parser: *Parser) ParseError!NodeList {
    if (!try parser_module.eat_keyword(gpa, parser, .with)) {
        return syntax_tree.empty_node_list;
    }
    _ = try parser_module.expect(gpa, parser, .left_brace, "Expected `{` here.");
    const start = parser_module.begin_list(parser);
    while (parser.current.kind != .right_brace) {
        const location = parser.current.location;
        var key: NodeIndex = undefined;
        if (parser.current.kind == .string_literal) {
            const text = try parser_module.add_token_text(gpa, parser);
            try parser_module.advance(gpa, parser);
            key = try parser_module.add_node(gpa, parser, location, .{ .string_literal = text });
        } else {
            key = try parser_module.parse_identifier_name(gpa, parser);
        }
        const key_name = module_export_name_text(parser, key);
        for (parser.scratch.items[start..]) |attribute| {
            const other = parser_module.node_pointer(parser, attribute).data.import_attribute.key;
            const other_name = module_export_name_text(parser, other);
            if (std.mem.eql(u8, key_name, other_name)) {
                return parser_module.fail(
                    parser,
                    location,
                    "An import cannot give the same attribute twice.",
                );
            }
        }
        _ = try parser_module.expect(gpa, parser, .colon, "Expected `:` here.");
        const value_location = parser.current.location;
        if (parser.current.kind != .string_literal) {
            return parser_module.fail(parser, value_location, "Expected a string here.");
        }
        const text = try parser_module.add_token_text(gpa, parser);
        try parser_module.advance(gpa, parser);
        const value = try parser_module.add_node(gpa, parser, value_location, .{
            .string_literal = text,
        });
        const attribute = try parser_module.add_node(gpa, parser, location, .{
            .import_attribute = .{
                .key = key,
                .value = value,
            },
        });
        try parser_module.push_list_item(gpa, parser, attribute);
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    _ = try parser_module.expect(gpa, parser, .right_brace, "Expected `,` or `}` here.");
    return parser_module.finish_list(gpa, parser, start);
}

//
// Parses a module export name, an identifier name or a string, as in `export { a as "b c" }`, into
// an Identifier or a string Literal. A string must be valid Unicode: a lone surrogate, which the
// tokenizer keeps as WTF-8, is a syntax error.
//
pub fn parse_module_export_name(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    if (parser.current.kind == .string_literal) {
        if (has_lone_surrogate(parser.current.text)) {
            return parser_module.fail(
                parser,
                location,
                "An export name cannot hold a lone surrogate.",
            );
        }
        const text = try parser_module.add_token_text(gpa, parser);
        try parser_module.advance(gpa, parser);
        return parser_module.add_node(gpa, parser, location, .{ .string_literal = text });
    }
    if (parser.current.kind != .identifier) {
        return parser_module.fail(parser, location, "Expected a name or a string here.");
    }
    return parser_module.parse_identifier_name(gpa, parser);
}

//
// Returns whether the WTF-8 `bytes` hold a lone surrogate. WTF-8 writes a surrogate pair as one
// four-byte sequence, so any three-byte sequence of a surrogate, 0xED and a byte from 0xA0 to
// 0xBF, is a lone one.
//
pub fn has_lone_surrogate(bytes: []const u8) bool {
    var index: u64 = 0;
    while (index + 1 < bytes.len) : (index += 1) {
        if (bytes[index] == 0xED and bytes[index + 1] >= 0xA0 and bytes[index + 1] <= 0xBF) {
            return true;
        }
    }
    assert(index <= bytes.len);
    return false;
}

//
// Returns the name a module export name node, an Identifier or a string Literal, stands for, as
// bytes borrowed from the tree.
//
pub fn module_export_name_text(parser: *Parser, node_index: NodeIndex) []const u8 {
    const node = parser_module.node_pointer(parser, node_index);
    if (node.data == .identifier) {
        return syntax_tree.string_bytes(parser.tree, node.data.identifier);
    }
    assert(node.data == .string_literal);
    return syntax_tree.string_bytes(parser.tree, node.data.string_literal);
}

//
// Parses an export declaration from its `export`, the current token: `export * from`, `export *
// as name from`, `export default`, `export { names }` with or without `from`, or `export` and a
// declaration. Each export name is noted, so one used twice is a syntax error. An exported
// interface, type alias, ambient declaration or overload signature is erased with its `export`,
// and an empty statement takes its place, as is a type-only export, `export type { A }`, and an
// export assignment, `export = value`.
//
pub fn parse_export_declaration(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .@"export"));

    parser.elision.has_module_syntax = true;
    try parser_module.advance(gpa, parser);
    if (parser.current.kind == .identifier and try is_type_only_start(gpa, parser)) {
        const next = try parser_module.peek(gpa, parser);
        if (next.kind == .left_brace or next.kind == .star) {
            try parser_module.advance(gpa, parser);
            try __parse_export_declaration_type_only(gpa, parser);
            return parser_module.add_node(gpa, parser, location, .empty_statement);
        }
    }
    if (parser.current.kind == .star) {
        return parse_export_all_declaration(gpa, parser, location);
    }
    // An export assignment, `export = value;`, is CommonJS's `module.exports = value` written as
    // TypeScript. In an ES module TypeScript's checker reports it, and its compiler leaves it out
    // of the JavaScript, value and all, which node then runs, so it is erased here too.
    if (parser.current.kind == .equal) {
        try parser_module.advance(gpa, parser);
        _ = try parse_operators.parse_assignment_expression(gpa, parser, true);
        try parser_module.consume_semicolon(gpa, parser);
        return parser_module.add_node(gpa, parser, location, .empty_statement);
    }
    if (parser_module.is_keyword(parser, .default)) {
        return parse_export_default_declaration(gpa, parser, location);
    }
    if (parser.current.kind == .left_brace) {
        return parse_export_named_specifiers(gpa, parser, location);
    }
    if (parse_decorators.is_decorator_start(parser)) {
        const decorators = try parse_decorators.parse_decorators(gpa, parser);
        return parse_decorators.parse_exported_decorated_class(
            gpa,
            parser,
            decorators,
            false,
            location,
        );
    }
    if (parser.current.kind == .identifier) {
        if (try parse_type_declarations.is_type_declaration_start(gpa, parser)) {
            try parse_type_declarations.parse_type_declaration(gpa, parser);
            return parser_module.add_node(gpa, parser, location, .empty_statement);
        }
        if (try parse_ambient.is_ambient_declaration_start(gpa, parser)) {
            _ = try parse_ambient.parse_ambient_declaration(gpa, parser);
            return parser_module.add_node(gpa, parser, location, .empty_statement);
        }
    }
    const is_declaration = parser_module.is_keyword(parser, .@"var") or
        parser_module.is_keyword(parser, .let) or
        parser_module.is_keyword(parser, .@"const") or
        parser_module.is_keyword(parser, .function) or
        parser_module.is_keyword(parser, .class) or
        try parse_statements.is_async_function_start(gpa, parser) or
        try parse_statements.is_abstract_class_start(gpa, parser) or
        try parse_enums.is_enum_declaration_start(gpa, parser) or
        (parser.current.kind == .identifier and
            try parse_namespaces.is_namespace_declaration_start(gpa, parser));
    // `export import a = A.B;` exports the alias's variable, `export var a = A.B;` as TypeScript
    // emits it.
    const is_alias = parser_module.is_keyword(parser, .import) and
        try parse_import_aliases.is_import_alias_start(gpa, parser);
    if (!is_declaration and !is_alias) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "Expected a declaration, `default`, `{` or `*` after `export`.",
        );
    }
    const state = &parser.scope_state;
    assert(!state.is_exporting);
    state.is_exporting = true;
    defer state.is_exporting = false;
    var alias_index: u32 = undefined;
    const declaration = if (is_alias)
        try parse_import_aliases.parse_exportable_import_alias(gpa, parser, true, &alias_index)
    else
        try parse_statements.parse_statement_list_item(gpa, parser);
    if (is_alias) {
        const export_node = try parser_module.add_node(gpa, parser, location, .{
            .export_named_declaration = .{
                .declaration = declaration,
                .specifiers = syntax_tree.empty_node_list,
                .source = null,
                .attributes = syntax_tree.empty_node_list,
            },
        });
        parse_elision.set_alias_statement(parser, alias_index, export_node);
        return export_node;
    }
    const declaration_node = parser_module.node_pointer(parser, declaration);
    if (declaration_node.data == .empty_statement) {
        // An exported overload signature, which is erased and exports nothing.
        return declaration;
    }
    if (declaration_node.data == .expression_statement) {
        //
        // An enum or namespace that adds to one the module already declared, and exported, so
        // it exports nothing new.
        //
        return declaration;
    }
    return parser_module.add_node(gpa, parser, location, .{
        .export_named_declaration = .{
            .declaration = declaration,
            .specifiers = syntax_tree.empty_node_list,
            .source = null,
            .attributes = syntax_tree.empty_node_list,
        },
    });
}

//
// Parses the rest of a type-only export after its `type`, which TypeScript erases: `*` with an
// optional `as` and a name, or names between `{` and `}`, then `from` and the module specifier
// with its attributes, which `{ }` can leave out, and the `;`. It notes no export name and tells
// the module request listener nothing.
//
pub fn __parse_export_declaration_type_only(gpa: Allocator, parser: *Parser) ParseError!void {
    assert(parser.current.kind == .star or parser.current.kind == .left_brace);

    var needs_from = false;
    if (parser.current.kind == .star) {
        try parser_module.advance(gpa, parser);
        if (try parser_module.eat_keyword(gpa, parser, .as)) {
            try skip_module_export_name(gpa, parser);
        }
        needs_from = true;
    } else {
        try skip_type_only_specifiers(gpa, parser);
    }
    const has_from = try parser_module.eat_keyword(gpa, parser, .from);
    if (needs_from and !has_from) {
        return parser_module.fail(parser, parser.current.location, "Expected `from` here.");
    }
    if (has_from) {
        try skip_module_specifier(gpa, parser);
        _ = try parse_import_attributes(gpa, parser);
    }
    try parser_module.consume_semicolon(gpa, parser);
    assert(parser.previous_end > 0);
}

//
// Parses `export * from "module"` or `export * as name from "module"` from the `*`, with its
// attributes and `;`. `location` is where its `export` is.
//
pub fn parse_export_all_declaration(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.current.kind == .star);

    try parser_module.advance(gpa, parser);
    var exported: ?NodeIndex = null;
    if (try parser_module.eat_keyword(gpa, parser, .as)) {
        const name_location = parser.current.location;
        const name = try parse_module_export_name(gpa, parser);
        try parse_scopes.add_export_name(
            gpa,
            parser,
            module_export_name_text(parser, name),
            name_location,
        );
        exported = name;
    }
    _ = try parser_module.expect_keyword(gpa, parser, .from, "Expected `from` here.");
    const source = try parse_module_specifier(gpa, parser);
    const attributes = try parse_import_attributes(gpa, parser);
    try note_module_request(gpa, parser, source, attributes);
    try parser_module.consume_semicolon(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{
        .export_all_declaration = .{
            .exported = exported,
            .source = source,
            .attributes = attributes,
        },
    });
}

//
// Parses `export default` from the `default`: a function, class or abstract class declaration
// whose name can be left out, or an assignment expression and its `;`. `location` is where its
// `export` is. A function with no body is an overload signature, which is erased: it returns an
// EmptyStatement node and exports nothing. A decorated class, `export default @dec class C {}`,
// is built by parse_exported_decorated_class, which returns the class and leaves its export for
// the next item.
//
pub fn parse_export_default_declaration(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser_module.is_keyword(parser, .default));

    const default_location = parser.current.location;
    try parser_module.advance(gpa, parser);
    const start = parser.current.location;
    if (parse_decorators.is_decorator_start(parser)) {
        const decorators = try parse_decorators.parse_decorators(gpa, parser);
        return parse_decorators.parse_exported_decorated_class(
            gpa,
            parser,
            decorators,
            true,
            location,
        );
    }
    var declaration: NodeIndex = undefined;
    if (parser_module.is_keyword(parser, .function)) {
        declaration = try parse_functions.parse_function(
            gpa,
            parser,
            .export_default,
            false,
            start,
        );
    } else if (try parse_statements.is_async_function_start(gpa, parser)) {
        try parser_module.advance(gpa, parser);
        declaration = try parse_functions.parse_function(
            gpa,
            parser,
            .export_default,
            true,
            start,
        );
    } else if (parser_module.is_keyword(parser, .class)) {
        declaration = try parse_classes.parse_class(gpa, parser, .export_default);
    } else if (try parse_statements.is_abstract_class_start(gpa, parser)) {
        try parser_module.advance(gpa, parser);
        declaration = try parse_classes.parse_class(gpa, parser, .export_default);
    } else {
        declaration = try parse_operators.parse_assignment_expression(gpa, parser, true);
        try parser_module.consume_semicolon(gpa, parser);
    }
    // An overload signature, `export default function f(x: string);`, exports nothing and is
    // erased, as TypeScript erases it, so only the function with a body adds the export.
    if (syntax_tree.node_at(parser.tree, declaration).data == .empty_statement) {
        return declaration;
    }
    try parse_scopes.add_export_name(gpa, parser, "default", default_location);
    return parser_module.add_node(gpa, parser, location, .{
        .export_default_declaration = declaration,
    });
}

//
// Parses `export { names }` from the `{`, with `from "module"` and attributes if it re-exports,
// and its `;`. Without `from`, each name it exports is the module's own binding, so it must be a
// name that is no reserved word, never a string, and the module must declare it somewhere.
// A name marked `type`, `type name`, is erased, and when every name is, so is the whole export,
// and an empty statement takes its place. `location` is where its `export` is.
//
pub fn parse_export_named_specifiers(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(parser.current.kind == .left_brace);

    try parser_module.advance(gpa, parser);
    const start = parser_module.begin_list(parser);
    var type_only_count: u32 = 0;
    while (parser.current.kind != .right_brace) {
        if (try is_type_only_start(gpa, parser)) {
            try parser_module.advance(gpa, parser);
            try skip_module_export_name(gpa, parser);
            if (try parser_module.eat_keyword(gpa, parser, .as)) {
                try skip_module_export_name(gpa, parser);
            }
            type_only_count += 1;
            if (!try parser_module.eat(gpa, parser, .comma)) {
                break;
            }
            continue;
        }
        const specifier_location = parser.current.location;
        const local = try parse_module_export_name(gpa, parser);
        var exported = local;
        var exported_location = specifier_location;
        if (try parser_module.eat_keyword(gpa, parser, .as)) {
            exported_location = parser.current.location;
            exported = try parse_module_export_name(gpa, parser);
        }
        try parse_scopes.add_export_name(
            gpa,
            parser,
            module_export_name_text(parser, exported),
            exported_location,
        );
        const specifier = try parser_module.add_node(gpa, parser, specifier_location, .{
            .export_specifier = .{
                .local = local,
                .exported = exported,
            },
        });
        try parser_module.push_list_item(gpa, parser, specifier);
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    _ = try parser_module.expect(gpa, parser, .right_brace, "Expected `,` or `}` here.");
    const specifiers = try parser_module.finish_list(gpa, parser, start);
    if (type_only_count > 0 and specifiers.count == 0) {
        if (try parser_module.eat_keyword(gpa, parser, .from)) {
            try skip_module_specifier(gpa, parser);
            _ = try parse_import_attributes(gpa, parser);
        }
        try parser_module.consume_semicolon(gpa, parser);
        return parser_module.add_node(gpa, parser, location, .empty_statement);
    }
    var source: ?NodeIndex = null;
    var attributes = syntax_tree.empty_node_list;
    if (try parser_module.eat_keyword(gpa, parser, .from)) {
        const from = try parse_module_specifier(gpa, parser);
        attributes = try parse_import_attributes(gpa, parser);
        try note_module_request(gpa, parser, from, attributes);
        source = from;
    } else {
        try check_local_exports(gpa, parser, specifiers);
    }
    try parser_module.consume_semicolon(gpa, parser);
    return parser_module.add_node(gpa, parser, location, .{
        .export_named_declaration = .{
            .declaration = null,
            .specifiers = specifiers,
            .source = source,
            .attributes = attributes,
        },
    });
}

//
// Checks the local names of `export { names }` with no `from`: each must be a name that is no
// reserved word, never a string, and is noted so the end of the module can check that the module
// declares it.
//
pub fn check_local_exports(gpa: Allocator, parser: *Parser, specifiers: NodeList) ParseError!void {
    assert(specifiers.start + specifiers.count <= parser.tree.extra.items.len);

    var position: u32 = 0;
    while (position < specifiers.count) : (position += 1) {
        const specifier_index = parser.tree.extra.items[specifiers.start + position];
        const specifier = parser_module.node_pointer(parser, specifier_index);
        const local = parser_module.node_pointer(parser, specifier.data.export_specifier.local);
        const location = local.location;
        switch (local.data) {
            .identifier => |reference| {
                const name = syntax_tree.string_bytes(parser.tree, reference);
                if (tokenizer_module.is_reserved_word(tokenizer_module.keyword_of(name))) {
                    return parser_module.fail(
                        parser,
                        location,
                        "A reserved word cannot name a binding to export.",
                    );
                }
                try parse_scopes.add_local_export(gpa, parser, name, location);
                // An export reads the binding as a value, as TypeScript's markExportAsReferenced
                // marks it.
                try parse_elision.note_reference(
                    gpa,
                    parser,
                    syntax_tree.string_bytes(parser.tree, reference),
                );
            },
            else => {
                assert(local.data == .string_literal);
                return parser_module.fail(
                    parser,
                    location,
                    "A string can name an export's binding only in `export { } from`.",
                );
            },
        }
    }
}

test {
    _ = @import("ts-parse-modules.test.zig");
}
