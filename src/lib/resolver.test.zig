//
// Tests the resolver: that it points every call at the right function across modules, cycles of
// imports and recursion included, that each rule about names gives a Diagnostic at the right name
// in the right module, and that each helper of resolve does its one step. Each test parses its
// modules with the real tokenizer and parser first.
//

const std = @import("std");
const ast = @import("ast.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser = @import("parser.zig");
const resolver = @import("resolver.zig");
const tokenizer = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const NameBinding = resolver.NameBinding;
const NameTable = resolver.NameTable;

//
// A module that exports one function and keeps one private, imported by the tests of import
// errors.
//
const exporting_source = "export function shown() {} function hidden() {} export function a() {}";

//
// A module that imports `shown` from exporting_source and exports another function, so a test
// can import a name that a module only imports.
//
const relaying_source = "import { shown } from \"./m.js\" export function other() {}";

//
// Parses `sources` with the testing allocator, the first as the entry module and the rest as
// imported modules. The caller frees the modules with free_modules.
//
fn parse_modules(sources: []const []const u8) ![]ast.Module {
    const gpa = std.testing.allocator;
    const modules = try gpa.alloc(ast.Module, sources.len);
    for (sources, modules, 0..) |source, *module, module_index| {
        var diagnostic: Diagnostic = undefined;
        const tokens = try tokenizer.tokenize(gpa, source, &diagnostic);
        defer gpa.free(tokens);
        var module_kind: parser.ModuleKind = .imported;
        if (module_index == 0) {
            module_kind = .entry;
        }
        module.* = try parser.parse(gpa, source, tokens, module_kind, &diagnostic);
    }
    return modules;
}

//
// Frees the modules parse_modules returned.
//
fn free_modules(modules: []ast.Module) void {
    for (modules) |*module| {
        ast.free_module(std.testing.allocator, module);
    }
    std.testing.allocator.free(modules);
}

//
// Resolves `sources`, whose module `index` imports `import_targets[index]`, expecting success,
// and checks the call targets and the entry function.
//
fn expect_resolution(
    sources: []const []const u8,
    import_targets: []const []const u32,
    expected_call_targets: []const u32,
    expected_entry_function_index: u32,
) !void {
    const modules = try parse_modules(sources);
    defer free_modules(modules);
    var module_diagnostic: ModuleDiagnostic = undefined;
    const resolution = try resolver.resolve(
        std.testing.allocator,
        modules,
        import_targets,
        &module_diagnostic,
    );
    defer std.testing.allocator.free(resolution.call_targets);
    try expectEqualSlices(u32, expected_call_targets, resolution.call_targets);
    try expectEqual(expected_entry_function_index, resolution.entry_function_index);
}

//
// Resolves `sources`, whose module `index` imports `import_targets[index]`, expecting
// error.InvalidProgram, and checks the Diagnostic's module, offset and message.
//
fn expect_program_error(
    sources: []const []const u8,
    import_targets: []const []const u32,
    expected_module_index: u32,
    expected_offset: u32,
    expected_message: []const u8,
) !void {
    const modules = try parse_modules(sources);
    defer free_modules(modules);
    var module_diagnostic: ModuleDiagnostic = undefined;
    const result = resolver.resolve(
        std.testing.allocator,
        modules,
        import_targets,
        &module_diagnostic,
    );
    try expectError(error.InvalidProgram, result);
    try expectEqual(expected_module_index, module_diagnostic.module_index);
    try expectEqual(expected_offset, module_diagnostic.diagnostic.offset);
    try expectEqualStrings(expected_message, module_diagnostic.diagnostic.message);
}

//
// Checks resolve points each call of examples/functions.js at the function it names, whatever
// the order of declaration.
//
test "resolve points calls at functions in the same module" {
    const source =
        \\function main() { console.log("Start") greet() greet() finish() }
        \\function greet() { console.log("Hello") wave() }
        \\function wave() { console.log("*waves*") }
        \\function finish() { console.log("Done") }
        \\main()
    ;
    try expect_resolution(&.{source}, &.{&.{}}, &.{ 1, 1, 3, 2 }, 0);
}

//
// Checks resolve points calls at functions imported from another module and at that module's
// private functions, numbering functions across modules in load order.
//
test "resolve points calls at imported functions" {
    try expect_resolution(&.{
        "import { greet } from \"./g.js\" function main() { greet() } main()",
        "export function greet() { smile() } function smile() {}",
    }, &.{
        &.{1},
        &.{},
    }, &.{ 1, 2 }, 0);
}

//
// Checks resolve handles two modules that import each other, as examples/import-cycle does.
//
test "resolve follows a cycle of imports" {
    try expect_resolution(&.{
        "import { alpha } from \"./a.js\" function main() { alpha() } main()",
        "import { beta } from \"./b.js\" export function alpha() { beta() } " ++
            "export function gamma() {}",
        "import { gamma } from \"./a.js\" export function beta() { gamma() }",
    }, &.{
        &.{1},
        &.{2},
        &.{1},
    }, &.{ 1, 3, 2 }, 0);
}

//
// Checks resolve lets a function call itself and the entry call name a function declared after
// other functions.
//
test "resolve lets a function call itself" {
    try expect_resolution(
        &.{"function idle() {} function main() { main() } main()"},
        &.{&.{}},
        &.{1},
        1,
    );
}

//
// Checks resolve reports two functions with the same name in one module.
//
test "resolve reports two functions with one name" {
    try expect_program_error(
        &.{"function a() {} function a() {} a()"},
        &.{&.{}},
        0,
        25,
        "Another function in this module has this name. Each name in a module stands for one " ++
            "function.",
    );
}

//
// Checks resolve reports an imported name that the module also declares, or imports twice.
//
test "resolve reports an imported name already in the module" {
    const message = "This module already declares or imports this name. Each name in a module " ++
        "stands for one function.";
    try expect_program_error(&.{
        "import { a } from \"./m.js\" function a() {} a()",
        exporting_source,
    }, &.{
        &.{1},
        &.{},
    }, 0, 9, message);
    try expect_program_error(&.{
        "import { a } from \"./m.js\" import { a } from \"./m.js\" a()",
        exporting_source,
    }, &.{
        &.{ 1, 1 },
        &.{},
    }, 0, 36, message);
}

//
// Checks resolve reports an import of a private function, of a name the imported module does not
// declare, and of a name the imported module only imports.
//
test "resolve reports an import of a function that is not exported" {
    try expect_program_error(&.{
        "import { hidden } from \"./m.js\" hidden()",
        exporting_source,
    }, &.{
        &.{1},
        &.{},
    }, 0, 9, "The imported module declares this function without 'export'. Add 'export' to " ++
        "its declaration to import it.");
    try expect_program_error(&.{
        "import { nothing } from \"./m.js\" nothing()",
        exporting_source,
    }, &.{
        &.{1},
        &.{},
    }, 0, 9, "The imported module declares no function with this name.");
    try expect_program_error(&.{
        "import { shown } from \"./r.js\" shown()",
        exporting_source,
        relaying_source,
    }, &.{
        &.{2},
        &.{},
        &.{1},
    }, 0, 9, "The imported module declares no function with this name. It imports the name " ++
        "itself, and a module can only export a function it declares.");
}

//
// Checks resolve reports a call to a name that is not in the module's set, in a function and as
// the entry call, and reports it in the module it is in.
//
test "resolve reports a call to a name the module does not have" {
    const message = "This call names no function that this module declares or imports.";
    try expect_program_error(
        &.{"function main() { console.log(\"a\") nobody() } main()"},
        &.{&.{}},
        0,
        35,
        message,
    );
    try expect_program_error(&.{"function main() {} start()"}, &.{&.{}}, 0, 19, message);
    try expect_program_error(&.{
        "import { f } from \"./f.js\" function main() { f() } main()",
        "export function f() { g() }",
    }, &.{
        &.{1},
        &.{},
    }, 1, 22, message);
}

//
// Calls resolve on `modules` with the allocator checkAllAllocationFailures gives, freeing the
// result.
//
fn resolve_example(
    gpa: Allocator,
    modules: []const ast.Module,
    import_targets: []const []const u32,
) !void {
    var module_diagnostic: ModuleDiagnostic = undefined;
    const resolution = try resolver.resolve(gpa, modules, import_targets, &module_diagnostic);
    gpa.free(resolution.call_targets);
}

//
// Checks resolve leaks no memory when any of its allocations fails.
//
test "resolve frees everything when an allocation fails" {
    const modules = try parse_modules(&.{
        "import { alpha } from \"./a.js\" function main() { alpha() alpha() } main()",
        "import { beta } from \"./b.js\" export function alpha() { beta() } " ++
            "export function gamma() {}",
        "import { gamma } from \"./a.js\" export function beta() { gamma() }",
    });
    defer free_modules(modules);
    const import_targets: []const []const u32 = &.{
        &.{1},
        &.{2},
        &.{1},
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, resolve_example, .{
        modules,
        import_targets,
    });
}

//
// Checks resolve frees the call targets it gathered when a later module has a bad call.
//
test "resolve frees the call targets on a later error" {
    try expect_program_error(&.{
        "import { f } from \"./f.js\" function main() { f() f() } main()",
        "export function f() { missing() }",
    }, &.{
        &.{1},
        &.{},
    }, 1, 22, "This call names no function that this module declares or imports.");
}

//
// Checks __resolve_declare_functions numbers the functions from the first index and records
// whether each is exported.
//
test "__resolve_declare_functions adds each function with its number" {
    const modules = try parse_modules(&.{ "function idle() {} idle()", exporting_source });
    defer free_modules(modules);
    var name_table: NameTable = .empty;
    defer name_table.deinit(std.testing.allocator);
    var module_diagnostic: ModuleDiagnostic = undefined;

    try resolver.__resolve_declare_functions(std.testing.allocator, &name_table, &modules[1], 5, .{
        .module_index = 1,
        .module_diagnostic = &module_diagnostic,
    });
    try expectEqual(3, name_table.count());
    try expectEqual(NameBinding{
        .function_index = 5,
        .origin = .exported_function,
    }, name_table.get("shown").?);
    try expectEqual(NameBinding{
        .function_index = 6,
        .origin = .private_function,
    }, name_table.get("hidden").?);
    try expectEqual(7, name_table.get("a").?.function_index);
}

//
// Checks __resolve_declare_functions reports the second of two functions with one name.
//
test "__resolve_declare_functions reports a name declared twice" {
    const modules = try parse_modules(&.{"function a() {} function b() {} function b() {} a()"});
    defer free_modules(modules);
    var name_table: NameTable = .empty;
    defer name_table.deinit(std.testing.allocator);
    var module_diagnostic: ModuleDiagnostic = undefined;

    const result = resolver.__resolve_declare_functions(
        std.testing.allocator,
        &name_table,
        &modules[0],
        0,
        .{
            .module_index = 3,
            .module_diagnostic = &module_diagnostic,
        },
    );
    try expectError(error.InvalidProgram, result);
    try expectEqual(3, module_diagnostic.module_index);
    try expectEqual(41, module_diagnostic.diagnostic.offset);
}

//
// Checks __resolve_declare_imports binds each imported name to the exported function of the
// module its import names.
//
test "__resolve_declare_imports binds each imported name" {
    const gpa = std.testing.allocator;
    const modules = try parse_modules(&.{
        "import { shown, a } from \"./m.js\" a()",
        exporting_source,
    });
    defer free_modules(modules);
    var name_tables = [_]NameTable{
        .empty,
        .empty,
    };
    defer {
        for (&name_tables) |*name_table| {
            name_table.deinit(gpa);
        }
    }
    var module_diagnostic: ModuleDiagnostic = undefined;
    try resolver.__resolve_declare_functions(gpa, &name_tables[1], &modules[1], 0, .{
        .module_index = 1,
        .module_diagnostic = &module_diagnostic,
    });

    try resolver.__resolve_declare_imports(gpa, &name_tables, modules, &modules[0], &.{1}, .{
        .module_index = 0,
        .module_diagnostic = &module_diagnostic,
    });
    try expectEqual(2, name_tables[0].count());
    try expectEqual(NameBinding{
        .function_index = 0,
        .origin = .import,
    }, name_tables[0].get("shown").?);
    try expectEqual(2, name_tables[0].get("a").?.function_index);
}

//
// Checks __resolve_declare_imports reports an imported name the target module does not export.
//
test "__resolve_declare_imports reports a name the target does not export" {
    const gpa = std.testing.allocator;
    const modules = try parse_modules(&.{
        "import { hidden } from \"./m.js\" hidden()",
        exporting_source,
    });
    defer free_modules(modules);
    var name_tables = [_]NameTable{
        .empty,
        .empty,
    };
    defer {
        for (&name_tables) |*name_table| {
            name_table.deinit(gpa);
        }
    }
    var module_diagnostic: ModuleDiagnostic = undefined;
    try resolver.__resolve_declare_functions(gpa, &name_tables[1], &modules[1], 0, .{
        .module_index = 1,
        .module_diagnostic = &module_diagnostic,
    });

    const result = resolver.__resolve_declare_imports(
        gpa,
        &name_tables,
        modules,
        &modules[0],
        &.{1},
        .{
            .module_index = 0,
            .module_diagnostic = &module_diagnostic,
        },
    );
    try expectError(error.InvalidProgram, result);
    try expectEqual(0, module_diagnostic.module_index);
    try expectEqual(9, module_diagnostic.diagnostic.offset);
}

//
// Checks __resolve_exported_function returns the binding of an exported function, and reports a
// private function, a missing name, an imported name in the table and an imported name the
// imported module's imports name but its table does not have yet.
//
test "__resolve_exported_function accepts only exported functions" {
    const gpa = std.testing.allocator;
    var name_table: NameTable = .empty;
    defer name_table.deinit(gpa);
    try name_table.put(gpa, "shown", .{
        .function_index = 4,
        .origin = .exported_function,
    });
    try name_table.put(gpa, "hidden", .{
        .function_index = 5,
        .origin = .private_function,
    });
    try name_table.put(gpa, "relayed", .{
        .function_index = 6,
        .origin = .import,
    });
    var module_diagnostic: ModuleDiagnostic = undefined;
    const module_context: resolver.ModuleContext = .{
        .module_index = 2,
        .module_diagnostic = &module_diagnostic,
    };
    const imported_module: ast.Module = .{
        .imports = &.{
            .{
                .names = &.{
                    .{
                        .name = "relayed",
                        .offset = 9,
                    },
                    .{
                        .name = "pending",
                        .offset = 18,
                    },
                },
                .module_path = "./r.js",
                .module_path_offset = 32,
            },
        },
        .functions = &.{},
        .entry_call = null,
    };

    const shown = resolver.__resolve_exported_function(&name_table, &imported_module, .{
        .name = "shown",
        .offset = 1,
    }, module_context);
    try expectEqual(4, shown.?.function_index);

    const hidden = resolver.__resolve_exported_function(&name_table, &imported_module, .{
        .name = "hidden",
        .offset = 11,
    }, module_context);
    try expectEqual(null, hidden);
    try expectEqual(11, module_diagnostic.diagnostic.offset);
    try expect(std.mem.indexOf(u8, module_diagnostic.diagnostic.message, "'export'") != null);

    const missing = resolver.__resolve_exported_function(&name_table, &imported_module, .{
        .name = "missing",
        .offset = 12,
    }, module_context);
    try expectEqual(null, missing);
    try expectEqual(12, module_diagnostic.diagnostic.offset);
    try expectEqualStrings(
        "The imported module declares no function with this name.",
        module_diagnostic.diagnostic.message,
    );

    const relayed = resolver.__resolve_exported_function(&name_table, &imported_module, .{
        .name = "relayed",
        .offset = 13,
    }, module_context);
    try expectEqual(null, relayed);
    try expectEqual(13, module_diagnostic.diagnostic.offset);
    try expectEqual(2, module_diagnostic.module_index);
    try expectEqualStrings(resolver.reexport_message, module_diagnostic.diagnostic.message);

    const pending = resolver.__resolve_exported_function(&name_table, &imported_module, .{
        .name = "pending",
        .offset = 14,
    }, module_context);
    try expectEqual(null, pending);
    try expectEqual(14, module_diagnostic.diagnostic.offset);
    try expectEqualStrings(resolver.reexport_message, module_diagnostic.diagnostic.message);
}

//
// Checks __resolve_calls appends the target of each function call statement in order and skips
// log calls.
//
test "__resolve_calls appends a target for each function call" {
    const gpa = std.testing.allocator;
    const modules = try parse_modules(&.{
        "function b() {} function a() { console.log(\"x\") b() a() } a()",
    });
    defer free_modules(modules);
    var name_table: NameTable = .empty;
    defer name_table.deinit(gpa);
    var module_diagnostic: ModuleDiagnostic = undefined;
    const module_context: resolver.ModuleContext = .{
        .module_index = 0,
        .module_diagnostic = &module_diagnostic,
    };
    try resolver.__resolve_declare_functions(gpa, &name_table, &modules[0], 10, module_context);

    var call_targets: std.ArrayList(u32) = .empty;
    defer call_targets.deinit(gpa);
    try call_targets.append(gpa, 99);
    try resolver.__resolve_calls(gpa, &name_table, &modules[0], &call_targets, module_context);
    try expectEqualSlices(u32, &.{ 99, 10, 11 }, call_targets.items);
}

//
// Checks __resolve_call returns the function a name stands for, and reports a name not in the
// table.
//
test "__resolve_call looks the name up" {
    const gpa = std.testing.allocator;
    var name_table: NameTable = .empty;
    defer name_table.deinit(gpa);
    try name_table.put(gpa, "run", .{
        .function_index = 8,
        .origin = .import,
    });
    var module_diagnostic: ModuleDiagnostic = undefined;
    const module_context: resolver.ModuleContext = .{
        .module_index = 1,
        .module_diagnostic = &module_diagnostic,
    };

    try expectEqual(8, try resolver.__resolve_call(&name_table, &.{
        .function_name = "run",
        .offset = 0,
    }, module_context));

    const result = resolver.__resolve_call(&name_table, &.{
        .function_name = "walk",
        .offset = 30,
    }, module_context);
    try expectError(error.InvalidProgram, result);
    try expectEqual(1, module_diagnostic.module_index);
    try expectEqual(30, module_diagnostic.diagnostic.offset);
}

//
// Checks __resolve_report fills in the module, the offset and the message.
//
test "__resolve_report fills in the diagnostic" {
    var module_diagnostic: ModuleDiagnostic = undefined;
    resolver.__resolve_report(.{
        .module_index = 4,
        .module_diagnostic = &module_diagnostic,
    }, 17, "Something is wrong.");
    try expectEqual(4, module_diagnostic.module_index);
    try expectEqual(17, module_diagnostic.diagnostic.offset);
    try expectEqualStrings("Something is wrong.", module_diagnostic.diagnostic.message);
}
