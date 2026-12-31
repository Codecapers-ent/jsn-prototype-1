//
// Tests ts-parse-functions.zig: each function is called directly on a parser reading a short
// source, with the current token where the function expects it, and the tree it builds is
// compared, in a compact text form, with the tree acorn builds for the same source. Each error
// case checks the line and column the diagnostic points at. Functions that allocate are also run
// under checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("ts-parser.zig");
const parse_functions = @import("ts-parse-functions.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const parse_statements = @import("ts-parse-statements.zig");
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
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const StringReference = syntax_tree.StringReference;
const Tree = syntax_tree.Tree;
const Tokenizer = tokenizer_module.Tokenizer;

//
// A parser reading a source in memory three bytes at a time, with the stream, tokenizer, tree and
// diagnostic it uses, so a test can set one up in two lines. It must not move once set up.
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
            .chunk_size = 3,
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
// Moves the test parser past `count` tokens.
//
fn skip_tokens(gpa: Allocator, test_parser: *TestParser, count: u32) !void {
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        try parser_module.advance(gpa, &test_parser.parser);
    }
}

//
// Writes the node at `index` and its children in a compact form: the node type, then its fields
// in braces, a list in square brackets, a name or value after a colon and a flag as its name.
//
fn dump_node(
    writer: *std.Io.Writer,
    tree: *const Tree,
    index: NodeIndex,
) std.Io.Writer.Error!void {
    const node = syntax_tree.node_at(tree, index);
    switch (node.data) {
        inline else => |payload, tag| {
            try writer.writeAll(@tagName(tag));
            try dump_value(writer, tree, payload);
        },
    }
}

//
// Writes `value`, a node's data or a field of it, for dump_node.
//
fn dump_value(
    writer: *std.Io.Writer,
    tree: *const Tree,
    value: anytype,
) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    if (T == void) {
        return;
    }
    if (T == NodeIndex) {
        try writer.writeAll("(");
        try dump_node(writer, tree, value);
        try writer.writeAll(")");
        return;
    }
    if (T == ?NodeIndex) {
        if (value) |child| {
            try dump_value(writer, tree, child);
        }
        return;
    }
    if (T == NodeList) {
        try writer.writeAll("[");
        for (syntax_tree.node_list_items(tree, value), 0..) |item, position| {
            if (position > 0) {
                try writer.writeAll(" ");
            }
            try dump_node(writer, tree, item);
        }
        try writer.writeAll("]");
        return;
    }
    if (T == StringReference) {
        try writer.print(":{s}", .{syntax_tree.string_bytes(tree, value)});
        return;
    }
    if (T == bool) {
        try writer.print(":{}", .{value});
        return;
    }
    const info = @typeInfo(T).@"struct";
    try writer.writeAll("{");
    inline for (info.fields) |field| {
        // The byte offsets of the source text are no nodes.
        if (comptime std.mem.startsWith(u8, field.name, "source_")) {
            continue;
        }
        try dump_field(writer, tree, field.name, @field(value, field.name));
    }
    try writer.writeAll(" }");
}

//
// Writes the field `name` of a node's data, holding `value`, for dump_value: a child node or list
// after `name=`, a set flag as its name, a name after `name:` and an enum after `name=`. A
// missing child, a flag that is not set and a location write nothing.
//
fn dump_field(
    writer: *std.Io.Writer,
    tree: *const Tree,
    name: []const u8,
    value: anytype,
) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    if (T == NodeIndex) {
        try writer.print(" {s}=", .{name});
        try dump_node(writer, tree, value);
        return;
    }
    if (T == ?NodeIndex) {
        if (value) |child| {
            try writer.print(" {s}=", .{name});
            try dump_node(writer, tree, child);
        }
        return;
    }
    if (T == NodeList) {
        try writer.print(" {s}=", .{name});
        try dump_value(writer, tree, value);
        return;
    }
    if (T == bool) {
        if (value) {
            try writer.print(" {s}", .{name});
        }
        return;
    }
    if (T == StringReference) {
        try writer.print(" {s}:{s}", .{ name, syntax_tree.string_bytes(tree, value) });
        return;
    }
    if (T == ?StringReference) {
        if (value) |reference| {
            try writer.print(" {s}:{s}", .{ name, syntax_tree.string_bytes(tree, reference) });
        }
        return;
    }
    if (@typeInfo(T) == .@"enum") {
        try writer.print(" {s}={s}", .{ name, @tagName(value) });
    }
}

//
// Checks that the node at `index` dumps as `expected`.
//
fn expect_tree(test_parser: *TestParser, index: NodeIndex, expected: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try dump_node(&writer, &test_parser.tree, index);
    try expectEqualStrings(expected, writer.buffered());
}

//
// Checks that the diagnostic points at `line` and `column`.
//
fn expect_location(test_parser: *const TestParser, line: u64, column: u64) !void {
    try expectEqual(line, test_parser.diagnostic.location.line);
    try expectEqual(column, test_parser.diagnostic.location.column);
}

//
// Parses `source`, which starts with `function` or `async function`, with parse_function as a
// `kind` and returns the dump of its node in `buffer`.
//
fn parse_function_source(
    gpa: Allocator,
    source: []const u8,
    kind: parse_functions.FunctionKind,
    buffer: []u8,
) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const location = parser.current.location;
    var is_async = false;
    if (parser_module.is_keyword(parser, .async)) {
        try parser_module.advance(gpa, parser);
        is_async = true;
    }
    const node = try parse_functions.parse_function(gpa, parser, kind, is_async, location);
    try expectEqual(.end_of_file, parser.current.kind);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_node(&writer, &test_parser.tree, node);
    return writer.buffered();
}

//
// Parses `source` with parse_function as a `kind` and checks that it fails at `line` and
// `column`.
//
fn expect_function_error(
    source: []const u8,
    kind: parse_functions.FunctionKind,
    line: u64,
    column: u64,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const location = parser.current.location;
    var is_async = false;
    if (parser_module.is_keyword(parser, .async)) {
        try parser_module.advance(gpa, parser);
        is_async = true;
    }
    const result = parse_functions.parse_function(gpa, parser, kind, is_async, location);
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, line, column);
}

test "parse_function reads declarations, expressions and exported default functions" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "function_declaration{ id=identifier:f params=[identifier:a identifier:b]" ++
            " body=block_statement[return_statement(identifier:a)] }",
        try parse_function_source(gpa, "function f(a, b) { return a }", .declaration, &buffer),
    );
    try expectEqualStrings(
        "function_expression{ params=[] body=block_statement[] }",
        try parse_function_source(gpa, "function () {}", .expression, &buffer),
    );
    try expectEqualStrings(
        "function_expression{ id=identifier:g params=[] body=block_statement[] is_generator }",
        try parse_function_source(gpa, "function* g() {}", .expression, &buffer),
    );
    try expectEqualStrings(
        "function_declaration{ params=[] body=block_statement[] is_async }",
        try parse_function_source(gpa, "async function () {}", .export_default, &buffer),
    );
    try expectEqualStrings(
        "function_declaration{ id=identifier:h params=[] body=block_statement[] is_async" ++
            " is_generator }",
        try parse_function_source(gpa, "async function* h() {}", .export_default, &buffer),
    );
}

test "parse_function erases type parameters" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "function_declaration{ id=identifier:f params=[identifier:a] body=block_statement[" ++
            "return_statement(identifier:a)] }",
        try parse_function_source(
            gpa,
            "function f<T extends object, U = T>(a: T): U { return a }",
            .declaration,
            &buffer,
        ),
    );
    try expectEqualStrings(
        "function_expression{ params=[] body=block_statement[] is_generator }",
        try parse_function_source(gpa, "function*<const T>() {}", .expression, &buffer),
    );
    try expect_function_error("function f<>() {}", .declaration, 1, 12);
    try expect_function_error("function f<T> {}", .declaration, 1, 15);
}

test "parse_function erases an overload signature of a declaration" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "empty_statement",
        try parse_function_source(gpa, "function f(a: string): void;", .declaration, &buffer),
    );
    try expectEqualStrings(
        "empty_statement",
        try parse_function_source(gpa, "function f<T>(a: T): T", .declaration, &buffer),
    );
    try expectEqualStrings(
        "empty_statement",
        try parse_function_source(gpa, "async function f()\n", .declaration, &buffer),
    );
    try expect_function_error("function f();", .expression, 1, 13);
    try expectEqualStrings(
        "empty_statement",
        try parse_function_source(gpa, "function f(a: string);", .export_default, &buffer),
    );
    try expect_function_error("function f() a", .declaration, 1, 14);
}

test "parse_function leaves the name of an overload signature out of the scope around it" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "function f(): void; function f() {}");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const signature = try parse_functions.parse_function(
        gpa,
        parser,
        .declaration,
        false,
        parser.current.location,
    );
    try expect_tree(&test_parser, signature, "empty_statement");
    _ = try parse_functions.parse_function(
        gpa,
        parser,
        .declaration,
        false,
        parser.current.location,
    );
    try expectEqual(.end_of_file, parser.current.kind);
}

test "parse_function sets the context of the body" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "function_declaration{ id=identifier:g params=[] body=block_statement[" ++
            "expression_statement(yield_expression{ argument=numeric_literal:1 })] is_generator }",
        try parse_function_source(gpa, "function* g() { yield 1 }", .declaration, &buffer),
    );
    try expectEqualStrings(
        "function_declaration{ id=identifier:f params=[] body=block_statement[" ++
            "expression_statement(await_expression(identifier:x))] is_async }",
        try parse_function_source(gpa, "async function f() { await x }", .declaration, &buffer),
    );
    try expectEqualStrings(
        "function_expression{ params=[] body=block_statement[expression_statement(" ++
            "meta_property{ meta=identifier:new property=identifier:target })] }",
        try parse_function_source(gpa, "function () { new.target }", .expression, &buffer),
    );
    // `yield` and `await` expressions of the function cannot stand in its parameters.
    try expect_function_error("function* g(a = yield) {}", .declaration, 1, 17);
    try expect_function_error("async function f(a = await 1) {}", .declaration, 1, 22);
    // A plain function takes `super` from nothing around it.
    try expect_function_error("function f() { super.x }", .declaration, 1, 16);
    // A label outside the function is no target inside it.
    try expect_function_error("function f() { break; }", .declaration, 1, 16);
}

test "parse_function refuses a declaration with no name and names that cannot be bound" {
    try expect_function_error("function () {}", .declaration, 1, 10);
    try expect_function_error("function eval() {}", .declaration, 1, 10);
    try expect_function_error("function yield() {}", .expression, 1, 10);
    try expect_function_error("async function await() {}", .expression, 1, 16);
    try expect_function_error("function f(a, a) {}", .declaration, 1, 15);
    try expect_function_error("function f(a = 1) { \"use strict\" }", .declaration, 1, 12);
    try expect_function_error("function f() {", .declaration, 1, 15);
}

test "parse_function declares the name of a declaration in the scope around it" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "function f() {} function f() {}");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    // A module's top level declares functions lexically, so the same name cannot come twice.
    _ = try parse_functions.parse_function(
        gpa,
        parser,
        .declaration,
        false,
        parser.current.location,
    );
    const result = parse_functions.parse_function(
        gpa,
        parser,
        .declaration,
        false,
        parser.current.location,
    );
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, 1, 26);
}

test "parse_function leaves the name of an expression out of the scope around it" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "function f() {} function f() {}");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    _ = try parse_functions.parse_function(
        gpa,
        parser,
        .expression,
        false,
        parser.current.location,
    );
    _ = try parse_functions.parse_function(
        gpa,
        parser,
        .declaration,
        false,
        parser.current.location,
    );
    try expectEqual(.end_of_file, parser.current.kind);
}

//
// Parses a function declaration from `source` with the allocator under test, for
// checkAllAllocationFailures.
//
fn parse_function_with_allocator(gpa: Allocator, source: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    _ = try parse_function_source(gpa, source, .declaration, &buffer);
}

test "parse_function frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_function_with_allocator,
        .{"function f<T>(a, [b, c], {d, e: [f]}, ...g) { \"use\"; return a }"},
    );
}

//
// Parses `source`, a list of names in parentheses or a single name, then `=>` and a body, with
// parse_arrow_function, and returns the dump of its node in `buffer`.
//
fn parse_arrow_source(gpa: Allocator, source: []const u8, buffer: []u8) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const node = try parse_arrow(gpa, parser);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_node(&writer, &test_parser.tree, node);
    return writer.buffered();
}

//
// Reads the parameters of an arrow function the way the expression rules do, as expressions in
// parentheses, or one name, with an `async` before them, and calls parse_arrow_function at the
// `=>`.
//
fn parse_arrow(gpa: Allocator, parser: *Parser) !NodeIndex {
    const location = parser.current.location;
    const is_async = try parser_module.eat_keyword(gpa, parser, .async);
    const start = parser_module.begin_list(parser);
    if (try parser_module.eat(gpa, parser, .left_parenthesis)) {
        while (parser.current.kind != .right_parenthesis) {
            const parameter = try parse_operators.parse_assignment_expression_cover(
                gpa,
                parser,
                true,
            );
            try parser_module.push_list_item(gpa, parser, parameter);
            if (!try parser_module.eat(gpa, parser, .comma)) {
                break;
            }
        }
        _ = try parser_module.expect(gpa, parser, .right_parenthesis, "Expected `)`.");
    } else {
        const parameter = try parser_module.parse_identifier_reference(gpa, parser);
        try parser_module.push_list_item(gpa, parser, parameter);
    }
    const parameters = try parser_module.finish_list(gpa, parser, start);
    return parse_functions.parse_arrow_function(gpa, parser, parameters, is_async, location);
}

//
// Parses the arrow function in `source` with parse_arrow and checks that it fails at `line` and
// `column`.
//
fn expect_arrow_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try expectError(error.InvalidSyntax, parse_arrow(gpa, &test_parser.parser));
    try expect_location(&test_parser, line, column);
}

test "parse_arrow_function reads expression and block bodies" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "arrow_function_expression{ params=[identifier:a] body=identifier:a is_expression }",
        try parse_arrow_source(gpa, "a => a", &buffer),
    );
    try expectEqualStrings(
        "arrow_function_expression{ params=[identifier:a assignment_pattern{ left=identifier:b" ++
            " right=numeric_literal:1 }] body=block_statement[return_statement(identifier:b)] }",
        try parse_arrow_source(gpa, "(a, b = 1) => { return b }", &buffer),
    );
    try expectEqualStrings(
        "arrow_function_expression{ params=[array_pattern[identifier:a] object_pattern[" ++
            "property{ key=identifier:b value=identifier:b kind=init is_shorthand }]]" ++
            " body=await_expression(identifier:a) is_async is_expression }",
        try parse_arrow_source(gpa, "async ([a], {b}) => await a", &buffer),
    );
}

test "parse_arrow_function takes super, new.target and arguments from the function around it" {
    try expect_arrow_error("() => new.target", 1, 7);
    try expect_arrow_error("() => super.x", 1, 7);
    try expect_arrow_error("() => { yield 1 }", 1, 9);
    try expect_arrow_error("async () => { function f() { await 1 } }", 1, 30);
}

test "parse_arrow_function refuses a line break before the arrow and repeated parameters" {
    try expect_arrow_error("(a)\n=> a", 2, 1);
    try expect_arrow_error("(a, a) => a", 1, 5);
    try expect_arrow_error("({a}, [a]) => a", 1, 8);
    try expect_arrow_error("(a = 1) => { 'use strict' }", 1, 2);
}

//
// Parses an arrow function from `source` with the allocator under test, for
// checkAllAllocationFailures.
//
fn parse_arrow_with_allocator(gpa: Allocator, source: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    _ = try parse_arrow_source(gpa, source, &buffer);
}

test "parse_arrow_function frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_arrow_with_allocator,
        .{"(a, [b], {c}) => { return a + b }"},
    );
}

test "__parse_arrow_function_body reads the body in the context already in place" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a => a");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const location = parser.current.location;
    const start = parser_module.begin_list(parser);
    const parameter = try parser_module.parse_identifier_reference(gpa, parser);
    try parser_module.push_list_item(gpa, parser, parameter);
    const parameters = try parser_module.finish_list(gpa, parser, start);
    parser.context.in_function = true;
    parser.yield_or_await_location = location;
    const node = try parse_functions.__parse_arrow_function_body(
        gpa,
        parser,
        parameters,
        false,
        location,
    );
    try expect_tree(
        &test_parser,
        node,
        "arrow_function_expression{ params=[identifier:a] body=identifier:a is_expression }",
    );
    // The location the expression around the arrow noted is back once the arrow is read.
    try expectEqual(location, parser.yield_or_await_location.?);
}

//
// Parses the method parameters and body in `source`, which starts at the `(`, with parse_method
// as a `kind`, and returns the dump of its node in `buffer`.
//
fn parse_method_source(
    gpa: Allocator,
    source: []const u8,
    kind: parse_functions.MethodKind,
    is_async: bool,
    is_generator: bool,
    buffer: []u8,
) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const node = try parse_functions.parse_method(
        gpa,
        parser,
        kind,
        is_async,
        is_generator,
        parser.current.location,
    );
    try expectEqual(.end_of_file, parser.current.kind);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_node(&writer, &test_parser.tree, node.?);
    return writer.buffered();
}

//
// Parses `source` with parse_method as a `kind` and checks that it fails at `line` and `column`.
//
fn expect_method_error(
    source: []const u8,
    kind: parse_functions.MethodKind,
    line: u64,
    column: u64,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const result = parse_functions.parse_method(
        gpa,
        parser,
        kind,
        false,
        false,
        parser.current.location,
    );
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, line, column);
}

test "parse_method reads methods, getters, setters and constructors" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "function_expression{ params=[identifier:a] body=block_statement[" ++
            "return_statement(member_expression{ object=super property=identifier:x })] }",
        try parse_method_source(gpa, "(a) { return super.x }", .method, false, false, &buffer),
    );
    try expectEqualStrings(
        "function_expression{ params=[] body=block_statement[expression_statement(" ++
            "yield_expression{ argument=await_expression(identifier:x) })] is_async" ++
            " is_generator }",
        try parse_method_source(gpa, "() { yield await x }", .object_method, true, true, &buffer),
    );
    try expectEqualStrings(
        "function_expression{ params=[] body=block_statement[] }",
        try parse_method_source(gpa, "() {}", .get, false, false, &buffer),
    );
    try expectEqualStrings(
        "function_expression{ params=[array_pattern[identifier:v]] body=block_statement[] }",
        try parse_method_source(gpa, "([v]) {}", .object_set, false, false, &buffer),
    );
    try expectEqualStrings(
        "function_expression{ params=[] body=block_statement[expression_statement(" ++
            "call_expression{ callee=super arguments=[] })] }",
        try parse_method_source(gpa, "() { super() }", .derived_constructor, false, false, &buffer),
    );
}

test "parse_method erases the type parameters of a method" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "function_expression{ params=[identifier:a] body=block_statement[] }",
        try parse_method_source(gpa, "<T>(a: T) {}", .method, false, false, &buffer),
    );
    try expectEqualStrings(
        "function_expression{ params=[] body=block_statement[] is_async }",
        try parse_method_source(gpa, "<T,>() {}", .object_method, true, false, &buffer),
    );
    try expect_method_error("<T>() {}", .get, 1, 1);
    try expect_method_error("<T>(v) {}", .object_set, 1, 1);
    try expect_method_error("<T>() {}", .constructor, 1, 1);
}

//
// Parses `source`, which starts at the `(` or `<`, with parse_method as a `kind` and checks that
// it is a signature with no body, for which parse_method returns null, and that it stops at the
// token of `stop`.
//
fn expect_method_signature(
    source: []const u8,
    kind: parse_functions.MethodKind,
    stop: tokenizer_module.Token.Kind,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const node = try parse_functions.parse_method(
        gpa,
        parser,
        kind,
        false,
        false,
        parser.current.location,
    );
    try expectEqual(null, node);
    try expectEqual(stop, parser.current.kind);
}

test "parse_method returns null for a class method with no body" {
    try expect_method_signature("(a: string): void;", .method, .end_of_file);
    try expect_method_signature("<T>(a: T): T\nb() {}", .method, .identifier);
    try expect_method_signature("(a: string) }", .constructor, .right_brace);
    try expect_method_signature("()", .derived_constructor, .end_of_file);
    try expect_method_signature("(): number;", .get, .end_of_file);
    try expect_method_signature("(v: number);", .set, .end_of_file);
    try expect_method_error("();", .object_method, 1, 3);
    try expect_method_error("() }", .object_get, 1, 4);
    try expect_method_error("(v)\n", .object_set, 2, 1);
}

test "__parse_method_is_in_class is false only for the methods of an object literal" {
    try expect(parse_functions.__parse_method_is_in_class(.method));
    try expect(parse_functions.__parse_method_is_in_class(.get));
    try expect(parse_functions.__parse_method_is_in_class(.set));
    try expect(parse_functions.__parse_method_is_in_class(.constructor));
    try expect(parse_functions.__parse_method_is_in_class(.derived_constructor));
    try expect(!parse_functions.__parse_method_is_in_class(.object_method));
    try expect(!parse_functions.__parse_method_is_in_class(.object_get));
    try expect(!parse_functions.__parse_method_is_in_class(.object_set));
}

test "parse_method refuses wrong accessor parameters and super calls with no class to call" {
    try expect_method_error("(a) {}", .get, 1, 1);
    try expect_method_error("() {}", .object_set, 1, 1);
    try expect_method_error("(...a) {}", .set, 1, 1);
    try expect_method_error("() { super() }", .constructor, 1, 6);
    try expect_method_error("() { super() }", .method, 1, 6);
    try expect_method_error("(a, a) {}", .object_method, 1, 5);
    try expect_method_error("({a} = {}) { \"use strict\" }", .method, 1, 2);
}

test "__parse_function_parts reads parameters and body in the context already in place" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "(a, b) { return a }");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_function = true;
    parser.context.in_parameters = true;
    const location: SourceLocation = .{
        .line = 9,
        .column = 9,
    };
    parser.yield_or_await_location = location;
    const parts = try parse_functions.__parse_function_parts(gpa, parser, null, false);
    try expectEqual(2, parts.params.count);
    try expect_tree(
        &test_parser,
        parts.body.?,
        "block_statement[return_statement(identifier:a)]",
    );
    try expect(!parser.context.in_parameters);
    try expectEqual(location, parser.yield_or_await_location.?);
    try expectEqual(0, parser.scope_state.scopes.items.len);
}

//
// Parses the parameters, return type and body in `source` with __parse_function_parts in a
// function's context and checks the body's dump is `expected`.
//
fn expect_function_parts(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_function = true;
    parser.context.in_parameters = true;
    const parts = try parse_functions.__parse_function_parts(gpa, parser, null, false);
    try expect_tree(&test_parser, parts.body.?, expected);
    try expectEqual(.end_of_file, parser.current.kind);
}

//
// Parses the parameters, return type and body in `source` with __parse_function_parts in a
// function's context and checks that it fails at `line` and `column`.
//
fn expect_function_parts_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_function = true;
    parser.context.in_parameters = true;
    const result = parse_functions.__parse_function_parts(gpa, parser, null, false);
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, line, column);
}

test "__parse_function_parts reads and erases the type annotation of what a function returns" {
    try expect_function_parts(
        "(a: string): string { return a }",
        "block_statement[return_statement(identifier:a)]",
    );
    try expect_function_parts("():\n  Date {}", "block_statement[]");
    try expect_function_parts("() {}", "block_statement[]");
    try expect_function_parts("<T>(a: T): T { return a }", "block_statement[" ++
        "return_statement(identifier:a)]");
}

test "__parse_function_parts reads a signature with no body only when it allows one" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "(a: string): void; (b)\n{}");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_function = true;
    parser.context.in_parameters = true;
    const signature = try parse_functions.__parse_function_parts(gpa, parser, null, true);
    try expectEqual(null, signature.body);
    try expectEqual(1, signature.params.count);
    try expectEqual(.left_parenthesis, parser.current.kind);
    try expectEqual(0, parser.scope_state.scopes.items.len);
    parser.context.in_parameters = true;
    const parts = try parse_functions.__parse_function_parts(gpa, parser, null, false);
    try expect_tree(&test_parser, parts.body.?, "block_statement[]");
    try expectEqual(.end_of_file, parser.current.kind);
}

//
// Reads `source` with a parser and returns whether its first token ends a signature, by
// __parse_function_parts_is_signature_end, after skipping `skip` tokens.
//
fn is_signature_end(source: []const u8, skip: u32) !bool {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try skip_tokens(gpa, &test_parser, skip);
    return parse_functions.__parse_function_parts_is_signature_end(&test_parser.parser);
}

test "__parse_function_parts_is_signature_end is true for a `;`, a `}`, a line break or the end" {
    try expect(try is_signature_end(";", 0));
    try expect(try is_signature_end("}", 0));
    try expect(try is_signature_end("", 0));
    try expect(try is_signature_end("a\nb", 1));
    try expect(!try is_signature_end("{", 0));
    try expect(!try is_signature_end("a\n{", 1));
    try expect(!try is_signature_end("a b", 1));
}

test "__parse_function_parts_takes_type_parameters is true for functions and methods" {
    try expect(parse_functions.__parse_function_parts_takes_type_parameters(null));
    try expect(parse_functions.__parse_function_parts_takes_type_parameters(.method));
    try expect(parse_functions.__parse_function_parts_takes_type_parameters(.object_method));
    try expect(!parse_functions.__parse_function_parts_takes_type_parameters(.get));
    try expect(!parse_functions.__parse_function_parts_takes_type_parameters(.object_set));
    try expect(!parse_functions.__parse_function_parts_takes_type_parameters(.constructor));
    try expect(
        !parse_functions.__parse_function_parts_takes_type_parameters(.derived_constructor),
    );
}

test "__parse_function_parts refuses a return type annotation with no type" {
    try expect_function_parts_error("(): {", 1, 6);
    try expect_function_parts_error("(): string string {}", 1, 12);
}

//
// Parses the parameters at the current token of `test_parser` and checks them with
// __parse_function_parts_check_accessor as a `kind`, returning its result.
//
fn check_accessor_parameters(
    test_parser: *TestParser,
    kind: parse_functions.MethodKind,
) !void {
    const gpa = std.testing.allocator;
    const parser = &test_parser.parser;
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    const params = try parse_functions.parse_parameters(gpa, parser);
    const location: SourceLocation = .{
        .line = 1,
        .column = 1,
    };
    return parse_functions.__parse_function_parts_check_accessor(parser, kind, params, location);
}

//
// Opens a function scope, which the parameters declare their names in.
//
fn parse_scopes_enter_function(gpa: Allocator, parser: *Parser) !void {
    try parse_scopes.enter_scope(gpa, parser, .function);
}

test "__parse_function_parts_check_accessor checks getters and setters only" {
    const gpa = std.testing.allocator;
    const cases = [_]struct {
        source: []const u8,
        kind: parse_functions.MethodKind,
        is_valid: bool,
    }{
        .{
            .source = "()",
            .kind = .get,
            .is_valid = true,
        },
        .{
            .source = "(a)",
            .kind = .object_get,
            .is_valid = false,
        },
        .{
            .source = "(a)",
            .kind = .set,
            .is_valid = true,
        },
        .{
            .source = "(a = 1)",
            .kind = .object_set,
            .is_valid = true,
        },
        .{
            .source = "()",
            .kind = .set,
            .is_valid = false,
        },
        .{
            .source = "(a, b)",
            .kind = .object_set,
            .is_valid = false,
        },
        .{
            .source = "(...a)",
            .kind = .set,
            .is_valid = false,
        },
        .{
            .source = "(a, b)",
            .kind = .method,
            .is_valid = true,
        },
        .{
            .source = "(a)",
            .kind = .derived_constructor,
            .is_valid = true,
        },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        const result = check_accessor_parameters(&test_parser, case.kind);
        if (case.is_valid) {
            try result;
        } else {
            try expectError(error.InvalidSyntax, result);
            try expect_location(&test_parser, 1, 1);
        }
    }
}

//
// Parses the parameters in `source` with parse_parameters in a function scope and returns the
// dump of each in `buffer`, separated by spaces.
//
fn parse_parameters_source(gpa: Allocator, source: []const u8, buffer: []u8) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    const params = try parse_functions.parse_parameters(gpa, parser);
    try expectEqual(.end_of_file, parser.current.kind);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_value(&writer, &test_parser.tree, params);
    return writer.buffered();
}

//
// Parses the parameters in `source` with parse_parameters and checks that it fails at `line` and
// `column`.
//
fn expect_parameters_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    try expectError(error.InvalidSyntax, parse_functions.parse_parameters(gpa, parser));
    try expect_location(&test_parser, line, column);
}

test "parse_parameters reads names, patterns, defaults and a rest parameter" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings("[]", try parse_parameters_source(gpa, "()", &buffer));
    try expectEqualStrings(
        "[identifier:a identifier:b]",
        try parse_parameters_source(gpa, "(a, b,)", &buffer),
    );
    try expectEqualStrings(
        "[assignment_pattern{ left=identifier:a right=numeric_literal:1 }" ++
            " rest_element(array_pattern[identifier:b])]",
        try parse_parameters_source(gpa, "(a = 1, ...[b])", &buffer),
    );
}

test "parse_parameters refuses what is not a parameter list" {
    try expect_parameters_error("a", 1, 1);
    try expect_parameters_error("(a b)", 1, 4);
    try expect_parameters_error("(...a,)", 1, 6);
    try expect_parameters_error("(,)", 1, 2);
}

test "parse_parameters reads and erases the type annotation of each parameter" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "[identifier:a assignment_pattern{ left=identifier:b right=numeric_literal:1 }" ++
            " array_pattern[identifier:c] rest_element(identifier:d)]",
        try parse_parameters_source(gpa, "(a: string, b: Date = 1, [c]: T, ...d)", &buffer),
    );
}

test "parse_parameters erases a `this` parameter and optional and typed rest parameters" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings("[]", try parse_parameters_source(gpa, "(this: Window)", &buffer));
    try expectEqualStrings(
        "[identifier:a]",
        try parse_parameters_source(gpa, "(this: Date, a)", &buffer),
    );
    try expectEqualStrings(
        "[identifier:a assignment_pattern{ left=identifier:b right=numeric_literal:1 }" ++
            " rest_element(identifier:c)]",
        try parse_parameters_source(gpa, "(a?: string, b? = 1, ...c: number[])", &buffer),
    );
    try expectEqualStrings("[]", try parse_parameters_source(gpa, "(this)", &buffer));
    try expectEqualStrings(
        "[identifier:a]",
        try parse_parameters_source(gpa, "(this, a)", &buffer),
    );
    try expect_parameters_error("(this: Date a)", 1, 13);
    try expect_parameters_error("(this a)", 1, 2);
    try expect_parameters_error("(this: )", 1, 8);
}

test "__parse_parameters_this reads `this` with or without a type annotation, and nothing else" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "this: T, this, this) this. a: T");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    try expect(try parse_functions.__parse_parameters_this(gpa, parser));
    try expectEqual(.comma, parser.current.kind);
    try skip_tokens(gpa, &test_parser, 1);
    try expect(try parse_functions.__parse_parameters_this(gpa, parser));
    try expectEqual(.comma, parser.current.kind);
    try skip_tokens(gpa, &test_parser, 1);
    try expect(try parse_functions.__parse_parameters_this(gpa, parser));
    try expectEqual(.right_parenthesis, parser.current.kind);
    try skip_tokens(gpa, &test_parser, 1);
    try expect(!try parse_functions.__parse_parameters_this(gpa, parser));
    try expect(parser_module.is_keyword(parser, .this));
    try skip_tokens(gpa, &test_parser, 2);
    try expect(!try parse_functions.__parse_parameters_this(gpa, parser));
    try expectEqual(.identifier, parser.current.kind);
}

test "parse_parameters refuses a type annotation with no type" {
    try expect_parameters_error("(a: )", 1, 5);
    try expect_parameters_error("(a: string b)", 1, 12);
    try expect_parameters_error("(a, b: =)", 1, 8);
}

//
// Parses one parameter in `source` with parse_parameter in a function scope and checks its dump
// is `expected` and that it stops at the token of `kind`.
//
fn expect_parameter(
    source: []const u8,
    expected: []const u8,
    kind: tokenizer_module.Token.Kind,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    const parameter = try parse_functions.parse_parameter(gpa, parser, false);
    try expect_tree(&test_parser, parameter, expected);
    try expectEqual(kind, parser.current.kind);
}

//
// Parses one parameter in `source` with parse_parameter in a function scope and checks that it
// fails at `line` and `column`.
//
fn expect_parameter_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    try expectError(error.InvalidSyntax, parse_functions.parse_parameter(gpa, parser, false));
    try expect_location(&test_parser, line, column);
}

test "parse_parameter reads a target, an erased type annotation and a default" {
    try expect_parameter("a)", "identifier:a", .right_parenthesis);
    try expect_parameter("a: string)", "identifier:a", .right_parenthesis);
    try expect_parameter("a: string, b", "identifier:a", .comma);
    try expect_parameter(
        "a = 1)",
        "assignment_pattern{ left=identifier:a right=numeric_literal:1 }",
        .right_parenthesis,
    );
    try expect_parameter(
        "a: Date = 1)",
        "assignment_pattern{ left=identifier:a right=numeric_literal:1 }",
        .right_parenthesis,
    );
    try expect_parameter(
        "{a}: T)",
        "object_pattern[property{ key=identifier:a value=identifier:a kind=init" ++
            " is_shorthand }]",
        .right_parenthesis,
    );
}

test "parse_parameter erases the `?` of an optional parameter" {
    try expect_parameter("a?)", "identifier:a", .right_parenthesis);
    try expect_parameter("a?: string, b", "identifier:a", .comma);
    try expect_parameter(
        "[a]?: T = [1])",
        "assignment_pattern{ left=array_pattern[identifier:a] right=array_expression[" ++
            "numeric_literal:1] }",
        .right_parenthesis,
    );
    try expect_parameter_error("a?: )", 1, 5);
}

test "parse_parameter refuses a bad target, type or default" {
    try expect_parameter_error("1)", 1, 1);
    try expect_parameter_error("a: )", 1, 4);
    try expect_parameter_error("a: ;)", 1, 4);
    try expect_parameter_error("a: T = )", 1, 8);
}

//
// Parses one typed parameter with a default with the allocator under test, for
// checkAllAllocationFailures.
//
fn parse_parameter_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a: Date = 1)");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_parameters = true;
    try parse_scopes.enter_scope(gpa, parser, .function);
    _ = try parse_functions.parse_parameter(gpa, parser, false);
}

test "parse_parameter frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_parameter_with_allocator,
        .{},
    );
}

test "__parse_parameters_rest reads a rest parameter that comes last with no default" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "...{a}) ...b = 1) ...c, d)");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    const rest = try parse_functions.__parse_parameters_rest(gpa, parser);
    try expect_tree(
        &test_parser,
        rest,
        "rest_element(object_pattern[property{ key=identifier:a value=identifier:a kind=init" ++
            " is_shorthand }])",
    );
    try skip_tokens(gpa, &test_parser, 1);
    try expectError(error.InvalidSyntax, parse_functions.__parse_parameters_rest(gpa, parser));
    try expect_location(&test_parser, 1, 14);
    try skip_tokens(gpa, &test_parser, 3);
    try expectError(error.InvalidSyntax, parse_functions.__parse_parameters_rest(gpa, parser));
    try expect_location(&test_parser, 1, 23);
}

test "__parse_parameters_rest erases the type annotation of a rest parameter" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "...a: string[]) ...b: T = 1)");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    const rest = try parse_functions.__parse_parameters_rest(gpa, parser);
    try expect_tree(&test_parser, rest, "rest_element(identifier:a)");
    try skip_tokens(gpa, &test_parser, 1);
    try expectError(error.InvalidSyntax, parse_functions.__parse_parameters_rest(gpa, parser));
    try expect_location(&test_parser, 1, 25);
}

//
// Parses the parameters and body in `source` with parse_parameters and parse_function_body in a
// function scope and returns the dump of the body's node in `buffer`.
//
fn parse_body_source(gpa: Allocator, source: []const u8, buffer: []u8) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const body = try parse_parameters_and_body(gpa, &test_parser.parser);
    try expectEqual(.end_of_file, test_parser.parser.current.kind);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_node(&writer, &test_parser.tree, body);
    return writer.buffered();
}

//
// Reads the parameters at the current `(` with parse_parameters in a function scope, then the
// body after them with parse_function_body, and returns the body's node.
//
fn parse_parameters_and_body(gpa: Allocator, parser: *Parser) !NodeIndex {
    parser.context.in_function = true;
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    const params = try parse_functions.parse_parameters(gpa, parser);
    parser.context.in_parameters = false;
    return parse_functions.parse_function_body(gpa, parser, params);
}

//
// Parses the parameters and body in `source` with parse_parameters_and_body and checks that it
// fails at `line` and `column`.
//
fn expect_body_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const result = parse_parameters_and_body(gpa, &test_parser.parser);
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, line, column);
}

test "parse_function_body reads the statements and the directive prologue" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "block_statement[expression_statement(string_literal:use strict)" ++
            " expression_statement(identifier:a)]",
        try parse_body_source(gpa, "(a, b) { \"use strict\"; a }", &buffer),
    );
    // Not a directive: a string in parentheses, with escapes or after another statement.
    _ = try parse_body_source(gpa, "(a = 1) { (\"use strict\") }", &buffer);
    _ = try parse_body_source(gpa, "([a]) { 'use\\x20strict' }", &buffer);
    _ = try parse_body_source(gpa, "(...a) { 'use \\\nstrict' }", &buffer);
    _ = try parse_body_source(gpa, "({a}) { a; 'use strict' }", &buffer);
    _ = try parse_body_source(gpa, "(a = 1) { 'use strict'.length }", &buffer);
    _ = try parse_body_source(gpa, "(a = 1) { 'use strict' + 1 }", &buffer);
}

test "parse_function_body refuses \"use strict\" after parameters that are not simple" {
    try expect_body_error("(a = 1) { \"use strict\" }", 1, 2);
    try expect_body_error("(a, [b]) { 'a'; 'use strict'; }", 1, 5);
    try expect_body_error("(a, ...b) {\n'use strict'\n}", 1, 5);
    try expect_body_error("() a", 1, 4);
    try expect_body_error("() { a", 1, 7);
}

test "__parse_function_body_is_use_strict tells the directive from strings with its value" {
    const gpa = std.testing.allocator;
    const cases = [_]struct {
        source: []const u8,
        is_use_strict: bool,
    }{
        .{
            .source = "\"use strict\";",
            .is_use_strict = true,
        },
        .{
            .source = "'use strict'",
            .is_use_strict = true,
        },
        .{
            .source = "\"use  strict\"",
            .is_use_strict = false,
        },
        .{
            .source = "\"use\\u0020strict\"",
            .is_use_strict = false,
        },
        .{
            .source = "'use \\\nstrict'",
            .is_use_strict = false,
        },
        .{
            .source = "use_strict",
            .is_use_strict = false,
        },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        try expectEqual(
            case.is_use_strict,
            parse_functions.__parse_function_body_is_use_strict(&test_parser.parser),
        );
    }
    // Once the parser has peeked, the tokenizer no longer stands after the string.
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "'use strict';");
    defer deinit_test_parser(gpa, &test_parser);
    _ = try parser_module.peek(gpa, &test_parser.parser);
    try expect(!parse_functions.__parse_function_body_is_use_strict(&test_parser.parser));
}

test "__parse_function_body_is_directive accepts a statement of a lone string" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "'a'; ('b'); 'c' + 1; d;");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const statements = [_]bool{ true, false, false, false };
    for (statements) |is_directive| {
        const statement = try parse_statements.parse_statement_list_item(gpa, parser);
        try expectEqual(
            is_directive,
            parse_functions.__parse_function_body_is_directive(parser, statement),
        );
    }
}


//
// Calls `function`, as function(gpa, parser), on `source` and checks that it fails with
// `message`, so each syntax error of ts-parse-functions.zig is tied to its own text and not only to
// where it points.
//
fn expect_error_message(source: []const u8, comptime function: anytype, message: []const u8) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try expectError(error.InvalidSyntax, function(gpa, &test_parser.parser));
    try expectEqualStrings(message, test_parser.diagnostic.message);
}

//
// Parses a function declaration at the current `function` for expect_error_message.
//
fn parse_function_declaration(gpa: Allocator, parser: *Parser) !NodeIndex {
    const location = parser.current.location;
    return parse_functions.parse_function(gpa, parser, .declaration, false, location);
}

//
// Parses the rest of a class getter at the current `(` for expect_error_message.
//
fn parse_getter(gpa: Allocator, parser: *Parser) !?NodeIndex {
    const location = parser.current.location;
    return parse_functions.parse_method(gpa, parser, .get, false, false, location);
}

//
// Parses the rest of a class setter at the current `(` for expect_error_message.
//
fn parse_setter(gpa: Allocator, parser: *Parser) !?NodeIndex {
    const location = parser.current.location;
    return parse_functions.parse_method(gpa, parser, .set, false, false, location);
}

//
// Parses a parameter list at the current `(` in a function's scope for expect_error_message.
//
fn parse_parameter_list(gpa: Allocator, parser: *Parser) !void {
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    _ = try parse_functions.parse_parameters(gpa, parser);
}

test "each syntax error of ts-parse-functions.zig gives its own message" {
    try expect_error_message(
        "function () {}",
        parse_function_declaration,
        "A function declaration needs a name.",
    );
    try expect_error_message("(a) {}", parse_getter, "A getter cannot have parameters.");
    try expect_error_message("(...a) {}", parse_setter, "A setter cannot have a rest parameter.");
    try expect_error_message("(a, b) {}", parse_setter, "A setter needs exactly one parameter.");
    try expect_error_message("(a)\n=> a", parse_arrow, "A line break cannot come before `=>`.");
    try expect_error_message(
        "(...a = 1)",
        parse_parameter_list,
        "A rest parameter cannot have a default value.",
    );
    try expect_error_message(
        "(...a, b)",
        parse_parameter_list,
        "A rest parameter must be the last parameter.",
    );
    try expect_error_message("a", parse_parameter_list, "Expected `(` here.");
    try expect_error_message(
        "(a b)",
        parse_parameter_list,
        "Expected `,` or `)` after a parameter.",
    );
    try expect_error_message(
        "() a",
        parse_parameters_and_body,
        "Expected `{` to start the function body.",
    );
    try expect_error_message(
        "() { a",
        parse_parameters_and_body,
        "Expected `}` to end the function body.",
    );
}

test "parse_parameter reads a parameter property only where it is allowed" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "public a = 1, readonly: number");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    const property = try parse_functions.parse_parameter(gpa, parser, true);
    try expect_tree(
        &test_parser,
        property,
        "assignment_pattern{ left=identifier:a right=numeric_literal:1 }",
    );
    try expectEqual(1, parser.parameter_properties.items.len);
    _ = try parser_module.expect(gpa, parser, .comma, "Expected `,` here.");
    const name = try parse_functions.parse_parameter(gpa, parser, true);
    try expect_tree(&test_parser, name, "identifier:readonly");
    try expectEqual(1, parser.parameter_properties.items.len);
    // Outside a class constructor the modifiers make no property and are erased, as
    // TypeScript's compiler emits them.
    try expect_parameter("public a)", "identifier:a", .right_parenthesis);
}

test "parse_parameters passes the constructor's flag on once and clears it" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "(private a) (private b)");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_parameters = true;
    try parse_scopes_enter_function(gpa, parser);
    parser.reads_constructor_parameters = true;
    _ = try parse_functions.parse_parameters(gpa, parser);
    try expect(!parser.reads_constructor_parameters);
    try expectEqual(1, parser.parameter_properties.items.len);
    _ = try parse_functions.parse_parameters(gpa, parser);
    try expectEqual(1, parser.parameter_properties.items.len);
}
