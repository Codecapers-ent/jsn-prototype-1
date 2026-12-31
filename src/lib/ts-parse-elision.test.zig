//
// Tests ts-parse-elision.zig: each test parses a whole module with the TypeScript parser, calls
// finish_module and checks which import aliases became empty statements and which import
// declarations finish_elision returned, against what the TypeScript compiler emits. The parse is
// also run under checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_elision = @import("ts-parse-elision.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Allocator = std.mem.Allocator;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const Diagnostic = diagnostic_module.Diagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const Parser = parser_module.Parser;
const NodeIndex = syntax_tree.NodeIndex;
const Tree = syntax_tree.Tree;
const Tokenizer = tokenizer_module.Tokenizer;

//
// A parser reading a source in memory five bytes at a time, with the stream, tokenizer, tree and
// diagnostic it uses. It must not move once set up.
//
const TestParser = struct {
    buffer: [8]u8,
    chunked_reader: ChunkedReader,
    tokenizer: Tokenizer,
    tree: Tree,
    diagnostic: Diagnostic,
    parser: Parser,
};

//
// Takes no note of a module request, as the parser's listener in these tests.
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
// Sets up `test_parser` to read `source`, at its first token. The caller frees it with
// deinit_test_parser.
//
fn init_test_parser(gpa: Allocator, test_parser: *TestParser, source: []const u8) !void {
    chunked_reader_module.init_chunked_reader(
        &test_parser.chunked_reader,
        source,
        &test_parser.buffer,
        .{
            .chunk_size = 5,
        },
    );
    tokenizer_module.init_tokenizer(&test_parser.tokenizer, &test_parser.chunked_reader.interface);
    errdefer tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);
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
            .on_module_request = ignore_module_request,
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
// Parses the module `source`, finishes it and writes into `buffer` one letter for each
// top-level item, `e` for an empty statement and `k` for any other, then `|` and how many import
// declarations finish_elision returned. Returns the text.
//
fn elide_source(gpa: Allocator, source: []const u8, buffer: []u8) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    var items: std.ArrayList(NodeIndex) = .empty;
    defer items.deinit(gpa);
    while (try parser_module.parse_module_item(gpa, parser)) |item| {
        try items.append(gpa, item);
    }
    const erasable = try parser_module.finish_module(gpa, parser);
    var writer: std.Io.Writer = .fixed(buffer);
    for (items.items) |item| {
        const data = syntax_tree.node_at(&test_parser.tree, item).data;
        try writer.writeByte(if (data == .empty_statement) 'e' else 'k');
    }
    try writer.print("|{d}", .{erasable.len});
    return writer.buffered();
}

//
// Checks that elide_source gives `expected` for `source`.
//
fn expect_elided(source: []const u8, expected: []const u8) !void {
    var buffer: [256]u8 = undefined;
    try expectEqualStrings(expected, try elide_source(std.testing.allocator, source, &buffer));
}

test "finish_elision leaves out an alias nothing reads in a module and keeps a read one" {
    try expect_elided("import a = A; export {};", "ek|0");
    try expect_elided("import a = A; a.f(); export {};", "kkk|0");
    try expect_elided("import a = A; let x: a.T; export {};", "ekk|0");
    try expect_elided("import a = A; let v = { a }; export {};", "kkk|0");
}

test "finish_elision follows an alias read through another alias" {
    try expect_elided("import a = A; import b = a.B; b; export {};", "kkkk|0");
    try expect_elided("import a = A; import b = a.B; export {};", "eek|0");
}

test "finish_elision resolves a read name to the innermost declaration" {
    try expect_elided("import a = A; function f(a) { return a; } export {};", "ekk|0");
    try expect_elided("function f() { return a; } import a = A; export {};", "kkk|0");
}

test "finish_elision keeps an alias of a value at the top level of a file that is no module" {
    try expect_elided("import a = A;", "k|0");
    try expect_elided("interface A {} import a = A;", "ek|0");
    try expect_elided("namespace N { type T = 1; } import a = N;", "ee|0");
}

test "finish_elision keeps an exported alias of a value and leaves out one of a type" {
    try expect_elided("namespace q { export const Q = {}; } namespace r { export import Q = q.Q; }", "kk|0");
    try expect_elided("namespace a { export type A = 1; } namespace b { export import A = a.A; }", "ek|0");
    try expect_elided("export import a = A;", "k|0");
    try expect_elided("interface A {} export import a = A;", "ek|0");
    try expect_elided("namespace Q { export const C = 1; } import a = Q.I;", "ke|0");
    try expect_elided("namespace Q { export const C = 1; } import a = Q.C;", "kk|0");
}

test "finish_elision returns an import none of whose bindings is read as a value" {
    try expect_elided("import { X } from \"m\"; let v: X;", "kk|1");
    try expect_elided("import { X, Y } from \"m\"; Y;", "kk|0");
    try expect_elided("import X from \"m\"; export { X };", "kk|0");
    try expect_elided("import * as X from \"m\"; new X.C();", "kk|0");
    try expect_elided("import \"m\";", "k|0");
}

test "resolve_name tells aliases, import bindings, other names and unknown names apart" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "import { i } from \"m\"; import a = A; let v = 1;");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    while (try parser_module.parse_module_item(gpa, parser)) |_| {}
    try expect(parse_elision.resolve_name(parser, "a") == .alias);
    try expect(parse_elision.resolve_name(parser, "i") == .import_binding);
    try expect(parse_elision.resolve_name(parser, "v") == .other);
    try expect(parse_elision.resolve_name(parser, "w") == .unresolved);
}

test "is_value_target counts a namespace of types and a member it lacks as no value" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "namespace T { type A = 1; } namespace V { export var a = 1; } interface I {}",
    );
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    while (try parser_module.parse_module_item(gpa, parser)) |_| {}
    try expect(!parse_elision.is_value_target(parser, "T", .unresolved, null));
    try expect(parse_elision.is_value_target(parser, "U", .unresolved, null));
    try expect(parse_elision.is_value_target(parser, "I", .unresolved, null));
    try expect(parse_elision.is_value_target(parser, "V", .other, null));
    try expect(parse_elision.is_value_target(parser, "V", .other, "a"));
    try expect(!parse_elision.is_value_target(parser, "V", .other, "b"));
    try expect(parse_elision.is_value_target(parser, "X", .{ .import_binding = 0 }, null));
}

test "end_scope ends the aliases and type names of the scope that ends" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    try parse_scopes.enter_scope(gpa, parser, .function);
    try parse_elision.note_type_name(gpa, parser, "T");
    const index = try parse_elision.note_alias(gpa, parser, "a", "A", .unresolved, null, false);
    try expectEqual(@as(?u32, 1), parse_elision.type_name_depth(&parser.elision, "T"));
    try parse_scopes.exit_scope(gpa, parser);
    try expect(!parser.elision.aliases.items[index].is_live);
    try expectEqual(@as(?u32, null), parse_elision.type_name_depth(&parser.elision, "T"));
}

test "is_alias_emitted follows TypeScript's shouldEmitImportEqualsDeclaration" {
    var state: parse_elision.ElisionState = .{};
    const name: parse_elision.KeptName = .{ .offset = 0, .length = 0 };
    var alias: parse_elision.AliasRecord = .{
        .name = name,
        .depth = 1,
        .is_exported = false,
        .target = .unresolved,
        .target_is_value = true,
    };
    try expect(!parse_elision.is_alias_emitted(&state, alias));
    alias.is_exported = true;
    try expect(parse_elision.is_alias_emitted(&state, alias));
    alias.target_is_value = false;
    try expect(!parse_elision.is_alias_emitted(&state, alias));
    alias.is_referenced = true;
    try expect(parse_elision.is_alias_emitted(&state, alias));
    alias = .{ .name = name, .depth = 0, .is_exported = false, .target = .other, .target_is_value = true };
    try expect(parse_elision.is_alias_emitted(&state, alias));
    state.has_module_syntax = true;
    try expect(!parse_elision.is_alias_emitted(&state, alias));
}

//
// Parses a module with aliases, imports and references under `gpa`, for the allocation failure
// test.
//
fn elide_with_allocator(gpa: Allocator) !void {
    var buffer: [256]u8 = undefined;
    _ = try elide_source(
        gpa,
        "import { X } from \"m\"; import a = A; namespace N { import b = a.B; export import c = b; } " ++
            "function f() { return d; } import d = D; interface I {} export { X };",
        &buffer,
    );
}

test "ts-parse-elision.zig frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, elide_with_allocator, .{});
}
