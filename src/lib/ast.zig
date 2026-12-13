//
// Defines the abstract syntax tree the parser builds for one module and the resolver and the code
// generator read: one node type for each rule of the grammar in docs/language.md.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const SourceLocation = diagnostic_module.SourceLocation;

//
// One module: the imports and functions it declares, and the entry call when it is the entry
// module. The Module owns every list and every string in it, because the source it was read from
// is gone by the time the later stages run; free_module frees them all.
//
pub const Module = struct {
    //
    // The import declarations, in source order wherever they stand in the file, so the later
    // stages never depend on where an import was.
    //
    imports: []const ImportDeclaration,

    //
    // The function declarations, in source order.
    //
    functions: []const FunctionDeclaration,

    //
    // The call that starts the program. The entry module has one and every imported module has
    // none, as the grammar's entry_module and imported_module rules say.
    //
    entry_call: ?FunctionCall,
};

//
// An import declaration, which makes functions another module exports callable in this one.
//
pub const ImportDeclaration = struct {
    //
    // The names imported, in source order.
    //
    names: []const ImportedName,

    //
    // The bytes between the quotes of the module path, relative to the directory of this module.
    //
    module_path: []const u8,

    //
    // The location of the module path's opening quote, where an error about loading the module
    // points.
    //
    module_path_location: SourceLocation,
};

//
// One name in the braces of an import declaration.
//
pub const ImportedName = struct {
    //
    // The name.
    //
    name: []const u8,

    //
    // The location of the name, where an error about the name points.
    //
    location: SourceLocation,
};

//
// A function declaration.
//
pub const FunctionDeclaration = struct {
    //
    // The function's name.
    //
    name: []const u8,

    //
    // The location of the name, where an error about the name points.
    //
    location: SourceLocation,

    //
    // Whether the declaration starts with `export`, which lets other modules import the function.
    //
    is_exported: bool,

    //
    // The statements in the body, in source order.
    //
    body: []const Statement,
};

//
// One statement of a function body: the grammar's statement rule has two kinds.
//
pub const Statement = union(enum) {
    //
    // A statement that starts with `console` followed by `.`.
    //
    log_call: LogCall,

    //
    // Any other statement: a call to a function of the module.
    //
    function_call: FunctionCall,
};

//
// A call to console.log, which writes its message and a line feed to standard output.
//
pub const LogCall = struct {
    //
    // The bytes between the quotes of the string literal.
    //
    message: []const u8,

    //
    // The location of `console`, where an error about the statement points.
    //
    location: SourceLocation,
};

//
// A call to a function by name, as a statement or as the entry call.
//
pub const FunctionCall = struct {
    //
    // The name of the function called.
    //
    function_name: []const u8,

    //
    // The location of the name, where an error about the call points.
    //
    location: SourceLocation,
};

//
// Frees everything a Module owns: its imports, its functions and its entry call, so the compiler
// can drop the tree once the executable is generated.
//
pub fn free_module(gpa: Allocator, module: *const Module) void {
    for (module.imports) |*import| {
        free_import_declaration(gpa, import);
    }
    gpa.free(module.imports);
    for (module.functions) |*function| {
        free_function_declaration(gpa, function);
    }
    gpa.free(module.functions);
    if (module.entry_call) |entry_call| {
        assert(entry_call.function_name.len > 0);
        gpa.free(entry_call.function_name);
    }
}

//
// Frees what an ImportDeclaration owns: each imported name, the list of names and the module path,
// so free_module and the parser, on an error, free an import the same way.
//
pub fn free_import_declaration(gpa: Allocator, import: *const ImportDeclaration) void {
    assert(import.names.len > 0);

    for (import.names) |imported_name| {
        assert(imported_name.name.len > 0);
        gpa.free(imported_name.name);
    }
    gpa.free(import.names);
    gpa.free(import.module_path);
}

//
// Frees what a FunctionDeclaration owns: its name, each statement of its body and the body, so
// free_module and the parser, on an error, free a function the same way.
//
pub fn free_function_declaration(gpa: Allocator, function: *const FunctionDeclaration) void {
    assert(function.name.len > 0);

    gpa.free(function.name);
    for (function.body) |*statement| {
        free_statement(gpa, statement);
    }
    gpa.free(function.body);
}

//
// Frees the string a Statement owns: the message of a log call or the name of a function call.
//
pub fn free_statement(gpa: Allocator, statement: *const Statement) void {
    switch (statement.*) {
        .log_call => |log_call| {
            gpa.free(log_call.message);
        },
        .function_call => |function_call| {
            assert(function_call.function_name.len > 0);
            gpa.free(function_call.function_name);
        },
    }
}

test {
    _ = @import("ast.test.zig");
}
