//
// Tests ts-parse-operators.zig. Each function is called on a parser reading a short source, with
// the current token where the function expects it, and the tree it builds is compared, in the text
// form of `jsn --parse`, with the tree acorn builds for the same source. Each error case checks the
// line, column and message of the diagnostic. Every case also runs under
// checkAllAllocationFailures.
//
// The helpers here, TestParser, Setup and the expect functions, also serve the tests of
// ts-parse-member-call.zig, ts-parse-primary.zig and ts-parse-patterns.zig.
//

const std = @import("std");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("ts-parser.zig");
const parse_member_call = @import("ts-parse-member-call.zig");
const parse_operators = @import("ts-parse-operators.zig");
const parse_scopes = @import("ts-parse-scopes.zig");
const syntax_tree = @import("syntax-tree.zig");
const syntax_tree_printer = @import("syntax-tree-printer.zig");
const tokenizer_module = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Allocator = std.mem.Allocator;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const Context = parser_module.Context;
const Diagnostic = diagnostic_module.Diagnostic;
const NodeIndex = syntax_tree.NodeIndex;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const ScopeKind = parse_scopes.ScopeKind;
const SourceLocation = diagnostic_module.SourceLocation;
const Token = tokenizer_module.Token;
const Tokenizer = tokenizer_module.Tokenizer;
const Tree = syntax_tree.Tree;

//
// A parser reading a source in memory three bytes at a time, with the stream, tokenizer, tree and
// diagnostic it uses. It must not move once set up.
//
pub const TestParser = struct {
    //
    // The buffer the tokenizer reads the source through.
    //
    buffer: [8]u8,

    //
    // The stream that hands out the source.
    //
    chunked_reader: ChunkedReader,

    //
    // The tokenizer reading the stream.
    //
    tokenizer: Tokenizer,

    //
    // The tree the parser builds.
    //
    tree: Tree,

    //
    // Where the parser notes a syntax error.
    //
    diagnostic: Diagnostic,

    //
    // The parser under test.
    //
    parser: Parser,
};

//
// Where a test runs a function: the context of the code around it, and the scope, if any, that
// is entered inside the module scope before the call, as a function body or block would.
//
pub const Setup = struct {
    //
    // The context the parser starts with.
    //
    context: Context,

    //
    // The scope entered before the call, or null to stay in the module scope.
    //
    scope: ?ScopeKind,
};

//
// A function under test, or a wrapper that calls it with its other arguments, run on a test
// parser at its first token. It returns the node to compare.
//
pub const ParseFunction = *const fn (gpa: Allocator, parser: *Parser) ParseError!NodeIndex;

//
// The top level of a module.
//
pub const setup_module: Setup = .{
    .context = parser_module.module_context,
    .scope = null,
};

//
// The body of a function that is neither async nor a generator.
//
pub const setup_function: Setup = .{
    .context = with_context_fields(.{
        .in_function = true,
        .is_async = false,
        .allow_new_target = true,
    }),
    .scope = .function,
};

//
// The body of a generator function.
//
pub const setup_generator: Setup = .{
    .context = with_context_fields(.{
        .in_function = true,
        .is_async = false,
        .is_generator = true,
        .allow_new_target = true,
    }),
    .scope = .function,
};

//
// The body of an async function.
//
pub const setup_async_function: Setup = .{
    .context = with_context_fields(.{
        .in_function = true,
        .is_async = true,
        .allow_new_target = true,
    }),
    .scope = .function,
};

//
// The parameters of an async function.
//
pub const setup_async_parameters: Setup = .{
    .context = with_context_fields(.{
        .in_function = true,
        .is_async = true,
        .in_parameters = true,
        .allow_new_target = true,
    }),
    .scope = .function,
};

//
// The parameters of a generator function.
//
pub const setup_generator_parameters: Setup = .{
    .context = with_context_fields(.{
        .in_function = true,
        .is_async = false,
        .is_generator = true,
        .in_parameters = true,
        .allow_new_target = true,
    }),
    .scope = .function,
};

//
// The body of a method of an object literal, where `super.x` can stand.
//
pub const setup_method: Setup = .{
    .context = with_context_fields(.{
        .in_function = true,
        .is_async = false,
        .allow_super_property = true,
        .allow_new_target = true,
    }),
    .scope = .function,
};

//
// The body of the constructor of a derived class, where `super()` can stand.
//
pub const setup_constructor: Setup = .{
    .context = with_context_fields(.{
        .in_function = true,
        .is_async = false,
        .allow_super_property = true,
        .allow_super_call = true,
        .allow_new_target = true,
    }),
    .scope = .function,
};

//
// The initializer of a class field, where `arguments` cannot stand.
//
pub const setup_field: Setup = .{
    .context = with_context_fields(.{
        .in_function = true,
        .is_async = false,
        .allow_super_property = true,
        .allow_new_target = true,
        .forbids_arguments = true,
    }),
    .scope = .function,
};

//
// Fields of Context that differ from the module context, for with_context_fields.
//
pub const ContextFields = struct {
    //
    // As Context.in_function.
    //
    in_function: bool = false,

    //
    // As Context.is_async.
    //
    is_async: bool = true,

    //
    // As Context.is_generator.
    //
    is_generator: bool = false,

    //
    // As Context.in_parameters.
    //
    in_parameters: bool = false,

    //
    // As Context.allow_super_property.
    //
    allow_super_property: bool = false,

    //
    // As Context.allow_super_call.
    //
    allow_super_call: bool = false,

    //
    // As Context.allow_new_target.
    //
    allow_new_target: bool = false,

    //
    // As Context.forbids_arguments.
    //
    forbids_arguments: bool = false,
};

//
// Returns the module context with the fields of `fields` in place of its own.
//
pub fn with_context_fields(fields: ContextFields) Context {
    var context = parser_module.module_context;
    context.in_function = fields.in_function;
    context.is_async = fields.is_async;
    context.is_generator = fields.is_generator;
    context.in_parameters = fields.in_parameters;
    context.allow_super_property = fields.allow_super_property;
    context.allow_super_call = fields.allow_super_call;
    context.allow_new_target = fields.allow_new_target;
    context.forbids_arguments = fields.forbids_arguments;
    return context;
}

//
// Takes no note of a module request, as the parser's listener in these tests.
//
pub fn ignore_module_request(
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
// Sets up `test_parser` to read `source` in the place `setup` describes, at its first token. The
// caller frees it with deinit_test_parser, also after an error.
//
pub fn init_test_parser(
    gpa: Allocator,
    test_parser: *TestParser,
    source: []const u8,
    setup: Setup,
) ParseError!void {
    chunked_reader_module.init_chunked_reader(
        &test_parser.chunked_reader,
        source,
        &test_parser.buffer,
        .{
            .chunk_size = 3,
        },
    );
    tokenizer_module.init_tokenizer(&test_parser.tokenizer, &test_parser.chunked_reader.interface);
    syntax_tree.init_tree(&test_parser.tree);
    test_parser.diagnostic = .{
        .location = .{
            .line = 1,
            .column = 1,
        },
        .message = "",
    };
    parse_scopes.init_scope_state(&test_parser.parser.scope_state);
    test_parser.parser.scratch = .empty;
    test_parser.parser.labels = .empty;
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
    test_parser.parser.context = setup.context;
    if (setup.scope) |kind| {
        try parse_scopes.enter_scope(gpa, &test_parser.parser, kind);
    }
}

//
// Frees what init_test_parser set up.
//
pub fn deinit_test_parser(gpa: Allocator, test_parser: *TestParser) void {
    parser_module.deinit_parser(gpa, &test_parser.parser);
    syntax_tree.deinit_tree(gpa, &test_parser.tree);
    tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);
}

//
// Writes the tree at `node` in the text form of `jsn --parse` to `output`, without the newline
// after the last line.
//
pub fn print_tree(
    gpa: Allocator,
    test_parser: *const TestParser,
    node: NodeIndex,
    output: *std.Io.Writer.Allocating,
) (Allocator.Error || std.Io.Writer.Error)!void {
    var tasks: std.ArrayList(syntax_tree_printer.PrintTask) = .empty;
    defer tasks.deinit(gpa);
    try syntax_tree_printer.print_node(
        gpa,
        &output.writer,
        &test_parser.tree,
        &tasks,
        node,
        0,
    );
    if (output.written().len > 0) {
        output.shrinkRetainingCapacity(output.written().len - 1);
    }
}

//
// Runs `parse_function` on `source` in the place `setup` describes and checks that it reads the
// whole source and builds the tree `expected`, in the text form of `jsn --parse`.
//
pub fn check_parse(
    gpa: Allocator,
    source: []const u8,
    setup: Setup,
    parse_function: ParseFunction,
    expected: []const u8,
) !void {
    var test_parser: TestParser = undefined;
    defer deinit_test_parser(gpa, &test_parser);
    try init_test_parser(gpa, &test_parser, source, setup);
    const node = parse_function(gpa, &test_parser.parser) catch |err| {
        if (err == error.InvalidSyntax) {
            std.debug.print("{d}:{d}: {s}\n", .{
                test_parser.diagnostic.location.line,
                test_parser.diagnostic.location.column,
                test_parser.diagnostic.message,
            });
        }
        return err;
    };
    try expectEqual(Token.Kind.end_of_file, test_parser.parser.current.kind);
    //
    // The printing allocates from the testing allocator, which never fails, so only the parsing
    // sees the failures checkAllAllocationFailures injects.
    //
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try print_tree(std.testing.allocator, &test_parser, node, &output);
    try expectEqualStrings(expected, output.written());
}

//
// Runs `parse_function` on `source` in the place `setup` describes and checks that it fails with
// a syntax error at `line` and `column` with `message`.
//
pub fn check_parse_error(
    gpa: Allocator,
    source: []const u8,
    setup: Setup,
    parse_function: ParseFunction,
    line: u32,
    column: u32,
    message: []const u8,
) !void {
    var test_parser: TestParser = undefined;
    defer deinit_test_parser(gpa, &test_parser);
    try init_test_parser(gpa, &test_parser, source, setup);
    if (parse_function(gpa, &test_parser.parser)) |_| {
        return error.TestExpectedError;
    } else |err| {
        if (err != error.InvalidSyntax) {
            return err;
        }
    }
    try expectEqualStrings(message, test_parser.diagnostic.message);
    try expectEqual(line, test_parser.diagnostic.location.line);
    try expectEqual(column, test_parser.diagnostic.location.column);
}

//
// Runs check_parse, then runs it again with each allocation failing in turn.
//
pub fn expect_parse(
    source: []const u8,
    setup: Setup,
    parse_function: ParseFunction,
    expected: []const u8,
) !void {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        check_parse,
        .{ source, setup, parse_function, expected },
    );
}

//
// Runs check_parse_error, then runs it again with each allocation failing in turn.
//
pub fn expect_parse_error(
    source: []const u8,
    setup: Setup,
    parse_function: ParseFunction,
    line: u32,
    column: u32,
    message: []const u8,
) !void {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        check_parse_error,
        .{ source, setup, parse_function, line, column, message },
    );
}

//
// Calls parse_operators.parse_expression with `in` allowed.
//
pub fn parse_expression_with_in(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_operators.parse_expression(gpa, parser, true);
}

//
// Calls parse_operators.parse_expression with `in` not allowed.
//
pub fn parse_expression_without_in(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_operators.parse_expression(gpa, parser, false);
}

//
// Calls parse_operators.parse_expression_cover with `in` allowed.
//
pub fn parse_expression_cover_with_in(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_operators.parse_expression_cover(gpa, parser, true);
}

//
// Calls parse_operators.parse_assignment_expression with `in` allowed.
//
pub fn parse_assignment_expression_with_in(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_operators.parse_assignment_expression(gpa, parser, true);
}

//
// Calls parse_operators.parse_assignment_expression_cover with `in` allowed.
//
pub fn parse_assignment_expression_cover_with_in(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_operators.parse_assignment_expression_cover(gpa, parser, true);
}

//
// Parses an assignment expression in its cover form, then calls
// parse_operators.check_cover_initializer.
//
pub fn check_cover_initializer_after_cover(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const node = try parse_operators.parse_assignment_expression_cover(gpa, parser, true);
    try parse_operators.check_cover_initializer(parser);
    return node;
}

//
// Calls parse_operators.parse_yield_expression with `in` allowed.
//
pub fn parse_yield_expression_with_in(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_operators.parse_yield_expression(gpa, parser, true);
}

//
// Calls parse_operators.parse_yield_expression with `in` not allowed.
//
pub fn parse_yield_expression_without_in(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_operators.parse_yield_expression(gpa, parser, false);
}

//
// Calls parse_operators.parse_conditional_expression with `in` allowed where an arrow function
// can start.
//
pub fn parse_conditional_expression_with_in(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_operators.parse_conditional_expression(gpa, parser, .{
        .allow_in = true,
        .can_be_arrow = true,
    });
}

//
// Calls parse_operators.parse_conditional_expression with `in` not allowed where an arrow function
// cannot start.
//
pub fn parse_conditional_expression_without_in(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_operators.parse_conditional_expression(gpa, parser, .{
        .allow_in = false,
        .can_be_arrow = false,
    });
}

//
// Calls parse_operators.parse_binary_expression with `in` allowed, taking every operator.
//
pub fn parse_binary_expression_with_in(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_operators.parse_binary_expression(gpa, parser, 0, .{
        .allow_in = true,
        .can_be_arrow = false,
    });
}

//
// Calls parse_operators.parse_binary_expression with `in` allowed, taking only operators that
// bind tighter than `&&`.
//
pub fn parse_binary_expression_above_and(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_operators.parse_binary_expression(gpa, parser, 3, .{
        .allow_in = true,
        .can_be_arrow = false,
    });
}

//
// Parses a unary expression, then calls parse_operators.parse_binary_operators on it with `in`
// not allowed.
//
pub fn parse_binary_operators_without_in(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.current.location;
    const left = try parse_operators.parse_unary_expression(gpa, parser, .{
        .allow_in = false,
        .can_be_arrow = false,
        .saw_unary = false,
        .is_update_operand = false,
    });
    return parse_operators.parse_binary_operators(gpa, parser, left, location, 0, false);
}

//
// Calls parse_operators.parse_unary_expression with `in` allowed where an arrow function can
// start.
//
pub fn parse_unary_expression_with_in(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_operators.parse_unary_expression(gpa, parser, .{
        .allow_in = true,
        .can_be_arrow = true,
        .saw_unary = false,
        .is_update_operand = false,
    });
}

//
// Calls parse_operators.parse_unary_expression with `in` not allowed where an arrow function can
// start.
//
pub fn parse_unary_expression_without_in(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_operators.parse_unary_expression(gpa, parser, .{
        .allow_in = false,
        .can_be_arrow = true,
        .saw_unary = false,
        .is_update_operand = false,
    });
}

//
// Calls parse_operators.parse_await_expression with operands that allow `in`.
//
pub fn parse_await_expression_with_in(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    return parse_operators.parse_await_expression(gpa, parser, .{
        .allow_in = true,
        .can_be_arrow = false,
        .saw_unary = true,
        .is_update_operand = false,
    });
}

//
// Calls parse_operators.parse_private_name_before_in with `in` allowed.
//
pub fn parse_private_name_before_in_with_in(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_operators.parse_private_name_before_in(gpa, parser, true);
}

//
// Calls parse_operators.parse_private_name_before_in with `in` not allowed.
//
pub fn parse_private_name_before_in_without_in(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    return parse_operators.parse_private_name_before_in(gpa, parser, false);
}

//
// Parses a binary expression that stops before `??`, `||` and `&&`, then the logical operator
// after it and its right operand, and calls parse_operators.__parse_binary_operators_check_mixing
// on the logical expression they make. The operators after it are parsed with
// parse_operators.parse_binary_operators, so the whole source is read.
//
pub fn check_mixing_after_logical(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const left = try parse_operators.parse_binary_expression(gpa, parser, 2, .{
        .allow_in = true,
        .can_be_arrow = false,
    });
    const operation = parse_operators.binary_operation_of(parser, true).?;
    try parser_module.advance(gpa, parser);
    const right = try parse_operators.parse_binary_expression(gpa, parser, 2, .{
        .allow_in = true,
        .can_be_arrow = false,
    });
    const logical = try parser_module.add_node(gpa, parser, location, .{
        .logical_expression = .{
            .operator = operation.logical,
            .left = left,
            .right = right,
        },
    });
    try parse_operators.__parse_binary_operators_check_mixing(parser, operation.logical, true);
    return parse_operators.parse_binary_operators(gpa, parser, logical, location, 0, true);
}

//
// Parses an assignment expression with `in` allowed and calls
// parse_operators.check_arrow_body_without_in on it, as the head of a `for` statement would.
//
pub fn check_arrow_body_without_in_after_assignment(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const node = try parse_operators.parse_assignment_expression(gpa, parser, true);
    try parse_operators.check_arrow_body_without_in(parser, node);
    return node;
}

//
// Parses a left-hand-side expression and calls parse_operators.__parse_unary_expression_postfix
// after it.
//
pub fn parse_postfix_after_left_hand_side(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const argument = try parse_member_call.parse_left_hand_side_expression(gpa, parser);
    return parse_operators.__parse_unary_expression_postfix(gpa, parser, argument, location);
}

//
// Parses a unary expression as the operand of `delete` and calls
// parse_operators.check_delete_operand on it.
//
pub fn check_delete_operand_after_unary(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const location = parser.current.location;
    const argument = try parse_operators.parse_unary_expression(gpa, parser, .{
        .allow_in = true,
        .can_be_arrow = false,
        .saw_unary = true,
        .is_update_operand = false,
    });
    try parse_operators.check_delete_operand(parser, argument, location);
    return argument;
}

//
// Parses an assignment expression from `source` at the top of a module and returns whether
// parse_operators.is_bare_arrow says it is an arrow function outside parentheses.
//
pub fn is_bare_arrow_of(gpa: Allocator, source: []const u8) !bool {
    var test_parser: TestParser = undefined;
    defer deinit_test_parser(gpa, &test_parser);
    try init_test_parser(gpa, &test_parser, source, setup_module);
    const node = try parse_operators.parse_assignment_expression(gpa, &test_parser.parser, true);
    return parse_operators.is_bare_arrow(&test_parser.parser, node);
}

//
// Returns what parse_operators.binary_operation_of says the first token of `source` is, with `in`
// allowed or not as `allow_in` says.
//
pub fn binary_operation_of_source(
    gpa: Allocator,
    source: []const u8,
    allow_in: bool,
) !?parse_operators.BinaryOperation {
    var test_parser: TestParser = undefined;
    defer deinit_test_parser(gpa, &test_parser);
    try init_test_parser(gpa, &test_parser, source, setup_module);
    return parse_operators.binary_operation_of(&test_parser.parser, allow_in);
}

//
// Returns what parse_operators.unary_operator_of says the first token of `source` is.
//
pub fn unary_operator_of_source(
    gpa: Allocator,
    source: []const u8,
) !?syntax_tree.UnaryOperator {
    var test_parser: TestParser = undefined;
    defer deinit_test_parser(gpa, &test_parser);
    try init_test_parser(gpa, &test_parser, source, setup_module);
    return parse_operators.unary_operator_of(&test_parser.parser);
}

test "is_bare_arrow" {
    const gpa = std.testing.allocator;
    try expect(try is_bare_arrow_of(gpa, "a => b"));
    try expect(try is_bare_arrow_of(gpa, "async (a) => b"));
    try expect(!try is_bare_arrow_of(gpa, "(a => b)"));
    try expect(!try is_bare_arrow_of(gpa, "a"));
    try expect(!try is_bare_arrow_of(gpa, "a = b => c"));
}

test "binary_operation_of" {
    const gpa = std.testing.allocator;
    const plus = (try binary_operation_of_source(gpa, "+", true)).?;
    try expectEqual(syntax_tree.BinaryOperator.@"+", plus.binary);
    const coalesce = (try binary_operation_of_source(gpa, "??", true)).?;
    try expectEqual(syntax_tree.LogicalOperator.@"??", coalesce.logical);
    const in_operator = (try binary_operation_of_source(gpa, "in", true)).?;
    try expectEqual(syntax_tree.BinaryOperator.in, in_operator.binary);
    const instanceof = (try binary_operation_of_source(gpa, "instanceof", false)).?;
    try expectEqual(syntax_tree.BinaryOperator.instanceof, instanceof.binary);
    try expectEqual(null, try binary_operation_of_source(gpa, "in", false));
    try expectEqual(null, try binary_operation_of_source(gpa, "\\u0069n", true));
    try expectEqual(null, try binary_operation_of_source(gpa, "a", true));
    try expectEqual(null, try binary_operation_of_source(gpa, "**", true));
    try expectEqual(null, try binary_operation_of_source(gpa, ")", true));
}

test "unary_operator_of" {
    const gpa = std.testing.allocator;
    try expectEqual(syntax_tree.UnaryOperator.@"-", (try unary_operator_of_source(gpa, "-")).?);
    try expectEqual(syntax_tree.UnaryOperator.@"~", (try unary_operator_of_source(gpa, "~")).?);
    try expectEqual(
        syntax_tree.UnaryOperator.typeof,
        (try unary_operator_of_source(gpa, "typeof")).?,
    );
    try expectEqual(syntax_tree.UnaryOperator.void, (try unary_operator_of_source(gpa, "void")).?);
    try expectEqual(
        syntax_tree.UnaryOperator.delete,
        (try unary_operator_of_source(gpa, "delete")).?,
    );
    try expectEqual(null, try unary_operator_of_source(gpa, "t\\u0079peof"));
    try expectEqual(null, try unary_operator_of_source(gpa, "a"));
    try expectEqual(null, try unary_operator_of_source(gpa, "++"));
}

test "__parse_unary_expression_postfix leaves a `++` on the next line" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    defer deinit_test_parser(gpa, &test_parser);
    try init_test_parser(gpa, &test_parser, "a\n++", setup_module);
    const node = try parse_postfix_after_left_hand_side(gpa, &test_parser.parser);
    try expect(syntax_tree.node_at(&test_parser.tree, node).data == .identifier);
    try expectEqual(Token.Kind.plus_plus, test_parser.parser.current.kind);
}

test "assignment_operator_of" {
    try expectEqual(
        syntax_tree.AssignmentOperator.@"=",
        parse_operators.assignment_operator_of(.equal),
    );
    try expectEqual(
        syntax_tree.AssignmentOperator.@"??=",
        parse_operators.assignment_operator_of(.question_question_equal),
    );
    try expectEqual(null, parse_operators.assignment_operator_of(.equal_equal));
}

test "is_expression_start" {
    try expect(parse_operators.is_expression_start(.identifier));
    try expect(parse_operators.is_expression_start(.slash_equal));
    try expect(parse_operators.is_expression_start(.template_head));
    try expect(!parse_operators.is_expression_start(.right_parenthesis));
    try expect(!parse_operators.is_expression_start(.semicolon));
}

test "binary_precedence" {
    try expectEqual(1, parse_operators.binary_precedence(.{ .logical = .@"??" }));
    try expectEqual(1, parse_operators.binary_precedence(.{ .logical = .@"||" }));
    try expectEqual(2, parse_operators.binary_precedence(.{ .logical = .@"&&" }));
    try expectEqual(7, parse_operators.binary_precedence(.{ .binary = .in }));
    try expectEqual(10, parse_operators.binary_precedence(.{ .binary = .@"%" }));
    try expectEqual(11, parse_operators.binary_precedence(.{ .binary = .@"**" }));
}

test "update_operator_of" {
    try expectEqual(
        syntax_tree.UpdateOperator.@"++",
        parse_operators.update_operator_of(.plus_plus),
    );
    try expectEqual(
        syntax_tree.UpdateOperator.@"--",
        parse_operators.update_operator_of(.minus_minus),
    );
    try expectEqual(null, parse_operators.update_operator_of(.plus));
}

//
// The cases below run the functions under test on short sources.
//

test "parse_expression" {
    try expect_parse(
        "a, b, c",
        setup_module,
        parse_expression_with_in,
        \\SequenceExpression
        \\  expressions:
        \\    Identifier a
        \\    Identifier b
        \\    Identifier c
    );
    try expect_parse(
        "a",
        setup_module,
        parse_expression_with_in,
        \\Identifier a
    );
    try expect_parse(
        "a, b = c",
        setup_module,
        parse_expression_without_in,
        \\SequenceExpression
        \\  expressions:
        \\    Identifier a
        \\    AssignmentExpression operator==
        \\      left: Identifier b
        \\      right: Identifier c
    );
    try expect_parse_error(
        "{a = 1}, b",
        setup_module,
        parse_expression_with_in,
        1,
        4,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "a, {b = 1}",
        setup_module,
        parse_expression_with_in,
        1,
        7,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "({a = 1})",
        setup_module,
        parse_expression_with_in,
        1,
        5,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "parse_expression_cover" {
    try expect_parse(
        "{a = 1}, b",
        setup_module,
        parse_expression_cover_with_in,
        \\SequenceExpression
        \\  expressions:
        \\    ObjectExpression
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
        \\    Identifier b
    );
    try expect_parse(
        "a, b",
        setup_module,
        parse_expression_cover_with_in,
        \\SequenceExpression
        \\  expressions:
        \\    Identifier a
        \\    Identifier b
    );
}

test "parse_assignment_expression" {
    try expect_parse(
        "a = b = c",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator==
        \\  left: Identifier a
        \\  right: AssignmentExpression operator==
        \\    left: Identifier b
        \\    right: Identifier c
    );
    try expect_parse(
        "[a, {b}] = c",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator==
        \\  left: ArrayPattern
        \\    elements:
        \\      Identifier a
        \\      ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier b
        \\            value: Identifier b
        \\  right: Identifier c
    );
    try expect_parse(
        "({a = 1} = b)",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator==
        \\  left: ObjectPattern
        \\    properties:
        \\      Property shorthand kind=init
        \\        key: Identifier a
        \\        value: AssignmentPattern
        \\          left: Identifier a
        \\          right: Literal 1
        \\  right: Identifier b
    );
    try expect_parse(
        "[{a = 1}] = b",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator==
        \\  left: ArrayPattern
        \\    elements:
        \\      ObjectPattern
        \\        properties:
        \\          Property shorthand kind=init
        \\            key: Identifier a
        \\            value: AssignmentPattern
        \\              left: Identifier a
        \\              right: Literal 1
        \\  right: Identifier b
    );
    try expect_parse(
        "{a: {b = 1} = c} = d",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator==
        \\  left: ObjectPattern
        \\    properties:
        \\      Property kind=init
        \\        key: Identifier a
        \\        value: AssignmentPattern
        \\          left: ObjectPattern
        \\            properties:
        \\              Property shorthand kind=init
        \\                key: Identifier b
        \\                value: AssignmentPattern
        \\                  left: Identifier b
        \\                  right: Literal 1
        \\          right: Identifier c
        \\  right: Identifier d
    );
    try expect_parse(
        "a += 1",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator=+=
        \\  left: Identifier a
        \\  right: Literal 1
    );
    try expect_parse(
        "a.b -= 1",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator=-=
        \\  left: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
        \\  right: Literal 1
    );
    try expect_parse(
        "a *= b /= c %= d **= e",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator=*=
        \\  left: Identifier a
        \\  right: AssignmentExpression operator=/=
        \\    left: Identifier b
        \\    right: AssignmentExpression operator=%=
        \\      left: Identifier c
        \\      right: AssignmentExpression operator=**=
        \\        left: Identifier d
        \\        right: Identifier e
    );
    try expect_parse(
        "a <<= b >>= c >>>= d",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator=<<=
        \\  left: Identifier a
        \\  right: AssignmentExpression operator=>>=
        \\    left: Identifier b
        \\    right: AssignmentExpression operator=>>>=
        \\      left: Identifier c
        \\      right: Identifier d
    );
    try expect_parse(
        "a |= b ^= c &= d",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator=|=
        \\  left: Identifier a
        \\  right: AssignmentExpression operator=^=
        \\    left: Identifier b
        \\    right: AssignmentExpression operator=&=
        \\      left: Identifier c
        \\      right: Identifier d
    );
    try expect_parse(
        "a ||= b &&= c ??= d",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator=||=
        \\  left: Identifier a
        \\  right: AssignmentExpression operator=&&=
        \\    left: Identifier b
        \\    right: AssignmentExpression operator=??=
        \\      left: Identifier c
        \\      right: Identifier d
    );
    try expect_parse_error(
        "[a] += 1",
        setup_module,
        parse_assignment_expression_with_in,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "a + 1 = 2",
        setup_module,
        parse_assignment_expression_with_in,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "{a = 1}",
        setup_module,
        parse_assignment_expression_with_in,
        1,
        4,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "a = {b = 1}",
        setup_module,
        parse_assignment_expression_with_in,
        1,
        8,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse_error(
        "x = {__proto__: 1, __proto__: 2}",
        setup_module,
        parse_assignment_expression_with_in,
        1,
        20,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse(
        "{__proto__: a, __proto__: b} = c",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator==
        \\  left: ObjectPattern
        \\    properties:
        \\      Property kind=init
        \\        key: Identifier __proto__
        \\        value: Identifier a
        \\      Property kind=init
        \\        key: Identifier __proto__
        \\        value: Identifier b
        \\  right: Identifier c
    );
    try expect_parse(
        "yield",
        setup_generator,
        parse_assignment_expression_with_in,
        \\YieldExpression
    );
    try expect_parse_error(
        "yield",
        setup_function,
        parse_assignment_expression_with_in,
        1,
        1,
        "This reserved word cannot be a name.",
    );
    try expect_parse(
        "a => b",
        setup_module,
        parse_assignment_expression_with_in,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier b
    );
    try expect_parse(
        "a ? b : c",
        setup_module,
        parse_assignment_expression_with_in,
        \\ConditionalExpression
        \\  test: Identifier a
        \\  consequent: Identifier b
        \\  alternate: Identifier c
    );
}

test "parse_assignment_expression reads a call as the target of `=` and `+=`, not of `&&=`" {
    try expect_parse(
        "(f()) = b",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator==
        \\  left: CallExpression
        \\    callee: Identifier f
        \\  right: Identifier b
    );
    try expect_parse(
        "f(a) += b",
        setup_module,
        parse_assignment_expression_with_in,
        \\AssignmentExpression operator=+=
        \\  left: CallExpression
        \\    callee: Identifier f
        \\    arguments:
        \\      Identifier a
        \\  right: Identifier b
    );
    try expect_parse_error(
        "f() &&= b",
        setup_module,
        parse_assignment_expression_with_in,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "[f()] = b",
        setup_module,
        parse_assignment_expression_with_in,
        1,
        2,
        "This expression cannot be assigned to.",
    );
}

test "parse_assignment_expression_cover" {
    try expect_parse(
        "{a = 1}",
        setup_module,
        parse_assignment_expression_cover_with_in,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: AssignmentPattern
        \\        left: Identifier a
        \\        right: Literal 1
    );
    try expect_parse(
        "[{a = 1}]",
        setup_module,
        parse_assignment_expression_cover_with_in,
        \\ArrayExpression
        \\  elements:
        \\    ObjectExpression
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
    );
    try expect_parse(
        "[{a = 1}, {b = 2}]",
        setup_module,
        parse_assignment_expression_cover_with_in,
        \\ArrayExpression
        \\  elements:
        \\    ObjectExpression
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier a
        \\          value: AssignmentPattern
        \\            left: Identifier a
        \\            right: Literal 1
        \\    ObjectExpression
        \\      properties:
        \\        Property shorthand kind=init
        \\          key: Identifier b
        \\          value: AssignmentPattern
        \\            left: Identifier b
        \\            right: Literal 2
    );
}

test "check_cover_initializer" {
    try expect_parse_error(
        "{a, b = 1}",
        setup_module,
        check_cover_initializer_after_cover,
        1,
        7,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
    try expect_parse(
        "{a, b: 1}",
        setup_module,
        check_cover_initializer_after_cover,
        \\ObjectExpression
        \\  properties:
        \\    Property shorthand kind=init
        \\      key: Identifier a
        \\      value: Identifier a
        \\    Property kind=init
        \\      key: Identifier b
        \\      value: Literal 1
    );
}

test "parse_yield_expression" {
    try expect_parse(
        "yield",
        setup_generator,
        parse_yield_expression_with_in,
        \\YieldExpression
    );
    try expect_parse(
        "yield a in b",
        setup_generator,
        parse_yield_expression_with_in,
        \\YieldExpression
        \\  argument: BinaryExpression operator=in
        \\    left: Identifier a
        \\    right: Identifier b
    );
    try expect_parse(
        "yield* a",
        setup_generator,
        parse_yield_expression_with_in,
        \\YieldExpression delegate
        \\  argument: Identifier a
    );
    try expect_parse(
        "yield\n",
        setup_generator,
        parse_yield_expression_with_in,
        \\YieldExpression
    );
    try expect_parse(
        "yield /a/g",
        setup_generator,
        parse_yield_expression_with_in,
        \\YieldExpression
        \\  argument: Literal /a/g
    );
    try expect_parse(
        "yield /=a/g",
        setup_generator,
        parse_yield_expression_with_in,
        \\YieldExpression
        \\  argument: Literal /=a/g
    );
    try expect_parse(
        "yield a",
        setup_generator,
        parse_yield_expression_without_in,
        \\YieldExpression
        \\  argument: Identifier a
    );
    try expect_parse(
        "yield #x in a",
        setup_generator,
        parse_yield_expression_with_in,
        \\YieldExpression
        \\  argument: BinaryExpression operator=in
        \\    left: PrivateIdentifier x
        \\    right: Identifier a
    );
    try expect_parse_error(
        "yield",
        setup_generator_parameters,
        parse_yield_expression_with_in,
        1,
        1,
        "A generator's parameters cannot hold a `yield` expression.",
    );
    try expect_parse_error(
        "yield {a = 1}",
        setup_generator,
        parse_yield_expression_with_in,
        1,
        10,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "parse_conditional_expression" {
    try expect_parse(
        "a ? b : c ? d : e",
        setup_module,
        parse_conditional_expression_with_in,
        \\ConditionalExpression
        \\  test: Identifier a
        \\  consequent: Identifier b
        \\  alternate: ConditionalExpression
        \\    test: Identifier c
        \\    consequent: Identifier d
        \\    alternate: Identifier e
    );
    try expect_parse(
        "a ? b in c : d",
        setup_module,
        parse_conditional_expression_with_in,
        \\ConditionalExpression
        \\  test: Identifier a
        \\  consequent: BinaryExpression operator=in
        \\    left: Identifier b
        \\    right: Identifier c
        \\  alternate: Identifier d
    );
    try expect_parse(
        "a ? b in c : d",
        setup_module,
        parse_conditional_expression_without_in,
        \\ConditionalExpression
        \\  test: Identifier a
        \\  consequent: BinaryExpression operator=in
        \\    left: Identifier b
        \\    right: Identifier c
        \\  alternate: Identifier d
    );
    try expect_parse(
        "a => b",
        setup_module,
        parse_conditional_expression_with_in,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier b
    );
    try expect_parse(
        "(a => b) ? c : d",
        setup_module,
        parse_conditional_expression_with_in,
        \\ConditionalExpression
        \\  test: ArrowFunctionExpression expression
        \\    params:
        \\      Identifier a
        \\    body: Identifier b
        \\  consequent: Identifier c
        \\  alternate: Identifier d
    );
    try expect_parse_error(
        "a ? b",
        setup_module,
        parse_conditional_expression_with_in,
        1,
        6,
        "Expected `:` here.",
    );
    try expect_parse_error(
        "a ? b : {c = 1}",
        setup_module,
        parse_conditional_expression_with_in,
        1,
        12,
        "This `=` or second `__proto__` is only valid in a pattern, before `=` or `=>`.",
    );
}

test "parse_binary_expression" {
    try expect_parse(
        "a || b && c | d ^ e & f == g < h << i + j * k",
        setup_module,
        parse_binary_expression_with_in,
        \\LogicalExpression operator=||
        \\  left: Identifier a
        \\  right: LogicalExpression operator=&&
        \\    left: Identifier b
        \\    right: BinaryExpression operator=|
        \\      left: Identifier c
        \\      right: BinaryExpression operator=^
        \\        left: Identifier d
        \\        right: BinaryExpression operator=&
        \\          left: Identifier e
        \\          right: BinaryExpression operator===
        \\            left: Identifier f
        \\            right: BinaryExpression operator=<
        \\              left: Identifier g
        \\              right: BinaryExpression operator=<<
        \\                left: Identifier h
        \\                right: BinaryExpression operator=+
        \\                  left: Identifier i
        \\                  right: BinaryExpression operator=*
        \\                    left: Identifier j
        \\                    right: Identifier k
    );
    try expect_parse(
        "a * b + c << d > e != f & g ^ h | i && j || k",
        setup_module,
        parse_binary_expression_with_in,
        \\LogicalExpression operator=||
        \\  left: LogicalExpression operator=&&
        \\    left: BinaryExpression operator=|
        \\      left: BinaryExpression operator=^
        \\        left: BinaryExpression operator=&
        \\          left: BinaryExpression operator=!=
        \\            left: BinaryExpression operator=>
        \\              left: BinaryExpression operator=<<
        \\                left: BinaryExpression operator=+
        \\                  left: BinaryExpression operator=*
        \\                    left: Identifier a
        \\                    right: Identifier b
        \\                  right: Identifier c
        \\                right: Identifier d
        \\              right: Identifier e
        \\            right: Identifier f
        \\          right: Identifier g
        \\        right: Identifier h
        \\      right: Identifier i
        \\    right: Identifier j
        \\  right: Identifier k
    );
    try expect_parse(
        "a != b === c !== d",
        setup_module,
        parse_binary_expression_with_in,
        \\BinaryExpression operator=!==
        \\  left: BinaryExpression operator====
        \\    left: BinaryExpression operator=!=
        \\      left: Identifier a
        \\      right: Identifier b
        \\    right: Identifier c
        \\  right: Identifier d
    );
    try expect_parse(
        "a <= b >= c instanceof d in e",
        setup_module,
        parse_binary_expression_with_in,
        \\BinaryExpression operator=in
        \\  left: BinaryExpression operator=instanceof
        \\    left: BinaryExpression operator=>=
        \\      left: BinaryExpression operator=<=
        \\        left: Identifier a
        \\        right: Identifier b
        \\      right: Identifier c
        \\    right: Identifier d
        \\  right: Identifier e
    );
    try expect_parse(
        "a >> b >>> c - d / e % f",
        setup_module,
        parse_binary_expression_with_in,
        \\BinaryExpression operator=>>>
        \\  left: BinaryExpression operator=>>
        \\    left: Identifier a
        \\    right: Identifier b
        \\  right: BinaryExpression operator=-
        \\    left: Identifier c
        \\    right: BinaryExpression operator=%
        \\      left: BinaryExpression operator=/
        \\        left: Identifier d
        \\        right: Identifier e
        \\      right: Identifier f
    );
    try expect_parse(
        "a ?? b ?? c",
        setup_module,
        parse_binary_expression_with_in,
        \\LogicalExpression operator=??
        \\  left: LogicalExpression operator=??
        \\    left: Identifier a
        \\    right: Identifier b
        \\  right: Identifier c
    );
    try expect_parse(
        "(a ?? b) || c",
        setup_module,
        parse_binary_expression_with_in,
        \\LogicalExpression operator=||
        \\  left: LogicalExpression operator=??
        \\    left: Identifier a
        \\    right: Identifier b
        \\  right: Identifier c
    );
    try expect_parse(
        "a ?? (b && c)",
        setup_module,
        parse_binary_expression_with_in,
        \\LogicalExpression operator=??
        \\  left: Identifier a
        \\  right: LogicalExpression operator=&&
        \\    left: Identifier b
        \\    right: Identifier c
    );
    try expect_parse(
        "a ?? b | c",
        setup_module,
        parse_binary_expression_with_in,
        \\LogicalExpression operator=??
        \\  left: Identifier a
        \\  right: BinaryExpression operator=|
        \\    left: Identifier b
        \\    right: Identifier c
    );
    try expect_parse(
        "#x in a",
        setup_module,
        parse_binary_expression_with_in,
        \\BinaryExpression operator=in
        \\  left: PrivateIdentifier x
        \\  right: Identifier a
    );
    try expect_parse(
        "a && #x in b",
        setup_module,
        parse_binary_expression_with_in,
        \\LogicalExpression operator=&&
        \\  left: Identifier a
        \\  right: BinaryExpression operator=in
        \\    left: PrivateIdentifier x
        \\    right: Identifier b
    );
    try expect_parse(
        "#x in a in b",
        setup_module,
        parse_binary_expression_with_in,
        \\BinaryExpression operator=in
        \\  left: BinaryExpression operator=in
        \\    left: PrivateIdentifier x
        \\    right: Identifier a
        \\  right: Identifier b
    );
    try expect_parse_error(
        "a ?? b || c",
        setup_module,
        parse_binary_expression_with_in,
        1,
        8,
        "`??` cannot mix with `||` or `&&` without parentheses.",
    );
    try expect_parse_error(
        "a || b ?? c",
        setup_module,
        parse_binary_expression_with_in,
        1,
        8,
        "`??` cannot mix with `||` or `&&` without parentheses.",
    );
    try expect_parse_error(
        "a && b ?? c",
        setup_module,
        parse_binary_expression_with_in,
        1,
        8,
        "`??` cannot mix with `||` or `&&` without parentheses.",
    );
    try expect_parse_error(
        "a ?? b && c",
        setup_module,
        parse_binary_expression_with_in,
        1,
        8,
        "`??` cannot mix with `||` or `&&` without parentheses.",
    );
    try expect_parse_error(
        "a in #x",
        setup_module,
        parse_binary_expression_with_in,
        1,
        6,
        "A private name can only stand before `in`.",
    );
    try expect_parse_error(
        "1 + #x in a",
        setup_module,
        parse_binary_expression_with_in,
        1,
        5,
        "A private name can only stand before `in`.",
    );
    try expect_parse_error(
        "#x",
        setup_module,
        parse_binary_expression_with_in,
        1,
        1,
        "A private name can only stand before `in`.",
    );
    try expect_parse_error(
        "#x + a",
        setup_module,
        parse_binary_expression_with_in,
        1,
        1,
        "A private name can only stand before `in`.",
    );
    try expect_parse(
        "a & b",
        setup_module,
        parse_binary_expression_above_and,
        \\BinaryExpression operator=&
        \\  left: Identifier a
        \\  right: Identifier b
    );
    try expect_parse(
        "{a = 1} + b",
        setup_module,
        parse_binary_expression_with_in,
        \\BinaryExpression operator=+
        \\  left: ObjectExpression
        \\    properties:
        \\      Property shorthand kind=init
        \\        key: Identifier a
        \\        value: AssignmentPattern
        \\          left: Identifier a
        \\          right: Literal 1
        \\  right: Identifier b
    );
}

test "parse_binary_operators" {
    try expect_parse(
        "a + b * c",
        setup_module,
        parse_binary_operators_without_in,
        \\BinaryExpression operator=+
        \\  left: Identifier a
        \\  right: BinaryExpression operator=*
        \\    left: Identifier b
        \\    right: Identifier c
    );
    try expect_parse(
        "a ?? b",
        setup_module,
        parse_binary_operators_without_in,
        \\LogicalExpression operator=??
        \\  left: Identifier a
        \\  right: Identifier b
    );
    try expect_parse_error(
        "a ?? b || c",
        setup_module,
        parse_binary_operators_without_in,
        1,
        8,
        "`??` cannot mix with `||` or `&&` without parentheses.",
    );
}

test "parse_unary_expression" {
    try expect_parse(
        "-+!~a",
        setup_module,
        parse_unary_expression_with_in,
        \\UnaryExpression operator=- prefix
        \\  argument: UnaryExpression operator=+ prefix
        \\    argument: UnaryExpression operator=! prefix
        \\      argument: UnaryExpression operator=~ prefix
        \\        argument: Identifier a
    );
    try expect_parse(
        "typeof void a",
        setup_module,
        parse_unary_expression_with_in,
        \\UnaryExpression operator=typeof prefix
        \\  argument: UnaryExpression operator=void prefix
        \\    argument: Identifier a
    );
    try expect_parse(
        "delete a.b",
        setup_module,
        parse_unary_expression_with_in,
        \\UnaryExpression operator=delete prefix
        \\  argument: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "delete a[b]",
        setup_module,
        parse_unary_expression_with_in,
        \\UnaryExpression operator=delete prefix
        \\  argument: MemberExpression computed
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "delete a()",
        setup_module,
        parse_unary_expression_with_in,
        \\UnaryExpression operator=delete prefix
        \\  argument: CallExpression
        \\    callee: Identifier a
    );
    try expect_parse(
        "delete a?.b",
        setup_module,
        parse_unary_expression_with_in,
        \\UnaryExpression operator=delete prefix
        \\  argument: ChainExpression
        \\    expression: MemberExpression optional
        \\      object: Identifier a
        \\      property: Identifier b
    );
    try expect_parse(
        "delete (a.b)",
        setup_module,
        parse_unary_expression_with_in,
        \\UnaryExpression operator=delete prefix
        \\  argument: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse_error(
        "delete a",
        setup_module,
        parse_unary_expression_with_in,
        1,
        1,
        "A module cannot delete a name.",
    );
    try expect_parse_error(
        "delete (a)",
        setup_module,
        parse_unary_expression_with_in,
        1,
        1,
        "A module cannot delete a name.",
    );
    try expect_parse_error(
        "delete this.#x",
        setup_module,
        parse_unary_expression_with_in,
        1,
        1,
        "A private member cannot be deleted.",
    );
    try expect_parse_error(
        "delete this?.#x",
        setup_module,
        parse_unary_expression_with_in,
        1,
        1,
        "A private member cannot be deleted.",
    );
    try expect_parse_error(
        "delete this?.a.#x",
        setup_module,
        parse_unary_expression_with_in,
        1,
        1,
        "A private member cannot be deleted.",
    );
    try expect_parse(
        "delete this.#x.y",
        setup_module,
        parse_unary_expression_with_in,
        \\UnaryExpression operator=delete prefix
        \\  argument: MemberExpression
        \\    object: MemberExpression
        \\      object: ThisExpression
        \\      property: PrivateIdentifier x
        \\    property: Identifier y
    );
    try expect_parse(
        "++a",
        setup_module,
        parse_unary_expression_with_in,
        \\UpdateExpression operator=++ prefix
        \\  argument: Identifier a
    );
    try expect_parse(
        "--a.b",
        setup_module,
        parse_unary_expression_with_in,
        \\UpdateExpression operator=-- prefix
        \\  argument: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "a++",
        setup_module,
        parse_unary_expression_with_in,
        \\UpdateExpression operator=++
        \\  argument: Identifier a
    );
    try expect_parse(
        "a.b--",
        setup_module,
        parse_unary_expression_with_in,
        \\UpdateExpression operator=--
        \\  argument: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "++a ** 2",
        setup_module,
        parse_unary_expression_with_in,
        \\BinaryExpression operator=**
        \\  left: UpdateExpression operator=++ prefix
        \\    argument: Identifier a
        \\  right: Literal 2
    );
    try expect_parse(
        "a++ ** 2",
        setup_module,
        parse_unary_expression_with_in,
        \\BinaryExpression operator=**
        \\  left: UpdateExpression operator=++
        \\    argument: Identifier a
        \\  right: Literal 2
    );
    try expect_parse(
        "a ** b ** c",
        setup_module,
        parse_unary_expression_with_in,
        \\BinaryExpression operator=**
        \\  left: Identifier a
        \\  right: BinaryExpression operator=**
        \\    left: Identifier b
        \\    right: Identifier c
    );
    try expect_parse(
        "(-a) ** b",
        setup_module,
        parse_unary_expression_with_in,
        \\BinaryExpression operator=**
        \\  left: UnaryExpression operator=- prefix
        \\    argument: Identifier a
        \\  right: Identifier b
    );
    try expect_parse(
        "a ** -b",
        setup_module,
        parse_unary_expression_with_in,
        \\BinaryExpression operator=**
        \\  left: Identifier a
        \\  right: UnaryExpression operator=- prefix
        \\    argument: Identifier b
    );
    try expect_parse_error(
        "-a ** b",
        setup_module,
        parse_unary_expression_with_in,
        1,
        4,
        "A unary expression before `**` needs parentheses.",
    );
    try expect_parse_error(
        "typeof a ** b",
        setup_module,
        parse_unary_expression_with_in,
        1,
        10,
        "A unary expression before `**` needs parentheses.",
    );
    try expect_parse_error(
        "++a++",
        setup_module,
        parse_unary_expression_with_in,
        1,
        3,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "++(a + b)",
        setup_module,
        parse_unary_expression_with_in,
        1,
        4,
        "This expression cannot be assigned to.",
    );
    try expect_parse(
        "a()++",
        setup_module,
        parse_unary_expression_with_in,
        \\UpdateExpression operator=++
        \\  argument: CallExpression
        \\    callee: Identifier a
    );
    try expect_parse_error(
        "a?.b()++",
        setup_module,
        parse_unary_expression_with_in,
        1,
        1,
        "This expression cannot be assigned to.",
    );
    try expect_parse_error(
        "++eval",
        setup_module,
        parse_unary_expression_with_in,
        1,
        3,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "arguments--",
        setup_module,
        parse_unary_expression_with_in,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "++[a]",
        setup_module,
        parse_unary_expression_with_in,
        1,
        3,
        "This expression cannot be assigned to.",
    );
    try expect_parse(
        "await a",
        setup_async_function,
        parse_unary_expression_with_in,
        \\AwaitExpression
        \\  argument: Identifier a
    );
    try expect_parse_error(
        "await a ** 2",
        setup_async_function,
        parse_unary_expression_with_in,
        1,
        9,
        "A unary expression before `**` needs parentheses.",
    );
    try expect_parse_error(
        "await a",
        setup_function,
        parse_unary_expression_with_in,
        1,
        1,
        "`await` is a reserved word in a module.",
    );
    try expect_parse(
        "a => b",
        setup_module,
        parse_unary_expression_with_in,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier b
    );
    try expect_parse_error(
        "-#x in a",
        setup_module,
        parse_unary_expression_with_in,
        1,
        2,
        "Expected an expression here.",
    );
    try expect_parse(
        "a => (b in c)",
        setup_module,
        parse_unary_expression_without_in,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: BinaryExpression operator=in
        \\    left: Identifier b
        \\    right: Identifier c
    );
    try expect_parse(
        "a => b ? c in d : e",
        setup_module,
        parse_unary_expression_without_in,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: ConditionalExpression
        \\    test: Identifier b
        \\    consequent: BinaryExpression operator=in
        \\      left: Identifier c
        \\      right: Identifier d
        \\    alternate: Identifier e
    );
    try expect_parse(
        "a => {b in c}",
        setup_module,
        parse_unary_expression_without_in,
        \\ArrowFunctionExpression
        \\  params:
        \\    Identifier a
        \\  body: BlockStatement
        \\    body:
        \\      ExpressionStatement
        \\        expression: BinaryExpression operator=in
        \\          left: Identifier b
        \\          right: Identifier c
    );
    try expect_parse(
        "a => b => c",
        setup_module,
        parse_unary_expression_without_in,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: ArrowFunctionExpression expression
        \\    params:
        \\      Identifier b
        \\    body: Identifier c
    );
    try expect_parse(
        "a => b = c",
        setup_module,
        parse_unary_expression_without_in,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: AssignmentExpression operator==
        \\    left: Identifier b
        \\    right: Identifier c
    );
    try expect_parse_error(
        "a => b in c",
        setup_module,
        parse_unary_expression_without_in,
        1,
        6,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b in c == d",
        setup_module,
        parse_unary_expression_without_in,
        1,
        6,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => d == b in c",
        setup_module,
        parse_unary_expression_without_in,
        1,
        11,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b || c in d",
        setup_module,
        parse_unary_expression_without_in,
        1,
        11,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b in c ? d : e",
        setup_module,
        parse_unary_expression_without_in,
        1,
        6,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b ? c : d in e",
        setup_module,
        parse_unary_expression_without_in,
        1,
        14,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b => c in d",
        setup_module,
        parse_unary_expression_without_in,
        1,
        11,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b = c in d",
        setup_module,
        parse_unary_expression_without_in,
        1,
        10,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => yield b in c",
        setup_generator,
        parse_unary_expression_without_in,
        1,
        6,
        "This reserved word cannot be a name.",
    );
    try expect_parse_error(
        "a => yield",
        setup_generator,
        parse_unary_expression_without_in,
        1,
        6,
        "This reserved word cannot be a name.",
    );
    try expect_parse(
        "async a => b",
        setup_module,
        parse_unary_expression_without_in,
        \\ArrowFunctionExpression expression async
        \\  params:
        \\    Identifier a
        \\  body: Identifier b
    );
}

test "parse_await_expression" {
    try expect_parse(
        "await a",
        setup_async_function,
        parse_await_expression_with_in,
        \\AwaitExpression
        \\  argument: Identifier a
    );
    try expect_parse(
        "await await a",
        setup_async_function,
        parse_await_expression_with_in,
        \\AwaitExpression
        \\  argument: AwaitExpression
        \\    argument: Identifier a
    );
    try expect_parse_error(
        "await a",
        setup_async_parameters,
        parse_await_expression_with_in,
        1,
        1,
        "An async function's parameters cannot hold an `await` expression.",
    );
    try expect_parse(
        "await a",
        setup_module,
        parse_await_expression_with_in,
        \\AwaitExpression
        \\  argument: Identifier a
    );
}

test "parse_private_name_before_in" {
    try expect_parse_error(
        "#x",
        setup_module,
        parse_private_name_before_in_with_in,
        1,
        1,
        "A private name can only stand before `in`.",
    );
    try expect_parse_error(
        "#x \\u0069n a",
        setup_module,
        parse_private_name_before_in_with_in,
        1,
        1,
        "A private name can only stand before `in`.",
    );
    try expect_parse_error(
        "#x in a",
        setup_module,
        parse_private_name_before_in_without_in,
        1,
        1,
        "A private name can only stand before `in`.",
    );
}

test "__parse_binary_operators_check_mixing" {
    try expect_parse(
        "a ?? b",
        setup_module,
        check_mixing_after_logical,
        \\LogicalExpression operator=??
        \\  left: Identifier a
        \\  right: Identifier b
    );
    try expect_parse(
        "a ?? b ?? c",
        setup_module,
        check_mixing_after_logical,
        \\LogicalExpression operator=??
        \\  left: LogicalExpression operator=??
        \\    left: Identifier a
        \\    right: Identifier b
        \\  right: Identifier c
    );
    try expect_parse(
        "a || b || c",
        setup_module,
        check_mixing_after_logical,
        \\LogicalExpression operator=||
        \\  left: LogicalExpression operator=||
        \\    left: Identifier a
        \\    right: Identifier b
        \\  right: Identifier c
    );
    try expect_parse(
        "a && b || c",
        setup_module,
        check_mixing_after_logical,
        \\LogicalExpression operator=||
        \\  left: LogicalExpression operator=&&
        \\    left: Identifier a
        \\    right: Identifier b
        \\  right: Identifier c
    );
    try expect_parse_error(
        "a ?? b || c",
        setup_module,
        check_mixing_after_logical,
        1,
        8,
        "`??` cannot mix with `||` or `&&` without parentheses.",
    );
    try expect_parse_error(
        "a || b ?? c",
        setup_module,
        check_mixing_after_logical,
        1,
        8,
        "`??` cannot mix with `||` or `&&` without parentheses.",
    );
    try expect_parse_error(
        "a && b ?? c",
        setup_module,
        check_mixing_after_logical,
        1,
        8,
        "`??` cannot mix with `||` or `&&` without parentheses.",
    );
}

test "check_arrow_body_without_in" {
    try expect_parse(
        "a",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        \\Identifier a
    );
    try expect_parse(
        "a => b",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier b
    );
    try expect_parse(
        "a => {b in c}",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        \\ArrowFunctionExpression
        \\  params:
        \\    Identifier a
        \\  body: BlockStatement
        \\    body:
        \\      ExpressionStatement
        \\        expression: BinaryExpression operator=in
        \\          left: Identifier b
        \\          right: Identifier c
    );
    try expect_parse(
        "a => (b in c)",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: BinaryExpression operator=in
        \\    left: Identifier b
        \\    right: Identifier c
    );
    try expect_parse(
        "a => b ? c in d : e",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: ConditionalExpression
        \\    test: Identifier b
        \\    consequent: BinaryExpression operator=in
        \\      left: Identifier c
        \\      right: Identifier d
        \\    alternate: Identifier e
    );
    try expect_parse(
        "a => b + (c in d)",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: BinaryExpression operator=+
        \\    left: Identifier b
        \\    right: BinaryExpression operator=in
        \\      left: Identifier c
        \\      right: Identifier d
    );
    try expect_parse(
        "x = a => b",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        \\AssignmentExpression operator==
        \\  left: Identifier x
        \\  right: ArrowFunctionExpression expression
        \\    params:
        \\      Identifier a
        \\    body: Identifier b
    );
    try expect_parse(
        "(a => b in c)",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: BinaryExpression operator=in
        \\    left: Identifier b
        \\    right: Identifier c
    );
    try expect_parse(
        "a => b = (c in d)",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: AssignmentExpression operator==
        \\    left: Identifier b
        \\    right: BinaryExpression operator=in
        \\      left: Identifier c
        \\      right: Identifier d
    );
    try expect_parse_error(
        "a => b in c",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        6,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b in c in d",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        6,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b + c in d",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        6,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => (b) in c",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        6,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b in c + d",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        6,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b || c in d",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        11,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b in c || d",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        6,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b in c ? d : e",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        6,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b ? c : d in e",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        14,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b = c in d",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        10,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
    try expect_parse_error(
        "a => b => c in d",
        setup_module,
        check_arrow_body_without_in_after_assignment,
        1,
        11,
        "An arrow function here cannot hold `in` outside parentheses.",
    );
}

test "__parse_unary_expression_postfix" {
    try expect_parse(
        "a",
        setup_module,
        parse_postfix_after_left_hand_side,
        \\Identifier a
    );
    try expect_parse(
        "a++",
        setup_module,
        parse_postfix_after_left_hand_side,
        \\UpdateExpression operator=++
        \\  argument: Identifier a
    );
    try expect_parse(
        "a.b--",
        setup_module,
        parse_postfix_after_left_hand_side,
        \\UpdateExpression operator=--
        \\  argument: MemberExpression
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "a[b]++",
        setup_module,
        parse_postfix_after_left_hand_side,
        \\UpdateExpression operator=++
        \\  argument: MemberExpression computed
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "(a)++",
        setup_module,
        parse_postfix_after_left_hand_side,
        \\UpdateExpression operator=++
        \\  argument: Identifier a
    );
    try expect_parse(
        "a()++",
        setup_module,
        parse_postfix_after_left_hand_side,
        \\UpdateExpression operator=++
        \\  argument: CallExpression
        \\    callee: Identifier a
    );
    try expect_parse_error(
        "eval++",
        setup_module,
        parse_postfix_after_left_hand_side,
        1,
        1,
        "A module cannot assign to or declare `eval` or `arguments`.",
    );
    try expect_parse_error(
        "(a, b)--",
        setup_module,
        parse_postfix_after_left_hand_side,
        1,
        2,
        "This expression cannot be assigned to.",
    );
}

test "check_delete_operand" {
    try expect_parse(
        "a.b",
        setup_module,
        check_delete_operand_after_unary,
        \\MemberExpression
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse(
        "a[b]",
        setup_module,
        check_delete_operand_after_unary,
        \\MemberExpression computed
        \\  object: Identifier a
        \\  property: Identifier b
    );
    try expect_parse(
        "a()",
        setup_module,
        check_delete_operand_after_unary,
        \\CallExpression
        \\  callee: Identifier a
    );
    try expect_parse(
        "a?.b",
        setup_module,
        check_delete_operand_after_unary,
        \\ChainExpression
        \\  expression: MemberExpression optional
        \\    object: Identifier a
        \\    property: Identifier b
    );
    try expect_parse(
        "(a, b)",
        setup_module,
        check_delete_operand_after_unary,
        \\SequenceExpression
        \\  expressions:
        \\    Identifier a
        \\    Identifier b
    );
    try expect_parse(
        "1",
        setup_module,
        check_delete_operand_after_unary,
        \\Literal 1
    );
    try expect_parse_error(
        "a",
        setup_module,
        check_delete_operand_after_unary,
        1,
        1,
        "A module cannot delete a name.",
    );
    try expect_parse_error(
        "(a)",
        setup_module,
        check_delete_operand_after_unary,
        1,
        1,
        "A module cannot delete a name.",
    );
    try expect_parse_error(
        "((a))",
        setup_module,
        check_delete_operand_after_unary,
        1,
        1,
        "A module cannot delete a name.",
    );
    try expect_parse_error(
        "this.#x",
        setup_module,
        check_delete_operand_after_unary,
        1,
        1,
        "A private member cannot be deleted.",
    );
    try expect_parse_error(
        "(this.#x)",
        setup_module,
        check_delete_operand_after_unary,
        1,
        1,
        "A private member cannot be deleted.",
    );
    try expect_parse_error(
        "this?.#x",
        setup_module,
        check_delete_operand_after_unary,
        1,
        1,
        "A private member cannot be deleted.",
    );
    try expect_parse_error(
        "this?.a.#x",
        setup_module,
        check_delete_operand_after_unary,
        1,
        1,
        "A private member cannot be deleted.",
    );
    try expect_parse(
        "this.#x.y",
        setup_module,
        check_delete_operand_after_unary,
        \\MemberExpression
        \\  object: MemberExpression
        \\    object: ThisExpression
        \\    property: PrivateIdentifier x
        \\  property: Identifier y
    );
}

//
// Checks that assignment_operator_of maps each of the sixteen assignment tokens to its operator,
// by calling it on every token kind in a table of pairs.
//
test "assignment_operator_of maps every assignment token" {
    const Pair = struct { Token.Kind, syntax_tree.AssignmentOperator };
    const pairs = [_]Pair{
        .{ .equal, .@"=" },
        .{ .plus_equal, .@"+=" },
        .{ .minus_equal, .@"-=" },
        .{ .star_equal, .@"*=" },
        .{ .slash_equal, .@"/=" },
        .{ .percent_equal, .@"%=" },
        .{ .star_star_equal, .@"**=" },
        .{ .less_less_equal, .@"<<=" },
        .{ .greater_greater_equal, .@">>=" },
        .{ .greater_greater_greater_equal, .@">>>=" },
        .{ .pipe_equal, .@"|=" },
        .{ .caret_equal, .@"^=" },
        .{ .ampersand_equal, .@"&=" },
        .{ .pipe_pipe_equal, .@"||=" },
        .{ .ampersand_ampersand_equal, .@"&&=" },
        .{ .question_question_equal, .@"??=" },
    };
    for (pairs) |pair| {
        try expectEqual(pair[1], parse_operators.assignment_operator_of(pair[0]).?);
    }
    try expectEqual(null, parse_operators.assignment_operator_of(.plus));
}

//
// Checks that is_expression_start says yes to every token kind that can start an expression and
// no to tokens that cannot, by calling it on each kind of its list and on a few others.
//
test "is_expression_start says yes to every token that starts an expression" {
    const starts = [_]Token.Kind{
        .identifier,
        .private_name,
        .string_literal,
        .numeric_literal,
        .bigint_literal,
        .regular_expression,
        .template_full,
        .template_head,
        .left_brace,
        .left_parenthesis,
        .left_bracket,
        .plus,
        .minus,
        .bang,
        .tilde,
        .plus_plus,
        .minus_minus,
        .slash,
        .slash_equal,
    };
    for (starts) |kind| {
        try expect(parse_operators.is_expression_start(kind));
    }
    try expect(!parse_operators.is_expression_start(.right_bracket));
    try expect(!parse_operators.is_expression_start(.comma));
    try expect(!parse_operators.is_expression_start(.end_of_file));
}

//
// Checks that binary_operation_of reads every binary and logical operator, by parsing each one
// from source and comparing the operation it returns.
//
test "binary_operation_of reads every binary and logical operator" {
    const gpa = std.testing.allocator;
    const Pair = struct { []const u8, parse_operators.BinaryOperation };
    const pairs = [_]Pair{
        .{ "??", .{ .logical = .@"??" } },
        .{ "||", .{ .logical = .@"||" } },
        .{ "&&", .{ .logical = .@"&&" } },
        .{ "|", .{ .binary = .@"|" } },
        .{ "^", .{ .binary = .@"^" } },
        .{ "&", .{ .binary = .@"&" } },
        .{ "==", .{ .binary = .@"==" } },
        .{ "!=", .{ .binary = .@"!=" } },
        .{ "===", .{ .binary = .@"===" } },
        .{ "!==", .{ .binary = .@"!==" } },
        .{ "<", .{ .binary = .@"<" } },
        .{ ">", .{ .binary = .@">" } },
        .{ "<=", .{ .binary = .@"<=" } },
        .{ ">=", .{ .binary = .@">=" } },
        .{ "<<", .{ .binary = .@"<<" } },
        .{ ">>", .{ .binary = .@">>" } },
        .{ ">>>", .{ .binary = .@">>>" } },
        .{ "+", .{ .binary = .@"+" } },
        .{ "-", .{ .binary = .@"-" } },
        .{ "*", .{ .binary = .@"*" } },
        .{ "/", .{ .binary = .@"/" } },
        .{ "%", .{ .binary = .@"%" } },
        .{ "instanceof", .{ .binary = .instanceof } },
        .{ "in", .{ .binary = .in } },
    };
    for (pairs) |pair| {
        const operation = (try binary_operation_of_source(gpa, pair[0], true)).?;
        try expectEqual(pair[1], operation);
    }
}

//
// Checks binary_precedence for every operator, in the order of the precedence table of
// docs/language.md, so a change to any level fails here.
//
test "binary_precedence ranks every operator" {
    const Pair = struct { parse_operators.BinaryOperation, u8 };
    const pairs = [_]Pair{
        .{ .{ .logical = .@"??" }, 1 },
        .{ .{ .logical = .@"||" }, 1 },
        .{ .{ .logical = .@"&&" }, 2 },
        .{ .{ .binary = .@"|" }, 3 },
        .{ .{ .binary = .@"^" }, 4 },
        .{ .{ .binary = .@"&" }, 5 },
        .{ .{ .binary = .@"==" }, 6 },
        .{ .{ .binary = .@"!=" }, 6 },
        .{ .{ .binary = .@"===" }, 6 },
        .{ .{ .binary = .@"!==" }, 6 },
        .{ .{ .binary = .@"<" }, 7 },
        .{ .{ .binary = .@">" }, 7 },
        .{ .{ .binary = .@"<=" }, 7 },
        .{ .{ .binary = .@">=" }, 7 },
        .{ .{ .binary = .instanceof }, 7 },
        .{ .{ .binary = .in }, 7 },
        .{ .{ .binary = .@"<<" }, 8 },
        .{ .{ .binary = .@">>" }, 8 },
        .{ .{ .binary = .@">>>" }, 8 },
        .{ .{ .binary = .@"+" }, 9 },
        .{ .{ .binary = .@"-" }, 9 },
        .{ .{ .binary = .@"*" }, 10 },
        .{ .{ .binary = .@"/" }, 10 },
        .{ .{ .binary = .@"%" }, 10 },
        .{ .{ .binary = .@"**" }, 11 },
    };
    for (pairs) |pair| {
        try expectEqual(pair[1], parse_operators.binary_precedence(pair[0]));
    }
}

//
// Checks that unary_operator_of reads `+` and `!`, the two operators the test above it does not
// read, and refuses an escaped `void` and `delete`, which are names, not operators.
//
test "unary_operator_of reads `+` and `!` and refuses escaped keywords" {
    const gpa = std.testing.allocator;
    try expectEqual(syntax_tree.UnaryOperator.@"+", (try unary_operator_of_source(gpa, "+")).?);
    try expectEqual(syntax_tree.UnaryOperator.@"!", (try unary_operator_of_source(gpa, "!")).?);
    try expectEqual(null, try unary_operator_of_source(gpa, "v\\u006fid"));
    try expectEqual(null, try unary_operator_of_source(gpa, "d\\u0065lete"));
}

//
// Returns what parse_operators.__parse_binary_operators_is_type_operator says of the token of
// `source` after its first.
//
pub fn is_type_operator_of(gpa: Allocator, source: []const u8) !bool {
    var test_parser: TestParser = undefined;
    defer deinit_test_parser(gpa, &test_parser);
    try init_test_parser(gpa, &test_parser, source, setup_module);
    try parser_module.advance(gpa, &test_parser.parser);
    return parse_operators.__parse_binary_operators_is_type_operator(&test_parser.parser);
}

test "__parse_binary_operators_is_type_operator takes `as` and `satisfies` on the same line" {
    const gpa = std.testing.allocator;
    try expect(try is_type_operator_of(gpa, "a as T"));
    try expect(try is_type_operator_of(gpa, "a satisfies T"));
    try expect(!try is_type_operator_of(gpa, "a\nas T"));
    try expect(!try is_type_operator_of(gpa, "a\\u0061s T"));
    try expect(!try is_type_operator_of(gpa, "a + T"));
    try expect(!try is_type_operator_of(gpa, "a asx"));
}

//
// Calls parse_operators.__parse_binary_operators_type_operator after the first token and returns
// the node of that token, which the operator leaves as it is.
//
pub fn type_operator_after_identifier(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    const node = try parse_operators.parse_unary_expression(gpa, parser, .{
        .allow_in = true,
        .can_be_arrow = false,
        .saw_unary = false,
        .is_update_operand = false,
    });
    try parse_operators.__parse_binary_operators_type_operator(gpa, parser);
    return node;
}

test "__parse_binary_operators_type_operator erases `as T`, `as const` and `satisfies T`" {
    try expect_parse("a as T", setup_module, type_operator_after_identifier, "Identifier a");
    try expect_parse("a as const", setup_module, type_operator_after_identifier, "Identifier a");
    try expect_parse(
        "a satisfies Array<T>",
        setup_module,
        type_operator_after_identifier,
        "Identifier a",
    );
    try expect_parse(
        "a satisfies const",
        setup_module,
        type_operator_after_identifier,
        "Identifier a",
    );
    try expect_parse_error(
        "a as ;",
        setup_module,
        type_operator_after_identifier,
        1,
        6,
        "Expected a type here.",
    );
}

test "parse_binary_expression reads `as` and `satisfies` at the precedence of `<`" {
    try expect_parse(
        "a + b as T",
        setup_module,
        parse_binary_expression_with_in,
        \\BinaryExpression operator=+
        \\  left: Identifier a
        \\  right: Identifier b
    );
    try expect_parse(
        "a < b as T",
        setup_module,
        parse_binary_expression_with_in,
        \\BinaryExpression operator=<
        \\  left: Identifier a
        \\  right: Identifier b
    );
    try expect_parse(
        "a as T === b satisfies U",
        setup_module,
        parse_binary_expression_with_in,
        \\BinaryExpression operator====
        \\  left: Identifier a
        \\  right: Identifier b
    );
    try expect_parse(
        "a as unknown as T",
        setup_module,
        parse_binary_expression_with_in,
        "Identifier a",
    );
    try expect_parse(
        "a ?? b as T",
        setup_module,
        parse_binary_expression_with_in,
        \\LogicalExpression operator=??
        \\  left: Identifier a
        \\  right: Identifier b
    );
}

test "parse_assignment_expression leaves `as` on the next line to the next statement" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    defer deinit_test_parser(gpa, &test_parser);
    try init_test_parser(gpa, &test_parser, "a\nas", setup_module);
    const node = try parse_operators.parse_assignment_expression(gpa, &test_parser.parser, true);
    try expect(syntax_tree.node_at(&test_parser.tree, node).data == .identifier);
    try expectEqual(Token.Kind.identifier, test_parser.parser.current.kind);
    try expectEqual(2, test_parser.parser.current.location.line);
}

test "__parse_unary_expression_type_assertion reads a cast or a generic arrow function" {
    try expect_parse("<T>a", setup_module, parse_unary_expression_with_in, "Identifier a");
    try expect_parse(
        "<T>-a",
        setup_module,
        parse_unary_expression_with_in,
        \\UnaryExpression operator=- prefix
        \\  argument: Identifier a
    );
    try expect_parse(
        "<T>(a) => a",
        setup_module,
        parse_unary_expression_with_in,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier a
    );
    try expect_parse(
        "<T,>(a) => a",
        setup_module,
        parse_unary_expression_with_in,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier a
    );
    try expect_parse(
        "<T extends U>(a: T): T => a",
        setup_module,
        parse_unary_expression_with_in,
        \\ArrowFunctionExpression expression
        \\  params:
        \\    Identifier a
        \\  body: Identifier a
    );
    try expect_parse_error(
        "<T,>(a)",
        setup_module,
        parse_unary_expression_with_in,
        1,
        5,
        "Expected an arrow function after type parameters.",
    );
    try expect_parse_error(
        "<T>a ** 2",
        setup_module,
        parse_binary_expression_with_in,
        1,
        6,
        "A unary expression before `**` needs parentheses.",
    );
}

test "parse_conditional_expression bars a return type on an arrow function in the consequent" {
    try expect_parse(
        "a ? (b) : c",
        setup_module,
        parse_conditional_expression_with_in,
        \\ConditionalExpression
        \\  test: Identifier a
        \\  consequent: Identifier b
        \\  alternate: Identifier c
    );
    try expect_parse(
        "a ? (b: T): T => b : c",
        setup_module,
        parse_conditional_expression_with_in,
        \\ConditionalExpression
        \\  test: Identifier a
        \\  consequent: ArrowFunctionExpression expression
        \\    params:
        \\      Identifier b
        \\    body: Identifier b
        \\  alternate: Identifier c
    );
    try expect_parse(
        "a ? (b) => (c) : d",
        setup_module,
        parse_conditional_expression_with_in,
        \\ConditionalExpression
        \\  test: Identifier a
        \\  consequent: ArrowFunctionExpression expression
        \\    params:
        \\      Identifier b
        \\    body: Identifier c
        \\  alternate: Identifier d
    );
    try expect_parse(
        "a ? b : (c): T => c",
        setup_module,
        parse_conditional_expression_with_in,
        \\ConditionalExpression
        \\  test: Identifier a
        \\  consequent: Identifier b
        \\  alternate: ArrowFunctionExpression expression
        \\    params:
        \\      Identifier c
        \\    body: Identifier c
    );
    try expect_parse(
        "a ? b ? c : (d) : e",
        setup_module,
        parse_conditional_expression_with_in,
        \\ConditionalExpression
        \\  test: Identifier a
        \\  consequent: ConditionalExpression
        \\    test: Identifier b
        \\    consequent: Identifier c
        \\    alternate: Identifier d
        \\  alternate: Identifier e
    );
    try expect_parse_error(
        "a ? (b?) + c : d",
        setup_module,
        parse_conditional_expression_with_in,
        1,
        7,
        "A `?` or type annotation in parentheses needs `=>` after them.",
    );
}

//
// Reads `source` up to its third token and returns what
// parse_operators.__parse_conditional_expression_is_optional_parameter says of an expression that
// starts at the byte offset `start`, with an element that may turn into a parameter starting at
// `parameter_start`.
//
pub fn is_optional_parameter_of(
    gpa: Allocator,
    source: []const u8,
    start: u32,
    parameter_start: ?u32,
) !bool {
    var test_parser: TestParser = undefined;
    defer deinit_test_parser(gpa, &test_parser);
    try init_test_parser(gpa, &test_parser, source, setup_module);
    try parser_module.advance(gpa, &test_parser.parser);
    try parser_module.advance(gpa, &test_parser.parser);
    test_parser.parser.cover_parameter_start = parameter_start;
    return parse_operators.__parse_conditional_expression_is_optional_parameter(
        &test_parser.parser,
        start,
    );
}

test "__parse_conditional_expression_is_optional_parameter needs a parameter and `:`, `,` or `)`" {
    const gpa = std.testing.allocator;
    try expect(try is_optional_parameter_of(gpa, "a ? )", 0, 0));
    try expect(try is_optional_parameter_of(gpa, "a ? ,", 0, 0));
    try expect(try is_optional_parameter_of(gpa, "a ? : T", 0, 0));
    try expect(!try is_optional_parameter_of(gpa, "a ? b : c", 0, 0));
    try expect(!try is_optional_parameter_of(gpa, "a ? )", 0, null));
    try expect(!try is_optional_parameter_of(gpa, "a ? )", 0, 1));
}
