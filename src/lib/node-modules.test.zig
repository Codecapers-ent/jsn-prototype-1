//
// Tests the table of built-in Node.js modules: resolving their specifiers, finding their
// sources and telling their module paths from file paths.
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
// Checks source_of gives each built-in module's source by its module path, and nothing for a
// bare name, an unknown module or a file path.
//
test "source_of finds the source of a module path" {
    const assert_source = node_modules.source_of("node:assert").?;
    try expect(std.mem.indexOf(u8, assert_source, "export class AssertionError") != null);
    try expect(std.mem.indexOf(u8, assert_source, "export function fail") != null);
    const source = node_modules.source_of("node:path").?;
    try expect(std.mem.indexOf(u8, source, "export default path") != null);
    try expectEqual(null, node_modules.source_of("path"));
    try expectEqual(null, node_modules.source_of("node:no-such-module"));
    try expectEqual(null, node_modules.source_of("lib/path.js"));
    try expectEqual(null, node_modules.source_of("node:path/posix"));
}

//
// Checks native_of gives the description of a native module, with its exports and
// dependencies, and nothing for a JavaScript module, an unknown module or a file path. Every
// module in the table is one or the other, never both and never neither.
//
test "native_of finds the description of a native module" {
    const posix = node_modules.native_of("node:path/posix").?;
    try expect(posix.exports.len > 1);
    try expectEqualStrings("default", posix.exports[0]);
    try expectEqual(@as(usize, 1), posix.dependencies.len);
    try expectEqualStrings("node:path", posix.dependencies[0]);
    const buffer = node_modules.native_of("node:internal/globals/buffer").?;
    try expectEqual(@as(usize, 0), buffer.exports.len);
    try expectEqual(null, node_modules.native_of("node:path"));
    try expectEqual(null, node_modules.native_of("path/posix"));
    try expectEqual(null, node_modules.native_of("node:no-such-module"));
    for (node_modules.modules) |node_module| {
        const path = node_modules.paths[node_modules.index_of(node_module.name).?];
        const has_source = node_modules.source_of(path) != null;
        const has_native = node_modules.native_of(path) != null;
        try expect(has_source != has_native);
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
    try expectEqual(node_modules.all_global_modules, node_modules.global_module_mask("globalThis"));
    try expectEqual(node_modules.all_global_modules, node_modules.global_module_mask("global"));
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
        try expect(global_module.globals.len > 0);
        for (global_module.globals) |name| {
            try expectEqual(@as(u64, 1) << @intCast(index), node_modules.global_module_mask(name));
        }
    }
    try expect(!node_modules.defines_globals("node:events"));
    try expect(!node_modules.defines_globals("node:internal/errors"));
    try expect(!node_modules.defines_globals("lib/internal/globals/abort.js"));
}
