//
// Tests ts-parse-primary.zig, with the helpers of ts-parse-operators.test.zig: each function is
// called on a parser reading a short source and its tree is compared with the tree acorn builds for
// the same source, under checkAllAllocationFailures.
//

const std = @import("std");
const operators_test = @import("ts-parse-operators.test.zig");
const parser_module = @import("ts-parser.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_primary = @import("ts-parse-primary.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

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
const setup_field = operators_test.setup_field;

//
// The functions under test that take only the allocator and the parser.
//
pub const parse_primary_expression = parse_primary.parse_primary_expression;
pub const parse_array_literal = parse_primary.parse_array_literal;
pub const parse_object_literal = parse_primary.parse_object_literal;

//
// Calls parse_primary.parse_primary_or_arrow where an arrow function can start.
//
pub fn parse_primary_or_arrow_with_arrow(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_primary.parse_primary_or_arrow(gpa, parser, true);
}

//
// Calls parse_primary.parse_spread_element with the argument left as a cover.
//
pub fn parse_spread_element_cover(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_primary.parse_spread_element(gpa, parser, true);
}

//
// Calls parse_primary.parse_spread_element with the argument checked.
//
pub fn parse_spread_element_checked(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_primary.parse_spread_element(gpa, parser, false);
}

//
// Calls parse_primary.parse_property_definition for the first entry of an object literal.
//
pub fn parse_property_definition_first(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    var has_proto = false;
    return parse_primary.parse_property_definition(gpa, parser, &has_proto);
}

//
// Calls parse_primary.parse_property_name and returns the key it parsed.
//
pub fn parse_property_name_key(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const name = try parse_primary.parse_property_name(gpa, parser);
    return name.key;
}

//
// Calls parse_primary.parse_parenthesized_or_arrow where an arrow function can start.
//
pub fn parse_parenthesized_or_arrow_with_arrow(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_primary.parse_parenthesized_or_arrow(gpa, parser, true);
}

//
// Calls parse_primary.parse_parenthesized_or_arrow where no arrow function can start.
//
pub fn parse_parenthesized_or_arrow_without_arrow(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_primary.parse_parenthesized_or_arrow(gpa, parser, false);
}

//
// Calls parse_primary.__parse_primary_or_arrow_word where an arrow function can start.
//
pub fn parse_primary_or_arrow_word_with_arrow(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_primary.__parse_primary_or_arrow_word(gpa, parser, true);
}

//
// Calls parse_primary.__parse_primary_or_arrow_word where no arrow function can start.
//
pub fn parse_primary_or_arrow_word_without_arrow(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_primary.__parse_primary_or_arrow_word(gpa, parser, false);
}

//
// Calls parse_primary.__parse_primary_or_arrow_name_arrow for an arrow function that is not
// async.
//
pub fn parse_name_arrow_plain(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    return parse_primary.__parse_primary_or_arrow_name_arrow(gpa, parser, false, location);
}

//
// Calls parse_primary.__parse_primary_or_arrow_name_arrow for an async arrow function, as after
// the `async` the caller has moved past.
//
pub fn parse_name_arrow_async(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    return parse_primary.__parse_primary_or_arrow_name_arrow(gpa, parser, true, location);
}

//
// Calls parse_primary.__parse_property_definition_modified at the `get`, `set` or `async` that
// starts an entry of an object literal.
//
pub fn parse_property_definition_modified_at_word(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    return parse_primary.__parse_property_definition_modified(gpa, parser, location);
}

//
// Parses a property name and calls parse_primary.__parse_property_definition_method for a method
// that is neither async nor a generator.
//
pub fn parse_property_definition_method_plain(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const name = try parse_primary.parse_property_name(gpa, parser);
    return parse_primary.__parse_property_definition_method(gpa, parser, name, .{
        .kind = .object_method,
        .is_async = false,
        .is_generator = false,
    }, location);
}

//
// Parses a property name and calls parse_primary.__parse_property_definition_method for a
// generator method.
//
pub fn parse_property_definition_method_generator(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const name = try parse_primary.parse_property_name(gpa, parser);
    return parse_primary.__parse_property_definition_method(gpa, parser, name, .{
        .kind = .object_method,
        .is_async = false,
        .is_generator = true,
    }, location);
}

//
// Parses a property name and calls parse_primary.__parse_property_definition_method for a
// setter.
//
pub fn parse_property_definition_method_setter(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const name = try parse_primary.parse_property_name(gpa, parser);
    return parse_primary.__parse_property_definition_method(gpa, parser, name, .{
        .kind = .object_set,
        .is_async = false,
        .is_generator = false,
    }, location);
}

//
// Calls parse_primary.__parse_property_definition_shorthand at the name of an entry of an object
// literal.
//
pub fn parse_property_definition_shorthand_at_name(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    return parse_primary.__parse_property_definition_shorthand(gpa, parser, location);
}

//
// Parses assignment expressions separated by commas onto the scratch stack, as the expressions in
// parentheses, and calls parse_primary.__parse_parenthesized_or_arrow_finish on them.
//
pub fn parse_parenthesized_or_arrow_finish_of_list(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const start = parser_module.begin_list(parser);
    while (true) {
        const element = try parse_operators.parse_assignment_expression(gpa, parser, true);
        try parser_module.push_list_item(gpa, parser, element);
        if (!try parser_module.eat(gpa, parser, .comma)) {
            break;
        }
    }
    return parse_primary.__parse_parenthesized_or_arrow_finish(gpa, parser, start);
}

//
// Returns what parse_primary.__is_unescaped_keyword says of the first token of `source` and
// `keyword`.
//
pub fn is_unescaped_keyword_of(
    gpa: Allocator,
    source: []const u8,
    keyword: tokenizer_module.Keyword,
) !bool {
    var test_parser: operators_test.TestParser = undefined;
    defer operators_test.deinit_test_parser(gpa, &test_parser);
    try operators_test.init_test_parser(gpa, &test_parser, source, setup_module);
    return parse_primary.__is_unescaped_keyword(&test_parser.parser.current, keyword);
}

//
// Parses the property name `source` and returns what parse_primary.__is_proto_key says of its
// key.
//
pub fn is_proto_key_of(gpa: Allocator, source: []const u8) !bool {
    var test_parser: operators_test.TestParser = undefined;
    defer operators_test.deinit_test_parser(gpa, &test_parser);
    try operators_test.init_test_parser(gpa, &test_parser, source, setup_module);
    const name = try parse_primary.parse_property_name(gpa, &test_parser.parser);
    return parse_primary.__is_proto_key(&test_parser.parser, name.key);
}

test "__is_unescaped_keyword" {
    const gpa = std.testing.allocator;
    try expect(try is_unescaped_keyword_of(gpa, "function", .function));
    try expect(try is_unescaped_keyword_of(gpa, "async", .@"async"));
    try expect(!try is_unescaped_keyword_of(gpa, "f\\u0075nction", .function));
    try expect(!try is_unescaped_keyword_of(gpa, "class", .function));
    try expect(!try is_unescaped_keyword_of(gpa, "functions", .function));
    try expect(!try is_unescaped_keyword_of(gpa, "'function'", .function));
}

test "__is_proto_key" {
    const gpa = std.testing.allocator;
    try expect(try is_proto_key_of(gpa, "__proto__"));
    try expect(try is_proto_key_of(gpa, "'__proto__'"));
    try expect(try is_proto_key_of(gpa, "__prot\\u006f__"));
    try expect(try is_proto_key_of(gpa, "'__prot\\x6f__'"));
    try expect(!try is_proto_key_of(gpa, "__proto"));
    try expect(!try is_proto_key_of(gpa, "1"));
    try expect(!try is_proto_key_of(gpa, "'__proto__ '"));
}

//
// The cases below run the functions under test on short sources.
//

test "parse_primary_expression" {
    try expect_parse(
        "this",
        setup_module,
        parse_primary_expression,
        \\ThisExpression
    );
    try expect_parse(
        "null",
        setup_module,
        parse_primary_expression,
        \\Literal null
    );
    try expect_parse(
        "true",
        setup_module,
        parse_primary_expression,
        \\Literal true
    );
    try expect_parse(
        "false",
        setup_module,
        parse_primary_expression,
        \\Literal false
    );
    try expect_parse(
        "a",
        setup_module,
        parse_primary_expression,
        \\Identifier a
    );
    try expect_parse(
        "\"a\\x41\"",
        setup_module,
        parse_primary_expression,
        \\Literal "aA"
    );
    try expect_parse(
        "'b'",
        setup_module,
        parse_primary_expression,
        \\Literal "b"
    );
    try expect_parse(
        "1.5e3",
        setup_module,
        parse_primary_expression,
        \\Literal 1.5e3
    );
    try expect_parse(
        "0x1F",
        setup_module,
        parse_primary_expression,
        \\Literal 0x1F
    );
    try expect_parse(
        "10n",
        setup_module,
        parse_primary_expression,
        \\Literal 10n
    );
    try expect_parse(
        "/a[/]b/gu",
        setup_module,
        parse_primary_expression,
        \\Literal /a[/]b/gu
    );
    try expect_parse(
        "/=a/",
        setup_module,
        parse_primary_expression,
        \\Literal /=a/
    );
    try expect_parse(
        "`a${b}`",
        setup_module,
        parse_primary_expression,
        \\TemplateLiteral
        \\  expressions:
        \\    Identifier b
        \\  quasis:
        \\    TemplateElement cooked="a" raw="a"
        \\    TemplateElement cooked="" raw="" tail
    );
    try expect_parse(
        "[a]",
        setup_module,
        parse_primary_expression,
        \\ArrayExpression
        \\  elements:
        \\    Identifier a
    );
    try expect_parse(
        "{a}",
        setup_module,
        parse_primary_expression,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
    );
    try expect_parse(
        "(a)",
        setup_module,
        parse_primary_expression,
        \\Identifier a
    );
    try expect_parse(
        "function () {}",
        setup_module,
        parse_primary_expression,
        \\FunctionExpression
        \\  body: BlockStatement
    );
    try expect_parse(
        "function* f() {}",
        setup_module,
        parse_primary_expression,
        \\FunctionExpression generator
        \\  id: Identifier f
        \\  body: BlockStatement
    );
    try expect_parse(
        "class {}",
        setup_module,
        parse_primary_expression,
        \\ClassExpression
        \\  body: ClassBody
    );
    try expect_parse(
        "class A extends B {}",
        setup_module,
        parse_primary_expression,
        \\ClassExpression
        \\  id: Identifier A
        \\  superClass: Identifier B
        \\  body: ClassBody
    );
    try expect_parse(
        "async function () {}",
        setup_module,
        parse_primary_expression,
        \\FunctionExpression async
        \\  body: BlockStatement
    );
    try expect_parse(
        "async function* f() {}",
        setup_module,
        parse_primary_expression,
        \\FunctionExpression generator async
        \\  id: Identifier f
        \\  body: BlockStatement
    );
    try expect_parse(
        "async",
        setup_module,
        parse_primary_expression,
        \\Identifier async
    );
    try expect_parse(
        "\\u0061sync",
        setup_module,
        parse_primary_expression,
        \\Identifier async
    );
    try expect_parse_error(
        "let",
        setup_module,
        parse_primary_expression,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse(
        "of",
        setup_module,
        parse_primary_expression,
        \\Identifier of
    );
    try expect_parse(
        "get",
        setup_module,
        parse_primary_expression,
        \\Identifier get
    );
    try expect_parse_error(
        "if",
        setup_module,
        parse_primary_expression,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "yield",
        setup_module,
        parse_primary_expression,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "await",
        setup_module,
        parse_primary_expression,
        1,
        1,
        "`await` is a reserved word in a module.",
    );
    try expect_parse_error(
        ")",
        setup_module,
        parse_primary_expression,
        1,
        1,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "...a",
        setup_module,
        parse_primary_expression,
        1,
        1,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "arguments",
        setup_field,
        parse_primary_expression,
        1,
        1,
        "A class field cannot use `arguments`.",
    );
    try expect_parse_error(
        "th\\u0069s",
        setup_module,
        parse_primary_expression,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "/a/gg",
        setup_module,
        parse_primary_expression,
        1,
        5,
        "This regular expression flag is repeated.",
    );
    try expect_parse(
        "arguments",
        setup_function,
        parse_primary_expression,
        \\Identifier arguments
    );
    try expect_parse(
        "eval",
        setup_module,
        parse_primary_expression,
        \\Identifier eval
    );
}

test "parse_primary_or_arrow" {
    try expect_parse(
        "a => b",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier b
    );
    try expect_parse(
        "async a => b",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    Identifier a
        \\  body: Identifier b
    );
    try expect_parse(
        "async => b",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier async
        \\  body: Identifier b
    );
    try expect_parse_error(
        "async yield => b",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        1,
        7,
        "This reserved word cannot be a name.",
    );
    try expect_parse(
        "(a, b) => a + b",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\    Identifier b
        \\  body: BinaryExpression operator=+
        \\    left: Identifier a
        \\    right: Identifier b
    );
    try expect_parse(
        "() => {}",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        \\ArrowFunctionExpression
        \\  body: BlockStatement
    );
    try expect_parse(
        "async function () {}",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        \\FunctionExpression async
        \\  body: BlockStatement
    );
    try expect_parse_error(
        "yield => 1",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "async a\n=> b",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        2,
        1,
        "Expected `=>` on the same line after the parameter.",
    );
    try expect_parse_error(
        "async a",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        1,
        8,
        "Expected `=>` on the same line after the parameter.",
    );
    try expect_parse_error(
        "async if => 1",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        1,
        7,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "if => 1",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "eval => 1",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "async await => 1",
        setup_module,
        parse_primary_or_arrow_with_arrow,
        1,
        7,
        "`await` is a reserved word in a module.",
    );
}

test "parse_array_literal" {
    try expect_parse(
        "[]",
        setup_module,
        parse_array_literal,
        \\ArrayExpression
    );
    try expect_parse(
        "[,]",
        setup_module,
        parse_array_literal,
        \\ArrayExpression
        \\  elements:
        \\    null
    );
    try expect_parse(
        "[a,,b,]",
        setup_module,
        parse_array_literal,
        \\ArrayExpression
        \\  elements:
        \\    Identifier a
        \\    null
        \\    Identifier b
    );
    try expect_parse(
        "[,,a]",
        setup_module,
        parse_array_literal,
        \\ArrayExpression
        \\  elements:
        \\    null
        \\    null
        \\    Identifier a
    );
    try expect_parse(
        "[...a, ...b]",
        setup_module,
        parse_array_literal,
        \\ArrayExpression
        \\  elements:
        \\    SpreadElement
        \\      argument: Identifier a
        \\    SpreadElement
        \\      argument: Identifier b
    );
    try expect_parse(
        "[{a = 1}]",
        setup_module,
        parse_array_literal,
        \\ArrayExpression
        \\  elements:
        \\    ObjectExpression
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
    );
    try expect_parse(
        "[a = 1, [b]]",
        setup_module,
        parse_array_literal,
        \\ArrayExpression
        \\  elements:
        \\    AssignmentExpression operator==
        \\      left: Identifier a
        \\      right: Literal 1
        \\    ArrayExpression
        \\      elements:
        \\        Identifier b
    );
    try expect_parse_error(
        "[a b]",
        setup_module,
        parse_array_literal,
        1,
        4,
        "Expected `,` or `]` here.",
    );
    try expect_parse_error(
        "[a",
        setup_module,
        parse_array_literal,
        1,
        3,
        "Expected `,` or `]` here.",
    );
}

test "parse_spread_element" {
    try expect_parse(
        "...a",
        setup_module,
        parse_spread_element_cover,
        \\SpreadElement
        \\  argument: Identifier a
    );
    try expect_parse(
        "...{a = 1}",
        setup_module,
        parse_spread_element_cover,
        \\SpreadElement
        \\  argument: ObjectExpression
        \\    properties:
        \\      Property shorthand kind=init
        \\        key: Identifier a
        \\        value: AssignmentPattern
        \\          left: Identifier a
        \\          right: Literal 1
    );
    try expect_parse(
        "...a = b",
        setup_module,
        parse_spread_element_checked,
        \\SpreadElement
        \\  argument: AssignmentExpression operator==
        \\    left: Identifier a
        \\    right: Identifier b
    );
    try expect_parse_error(
        "...{a = 1}",
        setup_module,
        parse_spread_element_checked,
        1,
        7,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "parse_object_literal" {
    try expect_parse(
        "{}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
    );
    try expect_parse(
        "{a, b,}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    Property shorthand kind=init
        \\      key: Identifier b
        \\      value: Identifier b
    );
    try expect_parse(
        "{a: 1, \"b\": 2, 3: c, 4n: d, [e]: f}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property kind=init
        \\      key: Identifier a
        \\      value: Literal 1
        \\    Property kind=init
        \\      key: Literal "b"
        \\      value: Literal 2
        \\    Property kind=init
        \\      key: Literal 3
        \\      value: Identifier c
        \\    Property kind=init
        \\      key: Literal 4n
        \\      value: Identifier d
        \\    Property computed kind=init
        \\      key: Identifier e
        \\      value: Identifier f
    );
    try expect_parse(
        "{if: 1, class: 2, null: 3}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property kind=init
        \\      key: Identifier if
        \\      value: Literal 1
        \\    Property kind=init
        \\      key: Identifier class
        \\      value: Literal 2
        \\    Property kind=init
        \\      key: Identifier null
        \\      value: Literal 3
    );
    try expect_parse(
        "{a() {}, *b() {}, async c() {}, async *d() {}}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property method kind=init
        \\      key: Identifier a
        \\      value: FunctionExpression
        \\        body: BlockStatement
        \\    Property method kind=init
        \\      key: Identifier b
        \\      value: FunctionExpression generator
        \\        body: BlockStatement
        \\    Property method kind=init
        \\      key: Identifier c
        \\      value: FunctionExpression async
        \\        body: BlockStatement
        \\    Property method kind=init
        \\      key: Identifier d
        \\      value: FunctionExpression generator async
        \\        body: BlockStatement
    );
    try expect_parse(
        "{get a() {}, set a(v) {}, get() {}, set() {}, async() {}}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property kind=get
        \\      key: Identifier a
        \\      value: FunctionExpression
        \\        body: BlockStatement
        \\    Property kind=set
        \\      key: Identifier a
        \\      value: FunctionExpression
        \\        params:
        \\          Identifier v
        \\        body: BlockStatement
        \\    Property method kind=init
        \\      key: Identifier get
        \\      value: FunctionExpression
        \\        body: BlockStatement
        \\    Property method kind=init
        \\      key: Identifier set
        \\      value: FunctionExpression
        \\        body: BlockStatement
        \\    Property method kind=init
        \\      key: Identifier async
        \\      value: FunctionExpression
        \\        body: BlockStatement
    );
    try expect_parse(
        "{get: 1, set: 2, async: 3}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property kind=init
        \\      key: Identifier get
        \\      value: Literal 1
        \\    Property kind=init
        \\      key: Identifier set
        \\      value: Literal 2
        \\    Property kind=init
        \\      key: Identifier async
        \\      value: Literal 3
    );
    try expect_parse(
        "{get, set, async}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier get
        \\      value: Identifier get
        \\    Property shorthand kind=init
        \\      key: Identifier set
        \\      value: Identifier set
        \\    Property shorthand kind=init
        \\      key: Identifier async
        \\      value: Identifier async
    );
    try expect_parse(
        "{get \"a\"() {}, set 1(v) {}, get [a]() {}}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property kind=get
        \\      key: Literal "a"
        \\      value: FunctionExpression
        \\        body: BlockStatement
        \\    Property kind=set
        \\      key: Literal 1
        \\      value: FunctionExpression
        \\        params:
        \\          Identifier v
        \\        body: BlockStatement
        \\    Property computed kind=get
        \\      key: Identifier a
        \\      value: FunctionExpression
        \\        body: BlockStatement
    );
    try expect_parse(
        "{async \"a\"() {}, async [b]() {}, async 1() {}}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property method kind=init
        \\      key: Literal "a"
        \\      value: FunctionExpression async
        \\        body: BlockStatement
        \\    Property method computed kind=init
        \\      key: Identifier b
        \\      value: FunctionExpression async
        \\        body: BlockStatement
        \\    Property method kind=init
        \\      key: Literal 1
        \\      value: FunctionExpression async
        \\        body: BlockStatement
    );
    try expect_parse(
        "{...a, ...b}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    SpreadElement
        \\      argument: Identifier a
        \\    SpreadElement
        \\      argument: Identifier b
    );
    try expect_parse(
        "{a = 1}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: AssignmentPattern
        \\        left: Identifier a
        \\        right: Literal 1
    );
    try expect_parse(
        "{a = 1, b = 2}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: AssignmentPattern
        \\        left: Identifier a
        \\        right: Literal 1
        \\    Property shorthand kind=init
        \\      key: Identifier b
        \\      value: AssignmentPattern
        \\        left: Identifier b
        \\        right: Literal 2
    );
    try expect_parse(
        "{__proto__: a, \"__proto__\": b}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property kind=init
        \\      key: Identifier __proto__
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Literal "__proto__"
        \\      value: Identifier b
    );
    try expect_parse(
        "{__proto__: a, __proto__: b, __proto__: c}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property kind=init
        \\      key: Identifier __proto__
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Identifier __proto__
        \\      value: Identifier b
        \\    Property kind=init
        \\      key: Identifier __proto__
        \\      value: Identifier c
    );
    try expect_parse(
        "{__proto__: a, [\"__proto__\"]: b, __proto__() {}, __proto__}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property kind=init
        \\      key: Identifier __proto__
        \\      value: Identifier a
        \\    Property computed kind=init
        \\      key: Literal "__proto__"
        \\      value: Identifier b
        \\    Property method kind=init
        \\      key: Identifier __proto__
        \\      value: FunctionExpression
        \\        body: BlockStatement
        \\    Property shorthand kind=init
        \\      key: Identifier __proto__
        \\      value: Identifier __proto__
    );
    try expect_parse(
        "{\"__proto__\": a, __proto_: b, 1: c}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property kind=init
        \\      key: Literal "__proto__"
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Identifier __proto_
        \\      value: Identifier b
        \\    Property kind=init
        \\      key: Literal 1
        \\      value: Identifier c
    );
    try expect_parse_error(
        "{\\u0067et a() {}}",
        setup_module,
        parse_object_literal,
        1,
        11,
        "Expected `:` here.",
    );
    try expect_parse_error(
        "{async\na() {}}",
        setup_module,
        parse_object_literal,
        2,
        1,
        "Expected `:` here.",
    );
    try expect_parse_error(
        "{a b}",
        setup_module,
        parse_object_literal,
        1,
        4,
        "Expected `:` here.",
    );
    try expect_parse_error(
        "{a",
        setup_module,
        parse_object_literal,
        1,
        3,
        "Expected `:` here.",
    );
    try expect_parse_error(
        "{a:}",
        setup_module,
        parse_object_literal,
        1,
        4,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "{if}",
        setup_module,
        parse_object_literal,
        1,
        2,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "{a: 1 b}",
        setup_module,
        parse_object_literal,
        1,
        7,
        "Expected `,` or `}` here.",
    );
    try expect_parse_error(
        "{*a}",
        setup_module,
        parse_object_literal,
        1,
        4,
        "Expected `(` here.",
    );
    try expect_parse_error(
        "{get a}",
        setup_module,
        parse_object_literal,
        1,
        7,
        "Expected `(` here.",
    );
    try expect_parse_error(
        "{get *a() {}}",
        setup_module,
        parse_object_literal,
        1,
        6,
        "Expected a property name here.",
    );
    try expect_parse_error(
        "{async a}",
        setup_module,
        parse_object_literal,
        1,
        9,
        "Expected `(` here.",
    );
    try expect_parse_error(
        "{[a}",
        setup_module,
        parse_object_literal,
        1,
        4,
        "Expected `]` here.",
    );
    try expect_parse_error(
        "{#a: 1}",
        setup_module,
        parse_object_literal,
        1,
        2,
        "Expected a property name here.",
    );
    try expect_parse_error(
        "{a = 1 b}",
        setup_module,
        parse_object_literal,
        1,
        8,
        "Expected `,` or `}` here.",
    );
    try expect_parse_error(
        "{a = {b = 1}}",
        setup_module,
        parse_object_literal,
        1,
        9,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "{a: 1 = 2}",
        setup_module,
        parse_object_literal,
        1,
        5,
        "This expression cannot be assigned to.",
    );
    try expect_parse(
        "{eval = 1, [eval]: 2}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier eval
        \\      value: AssignmentPattern
        \\        left: Identifier eval
        \\        right: Literal 1
        \\    Property computed kind=init
        \\      key: Identifier eval
        \\      value: Literal 2
    );
}

test "parse_property_definition erases the type parameters of a method" {
    try expect_parse(
        "a<T>(b: T) {}",
        setup_module,
        parse_property_definition_first,
        \\Property method kind=init
        \\  key: Identifier a
        \\  value: FunctionExpression
        \\    params:
        \\      Identifier b
        \\    body: BlockStatement
    );
    try expect_parse(
        "get<T>() {}",
        setup_module,
        parse_property_definition_first,
        \\Property method kind=init
        \\  key: Identifier get
        \\  value: FunctionExpression
        \\    body: BlockStatement
    );
    try expect_parse(
        "[a]<T>() {}",
        setup_module,
        parse_property_definition_first,
        \\Property method computed kind=init
        \\  key: Identifier a
        \\  value: FunctionExpression
        \\    body: BlockStatement
    );
    try expect_parse_error(
        "get a<T>() {}",
        setup_module,
        parse_property_definition_first,
        1,
        6,
        "Expected `(` here.",
    );
}

test "parse_property_definition" {
    try expect_parse(
        "a: 1",
        setup_module,
        parse_property_definition_first,
        \\Property kind=init
        \\  key: Identifier a
        \\  value: Literal 1
    );
    try expect_parse(
        "a = 1",
        setup_module,
        parse_property_definition_first,
        \\Property shorthand kind=init
        \\  key: Identifier a
        \\  value: AssignmentPattern
        \\    left: Identifier a
        \\    right: Literal 1
    );
    try expect_parse(
        "a() {}",
        setup_module,
        parse_property_definition_first,
        \\Property method kind=init
        \\  key: Identifier a
        \\  value: FunctionExpression
        \\    body: BlockStatement
    );
    try expect_parse(
        "...a",
        setup_module,
        parse_property_definition_first,
        \\SpreadElement
        \\  argument: Identifier a
    );
    try expect_parse(
        "__proto__: a",
        setup_module,
        parse_property_definition_first,
        \\Property kind=init
        \\  key: Identifier __proto__
        \\  value: Identifier a
    );
}

test "parse_property_name" {
    try expect_parse(
        "a",
        setup_module,
        parse_property_name_key,
        \\Identifier a
    );
    try expect_parse(
        "if",
        setup_module,
        parse_property_name_key,
        \\Identifier if
    );
    try expect_parse(
        "\"a\"",
        setup_module,
        parse_property_name_key,
        \\Literal "a"
    );
    try expect_parse(
        "1",
        setup_module,
        parse_property_name_key,
        \\Literal 1
    );
    try expect_parse(
        "1n",
        setup_module,
        parse_property_name_key,
        \\Literal 1n
    );
    try expect_parse(
        "[a + b]",
        setup_module,
        parse_property_name_key,
        \\BinaryExpression operator=+
        \\  left: Identifier a
        \\  right: Identifier b
    );
    try expect_parse_error(
        "[a",
        setup_module,
        parse_property_name_key,
        1,
        3,
        "Expected `]` here.",
    );
    try expect_parse_error(
        "#a",
        setup_module,
        parse_property_name_key,
        1,
        1,
        "Expected a property name here.",
    );
    try expect_parse_error(
        "(",
        setup_module,
        parse_property_name_key,
        1,
        1,
        "Expected a property name here.",
    );
    try expect_parse_error(
        "[{a = 1}]",
        setup_module,
        parse_property_name_key,
        1,
        5,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "parse_parenthesized_or_arrow" {
    try expect_parse(
        "(a)",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\Identifier a
    );
    try expect_parse(
        "(a, b)",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\SequenceExpression
        \\  expressions:
        \\    Identifier a
        \\    Identifier b
    );
    try expect_parse(
        "((a))",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\Identifier a
    );
    try expect_parse(
        "(a, (b, c))",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\SequenceExpression
        \\  expressions:
        \\    Identifier a
        \\    SequenceExpression
        \\      expressions:
        \\        Identifier b
        \\        Identifier c
    );
    try expect_parse(
        "() => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  body: Identifier a
    );
    try expect_parse(
        "(a) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier a
    );
    try expect_parse(
        "(a, b,) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\    Identifier b
        \\  body: Identifier a
    );
    try expect_parse(
        "(...a) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    RestElement
        \\      argument: Identifier a
        \\  body: Identifier a
    );
    try expect_parse(
        "(a, ...[b]) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\    RestElement
        \\      argument: ArrayPattern
        \\        elements:
        \\          Identifier b
        \\  body: Identifier a
    );
    try expect_parse(
        "({a = 1}) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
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
        "([a] = [], {b} = {}) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    AssignmentPattern
        \\      left: ArrayPattern
        \\        elements:
        \\          Identifier a
        \\      right: ArrayExpression
        \\    AssignmentPattern
        \\      left: ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier b
        \\            value: Identifier b
        \\      right: ObjectExpression
        \\  body: Identifier a
    );
    try expect_parse(
        "(a = (b) => c) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    AssignmentPattern
        \\      left: Identifier a
        \\      right: ArrowFunctionExpression expression
        \\        params:
        \\          Identifier b
        \\        body: Identifier c
        \\  body: Identifier a
    );
    try expect_parse(
        "(a, b) => (c, d) => e",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\    Identifier b
        \\  body: ArrowFunctionExpression expression
        \\    params:
        \\      Identifier c
        \\      Identifier d
        \\    body: Identifier e
    );
    try expect_parse(
        "((a) => b)",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier b
    );
    try expect_parse(
        "(yield)",
        setup_generator,
        parse_parenthesized_or_arrow_with_arrow,
        \\YieldExpression
    );
    try expect_parse(
        "(yield, async(a))",
        setup_generator,
        parse_parenthesized_or_arrow_with_arrow,
        \\SequenceExpression
        \\  expressions:
        \\    YieldExpression
        \\    CallExpression
        \\      callee: Identifier async
        \\      arguments:
        \\        Identifier a
    );
    try expect_parse(
        "(yield, (a))",
        setup_generator,
        parse_parenthesized_or_arrow_with_arrow,
        \\SequenceExpression
        \\  expressions:
        \\    YieldExpression
        \\    Identifier a
    );
    try expect_parse(
        "(x, await y)",
        setup_async_function,
        parse_parenthesized_or_arrow_with_arrow,
        \\SequenceExpression
        \\  expressions:
        \\    Identifier x
        \\    AwaitExpression
        \\      argument: Identifier y
    );
    try expect_parse(
        "(await a, (b) => b)",
        setup_async_function,
        parse_parenthesized_or_arrow_with_arrow,
        \\SequenceExpression
        \\  expressions:
        \\    AwaitExpression
        \\      argument: Identifier a
        \\    ArrowFunctionExpression expression
        \\      params:
        \\        Identifier b
        \\      body: Identifier b
    );
    try expect_parse_error(
        "(await a, (b) => b) => 1",
        setup_async_function,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        2,
        "The parameters of an arrow function cannot hold `await` or `yield`.",
    );
    try expect_parse_error(
        "(a = yield) => a",
        setup_function,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        6,
        "This reserved word cannot be a name.",
    );
    try expect_parse(
        "(a)",
        setup_module,
        parse_parenthesized_or_arrow_without_arrow,
        \\Identifier a
    );
    try expect_parse_error(
        "()",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        2,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "(a,)",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        3,
        "A trailing comma or rest element in parentheses needs `=>` after them.",
    );
    try expect_parse_error(
        "(...a)",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        2,
        "A trailing comma or rest element in parentheses needs `=>` after them.",
    );
    try expect_parse_error(
        "(...a, b) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        6,
        "A rest parameter must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "(...a,) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        6,
        "A rest parameter must be last, with no comma or default after it.",
    );
    try expect_parse_error(
        "(...a = 1) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        5,
        "A rest element cannot have a default value.",
    );
    try expect_parse_error(
        "(a b)",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        4,
        "Expected `,` or `)` here.",
    );
    try expect_parse_error(
        "(a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        3,
        "Expected `,` or `)` here.",
    );
    try expect_parse_error(
        "(,) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        2,
        "Expected an expression here.",
    );
    try expect_parse_error(
        "({a = 1})",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        5,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "({a = 1}, b)",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        5,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "(a = yield) => a",
        setup_generator,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        6,
        "The parameters of an arrow function cannot hold `await` or `yield`.",
    );
    try expect_parse_error(
        "(a = await b) => a",
        setup_async_function,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        6,
        "The parameters of an arrow function cannot hold `await` or `yield`.",
    );
    try expect_parse_error(
        "(a, (b = yield)) => a",
        setup_generator,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        10,
        "The parameters of an arrow function cannot hold `await` or `yield`.",
    );
    try expect_parse_error(
        "(a + b) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        2,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "((a)) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        3,
        "A parameter cannot be in parentheses.",
    );
    try expect_parse_error(
        "(a.b) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        2,
        "A parameter must be a name or a pattern of names.",
    );
    try expect_parse_error(
        "(a, a) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        5,
        "A function cannot have two parameters of the same name.",
    );
    try expect_parse_error(
        "(eval) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        2,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
}

test "__parse_primary_or_arrow_word" {
    try expect_parse(
        "this",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\ThisExpression
    );
    try expect_parse(
        "null",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\Literal null
    );
    try expect_parse(
        "true",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\Literal true
    );
    try expect_parse(
        "false",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\Literal false
    );
    try expect_parse(
        "a",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\Identifier a
    );
    try expect_parse(
        "function f() {}",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\FunctionExpression
        \\  id: Identifier f
        \\  body: BlockStatement
    );
    try expect_parse(
        "class A {}",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\ClassExpression
        \\  id: Identifier A
        \\  body: ClassBody
    );
    try expect_parse(
        "async function () {}",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\FunctionExpression async
        \\  body: BlockStatement
    );
    try expect_parse(
        "async a => a",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    Identifier a
        \\  body: Identifier a
    );
    try expect_parse(
        "async => 1",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier async
        \\  body: Literal 1
    );
    try expect_parse(
        "async",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\Identifier async
    );
    try expect_parse(
        "a => a",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier a
    );
    try expect_parse(
        "yi\\u0065ld2 => 1",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier yield2
        \\  body: Literal 1
    );
    try expect_parse(
        "async",
        setup_module,
        parse_primary_or_arrow_word_without_arrow,
        \\Identifier async
    );
    try expect_parse(
        "a",
        setup_module,
        parse_primary_or_arrow_word_without_arrow,
        \\Identifier a
    );
    try expect_parse_error(
        "async a",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        1,
        8,
        "Expected `=>` on the same line after the parameter.",
    );
    try expect_parse_error(
        "if",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "n\\u0075ll",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "yield => 1",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        1,
        1,
        "This reserved word cannot be a name.",
    );
}

test "__parse_primary_or_arrow_name_arrow" {
    try expect_parse(
        "a => a",
        setup_module,
        parse_name_arrow_plain,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier a
    );
    try expect_parse(
        "a => { return a; }",
        setup_module,
        parse_name_arrow_plain,
        \\ArrowFunctionExpression
        \\  params:
        \\    Identifier a
        \\  body: BlockStatement
        \\    body:
        \\      ReturnStatement
        \\        argument: Identifier a
    );
    try expect_parse(
        "a => await a",
        setup_module,
        parse_name_arrow_async,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    Identifier a
        \\  body: AwaitExpression
        \\    argument: Identifier a
    );
    try expect_parse_error(
        "a\n=> a",
        setup_module,
        parse_name_arrow_plain,
        2,
        1,
        "Expected `=>` on the same line after the parameter.",
    );
    try expect_parse_error(
        "a + 1",
        setup_module,
        parse_name_arrow_plain,
        1,
        3,
        "Expected `=>` on the same line after the parameter.",
    );
    try expect_parse_error(
        "eval => 1",
        setup_module,
        parse_name_arrow_plain,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "await => 1",
        setup_module,
        parse_name_arrow_async,
        1,
        1,
        "`await` is a reserved word in a module.",
    );
}

test "__parse_property_definition_modified" {
    try expect_parse(
        "get a() {}",
        setup_module,
        parse_property_definition_modified_at_word,
        \\Property kind=get
        \\  key: Identifier a
        \\  value: FunctionExpression
        \\    body: BlockStatement
    );
    try expect_parse(
        "set a(b) {}",
        setup_module,
        parse_property_definition_modified_at_word,
        \\Property kind=set
        \\  key: Identifier a
        \\  value: FunctionExpression
        \\    params:
        \\      Identifier b
        \\    body: BlockStatement
    );
    try expect_parse(
        "get [a]() {}",
        setup_module,
        parse_property_definition_modified_at_word,
        \\Property computed kind=get
        \\  key: Identifier a
        \\  value: FunctionExpression
        \\    body: BlockStatement
    );
    try expect_parse(
        "set 'a'(b) {}",
        setup_module,
        parse_property_definition_modified_at_word,
        \\Property kind=set
        \\  key: Literal "a"
        \\  value: FunctionExpression
        \\    params:
        \\      Identifier b
        \\    body: BlockStatement
    );
    try expect_parse(
        "async a() {}",
        setup_module,
        parse_property_definition_modified_at_word,
        \\Property method kind=init
        \\  key: Identifier a
        \\  value: FunctionExpression async
        \\    body: BlockStatement
    );
    try expect_parse(
        "async *a() {}",
        setup_module,
        parse_property_definition_modified_at_word,
        \\Property method kind=init
        \\  key: Identifier a
        \\  value: FunctionExpression generator async
        \\    body: BlockStatement
    );
    try expect_parse(
        "async 1() { await b; }",
        setup_module,
        parse_property_definition_modified_at_word,
        \\Property method kind=init
        \\  key: Literal 1
        \\  value: FunctionExpression async
        \\    body: BlockStatement
        \\      body:
        \\        ExpressionStatement
        \\          expression: AwaitExpression
        \\            argument: Identifier b
    );
    try expect_parse(
        "get if() {}",
        setup_module,
        parse_property_definition_modified_at_word,
        \\Property kind=get
        \\  key: Identifier if
        \\  value: FunctionExpression
        \\    body: BlockStatement
    );
    try expect_parse_error(
        "get a",
        setup_module,
        parse_property_definition_modified_at_word,
        1,
        6,
        "Expected `(` here.",
    );
    try expect_parse_error(
        "set a() {}",
        setup_module,
        parse_property_definition_modified_at_word,
        1,
        6,
        "A setter needs exactly one parameter.",
    );
    try expect_parse_error(
        "get a(b) {}",
        setup_module,
        parse_property_definition_modified_at_word,
        1,
        6,
        "A getter cannot have parameters.",
    );
    try expect_parse_error(
        "async *() {}",
        setup_module,
        parse_property_definition_modified_at_word,
        1,
        8,
        "Expected a property name here.",
    );
    try expect_parse_error(
        "get *a() {}",
        setup_module,
        parse_property_definition_modified_at_word,
        1,
        5,
        "Expected a property name here.",
    );
}

test "__parse_property_definition_method" {
    try expect_parse(
        "a() {}",
        setup_module,
        parse_property_definition_method_plain,
        \\Property method kind=init
        \\  key: Identifier a
        \\  value: FunctionExpression
        \\    body: BlockStatement
    );
    try expect_parse(
        "[a](b, c) { return b; }",
        setup_module,
        parse_property_definition_method_plain,
        \\Property method computed kind=init
        \\  key: Identifier a
        \\  value: FunctionExpression
        \\    params:
        \\      Identifier b
        \\      Identifier c
        \\    body: BlockStatement
        \\      body:
        \\        ReturnStatement
        \\          argument: Identifier b
    );
    try expect_parse(
        "'a'() { super.b; }",
        setup_module,
        parse_property_definition_method_plain,
        \\Property method kind=init
        \\  key: Literal "a"
        \\  value: FunctionExpression
        \\    body: BlockStatement
        \\      body:
        \\        ExpressionStatement
        \\          expression: MemberExpression
        \\            object: Super
        \\            property: Identifier b
    );
    try expect_parse(
        "a() { yield; }",
        setup_module,
        parse_property_definition_method_generator,
        \\Property method kind=init
        \\  key: Identifier a
        \\  value: FunctionExpression generator
        \\    body: BlockStatement
        \\      body:
        \\        ExpressionStatement
        \\          expression: YieldExpression
    );
    try expect_parse(
        "a(b) {}",
        setup_module,
        parse_property_definition_method_setter,
        \\Property kind=set
        \\  key: Identifier a
        \\  value: FunctionExpression
        \\    params:
        \\      Identifier b
        \\    body: BlockStatement
    );
    try expect_parse_error(
        "a {}",
        setup_module,
        parse_property_definition_method_plain,
        1,
        3,
        "Expected `(` here.",
    );
    try expect_parse_error(
        "a() { super(); }",
        setup_module,
        parse_property_definition_method_plain,
        1,
        7,
        "`super(...)` is only valid in the constructor of a class with `extends`.",
    );
    try expect_parse_error(
        "a(...b) {}",
        setup_module,
        parse_property_definition_method_setter,
        1,
        2,
        "A setter cannot have a rest parameter.",
    );
}

test "__parse_property_definition_shorthand" {
    try expect_parse(
        "a",
        setup_module,
        parse_property_definition_shorthand_at_name,
        \\Property shorthand kind=init
        \\  key: Identifier a
        \\  value: Identifier a
    );
    try expect_parse(
        "a = 1",
        setup_module,
        parse_property_definition_shorthand_at_name,
        \\Property shorthand kind=init
        \\  key: Identifier a
        \\  value: AssignmentPattern
        \\    left: Identifier a
        \\    right: Literal 1
    );
    try expect_parse(
        "eval",
        setup_module,
        parse_property_definition_shorthand_at_name,
        \\Property shorthand kind=init
        \\  key: Identifier eval
        \\  value: Identifier eval
    );
    try expect_parse(
        "a = b = c",
        setup_module,
        parse_property_definition_shorthand_at_name,
        \\Property shorthand kind=init
        \\  key: Identifier a
        \\  value: AssignmentPattern
        \\    left: Identifier a
        \\    right: AssignmentExpression operator==
        \\      left: Identifier b
        \\      right: Identifier c
    );
    try expect_parse_error(
        "if",
        setup_module,
        parse_property_definition_shorthand_at_name,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "await",
        setup_module,
        parse_property_definition_shorthand_at_name,
        1,
        1,
        "`await` is a reserved word in a module.",
    );
    try expect_parse_error(
        "arguments",
        setup_field,
        parse_property_definition_shorthand_at_name,
        1,
        1,
        "A class field cannot use `arguments`.",
    );
    try expect_parse_error(
        "a = {b = 1}",
        setup_module,
        parse_property_definition_shorthand_at_name,
        1,
        8,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "__parse_parenthesized_or_arrow_finish" {
    try expect_parse(
        "a",
        setup_module,
        parse_parenthesized_or_arrow_finish_of_list,
        \\Identifier a
    );
    try expect_parse(
        "a, b",
        setup_module,
        parse_parenthesized_or_arrow_finish_of_list,
        \\SequenceExpression
        \\  expressions:
        \\    Identifier a
        \\    Identifier b
    );
    try expect_parse(
        "a = 1, b, c => d",
        setup_module,
        parse_parenthesized_or_arrow_finish_of_list,
        \\SequenceExpression
        \\  expressions:
        \\    AssignmentExpression operator==
        \\      left: Identifier a
        \\      right: Literal 1
        \\    Identifier b
        \\    ArrowFunctionExpression expression
        \\      params:
        \\        Identifier c
        \\      body: Identifier d
    );
}

//
// Checks that __parse_primary_or_arrow_word reads an `async` with `function` on the next line as
// the name `async` alone, because a line break between them ends the async function, by parsing
// it and checking the node and the token left after it.
//
test "__parse_primary_or_arrow_word leaves a `function` on the next line after `async`" {
    const gpa = std.testing.allocator;
    var test_parser: operators_test.TestParser = undefined;
    defer operators_test.deinit_test_parser(gpa, &test_parser);
    try operators_test.init_test_parser(gpa, &test_parser, "async\nfunction f() {}", setup_module);
    const node = try parse_primary_or_arrow_word_with_arrow(gpa, &test_parser.parser);
    try expect(syntax_tree.node_at(&test_parser.tree, node).data == .identifier);
    try expect(test_parser.parser.current.keyword == .function);
}

//
// Checks that parse_object_literal reads `get`, `set` and `async` followed by `,`, `}` or `=` as
// shorthand properties rather than the start of a getter, setter or async method, by comparing
// the tree with acorn's.
//
test "parse_object_literal reads `get`, `set` and `async` as shorthand properties" {
    try expect_parse(
        "{get, set, async}",
        setup_module,
        parse_object_literal,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier get
        \\      value: Identifier get
        \\    Property shorthand kind=init
        \\      key: Identifier set
        \\      value: Identifier set
        \\    Property shorthand kind=init
        \\      key: Identifier async
        \\      value: Identifier async
    );
}

//
// Checks that parse_parenthesized_or_arrow reads `(a)` with `=>` on the next line as the
// parenthesized name, because a line break before the `=>` ends the arrow function, by parsing it
// and checking the node and the token left after it.
//
test "parse_parenthesized_or_arrow leaves a `=>` on the next line after `(a)`" {
    const gpa = std.testing.allocator;
    var test_parser: operators_test.TestParser = undefined;
    defer operators_test.deinit_test_parser(gpa, &test_parser);
    try operators_test.init_test_parser(gpa, &test_parser, "(a)\n=> b", setup_module);
    const node = try parse_parenthesized_or_arrow_with_arrow(gpa, &test_parser.parser);
    const expression = syntax_tree.node_at(&test_parser.tree, node);
    try expect(expression.data == .identifier);
    try expect(expression.is_parenthesized);
    try expect(test_parser.parser.current.kind == .arrow);
}

//
// Checks that __parse_primary_or_arrow_word reads `async` before an unescaped `in` or
// `instanceof` as the name `async` alone, leaving the operator, and that an escaped `in` or
// `instanceof` is still read as a reserved parameter name and refused, as acorn does. Each case is
// parsed both by the word parser alone and as a whole expression, whose tree is compared with
// acorn's.
//
test "__parse_primary_or_arrow_word reads `async` before `in` or `instanceof` as a name" {
    const gpa = std.testing.allocator;
    const operators = [_][]const u8{
        "async in o",
        "async instanceof o",
    };
    const keywords = [_]tokenizer_module.Keyword{
        .in,
        .instanceof,
    };
    for (operators, keywords) |source, keyword| {
        var test_parser: operators_test.TestParser = undefined;
        defer operators_test.deinit_test_parser(gpa, &test_parser);
        try operators_test.init_test_parser(gpa, &test_parser, source, setup_module);
        const node = try parse_primary_or_arrow_word_with_arrow(gpa, &test_parser.parser);
        try expect(syntax_tree.node_at(&test_parser.tree, node).data == .identifier);
        try expect(test_parser.parser.current.keyword == keyword);
    }
    try expect_parse(
        "async in o",
        setup_module,
        operators_test.parse_expression_with_in,
        \\BinaryExpression operator=in
        \\  left: Identifier async
        \\  right: Identifier o
    );
    try expect_parse(
        "async instanceof Object",
        setup_module,
        operators_test.parse_expression_with_in,
        \\BinaryExpression operator=instanceof
        \\  left: Identifier async
        \\  right: Identifier Object
    );
    try expect_parse_error(
        "async \\u0069n o",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        1,
        7,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "async \\u0069nstanceof o",
        setup_module,
        parse_primary_or_arrow_word_with_arrow,
        1,
        7,
        "This reserved word cannot be a name.",
    );
}

test "parse_parenthesized_or_arrow erases parameter types, `?` and a return type" {
    try expect_parse(
        "(a: T, b?: U, c?, d: V = 1, ...e: W[]): X => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\    Identifier b
        \\    Identifier c
        \\    AssignmentPattern
        \\      left: Identifier d
        \\      right: Literal 1
        \\    RestElement
        \\      argument: Identifier e
        \\  body: Identifier a
    );
    try expect_parse(
        "({ a }: T, [b]: U): void => {}",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression
        \\  params:
        \\    ObjectPattern
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: Identifier a
        \\    ArrayPattern
        \\      elements:
        \\        Identifier b
        \\  body: BlockStatement
    );
    try expect_parse(
        "(a): a is T => true",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Literal true
    );
    try expect_parse_error(
        "(a: T)",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        3,
        "A `?` or type annotation in parentheses needs `=>` after them.",
    );
    try expect_parse_error(
        "(a, b?)",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        6,
        "A `?` or type annotation in parentheses needs `=>` after them.",
    );
    try expect_parse_error(
        "(a: T) => a",
        setup_module,
        parse_parenthesized_or_arrow_without_arrow,
        1,
        3,
        "A `?` or type annotation in parentheses needs `=>` after them.",
    );
    try expect_parse_error(
        "(a): T\n=> a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        2,
        1,
        "Expected `=>` after the return type.",
    );
    try expect_parse_error(
        "(a = 1: T) => a",
        setup_module,
        parse_parenthesized_or_arrow_with_arrow,
        1,
        7,
        "Expected `,` or `)` here.",
    );
}

//
// Parses an assignment expression as the first element of a cover and calls
// parse_primary.parse_cover_parameter_type after it.
//
pub fn parse_cover_parameter_type_after_element(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    parser.cover_parameter_start = parser.current.start;
    const element = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
    parser.cover_parameter_start = null;
    return parse_primary.parse_cover_parameter_type(gpa, parser, element);
}

test "parse_cover_parameter_type reads a type annotation and a default" {
    try expect_parse("a", setup_module, parse_cover_parameter_type_after_element, "Identifier a");
    try expect_parse(
        "a: T",
        setup_module,
        parse_cover_parameter_type_after_element,
        "Identifier a",
    );
    try expect_parse(
        "a?: T",
        setup_module,
        parse_cover_parameter_type_after_element,
        "Identifier a",
    );
    try expect_parse(
        "a: T = b",
        setup_module,
        parse_cover_parameter_type_after_element,
        \\AssignmentExpression operator==
        \\  left: Identifier a
        \\  right: Identifier b
    );
    try expect_parse_error(
        "a: = b",
        setup_module,
        parse_cover_parameter_type_after_element,
        1,
        4,
        "Expected a type here.",
    );
}

//
// Reads the first token, `)`, and calls parse_primary.parse_arrow_return_type at the `:` after
// it, then the arrow function's body, and returns an Identifier node for `)`'s place.
//
pub fn parse_arrow_return_type_after_parenthesis(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    try parser_module.advance(gpa, parser);
    try parse_primary.parse_arrow_return_type(gpa, parser);
    try parser_module.advance(gpa, parser);
    return parse_operators.parse_assignment_expression(gpa, parser, true);
}

test "parse_arrow_return_type reads a type and needs `=>` on the same line" {
    try expect_parse(
        "): T => a",
        setup_module,
        parse_arrow_return_type_after_parenthesis,
        "Identifier a",
    );
    try expect_parse(
        "): Promise<Array<T>> => a",
        setup_module,
        parse_arrow_return_type_after_parenthesis,
        "Identifier a",
    );
    try expect_parse_error(
        "): T a",
        setup_module,
        parse_arrow_return_type_after_parenthesis,
        1,
        6,
        "Expected `=>` after the return type.",
    );
    try expect_parse_error(
        "): => a",
        setup_module,
        parse_arrow_return_type_after_parenthesis,
        1,
        4,
        "Expected a type here.",
    );
}
