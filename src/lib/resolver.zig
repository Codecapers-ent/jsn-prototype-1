//
// Resolves every call in a loaded program to the function it names, checking the rules of
// docs/language.md about names: each module's set of names, imports of exported functions only,
// and calls to names in the set. The code generator reads its result.
//

const std = @import("std");
const ast = @import("ast.zig");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const SourceLocation = diagnostic_module.SourceLocation;
const ProgramError = diagnostic_module.ProgramError;

//
// Every call of the program pointed at the function it runs, so the code generator can write
// each call's target address. A function is numbered by its place among all functions of all
// modules: the modules in load order, then the functions of each in declaration order.
//
pub const Resolution = struct {
    //
    // The number of the function each function call statement runs, one per statement in the
    // order the code generator writes them: the modules in load order, the functions of each in
    // declaration order and the statements of each in source order. The caller owns this slice
    // and frees it once the code generator is done.
    //
    call_targets: []const u32,

    //
    // The number of the function the entry call runs.
    //
    entry_function_index: u32,
};

//
// What a name in a module's set of names stands for, so a call or an import of the name can be
// pointed at a function.
//
pub const NameBinding = struct {
    //
    // The number of the function the name runs, in the numbering Resolution describes.
    //
    function_index: u32,

    //
    // Where the name came from, so an import from another module can tell an exported function
    // from a private function and from a name the other module itself imports.
    //
    origin: Origin,

    //
    // Every way a name enters a module's set of names.
    //
    pub const Origin = enum {
        exported_function,
        private_function,
        import,
    };
};

//
// The set of names of one module: each function it declares and each name it imports.
//
pub const NameTable = std.StringHashMapUnmanaged(NameBinding);

//
// Resolves every call in `modules`, whose module `index` imports the modules
// `import_targets[index]` names, one index per import declaration in order. Returns the
// Resolution, whose call targets the caller owns. When a name breaks a rule, it fills
// in `module_diagnostic` and returns error.InvalidProgram.
//
pub fn resolve(
    gpa: Allocator,
    modules: []const ast.Module,
    import_targets: []const []const u32,
    module_diagnostic: *ModuleDiagnostic,
) (Allocator.Error || ProgramError)!Resolution {
    assert(modules.len >= 1);
    assert(modules.len == import_targets.len);
    assert(modules[0].entry_call != null);

    const name_tables = try gpa.alloc(NameTable, modules.len);
    defer gpa.free(name_tables);
    @memset(name_tables, .empty);
    defer {
        for (name_tables) |*name_table| {
            name_table.deinit(gpa);
        }
    }

    var first_function_index: u32 = 0;
    for (modules, name_tables, 0..) |*module, *name_table, module_index| {
        try __resolve_declare_functions(gpa, name_table, module, first_function_index, .{
            .module_index = @intCast(module_index),
            .module_diagnostic = module_diagnostic,
        });
        first_function_index += @intCast(module.functions.len);
    }
    for (modules, import_targets, 0..) |*module, module_import_targets, module_index| {
        assert(module.imports.len == module_import_targets.len);
        try __resolve_declare_imports(gpa, name_tables, modules, module, module_import_targets, .{
            .module_index = @intCast(module_index),
            .module_diagnostic = module_diagnostic,
        });
    }

    var call_targets: std.ArrayList(u32) = .empty;
    errdefer call_targets.deinit(gpa);
    for (modules, name_tables, 0..) |*module, *name_table, module_index| {
        try __resolve_calls(gpa, name_table, module, &call_targets, .{
            .module_index = @intCast(module_index),
            .module_diagnostic = module_diagnostic,
        });
    }
    const entry_function_index = try __resolve_call(&name_tables[0], &modules[0].entry_call.?, .{
        .module_index = 0,
        .module_diagnostic = module_diagnostic,
    });
    assert(entry_function_index < first_function_index);
    return .{
        .call_targets = try call_targets.toOwnedSlice(gpa),
        .entry_function_index = entry_function_index,
    };
}

//
// Which module the resolver is working on and where to report an error in it, passed to every
// helper of resolve so each can point a Diagnostic at its own module.
//
pub const ModuleContext = struct {
    //
    // The index of the module in the list resolve was given.
    //
    module_index: u32,

    //
    // Where an error in the module is reported.
    //
    module_diagnostic: *ModuleDiagnostic,
};

//
// Adds each function `module` declares to `name_table`, numbered from `first_function_index` in
// declaration order. When two functions share a name, it points the Diagnostic at the second
// and returns error.InvalidProgram.
//
pub fn __resolve_declare_functions(
    gpa: Allocator,
    name_table: *NameTable,
    module: *const ast.Module,
    first_function_index: u32,
    module_context: ModuleContext,
) (Allocator.Error || ProgramError)!void {
    assert(name_table.count() == 0);

    for (module.functions, 0..) |function, function_offset| {
        const entry = try name_table.getOrPut(gpa, function.name);
        if (entry.found_existing) {
            __resolve_report(module_context, function.location, "Another function in this " ++
                "module has this name. Each name in a module stands for one function.");
            return error.InvalidProgram;
        }
        var origin: NameBinding.Origin = .private_function;
        if (function.is_exported) {
            origin = .exported_function;
        }
        entry.value_ptr.* = .{
            .function_index = first_function_index + @as(u32, @intCast(function_offset)),
            .origin = origin,
        };
    }
    assert(name_table.count() == module.functions.len);
}

//
// Adds each name `module` imports to its table in `name_tables`, bound to the function the
// imported module, `name_tables[import_targets[index]]` for the import at `index`, exports with
// that name. When the name is already in the module's set, or the imported module has no
// exported function with that name, it points the Diagnostic at the imported name and returns
// error.InvalidProgram.
//
pub fn __resolve_declare_imports(
    gpa: Allocator,
    name_tables: []NameTable,
    modules: []const ast.Module,
    module: *const ast.Module,
    import_targets: []const u32,
    module_context: ModuleContext,
) (Allocator.Error || ProgramError)!void {
    assert(module.imports.len == import_targets.len);
    assert(module_context.module_index < name_tables.len);
    assert(modules.len == name_tables.len);

    const name_table = &name_tables[module_context.module_index];
    for (module.imports, import_targets) |import, import_target| {
        assert(import_target < name_tables.len);
        for (import.names) |imported_name| {
            const binding = __resolve_exported_function(
                &name_tables[import_target],
                &modules[import_target],
                imported_name,
                module_context,
            ) orelse {
                return error.InvalidProgram;
            };
            const entry = try name_table.getOrPut(gpa, imported_name.name);
            if (entry.found_existing) {
                __resolve_report(module_context, imported_name.location, "This module already " ++
                    "declares or imports this name. Each name in a module stands for one " ++
                    "function.");
                return error.InvalidProgram;
            }
            entry.value_ptr.* = .{
                .function_index = binding.function_index,
                .origin = .import,
            };
        }
    }
}

//
// The message for an imported name that the imported module only imports itself.
//
pub const reexport_message = "The imported module declares no function with this name. It " ++
    "imports the name itself, and a module can only export a function it declares.";

//
// Looks up `imported_name` among the functions the imported module, `imported_module`, declares
// in `imported_name_table`, so __resolve_declare_imports can bind it. Returns the binding when the
// function is exported. Otherwise it points the Diagnostic at the imported name and returns null.
// The imported module's own imports may not be in its table yet, so a missing name is also looked
// for among them, to give the same message whatever order the modules come in.
//
pub fn __resolve_exported_function(
    imported_name_table: *const NameTable,
    imported_module: *const ast.Module,
    imported_name: ast.ImportedName,
    module_context: ModuleContext,
) ?NameBinding {
    assert(imported_name.name.len > 0);

    const binding = imported_name_table.get(imported_name.name) orelse {
        for (imported_module.imports) |import| {
            for (import.names) |name| {
                if (std.mem.eql(u8, name.name, imported_name.name)) {
                    __resolve_report(module_context, imported_name.location, reexport_message);
                    return null;
                }
            }
        }
        __resolve_report(module_context, imported_name.location, "The imported module declares " ++
            "no function with this name.");
        return null;
    };
    switch (binding.origin) {
        .exported_function => {
            return binding;
        },
        .private_function => {
            __resolve_report(module_context, imported_name.location, "The imported module " ++
                "declares this function without 'export'. Add 'export' to its declaration to " ++
                "import it.");
            return null;
        },
        .import => {
            __resolve_report(module_context, imported_name.location, reexport_message);
            return null;
        },
    }
}

//
// Appends to `call_targets` the function each function call statement in `module` runs, in the
// order Resolution gives, looked up in the module's `name_table`.
//
pub fn __resolve_calls(
    gpa: Allocator,
    name_table: *const NameTable,
    module: *const ast.Module,
    call_targets: *std.ArrayList(u32),
    module_context: ModuleContext,
) (Allocator.Error || ProgramError)!void {
    for (module.functions) |function| {
        for (function.body) |statement| {
            switch (statement) {
                .log_call => {},
                .function_call => |*function_call| {
                    const function_index = try __resolve_call(
                        name_table,
                        function_call,
                        module_context,
                    );
                    try call_targets.append(gpa, function_index);
                },
            }
        }
    }
}

//
// Returns the function `function_call` runs, looked up in its module's `name_table`. When the
// name is not in the table, it points the Diagnostic at the call and returns
// error.InvalidProgram.
//
pub fn __resolve_call(
    name_table: *const NameTable,
    function_call: *const ast.FunctionCall,
    module_context: ModuleContext,
) ProgramError!u32 {
    assert(function_call.function_name.len > 0);

    const binding = name_table.get(function_call.function_name) orelse {
        __resolve_report(module_context, function_call.location, "This call names no function " ++
            "that this module declares or imports.");
        return error.InvalidProgram;
    };
    return binding.function_index;
}

//
// Points the Diagnostic of `module_context` at `location` in its module with `message`, so every
// helper of resolve reports an error the same way.
//
pub fn __resolve_report(
    module_context: ModuleContext,
    location: SourceLocation,
    message: []const u8,
) void {
    assert(message.len > 0);

    module_context.module_diagnostic.* = .{
        .module_index = module_context.module_index,
        .diagnostic = .{
            .location = location,
            .message = message,
        },
    };
    assert(module_context.module_diagnostic.diagnostic.message.len > 0);
}

test {
    _ = @import("resolver.test.zig");
}
