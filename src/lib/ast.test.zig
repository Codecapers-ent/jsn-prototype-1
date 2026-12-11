//
// Tests free_program: that it frees the function body the Program owns. The testing allocator
// fails the test on a leak or a double free.
//

const std = @import("std");
const ast = @import("ast.zig");

//
// Checks free_program frees a body allocated with the same allocator.
//
test "free_program frees the function body" {
    const gpa = std.testing.allocator;
    const body = try gpa.alloc(ast.LogCall, 2);
    body[0] = .{
        .message = "a",
    };
    body[1] = .{
        .message = "b",
    };
    const program: ast.Program = .{
        .function = .{
            .name = "main",
            .body = body,
        },
        .entry_call = .{
            .function_name = "main",
        },
    };
    ast.free_program(gpa, &program);
}
