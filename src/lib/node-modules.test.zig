//
// Tests the table of built-in Node.js modules: resolving their specifiers, finding their
// native descriptions and telling their module paths from file paths.
//

const std = @import("std");
const node_modules = @import("node-modules.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

//
// Checks a `node:` specifier and a bare name both resolve to the module path `node:<name>`,
// also for a module whose name has a slash.
//
test "module_path resolves node: and bare specifiers" {
    try expectEqualStrings("node:assert", node_modules.module_path("node:assert").?);
    try expectEqualStrings("node:assert", node_modules.module_path("assert").?);
    try expectEqualStrings("node:path", node_modules.module_path("node:path").?);
    try expectEqualStrings("node:path", node_modules.module_path("path").?);
    try expectEqualStrings("node:path/posix", node_modules.module_path("node:path/posix").?);
    try expectEqualStrings("node:path/win32", node_modules.module_path("path/win32").?);
    try expectEqualStrings("node:perf_hooks", node_modules.module_path("perf_hooks").?);
    try expectEqualStrings("node:async_hooks", node_modules.module_path("async_hooks").?);
}

//
// Checks a specifier that names no built-in module resolves to nothing: a relative path, an
// unknown name with and without the scheme, and the scheme alone.
//
test "module_path gives null for other specifiers" {
    try expectEqual(null, node_modules.module_path("./path"));
    try expectEqual(null, node_modules.module_path("node:no-such-module"));
    try expectEqual(null, node_modules.module_path("no-such-module"));
    try expectEqual(null, node_modules.module_path("node:"));
}

//
// Checks native_of gives the description of a native module, with its exports and
// dependencies, and nothing for an unknown module or a file path. Every module in the table
// is native, since embedded JavaScript is banned.
//
test "native_of finds the description of a native module" {
    const posix = node_modules.native_of("node:path/posix").?;
    try expect(posix.exports.len > 1);
    try expectEqualStrings("default", posix.exports[0]);
    try expectEqual(@as(usize, 1), posix.dependencies.len);
    try expectEqualStrings("node:path", posix.dependencies[0]);
    const buffer = node_modules.native_of("node:internal/globals/buffer").?;
    try expectEqual(@as(usize, 0), buffer.exports.len);
    const path_module = node_modules.native_of("node:path").?;
    try expectEqualStrings("default", path_module.exports[0]);
    try expectEqual(@as(usize, 0), path_module.dependencies.len);
    try expectEqual(null, node_modules.native_of("path/posix"));
    try expectEqual(null, node_modules.native_of("node:no-such-module"));
    for (node_modules.modules) |node_module| {
        const path = node_modules.paths[node_modules.index_of(node_module.name).?];
        try expect(node_modules.native_of(path) != null);
    }
}

//
// Checks is_builtin_path tells a module path with the scheme from a file path.
//
test "is_builtin_path" {
    try expect(node_modules.is_builtin_path("node:path"));
    try expect(node_modules.is_builtin_path("node:anything"));
    try expect(!node_modules.is_builtin_path("./node:path"));
    try expect(!node_modules.is_builtin_path("path"));
}

//
// Checks index_of finds every module by its name and gives null for an unknown one, and that
// every module's path is the scheme and its name.
//
test "index_of and paths" {
    for (node_modules.modules, 0..) |node_module, index| {
        try expectEqual(index, node_modules.index_of(node_module.name).?);
        try expectEqualStrings(node_module.name, node_modules.paths[index]["node:".len..]);
        try expect(node_modules.is_builtin_path(node_modules.paths[index]));
    }
    try expectEqual(null, node_modules.index_of("no-such-module"));
}

//
// Checks an internal module resolves only from its full `node:` path, is no ordinary built-in
// module, and that internal_module_path gives null for any other specifier.
//
test "internal_module_path resolves only internal modules" {
    try expectEqualStrings("node:internal/commonjs", node_modules.internal_module_path("node:internal/commonjs").?);
    try expectEqual(null, node_modules.internal_module_path("internal/commonjs"));
    try expectEqual(null, node_modules.internal_module_path("node:path"));
    try expectEqual(null, node_modules.internal_module_path("node:nothing"));
    try expectEqual(null, node_modules.module_path("node:internal/commonjs"));
    try expectEqualStrings("node:module", node_modules.module_path("module").?);
}

//
// Checks global_module_mask gives the bit of the module that defines a global, every bit for
// globalThis and global, and 0 for a name no module defines.
//
test "global_module_mask finds the module that defines a global" {
    const abort_mask = node_modules.global_module_mask("AbortController");
    try expectEqual(abort_mask, node_modules.global_module_mask("AbortSignal"));
    try expectEqual(@as(u64, 1), @popCount(abort_mask));
    const index = @ctz(abort_mask);
    try expectEqualStrings("node:internal/globals/abort", node_modules.global_module_path(index));
    try expectEqual(node_modules.all_globals_mask, node_modules.global_module_mask("globalThis"));
    try expectEqual(node_modules.all_globals_mask, node_modules.global_module_mask("global"));
    const performance_mask = node_modules.global_module_mask("performance");
    try expectEqual(performance_mask, node_modules.global_module_mask("PerformanceObserver"));
    try expectEqual(@as(u64, 1), @popCount(performance_mask));
    try expectEqual(@as(u64, 0), node_modules.global_module_mask("console"));
    try expectEqual(@as(u64, 0), node_modules.global_module_mask("myVariable"));
}

//
// Checks every module that defines globals is a built-in internal module whose path
// defines_globals recognises, and that no other path is one.
//
test "every global module is an internal module that defines globals" {
    for (node_modules.global_modules, 0..) |global_module, index| {
        const path = node_modules.global_module_path(index);
        try expect(node_modules.defines_globals(path));
        try expectEqualStrings(path, node_modules.internal_module_path(path).?);
        // Only the module of process.stdin, which is no global of its own, defines none.
        const is_standard_input = @as(u64, 1) << @intCast(index) == node_modules.standard_input_mask;
        try expectEqual(is_standard_input, global_module.globals.len == 0);
        for (global_module.globals) |name| {
            try expectEqual(@as(u64, 1) << @intCast(index), node_modules.global_module_mask(name));
        }
    }
    try expect(!node_modules.defines_globals("node:events"));
    try expect(!node_modules.defines_globals("node:internal/errors"));
    try expect(!node_modules.defines_globals("lib/internal/globals/abort.js"));
}
