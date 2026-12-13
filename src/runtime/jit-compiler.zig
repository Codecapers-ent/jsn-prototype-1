//
// Compiles source text at run time to native code, for indirect eval and the Function
// constructors (ECMA-262 PerformEval and CreateDynamicFunction). Never an interpreter: the text is
// parsed as a script (parser.parse_script_item), lowered with lower-script.zig, given to the
// backend, laid out and patched by jit-link.zig in memory from jit-memory.zig, then called.
//
// Done so far: the source text CreateDynamicFunction builds. The steps after it (parse, lower,
// backend, link, run) are the next worker's; see the eval progress notes.
//

const std = @import("std");

const Allocator = std.mem.Allocator;

//
// The kind of function a Function constructor builds: Function, GeneratorFunction,
// AsyncFunction or AsyncGeneratorFunction.
//
pub const DynamicFunctionKind = enum {
    normal,
    generator,
    async_normal,
    async_generator,
};

//
// Returns the text that comes before ` anonymous(` for `kind`, as CreateDynamicFunction step 9
// writes it.
//
pub fn dynamic_function_prefix(kind: DynamicFunctionKind) []const u8 {
    switch (kind) {
        .normal => return "function",
        .generator => return "function*",
        .async_normal => return "async function",
        .async_generator => return "async function*",
    }
}

//
// Returns the source text of a dynamic function, owned by the caller: the prefix, ` anonymous(`,
// the parameters joined by ",", then "\n) {\n", the body and "\n}", which is also what the
// function's toString returns (CreateDynamicFunction steps 11 to 16).
//
pub fn dynamic_function_source(
    gpa: Allocator,
    kind: DynamicFunctionKind,
    parameters: []const []const u8,
    body: []const u8,
) Allocator.Error![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(gpa);
    try text.appendSlice(gpa, dynamic_function_prefix(kind));
    try text.appendSlice(gpa, " anonymous(");
    for (parameters, 0..) |parameter, index| {
        if (index != 0) {
            try text.append(gpa, ',');
        }
        try text.appendSlice(gpa, parameter);
    }
    try text.appendSlice(gpa, "\n) {\n");
    try text.appendSlice(gpa, body);
    try text.appendSlice(gpa, "\n}");
    return text.toOwnedSlice(gpa);
}

test {
    _ = @import("jit-compiler.test.zig");
}
