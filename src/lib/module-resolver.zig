//
// Works out, at compile time, which file a module specifier names, the way Node.js does: built-in
// modules, relative paths, packages in node_modules folders with their "main", "exports" and
// "imports" fields and their conditions, and the file extensions and index files `require`
// tries. It also tells which format a file is in: an ES module, a CommonJS module or JSON, from
// its extension or the "type" of its package.json. It reads files only through the FileSystem
// the compiler gives it, so the unit tests serve files from memory. See docs/module-formats.md.
//

const std = @import("std");
const builtin = @import("builtin");
const url_syntax = @import("url_syntax");
const node_modules = @import("node-modules.zig");
const stack_guard = @import("stack-guard.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

//
// The format a module's source is in.
//
pub const ModuleFormat = enum {
    //
    // An ES module.
    //
    module,

    //
    // A CommonJS module.
    //
    commonjs,

    //
    // A JSON file, whose value is the module's default export.
    //
    json,
};

//
// How a module asks for another, which decides how its specifier is resolved.
//
pub const RequestKind = enum {
    //
    // `import`, `export ... from` or `import()`: the specifier names the file exactly, and a
    // package's "import" condition applies.
    //
    import,

    //
    // `require()`: the resolver also tries the extensions `.js` and `.json` and a folder's
    // package.json "main" and index files, and a package's "require" condition applies.
    //
    require,
};

//
// Reads the files of the program for the resolver. Its functions may be called from several
// workers at once.
//
pub const FileSystem = struct {
    //
    // The state the functions need, passed back to them on every call.
    //
    context: *const anyopaque,

    //
    // Returns the bytes of the file at `path`, owned by the caller, or null when there is no file
    // there or it cannot be read.
    //
    read_file: *const fn (context: *const anyopaque, gpa: Allocator, path: []const u8) Allocator.Error!?[]u8,

    //
    // Returns whether a file, not a folder, is at `path`.
    //
    is_file: *const fn (context: *const anyopaque, gpa: Allocator, path: []const u8) Allocator.Error!bool,
};

//
// How far up the resolver may look and what a module may import.
//
pub const ResolveOptions = struct {
    //
    // How many folders above the folder the paths are relative to the resolver may look in for
    // node_modules folders and package.json files: the number of folders in the absolute path of
    // that folder.
    //
    parent_depth: u32 = 0,

    //
    // Whether the specifier may name an internal built-in module, such as the CommonJS loader:
    // only the built-in modules and the source the compiler writes around a CommonJS module may.
    //
    allows_internal: bool = false,

    //
    // The absolute path of the folder the paths are relative to, or null when it is not known, which
    // leaves a relative specifier in a module at a relative path to be joined as a path.
    //
    base_directory: ?[]const u8 = null,

    //
    // Where the query and the fragment of the URL an import resolves to go, or null when nothing
    // reads them.
    //
    url_suffix: ?*std.ArrayList(u8) = null,
};

//
// The conditions of an import, in the order Node.js gives them.
//
pub const import_conditions = [_][]const u8{ "node", "import", "module-sync", "default" };

//
// The conditions of a require, in the order Node.js gives them.
//
pub const require_conditions = [_][]const u8{ "node", "require", "module-sync", "default" };

//
// Returns the format a file's extension gives: `.mjs` and `.mts` an ES module, `.cjs` and `.cts`
// CommonJS and `.json` JSON. Any other extension leaves it to the file's package.json, so it returns null.
//
pub fn format_of_extension(path: []const u8) ?ModuleFormat {
    assert(path.len > 0);

    if (is_url_path(path)) {
        return switch (url_syntax.data_url.format_of(path)) {
            .json => .json,
            .module, .wasm, .unknown => .module,
        };
    }

    if (std.mem.endsWith(u8, path, ".mjs") or std.mem.endsWith(u8, path, ".mts")) {
        return .module;
    }
    if (std.mem.endsWith(u8, path, ".cjs") or std.mem.endsWith(u8, path, ".cts")) {
        return .commonjs;
    }
    if (std.mem.endsWith(u8, path, ".json")) {
        return .json;
    }
    return null;
}

//
// Returns whether the file at `path` holds TypeScript, by its extension: `.ts`, `.mts`, `.cts` or
// `.tsx`, the extensions TypeScript's compiler and Node.js read as TypeScript. A declaration
// file such as `.d.ts` counts too, since it ends in `.ts`.
//
pub fn is_typescript_path(path: []const u8) bool {
    assert(path.len > 0);

    if (is_url_path(path)) {
        return false;
    }

    for ([_][]const u8{ ".ts", ".mts", ".cts", ".tsx" }) |extension| {
        if (std.mem.endsWith(u8, path, extension)) {
            return true;
        }
    }
    return false;
}

//
// Returns the format the "type" field of the package.json nearest to the file at `path` gives:
// "module" an ES module and "commonjs" CommonJS. Returns null when no package.json is found, or
// the nearest one has no "type", which leaves the format to the file's syntax.
//
pub fn package_type(
    gpa: Allocator,
    file_system: FileSystem,
    path: []const u8,
    options: ResolveOptions,
) Allocator.Error!?ModuleFormat {
    assert(path.len > 0);

    var scope = try find_package_scope(gpa, file_system, path, options) orelse return null;
    defer scope.deinit(gpa);
    const package = scope.parsed.value;
    if (package != .object) {
        return null;
    }
    const type_value = package.object.get("type") orelse return null;
    if (type_value != .string) {
        return null;
    }
    if (std.mem.eql(u8, type_value.string, "module")) {
        return .module;
    }
    if (std.mem.eql(u8, type_value.string, "commonjs")) {
        return .commonjs;
    }
    return null;
}

//
// A package.json the resolver read: its folder and its value.
//
pub const PackageScope = struct {
    //
    // The folder the package.json is in, "" for the folder the paths are relative to. Owned.
    //
    directory: []u8,

    //
    // The parsed package.json.
    //
    parsed: std.json.Parsed(std.json.Value),

    //
    // Frees the folder and the parsed value.
    //
    pub fn deinit(scope: *PackageScope, gpa: Allocator) void {
        gpa.free(scope.directory);
        scope.parsed.deinit();
        scope.* = undefined;
    }
};

//
// Finds the package.json nearest to the file at `path`, looking in its folder and then each
// folder above it, stopping at a node_modules folder as Node.js does. Returns null when there is
// none, or the nearest one is not valid JSON.
//
pub fn find_package_scope(
    gpa: Allocator,
    file_system: FileSystem,
    path: []const u8,
    options: ResolveOptions,
) Allocator.Error!?PackageScope {
    assert(path.len > 0);

    var directory = try directory_of(gpa, path);
    defer gpa.free(directory);
    while (true) {
        if (std.mem.eql(u8, std.fs.path.basenamePosix(directory), "node_modules")) {
            return null;
        }
        if (try read_package(gpa, file_system, directory)) |parsed_value| {
            var parsed = parsed_value;
            errdefer parsed.deinit();
            const owned = try gpa.dupe(u8, directory);
            return .{ .directory = owned, .parsed = parsed };
        }
        const package_path = try join(gpa, directory, "package.json");
        defer gpa.free(package_path);
        if (try file_system.is_file(file_system.context, gpa, package_path)) {
            return null;
        }
        const parent = try parent_directory(gpa, directory, options) orelse return null;
        gpa.free(directory);
        directory = parent;
    }
}

//
// Adds to `found` the path of each package.json node's resolver may read to find the file at `path`:
// the nearest one, and for a file in a package, those of every folder up to its node_modules folder,
// since a package.json with only a "type" can stand between the file and the package's own. `found`
// owns the paths.
//
pub fn find_package_files(
    gpa: Allocator,
    file_system: FileSystem,
    path: []const u8,
    options: ResolveOptions,
    found: *std.ArrayList([]u8),
) Allocator.Error!void {
    assert(path.len > 0);

    const is_in_package = std.mem.startsWith(u8, path, "node_modules/") or
        std.mem.indexOf(u8, path, "/node_modules/") != null;
    var directory = try directory_of(gpa, path);
    defer gpa.free(directory);
    while (!std.mem.eql(u8, std.fs.path.basenamePosix(directory), "node_modules")) {
        try found.ensureUnusedCapacity(gpa, 1);
        const package_path = try join(gpa, directory, "package.json");
        const is_file = file_system.is_file(file_system.context, gpa, package_path) catch |err| {
            gpa.free(package_path);
            return err;
        };
        if (is_file) {
            found.appendAssumeCapacity(package_path);
            if (!is_in_package) {
                return;
            }
        } else {
            gpa.free(package_path);
        }
        const parent = try parent_directory(gpa, directory, options) orelse return;
        gpa.free(directory);
        directory = parent;
    }
}

//
// Reads and parses the package.json in `directory`. Returns null when there is none or it is not
// valid JSON.
//
pub fn read_package(
    gpa: Allocator,
    file_system: FileSystem,
    directory: []const u8,
) Allocator.Error!?std.json.Parsed(std.json.Value) {
    const path = try join(gpa, directory, "package.json");
    defer gpa.free(path);
    const bytes = try file_system.read_file(file_system.context, gpa, path) orelse return null;
    defer gpa.free(bytes);
    return std.json.parseFromSlice(std.json.Value, gpa, bytes, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

//
// Returns the folder of the file at `path`, "" when it has no folder part. The caller owns it.
//
pub fn directory_of(gpa: Allocator, path: []const u8) Allocator.Error![]u8 {
    return gpa.dupe(u8, dirname(on_windows, path) orelse "");
}

//
// The start of the path that stands for a specifier that is a URL the compiler loads nothing from,
// such as one with another scheme, so the module is not found, and the program makes node's error
// for it when it runs.
//
pub const unresolvable_prefix = "data:unresolvable,";

//
// The start of the path that stands for an import of the file at the rest of it, whose extension
// node's loader knows no format for, so it is not loaded either.
//
pub const unknown_extension_prefix = "data:unknown-extension,";

//
// Returns whether node's loader knows no format for the extension of the file at `path`.
//
pub fn has_unknown_extension(path: []const u8) bool {
    return url_syntax.data_url.unknown_extension(path) != null;
}

//
// Returns whether the module path `path` is a URL, whose text the module is compiled from, not the
// path of a file.
//
pub fn is_url_path(path: []const u8) bool {
    return url_syntax.data_url.is_data_url(path);
}

//
// Returns the text of the module at the data: URL `path`, which the caller owns, or null when node's
// loader makes no module of it.
//
pub fn url_module_text(gpa: Allocator, path: []const u8) Allocator.Error!?[]u8 {
    return switch (url_syntax.data_url.format_of(path)) {
        .module, .json => url_syntax.data_url.body_of(gpa, path),
        .wasm, .unknown => null,
    };
}

//
// Returns the path of the module the URL `specifier` names in an import by the module at
// `importer_path`, as moduleResolve and finalizeResolution do in lib/internal/modules/esm/resolve.js
// of node v26.15.0: a specifier that starts with `/`, `./` or `../` is a URL relative to the importing
// module's, and any other is one when it parses as one alone. A file: URL gives the path of its file,
// a data: URL is its own path, and one node finds no file for gives unresolvable_prefix and the
// specifier. Returns null for a specifier that is no URL, and for a relative one in a module whose own
// URL is not known. The caller owns the result.
//
pub fn __resolve_url(
    gpa: Allocator,
    importer_path: []const u8,
    specifier: []const u8,
    options: ResolveOptions,
) Allocator.Error!?[]u8 {
    var base: ?url_syntax.parser.Url = null;
    defer if (base) |*url| url.deinit(gpa);
    if (is_path_specifier(specifier)) {
        const base_url = try __url_of_module(gpa, importer_path, options.base_directory) orelse return null;
        defer gpa.free(base_url);
        base = try url_syntax.parser.parse(gpa, base_url, null);
    }
    var url = try url_syntax.parser.parse(gpa, specifier, if (base) |*held| held else null) orelse {
        return if (base == null) null else try std.mem.concat(gpa, u8, &.{ unresolvable_prefix, specifier });
    };
    defer url.deinit(gpa);
    if (std.mem.eql(u8, url.scheme, "data")) {
        return try url_syntax.parser.serialize(gpa, &url, false);
    }
    if (std.mem.eql(u8, url.scheme, "file")) {
        if (try file_url_path(gpa, on_windows, &url)) |path| {
            errdefer gpa.free(path);
            try __keep_url_suffix(gpa, &url, options);
            return path;
        }
    }
    return try std.mem.concat(gpa, u8, &.{ unresolvable_prefix, specifier });
}

//
// Gives the query and the fragment of `url`, each with the `?` or `#` before it, to
// `options.url_suffix`, in place of what it holds. finalizeResolution copies them to the URL of the
// real file, where an empty one is none.
//
pub fn __keep_url_suffix(gpa: Allocator, url: *const url_syntax.parser.Url, options: ResolveOptions) Allocator.Error!void {
    const suffix = options.url_suffix orelse return;
    suffix.clearRetainingCapacity();
    for ([_]?[]const u8{ url.query, url.fragment }, [_][]const u8{ "?", "#" }) |part, mark| {
        const text = part orelse continue;
        if (text.len > 0) {
            try suffix.appendSlice(gpa, mark);
            try suffix.appendSlice(gpa, text);
        }
    }
}

//
// Returns the URL of the module at `importer_path`, which the caller owns, or null when its path is
// relative to a folder that is not known.
//
pub fn __url_of_module(gpa: Allocator, importer_path: []const u8, base_directory: ?[]const u8) Allocator.Error!?[]u8 {
    if (is_url_path(importer_path) or node_modules.is_builtin_path(importer_path)) {
        return try gpa.dupe(u8, importer_path);
    }
    if (root_length(on_windows, importer_path) == 0 and base_directory == null) {
        return null;
    }
    const path = try resolve_path(gpa, on_windows, base_directory orelse "", importer_path);
    defer gpa.free(path);
    var url: std.ArrayList(u8) = .empty;
    errdefer url.deinit(gpa);
    try url.appendSlice(gpa, if (std.mem.startsWith(u8, path, "//")) "file:" else if (path[0] == '/') "file://" else "file:///");
    // What pathToFileURL escapes, since the URL parser gives these bytes another meaning.
    for (path) |byte| {
        switch (byte) {
            '%', '\\', '\n', '\r', '\t', '?', '#' => try url.print(gpa, "%{X:0>2}", .{byte}),
            else => try url.append(gpa, byte),
        }
    }
    return try url.toOwnedSlice(gpa);
}

//
// Returns the path of the file the file: URL `url` names, with `/` between folders, as fileURLToPath
// gives it (lib/internal/url.js), or null when node finds no file for it: one with a server
// elsewhere than on Windows, with an encoded `/` or `\` or a zero byte in it, or that ends with `/`.
// The caller owns the result.
//
pub fn file_url_path(gpa: Allocator, windows: bool, url: *const url_syntax.parser.Url) Allocator.Error!?[]u8 {
    const pathname = try url_syntax.parser.pathname_of(gpa, url);
    defer gpa.free(pathname);
    for ([_][]const u8{ "%2F", "%5C", "%00" }) |encoded| {
        if (std.ascii.indexOfIgnoreCase(pathname, encoded) != null) {
            return null;
        }
    }
    if (std.mem.endsWith(u8, pathname, "/")) {
        return null;
    }
    const path = try url_syntax.data_url.percent_decode(gpa, pathname);
    const host = url.host orelse "";
    if (!windows) {
        if (host.len == 0) {
            return path;
        }
        gpa.free(path);
        return null;
    }
    defer gpa.free(path);
    if (host.len > 0) {
        return try std.mem.concat(gpa, u8, &.{ "//", host, path });
    }
    if (root_length(true, path[1..]) != 3) {
        return null;
    }
    return try gpa.dupe(u8, path[1..]);
}

//
// Whether the compiler runs on Windows, whose absolute paths start with a drive, as in
// `C:/app/main.js`, or with a server and a share, as in `//server/share/main.js`. The compiler
// writes them with `/` between folders.
//
pub const on_windows = builtin.os.tag == .windows;

//
// Returns how many bytes of `path` are its root: `/`, or on Windows a drive or a share with the `/`
// after it too. Returns 0 for a relative path.
//
pub fn root_length(windows: bool, path: []const u8) usize {
    if (windows and path.len >= 3 and std.ascii.isAlphabetic(path[0]) and path[1] == ':' and path[2] == '/') {
        return 3;
    }
    if (windows and std.mem.startsWith(u8, path, "//")) {
        const server_end = std.mem.indexOfScalarPos(u8, path, 2, '/') orelse return 1;
        const share_end = std.mem.indexOfScalarPos(u8, path, server_end + 1, '/') orelse path.len;
        return @min(share_end + 1, path.len);
    }
    return @intFromBool(path.len > 0 and path[0] == '/');
}

//
// Returns the folder `path` is in, or null for a root and for a name with no folder before it.
//
pub fn dirname(windows: bool, path: []const u8) ?[]const u8 {
    const root = root_length(windows, path);
    if (root <= 1) {
        return std.fs.path.dirnamePosix(path);
    }
    if (root == path.len) {
        return null;
    }
    const last = std.mem.lastIndexOfScalar(u8, path[root..], '/') orelse return path[0..root];
    return path[0 .. root + last];
}

//
// Returns `path` from the folder `directory`, without `.` and `..` parts, and `path` alone when it
// is absolute. On Windows a path that starts with one `/` is on the drive or share of `directory`.
// The caller owns the result.
//
pub fn resolve_path(gpa: Allocator, windows: bool, directory: []const u8, path: []const u8) Allocator.Error![]u8 {
    const path_root = root_length(windows, path);
    const root = if (path_root > 1) path[0..path_root] else directory[0..root_length(windows, directory)];
    if (root.len <= 1) {
        return std.fs.path.resolvePosix(gpa, &.{ directory, path });
    }
    const rest = try std.fs.path.resolvePosix(
        gpa,
        &.{ "/", if (path_root > 0) "" else directory[root.len..], path[if (path_root > 1) path_root else 0..] },
    );
    defer gpa.free(rest);
    const separator = if (root[root.len - 1] == '/' or rest.len == 1) "" else "/";
    return std.mem.concat(gpa, u8, &.{ root, separator, rest[1..] });
}

//
// Returns the relative path from the folder `directory` to the absolute path `path`, or null when
// `path` is relative or, on Windows, on another drive or share. A path that starts with one `/` there
// is on the drive or share of `directory`. The caller owns the result.
//
pub fn relative_path(gpa: Allocator, windows: bool, directory: []const u8, path: []const u8) Allocator.Error!?[]u8 {
    if (root_length(windows, path) == 0) {
        return null;
    }
    const absolute = try resolve_path(gpa, windows, directory, path);
    defer gpa.free(absolute);
    const root = absolute[0..root_length(windows, absolute)];
    if (!std.mem.eql(u8, root, directory[0..root_length(windows, directory)])) {
        return null;
    }
    return try std.fs.path.relativePosix(gpa, "/", directory, absolute);
}

//
// Returns `path` as the compiler writes paths, with `/` for each `\` on Windows. The caller owns the
// result.
//
pub fn slash_path(gpa: Allocator, windows: bool, path: []const u8) Allocator.Error![]u8 {
    const slashed = try gpa.dupe(u8, path);
    if (windows) {
        std.mem.replaceScalar(u8, slashed, '\\', '/');
    }
    return slashed;
}

//
// Returns the folder above `directory`, or null at the root, or when it would go more than
// `options.parent_depth` folders above the folder the paths are relative to. The caller owns it.
//
pub fn parent_directory(
    gpa: Allocator,
    directory: []const u8,
    options: ResolveOptions,
) Allocator.Error!?[]u8 {
    if (root_length(on_windows, directory) > 0) {
        const parent = dirname(on_windows, directory) orelse return null;
        return try gpa.dupe(u8, parent);
    }
    if (__ups_of(directory)) |ups| {
        if (ups >= options.parent_depth) {
            return null;
        }
        if (directory.len == 0) {
            return try gpa.dupe(u8, "..");
        }
        return try std.mem.concat(gpa, u8, &.{ directory, "/.." });
    }
    return try gpa.dupe(u8, std.fs.path.dirnamePosix(directory) orelse "");
}

//
// Returns how many folders above the folder the paths are relative to `directory` is, when it
// is made only of `..` parts or is "", or null when it names a folder below.
//
pub fn __ups_of(directory: []const u8) ?u32 {
    if (directory.len == 0) {
        return 0;
    }
    var ups: u32 = 0;
    var parts = std.mem.splitScalar(u8, directory, '/');
    while (parts.next()) |part| {
        if (!std.mem.eql(u8, part, "..")) {
            return null;
        }
        ups += 1;
    }
    return ups;
}

//
// Returns `directory` and `name` joined and normalized, with no leading "./". The caller owns it.
//
pub fn join(gpa: Allocator, directory: []const u8, name: []const u8) Allocator.Error![]u8 {
    const path = try resolve_path(gpa, on_windows, directory, name);
    if (std.mem.eql(u8, path, ".")) {
        gpa.free(path);
        return gpa.dupe(u8, "");
    }
    return path;
}

//
// Returns the path of the file `name`, a URL relative to that of the package in `package_directory`
// that stays in the package, names: `new URL(name, packageJSONUrl)`. The caller owns the result.
//
pub fn __join_url(gpa: Allocator, package_directory: []const u8, name: []const u8, options: ResolveOptions) Allocator.Error![]u8 {
    if (std.mem.indexOf(u8, name, "../") != null) {
        return join(gpa, package_directory, name);
    }
    var base = (try url_syntax.parser.parse(gpa, "file:///", null)).?;
    defer base.deinit(gpa);
    if (try url_syntax.parser.parse(gpa, name, &base)) |parsed| {
        var url = parsed;
        defer url.deinit(gpa);
        const pathname = try url_syntax.parser.pathname_of(gpa, &url);
        defer gpa.free(pathname);
        const path = try url_syntax.data_url.percent_decode(gpa, pathname);
        defer gpa.free(path);
        try __keep_url_suffix(gpa, &url, options);
        return join(gpa, package_directory, path[1..]);
    }
    return join(gpa, package_directory, name);
}

//
// Returns whether `specifier` is a relative or absolute path: it starts with `./`, `../` or
// `/`, or is `.` or `..`.
//
pub fn is_path_specifier(specifier: []const u8) bool {
    return std.mem.startsWith(u8, specifier, "./") or
        std.mem.startsWith(u8, specifier, "../") or
        std.mem.startsWith(u8, specifier, "/") or
        std.mem.eql(u8, specifier, ".") or
        std.mem.eql(u8, specifier, "..");
}

//
// Returns the path of the file `specifier` names when the module at `importer_path` asks for it
// the way `kind` says. A built-in module gives its `node:` path. When no file is found it returns
// the path the specifier would name, where no file is, so the compiler reports it or the request
// fails when it runs. The caller owns the result.
//
pub fn resolve(
    gpa: Allocator,
    file_system: FileSystem,
    importer_path: []const u8,
    written_specifier: []const u8,
    kind: RequestKind,
    options: ResolveOptions,
) Allocator.Error![]u8 {
    assert(importer_path.len > 0);

    // `require` takes a path the way Windows writes it.
    const specifier = try slash_path(gpa, on_windows and kind == .require, written_specifier);
    defer gpa.free(specifier);

    if (node_modules.module_path(specifier)) |builtin_path| {
        return gpa.dupe(u8, builtin_path);
    }
    if (options.allows_internal) {
        if (node_modules.internal_module_path(specifier)) |internal_path| {
            return gpa.dupe(u8, internal_path);
        }
    }
    if (kind == .import and (specifier.len == 0 or specifier[0] != '#')) {
        if (try __resolve_url(gpa, importer_path, specifier, options)) |path| {
            return path;
        }
    }
    if (is_url_path(importer_path)) {
        return std.mem.concat(gpa, u8, &.{ unresolvable_prefix, specifier });
    }
    const is_builtin_importer = node_modules.is_builtin_path(importer_path);
    const directory = if (is_builtin_importer) "" else dirname(on_windows, importer_path) orelse "";
    if (is_path_specifier(specifier) or specifier.len == 0 or
        (kind == .require and root_length(on_windows, specifier) > 0))
    {
        const path = try join(gpa, directory, specifier);
        if (kind == .require) {
            const found_file = __load_as_file_or_directory(gpa, file_system, path) catch |err| {
                gpa.free(path);
                return err;
            };
            if (found_file) |found| {
                gpa.free(path);
                return protect_path(gpa, found);
            }
        }
        return protect_path(gpa, path);
    }
    if (specifier[0] == '#') {
        if (try __resolve_imports(gpa, file_system, importer_path, specifier, kind, options)) |found| {
            return protect_path(gpa, found);
        }
    } else if (try __resolve_package(gpa, file_system, directory, importer_path, specifier, kind, options)) |found| {
        return protect_path(gpa, found);
    }
    const missing = try join(gpa, directory, "node_modules");
    defer gpa.free(missing);
    return protect_path(gpa, try join(gpa, missing, specifier));
}

//
// Returns `path`, which it takes, with `./` before it when it would otherwise start with
// `node:` or `data:`, so it is never read as a built-in module or a URL. The caller owns the result.
//
pub fn protect_path(gpa: Allocator, path: []u8) Allocator.Error![]u8 {
    if (path.len == 0) {
        gpa.free(path);
        return gpa.dupe(u8, ".");
    }
    if (!node_modules.is_builtin_path(path) and !is_url_path(path)) {
        return path;
    }
    defer gpa.free(path);
    return std.mem.concat(gpa, u8, &.{ "./", path });
}

//
// Returns the file `require` finds at `path`: the file itself, or with `.js` or `.json` added,
// or the folder's package.json "main" or index file. Returns null when it finds none. The caller
// owns the result.
//
pub fn __load_as_file_or_directory(
    gpa: Allocator,
    file_system: FileSystem,
    path: []const u8,
) Allocator.Error!?[]u8 {
    if (try __load_as_file(gpa, file_system, path)) |found| {
        return found;
    }
    return __load_as_directory(gpa, file_system, path);
}

//
// Returns the file at `path`, or at `path` with `.js` or `.json` added, whichever is a file
// first, or null. The caller owns the result.
//
pub fn __load_as_file(gpa: Allocator, file_system: FileSystem, path: []const u8) Allocator.Error!?[]u8 {
    if (path.len == 0) {
        return null;
    }
    const extensions = [_][]const u8{ "", ".js", ".json" };
    for (extensions) |extension| {
        const candidate = try std.mem.concat(gpa, u8, &.{ path, extension });
        if (try file_system.is_file(file_system.context, gpa, candidate)) {
            return candidate;
        }
        gpa.free(candidate);
    }
    return null;
}

//
// Returns the index file of the folder at `path`, `index.js` or `index.json`, or null. The caller
// owns the result.
//
pub fn __load_index(gpa: Allocator, file_system: FileSystem, path: []const u8) Allocator.Error!?[]u8 {
    const names = [_][]const u8{ "index.js", "index.json" };
    for (names) |name| {
        const candidate = try join(gpa, path, name);
        if (try file_system.is_file(file_system.context, gpa, candidate)) {
            return candidate;
        }
        gpa.free(candidate);
    }
    return null;
}

//
// Returns the file `require` finds for the folder at `path`: the file its package.json "main"
// names, tried as a file and as a folder's index, or with no "main" the folder's own index file,
// or null. A "main" that names no file finds nothing: node falls back to the index file there,
// which it deprecates (DEP0128), and jsn leaves out what node deprecates. The caller owns the
// result.
//
pub fn __load_as_directory(gpa: Allocator, file_system: FileSystem, path: []const u8) Allocator.Error!?[]u8 {
    if (try read_package(gpa, file_system, path)) |parsed_value| {
        var parsed = parsed_value;
        defer parsed.deinit();
        if (__string_field(parsed.value, "main")) |main| {
            const main_path = try join(gpa, path, main);
            defer gpa.free(main_path);
            if (try __load_as_file(gpa, file_system, main_path)) |found| {
                return found;
            }
            return __load_index(gpa, file_system, main_path);
        }
    }
    return __load_index(gpa, file_system, path);
}

//
// Returns the string in field `name` of the JSON object `value`, or null.
//
pub fn __string_field(value: std.json.Value, name: []const u8) ?[]const u8 {
    if (value != .object) {
        return null;
    }
    const field = value.object.get(name) orelse return null;
    if (field != .string) {
        return null;
    }
    return field.string;
}

//
// Returns the conditions of a request of `kind`.
//
pub fn conditions_of(kind: RequestKind) []const []const u8 {
    return switch (kind) {
        .import => &import_conditions,
        .require => &require_conditions,
    };
}

//
// Splits a bare specifier into its package name, `name` or `@scope/name`, and the rest, the
// subpath, which is "." or starts with "./". Returns null for a specifier that is not a valid
// package name.
//
pub fn split_package_specifier(specifier: []const u8) ?struct { name: []const u8, subpath_rest: []const u8 } {
    if (specifier.len == 0 or specifier[0] == '.' or specifier[0] == '_' or specifier[0] == '/') {
        return null;
    }
    var name_end = std.mem.indexOfScalar(u8, specifier, '/') orelse specifier.len;
    if (specifier[0] == '@') {
        if (name_end == specifier.len) {
            return null;
        }
        name_end = std.mem.indexOfScalarPos(u8, specifier, name_end + 1, '/') orelse specifier.len;
    }
    const name = specifier[0..name_end];
    if (std.mem.indexOfAny(u8, name, "%\\") != null) {
        return null;
    }
    return .{ .name = name, .subpath_rest = specifier[name_end..] };
}

//
// Resolves the bare specifier `specifier` of the module at `importer_path`, in `directory`: a
// package that names itself, then the package in the nearest node_modules folder that has it.
// Returns null when no file is found. The caller owns the result.
//
pub fn __resolve_package(
    gpa: Allocator,
    file_system: FileSystem,
    directory: []const u8,
    importer_path: []const u8,
    specifier: []const u8,
    kind: RequestKind,
    options: ResolveOptions,
) Allocator.Error!?[]u8 {
    const parts = split_package_specifier(specifier) orelse return null;
    const subpath = try std.mem.concat(gpa, u8, &.{ ".", parts.subpath_rest });
    defer gpa.free(subpath);

    if (!node_modules.is_builtin_path(importer_path)) {
        if (try find_package_scope(gpa, file_system, importer_path, options)) |scope_value| {
            var scope = scope_value;
            defer scope.deinit(gpa);
            const package = scope.parsed.value;
            if (__string_field(package, "name")) |name| {
                if (std.mem.eql(u8, name, parts.name)) {
                    if (package.object.get("exports")) |exports| {
                        return __resolve_exports(gpa, file_system, scope.directory, subpath, exports, kind, options);
                    }
                }
            }
        }
    }

    var current = try gpa.dupe(u8, directory);
    defer gpa.free(current);
    while (true) {
        if (!std.mem.eql(u8, std.fs.path.basenamePosix(current), "node_modules")) {
            const modules = try join(gpa, current, "node_modules");
            defer gpa.free(modules);
            const package_directory = try join(gpa, modules, parts.name);
            defer gpa.free(package_directory);
            if (try __resolve_in_package(gpa, file_system, package_directory, subpath, kind, options)) |outcome| {
                return outcome.path;
            }
        }
        const parent = try parent_directory(gpa, current, options) orelse return null;
        gpa.free(current);
        current = parent;
    }
}

//
// What looking in one package folder gave: the file found, or null when the package is there but
// names no file for the subpath, which ends the search.
//
pub const PackageOutcome = struct {
    path: ?[]u8,
};

//
// Resolves `subpath` in the package in `package_directory`: through its "exports" when its
// package.json has them, otherwise as a file in it, with its "main" for ".". Returns null when no
// package is in the folder, so the search goes on in the folder above.
//
pub fn __resolve_in_package(
    gpa: Allocator,
    file_system: FileSystem,
    package_directory: []const u8,
    subpath: []const u8,
    kind: RequestKind,
    options: ResolveOptions,
) Allocator.Error!?PackageOutcome {
    if (try read_package(gpa, file_system, package_directory)) |parsed_value| {
        var parsed = parsed_value;
        defer parsed.deinit();
        if (parsed.value == .object) {
            if (parsed.value.object.get("exports")) |exports| {
                const found = try __resolve_exports(gpa, file_system, package_directory, subpath, exports, kind, options);
                return .{ .path = found };
            }
        }
        const found = try __resolve_package_file(gpa, file_system, package_directory, subpath, kind, parsed.value, options);
        return .{ .path = found };
    }
    const found = try __resolve_package_file(gpa, file_system, package_directory, subpath, kind, .null, options) orelse return null;
    return .{ .path = found };
}

//
// Resolves `subpath` as a file in the package in `package_directory`, whose package.json is
// `package`, or null when it has none: `require` tries extensions, a folder's "main" and index
// files; `import` takes the file as named, with "main" and the index file for ".".
//
pub fn __resolve_package_file(
    gpa: Allocator,
    file_system: FileSystem,
    package_directory: []const u8,
    subpath: []const u8,
    kind: RequestKind,
    package: std.json.Value,
    options: ResolveOptions,
) Allocator.Error!?[]u8 {
    const path = if (kind == .require)
        try join(gpa, package_directory, subpath)
    else
        try __join_url(gpa, package_directory, subpath, options);
    defer gpa.free(path);
    if (kind == .require) {
        return __load_as_file_or_directory(gpa, file_system, path);
    }
    if (!std.mem.eql(u8, subpath, ".")) {
        if (try file_system.is_file(file_system.context, gpa, path)) {
            return try gpa.dupe(u8, path);
        }
        return null;
    }
    if (__string_field(package, "main")) |main| {
        const main_path = try join(gpa, package_directory, main);
        defer gpa.free(main_path);
        if (try __load_as_file(gpa, file_system, main_path)) |found| {
            return found;
        }
        if (try __load_index(gpa, file_system, main_path)) |found| {
            return found;
        }
    }
    return __load_index(gpa, file_system, package_directory);
}

//
// Resolves `subpath` through `exports`, the "exports" field of the package in
// `package_directory`, with the conditions of `kind`. Returns null when it exports nothing for
// the subpath. The caller owns the result.
//
pub fn __resolve_exports(
    gpa: Allocator,
    file_system: FileSystem,
    package_directory: []const u8,
    subpath: []const u8,
    exports: std.json.Value,
    kind: RequestKind,
    options: ResolveOptions,
) Allocator.Error!?[]u8 {
    if (exports != .object or !__has_subpath_keys(exports)) {
        if (!std.mem.eql(u8, subpath, ".")) {
            return null;
        }
        return __resolve_target(gpa, file_system, package_directory, exports, "", false, kind, options);
    }
    return __resolve_map(gpa, file_system, package_directory, subpath, exports, false, kind, options);
}

//
// Returns whether the "exports" object `exports` is keyed by subpaths, which start with ".",
// rather than by conditions.
//
pub fn __has_subpath_keys(exports: std.json.Value) bool {
    assert(exports == .object);

    for (exports.object.keys()) |key| {
        if (key.len > 0 and key[0] == '.') {
            return true;
        }
    }
    return false;
}

//
// Resolves `specifier` of the module at `importer_path`, which starts with `#`, through the
// "imports" field of the nearest package.json. Returns null when it maps nothing to it. The
// caller owns the result.
//
pub fn __resolve_imports(
    gpa: Allocator,
    file_system: FileSystem,
    importer_path: []const u8,
    specifier: []const u8,
    kind: RequestKind,
    options: ResolveOptions,
) Allocator.Error!?[]u8 {
    if (node_modules.is_builtin_path(importer_path)) {
        return null;
    }
    var scope = try find_package_scope(gpa, file_system, importer_path, options) orelse return null;
    defer scope.deinit(gpa);
    const package = scope.parsed.value;
    if (package != .object) {
        return null;
    }
    const imports = package.object.get("imports") orelse return null;
    if (imports != .object) {
        return null;
    }
    return __resolve_map(gpa, file_system, scope.directory, specifier, imports, true, kind, options);
}

//
// Resolves `key` through `map`, an "exports" object keyed by subpaths or an "imports" object
// (`is_imports`): the key itself when the map has it and it has no `*`, otherwise the pattern
// with a `*` whose part before the `*` is longest of those that match. Returns null when nothing
// matches. The caller owns the result.
//
pub fn __resolve_map(
    gpa: Allocator,
    file_system: FileSystem,
    package_directory: []const u8,
    key: []const u8,
    map: std.json.Value,
    is_imports: bool,
    kind: RequestKind,
    options: ResolveOptions,
) Allocator.Error!?[]u8 {
    assert(map == .object);

    if (std.mem.indexOfScalar(u8, key, '*') == null) {
        if (map.object.get(key)) |target| {
            return __resolve_target(gpa, file_system, package_directory, target, "", is_imports, kind, options);
        }
    }
    var best_key: ?[]const u8 = null;
    var best_match: []const u8 = "";
    for (map.object.keys()) |pattern| {
        const star = std.mem.indexOfScalar(u8, pattern, '*') orelse continue;
        if (std.mem.indexOfScalarPos(u8, pattern, star + 1, '*') != null) {
            continue;
        }
        const base = pattern[0..star];
        const trailer = pattern[star + 1 ..];
        if (!std.mem.startsWith(u8, key, base) or key.len == base.len) {
            continue;
        }
        if (trailer.len > 0 and (!std.mem.endsWith(u8, key, trailer) or key.len < pattern.len)) {
            continue;
        }
        if (best_key) |current| {
            if (!__pattern_key_less(pattern, current)) {
                continue;
            }
        }
        best_key = pattern;
        best_match = key[base.len .. key.len - trailer.len];
    }
    const pattern = best_key orelse return null;
    const target = map.object.get(pattern).?;
    return __resolve_target(gpa, file_system, package_directory, target, best_match, is_imports, kind, options);
}

//
// Returns whether the pattern key `left` comes before `right` in Node.js's PATTERN_KEY_COMPARE:
// the longer part before the `*` first, then the longer key.
//
pub fn __pattern_key_less(left: []const u8, right: []const u8) bool {
    const left_base = std.mem.indexOfScalar(u8, left, '*') orelse left.len;
    const right_base = std.mem.indexOfScalar(u8, right, '*') orelse right.len;
    if (left_base != right_base) {
        return left_base > right_base;
    }
    return left.len > right.len;
}

//
// What one target of an "exports" or "imports" map gave: a file, nothing for these conditions,
// which lets the search go on, or null, which stops it.
//
pub const TargetOutcome = union(enum) {
    path: []u8,
    no_match,
    blocked,
};

//
// Resolves `target`, a value of an "exports" or "imports" map, with `*` in its strings replaced
// by `pattern_match`. Returns null when it gives no file. The caller owns the result.
//
pub fn __resolve_target(
    gpa: Allocator,
    file_system: FileSystem,
    package_directory: []const u8,
    target: std.json.Value,
    pattern_match: []const u8,
    is_imports: bool,
    kind: RequestKind,
    options: ResolveOptions,
) Allocator.Error!?[]u8 {
    try stack_guard.check_here();
    const outcome = try __target_outcome(gpa, file_system, package_directory, target, pattern_match, is_imports, kind, options);
    return switch (outcome) {
        .path => |path| path,
        .no_match, .blocked => null,
    };
}

//
// Resolves `target` as Node.js's PACKAGE_TARGET_RESOLVE does: a string is a path in the package
// (or, in "imports", a package), an array is its first entry that gives a file, an object takes
// the first key that is "default" or a condition of `kind`, and null blocks the subpath.
//
pub fn __target_outcome(
    gpa: Allocator,
    file_system: FileSystem,
    package_directory: []const u8,
    target: std.json.Value,
    pattern_match: []const u8,
    is_imports: bool,
    kind: RequestKind,
    options: ResolveOptions,
) Allocator.Error!TargetOutcome {
    switch (target) {
        .string => |text| {
            const replaced = try std.mem.replaceOwned(u8, gpa, text, "*", pattern_match);
            defer gpa.free(replaced);
            if (!std.mem.startsWith(u8, replaced, "./")) {
                if (!is_imports or is_path_specifier(replaced)) {
                    return .blocked;
                }
                const package_file = try join(gpa, package_directory, "package.json");
                defer gpa.free(package_file);
                const resolved = try resolve(gpa, file_system, package_file, replaced, kind, options);
                return .{ .path = resolved };
            }
            return .{ .path = try __join_url(gpa, package_directory, replaced, options) };
        },
        .array => |entries| {
            for (entries.items) |entry| {
                const outcome = try __target_outcome(gpa, file_system, package_directory, entry, pattern_match, is_imports, kind, options);
                switch (outcome) {
                    .path => return outcome,
                    .no_match, .blocked => continue,
                }
            }
            return .blocked;
        },
        .object => |object| {
            const conditions = conditions_of(kind);
            for (object.keys(), object.values()) |key, value| {
                if (!__is_condition(conditions, key)) {
                    continue;
                }
                const outcome = try __target_outcome(gpa, file_system, package_directory, value, pattern_match, is_imports, kind, options);
                switch (outcome) {
                    .no_match => continue,
                    else => return outcome,
                }
            }
            return .no_match;
        },
        else => return .blocked,
    }
}

//
// Returns whether `key` is one of `conditions`.
//
pub fn __is_condition(conditions: []const []const u8, key: []const u8) bool {
    for (conditions) |condition| {
        if (std.mem.eql(u8, condition, key)) {
            return true;
        }
    }
    return false;
}

test {
    _ = @import("module-resolver.test.zig");
}
