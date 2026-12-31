//
// Tests ts-parse-statements.zig. Each test sets up a parser over a short module, calls one function
// of ts-parse-statements.zig at the first token and compares the tree it returns, printed as `jsn
// --parse` prints it, with the tree acorn builds for the same source, or checks the syntax error
// and where it points. The functions of the other parse files that these call are the real ones,
// so a test also checks that the statements hand the right tokens to them.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_statements = @import("ts-parse-statements.zig");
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

//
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

test "parse_statement_list_item parses function, class and lexical declarations" {
    try expect_parse("function f() {}", parse_statements.parse_statement_list_item,
        \\FunctionDeclaration
        \\  id: Identifier f
        \\  body: BlockStatement
        \\
    );
    try expect_parse("class C {}", parse_statements.parse_statement_list_item,
        \\ClassDeclaration
        \\  id: Identifier C
        \\  body: ClassBody
        \\
    );
    try expect_parse("let a = 1, b;", parse_statements.parse_statement_list_item,
        \\VariableDeclaration kind=let
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier a
        \\      init: Literal 1
        \\    VariableDeclarator
        \\      id: Identifier b
        \\
    );
    try expect_parse("const [c] = d", parse_statements.parse_statement_list_item,
        \\VariableDeclaration kind=const
        \\  declarations:
        \\    VariableDeclarator
        \\      id: ArrayPattern
        \\        elements:
        \\          Identifier c
        \\      init: Identifier d
        \\
    );
    try expect_parse("async function g() {}", parse_statements.parse_statement_list_item,
        \\FunctionDeclaration async
        \\  id: Identifier g
        \\  body: BlockStatement
        \\
    );
}

test "parse_statement_list_item erases an interface or a type alias" {
    try expect_parse("interface I { a: string }", parse_statements.parse_statement_list_item,
        \\EmptyStatement
        \\
    );
    try expect_parse("type T<U> = U[];", parse_statements.parse_statement_list_item,
        \\EmptyStatement
        \\
    );
    try expect_parse("type = 1;", parse_statements.parse_statement_list_item,
        \\ExpressionStatement
        \\  expression: AssignmentExpression operator==
        \\    left: Identifier type
        \\    right: Literal 1
        \\
    );
}

test "parse_statement_list_item erases an ambient declaration" {
    try expect_parse("declare const a: number;", parse_statements.parse_statement_list_item,
        \\EmptyStatement
        \\
    );
    try expect_parse("declare module \"m\";", parse_statements.parse_statement_list_item,
        \\EmptyStatement
        \\
    );
    try expect_parse("declare = 1;", parse_statements.parse_statement_list_item,
        \\ExpressionStatement
        \\  expression: AssignmentExpression operator==
        \\    left: Identifier declare
        \\    right: Literal 1
        \\
    );
}

test "parse_statement_list_item reads an abstract class and erases an overload signature" {
    try expect_parse("abstract class A { abstract m(): void; n() {} }",
        parse_statements.parse_statement_list_item,
        \\ClassDeclaration
        \\  id: Identifier A
        \\  body: ClassBody
        \\    body:
        \\      MethodDefinition kind=method
        \\        key: Identifier n
        \\        value: FunctionExpression
        \\          body: BlockStatement
        \\
    );
    try expect_parse("function f(a: string): void;", parse_statements.parse_statement_list_item,
        \\EmptyStatement
        \\
    );
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "abstract\nclass B {}");
    defer deinit_fixture(gpa, &fixture);
    const first = try parse_statements.parse_statement_list_item(gpa, &fixture.parser);
    try expect_tree(&fixture, first,
        \\ExpressionStatement
        \\  expression: Identifier abstract
        \\
    );
    try expect(parser_module.is_keyword(&fixture.parser, .class));
}

test "is_abstract_class_start needs `abstract` and `class` on one line" {
    const cases = [_]struct {
        source: []const u8,
        is_start: bool,
    }{
        .{
            .source = "abstract class",
            .is_start = true,
        },
        .{
            .source = "abstract\nclass",
            .is_start = false,
        },
        .{
            .source = "abstract x",
            .is_start = false,
        },
        .{
            .source = "abstract \\u0063lass",
            .is_start = false,
        },
        .{
            .source = "\\u0061bstract class",
            .is_start = false,
        },
        .{
            .source = "other class",
            .is_start = false,
        },
    };
    const gpa = std.testing.allocator;
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, case.source);
        defer deinit_fixture(gpa, &fixture);
        try expectEqual(
            case.is_start,
            try parse_statements.is_abstract_class_start(gpa, &fixture.parser),
        );
    }
}

test "parse_statement_list_item parses `async` before a line break as an expression" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "async\nfunction h() {}");
    defer deinit_fixture(gpa, &fixture);
    const first = try parse_statements.parse_statement_list_item(gpa, &fixture.parser);
    try expect_tree(&fixture, first,
        \\ExpressionStatement
        \\  expression: Identifier async
        \\
    );
    const second = try parse_statements.parse_statement_list_item(gpa, &fixture.parser);
    try expect_tree(&fixture, second,
        \\FunctionDeclaration
        \\  id: Identifier h
        \\  body: BlockStatement
        \\
    );
}

test "parse_statement_list_item hands other statements to parse_statement" {
    try expect_parse("x;  ", parse_statements.parse_statement_list_item,
        \\ExpressionStatement
        \\  expression: Identifier x
        \\
    );
    try expect_parse_error(
        "let a = 1 b",
        parse_statements.parse_statement_list_item,
        1,
        11,
        "Expected `;` or a new line here.",
    );
}

test "is_async_function_start needs `async` and `function` on one line" {
    const cases = [_]struct {
        source: []const u8,
        is_start: bool,
    }{
        .{
            .source = "async function",
            .is_start = true,
        },
        .{
            .source = "async /* */ function",
            .is_start = true,
        },
        .{
            .source = "async\nfunction",
            .is_start = false,
        },
        .{
            .source = "async /*\n*/ function",
            .is_start = false,
        },
        .{
            .source = "async x",
            .is_start = false,
        },
        .{
            .source = "async (",
            .is_start = false,
        },
        .{
            .source = "async \\u0066unction",
            .is_start = false,
        },
        .{
            .source = "\\u0061sync function",
            .is_start = false,
        },
        .{
            .source = "other function",
            .is_start = false,
        },
    };
    const gpa = std.testing.allocator;
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, case.source);
        defer deinit_fixture(gpa, &fixture);
        try expectEqual(
            case.is_start,
            try parse_statements.is_async_function_start(gpa, &fixture.parser),
        );
    }
}

test "parse_statement parses blocks, empty statements, var and control flow" {
    try expect_parse("{ ; }", parse_statements.parse_statement,
        \\BlockStatement
        \\  body:
        \\    EmptyStatement
        \\
    );
    try expect_parse(";   ", parse_statements.parse_statement,
        \\EmptyStatement
        \\
    );
    try expect_parse("var {a} = b;", parse_statements.parse_statement,
        \\VariableDeclaration kind=var
        \\  declarations:
        \\    VariableDeclarator
        \\      id: ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier a
        \\            value: Identifier a
        \\      init: Identifier b
        \\
    );
    try expect_parse("if (a) ;", parse_statements.parse_statement,
        \\IfStatement
        \\  test: Identifier a
        \\  consequent: EmptyStatement
        \\
    );
    try expect_parse("throw new E();", parse_statements.parse_statement,
        \\ThrowStatement
        \\  argument: NewExpression
        \\    callee: Identifier E
        \\
    );
    try expect_parse("debugger;", parse_statements.parse_statement,
        \\DebuggerStatement
        \\
    );
    try expect_parse("debugger", parse_statements.parse_statement,
        \\DebuggerStatement
        \\
    );
    try expect_parse("import(\"a\");", parse_statements.parse_statement,
        \\ExpressionStatement
        \\  expression: ImportExpression
        \\    source: Literal "a"
        \\
    );
    try expect_parse("async;", parse_statements.parse_statement,
        \\ExpressionStatement
        \\  expression: Identifier async
        \\
    );
    try expect_parse("a: ;", parse_statements.parse_statement,
        \\LabeledStatement
        \\  body: EmptyStatement
        \\  label: Identifier a
        \\
    );
    try expect_parse("(a);", parse_statements.parse_statement,
        \\ExpressionStatement
        \\  expression: Identifier a
        \\
    );
}

test "parse_statement parses `return` in a function" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "return a;");
    defer deinit_fixture(gpa, &fixture);
    fixture.parser.context.in_function = true;
    const node = try parse_statements.parse_statement(gpa, &fixture.parser);
    try expect_tree(&fixture, node,
        \\ReturnStatement
        \\  argument: Identifier a
        \\
    );
}

test "parse_statement refuses declarations, `with`, imports and exports" {
    const statement = parse_statements.parse_statement;
    try expect_parse_error(
        "with (a) ;",
        statement,
        1,
        1,
        "A module is strict mode code, which cannot use a `with` statement.",
    );
    try expect_parse_error(
        "function f() {}",
        statement,
        1,
        1,
        "A function declaration cannot be the body of a statement. Put it in a block.",
    );
    try expect_parse_error(
        "async function f() {}",
        statement,
        1,
        1,
        "A function declaration cannot be the body of a statement. Put it in a block.",
    );
    try expect_parse_error(
        "class C {}",
        statement,
        1,
        1,
        "A class declaration cannot be the body of a statement. Put it in a block.",
    );
    try expect_parse_error(
        "let a;",
        statement,
        1,
        1,
        "A `let` or `const` declaration cannot be the body of a statement. Put it in a block.",
    );
    try expect_parse_error(
        "const a = 1;",
        statement,
        1,
        1,
        "A `let` or `const` declaration cannot be the body of a statement. Put it in a block.",
    );
    try expect_parse_error(
        "export {};",
        statement,
        1,
        1,
        "An export declaration can only stand at the top level of the module.",
    );
    try expect_parse_error(
        "import a from \"b\";",
        statement,
        1,
        1,
        "An import declaration can only stand at the top level of the module.",
    );
}

test "parse_statement puts an enum or namespace that is a statement's body in a block" {
    const statement = parse_statements.parse_statement;
    try expect_parse("const enum A { }", statement,
        \\BlockStatement
        \\  body:
        \\    VariableDeclaration kind=var
        \\      declarations:
        \\        VariableDeclarator
        \\          id: Identifier A
        \\          init: CallExpression
        \\            callee: FunctionExpression
        \\              params:
        \\                Identifier A
        \\              body: BlockStatement
        \\                body:
        \\                  ReturnStatement
        \\                    argument: Identifier A
        \\            arguments:
        \\              ObjectExpression
        \\
    );
    try expect_parse("interface I {}", statement,
        \\BlockStatement
        \\  body:
        \\    EmptyStatement
        \\
    );
}

test "parse_typescript_declaration_statement uses a block scope of its own inside a function" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "enum A {}");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try parse_scopes.enter_scope(gpa, parser, .function);
    const node = try parse_statements.parse_typescript_declaration_statement(gpa, parser);
    try expect(!parse_scopes.is_declared_in_current_scope(parser, "A"));
    try parse_scopes.exit_scope(gpa, parser);
    const block = syntax_tree.node_at(&fixture.tree, node).data.block_statement;
    const declaration = fixture.tree.extra.items[block.start];
    const kind = syntax_tree.node_at(&fixture.tree, declaration).data.variable_declaration.kind;
    try expectEqual(syntax_tree.VariableKind.let, kind);
}

test "parse_statement reads a reserved word as an expression, never a label" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "this: ;");
    defer deinit_fixture(gpa, &fixture);
    try expectError(error.InvalidSyntax, parse_statements.parse_statement(gpa, &fixture.parser));
    try expectEqual(@as(?tokenizer_module.Token, null), fixture.parser.peeked);
}

test "parse_expression_statement parses an expression and its semicolon" {
    try expect_parse("a, b", parse_statements.parse_expression_statement,
        \\ExpressionStatement
        \\  expression: SequenceExpression
        \\    expressions:
        \\      Identifier a
        \\      Identifier b
        \\
    );
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a\nb  ");
    defer deinit_fixture(gpa, &fixture);
    const first = try parse_statements.parse_expression_statement(gpa, &fixture.parser);
    try expect_tree(&fixture, first,
        \\ExpressionStatement
        \\  expression: Identifier a
        \\
    );
    try expectEqual(@as(u64, 2), fixture.parser.current.location.line);
    try expect_parse_error(
        "a b;",
        parse_statements.parse_expression_statement,
        1,
        3,
        "Expected `;` or a new line here.",
    );
}

test "parse_labeled_statement nests labels and marks those of a loop" {
    try expect_parse("a: b: while (c) break a;", parse_statements.parse_labeled_statement,
        \\LabeledStatement
        \\  body: LabeledStatement
        \\    body: WhileStatement
        \\      test: Identifier c
        \\      body: BreakStatement
        \\        label: Identifier a
        \\    label: Identifier b
        \\  label: Identifier a
        \\
    );
    try expect_parse("a: while (1) continue a;", parse_statements.parse_labeled_statement,
        \\LabeledStatement
        \\  body: WhileStatement
        \\    test: Literal 1
        \\    body: ContinueStatement
        \\      label: Identifier a
        \\  label: Identifier a
        \\
    );
    try expect_parse("a: { break a; }", parse_statements.parse_labeled_statement,
        \\LabeledStatement
        \\  body: BlockStatement
        \\    body:
        \\      BreakStatement
        \\        label: Identifier a
        \\  label: Identifier a
        \\
    );
    try expect_parse("a: (function () { a: ; });", parse_statements.parse_labeled_statement,
        \\LabeledStatement
        \\  body: ExpressionStatement
        \\    expression: FunctionExpression
        \\      body: BlockStatement
        \\        body:
        \\          LabeledStatement
        \\            body: EmptyStatement
        \\            label: Identifier a
        \\  label: Identifier a
        \\
    );
    try expect_parse("a: b;", parse_statements.parse_labeled_statement,
        \\LabeledStatement
        \\  body: ExpressionStatement
        \\    expression: Identifier b
        \\  label: Identifier a
        \\
    );
}

test "parse_labeled_statement takes its labels off when it ends" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a: b: ; a: ;");
    defer deinit_fixture(gpa, &fixture);
    _ = try parse_statements.parse_labeled_statement(gpa, &fixture.parser);
    try expectEqual(@as(usize, 0), fixture.parser.labels.items.len);
    try expectEqual(@as(usize, 0), fixture.parser.scratch.items.len);
    _ = try parse_statements.parse_labeled_statement(gpa, &fixture.parser);
    try expectEqual(tokenizer_module.Token.Kind.end_of_file, fixture.parser.current.kind);
}

test "parse_labeled_statement refuses a label used twice, a function and a bad name" {
    const labeled = parse_statements.parse_labeled_statement;
    try expect_parse_error(
        "a: a: ;",
        labeled,
        1,
        4,
        "This label is already used by a statement around this one.",
    );
    try expect_parse_error(
        "a: { a: ; }",
        labeled,
        1,
        6,
        "This label is already used by a statement around this one.",
    );
    try expect_parse_error(
        "a: function f() {}",
        labeled,
        1,
        4,
        "A label cannot label a function declaration in strict mode code.",
    );
    try expect_parse_error(
        "a: { continue a; }",
        labeled,
        1,
        15,
        "`continue` can only name the label of a loop.",
    );
}

test "parse_labeled_statement checks a label's name" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "arguments: ;");
    defer deinit_fixture(gpa, &fixture);
    fixture.parser.context.forbids_arguments = true;
    _ = try parse_statements.parse_labeled_statement(gpa, &fixture.parser);
    try expect_parse("eval: arguments: ;", parse_statements.parse_labeled_statement,
        \\LabeledStatement
        \\  body: LabeledStatement
        \\    body: EmptyStatement
        \\    label: Identifier arguments
        \\  label: Identifier eval
        \\
    );
}

test "parse_return_statement parses its argument up to a line break" {
    const gpa = std.testing.allocator;
    const cases = [_]struct {
        source: []const u8,
        expected: []const u8,
    }{
        .{
            .source = "return;",
            .expected = "ReturnStatement\n",
        },
        .{
            .source = "return",
            .expected = "ReturnStatement\n",
        },
        .{
            .source = "return }",
            .expected = "ReturnStatement\n",
        },
        .{
            .source = "return\na",
            .expected = "ReturnStatement\n",
        },
        .{
            .source = "return a, b",
            .expected = 
            \\ReturnStatement
            \\  argument: SequenceExpression
            \\    expressions:
            \\      Identifier a
            \\      Identifier b
            \\
            ,
        },
    };
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, case.source);
        defer deinit_fixture(gpa, &fixture);
        fixture.parser.context.in_function = true;
        const node = try parse_statements.parse_return_statement(gpa, &fixture.parser);
        try expect_tree(&fixture, node, case.expected);
    }
}

test "parse_return_statement refuses `return` outside a function" {
    try expect_parse_error(
        "return 1;",
        parse_statements.parse_return_statement,
        1,
        1,
        "A `return` statement can only appear in a function.",
    );
}

test "parse_throw_statement needs its expression on the same line" {
    try expect_parse("throw a", parse_statements.parse_throw_statement,
        \\ThrowStatement
        \\  argument: Identifier a
        \\
    );
    try expect_parse_error(
        "throw\na;",
        parse_statements.parse_throw_statement,
        2,
        1,
        "The expression a `throw` statement throws must start on the same line.",
    );
}

test "parse_block_statement parses a block in a scope of its own" {
    try expect_parse("{ let a; }", parse_statements.parse_block_statement,
        \\BlockStatement
        \\  body:
        \\    VariableDeclaration kind=let
        \\      declarations:
        \\        VariableDeclarator
        \\          id: Identifier a
        \\
    );
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "{ let a; } let a;");
    defer deinit_fixture(gpa, &fixture);
    _ = try parse_statements.parse_block_statement(gpa, &fixture.parser);
    try expectEqual(@as(usize, 0), fixture.parser.scope_state.scopes.items.len);
    _ = try parse_statements.parse_statement_list_item(gpa, &fixture.parser);
    try expect_parse_error(
        "{ let a; var a; }",
        parse_statements.parse_block_statement,
        1,
        14,
        "This name is already declared with `let`, `const`, `class`, `function` or `import`.",
    );
}

test "parse_block_body parses the items between braces without a scope" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "{ a; b }");
    defer deinit_fixture(gpa, &fixture);
    const items = try parse_statements.parse_block_body(gpa, &fixture.parser);
    try expectEqual(@as(u32, 2), items.count);
    try expectEqual(@as(usize, 0), fixture.parser.scope_state.scopes.items.len);
    try expectEqual(tokenizer_module.Token.Kind.end_of_file, fixture.parser.current.kind);

    var unclosed: Fixture = undefined;
    try init_fixture(gpa, &unclosed, "{ a;");
    defer deinit_fixture(gpa, &unclosed);
    try expectError(error.InvalidSyntax, parse_statements.parse_block_body(gpa, &unclosed.parser));
    try expect_diagnostic(&unclosed, 1, 5, "Expected `}` here.");

    var no_brace: Fixture = undefined;
    try init_fixture(gpa, &no_brace, "a; }");
    defer deinit_fixture(gpa, &no_brace);
    try expectError(error.InvalidSyntax, parse_statements.parse_block_body(gpa, &no_brace.parser));
    try expect_diagnostic(&no_brace, 1, 1, "Expected `{` here.");
}

//
// Calls parse_variable_declaration with `in` allowed and no for binding.
//
fn parse_declaration(gpa: Allocator, parser: *Parser) !NodeIndex {
    return parse_statements.parse_variable_declaration(gpa, parser, true, false);
}

//
// Calls parse_variable_declaration as the head of a for statement.
//
fn parse_for_declaration(gpa: Allocator, parser: *Parser) !NodeIndex {
    return parse_statements.parse_variable_declaration(gpa, parser, false, true);
}

test "parse_variable_declaration parses each declarator" {
    try expect_parse("var a = 1 in b", parse_declaration,
        \\VariableDeclaration kind=var
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier a
        \\      init: BinaryExpression operator=in
        \\        left: Literal 1
        \\        right: Identifier b
        \\
    );
    try expect_parse("let a, [b] = c", parse_declaration,
        \\VariableDeclaration kind=let
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier a
        \\    VariableDeclarator
        \\      id: ArrayPattern
        \\        elements:
        \\          Identifier b
        \\      init: Identifier c
        \\
    );
}

test "parse_variable_declaration erases the type annotation of each declarator" {
    try expect_parse("let a: number = 1, [b]: T = c, d: Date", parse_declaration,
        \\VariableDeclaration kind=let
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier a
        \\      init: Literal 1
        \\    VariableDeclarator
        \\      id: ArrayPattern
        \\        elements:
        \\          Identifier b
        \\      init: Identifier c
        \\    VariableDeclarator
        \\      id: Identifier d
        \\
    );
    try expect_parse("const { a }: any = b", parse_declaration,
        \\VariableDeclaration kind=const
        \\  declarations:
        \\    VariableDeclarator
        \\      id: ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier a
        \\            value: Identifier a
        \\      init: Identifier b
        \\
    );
}

test "parse_variable_declaration refuses a bad type annotation" {
    try expect_parse_error("let a: = 1", parse_declaration, 1, 8, "Expected a type here.");
    try expect_parse_error("let a, b: = 2", parse_declaration, 1, 11, "Expected a type here.");
    try expect_parse_error(
        "const a: string;",
        parse_declaration,
        1,
        7,
        "A `const` declaration needs an initializer, `= value`.",
    );
}

test "parse_variable_declaration stops before `in` in the head of a for statement" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "var a = 1 in b");
    defer deinit_fixture(gpa, &fixture);
    const node = try parse_for_declaration(gpa, &fixture.parser);
    try expect_tree(&fixture, node,
        \\VariableDeclaration kind=var
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier a
        \\      init: Literal 1
        \\
    );
    try expect(parser_module.is_keyword(&fixture.parser, .in));
}

test "parse_variable_declaration lets a for-in or for-of binding leave out its initializer" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "const a of b",
        "const a in b",
        "let [a] of b",
        "var {a} in b",
    };
    for (sources) |source| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, source);
        defer deinit_fixture(gpa, &fixture);
        const node = try parse_for_declaration(gpa, &fixture.parser);
        const data = parser_module.node_pointer(&fixture.parser, node).data;
        try expectEqual(@as(u32, 1), data.variable_declaration.declarations.count);
    }
}

test "parse_variable_declaration refuses a missing initializer and a bad name" {
    try expect_parse_error(
        "const a;",
        parse_declaration,
        1,
        7,
        "A `const` declaration needs an initializer, `= value`.",
    );
    try expect_parse_error(
        "let [a];",
        parse_declaration,
        1,
        5,
        "A declaration with a pattern needs an initializer, `= value`.",
    );
    try expect_parse_error(
        "var {a}, b",
        parse_declaration,
        1,
        5,
        "A declaration with a pattern needs an initializer, `= value`.",
    );
    try expect_parse_error(
        "const a, b of c",
        parse_for_declaration,
        1,
        7,
        "A `const` declaration needs an initializer, `= value`.",
    );
    try expect_parse_error(
        "let a, a;",
        parse_declaration,
        1,
        8,
        "This name is already declared in this scope.",
    );
}

test "__parse_variable_declaration_check_missing_initializer allows var and let with no value" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a ; ");
    defer deinit_fixture(gpa, &fixture);
    const name = try parser_module.parse_binding_identifier(gpa, &fixture.parser);
    const check = parse_statements.__parse_variable_declaration_check_missing_initializer;
    try check(&fixture.parser, .@"var", name, false);
    try check(&fixture.parser, .let, name, true);
    try expectError(error.InvalidSyntax, check(&fixture.parser, .@"const", name, true));
    try expect_diagnostic(&fixture, 1, 1, "A `const` declaration needs an initializer, `= value`.");
}

//
// A declaration whose binding ends its line points the missing-initializer error at the binding,
// not at the token on the next line, the line node reports.
//
test "parse_variable_declaration points a missing initializer at the binding's line" {
    try expect_parse_error(
        "const a\n;",
        parse_declaration,
        1,
        7,
        "A `const` declaration needs an initializer, `= value`.",
    );
    try expect_parse_error(
        "let { a }\nf();",
        parse_declaration,
        1,
        5,
        "A declaration with a pattern needs an initializer, `= value`.",
    );
}

//
// Parses every statement list item of `source` and prints each, so checkAllAllocationFailures can
// fail each allocation the statements make in turn.
//
fn parse_items(gpa: Allocator, source: []const u8) !void {
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    while (fixture.parser.current.kind != .end_of_file) {
        const node = try parse_statements.parse_statement_list_item(gpa, &fixture.parser);
        const text = try print_tree(gpa, &fixture, node);
        gpa.free(text);
        syntax_tree.clear_tree(&fixture.tree);
    }
}

test "parse_statement_list_item frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parse_items, .{
        \\a: b: { let c: number = 1, [d] = e; var f: string; ; debugger; }
        \\async function g() { return h; }
        \\interface I { a: string }
        \\type T = I[];
        \\function k(): void;
        \\abstract class C { abstract m(): void; private n = 1; }
        \\throw i;
        \\using j: J = k, l = m;
        \\await using n = o;
        \\await using;
    });
}

//
// Parses `source` with parse_statement_list_item and checks that the kind of its node is
// `expected`.
//
fn expect_statement_kind(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    const node = try parse_statements.parse_statement_list_item(gpa, &fixture.parser);
    try expectEqualStrings(expected, @tagName(syntax_tree.node_at(&fixture.tree, node).data));
}

test "parse_statement_list_item reads enums and namespaces" {
    try expect_statement_kind("enum E { A }", "variable_declaration");
    try expect_statement_kind("const enum E { A }", "variable_declaration");
    try expect_statement_kind("namespace N { f(); }", "variable_declaration");
    try expect_statement_kind("module M { f(); }", "variable_declaration");
    try expect_statement_kind("namespace N { type T = 1; }", "empty_statement");
    try expect_statement_kind("namespace\nN", "expression_statement");
}

test "parse_statement_list_item parses `using` and `await using` declarations" {
    try expect_parse("using a = b, c = d;", parse_statements.parse_statement_list_item,
        \\VariableDeclaration kind=using
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier a
        \\      init: Identifier b
        \\    VariableDeclarator
        \\      id: Identifier c
        \\      init: Identifier d
        \\
    );
    try expect_parse("using g: Disposable = h", parse_statements.parse_statement_list_item,
        \\VariableDeclaration kind=using
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier g
        \\      init: Identifier h
        \\
    );
    try expect_parse("await using e = f", parse_statements.parse_statement_list_item,
        \\VariableDeclaration kind=await using
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier e
        \\      init: Identifier f
        \\
    );
    try expect_parse("using[0] = 1;", parse_statements.parse_statement_list_item,
        \\ExpressionStatement
        \\  expression: AssignmentExpression operator==
        \\    left: MemberExpression computed
        \\      object: Identifier using
        \\      property: Literal 0
        \\    right: Literal 1
        \\
    );
}

test "is_using_declaration_start needs `using` and a name on one line" {
    const cases = [_]struct {
        source: []const u8,
        is_start: bool,
    }{
        .{ .source = "using a", .is_start = true },
        .{ .source = "using of", .is_start = true },
        .{ .source = "using \\u0061", .is_start = true },
        .{ .source = "using\na", .is_start = false },
        .{ .source = "using in", .is_start = false },
        .{ .source = "using [a]", .is_start = false },
        .{ .source = "using;", .is_start = false },
        .{ .source = "\\u0075sing a", .is_start = false },
        .{ .source = "other a", .is_start = false },
    };
    const gpa = std.testing.allocator;
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, case.source);
        defer deinit_fixture(gpa, &fixture);
        try expectEqual(
            case.is_start,
            try parse_statements.is_using_declaration_start(gpa, &fixture.parser),
        );
    }
}

test "__is_using_binding_start takes a name that is no reserved word" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "a   ", "\na  ", "if  ", "\\u0069f", "(   " };
    const expected = [_]bool{ true, false, false, true, false };
    for (sources, expected) |source, is_start| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, source);
        defer deinit_fixture(gpa, &fixture);
        try expectEqual(is_start, parse_statements.__is_using_binding_start(&fixture.parser.current));
    }
}

test "is_await_using_start needs `await`, where it is a keyword, and `using` on one line" {
    const cases = [_]struct {
        source: []const u8,
        is_start: bool,
    }{
        .{ .source = "await using", .is_start = true },
        .{ .source = "await\nusing", .is_start = false },
        .{ .source = "await \\u0075sing", .is_start = false },
        .{ .source = "await x", .is_start = false },
        .{ .source = "await (", .is_start = false },
        .{ .source = "using x", .is_start = false },
    };
    const gpa = std.testing.allocator;
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, case.source);
        defer deinit_fixture(gpa, &fixture);
        try expectEqual(
            case.is_start,
            try parse_statements.is_await_using_start(gpa, &fixture.parser),
        );
        fixture.parser.context.is_async = false;
        try expectEqual(false, try parse_statements.is_await_using_start(gpa, &fixture.parser));
    }
}

test "parse_await_using_statement awaits the variable `using` when no name follows" {
    try expect_parse("await using;", parse_statements.parse_await_using_statement,
        \\ExpressionStatement
        \\  expression: AwaitExpression
        \\    argument: Identifier using
        \\
    );
    try expect_parse("await using.a + 1, b", parse_statements.parse_await_using_statement,
        \\ExpressionStatement
        \\  expression: SequenceExpression
        \\    expressions:
        \\      BinaryExpression operator=+
        \\        left: AwaitExpression
        \\          argument: MemberExpression
        \\            object: Identifier using
        \\            property: Identifier a
        \\        right: Literal 1
        \\      Identifier b
        \\
    );
    try expect_parse("await using\nx", parse_items_twice,
        \\ExpressionStatement
        \\  expression: Identifier x
        \\
    );
}

test "parse_await_using_statement refuses `await` in an async function's parameters" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "await using a = b");
    defer deinit_fixture(gpa, &fixture);
    fixture.parser.context.in_parameters = true;
    try expectError(
        error.InvalidSyntax,
        parse_statements.parse_await_using_statement(gpa, &fixture.parser),
    );
    try expect_diagnostic(
        &fixture,
        1,
        1,
        "An async function's parameters cannot hold an `await` expression.",
    );
}

test "parse_using_declaration needs a name and an initializer for each declarator" {
    try expect_parse_error(
        "using a",
        parse_statements.parse_statement_list_item,
        1,
        7,
        "A `using` declaration needs an initializer, `= value`.",
    );
    try expect_parse_error(
        "using a = b, [c] = d",
        parse_statements.parse_statement_list_item,
        1,
        14,
        "A `using` declaration binds a name, not a pattern.",
    );
    try expect_parse_error(
        "using a = 1, a = 2",
        parse_statements.parse_statement_list_item,
        1,
        14,
        "This name is already declared in this scope.",
    );
}

//
// Parses two statement list items of `source` and returns the second, so a test can check where
// the first one ended.
//
fn parse_items_twice(gpa: Allocator, parser: *Parser) !NodeIndex {
    _ = try parse_statements.parse_statement_list_item(gpa, parser);
    return parse_statements.parse_statement_list_item(gpa, parser);
}
