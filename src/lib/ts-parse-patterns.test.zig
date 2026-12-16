//
// Tests ts-parse-patterns.zig, with the helpers of ts-parse-operators.test.zig: each function is
// called on a parser reading a short source and its tree is compared with the tree acorn builds for
// the same source, under checkAllAllocationFailures. The conversions run on an expression parsed
// first, as an assignment or an arrow function parses it before it meets the `=` or `=>`.
//

const std = @import("std");
const operators_test = @import("ts-parse-operators.test.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("ts-parser.zig");
const parse_member_call = @import("ts-parse-member-call.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_patterns = @import("ts-parse-patterns.zig");
const parse_primary = @import("ts-parse-primary.zig");
const syntax_tree = @import("syntax-tree.zig");

const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const expect_parse = operators_test.expect_parse;
const expect_parse_error = operators_test.expect_parse_error;
const setup_module = operators_test.setup_module;
const setup_function = operators_test.setup_function;

//
// Calls parse_patterns.parse_binding_target for a `let` declaration.
//
pub fn parse_binding_target_lexical(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_patterns.parse_binding_target(gpa, parser, .lexical);
}

//
// Calls parse_patterns.parse_binding_target for a parameter.
//
pub fn parse_binding_target_parameter(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_patterns.parse_binding_target(gpa, parser, .parameter);
}

//
// Calls parse_patterns.parse_binding_element for a parameter.
//
pub fn parse_binding_element_parameter(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_patterns.parse_binding_element(gpa, parser, .parameter);
}

//
// Calls parse_patterns.parse_bound_identifier for a `var` declaration.
//
pub fn parse_bound_identifier_var(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_patterns.parse_bound_identifier(gpa, parser, .var_binding);
}

//
// Calls parse_patterns.parse_array_binding_pattern for a `let` declaration.
//
pub fn parse_array_binding_pattern_lexical(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_patterns.parse_array_binding_pattern(gpa, parser, .lexical);
}

//
// Calls parse_patterns.parse_object_binding_pattern for a `let` declaration.
//
pub fn parse_object_binding_pattern_lexical(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_patterns.parse_object_binding_pattern(gpa, parser, .lexical);
}

//
// Calls parse_patterns.parse_binding_property for a `let` declaration.
//
pub fn parse_binding_property_lexical(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_patterns.parse_binding_property(gpa, parser, .lexical);
}

//
// Parses a conditional expression in its cover form, as the left side of an assignment, and
// returns it once parse_patterns.to_assignment_target has turned it into the target of `=`.
//
pub fn to_assignment_target_plain(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const node = try parse_operators.parse_conditional_expression(gpa, parser, .{
        .allow_in = true,
        .can_be_arrow = false,
    });
    try parse_patterns.to_assignment_target(gpa, parser, node, true);
    return node;
}

//
// Parses a conditional expression in its cover form and returns it once
// parse_patterns.to_assignment_target has checked it as the target of a compound assignment.
//
pub fn to_assignment_target_compound(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const node = try parse_operators.parse_conditional_expression(gpa, parser, .{
        .allow_in = true,
        .can_be_arrow = false,
    });
    try parse_patterns.to_assignment_target(gpa, parser, node, false);
    return node;
}

//
// Parses a unary expression and returns it once parse_patterns.check_simple_assignment_target
// has checked it.
//
pub fn check_simple_assignment_target_after_unary(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const node = try parse_operators.parse_unary_expression(gpa, parser, .{
        .allow_in = true,
        .can_be_arrow = false,
        .saw_unary = false,
        .is_update_operand = false,
    });
    try parse_patterns.check_simple_assignment_target(parser, node);
    return node;
}

//
// Parses an argument list in its cover form, as an arrow function's parameters before the `=>`,
// turns it into parameters with parse_patterns.to_parameters, and returns an ArrayExpression of
// them, so the test can print them.
//
pub fn to_parameters_after_arguments(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const parameters = try parse_member_call.parse_arguments(gpa, parser, true);
    try parse_patterns.to_parameters(gpa, parser, parameters);
    return parser_module.add_node(gpa, parser, location, .{ .array_expression = parameters });
}

//
// Parses an argument list in its cover form, turns it into parameters, checks them with
// parse_patterns.check_parameters as the parameters of a function with "use strict", and returns
// an ArrayExpression of them.
//
pub fn check_parameters_simple(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const parameters = try parse_member_call.parse_arguments(gpa, parser, true);
    try parse_patterns.to_parameters(gpa, parser, parameters);
    try parse_patterns.check_parameters(gpa, parser, parameters, true);
    return parser_module.add_node(gpa, parser, location, .{ .array_expression = parameters });
}

//
// Like check_parameters_simple, but for a function without "use strict", whose parameters can
// be anything.
//
pub fn check_parameters_any(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const parameters = try parse_member_call.parse_arguments(gpa, parser, true);
    try parse_patterns.to_parameters(gpa, parser, parameters);
    try parse_patterns.check_parameters(gpa, parser, parameters, false);
    return parser_module.add_node(gpa, parser, location, .{ .array_expression = parameters });
}

//
// Returns the list of elements or properties of `node`, an array or object literal or pattern.
//
pub fn node_list_of(parser: *const Parser, node: NodeIndex) NodeList {
    switch (syntax_tree.node_at(parser.tree, node).data) {
        .array_expression,
        .object_expression,
        .array_pattern,
        .object_pattern,
        => |list| return list,
        else => unreachable,
    }
}

//
// Parses a name and calls parse_patterns.__check_assignable_name on it.
//
pub fn check_assignable_name_after_name(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const node = try parser_module.parse_identifier_reference(gpa, parser);
    const target = syntax_tree.node_at(parser.tree, node);
    try parse_patterns.__check_assignable_name(parser, target.data.identifier, target.location);
    return node;
}

//
// Parses a conditional expression in its cover form and calls
// parse_patterns.__to_assignment_target_pattern on it.
//
pub fn to_assignment_target_pattern_after_conditional(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const node = try parse_operators.parse_conditional_expression(gpa, parser, .{
        .allow_in = true,
        .can_be_arrow = false,
    });
    try parse_patterns.__to_assignment_target_pattern(parser, node);
    return node;
}

//
// Parses an assignment expression in its cover form and calls
// parse_patterns.__to_assignment_target_element on it.
//
pub fn to_assignment_target_element_after_assignment(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const node = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
    try parse_patterns.__to_assignment_target_element(parser, node);
    return node;
}

//
// Parses an object literal and calls parse_patterns.__to_assignment_target_element on the value
// of its first property, returning that value.
//
pub fn to_assignment_target_element_of_first_value(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const object = try parse_primary.parse_object_literal(gpa, parser);
    const first = syntax_tree.node_list_items(parser.tree, node_list_of(parser, object))[0];
    const value = syntax_tree.node_at(parser.tree, first).data.property.value;
    try parse_patterns.__to_assignment_target_element(parser, value);
    return value;
}

//
// Parses an array literal and calls parse_patterns.__to_assignment_target_elements on its
// elements, returning the array, which stays an ArrayExpression.
//
pub fn to_assignment_target_elements_of_array(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const array = try parse_primary.parse_array_literal(gpa, parser);
    try parse_patterns.__to_assignment_target_elements(parser, node_list_of(parser, array));
    return array;
}

//
// Parses an object literal and calls parse_patterns.__to_assignment_target_properties on its
// properties, returning the object, which stays an ObjectExpression.
//
pub fn to_assignment_target_properties_of_object(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const object = try parse_primary.parse_object_literal(gpa, parser);
    try parse_patterns.__to_assignment_target_properties(parser, node_list_of(parser, object));
    return object;
}

//
// Parses an array literal and calls parse_patterns.__check_rest_is_last on its first element, a
// spread element, as the last element when the array has one element.
//
pub fn check_rest_is_last_of_first_element(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const array = try parse_primary.parse_array_literal(gpa, parser);
    const items = syntax_tree.node_list_items(parser.tree, node_list_of(parser, array));
    const spread = syntax_tree.node_at(parser.tree, items[0]);
    try parse_patterns.__check_rest_is_last(parser, spread, items.len == 1);
    return array;
}

//
// Parses an assignment expression in its cover form and calls
// parse_patterns.__to_parameters_element on it.
//
pub fn to_parameters_element_after_assignment(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const node = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
    try parse_patterns.__to_parameters_element(gpa, parser, node);
    return node;
}

//
// Parses an object literal and calls parse_patterns.__to_parameters_element on the value of its
// first property, returning that value.
//
pub fn to_parameters_element_of_first_value(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const object = try parse_primary.parse_object_literal(gpa, parser);
    const first = syntax_tree.node_list_items(parser.tree, node_list_of(parser, object))[0];
    const value = syntax_tree.node_at(parser.tree, first).data.property.value;
    try parse_patterns.__to_parameters_element(gpa, parser, value);
    return value;
}

//
// Parses an assignment expression in its cover form and calls
// parse_patterns.__to_parameters_target on it.
//
pub fn to_parameters_target_after_assignment(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const node = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
    try parse_patterns.__to_parameters_target(gpa, parser, node);
    return node;
}

//
// Parses an assignment expression in its cover form and calls
// parse_patterns.__to_parameters_rest_target on it.
//
pub fn to_parameters_rest_target_after_assignment(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const node = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
    try parse_patterns.__to_parameters_rest_target(gpa, parser, node);
    return node;
}

//
// Parses an assignment expression in its cover form, an array or object literal or an
// assignment to one, and calls parse_patterns.__to_parameters_elements on the elements of the
// literal or of the pattern the assignment made of it. Returns the literal or pattern.
//
pub fn to_parameters_elements_of_array(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const array = try parse_pattern_or_literal(gpa, parser);
    try parse_patterns.__to_parameters_elements(gpa, parser, node_list_of(parser, array));
    return array;
}

//
// Like to_parameters_elements_of_array, for parse_patterns.__to_parameters_properties.
//
pub fn to_parameters_properties_of_object(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const object = try parse_pattern_or_literal(gpa, parser);
    try parse_patterns.__to_parameters_properties(gpa, parser, node_list_of(parser, object));
    return object;
}

//
// Parses an assignment expression in its cover form and returns it, or the left side when it is
// an assignment, which `=` turned into a pattern.
//
pub fn parse_pattern_or_literal(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const node = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
    const data = syntax_tree.node_at(parser.tree, node).data;
    if (data == .assignment_expression) {
        return data.assignment_expression.left;
    }
    return node;
}

test "__to_parameters_fail_parenthesized" {
    const gpa = std.testing.allocator;
    var test_parser: operators_test.TestParser = undefined;
    defer operators_test.deinit_test_parser(gpa, &test_parser);
    try operators_test.init_test_parser(gpa, &test_parser, "a", setup_module);
    const location: diagnostic_module.SourceLocation = .{
        .line = 3,
        .column = 7,
    };
    try std.testing.expectEqual(
        error.InvalidSyntax,
        parse_patterns.__to_parameters_fail_parenthesized(&test_parser.parser, location),
    );
    try std.testing.expectEqualStrings(
        "A parameter cannot be in parentheses.",
        test_parser.diagnostic.message,
    );
    try std.testing.expectEqual(3, test_parser.diagnostic.location.line);
    try std.testing.expectEqual(7, test_parser.diagnostic.location.column);
}

//
// The cases below run the functions under test on short sources.
//

test "parse_binding_target" {
    try expect_parse(
        "a",
        setup_module,
        parse_binding_target_lexical,
        \\Identifier a
    );
    try expect_parse(
        "[a, , b]",
        setup_module,
        parse_binding_target_lexical,
        \\ArrayPattern
        \\  elements:
        \\    Identifier a
        \\    null
        \\    Identifier b
    );
    try expect_parse(
        "{a, b: c}",
        setup_module,
        parse_binding_target_lexical,
        \\ObjectPattern
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Identifier b
        \\      value: Identifier c
    );
    try expect_parse(
        "[a, {b}]",
        setup_function,
        parse_binding_target_parameter,
        \\ArrayPattern
        \\  elements:
        \\    Identifier a
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier b
        \\          value: Identifier b
    );
    try expect_parse_error(
        "eval",
        setup_module,
        parse_binding_target_lexical,
        1,
        1,
        "A module cannot declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "arguments",
        setup_module,
        parse_binding_target_lexical,
        1,
        1,
        "A module cannot declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "if",
        setup_module,
        parse_binding_target_lexical,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "await",
        setup_module,
        parse_binding_target_lexical,
        1,
        1,
        "`await` is a reserved word in a module.",
    );
    try expect_parse_error(
        "(a)",
        setup_module,
        parse_binding_target_lexical,
        1,
        1,
        "Expected a name here.",
    );
    try expect_parse_error(
        "let",
        setup_module,
        parse_binding_target_lexical,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "[a, a]",
        setup_module,
        parse_binding_target_lexical,
        1,
        5,
        "This name is already declared in this scope.",
    );
}

test "parse_binding_element" {
    try expect_parse(
        "a",
        setup_function,
        parse_binding_element_parameter,
        \\Identifier a
    );
    try expect_parse(
        "a = 1",
        setup_function,
        parse_binding_element_parameter,
        \\AssignmentPattern
        \\  left: Identifier a
        \\  right: Literal 1
    );
    try expect_parse(
        "[a] = [b, c]",
        setup_function,
        parse_binding_element_parameter,
        \\AssignmentPattern
        \\  left: ArrayPattern
        \\    elements:
        \\      Identifier a
        \\  right: ArrayExpression
        \\    elements:
        \\      Identifier b
        \\      Identifier c
    );
    try expect_parse(
        "{a} = b ? c : d",
        setup_function,
        parse_binding_element_parameter,
        \\AssignmentPattern
        \\  left: ObjectPattern
        \\    properties:
        \\      Property shorthand kind=init
        \\        key: Identifier a
        \\        value: Identifier a
        \\  right: ConditionalExpression
        \\    test: Identifier b
        \\    consequent: Identifier c
        \\    alternate: Identifier d
    );
    try expect_parse_error(
        "a = {b = 1}",
        setup_function,
        parse_binding_element_parameter,
        1,
        8,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "a =",
        setup_function,
        parse_binding_element_parameter,
        1,
        4,
        "Expected an expression here.",
    );
}

test "parse_bound_identifier" {
    try expect_parse(
        "a",
        setup_module,
        parse_bound_identifier_var,
        \\Identifier a
    );
    try expect_parse(
        "yi\\u0065ld2",
        setup_module,
        parse_bound_identifier_var,
        \\Identifier yield2
    );
    try expect_parse_error(
        "yield",
        setup_module,
        parse_bound_identifier_var,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "eval",
        setup_module,
        parse_bound_identifier_var,
        1,
        1,
        "A module cannot declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "1",
        setup_module,
        parse_bound_identifier_var,
        1,
        1,
        "Expected a name here.",
    );
}

test "parse_array_binding_pattern" {
    try expect_parse(
        "[]",
        setup_module,
        parse_array_binding_pattern_lexical,
        \\ArrayPattern
    );
    try expect_parse(
        "[,]",
        setup_module,
        parse_array_binding_pattern_lexical,
        \\ArrayPattern
        \\  elements:
        \\    null
    );
    try expect_parse(
        "[a,]",
        setup_module,
        parse_array_binding_pattern_lexical,
        \\ArrayPattern
        \\  elements:
        \\    Identifier a
    );
    try expect_parse(
        "[, a, , b = 1]",
        setup_module,
        parse_array_binding_pattern_lexical,
        \\ArrayPattern
        \\  elements:
        \\    null
        \\    Identifier a
        \\    null
        \\    AssignmentPattern
        \\      left: Identifier b
        \\      right: Literal 1
    );
    try expect_parse(
        "[...a]",
        setup_module,
        parse_array_binding_pattern_lexical,
        \\ArrayPattern
        \\  elements:
        \\    RestElement
        \\      argument: Identifier a
    );
    try expect_parse(
        "[a, ...[b, c]]",
        setup_module,
        parse_array_binding_pattern_lexical,
        \\ArrayPattern
        \\  elements:
        \\    Identifier a
        \\    RestElement
        \\      argument: ArrayPattern
        \\        elements:
        \\          Identifier b
        \\          Identifier c
    );
    try expect_parse(
        "[...{a, b}]",
        setup_module,
        parse_array_binding_pattern_lexical,
        \\ArrayPattern
        \\  elements:
        \\    RestElement
        \\      argument: ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier a
        \\            value: Identifier a
        \\          Property shorthand kind=init
        \\            key: Identifier b
        \\            value: Identifier b
    );
    try expect_parse(
        "[[a], {b} = {}]",
        setup_module,
        parse_array_binding_pattern_lexical,
        \\ArrayPattern
        \\  elements:
        \\    ArrayPattern
        \\      elements:
        \\        Identifier a
        \\    AssignmentPattern
        \\      left: ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier b
        \\            value: Identifier b
        \\      right: ObjectExpression
    );
    try expect_parse_error(
        "[...a,]",
        setup_module,
        parse_array_binding_pattern_lexical,
        1,
        6,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "[...a, b]",
        setup_module,
        parse_array_binding_pattern_lexical,
        1,
        6,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "[...a = 1]",
        setup_module,
        parse_array_binding_pattern_lexical,
        1,
        7,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "[a b]",
        setup_module,
        parse_array_binding_pattern_lexical,
        1,
        4,
        "Expected `,` or `]` here.",
    );
    try expect_parse_error(
        "[a",
        setup_module,
        parse_array_binding_pattern_lexical,
        1,
        3,
        "Expected `,` or `]` here.",
    );
    try expect_parse_error(
        "[a.b]",
        setup_module,
        parse_array_binding_pattern_lexical,
        1,
        3,
        "Expected `,` or `]` here.",
    );
    try expect_parse_error(
        "[...]",
        setup_module,
        parse_array_binding_pattern_lexical,
        1,
        5,
        "Expected a name here.",
    );
}

test "parse_object_binding_pattern" {
    try expect_parse(
        "{}",
        setup_module,
        parse_object_binding_pattern_lexical,
        \\ObjectPattern
    );
    try expect_parse(
        "{a,}",
        setup_module,
        parse_object_binding_pattern_lexical,
        \\ObjectPattern
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
    );
    try expect_parse(
        "{a, b = 1, c: d, e: [f] = g}",
        setup_module,
        parse_object_binding_pattern_lexical,
        \\ObjectPattern
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    Property shorthand kind=init
        \\      key: Identifier b
        \\      value: AssignmentPattern
        \\        left: Identifier b
        \\        right: Literal 1
        \\    Property kind=init
        \\      key: Identifier c
        \\      value: Identifier d
        \\    Property kind=init
        \\      key: Identifier e
        \\      value: AssignmentPattern
        \\        left: ArrayPattern
        \\          elements:
        \\            Identifier f
        \\        right: Identifier g
    );
    try expect_parse(
        "{\"a\": b, 1: c, [d]: e, if: f}",
        setup_module,
        parse_object_binding_pattern_lexical,
        \\ObjectPattern
        \\  properties:
        \\    Property kind=init
        \\      key: Literal "a"
        \\      value: Identifier b
        \\    Property kind=init
        \\      key: Literal 1
        \\      value: Identifier c
        \\    Property computed kind=init
        \\      key: Identifier d
        \\      value: Identifier e
        \\    Property kind=init
        \\      key: Identifier if
        \\      value: Identifier f
    );
    try expect_parse(
        "{a, ...b}",
        setup_module,
        parse_object_binding_pattern_lexical,
        \\ObjectPattern
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    RestElement
        \\      argument: Identifier b
    );
    try expect_parse_error(
        "{...b,}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        6,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "{...b, c}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        6,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "{...[b]}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        5,
        "Expected a name here.",
    );
    try expect_parse_error(
        "{...{b}}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        5,
        "Expected a name here.",
    );
    try expect_parse_error(
        "{a b}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        4,
        "Expected `:` here.",
    );
    try expect_parse_error(
        "{a",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        3,
        "Expected `:` here.",
    );
    try expect_parse_error(
        "{if}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        2,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "{a: 1}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        5,
        "Expected a name here.",
    );
    try expect_parse_error(
        "{a() {}}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        3,
        "Expected `:` here.",
    );
    try expect_parse_error(
        "{eval}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        2,
        "A module cannot declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "{a, a}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        5,
        "This name is already declared in this scope.",
    );
    try expect_parse_error(
        "{a: b c}",
        setup_module,
        parse_object_binding_pattern_lexical,
        1,
        7,
        "Expected `,` or `}` here.",
    );
}

test "parse_binding_property" {
    try expect_parse(
        "a = 1",
        setup_module,
        parse_binding_property_lexical,
        \\Property shorthand kind=init
        \\  key: Identifier a
        \\  value: AssignmentPattern
        \\    left: Identifier a
        \\    right: Literal 1
    );
    try expect_parse(
        "a: b",
        setup_module,
        parse_binding_property_lexical,
        \\Property kind=init
        \\  key: Identifier a
        \\  value: Identifier b
    );
    try expect_parse(
        "[a]: b",
        setup_module,
        parse_binding_property_lexical,
        \\Property computed kind=init
        \\  key: Identifier a
        \\  value: Identifier b
    );
    try expect_parse_error(
        "a",
        setup_module,
        parse_binding_property_lexical,
        1,
        2,
        "Expected `:` here.",
    );
}

test "to_assignment_target" {
    try expect_parse(
        "a",
        setup_module,
        to_assignment_target_plain,
        \\Identifier a
    );
    try expect_parse(
        "a.b",
        setup_module,
        to_assignment_target_plain,
        \\MemberExpression
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse(
        "a[b]",
        setup_module,
        to_assignment_target_plain,
        \\MemberExpression computed
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse(
        "(a)",
        setup_module,
        to_assignment_target_plain,
        \\Identifier a
    );
    try expect_parse(
        "(a.b)",
        setup_module,
        to_assignment_target_plain,
        \\MemberExpression
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse(
        "[a, , b.c, [d], {e}]",
        setup_module,
        to_assignment_target_plain,
        \\ArrayPattern
        \\  elements:
        \\    Identifier a
        \\    null
        \\    MemberExpression
        \\      object: Identifier b
        \\      property: Identifier c
        \\    ArrayPattern
        \\      elements:
        \\        Identifier d
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier e
        \\          value: Identifier e
    );
    try expect_parse(
        "[a = 1, [b] = c, {d} = e]",
        setup_module,
        to_assignment_target_plain,
        \\ArrayPattern
        \\  elements:
        \\    AssignmentPattern
        \\      left: Identifier a
        \\      right: Literal 1
        \\    AssignmentPattern
        \\      left: ArrayPattern
        \\        elements:
        \\          Identifier b
        \\      right: Identifier c
        \\    AssignmentPattern
        \\      left: ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier d
        \\            value: Identifier d
        \\      right: Identifier e
    );
    try expect_parse(
        "[...a]",
        setup_module,
        to_assignment_target_plain,
        \\ArrayPattern
        \\  elements:
        \\    RestElement
        \\      argument: Identifier a
    );
    try expect_parse(
        "[...a.b]",
        setup_module,
        to_assignment_target_plain,
        \\ArrayPattern
        \\  elements:
        \\    RestElement
        \\      argument: MemberExpression
        \\        object: Identifier a
        \\        property: Identifier b
    );
    try expect_parse(
        "[...[a]]",
        setup_module,
        to_assignment_target_plain,
        \\ArrayPattern
        \\  elements:
        \\    RestElement
        \\      argument: ArrayPattern
        \\        elements:
        \\          Identifier a
    );
    try expect_parse(
        "[(a), (b.c)]",
        setup_module,
        to_assignment_target_plain,
        \\ArrayPattern
        \\  elements:
        \\    Identifier a
        \\    MemberExpression
        \\      object: Identifier b
        \\      property: Identifier c
    );
    try expect_parse(
        "{a, b: c, d = 1, e: f = 2, g: [h], i: {j}}",
        setup_module,
        to_assignment_target_plain,
        \\ObjectPattern
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Identifier b
        \\      value: Identifier c
        \\    Property shorthand kind=init
        \\      key: Identifier d
        \\      value: AssignmentPattern
        \\        left: Identifier d
        \\        right: Literal 1
        \\    Property kind=init
        \\      key: Identifier e
        \\      value: AssignmentPattern
        \\        left: Identifier f
        \\        right: Literal 2
        \\    Property kind=init
        \\      key: Identifier g
        \\      value: ArrayPattern
        \\        elements:
        \\          Identifier h
        \\    Property kind=init
        \\      key: Identifier i
        \\      value: ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier j
        \\            value: Identifier j
    );
    try expect_parse(
        "{a: (b), c: (d.e)}",
        setup_module,
        to_assignment_target_plain,
        \\ObjectPattern
        \\  properties:
        \\    Property kind=init
        \\      key: Identifier a
        \\      value: Identifier b
        \\    Property kind=init
        \\      key: Identifier c
        \\      value: MemberExpression
        \\        object: Identifier d
        \\        property: Identifier e
    );
    try expect_parse(
        "{...a}",
        setup_module,
        to_assignment_target_plain,
        \\ObjectPattern
        \\  properties:
        \\    RestElement
        \\      argument: Identifier a
    );
    try expect_parse(
        "{...a.b}",
        setup_module,
        to_assignment_target_plain,
        \\ObjectPattern
        \\  properties:
        \\    RestElement
        \\      argument: MemberExpression
        \\        object: Identifier a
        \\        property: Identifier b
    );
    try expect_parse(
        "{...(a)}",
        setup_module,
        to_assignment_target_plain,
        \\ObjectPattern
        \\  properties:
        \\    RestElement
        \\      argument: Identifier a
    );
    try expect_parse(
        "{[a]: b, \"c\": d, 1: e}",
        setup_module,
        to_assignment_target_plain,
        \\ObjectPattern
        \\  properties:
        \\    Property computed kind=init
        \\      key: Identifier a
        \\      value: Identifier b
        \\    Property kind=init
        \\      key: Literal "c"
        \\      value: Identifier d
        \\    Property kind=init
        \\      key: Literal 1
        \\      value: Identifier e
    );
    try expect_parse(
        "[{a = 1}]",
        setup_module,
        to_assignment_target_plain,
        \\ArrayPattern
        \\  elements:
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
    );
    try expect_parse(
        "{a: {b = 1} = {}}",
        setup_module,
        to_assignment_target_plain,
        \\ObjectPattern
        \\  properties:
        \\    Property kind=init
        \\      key: Identifier a
        \\      value: AssignmentPattern
        \\        left: ObjectPattern
        \\          properties:
        \\            Property shorthand kind=init
        \\              key: Identifier b
        \\              value: AssignmentPattern
        \\                left: Identifier b
        \\                right: Literal 1
        \\        right: ObjectExpression
    );
    try expect_parse(
        "{__proto__: a, __proto__: b}",
        setup_module,
        to_assignment_target_plain,
        \\ObjectPattern
        \\  properties:
        \\    Property kind=init
        \\      key: Identifier __proto__
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Identifier __proto__
        \\      value: Identifier b
    );
    try expect_parse_error(
        "([a])",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A pattern cannot be in parentheses.",
    );
    try expect_parse_error(
        "({a})",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A pattern cannot be in parentheses.",
    );
    try expect_parse_error(
        "[([a])]",
        setup_module,
        to_assignment_target_plain,
        1,
        3,
        "A pattern cannot be in parentheses.",
    );
    try expect_parse_error(
        "[(a = 1)]",
        setup_module,
        to_assignment_target_plain,
        1,
        3,
        "A target with a default cannot be in parentheses.",
    );
    try expect_parse_error(
        "[a += 1]",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A default value in a pattern takes `=`, not a compound operator.",
    );
    try expect_parse_error(
        "{a: b += 1}",
        setup_module,
        to_assignment_target_plain,
        1,
        5,
        "A default value in a pattern takes `=`, not a compound operator.",
    );
    try expect_parse_error(
        "[...a, b]",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "[...a,]",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "[...a = 1]",
        setup_module,
        to_assignment_target_plain,
        1,
        5,
        "A rest element cannot have a default value.",
    );
    try expect_parse_error(
        "{...a, b}",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "{...a,}",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "{...[a]}",
        setup_module,
        to_assignment_target_plain,
        1,
        5,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "{...{a}}",
        setup_module,
        to_assignment_target_plain,
        1,
        5,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "{a() {}}",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A pattern cannot hold a method, getter or setter.",
    );
    try expect_parse_error(
        "{get a() {}}",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A pattern cannot hold a method, getter or setter.",
    );
    try expect_parse_error(
        "{set a(b) {}}",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A pattern cannot hold a method, getter or setter.",
    );
    try expect_parse_error(
        "[a + 1]",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "{a: 1}",
        setup_module,
        to_assignment_target_plain,
        1,
        5,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "a()",
        setup_module,
        to_assignment_target_plain,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "a?.b",
        setup_module,
        to_assignment_target_plain,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "eval",
        setup_module,
        to_assignment_target_plain,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "[arguments]",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "{eval}",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "{eval = 1}",
        setup_module,
        to_assignment_target_plain,
        1,
        2,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "new.target",
        setup_function,
        to_assignment_target_plain,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "this",
        setup_module,
        to_assignment_target_plain,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "1",
        setup_module,
        to_assignment_target_plain,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse(
        "a",
        setup_module,
        to_assignment_target_compound,
        \\Identifier a
    );
    try expect_parse(
        "a.b",
        setup_module,
        to_assignment_target_compound,
        \\MemberExpression
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse_error(
        "[a]",
        setup_module,
        to_assignment_target_compound,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "{a}",
        setup_module,
        to_assignment_target_compound,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "arguments",
        setup_module,
        to_assignment_target_compound,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
}

test "check_simple_assignment_target" {
    try expect_parse(
        "a",
        setup_module,
        check_simple_assignment_target_after_unary,
        \\Identifier a
    );
    try expect_parse(
        "a[0]",
        setup_module,
        check_simple_assignment_target_after_unary,
        \\MemberExpression computed
        \\  object: Identifier a
        \\  property: Literal 0
    );
    try expect_parse(
        "(a.b)",
        setup_module,
        check_simple_assignment_target_after_unary,
        \\MemberExpression
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse_error(
        "(a + b)",
        setup_module,
        check_simple_assignment_target_after_unary,
        1,
        2,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "eval",
        setup_module,
        check_simple_assignment_target_after_unary,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "super",
        setup_function,
        check_simple_assignment_target_after_unary,
        1,
        6,
        "Expected `.`, `[` or `(` after `super`.",
    );
}

test "to_parameters" {
    try expect_parse(
        "()",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
    );
    try expect_parse(
        "(a, b = 1, [c, , d = 2], {e, f: g, h = 3}, ...i)",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
        \\  elements:
        \\    Identifier a
        \\    AssignmentPattern
        \\      left: Identifier b
        \\      right: Literal 1
        \\    ArrayPattern
        \\      elements:
        \\        Identifier c
        \\        null
        \\        AssignmentPattern
        \\          left: Identifier d
        \\          right: Literal 2
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier e
        \\          value: Identifier e
        \\        Property kind=init
        \\          key: Identifier f
        \\          value: Identifier g
        \\        Property shorthand kind=init
        \\          key: Identifier h
        \\          value: AssignmentPattern
        \\            left: Identifier h
        \\            right: Literal 3
        \\    RestElement
        \\      argument: Identifier i
    );
    try expect_parse(
        "(...[a, ...b])",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
        \\  elements:
        \\    RestElement
        \\      argument: ArrayPattern
        \\        elements:
        \\          Identifier a
        \\          RestElement
        \\            argument: Identifier b
    );
    try expect_parse(
        "(...{a})",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
        \\  elements:
        \\    RestElement
        \\      argument: ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier a
        \\            value: Identifier a
    );
    try expect_parse(
        "({a, ...b})",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
        \\  elements:
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: Identifier a
        \\        RestElement
        \\          argument: Identifier b
    );
    try expect_parse(
        "({a} = {}, [b] = [])",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
        \\  elements:
        \\    AssignmentPattern
        \\      left: ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier a
        \\            value: Identifier a
        \\      right: ObjectExpression
        \\    AssignmentPattern
        \\      left: ArrayPattern
        \\        elements:
        \\          Identifier b
        \\      right: ArrayExpression
    );
    try expect_parse(
        "([a = 1] = [])",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
        \\  elements:
        \\    AssignmentPattern
        \\      left: ArrayPattern
        \\        elements:
        \\          AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
        \\      right: ArrayExpression
    );
    try expect_parse(
        "({a: [b = 1] = []} = {})",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
        \\  elements:
        \\    AssignmentPattern
        \\      left: ObjectPattern
        \\        properties:
        \\          Property kind=init
        \\            key: Identifier a
        \\            value: AssignmentPattern
        \\              left: ArrayPattern
        \\                elements:
        \\                  AssignmentPattern
        \\                    left: Identifier b
        \\                    right: Literal 1
        \\              right: ArrayExpression
        \\      right: ObjectExpression
    );
    try expect_parse(
        "({...a} = {}, [...b] = [], [{c = 1}] = [])",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
        \\  elements:
        \\    AssignmentPattern
        \\      left: ObjectPattern
        \\        properties:
        \\          RestElement
        \\            argument: Identifier a
        \\      right: ObjectExpression
        \\    AssignmentPattern
        \\      left: ArrayPattern
        \\        elements:
        \\          RestElement
        \\            argument: Identifier b
        \\      right: ArrayExpression
        \\    AssignmentPattern
        \\      left: ArrayPattern
        \\        elements:
        \\          ObjectPattern
        \\            properties:
        \\              Property shorthand kind=init
        \\                key: Identifier c
        \\                value: AssignmentPattern
        \\                  left: Identifier c
        \\                  right: Literal 1
        \\      right: ArrayExpression
    );
    try expect_parse(
        "({a = 1})",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
        \\  elements:
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
    );
    try expect_parse(
        "([[a]] = [], {b: {c}} = {})",
        setup_function,
        to_parameters_after_arguments,
        \\ArrayExpression
        \\  elements:
        \\    AssignmentPattern
        \\      left: ArrayPattern
        \\        elements:
        \\          ArrayPattern
        \\            elements:
        \\              Identifier a
        \\      right: ArrayExpression
        \\    AssignmentPattern
        \\      left: ObjectPattern
        \\        properties:
        \\          Property kind=init
        \\            key: Identifier b
        \\            value: ObjectPattern
        \\              properties:
        \\                Property shorthand kind=init
        \\                  key: Identifier c
        \\                  value: Identifier c
        \\      right: ObjectExpression
    );
    try expect_parse_error(
        "(a, a)",
        setup_function,
        to_parameters_after_arguments,
        1,
        5,
        "A function cannot have two parameters of the same name.",
    );
    try expect_parse_error(
        "(a, [a])",
        setup_function,
        to_parameters_after_arguments,
        1,
        6,
        "A function cannot have two parameters of the same name.",
    );
    try expect_parse_error(
        "(eval)",
        setup_function,
        to_parameters_after_arguments,
        1,
        2,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "(a.b)",
        setup_function,
        to_parameters_after_arguments,
        1,
        2,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "((a))",
        setup_function,
        to_parameters_after_arguments,
        1,
        3,
        "A parameter cannot be in parentheses.",
    );
    try expect_parse_error(
        "((a) = 1)",
        setup_function,
        to_parameters_after_arguments,
        1,
        3,
        "A parameter cannot be in parentheses.",
    );
    try expect_parse_error(
        "((a = 1))",
        setup_function,
        to_parameters_after_arguments,
        1,
        3,
        "A parameter cannot be in parentheses.",
    );
    try expect_parse_error(
        "([(a)])",
        setup_function,
        to_parameters_after_arguments,
        1,
        4,
        "A parameter cannot be in parentheses.",
    );
    try expect_parse_error(
        "(a += 1)",
        setup_function,
        to_parameters_after_arguments,
        1,
        2,
        "A default value in a pattern takes `=`, not a compound operator.",
    );
    try expect_parse_error(
        "([a += 1])",
        setup_function,
        to_parameters_after_arguments,
        1,
        3,
        "A default value in a pattern takes `=`, not a compound operator.",
    );
    try expect_parse_error(
        "(...a = 1)",
        setup_function,
        to_parameters_after_arguments,
        1,
        5,
        "A rest element cannot have a default value.",
    );
    try expect_parse_error(
        "(...a, b)",
        setup_function,
        to_parameters_after_arguments,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "(...a,)",
        setup_function,
        to_parameters_after_arguments,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "([...a, b])",
        setup_function,
        to_parameters_after_arguments,
        1,
        3,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "([...a = 1])",
        setup_function,
        to_parameters_after_arguments,
        1,
        6,
        "A rest element cannot have a default value.",
    );
    try expect_parse_error(
        "({...a, b})",
        setup_function,
        to_parameters_after_arguments,
        1,
        3,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "({...[a]})",
        setup_function,
        to_parameters_after_arguments,
        1,
        6,
        "The rest element of an object pattern must be a name.",
    );
    try expect_parse_error(
        "({a() {}})",
        setup_function,
        to_parameters_after_arguments,
        1,
        3,
        "A pattern cannot hold a method, getter or setter.",
    );
    try expect_parse_error(
        "({a: 1})",
        setup_function,
        to_parameters_after_arguments,
        1,
        6,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "(1)",
        setup_function,
        to_parameters_after_arguments,
        1,
        2,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "([a] = [], [a] = [])",
        setup_function,
        to_parameters_after_arguments,
        1,
        13,
        "A function cannot have two parameters of the same name.",
    );
    try expect_parse_error(
        "({...a} = {}, a)",
        setup_function,
        to_parameters_after_arguments,
        1,
        15,
        "A function cannot have two parameters of the same name.",
    );
    try expect_parse_error(
        "([...a] = [], a)",
        setup_function,
        to_parameters_after_arguments,
        1,
        15,
        "A function cannot have two parameters of the same name.",
    );
    try expect_parse_error(
        "({...a.b} = {})",
        setup_function,
        to_parameters_after_arguments,
        1,
        6,
        "The rest element of an object pattern must be a name.",
    );
    try expect_parse_error(
        "([...a.b] = [])",
        setup_function,
        to_parameters_after_arguments,
        1,
        6,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "({a: (b)} = {})",
        setup_function,
        to_parameters_after_arguments,
        1,
        7,
        "A parameter cannot be in parentheses.",
    );
    try expect_parse_error(
        "({a: b.c} = {})",
        setup_function,
        to_parameters_after_arguments,
        1,
        6,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "([a.b = 1] = [])",
        setup_function,
        to_parameters_after_arguments,
        1,
        3,
        "A parameter must be a name or a pattern of names.",
    );
}

test "check_parameters" {
    try expect_parse(
        "(a, b)",
        setup_function,
        check_parameters_simple,
        \\ArrayExpression
        \\  elements:
        \\    Identifier a
        \\    Identifier b
    );
    try expect_parse(
        "(a = 1, [b])",
        setup_function,
        check_parameters_any,
        \\ArrayExpression
        \\  elements:
        \\    AssignmentPattern
        \\      left: Identifier a
        \\      right: Literal 1
        \\    ArrayPattern
        \\      elements:
        \\        Identifier b
    );
    try expect_parse_error(
        "(a, b = 1)",
        setup_function,
        check_parameters_simple,
        1,
        5,
        "A function with defaults, patterns or a rest parameter cannot be \"use strict\".",
    );
    try expect_parse_error(
        "([a])",
        setup_function,
        check_parameters_simple,
        1,
        2,
        "A function with defaults, patterns or a rest parameter cannot be \"use strict\".",
    );
    try expect_parse_error(
        "(...a)",
        setup_function,
        check_parameters_simple,
        1,
        2,
        "A function with defaults, patterns or a rest parameter cannot be \"use strict\".",
    );
}

test "__check_assignable_name" {
    try expect_parse(
        "a",
        setup_module,
        check_assignable_name_after_name,
        \\Identifier a
    );
    try expect_parse(
        "evals",
        setup_module,
        check_assignable_name_after_name,
        \\Identifier evals
    );
    try expect_parse(
        "Arguments",
        setup_module,
        check_assignable_name_after_name,
        \\Identifier Arguments
    );
    try expect_parse_error(
        "eval",
        setup_module,
        check_assignable_name_after_name,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "arguments",
        setup_module,
        check_assignable_name_after_name,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "\\u0065val",
        setup_module,
        check_assignable_name_after_name,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
}

test "__to_assignment_target_pattern" {
    try expect_parse(
        "a",
        setup_module,
        to_assignment_target_pattern_after_conditional,
        \\Identifier a
    );
    try expect_parse(
        "a.b",
        setup_module,
        to_assignment_target_pattern_after_conditional,
        \\MemberExpression
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse(
        "(a)",
        setup_module,
        to_assignment_target_pattern_after_conditional,
        \\Identifier a
    );
    try expect_parse(
        "[a, [b], {c}]",
        setup_module,
        to_assignment_target_pattern_after_conditional,
        \\ArrayPattern
        \\  elements:
        \\    Identifier a
        \\    ArrayPattern
        \\      elements:
        \\        Identifier b
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier c
        \\          value: Identifier c
    );
    try expect_parse(
        "{a, b: [c]}",
        setup_module,
        to_assignment_target_pattern_after_conditional,
        \\ObjectPattern
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Identifier b
        \\      value: ArrayPattern
        \\        elements:
        \\          Identifier c
    );
    try expect_parse_error(
        "([a])",
        setup_module,
        to_assignment_target_pattern_after_conditional,
        1,
        2,
        "A pattern cannot be in parentheses.",
    );
    try expect_parse_error(
        "({a})",
        setup_module,
        to_assignment_target_pattern_after_conditional,
        1,
        2,
        "A pattern cannot be in parentheses.",
    );
    try expect_parse_error(
        "a()",
        setup_module,
        to_assignment_target_pattern_after_conditional,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "a ? b : c",
        setup_module,
        to_assignment_target_pattern_after_conditional,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "eval",
        setup_module,
        to_assignment_target_pattern_after_conditional,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
}

test "__to_assignment_target_element" {
    try expect_parse(
        "a",
        setup_module,
        to_assignment_target_element_after_assignment,
        \\Identifier a
    );
    try expect_parse(
        "a = 1",
        setup_module,
        to_assignment_target_element_after_assignment,
        \\AssignmentPattern
        \\  left: Identifier a
        \\  right: Literal 1
    );
    try expect_parse(
        "[a] = b",
        setup_module,
        to_assignment_target_element_after_assignment,
        \\AssignmentPattern
        \\  left: ArrayPattern
        \\    elements:
        \\      Identifier a
        \\  right: Identifier b
    );
    try expect_parse(
        "{a} = b",
        setup_module,
        to_assignment_target_element_after_assignment,
        \\AssignmentPattern
        \\  left: ObjectPattern
        \\    properties:
        \\      Property shorthand kind=init
        \\        key: Identifier a
        \\        value: Identifier a
        \\  right: Identifier b
    );
    try expect_parse(
        "a.b = c",
        setup_module,
        to_assignment_target_element_after_assignment,
        \\AssignmentPattern
        \\  left: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
        \\  right: Identifier c
    );
    try expect_parse(
        "[a = 1]",
        setup_module,
        to_assignment_target_element_after_assignment,
        \\ArrayPattern
        \\  elements:
        \\    AssignmentPattern
        \\      left: Identifier a
        \\      right: Literal 1
    );
    try expect_parse_error(
        "(a = 1)",
        setup_module,
        to_assignment_target_element_after_assignment,
        1,
        2,
        "A target with a default cannot be in parentheses.",
    );
    try expect_parse_error(
        "a += 1",
        setup_module,
        to_assignment_target_element_after_assignment,
        1,
        1,
        "A default value in a pattern takes `=`, not a compound operator.",
    );
    try expect_parse(
        "(a) = 1",
        setup_module,
        to_assignment_target_element_after_assignment,
        \\AssignmentPattern
        \\  left: Identifier a
        \\  right: Literal 1
    );
    try expect_parse_error(
        "a() = 1",
        setup_module,
        to_assignment_target_element_after_assignment,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse(
        "{a = 1}",
        setup_module,
        to_assignment_target_element_of_first_value,
        \\AssignmentPattern
        \\  left: Identifier a
        \\  right: Literal 1
    );
    try expect_parse(
        "{a: [b] = c}",
        setup_module,
        to_assignment_target_element_of_first_value,
        \\AssignmentPattern
        \\  left: ArrayPattern
        \\    elements:
        \\      Identifier b
        \\  right: Identifier c
    );
}

test "__to_assignment_target_elements" {
    try expect_parse(
        "[]",
        setup_module,
        to_assignment_target_elements_of_array,
        \\ArrayExpression
    );
    try expect_parse(
        "[a, , b = 1, ...c]",
        setup_module,
        to_assignment_target_elements_of_array,
        \\ArrayExpression
        \\  elements:
        \\    Identifier a
        \\    null
        \\    AssignmentPattern
        \\      left: Identifier b
        \\      right: Literal 1
        \\    RestElement
        \\      argument: Identifier c
    );
    try expect_parse(
        "[...[a]]",
        setup_module,
        to_assignment_target_elements_of_array,
        \\ArrayExpression
        \\  elements:
        \\    RestElement
        \\      argument: ArrayPattern
        \\        elements:
        \\          Identifier a
    );
    try expect_parse(
        "[[a], {b}]",
        setup_module,
        to_assignment_target_elements_of_array,
        \\ArrayExpression
        \\  elements:
        \\    ArrayPattern
        \\      elements:
        \\        Identifier a
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier b
        \\          value: Identifier b
    );
    try expect_parse(
        "[...a.b]",
        setup_module,
        to_assignment_target_elements_of_array,
        \\ArrayExpression
        \\  elements:
        \\    RestElement
        \\      argument: MemberExpression
        \\        object: Identifier a
        \\        property: Identifier b
    );
    try expect_parse_error(
        "[...a, b]",
        setup_module,
        to_assignment_target_elements_of_array,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "[...a,]",
        setup_module,
        to_assignment_target_elements_of_array,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "[...a = 1]",
        setup_module,
        to_assignment_target_elements_of_array,
        1,
        5,
        "A rest element cannot have a default value.",
    );
    try expect_parse_error(
        "[a()]",
        setup_module,
        to_assignment_target_elements_of_array,
        1,
        2,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "[...a()]",
        setup_module,
        to_assignment_target_elements_of_array,
        1,
        5,
        "This expression cannot be assigned to.",
    );
}

test "__to_assignment_target_properties" {
    try expect_parse(
        "{}",
        setup_module,
        to_assignment_target_properties_of_object,
        \\ObjectExpression
    );
    try expect_parse(
        "{a, b: c, [d]: e = 1, ...f}",
        setup_module,
        to_assignment_target_properties_of_object,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Identifier b
        \\      value: Identifier c
        \\    Property computed kind=init
        \\      key: Identifier d
        \\      value: AssignmentPattern
        \\        left: Identifier e
        \\        right: Literal 1
        \\    RestElement
        \\      argument: Identifier f
    );
    try expect_parse(
        "{...a.b}",
        setup_module,
        to_assignment_target_properties_of_object,
        \\ObjectExpression
        \\  properties:
        \\    RestElement
        \\      argument: MemberExpression
        \\        object: Identifier a
        \\        property: Identifier b
    );
    try expect_parse_error(
        "{a() {}}",
        setup_module,
        to_assignment_target_properties_of_object,
        1,
        2,
        "A pattern cannot hold a method, getter or setter.",
    );
    try expect_parse_error(
        "{get a() {}}",
        setup_module,
        to_assignment_target_properties_of_object,
        1,
        2,
        "A pattern cannot hold a method, getter or setter.",
    );
    try expect_parse_error(
        "{set a(b) {}}",
        setup_module,
        to_assignment_target_properties_of_object,
        1,
        2,
        "A pattern cannot hold a method, getter or setter.",
    );
    try expect_parse_error(
        "{...a, b}",
        setup_module,
        to_assignment_target_properties_of_object,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "{...a,}",
        setup_module,
        to_assignment_target_properties_of_object,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "{...[a]}",
        setup_module,
        to_assignment_target_properties_of_object,
        1,
        5,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "{a: b()}",
        setup_module,
        to_assignment_target_properties_of_object,
        1,
        5,
        "This expression cannot be assigned to.",
    );
}

test "__check_rest_is_last" {
    try expect_parse(
        "[...a]",
        setup_module,
        check_rest_is_last_of_first_element,
        \\ArrayExpression
        \\  elements:
        \\    SpreadElement
        \\      argument: Identifier a
    );
    try expect_parse_error(
        "[...a,]",
        setup_module,
        check_rest_is_last_of_first_element,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "[...a, b]",
        setup_module,
        check_rest_is_last_of_first_element,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
}

test "__to_parameters_element" {
    try expect_parse(
        "a",
        setup_function,
        to_parameters_element_after_assignment,
        \\Identifier a
    );
    try expect_parse(
        "a = 1",
        setup_function,
        to_parameters_element_after_assignment,
        \\AssignmentPattern
        \\  left: Identifier a
        \\  right: Literal 1
    );
    try expect_parse(
        "[a] = b",
        setup_function,
        to_parameters_element_after_assignment,
        \\AssignmentPattern
        \\  left: ArrayPattern
        \\    elements:
        \\      Identifier a
        \\  right: Identifier b
    );
    try expect_parse(
        "{a = 1} = b",
        setup_function,
        to_parameters_element_after_assignment,
        \\AssignmentPattern
        \\  left: ObjectPattern
        \\    properties:
        \\      Property shorthand kind=init
        \\        key: Identifier a
        \\        value: AssignmentPattern
        \\          left: Identifier a
        \\          right: Literal 1
        \\  right: Identifier b
    );
    try expect_parse_error(
        "(a = 1)",
        setup_function,
        to_parameters_element_after_assignment,
        1,
        2,
        "A parameter cannot be in parentheses.",
    );
    try expect_parse_error(
        "a += 1",
        setup_function,
        to_parameters_element_after_assignment,
        1,
        1,
        "A default value in a pattern takes `=`, not a compound operator.",
    );
    try expect_parse_error(
        "[a.b] = c",
        setup_function,
        to_parameters_element_after_assignment,
        1,
        2,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "a.b = c",
        setup_function,
        to_parameters_element_after_assignment,
        1,
        1,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse(
        "{a = 1}",
        setup_function,
        to_parameters_element_of_first_value,
        \\AssignmentPattern
        \\  left: Identifier a
        \\  right: Literal 1
    );
    try expect_parse_error(
        "{eval = 1}",
        setup_function,
        to_parameters_element_of_first_value,
        1,
        2,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
}

test "__to_parameters_target" {
    try expect_parse(
        "a",
        setup_function,
        to_parameters_target_after_assignment,
        \\Identifier a
    );
    try expect_parse(
        "[a, , ...b]",
        setup_function,
        to_parameters_target_after_assignment,
        \\ArrayPattern
        \\  elements:
        \\    Identifier a
        \\    null
        \\    RestElement
        \\      argument: Identifier b
    );
    try expect_parse(
        "{a, b: [c], ...d}",
        setup_function,
        to_parameters_target_after_assignment,
        \\ObjectPattern
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Identifier b
        \\      value: ArrayPattern
        \\        elements:
        \\          Identifier c
        \\    RestElement
        \\      argument: Identifier d
    );
    try expect_parse_error(
        "(a)",
        setup_function,
        to_parameters_target_after_assignment,
        1,
        2,
        "A parameter cannot be in parentheses.",
    );
    try expect_parse_error(
        "a.b",
        setup_function,
        to_parameters_target_after_assignment,
        1,
        1,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "eval",
        setup_function,
        to_parameters_target_after_assignment,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "1",
        setup_function,
        to_parameters_target_after_assignment,
        1,
        1,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "([a])",
        setup_function,
        to_parameters_target_after_assignment,
        1,
        2,
        "A parameter cannot be in parentheses.",
    );
    try expect_parse_error(
        "a = 1",
        setup_function,
        to_parameters_target_after_assignment,
        1,
        1,
        "A parameter must be a name or a pattern of names.",
    );
}

test "__to_parameters_rest_target" {
    try expect_parse(
        "a",
        setup_function,
        to_parameters_rest_target_after_assignment,
        \\Identifier a
    );
    try expect_parse(
        "[a, b]",
        setup_function,
        to_parameters_rest_target_after_assignment,
        \\ArrayPattern
        \\  elements:
        \\    Identifier a
        \\    Identifier b
    );
    try expect_parse(
        "{a}",
        setup_function,
        to_parameters_rest_target_after_assignment,
        \\ObjectPattern
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
    );
    try expect_parse_error(
        "a = 1",
        setup_function,
        to_parameters_rest_target_after_assignment,
        1,
        1,
        "A rest element cannot have a default value.",
    );
    try expect_parse(
        "{a = 1}",
        setup_function,
        to_parameters_rest_target_after_assignment,
        \\ObjectPattern
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: AssignmentPattern
        \\        left: Identifier a
        \\        right: Literal 1
    );
    try expect_parse_error(
        "a.b",
        setup_function,
        to_parameters_rest_target_after_assignment,
        1,
        1,
        "A parameter must be a name or a pattern of names.",
    );
}

test "__to_parameters_elements" {
    try expect_parse(
        "[a, , b = 1, ...c]",
        setup_function,
        to_parameters_elements_of_array,
        \\ArrayExpression
        \\  elements:
        \\    Identifier a
        \\    null
        \\    AssignmentPattern
        \\      left: Identifier b
        \\      right: Literal 1
        \\    RestElement
        \\      argument: Identifier c
    );
    try expect_parse(
        "[...a] = b",
        setup_function,
        to_parameters_elements_of_array,
        \\ArrayPattern
        \\  elements:
        \\    RestElement
        \\      argument: Identifier a
    );
    try expect_parse(
        "[[a], {b}]",
        setup_function,
        to_parameters_elements_of_array,
        \\ArrayExpression
        \\  elements:
        \\    ArrayPattern
        \\      elements:
        \\        Identifier a
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier b
        \\          value: Identifier b
    );
    try expect_parse_error(
        "[...a, b]",
        setup_function,
        to_parameters_elements_of_array,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "[...a = 1]",
        setup_function,
        to_parameters_elements_of_array,
        1,
        5,
        "A rest element cannot have a default value.",
    );
    try expect_parse_error(
        "[...a.b] = c",
        setup_function,
        to_parameters_elements_of_array,
        1,
        5,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "[a.b]",
        setup_function,
        to_parameters_elements_of_array,
        1,
        2,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "[a, a]",
        setup_function,
        to_parameters_elements_of_array,
        1,
        5,
        "A function cannot have two parameters of the same name.",
    );
}

test "__to_parameters_properties" {
    try expect_parse(
        "{a, b: c, [d]: e = 1, ...f}",
        setup_function,
        to_parameters_properties_of_object,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Identifier b
        \\      value: Identifier c
        \\    Property computed kind=init
        \\      key: Identifier d
        \\      value: AssignmentPattern
        \\        left: Identifier e
        \\        right: Literal 1
        \\    RestElement
        \\      argument: Identifier f
    );
    try expect_parse(
        "{...a} = b",
        setup_function,
        to_parameters_properties_of_object,
        \\ObjectPattern
        \\  properties:
        \\    RestElement
        \\      argument: Identifier a
    );
    try expect_parse_error(
        "{a() {}}",
        setup_function,
        to_parameters_properties_of_object,
        1,
        2,
        "A pattern cannot hold a method, getter or setter.",
    );
    try expect_parse_error(
        "{...a.b}",
        setup_function,
        to_parameters_properties_of_object,
        1,
        5,
        "The rest element of an object pattern must be a name.",
    );
    try expect_parse_error(
        "{...a.b} = c",
        setup_function,
        to_parameters_properties_of_object,
        1,
        5,
        "The rest element of an object pattern must be a name.",
    );
    try expect_parse_error(
        "{...[a]}",
        setup_function,
        to_parameters_properties_of_object,
        1,
        5,
        "The rest element of an object pattern must be a name.",
    );
    try expect_parse_error(
        "{...a,}",
        setup_function,
        to_parameters_properties_of_object,
        1,
        2,
        "A rest element must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "{...(a)}",
        setup_function,
        to_parameters_properties_of_object,
        1,
        6,
        "A parameter cannot be in parentheses.",
    );
    try expect_parse_error(
        "{a: b.c}",
        setup_function,
        to_parameters_properties_of_object,
        1,
        5,
        "A parameter must be a name or a pattern of names.",
    );
}
