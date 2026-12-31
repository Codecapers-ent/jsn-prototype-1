//
// Describes a compile error in the source: what is wrong and where, so the compiler can tell the
// person which line and column to fix.
//

//
// The error the tokenizer and the parser return when the source breaks the grammar in
// docs/language.md. They fill in a Diagnostic before returning it.
//
pub const SyntaxError = error{InvalidSyntax};

//
// The error the compiler returns when the program keeps to the grammar but breaks a rule of
// docs/language.md: a module that cannot be loaded, a name declared twice, a call to a name that
// is not there or an executable past its size limit. The compiler, the resolver and the code
// generator fill in a Diagnostic before returning it.
//
pub const ProgramError = error{InvalidProgram};

//
// A place in the source as an editor shows it, so a person can find the error. Both numbers are
// 64-bit, because a source file can be any size.
//
pub const SourceLocation = struct {
    //
    // The line, counted from 1.
    //
    line: u64,

    //
    // The byte within the line, counted from 1.
    //
    column: u64,
};

//
// The bytes of a module's text from `start` up to `end`.
//
pub const SourceRange = struct {
    start: u32,
    end: u32,
};

//
// A compile error the tokenizer, the parser, the resolver or the code generator found in one
// module, so the compiler can report the message with its line and column.
//
pub const Diagnostic = struct {
    //
    // Where in the module the error is.
    //
    location: SourceLocation,

    //
    // What is wrong, as a sentence for the person who wrote the source.
    //
    message: []const u8,
};

//
// A Diagnostic and the module it is in, so the compiler can tell which module's path the location
// belongs to. The resolver and the code generator work on every module at once, so they fill this
// in rather than a bare Diagnostic.
//
pub const ModuleDiagnostic = struct {
    //
    // The index of the module in the list of modules the compiler passes on, in load order, where
    // the entry module is 0.
    //
    module_index: u32,

    //
    // The location in that module and the message.
    //
    diagnostic: Diagnostic,
};
