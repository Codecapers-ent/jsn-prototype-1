//
// Tests ts-parser.zig. Each test sets up a parser over a short module and calls one function of
// ts-parser.zig at the token it starts on, then checks the token the parser reached, the node or
// list it added, or the syntax error and where it points. parse_module_item is checked on whole
// modules, with the trees it returns printed as `jsn --parse` prints them and compared with the
// trees acorn builds for the same source.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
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
const SyntaxError = diagnostic_module.SyntaxError;
const Token = tokenizer_module.Token;
const NodeIndex = syntax_tree.NodeIndex;
const Parser = parser_module.Parser;

//
// A parser over a source held in memory, with the tree it builds, so a test can call one function
// at the current token and look at what it did.
//
const Fixture = struct {
    reader: std.Io.Reader,
    tokenizer: tokenizer_module.Tokenizer,
    tree: syntax_tree.Tree,
    diagnostic: Diagnostic,
    parser: Parser,
    requests: std.ArrayList(u8),
};

//
// Notes a module specifier in the fixture's requests as `specifier@line:column` and a line feed,
// so a test can check which specifiers parse_module_item passed on.
//
fn note_module_request(
    context: *anyopaque,
    gpa: Allocator,
    specifier: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
    location: SourceLocation,
) Allocator.Error!void {
    const requests: *std.ArrayList(u8) = @ptrCast(@alignCast(context));
    try requests.print(gpa, "{s}@{d}:{d}", .{
        specifier,
        location.line,
        location.column,
    });
    for (attributes) |attribute| {
        try requests.print(gpa, " {s}={s}", .{ attribute.key, attribute.value });
    }
    try requests.append(gpa, '\n');
}

//
// Sets up the tokenizer, tree and diagnostic of `fixture` over `source`, which is at least 4 bytes
// long, as the tokenizer's reader needs, but not the parser, so a test can call init_parser.
//
fn init_fixture_parts(gpa: Allocator, fixture: *Fixture, source: []const u8) void {
    _ = gpa;
    fixture.reader = std.Io.Reader.fixed(source);
    tokenizer_module.init_tokenizer(&fixture.tokenizer, &fixture.reader);
    syntax_tree.init_tree(&fixture.tree);
    fixture.diagnostic = .{
        .location = .{
            .line = 1,
            .column = 1,
        },
        .message = "no error",
    };
    fixture.requests = .empty;
}

//
// Frees the memory of the parts init_fixture_parts set up.
//
fn deinit_fixture_parts(gpa: Allocator, fixture: *Fixture) void {
    syntax_tree.deinit_tree(gpa, &fixture.tree);
    tokenizer_module.deinit_tokenizer(gpa, &fixture.tokenizer);
    fixture.requests.deinit(gpa);
}

//
// Returns the module request listener that notes specifiers in the requests of `fixture`.
//
fn fixture_listener(fixture: *Fixture) parser_module.ModuleRequestListener {
    return .{
        .context = &fixture.requests,
        .on_module_request = note_module_request,
    };
}

//
// Sets up `fixture` to parse `source`, which is at least 4 bytes long, with the parser at its
// first token.
//
fn init_fixture(gpa: Allocator, fixture: *Fixture, source: []const u8) !void {
    init_fixture_parts(gpa, fixture, source);
    errdefer deinit_fixture_parts(gpa, fixture);
    try parser_module.init_parser(
        gpa,
        &fixture.parser,
        &fixture.tokenizer,
        &fixture.tree,
        &fixture.diagnostic,
        fixture_listener(fixture),
    );
}

//
// Frees the memory of `fixture`.
//
fn deinit_fixture(gpa: Allocator, fixture: *Fixture) void {
    parser_module.deinit_parser(gpa, &fixture.parser);
    deinit_fixture_parts(gpa, fixture);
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
// Returns the text of the Identifier node at `index`.
//
fn identifier_text(fixture: *Fixture, index: NodeIndex) []const u8 {
    const node = syntax_tree.node_at(&fixture.tree, index);
    return syntax_tree.string_bytes(&fixture.tree, node.data.identifier);
}

//
// Parses every item of `source` with parse_module_item, appending each item's tree, printed with
// no indentation, to `output`, and clearing the tree between items as a caller does.
//
fn parse_items(gpa: Allocator, source: []const u8, output: *std.Io.Writer.Allocating) !void {
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    var tasks: std.ArrayList(printer.PrintTask) = .empty;
    defer tasks.deinit(gpa);
    while (try parser_module.parse_module_item(gpa, &fixture.parser)) |item| {
        printer.print_node(gpa, &output.writer, &fixture.tree, &tasks, item, 0) catch |err| {
            switch (err) {
                error.WriteFailed => return error.OutOfMemory,
                error.OutOfMemory => return error.OutOfMemory,
            }
        };
        syntax_tree.clear_tree(&fixture.tree);
    }
}

//
// Parses every item of `source` and checks that their trees print as `expected`.
//
fn expect_items(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    try parse_items(gpa, source, &output);
    try expectEqualStrings(expected, output.written());
}

//
// Parses every item of `source` and checks that their trees, printed, hold each of `parts` in
// order, for trees too long to spell out whole, such as a decorated class's.
//
fn expect_items_containing(source: []const u8, parts: []const []const u8) !void {
    const gpa = std.testing.allocator;
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    try parse_items(gpa, source, &output);
    var position: usize = 0;
    for (parts) |part| {
        const found = std.mem.indexOfPos(u8, output.written(), position, part) orelse {
            std.debug.print("missing:\n{s}\nin:\n{s}\n", .{ part, output.written() });
            return error.TestUnexpectedResult;
        };
        position = found + part.len;
    }
}

//
// Parses every item of `source` and checks that it fails with `message` at `line` and `column`.
//
fn expect_items_error(source: []const u8, line: u64, column: u64, message: []const u8) !void {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    const result = while (true) {
        const item = parser_module.parse_module_item(gpa, &fixture.parser) catch |err| {
            break err;
        };
        if (item == null) {
            break error.TestUnexpectedResult;
        }
        syntax_tree.clear_tree(&fixture.tree);
    };
    try expectEqual(error.InvalidSyntax, result);
    try expect_diagnostic(&fixture, line, column, message);
}

//
// Runs init_parser over `source` and checks the parser it sets up, so checkAllAllocationFailures
// can run it with a failing allocator.
//
fn check_init_parser(gpa: Allocator, source: []const u8) !void {
    var fixture: Fixture = undefined;
    init_fixture_parts(gpa, &fixture, source);
    defer deinit_fixture_parts(gpa, &fixture);
    try parser_module.init_parser(
        gpa,
        &fixture.parser,
        &fixture.tokenizer,
        &fixture.tree,
        &fixture.diagnostic,
        fixture_listener(&fixture),
    );
    defer parser_module.deinit_parser(gpa, &fixture.parser);
    try expectEqual(Token.Kind.identifier, fixture.parser.current.kind);
    try expectEqualStrings("first", fixture.parser.current.text);
    try expect(fixture.parser.peeked == null);
    try expectEqual(parser_module.module_context, fixture.parser.context);
    try expect(fixture.parser.cover_initializer_location == null);
    try expect(fixture.parser.yield_or_await_location == null);
}

test "init_parser reads the first token and starts in the module context" {
    try check_init_parser(std.testing.allocator, "  first second");
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        check_init_parser,
        .{"  first second"},
    );
}

test "init_parser reports an error in the first token" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    init_fixture_parts(gpa, &fixture, "\"abc");
    defer deinit_fixture_parts(gpa, &fixture);
    try expectError(error.InvalidSyntax, parser_module.init_parser(
        gpa,
        &fixture.parser,
        &fixture.tokenizer,
        &fixture.tree,
        &fixture.diagnostic,
        fixture_listener(&fixture),
    ));
    try expectEqual(@as(u64, 1), fixture.diagnostic.location.line);
}

test "deinit_parser frees the stacks and the scope names" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "let a; label: ;");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    _ = try parser_module.parse_module_item(gpa, parser);
    try parser.scratch.append(gpa, 0);
    try parser.labels.append(gpa, .{
        .name = .{
            .start = 0,
            .length = 0,
        },
        .is_loop = false,
    });
    try expect(parser.scope_state.module_names.count() == 1);
}

test "parse_module_item parses imports, exports and statements one at a time" {
    try expect_items(
        "import a from \"m\";\nimport(\"n\");\nimport.meta;\nexport { a };\nlet b = 1;",
        \\ImportDeclaration
        \\  specifiers:
        \\    ImportDefaultSpecifier
        \\      local: Identifier a
        \\  source: Literal "m"
        \\ExpressionStatement
        \\  expression: ImportExpression
        \\    source: Literal "n"
        \\ExpressionStatement
        \\  expression: MetaProperty
        \\    meta: Identifier import
        \\    property: Identifier meta
        \\ExportNamedDeclaration
        \\  specifiers:
        \\    ExportSpecifier
        \\      local: Identifier a
        \\      exported: Identifier a
        \\VariableDeclaration kind=let
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier b
        \\      init: Literal 1
        \\
    );
    try expect_items("    ", "");
}

test "parse_module_item reads an import alias as a `var`" {
    try expect_items(
        "import a = A.B;",
        \\VariableDeclaration kind=var
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier a
        \\      init: MemberExpression
        \\        object: Identifier A
        \\        property: Identifier B
        \\
    );
}

test "parse_module_item passes module specifiers to the listener" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "import \"a\";\nexport * from \"b\" with { type: \"c\" };");
    defer deinit_fixture(gpa, &fixture);
    while (try parser_module.parse_module_item(gpa, &fixture.parser)) |_| {
        syntax_tree.clear_tree(&fixture.tree);
    }
    try expectEqualStrings("a@1:8\nb@2:15 type=c\n", fixture.requests.items);
}

test "parse_module_item resets the context before each item" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a;\nb;");
    defer deinit_fixture(gpa, &fixture);
    fixture.parser.context.in_function = true;
    _ = try parser_module.parse_module_item(gpa, &fixture.parser);
    try expectEqual(parser_module.module_context, fixture.parser.context);
}

test "parse_module_item checks the exports once the module ends" {
    try expect_items_error("export { a };", 1, 10, "The module exports a name it never declares.");
    try expect_items_error("let a;\nlet a;", 2, 5, "This name is already declared in this scope.");
    try expect_items_error("a b;", 1, 3, "Expected `;` or a new line here.");
}

test "parse_module_item checks the private names of each item" {
    try expect_items_error(
        "class A { #a; }\nthis.#a;",
        2,
        6,
        "This private name is not declared by a class around it.",
    );
    try expect_items(
        "class A { m() { return this.#b; } #b; }",
        \\ClassDeclaration
        \\  id: Identifier A
        \\  body: ClassBody
        \\    body:
        \\      MethodDefinition kind=method
        \\        key: Identifier m
        \\        value: FunctionExpression
        \\          body: BlockStatement
        \\            body:
        \\              ReturnStatement
        \\                argument: MemberExpression
        \\                  object: ThisExpression
        \\                  property: PrivateIdentifier b
        \\      PropertyDefinition
        \\        key: PrivateIdentifier b
        \\
    );
}

test "__parse_module_item_tree hands each kind of item to its rule" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "import \"a\"; import.meta; export {}; a;");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const import = try parser_module.__parse_module_item_tree(gpa, parser);
    try expect(syntax_tree.node_at(&fixture.tree, import).data == .import_declaration);
    const meta = try parser_module.__parse_module_item_tree(gpa, parser);
    try expect(syntax_tree.node_at(&fixture.tree, meta).data == .expression_statement);
    const exported = try parser_module.__parse_module_item_tree(gpa, parser);
    try expect(syntax_tree.node_at(&fixture.tree, exported).data == .export_named_declaration);
    const statement = try parser_module.__parse_module_item_tree(gpa, parser);
    try expect(syntax_tree.node_at(&fixture.tree, statement).data == .expression_statement);
    try expectEqual(Token.Kind.end_of_file, parser.current.kind);
}

//
// Parses `source` with parse_module_item to its end, for checkAllAllocationFailures.
//
fn parse_all(gpa: Allocator, source: []const u8) !void {
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    try parse_items(gpa, source, &output);
}

test "parse_module_item frees what it allocated when it runs out of memory" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parse_all, .{
        "import a, { b as c } from \"m\" with { type: \"json\" };\n" ++
            "export { a, c as \"d\" };\nexport default function f() {}\n" ++
            "outer: for (let i of a) { switch (i) { case 1: break outer; default: } }\n" ++
            "try { throw a; } catch ({ e }) { var g; }\nclass K { #p; m() { this.#p; } }",
    });
}

test "advance moves to the peeked token, then to new ones" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    _ = try parser_module.peek(gpa, parser);
    try parser_module.advance(gpa, parser);
    try expectEqualStrings("b", parser.current.text);
    try expect(parser.peeked == null);
    try parser_module.advance(gpa, parser);
    try expectEqualStrings("c", parser.current.text);
    try parser_module.advance(gpa, parser);
    try expectEqual(Token.Kind.end_of_file, parser.current.kind);
}

test "advance reports an error in the next token" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a \"b");
    defer deinit_fixture(gpa, &fixture);
    try expectError(error.InvalidSyntax, parser_module.advance(gpa, &fixture.parser));
}

test "peek reads the token after the current one once" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const first = try parser_module.peek(gpa, parser);
    try expectEqualStrings("b", first.text);
    const second = try parser_module.peek(gpa, parser);
    try expectEqualStrings("b", second.text);
    try expectEqualStrings("a", parser.current.text);
}

test "advance takes the tokens peek_at read one at a time" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c d e");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    _ = try parser_module.peek_at(gpa, parser, 3);
    try expectEqual(@as(usize, 2), parser.lookahead.items.len);
    try parser_module.advance(gpa, parser);
    try expectEqualStrings("b", parser.current.text);
    try expectEqualStrings("c", parser.peeked.?.text);
    try parser_module.advance(gpa, parser);
    try parser_module.advance(gpa, parser);
    try expectEqualStrings("d", parser.current.text);
    try expect(parser.peeked == null);
    try expectEqual(@as(usize, 0), parser.lookahead.items.len);
    try parser_module.advance(gpa, parser);
    try expectEqualStrings("e", parser.current.text);
}

test "__read_token frees the copied texts on the third read after peek_at" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c d e f g");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    _ = try parser_module.peek_at(gpa, parser, 2);
    try expectEqual(@as(usize, 3), parser.lookahead_texts.items.len);
    try parser_module.advance(gpa, parser);
    try parser_module.advance(gpa, parser);
    try parser_module.advance(gpa, parser);
    try expectEqualStrings("d", parser.current.text);
    try expectEqual(@as(usize, 3), parser.lookahead_texts.items.len);
    try expectEqual(@as(u32, 1), parser.reads_since_lookahead);
    const token = try parser_module.__read_token(gpa, parser);
    try expectEqualStrings("e", token.text);
    try expectEqual(@as(u32, 2), parser.reads_since_lookahead);
    _ = try parser_module.__read_token(gpa, parser);
    try expectEqual(@as(usize, 0), parser.lookahead_texts.items.len);
    try expectEqual(@as(u32, 0), parser.reads_since_lookahead);
    _ = try parser_module.__read_token(gpa, parser);
    try expectEqual(@as(u32, 0), parser.reads_since_lookahead);
}

test "__free_lookahead_texts frees every copy and starts the count again" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "`x` y z");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    _ = try parser_module.peek_at(gpa, parser, 2);
    try expectEqual(@as(usize, 4), parser.lookahead_texts.items.len);
    parser.reads_since_lookahead = 2;
    parser_module.__free_lookahead_texts(gpa, parser);
    try expectEqual(@as(usize, 0), parser.lookahead_texts.items.len);
    try expectEqual(@as(u32, 0), parser.reads_since_lookahead);
}

test "peek_at reads ahead once and keeps the texts the tokenizer reuses" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "first second third fourth fifth");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const second = try parser_module.peek_at(gpa, parser, 1);
    try expectEqualStrings("second", second.text);
    try expectEqual(@as(usize, 0), parser.lookahead.items.len);
    const fifth = try parser_module.peek_at(gpa, parser, 4);
    try expectEqualStrings("fifth", fifth.text);
    try expectEqualStrings("first", parser.current.text);
    try expectEqualStrings("second", parser.peeked.?.text);
    try expectEqualStrings("third", parser.lookahead.items[0].text);
    const third = try parser_module.peek_at(gpa, parser, 2);
    try expectEqualStrings("third", third.text);
    try expectEqual(@as(usize, 3), parser.lookahead.items.len);
}

test "peek_at reports an error in a token it reads" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b \"c");
    defer deinit_fixture(gpa, &fixture);
    try expectError(error.InvalidSyntax, parser_module.peek_at(gpa, &fixture.parser, 2));
}

//
// Reads ahead with peek_at over `source`, then moves through every token, for
// checkAllAllocationFailures.
//
fn read_ahead(gpa: Allocator, source: []const u8) !void {
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    _ = try parser_module.peek_at(gpa, parser, 4);
    while (parser.current.kind != .end_of_file) {
        try parser_module.advance(gpa, parser);
    }
}

test "peek_at frees what it allocated when it runs out of memory" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, read_ahead, .{
        "one `two` three four five six seven",
    });
}

test "__own_token_text copies the text and raw text and leaves empty ones" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "`ab` ;");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const before = parser.current.raw;
    try parser_module.__own_token_text(gpa, parser, &parser.current);
    try expectEqualStrings("ab", parser.current.raw);
    try expect(parser.current.raw.ptr != before.ptr);
    try expectEqual(@as(usize, 2), parser.lookahead_texts.items.len);
    var semicolon = try parser_module.__read_token(gpa, parser);
    try parser_module.__own_token_text(gpa, parser, &semicolon);
    try expectEqual(@as(usize, 2), parser.lookahead_texts.items.len);
}

test "rescan_regular_expression reads a `/` or `/=` again as a regular expression" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "/a/g /=b/;");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try parser_module.rescan_regular_expression(gpa, parser);
    try expectEqual(Token.Kind.regular_expression, parser.current.kind);
    try expectEqualStrings("/a/g", parser.current.text);
    try parser_module.advance(gpa, parser);
    try expectEqual(Token.Kind.slash_equal, parser.current.kind);
    try parser_module.rescan_regular_expression(gpa, parser);
    try expectEqual(Token.Kind.regular_expression, parser.current.kind);
    try parser_module.advance(gpa, parser);
    try expectEqual(Token.Kind.semicolon, parser.current.kind);
}

test "rescan_template_continuation reads a `}` again as the rest of a template" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "`a${b}c${d}e`");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try expectEqual(Token.Kind.template_head, parser.current.kind);
    try parser_module.advance(gpa, parser);
    try parser_module.advance(gpa, parser);
    try parser_module.rescan_template_continuation(gpa, parser);
    try expectEqual(Token.Kind.template_middle, parser.current.kind);
    try parser_module.advance(gpa, parser);
    try parser_module.advance(gpa, parser);
    try parser_module.rescan_template_continuation(gpa, parser);
    try expectEqual(Token.Kind.template_tail, parser.current.kind);
}

test "fail fills in the diagnostic and returns InvalidSyntax" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c");
    defer deinit_fixture(gpa, &fixture);
    const location: SourceLocation = .{
        .line = 3,
        .column = 7,
    };
    const result = parser_module.fail(&fixture.parser, location, "Something is wrong.");
    try expectEqual(error.InvalidSyntax, result);
    try expect_diagnostic(&fixture, 3, 7, "Something is wrong.");
}

test "expect moves past a token of the kind and reports any other" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "( a )");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const location = try parser_module.expect(gpa, parser, .left_parenthesis, "Expected `(`.");
    try expectEqual(@as(u64, 1), location.column);
    try expectEqualStrings("a", parser.current.text);
    const result = parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)`.");
    try expectError(error.InvalidSyntax, result);
    try expect_diagnostic(&fixture, 1, 3, "Expected `)`.");
}

test "eat moves past a token of the kind only" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "; a;");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try expect(try parser_module.eat(gpa, parser, .semicolon));
    try expect(!try parser_module.eat(gpa, parser, .semicolon));
    try expectEqualStrings("a", parser.current.text);
}

test "is_keyword matches an unescaped keyword only" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "of \\u006ff \"of\"");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try expect(parser_module.is_keyword(parser, .of));
    try expect(!parser_module.is_keyword(parser, .as));
    try parser_module.advance(gpa, parser);
    try expectEqual(tokenizer_module.Keyword.of, parser.current.keyword);
    try expect(!parser_module.is_keyword(parser, .of));
    try parser_module.advance(gpa, parser);
    try expect(!parser_module.is_keyword(parser, .of));
}

test "eat_keyword moves past the keyword only" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "as of;");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try expect(!try parser_module.eat_keyword(gpa, parser, .of));
    try expect(try parser_module.eat_keyword(gpa, parser, .as));
    try expectEqualStrings("of", parser.current.text);
}

test "expect_keyword moves past the keyword and reports anything else" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "from x;");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const location = try parser_module.expect_keyword(gpa, parser, .from, "Expected `from`.");
    try expectEqual(@as(u64, 1), location.column);
    const result = parser_module.expect_keyword(gpa, parser, .from, "Expected `from`.");
    try expectError(error.InvalidSyntax, result);
    try expect_diagnostic(&fixture, 1, 6, "Expected `from`.");
}

test "consume_semicolon accepts `;`, `}`, the end and a new line, and nothing else" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "; }\nb c");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    try parser_module.consume_semicolon(gpa, parser);
    try expectEqual(Token.Kind.right_brace, parser.current.kind);
    try parser_module.consume_semicolon(gpa, parser);
    try expectEqual(Token.Kind.right_brace, parser.current.kind);
    try parser_module.advance(gpa, parser);
    try parser_module.consume_semicolon(gpa, parser);
    try expectEqualStrings("b", parser.current.text);
    try parser_module.advance(gpa, parser);
    try expectError(error.InvalidSyntax, parser_module.consume_semicolon(gpa, parser));
    try expect_diagnostic(&fixture, 2, 3, "Expected `;` or a new line here.");
    try parser_module.advance(gpa, parser);
    try parser_module.consume_semicolon(gpa, parser);
    try expectEqual(Token.Kind.end_of_file, parser.current.kind);
}

test "add_node adds a node that is not parenthesized and returns its index" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c");
    defer deinit_fixture(gpa, &fixture);
    const location: SourceLocation = .{
        .line = 2,
        .column = 4,
    };
    const first = try parser_module.add_node(gpa, &fixture.parser, location, .empty_statement);
    const second = try parser_module.add_node(gpa, &fixture.parser, location, .debugger_statement);
    try expectEqual(@as(NodeIndex, 0), first);
    try expectEqual(@as(NodeIndex, 1), second);
    const node = syntax_tree.node_at(&fixture.tree, second);
    try expect(!node.is_parenthesized);
    try expectEqual(location, node.location);
    try expect(node.data == .debugger_statement);
}

test "node_pointer returns the node for a rule to change" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const index = try parser_module.parse_identifier_reference(gpa, parser);
    parser_module.node_pointer(parser, index).is_parenthesized = true;
    try expect(syntax_tree.node_at(&fixture.tree, index).is_parenthesized);
}

test "parse_identifier_reference records references only while a rule records them" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;

    _ = try parser_module.parse_identifier_reference(gpa, parser);
    try expectEqual(0, parser.references.items.len);
    parser.records_references = 1;
    const second = try parser_module.parse_identifier_reference(gpa, parser);
    const third = try parser_module.parse_identifier_reference(gpa, parser);
    parser.records_references = 0;
    try expectEqual(2, parser.references.items.len);
    try expectEqual(second, parser.references.items[0].node);
    try expectEqual(0, parser.references.items[0].declared_depth);
    try expectEqual(third, parser.references.items[1].node);
}

test "record_reference notes the depth of the scope that declares the name" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a   ");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;

    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_scopes.declare(gpa, parser, "a", .lexical, .{ .line = 1, .column = 1 });
    const node = try parser_module.parse_identifier_reference(gpa, parser);
    parser.records_references = 1;
    try parser_module.record_reference(gpa, parser, node);
    parser.records_references = 0;
    try parse_scopes.exit_scope(gpa, parser);
    try expectEqual(1, parser.references.items.len);
    try expectEqual(1, parser.references.items[0].declared_depth);
}

test "forget_reference drops the record of one node and leaves the rest" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;

    parser.records_references = 1;
    const first = try parser_module.parse_identifier_reference(gpa, parser);
    const second = try parser_module.parse_identifier_reference(gpa, parser);
    const third = try parser_module.parse_identifier_reference(gpa, parser);
    parser.records_references = 0;
    parser_module.forget_reference(parser, second);
    try expectEqual(2, parser.references.items.len);
    try expectEqual(first, parser.references.items[0].node);
    try expectEqual(third, parser.references.items[1].node);
    parser_module.forget_reference(parser, second);
    try expectEqual(2, parser.references.items.len);
}

test "begin_list, push_list_item and finish_list build a list from the scratch stack" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const outer = parser_module.begin_list(parser);
    try expectEqual(@as(u32, 0), outer);
    const a = try parser_module.parse_identifier_reference(gpa, parser);
    try parser_module.push_list_item(gpa, parser, a);
    const inner = parser_module.begin_list(parser);
    try expectEqual(@as(u32, 1), inner);
    const b = try parser_module.parse_identifier_reference(gpa, parser);
    try parser_module.push_list_item(gpa, parser, b);
    const inner_list = try parser_module.finish_list(gpa, parser, inner);
    const c = try parser_module.parse_identifier_reference(gpa, parser);
    try parser_module.push_list_item(gpa, parser, c);
    const outer_list = try parser_module.finish_list(gpa, parser, outer);
    try expectEqual(@as(usize, 0), parser.scratch.items.len);
    const inner_items = syntax_tree.node_list_items(&fixture.tree, inner_list);
    try std.testing.expectEqualSlices(NodeIndex, &.{b}, inner_items);
    const outer_items = syntax_tree.node_list_items(&fixture.tree, outer_list);
    try std.testing.expectEqualSlices(NodeIndex, &.{ a, c }, outer_items);
    const empty = try parser_module.finish_list(gpa, parser, parser_module.begin_list(parser));
    try expectEqual(@as(u32, 0), empty.count);
}

test "add_token_text copies the current token's text into the tree" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "name other");
    defer deinit_fixture(gpa, &fixture);
    const reference = try parser_module.add_token_text(gpa, &fixture.parser);
    try parser_module.advance(gpa, &fixture.parser);
    try parser_module.advance(gpa, &fixture.parser);
    try expectEqualStrings("name", syntax_tree.string_bytes(&fixture.tree, reference));
}

test "parse_identifier_name takes any name, reserved words too" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "class \\u0061wait 1");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const class = try parser_module.parse_identifier_name(gpa, parser);
    try expectEqualStrings("class", identifier_text(&fixture, class));
    const escaped = try parser_module.parse_identifier_name(gpa, parser);
    try expectEqualStrings("await", identifier_text(&fixture, escaped));
    try expectEqual(@as(u64, 7), syntax_tree.node_at(&fixture.tree, escaped).location.column);
    const result = parser_module.parse_identifier_name(gpa, parser);
    try expectError(error.InvalidSyntax, result);
    try expect_diagnostic(&fixture, 1, 18, "Expected a name here.");
}

//
// Sets up a parser over `source`, with `context` in place of the module context, and checks that
// check_identifier(parser, is_binding) at the first token reports `message`, or nothing when
// `message` is null.
//
fn expect_check_identifier(
    source: []const u8,
    context: parser_module.Context,
    is_binding: bool,
    message: ?[]const u8,
) !void {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    fixture.parser.context = context;
    const result = parser_module.check_identifier(&fixture.parser, is_binding);
    if (message) |text| {
        try expectError(error.InvalidSyntax, result);
        try expect_diagnostic(&fixture, 1, 1, text);
    } else {
        try result;
    }
}

test "check_identifier refuses reserved words and the names a context forbids" {
    const module = parser_module.module_context;
    var static_block = module;
    static_block.in_static_block = true;
    var class_field = module;
    class_field.forbids_arguments = true;
    var static_block_arguments = static_block;
    static_block_arguments.forbids_arguments = true;
    try expect_check_identifier("name", module, true, null);
    try expect_check_identifier("eval", module, false, null);
    try expect_check_identifier("arguments", module, false, null);
    try expect_check_identifier("async of", module, true, null);
    try expect_check_identifier("1234", module, false, "Expected a name here.");
    const await_message = "`await` is a reserved word in a module.";
    try expect_check_identifier("await", module, false, await_message);
    try expect_check_identifier("\\u0061wait", module, false, await_message);
    try expect_check_identifier(
        "await",
        static_block,
        false,
        "A class static block cannot use `await`.",
    );
    const reserved_message = "This reserved word cannot be a name.";
    try expect_check_identifier("yield", module, false, reserved_message);
    try expect_check_identifier("let;", module, true, reserved_message);
    try expect_check_identifier("\\u0063lass", module, false, reserved_message);
    try expect_check_identifier(
        "arguments",
        class_field,
        false,
        "A class field cannot use `arguments`.",
    );
    try expect_check_identifier(
        "arguments",
        static_block_arguments,
        false,
        "A class static block cannot use `arguments`.",
    );
    const declare_message = "A module cannot declare `eval` or `arguments`.";
    try expect_check_identifier("eval", module, true, declare_message);
    try expect_check_identifier("arguments", module, true, declare_message);
}

//
// check_label_identifier lets `arguments` name a label where class fields and static blocks
// forbid it as a reference, restores that rule afterwards, and still refuses reserved words.
//
test "check_label_identifier allows `arguments` where a reference cannot use it" {
    const gpa = std.testing.allocator;
    var static_block = parser_module.module_context;
    static_block.forbids_arguments = true;
    static_block.in_static_block = true;
    {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, "arguments");
        defer deinit_fixture(gpa, &fixture);
        fixture.parser.context = static_block;
        try parser_module.check_label_identifier(&fixture.parser);
        try expect(fixture.parser.context.forbids_arguments);
    }
    {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, "yield");
        defer deinit_fixture(gpa, &fixture);
        fixture.parser.context = static_block;
        try expectError(
            error.InvalidSyntax,
            parser_module.check_label_identifier(&fixture.parser),
        );
        try expect_diagnostic(&fixture, 1, 1, "This reserved word cannot be a name.");
        try expect(fixture.parser.context.forbids_arguments);
    }
}

test "parse_binding_identifier parses a name a module can declare" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a\\u0062 eval");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const name = try parser_module.parse_binding_identifier(gpa, parser);
    try expectEqualStrings("ab", identifier_text(&fixture, name));
    const result = parser_module.parse_binding_identifier(gpa, parser);
    try expectError(error.InvalidSyntax, result);
    try expect_diagnostic(&fixture, 1, 9, "A module cannot declare `eval` or `arguments`.");
}

test "parse_identifier_reference parses a name that refers to a binding" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "eval this");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    const name = try parser_module.parse_identifier_reference(gpa, parser);
    try expectEqualStrings("eval", identifier_text(&fixture, name));
    const result = parser_module.parse_identifier_reference(gpa, parser);
    try expectError(error.InvalidSyntax, result);
    try expect_diagnostic(&fixture, 1, 6, "This reserved word cannot be a name.");
}

//
// Checks that the parser's context is the one with_context set, then fails when `should_fail`.
//
fn check_context_inside(gpa: Allocator, parser: *Parser, should_fail: bool) SyntaxError!u32 {
    _ = gpa;
    if (!parser.context.in_iteration) {
        return error.InvalidSyntax;
    }
    if (should_fail) {
        return parser_module.fail(parser, parser.current.location, "Failed inside.");
    }
    return 7;
}

test "with_context sets the context for the call and restores it, even on an error" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a b c");
    defer deinit_fixture(gpa, &fixture);
    const parser = &fixture.parser;
    var context = parser_module.module_context;
    context.in_iteration = true;
    const value = try parser_module.with_context(
        gpa,
        parser,
        context,
        check_context_inside,
        .{false},
    );
    try expectEqual(@as(u32, 7), value);
    try expectEqual(parser_module.module_context, parser.context);
    const result = parser_module.with_context(gpa, parser, context, check_context_inside, .{true});
    try expectError(error.InvalidSyntax, result);
    try expect_diagnostic(&fixture, 1, 1, "Failed inside.");
    try expectEqual(parser_module.module_context, parser.context);
}

//
// Appends to `texts` the source text of each function, arrow function and class in the fixture's
// tree, one per line, in node order.
//
fn append_source_texts(
    gpa: Allocator,
    fixture: *Fixture,
    source: []const u8,
    texts: *std.ArrayList(u8),
) !void {
    for (fixture.tree.nodes.items) |node| {
        const range: [2]u32 = switch (node.data) {
            .function_declaration, .function_expression => |fields| .{
                fields.source_start,
                fields.source_end,
            },
            .arrow_function_expression => |fields| .{ fields.source_start, fields.source_end },
            .class_declaration, .class_expression => |fields| .{
                fields.source_start,
                fields.source_end,
            },
            else => continue,
        };
        try texts.print(gpa, "{s}\n", .{source[range[0]..range[1]]});
    }
}

test "the parser marks the source text of functions, methods, arrows and classes" {
    const gpa = std.testing.allocator;
    const source =
        "#!/usr/bin/env node\n" ++
        "function f ( a ) { return a } /* c */\n" ++
        "async function*g(){}\r\n" ++
        "let h = function () {}, i = async x => x, j = (a,\n b) => { };\n" ++
        "let o = { get p() { return 1 }, set p(v) {}, async *[q]() {}, m() {} };\n" ++
        "class C extends Object { static async m() {} static() {} get x() { return `${1}` } }\n" ++
        "export default class { }\n" ++
        "let r = /a/.test(''), s = class {};\n";
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    var texts: std.ArrayList(u8) = .empty;
    defer texts.deinit(gpa);
    while (try parser_module.parse_module_item(gpa, &fixture.parser)) |_| {
        try append_source_texts(gpa, &fixture, source, &texts);
        syntax_tree.clear_tree(&fixture.tree);
    }
    try expectEqualStrings(
        "function f ( a ) { return a }\n" ++
            "async function*g(){}\n" ++
            "function () {}\n" ++
            "async x => x\n" ++
            "(a,\n b) => { }\n" ++
            "get p() { return 1 }\n" ++
            "set p(v) {}\n" ++
            "async *[q]() {}\n" ++
            "m() {}\n" ++
            "async m() {}\n" ++
            "static() {}\n" ++
            "get x() { return `${1}` }\n" ++
            "class C extends Object { static async m() {} static() {}" ++
            " get x() { return `${1}` } }\n" ++
            "class { }\n" ++
            "class {}\n",
        texts.items,
    );
}

//
// The start of the source the non-strict mode tests parse: a function whose body is the code under
// test, as the compiler wraps a CommonJS module, with the parser told where its `{` stands.
//
const non_strict_prefix = "(function () {";

//
// Parses `body` as the body of the function at non_strict_prefix, read as non-strict code as the
// compiler reads a CommonJS module, and returns the error the parse gives, null when it parses.
// `message` gets the diagnostic's message.
//
fn parse_non_strict(gpa: Allocator, body: []const u8, message: *[]const u8) !?anyerror {
    const source = try std.mem.concat(gpa, u8, &.{ non_strict_prefix, body, "\n});\n" });
    defer gpa.free(source);
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    fixture.parser.commonjs_body = .{ .line = 1, .column = non_strict_prefix.len };
    while (true) {
        const item = parser_module.parse_module_item(gpa, &fixture.parser) catch |err| {
            message.* = fixture.diagnostic.message;
            const failure: ?anyerror = err;
            return failure;
        };
        if (item == null) {
            return null;
        }
        syntax_tree.clear_tree(&fixture.tree);
    }
}

//
// Checks that `body` parses as non-strict code.
//
fn expect_non_strict_parses(body: []const u8) !void {
    var message: []const u8 = "";
    const result = try parse_non_strict(std.testing.allocator, body, &message);
    if (result) |err| {
        std.debug.print("{s}: {s}\n", .{ @errorName(err), message });
        return error.TestUnexpectedResult;
    }
}

//
// Checks that `body` fails to parse as non-strict code with `expected`.
//
fn expect_non_strict_error(body: []const u8, expected: []const u8) !void {
    var message: []const u8 = "";
    const result = try parse_non_strict(std.testing.allocator, body, &message);
    try expectEqual(@as(?anyerror, error.InvalidSyntax), result);
    try expectEqualStrings(expected, message);
}

//
// Checks imports and exports of types are erased at the top level of a CommonJS module's code, and
// that any other import or export, or one of types in a function or a block, is still refused.
//
test "a CommonJS module's body may import and export types" {
    const accepted = [_][]const u8{
        "import type { A } from \"m\"; var a: A;",
        "import type A from \"m\"; import type * as B from \"m\"; import type { from } from \"m\";",
        "export type { A } from \"m\"; export type * from \"m\";",
        "type A = 1; export type { A }; export type B = A;",
        "export interface A { a: string }\nexport declare const b: A;",
        "import type { A } from \"m\"; \"use strict\"; var c;",
        "import(\"m\"); var exported = 1;",
    };
    for (accepted) |body| {
        expect_non_strict_parses(body) catch |err| {
            std.debug.print("body: {s}\n", .{body});
            return err;
        };
    }
    const refused = [_][]const u8{
        "import a from \"m\";",
        "import type from \"m\";",
        "import type as from \"m\";",
        "import { type A } from \"m\";",
        "import \"m\";",
        "export var a = 1;",
        "export { a };",
        "export default 1;",
        "function f() { import type { A } from \"m\"; }",
        "{ export type A = 1; }",
    };
    for (refused) |body| {
        var message: []const u8 = "";
        const result = try parse_non_strict(std.testing.allocator, body, &message);
        expectEqual(@as(?anyerror, error.InvalidSyntax), result) catch |err| {
            std.debug.print("body: {s}\n", .{body});
            return err;
        };
    }
}

//
// Checks that the body of the function at Parser.commonjs_body is non-strict code: the words
// strict mode reserves are names, `eval` and `arguments` can be bound and assigned, a name can be
// deleted and `let` before no binding is a name.
//
test "the CommonJS function's body is non-strict code" {
    try expect_non_strict_parses("var yield = 1, static = 2, let = 3, implements, interface, package;");
    try expect_non_strict_parses("var private, protected, public; function f(static) { return static; }");
    try expect_non_strict_parses("var eval = 1; arguments = 2; eval++; function g(arguments) {}");
    try expect_non_strict_parses("var x; delete x; delete (x);");
    try expect_non_strict_parses("if (x) let\n;");
    try expect_non_strict_parses("let = 1; let.a = 2; let\nx = 1;");
    try expect_non_strict_parses("for (let in {}) {} for (let [a] of []) {} for (let x = 0; ;) break;");
    try expect_non_strict_parses("yield: for (;;) break yield;");
    try expect_non_strict_parses("var f = yield => yield; var o = { static() { var let; } };");
    try expect_non_strict_parses("function f(a, b, a) { return a; } var g = function (x, x) {};");
}

//
// Checks that only a function of non-strict code with a simple parameter list and no "use strict"
// directive may repeat a parameter's name: an arrow function, a method and a strict function
// may not.
//
test "non-strict code allows a repeated parameter name only in a plain function" {
    const message = "A function cannot have two parameters of the same name.";
    try expect_non_strict_error("function f(a, a) { \"use strict\"; }", message);
    try expect_non_strict_error("function f(a, a = 1) {}", message);
    try expect_non_strict_error("var f = (a, a) => 1;", message);
    try expect_non_strict_error("var o = { m(a, a) {} };", message);
    try expect_non_strict_error("function f(a = (b, b) => 1) {}", message);
}

//
// Checks what stays an error in non-strict code: a `with` statement, which jsn does not support
// yet, `let [` where a statement must stand, and `yield` in a generator.
//
//
// Checks that a CommonJS module, a script as node runs it, can use `await` as a name outside an
// async function, a class static block and an async arrow function's parameters, and that a
// function expression's name is read as the function's own code reads it.
//
test "non-strict code can use `await` as a name outside an async function" {
    try expect_non_strict_parses("var await = 1; await: ; var o = { await }; o.await;");
    try expect_non_strict_parses("var f = await => await; function g(await) { return await; }");
    try expect_non_strict_parses("async function h() { return () => { var await; }; }");
    try expect_non_strict_parses("async function h() { return function await() {}; }");
    try expect_non_strict_parses("async (x = function () { var await; }) => 1;");
    try expect_non_strict_parses("function* g() { (function yield() {}); }");
    try expect_non_strict_parses("\"use strict\"; var await;");
    try expect_non_strict_error(
        "async function f() { var await; }",
        "An async function cannot use `await` as a name.",
    );
    try expect_non_strict_error(
        "var g = async function await() {};",
        "An async function cannot use `await` as a name.",
    );
    const arrow_message = "An async arrow function's parameters cannot use `await` as a name.";
    try expect_non_strict_error("async (await) => 1;", arrow_message);
    try expect_non_strict_error("async (x = await) => 1;", arrow_message);
    try expect_non_strict_error("async await => 1;", arrow_message);
    try expect_non_strict_error(
        "class C { static { var await; } }",
        "A class static block cannot use `await`.",
    );
}

test "non-strict code reads a with statement, and strict mode code refuses one" {
    try expect_non_strict_parses("with (a) {}");
    try expect_non_strict_parses("with (a.b, c) d = e;");
    try expect_non_strict_parses("with (a) with (b) { var c = d; }");
    try expect_non_strict_error(
        "\"use strict\"; with (a) {}",
        "A module is strict mode code, which cannot use a `with` statement.",
    );
}

test "non-strict code still refuses what ECMAScript refuses there" {
    try expect_non_strict_error("with (a) function f() {}", "A function declaration cannot be the body of a statement. Put it in a block.");
    try expect_non_strict_error("with a {}", "Expected `(` here.");
    try expect_non_strict_error(
        "if (a) let [b] = c;",
        "A `let` or `const` declaration cannot be the body of a statement. Put it in a block.",
    );
    try expect_non_strict_error("function* g() { var yield; }", "This reserved word cannot be a name.");
    try expect_non_strict_error(
        "for (let let in {}) {}",
        "A `let` or `const` declaration cannot bind the name `let`.",
    );
    try expect_non_strict_error(
        "const [let] = [];",
        "A `let` or `const` declaration cannot bind the name `let`.",
    );
    try expect_non_strict_error("var g = function* yield() {};", "This reserved word cannot be a name.");
    try expect_non_strict_parses("function* yield() {} function yield2() { var yield; }");
}

//
// Checks that a "use strict" directive, a class and module code are strict mode code: the words
// strict mode reserves are refused there, also in the parameters a directive comes after.
//
test "a use strict directive, a class and module code are strict mode code" {
    try expect_non_strict_error(
        "function f() { \"use strict\"; var static; }",
        "This reserved word cannot be a name.",
    );
    try expect_non_strict_error(
        "function f(static) { \"use strict\"; }",
        "This reserved word cannot be a name.",
    );
    try expect_non_strict_error(
        "function arguments() { \"use strict\"; }",
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_non_strict_error(
        "var f = function static() { \"use strict\"; };",
        "This reserved word cannot be a name.",
    );
    try expect_non_strict_error(
        "function f(eval) { \"use strict\"; }",
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_non_strict_error("class A { m() { var static; } }", "This reserved word cannot be a name.");
    try expect_non_strict_error("class A extends (static = B) {}", "This reserved word cannot be a name.");
    try expect_non_strict_error(
        "var o = { m() { \"use strict\"; delete o; } };",
        "A module cannot delete a name.",
    );
    try expect_items_error("var static;\n", 1, 5, "This reserved word cannot be a name.");
}

//
// Checks the is_non_strict flag the parser puts on each function: set for a function, an arrow
// function and an object literal's method in non-strict code, and clear for a function with a
// "use strict" directive and a class's method.
//
test "functions in non-strict code are marked non-strict" {
    const gpa = std.testing.allocator;
    const body = "function a() {} var b = () => 1; var c = { m() {} };" ++
        " function d() { \"use strict\"; } class E { m() {} }";
    const source = try std.mem.concat(gpa, u8, &.{ non_strict_prefix, body, "\n});\n" });
    defer gpa.free(source);
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    fixture.parser.commonjs_body = .{ .line = 1, .column = non_strict_prefix.len };
    const item = (try parser_module.parse_module_item(gpa, &fixture.parser)).?;
    _ = item;
    var non_strict: u32 = 0;
    var strict: u32 = 0;
    for (fixture.tree.nodes.items) |node| {
        switch (node.data) {
            .function_expression, .function_declaration => |fields| {
                if (fields.is_non_strict) non_strict += 1 else strict += 1;
            },
            .arrow_function_expression => |fields| {
                if (fields.is_non_strict) non_strict += 1 else strict += 1;
            },
            else => {},
        }
    }
    // The wrapper function, a, b and c are non-strict; d and E's method are strict.
    try expectEqual(@as(u32, 4), non_strict);
    try expectEqual(@as(u32, 2), strict);
}

//
// Checks the declarations TypeScript's checker refuses but its compiler still turns into
// JavaScript that node runs: a definite assignment assertion is erased, an export assignment is
// left out, value and all, an exported import alias exports its `var`, and the modifiers of a
// parameter outside a class constructor are erased with no property.
//
test "parse_module_item erases parameter modifiers in arrow functions and signatures" {
    try expect_items(
        "var f = (public x, private y = 1) => x;\n" ++
            "interface I { (public a); new (private b); m(readonly c): void }",
        \\VariableDeclaration kind=var
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier f
        \\      init: ArrowFunctionExpression expression
        \\        params:
        \\          Identifier x
        \\          AssignmentPattern
        \\            left: Identifier y
        \\            right: Literal 1
        \\        body: Identifier x
        \\EmptyStatement
        \\
    );
    try expect_items_error(
        "(public x);",
        1,
        2,
        "A parameter modifier in parentheses needs `=>` after it.",
    );
}

test "parse_module_item erases the overload signatures of a default exported function" {
    try expect_items(
        "export default function f();\nexport default function f(x) {}",
        \\EmptyStatement
        \\ExportDefaultDeclaration
        \\  declaration: FunctionDeclaration
        \\    id: Identifier f
        \\    params:
        \\      Identifier x
        \\    body: BlockStatement
        \\
    );
}

test "parse_module_item exports a decorated class from either side of its decorators" {
    const export_c =
        \\ExportNamedDeclaration
        \\  specifiers:
        \\    ExportSpecifier
        \\      local: Identifier C
        \\      exported: Identifier C
        \\
    ;
    const export_d =
        \\ExportNamedDeclaration
        \\  specifiers:
        \\    ExportSpecifier
        \\      local: Identifier D
        \\      exported: Identifier default
        \\
    ;
    try expect_items_containing("@d export class C {}", &.{ "id: Identifier C\n", export_c });
    try expect_items_containing(
        "export @d class C {}\nexport default @e abstract class D {}",
        &.{ export_c, "id: Identifier D\n", export_d },
    );
    try expect_items_error(
        "@d export @e class C {}",
        1,
        11,
        "Decorators cannot stand both before and after `export`.",
    );
    try expect_items_error(
        "export default @d class {}",
        1,
        19,
        "jsn reads decorators on an exported default class only with a name yet. " ++
            "Give the class a name.",
    );
    try expect_items_error(
        "{ @d export class C {} }",
        1,
        6,
        "An export declaration can only stand at the top level of the module.",
    );
    try expect_items_error(
        "@d export class C {}\nexport { C };",
        2,
        10,
        "The module already exports this name.",
    );
}

test "parse_module_item erases what TypeScript erases from declarations" {
    try expect_items(
        "let x!: number;\nexport = foo;\nexport import a = A.B;\nfunction f(public p) {}",
        \\VariableDeclaration kind=let
        \\  declarations:
        \\    VariableDeclarator
        \\      id: Identifier x
        \\EmptyStatement
        \\ExportNamedDeclaration
        \\  declaration: VariableDeclaration kind=var
        \\    declarations:
        \\      VariableDeclarator
        \\        id: Identifier a
        \\        init: MemberExpression
        \\          object: Identifier A
        \\          property: Identifier B
        \\FunctionDeclaration
        \\  id: Identifier f
        \\  params:
        \\    Identifier p
        \\  body: BlockStatement
        \\
    );
}
