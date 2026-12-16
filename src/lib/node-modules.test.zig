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
    const source = node_modules.source_of("node:path").?;
    try expect(std.mem.indexOf(u8, source, "export default path") != null);
    try expectEqual(null, node_modules.source_of("path"));
    try expectEqual(null, node_modules.source_of("node:no-such-module"));
    try expectEqual(null, node_modules.source_of("lib/path.js"));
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
