//
// Tests ts-parse-jsx.zig: JSX elements are read with parse_assignment_expression and directly with
// each function, and their trees, in a compact text form, are checked for the factory calls
// TypeScript emits. Each error case checks the line and column the diagnostic points at. The
// trimming of JSX text is checked on its own, and the rules are also run under
// checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_jsx = @import("ts-parse-jsx.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parser_module = @import("ts-parser.zig");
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
    buffer: [32]u8,
    chunked_reader: ChunkedReader,
    tokenizer: Tokenizer,
    tree: Tree,
    diagnostic: Diagnostic,
    parser: Parser,
};

//
// Ignores module requests, as the parser's listener in these tests.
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
// Sets up `test_parser` to read `source` as a .tsx file, at its first token. The caller frees it
// with deinit_test_parser.
//
fn init_test_parser(gpa: Allocator, test_parser: *TestParser, source: []const u8) !void {
    return init_test_parser_with_buffer(gpa, test_parser, source, 8);
}

//
// init_test_parser with a reader whose buffer holds `buffer_size` bytes.
//
fn init_test_parser_with_buffer(
    gpa: Allocator,
    test_parser: *TestParser,
    source: []const u8,
    buffer_size: usize,
) !void {
    chunked_reader_module.init_chunked_reader(
        &test_parser.chunked_reader,
        source,
        test_parser.buffer[0..buffer_size],
        .{
            .chunk_size = 3,
        },
    );
    tokenizer_module.init_tokenizer(&test_parser.tokenizer, &test_parser.chunked_reader.interface);
    errdefer tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);
    test_parser.tokenizer.reads_jsx = true;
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
    var buffer: [16384]u8 = undefined;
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
// Parses the expression `source` and checks that it dumps as `expected` and that the source ends
// after it.
//
fn expect_expression(gpa: Allocator, source: []const u8, expected: []const u8) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const node = try parse_operators.parse_assignment_expression(gpa, parser, true);
    try expectEqual(.end_of_file, parser.current.kind);
    try expect_tree(&test_parser, node, expected);
}

//
// Parses the expression `source` and checks that it fails at `line` and `column`.
//
fn expect_expression_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const result = parse_operators.parse_assignment_expression(gpa, &test_parser.parser, true);
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, line, column);
}

//
// The dump of `React.createElement`, the default factory.
//
const react_factory = "member_expression{ object=identifier:React " ++
    "property=identifier:createElement }";

//
// The dump of a call of the default factory with the dumps of `arguments`.
//
fn factory_call(comptime arguments: []const u8) []const u8 {
    return "call_expression{ callee=" ++ react_factory ++ " arguments=[" ++ arguments ++ "] }";
}

//
// Returns what trim_jsx_text makes of `raw`, or null when it makes no child.
//
fn trimmed(gpa: Allocator, raw: []const u8, buffer: []u8) !?[]const u8 {
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(gpa);
    if (!try parse_jsx.trim_jsx_text(gpa, raw, &output)) {
        return null;
    }
    @memcpy(buffer[0..output.items.len], output.items);
    return buffer[0..output.items.len];
}

test "is_jsx_start finds `<` only in a .tsx file" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "<a/> x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try expect(parse_jsx.is_jsx_start(parser));
    parser.tokenizer.reads_jsx = false;
    try expect(!parse_jsx.is_jsx_start(parser));
}

test "parse_jsx_element reads a closed element and the token after it" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "<br /> ;");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const node = try parse_jsx.parse_jsx_element(gpa, parser);
    try expectEqual(.semicolon, parser.current.kind);
    try expect_tree(&test_parser, node, factory_call("string_literal:br null_literal"));
}

test "parse_jsx_element fails after a peeked token" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "<a/>");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    _ = try parser_module.peek(gpa, parser);
    try expectError(error.InvalidSyntax, parse_jsx.parse_jsx_element(gpa, parser));
    try expect_location(&test_parser, 1, 1);
}

test "elements become factory calls with their tags, attributes and children" {
    const gpa = std.testing.allocator;
    try expect_expression(gpa, "<ul id=\"list\"><li>one</li><li>{count}</li></ul>", factory_call(
        "string_literal:ul object_expression[property{ key=identifier:id " ++
            "value=string_literal:list kind=init }] " ++
            factory_call("string_literal:li null_literal string_literal:one") ++ " " ++
            factory_call("string_literal:li null_literal identifier:count"),
    ));
}

test "attributes read every form of value and spread" {
    const gpa = std.testing.allocator;
    const source = "<input data-x='1' a:b disabled n={1 + 2} {...rest} />";
    try expect_expression(gpa, source, factory_call(
        "string_literal:input object_expression[property{ key=string_literal:data-x " ++
            "value=string_literal:1 kind=init } property{ key=string_literal:a:b " ++
            "value=boolean_literal:true kind=init } property{ key=identifier:disabled " ++
            "value=boolean_literal:true kind=init } property{ key=identifier:n " ++
            "value=binary_expression{ operator=+ left=numeric_literal:1 " ++
            "right=numeric_literal:2 } kind=init } spread_element(identifier:rest)]",
    ));
}

test "a component name is a reference and a custom element name a string" {
    const gpa = std.testing.allocator;
    try expect_expression(gpa, "<List />", factory_call("identifier:List null_literal"));
    try expect_expression(gpa, "<ui.List />", factory_call(
        "member_expression{ object=identifier:ui property=identifier:List } null_literal",
    ));
    try expect_expression(gpa, "<my-tag />", factory_call("string_literal:my-tag null_literal"));
}

test "children drop empty expressions and whitespace lines" {
    const gpa = std.testing.allocator;
    try expect_expression(gpa, "<p>\n  a {/* note */}\n  b {x}\n</p>", factory_call(
        "string_literal:p null_literal string_literal:a  string_literal:b  identifier:x",
    ));
}

test "a @jsx comment names the factory" {
    const gpa = std.testing.allocator;
    try expect_expression(gpa, "/** @param x @jsx h */ <a/>", "call_expression{ " ++
        "callee=identifier:h arguments=[string_literal:a null_literal] }");
    try expect_expression(gpa, "/* @jsx my.h\n */ <a/>", "call_expression{ " ++
        "callee=member_expression{ object=identifier:my property=identifier:h } " ++
        "arguments=[string_literal:a null_literal] }");
}

test "build_dotted_reference builds members and rejects empty names" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    const location = parser.current.location;

    const node = try parse_jsx.build_dotted_reference(gpa, parser, location, "a.b");
    try expect_tree(&test_parser, node, "member_expression{ object=identifier:a " ++
        "property=identifier:b }");
    const result = parse_jsx.build_dotted_reference(gpa, parser, location, "a..b");
    try expectError(error.InvalidSyntax, result);
    const leading = parse_jsx.build_dotted_reference(gpa, parser, location, ".a");
    try expectError(error.InvalidSyntax, leading);
}

test "JSX errors point at the byte that breaks the element" {
    try expect_expression_error("<a></b>", 1, 6);
    try expect_expression_error("<a>text", 1, 8);
    try expect_expression_error("<a x=1 />", 1, 6);
    try expect_expression_error("<a x={} />", 1, 6);
    try expect_expression_error("<a x={1 2} />", 1, 9);
    try expect_expression_error("<a {x} />", 1, 5);
    try expect_expression_error("<a /x>", 1, 5);
    try expect_expression_error("<a b", 1, 5);
    try expect_expression_error("<1 />", 1, 2);
    try expect_expression_error("<a x=\"1 />", 1, 6);
    try expect_expression_error("<A:b />", 1, 1);
}

test "trim_jsx_text keeps the outer whitespace of one line and joins trimmed lines" {
    const gpa = std.testing.allocator;
    var buffer: [64]u8 = undefined;
    try expectEqualStrings(" a b ", (try trimmed(gpa, " a b ", &buffer)).?);
    try expectEqualStrings("a b c", (try trimmed(gpa, "a  \n  b\n\n c\n  ", &buffer)).?);
    try expectEqualStrings("  x", (try trimmed(gpa, "  x", &buffer)).?);
    try expectEqual(null, try trimmed(gpa, "  \n  ", &buffer));
    try expectEqual(null, try trimmed(gpa, "", &buffer));
}

test "the JSX rules handle every allocation failure" {
    const run = struct {
        fn run(gpa: Allocator) !void {
            var test_parser: TestParser = undefined;
            const source = "/* @jsx h.c */ <a b=\"c\" {...d}>e {f} <g/></a>";
            try init_test_parser(gpa, &test_parser, source);
            defer deinit_test_parser(gpa, &test_parser);
            _ = try parse_operators.parse_assignment_expression(gpa, &test_parser.parser, true);
        }
    }.run;
    try std.testing.checkAllAllocationFailures(std.testing.allocator, run, .{});
}

test "is_arrow_type_parameters tells type parameters from an element" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, expected: bool }{
        .{ .source = "<T,>(x: T) => x", .expected = true },
        .{ .source = "<T extends object>(x: T) => x", .expected = true },
        .{ .source = "<T>x</T>", .expected = false },
        .{ .source = "<T extends/>", .expected = false },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser_with_buffer(gpa, &test_parser, case.source, 32);
        defer deinit_test_parser(gpa, &test_parser);
        const parser = &test_parser.parser;
        try expectEqual(case.expected, try parse_jsx.is_arrow_type_parameters(parser));
        const item = (try parser_module.parse_module_item(gpa, parser)).?;
        const expression = syntax_tree.node_at(&test_parser.tree, item).data.expression_statement;
        const data = syntax_tree.node_at(&test_parser.tree, expression).data;
        try expectEqual(case.expected, data == .arrow_function_expression);
    }
}
