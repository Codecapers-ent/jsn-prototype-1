//
// Tests the functions that free a tree: that each frees every list and string its node owns. The
// testing allocator fails a test on a leak or a double free.
//

const std = @import("std");
const ast = @import("ast.zig");

const Allocator = std.mem.Allocator;

//
// Copies `name` with `gpa`, as the parser copies every string it keeps.
//
fn owned_text(gpa: Allocator, name: []const u8) ![]u8 {
    return gpa.dupe(u8, name);
}

//
// Builds an import of `greet` and `hello` from "./greetings.js", every part allocated with
// `gpa`, for the tests of free_import_declaration and free_module.
//
fn owned_import(gpa: Allocator) !ast.ImportDeclaration {
    const names = try gpa.alloc(ast.ImportedName, 2);
    names[0] = .{
        .name = try owned_text(gpa, "greet"),
        .location = .{
            .line = 1,
            .column = 10,
        },
    };
    names[1] = .{
        .name = try owned_text(gpa, "hello"),
        .location = .{
            .line = 1,
            .column = 17,
        },
    };
    return .{
        .names = names,
        .module_path = try owned_text(gpa, "./greetings.js"),
        .module_path_location = .{
            .line = 1,
            .column = 30,
        },
    };
}

//
// Builds a function `main` whose body logs "a" and calls `greet`, every part allocated with `gpa`,
// for the tests of free_function_declaration and free_module.
//
fn owned_function(gpa: Allocator) !ast.FunctionDeclaration {
    const body = try gpa.alloc(ast.Statement, 2);
    body[0] = .{
        .log_call = .{
            .message = try owned_text(gpa, "a"),
            .location = .{
                .line = 3,
                .column = 3,
            },
        },
    };
    body[1] = .{
        .function_call = .{
            .function_name = try owned_text(gpa, "greet"),
            .location = .{
                .line = 4,
                .column = 3,
            },
        },
    };
    return .{
        .name = try owned_text(gpa, "main"),
        .location = .{
            .line = 2,
            .column = 10,
        },
        .is_exported = false,
        .body = body,
    };
}

//
// Checks free_module frees the imports, the functions and the entry call, all allocated with the
// same allocator.
//
test "free_module frees everything the module owns" {
    const gpa = std.testing.allocator;

    const imports = try gpa.alloc(ast.ImportDeclaration, 1);
    imports[0] = try owned_import(gpa);
    const functions = try gpa.alloc(ast.FunctionDeclaration, 2);
    functions[0] = try owned_function(gpa);
    functions[1] = .{
        .name = try owned_text(gpa, "idle"),
        .location = .{
            .line = 6,
            .column = 17,
        },
        .is_exported = true,
        .body = try gpa.alloc(ast.Statement, 0),
    };
    const module: ast.Module = .{
        .imports = imports,
        .functions = functions,
        .entry_call = .{
            .function_name = try owned_text(gpa, "main"),
            .location = .{
                .line = 7,
                .column = 1,
            },
        },
    };
    ast.free_module(gpa, &module);
}

//
// Checks free_module frees the empty lists of an imported module with no imports, no functions
// and no entry call.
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

//
// Checks free_import_declaration frees each name, the list of names and the module path.
//
test "free_import_declaration frees the names and the path" {
    const gpa = std.testing.allocator;
    const import = try owned_import(gpa);
    ast.free_import_declaration(gpa, &import);
}

//
// Checks free_function_declaration frees the name, each statement and the body.
//
test "free_function_declaration frees the name and the body" {
    const gpa = std.testing.allocator;
    const function = try owned_function(gpa);
    ast.free_function_declaration(gpa, &function);
}

//
// Checks free_statement frees the message of a log call and the name of a function call.
//
test "free_statement frees the string of each kind of statement" {
    const gpa = std.testing.allocator;
    const log_call: ast.Statement = .{
        .log_call = .{
            .message = try owned_text(gpa, "Hello"),
            .location = .{
                .line = 1,
                .column = 1,
            },
        },
    };
    ast.free_statement(gpa, &log_call);
    const function_call: ast.Statement = .{
        .function_call = .{
            .function_name = try owned_text(gpa, "greet"),
            .location = .{
                .line = 1,
                .column = 1,
            },
        },
    };
    ast.free_statement(gpa, &function_call);
}
