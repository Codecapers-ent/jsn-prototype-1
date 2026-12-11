//
// Runs the compiler's stages in order on jsn source: tokenize, parse, then generate the
// executable. main.zig handles the files and the messages; this file handles only the bytes.
//

const std = @import("std");
const ast = @import("ast.zig");
const code_generator = @import("code-generator.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser = @import("parser.zig");
const tokenizer = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;
const SyntaxError = diagnostic_module.SyntaxError;

//
// The largest source the compiler accepts, 1 MiB. A jsn program is one function of console.log
// calls, so a real one is far smaller. The limit keeps every offset and size in a u32 and every
// message length in the signed 32-bit immediate of `cmp rax`.
//
pub const source_size_max = 1 << 20;

//
// Compiles `source` into the bytes of a Linux x86_64 executable for main.zig to write to a file.
// Returns the bytes, owned by the caller. When the source breaks the grammar, it fills in
// `diagnostic` and returns error.InvalidSyntax.
//
pub fn compile(
    gpa: Allocator,
    source: []const u8,
    diagnostic: *Diagnostic,
) (Allocator.Error || SyntaxError)![]u8 {
    assert(source.len <= source_size_max);

    const tokens = try tokenizer.tokenize(gpa, source, diagnostic);
    defer gpa.free(tokens);

    const program = try parser.parse(gpa, source, tokens, diagnostic);
    defer ast.free_program(gpa, &program);

    const executable = try code_generator.generate_executable(gpa, &program);
    assert(std.mem.startsWith(u8, executable, std.elf.MAGIC));
    return executable;
}

test {
    _ = @import("compiler.test.zig");
}
