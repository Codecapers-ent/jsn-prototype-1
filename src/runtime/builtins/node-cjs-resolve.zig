//
// How node v26.15.0's CommonJS loader finds the file a request names, translated function by
// function from lib/internal/modules/cjs/loader.js: Module._resolveFilename, Module._findPath,
// Module._resolveLookupPaths, tryPackage, tryFile, tryExtensions, trySelf, resolveExports,
// resolveExpansion, finalizeEsmResolution and createEsmNotFoundErr, with resolveAsCommonJS and
// decorateErrorWithCommonJSHints from lib/internal/modules/esm/resolve.js, which ask it for the
// file a failed import may have meant. node-commonjs.zig calls it for a request the compiler
// could not see. docs/module-formats.md explains what a program resolves while it runs.
//
// The modules compiled into the program count as files where they were when it was compiled
// (compiled_stat in node-package-json.zig), whether or not the files are still there.
//
// The departures from node:
//
// - The global folders (Module.globalPaths, from NODE_PATH and the home folder) are not looked in,
//   as the compiler does not look in them: node's documentation keeps them for old code.
// - tryPackage does not warn of an invalid "main" (DEP0128), since jsn leaves out what node
//   deprecates.
// - A program has no command line options for the loader, so symbolic links are always followed
//   and no package map is read, and Module._extensions, which jsn leaves out, stands as node
//   fills it.
//

const std = @import("std");
const errors = @import("../errors.zig");
const esm_resolve = @import("node-esm-resolve.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const package_json = @import("node-package-json.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

pub const Resolver = esm_resolve.Resolver;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const null_value = value_module.null_value;

//
// The keys of node's Module._extensions, in order.
//
const extensions = [_][]const u8{ ".js", ".json", ".node" };

//
// What the resolution reads of the module that makes a request.
//
pub const Parent = struct {
    //
    // The module's filename, or null for a module without one.
    //
    filename: ?[]const u8,

    //
    // The module's paths: the node_modules folders a bare name is looked for in.
    //
    paths: []const []const u8,
};

//
// Joins `parts` into the arena.
//
pub fn concat(resolver: *const Resolver, parts: []const []const u8) []const u8 {
    return std.mem.concat(resolver.arena, u8, parts) catch package_json.out_of_memory(resolver.rt);
}

//
// Moves `text`, which package_json's functions allocated, into the arena.
//
pub fn keep(resolver: *const Resolver, text: []u8) []const u8 {
    defer package_json.allocator_of(resolver.rt).free(text);
    return concat(resolver, &.{text});
}

//
// Returns the text of the string `value`, which the arena holds.
//
pub fn keep_value(resolver: *const Resolver, value: Value) []const u8 {
    return keep(resolver, package_json.utf8_of(resolver.rt, value));
}

//
// path.resolve(...parts).
//
pub fn resolve_path(resolver: *const Resolver, parts: []const []const u8) Thrown![]const u8 {
    return keep(resolver, try package_json.resolve_path(resolver.rt, parts));
}

//
// isRelative(path).
//
pub fn is_relative(rt: *Runtime, path: []const u8) bool {
    if (path.len == 0 or path[0] != '.') {
        return false;
    }
    return path.len == 1 or std.mem.eql(u8, path, "..") or std.mem.startsWith(u8, path, "./") or
        std.mem.startsWith(u8, path, "../") or std.mem.startsWith(u8, path, "..\\") or
        (package_json.is_windows(rt) and std.mem.startsWith(u8, path, ".\\"));
}

//
// Returns whether path.normalize(path), of a relative path, starts with `..`.
//
pub fn leaves_folder(resolver: *const Resolver, path: []const u8) bool {
    var kept: std.ArrayList([]const u8) = .empty;
    const separators = if (package_json.is_windows(resolver.rt)) "/\\" else "/";
    var segments = std.mem.splitAny(u8, path, separators);
    while (segments.next()) |segment| {
        if (segment.len == 0 or std.mem.eql(u8, segment, ".")) {
            continue;
        }
        if (std.mem.eql(u8, segment, "..") and kept.items.len > 0 and
            !std.mem.eql(u8, kept.items[kept.items.len - 1], ".."))
        {
            _ = kept.pop();
            continue;
        }
        kept.append(resolver.arena, segment) catch package_json.out_of_memory(resolver.rt);
    }
    return kept.items.len > 0 and std.mem.startsWith(u8, kept.items[0], "..");
}

//
// Whether node's _findPath takes `request` for one with a trailing slash: it ends in `/`, or is or
// ends in a `.` or `..` segment.
//
pub fn has_trailing_slash(request: []const u8) bool {
    return std.mem.endsWith(u8, request, "/") or std.mem.eql(u8, request, ".") or
        std.mem.endsWith(u8, request, "/.") or std.mem.eql(u8, request, "..") or
        std.mem.endsWith(u8, request, "/..");
}

//
// The package.json in the folder `directory`, as _readPackage(requestPath) reads it, or null when
// there is none. The caller frees it with the runtime's allocator.
//
pub fn read_package(resolver: *const Resolver, directory: []const u8) Thrown!?package_json.PackageScope {
    const rt = resolver.rt;
    const path = try resolve_path(resolver, &.{ directory, "package.json" });
    const config = try package_json.get_package_json(rt, resolver.state, path, null);
    if (config == null_value) {
        return null;
    }
    return try package_json.scope_of_serialized(rt, config);
}

//
// createEsmNotFoundErr(request, path), thrown.
//
pub fn throw_esm_not_found(resolver: *const Resolver, request: []const u8, path: ?[]const u8) Thrown {
    const rt = resolver.rt;
    const made = errors.create_error(rt, .@"error", concat(resolver, &.{ "Cannot find module '", request, "'" }));
    node_shared.define_data(rt, made, "code", node_shared.text_value(rt, "MODULE_NOT_FOUND"), attribute.default_data);
    if (path) |held| {
        if (held.len > 0) {
            node_shared.define_data(rt, made, "path", package_json.text_value(rt, held), attribute.default_data);
        }
    }
    return runtime_state.throw_value(rt, made);
}

//
// tryPackage(requestPath, exts, isMain, originalPath), or null for false.
//
pub fn try_package(resolver: *const Resolver, request_path: []const u8, original_path: []const u8) Thrown!?[]const u8 {
    const rt = resolver.rt;
    const index_path = try resolve_path(resolver, &.{ request_path, "index" });
    const scope = try read_package(resolver, request_path) orelse return try_extensions(resolver, index_path);
    defer scope.deinit(package_json.allocator_of(rt));
    const main = scope.main orelse "";
    if (main.len == 0) {
        return try_extensions(resolver, index_path);
    }
    const filename = try resolve_path(resolver, &.{ request_path, main });
    if (try try_file(resolver, filename)) |found| {
        return found;
    }
    if (try try_extensions(resolver, filename)) |found| {
        return found;
    }
    if (try try_extensions(resolver, try resolve_path(resolver, &.{ filename, "index" }))) |found| {
        return found;
    }
    if (try try_extensions(resolver, index_path)) |found| {
        return found;
    }
    const made = errors.create_error(rt, .@"error", concat(resolver, &.{
        "Cannot find module '",
        filename,
        "'. Please verify that the package.json has a valid \"main\" entry",
    }));
    node_shared.define_data(rt, made, "code", node_shared.text_value(rt, "MODULE_NOT_FOUND"), attribute.default_data);
    node_shared.define_data(rt, made, "path", package_json.text_value(rt, scope.path), attribute.default_data);
    node_shared.define_data(rt, made, "requestPath", package_json.text_value(rt, original_path), attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// tryFile(requestPath, isMain): the real path of the file at `request_path`, or null when no file
// is there.
//
pub fn try_file(resolver: *const Resolver, request_path: []const u8) Thrown!?[]const u8 {
    if (package_json.internal_module_stat(resolver.rt, request_path) != 0) {
        return null;
    }
    return keep(resolver, try package_json.real_path(resolver.rt, request_path));
}

//
// tryExtensions(basePath, exts, isMain), or null for false.
//
pub fn try_extensions(resolver: *const Resolver, base_path: []const u8) Thrown!?[]const u8 {
    for (extensions) |extension| {
        if (try try_file(resolver, concat(resolver, &.{ base_path, extension }))) |found| {
            return found;
        }
    }
    return null;
}

//
// trySelf(parentPath, request, conditions), or null for false.
//
pub fn try_self(resolver: *const Resolver, parent_path: ?[]const u8, request: []const u8) Thrown!?[]const u8 {
    const rt = resolver.rt;
    const checked_path = parent_path orelse return null;
    if (checked_path.len == 0) {
        return null;
    }
    const scope = try nearest_package(resolver, checked_path) orelse return null;
    defer scope.deinit(package_json.allocator_of(rt));
    const exports = scope.exports orelse return null;
    const name = scope.name orelse return null;
    if (!std.mem.startsWith(u8, request, name)) {
        return null;
    }
    const rest = request[name.len..];
    if (rest.len > 0 and rest[0] != '/') {
        return null;
    }
    const expansion = concat(resolver, &.{ ".", rest });
    // resolveExpansion(expansion, pkg.path, pkg.data, parentPath, conditions)
    const package_path = package_json.dirname(rt, scope.path) orelse ".";
    const package_json_url = keep(resolver, try package_json.path_to_file_url(rt, resolver.state, scope.path));
    const base = keep(resolver, try package_json.path_to_file_url(rt, resolver.state, checked_path));
    return resolve_in_exports(resolver, package_json_url, expansion, exports, base, checked_path, package_path) catch |failure| {
        if (esm_resolve.pending_has_code(rt, "ERR_MODULE_NOT_FOUND")) {
            _ = package_json.take_exception(rt);
            return throw_esm_not_found(resolver, expansion, package_path);
        }
        return failure;
    };
}

//
// The package.json nearest above `path`, as getNearestParentPackageJSON finds it, or null. The
// caller frees it with the runtime's allocator.
//
pub fn nearest_package(resolver: *const Resolver, path: []const u8) Thrown!?package_json.PackageScope {
    const rt = resolver.rt;
    const found = try package_json.get_nearest_parent_package_json(rt, resolver.state, path);
    if (found == null_value) {
        return null;
    }
    const config_path = keep(resolver, package_json.utf8_of(rt, found));
    const config = try package_json.get_package_json(rt, resolver.state, config_path, null);
    if (config == null_value) {
        return null;
    }
    return try package_json.scope_of_serialized(rt, config);
}

//
// finalizeEsmResolution(packageExportsResolve(packageJSONUrl, expansion, pkg, base, conditions),
// parentPath, pkgPath), where `exports` is the text of pkg's "exports".
//
pub fn resolve_in_exports(
    resolver: *const Resolver,
    package_json_url: []const u8,
    expansion: []const u8,
    exports: []const u8,
    base: ?[]const u8,
    parent_path: ?[]const u8,
    package_path: []const u8,
) Thrown![]const u8 {
    const map = try esm_resolve.map_value(resolver.rt, exports);
    const resolved = try esm_resolve.package_exports_resolve(resolver, package_json_url, expansion, map, base);
    return finalize_esm_resolution(resolver, resolved, parent_path, package_path);
}

//
// finalizeEsmResolution(resolved, parentPath, pkgPath).
//
pub fn finalize_esm_resolution(
    resolver: *const Resolver,
    resolved: []const u8,
    parent_path: ?[]const u8,
    package_path: ?[]const u8,
) Thrown![]const u8 {
    const rt = resolver.rt;
    if (package_json.has_encoded_separator(resolved)) {
        return package_json.throw_coded(rt, resolver.state, "ERR_INVALID_MODULE_SPECIFIER", &.{
            package_json.text_value(rt, resolved),
            node_shared.text_value(rt, "must not include encoded \"/\" or \"\\\" characters"),
            if (parent_path) |path| package_json.text_value(rt, path) else null_value,
        });
    }
    const filename = keep(resolver, try package_json.file_url_to_path(rt, resolver.state, resolved));
    return try try_file(resolver, filename) orelse throw_esm_not_found(resolver, filename, package_path);
}

//
// resolveExports(nmPath, request, conditions), or null for undefined.
//
pub fn resolve_exports(resolver: *const Resolver, modules_path: []const u8, request: []const u8) Thrown!?[]const u8 {
    const rt = resolver.rt;
    const name_length = package_name_length(request) orelse return null;
    const package_path = try resolve_path(resolver, &.{ modules_path, request[0..name_length] });
    const scope = try read_package(resolver, package_path) orelse return null;
    defer scope.deinit(package_json.allocator_of(rt));
    const exports = scope.exports orelse return null;
    const config_path = concat(resolver, &.{ package_path, "/package.json" });
    const package_json_url = keep(resolver, try package_json.path_to_file_url(rt, resolver.state, config_path));
    const expansion = concat(resolver, &.{ ".", request[name_length..] });
    return resolve_in_exports(resolver, package_json_url, expansion, exports, null, null, package_path) catch |failure| {
        if (esm_resolve.pending_has_code(rt, "ERR_MODULE_NOT_FOUND")) {
            _ = package_json.take_exception(rt);
            return throw_esm_not_found(resolver, request, config_path);
        }
        return failure;
    };
}

//
// The length of the package name EXPORTS_PATTERN, /^((?:@[^/\\%]+\/)?[^./\\%][^/\\%]*)(\/.*)?$/,
// matches at the start of `request`, or null when it matches nothing.
//
pub fn package_name_length(request: []const u8) ?usize {
    var position: usize = 0;
    if (request.len > 0 and request[0] == '@') {
        const end = std.mem.indexOfAny(u8, request, "/\\%") orelse request.len;
        if (end < request.len and request[end] == '/' and end > 1) {
            position = end + 1;
        }
    }
    if (position == request.len or std.mem.indexOfScalar(u8, "./\\%", request[position]) != null) {
        return null;
    }
    const end = std.mem.indexOfAnyPos(u8, request, position, "/\\%") orelse request.len;
    if (end < request.len and request[end] != '/') {
        return null;
    }
    // `.` matches no line terminator.
    if (std.mem.indexOfAny(u8, request[end..], "\n\r") != null) {
        return null;
    }
    return end;
}

//
// Module._findPath(request, paths, isMain, conditions), or null for false.
//
pub fn find_path(resolver: *const Resolver, request: []const u8, given_paths: []const []const u8) Thrown!?[]const u8 {
    const rt = resolver.rt;
    const absolute_request = package_json.is_absolute(rt, request);
    const paths: []const []const u8 = if (absolute_request) &.{""} else given_paths;
    if (paths.len == 0) {
        return null;
    }
    const cache = try node_shared.state_get(rt, resolver.state, "pathCache");
    const key = try path_cache_key(resolver, request, paths);
    const entry = try node_shared.call_map(rt, cache, "get", &.{key});
    if (value_module.is_string(entry)) {
        return keep(resolver, package_json.utf8_of(rt, entry));
    }
    const trailing_slash = has_trailing_slash(request);
    const inside_path = !(is_relative(rt, request) and leaves_folder(resolver, request));
    for (paths) |current| {
        if (inside_path and current.len > 0 and package_json.internal_module_stat(rt, current) < 1) {
            continue;
        }
        if (!absolute_request) {
            if (try resolve_exports(resolver, current, request)) |found| {
                return found;
            }
        }
        const base_path = try resolve_path(resolver, &.{ current, request });
        const status = package_json.internal_module_stat(rt, base_path);
        var filename: ?[]const u8 = null;
        if (!trailing_slash) {
            if (status == 0) {
                filename = keep(resolver, try package_json.real_path(rt, base_path));
            }
            if (filename == null) {
                filename = try try_extensions(resolver, base_path);
            }
        }
        if (filename == null and status == 1) {
            filename = try try_package(resolver, base_path, request);
        }
        if (filename) |found| {
            _ = try node_shared.call_map(rt, cache, "set", &.{ key, package_json.text_value(rt, found) });
            return found;
        }
    }
    return null;
}

//
// The key Module._pathCache keeps an answer under: the request and the paths, joined by zero
// bytes.
//
pub fn path_cache_key(resolver: *const Resolver, request: []const u8, paths: []const []const u8) Thrown!Value {
    const joined = std.mem.join(resolver.arena, "\x00", paths) catch package_json.out_of_memory(resolver.rt);
    return package_json.text_value(resolver.rt, concat(resolver, &.{ request, "\x00", joined }));
}

//
// Module._resolveLookupPaths(request, parent), for a request that names no built-in module.
//
pub fn resolve_lookup_paths(resolver: *const Resolver, request: []const u8, parent: *const Parent) []const []const u8 {
    const windows = package_json.is_windows(resolver.rt);
    if (request.len == 0 or request[0] != '.' or
        (request.len > 1 and request[1] != '.' and request[1] != '/' and (!windows or request[1] != '\\')))
    {
        return parent.paths;
    }
    const directory = if (parent.filename) |filename| package_json.dirname(resolver.rt, filename) orelse "." else ".";
    const paths = resolver.arena.alloc([]const u8, 1) catch package_json.out_of_memory(resolver.rt);
    paths[0] = concat(resolver, &.{directory});
    return paths;
}

//
// Module._resolveFilename(request, parent, isMain, options) for a request that names no built-in
// module, where `option_paths` are the lookup paths options.paths gave, or null without them.
// Returns null where node throws its MODULE_NOT_FOUND error with the require stack.
//
pub fn resolve_filename(
    resolver: *const Resolver,
    request: []const u8,
    parent: *const Parent,
    option_paths: ?[]const []const u8,
) Thrown!?[]const u8 {
    const rt = resolver.rt;
    const paths = option_paths orelse resolve_lookup_paths(resolver, request, parent);
    if (request.len > 0 and request[0] == '#') {
        if (parent.filename) |filename| {
            if (try nearest_package(resolver, filename)) |scope| {
                defer scope.deinit(package_json.allocator_of(rt));
                if (scope.imports != null) {
                    return try resolve_import_name(resolver, request, filename, scope.path);
                }
            }
        }
    }
    if (try try_self(resolver, parent.filename, request)) |found| {
        const cache = try node_shared.state_get(rt, resolver.state, "pathCache");
        const key = try path_cache_key(resolver, request, paths);
        _ = try node_shared.call_map(rt, cache, "set", &.{ key, package_json.text_value(rt, found) });
        return found;
    }
    return find_path(resolver, request, paths);
}

//
// The part of Module._resolveFilename for a `#` request from a file whose package.json, at
// `package_path`, has "imports".
//
pub fn resolve_import_name(
    resolver: *const Resolver,
    request: []const u8,
    parent_path: []const u8,
    package_path: []const u8,
) Thrown![]const u8 {
    const rt = resolver.rt;
    const base = keep(resolver, try package_json.path_to_file_url(rt, resolver.state, parent_path));
    const resolved = esm_resolve.package_imports_resolve(resolver, request, base) catch |failure| {
        if (esm_resolve.pending_has_code(rt, "ERR_MODULE_NOT_FOUND")) {
            _ = package_json.take_exception(rt);
            return throw_esm_not_found(resolver, request, null);
        }
        return failure;
    };
    return finalize_esm_resolution(resolver, resolved, parent_path, package_path);
}

//
// resolveAsCommonJS(specifier, parentURL) from resolve.js: what to import in place of
// `specifier`, from the file the CommonJS loader finds for it, or null for false.
//
pub fn resolve_as_commonjs(resolver: *const Resolver, specifier: []const u8, parent_url: []const u8) Thrown!?[]const u8 {
    const rt = resolver.rt;
    const parent_path = keep(resolver, try package_json.file_url_to_path(rt, resolver.state, parent_url));
    const found = try resolve_filename(resolver, specifier, &.{
        .filename = null,
        .paths = node_module_paths(resolver, parent_path),
    }, null) orelse return null;
    if (package_json.is_relative_specifier(specifier)) {
        const found_url = keep(resolver, try package_json.path_to_file_url(rt, resolver.state, found));
        const slash = std.mem.lastIndexOfScalar(u8, parent_url, '/').?;
        const relative = std.fs.path.relativePosix(
            resolver.arena,
            "/",
            parent_url["file://".len..slash],
            found_url["file://".len..],
        ) catch package_json.out_of_memory(rt);
        if (std.mem.startsWith(u8, relative, "../")) {
            return relative;
        }
        return concat(resolver, &.{ "./", relative });
    }
    if (specifier.len > 0 and specifier[0] != '/' and specifier[0] != '.') {
        const name = specifier[0 .. std.mem.indexOfScalar(u8, specifier, '/') orelse specifier.len];
        const separator = [_]u8{package_json.native_separator(rt)};
        const needle = concat(resolver, &.{ &separator, "node_modules", &separator, name, &separator });
        const index = std.mem.lastIndexOf(u8, found, needle) orelse
            return keep(resolver, try package_json.path_to_file_url(rt, resolver.state, found));
        return concat(resolver, &.{ name, "/", try encoded_segments(resolver, found[index + needle.len ..]) });
    }
    return found;
}

//
// Returns the segments of `path` through encodeURIComponent, joined by `/`.
//
pub fn encoded_segments(resolver: *const Resolver, path: []const u8) Thrown![]const u8 {
    const separator = package_json.native_separator(resolver.rt);
    var text: std.ArrayList(u8) = .empty;
    for (path) |byte| {
        if (byte == separator) {
            text.append(resolver.arena, '/') catch package_json.out_of_memory(resolver.rt);
        } else if (std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "-_.!~*'()", byte) != null) {
            text.append(resolver.arena, byte) catch package_json.out_of_memory(resolver.rt);
        } else {
            text.print(resolver.arena, "%{X:0>2}", .{byte}) catch package_json.out_of_memory(resolver.rt);
        }
    }
    return text.items;
}

//
// Module._nodeModulePaths(from), for an absolute path.
//
pub fn node_module_paths(resolver: *const Resolver, from: []const u8) []const []const u8 {
    const rt = resolver.rt;
    var paths: std.ArrayList([]const u8) = .empty;
    const separator = [_]u8{package_json.native_separator(rt)};
    var folder = from;
    while (true) {
        if (!std.mem.eql(u8, package_json.basename(rt, folder), "node_modules")) {
            const between: []const u8 = if (std.mem.endsWith(u8, folder, &separator)) "" else &separator;
            const joined = concat(resolver, &.{ folder, between, "node_modules" });
            paths.append(resolver.arena, joined) catch package_json.out_of_memory(rt);
        }
        folder = package_json.dirname(rt, folder) orelse return paths.items;
    }
}

//
// decorateErrorWithCommonJSHints(error, specifier, parentURL) from resolve.js, for the pending
// exception, which stays pending: adds `Did you mean to import "..."?` to its message and its
// stack when the CommonJS loader finds a file for `specifier`.
//
pub fn decorate_with_commonjs_hint(resolver: *const Resolver, specifier: []const u8, parent_url: []const u8) Thrown!void {
    const rt = resolver.rt;
    const thrown = package_json.take_exception(rt);
    const found = resolve_as_commonjs(resolver, specifier, parent_url) catch blk: {
        _ = package_json.take_exception(rt);
        break :blk null;
    };
    if (found) |file| {
        if (!std.mem.eql(u8, file, specifier)) {
            const json = @import("json.zig");
            const shown = try node_shared.call_primordial(rt, json.stringify, value_module.undefined_value, &.{package_json.text_value(rt, file)});
            const hint = concat(resolver, &.{ "Did you mean to import ", keep(resolver, package_json.utf8_of(rt, shown)), "?" });
            const stack = try node_shared.property(rt, thrown, "stack");
            if (value_module.is_string(stack)) {
                const text = keep(resolver, package_json.utf8_of(rt, stack));
                const end = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
                const decorated = concat(resolver, &.{ text[0..end], "\n", hint, text[end..] });
                try node_shared.set_property(rt, thrown, "stack", package_json.text_value(rt, decorated));
            }
            const message = try node_shared.property(rt, thrown, "message");
            const text = keep(resolver, package_json.utf8_of(rt, message));
            const decorated = concat(resolver, &.{ text, "\n", hint });
            try node_shared.set_property(rt, thrown, "message", package_json.text_value(rt, decorated));
        }
    }
    rt.pending_exception = thrown;
}

test {
    _ = @import("node-cjs-resolve.test.zig");
}
