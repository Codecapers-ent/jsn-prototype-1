//
// Tests ts-parse-control-flow.zig. Each test sets up a parser over a short module, calls one
// function of ts-parse-control-flow.zig at the first token and compares the tree it returns,
// printed as `jsn --parse` prints it, with the tree acorn builds for the same source, or checks the
// syntax error and where it points. The functions of the other parse files that these call are the
// real ones, so a test also checks that the statements hand the right tokens to them.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const parse_control_flow = @import("ts-parse-control-flow.zig");
const parser_module = @import("ts-parser.zig");
const printer = @import("syntax-tree-printer.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const NodeIndex = syntax_tree.NodeIndex;
const Parser = parser_module.Parser;

//
// A parser over a source held in memory, with the tree it builds, so a test can call one parse
// function at the current token and print the node it returns.
//
const Fixture = struct {
    reader: std.Io.Reader,
    tokenizer: tokenizer_module.Tokenizer,
    tree: syntax_tree.Tree,
    diagnostic: Diagnostic,
    parser: Parser,
    listener_context: u8,
};

//
// Takes no note of a module specifier.
//
fn ignore_module_request(
    context: *anyopaque,
    gpa: Allocator,
    specifier: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
    location: SourceLocation,
) Allocator.Error!void {
    _ = context;
    _ = gpa;
    _ = specifier;
    _ = location;
    _ = attributes;
}

//
// Sets up `fixture` to parse `source`, which is at least 4 bytes long, as the tokenizer's reader
// needs, with the parser at its first token.
//
fn init_fixture(gpa: Allocator, fixture: *Fixture, source: []const u8) !void {
    fixture.reader = std.Io.Reader.fixed(source);
    tokenizer_module.init_tokenizer(&fixture.tokenizer, &fixture.reader);
    errdefer tokenizer_module.deinit_tokenizer(gpa, &fixture.tokenizer);
    syntax_tree.init_tree(&fixture.tree);
    errdefer syntax_tree.deinit_tree(gpa, &fixture.tree);
    fixture.diagnostic = .{
        .location = .{
            .line = 1,
            .column = 1,
        },
        .message = "no error",
    };
    fixture.listener_context = 0;
    try parser_module.init_parser(
        gpa,
        &fixture.parser,
        &fixture.tokenizer,
        &fixture.tree,
        &fixture.diagnostic,
        .{
            .context = &fixture.listener_context,
            .on_module_request = ignore_module_request,
        },
    );
}

//
// Frees the memory of `fixture`.
//
fn deinit_fixture(gpa: Allocator, fixture: *Fixture) void {
    parser_module.deinit_parser(gpa, &fixture.parser);
    syntax_tree.deinit_tree(gpa, &fixture.tree);
    tokenizer_module.deinit_tokenizer(gpa, &fixture.tokenizer);
}

//
// Prints the node at `index` as `jsn --parse` would at the top level, with no indentation, and
// returns the text, which the caller frees.
//
fn print_tree(gpa: Allocator, fixture: *Fixture, index: NodeIndex) ![]u8 {
    var writer: std.Io.Writer.Allocating = .init(gpa);
    defer writer.deinit();
    var tasks: std.ArrayList(printer.PrintTask) = .empty;
    defer tasks.deinit(gpa);
    printer.print_node(gpa, &writer.writer, &fixture.tree, &tasks, index, 0) catch |err| {
        switch (err) {
            error.WriteFailed => return error.OutOfMemory,
            error.OutOfMemory => return error.OutOfMemory,
        }
    };
    return writer.toOwnedSlice();
}

//
// Checks that the node at `index` prints as `expected`, which is acorn's tree for the same source.
//
fn expect_tree(fixture: *Fixture, index: NodeIndex, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    const text = try print_tree(gpa, fixture, index);
    defer gpa.free(text);
    try expectEqualStrings(expected, text);
}

//
// Checks that the parser reported `message` at `line` and `column`.
//
fn expect_diagnostic(fixture: *Fixture, line: u64, column: u64, message: []const u8) !void {
    try expectEqualStrings(message, fixture.diagnostic.message);
    try expectEqual(line, fixture.diagnostic.location.line);
    try expectEqual(column, fixture.diagnostic.location.column);
}
// Parses `source` with `function`, called as function(gpa, parser), and checks the tree it returns
// against `expected` and that the parser read the whole source.
//
fn expect_parse(source: []const u8, comptime function: anytype, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    const node = try function(gpa, &fixture.parser);
    try expect_tree(&fixture, node, expected);
    try expectEqual(tokenizer_module.Token.Kind.end_of_file, fixture.parser.current.kind);
}

//
// Parses `source` with `function` and checks that it fails with `message` at `line` and `column`.
//
fn expect_parse_error(
    source: []const u8,
    comptime function: anytype,
    line: u64,
    column: u64,
    message: []const u8,
) !void {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    try expectError(error.InvalidSyntax, function(gpa, &fixture.parser));
    try expect_diagnostic(&fixture, line, column, message);
}

//
// Sets up `fixture` over `source` with the context of a loop body in a function that is not
// async, so `break`, `continue` and `return` can stand and `for await` cannot.
//
fn init_loop_fixture(gpa: Allocator, fixture: *Fixture, source: []const u8) !void {
    try init_fixture(gpa, fixture, source);
    fixture.parser.context.in_function = true;
    fixture.parser.context.is_async = false;
    fixture.parser.context.in_iteration = true;
}

test "parse_control_flow_statement hands each keyword to its rule" {
    const statement = parse_control_flow.parse_control_flow_statement;
    try expect_parse("if (a) ;", statement,
        \\IfStatement
        \\  test: Identifier a
        \\  consequent: EmptyStatement
        \\
    );
    try expect_parse("switch (a) {}", statement,
        \\SwitchStatement
        \\  discriminant: Identifier a
        \\
    );
    try expect_parse("while (a) b;", statement,
        \\WhileStatement
        \\  test: Identifier a
        \\  body: ExpressionStatement
        \\    expression: Identifier b
        \\
    );
    try expect_parse("do ; while (a)", statement,
        \\DoWhileStatement
        \\  body: EmptyStatement
        \\  test: Identifier a
        \\
    );
    try expect_parse("for (;;) ;", statement,
        \\ForStatement
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("try {} finally {}", statement,
        \\TryStatement
        \\  block: BlockStatement
        \\  finalizer: BlockStatement
        \\
    );
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_loop_fixture(gpa, &fixture, "break; continue;");
    defer deinit_fixture(gpa, &fixture);
    const first = try statement(gpa, &fixture.parser);
    try expect_tree(&fixture, first, "BreakStatement\n");
    const second = try statement(gpa, &fixture.parser);
    try expect_tree(&fixture, second, "ContinueStatement\n");
}

test "parse_condition parses an expression in parentheses" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "(a, b) c");
    defer deinit_fixture(gpa, &fixture);
    const node = try parse_control_flow.parse_condition(gpa, &fixture.parser);
    try expect_tree(&fixture, node,
        \\SequenceExpression
        \\  expressions:
        \\    Identifier a
        \\    Identifier b
        \\
    );
    try expect(fixture.parser.current.kind == .identifier);
    try expect_parse_error("a) ;", parse_control_flow.parse_condition, 1, 1, "Expected `(` here.");
    try expect_parse_error("(a ;", parse_control_flow.parse_condition, 1, 4, "Expected `)` here.");
}

test "parse_if_statement parses `else` branches" {
    try expect_parse("if (a) b; else if (c) d; else { e }", parse_control_flow.parse_if_statement,
        \\IfStatement
        \\  test: Identifier a
        \\  consequent: ExpressionStatement
        \\    expression: Identifier b
        \\  alternate: IfStatement
        \\    test: Identifier c
        \\    consequent: ExpressionStatement
        \\      expression: Identifier d
        \\    alternate: BlockStatement
        \\      body:
        \\        ExpressionStatement
        \\          expression: Identifier e
        \\
    );
    try expect_parse_error(
        "if (a) function f() {}",
        parse_control_flow.parse_if_statement,
        1,
        8,
        "A function declaration cannot be the body of a statement. Put it in a block.",
    );
    try expect_parse_error(
        "if (a) ; else let b;",
        parse_control_flow.parse_if_statement,
        1,
        15,
        "A `let` or `const` declaration cannot be the body of a statement. Put it in a block.",
    );
}

test "parse_loop_body lets `continue` stand and restores the context" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "continue; ");
    defer deinit_fixture(gpa, &fixture);
    const node = try parse_control_flow.parse_loop_body(gpa, &fixture.parser);
    try expect_tree(&fixture, node, "ContinueStatement\n");
    try expect(!fixture.parser.context.in_iteration);
}

test "parse_while_statement parses its condition and body" {
    try expect_parse("while (a) break;", parse_control_flow.parse_while_statement,
        \\WhileStatement
        \\  test: Identifier a
        \\  body: BreakStatement
        \\
    );
    try expect_parse_error(
        "while (a) class C {}",
        parse_control_flow.parse_while_statement,
        1,
        11,
        "A class declaration cannot be the body of a statement. Put it in a block.",
    );
}

test "parse_do_while_statement may leave out its semicolon before any token" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "do a; while (b) c");
    defer deinit_fixture(gpa, &fixture);
    const node = try parse_control_flow.parse_do_while_statement(gpa, &fixture.parser);
    try expect_tree(&fixture, node,
        \\DoWhileStatement
        \\  body: ExpressionStatement
        \\    expression: Identifier a
        \\  test: Identifier b
        \\
    );
    try expect(fixture.parser.current.kind == .identifier);
    try expect_parse("do continue; while (a);", parse_control_flow.parse_do_while_statement,
        \\DoWhileStatement
        \\  body: ContinueStatement
        \\  test: Identifier a
        \\
    );
    try expect_parse_error(
        "do ; until (a)",
        parse_control_flow.parse_do_while_statement,
        1,
        6,
        "Expected `while` here.",
    );
}

test "parse_switch_statement parses cases in one scope" {
    try expect_parse(
        "switch (a) { case 1: b; break; default: case 2: { c } }",
        parse_control_flow.parse_switch_statement,
        \\SwitchStatement
        \\  discriminant: Identifier a
        \\  cases:
        \\    SwitchCase
        \\      consequent:
        \\        ExpressionStatement
        \\          expression: Identifier b
        \\        BreakStatement
        \\      test: Literal 1
        \\    SwitchCase
        \\    SwitchCase
        \\      consequent:
        \\        BlockStatement
        \\          body:
        \\            ExpressionStatement
        \\              expression: Identifier c
        \\      test: Literal 2
        \\
    );
    try expect_parse_error(
        "switch (a) { case 1: let b; case 2: let b; }",
        parse_control_flow.parse_switch_statement,
        1,
        41,
        "This name is already declared in this scope.",
    );
    try expect_parse_error(
        "switch (a) { case 1: continue; }",
        parse_control_flow.parse_switch_statement,
        1,
        22,
        "`continue` can only appear in a loop.",
    );
    try expect_parse_error(
        "switch a {}",
        parse_control_flow.parse_switch_statement,
        1,
        8,
        "Expected `(` here.",
    );
    try expect_parse_error(
        "switch (a) case",
        parse_control_flow.parse_switch_statement,
        1,
        12,
        "Expected `{` here.",
    );
}

test "__parse_switch_statement_cases reads `case (a):` as a test, not an arrow function" {
    try expect_parse(
        "switch (a) { case (b): c; }",
        parse_control_flow.parse_switch_statement,
        \\SwitchStatement
        \\  discriminant: Identifier a
        \\  cases:
        \\    SwitchCase
        \\      consequent:
        \\        ExpressionStatement
        \\          expression: Identifier c
        \\      test: Identifier b
        \\
    );
    try expect_parse(
        "switch (a) { case (b: T): U => b: c; }",
        parse_control_flow.parse_switch_statement,
        \\SwitchStatement
        \\  discriminant: Identifier a
        \\  cases:
        \\    SwitchCase
        \\      consequent:
        \\        ExpressionStatement
        \\          expression: Identifier c
        \\      test: ArrowFunctionExpression expression
        \\        params:
        \\          Identifier b
        \\        body: Identifier b
        \\
    );
}

test "__parse_switch_statement_cases allows one default and needs case or default" {
    const cases = parse_control_flow.__parse_switch_statement_cases;
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "case 1: default: }");
    defer deinit_fixture(gpa, &fixture);
    const list = try cases(gpa, &fixture.parser);
    try expectEqual(@as(u32, 2), list.count);
    try expect(fixture.parser.current.kind == .right_brace);
    try expect_parse_error(
        "default: a; default: }",
        cases,
        1,
        13,
        "A `switch` statement can have only one `default` clause.",
    );
    try expect_parse_error("a; }", cases, 1, 1, "Expected `case`, `default` or `}` here.");
    try expect_parse_error("case 1: a;", cases, 1, 11, "Expected `}` here.");
    try expect_parse_error("case 1 a; }", cases, 1, 8, "Expected `:` here.");
}

test "parse_for_statement parses every form of for loop" {
    const statement = parse_control_flow.parse_for_statement;
    try expect_parse("for (var i = 0, j; i < 1; i++) continue;", statement,
        \\ForStatement
        \\  init: VariableDeclaration kind=var
        \\    declarations:
        \\      VariableDeclarator
        \\        id: Identifier i
        \\        init: Literal 0
        \\      VariableDeclarator
        \\        id: Identifier j
        \\  test: BinaryExpression operator=<
        \\    left: Identifier i
        \\    right: Literal 1
        \\  update: UpdateExpression operator=++
        \\    argument: Identifier i
        \\  body: ContinueStatement
        \\
    );
    try expect_parse("for (let [a] of b) ;", statement,
        \\ForOfStatement
        \\  left: VariableDeclaration kind=let
        \\    declarations:
        \\      VariableDeclarator
        \\        id: ArrayPattern
        \\          elements:
        \\            Identifier a
        \\  right: Identifier b
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for (const a in b) ;", statement,
        \\ForInStatement
        \\  left: VariableDeclaration kind=const
        \\    declarations:
        \\      VariableDeclarator
        \\        id: Identifier a
        \\  right: Identifier b
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for (a.b of c) ;", statement,
        \\ForOfStatement
        \\  left: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
        \\  right: Identifier c
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for ({a = 1} of b) ;", statement,
        \\ForOfStatement
        \\  left: ObjectPattern
        \\    properties:
        \\      Property shorthand kind=init
        \\        key: Identifier a
        \\        value: AssignmentPattern
        \\          left: Identifier a
        \\          right: Literal 1
        \\  right: Identifier b
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for (x in y) break;", statement,
        \\ForInStatement
        \\  left: Identifier x
        \\  right: Identifier y
        \\  body: BreakStatement
        \\
    );
    try expect_parse("for await (a of b) ;", statement,
        \\ForOfStatement await
        \\  left: Identifier a
        \\  right: Identifier b
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for await (async of b) ;", statement,
        \\ForOfStatement await
        \\  left: Identifier async
        \\  right: Identifier b
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for (async of => {}; ;) ;", statement,
        \\ForStatement
        \\  init: ArrowFunctionExpression async
        \\    params:
        \\      Identifier of
        \\    body: BlockStatement
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for (async in b) ;", statement,
        \\ForInStatement
        \\  left: Identifier async
        \\  right: Identifier b
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for (async.x in b) ;", statement,
        \\ForInStatement
        \\  left: MemberExpression
        \\    object: Identifier async
        \\    property: Identifier x
        \\  right: Identifier b
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for ((async) of b) ;", statement,
        \\ForOfStatement
        \\  left: Identifier async
        \\  right: Identifier b
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for (a; b; c) ;", statement,
        \\ForStatement
        \\  init: Identifier a
        \\  test: Identifier b
        \\  update: Identifier c
        \\  body: EmptyStatement
        \\
    );
}

test "parse_for_statement keeps the names of its head in its own scope" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "for (let a;;) { let a; } let a;");
    defer deinit_fixture(gpa, &fixture);
    _ = try parse_control_flow.parse_for_statement(gpa, &fixture.parser);
    try expectEqual(@as(usize, 0), fixture.parser.scope_state.scopes.items.len);
    try expect_parse_error(
        "for (let a of b) { var a; }",
        parse_control_flow.parse_for_statement,
        1,
        24,
        "This name is already declared with `let`, `const`, `class`, `function` or `import`.",
    );
}

test "parse_for_statement refuses `for await` outside an async function" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_loop_fixture(gpa, &fixture, "for await (a of b) ;");
    defer deinit_fixture(gpa, &fixture);
    const result = parse_control_flow.parse_for_statement(gpa, &fixture.parser);
    try expectError(error.InvalidSyntax, result);
    try expect_diagnostic(
        &fixture,
        1,
        5,
        "`for await` can only appear in an async function or at the top level of a module.",
    );
    try expect_parse_error(
        "for (a of b c) ;",
        parse_control_flow.parse_for_statement,
        1,
        13,
        "Expected `)` here.",
    );
    try expect_parse_error(
        "for a ;",
        parse_control_flow.parse_for_statement,
        1,
        5,
        "Expected `(` here.",
    );
}

test "__parse_for_statement_after_parenthesis refuses `for await` on other loops" {
    const message = "Only a for-of statement can use `for await`.";
    const statement = parse_control_flow.parse_for_statement;
    try expect_parse_error("for await (;;) ;", statement, 1, 5, message);
    try expect_parse_error("for await (var a;;) ;", statement, 1, 5, message);
    try expect_parse_error("for await (a;;) ;", statement, 1, 5, message);
    try expect_parse_error("for await (a in b) ;", statement, 1, 5, message);
    try expect_parse_error("for await (var a in b) ;", statement, 1, 5, message);
}

test "__parse_for_statement_after_parenthesis checks the left side of for-in and for-of" {
    const statement = parse_control_flow.parse_for_statement;
    const message = "This expression cannot be assigned to.";
    try expect_parse_error("for (a = 1 of b) ;", statement, 1, 6, message);
    try expect_parse_error("for (a, b in c) ;", statement, 1, 6, message);
    try expect_parse_error("for (f?.() of b) ;", statement, 1, 6, message);
    try expect_parse_error(
        "for ({a = 1};;) ;",
        statement,
        1,
        9,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "for (async of b) ;");
    defer deinit_fixture(gpa, &fixture);
    try expectError(error.InvalidSyntax, statement(gpa, &fixture.parser));
}

test "__parse_for_statement_after_parenthesis reads a call as the left side, as TypeScript does" {
    const statement = parse_control_flow.parse_for_statement;
    try expect_parse("for (f() in b) ;", statement,
        \\ForInStatement
        \\  left: CallExpression
        \\    callee: Identifier f
        \\  right: Identifier b
        \\  body: EmptyStatement
        \\
    );
}

//
// A bare `async` before `in` is the left side of a for-in statement, not an arrow function with
// the parameter `in`; with `for await` the head must still be a for-of statement.
//
test "__parse_for_statement_after_parenthesis reads `async in` as a for-in head" {
    const statement = parse_control_flow.parse_for_statement;
    try expect_parse("for (async in {}) ;", statement,
        \\ForInStatement
        \\  left: Identifier async
        \\  right: ObjectExpression
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("for (async; ;) ;", statement,
        \\ForStatement
        \\  init: Identifier async
        \\  body: EmptyStatement
        \\
    );
    try expect_parse_error(
        "for (async \\u0069n b) ;",
        statement,
        1,
        12,
        "This reserved word cannot be a name.",
    );
}

test "__parse_for_statement_check_async_of refuses a bare `async` before `of`" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "async \\u0061sync (async) x");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const bare_token = parser.current;
    const bare = try parser_module.parse_identifier_reference(gpa, parser);
    const escaped_token = parser.current;
    const escaped = try parser_module.parse_identifier_reference(gpa, parser);
    const parenthesized_token = parser.current;
    try parser_module.advance(gpa, parser);
    const parenthesized = try parser_module.parse_identifier_reference(gpa, parser);
    parser_module.node_pointer(parser, parenthesized).is_parenthesized = true;
    try parser_module.advance(gpa, parser);
    const other_token = parser.current;
    const other = try parser_module.parse_identifier_reference(gpa, parser);
    const check = parse_control_flow.__parse_for_statement_check_async_of;
    try check(parser, escaped_token, escaped);
    try check(parser, parenthesized_token, parenthesized);
    try check(parser, other_token, other);
    const call = try parser_module.add_node(gpa, parser, bare_token.location, .empty_statement);
    try check(parser, bare_token, call);
    try expectError(error.InvalidSyntax, check(parser, bare_token, bare));
    try expect_diagnostic(
        &fixture,
        1,
        1,
        "A for-of statement cannot start with `async of`. Put `async` in parentheses.",
    );
}

test "__parse_for_statement_fail_await points at the `await`" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "    ");
    defer deinit_fixture(gpa, &fixture);
    const location: SourceLocation = .{
        .line = 3,
        .column = 7,
    };
    const result = parse_control_flow.__parse_for_statement_fail_await(&fixture.parser, location);
    try expectEqual(error.InvalidSyntax, result);
    try expect_diagnostic(&fixture, 3, 7, "Only a for-of statement can use `for await`.");
}

test "__parse_for_statement_check_declaration needs one declarator without initializer" {
    const statement = parse_control_flow.parse_for_statement;
    try expect_parse_error(
        "for (var a, b of c) ;",
        statement,
        1,
        13,
        "A for-in or for-of statement can declare only one binding.",
    );
    try expect_parse_error(
        "for (var a = 1 in c) ;",
        statement,
        1,
        10,
        "The binding of a for-in or for-of statement cannot have an initializer.",
    );
    try expect_parse_error(
        "for (let [a] = [] of c) ;",
        statement,
        1,
        10,
        "The binding of a for-in or for-of statement cannot have an initializer.",
    );
}

//
// Calls parse_for_rest with no init, as after `for (`.
//
fn parse_for_rest_without_init(gpa: Allocator, parser: *Parser) !NodeIndex {
    return parse_control_flow.parse_for_rest(gpa, parser, parser.current.location, null);
}

test "parse_for_rest parses the test, the update and the body" {
    try expect_parse("; a; ) ;", parse_for_rest_without_init,
        \\ForStatement
        \\  test: Identifier a
        \\  body: EmptyStatement
        \\
    );
    try expect_parse(";; b) ;", parse_for_rest_without_init,
        \\ForStatement
        \\  update: Identifier b
        \\  body: EmptyStatement
        \\
    );
    try expect_parse_error("; a ) ;", parse_for_rest_without_init, 1, 5, "Expected `;` here.");
    try expect_parse_error(";; b ;", parse_for_rest_without_init, 1, 6, "Expected `)` here.");
    try expect_parse_error("a;; b ;", parse_for_rest_without_init, 1, 1, "Expected `;` here.");
}

//
// Calls parse_for_in_or_of_rest with a name parsed first as the left side and no `await`.
//
fn parse_for_in_or_of_after_name(gpa: Allocator, parser: *Parser) !NodeIndex {
    const location = parser.current.location;
    const left = try parser_module.parse_identifier_reference(gpa, parser);
    return parse_control_flow.parse_for_in_or_of_rest(gpa, parser, location, left, null);
}

test "parse_for_in_or_of_rest parses an expression after `in` and an assignment after `of`" {
    try expect_parse("a in b, c) ;", parse_for_in_or_of_after_name,
        \\ForInStatement
        \\  left: Identifier a
        \\  right: SequenceExpression
        \\    expressions:
        \\      Identifier b
        \\      Identifier c
        \\  body: EmptyStatement
        \\
    );
    try expect_parse("a of b = c) ;", parse_for_in_or_of_after_name,
        \\ForOfStatement
        \\  left: Identifier a
        \\  right: AssignmentExpression operator==
        \\    left: Identifier b
        \\    right: Identifier c
        \\  body: EmptyStatement
        \\
    );
    try expect_parse_error(
        "a of b, c) ;",
        parse_for_in_or_of_after_name,
        1,
        7,
        "Expected `)` here.",
    );
    try expect_parse_error("a in b ;", parse_for_in_or_of_after_name, 1, 8, "Expected `)` here.");
}

test "parse_break_or_continue_statement checks where it stands" {
    const statement = parse_control_flow.parse_break_or_continue_statement;
    try expect_parse_error(
        "break;",
        statement,
        1,
        1,
        "`break` can only appear in a loop or a `switch` statement.",
    );
    try expect_parse_error("continue;", statement, 1, 1, "`continue` can only appear in a loop.");
    try expect_parse_error(
        "break a;",
        statement,
        1,
        7,
        "No statement around this one in the same function has this label.",
    );
    try expect_parse_error(
        "continue await;",
        statement,
        1,
        10,
        "`await` is a reserved word in a module.",
    );
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_loop_fixture(gpa, &fixture, "break\na; continue }");
    defer deinit_fixture(gpa, &fixture);
    const first = try statement(gpa, &fixture.parser);
    try expect_tree(&fixture, first, "BreakStatement\n");
    try expectEqual(@as(u64, 2), fixture.parser.current.location.line);
    try parser_module.advance(gpa, &fixture.parser);
    try parser_module.advance(gpa, &fixture.parser);
    const second = try statement(gpa, &fixture.parser);
    try expect_tree(&fixture, second, "ContinueStatement\n");
    try expect(fixture.parser.current.kind == .right_brace);
}

test "parse_break_or_continue_statement names a label around it" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "break a; continue b; continue a;");
    defer deinit_fixture(gpa, &fixture);
    const statement = parse_control_flow.parse_break_or_continue_statement;
    const a_name = try syntax_tree.add_string(gpa, &fixture.tree, "a");
    const b_name = try syntax_tree.add_string(gpa, &fixture.tree, "b");
    try fixture.parser.labels.append(gpa, .{
        .name = b_name,
        .is_loop = true,
    });
    try fixture.parser.labels.append(gpa, .{
        .name = a_name,
        .is_loop = false,
    });
    const first = try statement(gpa, &fixture.parser);
    try expect_tree(&fixture, first,
        \\BreakStatement
        \\  label: Identifier a
        \\
    );
    const second = try statement(gpa, &fixture.parser);
    try expect_tree(&fixture, second,
        \\ContinueStatement
        \\  label: Identifier b
        \\
    );
    try expectError(error.InvalidSyntax, statement(gpa, &fixture.parser));
    try expect_diagnostic(&fixture, 1, 31, "`continue` can only name the label of a loop.");
}

test "__parse_break_or_continue_statement_find_label sees only the current function's labels" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a ; ");
    defer deinit_fixture(gpa, &fixture);
    const find = parse_control_flow.__parse_break_or_continue_statement_find_label;
    try expect(find(&fixture.parser) == null);
    const name = try syntax_tree.add_string(gpa, &fixture.tree, "a");
    try fixture.parser.labels.append(gpa, .{
        .name = name,
        .is_loop = true,
    });
    const found = find(&fixture.parser).?;
    try expect(found.is_loop);
    fixture.parser.context.label_base = 1;
    try expect(find(&fixture.parser) == null);
}

test "parse_try_statement parses its clauses" {
    const statement = parse_control_flow.parse_try_statement;
    try expect_parse("try { a } catch (e) { b } finally { c }", statement,
        \\TryStatement
        \\  block: BlockStatement
        \\    body:
        \\      ExpressionStatement
        \\        expression: Identifier a
        \\  handler: CatchClause
        \\    param: Identifier e
        \\    body: BlockStatement
        \\      body:
        \\        ExpressionStatement
        \\          expression: Identifier b
        \\  finalizer: BlockStatement
        \\    body:
        \\      ExpressionStatement
        \\        expression: Identifier c
        \\
    );
    try expect_parse("try {} catch {}", parse_control_flow.parse_try_statement,
        \\TryStatement
        \\  block: BlockStatement
        \\  handler: CatchClause
        \\    body: BlockStatement
        \\
    );
    try expect_parse_error(
        "try {} a",
        statement,
        1,
        8,
        "A `try` statement needs a `catch` or a `finally` clause.",
    );
    try expect_parse_error("try a", statement, 1, 5, "Expected `{` here.");
    try expect_parse_error("try {} finally a", statement, 1, 16, "Expected `{` here.");
}

test "parse_catch_clause shares one scope between its parameter and its block" {
    try expect_parse("catch ([a, {b}]) {}", parse_control_flow.parse_catch_clause,
        \\CatchClause
        \\  param: ArrayPattern
        \\    elements:
        \\      Identifier a
        \\      ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier b
        \\            value: Identifier b
        \\  body: BlockStatement
        \\
    );
    try expect_parse("catch (e) { var e; }", parse_control_flow.parse_catch_clause,
        \\CatchClause
        \\  param: Identifier e
        \\  body: BlockStatement
        \\    body:
        \\      VariableDeclaration kind=var
        \\        declarations:
        \\          VariableDeclarator
        \\            id: Identifier e
        \\
    );
    const clause = parse_control_flow.parse_catch_clause;
    const lexical = "This name is already declared in this scope.";
    try expect_parse_error("catch (e) { let e; }", clause, 1, 17, lexical);
    try expect_parse_error("catch (e) { function e() {} }", clause, 1, 22, lexical);
    try expect_parse_error("catch ([e, e]) {}", clause, 1, 12, lexical);
    try expect_parse_error(
        "catch ([e]) { var e; }",
        clause,
        1,
        19,
        "This name is already declared with `let`, `const`, `class`, `function` or `import`.",
    );
    try expect_parse_error(
        "catch (eval) {}",
        clause,
        1,
        8,
        "A module cannot declare `eval` or `arguments`.",
    );
    try expect_parse_error("catch (e {}", clause, 1, 10, "Expected `)` here.");
}

//
// Parses one control flow statement of `source` in a loop body and prints it, so
// checkAllAllocationFailures can fail each allocation the rules make in turn.
//
fn parse_control_flow_and_print(gpa: Allocator, source: []const u8) !void {
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    const node = try parse_control_flow.parse_control_flow_statement(gpa, &fixture.parser);
    const text = try print_tree(gpa, &fixture, node);
    gpa.free(text);
}

test "parse_control_flow_statement frees everything when an allocation fails" {
    const sources = [_][]const u8{
        "if (a) { let b; } else c;",
        "switch (a) { case 1: let b; default: break; }",
        "for (let a = 0; a; a++) { continue; }",
        "for (const [a] of b) ;",
        "for (a in b) ;",
        "do { break; } while (a)",
        "try { a } catch ([b]) { var c; } finally { d }",
        "while (a) { b: for (;;) continue b; }",
    };
    for (sources) |source| {
        try std.testing.checkAllAllocationFailures(
            std.testing.allocator,
            parse_control_flow_and_print,
            .{source},
        );
    }
}

test "__parse_switch_check_using refuses a `using` declaration directly in a clause" {
    const cases = parse_control_flow.__parse_switch_statement_cases;
    const message = "A `using` declaration cannot stand directly in a `case` or `default` clause. " ++
        "Put it in a block.";
    try expect_parse_error("case 1: using a = b; }", cases, 1, 9, message);
    try expect_parse_error("default: await using a = b; }", cases, 1, 10, message);
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "case 1: { using a = b; } let c = d; e; }");
    defer deinit_fixture(gpa, &fixture);
    const list = try cases(gpa, &fixture.parser);
    try expectEqual(@as(u32, 1), list.count);
}

test "__parse_for_using reads a `using` head of a for or for-of statement and reads `using of` as a name" {
    const statement = parse_control_flow.parse_for_statement;
    try expect_parse_error("for (using a in b) ;", statement, 1, 14, "A for-in statement cannot declare a `using` binding.");
    try expect_parse_error("for (using a;;) ;", statement, 1, 12, "A `using` declaration needs an initializer, `= value`.");
    try expect_parse_error("for (using a = b, [c] = d;;) ;", statement, 1, 19, "A `using` declaration binds a name, not a pattern.");
    const gpa = std.testing.allocator;
    const Case = struct { source: []const u8, is_for_of: bool, is_using: bool };
    const cases = [_]Case{
        .{ .source = "for (using a of b) ;", .is_for_of = true, .is_using = true },
        .{ .source = "for (using a = b, c = d; a; ) ;", .is_for_of = false, .is_using = true },
        .{ .source = "for (using of = b;;) ;", .is_for_of = false, .is_using = true },
        .{ .source = "for (using of b) ;", .is_for_of = true, .is_using = false },
        .{ .source = "for (using.a of b) ;", .is_for_of = true, .is_using = false },
    };
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, case.source);
        defer deinit_fixture(gpa, &fixture);
        const node = try statement(gpa, &fixture.parser);
        const data = fixture.parser.tree.nodes.items[node].data;
        var left: syntax_tree.NodeIndex = undefined;
        if (case.is_for_of) {
            try expect(data == .for_of_statement);
            left = data.for_of_statement.left;
        } else {
            try expect(data == .for_statement);
            left = data.for_statement.init.?;
        }
        const left_data = fixture.parser.tree.nodes.items[left].data;
        try expectEqual(case.is_using, left_data == .variable_declaration and
            left_data.variable_declaration.kind == .using);
    }
}
