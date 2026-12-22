//
// Reads TypeScript's parameter properties, a class constructor's parameters with `public`,
// `private`, `protected`, `readonly` or `override` before them, and builds the JavaScript
// TypeScript emits for them when its target has class fields:
//
//     class Point {                       class Point {
//         constructor(                        x;
//             public x: number,               y;
//             private y = 0,         =>       constructor(x, y = 0) {
//         ) {                                     this.x = x;
//             f();                                this.y = y;
//         }                                       f();
//     }                                       }
//                                         }
//
// Each such parameter declares a field with no initializer at the start of the class body, in
// the order of the parameters, and its constructor stores the parameter in the field after the
// directive prologue, or after the first statement of the body that is a `super(...)` call. The
// modifiers are erased. parse_parameter reads them, parse_class_element puts the assignments in
// the constructor and parse_class puts the fields in the body. It is part of the TypeScript parser
// that ts-parser.zig describes.
//

const std = @import("std");
const build_nodes = @import("ts-build-nodes.zig");
const parse_functions = @import("ts-parse-functions.zig");
const parse_patterns = @import("ts-parse-patterns.zig");
const parse_types = @import("ts-parse-types.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const ParameterProperty = parser_module.ParameterProperty;

//
// The words that make a constructor parameter a parameter property.
//
pub const modifier_words = [_][]const u8{
    "public", "private", "protected", "readonly", "override",
};

//
// Returns whether the current token is a parameter property's modifier: one of modifier_words,
// written with no escape, with a name, a `{` or a `[` after it. A word with anything else after
// it, as in `constructor(readonly: number)`, is the parameter's own name.
//
pub fn is_modifier_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!is_modifier_word(parser)) {
        return false;
    }
    const next = try parser_module.peek(gpa, parser);
    const is_followed = next.kind == .identifier or next.kind == .left_brace or
        next.kind == .left_bracket;
    assert(parser.current.kind == .identifier);
    return is_followed;
}

//
// Returns whether the current token is a parameter's modifier in a place where a type could
// also start, the parameters of a function type, a call, construct or method signature, or the
// parenthesized parameters of an arrow function. `public`, `private`, `protected` and
// `override` cannot start a type, so is_modifier_start settles them. `readonly` also starts a
// readonly array or tuple type, as in `(readonly string[])`, so it is a modifier only with a name
// after it and then a `:`, `,`, `?`, `=` or `)`, the way TypeScript's own parser tells a function
// type's parameters from a parenthesized type.
//
pub fn is_signature_modifier_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (!try is_modifier_start(gpa, parser)) {
        return false;
    }
    if (!parse_types.is_contextual_word(&parser.current, "readonly")) {
        return true;
    }
    const next = try parser_module.peek_at(gpa, parser, 1);
    if (next.kind != .identifier) {
        return false;
    }
    const after = try parser_module.peek_at(gpa, parser, 2);
    return switch (after.kind) {
        .colon, .comma, .question, .equal, .right_parenthesis => true,
        else => false,
    };
}

//
// Skips the modifiers before a parameter where they make no property, the parameters of a
// function type, a signature or an arrow function. TypeScript's checker reports them there as
// an error, but its compiler erases them and makes the JavaScript, which node runs, so jsn
// erases them too. Returns whether there were any.
//
pub fn skip_signature_modifiers(gpa: Allocator, parser: *Parser) ParseError!bool {
    var skipped = false;
    while (try is_signature_modifier_start(gpa, parser)) {
        try parser_module.advance(gpa, parser);
        skipped = true;
    }
    assert(!skipped or !is_modifier_word(parser) or !try is_signature_modifier_start(gpa, parser));
    return skipped;
}

//
// Returns whether the current token spells one of modifier_words, with no escape.
//
pub fn is_modifier_word(parser: *const Parser) bool {
    for (modifier_words) |word| {
        if (parse_types.is_contextual_word(&parser.current, word)) {
            return true;
        }
    }
    assert(modifier_words.len == 5);
    return false;
}

//
// Reads the modifiers before a parameter for parse_parameter, with the current token at the
// first, and the name after them, which must be a name and not a pattern, and declares the name
// as a parameter. `allowed` says whether the parameter belongs to a class constructor, where it
// makes a property: then it records the property for build_constructor_parts. Elsewhere the
// modifiers are erased with no property, as TypeScript's compiler emits them. Returns the name's
// Identifier node.
//
pub fn parse_parameter_property(
    gpa: Allocator,
    parser: *Parser,
    allowed: bool,
) ParseError!NodeIndex {
    assert(is_modifier_word(parser));

    while (try is_modifier_start(gpa, parser)) {
        try parser_module.advance(gpa, parser);
    }
    if (parser.current.kind != .identifier) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "A parameter property cannot be a binding pattern.",
        );
    }
    const name_location = parser.current.location;
    const name = try parse_patterns.parse_bound_identifier(gpa, parser, .parameter);
    // Outside a class constructor, TypeScript's checker reports the modifiers as an error, but
    // its compiler still makes the JavaScript, with the modifiers erased and no property, which
    // node runs. jsn does the same.
    if (!allowed) {
        return name;
    }
    const reference = parser_module.node_pointer(parser, name).data.identifier;
    try parser.parameter_properties.append(gpa, .{
        .name = reference,
        .location = name_location,
    });
    assert(parser.parameter_properties.items.len > 0);
    return name;
}

//
// Builds what the parameter properties recorded since `start` emit for the constructor
// `function_node`, a FunctionExpression with a body: it puts `this.name = name;` for each into
// the body and returns the fields, one PropertyDefinition each with no initializer, for
// parse_class to put at the start of the class body. Takes the records off the list.
//
pub fn build_constructor_parts(
    gpa: Allocator,
    parser: *Parser,
    start: usize,
    function_node: NodeIndex,
) ParseError!NodeList {
    assert(start <= parser.parameter_properties.items.len);
    assert(syntax_tree.node_at(parser.tree, function_node).data == .function_expression);

    if (start == parser.parameter_properties.items.len) {
        return syntax_tree.empty_node_list;
    }
    const body = syntax_tree.node_at(parser.tree, function_node).data.function_expression.body;
    const statements = syntax_tree.node_at(parser.tree, body).data.block_statement;
    const at = insert_position(parser, statements);
    const list_start = parser_module.begin_list(parser);
    var index: u32 = 0;
    while (index <= statements.count) : (index += 1) {
        if (index == at) {
            try __build_constructor_parts_assignments(gpa, parser, start);
        }
        if (index < statements.count) {
            const statement = parser.tree.extra.items[statements.start + index];
            try parser_module.push_list_item(gpa, parser, statement);
        }
    }
    const new_statements = try parser_module.finish_list(gpa, parser, list_start);
    parser_module.node_pointer(parser, body).data.block_statement = new_statements;

    const fields_start = parser_module.begin_list(parser);
    for (parser.parameter_properties.items[start..]) |property| {
        const field = try __build_constructor_parts_field(gpa, parser, property);
        try parser_module.push_list_item(gpa, parser, field);
    }
    const fields = try parser_module.finish_list(gpa, parser, fields_start);
    parser.parameter_properties.shrinkRetainingCapacity(start);
    assert(fields.count > 0);
    return fields;
}

//
// Pushes `this.name = name;` onto the scratch stack for each parameter property recorded since
// `start`, for build_constructor_parts.
//
pub fn __build_constructor_parts_assignments(
    gpa: Allocator,
    parser: *Parser,
    start: usize,
) ParseError!void {
    assert(start < parser.parameter_properties.items.len);

    var index = start;
    while (index < parser.parameter_properties.items.len) : (index += 1) {
        const property = parser.parameter_properties.items[index];
        const this = try parser_module.add_node(gpa, parser, property.location, .this_expression);
        const target = try build_nodes.build_member(
            gpa,
            parser,
            property.location,
            this,
            property.name,
        );
        const value = try build_nodes.build_identifier(
            gpa,
            parser,
            property.location,
            property.name,
        );
        const assignment = try build_nodes.build_assignment(
            gpa,
            parser,
            property.location,
            target,
            value,
        );
        const statement = try build_nodes.build_expression_statement(
            gpa,
            parser,
            property.location,
            assignment,
        );
        try parser_module.push_list_item(gpa, parser, statement);
    }
    assert(index == parser.parameter_properties.items.len);
}

//
// Builds the field for `property`, a PropertyDefinition with its name and no initializer, for
// build_constructor_parts.
//
pub fn __build_constructor_parts_field(
    gpa: Allocator,
    parser: *Parser,
    property: ParameterProperty,
) ParseError!NodeIndex {
    assert(property.name.length > 0);
    assert(property.location.line >= 1);

    const key = try build_nodes.build_identifier(gpa, parser, property.location, property.name);
    return parser_module.add_node(gpa, parser, property.location, .{
        .property_definition = .{
            .key = key,
            .value = null,
            .is_computed = false,
            .is_static = false,
        },
    });
}

//
// Returns where in a constructor's `statements` the assignments of its parameter properties go:
// after the first statement that is a `super(...)` call, or else after the directive prologue,
// the string literal statements at the start.
//
pub fn insert_position(parser: *const Parser, statements: NodeList) u32 {
    const items = syntax_tree.node_list_items(parser.tree, statements);
    for (items, 0..) |statement, index| {
        if (is_super_call_statement(parser, statement)) {
            return @intCast(index + 1);
        }
    }
    var position: u32 = 0;
    while (position < items.len) {
        if (!parse_functions.__parse_function_body_is_directive(parser, items[position])) {
            break;
        }
        position += 1;
    }
    assert(position <= statements.count);
    return position;
}

//
// Returns whether `statement` is an expression statement of a `super(...)` call alone.
//
pub fn is_super_call_statement(parser: *const Parser, statement: NodeIndex) bool {
    const node = syntax_tree.node_at(parser.tree, statement);
    if (node.data != .expression_statement) {
        return false;
    }
    const expression = syntax_tree.node_at(parser.tree, node.data.expression_statement);
    if (expression.data != .call_expression) {
        return false;
    }
    const callee = syntax_tree.node_at(parser.tree, expression.data.call_expression.callee);
    return callee.data == .super;
}

//
// Returns the class body `body` with `fields` in front of its elements, for parse_class. Returns
// `body` when there are no fields.
//
pub fn prepend_fields(
    gpa: Allocator,
    parser: *Parser,
    fields: NodeList,
    body: NodeList,
) ParseError!NodeList {
    assert(fields.start + fields.count <= parser.tree.extra.items.len);
    assert(body.start + body.count <= parser.tree.extra.items.len);

    if (fields.count == 0) {
        return body;
    }
    const start = parser_module.begin_list(parser);
    for (0..fields.count) |index| {
        const field = parser.tree.extra.items[fields.start + index];
        try parser_module.push_list_item(gpa, parser, field);
    }
    for (0..body.count) |index| {
        const element = parser.tree.extra.items[body.start + index];
        try parser_module.push_list_item(gpa, parser, element);
    }
    return parser_module.finish_list(gpa, parser, start);
}

test {
    _ = @import("ts-parse-parameter-properties.test.zig");
}
