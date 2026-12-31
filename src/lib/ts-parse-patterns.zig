//
// Parses binding patterns, the targets a declaration, a parameter or a catch clause binds names to,
// and turns the expressions the parser read before it reached `=` or `=>` into assignment patterns
// and parameters in place. It reports the early errors of each: a target that cannot be assigned to
// or bound, `eval` and `arguments` as targets, a rest element that is not last or has a comma or a
// default after it, a pattern in parentheses, and a method or accessor in a pattern. It is part of
// the TypeScript parser that ts-parser.zig describes.
//
// A SpreadElement is never written in parentheses, so the parser sets is_parenthesized on a
// SpreadElement node to record that a comma came right after it, as in `[...a,]`. An array
// literal or a call may have that comma, but a rest element may not, so the conversions here
// read the flag to refuse it.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const stack_guard = @import("stack-guard.zig");
const parser_module = @import("ts-parser.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_primary = @import("ts-parse-primary.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const BindingKind = parse_scopes.BindingKind;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const SourceLocation = diagnostic_module.SourceLocation;
const SyntaxError = diagnostic_module.SyntaxError;

//
// Parses a binding target, a name or an object or array pattern, as after `let` or in a
// parameter, declares every name it binds as `kind` and returns its node: an Identifier, an
// ObjectPattern or an ArrayPattern.
//
pub fn parse_binding_target(
    gpa: Allocator,
    parser: *Parser,
    kind: BindingKind,
) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    const count = parser.tree.nodes.items.len;
    var target: NodeIndex = undefined;
    switch (parser.current.kind) {
        .left_bracket => target = try parse_array_binding_pattern(gpa, parser, kind),
        .left_brace => target = try parse_object_binding_pattern(gpa, parser, kind),
        else => target = try parse_bound_identifier(gpa, parser, kind),
    }
    assert(target >= count);
    assert(!syntax_tree.node_at(parser.tree, target).is_parenthesized);
    return target;
}

//
// Parses a binding target with an optional default, `target = value`, as one element of an array
// pattern or one parameter, declares its names as `kind` and returns the target's node, or an
// AssignmentPattern node when it has a default.
//
pub fn parse_binding_element(
    gpa: Allocator,
    parser: *Parser,
    kind: BindingKind,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const target = try parse_binding_target(gpa, parser, kind);
    if (parser.current.kind != .equal) {
        return target;
    }
    try parser_module.advance(gpa, parser);
    const value = try parse_operators.parse_assignment_expression(gpa, parser, true);
    assert(value > target);
    return parser_module.add_node(gpa, parser, location, .{
        .assignment_pattern = .{
            .left = target,
            .right = value,
        },
    });
}

//
// Parses the name of a binding into an Identifier node and declares it as `kind` in the current
// scope, so every name a pattern binds is declared where it is read.
//
pub fn parse_bound_identifier(
    gpa: Allocator,
    parser: *Parser,
    kind: BindingKind,
) ParseError!NodeIndex {
    try parser_module.check_identifier(parser, true);
    assert(parser.current.kind == .identifier);
    assert(parser.current.text.len > 0);

    try parse_scopes.declare(gpa, parser, parser.current.text, kind, parser.current.location);
    return parser_module.parse_binding_identifier(gpa, parser);
}

//
// Parses an array binding pattern, from the `[` to past the `]`, declaring its names as `kind`:
// elements with defaults, holes, and a rest element last with no comma after it. Returns the
// ArrayPattern node.
//
pub fn parse_array_binding_pattern(
    gpa: Allocator,
    parser: *Parser,
    kind: BindingKind,
) ParseError!NodeIndex {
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
        if (parser.current.kind == .ellipsis) {
            const rest_location = parser.current.location;
            try parser_module.advance(gpa, parser);
            const argument = try parse_binding_target(gpa, parser, kind);
            const rest = try parser_module.add_node(gpa, parser, rest_location, .{
                .rest_element = argument,
            });
            try parser_module.push_list_item(gpa, parser, rest);
            if (parser.current.kind != .right_bracket) {
                return parser_module.fail(
                    parser,
                    parser.current.location,
                    "A rest element must be last, with no comma or default after it.",
                );
            }
            break;
        }
        const element = try parse_binding_element(gpa, parser, kind);
        try parser_module.push_list_item(gpa, parser, element);
        if (parser.current.kind != .right_bracket) {
            _ = try parser_module.expect(gpa, parser, .comma, "Expected `,` or `]` here.");
        }
    }
    try parser_module.advance(gpa, parser);
    const elements = try parser_module.finish_list(gpa, parser, start);
    assert(parser.scratch.items.len == start);
    return parser_module.add_node(gpa, parser, location, .{ .array_pattern = elements });
}

//
// Parses an object binding pattern, from the `{` to past the `}`, declaring its names as `kind`:
// properties, and a rest element with a name last, with no comma after it. Returns the
// ObjectPattern node.
//
pub fn parse_object_binding_pattern(
    gpa: Allocator,
    parser: *Parser,
    kind: BindingKind,
) ParseError!NodeIndex {
    assert(parser.current.kind == .left_brace);

    const location = parser.current.location;
    try parser_module.advance(gpa, parser);
    const start = parser_module.begin_list(parser);
    while (parser.current.kind != .right_brace) {
        if (parser.current.kind == .ellipsis) {
            const rest_location = parser.current.location;
            try parser_module.advance(gpa, parser);
            const argument = try parse_bound_identifier(gpa, parser, kind);
            const rest = try parser_module.add_node(gpa, parser, rest_location, .{
                .rest_element = argument,
            });
            try parser_module.push_list_item(gpa, parser, rest);
            if (parser.current.kind != .right_brace) {
                return parser_module.fail(
                    parser,
                    parser.current.location,
                    "A rest element must be last, with no comma or default after it.",
                );
            }
            break;
        }
        const property = try parse_binding_property(gpa, parser, kind);
        try parser_module.push_list_item(gpa, parser, property);
        if (parser.current.kind != .right_brace) {
            _ = try parser_module.expect(gpa, parser, .comma, "Expected `,` or `}` here.");
        }
    }
    try parser_module.advance(gpa, parser);
    const properties = try parser_module.finish_list(gpa, parser, start);
    assert(parser.scratch.items.len == start);
    return parser_module.add_node(gpa, parser, location, .{ .object_pattern = properties });
}

//
// Parses one property of an object binding pattern, declaring its names as `kind`: a name alone,
// `{ a }`, with an optional default, `{ a = 1 }`, or a property name, `:` and a binding element.
// Returns the Property node. A name alone gives a key and a value that are both an Identifier of
// the name, as ESTree has it.
//
pub fn parse_binding_property(
    gpa: Allocator,
    parser: *Parser,
    kind: BindingKind,
) ParseError!NodeIndex {
    const location = parser.current.location;
    if (parser.current.kind == .identifier) {
        const after = try parser_module.peek(gpa, parser);
        const is_shorthand = after.kind == .comma or after.kind == .right_brace or
            after.kind == .equal;
        if (is_shorthand) {
            const value = try parse_bound_identifier(gpa, parser, kind);
            const name = syntax_tree.node_at(parser.tree, value).data;
            const key = try parser_module.add_node(gpa, parser, location, name);
            var pattern = value;
            if (parser.current.kind == .equal) {
                try parser_module.advance(gpa, parser);
                const default = try parse_operators.parse_assignment_expression(gpa, parser, true);
                pattern = try parser_module.add_node(gpa, parser, location, .{
                    .assignment_pattern = .{
                        .left = value,
                        .right = default,
                    },
                });
            }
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
    }
    const name = try parse_primary.parse_property_name(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .colon, "Expected `:` here.");
    const value = try parse_binding_element(gpa, parser, kind);
    assert(value > name.key);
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
// Checks that `node` can be the target of an assignment, and turns an object or array literal in
// it, with every literal inside, into an ObjectPattern or ArrayPattern in place, so `[a, b] = c`
// and the left side of a for-in or for-of statement read as patterns. With
// `is_plain_assignment` false, as for `+=`, the target must be simple: a name other than `eval`
// and `arguments`, or a member expression, in parentheses or not. It clears the pending
// `{ a = 1 }` initializer of parser.cover_initializer_location, since the pattern consumed it.
//
pub fn to_assignment_target(
    gpa: Allocator,
    parser: *Parser,
    node: NodeIndex,
    is_plain_assignment: bool,
) ParseError!void {
    assert(node < parser.tree.nodes.items.len);
    _ = gpa;

    if (!is_plain_assignment) {
        return check_simple_assignment_target(parser, node);
    }
    try __to_assignment_target_pattern(parser, node);
    parser.cover_initializer_location = null;
    assert(parser_module.node_pointer(parser, node).data != .object_expression);
}

//
// Returns whether `node` is a call, `f()`, in parentheses or not, that is no optional chain.
// TypeScript's parser reads any left-hand side expression as an assignment target and leaves the
// check to its checker, whose error 2364 is no syntax error, so its compiler emits `f() = 1`.
// V8 runs such a call as the target of `=`, a compound assignment that is not logical, `++`,
// `--` and the left side of a for-in or for-of loop, in strict mode code too, and throws a
// ReferenceError once the call has run, so node runs the JavaScript TypeScript emits. The
// TypeScript parser reads a call there for that, and the lowering throws V8's ReferenceError.
// The JavaScript parser refuses it: ECMA-262 allows it only in Annex B, "Runtime Errors for
// Function Call Assignment Targets", which jsn leaves out as legacy.
//
pub fn is_call_target(parser: *Parser, node: NodeIndex) bool {
    const target = parser_module.node_pointer(parser, node);
    return switch (target.data) {
        .call_expression => |call| !call.is_optional,
        else => false,
    };
}

//
// Checks `node` as the target of the assignment operator `is_plain_assignment` says, as
// to_assignment_target does, but lets a call stand there too when `is_logical` is false, as
// is_call_target explains. The left side of a for-in or for-of loop comes here as a plain
// assignment that is not logical.
//
pub fn to_assignment_or_call_target(
    gpa: Allocator,
    parser: *Parser,
    node: NodeIndex,
    is_plain_assignment: bool,
    is_logical: bool,
) ParseError!void {
    if (!is_logical and is_call_target(parser, node)) {
        parser.cover_initializer_location = null;
        return;
    }
    return to_assignment_target(gpa, parser, node, is_plain_assignment);
}

//
// Reports an error unless `node` is the operand `++` or `--` can take: a simple assignment target
// or a call, as is_call_target explains.
//
pub fn check_update_target(parser: *Parser, node: NodeIndex) SyntaxError!void {
    if (is_call_target(parser, node)) {
        return;
    }
    return check_simple_assignment_target(parser, node);
}

//
// Reports an error unless `node` is a simple assignment target: a name other than `eval` and
// `arguments`, or a member expression that is no optional chain, in parentheses or not. A
// compound assignment, `++`, `--` and an object rest element take only these.
//
pub fn check_simple_assignment_target(parser: *Parser, node: NodeIndex) SyntaxError!void {
    const target = parser_module.node_pointer(parser, node);
    assert(target.location.line >= 1);

    switch (target.data) {
        .identifier => |name| {
            try __check_assignable_name(parser, name, target.location);
        },
        .member_expression => {},
        else => {
            return parser_module.fail(
                parser,
                target.location,
                "This expression cannot be assigned to.",
            );
        },
    }
}

//
// Reports an error when `name`, at `location`, is `eval` or `arguments`, which strict mode code
// cannot assign to or bind. Non-strict code can.
//
pub fn __check_assignable_name(
    parser: *Parser,
    name: syntax_tree.StringReference,
    location: SourceLocation,
) SyntaxError!void {
    assert(location.line >= 1);
    assert(name.length > 0);

    const bytes = syntax_tree.string_bytes(parser.tree, name);
    if (!parser.context.is_strict) {
        return;
    }
    if (std.mem.eql(u8, bytes, "eval") or std.mem.eql(u8, bytes, "arguments")) {
        return parser_module.fail(
            parser,
            location,
            "A module cannot assign to or declare `eval` or `arguments`.",
        );
    }
}

//
// Turns `node`, in the place of an assignment target with no default, into a pattern when it is
// an object or array literal, and otherwise checks it is a simple target. A pattern a nested
// assignment already turned stays as it is.
//
pub fn __to_assignment_target_pattern(parser: *Parser, node: NodeIndex) SyntaxError!void {
    const target = parser_module.node_pointer(parser, node);
    assert(target.location.line >= 1);

    switch (target.data) {
        .object_expression, .array_expression => |list| {
            if (target.is_parenthesized) {
                return parser_module.fail(
                    parser,
                    target.location,
                    "A pattern cannot be in parentheses.",
                );
            }
            if (target.data == .object_expression) {
                target.data = .{ .object_pattern = list };
                try __to_assignment_target_properties(parser, list);
            } else {
                target.data = .{ .array_pattern = list };
                try __to_assignment_target_elements(parser, list);
            }
        },
        .object_pattern, .array_pattern => {
            assert(!target.is_parenthesized);
        },
        else => try check_simple_assignment_target(parser, node),
    }
}

//
// Turns `node`, one element of an array pattern or the value of a property of an object
// pattern, into an assignment target: `target = value` becomes an AssignmentPattern whose target
// is turned too, and anything else is turned as a target with no default.
//
pub fn __to_assignment_target_element(parser: *Parser, node: NodeIndex) SyntaxError!void {
    const element = parser_module.node_pointer(parser, node);
    assert(element.location.line >= 1);

    switch (element.data) {
        .assignment_expression => |assignment| {
            if (element.is_parenthesized) {
                return parser_module.fail(
                    parser,
                    element.location,
                    "A target with a default cannot be in parentheses.",
                );
            }
            if (assignment.operator != .@"=") {
                return parser_module.fail(
                    parser,
                    element.location,
                    "A default value in a pattern takes `=`, not a compound operator.",
                );
            }
            element.data = .{
                .assignment_pattern = .{
                    .left = assignment.left,
                    .right = assignment.right,
                },
            };
            try __to_assignment_target_pattern(parser, assignment.left);
        },
        .assignment_pattern => |pattern| {
            try __to_assignment_target_pattern(parser, pattern.left);
        },
        else => try __to_assignment_target_pattern(parser, node),
    }
}

//
// Turns the elements of an array literal, `list`, into the elements of an ArrayPattern: holes stay,
// a SpreadElement becomes a RestElement, which must be last with no comma or default after it,
// and every other element becomes a target.
//
pub fn __to_assignment_target_elements(parser: *Parser, list: NodeList) SyntaxError!void {
    const items = syntax_tree.node_list_items(parser.tree, list);
    assert(items.len == list.count);

    for (items, 0..) |item, index| {
        const element = parser_module.node_pointer(parser, item);
        switch (element.data) {
            .array_hole => {},
            .spread_element => |argument| {
                try __check_rest_is_last(parser, element, index + 1 == items.len);
                element.data = .{ .rest_element = argument };
                const argument_node = parser_module.node_pointer(parser, argument);
                if (argument_node.data == .assignment_expression) {
                    return parser_module.fail(
                        parser,
                        argument_node.location,
                        "A rest element cannot have a default value.",
                    );
                }
                try __to_assignment_target_pattern(parser, argument);
            },
            else => try __to_assignment_target_element(parser, item),
        }
    }
}

//
// Turns the properties of an object literal, `list`, into the properties of an ObjectPattern:
// each property's value becomes a target, and a SpreadElement becomes a RestElement whose
// target is simple, last with no comma after it. A method, getter or setter cannot be in a
// pattern.
//
pub fn __to_assignment_target_properties(parser: *Parser, list: NodeList) SyntaxError!void {
    const items = syntax_tree.node_list_items(parser.tree, list);
    assert(items.len == list.count);

    for (items, 0..) |item, index| {
        const property = parser_module.node_pointer(parser, item);
        switch (property.data) {
            .property => |data| {
                if (data.kind != .init or data.is_method) {
                    return parser_module.fail(
                        parser,
                        property.location,
                        "A pattern cannot hold a method, getter or setter.",
                    );
                }
                try __to_assignment_target_element(parser, data.value);
            },
            else => {
                const argument = property.data.spread_element;
                try __check_rest_is_last(parser, property, index + 1 == items.len);
                property.data = .{ .rest_element = argument };
                try check_simple_assignment_target(parser, argument);
            },
        }
    }
}

//
// Reports an error unless the SpreadElement `spread`, about to become a rest element, is the last
// item of its list, `is_last`, with no comma after it, which the parser marks with
// is_parenthesized.
//
pub fn __check_rest_is_last(
    parser: *Parser,
    spread: *const syntax_tree.Node,
    is_last: bool,
) SyntaxError!void {
    assert(spread.data == .spread_element);
    assert(spread.location.line >= 1);

    if (!is_last or spread.is_parenthesized) {
        return parser_module.fail(
            parser,
            spread.location,
            "A rest element must be last, with no comma or default after it.",
        );
    }
}

//
// Turns the parameters of an arrow function, `parameters`, which the parser read as expressions
// in the parentheses before `=>` or as the one name, into binding patterns in place, and declares
// every name they bind as a parameter in the current scope, the arrow function's. A parameter can
// be a name other than `eval` and `arguments`, an object or array pattern of names, any of those
// with a default, or a rest element last. It clears the pending `{ a = 1 }` initializer of
// parser.cover_initializer_location, since the parameters consumed it.
//
pub fn to_parameters(gpa: Allocator, parser: *Parser, parameters: NodeList) ParseError!void {
    const items = syntax_tree.node_list_items(parser.tree, parameters);
    assert(items.len == parameters.count);

    for (items, 0..) |item, index| {
        const parameter = parser_module.node_pointer(parser, item);
        if (parameter.data == .spread_element) {
            const argument = parameter.data.spread_element;
            try __check_rest_is_last(parser, parameter, index + 1 == items.len);
            parameter.data = .{ .rest_element = argument };
            try __to_parameters_rest_target(gpa, parser, argument);
            continue;
        }
        try __to_parameters_element(gpa, parser, item);
    }
    parser.cover_initializer_location = null;
}

//
// Turns `node`, one parameter or one element of a binding pattern, into a binding target with an
// optional default: `target = value` becomes an AssignmentPattern whose target is turned too.
//
pub fn __to_parameters_element(gpa: Allocator, parser: *Parser, node: NodeIndex) ParseError!void {
    const element = parser_module.node_pointer(parser, node);
    assert(element.location.line >= 1);

    switch (element.data) {
        .assignment_expression => |assignment| {
            if (element.is_parenthesized) {
                return __to_parameters_fail_parenthesized(parser, element.location);
            }
            if (assignment.operator != .@"=") {
                return parser_module.fail(
                    parser,
                    element.location,
                    "A default value in a pattern takes `=`, not a compound operator.",
                );
            }
            element.data = .{
                .assignment_pattern = .{
                    .left = assignment.left,
                    .right = assignment.right,
                },
            };
            try __to_parameters_target(gpa, parser, assignment.left);
        },
        .assignment_pattern => |pattern| {
            try __to_parameters_target(gpa, parser, pattern.left);
        },
        else => try __to_parameters_target(gpa, parser, node),
    }
}

//
// Turns `node` into a binding target with no default, a name or a pattern, and declares the names
// it binds as parameters. A pattern an assignment inside the parameters already turned is
// checked again, because a binding cannot hold the member expressions an assignment pattern can.
//
pub fn __to_parameters_target(gpa: Allocator, parser: *Parser, node: NodeIndex) ParseError!void {
    try stack_guard.check(parser.current.location);
    const target = parser_module.node_pointer(parser, node);
    assert(target.location.line >= 1);

    if (target.is_parenthesized) {
        return __to_parameters_fail_parenthesized(parser, target.location);
    }
    switch (target.data) {
        .identifier => |name| {
            try __check_assignable_name(parser, name, target.location);
            parser_module.forget_reference(parser, node);
            const bytes = syntax_tree.string_bytes(parser.tree, name);
            try parse_scopes.declare(gpa, parser, bytes, .parameter, target.location);
        },
        .object_expression, .object_pattern => |list| {
            target.data = .{ .object_pattern = list };
            try __to_parameters_properties(gpa, parser, list);
        },
        .array_expression, .array_pattern => |list| {
            target.data = .{ .array_pattern = list };
            try __to_parameters_elements(gpa, parser, list);
        },
        else => {
            return parser_module.fail(
                parser,
                target.location,
                "A parameter must be a name or a pattern of names.",
            );
        },
    }
}

//
// Turns the target of a rest element, `node`, into a binding target, which cannot have a default.
//
pub fn __to_parameters_rest_target(
    gpa: Allocator,
    parser: *Parser,
    node: NodeIndex,
) ParseError!void {
    const target = parser_module.node_pointer(parser, node);
    assert(target.location.line >= 1);

    const data = target.data;
    if (data == .assignment_expression or data == .assignment_pattern) {
        return parser_module.fail(
            parser,
            target.location,
            "A rest element cannot have a default value.",
        );
    }
    try __to_parameters_target(gpa, parser, node);
}

//
// Turns the elements of an array literal or pattern, `list`, into the elements of a binding
// ArrayPattern: holes stay, a rest element must be last with no comma after it, and every other
// element becomes a binding element.
//
pub fn __to_parameters_elements(gpa: Allocator, parser: *Parser, list: NodeList) ParseError!void {
    const items = syntax_tree.node_list_items(parser.tree, list);
    assert(items.len == list.count);

    for (items, 0..) |item, index| {
        const element = parser_module.node_pointer(parser, item);
        switch (element.data) {
            .array_hole => {},
            .spread_element => |argument| {
                try __check_rest_is_last(parser, element, index + 1 == items.len);
                element.data = .{ .rest_element = argument };
                try __to_parameters_rest_target(gpa, parser, argument);
            },
            .rest_element => |argument| {
                try __to_parameters_rest_target(gpa, parser, argument);
            },
            else => try __to_parameters_element(gpa, parser, item),
        }
    }
}

//
// Turns the properties of an object literal or pattern, `list`, into the properties of a binding
// ObjectPattern: each property's value becomes a binding element, and a rest element,
// last with no comma after it, must bind a name.
//
pub fn __to_parameters_properties(
    gpa: Allocator,
    parser: *Parser,
    list: NodeList,
) ParseError!void {
    const items = syntax_tree.node_list_items(parser.tree, list);
    assert(items.len == list.count);

    for (items, 0..) |item, index| {
        const property = parser_module.node_pointer(parser, item);
        switch (property.data) {
            .property => |data| {
                if (data.kind != .init or data.is_method) {
                    return parser_module.fail(
                        parser,
                        property.location,
                        "A pattern cannot hold a method, getter or setter.",
                    );
                }
                try __to_parameters_element(gpa, parser, data.value);
            },
            else => {
                var argument: NodeIndex = undefined;
                if (property.data == .spread_element) {
                    argument = property.data.spread_element;
                    try __check_rest_is_last(parser, property, index + 1 == items.len);
                    property.data = .{ .rest_element = argument };
                } else {
                    argument = property.data.rest_element;
                }
                const argument_node = parser_module.node_pointer(parser, argument);
                if (argument_node.data != .identifier) {
                    return parser_module.fail(
                        parser,
                        argument_node.location,
                        "The rest element of an object pattern must be a name.",
                    );
                }
                try __to_parameters_target(gpa, parser, argument);
            },
        }
    }
}

//
// Reports a parameter, or a part of one, written in parentheses, which a binding cannot be.
//
pub fn __to_parameters_fail_parenthesized(parser: *Parser, location: SourceLocation) SyntaxError {
    assert(location.line >= 1);
    return parser_module.fail(parser, location, "A parameter cannot be in parentheses.");
}

//
// Reports an error at the first of `parameters` that is not a name alone, when
// `is_simple_required`, as for a function whose body starts with "use strict", which needs what
// the specification calls a simple parameter list.
//
pub fn check_parameters(
    gpa: Allocator,
    parser: *Parser,
    parameters: NodeList,
    is_simple_required: bool,
) ParseError!void {
    assert(parameters.start + parameters.count <= parser.tree.extra.items.len);
    _ = gpa;

    if (!is_simple_required) {
        return;
    }
    for (syntax_tree.node_list_items(parser.tree, parameters)) |item| {
        const parameter = syntax_tree.node_at(parser.tree, item);
        if (parameter.data != .identifier) {
            return parser_module.fail(
                parser,
                parameter.location,
                "A function with defaults, patterns or a rest parameter cannot be \"use strict\".",
            );
        }
    }
}

//
// Reports an error at the first of `parameters`, a simple parameter list read as non-strict mode
// code, whose name strict mode code cannot bind: a word strict mode reserves, `eval` or
// `arguments`. A function whose body starts with "use strict" is strict mode code from its
// parameters on.
//
pub fn check_strict_parameter_names(parser: *Parser, parameters: NodeList) SyntaxError!void {
    assert(parser.context.is_strict);

    for (syntax_tree.node_list_items(parser.tree, parameters)) |item| {
        try __check_strict_name(parser, item);
    }
}

//
// Reports an error when `name`, the Identifier naming a function read in non-strict code, is a
// name strict mode code cannot bind, because the function's body starts with "use strict".
//
pub fn check_strict_binding_name(parser: *Parser, name: NodeIndex) SyntaxError!void {
    const was_strict = parser.context.is_strict;
    parser.context.is_strict = true;
    defer parser.context.is_strict = was_strict;
    try __check_strict_name(parser, name);
}

//
// Reports an error when the Identifier `item` is a word strict mode reserves, `eval` or
// `arguments`, with strict mode code's rules in place.
//
pub fn __check_strict_name(parser: *Parser, item: NodeIndex) SyntaxError!void {
    assert(parser.context.is_strict);

    const node = syntax_tree.node_at(parser.tree, item);
    assert(node.data == .identifier);
    const bytes = syntax_tree.string_bytes(parser.tree, node.data.identifier);
    if (tokenizer_module.is_reserved_word(tokenizer_module.keyword_of(bytes))) {
        return parser_module.fail(parser, node.location, "This reserved word cannot be a name.");
    }
    try __check_assignable_name(parser, node.data.identifier, node.location);
}

test {
    _ = @import("ts-parse-patterns.test.zig");
}
