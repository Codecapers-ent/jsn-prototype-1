//
// Helps the lowering tests: parses a module held in memory into one tree, lowers it with
// lower_module, checks every function it made with ir.is_valid_function, and prints IR as text so
// a test can compare it with what it expects or look for the runtime calls it should make.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const ir = @import("ir.zig");
pub const lower_module = @import("lower-module.zig");
const lower_builder = @import("lower-builder.zig");
const lower_context = @import("lower-context.zig");
const lower_statements = @import("lower-statements.zig");
const parser_module = @import("parser.zig");
const scope_analysis = @import("scope-analysis.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const Allocator = std.mem.Allocator;
const SourceLocation = diagnostic_module.SourceLocation;
const NodeIndex = syntax_tree.NodeIndex;
pub const LoweredModule = lower_module.LoweredModule;

//
// A module parsed whole: its tree and top-level items.
//
pub const ParsedModule = struct {
    reader: std.Io.Reader,
    tokenizer: tokenizer_module.Tokenizer,
    tree: syntax_tree.Tree,
    diagnostic: diagnostic_module.Diagnostic,
    items: std.ArrayList(NodeIndex),
    source: []u8,
};

//
// Ignores a module specifier the parser reports.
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
    _ = attributes;
    _ = location;
}

//
// Parses `source` into `parsed`, which the caller frees with deinit_parsed. The source is padded
// with spaces to the 4 bytes the tokenizer needs.
//
pub fn parse_source(gpa: Allocator, source: []const u8, parsed: *ParsedModule) !void {
    return parse_source_with(gpa, source, false, parsed);
}

//
// As parse_source, with the compiler's internal syntax, `import.require(...)`, allowed when
// `allows_internal_syntax`, as in the source the compiler writes around a CommonJS module.
//
pub fn parse_source_with(
    gpa: Allocator,
    source: []const u8,
    allows_internal_syntax: bool,
    parsed: *ParsedModule,
) !void {
    return __parse_source(gpa, source, allows_internal_syntax, null, parsed);
}

//
// The start of the source parse_source_non_strict parses: a function whose body is the code
// under test, as the compiler wraps a CommonJS module.
//
pub const non_strict_prefix = "(function () {";

//
// Parses `body` into `parsed` as the body of the function at non_strict_prefix, which the parser
// reads as non-strict code, as it reads a CommonJS module's body. The caller frees it with
// deinit_parsed.
//
pub fn parse_source_non_strict(gpa: Allocator, body: []const u8, parsed: *ParsedModule) !void {
    const source = try std.mem.concat(gpa, u8, &.{ non_strict_prefix, body, "\n});\n" });
    defer gpa.free(source);
    const brace: SourceLocation = .{ .line = 1, .column = non_strict_prefix.len };
    return __parse_source(gpa, source, false, brace, parsed);
}

//
// Parses `source` for parse_source_with and parse_source_non_strict, with the parser's
// commonjs_body set to `commonjs_body`.
//
pub fn __parse_source(
    gpa: Allocator,
    source: []const u8,
    allows_internal_syntax: bool,
    commonjs_body: ?SourceLocation,
    parsed: *ParsedModule,
) !void {
    parsed.source = try gpa.alloc(u8, source.len + 4);
    @memcpy(parsed.source[0..source.len], source);
    @memset(parsed.source[source.len..], ' ');
    parsed.reader = std.Io.Reader.fixed(parsed.source);
    tokenizer_module.init_tokenizer(&parsed.tokenizer, &parsed.reader);
    syntax_tree.init_tree(&parsed.tree);
    parsed.diagnostic = .{
        .location = .{
            .line = 1,
            .column = 1,
        },
        .message = "no error",
    };
    parsed.items = .empty;
    errdefer deinit_parsed(gpa, parsed);
    var parser: parser_module.Parser = undefined;
    var dummy: u8 = 0;
    const listener: parser_module.ModuleRequestListener = .{
        .context = &dummy,
        .on_module_request = ignore_module_request,
    };
    const tokenizer = &parsed.tokenizer;
    const diagnostic = &parsed.diagnostic;
    try parser_module.init_parser(gpa, &parser, tokenizer, &parsed.tree, diagnostic, listener);
    defer parser_module.deinit_parser(gpa, &parser);
    parser.allows_internal_syntax = allows_internal_syntax;
    parser.commonjs_body = commonjs_body;
    while (true) {
        const item = parser_module.parse_module_item(gpa, &parser) catch |err| {
            std.debug.print("parse error {s} at {d}:{d}: {s}\n", .{
                @errorName(err),
                parsed.diagnostic.location.line,
                parsed.diagnostic.location.column,
                parsed.diagnostic.message,
            });
            return err;
        };
        if (item == null) {
            break;
        }
        try parsed.items.append(gpa, item.?);
    }
}

//
// Frees what parse_source made.
//
pub fn deinit_parsed(gpa: Allocator, parsed: *ParsedModule) void {
    parsed.items.deinit(gpa);
    syntax_tree.deinit_tree(gpa, &parsed.tree);
    tokenizer_module.deinit_tokenizer(gpa, &parsed.tokenizer);
    gpa.free(parsed.source);
}

//
// Parses and lowers `source` into `lowered`, which the caller frees with free_lowered_module, and
// checks every function made.
//
pub fn lower_source(gpa: Allocator, source: []const u8, lowered: *LoweredModule) !void {
    var parsed: ParsedModule = undefined;
    try parse_source(std.testing.allocator, source, &parsed);
    defer deinit_parsed(std.testing.allocator, &parsed);
    return __lower_parsed(gpa, &parsed, lowered);
}

//
// Lowers `parsed` into `lowered` for lower_source, and checks every function made.
//
pub fn __lower_parsed(gpa: Allocator, parsed: *ParsedModule, lowered: *LoweredModule) !void {
    try lower_module.lower_module(gpa, &parsed.tree, parsed.items.items, parsed.source, lowered);
    for (lowered.functions, 0..) |function, index| {
        try std.testing.expect(ir.is_valid_function(&function.function));
        try std.testing.expectEqual(@as(u32, @intCast(index)), function.function.id);
    }
    for (lowered.data_blobs, 0..) |blob, index| {
        try std.testing.expectEqual(@as(u32, @intCast(index)), blob.id);
    }
}

//
// Lowers `source` with every allocation failing in turn, checking nothing leaks.
//
pub fn check_allocation_failures(source: []const u8) !void {
    var parsed: ParsedModule = undefined;
    try parse_source(std.testing.allocator, source, &parsed);
    defer deinit_parsed(std.testing.allocator, &parsed);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, __check_lower, .{
        &parsed,
    });
}

//
// Lowers `parsed` once and frees the result, for check_allocation_failures.
//
pub fn __check_lower(gpa: Allocator, parsed: *ParsedModule) !void {
    var lowered: LoweredModule = undefined;
    try lower_module.lower_module(gpa, &parsed.tree, parsed.items.items, parsed.source, &lowered);
    lower_module.free_lowered_module(gpa, &lowered);
}

//
// Appends the text of one instruction to `out`.
//
pub fn print_instruction(
    gpa: Allocator,
    out: *std.ArrayList(u8),
    instruction: ir.Instruction,
) !void {
    switch (instruction) {
        .label => |label| try out.print(gpa, "L{d}:\n", .{label}),
        .jump => |label| try out.print(gpa, "  jump L{d}\n", .{label}),
        // A source position emits no code; the fixtures leave it out.
        .source_position => {},
        .load_constant => |fields| try out.print(
            gpa,
            "  s{d} = 0x{x}\n",
            .{ fields.destination, fields.value },
        ),
        .move => |fields| try out.print(
            gpa,
            "  s{d} = s{d}\n",
            .{ fields.destination, fields.source },
        ),
        .load_field => |fields| try out.print(
            gpa,
            "  s{d} = [s{d}+{d}]\n",
            .{ fields.destination, fields.base, fields.offset },
        ),
        .store_field => |fields| try out.print(
            gpa,
            "  [s{d}+{d}] = s{d}\n",
            .{ fields.base, fields.offset, fields.source },
        ),
        .address_of_slot => |fields| try out.print(
            gpa,
            "  s{d} = &s{d}\n",
            .{ fields.destination, fields.slot },
        ),
        .load_function_address => |fields| try out.print(
            gpa,
            "  s{d} = function {d}\n",
            .{ fields.destination, fields.function },
        ),
        .load_data_address => |fields| try out.print(
            gpa,
            "  s{d} = data {d}\n",
            .{ fields.destination, fields.data },
        ),
        .load_global_address => |fields| try out.print(
            gpa,
            "  s{d} = global {d}\n",
            .{ fields.destination, fields.global },
        ),
        .call_runtime => |fields| {
            try out.appendSlice(gpa, "  ");
            if (fields.destination) |destination| {
                try out.print(gpa, "s{d} = ", .{destination});
            }
            try out.print(gpa, "{s}(", .{fields.function});
            for (fields.arguments, 0..) |argument, index| {
                if (index > 0) {
                    try out.appendSlice(gpa, ", ");
                }
                try out.print(gpa, "s{d}", .{argument});
            }
            try out.appendSlice(gpa, ")");
            if (fields.on_exception) |label| {
                try out.print(gpa, " except L{d}", .{label});
            }
            try out.appendSlice(gpa, "\n");
        },
        .branch_if_equal => |fields| try out.print(
            gpa,
            "  if s{d} == 0x{x} goto L{d}\n",
            .{ fields.slot, fields.value, fields.target },
        ),
        .branch_if_not_equal => |fields| try out.print(
            gpa,
            "  if s{d} != 0x{x} goto L{d}\n",
            .{ fields.slot, fields.value, fields.target },
        ),
        .return_value => |slot| try out.print(gpa, "  return s{d}\n", .{slot}),
    }
}

//
// Returns the text of every function of `lowered`, each headed with its id, owned by the caller.
//
pub fn print_module(gpa: Allocator, lowered: *const LoweredModule) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (lowered.functions) |function| {
        try out.print(gpa, "function {d}\n", .{function.function.id});
        for (function.function.instructions) |instruction| {
            try print_instruction(gpa, &out, instruction);
        }
    }
    return out.toOwnedSlice(gpa);
}

//
// Returns the names of the runtime functions every function of `lowered` calls, in order, one per
// line, owned by the caller.
//
pub fn runtime_calls(gpa: Allocator, lowered: *const LoweredModule) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (lowered.functions) |function| {
        try out.print(gpa, "function {d}\n", .{function.function.id});
        for (function.function.instructions) |instruction| {
            if (instruction == .call_runtime) {
                try out.print(gpa, "{s}\n", .{instruction.call_runtime.function});
            }
        }
    }
    return out.toOwnedSlice(gpa);
}

//
// Lowers `source` and returns the runtime calls of its functions, owned by the caller.
//
pub fn calls_of(source: []const u8) ![]u8 {
    const gpa = std.testing.allocator;
    var lowered: LoweredModule = undefined;
    try lower_source(gpa, source, &lowered);
    defer lower_module.free_lowered_module(gpa, &lowered);
    return runtime_calls(gpa, &lowered);
}

//
// Checks that the runtime calls of `source`'s functions hold each line of `expected` in order.
//
pub fn expect_calls_in_order(source: []const u8, expected: []const []const u8) !void {
    const calls = try calls_of(source);
    defer std.testing.allocator.free(calls);
    return __expect_lines_in_order(calls, expected);
}

//
// expect_calls_in_order for `body`, the body of a function in non-strict code.
//
pub fn expect_non_strict_calls_in_order(body: []const u8, expected: []const []const u8) !void {
    const gpa = std.testing.allocator;
    var parsed: ParsedModule = undefined;
    try parse_source_non_strict(gpa, body, &parsed);
    defer deinit_parsed(gpa, &parsed);
    var lowered: LoweredModule = undefined;
    try __lower_parsed(gpa, &parsed, &lowered);
    defer lower_module.free_lowered_module(gpa, &lowered);
    const calls = try runtime_calls(gpa, &lowered);
    defer gpa.free(calls);
    return __expect_lines_in_order(calls, expected);
}

//
// Checks that `calls` holds each line of `expected` in order.
//
pub fn __expect_lines_in_order(calls: []const u8, expected: []const []const u8) !void {
    const gpa = std.testing.allocator;
    var position: usize = 0;
    for (expected) |name| {
        var needle: std.ArrayList(u8) = .empty;
        defer needle.deinit(gpa);
        try needle.print(gpa, "\n{s}\n", .{name});
        const found = std.mem.indexOfPos(u8, calls, position, needle.items) orelse {
            std.debug.print("missing {s} after {d} in:\n{s}\n", .{ name, position, calls });
            return error.TestExpectedEqual;
        };
        position = found + 1;
    }
}

//
// Checks that the runtime calls of `source`'s functions hold no call of `name`.
//
pub fn expect_no_call(source: []const u8, name: []const u8) !void {
    const gpa = std.testing.allocator;
    const calls = try calls_of(source);
    defer gpa.free(calls);
    var needle: std.ArrayList(u8) = .empty;
    defer needle.deinit(gpa);
    try needle.print(gpa, "\n{s}\n", .{name});
    if (std.mem.indexOf(u8, calls, needle.items) != null) {
        std.debug.print("unexpected {s} in:\n{s}\n", .{ name, calls });
        return error.TestUnexpectedResult;
    }
}

//
// A module parsed, analysed and set up for lowering, with a function at the module scope, so a
// test can call one lowering function directly on a node of the module and print what it emits.
//
pub const FunctionFixture = struct {
    parsed: ParsedModule,
    analysis: scope_analysis.Analysis,
    module: lower_context.ModuleLowering,
    function: lower_context.FunctionLowering,
    is_finished: bool,
};

//
// Sets up `fixture` for `source`, with its function at the module scope, of kind module_body.
// The caller frees it with deinit_function_fixture.
//
pub fn init_function_fixture(gpa: Allocator, source: []const u8, fixture: *FunctionFixture) !void {
    try parse_source(gpa, source, &fixture.parsed);
    errdefer deinit_parsed(gpa, &fixture.parsed);
    const tree = &fixture.parsed.tree;
    try scope_analysis.analyse_module(gpa, tree, fixture.parsed.items.items, &fixture.analysis);
    errdefer scope_analysis.deinit_analysis(gpa, &fixture.analysis);
    try lower_context.init_module_lowering(gpa, &fixture.module, tree, &fixture.analysis);
    lower_context.init_function_lowering(&fixture.function, &fixture.module, 0, .module_body);
    fixture.is_finished = false;
}

//
// Frees what `fixture` holds.
//
pub fn deinit_function_fixture(gpa: Allocator, fixture: *FunctionFixture) void {
    if (!fixture.is_finished) {
        lower_builder.deinit_builder(gpa, &fixture.function.builder);
    }
    lower_context.deinit_function_lowering(gpa, &fixture.function);
    lower_context.deinit_module_lowering(gpa, &fixture.module);
    scope_analysis.deinit_analysis(gpa, &fixture.analysis);
    deinit_parsed(gpa, &fixture.parsed);
}

//
// Returns the top-level item `index` of the fixture's module.
//
pub fn top_item(fixture: *const FunctionFixture, index: usize) NodeIndex {
    return fixture.parsed.items.items[index];
}

//
// Returns the expression of the expression statement that is top-level item `index`.
//
pub fn expression(fixture: *const FunctionFixture, index: usize) NodeIndex {
    const node = syntax_tree.node_at(&fixture.parsed.tree, top_item(fixture, index));
    return node.data.expression_statement;
}

//
// Finishes the fixture's function as a new function of its module, checks it and returns the
// text of its instructions, owned by the caller.
//
pub fn finish_text(gpa: Allocator, fixture: *FunctionFixture) ![]u8 {
    const id = try lower_context.reserve_function(gpa, &fixture.module);
    try lower_context.finish_function(gpa, &fixture.function, id);
    fixture.is_finished = true;
    const function = &fixture.module.functions.items[id].function;
    try std.testing.expect(ir.is_valid_function(function));
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (function.instructions) |instruction| {
        try print_instruction(gpa, &out, instruction);
    }
    return out.toOwnedSlice(gpa);
}

//
// Finishes the fixture's function and checks that its text is `expected` followed by the
// function's exception exit, which finish_function appends.
//
pub fn expect_text(fixture: *FunctionFixture, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    const text = try finish_text(gpa, fixture);
    defer gpa.free(text);
    const end = std.mem.lastIndexOf(u8, text, "L0:\n") orelse text.len;
    std.testing.expectEqualStrings(expected, text[0..end]) catch |err| {
        std.debug.print("whole text:\n{s}\n", .{text});
        return err;
    };
}

//
// Lowers `source` and checks that the text of every function is `expected`.
//
pub fn expect_module_text(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var lowered: LoweredModule = undefined;
    try lower_source(gpa, source, &lowered);
    defer lower_module.free_lowered_module(gpa, &lowered);
    const text = try print_module(gpa, &lowered);
    defer gpa.free(text);
    try std.testing.expectEqualStrings(expected, text);
}

//
// Returns the `nth` node (from 0, in node order) whose kind is `tag`.
//
pub fn nth_node(
    fixture: *const FunctionFixture,
    tag: std.meta.Tag(syntax_tree.Data),
    nth: usize,
) NodeIndex {
    var count: usize = 0;
    for (fixture.parsed.tree.nodes.items, 0..) |node, index| {
        if (node.data == tag) {
            if (count == nth) {
                return @intCast(index);
            }
            count += 1;
        }
    }
    unreachable;
}

//
// Returns the scope index of the `nth` function scope (from 0, in scope order) that is not the
// module's.
//
pub fn nth_function_scope(fixture: *const FunctionFixture, nth: usize) u32 {
    var count: usize = 0;
    for (fixture.analysis.scopes.items, 0..) |scope, index| {
        if (index > 0 and scope.function == index) {
            if (count == nth) {
                return @intCast(index);
            }
            count += 1;
        }
    }
    unreachable;
}

//
// Sets up `function` to lower the function whose scope is `scope` in the fixture's module, with
// that scope opened and its closure environment in a slot when it reads one, as a compiled
// function's prologue does. The caller finishes it with expect_function_text.
//
pub fn open_function(
    gpa: Allocator,
    fixture: *FunctionFixture,
    function: *lower_context.FunctionLowering,
    scope: u32,
) !void {
    lower_context.init_function_lowering(function, &fixture.module, scope, .normal);
    if (fixture.analysis.scopes.items[scope].needs_closure_environment) {
        function.closure_environment = lower_context.new_slot(function);
    }
    _ = try lower_statements.open_scope(gpa, function, scope);
}

//
// Finishes `function`, opened with open_function, as a new function of the fixture's module, frees
// its lowering and checks that its text up to the exception exit is `expected`.
//
pub fn expect_function_text(
    fixture: *FunctionFixture,
    function: *lower_context.FunctionLowering,
    expected: []const u8,
) !void {
    const gpa = std.testing.allocator;
    const id = try lower_context.reserve_function(gpa, &fixture.module);
    try lower_context.finish_function(gpa, function, id);
    lower_context.deinit_function_lowering(gpa, function);
    const lowered = &fixture.module.functions.items[id].function;
    try std.testing.expect(ir.is_valid_function(lowered));
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    for (lowered.instructions) |instruction| {
        try print_instruction(gpa, &out, instruction);
    }
    const text = out.items;
    const end = std.mem.lastIndexOf(u8, text, "L0:\n") orelse text.len;
    std.testing.expectEqualStrings(expected, text[0..end]) catch |err| {
        std.debug.print("whole text:\n{s}\n", .{text});
        return err;
    };
}
