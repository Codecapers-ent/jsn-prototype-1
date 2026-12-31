//
// Tests ts-parse-modules.zig. Each test sets up a parser over a short module, calls one function
// of ts-parse-modules.zig at the first token and compares the tree it returns, printed as `jsn
// --parse` prints it, with the tree acorn builds for the same source, or checks the syntax error
// and where it points. The functions of the other parse files that these call are the real ones,
// so a test also checks that imports and exports hand the right tokens to them. The module request
// listener notes each specifier, so the tests check which ones the parser passes on and where.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const parse_modules = @import("ts-parse-modules.zig");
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
    requests: std.ArrayList(u8),
};

//
// Notes a module specifier in the fixture's requests as `specifier@line:column`, its import
// attributes and a line feed, so a test can check which specifiers the parser passed on, where,
// and in what order.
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
    fixture.requests = .empty;
    errdefer fixture.requests.deinit(gpa);
    try parser_module.init_parser(
        gpa,
        &fixture.parser,
        &fixture.tokenizer,
        &fixture.tree,
        &fixture.diagnostic,
        .{
            .context = &fixture.requests,
            .on_module_request = note_module_request,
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
    fixture.requests.deinit(gpa);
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

//
// Parses the module items of `source` up to its end, so a test can check the errors that need
// earlier items, and returns the error the last item gives, if any.
//
fn parse_all_items(gpa: Allocator, fixture: *Fixture) !void {
    while (try parser_module.parse_module_item(gpa, &fixture.parser)) |_| {
        syntax_tree.clear_tree(&fixture.tree);
    }
}

//
// Parses all of `source` and checks that it fails with `message` at `line` and `column`.
//
fn expect_module_error(source: []const u8, line: u64, column: u64, message: []const u8) !void {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    try expectError(error.InvalidSyntax, parse_all_items(gpa, &fixture));
    try expect_diagnostic(&fixture, line, column, message);
}

//
// Parses all of `source` and checks that it has no error.
//
fn expect_module_ok(source: []const u8) !void {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    try parse_all_items(gpa, &fixture);
}

test "parse_import_declaration parses every kind of import clause" {
    const import = parse_modules.parse_import_declaration;
    try expect_parse("import a, * as b from \"m\";", import,
        \\ImportDeclaration
        \\  specifiers:
        \\    ImportDefaultSpecifier
        \\      local: Identifier a
        \\    ImportNamespaceSpecifier
        \\      local: Identifier b
        \\  source: Literal "m"
        \\
    );
    try expect_parse(
        "import c, { d, e as f, \"g h\" as i, as, as as j, } from \"n\" " ++
            "with { type: \"json\", \"x\": \"y\" };",
        import,
        \\ImportDeclaration
        \\  specifiers:
        \\    ImportDefaultSpecifier
        \\      local: Identifier c
        \\    ImportSpecifier
        \\      imported: Identifier d
        \\      local: Identifier d
        \\    ImportSpecifier
        \\      imported: Identifier e
        \\      local: Identifier f
        \\    ImportSpecifier
        \\      imported: Literal "g h"
        \\      local: Identifier i
        \\    ImportSpecifier
        \\      imported: Identifier as
        \\      local: Identifier as
        \\    ImportSpecifier
        \\      imported: Identifier as
        \\      local: Identifier j
        \\  source: Literal "n"
        \\  attributes:
        \\    ImportAttribute
        \\      key: Identifier type
        \\      value: Literal "json"
        \\    ImportAttribute
        \\      key: Literal "x"
        \\      value: Literal "y"
        \\
    );
    try expect_parse("import \"o\"", import,
        \\ImportDeclaration
        \\  source: Literal "o"
        \\
    );
    try expect_parse("import {} from \"p\";", import,
        \\ImportDeclaration
        \\  source: Literal "p"
        \\
    );
}

test "parse_import_declaration passes each specifier to the listener before reading on" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "import \"a\";\nimport b from \"c\" d");
    defer deinit_fixture(gpa, &fixture);
    _ = try parse_modules.parse_import_declaration(gpa, &fixture.parser);
    try expectError(
        error.InvalidSyntax,
        parse_modules.parse_import_declaration(gpa, &fixture.parser),
    );
    try expectEqualStrings("a@1:8\nc@2:15\n", fixture.requests.items);
    try expect_diagnostic(&fixture, 2, 19, "Expected `;` or a new line here.");
}

//
// Checks the listener gets the import attributes of a request in the order of their keys.
//
test "parse_import_declaration passes the import attributes to the listener" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "import a from \"b\" with { type: \"json\", \"mode\": \"fast\" };");
    defer deinit_fixture(gpa, &fixture);
    _ = try parse_modules.parse_import_declaration(gpa, &fixture.parser);
    try expectEqualStrings("b@1:15 mode=fast type=json\n", fixture.requests.items);
}

test "parse_import_declaration refuses a broken clause" {
    const import = parse_modules.parse_import_declaration;
    try expect_parse_error("import a \"m\";", import, 1, 10, "Expected `from` here.");
    try expect_parse_error(
        "import a from b;",
        import,
        1,
        15,
        "Expected the module's path as a string here.",
    );
    try expect_parse_error(
        "import a, b from \"m\";",
        import,
        1,
        11,
        "Expected a name, `*` or `{` here.",
    );
    try expect_parse_error("import * from \"m\";", import, 1, 10, "Expected `as` here.");
    try expect_parse_error(
        "import { a b } from \"m\";",
        import,
        1,
        12,
        "Expected `,` or `}` here.",
    );
    try expect_parse_error("import { \"a\" } from \"m\";", import, 1, 14, "Expected `as` here.");
    try expect_parse_error(
        "import { if } from \"m\";",
        import,
        1,
        10,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "import { a as if } from \"m\";",
        import,
        1,
        15,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "import { 1 } from \"m\";",
        import,
        1,
        10,
        "Expected a name or a string here.",
    );
    try expect_parse_error(
        "import eval from \"m\";",
        import,
        1,
        8,
        "A module cannot declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "import a, { a } from \"m\";",
        import,
        1,
        13,
        "This name is already declared in this scope.",
    );
}

test "parse_import_declaration parses a source phase import" {
    const import = parse_modules.parse_import_declaration;
    try expect_parse("import source a from \"m\";", import,
        \\ImportDeclaration source
        \\  specifiers:
        \\    ImportDefaultSpecifier
        \\      local: Identifier a
        \\  source: Literal "m"
        \\
    );
    try expect_parse("import source from from \"m\";", import,
        \\ImportDeclaration source
        \\  specifiers:
        \\    ImportDefaultSpecifier
        \\      local: Identifier from
        \\  source: Literal "m"
        \\
    );
    try expect_parse("import source source from \"m\";", import,
        \\ImportDeclaration source
        \\  specifiers:
        \\    ImportDefaultSpecifier
        \\      local: Identifier source
        \\  source: Literal "m"
        \\
    );
    try expect_parse("import\n\n  source\n\n  y from \"m\";", import,
        \\ImportDeclaration source
        \\  specifiers:
        \\    ImportDefaultSpecifier
        \\      local: Identifier y
        \\  source: Literal "m"
        \\
    );
}

test "parse_import_declaration reads `source` as an ordinary binding where it is one" {
    const import = parse_modules.parse_import_declaration;
    try expect_parse("import source from \"m\";", import,
        \\ImportDeclaration
        \\  specifiers:
        \\    ImportDefaultSpecifier
        \\      local: Identifier source
        \\  source: Literal "m"
        \\
    );
    try expect_parse("import source, { a } from \"m\";", import,
        \\ImportDeclaration
        \\  specifiers:
        \\    ImportDefaultSpecifier
        \\      local: Identifier source
        \\    ImportSpecifier
        \\      imported: Identifier a
        \\      local: Identifier a
        \\  source: Literal "m"
        \\
    );
    try expect_parse("import s\\u006furce from \"m\";", import,
        \\ImportDeclaration
        \\  specifiers:
        \\    ImportDefaultSpecifier
        \\      local: Identifier source
        \\  source: Literal "m"
        \\
    );
}

test "parse_import_declaration refuses a broken source phase import" {
    const import = parse_modules.parse_import_declaration;
    try expect_parse_error("import source * as a from \"m\";", import, 1, 15, "Expected `from` here.");
    try expect_parse_error("import source { a } from \"m\";", import, 1, 15, "Expected `from` here.");
    try expect_parse_error("import source a, b from \"m\";", import, 1, 16, "Expected `from` here.");
    try expect_parse_error(
        "import source await from \"m\";",
        import,
        1,
        15,
        "`await` is a reserved word in a module.",
    );
}

test "__parse_import_source_binding tells a source phase import from a default import" {
    const gpa = std.testing.allocator;
    const cases = [_]struct {
        source: []const u8,
        expected: parse_modules.ImportSourceBinding,
        scratch: usize,
        name: []const u8,
    }{
        .{ .source = "a from", .expected = .not_source, .scratch = 0, .name = "" },
        .{ .source = "source, { a } from", .expected = .not_source, .scratch = 0, .name = "" },
        .{ .source = "source b from", .expected = .source_phase, .scratch = 1, .name = "b" },
        .{ .source = "source from from", .expected = .source_phase, .scratch = 1, .name = "from" },
        .{ .source = "source from \"m\"", .expected = .default_source, .scratch = 1, .name = "source" },
    };
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, case.source);
        defer deinit_fixture(gpa, &fixture);
        const found = try parse_modules.__parse_import_source_binding(gpa, &fixture.parser);
        try expectEqual(case.expected, found);
        try expectEqual(case.scratch, fixture.parser.scratch.items.len);
        if (case.name.len > 0) {
            try expect(parse_scopes.is_module_name(&fixture.parser, case.name));
            try expect(parser_module.is_keyword(&fixture.parser, .from));
        }
    }
}

test "__parse_import_declaration_clause pushes the specifiers on the scratch stack" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a, { b } from");
    defer deinit_fixture(gpa, &fixture);
    try expect(!try parse_modules.__parse_import_declaration_clause(gpa, &fixture.parser));
    try expectEqual(@as(usize, 2), fixture.parser.scratch.items.len);
    try expect(parser_module.is_keyword(&fixture.parser, .from));
    try expect(parse_scopes.is_module_name(&fixture.parser, "a"));
    try expect(parse_scopes.is_module_name(&fixture.parser, "b"));
}

//
// Parses all of `source` and checks that the module request listener heard `requests`, the
// specifiers that were not erased, and that no name in `names` was declared.
//
fn expect_requests(source: []const u8, requests: []const u8, names: []const []const u8) !void {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    try parse_all_items(gpa, &fixture);
    try expectEqualStrings(requests, fixture.requests.items);
    for (names) |name| {
        try expect(!parse_scopes.is_module_name(&fixture.parser, name));
    }
}

test "parse_import_declaration erases type-only imports and never requests their module" {
    const import = parse_modules.parse_import_declaration;
    try expect_parse("import type A from \"m\";", import, "EmptyStatement\n");
    try expect_parse("import type * as B from \"m\";", import, "EmptyStatement\n");
    try expect_parse("import type { C, D as E } from \"m\";", import, "EmptyStatement\n");
    try expect_parse("import { type F, type \"g\" as G } from \"m\";", import, "EmptyStatement\n");
    try expect_requests(
        "import type { A } from \"a\";\nimport { type B } from \"b\" with { type: \"json\" };" ++
            "\nimport { type C, d } from \"c\";\nimport e, { type F } from \"e\";" ++
            "\nimport {} from \"g\";\nimport type from \"h\";",
        "c@3:27\ne@4:27\ng@5:16\nh@6:18\n",
        &.{ "A", "B", "C", "F" },
    );
    try expect_parse("import { type as h } from \"m\";", import,
        \\ImportDeclaration
        \\  specifiers:
        \\    ImportSpecifier
        \\      imported: Identifier type
        \\      local: Identifier h
        \\  source: Literal "m"
        \\
    );
    try expect_parse_error("import type { A } \"m\"", import, 1, 19, "Expected `from` here.");
    try expect_parse_error("import { type A } from m", import, 1, 24,
        "Expected the module's path as a string here.");
}

test "is_type_only_start reads `type` before a brace, a star, a string or a name" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, bool }{
        .{ "type { ", true },
        .{ "type * ", true },
        .{ "type \"a\"", true },
        .{ "type A ", true },
        .{ "type from", false },
        .{ "type as ", false },
        .{ "type , ", false },
        .{ "typo A ", false },
        .{ "t\\u0079pe A", false },
        .{ "type f\\u0072om", true },
    };
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, case[0]);
        defer deinit_fixture(gpa, &fixture);
        try expectEqual(case[1], try parse_modules.is_type_only_start(gpa, &fixture.parser));
    }
}

test "__parse_import_declaration_type_only reads each kind of clause and declares nothing" {
    const function = parse_modules.__parse_import_declaration_type_only;
    try expect_requests_after(function, "* as A from \"m\";", &.{"A"});
    try expect_requests_after(function, "B from \"m\" with { type: \"json\" }", &.{"B"});
    try expect_requests_after(function, "{ C, \"d\" as D, } from \"m\"", &.{ "C", "D" });
    try expect_void_error(function, "* A from \"m\"", 1, 3, "Expected `as` here.");
    try expect_void_error(function, "* as \"A\" from \"m\"", 1, 6, "Expected a name here.");
    try expect_void_error(function, "\"A\" from \"m\"", 1, 1, "Expected a name here.");
    try expect_void_error(function, "{ ( } from \"m\"", 1, 3, "Expected a name or a string here.");
    try expect_void_error(function, "{ A B } from \"m\"", 1, 5, "Expected `,` or `}` here.");
}

//
// Calls `function`, which returns nothing, on `source` and checks that it read the whole source,
// requested no module and declared no name in `names`.
//
fn expect_requests_after(
    comptime function: anytype,
    source: []const u8,
    names: []const []const u8,
) !void {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    try function(gpa, &fixture.parser);
    try expectEqual(tokenizer_module.Token.Kind.end_of_file, fixture.parser.current.kind);
    try expectEqualStrings("", fixture.requests.items);
    for (names) |name| {
        try expect(!parse_scopes.is_module_name(&fixture.parser, name));
    }
}

//
// Calls `function`, which returns nothing, on `source` and checks that it fails with `message`
// at `line` and `column`.
//
fn expect_void_error(
    comptime function: anytype,
    source: []const u8,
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

test "skip_type_only_specifiers, skip_module_export_name and skip_module_specifier erase names" {
    try expect_requests_after(parse_modules.skip_type_only_specifiers, "{}  ", &.{});
    try expect_requests_after(parse_modules.skip_type_only_specifiers, "{ a as \"b\" }", &.{});
    try expect_requests_after(parse_modules.skip_module_export_name, "\"a\" ", &.{});
    try expect_requests_after(parse_modules.skip_module_specifier, "\"a\" ", &.{});
    try expect_void_error(parse_modules.skip_module_specifier, "a   ", 1, 1,
        "Expected the module's path as a string here.");
    try expect_void_error(parse_modules.skip_module_export_name, "(   ", 1, 1,
        "Expected a name or a string here.");
}

test "parse_export_declaration erases type-only exports and never requests their module" {
    try expect_requests(
        "type A = 1; type B = 2; const c = 3;\nexport type { A, B as \"b\" };\n" ++
            "export type * from \"d\";\nexport type * as E from \"e\";\n" ++
            "export type { F } from \"f\" with { type: \"json\" };\n" ++
            "export { type A as G, c };\nexport { type B } from \"h\";\n" ++
            "export { type H, i } from \"i\";\nexport type J = 1;",
        "i@8:27\n",
        &.{},
    );
    try expect_module_error("export type * as E;", 1, 19, "Expected `from` here.");
    try expect_module_error("export type { A } \"a\";", 1, 19, "Expected `;` or a new line here.");
    try expect_module_error("const c = 1; export { type C, c, c };", 1, 34,
        "The module already exports this name.");
}

test "__parse_export_declaration_type_only reads `*` and names with and without `from`" {
    const function = parse_modules.__parse_export_declaration_type_only;
    try expect_requests_after(function, "* from \"m\";", &.{});
    try expect_requests_after(function, "* as \"a\" from \"m\"", &.{});
    try expect_requests_after(function, "{ A } from \"m\"", &.{});
    try expect_requests_after(function, "{ A }", &.{});
    try expect_void_error(function, "* \"m\"", 1, 3, "Expected `from` here.");
}

test "parse_imported_binding declares the name it parses" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "name ");
    defer deinit_fixture(gpa, &fixture);
    const node = try parse_modules.parse_imported_binding(gpa, &fixture.parser);
    try expect_tree(&fixture, node, "Identifier name\n");
    try expect(parse_scopes.is_module_name(&fixture.parser, "name"));
    try expect_parse_error(
        "await ",
        parse_modules.parse_imported_binding,
        1,
        1,
        "`await` is a reserved word in a module.",
    );
}

//
// Calls parse_import_specifier for expect_parse, which needs the node it returns.
//
fn parse_import_specifier_node(gpa: Allocator, parser: *Parser) !NodeIndex {
    const node = try parse_modules.parse_import_specifier(gpa, parser);
    return node.?;
}

test "parse_import_specifier parses a name, a renamed name and a string" {
    const specifier = parse_import_specifier_node;
    try expect_parse("as as b", specifier,
        \\ImportSpecifier
        \\  imported: Identifier as
        \\  local: Identifier b
        \\
    );
    try expect_parse("default as c", specifier,
        \\ImportSpecifier
        \\  imported: Identifier default
        \\  local: Identifier c
        \\
    );
    try expect_parse("\"x y\" as d", specifier,
        \\ImportSpecifier
        \\  imported: Literal "x y"
        \\  local: Identifier d
        \\
    );
    try expect_parse("e   ", specifier,
        \\ImportSpecifier
        \\  imported: Identifier e
        \\  local: Identifier e
        \\
    );
    try expect_module_error(
        "import { f \\u0061s g } from \"m\";",
        1,
        12,
        "Expected `,` or `}` here.",
    );
}

test "parse_module_specifier needs a string" {
    try expect_parse("\"./a.js\"", parse_modules.parse_module_specifier,
        \\Literal "./a.js"
        \\
    );
    try expect_parse_error(
        "a.js",
        parse_modules.parse_module_specifier,
        1,
        1,
        "Expected the module's path as a string here.",
    );
    try expect_parse_error(
        "\"node:internal/typescript-decorators\"",
        parse_modules.parse_module_specifier,
        1,
        1,
        "Only jsn's own built-in modules can import a `node:internal/` module.",
    );
    try expect_module_error(
        "export * from \"node:internal/util/colors\";",
        1,
        15,
        "Only jsn's own built-in modules can import a `node:internal/` module.",
    );
    try expect_parse("\"node:internals\"", parse_modules.parse_module_specifier,
        \\Literal "node:internals"
        \\
    );
}

//
// Checks that a module the compiler wrote source around may import the CommonJS loader, whose
// import stands at the start of the module, and that the same import anywhere else, or without
// internal syntax allowed, is refused like any other internal module.
//
test "parse_module_specifier allows only the compiler's own loader import" {
    const gpa = std.testing.allocator;
    const source = "import __jsn_loader from \"node:internal/commonjs\"; console.log('hi');";

    var wrapped: Fixture = undefined;
    try init_fixture(gpa, &wrapped, source);
    defer deinit_fixture(gpa, &wrapped);
    wrapped.parser.allows_internal_syntax = true;
    try parse_all_items(gpa, &wrapped);
    try expectEqualStrings("node:internal/commonjs@1:26\n", wrapped.requests.items);

    var plain: Fixture = undefined;
    try init_fixture(gpa, &plain, source);
    defer deinit_fixture(gpa, &plain);
    try expectError(error.InvalidSyntax, parse_all_items(gpa, &plain));
    try expect_diagnostic(
        &plain,
        1,
        26,
        "Only jsn's own built-in modules can import a `node:internal/` module.",
    );

    var later: Fixture = undefined;
    try init_fixture(
        gpa,
        &later,
        "console.log('hi'); import __jsn_loader from \"node:internal/commonjs\";",
    );
    defer deinit_fixture(gpa, &later);
    later.parser.allows_internal_syntax = true;
    try expectError(error.InvalidSyntax, parse_all_items(gpa, &later));
    try expect_diagnostic(
        &later,
        1,
        45,
        "Only jsn's own built-in modules can import a `node:internal/` module.",
    );
}

test "parse_import_attributes parses keys and string values once each" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "with { if: \"a\", \"b\": \"c\", }");
    defer deinit_fixture(gpa, &fixture);
    const list = try parse_modules.parse_import_attributes(gpa, &fixture.parser);
    try expectEqual(@as(u32, 2), list.count);
    const items = syntax_tree.node_list_items(&fixture.tree, list);
    try expect_tree(&fixture, items[0],
        \\ImportAttribute
        \\  key: Identifier if
        \\  value: Literal "a"
        \\
    );

    var empty: Fixture = undefined;
    try init_fixture(gpa, &empty, "; with");
    defer deinit_fixture(gpa, &empty);
    const none = try parse_modules.parse_import_attributes(gpa, &empty.parser);
    try expectEqual(@as(u32, 0), none.count);

    const attributes = parse_modules.parse_import_attributes;
    try expect_parse_error(
        "with { type: \"a\", \"type\": \"b\" }",
        attributes,
        1,
        19,
        "An import cannot give the same attribute twice.",
    );
    try expect_parse_error("with { type: json }", attributes, 1, 14, "Expected a string here.");
    try expect_parse_error("with { type \"json\" }", attributes, 1, 13, "Expected `:` here.");
    try expect_parse_error("with { a: \"b\" c }", attributes, 1, 15, "Expected `,` or `}` here.");
    try expect_parse_error("with type", attributes, 1, 6, "Expected `{` here.");
}

test "parse_module_export_name parses a name or a string without a lone surrogate" {
    try expect_parse("default", parse_modules.parse_module_export_name, "Identifier default\n");
    try expect_parse(
        "\"a\\uD83D\\uDE00\"",
        parse_modules.parse_module_export_name,
        "Literal \"a\xf0\x9f\x98\x80\"\n",
    );
    try expect_parse_error(
        "\"\\uD83D\"",
        parse_modules.parse_module_export_name,
        1,
        1,
        "An export name cannot hold a lone surrogate.",
    );
    try expect_parse_error(
        "1234",
        parse_modules.parse_module_export_name,
        1,
        1,
        "Expected a name or a string here.",
    );
}

test "has_lone_surrogate finds a surrogate that WTF-8 writes alone" {
    try expect(!parse_modules.has_lone_surrogate(""));
    try expect(!parse_modules.has_lone_surrogate("plain"));
    try expect(!parse_modules.has_lone_surrogate("\xf0\x9f\x98\x80"));
    try expect(!parse_modules.has_lone_surrogate("\xed\x9f\xbf"));
    try expect(!parse_modules.has_lone_surrogate("\xed"));
    try expect(parse_modules.has_lone_surrogate("\xed\xa0\x80"));
    try expect(parse_modules.has_lone_surrogate("a\xed\xbf\xbf"));
}

test "module_export_name_text reads an Identifier or a string Literal" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "a \"b c\"");
    defer deinit_fixture(gpa, &fixture);
    const name = try parse_modules.parse_module_export_name(gpa, &fixture.parser);
    const string = try parse_modules.parse_module_export_name(gpa, &fixture.parser);
    try expectEqualStrings("a", parse_modules.module_export_name_text(&fixture.parser, name));
    try expectEqualStrings("b c", parse_modules.module_export_name_text(&fixture.parser, string));
}

test "parse_export_declaration parses exported declarations" {
    const export_declaration = parse_modules.parse_export_declaration;
    try expect_parse("export var v = 1;", export_declaration,
        \\ExportNamedDeclaration
        \\  declaration: VariableDeclaration kind=var
        \\    declarations:
        \\      VariableDeclarator
        \\        id: Identifier v
        \\        init: Literal 1
        \\
    );
    try expect_parse("export async function af() {}", export_declaration,
        \\ExportNamedDeclaration
        \\  declaration: FunctionDeclaration async
        \\    id: Identifier af
        \\    body: BlockStatement
        \\
    );
    try expect_parse("export class K {}", export_declaration,
        \\ExportNamedDeclaration
        \\  declaration: ClassDeclaration
        \\    id: Identifier K
        \\    body: ClassBody
        \\
    );
    try expect_parse("export const [p, {q}] = r;", export_declaration,
        \\ExportNamedDeclaration
        \\  declaration: VariableDeclaration kind=const
        \\    declarations:
        \\      VariableDeclarator
        \\        id: ArrayPattern
        \\          elements:
        \\            Identifier p
        \\            ObjectPattern
        \\              properties:
        \\                Property shorthand kind=init
        \\                  key: Identifier q
        \\                  value: Identifier q
        \\        init: Identifier r
        \\
    );
    try expect_parse("export * from \"a\";", export_declaration,
        \\ExportAllDeclaration
        \\  source: Literal "a"
        \\
    );
    try expect_parse("export default 1;", export_declaration,
        \\ExportDefaultDeclaration
        \\  declaration: Literal 1
        \\
    );
    try expect_parse("export { } from \"a\"", export_declaration,
        \\ExportNamedDeclaration
        \\  source: Literal "a"
        \\
    );
}

test "parse_export_declaration erases an exported interface or type alias" {
    const export_declaration = parse_modules.parse_export_declaration;
    try expect_parse("export interface I { a: string }", export_declaration,
        \\EmptyStatement
        \\
    );
    try expect_parse("export type T = I | null;", export_declaration,
        \\EmptyStatement
        \\
    );
    try expect_parse("export declare function f(): void;", export_declaration,
        \\EmptyStatement
        \\
    );
    try expect_parse_error(
        "export type = 1;",
        export_declaration,
        1,
        8,
        "Expected a declaration, `default`, `{` or `*` after `export`.",
    );
}

test "parse_export_declaration erases an exported overload and reads an abstract class" {
    const export_declaration = parse_modules.parse_export_declaration;
    try expect_parse("export function f(a: string): void;", export_declaration,
        \\EmptyStatement
        \\
    );
    try expect_parse("export abstract class A {}", export_declaration,
        \\ExportNamedDeclaration
        \\  declaration: ClassDeclaration
        \\    id: Identifier A
        \\    body: ClassBody
        \\
    );
    try expect_parse("export default abstract class {}", export_declaration,
        \\ExportDefaultDeclaration
        \\  declaration: ClassDeclaration
        \\    body: ClassBody
        \\
    );
    try expect_module_ok("export function f(): void; export function f() {}");
    try expect_module_ok("export function g(): void;\nfunction g() {}");
    try expect_module_error(
        "export abstract\nclass A {}",
        1,
        8,
        "Expected a declaration, `default`, `{` or `*` after `export`.",
    );
}

test "parse_export_declaration exports each name a declaration binds" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "export let [a, b = function () { var c; }] = d;");
    defer deinit_fixture(gpa, &fixture);
    _ = try parse_modules.parse_export_declaration(gpa, &fixture.parser);
    try expect(!fixture.parser.scope_state.is_exporting);
    try expectEqual(@as(u32, 2), fixture.parser.scope_state.export_names.count());
    try expect_module_error(
        "export function f() {} export { f };",
        1,
        33,
        "The module already exports this name.",
    );
    try expect_module_error(
        "export class C {} export let C2, C;",
        1,
        34,
        "This name is already declared in this scope.",
    );
    try expect_module_error(
        "export var a; export { b as a };",
        1,
        29,
        "The module already exports this name.",
    );
}

test "parse_export_declaration refuses anything else after `export`" {
    const export_declaration = parse_modules.parse_export_declaration;
    try expect_parse_error(
        "export a;",
        export_declaration,
        1,
        8,
        "Expected a declaration, `default`, `{` or `*` after `export`.",
    );
    try expect_parse_error(
        "export async () => {};",
        export_declaration,
        1,
        8,
        "Expected a declaration, `default`, `{` or `*` after `export`.",
    );
    try expect_parse_error(
        "export function () {}",
        export_declaration,
        1,
        17,
        "A function declaration needs a name.",
    );
}

test "parse_export_all_declaration parses `*` with or without a name" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "export * as b from \"c\" with { type: \"json\" };");
    defer deinit_fixture(gpa, &fixture);
    const node = try parse_modules.parse_export_declaration(gpa, &fixture.parser);
    try expect_tree(&fixture, node,
        \\ExportAllDeclaration
        \\  exported: Identifier b
        \\  source: Literal "c"
        \\  attributes:
        \\    ImportAttribute
        \\      key: Identifier type
        \\      value: Literal "json"
        \\
    );
    try expectEqualStrings("c@1:20 type=json\n", fixture.requests.items);
    try expect_parse("export * as \"d e\" from \"f\"", parse_modules.parse_export_declaration,
        \\ExportAllDeclaration
        \\  exported: Literal "d e"
        \\  source: Literal "f"
        \\
    );
    try expect_module_error(
        "export * as a from \"b\"; export * as a from \"c\";",
        1,
        37,
        "The module already exports this name.",
    );
    try expect_module_error("export * a from \"b\";", 1, 10, "Expected `from` here.");
    try expect_module_ok("export * from \"b\"; export * from \"b\";");
}

test "parse_export_default_declaration parses a declaration or an expression" {
    const export_declaration = parse_modules.parse_export_declaration;
    try expect_parse("export default function () {}", export_declaration,
        \\ExportDefaultDeclaration
        \\  declaration: FunctionDeclaration
        \\    body: BlockStatement
        \\
    );
    try expect_parse("export default async function g() {}", export_declaration,
        \\ExportDefaultDeclaration
        \\  declaration: FunctionDeclaration async
        \\    id: Identifier g
        \\    body: BlockStatement
        \\
    );
    try expect_parse("export default class {}", export_declaration,
        \\ExportDefaultDeclaration
        \\  declaration: ClassDeclaration
        \\    body: ClassBody
        \\
    );
    try expect_parse("export default (1, 2);", export_declaration,
        \\ExportDefaultDeclaration
        \\  declaration: SequenceExpression
        \\    expressions:
        \\      Literal 1
        \\      Literal 2
        \\
    );
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "export default async\nfunction h() {}");
    defer deinit_fixture(gpa, &fixture);
    const node = try export_declaration(gpa, &fixture.parser);
    try expect_tree(&fixture, node,
        \\ExportDefaultDeclaration
        \\  declaration: Identifier async
        \\
    );
    try expect(parser_module.is_keyword(&fixture.parser, .function));
    try expect_module_error(
        "export default 1; export default 2;",
        1,
        26,
        "The module already exports this name.",
    );
    try expect_module_error(
        "export default 1; export { a as default }; var a;",
        1,
        33,
        "The module already exports this name.",
    );
    try expect_module_error(
        "export default function f() {} let f;",
        1,
        36,
        "This name is already declared in this scope.",
    );
    try expect_module_error("export default 1 2", 1, 18, "Expected `;` or a new line here.");
}

test "parse_export_named_specifiers parses local and re-exported names" {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "export { a, b as c, a as \"d e\", };");
    defer deinit_fixture(gpa, &fixture);
    const node = try parse_modules.parse_export_declaration(gpa, &fixture.parser);
    try expect_tree(&fixture, node,
        \\ExportNamedDeclaration
        \\  specifiers:
        \\    ExportSpecifier
        \\      local: Identifier a
        \\      exported: Identifier a
        \\    ExportSpecifier
        \\      local: Identifier b
        \\      exported: Identifier c
        \\    ExportSpecifier
        \\      local: Identifier a
        \\      exported: Literal "d e"
        \\
    );
    try expectEqual(@as(usize, 3), fixture.parser.scope_state.pending_exports.items.len);
    try expect_parse(
        "export { if as x, \"a b\" as default } from \"m\";",
        parse_modules.parse_export_declaration,
        \\ExportNamedDeclaration
        \\  specifiers:
        \\    ExportSpecifier
        \\      local: Identifier if
        \\      exported: Identifier x
        \\    ExportSpecifier
        \\      local: Literal "a b"
        \\      exported: Identifier default
        \\  source: Literal "m"
        \\
    );
    try expect_module_error("export { a b };", 1, 12, "Expected `,` or `}` here.");
    try expect_module_error("export { a, a };", 1, 13, "The module already exports this name.");
    try expect_module_error(
        "export { a } from \"m\" with { x: \"y\" } z",
        1,
        39,
        "Expected `;` or a new line here.",
    );
}

test "check_local_exports needs names the module declares" {
    try expect_module_ok("export { a, b as c }; let a; function b() {}");
    try expect_module_ok("import a from \"m\"; export { a };");
    try expect_module_ok("{ var a; } export { a };");
    try expect_module_error("export { a };", 1, 10, "The module exports a name it never declares.");
    try expect_module_error(
        "{ let a; } export { a };",
        1,
        21,
        "The module exports a name it never declares.",
    );
    try expect_module_error(
        "export { if };",
        1,
        10,
        "A reserved word cannot name a binding to export.",
    );
    try expect_module_error(
        "export { \\u0069f as x };",
        1,
        10,
        "A reserved word cannot name a binding to export.",
    );
    try expect_module_error(
        "export { \"a\" as b };",
        1,
        10,
        "A string can name an export's binding only in `export { } from`.",
    );
}

//
// Parses every module item of `source`, so checkAllAllocationFailures can fail each allocation
// the imports and exports make in turn.
//
fn parse_module_items(gpa: Allocator, source: []const u8) !void {
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    try parse_all_items(gpa, &fixture);
}

test "imports and exports free everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parse_module_items, .{
        \\import a, { b as c, "d" as e } from "f" with { type: "json" };
        \\import * as g from "h";
        \\export * as i from "j";
        \\export * from "k";
        \\export { a as l, m };
        \\export { n as "o" } from "p" with { q: "r" };
        \\export default class {}
        \\export let [s, t] = u;
        \\export function v() {}
        \\export interface w { x: m }
        \\export type y = w;
        \\import type { z } from "z";
        \\import { type z2, z3 } from "z";
        \\import { type z4 } from "z" with { type: "json" };
        \\export type { w as z5 } from "z" with { type: "json" };
        \\export { type w as z6, m as z7 };
        \\var m;
    });
}

//
// Where the `export` of the declarations the direct tests below parse would be, since those
// tests start the parser after it.
//
const export_location: SourceLocation = .{
    .line = 1,
    .column = 1,
};

//
// Calls parse_export_all_declaration at the current `*`, in the shape expect_parse takes.
//
fn parse_export_all_after_export(gpa: Allocator, parser: *Parser) !NodeIndex {
    return parse_modules.parse_export_all_declaration(gpa, parser, export_location);
}

//
// Calls parse_export_default_declaration at the current `default`, in the shape expect_parse
// takes.
//
fn parse_export_default_after_export(gpa: Allocator, parser: *Parser) !NodeIndex {
    return parse_modules.parse_export_default_declaration(gpa, parser, export_location);
}

//
// Calls parse_export_named_specifiers at the current `{`, in the shape expect_parse takes.
//
fn parse_export_named_after_export(gpa: Allocator, parser: *Parser) !NodeIndex {
    return parse_modules.parse_export_named_specifiers(gpa, parser, export_location);
}

test "parse_export_all_declaration called at `*` parses with and without a name" {
    try expect_parse("* from \"a\";", parse_export_all_after_export,
        \\ExportAllDeclaration
        \\  source: Literal "a"
        \\
    );
    try expect_parse("* as b from \"c\" with { type: \"json\" }", parse_export_all_after_export,
        \\ExportAllDeclaration
        \\  exported: Identifier b
        \\  source: Literal "c"
        \\  attributes:
        \\    ImportAttribute
        \\      key: Identifier type
        \\      value: Literal "json"
        \\
    );
    try expect_parse_error(
        "* as b \"c\";",
        parse_export_all_after_export,
        1,
        8,
        "Expected `from` here.",
    );
    try expect_parse_error(
        "* from \"a\" b",
        parse_export_all_after_export,
        1,
        12,
        "Expected `;` or a new line here.",
    );
}

test "parse_export_default_declaration called at `default` parses each kind of declaration" {
    try expect_parse("default function f() {}", parse_export_default_after_export,
        \\ExportDefaultDeclaration
        \\  declaration: FunctionDeclaration
        \\    id: Identifier f
        \\    body: BlockStatement
        \\
    );
    try expect_parse("default async function () {}", parse_export_default_after_export,
        \\ExportDefaultDeclaration
        \\  declaration: FunctionDeclaration async
        \\    body: BlockStatement
        \\
    );
    try expect_parse("default class C {}", parse_export_default_after_export,
        \\ExportDefaultDeclaration
        \\  declaration: ClassDeclaration
        \\    id: Identifier C
        \\    body: ClassBody
        \\
    );
    try expect_parse("default a = 1;", parse_export_default_after_export,
        \\ExportDefaultDeclaration
        \\  declaration: AssignmentExpression operator==
        \\    left: Identifier a
        \\    right: Literal 1
        \\
    );
    try expect_parse_error(
        "default 1 2",
        parse_export_default_after_export,
        1,
        11,
        "Expected `;` or a new line here.",
    );
}

test "parse_export_named_specifiers called at `{` parses local and re-exported names" {
    try expect_parse("{ };", parse_export_named_after_export,
        \\ExportNamedDeclaration
        \\
    );
    try expect_parse(
        "{ a as \"b\" } from \"m\" with { x: \"y\" };",
        parse_export_named_after_export,
        \\ExportNamedDeclaration
        \\  specifiers:
        \\    ExportSpecifier
        \\      local: Identifier a
        \\      exported: Literal "b"
        \\  source: Literal "m"
        \\  attributes:
        \\    ImportAttribute
        \\      key: Identifier x
        \\      value: Literal "y"
        \\
    );
    try expect_parse_error(
        "{ a b }",
        parse_export_named_after_export,
        1,
        5,
        "Expected `,` or `}` here.",
    );
    try expect_parse_error(
        "{ \"a\" }",
        parse_export_named_after_export,
        1,
        3,
        "A string can name an export's binding only in `export { } from`.",
    );
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, "{ a, b as c, }");
    defer deinit_fixture(gpa, &fixture);
    _ = try parse_export_named_after_export(gpa, &fixture.parser);
    try expectEqual(@as(usize, 2), fixture.parser.scope_state.pending_exports.items.len);
}

test "check_local_exports called on a list of specifiers notes or refuses each local name" {
    const gpa = std.testing.allocator;
    const cases = [_]struct {
        source: []const u8,
        message: ?[]const u8,
        column: u64,
        pending: usize,
    }{
        .{
            .source = "{ a, b as c, d } from \"m\"",
            .message = null,
            .column = 0,
            .pending = 3,
        },
        .{
            .source = "{ }         from \"m\"",
            .message = null,
            .column = 0,
            .pending = 0,
        },
        .{
            .source = "{ a, if as b } from \"m\"",
            .message = "A reserved word cannot name a binding to export.",
            .column = 6,
            .pending = 1,
        },
        .{
            .source = "{ \"s\" as b } from \"m\"",
            .message = "A string can name an export's binding only in `export { } from`.",
            .column = 3,
            .pending = 0,
        },
    };
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try init_fixture(gpa, &fixture, case.source);
        defer deinit_fixture(gpa, &fixture);

        const parser = &fixture.parser;
        const node = try parse_export_named_after_export(gpa, parser);
        try expectEqual(@as(usize, 0), parser.scope_state.pending_exports.items.len);
        const declaration = parser_module.node_pointer(parser, node).data.export_named_declaration;
        const result = parse_modules.check_local_exports(gpa, parser, declaration.specifiers);
        if (case.message) |message| {
            try expectError(error.InvalidSyntax, result);
            try expect_diagnostic(&fixture, 1, case.column, message);
        } else {
            try result;
        }
        try expectEqual(case.pending, parser.scope_state.pending_exports.items.len);
    }
}

//
// Parses every item of `source` and checks that their kinds are `expected`, joined with spaces.
//
fn expect_item_kinds(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var fixture: Fixture = undefined;
    try init_fixture(gpa, &fixture, source);
    defer deinit_fixture(gpa, &fixture);
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    while (try parser_module.parse_module_item(gpa, &fixture.parser)) |node| {
        if (writer.buffered().len > 0) {
            try writer.writeAll(" ");
        }
        try writer.writeAll(@tagName(syntax_tree.node_at(&fixture.tree, node).data));
        syntax_tree.clear_tree(&fixture.tree);
    }
    try expectEqualStrings(expected, writer.buffered());
}

test "parse_export_declaration exports an enum or a namespace and merges a second one" {
    try expect_item_kinds("export enum E { A }", "export_named_declaration");
    try expect_item_kinds("export const enum E { A }", "export_named_declaration");
    try expect_item_kinds("export namespace N { f(); }", "export_named_declaration");
    try expect_item_kinds("export namespace N { type T = 1; }", "empty_statement");
    try expect_item_kinds(
        "export enum E { A } export enum E { B = 2 }",
        "export_named_declaration expression_statement",
    );
    try expect_item_kinds(
        "export namespace N { f(); } export namespace N { g(); }",
        "export_named_declaration expression_statement",
    );
    try expect_module_ok("export enum E { A } E.A;");
    try expect_module_error(
        "export namespace\nN {}",
        1,
        8,
        "Expected a declaration, `default`, `{` or `*` after `export`.",
    );
}
