//
// Tests ts-parse-auto-accessors.zig: classes with auto-accessors are read with
// parse_statement_list_item and their trees, in a compact text form, are compared with the trees
// of the JavaScript TypeScript emits, and each function is also called directly on a parser
// reading a short source. Each error case checks the line and column the diagnostic points at.
// The rules are also run under checkAllAllocationFailures.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parse_auto_accessors = @import("ts-parse-auto-accessors.zig");
const parse_classes = @import("ts-parse-classes.zig");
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
    var buffer: [8192]u8 = undefined;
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
// Returns the dump of the field, getter and setter an auto-accessor named `key` becomes, with
// its field named `storage`, reached through `object` and with the field's initializer and
// flags in `field_rest`, and the methods' flags in `method_flags`.
//
fn accessor_parts(
    comptime storage: []const u8,
    comptime key: []const u8,
    comptime object: []const u8,
    comptime field_rest: []const u8,
    comptime method_flags: []const u8,
) []const u8 {
    const member = "member_expression{ object=" ++ object ++ " property=private_identifier:" ++
        storage ++ " }";
    return "property_definition{ key=private_identifier:" ++ storage ++ field_rest ++ " } " ++
        "method_definition{ key=" ++ key ++ " value=function_expression{ params=[] " ++
        "body=block_statement[return_statement(" ++ member ++ ")] } kind=get" ++ method_flags ++
        " } method_definition{ key=" ++ key ++ " value=function_expression{ " ++
        "params=[identifier:value] body=block_statement[expression_statement(" ++
        "assignment_expression{ operator== left=" ++ member ++ " right=identifier:value })] } " ++
        "kind=set" ++ method_flags ++ " }";
}

//
// Returns a fresh ClassState for a class named `name` in the tree of `parser`, or with no name.
//
fn class_state_for(gpa: Allocator, parser: *Parser, name: ?[]const u8) !parse_classes.ClassState {
    var state: parse_classes.ClassState = .{
        .has_super_class = false,
        .has_constructor = false,
        .private_names = .empty,
    };
    if (name) |bytes| {
        state.name = try syntax_tree.add_string(gpa, parser.tree, bytes);
    }
    return state;
}

//
// Frees the maps and lists of `state`.
//
fn deinit_class_state(gpa: Allocator, state: *parse_classes.ClassState) void {
    state.private_names.deinit(gpa);
    state.auto_accessors.deinit(gpa);
}

test "an auto-accessor becomes a private field, a getter and a setter" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:A body=[" ++
            comptime accessor_parts(
                "x_accessor_storage",
                "identifier:x",
                "this_expression",
                " value=numeric_literal:1",
                "",
            ) ++ "] }",
        try parse_class_source(gpa, "class A { accessor x: number = 1; }", &buffer),
    );
    try expectEqualStrings(
        "class_declaration{ id=identifier:A body=[" ++
            comptime accessor_parts(
                "x_accessor_storage",
                "private_identifier:x",
                "this_expression",
                " value=numeric_literal:1",
                "",
            ) ++ "] }",
        try parse_class_source(gpa, "class A { accessor #x = 1; }", &buffer),
    );
}

test "a static auto-accessor reads its field through the class's name" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:A body=[" ++
            comptime accessor_parts(
                "z_accessor_storage",
                "identifier:z",
                "identifier:A",
                " is_static",
                " is_static",
            ) ++ "] }",
        try parse_class_source(
            gpa,
            "class A { public static override accessor z!: string; }",
            &buffer,
        ),
    );
}

test "an auto-accessor named by a literal gets a made-up field name" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:A body=[" ++
            comptime accessor_parts(
                "_a_accessor_storage",
                "string_literal:k",
                "this_expression",
                "",
                "",
            ) ++
            " " ++
            accessor_parts(
                "_b_accessor_storage",
                "numeric_literal:5",
                "this_expression",
                "",
                "",
            ) ++
            " " ++
            accessor_parts(
                "_c_accessor_storage",
                "string_literal:m",
                "this_expression",
                "",
                " is_computed",
            ) ++ "] }",
        try parse_class_source(
            gpa,
            "class A { accessor \"k\"; accessor 5; accessor [\"m\"]; }",
            &buffer,
        ),
    );
}

test "an auto-accessor's field avoids the private names the class body uses" {
    const gpa = std.testing.allocator;
    var buffer: [8192]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:A body=[" ++ comptime accessor_parts(
            "x_1_accessor_storage",
            "identifier:x",
            "this_expression",
            "",
            "",
        ) ++ " property_definition{ key=private_identifier:x_accessor_storage " ++
            "value=numeric_literal:1 }] }",
        try parse_class_source(
            gpa,
            "class A { accessor x; #x_accessor_storage = 1; }",
            &buffer,
        ),
    );
    try expectEqualStrings(
        "class_declaration{ id=identifier:A body=[" ++
            comptime accessor_parts(
                "x_accessor_storage",
                "identifier:x",
                "this_expression",
                "",
                "",
            ) ++
            " " ++
            accessor_parts(
                "x_1_1_accessor_storage",
                "identifier:x_1",
                "this_expression",
                "",
                "",
            ) ++
            " method_definition{ key=identifier:m value=function_expression{ params=[] " ++
            "body=block_statement[expression_statement(member_expression{ " ++
            "object=this_expression property=private_identifier:x_1_accessor_storage })] } " ++
            "kind=method }] }",
        try parse_class_source(
            gpa,
            "class A { accessor x; accessor x_1; m() { this.#x_1_accessor_storage; } }",
            &buffer,
        ),
    );
}

test "an abstract or declared auto-accessor is erased" {
    const gpa = std.testing.allocator;
    var buffer: [1024]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:A body=[] }",
        try parse_class_source(
            gpa,
            "class A { abstract accessor x: number; declare accessor y; " ++
                "declare static accessor z; }",
            &buffer,
        ),
    );
}

test "`accessor` followed by no name on its line is the element's name" {
    const gpa = std.testing.allocator;
    var buffer: [2048]u8 = undefined;
    try expectEqualStrings(
        "class_declaration{ id=identifier:A body=[property_definition{ " ++
            "key=identifier:accessor value=numeric_literal:1 } property_definition{ " ++
            "key=identifier:accessor } property_definition{ key=identifier:x } " ++
            "method_definition{ key=identifier:accessor value=function_expression{ params=[] " ++
            "body=block_statement[] } kind=method }] }",
        try parse_class_source(
            gpa,
            "class A { accessor = 1; accessor\nx; accessor() {} }",
            &buffer,
        ),
    );
}

test "an auto-accessor with parameters, a computed name or no class name fails" {
    try expect_class_error("class A { accessor x() {} }", 1, 21);
    try expect_class_error("class A { accessor x<T>() {} }", 1, 21);
    try expect_class_error("class A { accessor [f()] = 1; }", 1, 20);
    try expect_class_error("const B = class { static accessor x = 1; };", 1, 19);
    try expect_class_error("class A { accessor constructor; }", 1, 20);
    try expect_class_error("class A { static accessor prototype; }", 1, 27);
    try expect_class_error("class A { accessor #constructor; }", 1, 20);
}

test "is_auto_accessor_start needs the word and a name on its line" {
    const gpa = std.testing.allocator;
    const Case = struct {
        source: []const u8,
        expected: bool,
    };
    const cases = [_]Case{
        .{ .source = "accessor x", .expected = true },
        .{ .source = "accessor #x", .expected = true },
        .{ .source = "accessor 'x'", .expected = true },
        .{ .source = "accessor 1", .expected = true },
        .{ .source = "accessor 1n", .expected = true },
        .{ .source = "accessor [x]", .expected = true },
        .{ .source = "accessor\nx", .expected = false },
        .{ .source = "accessor = 1", .expected = false },
        .{ .source = "accessor()", .expected = false },
        .{ .source = "\\u0061ccessor x", .expected = false },
        .{ .source = "other x", .expected = false },
        .{ .source = "1 x", .expected = false },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        const result = try parse_auto_accessors.is_auto_accessor_start(gpa, &test_parser.parser);
        try expectEqual(case.expected, result);
    }
}

test "is_literal accepts strings and numbers only" {
    const reference: StringReference = .{
        .start = 0,
        .length = 1,
    };
    try expect(parse_auto_accessors.is_literal(.{ .string_literal = reference }));
    try expect(parse_auto_accessors.is_literal(.{ .numeric_literal = reference }));
    try expect(parse_auto_accessors.is_literal(.{ .bigint_literal = reference }));
    try expect(!parse_auto_accessors.is_literal(.{ .identifier = reference }));
    try expect(!parse_auto_accessors.is_literal(.this_expression));
}

//
// Reads the auto-accessor `source` with parse_auto_accessor in a class named `class_name`, then
// names its field, and returns the dump of its three nodes in `buffer`, or of null.
//
fn parse_accessor_source(
    gpa: Allocator,
    source: []const u8,
    class_name: ?[]const u8,
    is_static: bool,
    is_erased: bool,
    buffer: []u8,
) ![]const u8 {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    var state = try class_state_for(gpa, parser, class_name);
    defer deinit_class_state(gpa, &state);

    const element: parse_classes.Element = .{
        .location = parser.current.location,
        .key = undefined,
        .is_computed = false,
        .is_static = is_static,
    };
    var writer: std.Io.Writer = .fixed(buffer);
    const parts = try parse_auto_accessors.parse_auto_accessor(
        gpa,
        parser,
        &state,
        element,
        is_erased,
    ) orelse {
        try writer.writeAll("null");
        return writer.buffered();
    };
    try parse_auto_accessors.name_storage(gpa, parser, &state, 0);
    try dump_node(&writer, &test_parser.tree, parts.storage);
    try writer.writeAll(" ");
    try dump_node(&writer, &test_parser.tree, parts.getter);
    try writer.writeAll(" ");
    try dump_node(&writer, &test_parser.tree, parts.setter);
    return writer.buffered();
}

test "parse_auto_accessor reads the name and the field and builds the parts" {
    const gpa = std.testing.allocator;
    var buffer: [4096]u8 = undefined;
    try expectEqualStrings(
        comptime accessor_parts(
            "a_accessor_storage",
            "identifier:a",
            "this_expression",
            " value=numeric_literal:2",
            "",
        ),
        try parse_accessor_source(gpa, "accessor a? = 2;", null, false, false, &buffer),
    );
    try expectEqualStrings(
        comptime accessor_parts(
            "b_accessor_storage",
            "identifier:b",
            "identifier:K",
            " is_static",
            " is_static",
        ),
        try parse_accessor_source(gpa, "accessor b", "K", true, false, &buffer),
    );
    try expectEqualStrings(
        "null",
        try parse_accessor_source(gpa, "accessor c: number;", null, true, true, &buffer),
    );
}

test "parse_auto_accessor fails on parameters, a computed expression and a static one unnamed" {
    const gpa = std.testing.allocator;
    const Case = struct {
        source: []const u8,
        is_static: bool,
        column: u64,
    };
    const cases = [_]Case{
        .{ .source = "accessor a()", .is_static = false, .column = 11 },
        .{ .source = "accessor [b]", .is_static = false, .column = 10 },
        .{ .source = "accessor c", .is_static = true, .column = 1 },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        const parser = &test_parser.parser;
        var state = try class_state_for(gpa, parser, null);
        defer deinit_class_state(gpa, &state);
        const element: parse_classes.Element = .{
            .location = parser.current.location,
            .key = undefined,
            .is_computed = false,
            .is_static = case.is_static,
        };
        const result = parse_auto_accessors.parse_auto_accessor(
            gpa,
            parser,
            &state,
            element,
            false,
        );
        try expectError(error.InvalidSyntax, result);
        try expect_location(&test_parser, 1, case.column);
    }
}

//
// Adds an Identifier node `name` to the tree of `parser` and returns an Element for it.
//
fn identifier_element(
    gpa: Allocator,
    parser: *Parser,
    name: []const u8,
    is_static: bool,
) !parse_classes.Element {
    const reference = try syntax_tree.add_string(gpa, parser.tree, name);
    const key = try parser_module.add_node(gpa, parser, parser.current.location, .{
        .identifier = reference,
    });
    return .{
        .location = parser.current.location,
        .key = key,
        .is_computed = false,
        .is_static = is_static,
    };
}

test "__build_auto_accessor_base uses the name or makes one up, counting on" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a   ");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    const tree = &test_parser.tree;

    const named = try identifier_element(gpa, parser, "name", false);
    const base = try parse_auto_accessors.__build_auto_accessor_base(gpa, parser, named);
    try expectEqualStrings("name", syntax_tree.string_bytes(tree, base));

    const private_reference = try syntax_tree.add_string(gpa, tree, "secret");
    var private = named;
    private.key = try parser_module.add_node(gpa, parser, named.location, .{
        .private_identifier = private_reference,
    });
    const private_base = try parse_auto_accessors.__build_auto_accessor_base(gpa, parser, private);
    try expectEqualStrings("secret", syntax_tree.string_bytes(tree, private_base));

    var computed = named;
    computed.is_computed = true;
    const first = try parse_auto_accessors.__build_auto_accessor_base(gpa, parser, computed);
    try expectEqualStrings("_a", syntax_tree.string_bytes(tree, first));
    parser.auto_accessor_count = 25;
    const last_letter = try parse_auto_accessors.__build_auto_accessor_base(gpa, parser, computed);
    try expectEqualStrings("_z", syntax_tree.string_bytes(tree, last_letter));
    const number = try parse_auto_accessors.__build_auto_accessor_base(gpa, parser, computed);
    try expectEqualStrings("_0", syntax_tree.string_bytes(tree, number));
    try expectEqual(27, parser.auto_accessor_count);

    var literal = named;
    literal.key = try parser_module.add_node(gpa, parser, named.location, .{
        .string_literal = private_reference,
    });
    const literal_base = try parse_auto_accessors.__build_auto_accessor_base(gpa, parser, literal);
    try expectEqualStrings("_1", syntax_tree.string_bytes(tree, literal_base));
}

test "__build_auto_accessor_object is `this` or the class's name" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a   ");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    var state = try class_state_for(gpa, parser, "K");
    defer deinit_class_state(gpa, &state);

    const instance = try identifier_element(gpa, parser, "x", false);
    const this = try parse_auto_accessors.__build_auto_accessor_object(
        gpa,
        parser,
        &state,
        instance,
    );
    try expect_tree(&test_parser, this, "this_expression");
    const static = try identifier_element(gpa, parser, "x", true);
    const name = try parse_auto_accessors.__build_auto_accessor_object(gpa, parser, &state, static);
    try expect_tree(&test_parser, name, "identifier:K");
}

test "__build_auto_accessor_member, __build_list and __build_auto_accessor_method build nodes" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a   ");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    const location = parser.current.location;

    const reference = try syntax_tree.add_string(gpa, parser.tree, "s");
    const object = try parser_module.add_node(gpa, parser, location, .this_expression);
    const name = try parser_module.add_node(gpa, parser, location, .{
        .private_identifier = reference,
    });
    const member = try parse_auto_accessors.__build_auto_accessor_member(
        gpa,
        parser,
        object,
        name,
    );
    try expect_tree(
        &test_parser,
        member,
        "member_expression{ object=this_expression property=private_identifier:s }",
    );

    const empty = try parse_auto_accessors.__build_list(gpa, parser, &.{});
    try expectEqual(0, empty.count);
    const list = try parse_auto_accessors.__build_list(gpa, parser, &.{ object, name });
    try expectEqual(2, list.count);
    try expectEqual(name, syntax_tree.node_list_items(&test_parser.tree, list)[1]);

    const element = try identifier_element(gpa, parser, "m", true);
    const statement = try parser_module.add_node(gpa, parser, location, .{
        .return_statement = null,
    });
    const method = try parse_auto_accessors.__build_auto_accessor_method(
        gpa,
        parser,
        element,
        element.key,
        .{
            .kind = .set,
            .parameters = &.{object},
            .statements = &.{statement},
        },
    );
    try expect_tree(
        &test_parser,
        method,
        "method_definition{ key=identifier:m value=function_expression{ " ++
            "params=[this_expression] body=block_statement[return_statement] } kind=set " ++
            "is_static }",
    );
}

test "build_auto_accessor renames the field's key and notes the accessor" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a   ");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    var state = try class_state_for(gpa, parser, null);
    defer deinit_class_state(gpa, &state);

    const element = try identifier_element(gpa, parser, "v", false);
    const field = try parser_module.add_node(gpa, parser, element.location, .{
        .property_definition = .{
            .key = element.key,
            .value = null,
            .is_computed = true,
            .is_static = false,
        },
    });
    const parts = try parse_auto_accessors.build_auto_accessor(gpa, parser, &state, element, field);
    try expectEqual(field, parts.storage);
    try expectEqual(1, state.auto_accessors.items.len);
    const noted = state.auto_accessors.items[0];
    try expectEqualStrings("v", syntax_tree.string_bytes(&test_parser.tree, noted.base));
    try expect_tree(&test_parser, field, "property_definition{ key=private_identifier:v }");
    const definition = syntax_tree.node_at(&test_parser.tree, field).data.property_definition;
    try expectEqual(noted.storage_names[0], definition.key);
}

test "name_storage names each field after the names the body uses" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a   ");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    var state = try class_state_for(gpa, parser, null);
    defer deinit_class_state(gpa, &state);
    const location = parser.current.location;

    const empty_start = test_parser.tree.nodes.items.len;
    try parse_auto_accessors.name_storage(gpa, parser, &state, empty_start);

    const taken = try syntax_tree.add_string(gpa, parser.tree, "p_accessor_storage");
    _ = try parser_module.add_node(gpa, parser, location, .{ .private_identifier = taken });
    const nodes_start = test_parser.tree.nodes.items.len;
    _ = try parser_module.add_node(gpa, parser, location, .{ .private_identifier = taken });
    const base = try syntax_tree.add_string(gpa, parser.tree, "p");
    var nodes: [3]NodeIndex = undefined;
    for (&nodes) |*node| {
        node.* = try parser_module.add_node(gpa, parser, location, .{
            .private_identifier = base,
        });
    }
    try state.auto_accessors.append(gpa, .{
        .base = base,
        .storage_names = nodes,
    });
    try parse_auto_accessors.name_storage(gpa, parser, &state, nodes_start);
    for (nodes) |node| {
        try expect_tree(&test_parser, node, "private_identifier:p_1_accessor_storage");
    }
}

test "__name_storage_is_used skips unnamed fields and __is_unnamed_storage finds them" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a   ");
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;
    const location = parser.current.location;

    const name = try syntax_tree.add_string(gpa, parser.tree, "q_accessor_storage");
    const unnamed_node = try parser_module.add_node(gpa, parser, location, .{
        .private_identifier = name,
    });
    _ = try parser_module.add_node(gpa, parser, location, .{ .identifier = name });
    const unnamed = [_]parse_auto_accessors.AutoAccessor{.{
        .base = name,
        .storage_names = .{ unnamed_node, unnamed_node, unnamed_node },
    }};
    try expect(!parse_auto_accessors.__name_storage_is_used(
        parser,
        &unnamed,
        0,
        "q_accessor_storage",
    ));
    try expect(parse_auto_accessors.__name_storage_is_used(parser, &.{}, 0, "q_accessor_storage"));
    try expect(!parse_auto_accessors.__name_storage_is_used(parser, &.{}, 0, "other"));
    try expect(parse_auto_accessors.__is_unnamed_storage(&unnamed, unnamed_node));
    try expect(!parse_auto_accessors.__is_unnamed_storage(&unnamed, unnamed_node + 1));
    try expect(!parse_auto_accessors.__is_unnamed_storage(&.{}, unnamed_node));
}

fn parse_accessors_with_allocator(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "class A { #x_accessor_storage; accessor x = 1; static accessor 'y'; " ++
            "accessor #z; abstract accessor w; m() { class B { accessor x; } } }",
    );
    defer deinit_test_parser(gpa, &test_parser);
    const parser = &test_parser.parser;

    while (parser.current.kind != .end_of_file) {
        _ = try parse_statements.parse_statement_list_item(gpa, parser);
    }
}

test "auto-accessors free everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_accessors_with_allocator,
        .{},
    );
}
