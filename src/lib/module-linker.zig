//
// Links the modules of a program to one another on the calling thread, once every module has been
// lowered: it gives each module a base for its function, data and global ids, resolves every
// import and re-export through the exports of the modules it requests, as ECMA-262's
// ResolveExport and GetExportedNames do, and lists the names each module's namespace object has.
// A name that resolves to no binding, or to two different bindings through `export *`, is the
// SyntaxError the specification throws when it links the module graph, so it is a compile error
// at the import or export that names it.
//
// Modules are checked in the order the specification initializes their environments: a depth
// first walk of the static imports from the entry module, each module after the modules it
// requests, then every module only `import()` reaches, in load order.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const ir = @import("ir.zig");
const lower_module = @import("lower-module.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const LoweredModule = lower_module.LoweredModule;
const Diagnostic = diagnostic_module.Diagnostic;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const SourceLocation = diagnostic_module.SourceLocation;

//
// The message of an import or export of a name the requested module does not export, or whose
// re-exports lead back to themselves.
//
pub const missing_export_message = "The requested module does not provide an export with " ++
    "this name.";

//
// The message of an import or export of a name the requested module exports from more than one
// module through `export *`.
//
pub const ambiguous_export_message = "The requested module provides this name through more " ++
    "than one `export *`, so it is ambiguous.";

//
// The message of a source phase import, `import source name from "m"`, of any module: node's
// ERR_SOURCE_PHASE_NOT_DEFINED, since a JavaScript module has no source object, and jsn compiles
// every module it loads, JSON and CommonJS included, as one.
//
pub const source_phase_message = "Source phase import object is not defined for this module.";

//
// The local id that stands for a module's namespace object in a Binding, where a local id names a
// module's own binding.
//
pub const namespace_local: ir.GlobalId = std.math.maxInt(ir.GlobalId);

//
// One module as link_modules reads it, in load order.
//
pub const ModuleInput = struct {
    //
    // The lowered module, which link_modules only reads.
    //
    lowered: *const LoweredModule,

    //
    // The index in load order of the module each entry of lowered.requested_modules names.
    //
    request_modules: []const u32,
};

//
// What an exported name of a module's namespace object holds.
//
pub const ExportKind = enum(u8) {
    //
    // A binding, whose value is in a program global cell.
    //
    binding,

    //
    // A module's namespace object (`export * as ns from "m"`).
    //
    namespace,
};

//
// One name of a module's namespace object, resolved to what holds its value.
//
pub const ResolvedExport = struct {
    //
    // The exported name, borrowed from the lowered module that exports it.
    //
    name: []const u8,

    //
    // Whether the name holds a binding or a namespace object.
    //
    kind: ExportKind,

    //
    // The module whose binding or namespace object the name holds.
    //
    module: u32,

    //
    // The program global cell that holds the binding's value, or for a namespace, the namespace
    // cell of `module`.
    //
    global: ir.GlobalId,
};

//
// A binding the specification's ResolveExport finds: a module's own binding, or its namespace
// object when local is namespace_local.
//
pub const Binding = struct {
    //
    // The module that holds the binding.
    //
    module: u32,

    //
    // The module-local global id of the binding, or namespace_local.
    //
    local: ir.GlobalId,
};

//
// What ResolveExport returns for a name.
//
pub const Resolution = union(enum) {
    //
    // No binding: the name is not exported, or its re-exports lead back to themselves.
    //
    not_found,

    //
    // `export *` provides the name from two different bindings.
    //
    ambiguous,

    //
    // The binding the name resolves to.
    //
    binding: Binding,
};

//
// The program-wide ids link_modules works out for every module, in load order. The caller frees
// them with free_module_link.
//
pub const ModuleLink = struct {
    //
    // The program id of each module's first function, then the number of functions in the
    // program.
    //
    function_bases: []u32,

    //
    // The program id of each module's first data blob, then the number of data blobs.
    //
    data_bases: []u32,

    //
    // The program global id of each module's first own cell, then the number of cells.
    //
    global_bases: []u32,

    //
    // Where each module's import cells start in import_globals, then their total.
    //
    import_starts: []u32,

    //
    // The program global cell each import binding of each module resolves to.
    //
    import_globals: []ir.GlobalId,

    //
    // Where each module's names start in exports, then their total.
    //
    export_starts: []u32,

    //
    // The names of each module's namespace object, sorted by their UTF-16 code units as the
    // specification sorts them.
    //
    exports: []ResolvedExport,
};

//
// A module and a name ResolveExport has started to resolve, so a re-export that leads back to it
// resolves to nothing instead of looping.
//
pub const ResolveEntry = struct {
    //
    // The module.
    //
    module: u32,

    //
    // The name.
    //
    name: []const u8,
};

//
// What the ResolveExport and GetExportedNames helpers read and the set of names they have started
// to resolve.
//
pub const ResolveState = struct {
    //
    // The modules of the program.
    //
    modules: []const ModuleInput,

    //
    // The specification's resolveSet.
    //
    resolve_set: std.ArrayList(ResolveEntry),
};

//
// Links `modules`, the program in load order with the entry module first, into `link`, which the
// caller frees with free_module_link. On a name that does not resolve it points
// `module_diagnostic` at the import or export that names it and returns error.InvalidProgram.
//
pub fn link_modules(
    gpa: Allocator,
    modules: []const ModuleInput,
    link: *ModuleLink,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || diagnostic_module.ProgramError)!void {
    assert(modules.len >= 1);
    assert(modules.len < std.math.maxInt(u32));

    link.* = .{
        .function_bases = &.{},
        .data_bases = &.{},
        .global_bases = &.{},
        .import_starts = &.{},
        .import_globals = &.{},
        .export_starts = &.{},
        .exports = &.{},
    };
    errdefer free_module_link(gpa, link);

    try __link_modules_bases(gpa, modules, link);

    var state: ResolveState = .{
        .modules = modules,
        .resolve_set = .empty,
    };
    defer state.resolve_set.deinit(gpa);

    const order = try __link_modules_order(gpa, modules);
    defer gpa.free(order);

    for (modules, 0..) |module, module_index| {
        __link_modules_namespace_imports(link, modules, @intCast(module_index), module);
    }
    for (order) |module_index| {
        try __link_modules_check(gpa, &state, link, module_index, module_diagnostic);
    }
    try __link_modules_exports(gpa, &state, link);
    assert(link.export_starts.len == modules.len + 1);
}

//
// Checks every module of `modules` as link_modules does, without stopping at the first error, and
// sets each entry of `link_errors` to the first link error in that module, or null when every
// name it imports or re-exports resolves. The compiler reads them to find the modules only
// `import()` reaches that cannot be linked.
//
pub fn find_link_errors(
    gpa: Allocator,
    modules: []const ModuleInput,
    link_errors: []?Diagnostic,
) Allocator.Error!void {
    assert(modules.len >= 1);
    assert(link_errors.len == modules.len);

    var link: ModuleLink = .{
        .function_bases = &.{},
        .data_bases = &.{},
        .global_bases = &.{},
        .import_starts = &.{},
        .import_globals = &.{},
        .export_starts = &.{},
        .exports = &.{},
    };
    defer free_module_link(gpa, &link);
    try __link_modules_bases(gpa, modules, &link);

    var state: ResolveState = .{
        .modules = modules,
        .resolve_set = .empty,
    };
    defer state.resolve_set.deinit(gpa);

    for (modules, 0..) |module, module_index| {
        __link_modules_namespace_imports(&link, modules, @intCast(module_index), module);
    }
    for (link_errors, 0..) |*link_error, module_index| {
        link_error.* = null;
        var module_diagnostic: ModuleDiagnostic = undefined;
        __link_modules_check(gpa, &state, &link, @intCast(module_index), &module_diagnostic) catch |err| {
            switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidProgram => {
                    assert(module_diagnostic.module_index == module_index);
                    link_error.* = module_diagnostic.diagnostic;
                },
            }
        };
    }
}

//
// Frees what link_modules allocated in `link`.
//
pub fn free_module_link(gpa: Allocator, link: *ModuleLink) void {
    assert(link.import_starts.len == 0 or link.import_starts.len == link.function_bases.len);

    gpa.free(link.function_bases);
    gpa.free(link.data_bases);
    gpa.free(link.global_bases);
    gpa.free(link.import_starts);
    gpa.free(link.import_globals);
    gpa.free(link.export_starts);
    gpa.free(link.exports);
    link.* = undefined;
}

//
// Returns the program function id of the module-local function `local` of module
// `module_index`.
//
pub fn program_function(link: *const ModuleLink, module_index: u32, local: ir.FunctionId) u32 {
    const id = link.function_bases[module_index] + local;
    assert(id < link.function_bases[module_index + 1]);
    assert(id >= link.function_bases[module_index]);
    return id;
}

//
// Returns the program data id of the module-local blob `local` of module `module_index`.
//
pub fn program_data(link: *const ModuleLink, module_index: u32, local: ir.DataId) u32 {
    const id = link.data_bases[module_index] + local;
    assert(id < link.data_bases[module_index + 1]);
    assert(id >= link.data_bases[module_index]);
    return id;
}

//
// Returns the program global cell of the module-local global id `local` of module
// `module_index`: the cell its import resolves to for an import placeholder, or one of the
// module's own cells.
//
pub fn program_global(link: *const ModuleLink, module_index: u32, local: ir.GlobalId) u32 {
    const import_start = link.import_starts[module_index];
    const import_count = link.import_starts[module_index + 1] - import_start;
    if (local < import_count) {
        return link.import_globals[import_start + local];
    }
    const id = link.global_bases[module_index] + (local - import_count);
    assert(id < link.global_bases[module_index + 1]);
    return id;
}

//
// Returns the load order index a DataPatch of module `module_index` writes: the module's own, or
// that of the module one of its requests names.
//
pub fn patch_module_index(
    modules: []const ModuleInput,
    module_index: u32,
    patch: lower_module.PatchModule,
) u32 {
    assert(module_index < modules.len);

    switch (patch) {
        .own => {
            return module_index;
        },
        .request => |request| {
            const target = modules[module_index].request_modules[request];
            assert(target < modules.len);
            return target;
        },
    }
}

//
// Returns the names of module `module_index`'s namespace object.
//
pub fn module_exports(link: *const ModuleLink, module_index: u32) []const ResolvedExport {
    const start = link.export_starts[module_index];
    const end = link.export_starts[module_index + 1];
    assert(start <= end);
    return link.exports[start..end];
}

//
// Gives every module its bases and counts its import bindings, so link_modules can map every
// module-local id.
//
pub fn __link_modules_bases(
    gpa: Allocator,
    modules: []const ModuleInput,
    link: *ModuleLink,
) Allocator.Error!void {
    assert(link.function_bases.len == 0);

    const count = modules.len + 1;
    link.function_bases = try gpa.alloc(u32, count);
    link.data_bases = try gpa.alloc(u32, count);
    link.global_bases = try gpa.alloc(u32, count);
    link.import_starts = try gpa.alloc(u32, count);
    var function_base: u32 = 0;
    var data_base: u32 = 0;
    var global_base: u32 = 0;
    var import_start: u32 = 0;
    for (modules, 0..) |module, module_index| {
        const lowered = module.lowered;
        const import_count: u32 = @intCast(lowered.import_bindings.len);
        assert(lowered.global_count >= import_count);
        assert(module.request_modules.len == lowered.requested_modules.len);
        link.function_bases[module_index] = function_base;
        link.data_bases[module_index] = data_base;
        link.global_bases[module_index] = global_base;
        link.import_starts[module_index] = import_start;
        function_base += @intCast(lowered.functions.len);
        data_base += @intCast(lowered.data_blobs.len);
        global_base += lowered.global_count - import_count;
        import_start += import_count;
    }
    link.function_bases[modules.len] = function_base;
    link.data_bases[modules.len] = data_base;
    link.global_bases[modules.len] = global_base;
    link.import_starts[modules.len] = import_start;
    link.import_globals = try gpa.alloc(ir.GlobalId, import_start);
    @memset(link.import_globals, std.math.maxInt(ir.GlobalId));
}

//
// Returns the modules in the order link_modules checks them: a depth-first walk of the static
// requests from the entry module, each module after the ones it requests, then every module the
// walk does not reach, in load order. The caller owns the list.
//
pub fn __link_modules_order(gpa: Allocator, modules: []const ModuleInput) Allocator.Error![]u32 {
    assert(modules.len >= 1);

    const is_visited = try gpa.alloc(bool, modules.len);
    defer gpa.free(is_visited);
    @memset(is_visited, false);

    var order: std.ArrayList(u32) = try .initCapacity(gpa, modules.len);
    errdefer order.deinit(gpa);

    //
    // Each stack entry is a module and the index of the next request to walk.
    //
    const Frame = struct {
        module: u32,
        next_request: u32,
    };
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(gpa);

    try stack.append(gpa, .{
        .module = 0,
        .next_request = 0,
    });
    is_visited[0] = true;
    while (stack.items.len > 0) {
        const frame = &stack.items[stack.items.len - 1];
        const module = modules[frame.module];
        const requests = module.lowered.requested_modules;
        if (frame.next_request == requests.len) {
            order.appendAssumeCapacity(frame.module);
            _ = stack.pop();
            continue;
        }
        const request = frame.next_request;
        frame.next_request += 1;
        const target = module.request_modules[request];
        if (!requests[request].is_static or is_visited[target]) {
            continue;
        }
        is_visited[target] = true;
        try stack.append(gpa, .{
            .module = target,
            .next_request = 0,
        });
    }
    for (is_visited, 0..) |visited, module_index| {
        if (!visited) {
            order.appendAssumeCapacity(@intCast(module_index));
        }
    }
    assert(order.items.len == modules.len);
    return order.toOwnedSlice(gpa);
}

//
// Points each `import * as ns` of module `module_index` at the namespace cell of the module it
// requests, before any name is resolved, because a module may re-export such a binding.
//
pub fn __link_modules_namespace_imports(
    link: *ModuleLink,
    modules: []const ModuleInput,
    module_index: u32,
    module: ModuleInput,
) void {
    assert(module_index < modules.len);

    const import_start = link.import_starts[module_index];
    for (module.lowered.import_bindings, 0..) |binding, index| {
        if (binding.import_name == null and !binding.is_source_phase) {
            const target = module.request_modules[binding.request];
            const namespace_local_id = modules[target].lowered.namespace_global;
            link.import_globals[import_start + index] =
                program_global(link, target, namespace_local_id);
        }
    }
    assert(link.import_starts[module_index + 1] >= import_start);
}

//
// Checks module `module_index` as the specification's InitializeEnvironment does: every indirect
// export must resolve, then every named import, whose program cell it records.
//
pub fn __link_modules_check(
    gpa: Allocator,
    state: *ResolveState,
    link: *ModuleLink,
    module_index: u32,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || diagnostic_module.ProgramError)!void {
    const module = state.modules[module_index];
    assert(module.request_modules.len == module.lowered.requested_modules.len);

    //
    // V8 asks for each source phase import's object when it resolves the module's requests,
    // before it resolves any name, so a source phase import is checked first.
    //
    for (module.lowered.import_bindings) |binding| {
        if (binding.is_source_phase) {
            module_diagnostic.* = .{
                .module_index = module_index,
                .diagnostic = .{
                    .location = binding.location,
                    .message = source_phase_message,
                },
            };
            return error.InvalidProgram;
        }
    }
    for (module.lowered.indirect_exports) |entry| {
        state.resolve_set.clearRetainingCapacity();
        const resolution = try resolve_export(gpa, state, module_index, entry.export_name);
        try __link_modules_check_resolution(
            resolution,
            module_index,
            entry.location,
            module_diagnostic,
        );
    }
    const import_start = link.import_starts[module_index];
    for (module.lowered.import_bindings, 0..) |binding, index| {
        const name = binding.import_name orelse continue;
        const target = module.request_modules[binding.request];
        state.resolve_set.clearRetainingCapacity();
        const resolution = try resolve_export(gpa, state, target, name);
        try __link_modules_check_resolution(
            resolution,
            module_index,
            binding.location,
            module_diagnostic,
        );
        link.import_globals[import_start + index] =
            binding_global(link, state.modules, resolution.binding);
    }
}

//
// Returns when `resolution` is a binding, and otherwise points `module_diagnostic` at `location`
// in module `module_index` and returns error.InvalidProgram.
//
pub fn __link_modules_check_resolution(
    resolution: Resolution,
    module_index: u32,
    location: SourceLocation,
    module_diagnostic: *ModuleDiagnostic,
) diagnostic_module.ProgramError!void {
    assert(location.line >= 1);

    var message: []const u8 = missing_export_message;
    switch (resolution) {
        .binding => {
            return;
        },
        .not_found => {},
        .ambiguous => {
            message = ambiguous_export_message;
        },
    }
    module_diagnostic.* = .{
        .module_index = module_index,
        .diagnostic = .{
            .location = location,
            .message = message,
        },
    };
    return error.InvalidProgram;
}

//
// Returns the program global cell that holds `binding`'s value: the module's namespace cell, or
// the cell its local id maps to. A module's own `export { ns }` of an `import * as ns` maps to the
// requested module's namespace cell, which link_modules records first.
//
pub fn binding_global(link: *const ModuleLink, modules: []const ModuleInput, binding: Binding) u32 {
    var local = binding.local;
    if (local == namespace_local) {
        local = modules[binding.module].lowered.namespace_global;
    }
    const global = program_global(link, binding.module, local);
    assert(global != std.math.maxInt(u32));
    assert(global < link.global_bases[modules.len]);
    return global;
}

//
// The specification's ResolveExport: returns what the name `name` of module `module_index`
// resolves to, through the module's own exports, its indirect exports and its `export *`
// entries. state.resolve_set holds the module-name pairs the current resolution has started.
//
pub fn resolve_export(
    gpa: Allocator,
    state: *ResolveState,
    module_index: u32,
    name: []const u8,
) Allocator.Error!Resolution {
    const module = state.modules[module_index];
    assert(module.request_modules.len == module.lowered.requested_modules.len);

    for (state.resolve_set.items) |entry| {
        if (entry.module == module_index and std.mem.eql(u8, entry.name, name)) {
            return .not_found;
        }
    }
    try state.resolve_set.append(gpa, .{
        .module = module_index,
        .name = name,
    });
    for (module.lowered.local_exports) |entry| {
        if (std.mem.eql(u8, entry.export_name, name)) {
            // `import * as ns from "m"; export { ns }` re-exports m's namespace object, so it
            // resolves to that namespace, as `export * as ns from "m"` does, and two modules that
            // re-export the same namespace through `export *` are not ambiguous.
            if (entry.global < module.lowered.import_bindings.len) {
                const import_binding = module.lowered.import_bindings[entry.global];
                if (import_binding.import_name == null and !import_binding.is_source_phase) {
                    return .{
                        .binding = .{
                            .module = module.request_modules[import_binding.request],
                            .local = namespace_local,
                        },
                    };
                }
            }
            return .{
                .binding = .{
                    .module = module_index,
                    .local = entry.global,
                },
            };
        }
    }
    for (module.lowered.indirect_exports) |entry| {
        if (std.mem.eql(u8, entry.export_name, name)) {
            const target = module.request_modules[entry.request];
            const import_name = entry.import_name orelse return .{
                .binding = .{
                    .module = target,
                    .local = namespace_local,
                },
            };
            return resolve_export(gpa, state, target, import_name);
        }
    }
    if (std.mem.eql(u8, name, "default")) {
        return .not_found;
    }
    var star_resolution: Resolution = .not_found;
    for (module.lowered.star_exports) |entry| {
        const target = module.request_modules[entry.request];
        const resolution = try resolve_export(gpa, state, target, name);
        switch (resolution) {
            .ambiguous => {
                return .ambiguous;
            },
            .not_found => {},
            .binding => |binding| {
                switch (star_resolution) {
                    .binding => |found| {
                        if (found.module != binding.module or found.local != binding.local) {
                            return .ambiguous;
                        }
                    },
                    else => {
                        star_resolution = resolution;
                    },
                }
            },
        }
    }
    return star_resolution;
}

//
// The specification's GetExportedNames: appends to `names` every name module `module_index`
// exports, its own and indirect exports first, then the names its `export *` entries provide but
// `default`, each name once. `seen` holds the names already appended and `star_set` the modules
// already walked, which ends a cycle of `export *`.
//
pub fn exported_names(
    gpa: Allocator,
    modules: []const ModuleInput,
    module_index: u32,
    names: *std.ArrayList([]const u8),
    seen: *std.StringHashMapUnmanaged(void),
    star_set: *std.ArrayList(u32),
) Allocator.Error!void {
    const module = modules[module_index];
    assert(module.request_modules.len == module.lowered.requested_modules.len);

    for (star_set.items) |walked| {
        if (walked == module_index) {
            return;
        }
    }
    try star_set.append(gpa, module_index);
    const is_entry = star_set.items.len == 1;
    for (module.lowered.local_exports) |entry| {
        try __exported_names_add(gpa, names, seen, entry.export_name, is_entry);
    }
    for (module.lowered.indirect_exports) |entry| {
        try __exported_names_add(gpa, names, seen, entry.export_name, is_entry);
    }
    for (module.lowered.star_exports) |entry| {
        const target = module.request_modules[entry.request];
        const star_start = names.items.len;
        try exported_names(gpa, modules, target, names, seen, star_set);
        assert(names.items.len >= star_start);
    }
}

//
// Appends `name` to `names` unless it is already there, or unless it is `default` from an
// `export *` (a module other than the one whose names are asked for).
//
pub fn __exported_names_add(
    gpa: Allocator,
    names: *std.ArrayList([]const u8),
    seen: *std.StringHashMapUnmanaged(void),
    name: []const u8,
    is_entry: bool,
) Allocator.Error!void {
    assert(names.items.len == seen.count());

    if (!is_entry and std.mem.eql(u8, name, "default")) {
        return;
    }
    const entry = try seen.getOrPut(gpa, name);
    if (entry.found_existing) {
        return;
    }
    names.append(gpa, name) catch |err| {
        seen.removeByPtr(entry.key_ptr);
        return err;
    };
}

//
// Lists the names of every module's namespace object, each resolved to what holds its value and
// sorted by UTF-16 code units. A name that resolves to nothing or is ambiguous is left out, as
// the specification's GetModuleNamespace leaves it out.
//
pub fn __link_modules_exports(
    gpa: Allocator,
    state: *ResolveState,
    link: *ModuleLink,
) Allocator.Error!void {
    const modules = state.modules;
    assert(link.export_starts.len == 0);

    var exports: std.ArrayList(ResolvedExport) = .empty;
    defer exports.deinit(gpa);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(gpa);
    var star_set: std.ArrayList(u32) = .empty;
    defer star_set.deinit(gpa);

    const export_starts = try gpa.alloc(u32, modules.len + 1);
    errdefer gpa.free(export_starts);
    for (modules, 0..) |_, module_index| {
        export_starts[module_index] = @intCast(exports.items.len);
        names.clearRetainingCapacity();
        seen.clearRetainingCapacity();
        star_set.clearRetainingCapacity();
        try exported_names(gpa, modules, @intCast(module_index), &names, &seen, &star_set);
        const start = exports.items.len;
        for (names.items) |name| {
            state.resolve_set.clearRetainingCapacity();
            const resolution = try resolve_export(gpa, state, @intCast(module_index), name);
            switch (resolution) {
                .binding => |binding| {
                    var kind: ExportKind = .binding;
                    if (binding.local == namespace_local) {
                        kind = .namespace;
                    }
                    try exports.append(gpa, .{
                        .name = name,
                        .kind = kind,
                        .module = binding.module,
                        .global = binding_global(link, modules, binding),
                    });
                },
                else => {},
            }
        }
        const sorted = exports.items[start..];
        std.mem.sort(ResolvedExport, sorted, {}, __link_modules_exports_is_before);
    }
    export_starts[modules.len] = @intCast(exports.items.len);
    link.exports = try exports.toOwnedSlice(gpa);
    link.export_starts = export_starts;
}

//
// Orders two exports by their names' UTF-16 code units.
//
pub fn __link_modules_exports_is_before(
    context: void,
    left: ResolvedExport,
    right: ResolvedExport,
) bool {
    _ = context;
    assert(left.name.len < std.math.maxInt(u32));
    return is_before_utf16(left.name, right.name);
}

//
// Returns whether the WTF-8 string `left` sorts before `right` by UTF-16 code units, the order of
// the specification's string comparison: a code point above U+FFFF is a pair of surrogates from
// U+D800, so it sorts before U+E000 to U+FFFF, where byte order puts it after them.
//
pub fn is_before_utf16(left: []const u8, right: []const u8) bool {
    var left_index: usize = 0;
    var right_index: usize = 0;
    var left_low: u16 = 0;
    var right_low: u16 = 0;
    while (true) {
        const left_unit = __is_before_utf16_next(left, &left_index, &left_low);
        const right_unit = __is_before_utf16_next(right, &right_index, &right_low);
        if (left_unit == null or right_unit == null) {
            return left_unit == null and right_unit != null;
        }
        if (left_unit.? != right_unit.?) {
            return left_unit.? < right_unit.?;
        }
    }
}

//
// Returns the next UTF-16 code unit of the WTF-8 string `bytes` from `index`, or null at its end.
// `low` holds the low surrogate of a code point above U+FFFF until it is returned.
//
pub fn __is_before_utf16_next(bytes: []const u8, index: *usize, low: *u16) ?u16 {
    assert(index.* <= bytes.len);

    if (low.* != 0) {
        const unit = low.*;
        low.* = 0;
        return unit;
    }
    if (index.* == bytes.len) {
        return null;
    }
    const first = bytes[index.*];
    var length: usize = 1;
    var code_point: u21 = first;
    if (first >= 0xF0) {
        length = 4;
        code_point = first & 0x07;
    } else if (first >= 0xE0) {
        length = 3;
        code_point = first & 0x0F;
    } else if (first >= 0xC0) {
        length = 2;
        code_point = first & 0x1F;
    }
    var position: usize = 1;
    while (position < length and index.* + position < bytes.len) : (position += 1) {
        code_point = (code_point << 6) | (bytes[index.* + position] & 0x3F);
    }
    index.* += position;
    if (code_point > 0xFFFF) {
        const offset = code_point - 0x10000;
        low.* = @intCast(0xDC00 + (offset & 0x3FF));
        return @intCast(0xD800 + (offset >> 10));
    }
    return @intCast(code_point);
}

test {
    _ = @import("module-linker.test.zig");
}
