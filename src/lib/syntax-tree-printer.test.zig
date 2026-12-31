//
// Tests syntax-tree-printer.zig. Most tests build a small tree with syntax-tree.zig's functions,
// print it and compare the output with the lines acorn's tree gives for the same code, so every
// node type, flag and escape is checked without the parser. The tests of print_module parse real
// source, so they check the streaming of items, the errors and the failures of the reader, the
// writer and the allocator.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const printer = @import("syntax-tree-printer.zig");
const syntax_tree = @import("syntax-tree.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const Diagnostic = diagnostic_module.Diagnostic;
const Child = printer.Child;
const PrintTask = printer.PrintTask;
const Data = syntax_tree.Data;
const NodeIndex = syntax_tree.NodeIndex;
const NodeList = syntax_tree.NodeList;
const StringReference = syntax_tree.StringReference;
const Tree = syntax_tree.Tree;

//
// Adds a node of `data` to `tree` at line 1, column 1, which no printed line shows.
//
fn add(tree: *Tree, data: Data) !NodeIndex {
    return syntax_tree.add_node(std.testing.allocator, tree, .{
        .location = .{
            .line = 1,
            .column = 1,
        },
        .is_parenthesized = false,
        .data = data,
    });
}

//
// Adds `text` to the strings of `tree`.
//
fn string(tree: *Tree, text: []const u8) !StringReference {
    return syntax_tree.add_string(std.testing.allocator, tree, text);
}

//
// Adds an Identifier named `name`.
//
fn identifier(tree: *Tree, name: []const u8) !NodeIndex {
    return add(tree, .{
        .identifier = try string(tree, name),
    });
}

//
// Adds a numeric Literal written as `raw`.
//
fn number(tree: *Tree, raw: []const u8) !NodeIndex {
    return add(tree, .{
        .numeric_literal = try string(tree, raw),
    });
}

//
// Adds a string Literal whose value is `value`.
//
fn string_literal(tree: *Tree, value: []const u8) !NodeIndex {
    return add(tree, .{
        .string_literal = try string(tree, value),
    });
}

//
// Adds `indexes` to `tree` as one list.
//
fn list(tree: *Tree, indexes: []const NodeIndex) !NodeList {
    return syntax_tree.add_node_list(std.testing.allocator, tree, indexes);
}

//
// Adds an empty BlockStatement.
//
fn empty_block(tree: *Tree) !NodeIndex {
    return add(tree, .{
        .block_statement = syntax_tree.empty_node_list,
    });
}

//
// Prints the node at `index` of `tree` at depth 0 and checks the output is `expected`.
//
fn expect_printed(tree: *const Tree, index: NodeIndex, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();

    var tasks: std.ArrayList(PrintTask) = .empty;
    defer tasks.deinit(gpa);

    try printer.print_node(gpa, &output.writer, tree, &tasks, index, 0);
    try expectEqualStrings(expected, output.written());
    try expectEqual(0, tasks.items.len);
}

//
// Prints `bytes` with print_json_string and checks the output is `expected`.
//
fn expect_json(bytes: []const u8, expected: []const u8) !void {
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try printer.print_json_string(&writer, bytes);
    try expectEqualStrings(expected, writer.buffered());
}

//
// Sets up an empty tree for a test, which the test frees with deinit_tree.
//
fn new_tree() Tree {
    var tree: Tree = undefined;
    syntax_tree.init_tree(&tree);
    return tree;
}

//
// Parses `source` with print_module, reading it through a ChunkedReader that hands out a few
// bytes at a time, and prints its tree to `writer`. Returns the error print_module returns, so a
// test can check an error and the output printed before it.
//
fn print_source(
    gpa: Allocator,
    source: []const u8,
    writer: *std.Io.Writer,
    diagnostic: *Diagnostic,
) !void {
    var buffer: [16]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, source, &buffer, .{
        .chunk_size = 5,
    });
    try printer.print_module(gpa, &chunked_reader.interface, writer, diagnostic);
}

//
// Checks print_module prints `Program` alone for an empty module, as acorn leaves out an empty
// body.
//
test "print_module prints Program alone for an empty module" {
    const gpa = std.testing.allocator;
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();

    var diagnostic: Diagnostic = undefined;
    try print_source(gpa, "// only a comment\n", &output.writer, &diagnostic);
    try expectEqualStrings("Program\n", output.written());
}

//
// Checks print_module prints every item of a module under `body:`, each with its whole tree, in
// the order of the source.
//
test "print_module prints every item under body" {
    const gpa = std.testing.allocator;
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();

    var diagnostic: Diagnostic = undefined;
    try print_source(gpa, "console.log(\"Hello, world!\")\n;;\n", &output.writer, &diagnostic);
    try expectEqualStrings(
        \\Program
        \\  body:
        \\    ExpressionStatement
        \\      expression: CallExpression
        \\        callee: MemberExpression
        \\          object: Identifier console
        \\          property: Identifier log
        \\        arguments:
        \\          Literal "Hello, world!"
        \\    EmptyStatement
        \\
    , output.written());
}

//
// Checks print_module has printed every item before a syntax error when it returns the error, and
// that the diagnostic points at the error.
//
test "print_module prints the items before a syntax error" {
    const gpa = std.testing.allocator;
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();

    var diagnostic: Diagnostic = undefined;
    try expectError(
        error.InvalidSyntax,
        print_source(gpa, "a\nb\n)\n", &output.writer, &diagnostic),
    );
    try expectEqualStrings(
        \\Program
        \\  body:
        \\    ExpressionStatement
        \\      expression: Identifier a
        \\    ExpressionStatement
        \\      expression: Identifier b
        \\
    , output.written());
    try expectEqual(3, diagnostic.location.line);
    try expectEqual(1, diagnostic.location.column);
}

//
// Checks print_module returns error.ReadFailed when the source cannot be read, after printing the
// items it read.
//
test "print_module returns the reader's failure" {
    const gpa = std.testing.allocator;
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();

    var buffer: [16]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, "a;\nb;\nc;\n", &buffer, .{
        .chunk_size = 2,
        .failure_position = 5,
    });
    var diagnostic: Diagnostic = undefined;
    try expectError(
        error.ReadFailed,
        printer.print_module(gpa, &chunked_reader.interface, &output.writer, &diagnostic),
    );
    try expectEqualStrings(
        \\Program
        \\  body:
        \\    ExpressionStatement
        \\      expression: Identifier a
        \\
    , output.written());
}

//
// Checks print_module returns error.WriteFailed when the writer fails, whether at `Program` or in
// an item.
//
test "print_module returns the writer's failure" {
    const gpa = std.testing.allocator;
    var diagnostic: Diagnostic = undefined;
    var source_buffer: [16]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, "a;", &source_buffer, .{
        .chunk_size = 2,
    });
    var failing: std.Io.Writer = .failing;
    try expectError(
        error.WriteFailed,
        printer.print_module(gpa, &chunked_reader.interface, &failing, &diagnostic),
    );

    //
    // Room for `Program` and `  body:` only, so the item's line fails.
    //
    chunked_reader_module.init_chunked_reader(&chunked_reader, "a;", &source_buffer, .{
        .chunk_size = 2,
    });
    var output_buffer: [16]u8 = undefined;
    var fixed: std.Io.Writer = .fixed(&output_buffer);
    try expectError(
        error.WriteFailed,
        printer.print_module(gpa, &chunked_reader.interface, &fixed, &diagnostic),
    );
    try expectEqualStrings("Program\n  body:\n", fixed.buffered());
}

//
// Parses and prints a module of several items with the allocator checkAllAllocationFailures
// gives.
//
fn print_module_example(gpa: Allocator) !void {
    var buffer: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var diagnostic: Diagnostic = undefined;
    try print_source(
        gpa,
        "import a from \"./a.js\"\nlet [b, , c] = [1, 2, 3]\nclass D { #e = `x${b}y` }\n",
        &writer,
        &diagnostic,
    );
}

//
// Checks print_module frees everything it allocated, whichever allocation fails.
//
test "print_module frees its memory when an allocation fails" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        print_module_example,
        .{},
    );
}

//
// Checks print_module prints a module of the items with the deepest nesting acorn's tree gives a
// line to, with the fields in acorn's order, against acorn's own output.
//
test "print_module prints the same tree as acorn" {
    const gpa = std.testing.allocator;
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();

    var diagnostic: Diagnostic = undefined;
    try print_source(
        gpa,
        "label: for (const [a = 1, ...b] of c) { if (a) break label }\n" ++
            "export { d as \"e\" } from \"./f.js\" with { type: \"json\" }\n",
        &output.writer,
        &diagnostic,
    );
    try expectEqualStrings(
        \\Program
        \\  body:
        \\    LabeledStatement
        \\      body: ForOfStatement
        \\        left: VariableDeclaration kind=const
        \\          declarations:
        \\            VariableDeclarator
        \\              id: ArrayPattern
        \\                elements:
        \\                  AssignmentPattern
        \\                    left: Identifier a
        \\                    right: Literal 1
        \\                  RestElement
        \\                    argument: Identifier b
        \\        right: Identifier c
        \\        body: BlockStatement
        \\          body:
        \\            IfStatement
        \\              test: Identifier a
        \\              consequent: BreakStatement
        \\                label: Identifier label
        \\      label: Identifier label
        \\    ExportNamedDeclaration
        \\      specifiers:
        \\        ExportSpecifier
        \\          local: Identifier d
        \\          exported: Literal "e"
        \\      source: Literal "./f.js"
        \\      attributes:
        \\        ImportAttribute
        \\          key: Identifier type
        \\          value: Literal "json"
        \\
    , output.written());
}

//
// Checks __print_module_on_module_request accepts a specifier and keeps no note of it.
//
test "__print_module_on_module_request takes no note" {
    var context: u8 = 7;
    try printer.__print_module_on_module_request(&context, std.testing.allocator, "./a.js", &.{}, .{
        .line = 1,
        .column = 8,
    });
    try expectEqual(7, context);
}

//
// Checks names and every kind of Literal: a name as it is, a string in JSON quotes, a number,
// BigInt and regular expression as the source writes them, and true, false and null.
//
test "print_node prints names and literals" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const elements = try list(&tree, &.{
        try identifier(&tree, "café"),
        try add(&tree, .{
            .private_identifier = try string(&tree, "count"),
        }),
        try string_literal(&tree, "say \"hi\"\n"),
        try number(&tree, "0x1F"),
        try add(&tree, .{
            .bigint_literal = try string(&tree, "10n"),
        }),
        try add(&tree, .{
            .regular_expression_literal = try string(&tree, "/a[/]b/gu"),
        }),
        try add(&tree, .{
            .boolean_literal = true,
        }),
        try add(&tree, .{
            .boolean_literal = false,
        }),
        try add(&tree, .null_literal),
        try add(&tree, .this_expression),
        try add(&tree, .super),
    });
    const array = try add(&tree, .{
        .array_expression = elements,
    });
    try expect_printed(&tree, array,
        \\ArrayExpression
        \\  elements:
        \\    Identifier café
        \\    PrivateIdentifier count
        \\    Literal "say \"hi\"\n"
        \\    Literal 0x1F
        \\    Literal 10n
        \\    Literal /a[/]b/gu
        \\    Literal true
        \\    Literal false
        \\    Literal null
        \\    ThisExpression
        \\    Super
        \\
    );
}

//
// Checks an array prints a hole as `null` and a spread element with its argument, and an empty
// array prints no list.
//
test "print_node prints holes, spreads and empty arrays" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const spread = try add(&tree, .{
        .spread_element = try identifier(&tree, "rest"),
    });
    const empty = try add(&tree, .{
        .array_expression = syntax_tree.empty_node_list,
    });
    const array = try add(&tree, .{
        .array_expression = try list(&tree, &.{
            try add(&tree, .array_hole),
            spread,
            empty,
        }),
    });
    try expect_printed(&tree, array,
        \\ArrayExpression
        \\  elements:
        \\    null
        \\    SpreadElement
        \\      argument: Identifier rest
        \\    ArrayExpression
        \\
    );
}

//
// Checks a Property prints its flags in acorn's order, method, shorthand and computed, then its
// kind, then its key and value.
//
test "print_node prints properties with their flags and kinds" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const shorthand = try add(&tree, .{
        .property = .{
            .key = try identifier(&tree, "a"),
            .value = try identifier(&tree, "a"),
            .kind = .init,
            .is_method = false,
            .is_shorthand = true,
            .is_computed = false,
        },
    });
    const method = try add(&tree, .{
        .property = .{
            .key = try identifier(&tree, "b"),
            .value = try add(&tree, .{
                .function_expression = .{
                    .id = null,
                    .params = syntax_tree.empty_node_list,
                    .body = try empty_block(&tree),
                    .is_async = false,
                    .is_generator = false,
                },
            }),
            .kind = .init,
            .is_method = true,
            .is_shorthand = false,
            .is_computed = true,
        },
    });
    const getter = try add(&tree, .{
        .property = .{
            .key = try string_literal(&tree, "c"),
            .value = try number(&tree, "1"),
            .kind = .get,
            .is_method = false,
            .is_shorthand = false,
            .is_computed = false,
        },
    });
    const setter = try add(&tree, .{
        .property = .{
            .key = try number(&tree, "2"),
            .value = try number(&tree, "3"),
            .kind = .set,
            .is_method = false,
            .is_shorthand = false,
            .is_computed = false,
        },
    });
    const object = try add(&tree, .{
        .object_expression = try list(&tree, &.{ shorthand, method, getter, setter }),
    });
    try expect_printed(&tree, object,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    Property method computed kind=init
        \\      key: Identifier b
        \\      value: FunctionExpression
        \\        body: BlockStatement
        \\    Property kind=get
        \\      key: Literal "c"
        \\      value: Literal 1
        \\    Property kind=set
        \\      key: Literal 2
        \\      value: Literal 3
        \\
    );
}

//
// Checks functions print `generator` before `async`, then their name, parameters and body, and an
// arrow function prints `expression` before `async`.
//
test "print_node prints functions and arrow functions" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const declaration = try add(&tree, .{
        .function_declaration = .{
            .id = try identifier(&tree, "f"),
            .params = try list(&tree, &.{
                try identifier(&tree, "a"),
                try add(&tree, .{
                    .rest_element = try identifier(&tree, "b"),
                }),
            }),
            .body = try empty_block(&tree),
            .is_async = true,
            .is_generator = true,
        },
    });
    const generator = try add(&tree, .{
        .function_expression = .{
            .id = try identifier(&tree, "g"),
            .params = syntax_tree.empty_node_list,
            .body = try empty_block(&tree),
            .is_async = false,
            .is_generator = true,
        },
    });
    const arrow = try add(&tree, .{
        .arrow_function_expression = .{
            .params = try list(&tree, &.{try identifier(&tree, "x")}),
            .body = try identifier(&tree, "x"),
            .is_async = true,
            .is_expression = true,
        },
    });
    const block_arrow = try add(&tree, .{
        .arrow_function_expression = .{
            .params = syntax_tree.empty_node_list,
            .body = try empty_block(&tree),
            .is_async = false,
            .is_expression = false,
        },
    });
    const sequence = try add(&tree, .{
        .sequence_expression = try list(&tree, &.{ declaration, generator, arrow, block_arrow }),
    });
    try expect_printed(&tree, sequence,
        \\SequenceExpression
        \\  expressions:
        \\    FunctionDeclaration generator async
        \\      id: Identifier f
        \\      params:
        \\        Identifier a
        \\        RestElement
        \\          argument: Identifier b
        \\      body: BlockStatement
        \\    FunctionExpression generator
        \\      id: Identifier g
        \\      body: BlockStatement
        \\    ArrowFunctionExpression expression async
        \\      params:
        \\        Identifier x
        \\      body: Identifier x
        \\    ArrowFunctionExpression
        \\      body: BlockStatement
        \\
    );
}

//
// Checks a class prints its name, superclass and a ClassBody holding its elements: methods with
// `static`, `computed` and their kind, fields with and without a value, and static blocks. An
// empty class prints its ClassBody with no list.
//
test "print_node prints classes and their elements" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const function = try add(&tree, .{
        .function_expression = .{
            .id = null,
            .params = syntax_tree.empty_node_list,
            .body = try empty_block(&tree),
            .is_async = false,
            .is_generator = false,
        },
    });
    const constructor = try add(&tree, .{
        .method_definition = .{
            .key = try identifier(&tree, "constructor"),
            .value = function,
            .kind = .constructor,
            .is_computed = false,
            .is_static = false,
        },
    });
    const getter = try add(&tree, .{
        .method_definition = .{
            .key = try identifier(&tree, "k"),
            .value = function,
            .kind = .get,
            .is_computed = true,
            .is_static = true,
        },
    });
    const setter = try add(&tree, .{
        .method_definition = .{
            .key = try add(&tree, .{
                .private_identifier = try string(&tree, "p"),
            }),
            .value = function,
            .kind = .set,
            .is_computed = false,
            .is_static = false,
        },
    });
    const method = try add(&tree, .{
        .method_definition = .{
            .key = try identifier(&tree, "m"),
            .value = function,
            .kind = .method,
            .is_computed = false,
            .is_static = false,
        },
    });
    const field = try add(&tree, .{
        .property_definition = .{
            .key = try identifier(&tree, "x"),
            .value = try number(&tree, "1"),
            .is_computed = true,
            .is_static = true,
        },
    });
    const bare_field = try add(&tree, .{
        .property_definition = .{
            .key = try identifier(&tree, "y"),
            .value = null,
            .is_computed = false,
            .is_static = false,
        },
    });
    const static_block = try add(&tree, .{
        .static_block = try list(&tree, &.{try add(&tree, .empty_statement)}),
    });
    const declaration = try add(&tree, .{
        .class_declaration = .{
            .id = try identifier(&tree, "A"),
            .super_class = try identifier(&tree, "B"),
            .body = try list(&tree, &.{
                constructor,
                getter,
                setter,
                method,
                field,
                bare_field,
                static_block,
            }),
            .body_location = .{
                .line = 1,
                .column = 19,
            },
        },
    });
    const expression = try add(&tree, .{
        .class_expression = .{
            .id = null,
            .super_class = null,
            .body = syntax_tree.empty_node_list,
            .body_location = .{
                .line = 1,
                .column = 7,
            },
        },
    });
    const sequence = try add(&tree, .{
        .sequence_expression = try list(&tree, &.{ declaration, expression }),
    });
    try expect_printed(&tree, sequence,
        \\SequenceExpression
        \\  expressions:
        \\    ClassDeclaration
        \\      id: Identifier A
        \\      superClass: Identifier B
        \\      body: ClassBody
        \\        body:
        \\          MethodDefinition kind=constructor
        \\            key: Identifier constructor
        \\            value: FunctionExpression
        \\              body: BlockStatement
        \\          MethodDefinition static computed kind=get
        \\            key: Identifier k
        \\            value: FunctionExpression
        \\              body: BlockStatement
        \\          MethodDefinition kind=set
        \\            key: PrivateIdentifier p
        \\            value: FunctionExpression
        \\              body: BlockStatement
        \\          MethodDefinition kind=method
        \\            key: Identifier m
        \\            value: FunctionExpression
        \\              body: BlockStatement
        \\          PropertyDefinition static computed
        \\            key: Identifier x
        \\            value: Literal 1
        \\          PropertyDefinition
        \\            key: Identifier y
        \\          StaticBlock
        \\            body:
        \\              EmptyStatement
        \\    ClassExpression
        \\      body: ClassBody
        \\
    );
}

//
// Checks a template prints its expressions before its quasis, as acorn's fields come, and each
// TemplateElement prints `cooked=`, left out when the escape is invalid, then `raw=` and `tail`.
//
test "print_node prints templates and tagged templates" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const head = try add(&tree, .{
        .template_element = .{
            .cooked = try string(&tree, "a\n"),
            .raw = try string(&tree, "a\\n"),
            .is_tail = false,
        },
    });
    const tail = try add(&tree, .{
        .template_element = .{
            .cooked = null,
            .raw = try string(&tree, "\\unicode"),
            .is_tail = true,
        },
    });
    const template = try add(&tree, .{
        .template_literal = .{
            .quasis = try list(&tree, &.{ head, tail }),
            .expressions = try list(&tree, &.{try identifier(&tree, "b")}),
        },
    });
    const tagged = try add(&tree, .{
        .tagged_template_expression = .{
            .tag = try identifier(&tree, "tag"),
            .quasi = template,
        },
    });
    try expect_printed(&tree, tagged,
        \\TaggedTemplateExpression
        \\  tag: Identifier tag
        \\  quasi: TemplateLiteral
        \\    expressions:
        \\      Identifier b
        \\    quasis:
        \\      TemplateElement cooked="a\n" raw="a\\n"
        \\      TemplateElement raw="\\unicode" tail
        \\
    );
}

//
// Checks member expressions, calls, optional chains, `new`, meta properties and `import()`
// print their flags and children in acorn's order, leaving out empty arguments and a missing
// second argument of `import()`.
//
test "print_node prints members, calls, chains and new" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const member = try add(&tree, .{
        .member_expression = .{
            .object = try identifier(&tree, "a"),
            .property = try number(&tree, "0"),
            .is_computed = true,
            .is_optional = true,
        },
    });
    const call = try add(&tree, .{
        .call_expression = .{
            .callee = member,
            .arguments = try list(&tree, &.{try identifier(&tree, "x")}),
            .is_optional = true,
        },
    });
    const chain = try add(&tree, .{
        .chain_expression = call,
    });
    const new_without_arguments = try add(&tree, .{
        .new_expression = .{
            .callee = try identifier(&tree, "C"),
            .arguments = syntax_tree.empty_node_list,
        },
    });
    const new_with_arguments = try add(&tree, .{
        .new_expression = .{
            .callee = try identifier(&tree, "D"),
            .arguments = try list(&tree, &.{try number(&tree, "1")}),
        },
    });
    const meta = try add(&tree, .{
        .meta_property = .{
            .meta = try identifier(&tree, "import"),
            .property = try identifier(&tree, "meta"),
        },
    });
    const plain_member = try add(&tree, .{
        .member_expression = .{
            .object = meta,
            .property = try identifier(&tree, "url"),
            .is_computed = false,
            .is_optional = false,
        },
    });
    const plain_call = try add(&tree, .{
        .call_expression = .{
            .callee = try add(&tree, .super),
            .arguments = syntax_tree.empty_node_list,
            .is_optional = false,
        },
    });
    const import_one = try add(&tree, .{
        .import_expression = .{
            .source = try string_literal(&tree, "./a.js"),
            .options = null,
        },
    });
    const import_two = try add(&tree, .{
        .import_expression = .{
            .source = try identifier(&tree, "s"),
            .options = try identifier(&tree, "o"),
        },
    });
    const sequence = try add(&tree, .{
        .sequence_expression = try list(&tree, &.{
            chain,
            new_without_arguments,
            new_with_arguments,
            plain_member,
            plain_call,
            import_one,
            import_two,
        }),
    });
    try expect_printed(&tree, sequence,
        \\SequenceExpression
        \\  expressions:
        \\    ChainExpression
        \\      expression: CallExpression optional
        \\        callee: MemberExpression computed optional
        \\          object: Identifier a
        \\          property: Literal 0
        \\        arguments:
        \\          Identifier x
        \\    NewExpression
        \\      callee: Identifier C
        \\    NewExpression
        \\      callee: Identifier D
        \\      arguments:
        \\        Literal 1
        \\    MemberExpression
        \\      object: MetaProperty
        \\        meta: Identifier import
        \\        property: Identifier meta
        \\      property: Identifier url
        \\    CallExpression
        \\      callee: Super
        \\    ImportExpression
        \\      source: Literal "./a.js"
        \\    ImportExpression
        \\      source: Identifier s
        \\      options: Identifier o
        \\
    );
}

//
// Checks the operator expressions print `operator=` and their flags, with a postfix update
// printing no `prefix` and a unary expression always printing it.
//
test "print_node prints operator expressions" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const prefix = try add(&tree, .{
        .update_expression = .{
            .operator = .@"++",
            .argument = try identifier(&tree, "i"),
            .is_prefix = true,
        },
    });
    const postfix = try add(&tree, .{
        .update_expression = .{
            .operator = .@"--",
            .argument = try identifier(&tree, "j"),
            .is_prefix = false,
        },
    });
    const unary = try add(&tree, .{
        .unary_expression = .{
            .operator = .typeof,
            .argument = try identifier(&tree, "k"),
        },
    });
    const binary = try add(&tree, .{
        .binary_expression = .{
            .operator = .instanceof,
            .left = try add(&tree, .{
                .private_identifier = try string(&tree, "x"),
            }),
            .right = try identifier(&tree, "o"),
        },
    });
    const logical = try add(&tree, .{
        .logical_expression = .{
            .operator = .@"??",
            .left = try identifier(&tree, "a"),
            .right = try identifier(&tree, "b"),
        },
    });
    const conditional = try add(&tree, .{
        .conditional_expression = .{
            .test_expression = try identifier(&tree, "c"),
            .consequent = try number(&tree, "1"),
            .alternate = try number(&tree, "2"),
        },
    });
    const assignment = try add(&tree, .{
        .assignment_expression = .{
            .operator = .@"&&=",
            .left = try identifier(&tree, "d"),
            .right = try number(&tree, "3"),
        },
    });
    const delegate = try add(&tree, .{
        .yield_expression = .{
            .argument = try identifier(&tree, "e"),
            .is_delegate = true,
        },
    });
    const bare_yield = try add(&tree, .{
        .yield_expression = .{
            .argument = null,
            .is_delegate = false,
        },
    });
    const await_expression = try add(&tree, .{
        .await_expression = try identifier(&tree, "p"),
    });
    const sequence = try add(&tree, .{
        .sequence_expression = try list(&tree, &.{
            prefix,
            postfix,
            unary,
            binary,
            logical,
            conditional,
            assignment,
            delegate,
            bare_yield,
            await_expression,
        }),
    });
    try expect_printed(&tree, sequence,
        \\SequenceExpression
        \\  expressions:
        \\    UpdateExpression operator=++ prefix
        \\      argument: Identifier i
        \\    UpdateExpression operator=--
        \\      argument: Identifier j
        \\    UnaryExpression operator=typeof prefix
        \\      argument: Identifier k
        \\    BinaryExpression operator=instanceof
        \\      left: PrivateIdentifier x
        \\      right: Identifier o
        \\    LogicalExpression operator=??
        \\      left: Identifier a
        \\      right: Identifier b
        \\    ConditionalExpression
        \\      test: Identifier c
        \\      consequent: Literal 1
        \\      alternate: Literal 2
        \\    AssignmentExpression operator=&&=
        \\      left: Identifier d
        \\      right: Literal 3
        \\    YieldExpression delegate
        \\      argument: Identifier e
        \\    YieldExpression
        \\    AwaitExpression
        \\      argument: Identifier p
        \\
    );
}

//
// Checks every operator of every operator enum prints as the source writes it, so a misspelt
// enum value cannot print a different operator from acorn's.
//
test "print_node_head prints every operator as the source writes it" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const operand = try identifier(&tree, "a");
    var buffer: [64]u8 = undefined;
    const binary_texts = [_][]const u8{
        "==", "!=", "===", "!==", "<", "<=", ">", ">=", "<<", ">>", ">>>",
        "+",  "-",  "*",   "/",   "%", "**", "|", "^",  "&",  "in", "instanceof",
    };
    for (std.enums.values(syntax_tree.BinaryOperator), binary_texts) |operator, text| {
        var writer: std.Io.Writer = .fixed(&buffer);
        const node = syntax_tree.node_at(&tree, try add(&tree, .{
            .binary_expression = .{
                .operator = operator,
                .left = operand,
                .right = operand,
            },
        }));
        try printer.print_node_head(&writer, &tree, node);
        try expectEqualStrings("BinaryExpression operator=", writer.buffered()[0..26]);
        try expectEqualStrings(text, writer.buffered()[26..]);
    }
    const assignment_texts = [_][]const u8{
        "=",  "+=", "-=", "*=",  "/=",  "%=",  "**=", "<<=",
        ">>=", ">>>=", "|=", "^=", "&=", "||=", "&&=", "??=",
    };
    for (std.enums.values(syntax_tree.AssignmentOperator), assignment_texts) |operator, text| {
        var writer: std.Io.Writer = .fixed(&buffer);
        const node = syntax_tree.node_at(&tree, try add(&tree, .{
            .assignment_expression = .{
                .operator = operator,
                .left = operand,
                .right = operand,
            },
        }));
        try printer.print_node_head(&writer, &tree, node);
        try expectEqualStrings("AssignmentExpression operator=", writer.buffered()[0..30]);
        try expectEqualStrings(text, writer.buffered()[30..]);
    }
    const unary_texts = [_][]const u8{ "-", "+", "!", "~", "typeof", "void", "delete" };
    for (std.enums.values(syntax_tree.UnaryOperator), unary_texts) |operator, text| {
        var writer: std.Io.Writer = .fixed(&buffer);
        const node = syntax_tree.node_at(&tree, try add(&tree, .{
            .unary_expression = .{
                .operator = operator,
                .argument = operand,
            },
        }));
        try printer.print_node_head(&writer, &tree, node);
        const printed = writer.buffered();
        try expectEqualStrings("UnaryExpression operator=", printed[0..25]);
        try expectEqualStrings(text, printed[25 .. printed.len - 7]);
        try expectEqualStrings(" prefix", printed[printed.len - 7 ..]);
    }
    const logical_texts = [_][]const u8{ "||", "&&", "??" };
    for (std.enums.values(syntax_tree.LogicalOperator), logical_texts) |operator, text| {
        var writer: std.Io.Writer = .fixed(&buffer);
        const node = syntax_tree.node_at(&tree, try add(&tree, .{
            .logical_expression = .{
                .operator = operator,
                .left = operand,
                .right = operand,
            },
        }));
        try printer.print_node_head(&writer, &tree, node);
        try expectEqualStrings("LogicalExpression operator=", writer.buffered()[0..27]);
        try expectEqualStrings(text, writer.buffered()[27..]);
    }
    const update_texts = [_][]const u8{ "++", "--" };
    for (std.enums.values(syntax_tree.UpdateOperator), update_texts) |operator, text| {
        var writer: std.Io.Writer = .fixed(&buffer);
        const node = syntax_tree.node_at(&tree, try add(&tree, .{
            .update_expression = .{
                .operator = operator,
                .argument = operand,
                .is_prefix = false,
            },
        }));
        try printer.print_node_head(&writer, &tree, node);
        try expectEqualStrings("UpdateExpression operator=", writer.buffered()[0..26]);
        try expectEqualStrings(text, writer.buffered()[26..]);
    }
}

//
// Checks the patterns print their properties, elements, rest and defaults.
//
test "print_node prints patterns" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const with_default = try add(&tree, .{
        .assignment_pattern = .{
            .left = try identifier(&tree, "a"),
            .right = try number(&tree, "1"),
        },
    });
    const property = try add(&tree, .{
        .property = .{
            .key = try identifier(&tree, "a"),
            .value = with_default,
            .kind = .init,
            .is_method = false,
            .is_shorthand = true,
            .is_computed = false,
        },
    });
    const array_pattern = try add(&tree, .{
        .array_pattern = try list(&tree, &.{
            try add(&tree, .array_hole),
            try add(&tree, .{
                .rest_element = try identifier(&tree, "b"),
            }),
        }),
    });
    const object_pattern = try add(&tree, .{
        .object_pattern = try list(&tree, &.{ property, array_pattern }),
    });
    try expect_printed(&tree, object_pattern,
        \\ObjectPattern
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: AssignmentPattern
        \\        left: Identifier a
        \\        right: Literal 1
        \\    ArrayPattern
        \\      elements:
        \\        null
        \\        RestElement
        \\          argument: Identifier b
        \\
    );
}

//
// Checks the simple statements and the ones with optional parts print their children in acorn's
// order, LabeledStatement with its body before its label, and leave out the missing parts.
//
test "print_node prints simple statements" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const statements = try list(&tree, &.{
        try add(&tree, .{
            .expression_statement = try identifier(&tree, "a"),
        }),
        try add(&tree, .empty_statement),
        try add(&tree, .debugger_statement),
        try add(&tree, .{
            .return_statement = try identifier(&tree, "b"),
        }),
        try add(&tree, .{
            .return_statement = null,
        }),
        try add(&tree, .{
            .labeled_statement = .{
                .label = try identifier(&tree, "outer"),
                .body = try add(&tree, .{
                    .break_statement = try identifier(&tree, "outer"),
                }),
            },
        }),
        try add(&tree, .{
            .break_statement = null,
        }),
        try add(&tree, .{
            .continue_statement = try identifier(&tree, "outer"),
        }),
        try add(&tree, .{
            .continue_statement = null,
        }),
        try add(&tree, .{
            .throw_statement = try identifier(&tree, "e"),
        }),
    });
    const block = try add(&tree, .{
        .block_statement = statements,
    });
    try expect_printed(&tree, block,
        \\BlockStatement
        \\  body:
        \\    ExpressionStatement
        \\      expression: Identifier a
        \\    EmptyStatement
        \\    DebuggerStatement
        \\    ReturnStatement
        \\      argument: Identifier b
        \\    ReturnStatement
        \\    LabeledStatement
        \\      body: BreakStatement
        \\        label: Identifier outer
        \\      label: Identifier outer
        \\    BreakStatement
        \\    ContinueStatement
        \\      label: Identifier outer
        \\    ContinueStatement
        \\    ThrowStatement
        \\      argument: Identifier e
        \\
    );
}

//
// Checks `if`, `switch` and `try` print their parts, SwitchCase with its consequent before its
// test, and leave out an `else`, a `default` test, a catch binding and a missing handler or
// finalizer.
//
test "print_node prints if, switch and try" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const if_else = try add(&tree, .{
        .if_statement = .{
            .test_expression = try identifier(&tree, "a"),
            .consequent = try add(&tree, .empty_statement),
            .alternate = try add(&tree, .debugger_statement),
        },
    });
    const if_alone = try add(&tree, .{
        .if_statement = .{
            .test_expression = try identifier(&tree, "b"),
            .consequent = try add(&tree, .empty_statement),
            .alternate = null,
        },
    });
    const case = try add(&tree, .{
        .switch_case = .{
            .test_expression = try number(&tree, "1"),
            .consequent = try list(&tree, &.{try add(&tree, .{
                .break_statement = null,
            })}),
        },
    });
    const default = try add(&tree, .{
        .switch_case = .{
            .test_expression = null,
            .consequent = syntax_tree.empty_node_list,
        },
    });
    const switch_statement = try add(&tree, .{
        .switch_statement = .{
            .discriminant = try identifier(&tree, "c"),
            .cases = try list(&tree, &.{ case, default }),
        },
    });
    const try_catch = try add(&tree, .{
        .try_statement = .{
            .block = try empty_block(&tree),
            .handler = try add(&tree, .{
                .catch_clause = .{
                    .param = try identifier(&tree, "e"),
                    .body = try empty_block(&tree),
                },
            }),
            .finalizer = null,
        },
    });
    const try_finally = try add(&tree, .{
        .try_statement = .{
            .block = try empty_block(&tree),
            .handler = try add(&tree, .{
                .catch_clause = .{
                    .param = null,
                    .body = try empty_block(&tree),
                },
            }),
            .finalizer = try empty_block(&tree),
        },
    });
    const block = try add(&tree, .{
        .block_statement = try list(&tree, &.{
            if_else,
            if_alone,
            switch_statement,
            try_catch,
            try_finally,
        }),
    });
    try expect_printed(&tree, block,
        \\BlockStatement
        \\  body:
        \\    IfStatement
        \\      test: Identifier a
        \\      consequent: EmptyStatement
        \\      alternate: DebuggerStatement
        \\    IfStatement
        \\      test: Identifier b
        \\      consequent: EmptyStatement
        \\    SwitchStatement
        \\      discriminant: Identifier c
        \\      cases:
        \\        SwitchCase
        \\          consequent:
        \\            BreakStatement
        \\          test: Literal 1
        \\        SwitchCase
        \\    TryStatement
        \\      block: BlockStatement
        \\      handler: CatchClause
        \\        param: Identifier e
        \\        body: BlockStatement
        \\    TryStatement
        \\      block: BlockStatement
        \\      handler: CatchClause
        \\        body: BlockStatement
        \\      finalizer: BlockStatement
        \\
    );
}

//
// Checks the loops and variable declarations print their parts, `do`-`while` with its body
// before its test, `for await` with `await`, and a `for` with every part left out prints only
// its body.
//
test "print_node prints loops and declarations" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const declaration = try add(&tree, .{
        .variable_declaration = .{
            .kind = .let,
            .declarations = try list(&tree, &.{
                try add(&tree, .{
                    .variable_declarator = .{
                        .id = try identifier(&tree, "i"),
                        .init = try number(&tree, "0"),
                    },
                }),
                try add(&tree, .{
                    .variable_declarator = .{
                        .id = try identifier(&tree, "j"),
                        .init = null,
                    },
                }),
            }),
        },
    });
    const full_for = try add(&tree, .{
        .for_statement = .{
            .init = declaration,
            .test_expression = try identifier(&tree, "i"),
            .update = try identifier(&tree, "j"),
            .body = try add(&tree, .empty_statement),
        },
    });
    const empty_for = try add(&tree, .{
        .for_statement = .{
            .init = null,
            .test_expression = null,
            .update = null,
            .body = try add(&tree, .empty_statement),
        },
    });
    const var_declaration = try add(&tree, .{
        .variable_declaration = .{
            .kind = .@"var",
            .declarations = try list(&tree, &.{try add(&tree, .{
                .variable_declarator = .{
                    .id = try identifier(&tree, "k"),
                    .init = null,
                },
            })}),
        },
    });
    const for_in = try add(&tree, .{
        .for_in_statement = .{
            .left = var_declaration,
            .right = try identifier(&tree, "o"),
            .body = try add(&tree, .empty_statement),
        },
    });
    const const_declaration = try add(&tree, .{
        .variable_declaration = .{
            .kind = .@"const",
            .declarations = try list(&tree, &.{try add(&tree, .{
                .variable_declarator = .{
                    .id = try identifier(&tree, "v"),
                    .init = null,
                },
            })}),
        },
    });
    const for_await = try add(&tree, .{
        .for_of_statement = .{
            .left = const_declaration,
            .right = try identifier(&tree, "s"),
            .body = try add(&tree, .empty_statement),
            .is_await = true,
        },
    });
    const for_of = try add(&tree, .{
        .for_of_statement = .{
            .left = try identifier(&tree, "x"),
            .right = try identifier(&tree, "t"),
            .body = try add(&tree, .empty_statement),
            .is_await = false,
        },
    });
    const while_statement = try add(&tree, .{
        .while_statement = .{
            .test_expression = try identifier(&tree, "w"),
            .body = try add(&tree, .empty_statement),
        },
    });
    const do_while = try add(&tree, .{
        .do_while_statement = .{
            .body = try add(&tree, .empty_statement),
            .test_expression = try identifier(&tree, "d"),
        },
    });
    const block = try add(&tree, .{
        .block_statement = try list(&tree, &.{
            full_for,
            empty_for,
            for_in,
            for_await,
            for_of,
            while_statement,
            do_while,
        }),
    });
    try expect_printed(&tree, block,
        \\BlockStatement
        \\  body:
        \\    ForStatement
        \\      init: VariableDeclaration kind=let
        \\        declarations:
        \\          VariableDeclarator
        \\            id: Identifier i
        \\            init: Literal 0
        \\          VariableDeclarator
        \\            id: Identifier j
        \\      test: Identifier i
        \\      update: Identifier j
        \\      body: EmptyStatement
        \\    ForStatement
        \\      body: EmptyStatement
        \\    ForInStatement
        \\      left: VariableDeclaration kind=var
        \\        declarations:
        \\          VariableDeclarator
        \\            id: Identifier k
        \\      right: Identifier o
        \\      body: EmptyStatement
        \\    ForOfStatement await
        \\      left: VariableDeclaration kind=const
        \\        declarations:
        \\          VariableDeclarator
        \\            id: Identifier v
        \\      right: Identifier s
        \\      body: EmptyStatement
        \\    ForOfStatement
        \\      left: Identifier x
        \\      right: Identifier t
        \\      body: EmptyStatement
        \\    WhileStatement
        \\      test: Identifier w
        \\      body: EmptyStatement
        \\    DoWhileStatement
        \\      body: EmptyStatement
        \\      test: Identifier d
        \\
    );
}

//
// Checks imports print their specifiers of each kind, source and attributes.
//
test "print_node prints imports" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const attribute = try add(&tree, .{
        .import_attribute = .{
            .key = try string_literal(&tree, "type"),
            .value = try string_literal(&tree, "json"),
        },
    });
    const with_everything = try add(&tree, .{
        .import_declaration = .{
            .specifiers = try list(&tree, &.{
                try add(&tree, .{
                    .import_default_specifier = try identifier(&tree, "a"),
                }),
                try add(&tree, .{
                    .import_specifier = .{
                        .imported = try string_literal(&tree, "b c"),
                        .local = try identifier(&tree, "d"),
                    },
                }),
            }),
            .source = try string_literal(&tree, "./a.json"),
            .attributes = try list(&tree, &.{attribute}),
        },
    });
    const namespace = try add(&tree, .{
        .import_declaration = .{
            .specifiers = try list(&tree, &.{try add(&tree, .{
                .import_namespace_specifier = try identifier(&tree, "ns"),
            })}),
            .source = try string_literal(&tree, "./b.js"),
            .attributes = syntax_tree.empty_node_list,
        },
    });
    const bare = try add(&tree, .{
        .import_declaration = .{
            .specifiers = syntax_tree.empty_node_list,
            .source = try string_literal(&tree, "./c.js"),
            .attributes = syntax_tree.empty_node_list,
        },
    });
    const block = try add(&tree, .{
        .block_statement = try list(&tree, &.{ with_everything, namespace, bare }),
    });
    try expect_printed(&tree, block,
        \\BlockStatement
        \\  body:
        \\    ImportDeclaration
        \\      specifiers:
        \\        ImportDefaultSpecifier
        \\          local: Identifier a
        \\        ImportSpecifier
        \\          imported: Literal "b c"
        \\          local: Identifier d
        \\      source: Literal "./a.json"
        \\      attributes:
        \\        ImportAttribute
        \\          key: Literal "type"
        \\          value: Literal "json"
        \\    ImportDeclaration
        \\      specifiers:
        \\        ImportNamespaceSpecifier
        \\          local: Identifier ns
        \\      source: Literal "./b.js"
        \\    ImportDeclaration
        \\      source: Literal "./c.js"
        \\
    );
}

//
// Checks exports of each kind print their declaration, specifiers, source, exported name and
// attributes, leaving out what each leaves out.
//
test "print_node prints exports" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const declaration = try add(&tree, .{
        .export_named_declaration = .{
            .declaration = try add(&tree, .{
                .function_declaration = .{
                    .id = try identifier(&tree, "f"),
                    .params = syntax_tree.empty_node_list,
                    .body = try empty_block(&tree),
                    .is_async = false,
                    .is_generator = false,
                },
            }),
            .specifiers = syntax_tree.empty_node_list,
            .source = null,
            .attributes = syntax_tree.empty_node_list,
        },
    });
    const specifiers = try add(&tree, .{
        .export_named_declaration = .{
            .declaration = null,
            .specifiers = try list(&tree, &.{try add(&tree, .{
                .export_specifier = .{
                    .local = try identifier(&tree, "a"),
                    .exported = try string_literal(&tree, "b"),
                },
            })}),
            .source = try string_literal(&tree, "./m.js"),
            .attributes = try list(&tree, &.{try add(&tree, .{
                .import_attribute = .{
                    .key = try identifier(&tree, "type"),
                    .value = try string_literal(&tree, "json"),
                },
            })}),
        },
    });
    const default = try add(&tree, .{
        .export_default_declaration = try number(&tree, "1"),
    });
    const all_as = try add(&tree, .{
        .export_all_declaration = .{
            .exported = try identifier(&tree, "ns"),
            .source = try string_literal(&tree, "./n.js"),
            .attributes = syntax_tree.empty_node_list,
        },
    });
    const all = try add(&tree, .{
        .export_all_declaration = .{
            .exported = null,
            .source = try string_literal(&tree, "./o.js"),
            .attributes = try list(&tree, &.{try add(&tree, .{
                .import_attribute = .{
                    .key = try identifier(&tree, "a"),
                    .value = try string_literal(&tree, "b"),
                },
            })}),
        },
    });
    const block = try add(&tree, .{
        .block_statement = try list(&tree, &.{ declaration, specifiers, default, all_as, all }),
    });
    try expect_printed(&tree, block,
        \\BlockStatement
        \\  body:
        \\    ExportNamedDeclaration
        \\      declaration: FunctionDeclaration
        \\        id: Identifier f
        \\        body: BlockStatement
        \\    ExportNamedDeclaration
        \\      specifiers:
        \\        ExportSpecifier
        \\          local: Identifier a
        \\          exported: Literal "b"
        \\      source: Literal "./m.js"
        \\      attributes:
        \\        ImportAttribute
        \\          key: Identifier type
        \\          value: Literal "json"
        \\    ExportDefaultDeclaration
        \\      declaration: Literal 1
        \\    ExportAllDeclaration
        \\      exported: Identifier ns
        \\      source: Literal "./n.js"
        \\    ExportAllDeclaration
        \\      source: Literal "./o.js"
        \\      attributes:
        \\        ImportAttribute
        \\          key: Identifier a
        \\          value: Literal "b"
        \\
    );
}

//
// Checks print_node prints a node at the depth it is given, as print_module prints each item two
// levels deep.
//
test "print_node indents the node by its depth" {
    const gpa = std.testing.allocator;
    var tree = new_tree();
    defer syntax_tree.deinit_tree(gpa, &tree);

    const statement = try add(&tree, .{
        .expression_statement = try identifier(&tree, "a"),
    });
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();

    var tasks: std.ArrayList(PrintTask) = .empty;
    defer tasks.deinit(gpa);

    try printer.print_node(gpa, &output.writer, &tree, &tasks, statement, 2);
    try expectEqualStrings(
        "    ExpressionStatement\n      expression: Identifier a\n",
        output.written(),
    );
}

//
// Checks print_node prints a tree far deeper than the native stack could recurse through, such as
// a long chain of `+`, using a stack of tasks that grows with the depth only. The output of such a
// tree grows with the square of its depth, from the indentation, so the test counts its bytes
// with a writer that keeps none.
//
test "print_node prints a very deep tree" {
    const gpa = std.testing.allocator;
    var tree = new_tree();
    defer syntax_tree.deinit_tree(gpa, &tree);

    const depth = 100_000;
    var left = try identifier(&tree, "a");
    var level: u32 = 0;
    while (level < depth) : (level += 1) {
        left = try add(&tree, .{
            .binary_expression = .{
                .operator = .@"+",
                .left = left,
                .right = try identifier(&tree, "b"),
            },
        });
    }
    var buffer: [256]u8 = undefined;
    var discarding: std.Io.Writer.Discarding = .init(&buffer);
    var tasks: std.ArrayList(PrintTask) = .empty;
    defer tasks.deinit(gpa);

    try printer.print_node(gpa, &discarding.writer, &tree, &tasks, left, 0);

    //
    // Each BinaryExpression's line, `left: ` before each but the outermost, each `right:` line one
    // level deeper than its BinaryExpression, and the innermost `left: Identifier a`.
    //
    const head_size = "BinaryExpression operator=+\n".len;
    var expected: u64 = head_size;
    var binary_depth: u64 = 0;
    while (binary_depth < depth) : (binary_depth += 1) {
        if (binary_depth > 0) {
            expected += 2 * binary_depth + "left: ".len + head_size;
        }
        expected += 2 * (binary_depth + 1) + "right: Identifier b\n".len;
    }
    expected += 2 * depth + "left: Identifier a\n".len;
    try expectEqual(expected, discarding.fullCount());
    try std.testing.expect(tasks.capacity <= depth * 4 + 16);
}

//
// Checks print_node returns error.WriteFailed when the writer fails and leaves the stack of tasks
// empty for the next call.
//
test "print_node returns the writer's failure with an empty stack" {
    const gpa = std.testing.allocator;
    var tree = new_tree();
    defer syntax_tree.deinit_tree(gpa, &tree);

    const statement = try add(&tree, .{
        .expression_statement = try add(&tree, .{
            .array_expression = try list(&tree, &.{
                try identifier(&tree, "a"),
                try identifier(&tree, "b"),
            }),
        }),
    });
    var tasks: std.ArrayList(PrintTask) = .empty;
    defer tasks.deinit(gpa);

    var buffer: [40]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try expectError(
        error.WriteFailed,
        printer.print_node(gpa, &writer, &tree, &tasks, statement, 0),
    );
    try expectEqual(0, tasks.items.len);
}

//
// Prints a small tree with the allocator checkAllAllocationFailures gives.
//
fn print_node_example(gpa: Allocator, tree: *const Tree, index: NodeIndex) !void {
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var tasks: std.ArrayList(PrintTask) = .empty;
    defer tasks.deinit(gpa);

    try printer.print_node(gpa, &writer, tree, &tasks, index, 0);
}

//
// Checks print_node frees everything it allocated, whichever allocation fails.
//
test "print_node frees its memory when an allocation fails" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const statement = try add(&tree, .{
        .expression_statement = try add(&tree, .{
            .class_expression = .{
                .id = try identifier(&tree, "A"),
                .super_class = null,
                .body = try list(&tree, &.{try add(&tree, .{
                    .static_block = syntax_tree.empty_node_list,
                })}),
                .body_location = .{
                    .line = 1,
                    .column = 9,
                },
            },
        }),
    });
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        print_node_example,
        .{ &tree, statement },
    );
}

//
// Checks __print_node_line prints the indentation, the field name when there is one, and the
// node's head on one line.
//
test "__print_node_line prints one line" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    const name = try identifier(&tree, "a");
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try printer.__print_node_line(&writer, &tree, .{
        .index = name,
        .field = "left",
        .depth = 2,
    });
    try printer.__print_node_line(&writer, &tree, .{
        .index = name,
        .field = null,
        .depth = 1,
    });
    try expectEqualStrings("    left: Identifier a\n  Identifier a\n", writer.buffered());
}

//
// Checks __print_node_push_children pushes one task for each child that prints, the last child
// first, and none for an empty field or list.
//
test "__print_node_push_children pushes the children in reverse order" {
    const gpa = std.testing.allocator;
    var tree = new_tree();
    defer syntax_tree.deinit_tree(gpa, &tree);

    const statement = try add(&tree, .{
        .for_statement = .{
            .init = null,
            .test_expression = try identifier(&tree, "t"),
            .update = null,
            .body = try add(&tree, .empty_statement),
        },
    });
    var tasks: std.ArrayList(PrintTask) = .empty;
    defer tasks.deinit(gpa);

    try printer.__print_node_push_children(gpa, &tree, &tasks, .{
        .index = statement,
        .field = null,
        .depth = 3,
    });
    try expectEqual(2, tasks.items.len);
    try expectEqualStrings("body", tasks.items[0].node.field.?);
    try expectEqualStrings("test", tasks.items[1].node.field.?);
    try expectEqual(4, tasks.items[1].node.depth);

    tasks.clearRetainingCapacity();
    const empty_class = try add(&tree, .{
        .class_expression = .{
            .id = null,
            .super_class = null,
            .body = syntax_tree.empty_node_list,
            .body_location = .{
                .line = 1,
                .column = 7,
            },
        },
    });
    try printer.__print_node_push_children(gpa, &tree, &tasks, .{
        .index = empty_class,
        .field = null,
        .depth = 0,
    });
    try expectEqual(1, tasks.items.len);
    try expectEqual(1, tasks.items[0].class_body.depth);

    tasks.clearRetainingCapacity();
    const call = try add(&tree, .{
        .call_expression = .{
            .callee = try identifier(&tree, "f"),
            .arguments = try list(&tree, &.{try identifier(&tree, "x")}),
            .is_optional = false,
        },
    });
    try printer.__print_node_push_children(gpa, &tree, &tasks, .{
        .index = call,
        .field = null,
        .depth = 0,
    });
    try expectEqual(2, tasks.items.len);
    try expectEqualStrings("arguments", tasks.items[0].list.field);
    try expectEqualStrings("callee", tasks.items[1].node.field.?);
}

//
// Checks print_indentation prints two spaces for each level, and nothing at depth 0.
//
test "print_indentation prints two spaces a level" {
    var buffer: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try printer.print_indentation(&writer, 0);
    try expectEqualStrings("", writer.buffered());
    try printer.print_indentation(&writer, 3);
    try expectEqualStrings("      ", writer.buffered());
}

//
// Checks print_flag prints the flag's name after a space when it is set, and nothing when not.
//
test "print_flag prints only a set flag" {
    var buffer: [16]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try printer.print_flag(&writer, "async", false);
    try expectEqualStrings("", writer.buffered());
    try printer.print_flag(&writer, "async", true);
    try expectEqualStrings(" async", writer.buffered());
}

//
// Checks node_children gives the children in acorn's order, with null and empty fields kept so
// the caller decides what prints.
//
test "node_children gives the children in acorn's order" {
    var tree = new_tree();
    defer syntax_tree.deinit_tree(std.testing.allocator, &tree);

    var buffer: [printer.children_max]Child = undefined;
    const leaf = syntax_tree.node_at(&tree, try identifier(&tree, "a"));
    try expectEqual(0, printer.node_children(leaf, &buffer).len);

    const export_named = syntax_tree.node_at(&tree, try add(&tree, .{
        .export_named_declaration = .{
            .declaration = null,
            .specifiers = syntax_tree.empty_node_list,
            .source = null,
            .attributes = syntax_tree.empty_node_list,
        },
    }));
    const children = printer.node_children(export_named, &buffer);
    try expectEqual(4, children.len);
    try expectEqualStrings("declaration", children[0].node.field);
    try expectEqual(null, children[0].node.index);
    try expectEqualStrings("specifiers", children[1].list.field);
    try expectEqualStrings("source", children[2].node.field);
    try expectEqualStrings("attributes", children[3].list.field);

    const template = syntax_tree.node_at(&tree, try add(&tree, .{
        .template_literal = .{
            .quasis = syntax_tree.empty_node_list,
            .expressions = syntax_tree.empty_node_list,
        },
    }));
    const template_children = printer.node_children(template, &buffer);
    try expectEqualStrings("expressions", template_children[0].list.field);
    try expectEqualStrings("quasis", template_children[1].list.field);
}

//
// Checks __node_children_nodes fills one node child per field, in order.
//
test "__node_children_nodes fills node children" {
    var buffer: [printer.children_max]Child = undefined;
    const count = printer.__node_children_nodes(&buffer, .{ "left", "right" }, .{ 3, 5 });
    try expectEqual(2, count);
    try expectEqualStrings("left", buffer[0].node.field);
    try expectEqual(3, buffer[0].node.index.?);
    try expectEqualStrings("right", buffer[1].node.field);
    try expectEqual(5, buffer[1].node.index.?);
}

//
// Checks __node_children_lists fills one list child per field, in order.
//
test "__node_children_lists fills list children" {
    var buffer: [printer.children_max]Child = undefined;
    const first: NodeList = .{
        .start = 2,
        .count = 1,
    };
    const count = printer.__node_children_lists(&buffer, .{ "expressions", "quasis" }, .{
        first,
        syntax_tree.empty_node_list,
    });
    try expectEqual(2, count);
    try expectEqualStrings("expressions", buffer[0].list.field);
    try expectEqual(1, buffer[0].list.list.count);
    try expectEqualStrings("quasis", buffer[1].list.field);
    try expectEqual(0, buffer[1].list.list.count);
}

//
// Checks __node_child and __node_child_list build the child of a field.
//
test "__node_child and __node_child_list build children" {
    const node_child = printer.__node_child("id", null);
    try expectEqualStrings("id", node_child.node.field);
    try expectEqual(null, node_child.node.index);
    const list_child = printer.__node_child_list("params", syntax_tree.empty_node_list);
    try expectEqualStrings("params", list_child.list.field);
    try expectEqual(0, list_child.list.list.count);
}

//
// Checks print_json_string writes JSON.stringify's escapes: the two-letter ones, `\u00xx` in
// lowercase for the other control characters, `\"` and `\\`, and DEL and every other character
// as it is.
//
test "print_json_string escapes as JSON.stringify does" {
    try expect_json("", "\"\"");
    try expect_json("plain text", "\"plain text\"");
    try expect_json("\"\\", "\"\\\"\\\\\"");
    try expect_json("\x08\t\n\x0c\r", "\"\\b\\t\\n\\f\\r\"");
    try expect_json("\x00\x01\x0b\x1b\x1f", "\"\\u0000\\u0001\\u000b\\u001b\\u001f\"");
    try expect_json("\x7f / ' <", "\"\x7f / ' <\"");
}

//
// Checks print_json_string prints every character outside ASCII as it is, U+2028 and U+2029
// included, and each half of a surrogate pair alone as a lowercase `\udxxx` escape.
//
test "print_json_string prints characters and escapes lone surrogates" {
    try expect_json("é€😀", "\"é€😀\"");
    try expect_json("\u{2028}\u{2029}", "\"\u{2028}\u{2029}\"");
    try expect_json("\xed\xa0\x80", "\"\\ud800\"");
    try expect_json("a\xed\xbf\xbfb", "\"a\\udfffb\"");
    try expect_json("\xed\xb0\x80\xed\xa0\x80", "\"\\udc00\\ud800\"");
}

//
// Checks print_json_string prints U+FFFD for each longest start of a valid sequence in bytes that
// are not WTF-8, as Node does when it reads such a file.
//
test "print_json_string replaces invalid bytes" {
    try expect_json("\x80", "\"\u{FFFD}\"");
    try expect_json("a\xffb", "\"a\u{FFFD}b\"");
    try expect_json("\xf0\x9f\x98", "\"\u{FFFD}\"");
    try expect_json("\xf0\x9f\x98a", "\"\u{FFFD}a\"");
    try expect_json("\xe0\x80\x80", "\"\u{FFFD}\u{FFFD}\u{FFFD}\"");
    try expect_json("\xc0\xaf", "\"\u{FFFD}\u{FFFD}\"");
}

//
// Checks print_json_string returns error.WriteFailed when the writer fails.
//
test "print_json_string returns the writer's failure" {
    var writer: std.Io.Writer = .failing;
    try expectError(error.WriteFailed, printer.print_json_string(&writer, "a"));
}

//
// Checks __print_json_string_is_plain_byte takes printable ASCII other than `"` and `\`.
//
test "__print_json_string_is_plain_byte takes printable ASCII" {
    try std.testing.expect(printer.__print_json_string_is_plain_byte(' '));
    try std.testing.expect(printer.__print_json_string_is_plain_byte('a'));
    try std.testing.expect(printer.__print_json_string_is_plain_byte(0x7F));
    try std.testing.expect(!printer.__print_json_string_is_plain_byte(0x1F));
    try std.testing.expect(!printer.__print_json_string_is_plain_byte('"'));
    try std.testing.expect(!printer.__print_json_string_is_plain_byte('\\'));
    try std.testing.expect(!printer.__print_json_string_is_plain_byte(0x80));
}

//
// Checks __print_json_string_escape writes the escape of each kind of ASCII byte that needs one.
//
test "__print_json_string_escape writes each escape" {
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    for ([_]u8{ '"', '\\', 0x08, 0x09, 0x0A, 0x0C, 0x0D, 0x00, 0x1F }) |byte| {
        try printer.__print_json_string_escape(&writer, byte);
    }
    try expectEqualStrings("\\\"\\\\\\b\\t\\n\\f\\r\\u0000\\u001f", writer.buffered());
}

//
// Checks utf8_sequence_at reads characters of every length, surrogates and each way a sequence
// can be invalid: a byte that cannot start one, a second byte out of its lead's range and a
// sequence cut short.
//
test "utf8_sequence_at reads each kind of sequence" {
    const character = printer.Utf8Sequence.Kind.character;
    const surrogate = printer.Utf8Sequence.Kind.surrogate;
    const invalid = printer.Utf8Sequence.Kind.invalid;
    const cases = [_]struct { []const u8, u32, printer.Utf8Sequence.Kind }{
        .{ "\xc3\xa9", 2, character },
        .{ "\xe0\xa0\x80", 3, character },
        .{ "\xe2\x82\xac", 3, character },
        .{ "\xed\x9f\xbf", 3, character },
        .{ "\xed\xa0\x80", 3, surrogate },
        .{ "\xf0\x9f\x98\x80", 4, character },
        .{ "\xf1\x80\x80\x80", 4, character },
        .{ "\xf4\x8f\xbf\xbf", 4, character },
        .{ "\x80", 1, invalid },
        .{ "\xc1\xbf", 1, invalid },
        .{ "\xf5\x80", 1, invalid },
        .{ "\xe0\x9f\x80", 1, invalid },
        .{ "\xf0\x8f\x80\x80", 1, invalid },
        .{ "\xf4\x90\x80\x80", 1, invalid },
        .{ "\xe2\x82", 2, invalid },
        .{ "\xe2\x82a", 2, invalid },
        .{ "\xf0\x9f\x98", 3, invalid },
    };
    for (cases) |case| {
        const sequence = printer.utf8_sequence_at(case[0]);
        try expectEqual(case[1], sequence.length);
        try expectEqual(case[2], sequence.kind);
    }
}
