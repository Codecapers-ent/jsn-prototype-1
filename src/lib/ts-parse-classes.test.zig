//
// Tests ts-parse-classes.zig: each function is called directly on a parser reading a short source,
// with the current token where the function expects it, and the tree it builds is compared, in a
// compact text form, with the tree acorn builds for the same source. Each error case checks the
// line and column the diagnostic points at. Functions that allocate are also run under
// checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("ts-parser.zig");
const parse_classes = @import("ts-parse-classes.zig");
const parse_statements = @import("ts-parse-statements.zig");
const parse_types = @import("ts-parse-types.zig");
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
const ClassState = parse_classes.ClassState;
const Element = parse_classes.Element;
const WalkStep = parse_classes.WalkStep;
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
// Parses the class in `source`, which starts at `class`, with parse_class as a `kind` and
// returns the dump of its node in `buffer`.
//
fn parse_class_source(
    gpa: Allocator,
    source: []const u8,
    kind: parse_classes.ClassKind,
    buffer: []u8,
) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const node = try parse_classes.parse_class(gpa, parser, kind);
    try expectEqual(.end_of_file, parser.current.kind);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_node(&writer, &test_parser.tree, node);
    return writer.buffered();
}

//
// Parses the class in `source` with parse_class as a `kind` and checks that it fails at `line`
// and `column`.
//
fn expect_class_error(
    source: []const u8,
    kind: parse_classes.ClassKind,
    line: u64,
    column: u64,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try expectError(error.InvalidSyntax, parse_classes.parse_class(gpa, &test_parser.parser, kind));
    try expect_location(&test_parser, line, column);
}

test "StringReferenceContext hashes and compares the bytes a reference names" {
    const gpa = std.testing.allocator;
    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    const first = try syntax_tree.add_string(gpa, &tree, "name");
    const second = try syntax_tree.add_string(gpa, &tree, "name");
    const other = try syntax_tree.add_string(gpa, &tree, "other");
    const context: parse_classes.StringReferenceContext = .{
        .tree = &tree,
    };
    try expect(context.eql(first, second));
    try expect(!context.eql(first, other));
    try expectEqual(context.hash(first), context.hash(second));
    try expect(context.hash(first) != context.hash(other));
}

test "parse_class reads declarations, expressions and exported default classes" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:A super_class=identifier:B body=[] }",
        try parse_class_source(gpa, "class A extends B {}", .declaration, &buffer),
    );
    try expectEqualStrings(
        "class_expression{ super_class=call_expression{ callee=identifier:f arguments=[] }" ++
            " body=[] }",
        try parse_class_source(gpa, "class extends f() {}", .expression, &buffer),
    );
    try expectEqualStrings(
        "class_declaration{ body=[method_definition{ key=identifier:m value=function_expression{" ++
            " params=[] body=block_statement[] } kind=method }] }",
        try parse_class_source(gpa, "class { ; m() {}; }", .export_default, &buffer),
    );
    try expectEqualStrings(
        "class_expression{ id=identifier:C body=[] }",
        try parse_class_source(gpa, "class C {}", .expression, &buffer),
    );
}

test "parse_class sets the body location at the brace" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "class A\n  {}");
    defer deinit_test_parser(gpa, &test_parser);

    const node = try parse_classes.parse_class(gpa, &test_parser.parser, .declaration);
    const class = syntax_tree.node_at(&test_parser.tree, node).data.class_declaration;
    try expectEqual(2, class.body_location.line);
    try expectEqual(3, class.body_location.column);
}

test "parse_class refuses a declaration with no name, bad names and an unended body" {
    try expect_class_error("class {}", .declaration, 1, 7);
    try expect_class_error("class extends B {}", .declaration, 1, 7);
    try expect_class_error("class let {}", .expression, 1, 7);
    try expect_class_error("class arguments {}", .declaration, 1, 7);
    try expect_class_error("class A extends B, C {}", .declaration, 1, 18);
    try expect_class_error("class A { m() {}", .declaration, 1, 17);
    try expect_class_error("class A", .declaration, 1, 8);
}

test "parse_class declares the name of a declaration in the scope around it" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "class A {} class A {}");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    _ = try parse_classes.parse_class(gpa, parser, .declaration);
    try expectError(error.InvalidSyntax, parse_classes.parse_class(gpa, parser, .declaration));
    try expect_location(&test_parser, 1, 18);
}

test "parse_class leaves the name of an expression out of the scope around it" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "class A {} class A {}");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    _ = try parse_classes.parse_class(gpa, parser, .expression);
    _ = try parse_classes.parse_class(gpa, parser, .declaration);
    try expectEqual(.end_of_file, parser.current.kind);
}

//
// Parses a class with every kind of element with the allocator under test, for
// checkAllAllocationFailures.
//
test "parse_class erases type parameters, type arguments and `implements`" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:A super_class=member_expression{" ++
            " object=identifier:b property=identifier:B } body=[] }",
        try parse_class_source(
            gpa,
            "class A<T, U = T> extends b.B<Array<T>> implements I, J.K<U> {}",
            .declaration,
            &buffer,
        ),
    );
    try expectEqualStrings(
        "class_expression{ body=[] }",
        try parse_class_source(gpa, "class<T> implements I {}", .expression, &buffer),
    );
}

test "parse_class refuses bad type parameters and heritage" {
    try expect_class_error("class A<> {}", .declaration, 1, 9);
    try expect_class_error("class A extends B<> {}", .declaration, 1, 19);
    try expect_class_error("class A implements {}", .declaration, 1, 20);
    try expect_class_error("class A implements I, {}", .declaration, 1, 23);
}

test "__parse_class_heritage reads `extends` and `implements` and returns the superclass" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "{}", "extends B<T> {}", "implements I {}" };
    const has_super = [_]bool{ false, true, false };
    for (sources, has_super) |source, expected| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, source);
        defer deinit_test_parser(gpa, &test_parser);

        const super_class = try parse_classes.__parse_class_heritage(gpa, &test_parser.parser);
        try expectEqual(expected, super_class != null);
        try expectEqual(.left_brace, test_parser.parser.current.kind);
    }
}

fn parse_class_with_allocator(gpa: Allocator) !void {
    var buffer: [8192]u8 = undefined;
    _ = try parse_class_source(
        gpa,
        "class A<T> extends B<T> implements I { #a = 1; static #b; get #c() {} set #c(v) {}" ++
            " constructor() { super() } static { this.#b } [k] = 2; async *g() {} m<U>() {}" ++
            " f?: T; g!: U = 1 }",
        .declaration,
        &buffer,
    );
}

test "parse_class frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_class_with_allocator,
        .{},
    );
}

//
// Parses the class element in `source` with parse_class_element against a fresh class state, the
// class having `extends` when `has_super_class`, and returns the dump of its node in `buffer`, or
// "null" for no element.
//
fn parse_element_source(
    gpa: Allocator,
    source: []const u8,
    has_super_class: bool,
    buffer: []u8,
) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    var class_state: ClassState = .{
        .has_super_class = has_super_class,
        .has_constructor = false,
        .private_names = .empty,
    };
    defer class_state.private_names.deinit(gpa);

    const parser = &test_parser.parser;
    const element = try parse_classes.parse_class_element(gpa, parser, &class_state);
    try expectEqual(.end_of_file, parser.current.kind);
    var writer: std.Io.Writer = .fixed(buffer);
    if (element) |node| {
        try dump_node(&writer, &test_parser.tree, node);
    } else {
        try writer.writeAll("null");
    }
    return writer.buffered();
}

//
// Parses the class elements in `source` one after another with parse_class_element against one
// class state, the class having `extends` when `has_super_class`, and checks that one of them
// fails at `line` and `column`.
//
fn expect_elements_error(source: []const u8, has_super_class: bool, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    var class_state: ClassState = .{
        .has_super_class = has_super_class,
        .has_constructor = false,
        .private_names = .empty,
    };
    defer class_state.private_names.deinit(gpa);

    const parser = &test_parser.parser;
    while (parser.current.kind != .end_of_file) {
        const result = parse_classes.parse_class_element(gpa, parser, &class_state);
        if (result) |_| {} else |failure| {
            try expectEqual(error.InvalidSyntax, failure);
            try expect_location(&test_parser, line, column);
            return;
        }
    }
    return error.TestExpectedError;
}

test "parse_class_element reads methods, accessors and fields with their modifiers" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const cases = [_][2][]const u8{
        .{
            ";",
            "null",
        },
        .{
            "m() {}",
            "method_definition{ key=identifier:m value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method }",
        },
        .{
            "static async *m() {}",
            "method_definition{ key=identifier:m value=function_expression{ params=[]" ++
                " body=block_statement[] is_async is_generator } kind=method is_static }",
        },
        .{
            "get 'a'() {}",
            "method_definition{ key=string_literal:a value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=get }",
        },
        .{
            "static set [k](v) {}",
            "method_definition{ key=identifier:k value=function_expression{" ++
                " params=[identifier:v] body=block_statement[] } kind=set is_computed" ++
                " is_static }",
        },
        .{
            "*#g() {}",
            "method_definition{ key=private_identifier:g value=function_expression{ params=[]" ++
                " body=block_statement[] is_generator } kind=method }",
        },
        .{
            "1n = 2",
            "property_definition{ key=bigint_literal:1n value=numeric_literal:2 }",
        },
        .{
            "static #x;",
            "property_definition{ key=private_identifier:x is_static }",
        },
        .{
            "static { a }",
            "static_block[expression_statement(identifier:a)]",
        },
    };
    for (cases) |case| {
        try expectEqualStrings(case[1], try parse_element_source(gpa, case[0], false, &buffer));
    }
}

test "parse_class_element erases type parameters, `?`, `!` and field types" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const cases = [_][2][]const u8{
        .{
            "m<T extends U>(a: T): T {}",
            "method_definition{ key=identifier:m value=function_expression{" ++
                " params=[identifier:a] body=block_statement[] } kind=method }",
        },
        .{
            "static public<T>() {}",
            "method_definition{ key=identifier:public value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method is_static }",
        },
        .{
            "get<T>() {}",
            "method_definition{ key=identifier:get value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method }",
        },
        .{
            "m?() {}",
            "method_definition{ key=identifier:m value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method }",
        },
        .{
            "#a?: number;",
            "property_definition{ key=private_identifier:a }",
        },
        .{
            "a!: string",
            "property_definition{ key=identifier:a }",
        },
        .{
            "static a: { b: number } = { b: 1 }",
            "property_definition{ key=identifier:a value=object_expression[property{" ++
                " key=identifier:b value=numeric_literal:1 kind=init }] is_static }",
        },
    };
    for (cases) |case| {
        try expectEqualStrings(case[1], try parse_element_source(gpa, case[0], false, &buffer));
    }
}

test "parse_class_element erases TypeScript's modifiers before and after static" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const cases = [_][2][]const u8{
        .{
            "public m() {}",
            "method_definition{ key=identifier:m value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method }",
        },
        .{
            "private static readonly x = 1",
            "property_definition{ key=identifier:x value=numeric_literal:1 is_static }",
        },
        .{
            "static protected override async *m() {}",
            "method_definition{ key=identifier:m value=function_expression{ params=[]" ++
                " body=block_statement[] is_async is_generator } kind=method is_static }",
        },
        .{
            "public get [k]() {}",
            "method_definition{ key=identifier:k value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=get is_computed }",
        },
        .{
            "readonly #a = 1",
            "property_definition{ key=private_identifier:a value=numeric_literal:1 }",
        },
        .{
            "protected 'b'?: string",
            "property_definition{ key=string_literal:b }",
        },
    };
    for (cases) |case| {
        try expectEqualStrings(case[1], try parse_element_source(gpa, case[0], false, &buffer));
    }
}

test "parse_class_element reads a modifier word with no name after it as a name" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const cases = [_][2][]const u8{
        .{
            "readonly = 3",
            "property_definition{ key=identifier:readonly value=numeric_literal:3 }",
        },
        .{
            "public;",
            "property_definition{ key=identifier:public }",
        },
        .{
            "declare() {}",
            "method_definition{ key=identifier:declare value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method }",
        },
        .{
            "static abstract",
            "property_definition{ key=identifier:abstract is_static }",
        },
        .{
            "private readonly",
            "property_definition{ key=identifier:readonly }",
        },
    };
    for (cases) |case| {
        try expectEqualStrings(case[1], try parse_element_source(gpa, case[0], false, &buffer));
    }
    try expectEqual(2, try parse_elements(gpa, "public\nx"));
    try expectEqual(2, try parse_elements(gpa, "override\nm() {}"));
}

test "parse_class_element erases signatures and abstract and declared elements" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const cases = [_][2][]const u8{
        .{ "m(a: string): void;", "null" },
        .{ "constructor(a: string)", "null" },
        .{ "abstract m(): void;", "null" },
        .{ "protected abstract get x(): number", "null" },
        .{ "abstract x: number;", "null" },
        .{ "declare y: string", "null" },
        .{ "static declare z", "null" },
        .{ "declare readonly #w: number", "null" },
    };
    for (cases) |case| {
        try expectEqualStrings(case[1], try parse_element_source(gpa, case[0], false, &buffer));
    }
    try expect_elements_error("abstract x = ", false, 1, 14);
}

test "parse_class_element erases index signatures and reads computed names" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const cases = [_][2][]const u8{
        .{ "[key: string]: unknown;", "null" },
        .{ "static [key: string]: number", "null" },
        .{ "readonly [i: number]: string;", "null" },
        .{
            "[a]() {}",
            "method_definition{ key=identifier:a value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method is_computed }",
        },
        .{
            "[a] = 1",
            "property_definition{ key=identifier:a value=numeric_literal:1 is_computed }",
        },
        .{
            "[a + b]: number",
            "property_definition{ key=binary_expression{ operator=+ left=identifier:a" ++
                " right=identifier:b } is_computed }",
        },
    };
    for (cases) |case| {
        try expectEqualStrings(case[1], try parse_element_source(gpa, case[0], false, &buffer));
    }
    try expect_elements_error("[key: string]", false, 1, 14);
    try expect_elements_error("[key: string]: number x", false, 1, 23);
    try expect_elements_error("[a b", false, 1, 4);
    try expect_elements_error("async [k: string]: T", false, 1, 9);
}

test "__parse_class_element_index_signature returns null for an index signature" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "[k: T]: U; [k]");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    try expectEqual(null, try parse_classes.__parse_class_element_index_signature(gpa, parser));
    try expectEqual(12, parser.current.location.column);
    const key = try parse_classes.__parse_class_element_index_signature(gpa, parser);
    try expect_tree(&test_parser, key.?, "identifier:k");
    try expectEqual(.end_of_file, parser.current.kind);
}

test "parse_class_element allows constructor signatures before the one constructor" {
    const gpa = std.testing.allocator;
    try expectEqual(
        3,
        try parse_elements(
            gpa,
            "constructor(a: string); constructor(a: number); constructor(a) {}",
        ),
    );
    try expect_elements_error("constructor() {} constructor(a: string);", false, 1, 18);
    try expect_elements_error("constructor(); constructor() {} constructor() {}", false, 1, 33);
}

test "__parse_class_element_modifiers reads modifiers before a name or `*` on their line" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "public readonly a abstract *b declare 1 private\nc override = protected",
    );
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    try expect(!try parse_classes.__parse_class_element_modifiers(gpa, parser));
    try expect(parse_types.is_contextual_word(&parser.current, "a"));
    try skip_tokens(gpa, &test_parser, 1);
    try expect(try parse_classes.__parse_class_element_modifiers(gpa, parser));
    try expectEqual(.star, parser.current.kind);
    try skip_tokens(gpa, &test_parser, 2);
    try expect(try parse_classes.__parse_class_element_modifiers(gpa, parser));
    try expectEqual(.numeric_literal, parser.current.kind);
    try skip_tokens(gpa, &test_parser, 1);
    try expect(!try parse_classes.__parse_class_element_modifiers(gpa, parser));
    try expect(parse_types.is_contextual_word(&parser.current, "private"));
    try skip_tokens(gpa, &test_parser, 2);
    try expect(!try parse_classes.__parse_class_element_modifiers(gpa, parser));
    try expect(parse_types.is_contextual_word(&parser.current, "override"));
}

//
// Reads `source` with a parser and returns whether its first token is a class element modifier,
// by __parse_class_element_is_modifier_word.
//
fn is_modifier_word(source: []const u8) !bool {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    return parse_classes.__parse_class_element_is_modifier_word(&test_parser.parser);
}

test "__parse_class_element_is_modifier_word accepts the seven modifiers with no escape" {
    const words = [_][]const u8{
        "public", "private", "protected", "readonly", "override", "abstract", "declare",
    };
    for (words) |word| {
        try expect(try is_modifier_word(word));
    }
    try expect(!try is_modifier_word("static"));
    try expect(!try is_modifier_word("publics"));
    try expect(!try is_modifier_word("p\\u0075blic"));
    try expect(!try is_modifier_word("'public'"));
    try expect(!try is_modifier_word("#public"));
}

test "parse_class_element refuses bad type parameters and field types" {
    try expect_elements_error("m<>() {}", false, 1, 3);
    try expect_elements_error("get m<T>() {}", false, 1, 6);
    try expect_elements_error("constructor<T>() {}", false, 1, 12);
    try expect_elements_error("a: = 1", false, 1, 4);
}

test "parse_class_element reads static, async, get and set as names" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const cases = [_][2][]const u8{
        .{
            "static() {}",
            "method_definition{ key=identifier:static value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method }",
        },
        .{
            "static static() {}",
            "method_definition{ key=identifier:static value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method is_static }",
        },
        .{
            "static = 1",
            "property_definition{ key=identifier:static value=numeric_literal:1 }",
        },
        .{
            "static async;",
            "property_definition{ key=identifier:async is_static }",
        },
        .{
            "async() {}",
            "method_definition{ key=identifier:async value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method }",
        },
        .{
            "async\n",
            "property_definition{ key=identifier:async }",
        },
        .{
            "get() {}",
            "method_definition{ key=identifier:get value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=method }",
        },
        .{
            "set = 1;",
            "property_definition{ key=identifier:set value=numeric_literal:1 }",
        },
        .{
            "get get() {}",
            "method_definition{ key=identifier:get value=function_expression{ params=[]" ++
                " body=block_statement[] } kind=get }",
        },
        .{
            "st\\u0061tic m() {}",
            "",
        },
    };
    for (cases[0 .. cases.len - 1]) |case| {
        try expectEqualStrings(case[1], try parse_element_source(gpa, case[0], false, &buffer));
    }
    // A modifier with an escape in it is a name, so a name after it needs a `;` or a line break.
    try expect_elements_error(cases[cases.len - 1][0], false, 1, 13);
}

test "parse_class_element ends a field at a line break and `async` before one" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a\nb = 1\nasync\nc() {}\nget\nd() {}");
    defer deinit_test_parser(gpa, &test_parser);

    var class_state: ClassState = .{
        .has_super_class = false,
        .has_constructor = false,
        .private_names = .empty,
    };
    defer class_state.private_names.deinit(gpa);

    const parser = &test_parser.parser;
    const expected = [_][]const u8{
        "property_definition{ key=identifier:a }",
        "property_definition{ key=identifier:b value=numeric_literal:1 }",
        "property_definition{ key=identifier:async }",
        "method_definition{ key=identifier:c value=function_expression{ params=[]" ++
            " body=block_statement[] } kind=method }",
        "method_definition{ key=identifier:d value=function_expression{ params=[]" ++
            " body=block_statement[] } kind=get }",
    };
    for (expected) |text| {
        const element = try parse_classes.parse_class_element(gpa, parser, &class_state);
        try expect_tree(&test_parser, element.?, text);
    }
    try expectEqual(.end_of_file, parser.current.kind);
}

test "parse_class_element refuses what is no class element" {
    try expect_elements_error("a b", false, 1, 3);
    try expect_elements_error("async a", false, 1, 8);
    try expect_elements_error("get *a() {}", false, 1, 5);
    try expect_elements_error("async get a() {}", false, 1, 11);
    try expect_elements_error("#constructor() {}", false, 1, 1);
    try expect_elements_error("x = arguments", false, 1, 5);
    try expect_elements_error("static { await }", false, 1, 10);
}

test "__parse_class_element_is_name_start accepts what can start an element name" {
    const gpa = std.testing.allocator;
    const cases = [_]struct {
        source: []const u8,
        is_name_start: bool,
    }{
        .{
            .source = "a",
            .is_name_start = true,
        },
        .{
            .source = "#a",
            .is_name_start = true,
        },
        .{
            .source = "'a'",
            .is_name_start = true,
        },
        .{
            .source = "1",
            .is_name_start = true,
        },
        .{
            .source = "1n",
            .is_name_start = true,
        },
        .{
            .source = "[",
            .is_name_start = true,
        },
        .{
            .source = "(",
            .is_name_start = false,
        },
        .{
            .source = "*",
            .is_name_start = false,
        },
        .{
            .source = "=",
            .is_name_start = false,
        },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        try expectEqual(
            case.is_name_start,
            parse_classes.__parse_class_element_is_name_start(&test_parser.parser),
        );
    }
}

test "__parse_class_element_private_name reads a private name other than #constructor" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "#a #constructor");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const name = try parse_classes.__parse_class_element_private_name(gpa, parser);
    try expect_tree(&test_parser, name, "private_identifier:a");
    const result = parse_classes.__parse_class_element_private_name(gpa, parser);
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, 1, 4);
}

test "__parse_class_element_method enforces the rules of constructors and prototype" {
    try expect_elements_error("get constructor() {}", false, 1, 5);
    try expect_elements_error("set 'constructor'(v) {}", false, 1, 5);
    try expect_elements_error("*constructor() {}", false, 1, 2);
    try expect_elements_error("async constructor() {}", false, 1, 7);
    try expect_elements_error("constructor() {} 'constructor'() {}", false, 1, 18);
    try expect_elements_error("static prototype() {}", false, 1, 8);
    try expect_elements_error("static get 'prototype'() {}", false, 1, 12);
    try expect_elements_error("constructor() { super() }", false, 1, 17);
    try expect_elements_error("m() { super() }", true, 1, 7);
    try expect_elements_error("async m = 1", false, 1, 9);
    try expect_elements_error("#m() {} get #m() {}", false, 1, 13);
}

test "__parse_class_element_method reads constructors and methods named like them" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "method_definition{ key=identifier:constructor value=function_expression{ params=[]" ++
            " body=block_statement[expression_statement(call_expression{ callee=super" ++
            " arguments=[] })] } kind=constructor }",
        try parse_element_source(gpa, "constructor() { super() }", true, &buffer),
    );
    try expectEqualStrings(
        "method_definition{ key=string_literal:constructor value=function_expression{" ++
            " params=[] body=block_statement[] } kind=constructor }",
        try parse_element_source(gpa, "'constructor'() {}", false, &buffer),
    );
    try expectEqualStrings(
        "method_definition{ key=identifier:constructor value=function_expression{ params=[]" ++
            " body=block_statement[] is_async } kind=method is_static }",
        try parse_element_source(gpa, "static async constructor() {}", false, &buffer),
    );
    try expectEqualStrings(
        "method_definition{ key=string_literal:constructor value=function_expression{" ++
            " params=[] body=block_statement[] } kind=get is_computed }",
        try parse_element_source(gpa, "get ['constructor']() {}", false, &buffer),
    );
    try expectEqualStrings(
        "method_definition{ key=identifier:prototype value=function_expression{ params=[]" ++
            " body=block_statement[] } kind=method }",
        try parse_element_source(gpa, "prototype() {}", false, &buffer),
    );
}

test "__parse_class_element_field enforces the rules of field names and initializers" {
    try expect_elements_error("constructor", false, 1, 1);
    try expect_elements_error("static 'constructor' = 1", false, 1, 8);
    try expect_elements_error("static prototype", false, 1, 8);
    try expect_elements_error("#a; #a = 1", false, 1, 5);
    try expect_elements_error("a = super()", true, 1, 5);
    try expect_elements_error("a = () => arguments", false, 1, 11);
    try expect_elements_error("a = await", false, 1, 5);
    try expect_elements_error("a = 1 b", false, 1, 7);
}

test "__parse_class_element_field reads field initializers in a context of their own" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "property_definition{ key=identifier:prototype value=member_expression{" ++
            " object=super property=identifier:x } }",
        try parse_element_source(gpa, "prototype = super.x", false, &buffer),
    );
    try expectEqualStrings(
        "property_definition{ key=string_literal:prototype value=arrow_function_expression{" ++
            " params=[] body=meta_property{ meta=identifier:new property=identifier:target }" ++
            " is_expression } is_computed is_static }",
        try parse_element_source(gpa, "static ['prototype'] = () => new.target", false, &buffer),
    );
}

test "__parse_class_element_field_initializer keeps out what the expression around noted" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a + b");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const location: SourceLocation = .{
        .line = 7,
        .column = 7,
    };
    parser.context.in_function = false;
    parser.context.forbids_arguments = true;
    parser.yield_or_await_location = location;
    parser.cover_initializer_location = location;
    const value = try parse_classes.__parse_class_element_field_initializer(gpa, parser);
    try expect_tree(
        &test_parser,
        value,
        "binary_expression{ operator=+ left=identifier:a right=identifier:b }",
    );
    try expectEqual(location, parser.yield_or_await_location.?);
    try expectEqual(location, parser.cover_initializer_location.?);
}

//
// Builds an element whose key is the node `key` of `test_parser`'s tree.
//
fn element_with_key(key: NodeIndex, is_computed: bool, is_static: bool) Element {
    return .{
        .location = .{
            .line = 1,
            .column = 1,
        },
        .key = key,
        .is_computed = is_computed,
        .is_static = is_static,
    };
}

test "__is_key_named compares identifier and string keys that are not computed" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const location: SourceLocation = .{
        .line = 1,
        .column = 1,
    };
    const name = try syntax_tree.add_string(gpa, parser.tree, "constructor");
    const identifier = try parser_module.add_node(gpa, parser, location, .{
        .identifier = name,
    });
    const string = try parser_module.add_node(gpa, parser, location, .{
        .string_literal = name,
    });
    const private = try parser_module.add_node(gpa, parser, location, .{
        .private_identifier = name,
    });
    const cases = [_]struct {
        key: NodeIndex,
        is_computed: bool,
        name: []const u8,
        is_named: bool,
    }{
        .{
            .key = identifier,
            .is_computed = false,
            .name = "constructor",
            .is_named = true,
        },
        .{
            .key = string,
            .is_computed = false,
            .name = "constructor",
            .is_named = true,
        },
        .{
            .key = string,
            .is_computed = true,
            .name = "constructor",
            .is_named = false,
        },
        .{
            .key = private,
            .is_computed = false,
            .name = "constructor",
            .is_named = false,
        },
        .{
            .key = identifier,
            .is_computed = false,
            .name = "prototype",
            .is_named = false,
        },
    };
    for (cases) |case| {
        const element = element_with_key(case.key, case.is_computed, false);
        try expectEqual(case.is_named, parse_classes.__is_key_named(parser, element, case.name));
    }
}

test "__declare_private_name lets one getter and one setter of the same staticness share a name" {
    const gpa = std.testing.allocator;
    const cases = [_]struct {
        source: []const u8,
        column: u64,
    }{
        .{
            .source = "get #a() {} set #a(v) {} static set #b(v) {} static get #b() {} #c; d",
            .column = 0,
        },
        .{
            .source = "get #a() {} static set #a(v) {}",
            .column = 24,
        },
        .{
            .source = "static get #a() {} set #a(v) {}",
            .column = 24,
        },
        .{
            .source = "get #a() {} get #a() {}",
            .column = 17,
        },
        .{
            .source = "set #a(v) {} get #a() {} set #a(v) {}",
            .column = 30,
        },
        .{
            .source = "#a() {} set #a(v) {}",
            .column = 13,
        },
        .{
            .source = "static set #a(v) {} static #a",
            .column = 28,
        },
    };
    for (cases) |case| {
        if (case.column == 0) {
            _ = try parse_elements(gpa, case.source);
        } else {
            try expect_elements_error(case.source, false, 1, case.column);
        }
    }
}

//
// Parses every class element in `source` with parse_class_element against one class state and
// returns how many it read.
//
fn parse_elements(gpa: Allocator, source: []const u8) !u32 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    var class_state: ClassState = .{
        .has_super_class = false,
        .has_constructor = false,
        .private_names = .empty,
    };
    defer class_state.private_names.deinit(gpa);

    var count: u32 = 0;
    while (test_parser.parser.current.kind != .end_of_file) {
        _ = try parse_classes.parse_class_element(gpa, &test_parser.parser, &class_state);
        count += 1;
    }
    return count;
}

test "__declare_private_name frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_elements_with_allocator,
        .{},
    );
}

//
// Parses elements with many private names with the allocator under test, for
// checkAllAllocationFailures.
//
fn parse_elements_with_allocator(gpa: Allocator) !void {
    const count = try parse_elements(
        gpa,
        "#a; #b; #c; #d; #e; #f; #g; #h; #i; #j; get #k() {} set #k(v) {}" ++
            " [k: string]: number; [a]() {}",
    );
    try expectEqual(14, count);
}

test "parse_static_block reads statements in the context of a static block" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "static_block[variable_declaration{ kind=var declarations=[variable_declarator{" ++
            " id=identifier:a init=member_expression{ object=super property=identifier:b } }]" ++
            " } expression_statement(meta_property{ meta=identifier:new" ++
            " property=identifier:target })]",
        try parse_element_source(gpa, "static { var a = super.b; new.target }", false, &buffer),
    );
    try expect_elements_error("static { return }", false, 1, 10);
    try expect_elements_error("static { arguments }", false, 1, 10);
    try expect_elements_error("static { () => await }", false, 1, 16);
    try expect_elements_error("static { super() }", true, 1, 10);
    try expect_elements_error("static { a", false, 1, 11);
    try expect_elements_error("static { let a; var a }", false, 1, 21);
}

test "parse_static_block takes the location of `static`" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "static {}");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const location: SourceLocation = .{
        .line = 4,
        .column = 2,
    };
    try parser_module.advance(gpa, parser);
    const block = try parse_classes.parse_static_block(gpa, parser, location);
    try expectEqual(location, syntax_tree.node_at(&test_parser.tree, block).location);
    try expectEqual(.end_of_file, parser.current.kind);
}

test "__parse_static_block_statements reads statements in the context already in place" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "{ a; b }");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    parser.context.in_static_block = true;
    const statements = try parse_classes.__parse_static_block_statements(gpa, parser);
    try expectEqual(2, statements.count);
    try expectEqual(0, parser.scope_state.scopes.items.len);
}

//
// Parses the statements `test_parser` reads one after another and checks the private names of
// each with check_private_names, returning the first error.
//
fn check_private_names_items(test_parser: *TestParser, gpa: Allocator) !void {
    const parser = &test_parser.parser;
    while (parser.current.kind != .end_of_file) {
        const item = try parse_statements.parse_statement_list_item(gpa, parser);
        try parse_classes.check_private_names(gpa, parser, item);
        syntax_tree.clear_tree(parser.tree);
    }
}

//
// Checks that the private names in `source` are all declared.
//
fn expect_private_names_valid(source: []const u8) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try check_private_names_items(&test_parser, gpa);
}

//
// Checks that a private name in `source` at `line` and `column` is not declared.
//
fn expect_private_names_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    try expectError(error.InvalidSyntax, check_private_names_items(&test_parser, gpa));
    try expect_location(&test_parser, line, column);
}

test "check_private_names accepts names a class around the use declares" {
    try expect_private_names_valid("a.b; f(1);");
    try expect_private_names_valid("class A { #a; m() { return this.#a } }");
    try expect_private_names_valid("class A { m() { return #a in this } #a() {} }");
    try expect_private_names_valid(
        "class A { static #a = 1; m() { class B { n() { this.#a; } } } }",
    );
    try expect_private_names_valid("class A { get #a() {} set #a(v) {} m() { this.#a } }");
    try expect_private_names_valid("(class { #a; [this.#a]() {} })");
    try expect_private_names_valid("class A { #a; m() { class B extends this.#a {} } }");
    try expect_private_names_valid(
        "class A { #a; m() { class B { #b; } class C { n() { this.#a } } } }",
    );
}

test "check_private_names refuses names no class around the use declares" {
    try expect_private_names_error("this.#a", 1, 6);
    try expect_private_names_error("function f() { return #a in this }", 1, 23);
    try expect_private_names_error("class A { m() { this.#a } }", 1, 22);
    try expect_private_names_error("class A { m() { class B { #a } this.#a } }", 1, 37);
    try expect_private_names_error("class A extends this.#a { #a }", 1, 22);
    try expect_private_names_error("class A { #a }\nclass B { m() { this.#a } }", 2, 22);
    try expect_private_names_error("class A { #a = this?.b.#c }", 1, 24);
}

//
// Checks the private names of a nested class with the allocator under test, for
// checkAllAllocationFailures.
//
fn check_private_names_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "class A { #a; #b; #c; m() { class B { #a; #d; n() { this.#a + this.#b } } } }",
    );
    defer deinit_test_parser(gpa, &test_parser);

    try check_private_names_items(&test_parser, gpa);
}

test "check_private_names frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        check_private_names_with_allocator,
        .{},
    );
}

//
// Parses the statement in `source` and returns the steps __check_private_names_push_children
// pushes for its expression, or for the statement when it holds no expression, keeping
// `names_count` names, written as text in `buffer`.
//
fn push_children_source(
    gpa: Allocator,
    source: []const u8,
    names_count: u32,
    buffer: []u8,
) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    var item = try parse_statements.parse_statement_list_item(gpa, parser);
    const node = syntax_tree.node_at(&test_parser.tree, item);
    if (node.data == .expression_statement) {
        item = node.data.expression_statement;
    }
    var stack: std.ArrayList(WalkStep) = .empty;
    defer stack.deinit(gpa);

    try parse_classes.__check_private_names_push_children(
        gpa,
        &stack,
        &test_parser.tree,
        item,
        names_count,
    );
    return write_steps(&test_parser, stack.items, buffer);
}

//
// Writes `steps`, last first, the order they are taken in, as the type of each visited node, `+`
// for entering a class and `-` and a count for leaving one.
//
fn write_steps(test_parser: *TestParser, steps: []const WalkStep, buffer: []u8) ![]const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    var index = steps.len;
    while (index > 0) {
        index -= 1;
        switch (steps[index]) {
            .visit => |visited| {
                const data = syntax_tree.node_at(&test_parser.tree, visited).data;
                try writer.print("{s} ", .{@tagName(data)});
            },
            .enter_class => {
                try writer.writeAll("+ ");
            },
            .leave_class => |count| {
                try writer.print("-{d} ", .{count});
            },
        }
    }
    return writer.buffered();
}

test "__check_private_names_push_children walks every child in source order" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "identifier + property_definition property_definition -2 ",
        try push_children_source(gpa, "class A extends B { #a; b; }", 2, &buffer),
    );
    try expectEqualStrings(
        "identifier binary_expression ",
        try push_children_source(gpa, "a = b + c", 0, &buffer),
    );
    try expectEqualStrings(
        "identifier template_literal ",
        try push_children_source(gpa, "f`a${b}`", 0, &buffer),
    );
    try expectEqualStrings(
        "identifier block_statement ",
        try push_children_source(gpa, "if (a) {}", 0, &buffer),
    );
    try expectEqualStrings(
        "",
        try push_children_source(gpa, "debugger;", 0, &buffer),
    );
}

test "__check_private_names_push_children enters and leaves a class after its extends" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "(class extends B { #a; b = 1; #c() {} [d]() {} })");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const item = try parse_statements.parse_statement_list_item(gpa, parser);
    const class = syntax_tree.node_at(&test_parser.tree, item).data.expression_statement;
    var stack: std.ArrayList(WalkStep) = .empty;
    defer stack.deinit(gpa);

    var buffer: [4096]u8 = undefined;
    try parse_classes.__check_private_names_push_children(gpa, &stack, parser.tree, class, 3);
    try expectEqualStrings(
        "identifier + property_definition property_definition method_definition" ++
            " method_definition -3 ",
        try write_steps(&test_parser, stack.items, &buffer),
    );
    // A field with a private name pushes only its value, and one with no value nothing.
    const elements = syntax_tree.node_list_items(
        parser.tree,
        syntax_tree.node_at(parser.tree, class).data.class_expression.body,
    );
    const expected = [_][]const u8{
        "",
        "identifier numeric_literal ",
        "function_expression ",
        "identifier function_expression ",
    };
    for (elements, expected) |element, text| {
        stack.clearRetainingCapacity();
        try parse_classes.__check_private_names_push_children(
            gpa,
            &stack,
            parser.tree,
            element,
            0,
        );
        try expectEqualStrings(text, try write_steps(&test_parser, stack.items, &buffer));
    }
}

test "__push_children pushes the nodes of every kind of field" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const names = [_][]const u8{ "a", "b", "c" };
    var nodes: [3]NodeIndex = undefined;
    for (names, 0..) |name, index| {
        const reference = try syntax_tree.add_string(gpa, parser.tree, name);
        nodes[index] = try parser_module.add_node(gpa, parser, .{
            .line = 1,
            .column = 1,
        }, .{
            .identifier = reference,
        });
    }
    const list = try syntax_tree.add_node_list(gpa, parser.tree, nodes[1..]);
    var stack: std.ArrayList(WalkStep) = .empty;
    defer stack.deinit(gpa);

    const nothing: ?NodeIndex = null;
    try parse_classes.__push_children(gpa, &stack, parser.tree, nothing);
    try parse_classes.__push_children(gpa, &stack, parser.tree, true);
    try parse_classes.__push_children(gpa, &stack, parser.tree, syntax_tree.UnaryOperator.void);
    const function: syntax_tree.Function = .{
        .id = nodes[0],
        .params = list,
        .body = nodes[0],
        .is_async = false,
        .is_generator = false,
    };
    try parse_classes.__push_children(gpa, &stack, parser.tree, function);
    try expectEqual(4, stack.items.len);
    const order = [_]NodeIndex{ nodes[0], nodes[1], nodes[2], nodes[0] };
    for (order, 0..) |expected, position| {
        try expectEqual(expected, stack.items[stack.items.len - 1 - position].visit);
    }
}

test "__push_list pushes the nodes of a list last first" {
    const gpa = std.testing.allocator;
    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    defer syntax_tree.deinit_tree(gpa, &tree);

    const list = try syntax_tree.add_node_list(gpa, &tree, &.{ 4, 5, 6 });
    var stack: std.ArrayList(WalkStep) = .empty;
    defer stack.deinit(gpa);

    try parse_classes.__push_list(gpa, &stack, &tree, list);
    try parse_classes.__push_list(gpa, &stack, &tree, syntax_tree.empty_node_list);
    try expectEqual(3, stack.items.len);
    try expectEqual(6, stack.items[0].visit);
    try expectEqual(4, stack.items[2].visit);
}

test "__check_private_names_enter_class and leave_class add and take back a class's names" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    const source = "(class { #a; get #b() {} set #b(v) {} c; static {} })";
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const item = try parse_statements.parse_statement_list_item(gpa, parser);
    const class = syntax_tree.node_at(parser.tree, item).data.expression_statement;
    const context: parse_classes.StringReferenceContext = .{
        .tree = parser.tree,
    };
    var declared: parse_classes.DeclaredPrivateNames = .{
        .counts = .empty,
        .names = .empty,
    };
    defer declared.counts.deinit(gpa);
    defer declared.names.deinit(gpa);

    try parse_classes.__check_private_names_enter_class(gpa, &declared, parser.tree, class);
    try expectEqual(3, declared.names.items.len);
    try expectEqual(2, declared.counts.count());
    const b = declared.names.items[1];
    try expectEqual(2, declared.counts.getContext(b, context).?);
    try parse_classes.__check_private_names_enter_class(gpa, &declared, parser.tree, class);
    try expectEqual(6, declared.names.items.len);
    parse_classes.__check_private_names_leave_class(&declared, parser.tree, 3);
    try expectEqual(3, declared.names.items.len);
    try expectEqual(2, declared.counts.getContext(b, context).?);
    parse_classes.__check_private_names_leave_class(&declared, parser.tree, 0);
    try expectEqual(0, declared.names.items.len);
    try expectEqual(0, declared.counts.count());
}

//
// The kinds of key add_key can make: an identifier, a string literal or a private name.
//
const KeyKind = enum { identifier, string, private };

//
// Adds an identifier, string or private name node named `name` to the tree of `parser`, as the
// key of an element that a test hands straight to an element helper.
//
fn add_key(
    gpa: Allocator,
    parser: *Parser,
    kind: KeyKind,
    name: []const u8,
) !NodeIndex {
    const location: SourceLocation = .{
        .line = 1,
        .column = 1,
    };
    const reference = try syntax_tree.add_string(gpa, parser.tree, name);
    return switch (kind) {
        .identifier => parser_module.add_node(gpa, parser, location, .{ .identifier = reference }),
        .string => parser_module.add_node(gpa, parser, location, .{
            .string_literal = reference,
        }),
        .private => parser_module.add_node(gpa, parser, location, .{
            .private_identifier = reference,
        }),
    };
}

//
// Calls __parse_class_element_method by name on the parameters and body in `source`, for an
// element whose key is the identifier `name`, and checks the node it returns, or, with
// `expected` null, that it fails at `column` of line 1.
//
fn expect_method(
    source: []const u8,
    name: []const u8,
    is_static: bool,
    modifiers: parse_classes.MethodModifiers,
    has_super_class: bool,
    expected: ?[]const u8,
    column: u64,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    var class_state: ClassState = .{
        .has_super_class = has_super_class,
        .has_constructor = false,
        .private_names = .empty,
    };
    defer class_state.private_names.deinit(gpa);

    const parser = &test_parser.parser;
    const key = try add_key(gpa, parser, .identifier, name);
    const element = element_with_key(key, false, is_static);
    const result = parse_classes.__parse_class_element_method(
        gpa,
        parser,
        &class_state,
        element,
        modifiers,
    );
    if (expected) |text| {
        const node = try result;
        try expect_tree(&test_parser, node.?, text);
        try expectEqual(.end_of_file, parser.current.kind);
        return;
    }
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, 1, column);
}

test "__parse_class_element_method called directly builds methods and the constructor" {
    const method: parse_classes.MethodModifiers = .{
        .kind = .method,
        .is_async = false,
        .is_generator = false,
    };
    try expect_method(
        "() {}",
        "m",
        false,
        method,
        false,
        "method_definition{ key=identifier:m value=function_expression{ params=[]" ++
            " body=block_statement[] } kind=method }",
        0,
    );
    try expect_method(
        "() { super() }",
        "constructor",
        false,
        method,
        true,
        "method_definition{ key=identifier:constructor value=function_expression{ params=[]" ++
            " body=block_statement[expression_statement(call_expression{ callee=super" ++
            " arguments=[] })] } kind=constructor }",
        0,
    );
    try expect_method(
        "() {}",
        "x",
        false,
        .{
            .kind = .get,
            .is_async = false,
            .is_generator = false,
        },
        false,
        "method_definition{ key=identifier:x value=function_expression{ params=[]" ++
            " body=block_statement[] } kind=get }",
        0,
    );
    try expect_method(
        "(v) {}",
        "x",
        true,
        .{
            .kind = .set,
            .is_async = false,
            .is_generator = false,
        },
        false,
        "method_definition{ key=identifier:x value=function_expression{" ++
            " params=[identifier:v] body=block_statement[] } kind=set is_static }",
        0,
    );
    try expect_method(
        "() { yield; await 1 }",
        "g",
        false,
        .{
            .kind = .method,
            .is_async = true,
            .is_generator = true,
        },
        false,
        "method_definition{ key=identifier:g value=function_expression{ params=[]" ++
            " body=block_statement[expression_statement(yield_expression{ })" ++
            " expression_statement(await_expression(numeric_literal:1))] is_async" ++
            " is_generator } kind=method }",
        0,
    );
}

test "__parse_class_element_method called directly reports each of its errors" {
    const plain: parse_classes.MethodModifiers = .{
        .kind = .method,
        .is_async = false,
        .is_generator = false,
    };
    try expect_method("() {}", "constructor", false, .{
        .kind = .get,
        .is_async = false,
        .is_generator = false,
    }, false, null, 1);
    try expect_method("() {}", "constructor", false, .{
        .kind = .method,
        .is_async = false,
        .is_generator = true,
    }, false, null, 1);
    try expect_method("() {}", "constructor", false, .{
        .kind = .method,
        .is_async = true,
        .is_generator = false,
    }, false, null, 1);
    try expect_method("() {}", "prototype", true, plain, false, null, 1);
    try expect_method("x", "m", false, plain, false, null, 1);
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "x");
    defer deinit_test_parser(gpa, &test_parser);

    var class_state: ClassState = .{
        .has_super_class = false,
        .has_constructor = false,
        .private_names = .empty,
    };
    defer class_state.private_names.deinit(gpa);

    const parser = &test_parser.parser;
    const key = try add_key(gpa, parser, .identifier, "m");
    const result = parse_classes.__parse_class_element_method(
        gpa,
        parser,
        &class_state,
        element_with_key(key, false, false),
        plain,
    );
    try expectError(error.InvalidSyntax, result);
    try expectEqualStrings("Expected `(` here.", test_parser.diagnostic.message);
}

test "__parse_class_element_method called directly refuses a second constructor" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "() {}");
    defer deinit_test_parser(gpa, &test_parser);

    var class_state: ClassState = .{
        .has_super_class = false,
        .has_constructor = true,
        .private_names = .empty,
    };
    defer class_state.private_names.deinit(gpa);

    const parser = &test_parser.parser;
    const key = try add_key(gpa, parser, .string, "constructor");
    const result = parse_classes.__parse_class_element_method(
        gpa,
        parser,
        &class_state,
        element_with_key(key, false, false),
        .{
            .kind = .method,
            .is_async = false,
            .is_generator = false,
        },
    );
    try expectError(error.InvalidSyntax, result);
    try expectEqualStrings(
        "A class can have only one constructor.",
        test_parser.diagnostic.message,
    );
}

//
// Calls __parse_class_element_field by name on the rest of a field in `source`, for an element
// whose key is a `kind` key named `name`, and checks the node it returns, or, with `expected`
// null, that it fails at `column` of line 1 with `message`.
//
fn expect_field(
    source: []const u8,
    kind: KeyKind,
    name: []const u8,
    is_static: bool,
    expected: ?[]const u8,
    column: u64,
    message: []const u8,
) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    var class_state: ClassState = .{
        .has_super_class = false,
        .has_constructor = false,
        .private_names = .empty,
    };
    defer class_state.private_names.deinit(gpa);

    const parser = &test_parser.parser;
    const key = try add_key(gpa, parser, kind, name);
    const element = element_with_key(key, false, is_static);
    const result = parse_classes.__parse_class_element_field(gpa, parser, &class_state, element);
    if (expected) |text| {
        const node = try result;
        try expect_tree(&test_parser, node, text);
        try expectEqual(.end_of_file, parser.current.kind);
        return;
    }
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, 1, column);
    try expectEqualStrings(message, test_parser.diagnostic.message);
}

test "__parse_class_element_field called directly reads a field with and without a value" {
    try expect_field(
        ";",
        .identifier,
        "a",
        false,
        "property_definition{ key=identifier:a }",
        0,
        "",
    );
    try expect_field(
        "= 1 + 2;",
        .string,
        "b",
        false,
        "property_definition{ key=string_literal:b value=binary_expression{ operator=+" ++
            " left=numeric_literal:1 right=numeric_literal:2 } }",
        0,
        "",
    );
    try expect_field(
        "",
        .private,
        "#c",
        true,
        "property_definition{ key=private_identifier:#c is_static }",
        0,
        "",
    );
}

test "__parse_class_element_field called directly reports each of its errors" {
    try expect_field(
        "",
        .identifier,
        "constructor",
        false,
        null,
        1,
        "A class field cannot be named `constructor`.",
    );
    try expect_field(
        "",
        .string,
        "prototype",
        true,
        null,
        1,
        "A static class element cannot be named `prototype`.",
    );
    try expect_field(
        "= 1 2",
        .identifier,
        "a",
        false,
        null,
        5,
        "Expected `;` or a new line here.",
    );
}

test "__declare_private_name called directly notes names and pairs getters with setters" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "");
    defer deinit_test_parser(gpa, &test_parser);

    var class_state: ClassState = .{
        .has_super_class = false,
        .has_constructor = false,
        .private_names = .empty,
    };
    defer class_state.private_names.deinit(gpa);

    const parser = &test_parser.parser;
    const public_key = try add_key(gpa, parser, .identifier, "a");
    const a = try add_key(gpa, parser, .private, "#a");
    const b = try add_key(gpa, parser, .private, "#b");
    const c = try add_key(gpa, parser, .private, "#c");

    //
    // A key that is not private is left out of the state, however often it comes.
    //
    try parse_classes.__declare_private_name(
        gpa,
        parser,
        &class_state,
        element_with_key(public_key, false, false),
        .method,
    );
    try parse_classes.__declare_private_name(
        gpa,
        parser,
        &class_state,
        element_with_key(public_key, false, false),
        .method,
    );
    try expectEqual(0, class_state.private_names.count());

    //
    // An instance setter then getter make one complete name.
    //
    try parse_classes.__declare_private_name(
        gpa,
        parser,
        &class_state,
        element_with_key(a, false, false),
        .set,
    );
    try parse_classes.__declare_private_name(
        gpa,
        parser,
        &class_state,
        element_with_key(a, false, false),
        .get,
    );

    //
    // A static getter then setter make one complete name.
    //
    try parse_classes.__declare_private_name(
        gpa,
        parser,
        &class_state,
        element_with_key(b, false, true),
        .get,
    );
    try parse_classes.__declare_private_name(
        gpa,
        parser,
        &class_state,
        element_with_key(b, false, true),
        .set,
    );
    try expectEqual(2, class_state.private_names.count());

    //
    // A complete name takes nothing more, not even a getter.
    //
    try expectError(error.InvalidSyntax, parse_classes.__declare_private_name(
        gpa,
        parser,
        &class_state,
        element_with_key(a, false, false),
        .get,
    ));
    try expectEqualStrings(
        "A class cannot declare the same private name twice.",
        test_parser.diagnostic.message,
    );

    //
    // A static getter and an instance setter do not pair.
    //
    try parse_classes.__declare_private_name(
        gpa,
        parser,
        &class_state,
        element_with_key(c, false, true),
        .get,
    );
    try expectError(error.InvalidSyntax, parse_classes.__declare_private_name(
        gpa,
        parser,
        &class_state,
        element_with_key(c, false, false),
        .set,
    ));
}

//
// Parses the class in `source` with parse_class as a declaration, and checks its private names
// when it parses, and checks that one of the two fails with `message`, so each syntax error of
// ts-parse-classes.zig is tied to its own text and not only to where it points.
//
fn expect_class_message(source: []const u8, message: []const u8) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const parser = &test_parser.parser;
    const result = parse_classes.parse_class(gpa, parser, .declaration);
    if (result) |node| {
        try expectError(error.InvalidSyntax, parse_classes.check_private_names(gpa, parser, node));
    } else |failure| {
        try expectEqual(error.InvalidSyntax, failure);
    }
    try expectEqualStrings(message, test_parser.diagnostic.message);
}

test "each syntax error of ts-parse-classes.zig gives its own message" {
    try expect_class_message("class {}", "A class declaration needs a name.");
    try expect_class_message("class A", "Expected `{` to start the class body.");
    try expect_class_message("class A { m() {}", "Expected `}` to end the class body.");
    try expect_class_message("class A { static { a", "Expected `}` to end the static block.");
    try expect_class_message(
        "class A { #constructor }",
        "A class element cannot be named `#constructor`.",
    );
    try expect_class_message(
        "class A { get constructor() {} }",
        "A class constructor cannot be a getter or a setter.",
    );
    try expect_class_message(
        "class A { *constructor() {} }",
        "A class constructor cannot be a generator.",
    );
    try expect_class_message(
        "class A { async constructor() {} }",
        "A class constructor cannot be async.",
    );
    try expect_class_message(
        "class A { m() { this.#x } }",
        "This private name is not declared by a class around it.",
    );
}

//
// Reads the auto-accessor `source` with parse_class_element in a class named `K` and returns how
// many nodes it pushed onto the scratch stack, checking what it returned.
//
fn parse_auto_accessor_element(gpa: Allocator, source: []const u8, expects_setter: bool) !usize {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    var class_state: ClassState = .{
        .has_super_class = false,
        .has_constructor = false,
        .private_names = .empty,
        .name = try syntax_tree.add_string(gpa, parser.tree, "K"),
    };
    defer class_state.private_names.deinit(gpa);
    defer class_state.auto_accessors.deinit(gpa);

    const scratch_start = parser.scratch.items.len;
    const element = try parse_classes.parse_class_element(gpa, parser, &class_state);
    try expectEqual(.end_of_file, parser.current.kind);
    try expectEqual(expects_setter, element != null);
    if (element) |node| {
        const data = syntax_tree.node_at(parser.tree, node).data;
        try expectEqual(syntax_tree.MethodKind.set, data.method_definition.kind);
        try expectEqual(1, class_state.auto_accessors.items.len);
    }
    return parser.scratch.items.len - scratch_start;
}

test "parse_class_element reads an auto-accessor after the modifiers and pushes its first parts" {
    const gpa = std.testing.allocator;
    try expectEqual(2, try parse_auto_accessor_element(gpa, "accessor a = 1;", true));
    try expectEqual(2, try parse_auto_accessor_element(gpa, "private static accessor b", true));
    try expectEqual(0, try parse_auto_accessor_element(gpa, "abstract accessor c;", false));
    try expectEqual(0, try parse_auto_accessor_element(gpa, "static declare accessor d", false));
}

test "parse_class notes the class's name and names the auto-accessors' fields" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    const dump = try parse_class_source(
        gpa,
        "class N { static accessor #v = 1; static m() { return N.#v; } }",
        .declaration,
        &buffer,
    );
    try expect(std.mem.indexOf(u8, dump, "private_identifier:v_accessor_storage") != null);
    try expect(std.mem.indexOf(u8, dump, "object=identifier:N property") != null);
}
