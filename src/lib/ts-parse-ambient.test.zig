//
// Tests ts-parse-ambient.zig: each function is called directly on a parser reading a short
// source, with the current token where the function expects it, and checked to move past the
// declaration, declare no name and tell the module request listener nothing. Each error case
// checks the line, column and message of the diagnostic. The rules are also run under
// checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("ts-parser.zig");
const parse_ambient = @import("ts-parse-ambient.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const Parser = parser_module.Parser;
const Tree = syntax_tree.Tree;
const Tokenizer = tokenizer_module.Tokenizer;

//
// A parser reading a source in memory three bytes at a time, with the stream, tokenizer, tree and
// diagnostic it uses, so a test can set one up in two lines. It must not move once set up.
//
const TestParser = struct {
    buffer: [8]u8,
    request_count: u32,
    chunked_reader: ChunkedReader,
    tokenizer: Tokenizer,
    tree: Tree,
    diagnostic: Diagnostic,
    parser: Parser,
};

//
// Counts a module request, as the parser's listener in these tests, which expect none.
//
fn count_module_request(
    context: *anyopaque,
    gpa: Allocator,
    specifier: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
    location: SourceLocation,
) Allocator.Error!void {
    _ = attributes;
    const test_parser: *TestParser = @ptrCast(@alignCast(context));
    test_parser.request_count += 1;
    _ = gpa;
    _ = specifier;
    _ = location;
}

//
// Sets up `test_parser` to read `source`, at its first token. The caller frees it with
// deinit_test_parser.
//
fn init_test_parser(gpa: Allocator, test_parser: *TestParser, source: []const u8) !void {
    chunked_reader_module.init_chunked_reader(
        &test_parser.chunked_reader,
        source,
        &test_parser.buffer,
        .{
            .chunk_size = 3,
        },
    );
    tokenizer_module.init_tokenizer(&test_parser.tokenizer, &test_parser.chunked_reader.interface);
    errdefer tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);
    test_parser.request_count = 0;
    syntax_tree.init_tree(&test_parser.tree);
    errdefer syntax_tree.deinit_tree(gpa, &test_parser.tree);
    test_parser.diagnostic = .{
        .location = .{
            .line = 1,
            .column = 1,
        },
        .message = "",
    };
    try parser_module.init_parser(
        gpa,
        &test_parser.parser,
        &test_parser.tokenizer,
        &test_parser.tree,
        &test_parser.diagnostic,
        .{
            .context = test_parser,
            .on_module_request = count_module_request,
        },
    );
}

//
// Frees what init_test_parser set up.
//
fn deinit_test_parser(gpa: Allocator, test_parser: *TestParser) void {
    parser_module.deinit_parser(gpa, &test_parser.parser);
    syntax_tree.deinit_tree(gpa, &test_parser.tree);
    tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);
}

//
// Calls `function`, as function(gpa, parser), on `source` and checks that it moves past the
// declaration to a current token of `kind` at `line` and `column`, requests no module and
// declares none of the names `a`, `B` and `N` that the cases use.
//
fn expect_erased(
    source: []const u8,
    comptime function: anytype,
    kind: tokenizer_module.Token.Kind,
    line: u64,
    column: u64,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    _ = try function(gpa, &test_parser.parser);
    try expectEqual(kind, test_parser.parser.current.kind);
    try expectEqual(line, test_parser.parser.current.location.line);
    try expectEqual(column, test_parser.parser.current.location.column);
    try expectEqual(0, test_parser.request_count);
    for ([_][]const u8{ "a", "B", "N" }) |name| {
        try expect(!parse_scopes.is_module_name(&test_parser.parser, name));
    }
}

//
// Calls `function`, as function(gpa, parser), on `source` and checks that it fails with
// `message` at `line` and `column`.
//
fn expect_type_error(
    source: []const u8,
    comptime function: anytype,
    line: u64,
    column: u64,
    message: []const u8,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try expectError(error.InvalidSyntax, function(gpa, &test_parser.parser));
    try expectEqual(line, test_parser.diagnostic.location.line);
    try expectEqual(column, test_parser.diagnostic.location.column);
    try expectEqualStrings(message, test_parser.diagnostic.message);
}


//
// Sets up a parser on `source` and checks is_ambient_declaration_start on its first token.
//
fn expect_start(source: []const u8, expected: bool) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    try expectEqual(expected, try parse_ambient.is_ambient_declaration_start(gpa, parser));
}

//
// Sets up a parser on `source` and checks is_declaration_word on its first token.
//
fn expect_word(source: []const u8, expected: bool) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    try expectEqual(expected, parse_ambient.is_declaration_word(&test_parser.parser.current));
}

//
// Calls __parse_ambient_module_element_export on `source` and checks that it returns
// `expected` with the current token at `column` on line 1.
//
fn expect_export(source: []const u8, expected: bool, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    try expectEqual(expected, try parse_ambient.__parse_ambient_module_element_export(gpa, parser));
    try expectEqual(column, parser.current.location.column);
    try expectEqual(0, test_parser.request_count);
}

//
// Calls __parse_ambient_module_element_export, for expect_type_error.
//
fn parse_export_only(gpa: Allocator, parser: *Parser) parser_module.ParseError!void {
    _ = try parse_ambient.__parse_ambient_module_element_export(gpa, parser);
}

//
// Parses `source` as an ambient declaration with the allocator under test, for
// checkAllAllocationFailures.
//
fn parse_declaration_with_allocator(gpa: Allocator, source: []const u8) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    _ = try parse_ambient.parse_ambient_declaration(gpa, &test_parser.parser);
}

//
// Calls `function`, as function(gpa, parser), on `source` and checks that it returns `expected`,
// whether the declaration declares a value, and reads all of `source`.
//
fn expect_value(source: []const u8, comptime function: anytype, expected: bool) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try expectEqual(expected, try function(gpa, &test_parser.parser));
    try expectEqual(.end_of_file, test_parser.parser.current.kind);
}

test "is_ambient_declaration_start needs `declare` and a declaration word on its line" {
    try expect_start("declare var a", true);
    try expect_start("declare global {}", true);
    try expect_start("declare = 1", false);
    try expect_start("declare\nvar a", false);
    try expect_start("declare a", false);
    try expect_start("d\\u0065clare var a", false);
    try expect_start("declared var a", false);
}

test "is_declaration_word accepts the words that can follow `declare`" {
    try expect_word("var", true);
    try expect_word("namespace", true);
    try expect_word("global", true);
    try expect_word("abstract", true);
    try expect_word("v\\u0061r", false);
    try expect_word("async", false);
    try expect_word("{   ", false);
}

test "parse_ambient_declaration reads `declare` and a declaration" {
    const function = parse_ambient.parse_ambient_declaration;
    try expect_erased("declare const a: number;", function, .end_of_file, 1, 25);
    try expect_erased("declare function a(): void\nx", function, .identifier, 2, 1);
    try expect_type_error("declare x", function, 1, 9, "Expected a declaration here.");
}

test "parse_ambient_element reads each kind of declaration" {
    const function = parse_ambient.parse_ambient_element;
    try expect_erased("var a;", function, .end_of_file, 1, 7);
    try expect_erased("const enum B { C }", function, .end_of_file, 1, 19);
    try expect_erased("const a = 1;", function, .end_of_file, 1, 13);
    try expect_erased("class B { m(): void; }", function, .end_of_file, 1, 23);
    try expect_erased("abstract class B {}", function, .end_of_file, 1, 20);
    try expect_erased("enum B { C }", function, .end_of_file, 1, 13);
    try expect_erased("namespace N {}", function, .end_of_file, 1, 15);
    try expect_erased("module \"m\";", function, .end_of_file, 1, 12);
    try expect_erased("global { var a: 1 }", function, .end_of_file, 1, 20);
    try expect_erased("interface B {}", function, .end_of_file, 1, 15);
    try expect_erased("type B = 1;", function, .end_of_file, 1, 12);
    try expect_type_error("type = 1", function, 1, 1, "Expected a declaration here.");
    try expect_type_error("(a)", function, 1, 1, "Expected a declaration here.");
}

test "parse_ambient_declaration and parse_ambient_element say whether a value is declared" {
    const declaration = parse_ambient.parse_ambient_declaration;
    try expect_value("declare var a;", declaration, true);
    try expect_value("declare interface B {}", declaration, false);
    const function = parse_ambient.parse_ambient_element;
    try expect_value("let a;", function, true);
    try expect_value("const a: 1;", function, true);
    try expect_value("const enum B { C }", function, true);
    try expect_value("function a(): void;", function, true);
    try expect_value("class B {}", function, true);
    try expect_value("abstract class B {}", function, true);
    try expect_value("enum B { C }", function, true);
    try expect_value("namespace N { var a: 1 }", function, true);
    try expect_value("namespace N { interface B {} }", function, false);
    try expect_value("module \"m\";", function, false);
    try expect_value("global { var a: 1 }", function, true);
    try expect_value("global { type B = 1; }", function, false);
    try expect_value("interface B {}", function, false);
    try expect_value("type B = 1;", function, false);
}

test "the ambient module rules say whether their body declares a value" {
    const declaration = parse_ambient.parse_ambient_module_declaration;
    try expect_value("namespace N.O { function a(): void }", declaration, true);
    try expect_value("namespace N {}", declaration, false);
    try expect_value("module \"m\" { var a: 1 }", declaration, true);
    try expect_value("module \"m\"", declaration, false);
    const body = parse_ambient.parse_ambient_module_body;
    try expect_value("{ ; interface B {} class B {} }", body, true);
    try expect_value("{ ; type B = 1; }", body, false);
    const element = parse_ambient.parse_ambient_module_element;
    try expect_value("import \"m\";", element, false);
    try expect_value("export { a };", element, false);
    try expect_value("export declare var a;", element, true);
    try expect_value("export namespace N { export type B = 1; }", element, false);
}

test "parse_ambient_variable_declaration reads names, types and literal initializers" {
    const function = parse_ambient.parse_ambient_variable_declaration;
    try expect_erased("let a: string, b, c = -1n;", function, .end_of_file, 1, 27);
    try expect_erased("const a = \"x\"\nb", function, .identifier, 2, 1);
    try expect_type_error("var a = b;", function, 1, 9, "Expected a number here.");
    try expect_erased("var [a], { b }: T;", function, .end_of_file, 1, 19);
    try expect_type_error("var [a] = b;", function, 1, 11, "Expected a number here.");
    try expect_type_error("var (a);", function, 1, 5, "Expected a name here.");
    try expect_type_error("var a b", function, 1, 7, "Expected `;` or a new line here.");
}

test "parse_ambient_binding_target reads a name or a binding pattern" {
    const function = parse_ambient.parse_ambient_binding_target;
    try expect_erased("a: T", function, .colon, 1, 2);
    try expect_erased("[a, [B]] = 1", function, .equal, 1, 10);
    try expect_erased("{ a, b: { N } };", function, .semicolon, 1, 16);
    try expect_type_error("class", function, 1, 1, "This reserved word cannot name a declaration.");
}

test "parse_ambient_array_pattern reads elements, holes and a rest element" {
    const function = parse_ambient.parse_ambient_array_pattern;
    try expect_erased("[];", function, .semicolon, 1, 3);
    try expect_erased("[, a, , ...B,];", function, .semicolon, 1, 15);
    try expect_erased("[{ a }, [N]]\nb", function, .identifier, 2, 1);
    try expect_type_error("[a b]", function, 1, 4, "Expected `,` or `]` here.");
    try expect_type_error("[a", function, 1, 3, "Expected `,` or `]` here.");
    try expect_type_error("[...1]", function, 1, 5, "Expected a name here.");
}

test "parse_ambient_object_pattern reads properties and a rest property" {
    const function = parse_ambient.parse_ambient_object_pattern;
    try expect_erased("{};", function, .semicolon, 1, 3);
    try expect_erased("{ a, B: [N], ...c, };", function, .semicolon, 1, 21);
    try expect_erased("{ \"x\": a, 1: { B } }\nb", function, .identifier, 2, 1);
    try expect_type_error("{ a b }", function, 1, 5, "Expected `,` or `}` here.");
    try expect_type_error("{ ...[a] }", function, 1, 6, "Expected a name here.");
    try expect_type_error("{ a", function, 1, 4, "Expected `,` or `}` here.");
}

test "__parse_ambient_object_pattern_property reads a name alone or a name and a target" {
    const function = parse_ambient.__parse_ambient_object_pattern_property;
    try expect_erased("a }", function, .right_brace, 1, 3);
    try expect_erased("a: [B] }", function, .right_brace, 1, 8);
    try expect_erased("1: N,", function, .comma, 1, 5);
    try expect_type_error("[a]: b", function, 1, 1, "Expected a property name here.");
    try expect_type_error("\"x\" }", function, 1, 1, "Expected a name here.");
    try expect_type_error(
        "class }",
        function,
        1,
        1,
        "This reserved word cannot name a declaration.",
    );
    try expect_type_error("a: 1", function, 1, 4, "Expected a name here.");
}

test "__parse_ambient_name reads a name that is no reserved word" {
    const function = parse_ambient.__parse_ambient_name;
    try expect_erased("type;", function, .semicolon, 1, 5);
    try expect_type_error("class", function, 1, 1, "This reserved word cannot name a declaration.");
    try expect_type_error("1   ", function, 1, 1, "Expected a name here.");
}

test "parse_ambient_function_declaration reads a signature with no body" {
    const function = parse_ambient.parse_ambient_function_declaration;
    try expect_erased("function a<T>(x: T, ...y: T[]): T;", function, .end_of_file, 1, 35);
    try expect_erased("function a(x): x is B\n1", function, .numeric_literal, 2, 1);
    try expect_type_error("function a;", function, 1, 11, "Expected `(` here.");
    try expect_type_error(
        "function a() {}",
        function,
        1,
        14,
        "An ambient function cannot have a body.",
    );
    try expect_type_error("function () {}", function, 1, 10, "Expected a name here.");
}

test "parse_ambient_class_declaration reads a class without declaring its name" {
    const function = parse_ambient.parse_ambient_class_declaration;
    try expect_erased(
        "class B<T> extends a<T> implements C { x: T; constructor(); [k: string]: T }",
        function,
        .end_of_file,
        1,
        77,
    );
    try expect_erased("abstract class B { abstract m(): void }", function, .end_of_file, 1, 40);
    try expect_type_error("abstract B", function, 1, 10, "Expected `class` here.");
    try expect_type_error("class {}", function, 1, 7, "A class declaration needs a name.");
}

test "parse_ambient_enum_declaration reads members with and without initializers" {
    const function = parse_ambient.parse_ambient_enum_declaration;
    try expect_erased("enum B { C, \"D\" = 1 << 2, E, }", function, .end_of_file, 1, 31);
    try expect_erased("const enum B {}", function, .end_of_file, 1, 16);
    try expect_type_error("enum B C", function, 1, 8, "Expected `{` here.");
    try expect_type_error("enum B { 1 }", function, 1, 10, "Expected an enum member here.");
    try expect_type_error("enum B { C D }", function, 1, 12, "Expected `,` or `}` here.");
}

test "parse_ambient_module_declaration reads a dotted name or a string and a body" {
    const function = parse_ambient.parse_ambient_module_declaration;
    try expect_erased("namespace N.O.P { }", function, .end_of_file, 1, 20);
    try expect_erased("module \"m\" { export = a; }", function, .end_of_file, 1, 27);
    try expect_erased("module \"m\"\nx", function, .identifier, 2, 1);
    try expect_type_error("namespace \"m\" {}", function, 1, 11, "Expected a name here.");
    try expect_type_error("namespace N. {}", function, 1, 14, "Expected a name here.");
    try expect_type_error("namespace N;", function, 1, 12, "Expected `{` here.");
}

test "parse_ambient_module_body reads elements between braces" {
    const function = parse_ambient.parse_ambient_module_body;
    try expect_erased("{ ; var a; ; function b(): void }", function, .end_of_file, 1, 34);
    try expect_type_error("{ var a;", function, 1, 9, "Expected `}` here.");
    try expect_type_error("var a", function, 1, 1, "Expected `{` here.");
}

test "parse_ambient_module_element reads imports, exports and declarations" {
    const function = parse_ambient.parse_ambient_module_element;
    try expect_erased("import \"m\";", function, .end_of_file, 1, 12);
    try expect_erased("export var a;", function, .end_of_file, 1, 14);
    try expect_erased("export declare function a(): void;", function, .end_of_file, 1, 35);
    try expect_erased("declare class B {}", function, .end_of_file, 1, 19);
    try expect_erased("export default class B {}", function, .end_of_file, 1, 26);
    try expect_erased("export { a } from \"m\";", function, .end_of_file, 1, 23);
    try expect_erased("export namespace N { export const a: 1 }", function, .end_of_file, 1, 41);
    try expect_type_error("export (a)", function, 1, 8, "Expected a declaration here.");
}

test "__parse_ambient_module_element_export reads what is no declaration" {
    try expect_export("= a.b;", true, 7);
    try expect_export("{ a, b as c };", true, 15);
    try expect_export("* as N from \"m\";", true, 17);
    try expect_export("as namespace N;", true, 16);
    try expect_export("default a;", true, 11);
    try expect_export("default function a(): void;", false, 9);
    try expect_export("default class B {}", false, 9);
    try expect_export("default abstract class B {}", false, 9);
    try expect_export("default interface B {}", false, 9);
    try expect_export("var a;", false, 1);
    const function = parse_export_only;
    try expect_type_error("as N;", function, 1, 4, "Expected `namespace` here.");
    try expect_type_error("= 1;", function, 1, 3, "Expected a type here.");
}

test "parse_ambient_import reads each kind of import and requests no module" {
    const function = parse_ambient.parse_ambient_import;
    try expect_erased("import \"m\"\nx", function, .identifier, 2, 1);
    try expect_erased("import a = require(\"m\");", function, .end_of_file, 1, 25);
    try expect_erased("import a = B.C;", function, .end_of_file, 1, 16);
    try expect_erased("import { a } from \"m\";", function, .end_of_file, 1, 23);
    try expect_erased("import * as a from \"m\";", function, .end_of_file, 1, 24);
    try expect_type_error("import a = require(\"m\";", function, 1, 23, "Expected `)` here.");
    try expect_type_error("import a b", function, 1, 10, "Expected `from` here.");
}

test "__parse_ambient_import_target reads `require` and a string, or a name" {
    const function = parse_ambient.__parse_ambient_import_target;
    try expect_erased("require(\"m\");", function, .semicolon, 1, 13);
    try expect_erased("require.a;", function, .semicolon, 1, 10);
    try expect_erased("A.B.C;", function, .semicolon, 1, 6);
    try expect_type_error(
        "require(m)",
        function,
        1,
        9,
        "Expected the module's path as a string here.",
    );
}

test "ts-parse-ambient.zig frees everything when memory runs out" {
    const gpa = std.testing.allocator;
    try std.testing.checkAllAllocationFailures(gpa, parse_declaration_with_allocator, .{
        "declare module \"m\" { import a = require(\"n\"); export = a;" ++
            " export class B<T> extends a<T> { m(): T; [k: string]: T }" ++
            " export namespace N.O { function f(x?: T): x is T; let y: 1 }" ++
            " export default interface I {} const enum E { A = 1 << 2 }" ++
            " let [p, , ...q], { r, s: [t], ...u }: any; }",
    });
}
