//
// Defines the abstract syntax tree the parser builds for one module and the resolver and the code
// generator read: one node type for each rule of the grammar in docs/language.md.
//

const std = @import("std");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

//
// One module: the imports and functions it declares, and the entry call when it is the entry
// module. Every name and string in it borrows the module's source.
//
pub const Module = struct {
    //
    // The import declarations, in source order wherever they stand in the file, so the later
    // stages never depend on where an import was. The Module owns this slice and the names of
    // each import; free_module frees them.
    //
    imports: []const ImportDeclaration,

    //
    // The function declarations, in source order. The Module owns this slice and the body of
    // each function; free_module frees them.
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
    // The names imported, in source order. The Module owns this slice.
    //
    names: []const ImportedName,

    //
    // The bytes between the quotes of the module path, relative to the directory of this module.
    //
    module_path: []const u8,

    //
    // The offset of the module path's opening quote, where an error about loading the module
    // points.
    //
    module_path_offset: u32,
};

//
// One name in the braces of an import declaration.
//
pub const ImportedName = struct {
    //
    // The name, borrowed from the source.
    //
    name: []const u8,

    //
    // The offset of the name in the source, where an error about the name points.
    //
    offset: u32,
};

//
// A function declaration.
//
pub const FunctionDeclaration = struct {
    //
    // The function's name, borrowed from the source.
    //
    name: []const u8,

    //
    // The offset of the name in the source, where an error about the name points.
    //
    offset: u32,

    //
    // Whether the declaration starts with `export`, which lets other modules import the function.
    //
    is_exported: bool,

    //
    // The statements in the body, in source order. The Module owns this slice.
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
    // The bytes between the quotes of the string literal, borrowed from the source.
    //
    message: []const u8,
};

//
// A call to a function by name, as a statement or as the entry call.
//
pub const FunctionCall = struct {
    //
    // The name of the function called, borrowed from the source.
    //
    function_name: []const u8,

    //
    // The offset of the name in the source, where an error about the call points.
    //
    offset: u32,
};

//
// Frees the memory a Module owns: its lists of imports and functions, the names of each import
// and the body of each function, so the compiler can drop the tree once the executable is
// generated. The strings in the tree borrow the source and stay.
//
pub fn free_module(gpa: Allocator, module: *const Module) void {
    for (module.imports) |import| {
        assert(import.names.len > 0);
        gpa.free(import.names);
    }
    gpa.free(module.imports);
    for (module.functions) |function| {
        assert(function.name.len > 0);
        gpa.free(function.body);
    }
    gpa.free(module.functions);
}

test {
    _ = @import("ast.test.zig");
}
