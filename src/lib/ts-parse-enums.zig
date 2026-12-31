//
// Parses TypeScript's enum declarations, `enum E { A, B = 2, C = "c" }` and `const enum E {}`,
// into the JavaScript TypeScript emits for them, which jsn compiles like any other:
//
//     var E = (function (E) {
//         E[E["A"] = 0] = "A";
//         E[E["B"] = 2] = "B";
//         E["C"] = "c";
//         return E;
//     })({});
//
// A member with a number gets a reverse entry from the number to its name, and a member with a
// string does not. A member's initializer can name an earlier member, `B = A + 1`, which reads
// `E.A`. A declaration whose name the scope already declares adds its members to that object,
// `(function (E) { ... })(E || (E = {}))`, as TypeScript merges enums and namespaces. A const enum
// is emitted like any other, as TypeScript does when it compiles one file alone. Each function is
// one rule of the TypeScript grammar in docs/language.md. It is part of the TypeScript parser that
// ts-parser.zig describes.
//

const std = @import("std");
const build_nodes = @import("ts-build-nodes.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const SourceLocation = diagnostic_module.SourceLocation;
const StringReference = syntax_tree.StringReference;

//
// One member of an enum as parse_enum_members reads it.
//
pub const EnumMember = struct {
    //
    // The member's name, the text of a name or the value of a string.
    //
    name: StringReference,

    //
    // Where the member's name is.
    //
    location: SourceLocation,

    //
    // The initializer after `=`, or null when the member has none.
    //
    initializer: ?NodeIndex,

    //
    // Whether the name is a number, `enum E { 1 }`, which TypeScript's checker reports but its
    // emit keeps: the member's key and its reverse entry's value are then that number, not a
    // string.
    //
    is_numeric: bool = false,
};

//
// The members of an enum and their names, which parse_enum_members fills in and the caller frees
// with deinit.
//
pub const EnumMembers = struct {
    //
    // Each member in source order.
    //
    members: std.ArrayList(EnumMember) = .empty,

    //
    // Each member's name in source order, for build_nodes.rewrite_references.
    //
    names: std.ArrayList(StringReference) = .empty,

    //
    // Frees both lists.
    //
    pub fn deinit(enum_members: *EnumMembers, gpa: Allocator) void {
        enum_members.members.deinit(gpa);
        enum_members.names.deinit(gpa);
    }
};

//
// Returns whether the current token starts an enum declaration: `enum`, or `const` followed by
// `enum`. It peeks after `const`, after which no regular expression can start.
//
pub fn is_enum_declaration_start(gpa: Allocator, parser: *Parser) ParseError!bool {
    if (parser_module.is_keyword(parser, .@"enum")) {
        return true;
    }
    if (!parser_module.is_keyword(parser, .@"const")) {
        return false;
    }
    const after = try parser_module.peek(gpa, parser);
    assert(parser.current.kind == .identifier);
    return after.kind == .identifier and after.keyword == .@"enum" and !after.is_escaped;
}

//
// Parses an enum declaration from its `const` or `enum` into the JavaScript TypeScript emits for
// it: a declaration of its name whose value is the object, or, when the scope already declares the
// name, an expression statement that adds the members to the object the name holds. In the module
// scope the declaration is a `var`, and elsewhere a `let`. `namespace`, when it is not null, names
// the namespace whose body holds the enum and exports it, so the object is also the namespace's
// property of the enum's name.
//
pub fn parse_enum_declaration(
    gpa: Allocator,
    parser: *Parser,
    namespace: ?StringReference,
) ParseError!NodeIndex {
    const location = parser.current.location;
    _ = try parser_module.eat_keyword(gpa, parser, .@"const");
    assert(parser_module.is_keyword(parser, .@"enum"));

    try parser_module.advance(gpa, parser);
    try parser_module.check_identifier(parser, true);
    const name_location = parser.current.location;
    const name = try parser_module.add_token_text(gpa, parser);
    try parser_module.advance(gpa, parser);
    const name_bytes = syntax_tree.string_bytes(parser.tree, name);
    const is_merge = parse_scopes.is_declared_in_current_scope(parser, name_bytes);
    const is_module_scope = parse_scopes.current_scope_kind(parser) == .module;
    if (!is_merge) {
        var binding_kind: parse_scopes.BindingKind = .lexical;
        if (is_module_scope) {
            binding_kind = .var_binding;
        }
        try parse_scopes.declare(gpa, parser, name_bytes, binding_kind, name_location);
    }

    var enum_members: EnumMembers = .{};
    defer enum_members.deinit(gpa);
    try parse_enum_members(gpa, parser, name, &enum_members);
    const body = try build_enum_body(gpa, parser, name, enum_members.members.items, !is_merge);
    var argument: NodeIndex = undefined;
    if (is_merge) {
        const fallback = try build_nodes.build_empty_object(gpa, parser, location);
        argument = try build_nodes.build_existing_or_assign(gpa, parser, location, name, fallback);
    } else if (namespace) |namespace_name| {
        argument = try build_namespace_property(gpa, parser, location, namespace_name, name);
    } else {
        argument = try build_nodes.build_empty_object(gpa, parser, location);
    }
    const call = try build_nodes.build_function_call(gpa, parser, location, name, body, argument);
    if (is_merge) {
        return build_nodes.build_expression_statement(gpa, parser, location, call);
    }
    var kind: syntax_tree.VariableKind = .let;
    if (is_module_scope) {
        kind = .@"var";
    }
    return build_nodes.build_variable_declaration(gpa, parser, location, kind, name, call);
}

//
// Parses an enum's members from its `{` through its `}` into `enum_members`, and turns each
// reference in an initializer to a member of the enum, or of an earlier declaration it merges
// with, into `name.member`, where `name` is the enum's name. It remembers the members for a later
// declaration.
//
pub fn parse_enum_members(
    gpa: Allocator,
    parser: *Parser,
    name: StringReference,
    enum_members: *EnumMembers,
) ParseError!void {
    assert(name.length > 0);
    assert(enum_members.members.items.len == 0);

    _ = try parser_module.expect(gpa, parser, .left_brace, "Expected `{` here.");
    const start = build_nodes.begin_recording(parser);
    {
        defer build_nodes.end_recording(parser);
        while (parser.current.kind != .right_brace) {
            const member = try parse_enum_member(gpa, parser);
            try enum_members.members.append(gpa, member);
            try enum_members.names.append(gpa, member.name);
            if (!try parser_module.eat(gpa, parser, .comma)) {
                break;
            }
        }
    }
    var names: std.ArrayList(StringReference) = .empty;
    defer names.deinit(gpa);
    try names.appendSlice(gpa, enum_members.names.items);
    try parse_scopes.add_remembered_members(gpa, parser, .enum_declaration, name, &names);
    const own_names = enum_members.names.items;
    try parse_scopes.remember_members(gpa, parser, .enum_declaration, name, own_names);
    const depth: u32 = @intCast(parser.scope_state.scopes.items.len);
    try build_nodes.rewrite_references(gpa, parser, start, depth, names.items, name);
    _ = try parser_module.expect(gpa, parser, .right_brace, "Expected `,` or `}` here.");
}

//
// Parses one enum member: a name, a string or a string in square brackets, then an optional `=`
// and initializer.
//
pub fn parse_enum_member(gpa: Allocator, parser: *Parser) ParseError!EnumMember {
    const location = parser.current.location;
    assert(location.line >= 1);

    var name: StringReference = undefined;
    var is_numeric = false;
    switch (parser.current.kind) {
        .identifier, .string_literal => {
            name = try parser_module.add_token_text(gpa, parser);
            try parser_module.advance(gpa, parser);
        },
        // TypeScript's parser reads a number as a member name, `enum E { 1 }`, and its checker
        // reports it, so the emit, `E[E[1] = 0] = 1`, keeps the number.
        .numeric_literal => {
            name = try parser_module.add_token_text(gpa, parser);
            is_numeric = true;
            try parser_module.advance(gpa, parser);
        },
        .left_bracket => {
            try parser_module.advance(gpa, parser);
            if (parser.current.kind != .string_literal) {
                const here = parser.current.location;
                return parser_module.fail(parser, here, "Expected a string here.");
            }
            name = try parser_module.add_token_text(gpa, parser);
            try parser_module.advance(gpa, parser);
            _ = try parser_module.expect(gpa, parser, .right_bracket, "Expected `]` here.");
        },
        else => {
            return parser_module.fail(parser, location, "Expected an enum member here.");
        },
    }
    var initializer: ?NodeIndex = null;
    if (try parser_module.eat(gpa, parser, .equal)) {
        initializer = try parse_operators.parse_assignment_expression(gpa, parser, true);
    }
    return .{
        .name = name,
        .location = location,
        .initializer = initializer,
        .is_numeric = is_numeric,
    };
}

//
// Builds the body of the function that holds an enum: one statement per member, then `return
// name;` when `returns_object` is set, and returns it as a list in the tree.
//
pub fn build_enum_body(
    gpa: Allocator,
    parser: *Parser,
    name: StringReference,
    members: []const EnumMember,
    returns_object: bool,
) ParseError!syntax_tree.NodeList {
    assert(name.length > 0);

    var string_names: std.ArrayList(StringReference) = .empty;
    defer string_names.deinit(gpa);
    const start = parser_module.begin_list(parser);
    for (members, 0..) |member, index| {
        var previous: ?StringReference = null;
        if (index > 0) {
            previous = members[index - 1].name;
        }
        var is_string = false;
        if (member.initializer) |initializer| {
            is_string = is_string_valued(parser, initializer, name, string_names.items);
        }
        if (is_string) {
            try string_names.append(gpa, member.name);
        }
        const statement = try build_enum_member(gpa, parser, name, member, previous, is_string);
        try parser_module.push_list_item(gpa, parser, statement);
    }
    if (returns_object) {
        const location = parser.current.location;
        const object = try build_nodes.build_identifier(gpa, parser, location, name);
        const statement = try parser_module.add_node(gpa, parser, location, .{
            .return_statement = object,
        });
        try parser_module.push_list_item(gpa, parser, statement);
    }
    return parser_module.finish_list(gpa, parser, start);
}

//
// Builds the statement that sets one member: `name[name["member"] = value] = "member"`, or for a
// member whose value is a string, `name["member"] = value`. A member with no initializer is 0
// when it is first, and otherwise one more than the member before it, `previous`.
//
pub fn build_enum_member(
    gpa: Allocator,
    parser: *Parser,
    name: StringReference,
    member: EnumMember,
    previous: ?StringReference,
    is_string: bool,
) ParseError!NodeIndex {
    assert(name.length > 0);
    assert(!is_string or member.initializer != null);

    const location = member.location;
    var value: NodeIndex = undefined;
    if (member.initializer) |initializer| {
        value = initializer;
    } else if (previous) |previous_name| {
        const object = try build_nodes.build_identifier(gpa, parser, location, name);
        const key = try build_nodes.build_string_literal(gpa, parser, location, previous_name);
        const before = try build_nodes.build_computed_member(gpa, parser, location, object, key);
        const one = try build_nodes.build_numeric_literal(gpa, parser, location, "1");
        value = try build_nodes.build_addition(gpa, parser, location, before, one);
    } else {
        value = try build_nodes.build_numeric_literal(gpa, parser, location, "0");
    }
    const object = try build_nodes.build_identifier(gpa, parser, location, name);
    const key = try build_member_name(gpa, parser, member);
    const target = try build_nodes.build_computed_member(gpa, parser, location, object, key);
    var expression = try build_nodes.build_assignment(gpa, parser, location, target, value);
    if (!is_string) {
        const outer_object = try build_nodes.build_identifier(gpa, parser, location, name);
        const outer = try build_nodes.build_computed_member(
            gpa,
            parser,
            location,
            outer_object,
            expression,
        );
        const text = try build_member_name(gpa, parser, member);
        expression = try build_nodes.build_assignment(gpa, parser, location, outer, text);
    }
    return build_nodes.build_expression_statement(gpa, parser, location, expression);
}

//
// Builds the name of `member` as its key and its reverse entry's value: a string, or the number
// itself for a member named by a number, as TypeScript emits it.
//
pub fn build_member_name(gpa: Allocator, parser: *Parser, member: EnumMember) ParseError!NodeIndex {
    if (member.is_numeric) {
        assert(member.name.length > 0);
        return parser_module.add_node(gpa, parser, member.location, .{
            .numeric_literal = member.name,
        });
    }
    return build_nodes.build_string_literal(gpa, parser, member.location, member.name);
}

//
// Returns whether TypeScript would know the initializer `node` to be a string: a string, a
// template, `name.member` for an earlier member of the enum `name` whose
// value is a string, one of `string_names`, or `+` with such an operand.
//
pub fn is_string_valued(
    parser: *const Parser,
    node: NodeIndex,
    name: StringReference,
    string_names: []const StringReference,
) bool {
    assert(node < parser.tree.nodes.items.len);
    assert(name.length > 0);

    // A chain, `a + b + c`, takes one turn of the loop for each `+`, so its length takes no stack.
    var leftmost = node;
    while (true) {
        const data = syntax_tree.node_at(parser.tree, leftmost).data;
        if (data != .binary_expression or data.binary_expression.operator != .@"+") {
            break;
        }
        if (is_string_valued(parser, data.binary_expression.right, name, string_names)) {
            return true;
        }
        leftmost = data.binary_expression.left;
    }
    switch (syntax_tree.node_at(parser.tree, leftmost).data) {
        .string_literal => return true,
        // A template is a string whatever its substitutions hold, as TypeScript's evaluator
        // marks every template expression as syntactically a string.
        .template_literal => return true,
        .member_expression => |member| {
            if (member.is_computed) {
                return false;
            }
            const object = syntax_tree.node_at(parser.tree, member.object).data;
            const property = syntax_tree.node_at(parser.tree, member.property).data;
            if (object != .identifier or property != .identifier) {
                return false;
            }
            const names = [_]StringReference{name};
            return build_nodes.is_one_of(parser, object.identifier, &names) and
                build_nodes.is_one_of(parser, property.identifier, string_names);
        },
        else => return false,
    }
}

//
// Builds `namespace.name || (namespace.name = {})`, the object of an enum or namespace that the
// namespace `namespace` exports: the one an earlier declaration made, or a new one.
//
pub fn build_namespace_property(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    namespace: StringReference,
    name: StringReference,
) ParseError!NodeIndex {
    assert(namespace.length > 0);
    assert(name.length > 0);

    const existing_object = try build_nodes.build_identifier(gpa, parser, location, namespace);
    const existing = try build_nodes.build_member(gpa, parser, location, existing_object, name);
    const target_object = try build_nodes.build_identifier(gpa, parser, location, namespace);
    const target = try build_nodes.build_member(gpa, parser, location, target_object, name);
    const fallback = try build_nodes.build_empty_object(gpa, parser, location);
    const assignment = try build_nodes.build_assignment(gpa, parser, location, target, fallback);
    parser_module.node_pointer(parser, assignment).is_parenthesized = true;
    return build_nodes.build_logical_or(gpa, parser, location, existing, assignment);
}

test {
    _ = @import("ts-parse-enums.test.zig");
}
