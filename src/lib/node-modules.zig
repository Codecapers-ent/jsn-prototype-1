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
    .{ .name = "assert", .source = @embedFile("../node/assert.js") },
    .{ .name = "buffer", .source = @embedFile("../node/buffer.js") },
    .{ .name = "events", .source = @embedFile("../node/events.js") },
    .{ .name = "internal/assert/myers_diff", .source = @embedFile("../node/internal/assert/myers_diff.js"), .is_internal = true },
    .{ .name = "internal/buffer", .source = @embedFile("../node/internal/buffer.js"), .is_internal = true },
    .{ .name = "internal/buffer-binding", .source = @embedFile("../node/internal/buffer-binding.js"), .is_internal = true },
    .{ .name = "internal/commonjs", .source = @embedFile("../node/internal/commonjs.js"), .is_internal = true },
    .{ .name = "internal/errors", .source = @embedFile("../node/internal/errors.js"), .is_internal = true },
    .{ .name = "internal/globals/abort", .source = @embedFile("../node/internal/globals/abort.js"), .is_internal = true },
    .{ .name = "internal/globals/buffer", .source = @embedFile("../node/internal/globals/buffer.js"), .is_internal = true },
    .{ .name = "internal/globals/clone", .source = @embedFile("../node/internal/globals/clone.js"), .is_internal = true },
    .{ .name = "internal/globals/dom-exception", .source = @embedFile("../node/internal/globals/dom-exception.js"), .is_internal = true },
    .{ .name = "internal/globals/encoding", .source = @embedFile("../node/internal/globals/encoding.js"), .is_internal = true },
    .{ .name = "internal/globals/event-target", .source = @embedFile("../node/internal/globals/event-target.js"), .is_internal = true },
    .{ .name = "internal/globals/process", .source = @embedFile("../node/internal/globals/process.js"), .is_internal = true },
    .{ .name = "internal/mime", .source = @embedFile("../node/internal/mime.js"), .is_internal = true },
    .{ .name = "internal/primordials", .source = @embedFile("../node/internal/primordials.js"), .is_internal = true },
    .{ .name = "internal/typescript-decorators", .source = @embedFile("../node/internal/typescript-decorators.js"), .is_internal = true },
    .{ .name = "internal/util/colors", .source = @embedFile("../node/internal/util/colors.js"), .is_internal = true },
    .{ .name = "internal/util/comparisons", .source = @embedFile("../node/internal/util/comparisons.js"), .is_internal = true },
    .{ .name = "internal/util/debounce", .source = @embedFile("../node/internal/util/debounce.js"), .is_internal = true },
    .{ .name = "internal/util/diff", .source = @embedFile("../node/internal/util/diff.js"), .is_internal = true },
    .{ .name = "internal/util/parse_args/parse_args", .source = @embedFile("../node/internal/util/parse_args/parse_args.js"), .is_internal = true },
    .{ .name = "internal/util/parse_args/utils", .source = @embedFile("../node/internal/util/parse_args/utils.js"), .is_internal = true },
    .{ .name = "internal/util/throttle", .source = @embedFile("../node/internal/util/throttle.js"), .is_internal = true },
    .{ .name = "internal/util/types", .source = @embedFile("../node/internal/util/types.js"), .is_internal = true },
    .{ .name = "internal/warnings", .source = @embedFile("../node/internal/warnings.js"), .is_internal = true },
    .{ .name = "module", .source = @embedFile("../node/module.js") },
    .{ .name = "path", .source = @embedFile("../node/path.js") },
    .{ .name = "path/posix", .source = @embedFile("../node/path-posix.js") },
    .{ .name = "path/win32", .source = @embedFile("../node/path-win32.js") },
    .{ .name = "process", .source = @embedFile("../node/process.js") },
    .{ .name = "querystring", .source = @embedFile("../node/querystring.js") },
    .{ .name = "string_decoder", .source = @embedFile("../node/string-decoder.js") },
    .{ .name = "timers", .source = @embedFile("../node/timers.js") },
    .{ .name = "timers/promises", .source = @embedFile("../node/timers-promises.js") },
    .{ .name = "util", .source = @embedFile("../node/util.js") },
    .{ .name = "util/types", .source = @embedFile("../node/util-types.js") },
};

//
// The prefix of the module path of every built-in module, and of the specifiers that name one.
//
pub const scheme = "node:";

//
// The start of the module path of every internal module that defines globals: a module that
// puts names such as EventTarget or atob on the global object when it runs. The runtime runs
// each one the program holds before its entry module.
//
pub const globals_prefix = scheme ++ "internal/globals/";

//
// A module that defines globals: its name without the `node:` scheme, and the global names it
// defines.
//
pub const GlobalModule = struct {
    name: []const u8,
    globals: []const []const u8,
};

//
// Every module that defines globals. A program holds one when one of its modules names one of
// its globals, or names globalThis or global, through which code can reach any of them. The
// bit of global_modules[i] in a mask is 1 << i.
//
pub const global_modules = [_]GlobalModule{
    .{ .name = "internal/globals/abort", .globals = &.{ "AbortController", "AbortSignal" } },
    .{ .name = "internal/globals/buffer", .globals = &.{"Buffer"} },
    .{ .name = "internal/globals/clone", .globals = &.{"structuredClone"} },
    .{ .name = "internal/globals/dom-exception", .globals = &.{"DOMException"} },
    .{ .name = "internal/globals/encoding", .globals = &.{ "TextEncoder", "TextDecoder", "atob", "btoa" } },
    .{ .name = "internal/globals/event-target", .globals = &.{ "Event", "EventTarget", "CustomEvent" } },
    .{ .name = "internal/globals/process", .globals = &.{"process"} },
};

//
// A mask with the bit of every module in global_modules.
//
pub const all_global_modules: u64 = (1 << global_modules.len) - 1;

//
// Returns the mask of the modules a program needs when its code names the global `name`: the
// bit of the module that defines it, every bit for globalThis and global, or 0 for a name none
// defines.
//
pub fn global_module_mask(name: []const u8) u64 {
    if (std.mem.eql(u8, name, "globalThis") or std.mem.eql(u8, name, "global")) {
        return all_global_modules;
    }
    for (global_modules, 0..) |global_module, index| {
        for (global_module.globals) |global_name| {
            if (std.mem.eql(u8, global_name, name)) {
                return @as(u64, 1) << @intCast(index);
            }
        }
    }
    return 0;
}

//
// Returns the module path of global_modules[index], `node:` and its name.
//
pub fn global_module_path(index: usize) []const u8 {
    assert(index < global_modules.len);
    return global_paths[index];
}

//
// Returns whether the module at `path` is one that defines globals.
//
pub fn defines_globals(path: []const u8) bool {
    return std.mem.startsWith(u8, path, globals_prefix);
}

//
// The module path of each module in global_modules, in its order.
//
const global_paths = blk: {
    assert(global_modules.len <= 64);
    var result: [global_modules.len][]const u8 = undefined;
    for (global_modules, 0..) |global_module, index| {
        result[index] = scheme ++ global_module.name;
    }
    break :blk result;
};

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
