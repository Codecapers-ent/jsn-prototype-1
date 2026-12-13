//
// Helps the lowering tests: parses a module held in memory into one tree, lowers it with
// lower_module, checks every function it made with ir.is_valid_function, and prints IR as text so
// a test can compare it with what it expects or look for the runtime calls it should make.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const ir = @import("ir.zig");
const lower_module = @import("lower-module.zig");
const parser_module = @import("parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const Allocator = std.mem.Allocator;
const SourceLocation = diagnostic_module.SourceLocation;
const NodeIndex = syntax_tree.NodeIndex;
const LoweredModule = lower_module.LoweredModule;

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
    location: SourceLocation,
) Allocator.Error!void {
    _ = context;
    _ = gpa;
    _ = specifier;
    _ = location;
}

//
// Parses `source` into `parsed`, which the caller frees with deinit_parsed. The source is padded
// with spaces to the 4 bytes the tokenizer needs.
//
pub fn parse_source(gpa: Allocator, source: []const u8, parsed: *ParsedModule) !void {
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
    try parser_module.init_parser(gpa, &parser, &parsed.tokenizer, &parsed.tree, &parsed.diagnostic, .{
        .context = &dummy,
        .on_module_request = ignore_module_request,
    });
    defer parser_module.deinit_parser(gpa, &parser);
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
    try lower_module.lower_module(gpa, &parsed.tree, parsed.items.items, lowered);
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
    try lower_module.lower_module(gpa, &parsed.tree, parsed.items.items, &lowered);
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
    const gpa = std.testing.allocator;
    const calls = try calls_of(source);
    defer gpa.free(calls);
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
