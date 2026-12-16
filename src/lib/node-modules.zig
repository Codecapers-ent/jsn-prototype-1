//
// The built-in Node.js modules jsn gives, such as node:path, which a program imports as
// `node:<name>` or by the bare name. Each is a JavaScript module in src/node, built into the
// compiler with @embedFile and compiled into a program that imports it, like any module of the
// program, so the executable holds only the built-in modules the program uses and runs them as
// machine code. docs/node-modules.md explains how they work.
//

const std = @import("std");

const assert = std.debug.assert;

//
// One built-in module: its name without the `node:` scheme, such as `path/posix`, its
// JavaScript source, and whether it is internal: a part of jsn's own machinery, such as the
// CommonJS loader, which only the built-in modules and the source the compiler writes around a
// CommonJS module can import, by its `node:` path alone.
//
pub const NodeModule = struct {
    name: []const u8,
    source: []const u8,
    is_internal: bool = false,
};

//
// Every built-in module, by name.
//
pub const modules = [_]NodeModule{
    .{ .name = "events", .source = @embedFile("../node/events.js") },
    .{ .name = "internal/commonjs", .source = @embedFile("../node/internal/commonjs.js"), .is_internal = true },
    .{ .name = "internal/errors", .source = @embedFile("../node/internal/errors.js"), .is_internal = true },
    .{ .name = "module", .source = @embedFile("../node/module.js") },
    .{ .name = "path", .source = @embedFile("../node/path.js") },
    .{ .name = "path/posix", .source = @embedFile("../node/path-posix.js") },
    .{ .name = "path/win32", .source = @embedFile("../node/path-win32.js") },
    .{ .name = "querystring", .source = @embedFile("../node/querystring.js") },
};

//
// The prefix of the module path of every built-in module, and of the specifiers that name one.
//
pub const scheme = "node:";

//
// Returns the module path of the built-in module `specifier` names, `node:<name>`, when it
// names one: as `node:<name>`, or as the bare `<name>`. Returns null for any other specifier,
// such as a relative path, a bare name jsn has no module for, or `node:` with an unknown name.
// The result is a constant, owned by no one.
//
pub fn module_path(specifier: []const u8) ?[]const u8 {
    const name = if (std.mem.startsWith(u8, specifier, scheme))
        specifier[scheme.len..]
    else
        specifier;
    const index = index_of(name) orelse return null;
    if (modules[index].is_internal) {
        return null;
    }
    return paths[index];
}

//
// Returns the module path of the internal built-in module `specifier` names, which must be its
// whole `node:` path, such as `node:internal/commonjs`, or null when it names none.
//
pub fn internal_module_path(specifier: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, specifier, scheme)) {
        return null;
    }
    const index = index_of(specifier[scheme.len..]) orelse return null;
    if (!modules[index].is_internal) {
        return null;
    }
    return paths[index];
}

//
// Returns the source of the built-in module at `path`, a module path module_path returned, or
// null when `path` is not the module path of a built-in module.
//
pub fn source_of(path: []const u8) ?[]const u8 {
    if (!is_builtin_path(path)) {
        return null;
    }
    const index = index_of(path[scheme.len..]) orelse return null;
    return modules[index].source;
}

//
// Returns whether `path`, a module path the compiler resolved, would be read as a built-in
// module: whether it starts with `node:`. A file whose relative path starts with `node:` must be
// named another way, which __compile_resolve_specifier does by keeping its leading `./`.
//
pub fn is_builtin_path(path: []const u8) bool {
    return std.mem.startsWith(u8, path, scheme);
}

//
// Returns the index in `modules` of the built-in module named `name`, without the scheme, or
// null.
//
pub fn index_of(name: []const u8) ?usize {
    for (modules, 0..) |node_module, index| {
        if (std.mem.eql(u8, node_module.name, name)) {
            assert(node_module.source.len > 0);
            return index;
        }
    }
    return null;
}

//
// The module path of each built-in module, `node:` and its name, in the order of `modules`.
//
pub const paths = blk: {
    var result: [modules.len][]const u8 = undefined;
    for (modules, 0..) |node_module, index| {
        result[index] = scheme ++ node_module.name;
    }
    break :blk result;
};

test {
    _ = @import("node-modules.test.zig");
}
