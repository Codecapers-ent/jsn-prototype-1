//
// Lowers the syntax tree of one whole module to IR and describes the result for the linker: the
// module's compiled functions and data, the program cells it needs, its module record (the
// instantiate and body functions, top-level await, the modules it requests) and its imports and
// exports. A load worker calls lower_module once per module, in parallel with the other workers,
// so everything here is module-local; module-linker.zig resolves the imports and exports of every
// module on the calling thread and maps the module-local ids to program-wide ids.
//
// Module-local ids. Every FunctionId, DataId and GlobalId in a LoweredModule, in its IR, in its
// data blobs and in the machine code a backend makes of it, counts from 0 within the module. The
// linker gives each module a base for each kind of id and maps them:
//
//   function id  program id = function base + local id
//   data id      program id = data base + local id
//   global id    local id < import_bindings.len: the import binding at that index, whose
//                program id is the cell of the binding it resolves to in another module
//                otherwise: program id = global base + (local id - import_bindings.len)
//
// Module bindings live in program cells. A module is instantiated once per program, so every
// binding at the top level of a module (var, let, const, class, function, the hidden binding of
// `export default <expression>`) is a program global cell of its module, not a slot of a heap
// environment. Code anywhere in the module, nested functions included, reads and writes such a
// binding with load_global_address and load_field/store_field at offset 0. An imported binding is
// the exporter's cell itself: the importer's IR names it with a placeholder global id (one of the
// first import_bindings.len ids) and the linker maps that id to the exporter's cell, so a read
// always sees the exporter's current value (live bindings) and a read before the exporter
// initialized it finds EMPTY and throws a ReferenceError. `import * as ns` and `export * as ns`
// name the namespace cell of the requested module, a cell of that module that its instantiate
// function fills with jsn_module_namespace, before any module body runs.
//
// Module indexes. The index of a module in the program's load order is known only once every
// module has loaded, so lowering never writes one into code. Code that needs a module index
// (import.meta, import()) loads it from an 8-byte data blob, and every FunctionInfo record has one
// at its offset 24. The linker writes those words from the module's data_patches.
//

const std = @import("std");
const ir = @import("ir.zig");
const diagnostic_module = @import("diagnostic.zig");
const stack_guard = @import("stack-guard.zig");
const syntax_tree = @import("syntax-tree.zig");
const scope_analysis = @import("scope-analysis.zig");
const commonjs = @import("commonjs.zig");
const lower_builder = @import("lower-builder.zig");
const lower_context = @import("lower-context.zig");
const lower_functions = @import("lower-functions.zig");
const lower_statements = @import("lower-statements.zig");
const node_modules = @import("node-modules.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const SourceLocation = diagnostic_module.SourceLocation;
const NodeIndex = syntax_tree.NodeIndex;
const Tree = syntax_tree.Tree;
const FunctionLowering = lower_context.FunctionLowering;
const ModuleLowering = lower_context.ModuleLowering;
const no_index = scope_analysis.no_index;
const values = ir.values;

//
// One compiled function: the IR the backend reads, and the buffer that holds the argument slots
// of every call_runtime instruction in it, which the instructions' `arguments` slices point into.
//
pub const LoweredFunction = struct {
    //
    // The IR. Its id is module-local. The module owns `instructions` and `argument_slots`.
    //
    function: ir.Function,

    //
    // The argument slots of the function's runtime calls, one call after another in the order of
    // the instructions.
    //
    argument_slots: []ir.Slot,
};

//
// A word in a data blob that the linker sets to a module index once the load order is known.
//
pub const DataPatch = struct {
    //
    // The module-local blob.
    //
    data: ir.DataId,

    //
    // The byte offset of the 64-bit word in the blob, a multiple of 8.
    //
    offset: u32,

    //
    // Which module's index goes there.
    //
    module: PatchModule,
};

//
// The module whose index a DataPatch writes.
//
pub const PatchModule = union(enum) {
    //
    // The module being lowered.
    //
    own,

    //
    // The module of the request at this index in LoweredModule.requested_modules.
    //
    request: u32,
};

//
// A module the module imports from or re-exports from, `import ... from "specifier"`,
// `export ... from "specifier"` or a literal `import("specifier")`.
//
pub const ModuleRequest = struct {
    //
    // The specifier as the source writes it, owned by the LoweredModule.
    //
    specifier: []u8,

    //
    // Where the first request for it stands, so an error about it points there.
    //
    location: SourceLocation,

    //
    // Whether a static import or export names it, so it is part of the module graph the runtime
    // links and evaluates. A request only `import()` makes is compiled in but evaluated on demand.
    //
    is_static: bool,

    //
    // Whether `import.require("...")` makes it, in the source the compiler writes around a
    // CommonJS module, so the compiler resolves its specifier the way `require` does. A require
    // request is never static.
    //
    is_require: bool = false,

    //
    // Its import attributes, in the order of their keys, owned by the LoweredModule: all of a
    // static import's, and of an `import()` only the `type` its options write out as a string.
    // Two requests of one specifier with other attributes are apart, as V8 keeps them.
    //
    attributes: []const syntax_tree.RequestAttribute = &.{},
};

//
// A name the module exports from one of its own bindings: `export let a`, `export { a as b }`,
// `export default ...`, or `export { ns }` of an `import * as ns`.
//
pub const LocalExport = struct {
    //
    // The exported name, owned by the LoweredModule.
    //
    export_name: []u8,

    //
    // The module-local cell of the binding: one of the module's own cells, or the placeholder id
    // of a namespace import.
    //
    global: ir.GlobalId,

    //
    // Where the export stands.
    //
    location: SourceLocation,
};

//
// A name the module exports from another module: `export { a as b } from "m"`,
// `export * as ns from "m"`, or `export { a }` of an `import { a } from "m"`.
//
pub const IndirectExport = struct {
    //
    // The exported name, owned by the LoweredModule.
    //
    export_name: []u8,

    //
    // The index of the module in requested_modules.
    //
    request: u32,

    //
    // The name to look up in that module, owned by the LoweredModule, or null for the module's
    // namespace object (`export * as ns from "m"`).
    //
    import_name: ?[]u8,

    //
    // Where the export stands.
    //
    location: SourceLocation,
};

//
// `export * from "m"`: every name m exports but `default`.
//
pub const StarExport = struct {
    //
    // The index of the module in requested_modules.
    //
    request: u32,

    //
    // Where the export stands.
    //
    location: SourceLocation,
};

//
// A binding the module imports, which the linker resolves to a cell of another module.
//
pub const ImportBinding = struct {
    //
    // The index of the module in requested_modules.
    //
    request: u32,

    //
    // The name imported, owned by the LoweredModule, or null for `import * as ns`.
    //
    import_name: ?[]u8,

    //
    // Where the import specifier stands, where a missing or ambiguous export is reported.
    //
    location: SourceLocation,

    //
    // Whether it is the binding of a source phase import, `import source name from "m"`, which
    // binds the module's source object. Its import_name is null.
    //
    is_source_phase: bool = false,
};

//
// Everything lowering makes of one module. lower_module fills it in, free_lowered_functions frees
// the IR once the backend has made machine code of it, and free_lowered_module frees the rest.
//
pub const LoweredModule = struct {
    //
    // The compiled functions, where functions[i].function.id is i.
    //
    functions: []LoweredFunction,

    //
    // The read-only data, where data_blobs[i].id is i. The module owns each blob's bytes and
    // reference lists.
    //
    data_blobs: []ir.DataBlob,

    //
    // How many module-local global ids the module uses: the placeholders of its imports, then its
    // own cells (its namespace cell, its top-level bindings and the caches of its constants), so
    // the module needs global_count - import_bindings.len cells of its own.
    //
    global_count: u32,

    //
    // The imported bindings, where import_bindings[i] has the local global id i.
    //
    import_bindings: []ImportBinding,

    //
    // The words in data blobs the linker sets to module indexes.
    //
    data_patches: []DataPatch,

    //
    // The FunctionInfo blob of the instantiate function, which the runtime calls before evaluating
    // any module: it sets the module's cells to their first values (EMPTY for lexical bindings,
    // UNDEFINED for var bindings), creates its hoisted functions and its namespace object.
    //
    instantiate_info: ir.DataId,

    //
    // The FunctionInfo blob of the body function, which runs the module's statements, async (kind
    // 16) when the module has top-level await.
    //
    body_info: ir.DataId,

    //
    // Whether the module uses `await` at its top level.
    //
    has_top_level_await: bool,

    //
    // The cell the instantiate function fills with the module's namespace object.
    //
    namespace_global: ir.GlobalId,

    //
    // The modules the module requests, each specifier once, in source order.
    //
    requested_modules: []ModuleRequest,

    //
    // The exports of the module's own bindings, in source order.
    //
    local_exports: []LocalExport,

    //
    // The exports of other modules' bindings, in source order.
    //
    indirect_exports: []IndirectExport,

    //
    // The `export * from` entries, in source order.
    //
    star_exports: []StarExport,

    //
    // The mask, over node_modules.global_modules, of the modules that define a global the
    // module's code names.
    //
    global_modules: u64 = 0,

    //
    // The global names the module's code reads or writes, owned, so the linker keeps the
    // built-in area that makes each (docs/tree-shaking.md).
    //
    global_names: []const []const u8 = &.{},

    //
    // Whether the module is plain console output: every top-level item is a call of
    // console.log, info, warn, error or debug with only string, number, boolean or null
    // literals, no string holding `%`, or a string literal alone, as a directive is. Such a module
    // looks no property up on a primitive and gives the console no format string, so a program
    // of such modules needs neither the primitives' prototypes nor the JSON of %j (linker.zig's
    // program_lookups_symbol, docs/tree-shaking.md). False whenever the module is anything else,
    // so a gap in this check costs size, never what a program prints.
    //
    plain_console_output: bool = false,

    //
    // Whether the module's code can reach the global object other than by a global's name, as
    // a non-strict function's `this` can, so the linker keeps every built-in area.
    //
    uses_global_object: bool = false,

    //
    // The text of every string constant the module's code makes, owned, so the linker keeps the
    // built-in methods of those names (docs/tree-shaking.md).
    //
    string_names: []const []const u8 = &.{},

    //
    // Whether the module's code names a property by a key worked out as it runs, so the linker
    // keeps every built-in method.
    //
    uses_computed_keys: bool = false,

    //
    // The fixed starts of the keys the module's code works out as it runs, owned, as "get" in
    // `value["get" + part]`, so the linker keeps the built-in members whose names start with
    // one of them (docs/tree-shaking.md).
    //
    key_prefixes: []const []const u8 = &.{},

    //
    // Whether a key the module's code works out as it runs can be a string it took from the
    // iteration of an array literal, which holds one of the literal's strings only while
    // %ArrayIteratorPrototype%.next is the built-in one (linker.gather_key_narrowings).
    //
    keys_from_array_iteration: bool = false,

    //
    // The prototypes whose every member a key the module's code works out as it runs can reach
    // through an object of its own, as `key in table` does.
    //
    prototype_members: lower_context.PrototypeMembers = .{},

    //
    // Whether the module's code holds an `import()` or `import.source()` call, so the compiler
    // compiles in node:internal/errors, whose errors the runtime's import attribute checks make.
    //
    uses_dynamic_import: bool = false,

    //
    // Whether the compiler compiled the module from a CommonJS file, wrapped as an ES module, so
    // the runtime knows node would run it with its CommonJS loader, not its ES module loader.
    //
    is_commonjs: bool = false,

    //
    // Whether the module's code may ask for a module, or the path of one, by a name the compiler
    // cannot read (commonjs.zig's resolves_names), so the program needs node's resolver when it runs.
    //
    resolves_names: bool = false,
};

//
// Frees the IR of `module`'s functions, so a worker can give back their memory as soon as the
// backend has made machine code of them. The rest of the module stays for the linker.
//
pub fn free_lowered_functions(gpa: Allocator, module: *LoweredModule) void {
    for (module.functions) |*lowered| {
        assert(lowered.function.slot_count >= ir.parameter_slot_count);
        gpa.free(lowered.function.instructions);
        gpa.free(lowered.argument_slots);
    }
    gpa.free(module.functions);
    module.functions = &.{};
    assert(module.functions.len == 0);
}

//
// Returns an owned copy of `names`, each name copied too.
//
pub fn copy_global_names(gpa: Allocator, names: []const []const u8) Allocator.Error![]const []const u8 {
    const copies = try gpa.alloc([]const u8, names.len);
    var copied: usize = 0;
    errdefer {
        for (copies[0..copied]) |name| gpa.free(name);
        gpa.free(copies);
    }
    for (names) |name| {
        copies[copied] = try gpa.dupe(u8, name);
        copied += 1;
    }
    return copies;
}

//
// Frees everything `module` owns, its functions included when free_lowered_functions has not
// freed them yet.
//
pub fn free_lowered_module(gpa: Allocator, module: *LoweredModule) void {
    free_lowered_functions(gpa, module);
    for (module.global_names) |name| gpa.free(name);
    gpa.free(module.global_names);
    module.global_names = &.{};
    for (module.string_names) |name| gpa.free(name);
    gpa.free(module.string_names);
    module.string_names = &.{};
    for (module.key_prefixes) |prefix| gpa.free(prefix);
    gpa.free(module.key_prefixes);
    module.key_prefixes = &.{};
    for (module.data_blobs) |blob| {
        assert(blob.alignment >= 1);
        gpa.free(blob.bytes);
        gpa.free(blob.function_references);
        gpa.free(blob.data_references);
    }
    gpa.free(module.data_blobs);
    for (module.import_bindings) |binding| {
        if (binding.import_name) |name| {
            gpa.free(name);
        }
    }
    gpa.free(module.import_bindings);
    gpa.free(module.data_patches);
    for (module.requested_modules) |request| {
        gpa.free(request.specifier);
        lower_context.free_request_attributes(gpa, request.attributes);
    }
    gpa.free(module.requested_modules);
    for (module.local_exports) |entry| {
        gpa.free(entry.export_name);
    }
    gpa.free(module.local_exports);
    for (module.indirect_exports) |entry| {
        gpa.free(entry.export_name);
        if (entry.import_name) |name| {
            gpa.free(name);
        }
    }
    gpa.free(module.indirect_exports);
    gpa.free(module.star_exports);
    module.* = undefined;
}

//
// The import and export records of a module as lower_module gathers them.
//
pub const ModuleRecords = struct {
    import_bindings: std.ArrayList(ImportBinding),
    local_exports: std.ArrayList(LocalExport),
    indirect_exports: std.ArrayList(IndirectExport),
    star_exports: std.ArrayList(StarExport),
};

//
// Frees what `records` holds.
//
pub fn deinit_module_records(gpa: Allocator, records: *ModuleRecords) void {
    assert(records.star_exports.items.len <= records.star_exports.capacity);

    for (records.import_bindings.items) |binding| {
        if (binding.import_name) |name| {
            gpa.free(name);
        }
    }
    records.import_bindings.deinit(gpa);
    for (records.local_exports.items) |entry| {
        gpa.free(entry.export_name);
    }
    records.local_exports.deinit(gpa);
    for (records.indirect_exports.items) |entry| {
        gpa.free(entry.export_name);
        if (entry.import_name) |name| {
            gpa.free(name);
        }
    }
    records.indirect_exports.deinit(gpa);
    records.star_exports.deinit(gpa);
    records.* = undefined;
}

//
// Lowers the module whose top-level items are `items` in `tree` (the whole module's tree, which
// it only reads) into `lowered`, which the caller frees with free_lowered_module. `source` is the
// module's source text, borrowed, for the source lines of top-level awaits, or empty.
//
pub fn lower_module(
    gpa: Allocator,
    tree: *const Tree,
    items: []const NodeIndex,
    source: []const u8,
    lowered: *LoweredModule,
) Allocator.Error!void {
    assert(tree.nodes.items.len < no_index);

    var analysis: scope_analysis.Analysis = undefined;
    try scope_analysis.analyse_module(gpa, tree, items, &analysis);
    defer scope_analysis.deinit_analysis(gpa, &analysis);
    var module: ModuleLowering = undefined;
    try lower_context.init_module_lowering(gpa, &module, tree, &analysis);
    defer lower_context.deinit_module_lowering(gpa, &module);
    module.source = source;
    var records: ModuleRecords = .{
        .import_bindings = .empty,
        .local_exports = .empty,
        .indirect_exports = .empty,
        .star_exports = .empty,
    };
    defer deinit_module_records(gpa, &records);

    for (items) |item| {
        try gather_records(gpa, &module, item, &records);
    }
    assert(records.import_bindings.items.len == analysis.import_count);
    const instantiate_info = try compile_module_function(gpa, &module, items, true);
    const body_info = try compile_module_function(gpa, &module, items, false);
    try lower_context.resolve_numeric_keys(gpa, &module);
    try finish_lowered_module(gpa, &module, &records, lowered);
    lowered.plain_console_output = is_plain_console_output(tree, items, &analysis);
    lowered.instantiate_info = instantiate_info;
    lowered.body_info = body_info;
}

//
// The console methods a plain console output module may call, which write their arguments as
// text with no lookups (LoweredModule.plain_console_output).
//
pub const plain_console_methods = [_][]const u8{ "log", "info", "warn", "error", "debug" };

//
// Whether the module whose top-level items are `items` is plain console output, as
// LoweredModule.plain_console_output says. `analysis` tells whether `console` is the global's
// name or a binding of the module's own. A CommonJS module is plain when the wrapper the compiler
// gives it (commonjs.zig's wrapper_source) holds a module function whose statements are, and the
// program requires nothing: the wrapper's import of the loader, its calls of the loader with
// import.meta, a require table that requires nothing, the function, the module and the exports, and its exports
// of the loader's results.
//
pub fn is_plain_console_output(tree: *const Tree, items: []const NodeIndex, analysis: *const scope_analysis.Analysis) bool {
    // A binding named console, of the module's own or the CommonJS wrapper's, is not the global.
    for (analysis.bindings.items) |binding| {
        if (std.mem.eql(u8, binding.name, "console")) return false;
    }
    for (items) |item| {
        if (is_plain_statement(tree, item)) continue;
        if (is_commonjs_wrapper_item(tree, item)) continue;
        return false;
    }
    return true;
}

//
// Whether the statement `index` is plain console output: a call of a plain console method with
// only literals and no `%`, or a string literal alone.
//
fn is_plain_statement(tree: *const Tree, index: NodeIndex) bool {
    const statement = syntax_tree.node_at(tree, index).data;
    if (statement != .expression_statement) return false;
    const expression = syntax_tree.node_at(tree, statement.expression_statement).data;
    if (expression == .string_literal) return is_plain_text(tree, expression.string_literal);
    if (expression != .call_expression) return false;
    const call = expression.call_expression;
    if (call.is_optional) return false;
    if (!is_static_member(tree, call.callee, "console", &plain_console_methods)) return false;
    for (syntax_tree.node_list_items(tree, call.arguments)) |argument| {
        switch (syntax_tree.node_at(tree, argument).data) {
            .string_literal => |text| if (!is_plain_text(tree, text)) return false,
            .numeric_literal, .boolean_literal, .null_literal => {},
            else => return false,
        }
    }
    return true;
}

//
// Whether `index` is `object.name`, not computed and not optional, with `object` the identifier
// `object_name` and `name` one of `names`.
//
fn is_static_member(tree: *const Tree, index: NodeIndex, object_name: []const u8, names: []const []const u8) bool {
    const callee = syntax_tree.node_at(tree, index).data;
    if (callee != .member_expression) return false;
    const member = callee.member_expression;
    if (member.is_computed or member.is_optional) return false;
    const object = syntax_tree.node_at(tree, member.object).data;
    if (object != .identifier) return false;
    if (!std.mem.eql(u8, syntax_tree.string_bytes(tree, object.identifier), object_name)) return false;
    const property = syntax_tree.node_at(tree, member.property).data;
    if (property != .identifier) return false;
    const name = syntax_tree.string_bytes(tree, property.identifier);
    for (names) |each| {
        if (std.mem.eql(u8, each, name)) return true;
    }
    return false;
}

//
// The CommonJS loader's binding in the wrapper, and the loader functions the wrapper calls on it.
//
const loader_binding = "__jsn_loader";
const loader_functions = [_][]const u8{ "finish", "named" };

//
// Whether the top-level item `index` is a piece of the CommonJS wrapper of a plain module: the
// import of the loader, an export of the wrapper's own bindings, or a const declaration of one
// binding given a call of the loader whose arguments are import.meta, an empty require table,
// identifiers, string literals and a module function whose statements are plain.
//
fn is_commonjs_wrapper_item(tree: *const Tree, index: NodeIndex) bool {
    switch (syntax_tree.node_at(tree, index).data) {
        .import_declaration => |import| {
            const source = syntax_tree.node_at(tree, import.source).data;
            if (source != .string_literal) return false;
            return std.mem.eql(u8, syntax_tree.string_bytes(tree, source.string_literal), commonjs.loader_specifier);
        },
        .export_named_declaration => |exported| return exported.declaration == null and exported.source == null,
        .variable_declaration => |declaration| {
            if (declaration.kind != .@"const") return false;
            const declarators = syntax_tree.node_list_items(tree, declaration.declarations);
            if (declarators.len != 1) return false;
            const declarator = syntax_tree.node_at(tree, declarators[0]).data;
            if (declarator != .variable_declarator) return false;
            if (syntax_tree.node_at(tree, declarator.variable_declarator.id).data != .identifier) return false;
            const init = declarator.variable_declarator.init orelse return false;
            const value = syntax_tree.node_at(tree, init).data;
            if (value != .call_expression or value.call_expression.is_optional) return false;
            const callee = syntax_tree.node_at(tree, value.call_expression.callee).data;
            const calls_loader = (callee == .identifier and
                std.mem.eql(u8, syntax_tree.string_bytes(tree, callee.identifier), loader_binding)) or
                is_static_member(tree, value.call_expression.callee, loader_binding, &loader_functions);
            if (!calls_loader) return false;
            for (syntax_tree.node_list_items(tree, value.call_expression.arguments)) |argument| {
                switch (syntax_tree.node_at(tree, argument).data) {
                    .meta_property, .identifier, .string_literal => {},
                    // The require table, `(__jsn_specifier) => { return -2; }` for a module that
                    // requires nothing (commonjs.zig's __write_require_table): one requiring a
                    // module has a switch before the return.
                    .arrow_function_expression => |arrow| {
                        const body = syntax_tree.node_at(tree, arrow.body).data;
                        if (body != .block_statement or body.block_statement.count != 1) return false;
                        const only = syntax_tree.node_list_items(tree, body.block_statement)[0];
                        if (syntax_tree.node_at(tree, only).data != .return_statement) return false;
                    },
                    .function_expression => |function| {
                        const body = syntax_tree.node_at(tree, function.body).data;
                        if (body != .block_statement) return false;
                        for (syntax_tree.node_list_items(tree, body.block_statement)) |statement| {
                            if (!is_plain_statement(tree, statement)) return false;
                        }
                    },
                    else => return false,
                }
            }
            return true;
        },
        else => return false,
    }
}

//
// Whether a string literal's text holds no `%`, so the console can take no format directive from
// it. The text is the literal's value or its source; either holds a `%` when the value does, or
// a `\` before an escape that could make one, which counts too.
//
fn is_plain_text(tree: *const Tree, text: syntax_tree.StringReference) bool {
    const bytes = syntax_tree.string_bytes(tree, text);
    return std.mem.indexOfAny(u8, bytes, "%\\") == null;
}

//
// Moves the finished functions, blobs, patches, requests and records of `module` and `records`
// into `lowered`, leaving both empty.
//
fn finish_lowered_module(
    gpa: Allocator,
    module: *ModuleLowering,
    records: *ModuleRecords,
    lowered: *LoweredModule,
) Allocator.Error!void {
    lowered.* = .{
        .functions = &.{},
        .data_blobs = &.{},
        .global_count = module.global_count,
        .import_bindings = &.{},
        .data_patches = &.{},
        .instantiate_info = 0,
        .body_info = 0,
        .has_top_level_await = module.analysis.has_top_level_await,
        .namespace_global = module.analysis.namespace_global,
        .requested_modules = &.{},
        .local_exports = &.{},
        .indirect_exports = &.{},
        .star_exports = &.{},
        .global_modules = module.global_modules,
        .uses_global_object = module.uses_global_object,
        .uses_computed_keys = module.uses_computed_keys,
        .keys_from_array_iteration = module.keys_from_array_iteration,
        .prototype_members = module.prototype_members,
        .uses_dynamic_import = module.uses_dynamic_import,
    };
    errdefer free_lowered_module(gpa, lowered);
    lowered.global_names = try copy_global_names(gpa, module.global_names.keys());
    lowered.string_names = try copy_global_names(gpa, module.string_names.keys());
    lowered.key_prefixes = try copy_global_names(gpa, module.key_prefixes.keys());
    lowered.functions = try module.functions.toOwnedSlice(gpa);
    lowered.data_blobs = try module.data_blobs.toOwnedSlice(gpa);
    lowered.import_bindings = try records.import_bindings.toOwnedSlice(gpa);
    lowered.data_patches = try module.data_patches.toOwnedSlice(gpa);
    lowered.requested_modules = try module.requests.toOwnedSlice(gpa);
    lowered.local_exports = try records.local_exports.toOwnedSlice(gpa);
    lowered.indirect_exports = try records.indirect_exports.toOwnedSlice(gpa);
    lowered.star_exports = try records.star_exports.toOwnedSlice(gpa);
    if (may_read_standard_input(module, lowered)) {
        lowered.global_modules |= node_modules.standard_input_mask;
    }
    assert(module.functions.items.len == 0);
}

//
// The methods that read every property of the object they get.
//
const property_readers = [_][]const u8{ "assign", "entries", "values" };

//
// Whether a module may read process.stdin: it names stdin as a property or an import, begins a
// key that could be that name, or holds the process and reads properties by keys it works out or
// every property of an object.
//
fn may_read_standard_input(module: *const ModuleLowering, lowered: *const LoweredModule) bool {
    for (node_modules.standard_input_names) |name| {
        for (lowered.string_names) |text| {
            if (std.mem.eql(u8, text, name)) return true;
        }
        for (lowered.key_prefixes) |prefix| {
            if (std.mem.startsWith(u8, name, prefix)) return true;
        }
        for (lowered.import_bindings) |binding| {
            if (std.mem.eql(u8, binding.import_name orelse continue, name)) return true;
        }
        for (lowered.indirect_exports) |exported| {
            if (std.mem.eql(u8, exported.import_name orelse continue, name)) return true;
        }
    }
    var holds_process = lowered.global_modules & node_modules.global_module_mask("process") != 0;
    for (lowered.requested_modules) |request| {
        holds_process = holds_process or std.mem.eql(u8, request.specifier, "process") or std.mem.eql(u8, request.specifier, "node:process");
    }
    if (!holds_process) return false;
    if (lowered.uses_computed_keys or module.copies_properties) return true;
    for (property_readers) |reader| {
        for (lowered.string_names) |text| {
            if (std.mem.eql(u8, text, reader)) return true;
        }
    }
    return false;
}

//
// Returns the text of a module export or import name: an Identifier or a string Literal.
//
pub fn module_name_text(tree: *const Tree, node: NodeIndex) []const u8 {
    const data = syntax_tree.node_at(tree, node).data;
    switch (data) {
        .identifier => |text| return syntax_tree.string_bytes(tree, text),
        .string_literal => |text| return syntax_tree.string_bytes(tree, text),
        else => unreachable,
    }
}

//
// Adds the request of the module specifier string Literal `source` with the import attributes
// `attributes`, static, and returns its index.
//
pub fn add_static_request(
    gpa: Allocator,
    module: *ModuleLowering,
    source: NodeIndex,
    attributes: syntax_tree.NodeList,
) Allocator.Error!u32 {
    const node = syntax_tree.node_at(module.tree, source);
    const specifier = syntax_tree.string_bytes(module.tree, node.data.string_literal);
    const request_attributes = try syntax_tree.request_attributes(gpa, module.tree, attributes);
    defer gpa.free(request_attributes);
    return lower_context.add_attributed_request(
        gpa,
        module,
        specifier,
        request_attributes,
        node.location,
        true,
    );
}

//
// Adds the requests, import bindings and exports of the top-level item `item` to `records`, as
// ECMA-262's ParseModule gathers ImportEntries and ExportEntries.
//
pub fn gather_records(
    gpa: Allocator,
    module: *ModuleLowering,
    item: NodeIndex,
    records: *ModuleRecords,
) Allocator.Error!void {
    const tree = module.tree;
    const node = syntax_tree.node_at(tree, item);
    switch (node.data) {
        .import_declaration => |fields| {
            const request = try add_static_request(gpa, module, fields.source, fields.attributes);
            for (syntax_tree.node_list_items(tree, fields.specifiers)) |specifier| {
                if (fields.is_source_phase) {
                    try gather_source_import(gpa, module, specifier, request, records);
                } else {
                    try gather_import(gpa, module, specifier, request, records);
                }
            }
        },
        .export_named_declaration => |fields| {
            if (fields.declaration) |declaration| {
                try gather_declaration_exports(gpa, module, declaration, records);
                return;
            }
            var request: ?u32 = null;
            if (fields.source) |source| {
                request = try add_static_request(gpa, module, source, fields.attributes);
            }
            for (syntax_tree.node_list_items(tree, fields.specifiers)) |specifier| {
                try gather_export_specifier(gpa, module, specifier, request, records);
            }
        },
        .export_all_declaration => |fields| {
            const request = try add_static_request(gpa, module, fields.source, fields.attributes);
            if (fields.exported) |exported| {
                try add_indirect_export(
                    gpa,
                    records,
                    module_name_text(tree, exported),
                    request,
                    null,
                    node.location,
                );
            } else {
                try records.star_exports.append(gpa, .{
                    .request = request,
                    .location = node.location,
                });
            }
        },
        .export_default_declaration => |inner| {
            var binding = module.analysis.node_map[item];
            if (binding == no_index) {
                const inner_data = syntax_tree.node_at(tree, inner).data;
                switch (inner_data) {
                    .function_declaration => |function| {
                        binding = module.analysis.node_map[function.id.?];
                    },
                    .class_declaration => |class| binding = module.analysis.node_map[class.id.?],
                    else => unreachable,
                }
            }
            try add_local_export(gpa, module, records, "default", binding, node.location);
        },
        else => {},
    }
}

//
// Adds the import binding of the import specifier `specifier` of request `request`.
//
pub fn gather_import(
    gpa: Allocator,
    module: *ModuleLowering,
    specifier: NodeIndex,
    request: u32,
    records: *ModuleRecords,
) Allocator.Error!void {
    const tree = module.tree;
    const node = syntax_tree.node_at(tree, specifier);
    var name: ?[]const u8 = null;
    switch (node.data) {
        .import_specifier => |fields| name = module_name_text(tree, fields.imported),
        .import_default_specifier => name = "default",
        .import_namespace_specifier => {},
        else => unreachable,
    }
    try records.import_bindings.ensureUnusedCapacity(gpa, 1);
    var copy: ?[]u8 = null;
    if (name) |text| {
        copy = try gpa.dupe(u8, text);
    }
    records.import_bindings.appendAssumeCapacity(.{
        .request = request,
        .import_name = copy,
        .location = node.location,
    });
}

//
// Adds the import binding of a source phase import, `import source name from "m"`, whose one
// specifier, `specifier`, binds the source object of request `request`. The module linker refuses
// it, since no module jsn compiles has a source object, as node refuses it for a JavaScript
// module.
//
pub fn gather_source_import(
    gpa: Allocator,
    module: *ModuleLowering,
    specifier: NodeIndex,
    request: u32,
    records: *ModuleRecords,
) Allocator.Error!void {
    const node = syntax_tree.node_at(module.tree, specifier);
    assert(node.data == .import_default_specifier);
    try records.import_bindings.append(gpa, .{
        .request = request,
        .import_name = null,
        .location = node.location,
        .is_source_phase = true,
    });
}

//
// Adds the local export of `binding`, a module binding, under `name`.
//
pub fn add_local_export(
    gpa: Allocator,
    module: *const ModuleLowering,
    records: *ModuleRecords,
    name: []const u8,
    binding: u32,
    location: SourceLocation,
) Allocator.Error!void {
    const global = module.analysis.bindings.items[binding].global;
    assert(global != no_index);
    try records.local_exports.ensureUnusedCapacity(gpa, 1);
    const copy = try gpa.dupe(u8, name);
    records.local_exports.appendAssumeCapacity(.{
        .export_name = copy,
        .global = global,
        .location = location,
    });
}

//
// Adds the indirect export of `import_name` (null for the namespace) of request `request` under
// `name`.
//
pub fn add_indirect_export(
    gpa: Allocator,
    records: *ModuleRecords,
    name: []const u8,
    request: u32,
    import_name: ?[]const u8,
    location: SourceLocation,
) Allocator.Error!void {
    try records.indirect_exports.ensureUnusedCapacity(gpa, 1);
    const name_copy = try gpa.dupe(u8, name);
    errdefer gpa.free(name_copy);
    var import_copy: ?[]u8 = null;
    if (import_name) |text| {
        import_copy = try gpa.dupe(u8, text);
    }
    records.indirect_exports.appendAssumeCapacity(.{
        .export_name = name_copy,
        .request = request,
        .import_name = import_copy,
        .location = location,
    });
}

//
// Adds the export of one `export { local as exported }` specifier: from request `request` when
// the export has `from`, else of the module binding `local` names, which for an imported binding
// re-exports what the import names.
//
pub fn gather_export_specifier(
    gpa: Allocator,
    module: *ModuleLowering,
    specifier: NodeIndex,
    request: ?u32,
    records: *ModuleRecords,
) Allocator.Error!void {
    const tree = module.tree;
    const node = syntax_tree.node_at(tree, specifier);
    const fields = node.data.export_specifier;
    const exported = module_name_text(tree, fields.exported);
    if (request) |index| {
        const local = module_name_text(tree, fields.local);
        try add_indirect_export(gpa, records, exported, index, local, node.location);
        return;
    }
    const binding = module.analysis.node_map[fields.local];
    assert(binding != no_index);
    const record = &module.analysis.bindings.items[binding];
    if (record.kind == .import_binding) {
        const import = records.import_bindings.items[record.global];
        if (import.import_name) |import_name| {
            try add_indirect_export(
                gpa,
                records,
                exported,
                import.request,
                import_name,
                node.location,
            );
            return;
        }
    }
    try add_local_export(gpa, module, records, exported, binding, node.location);
}

//
// Adds a local export for every name the exported declaration `declaration` binds.
//
pub fn gather_declaration_exports(
    gpa: Allocator,
    module: *ModuleLowering,
    declaration: NodeIndex,
    records: *ModuleRecords,
) Allocator.Error!void {
    const tree = module.tree;
    const node = syntax_tree.node_at(tree, declaration);
    switch (node.data) {
        .variable_declaration => |fields| {
            for (syntax_tree.node_list_items(tree, fields.declarations)) |declarator| {
                const target = syntax_tree.node_at(tree, declarator).data.variable_declarator.id;
                try gather_pattern_exports(gpa, module, target, records);
            }
        },
        .function_declaration => |function| try gather_pattern_exports(
            gpa,
            module,
            function.id.?,
            records,
        ),
        .class_declaration => |class| try gather_pattern_exports(gpa, module, class.id.?, records),
        else => unreachable,
    }
}

//
// Adds a local export for every name the binding pattern `pattern` binds, under its own name.
//
pub fn gather_pattern_exports(
    gpa: Allocator,
    module: *ModuleLowering,
    pattern: NodeIndex,
    records: *ModuleRecords,
) Allocator.Error!void {
    try stack_guard.check(syntax_tree.node_at(module.tree, pattern).location);
    const tree = module.tree;
    const node = syntax_tree.node_at(tree, pattern);
    switch (node.data) {
        .identifier => |text| {
            const binding = module.analysis.node_map[pattern];
            const name = syntax_tree.string_bytes(tree, text);
            try add_local_export(gpa, module, records, name, binding, node.location);
        },
        .object_pattern => |properties| {
            for (syntax_tree.node_list_items(tree, properties)) |property| {
                const entry = syntax_tree.node_at(tree, property).data;
                switch (entry) {
                    .property => |fields| try gather_pattern_exports(
                        gpa,
                        module,
                        fields.value,
                        records,
                    ),
                    .rest_element => |target| try gather_pattern_exports(
                        gpa,
                        module,
                        target,
                        records,
                    ),
                    else => unreachable,
                }
            }
        },
        .array_pattern => |elements| {
            for (syntax_tree.node_list_items(tree, elements)) |element| {
                try gather_pattern_exports(gpa, module, element, records);
            }
        },
        .rest_element => |target| try gather_pattern_exports(gpa, module, target, records),
        .assignment_pattern => |fields| try gather_pattern_exports(
            gpa,
            module,
            fields.left,
            records,
        ),
        .array_hole => {},
        else => unreachable,
    }
}

//
// Compiles the module's instantiate function when `is_instantiate`, else its body function, and
// returns the blob of its FunctionInfo record. The instantiate function gives each of the
// module's own cells its first value, creates the hoisted functions and fills the namespace cell;
// the body runs the items.
//
pub fn compile_module_function(
    gpa: Allocator,
    module: *ModuleLowering,
    items: []const NodeIndex,
    is_instantiate: bool,
) Allocator.Error!ir.DataId {
    var kind: lower_context.FunctionKind = .normal;
    if (!is_instantiate) {
        kind = .module_body;
        if (module.analysis.has_top_level_await) {
            kind = .async_module_body;
        }
    }
    const id = try lower_context.reserve_function(gpa, module);
    var function: FunctionLowering = undefined;
    lower_context.init_function_lowering(&function, module, 0, kind);
    defer lower_context.deinit_function_lowering(gpa, &function);
    var is_built = false;
    errdefer if (!is_built) lower_builder.deinit_builder(gpa, &function.builder);

    if (is_instantiate) {
        try emit_module_instantiation(gpa, &function);
    } else {
        try lower_statements.lower_statement_items(gpa, &function, items);
    }
    const result = lower_context.new_slot(&function);
    try lower_context.constant(gpa, &function, result, values.undefined_value);
    try lower_functions.emit_function_return(gpa, &function, result);
    try lower_context.finish_function(gpa, &function, id);
    is_built = true;
    return lower_context.function_info_blob(gpa, module, id, kind, lower_context.function_flags.is_strict, 0, "");
}

//
// Appends the body of the instantiate function: EMPTY in each lexical cell, UNDEFINED in each var
// cell, the module's namespace object in its namespace cell, then the hoisted functions.
//
pub fn emit_module_instantiation(gpa: Allocator, function: *FunctionLowering) Allocator.Error!void {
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
            // EMPTY is never read as a value, and undefined as a key names `undefined`, which
            // names no method, so neither stops a binding from holding only numbers.
            .let_binding, .const_binding, .class_binding, .default_export => {
                try lower_context.expect_numeric_store(gpa, function.module, null, false, null);
                try lower_context.initialize_binding(gpa, function, binding, empty);
            },
            .var_binding => {
                try lower_context.expect_numeric_store(gpa, function.module, null, false, null);
                try lower_context.initialize_binding(gpa, function, binding, undefined_slot);
            },
            else => {},
        }
        binding = record.next_in_scope;
    }
    const index = lower_context.new_slot(function);
    const namespace = lower_context.new_slot(function);
    const data = try lower_context.module_index_blob(gpa, function.module);
    try lower_context.load_blob_word(gpa, function, index, data);
    try lower_context.call(gpa, function, namespace, "jsn_module_namespace", &.{index});
    try lower_context.load_global_address(
        gpa,
        function,
        index,
        function.module.analysis.namespace_global,
    );
    try lower_builder.emit_store_field(gpa, &function.builder, index, 0, namespace);
    try lower_statements.instantiate_functions(gpa, function, 0);
    lower_context.release_slots(function, mark);
}

test {
    _ = @import("lower-module.test.zig");
}
