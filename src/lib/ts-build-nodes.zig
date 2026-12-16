//
// Builds the syntax tree nodes of the JavaScript that TypeScript emits for an enum, a namespace or
// a parameter property, which the source does not spell out: `E[E["A"] = 0] = "A"`, the function
// called at once that holds a namespace's body, `this.x = x`. Each node takes the location of the
// TypeScript it stands for. It also rewrites the references a rule recorded into member
// expressions, so a name an enum member or a namespace's export defines reads as `E.name`. It is
// part of the TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const parse_scopes = @import("ts-parse-scopes.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const SourceLocation = diagnostic_module.SourceLocation;
const StringReference = syntax_tree.StringReference;

//
// Builds an Identifier node named `name`, which is already in the tree's strings.
//
pub fn build_identifier(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    name: StringReference,
) ParseError!NodeIndex {
    assert(name.length > 0);
    assert(name.start + name.length <= parser.tree.strings.items.len);

    return parser_module.add_node(gpa, parser, location, .{ .identifier = name });
}

//
// Builds a string literal node whose value is `text`, which is already in the tree's strings.
//
pub fn build_string_literal(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    text: StringReference,
) ParseError!NodeIndex {
    assert(text.start + text.length <= parser.tree.strings.items.len);
    assert(location.line >= 1);

    return parser_module.add_node(gpa, parser, location, .{ .string_literal = text });
}

//
// Builds a numeric literal node of the decimal `digits`, which must not be bytes of the tree's
// strings, since the tree copies them and its strings may move as they grow.
//
pub fn build_numeric_literal(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    digits: []const u8,
) ParseError!NodeIndex {
    assert(digits.len > 0);
    assert(digits[0] >= '0' and digits[0] <= '9');

    const text = try syntax_tree.add_string(gpa, parser.tree, digits);
    return parser_module.add_node(gpa, parser, location, .{ .numeric_literal = text });
}

//
// Builds `object.name`, a member expression whose property is an Identifier named `name`.
//
pub fn build_member(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    object: NodeIndex,
    name: StringReference,
) ParseError!NodeIndex {
    assert(object < parser.tree.nodes.items.len);
    assert(name.length > 0);

    const property = try build_identifier(gpa, parser, location, name);
    return parser_module.add_node(gpa, parser, location, .{
        .member_expression = .{
            .object = object,
            .property = property,
            .is_computed = false,
            .is_optional = false,
        },
    });
}

//
// Builds `object[property]`, a computed member expression.
//
pub fn build_computed_member(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    object: NodeIndex,
    property: NodeIndex,
) ParseError!NodeIndex {
    assert(object < parser.tree.nodes.items.len);
    assert(property < parser.tree.nodes.items.len);

    return parser_module.add_node(gpa, parser, location, .{
        .member_expression = .{
            .object = object,
            .property = property,
            .is_computed = true,
            .is_optional = false,
        },
    });
}

//
// Builds `left = right`.
//
pub fn build_assignment(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    left: NodeIndex,
    right: NodeIndex,
) ParseError!NodeIndex {
    assert(left < parser.tree.nodes.items.len);
    assert(right < parser.tree.nodes.items.len);

    return parser_module.add_node(gpa, parser, location, .{
        .assignment_expression = .{
            .operator = .@"=",
            .left = left,
            .right = right,
        },
    });
}

//
// Builds `left || right`.
//
pub fn build_logical_or(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    left: NodeIndex,
    right: NodeIndex,
) ParseError!NodeIndex {
    assert(left < parser.tree.nodes.items.len);
    assert(right < parser.tree.nodes.items.len);

    return parser_module.add_node(gpa, parser, location, .{
        .logical_expression = .{
            .operator = .@"||",
            .left = left,
            .right = right,
        },
    });
}

//
// Builds `left + right`.
//
pub fn build_addition(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    left: NodeIndex,
    right: NodeIndex,
) ParseError!NodeIndex {
    assert(left < parser.tree.nodes.items.len);
    assert(right < parser.tree.nodes.items.len);

    return parser_module.add_node(gpa, parser, location, .{
        .binary_expression = .{
            .operator = .@"+",
            .left = left,
            .right = right,
        },
    });
}

//
// Builds `expression;`.
//
pub fn build_expression_statement(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    expression: NodeIndex,
) ParseError!NodeIndex {
    assert(expression < parser.tree.nodes.items.len);
    assert(location.line >= 1);

    return parser_module.add_node(gpa, parser, location, .{ .expression_statement = expression });
}

//
// Builds `kind name = value;`, a declaration of one name of the `var`, `let` or `const` kind, with
// no initializer when `value` is null.
//
pub fn build_variable_declaration(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    kind: syntax_tree.VariableKind,
    name: StringReference,
    value: ?NodeIndex,
) ParseError!NodeIndex {
    assert(name.length > 0);
    assert(value == null or value.? < parser.tree.nodes.items.len);

    const identifier = try build_identifier(gpa, parser, location, name);
    const declarator = try parser_module.add_node(gpa, parser, location, .{
        .variable_declarator = .{
            .id = identifier,
            .init = value,
        },
    });
    const start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, declarator);
    const declarations = try parser_module.finish_list(gpa, parser, start);
    return parser_module.add_node(gpa, parser, location, .{
        .variable_declaration = .{
            .kind = kind,
            .declarations = declarations,
        },
    });
}

//
// Builds `(function (name) { statements })(argument)`, a function of one parameter called at
// once, in which TypeScript puts an enum's or a namespace's body. `statements` is the body, already
// a list in the tree. The function has no source text, so its toString shows none.
//
pub fn build_function_call(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    name: StringReference,
    statements: NodeList,
    argument: NodeIndex,
) ParseError!NodeIndex {
    assert(name.length > 0);
    assert(argument < parser.tree.nodes.items.len);

    const parameter = try build_identifier(gpa, parser, location, name);
    const parameters_start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, parameter);
    const parameters = try parser_module.finish_list(gpa, parser, parameters_start);
    const body = try parser_module.add_node(gpa, parser, location, .{
        .block_statement = statements,
    });
    const function = try parser_module.add_node(gpa, parser, location, .{
        .function_expression = .{
            .id = null,
            .params = parameters,
            .body = body,
            .is_async = false,
            .is_generator = false,
        },
    });
    parser_module.node_pointer(parser, function).is_parenthesized = true;
    const arguments_start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, argument);
    const arguments = try parser_module.finish_list(gpa, parser, arguments_start);
    return parser_module.add_node(gpa, parser, location, .{
        .call_expression = .{
            .callee = function,
            .arguments = arguments,
            .is_optional = false,
        },
    });
}

//
// Builds `name || (name = fallback)`, the argument TypeScript passes to the function that holds an
// enum's or a namespace's body when an earlier declaration may already have made the object: it
// takes the object the name holds, or makes the name hold `fallback`.
//
pub fn build_existing_or_assign(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    name: StringReference,
    fallback: NodeIndex,
) ParseError!NodeIndex {
    assert(name.length > 0);
    assert(fallback < parser.tree.nodes.items.len);

    const existing = try build_identifier(gpa, parser, location, name);
    const target = try build_identifier(gpa, parser, location, name);
    const assignment = try build_assignment(gpa, parser, location, target, fallback);
    parser_module.node_pointer(parser, assignment).is_parenthesized = true;
    return build_logical_or(gpa, parser, location, existing, assignment);
}

//
// Builds `{}`, an empty object literal.
//
pub fn build_empty_object(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    assert(location.line >= 1);
    assert(location.column >= 1);

    return parser_module.add_node(gpa, parser, location, .{
        .object_expression = syntax_tree.empty_node_list,
    });
}

//
// Returns whether `name` is one of `names`, comparing the bytes each refers to.
//
pub fn is_one_of(
    parser: *const Parser,
    name: StringReference,
    names: []const StringReference,
) bool {
    assert(name.start + name.length <= parser.tree.strings.items.len);

    const bytes = syntax_tree.string_bytes(parser.tree, name);
    for (names) |candidate| {
        if (std.mem.eql(u8, syntax_tree.string_bytes(parser.tree, candidate), bytes)) {
            return true;
        }
    }
    return false;
}

//
// Starts recording the identifier references parse_identifier_reference reads, and returns where
// this rule's records start, for rewrite_references. Rules can record inside each other: an enum
// inside a namespace records for both.
//
pub fn begin_recording(parser: *Parser) u32 {
    assert(parser.records_references < std.math.maxInt(u32));

    parser.records_references += 1;
    const start: u32 = @intCast(parser.references.items.len);
    assert(start <= parser.references.capacity);
    return start;
}

//
// Ends what begin_recording started. The records stay for rewrite_references, and those it leaves
// for an outer rule that records too.
//
pub fn end_recording(parser: *Parser) void {
    assert(parser.records_references > 0);
    assert(parser.references.items.len <= parser.references.capacity);

    parser.records_references -= 1;
}

//
// Turns each reference recorded since `start` that is still an Identifier named one of `names`,
// and was not declared in a scope deeper than `depth` when it was read, into `object.name`, a
// member expression whose object is an Identifier named `object`. Those it turns are dropped from
// the records, and the others are kept for an outer rule that records too, or dropped when none
// does.
//
pub fn rewrite_references(
    gpa: Allocator,
    parser: *Parser,
    start: u32,
    depth: u32,
    names: []const StringReference,
    object: StringReference,
) ParseError!void {
    assert(start <= parser.references.items.len);
    assert(object.length > 0);

    var kept = start;
    var index = start;
    while (index < parser.references.items.len) : (index += 1) {
        const reference = parser.references.items[index];
        const node = parser_module.node_pointer(parser, reference.node);
        const is_match = switch (node.data) {
            .identifier => |name| reference.declared_depth <= depth and
                is_one_of(parser, name, names),
            else => false,
        };
        if (!is_match) {
            parser.references.items[kept] = reference;
            kept += 1;
            continue;
        }
        const location = node.location;
        const name = node.data.identifier;
        const object_node = try build_identifier(gpa, parser, location, object);
        const property = try build_identifier(gpa, parser, location, name);
        parser_module.node_pointer(parser, reference.node).data = .{
            .member_expression = .{
                .object = object_node,
                .property = property,
                .is_computed = false,
                .is_optional = false,
            },
        };
    }
    if (parser.records_references == 0) {
        kept = start;
    }
    parser.references.shrinkRetainingCapacity(kept);
}

test {
    _ = @import("ts-build-nodes.test.zig");
}
