//
// Parses TypeScript's import aliases, `import a = A.B;`, which give a namespace, or a member of
// one, a second name. TypeScript emits each as a variable that holds what the dotted name holds,
// `var a = A.B;`, which jsn compiles like any other. An alias stands at the top level of a module
// or in the body of a namespace, where `export import a = A.B;` also makes it a member of the
// namespace's object. TypeScript leaves out an alias that nothing reads as a value, unless it is
// exported, or at the top level of a file that is no module, and stands for a value;
// ts-parse-elision.zig decides that once the module is read, from what each alias resolves to.
// Each function is one rule of the TypeScript grammar in docs/language.md. It is part of the
// TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const parse_elision = @import("ts-parse-elision.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_types = @import("ts-parse-types.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;

//
// Returns whether the current `import` starts an import alias: a name and then `=`. Every other
// import declaration has `from`, a string, `{` or `*` after its first name, or `(` or `.` after
// `import` itself.
//
pub fn is_import_alias_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    assert(parser_module.is_keyword(parser, .import));

    const name = try parser_module.peek(gpa, parser);
    if (name.kind != .identifier) {
        return false;
    }
    const after = try parser_module.peek_at(gpa, parser, 2);
    assert(parser.peeked != null);
    return after.kind == .equal;
}

//
// Parses an import alias that is not exported from its `import`, the current token, as
// parse_exportable_import_alias does, and gives ts-parse-elision.zig the `var` it returns as the
// statement to empty when the alias is left out.
//
pub fn parse_import_alias(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    var alias_index: u32 = undefined;
    const statement = try parse_exportable_import_alias(gpa, parser, false, &alias_index);
    parse_elision.set_alias_statement(parser, alias_index, statement);
    return statement;
}

//
// Parses an import alias from its `import`, the current token: the name it declares, `=`, the
// dotted name it stands for and the `;`. It declares the name as an alias, notes the alias for
// ts-parse-elision.zig, `is_exported` when an `export` came before it, and sets `alias_index` to
// its index there, and returns the `var name = A.B;` TypeScript emits for it. The first name of
// the target is resolved before the alias's own name is declared, as an alias cannot stand for
// itself, and is no reference until the alias is referenced.
//
pub fn parse_exportable_import_alias(
    gpa: Allocator,
    parser: *Parser,
    is_exported: bool,
    alias_index: *u32,
) ParseError!NodeIndex {
    const location = parser.current.location;
    assert(parser_module.is_keyword(parser, .import));

    try parser_module.advance(gpa, parser);
    const name_location = parser.current.location;
    const id = try parser_module.parse_binding_identifier(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .equal, "Expected `=` here.");
    parse_elision.begin_alias_target(parser);
    const target = parse_import_alias_target(gpa, parser);
    parse_elision.end_alias_target(parser);
    const value = try target;
    var root = value;
    var first_member: ?NodeIndex = null;
    while (syntax_tree.node_at(parser.tree, root).data == .member_expression) {
        const member = syntax_tree.node_at(parser.tree, root).data.member_expression;
        first_member = member.property;
        root = member.object;
    }
    var member_bytes: ?[]const u8 = null;
    if (first_member) |property| {
        const property_name = syntax_tree.node_at(parser.tree, property).data.identifier;
        member_bytes = syntax_tree.string_bytes(parser.tree, property_name);
    }
    const root_name = syntax_tree.node_at(parser.tree, root).data.identifier;
    const root_bytes = syntax_tree.string_bytes(parser.tree, root_name);
    const resolution = parse_elision.resolve_name(parser, root_bytes);
    const name = syntax_tree.node_at(parser.tree, id).data.identifier;
    const name_bytes = syntax_tree.string_bytes(parser.tree, name);
    alias_index.* = try parse_elision.note_alias(
        gpa,
        parser,
        name_bytes,
        syntax_tree.string_bytes(parser.tree, root_name),
        resolution,
        member_bytes,
        is_exported,
    );
    try parse_scopes.declare(
        gpa,
        parser,
        syntax_tree.string_bytes(parser.tree, name),
        .alias,
        name_location,
    );
    try parser_module.consume_semicolon(gpa, parser);
    const declarator = try parser_module.add_node(gpa, parser, name_location, .{
        .variable_declarator = .{
            .id = id,
            .init = value,
        },
    });
    const start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, declarator);
    const declarations = try parser_module.finish_list(gpa, parser, start);
    return parser_module.add_node(gpa, parser, location, .{
        .variable_declaration = .{
            .kind = .@"var",
            .declarations = declarations,
        },
    });
}

//
// Parses the dotted name an import alias stands for, `A` or `A.B.C`, into the member expression
// that reads it. Its first name is a reference, which a namespace rewrites like any other. An
// alias of `require("m")` imports a CommonJS module, which jsn does not compile, so it is
// refused with a message that says so.
//
pub fn parse_import_alias_target(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser.current.location.line >= 1);

    if (parse_types.is_contextual_word(&parser.current, "require")) {
        const after = try parser_module.peek(gpa, parser);
        if (after.kind == .left_parenthesis) {
            return parser_module.fail(
                parser,
                parser.current.location,
                "An import alias of `require(...)` loads a CommonJS module, " ++
                    "which jsn does not compile. Use an import declaration.",
            );
        }
    }
    var object = try parser_module.parse_identifier_reference(gpa, parser);
    while (parser.current.kind == .period) {
        const location = parser.current.location;
        try parser_module.advance(gpa, parser);
        const property = try parser_module.parse_identifier_name(gpa, parser);
        object = try parser_module.add_node(gpa, parser, location, .{
            .member_expression = .{
                .object = object,
                .property = property,
                .is_computed = false,
                .is_optional = false,
            },
        });
    }
    assert(object < parser.tree.nodes.items.len);
    return object;
}

test {
    _ = @import("ts-parse-import-aliases.test.zig");
}
