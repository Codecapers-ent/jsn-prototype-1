//
// Tests ts-parse-decorators.zig: decorated classes are read with parse_statement_list_item and
// parse_module_item, and their trees, in a compact text form, are checked for the JavaScript
// that decorates them, and each function is also called directly on a parser reading a short
// source. Each error case checks the line and column the diagnostic points at. The rules are
// also run under checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_classes = @import("ts-parse-classes.zig");
const parse_decorators = @import("ts-parse-decorators.zig");
const parse_statements = @import("ts-parse-statements.zig");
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
    buffer: [8]u8,
    chunked_reader: ChunkedReader,
    tokenizer: Tokenizer,
    tree: Tree,
    diagnostic: Diagnostic,
    parser: Parser,
    helpers_requests: u32,
};

//
// Counts the module requests for the decorator helpers, as the parser's listener in these tests,
// whose context is the TestParser.
//
fn ignore_module_request(
    context: *anyopaque,
    gpa: Allocator,
    specifier: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
    location: SourceLocation,
) Allocator.Error!void {
    _ = gpa;
    _ = attributes;
    _ = location;
    const test_parser: *TestParser = @ptrCast(@alignCast(context));
    if (std.mem.eql(u8, specifier, parse_decorators.helpers_specifier)) {
        test_parser.helpers_requests += 1;
    }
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
    test_parser.helpers_requests = 0;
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
// Parses the statement `source` and returns the dump of its node in `buffer`.
//
fn parse_class_source(gpa: Allocator, source: []const u8, buffer: []u8) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const node = try parse_statements.parse_statement_list_item(gpa, parser);
    try expectEqual(.end_of_file, parser.current.kind);
    var writer: std.Io.Writer = .fixed(buffer);
    try dump_node(&writer, &test_parser.tree, node);
    return writer.buffered();
}

//
// Parses the statement `source` and checks that it fails at `line` and `column`.
//
fn expect_class_error(source: []const u8, line: u64, column: u64) !void {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);

    const result = parse_statements.parse_statement_list_item(gpa, &test_parser.parser);
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, line, column);
}

//
// Checks that `text` holds each of `parts`.
//
fn expect_parts(text: []const u8, parts: []const []const u8) !void {
    for (parts) |part| {
        if (std.mem.indexOf(u8, text, part) == null) {
            std.debug.print("missing: {s}\nin: {s}\n", .{ part, text });
            return error.TestExpectedEqual;
        }
    }
}

//
// The dump of a call of the helper `name` with the dumps of `arguments`.
//
fn helper_call(comptime name: []const u8, comptime arguments: []const u8) []const u8 {
    return "call_expression{ callee=member_expression{ object=identifier:" ++
        "__jsn_typescript_decorators property=identifier:" ++ name ++ " } arguments=[" ++
        arguments ++ "] }";
}

test "is_decorator_start finds only `@`" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "@a class");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try expect(parse_decorators.is_decorator_start(parser));
    try parser_module.advance(gpa, parser);
    try expect(!parse_decorators.is_decorator_start(parser));
}

test "parse_decorators reads every form of decorator in source order" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "@a @b.c @(d, e) @f.g<T>(1) @h.#i @j() class");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const decorators = try parse_decorators.parse_decorators(gpa, parser);
    try expect(parser_module.is_keyword(parser, .class));
    try expect_tree(
        &test_parser,
        decorators,
        "array_expression[identifier:a member_expression{ object=identifier:b " ++
            "property=identifier:c } sequence_expression[identifier:d identifier:e] " ++
            "call_expression{ callee=member_expression{ object=identifier:f " ++
            "property=identifier:g } arguments=[numeric_literal:1] } member_expression{ " ++
            "object=identifier:h property=private_identifier:i } call_expression{ " ++
            "callee=identifier:j arguments=[] }]",
    );
    const node = syntax_tree.node_at(&test_parser.tree, decorators).data.array_expression;
    const items = syntax_tree.node_list_items(&test_parser.tree, node);
    try expect(syntax_tree.node_at(&test_parser.tree, items[2]).is_parenthesized);
    try expect(!syntax_tree.node_at(&test_parser.tree, items[0]).is_parenthesized);
}

test "parse_decorator reads one decorator and stops before the next" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "@a.b(c) @d");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const decorator = try parse_decorators.parse_decorator(gpa, parser);
    try expect(parse_decorators.is_decorator_start(parser));
    try expect_tree(
        &test_parser,
        decorator,
        "call_expression{ callee=member_expression{ object=identifier:a " ++
            "property=identifier:b } arguments=[identifier:c] }",
    );
}

test "parse_decorator_member_expression reads a name and its members" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a.#b.c (");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const expression = try parse_decorators.parse_decorator_member_expression(gpa, parser);
    try expectEqual(.left_parenthesis, parser.current.kind);
    try expect_tree(
        &test_parser,
        expression,
        "member_expression{ object=member_expression{ object=identifier:a " ++
            "property=private_identifier:b } property=identifier:c }",
    );
}

test "a decorator that is not a name, a member or in brackets is refused" {
    try expect_class_error("@(a class C {}", 1, 5);
    try expect_class_error("@1 class C {}", 1, 2);
    try expect_class_error("@a. class C {}", 1, 11);
    try expect_class_error("@a.1 class C {}", 1, 3);
    try expect_class_error("class C { @a[0] m() {} }", 1, 17);
}

test "ElementKind.text names each kind as a decorator's context does" {
    try expectEqualStrings("method", parse_decorators.ElementKind.method.text());
    try expectEqualStrings("getter", parse_decorators.ElementKind.getter.text());
    try expectEqualStrings("setter", parse_decorators.ElementKind.setter.text());
    try expectEqualStrings("field", parse_decorators.ElementKind.field.text());
    try expectEqualStrings("accessor", parse_decorators.ElementKind.accessor.text());
}

test "a decorated class becomes a let of its state and of the decorated class" {
    const gpa = std.testing.allocator;
    var buffer: [16384]u8 = undefined;
    try expectEqualStrings(
        "variable_declaration{ kind=let declarations=[variable_declarator{ " ++
            "id=identifier:__jsn_decorated_1 init=" ++ comptime helper_call(
            "prepare",
            "array_expression[identifier:a identifier:b] array_expression[]",
        ) ++ " } variable_declarator{ id=identifier:C init=sequence_expression[" ++
            "class_expression{ id=identifier:C super_class=identifier:B body=[" ++
            "static_block[expression_statement(" ++ helper_call(
            "decorate",
            "this_expression identifier:__jsn_decorated_1 array_expression[]",
        ) ++ ")] method_definition{ key=identifier:m value=function_expression{ params=[] " ++
            "body=block_statement[return_statement(member_expression{ " ++
            "object=identifier:__jsn_decorated_1 property=identifier:value })] } " ++
            "kind=method } static_block[expression_statement(" ++ helper_call(
            "finishClass",
            "this_expression identifier:__jsn_decorated_1",
        ) ++ ")]] } member_expression{ object=identifier:__jsn_decorated_1 " ++
            "property=identifier:value }] }] }",
        try parse_class_source(
            gpa,
            "@a @b abstract class C extends B { m() { return C; } }",
            &buffer,
        ),
    );
}

test "a reference to the class's name that a nearer scope declares stays as it is" {
    const gpa = std.testing.allocator;
    var buffer: [16384]u8 = undefined;
    const dump = try parse_class_source(
        gpa,
        "@a class C { m(C) { return C; } n() { let C = 1; return C; } }",
        &buffer,
    );
    try expect(std.mem.indexOf(u8, dump, "property=identifier:value })") == null);
    try expect_parts(dump, &.{"return_statement(identifier:C)"});
}

test "decorated public elements get records and their fields an initialize call" {
    const gpa = std.testing.allocator;
    var buffer: [16384]u8 = undefined;
    const dump = try parse_class_source(
        gpa,
        "class C { @a m() {} @b get g() { return 1; } @c set s(v) {} @d f = 1; " ++
            "@e accessor x; @f static y; @g 'z' = 2; }",
        &buffer,
    );
    try expect_parts(dump, &.{
        "array_expression[array_expression[identifier:a] array_expression[identifier:b] " ++
            "array_expression[identifier:c] array_expression[identifier:d] " ++
            "array_expression[identifier:e] array_expression[identifier:f] " ++
            "array_expression[identifier:g]]",
        "array_expression[string_literal:method string_literal:m boolean_literal:false] " ++
            "array_expression[string_literal:getter string_literal:g boolean_literal:false] " ++
            "array_expression[string_literal:setter string_literal:s boolean_literal:false] " ++
            "array_expression[string_literal:field string_literal:f boolean_literal:false] " ++
            "array_expression[string_literal:accessor string_literal:x boolean_literal:false] " ++
            "array_expression[string_literal:field string_literal:y boolean_literal:true] " ++
            "array_expression[string_literal:field string_literal:z boolean_literal:false]",
        "property_definition{ key=private_identifier:__jsn_decorated_1_start value=" ++
            comptime helper_call("startInstance", "this_expression identifier:__jsn_decorated_1"),
        "property_definition{ key=identifier:f value=" ++ comptime helper_call(
            "initialize",
            "this_expression identifier:__jsn_decorated_1 numeric_literal:3 numeric_literal:1",
        ),
        "property_definition{ key=identifier:y value=" ++ comptime helper_call(
            "initialize",
            "this_expression identifier:__jsn_decorated_1 numeric_literal:5 " ++
                "unary_expression{ operator=void argument=numeric_literal:0 }",
        ) ++ " is_static }",
        "property_definition{ key=private_identifier:__jsn_decorated_1_end value=" ++
            comptime helper_call("endInstance", "this_expression identifier:__jsn_decorated_1"),
    });
}

test "a class with only static decorated elements runs no instance hooks" {
    const gpa = std.testing.allocator;
    var buffer: [16384]u8 = undefined;
    const dump = try parse_class_source(gpa, "class C { @a static m() {} }", &buffer);
    try expect(std.mem.indexOf(u8, dump, "startInstance") == null);
    try expect(std.mem.indexOf(u8, dump, "endInstance") == null);
    try expect_parts(dump, &.{"string_literal:method string_literal:m boolean_literal:true"});
}

test "decorated private elements move their functions into their records" {
    const gpa = std.testing.allocator;
    var buffer: [16384]u8 = undefined;
    const dump = try parse_class_source(
        gpa,
        "class C { @a #m() {} @b get #g() { return 1; } @c set #s(v) {} @d #f; " ++
            "@e accessor #x = 2; }",
        &buffer,
    );
    const has = "arrow_function_expression{ params=[identifier:o] body=binary_expression{ " ++
        "operator=in left=private_identifier:";
    try expect_parts(dump, &.{
        "array_expression[string_literal:method string_literal:#m boolean_literal:false " ++
            has ++ "m right=identifier:o } is_expression } arrow_function_expression{ " ++
            "params=[identifier:o] body=member_expression{ object=identifier:o " ++
            "property=private_identifier:m } is_expression } null_literal function_expression{ " ++
            "params=[] body=block_statement[] }]",
        "string_literal:getter string_literal:#g boolean_literal:false",
        "null_literal function_expression{ params=[] body=block_statement[" ++
            "return_statement(numeric_literal:1)] }]",
        "string_literal:setter string_literal:#s boolean_literal:false " ++ has ++
            "s right=identifier:o } is_expression } null_literal arrow_function_expression{ " ++
            "params=[identifier:o identifier:value] body=assignment_expression{ operator== " ++
            "left=member_expression{ object=identifier:o property=private_identifier:s } " ++
            "right=identifier:value } is_expression } function_expression{ " ++
            "params=[identifier:v] body=block_statement[] }]",
        "string_literal:field string_literal:#f boolean_literal:false",
        "string_literal:accessor string_literal:#x boolean_literal:false",
        "method_definition{ key=private_identifier:m value=function_expression{ params=[] " ++
            "body=block_statement[return_statement(" ++ comptime helper_call(
            "privateMethod",
            "identifier:__jsn_decorated_1 numeric_literal:0",
        ) ++ ")] } kind=get }",
        "method_definition{ key=private_identifier:g value=function_expression{ params=[] " ++
            "body=block_statement[return_statement(" ++ comptime helper_call(
            "privateGet",
            "identifier:__jsn_decorated_1 numeric_literal:1 this_expression",
        ) ++ ")] } kind=get }",
        "method_definition{ key=private_identifier:s value=function_expression{ " ++
            "params=[identifier:value] body=block_statement[expression_statement(" ++
            comptime helper_call(
            "privateSet",
            "identifier:__jsn_decorated_1 numeric_literal:2 this_expression identifier:value",
        ) ++ ")] } kind=set }",
        "method_definition{ key=private_identifier:x value=function_expression{ params=[] " ++
            "body=block_statement[return_statement(" ++ comptime helper_call(
            "privateGet",
            "identifier:__jsn_decorated_1 numeric_literal:4 this_expression",
        ) ++ ")] } kind=get }",
    });
}

test "a class's decorators are not a nested class's, and each class counts its own state" {
    const gpa = std.testing.allocator;
    var buffer: [16384]u8 = undefined;
    const dump = try parse_class_source(
        gpa,
        "@a class C { m() { class D {} @b class E {} return [D, E]; } }",
        &buffer,
    );
    try expect_parts(dump, &.{
        "class_declaration{ id=identifier:D body=[] }",
        "variable_declarator{ id=identifier:__jsn_decorated_1 init=",
        "array_expression[identifier:a]",
        "variable_declarator{ id=identifier:__jsn_decorated_2 init=",
    });
}

test "decorators on a constructor's parameters are erased" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:C body=[method_definition{ key=identifier:constructor " ++
            "value=function_expression{ params=[identifier:x identifier:y] " ++
            "body=block_statement[] } kind=constructor }] }",
        try parse_class_source(
            gpa,
            "class C { constructor(@a x: number, @b.c() @d y) {} }",
            &buffer,
        ),
    );
}

test "parse_parameter_decorators reads the decorators up to the parameter" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "@a @b(1) x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    try parse_decorators.parse_parameter_decorators(gpa, parser);
    try expectEqual(.identifier, parser.current.kind);
}

test "decorators where none can stand are refused" {
    try expect_class_error("@a export @b class C {}", 1, 11);
    try expect_class_error("@a function f() {}", 1, 4);
    try expect_class_error("@a let x = 1;", 1, 4);
    try expect_class_error("class C { @a; }", 1, 11);
    try expect_class_error("class C { @a abstract m(): void; }", 1, 11);
    try expect_class_error("class C { @a declare x: number; }", 1, 11);
    try expect_class_error("class C { @a constructor() {} }", 1, 11);
    try expect_class_error("class C { @a static {} }", 1, 11);
    try expect_class_error("class C { m() { return @a class {}; } }", 1, 27);
    try expect_class_error("f(@a class {});", 1, 6);
    try expect_class_error("function* g() { const C = @(yield) class {}; }", 1, 29);
}

test "a decorated class expression runs its let in an arrow function and returns the class" {
    const gpa = std.testing.allocator;
    var buffer: [16384]u8 = undefined;
    const named = try parse_class_source(gpa, "const D = @a class C {};", &buffer);
    try expect_parts(named, &.{
        "init=call_expression{ callee=arrow_function_expression{",
        "variable_declarator{ id=identifier:__jsn_decorated_1",
        "variable_declarator{ id=identifier:C",
        "return_statement(identifier:C)",
    });
    const declared = try parse_class_source(gpa, "using U = @a class {};", &buffer);
    try expect_parts(declared, &.{
        "variable_declarator{ id=identifier:U",
        "return_statement(identifier:U)",
    });
    const element = try parse_class_source(gpa, "let E = class { @a m() {} };", &buffer);
    try expect_parts(element, &.{ "arrow_function_expression", "return_statement(identifier:E)" });
}

test "decorators jsn reads not yet are refused" {
    try expect_class_error("class C { @a ['m']() {} }", 1, 11);
    try expect_class_error("class C { @a [k] = 1; }", 1, 11);
    try expect_class_error("class C { @a 1() {} }", 1, 11);
    try expect_class_error("class C { @a #m() { return super.m(); } }", 1, 11);
    try expect_class_error("class C { @a get #m() { return super.m; } }", 1, 11);
}

test "a decorated private field or accessor may use super" {
    const gpa = std.testing.allocator;
    var buffer: [16384]u8 = undefined;
    const dump = try parse_class_source(
        gpa,
        "class C extends B { @a #f = super.x; @b accessor #y = super.y; }",
        &buffer,
    );
    try expect_parts(dump, &.{"string_literal:field string_literal:#f"});
}

test "note_element refuses an element that is missing" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "@a x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const decorators = try parse_decorators.parse_decorators(gpa, parser);
    var class_state: parse_classes.ClassState = .{
        .has_super_class = false,
        .has_constructor = false,
        .private_names = .empty,
    };
    defer class_state.decorated.deinit(gpa);
    const result = parse_decorators.note_element(gpa, parser, &class_state, decorators, null, 0);
    try expectError(error.InvalidSyntax, result);
    try expect_location(&test_parser, 1, 1);
    try expectEqual(0, class_state.decorated.items.len);
}

test "the refusals of note_element's helpers point at the decorators" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    const name = try syntax_tree.add_string(gpa, parser.tree, "x");
    const location: SourceLocation = .{ .line = 2, .column = 3 };
    _ = try parser_module.add_node(gpa, parser, location, .{ .identifier = name });
    try expectEqual(
        error.InvalidSyntax,
        parse_decorators.__note_element_computed(parser, location),
    );
    try expect_location(&test_parser, 2, 3);
    const number = try parser_module.add_node(gpa, parser, location, .{ .numeric_literal = name });
    const element: parse_decorators.DecoratedElement = .{
        .decorators = number,
        .kind = .method,
        .key = number,
        .is_static = false,
    };
    try expectError(
        error.InvalidSyntax,
        parse_decorators.__note_element_check(parser, element, location, 0),
    );
    var field = element;
    field.key = 0;
    try parse_decorators.__note_element_check(parser, field, location, 0);
}

test "parse_module_item adds the helpers' import once, at the end of a module" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "@a class C {} @b class D {}");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    _ = (try parser_module.parse_module_item(gpa, parser)).?;
    _ = (try parser_module.parse_module_item(gpa, parser)).?;
    try expectEqual(0, test_parser.helpers_requests);
    const import = (try parser_module.parse_module_item(gpa, parser)).?;
    try expectEqual(1, test_parser.helpers_requests);
    try expect_tree(
        &test_parser,
        import,
        "import_declaration{ specifiers=[import_namespace_specifier(" ++
            "identifier:__jsn_typescript_decorators)] " ++
            "source=string_literal:node:internal/typescript-decorators attributes=[] }",
    );
    try expectEqual(null, try parser_module.parse_module_item(gpa, parser));
    try expectEqual(1, test_parser.helpers_requests);
}

test "a module with no decorated class adds no import" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "class C {}");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    _ = (try parser_module.parse_module_item(gpa, parser)).?;
    try expectEqual(null, try parser_module.parse_module_item(gpa, parser));
    try expectEqual(0, test_parser.helpers_requests);
}

test "a decorated class in a namespace keeps the namespace's references" {
    const gpa = std.testing.allocator;
    var buffer: [16384]u8 = undefined;
    const dump = try parse_class_source(
        gpa,
        "namespace N { export const k = 1; @a class C { m() { return [C, k]; } } }",
        &buffer,
    );
    try expect_parts(dump, &.{
        "array_expression[member_expression{ object=identifier:__jsn_decorated_1 " ++
            "property=identifier:value } member_expression{ object=identifier:N " ++
            "property=identifier:k }]",
    });
}

//
// Returns a Builder for a decorated class whose state is named `__jsn_decorated_7`, in the tree
// of `parser`.
//
fn test_builder(gpa: Allocator, parser: *Parser) !parse_decorators.Builder {
    return .{
        .gpa = gpa,
        .parser = parser,
        .location = .{ .line = 1, .column = 1 },
        .state_name = try syntax_tree.add_string(gpa, parser.tree, "__jsn_decorated_7"),
    };
}

test "Builder builds each node a decorated class uses" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    const builder = try test_builder(gpa, parser);

    try expect_tree(&test_parser, try builder.state(), "identifier:__jsn_decorated_7");
    try expect_tree(&test_parser, try builder.name("o"), "identifier:o");
    try expect_tree(&test_parser, try builder.this_expression(), "this_expression");
    try expect_tree(&test_parser, try builder.null_value(), "null_literal");
    try expect_tree(&test_parser, try builder.number(12), "numeric_literal:12");
    try expect_tree(&test_parser, try builder.string("k"), "string_literal:k");
    try expect_tree(
        &test_parser,
        try builder.undefined_value(),
        "unary_expression{ operator=void argument=numeric_literal:0 }",
    );
    const name = try syntax_tree.add_string(gpa, parser.tree, "p");
    try expect_tree(&test_parser, try builder.private_name(name), "private_identifier:p");
    try expect_tree(
        &test_parser,
        try builder.private_member(try builder.this_expression(), name),
        "member_expression{ object=this_expression property=private_identifier:p }",
    );
    try expect_tree(
        &test_parser,
        try builder.array(&.{ try builder.number(1), try builder.number(2) }),
        "array_expression[numeric_literal:1 numeric_literal:2]",
    );
    try expect_tree(&test_parser, try builder.array(&.{}), "array_expression[]");
    try expect_tree(
        &test_parser,
        try builder.call("prepare", &.{try builder.number(1)}),
        comptime helper_call("prepare", "numeric_literal:1"),
    );
    try expect_tree(
        &test_parser,
        try builder.arrow(&.{ "o", "value" }, try builder.name("value")),
        "arrow_function_expression{ params=[identifier:o identifier:value] " ++
            "body=identifier:value is_expression }",
    );
    try expect_tree(
        &test_parser,
        try builder.static_block(try builder.this_expression()),
        "static_block[expression_statement(this_expression)]",
    );
    try expect_tree(
        &test_parser,
        try builder.hook_field("_end", "endInstance"),
        "property_definition{ key=private_identifier:__jsn_decorated_7_end value=" ++
            comptime helper_call("endInstance", "this_expression identifier:__jsn_decorated_7") ++
            " }",
    );
}

test "__build_list puts nodes in a list in order" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    const builder = try test_builder(gpa, parser);

    const first = try builder.number(1);
    const second = try builder.number(2);
    const list = try parse_decorators.__build_list(gpa, parser, &.{ second, first });
    const items = syntax_tree.node_list_items(&test_parser.tree, list);
    try expectEqual(2, items.len);
    try expectEqual(second, items[0]);
    try expectEqual(first, items[1]);
    const empty = try parse_decorators.__build_list(gpa, parser, &.{});
    try expectEqual(0, empty.count);
}

test "build_helpers_import asks for the helpers and imports them" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "x");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    parser.decorators_location = .{ .line = 3, .column = 4 };
    const import = try parse_decorators.build_helpers_import(gpa, parser);
    try expectEqual(1, test_parser.helpers_requests);
    try expectEqual(3, syntax_tree.node_at(&test_parser.tree, import).location.line);
    try expect_tree(
        &test_parser,
        import,
        "import_declaration{ specifiers=[import_namespace_specifier(" ++
            "identifier:__jsn_typescript_decorators)] " ++
            "source=string_literal:node:internal/typescript-decorators attributes=[] }",
    );
}

fn parse_decorators_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "@a.b(1) @(c) class C extends B { @d m() { return C; } @e get #g() { return 1; } " ++
            "@f set #g(v) {} @g static #f = 1; @h accessor #x; @i accessor y; " ++
            "@j #m() {} @k static s; constructor(@l z) { super(); } }",
    );
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    while (try parser_module.parse_module_item(gpa, parser)) |_| {}
}

test "decorators free everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_decorators_with_allocator,
        .{},
    );
}

test "a superclass is evaluated between the class's decorators and its elements'" {
    const gpa = std.testing.allocator;
    var buffer: [16384]u8 = undefined;
    const dump = try parse_class_source(gpa, "@a class C extends B { @b m() {} }", &buffer);
    try expect_parts(dump, &.{
        comptime helper_call("prepare", "array_expression[identifier:a] array_expression[]"),
        "super_class=" ++ comptime helper_call(
            "superclass",
            "identifier:__jsn_decorated_1 " ++ helper_call("checkSuperclass", "identifier:B") ++ " " ++
                "array_expression[array_expression[identifier:b]]",
        ),
    });
}
