//
// Parses a script, the code an indirect eval or a Function constructor runs, and lowers its syntax
// tree to IR, reusing the module lowering. The runtime compiles the result at run time
// (jit-compiler.zig) to native code.
//
// A script has no module record. lower_script analyses it as a module with no imports or exports,
// so its top-level bindings get cells of their own, then compiles ONE entry function that gives
// those cells their first values, creates the hoisted functions and runs the items, and returns
// the completion value of the script: the value of the last expression statement at the top level
// that ran, or UNDEFINED when none ran. lowered.body_info and lowered.instantiate_info both name
// that entry function's FunctionInfo. No namespace object is made, so the entry needs no module
// index of its own; the FunctionInfo records of the script's functions still carry a module-index
// word that data_patches names, and the runtime's linker writes the calling module's index there.
//
// Known gaps, for the next worker: the spec makes the top-level var and function declarations of
// an indirect eval properties of the global object (GlobalDeclarationInstantiation) and its
// let/const bindings live in a fresh declarative environment; here every top-level binding is a
// cell of the script, so a later script does not see `var x` as globalThis.x. The completion value
// counts top-level expression statements only, not those nested in blocks, loops or `if`.
//

const std = @import("std");
const ir = @import("ir.zig");
const syntax_tree = @import("syntax-tree.zig");
const scope_analysis = @import("scope-analysis.zig");
const lower_builder = @import("lower-builder.zig");
const lower_context = @import("lower-context.zig");
const lower_expressions = @import("lower-expressions.zig");
const lower_functions = @import("lower-functions.zig");
const lower_module = @import("lower-module.zig");
const lower_statements = @import("lower-statements.zig");
const parser_module = @import("parser.zig");
const tokenizer_module = @import("tokenizer.zig");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const Tree = syntax_tree.Tree;
const FunctionLowering = lower_context.FunctionLowering;
const ModuleLowering = lower_context.ModuleLowering;
const LoweredModule = lower_module.LoweredModule;
const no_index = scope_analysis.no_index;
const values = ir.values;
const ParseError = parser_module.ParseError;
const SourceLocation = diagnostic_module.SourceLocation;

//
// A parsed script: its whole syntax tree and its top-level items, with the source, reader and
// tokenizer the tree borrows from. parse_script fills one in place (the tokenizer points at the
// reader inside it) and free_parsed_script frees it.
//
pub const ParsedScript = struct {
    source: []u8,
    reader: std.Io.Reader,
    tokenizer: tokenizer_module.Tokenizer,
    tree: Tree,
    diagnostic: diagnostic_module.Diagnostic,
    items: std.ArrayList(NodeIndex),
};

//
// Parses `source`, the text of eval code or of a dynamic function, as a Script into `parsed`,
// which the caller frees with free_parsed_script once parse_script returns without an error. On
// error.InvalidSyntax parsed.diagnostic holds the message for the SyntaxError the runtime throws,
// and everything else is already freed. The source is copied and padded with the 4 spaces the
// tokenizer reads ahead.
//
pub fn parse_script(gpa: Allocator, source: []const u8, parsed: *ParsedScript) ParseError!void {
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
    errdefer free_parsed_script(gpa, parsed);

    var no_requests: u8 = 0;
    const listener: parser_module.ModuleRequestListener = .{
        .context = &no_requests,
        .on_module_request = __parse_script_ignore_request,
    };
    var parser: parser_module.Parser = undefined;
    const tokenizer = &parsed.tokenizer;
    const diagnostic = &parsed.diagnostic;
    try parser_module.init_parser(gpa, &parser, tokenizer, &parsed.tree, diagnostic, listener);
    defer parser_module.deinit_parser(gpa, &parser);
    while (try parser_module.parse_script_item(gpa, &parser)) |item| {
        try parsed.items.append(gpa, item);
    }
}

//
// Ignores a module specifier: a script's only requests are dynamic import() calls, which load at
// run time, so nothing is linked ahead of time.
//
pub fn __parse_script_ignore_request(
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
// Frees what parse_script made in `parsed`.
//
pub fn free_parsed_script(gpa: Allocator, parsed: *ParsedScript) void {
    assert(parsed.source.len >= 4);

    parsed.items.deinit(gpa);
    syntax_tree.deinit_tree(gpa, &parsed.tree);
    tokenizer_module.deinit_tokenizer(gpa, &parsed.tokenizer);
    gpa.free(parsed.source);
}

//
// Lowers the script whose top-level items are `items` in `tree`, which parser.parse_script_item
// parsed, into `lowered`, which the caller frees with lower_module.free_lowered_module.
//
pub fn lower_script(
    gpa: Allocator,
    tree: *const Tree,
    items: []const NodeIndex,
    lowered: *LoweredModule,
) Allocator.Error!void {
    assert(tree.nodes.items.len < no_index);

    var analysis: scope_analysis.Analysis = undefined;
    try scope_analysis.analyse_module(gpa, tree, items, &analysis);
    defer scope_analysis.deinit_analysis(gpa, &analysis);
    assert(analysis.import_count == 0);
    var module: ModuleLowering = undefined;
    try lower_context.init_module_lowering(gpa, &module, tree, &analysis);
    defer lower_context.deinit_module_lowering(gpa, &module);
    var records: lower_module.ModuleRecords = .{
        .import_bindings = .empty,
        .local_exports = .empty,
        .indirect_exports = .empty,
        .star_exports = .empty,
    };
    defer lower_module.deinit_module_records(gpa, &records);

    const entry_info = try compile_script_entry(gpa, &module, items);
    try lower_module.finish_lowered_module(gpa, &module, &records, lowered);
    lowered.instantiate_info = entry_info;
    lowered.body_info = entry_info;
}

//
// Compiles the script's entry function and returns the blob of its FunctionInfo record.
//
pub fn compile_script_entry(
    gpa: Allocator,
    module: *ModuleLowering,
    items: []const NodeIndex,
) Allocator.Error!ir.DataId {
    const id = try lower_context.reserve_function(gpa, module);
    var function: FunctionLowering = undefined;
    lower_context.init_function_lowering(&function, module, 0, .normal);
    defer lower_context.deinit_function_lowering(gpa, &function);
    var is_built = false;
    errdefer if (!is_built) lower_builder.deinit_builder(gpa, &function.builder);

    const completion = lower_context.new_slot(&function);
    try lower_context.constant(gpa, &function, completion, values.undefined_value);
    try emit_script_instantiation(gpa, &function);
    for (items) |item| {
        const data = lower_context.node_of(&function, item).data;
        switch (data) {
            .expression_statement => |expression| {
                try lower_expressions.lower_expression(gpa, &function, expression, completion);
            },
            else => try lower_statements.lower_statement(gpa, &function, item),
        }
    }
    try lower_functions.emit_function_return(gpa, &function, completion);
    try lower_context.finish_function(gpa, &function, id);
    is_built = true;
    return lower_context.function_info_blob(gpa, module, id, .normal, 0, 0, "");
}

//
// Appends the start of the entry function: EMPTY in each lexical cell, UNDEFINED in each var
// cell, then the hoisted functions, as lower_module.emit_module_instantiation does without the
// namespace object.
//
pub fn emit_script_instantiation(gpa: Allocator, function: *FunctionLowering) Allocator.Error!void {
    assert(function.function_scope == 0);

    const mark = lower_context.slot_mark(function);
    const empty = lower_context.new_slot(function);
    const undefined_slot = lower_context.new_slot(function);
    try lower_context.constant(gpa, function, empty, values.empty_value);
    try lower_context.constant(gpa, function, undefined_slot, values.undefined_value);
    var binding = lower_context.scope_at(function, 0).first_binding;
    while (binding != no_index) {
        const record = lower_context.binding_at(function, binding);
        switch (record.kind) {
            .let_binding, .const_binding, .class_binding => {
                try lower_context.initialize_binding(gpa, function, binding, empty);
            },
            .var_binding => try lower_context.initialize_binding(
                gpa,
                function,
                binding,
                undefined_slot,
            ),
            else => {},
        }
        binding = record.next_in_scope;
    }
    try lower_statements.instantiate_functions(gpa, function, 0);
    lower_context.release_slots(function, mark);
}

test {
    _ = @import("lower-script.test.zig");
}
