//
// Tests compile: that it gives the same bytes as running the stages one after another, that it
// passes on a syntax error with its Diagnostic and that it leaks no memory when an allocation
// fails.
//

const std = @import("std");
const ast = @import("ast.zig");
const code_generator = @import("code-generator.zig");
const compiler = @import("compiler.zig");
const diagnostic_module = @import("diagnostic.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const Diagnostic = diagnostic_module.Diagnostic;

//
// The example program from examples/hello.js.
//
const hello_source =
    \\function main() {
    \\  console.log("Hello, world!")
    \\}
    \\
    \\main()
    \\
;

//
// Checks compile gives the executable the code generator builds for the example's tree.
//
test "compile builds the executable of the example program" {
    const gpa = std.testing.allocator;
    var diagnostic: Diagnostic = undefined;
    const executable = try compiler.compile(gpa, hello_source, &diagnostic);
    defer gpa.free(executable);

    const program: ast.Program = .{
        .function = .{
            .name = "main",
            .body = &.{
                .{
                    .message = "Hello, world!",
                },
            },
        },
        .entry_call = .{
            .function_name = "main",
        },
    };
    const expected = try code_generator.generate_executable(gpa, &program);
    defer gpa.free(expected);
    try expectEqualSlices(u8, expected, executable);
}

//
// Checks compile passes on a tokenizer error with its Diagnostic.
//
test "compile reports a tokenizer error" {
    var diagnostic: Diagnostic = undefined;
    const result = compiler.compile(std.testing.allocator, "main();", &diagnostic);
    try expectError(error.InvalidSyntax, result);
    try expectEqual(6, diagnostic.offset);
}

//
// Checks compile passes on a parser error with its Diagnostic.
//
test "compile reports a parser error" {
    var diagnostic: Diagnostic = undefined;
    const result = compiler.compile(std.testing.allocator, "main()", &diagnostic);
    try expectError(error.InvalidSyntax, result);
    try expectEqual(0, diagnostic.offset);
    try expectEqualStrings(
        "Expected the keyword 'function' to start the program.",
        diagnostic.message,
    );
}

//
// Calls compile on the example with the allocator checkAllAllocationFailures gives, freeing the
// result.
//
fn compile_example(gpa: Allocator) !void {
    var diagnostic: Diagnostic = undefined;
    const executable = try compiler.compile(gpa, hello_source, &diagnostic);
    gpa.free(executable);
}

//
// Checks compile leaks no memory when any allocation in any stage fails.
//
test "compile frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, compile_example, .{});
}
