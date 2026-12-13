//
// Tests jit-compiler.zig.
//

const std = @import("std");
const jit_compiler = @import("jit-compiler.zig");

const expectEqualStrings = std.testing.expectEqualStrings;

test "dynamic_function_prefix names each kind as CreateDynamicFunction writes it" {
    try expectEqualStrings("function", jit_compiler.dynamic_function_prefix(.normal));
    try expectEqualStrings("function*", jit_compiler.dynamic_function_prefix(.generator));
    try expectEqualStrings("async function", jit_compiler.dynamic_function_prefix(.async_normal));
    try expectEqualStrings(
        "async function*",
        jit_compiler.dynamic_function_prefix(.async_generator),
    );
}

//
// Builds the source of a dynamic function and checks it is `expected`.
//
fn expect_source(
    gpa: std.mem.Allocator,
    kind: jit_compiler.DynamicFunctionKind,
    parameters: []const []const u8,
    body: []const u8,
    expected: []const u8,
) !void {
    const text = try jit_compiler.dynamic_function_source(gpa, kind, parameters, body);
    defer gpa.free(text);
    try expectEqualStrings(expected, text);
}

test "dynamic_function_source joins the parameters and wraps the body as node prints it" {
    const gpa = std.testing.allocator;
    try expect_source(gpa, .normal, &.{ "a", "b" }, "return a + b",
        "function anonymous(a,b\n) {\nreturn a + b\n}");
    try expect_source(gpa, .normal, &.{}, "", "function anonymous(\n) {\n\n}");
    try expect_source(gpa, .async_generator, &.{"x"}, "yield x",
        "async function* anonymous(x\n) {\nyield x\n}");
}

test "dynamic_function_source frees what it built when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, expect_source, .{
        @as(jit_compiler.DynamicFunctionKind, .generator),
        @as([]const []const u8, &.{ "a", "b" }),
        "yield a",
        "function* anonymous(a,b\n) {\nyield a\n}",
    });
}
