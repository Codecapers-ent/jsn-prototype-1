//
// Defines the abstract syntax tree the parser builds and the code generator reads: one node type
// for each rule of the grammar in docs/language.md.
//

const std = @import("std");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

//
// The whole program: the function declaration and the call that runs it.
//
pub const Program = struct {
    //
    // The function the program declares.
    //
    function: FunctionDeclaration,

    //
    // The call after the declaration, which runs the function.
    //
    entry_call: EntryCall,
};

//
// A function declaration, whose body the program runs.
//
pub const FunctionDeclaration = struct {
    //
    // The function's name, borrowed from the source.
    //
    name: []const u8,

    //
    // The calls in the body, in source order. The Program owns this slice; free_program frees it.
    //
    body: []const LogCall,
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
// The call that runs the declared function.
//
pub const EntryCall = struct {
    //
    // The name of the function called, borrowed from the source.
    //
    function_name: []const u8,
};

//
// Frees the memory a Program owns, which is the body of its function, so the compiler can drop
// the tree once the executable is generated. The strings in the tree borrow the source and stay.
//
pub fn free_program(gpa: Allocator, program: *const Program) void {
    assert(program.function.name.len > 0);
    assert(program.entry_call.function_name.len > 0);

    gpa.free(program.function.body);
}

test {
    _ = @import("ast.test.zig");
}
