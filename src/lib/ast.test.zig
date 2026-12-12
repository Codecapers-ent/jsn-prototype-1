//
// Tests free_module: that it frees every list a Module owns. The testing allocator fails the test
// on a leak or a double free.
//

const std = @import("std");
const ast = @import("ast.zig");

//
// Checks free_module frees the imports, their names, the functions and their bodies, all
// allocated with the same allocator.
//
test "free_module frees every list the module owns" {
    const gpa = std.testing.allocator;

    const names = try gpa.alloc(ast.ImportedName, 1);
    names[0] = .{
        .name = "greet",
        .offset = 9,
    };
    const imports = try gpa.alloc(ast.ImportDeclaration, 1);
    imports[0] = .{
        .names = names,
        .module_path = "./greetings.js",
        .module_path_offset = 22,
    };
    const body = try gpa.alloc(ast.Statement, 2);
    body[0] = .{
        .log_call = .{
            .message = "a",
        },
    };
    body[1] = .{
        .function_call = .{
            .function_name = "greet",
            .offset = 70,
        },
    };
    const empty_body = try gpa.alloc(ast.Statement, 0);
    const functions = try gpa.alloc(ast.FunctionDeclaration, 2);
    functions[0] = .{
        .name = "main",
        .offset = 50,
        .is_exported = false,
        .body = body,
    };
    functions[1] = .{
        .name = "idle",
        .offset = 90,
        .is_exported = true,
        .body = empty_body,
    };
    const module: ast.Module = .{
        .imports = imports,
        .functions = functions,
        .entry_call = .{
            .function_name = "main",
            .offset = 100,
        },
    };
    ast.free_module(gpa, &module);
}

//
// Checks free_module frees the empty lists of a module with no imports and no functions.
//
test "free_module frees an empty module" {
    const gpa = std.testing.allocator;
    const module: ast.Module = .{
        .imports = try gpa.alloc(ast.ImportDeclaration, 0),
        .functions = try gpa.alloc(ast.FunctionDeclaration, 0),
        .entry_call = null,
    };
    ast.free_module(gpa, &module);
}
