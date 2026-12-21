//
// Tests ts-parse-member-call.zig, with the helpers of ts-parse-operators.test.zig: each function is
// called on a parser reading a short source and its tree is compared with the tree acorn builds
// for the same source, under checkAllAllocationFailures.
//

const std = @import("std");
const operators_test = @import("ts-parse-operators.test.zig");
const parser_module = @import("ts-parser.zig");
const parse_member_call = @import("ts-parse-member-call.zig");
const parse_primary = @import("ts-parse-primary.zig");
const syntax_tree = @import("syntax-tree.zig");

const expect = std.testing.expect;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const expect_parse = operators_test.expect_parse;
const expect_parse_error = operators_test.expect_parse_error;
const setup_module = operators_test.setup_module;
const setup_function = operators_test.setup_function;
const setup_generator = operators_test.setup_generator;
const setup_async_function = operators_test.setup_async_function;
const setup_method = operators_test.setup_method;
const setup_constructor = operators_test.setup_constructor;

//
// The functions under test that take only the allocator and the parser.
//
pub const parse_left_hand_side_expression = parse_member_call.parse_left_hand_side_expression;
pub const parse_new_expression = parse_member_call.parse_new_expression;
pub const parse_super = parse_member_call.parse_super;
pub const parse_import_expression = parse_member_call.parse_import_expression;

//
// Calls parse_member_call.parse_left_hand_side_or_arrow where an arrow function can start.
//
pub fn parse_left_hand_side_or_arrow_with_arrow(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_member_call.parse_left_hand_side_or_arrow(gpa, parser, true);
}

//
// Calls parse_member_call.parse_left_hand_side_or_arrow where no arrow function can start.
//
pub fn parse_left_hand_side_or_arrow_without_arrow(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_member_call.parse_left_hand_side_or_arrow(gpa, parser, false);
}

//
// Parses `super` with parse_member_call.parse_super, then the subscripts after it with
// parse_member_call.parse_subscripts.
//
pub fn parse_subscripts_after_super(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const base = try parse_member_call.parse_super(gpa, parser);
    return parse_member_call.parse_subscripts(gpa, parser, base, location, .{
        .maybe_async_arrow = false,
        .is_new_callee = false,
    });
}

//
// Calls parse_member_call.parse_arguments with each argument checked, and returns an
// ArrayExpression of the arguments, so the test can print them.
//
pub fn parse_arguments_checked(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const arguments = try parse_member_call.parse_arguments(gpa, parser, false);
    return parser_module.add_node(gpa, parser, location, .{ .array_expression = arguments });
}

//
// Calls parse_member_call.parse_arguments with the arguments left as a cover, and returns an
// ArrayExpression of the arguments, so the test can print them.
//
pub fn parse_arguments_cover(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const arguments = try parse_member_call.parse_arguments(gpa, parser, true);
    return parser_module.add_node(gpa, parser, location, .{ .array_expression = arguments });
}

//
// Calls parse_member_call.parse_template_literal for a template with no tag.
//
pub fn parse_template_literal_untagged(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_member_call.parse_template_literal(gpa, parser, false);
}

//
// Calls parse_member_call.parse_template_literal for a tagged template.
//
pub fn parse_template_literal_tagged(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_member_call.parse_template_literal(gpa, parser, true);
}

//
// Parses the base of a member access or call: `super` with parse_member_call.parse_super, or else
// a primary expression.
//
pub fn parse_subscript_base(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    if (parser_module.is_keyword(parser, .super)) {
        return parse_member_call.parse_super(gpa, parser);
    }
    return parse_primary.parse_primary_expression(gpa, parser);
}

//
// Parses a base and the `?.` after it, and calls parse_member_call.__parse_subscripts_optional,
// returning its node wrapped in a ChainExpression as parse_subscripts would.
//
pub fn parse_subscripts_optional_after_base(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const base = try parse_subscript_base(gpa, parser);
    const link = try parse_member_call.__parse_subscripts_optional(gpa, parser, base, location);
    return parser_module.add_node(gpa, parser, location, .{ .chain_expression = link });
}

//
// Parses a base and the `.` after it, and calls parse_member_call.__parse_subscripts_property.
//
pub fn parse_subscripts_property_after_base(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const base = try parse_subscript_base(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .period, "Expected `.` here.");
    return parse_member_call.__parse_subscripts_property(gpa, parser, base, location, false);
}

//
// Parses a base and the `[` after it, and calls parse_member_call.__parse_subscripts_computed.
//
pub fn parse_subscripts_computed_after_base(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const base = try parse_subscript_base(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .left_bracket, "Expected `[` here.");
    return parse_member_call.__parse_subscripts_computed(gpa, parser, base, location, false);
}

//
// Parses a base and calls parse_member_call.__parse_subscripts_call at the `(` after it.
//
pub fn parse_subscripts_call_after_base(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const base = try parse_subscript_base(gpa, parser);
    return parse_member_call.__parse_subscripts_call(gpa, parser, base, location, false);
}

//
// Parses the name `async` and calls parse_member_call.__parse_subscripts_async_call at the `(`
// after it.
//
pub fn parse_subscripts_async_call_after_async(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const callee = try parser_module.parse_identifier_reference(gpa, parser);
    return parse_member_call.__parse_subscripts_async_call(gpa, parser, callee, location);
}

//
// Calls parse_member_call.__parse_meta_property for `new` at the current token, the property
// name.
//
pub fn parse_meta_property_of_new(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    return parse_member_call.__parse_meta_property(gpa, parser, "new", location);
}

//
// Calls parse_member_call.__parse_template_literal_element for a template with no tag.
//
pub fn parse_template_literal_element_untagged(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_member_call.__parse_template_literal_element(gpa, parser, false);
}

//
// Calls parse_member_call.__parse_template_literal_element for a tagged template.
//
pub fn parse_template_literal_element_tagged(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_member_call.__parse_template_literal_element(gpa, parser, true);
}

//
// Pushes a name for each word of the source onto the scratch stack, in place of the parts and
// substitutions of a template, and calls parse_member_call.__parse_template_literal_finish on
// them, so the test sees how it splits them.
//
pub fn parse_template_literal_finish_of_names(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const start = parser_module.begin_list(parser);
    while (parser.current.kind == .identifier) {
        const name = try parser_module.parse_identifier_reference(gpa, parser);
        try parser_module.push_list_item(gpa, parser, name);
    }
    return parse_member_call.__parse_template_literal_finish(gpa, parser, start, location);
}

test "__parse_subscripts_is_subscript" {
    try expect(parse_member_call.__parse_subscripts_is_subscript(.period, false));
    try expect(parse_member_call.__parse_subscripts_is_subscript(.template_head, true));
    try expect(parse_member_call.__parse_subscripts_is_subscript(.left_parenthesis, false));
    try expect(!parse_member_call.__parse_subscripts_is_subscript(.left_parenthesis, true));
    try expect(!parse_member_call.__parse_subscripts_is_subscript(.plus, false));
}

//
// The cases below run the functions under test on short sources.
//

test "parse_left_hand_side_expression" {
    try expect_parse(
        "a.b[c](d)",
        setup_module,
        parse_left_hand_side_expression,
        \\CallExpression
        \\  callee: MemberExpression computed
        \\    object: MemberExpression
        \\      object: Identifier a
        \\      property: Identifier b
        \\    property: Identifier c
        \\  arguments:
        \\    Identifier d
    );
    try expect_parse(
        "new a",
        setup_module,
        parse_left_hand_side_expression,
        \\NewExpression
        \\  callee: Identifier a
    );
    try expect_parse_error(
        "{a = 1}",
        setup_module,
        parse_left_hand_side_expression,
        1,
        4,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "{a = 1}.b",
        setup_module,
        parse_left_hand_side_expression,
        1,
        4,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse(
        "async",
        setup_module,
        parse_left_hand_side_expression,
        \\Identifier async
    );
    try expect_parse(
        "async(a)",
        setup_module,
        parse_left_hand_side_expression,
        \\CallExpression
        \\  callee: Identifier async
        \\  arguments:
        \\    Identifier a
    );
}

test "parse_left_hand_side_or_arrow" {
    try expect_parse(
        "{a = 1}",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: AssignmentPattern
        \\        left: Identifier a
        \\        right: Literal 1
    );
    try expect_parse(
        "a => b",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier b
    );
    try expect_parse(
        "(a => b)(c)",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\CallExpression
        \\  callee: ArrowFunctionExpression expression
        \\    params:
        \\      Identifier a
        \\    body: Identifier b
        \\  arguments:
        \\    Identifier c
    );
    try expect_parse(
        "async (a, b) => a",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    Identifier a
        \\    Identifier b
        \\  body: Identifier a
    );
    try expect_parse(
        "async (a)",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\CallExpression
        \\  callee: Identifier async
        \\  arguments:
        \\    Identifier a
    );
    try expect_parse(
        "async (a)(b)",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\CallExpression
        \\  callee: CallExpression
        \\    callee: Identifier async
        \\    arguments:
        \\      Identifier a
        \\  arguments:
        \\    Identifier b
    );
    try expect_parse(
        "async\n(a)",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\CallExpression
        \\  callee: Identifier async
        \\  arguments:
        \\    Identifier a
    );
    try expect_parse(
        "async.x(a)",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\CallExpression
        \\  callee: MemberExpression
        \\    object: Identifier async
        \\    property: Identifier x
        \\  arguments:
        \\    Identifier a
    );
    try expect_parse(
        "\\u0061sync (a)",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\CallExpression
        \\  callee: Identifier async
        \\  arguments:
        \\    Identifier a
    );
    try expect_parse(
        "async ({a = 1}) => a",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
        \\  body: Identifier a
    );
    try expect_parse(
        "async (...a) => a",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    RestElement
        \\      argument: Identifier a
        \\  body: Identifier a
    );
    try expect_parse(
        "async ({a = 1}) => async (b) => b",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
        \\  body: ArrowFunctionExpression expression async
        \\    params:
        \\      Identifier b
        \\    body: Identifier b
    );
    try expect_parse_error(
        "async ({a = 1})",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        1,
        11,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "async (await a) => a",
        setup_async_function,
        parse_left_hand_side_or_arrow_with_arrow,
        1,
        8,
        "The parameters of an arrow function cannot hold `await` or `yield`.",
    );
    try expect_parse_error(
        "async (x = yield) => a",
        setup_generator,
        parse_left_hand_side_or_arrow_with_arrow,
        1,
        12,
        "The parameters of an arrow function cannot hold `await` or `yield`.",
    );
    try expect_parse(
        "async (await a)",
        setup_async_function,
        parse_left_hand_side_or_arrow_with_arrow,
        \\CallExpression
        \\  callee: Identifier async
        \\  arguments:
        \\    AwaitExpression
        \\      argument: Identifier a
    );
    try expect_parse(
        "f(async (a) => a)",
        setup_async_function,
        parse_left_hand_side_or_arrow_with_arrow,
        \\CallExpression
        \\  callee: Identifier f
        \\  arguments:
        \\    ArrowFunctionExpression expression async
        \\      params:
        \\        Identifier a
        \\      body: Identifier a
    );
    try expect_parse_error(
        "async (yield) => 1",
        setup_generator,
        parse_left_hand_side_or_arrow_with_arrow,
        1,
        8,
        "The parameters of an arrow function cannot hold `await` or `yield`.",
    );
    try expect_parse(
        "async (a)",
        setup_module,
        parse_left_hand_side_or_arrow_without_arrow,
        \\CallExpression
        \\  callee: Identifier async
        \\  arguments:
        \\    Identifier a
    );
    try expect_parse(
        "super.a",
        setup_method,
        parse_left_hand_side_or_arrow_without_arrow,
        \\MemberExpression
        \\  object: Super
        \\  property: Identifier a
    );
    try expect_parse(
        "import.meta",
        setup_module,
        parse_left_hand_side_or_arrow_without_arrow,
        \\MetaProperty
        \\  meta: Identifier import
        \\  property: Identifier meta
    );
    try expect_parse(
        "import(a)",
        setup_module,
        parse_left_hand_side_or_arrow_without_arrow,
        \\ImportExpression
        \\  source: Identifier a
    );
}

test "parse_subscripts" {
    try expect_parse(
        "a.b.c",
        setup_module,
        parse_left_hand_side_expression,
        \\MemberExpression
        \\  object: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
        \\  property: Identifier c
    );
    try expect_parse(
        "a[b, c][d]",
        setup_module,
        parse_left_hand_side_expression,
        \\MemberExpression computed
        \\  object: MemberExpression computed
        \\    object: Identifier a
        \\    property: SequenceExpression
        \\      expressions:
        \\        Identifier b
        \\        Identifier c
        \\  property: Identifier d
    );
    try expect_parse(
        "a()()",
        setup_module,
        parse_left_hand_side_expression,
        \\CallExpression
        \\  callee: CallExpression
        \\    callee: Identifier a
    );
    try expect_parse(
        "a.if.class",
        setup_module,
        parse_left_hand_side_expression,
        \\MemberExpression
        \\  object: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier if
        \\  property: Identifier class
    );
    try expect_parse(
        "a?.b",
        setup_module,
        parse_left_hand_side_expression,
        \\ChainExpression
        \\  expression: MemberExpression optional
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "a?.b.c",
        setup_module,
        parse_left_hand_side_expression,
        \\ChainExpression
        \\  expression: MemberExpression
        \\    object: MemberExpression optional
        \\      object: Identifier a
        \\      property: Identifier b
        \\    property: Identifier c
    );
    try expect_parse(
        "a?.[b]",
        setup_module,
        parse_left_hand_side_expression,
        \\ChainExpression
        \\  expression: MemberExpression computed optional
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "a?.(b)",
        setup_module,
        parse_left_hand_side_expression,
        \\ChainExpression
        \\  expression: CallExpression optional
        \\    callee: Identifier a
        \\    arguments:
        \\      Identifier b
    );
    try expect_parse(
        "a?.b?.c(d)[e]",
        setup_module,
        parse_left_hand_side_expression,
        \\ChainExpression
        \\  expression: MemberExpression computed
        \\    object: CallExpression
        \\      callee: MemberExpression optional
        \\        object: MemberExpression optional
        \\          object: Identifier a
        \\          property: Identifier b
        \\        property: Identifier c
        \\      arguments:
        \\        Identifier d
        \\    property: Identifier e
    );
    try expect_parse(
        "(a?.b).c",
        setup_module,
        parse_left_hand_side_expression,
        \\MemberExpression
        \\  object: ChainExpression
        \\    expression: MemberExpression optional
        \\      object: Identifier a
        \\      property: Identifier b
        \\  property: Identifier c
    );
    try expect_parse(
        "a`b`",
        setup_module,
        parse_left_hand_side_expression,
        \\TaggedTemplateExpression
        \\  tag: Identifier a
        \\  quasi: TemplateLiteral
        \\    quasis:
        \\      TemplateElement cooked="b" raw="b" tail
    );
    try expect_parse(
        "a.b`c${d}e`",
        setup_module,
        parse_left_hand_side_expression,
        \\TaggedTemplateExpression
        \\  tag: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
        \\  quasi: TemplateLiteral
        \\    expressions:
        \\      Identifier d
        \\    quasis:
        \\      TemplateElement cooked="c" raw="c"
        \\      TemplateElement cooked="e" raw="e" tail
    );
    try expect_parse(
        "a`\\unicode`",
        setup_module,
        parse_left_hand_side_expression,
        \\TaggedTemplateExpression
        \\  tag: Identifier a
        \\  quasi: TemplateLiteral
        \\    quasis:
        \\      TemplateElement raw="\\unicode" tail
    );
    try expect_parse(
        "this.#x",
        setup_module,
        parse_left_hand_side_expression,
        \\MemberExpression
        \\  object: ThisExpression
        \\  property: PrivateIdentifier x
    );
    try expect_parse(
        "a?.#x",
        setup_module,
        parse_left_hand_side_expression,
        \\ChainExpression
        \\  expression: MemberExpression optional
        \\    object: Identifier a
        \\    property: PrivateIdentifier x
    );
    try expect_parse(
        "a?.b.#x",
        setup_module,
        parse_left_hand_side_expression,
        \\ChainExpression
        \\  expression: MemberExpression
        \\    object: MemberExpression optional
        \\      object: Identifier a
        \\      property: Identifier b
        \\    property: PrivateIdentifier x
    );
    try expect_parse(
        "this.#y()",
        setup_module,
        parse_left_hand_side_expression,
        \\CallExpression
        \\  callee: MemberExpression
        \\    object: ThisExpression
        \\    property: PrivateIdentifier y
    );
    try expect_parse_error(
        "a?.b`c`",
        setup_module,
        parse_left_hand_side_expression,
        1,
        5,
        "A template cannot follow an optional chain.",
    );
    try expect_parse_error(
        "a?.`c`",
        setup_module,
        parse_left_hand_side_expression,
        1,
        4,
        "A template cannot follow an optional chain.",
    );
    try expect_parse_error(
        "a?.b.c`d`",
        setup_module,
        parse_left_hand_side_expression,
        1,
        7,
        "A template cannot follow an optional chain.",
    );
    try expect_parse_error(
        "a.!",
        setup_module,
        parse_left_hand_side_expression,
        1,
        3,
        "Expected a name here.",
    );
    try expect_parse(
        "async(a)`b`.c",
        setup_module,
        parse_left_hand_side_expression,
        \\MemberExpression
        \\  object: TaggedTemplateExpression
        \\    tag: CallExpression
        \\      callee: Identifier async
        \\      arguments:
        \\        Identifier a
        \\    quasi: TemplateLiteral
        \\      quasis:
        \\        TemplateElement cooked="b" raw="b" tail
        \\  property: Identifier c
    );
    try expect_parse_error(
        "a[b",
        setup_module,
        parse_left_hand_side_expression,
        1,
        4,
        "Expected `]` here.",
    );
    try expect_parse_error(
        "a[{b = 1}]",
        setup_module,
        parse_left_hand_side_expression,
        1,
        6,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "a(b",
        setup_module,
        parse_left_hand_side_expression,
        1,
        4,
        "Expected `,` or `)` here.",
    );
    try expect_parse_error(
        "a(b c)",
        setup_module,
        parse_left_hand_side_expression,
        1,
        5,
        "Expected `,` or `)` here.",
    );
    try expect_parse_error(
        "a?.(...{b = 1})",
        setup_module,
        parse_left_hand_side_expression,
        1,
        11,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse(
        "super.a",
        setup_method,
        parse_subscripts_after_super,
        \\MemberExpression
        \\  object: Super
        \\  property: Identifier a
    );
    try expect_parse(
        "super[a]",
        setup_method,
        parse_subscripts_after_super,
        \\MemberExpression computed
        \\  object: Super
        \\  property: Identifier a
    );
    try expect_parse(
        "super.a()",
        setup_method,
        parse_subscripts_after_super,
        \\CallExpression
        \\  callee: MemberExpression
        \\    object: Super
        \\    property: Identifier a
    );
    try expect_parse(
        "super(a)",
        setup_constructor,
        parse_subscripts_after_super,
        \\CallExpression
        \\  callee: Super
        \\  arguments:
        \\    Identifier a
    );
    try expect_parse_error(
        "super.#x",
        setup_method,
        parse_subscripts_after_super,
        1,
        7,
        "`super` has no private names.",
    );
}

test "parse_new_expression" {
    try expect_parse(
        "new a",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: Identifier a
    );
    try expect_parse(
        "new a()",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: Identifier a
    );
    try expect_parse(
        "new a.b(c, d)",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
        \\  arguments:
        \\    Identifier c
        \\    Identifier d
    );
    try expect_parse(
        "new a[b]()",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: MemberExpression computed
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "new a`b`",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: TaggedTemplateExpression
        \\    tag: Identifier a
        \\    quasi: TemplateLiteral
        \\      quasis:
        \\        TemplateElement cooked="b" raw="b" tail
    );
    try expect_parse(
        "new new a()()",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: NewExpression
        \\    callee: Identifier a
    );
    try expect_parse(
        "new new a",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: NewExpression
        \\    callee: Identifier a
    );
    try expect_parse(
        "new (a())",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: CallExpression
        \\    callee: Identifier a
    );
    try expect_parse(
        "new (a?.b)()",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: ChainExpression
        \\    expression: MemberExpression optional
        \\      object: Identifier a
        \\      property: Identifier b
    );
    try expect_parse(
        "new super.a()",
        setup_method,
        parse_new_expression,
        \\NewExpression
        \\  callee: MemberExpression
        \\    object: Super
        \\    property: Identifier a
    );
    try expect_parse(
        "new import.meta.a",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: MemberExpression
        \\    object: MetaProperty
        \\      meta: Identifier import
        \\      property: Identifier meta
        \\    property: Identifier a
    );
    try expect_parse(
        "new.target",
        setup_function,
        parse_new_expression,
        \\MetaProperty
        \\  meta: Identifier new
        \\  property: Identifier target
    );
    try expect_parse(
        "new class {}",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: ClassExpression
        \\    body: ClassBody
    );
    try expect_parse(
        "new function() {}",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: FunctionExpression
        \\    body: BlockStatement
    );
    try expect_parse(
        "new (a => b)",
        setup_module,
        parse_new_expression,
        \\NewExpression
        \\  callee: ArrowFunctionExpression expression
        \\    params:
        \\      Identifier a
        \\    body: Identifier b
    );
    try expect_parse_error(
        "new.target",
        setup_module,
        parse_new_expression,
        1,
        1,
        "`new.target` is only valid in a function or a class.",
    );
    try expect_parse_error(
        "new.tar",
        setup_function,
        parse_new_expression,
        1,
        5,
        "Expected `target` after `new.`.",
    );
    try expect_parse_error(
        "new.\\u0074arget",
        setup_function,
        parse_new_expression,
        1,
        5,
        "Expected `target` after `new.`.",
    );
    try expect_parse_error(
        "new a?.b",
        setup_module,
        parse_new_expression,
        1,
        6,
        "An optional chain cannot be the callee of `new`.",
    );
    try expect_parse_error(
        "new a?.()",
        setup_module,
        parse_new_expression,
        1,
        6,
        "An optional chain cannot be the callee of `new`.",
    );
    try expect_parse_error(
        "new import(a)",
        setup_module,
        parse_new_expression,
        1,
        5,
        "`import()` cannot follow `new`.",
    );
    try expect_parse_error(
        "new import.source(a)",
        setup_module,
        parse_new_expression,
        1,
        5,
        "`import.source()` cannot follow `new`.",
    );
    try expect_parse_error(
        "new super()",
        setup_constructor,
        parse_new_expression,
        1,
        5,
        "`super(...)` cannot follow `new`.",
    );
    try expect_parse_error(
        "new super",
        setup_constructor,
        parse_new_expression,
        1,
        10,
        "Expected `.`, `[` or `(` after `super`.",
    );
    try expect_parse_error(
        "new {a = 1}",
        setup_module,
        parse_new_expression,
        1,
        8,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "new {a = 1}.b",
        setup_module,
        parse_new_expression,
        1,
        8,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "new a({b = 1})",
        setup_module,
        parse_new_expression,
        1,
        10,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "parse_super" {
    try expect_parse(
        "super.a",
        setup_method,
        parse_subscripts_after_super,
        \\MemberExpression
        \\  object: Super
        \\  property: Identifier a
    );
    try expect_parse(
        "super(a)",
        setup_constructor,
        parse_subscripts_after_super,
        \\CallExpression
        \\  callee: Super
        \\  arguments:
        \\    Identifier a
    );
    try expect_parse_error(
        "super(a)",
        setup_method,
        parse_super,
        1,
        1,
        "`super(...)` is only valid in the constructor of a class with `extends`.",
    );
    try expect_parse_error(
        "super.a",
        setup_function,
        parse_super,
        1,
        1,
        "`super` is only valid in a method or a class.",
    );
    try expect_parse_error(
        "super[a]",
        setup_module,
        parse_super,
        1,
        1,
        "`super` is only valid in a method or a class.",
    );
    try expect_parse_error(
        "super",
        setup_method,
        parse_super,
        1,
        6,
        "Expected `.`, `[` or `(` after `super`.",
    );
    try expect_parse_error(
        "super?.a",
        setup_method,
        parse_super,
        1,
        6,
        "Expected `.`, `[` or `(` after `super`.",
    );
}

test "parse_import_expression" {
    try expect_parse(
        "import.meta",
        setup_module,
        parse_import_expression,
        \\MetaProperty
        \\  meta: Identifier import
        \\  property: Identifier meta
    );
    try expect_parse(
        "import(a)",
        setup_module,
        parse_import_expression,
        \\ImportExpression
        \\  source: Identifier a
    );
    try expect_parse(
        "import(a,)",
        setup_module,
        parse_import_expression,
        \\ImportExpression
        \\  source: Identifier a
    );
    try expect_parse(
        "import(a, b)",
        setup_module,
        parse_import_expression,
        \\ImportExpression
        \\  source: Identifier a
        \\  options: Identifier b
    );
    try expect_parse(
        "import(a, b,)",
        setup_module,
        parse_import_expression,
        \\ImportExpression
        \\  source: Identifier a
        \\  options: Identifier b
    );
    try expect_parse(
        "import(a = b, c ? d : e)",
        setup_module,
        parse_import_expression,
        \\ImportExpression
        \\  source: AssignmentExpression operator==
        \\    left: Identifier a
        \\    right: Identifier b
        \\  options: ConditionalExpression
        \\    test: Identifier c
        \\    consequent: Identifier d
        \\    alternate: Identifier e
    );
    try expect_parse_error(
        "import.met",
        setup_module,
        parse_import_expression,
        1,
        8,
        "Expected `meta` or `source` after `import.`.",
    );
    try expect_parse_error(
        "import.m\\u0065ta",
        setup_module,
        parse_import_expression,
        1,
        8,
        "Expected `meta` or `source` after `import.`.",
    );
    try expect_parse_error(
        "import",
        setup_module,
        parse_import_expression,
        1,
        7,
        "Expected `(` or `.` after `import`.",
    );
    try expect_parse_error(
        "import()",
        setup_module,
        parse_import_expression,
        1,
        8,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "import(...a)",
        setup_module,
        parse_import_expression,
        1,
        8,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "import(a, b, c)",
        setup_module,
        parse_import_expression,
        1,
        14,
        "Expected `)` here.",
    );
    try expect_parse_error(
        "import(a b)",
        setup_module,
        parse_import_expression,
        1,
        10,
        "Expected `)` here.",
    );
    try expect_parse_error(
        "import({a = 1})",
        setup_module,
        parse_import_expression,
        1,
        11,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "parse_import_expression parses a source phase import call" {
    try expect_parse(
        "import.source(a)",
        setup_module,
        parse_import_expression,
        \\ImportExpression source
        \\  source: Identifier a
    );
    try expect_parse(
        "import.source(a = b)",
        setup_module,
        parse_import_expression,
        \\ImportExpression source
        \\  source: AssignmentExpression operator==
        \\    left: Identifier a
        \\    right: Identifier b
    );
    try expect_parse_error(
        "import.source()",
        setup_module,
        parse_import_expression,
        1,
        15,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "import.source(a,)",
        setup_module,
        parse_import_expression,
        1,
        16,
        "Expected `)` here: `import.source(...)` takes one argument.",
    );
    try expect_parse_error(
        "import.source(a, b)",
        setup_module,
        parse_import_expression,
        1,
        16,
        "Expected `)` here: `import.source(...)` takes one argument.",
    );
    try expect_parse_error(
        "import.source(...a)",
        setup_module,
        parse_import_expression,
        1,
        15,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "import.source",
        setup_module,
        parse_import_expression,
        1,
        14,
        "Expected `(` after `import.source`.",
    );
    try expect_parse_error(
        "import.source`a`",
        setup_module,
        parse_import_expression,
        1,
        14,
        "Expected `(` after `import.source`.",
    );
    try expect_parse_error(
        "import.s\\u006furce(a)",
        setup_module,
        parse_import_expression,
        1,
        8,
        "Expected `meta` or `source` after `import.`.",
    );
}

test "parse_arguments" {
    try expect_parse(
        "()",
        setup_module,
        parse_arguments_checked,
        \\ArrayExpression
    );
    try expect_parse(
        "(a, ...b, c,)",
        setup_module,
        parse_arguments_checked,
        \\ArrayExpression
        \\  elements:
        \\    Identifier a
        \\    SpreadElement
        \\      argument: Identifier b
        \\    Identifier c
    );
    try expect_parse(
        "(...a,)",
        setup_module,
        parse_arguments_checked,
        \\ArrayExpression
        \\  elements:
        \\    SpreadElement
        \\      argument: Identifier a
    );
    try expect_parse_error(
        "({a = 1})",
        setup_module,
        parse_arguments_checked,
        1,
        5,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "(...{a = 1})",
        setup_module,
        parse_arguments_checked,
        1,
        8,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "(a,,)",
        setup_module,
        parse_arguments_checked,
        1,
        4,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "(a",
        setup_module,
        parse_arguments_checked,
        1,
        3,
        "Expected `,` or `)` here.",
    );
    try expect_parse(
        "({a = 1}, ...{b = 2})",
        setup_module,
        parse_arguments_cover,
        \\ArrayExpression
        \\  elements:
        \\    ObjectExpression
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
        \\    SpreadElement
        \\      argument: ObjectExpression
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier b
        \\            value: AssignmentPattern
        \\              left: Identifier b
        \\              right: Literal 2
    );
}

test "parse_template_literal" {
    try expect_parse(
        "`a`",
        setup_module,
        parse_template_literal_untagged,
        \\TemplateLiteral
        \\  quasis:
        \\    TemplateElement cooked="a" raw="a" tail
    );
    try expect_parse(
        "``",
        setup_module,
        parse_template_literal_untagged,
        \\TemplateLiteral
        \\  quasis:
        \\    TemplateElement cooked="" raw="" tail
    );
    try expect_parse(
        "`a${b}c`",
        setup_module,
        parse_template_literal_untagged,
        \\TemplateLiteral
        \\  expressions:
        \\    Identifier b
        \\  quasis:
        \\    TemplateElement cooked="a" raw="a"
        \\    TemplateElement cooked="c" raw="c" tail
    );
    try expect_parse(
        "`${a}${b, c}${`d${e}`}`",
        setup_module,
        parse_template_literal_untagged,
        \\TemplateLiteral
        \\  expressions:
        \\    Identifier a
        \\    SequenceExpression
        \\      expressions:
        \\        Identifier b
        \\        Identifier c
        \\    TemplateLiteral
        \\      expressions:
        \\        Identifier e
        \\      quasis:
        \\        TemplateElement cooked="d" raw="d"
        \\        TemplateElement cooked="" raw="" tail
        \\  quasis:
        \\    TemplateElement cooked="" raw=""
        \\    TemplateElement cooked="" raw=""
        \\    TemplateElement cooked="" raw=""
        \\    TemplateElement cooked="" raw="" tail
    );
    try expect_parse(
        "`a\\nb\\u{41}\\\nc`",
        setup_module,
        parse_template_literal_untagged,
        \\TemplateLiteral
        \\  quasis:
        \\    TemplateElement cooked="a\nbAc" raw="a\\nb\\u{41}\\\nc" tail
    );
    try expect_parse(
        "`${{a: 1}}`",
        setup_module,
        parse_template_literal_untagged,
        \\TemplateLiteral
        \\  expressions:
        \\    ObjectExpression
        \\      properties:
        \\        Property kind=init
        \\          key: Identifier a
        \\          value: Literal 1
        \\  quasis:
        \\    TemplateElement cooked="" raw=""
        \\    TemplateElement cooked="" raw="" tail
    );
    try expect_parse(
        "`\\unicode`",
        setup_module,
        parse_template_literal_tagged,
        \\TemplateLiteral
        \\  quasis:
        \\    TemplateElement raw="\\unicode" tail
    );
    try expect_parse(
        "`a${b}\\xg${c}\\u{`",
        setup_module,
        parse_template_literal_tagged,
        \\TemplateLiteral
        \\  expressions:
        \\    Identifier b
        \\    Identifier c
        \\  quasis:
        \\    TemplateElement cooked="a" raw="a"
        \\    TemplateElement raw="\\xg"
        \\    TemplateElement raw="\\u{" tail
    );
    try expect_parse_error(
        "`\\unicode`",
        setup_module,
        parse_template_literal_untagged,
        1,
        1,
        "This template has an invalid escape, which only a tagged template can hold.",
    );
    try expect_parse_error(
        "`a${b}\\xg`",
        setup_module,
        parse_template_literal_untagged,
        1,
        6,
        "This template has an invalid escape, which only a tagged template can hold.",
    );
    try expect_parse_error(
        "`a${b c}`",
        setup_module,
        parse_template_literal_untagged,
        1,
        7,
        "Expected `}` here.",
    );
    try expect_parse_error(
        "`a${{b = 1}}`",
        setup_module,
        parse_template_literal_untagged,
        1,
        8,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "__parse_subscripts_optional" {
    try expect_parse(
        "a?.b",
        setup_module,
        parse_subscripts_optional_after_base,
        \\ChainExpression
        \\  expression: MemberExpression optional
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "a?.if",
        setup_module,
        parse_subscripts_optional_after_base,
        \\ChainExpression
        \\  expression: MemberExpression optional
        \\    object: Identifier a
        \\    property: Identifier if
    );
    try expect_parse(
        "a?.[b]",
        setup_module,
        parse_subscripts_optional_after_base,
        \\ChainExpression
        \\  expression: MemberExpression computed optional
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "a?.(b, c)",
        setup_module,
        parse_subscripts_optional_after_base,
        \\ChainExpression
        \\  expression: CallExpression optional
        \\    callee: Identifier a
        \\    arguments:
        \\      Identifier b
        \\      Identifier c
    );
    try expect_parse(
        "this?.#x",
        setup_module,
        parse_subscripts_optional_after_base,
        \\ChainExpression
        \\  expression: MemberExpression optional
        \\    object: ThisExpression
        \\    property: PrivateIdentifier x
    );
    try expect_parse_error(
        "a?.`b`",
        setup_module,
        parse_subscripts_optional_after_base,
        1,
        4,
        "A template cannot follow an optional chain.",
    );
    try expect_parse_error(
        "a?.`b${c}`",
        setup_module,
        parse_subscripts_optional_after_base,
        1,
        4,
        "A template cannot follow an optional chain.",
    );
    try expect_parse_error(
        "a?.[b",
        setup_module,
        parse_subscripts_optional_after_base,
        1,
        6,
        "Expected `]` here.",
    );
}

test "__parse_subscripts_property" {
    try expect_parse(
        "a.b",
        setup_module,
        parse_subscripts_property_after_base,
        \\MemberExpression
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse(
        "a.class",
        setup_module,
        parse_subscripts_property_after_base,
        \\MemberExpression
        \\  object: Identifier a
        \\  property: Identifier class
    );
    try expect_parse(
        "a.\\u0061",
        setup_module,
        parse_subscripts_property_after_base,
        \\MemberExpression
        \\  object: Identifier a
        \\  property: Identifier a
    );
    try expect_parse(
        "this.#x",
        setup_module,
        parse_subscripts_property_after_base,
        \\MemberExpression
        \\  object: ThisExpression
        \\  property: PrivateIdentifier x
    );
    try expect_parse(
        "super.a",
        setup_method,
        parse_subscripts_property_after_base,
        \\MemberExpression
        \\  object: Super
        \\  property: Identifier a
    );
    try expect_parse_error(
        "super.#x",
        setup_method,
        parse_subscripts_property_after_base,
        1,
        7,
        "`super` has no private names.",
    );
    try expect_parse_error(
        "a.(b)",
        setup_module,
        parse_subscripts_property_after_base,
        1,
        3,
        "Expected a name here.",
    );
}

test "__parse_subscripts_computed" {
    try expect_parse(
        "a[b]",
        setup_module,
        parse_subscripts_computed_after_base,
        \\MemberExpression computed
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse(
        "a[b, c]",
        setup_module,
        parse_subscripts_computed_after_base,
        \\MemberExpression computed
        \\  object: Identifier a
        \\  property: SequenceExpression
        \\    expressions:
        \\      Identifier b
        \\      Identifier c
    );
    try expect_parse(
        "super[a]",
        setup_method,
        parse_subscripts_computed_after_base,
        \\MemberExpression computed
        \\  object: Super
        \\  property: Identifier a
    );
    try expect_parse_error(
        "a[b",
        setup_module,
        parse_subscripts_computed_after_base,
        1,
        4,
        "Expected `]` here.",
    );
    try expect_parse_error(
        "a[]",
        setup_module,
        parse_subscripts_computed_after_base,
        1,
        3,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "a[{b = 1}]",
        setup_module,
        parse_subscripts_computed_after_base,
        1,
        6,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "__parse_subscripts_call" {
    try expect_parse(
        "a()",
        setup_module,
        parse_subscripts_call_after_base,
        \\CallExpression
        \\  callee: Identifier a
    );
    try expect_parse(
        "a(b, ...c,)",
        setup_module,
        parse_subscripts_call_after_base,
        \\CallExpression
        \\  callee: Identifier a
        \\  arguments:
        \\    Identifier b
        \\    SpreadElement
        \\      argument: Identifier c
    );
    try expect_parse(
        "super(a)",
        setup_constructor,
        parse_subscripts_call_after_base,
        \\CallExpression
        \\  callee: Super
        \\  arguments:
        \\    Identifier a
    );
    try expect_parse_error(
        "a(b",
        setup_module,
        parse_subscripts_call_after_base,
        1,
        4,
        "Expected `,` or `)` here.",
    );
    try expect_parse_error(
        "a({b = 1})",
        setup_module,
        parse_subscripts_call_after_base,
        1,
        6,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "__parse_subscripts_call reports a direct eval" {
    try expect_parse_error(
        "eval(\"1\")",
        setup_module,
        parse_subscripts_call_after_base,
        1,
        1,
        parse_member_call.eval_not_supported_message,
    );
    try expect_parse_error(
        "x = eval(a)",
        setup_function,
        operators_test.parse_expression_with_in,
        1,
        5,
        "eval is not supported: jsn compiles programs ahead of time",
    );
    try expect_parse(
        "a.eval(b)",
        setup_module,
        parse_left_hand_side_expression,
        \\CallExpression
        \\  callee: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier eval
        \\  arguments:
        \\    Identifier b
    );
    try expect_parse(
        "evaluate(b)",
        setup_module,
        parse_left_hand_side_expression,
        \\CallExpression
        \\  callee: Identifier evaluate
        \\  arguments:
        \\    Identifier b
    );
}

test "__parse_subscripts_async_call" {
    try expect_parse(
        "async()",
        setup_module,
        parse_subscripts_async_call_after_async,
        \\CallExpression
        \\  callee: Identifier async
    );
    try expect_parse(
        "async(a, ...b)",
        setup_module,
        parse_subscripts_async_call_after_async,
        \\CallExpression
        \\  callee: Identifier async
        \\  arguments:
        \\    Identifier a
        \\    SpreadElement
        \\      argument: Identifier b
    );
    try expect_parse(
        "async() => a",
        setup_module,
        parse_subscripts_async_call_after_async,
        \\ArrowFunctionExpression expression async
        \\  body: Identifier a
    );
    try expect_parse(
        "async(a, b) => a",
        setup_module,
        parse_subscripts_async_call_after_async,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    Identifier a
        \\    Identifier b
        \\  body: Identifier a
    );
    try expect_parse(
        "async({a = 1}) => a",
        setup_module,
        parse_subscripts_async_call_after_async,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
        \\  body: Identifier a
    );
    try expect_parse(
        "async(await a)",
        setup_async_function,
        parse_subscripts_async_call_after_async,
        \\CallExpression
        \\  callee: Identifier async
        \\  arguments:
        \\    AwaitExpression
        \\      argument: Identifier a
    );
    try expect_parse(
        "async(yield)",
        setup_generator,
        parse_subscripts_async_call_after_async,
        \\CallExpression
        \\  callee: Identifier async
        \\  arguments:
        \\    YieldExpression
    );
    try expect_parse_error(
        "async({a = 1})",
        setup_module,
        parse_subscripts_async_call_after_async,
        1,
        10,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "async(a = await b) => a",
        setup_async_function,
        parse_subscripts_async_call_after_async,
        1,
        11,
        "The parameters of an arrow function cannot hold `await` or `yield`.",
    );
    try expect_parse_error(
        "async(a = yield) => a",
        setup_generator,
        parse_subscripts_async_call_after_async,
        1,
        11,
        "The parameters of an arrow function cannot hold `await` or `yield`.",
    );
    try expect_parse_error(
        "async(a.b) => a",
        setup_module,
        parse_subscripts_async_call_after_async,
        1,
        7,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "async(a, a) => a",
        setup_module,
        parse_subscripts_async_call_after_async,
        1,
        10,
        "A function cannot have two parameters of the same name.",
    );
}

test "__parse_meta_property" {
    try expect_parse(
        "target",
        setup_module,
        parse_meta_property_of_new,
        \\MetaProperty
        \\  meta: Identifier new
        \\  property: Identifier target
    );
    try expect_parse(
        "tar\\u0067et",
        setup_module,
        parse_meta_property_of_new,
        \\MetaProperty
        \\  meta: Identifier new
        \\  property: Identifier target
    );
}

test "__parse_template_literal_element" {
    try expect_parse(
        "`a`",
        setup_module,
        parse_template_literal_element_untagged,
        \\TemplateElement cooked="a" raw="a" tail
    );
    try expect_parse(
        "`a\\nb`",
        setup_module,
        parse_template_literal_element_untagged,
        \\TemplateElement cooked="a\nb" raw="a\\nb" tail
    );
    try expect_parse(
        "`\\u`",
        setup_module,
        parse_template_literal_element_tagged,
        \\TemplateElement raw="\\u" tail
    );
    try expect_parse(
        "`a\\x0g`",
        setup_module,
        parse_template_literal_element_tagged,
        \\TemplateElement raw="a\\x0g" tail
    );
    try expect_parse_error(
        "`\\u`",
        setup_module,
        parse_template_literal_element_untagged,
        1,
        1,
        "This template has an invalid escape, which only a tagged template can hold.",
    );
    try expect_parse_error(
        "`\\01`",
        setup_module,
        parse_template_literal_element_untagged,
        1,
        1,
        "This template has an invalid escape, which only a tagged template can hold.",
    );
}

test "__parse_template_literal_finish" {
    try expect_parse(
        "a",
        setup_module,
        parse_template_literal_finish_of_names,
        \\TemplateLiteral
        \\  quasis:
        \\    Identifier a
    );
    try expect_parse(
        "a b c",
        setup_module,
        parse_template_literal_finish_of_names,
        \\TemplateLiteral
        \\  expressions:
        \\    Identifier b
        \\  quasis:
        \\    Identifier a
        \\    Identifier c
    );
    try expect_parse(
        "a b c d e",
        setup_module,
        parse_template_literal_finish_of_names,
        \\TemplateLiteral
        \\  expressions:
        \\    Identifier b
        \\    Identifier d
        \\  quasis:
        \\    Identifier a
        \\    Identifier c
        \\    Identifier e
    );
}

//
// Checks that parse_left_hand_side_or_arrow reads `async(a)` with `=>` on the next line as a call
// of `async`, because a line break before the `=>` ends the async arrow function, by parsing it
// and checking the node and the token left after it.
//
test "parse_left_hand_side_or_arrow leaves a `=>` on the next line after `async(a)`" {
    const gpa = std.testing.allocator;
    var test_parser: operators_test.TestParser = undefined;
    defer operators_test.deinit_test_parser(gpa, &test_parser);
    try operators_test.init_test_parser(gpa, &test_parser, "async(a)\n=> b", setup_module);
    const node = try parse_left_hand_side_or_arrow_with_arrow(gpa, &test_parser.parser);
    try expect(syntax_tree.node_at(&test_parser.tree, node).data == .call_expression);
    try expect(test_parser.parser.current.kind == .arrow);
}

//
// Checks that parse_left_hand_side_or_arrow refuses `async`, a line break, then parameters and
// `=>` on their line, at the `async`, the line node reports, and still reads `async\n(a)` with no
// `=>` after it as a call.
//
test "parse_left_hand_side_or_arrow refuses a line break between `async` and arrow parameters" {
    try expect_parse_error(
        "async\n(a) => a",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        1,
        1,
        "No line break can come between `async` and an arrow function's parameters.",
    );
    const gpa = std.testing.allocator;
    var test_parser: operators_test.TestParser = undefined;
    defer operators_test.deinit_test_parser(gpa, &test_parser);
    try operators_test.init_test_parser(gpa, &test_parser, "async\n(a);", setup_module);
    const node = try parse_left_hand_side_or_arrow_with_arrow(gpa, &test_parser.parser);
    try expect(syntax_tree.node_at(&test_parser.tree, node).data == .call_expression);
    try expect(test_parser.parser.current.kind == .semicolon);
}

//
// Parses with the compiler's internal syntax allowed, as for the source the compiler writes
// around a CommonJS module, then parses a left-hand side expression.
//
fn parse_internal_left_hand_side(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    parser.allows_internal_syntax = true;
    return parse_member_call.parse_left_hand_side_or_arrow(gpa, parser, false);
}

//
// Checks `import.require("...")` parses into an ImportExpression marked as a require only where
// the internal syntax is allowed, and fails without a string literal or its parentheses.
//
test "__parse_require_index parses import.require with a string literal" {
    try expect_parse(
        "import.require(\"./a.js\")",
        setup_module,
        parse_internal_left_hand_side,
        \\ImportExpression require
        \\  source: Literal "./a.js"
    );
    try expect_parse(
        "import.meta",
        setup_module,
        parse_internal_left_hand_side,
        \\MetaProperty
        \\  meta: Identifier import
        \\  property: Identifier meta
    );
    try expect_parse_error(
        "import.require(a)",
        setup_module,
        parse_internal_left_hand_side,
        1,
        16,
        "Expected a string literal in `import.require(...)`.",
    );
    try expect_parse_error(
        "import.require \"a\"",
        setup_module,
        parse_internal_left_hand_side,
        1,
        16,
        "Expected `(` after `import.require`.",
    );
    try expect_parse_error(
        "import.require(\"a\" ]",
        setup_module,
        parse_internal_left_hand_side,
        1,
        20,
        "Expected `)` here.",
    );
}

test "__parse_subscripts_async_call erases parameter types and a return type" {
    try expect_parse(
        "async(a: T, b?: U, ...c: V[]): Promise<W> => a",
        setup_module,
        parse_subscripts_async_call_after_async,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    Identifier a
        \\    Identifier b
        \\    RestElement
        \\      argument: Identifier c
        \\  body: Identifier a
    );
    try expect_parse(
        "async(a: T = 1) => a",
        setup_module,
        parse_subscripts_async_call_after_async,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    AssignmentPattern
        \\      left: Identifier a
        \\      right: Literal 1
        \\  body: Identifier a
    );
    try expect_parse_error(
        "async(a: T)",
        setup_module,
        parse_subscripts_async_call_after_async,
        1,
        8,
        "A `?` or type annotation in an async call needs `=>` after its arguments.",
    );
    try expect_parse_error(
        "async(a?)",
        setup_module,
        parse_subscripts_async_call_after_async,
        1,
        8,
        "A `?` or type annotation in an async call needs `=>` after its arguments.",
    );
    try expect_parse_error(
        "async(a): T",
        setup_module,
        parse_subscripts_async_call_after_async,
        1,
        12,
        "Expected `=>` after the return type.",
    );
}

test "parse_arguments reads parameter types only in a cover" {
    try expect_parse(
        "(a: T, ...b: U)",
        setup_module,
        parse_arguments_cover,
        \\ArrayExpression
        \\  elements:
        \\    Identifier a
        \\    SpreadElement
        \\      argument: Identifier b
    );
    try expect_parse_error(
        "(a: T)",
        setup_module,
        parse_arguments_checked,
        1,
        3,
        "Expected `,` or `)` here.",
    );
}

test "parse_subscripts reads a non-null assertion `!` on the same line" {
    try expect_parse(
        "a!.b!",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\MemberExpression
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse(
        "a!(b)![0]",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\MemberExpression computed
        \\  object: CallExpression
        \\    callee: Identifier a
        \\    arguments:
        \\      Identifier b
        \\  property: Literal 0
    );
}

test "parse_subscripts leaves a `!` on the next line to the next statement" {
    const gpa = std.testing.allocator;
    var test_parser: operators_test.TestParser = undefined;
    defer operators_test.deinit_test_parser(gpa, &test_parser);
    try operators_test.init_test_parser(gpa, &test_parser, "a\n!b", setup_module);
    const node = try parse_left_hand_side_or_arrow_with_arrow(gpa, &test_parser.parser);
    try expect(syntax_tree.node_at(&test_parser.tree, node).data == .identifier);
    try expect(test_parser.parser.current.kind == .bang);
    try expect(test_parser.parser.current.location.line == 2);
}

test "parse_subscripts erases the type arguments of a call and of `new`" {
    try expect_parse(
        "make<Map<string, number>>(a)",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\CallExpression
        \\  callee: Identifier make
        \\  arguments:
        \\    Identifier a
    );
    try expect_parse(
        "new Stack<number>()",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\NewExpression
        \\  callee: Identifier Stack
    );
    try expect_parse(
        "a.b<string>`c`",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\TaggedTemplateExpression
        \\  tag: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
        \\  quasi: TemplateLiteral
        \\    quasis:
        \\      TemplateElement cooked="c" raw="c" tail
    );
}

test "parse_subscripts leaves a `<` that is the less-than operator" {
    const gpa = std.testing.allocator;
    var test_parser: operators_test.TestParser = undefined;
    defer operators_test.deinit_test_parser(gpa, &test_parser);
    try operators_test.init_test_parser(gpa, &test_parser, "a < b > c", setup_module);
    const node = try parse_left_hand_side_or_arrow_with_arrow(gpa, &test_parser.parser);
    try expect(syntax_tree.node_at(&test_parser.tree, node).data == .identifier);
    try expect(test_parser.parser.current.kind == .less);
}

test "parse_left_hand_side_or_arrow reads type parameters of an async arrow function" {
    try expect_parse(
        "async <T>(a: T) => a",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    Identifier a
        \\  body: Identifier a
    );
    try expect_parse(
        "async<T>(a)",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\CallExpression
        \\  callee: Identifier async
        \\  arguments:
        \\    Identifier a
    );
}

test "__parse_subscripts_optional erases the type arguments of an optional call" {
    try expect_parse(
        "a?.<string>(b)",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        \\ChainExpression
        \\  expression: CallExpression optional
        \\    callee: Identifier a
        \\    arguments:
        \\      Identifier b
    );
    try expect_parse_error(
        "a?.<string>.b",
        setup_module,
        parse_left_hand_side_or_arrow_with_arrow,
        1,
        12,
        "Expected `(` after the type arguments of an optional call.",
    );
}
