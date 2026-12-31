//
// Implements node v26.15.0's module resolution for a running program in Zig: findPackageJSON from
// lib/internal/modules/package_json_reader.js, with the parts of
// lib/internal/modules/esm/resolve.js that find a file (defaultResolve, moduleResolve,
// finalizeResolution, packageResolve and legacyMainResolve) and what node's C++ does for
// them in src/node_modules.cc (reading, parsing and caching package.json files, finding the
// nearest parent package.json and the package scope config) and src/node_file.cc
// (internalModuleStat and legacyMainResolve) done natively. node-esm-resolve.zig resolves a
// package's "exports" and "imports", and node-cjs-resolve.zig is the CommonJS loader's
// resolution. URLs are parsed and
// serialised by jsn's URL parser (node-url-parser.zig), as node's C++ uses ada and its
// JavaScript uses URL objects backed by it, and file paths and file URLs are converted
// by node-url.zig's fileURLToPath and pathToFileURL. Files are read and checked through
// platform.zig.
//
// The modules compiled into the program count as files where they were when it was compiled
// (compiled_stat), so a program finds them wherever it runs, and a package.json compiled in is
// read from the program (compiled_package_json).
//
// The departures from node, each noted where it happens and in docs/node-modules.md:
//
// - defaultResolve's format, which nothing here reads, is not worked out.
// - legacyMainResolve does not emit DEP0151's DeprecationWarning, which jsn leaves out
//   as it leaves out every deprecation.
// - realpath is the system's, not node's JavaScript fs.realpathSync, which gives the same
//   path.
// - node aborts when a package's scope config is looked up for a file URL with a host on
//   Linux and macOS; jsn throws the ERR_INVALID_URL node throws for other URLs it cannot
//   turn into a path there.
//
// node:module's evaluation in node-modules.zig makes findPackageJSON with
// make_find_package_json, and module-resolution.zig calls the rest for import(),
// import.meta.resolve and require.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const esm_resolve = @import("node-esm-resolve.zig");
const cjs_resolve = @import("node-cjs-resolve.zig");
const json = @import("json.zig");
const module_records = @import("../module-records.zig");
const node_commonjs = @import("node-commonjs.zig");
const node_fs = @import("node-fs.zig");
const node_path = @import("node-path.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const parser = @import("node-url-parser.zig");
const platform_module = @import("../platform.zig");
const program_info = @import("../program-info.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = @import("../property-table.zig").attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// What findPackageJSON reads from node:module's dependencies: node:internal/errors'
// validators and its codes object, which holds node's error classes.
//
pub const Dependencies = struct {
    validate_string: Value,
    codes: Value,
};

//
// Makes findPackageJSON and its state, as package_json_reader.js made its caches at its top
// level: the native cache of package.json files node's BindingData keeps (path to the
// serialised config, or null for a path that holds none) and the cache from a directory to
// the nearest package.json at or above it (or null). node's deserializedPackageJSONCache
// maps a package.json's path to its config, whose path is that same key, and
// findPackageJSON reads only the path, so the path stands for the config here.
//
pub fn make_find_package_json(rt: *Runtime, dependencies: Dependencies) Thrown!Value {
    const state = try make_resolver_state(rt, dependencies.codes);
    node_shared.state_set(rt, state, "validateString", dependencies.validate_string);
    const made = define.create_function(
        rt,
        find_package_json,
        define.key_of(rt, "findPackageJSON"),
        1,
    );
    define.slots_of(made)[0] = state;
    assert(object.is_callable(made));
    return made;
}

//
// Makes the state the resolution functions here, in node-esm-resolve.zig and in
// node-cjs-resolve.zig take: `codes`, node:internal/errors' error classes, the caches
// make_find_package_json describes and the CommonJS loader's Module._pathCache.
//
pub fn make_resolver_state(rt: *Runtime, codes: Value) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "codes", codes);
    node_shared.state_set(rt, state, "packageConfigs", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "directoryToParentPackageJSONPathCache", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "pathCache", try node_shared.make_map(rt));
    return state;
}

//
// Returns the allocator for one call's temporary text.
//
pub fn allocator_of(rt: *Runtime) Allocator {
    return runtime_state.system_allocator(rt);
}

//
// Ends the process when memory runs out, as the other native modules do.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Returns the JavaScript string of UTF-8 text.
//
pub fn text_value(rt: *Runtime, text: []const u8) Value {
    return node_url.value_of_utf8(rt, text);
}

//
// Returns the UTF-8 text of a JavaScript string, owned by the caller, with a lone surrogate
// read as U+FFFD, as node's Utf8Value reads it.
//
pub fn utf8_of(rt: *Runtime, value: Value) []u8 {
    assert(value_module.is_string(value));
    return node_url.utf8_of_string(rt, value);
}

//
// Returns whether paths are Windows paths on the running system, as node's isWindows.
//
pub fn is_windows(rt: *Runtime) bool {
    return rt.platform.os == .windows;
}

//
// Returns whether `byte` separates path segments on the running system, as node's
// kPathSeparator and isWindows checks treat '/' everywhere and '\' on Windows.
//
pub fn is_separator(rt: *Runtime, byte: u8) bool {
    return byte == '/' or (is_windows(rt) and byte == '\\');
}

//
// Throws a new error of the coded error class `name`, made with `arguments`.
//
pub fn throw_coded(rt: *Runtime, state: Value, name: []const u8, arguments: []const Value) Thrown {
    const codes = try node_shared.state_get(rt, state, "codes");
    return node_shared.throw_node_error(rt, try node_shared.property(rt, codes, name), arguments);
}

//
// Makes the TypeError node's ERR_INVALID_URL is, with code and input and, when given, base,
// as node's C++ ThrowInvalidURL and its JavaScript ERR_INVALID_URL make it.
//
pub fn make_invalid_url(rt: *Runtime, input: []const u8, base: ?[]const u8) Value {
    const made = errors.create_error(rt, .type_error, "Invalid URL");
    node_shared.define_data(rt, made, "code", node_shared.text_value(rt, "ERR_INVALID_URL"), attribute.default_data);
    node_shared.define_data(rt, made, "input", text_value(rt, input), attribute.default_data);
    if (base) |text| {
        node_shared.define_data(rt, made, "base", text_value(rt, text), attribute.default_data);
    }
    return made;
}

//
// Throws make_invalid_url's error.
//
pub fn throw_invalid_url(rt: *Runtime, input: []const u8, base: ?[]const u8) Thrown {
    return runtime_state.throw_value(rt, make_invalid_url(rt, input, base));
}

//
// Throws the plain Error with code ERR_INVALID_PACKAGE_CONFIG and `message` node's C++
// THROW_ERR_INVALID_PACKAGE_CONFIG throws.
//
pub fn throw_invalid_package_config(rt: *Runtime, message: []const u8) Thrown {
    const made = errors.create_error(rt, .@"error", message);
    node_shared.define_data(rt, made, "code", node_shared.text_value(rt, "ERR_INVALID_PACKAGE_CONFIG"), attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// Takes the exception a call threw, leaving none pending, as a catch block does.
//
pub fn take_exception(rt: *Runtime) Value {
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    return thrown;
}

//
// Calls node:internal/errors' validateString with `value` and the argument `name`.
//
pub fn validate_string(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    const validate = try node_shared.state_get(rt, state, "validateString");
    _ = try function.call(rt, validate, undefined_value, &.{ value, node_shared.text_value(rt, name) });
}

//
// Parses UTF-8 `input` against the URL text `base`, which must parse, and returns the URL,
// owned by the caller, or null when it does not parse, as URL.parse and ada::parse do.
//
pub fn parse_url(rt: *Runtime, input: []const u8, base: ?[]const u8) ?parser.Url {
    const allocator = allocator_of(rt);
    var base_url: ?parser.Url = null;
    if (base) |text| {
        base_url = parser.parse(allocator, text, null) catch out_of_memory(rt);
        if (base_url == null) {
            return null;
        }
    }
    defer if (base_url) |*held| held.deinit(allocator);
    const pointer: ?*const parser.Url = if (base_url) |*held| held else null;
    return parser.parse(allocator, input, pointer) catch out_of_memory(rt);
}

//
// Returns the href of `url`, owned by the caller.
//
pub fn href_of(rt: *Runtime, url: *const parser.Url) []u8 {
    return parser.serialize(allocator_of(rt), url, false) catch out_of_memory(rt);
}

//
// Returns the pathname of `url`, owned by the caller.
//
pub fn pathname_of(rt: *Runtime, url: *const parser.Url) []u8 {
    return parser.pathname_of(allocator_of(rt), url) catch out_of_memory(rt);
}

//
// new URL(input, base) on URL texts: the href of `input` resolved against `base`, owned by
// the caller, or ERR_INVALID_URL with the input and base when it does not parse.
//
pub fn new_url(rt: *Runtime, input: []const u8, base: ?[]const u8) Thrown![]u8 {
    var url = parse_url(rt, input, base) orelse return throw_invalid_url(rt, input, base);
    defer url.deinit(allocator_of(rt));
    return href_of(rt, &url);
}

//
// fileURLToPath(url) for the URL text `href`: the path, owned by the caller, or node's
// ERR_INVALID_URL, ERR_INVALID_URL_SCHEME, ERR_INVALID_FILE_URL_HOST or
// ERR_INVALID_FILE_URL_PATH, as node-url.zig's fileURLToPath throws them.
//
pub fn file_url_to_path(rt: *Runtime, state: Value, href: []const u8) Thrown![]u8 {
    var url = try node_url.file_url_argument(rt, state, text_value(rt, href), "path");
    defer url.deinit(allocator_of(rt));
    return node_url.path_of_file_url(rt, &url, is_windows(rt), .text, null);
}

//
// fileURLToPath(value) for a value findPackageJSON was given: a string or URL-like object,
// read as node-url.zig's fileURLToPath reads it.
//
pub fn file_url_value_to_path(rt: *Runtime, state: Value, value: Value) Thrown![]u8 {
    var url = try node_url.file_url_argument(rt, state, value, "path");
    defer url.deinit(allocator_of(rt));
    return node_url.path_of_file_url(rt, &url, is_windows(rt), .text, value);
}

//
// pathToFileURL(path): the href of the file URL of `path`, made absolute against the
// working directory, owned by the caller.
//
pub fn path_to_file_url(rt: *Runtime, state: Value, path: []const u8) Thrown![]u8 {
    var url = try node_url.url_of_file_path(rt, try node_shared.state_get(rt, state, "codes"), text_value(rt, path), is_windows(rt));
    defer url.deinit(allocator_of(rt));
    return href_of(rt, &url);
}

//
// path.isAbsolute(path) for the running system.
//
pub fn is_absolute(rt: *Runtime, path: []const u8) bool {
    return node_url.is_absolute_path(path, is_windows(rt));
}

//
// isURL(self) from lib/internal/url.js:
// Boolean(self?.href && self.protocol && self.auth === undefined && self.path === undefined),
// reading each property in that order and stopping at the first that decides.
//
pub fn is_url(rt: *Runtime, value: Value) Thrown!bool {
    if (value == undefined_value or value == null_value) {
        return false;
    }
    const href = try conversions.get_value_property(rt, value, define.key_of(rt, "href"));
    if (!conversions.to_boolean(href)) {
        return false;
    }
    const protocol = try conversions.get_value_property(rt, value, define.key_of(rt, "protocol"));
    if (!conversions.to_boolean(protocol)) {
        return false;
    }
    const auth = try conversions.get_value_property(rt, value, define.key_of(rt, "auth"));
    if (auth != undefined_value) {
        return false;
    }
    const path = try conversions.get_value_property(rt, value, define.key_of(rt, "path"));
    return path == undefined_value;
}

//
// findPackageJSON(specifier, base = 'data:'): the path of the package.json that governs
// `specifier` resolved against `base`, translated from package_json_reader.js. A bare
// specifier names a package, whose package.json path getPackageJSONURL finds; any other
// is resolved as an import would be and the nearest package.json above the resolved file
// is found, which for a directory import is the directory's own.
//
pub fn find_package_json(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const allocator = allocator_of(rt);
    if (call.arguments.len == 0) {
        return throw_coded(rt, state, "ERR_MISSING_ARGS", &.{node_shared.text_value(rt, "specifier")});
    }
    var specifier = argument(call, 0);
    // try { specifier = `${specifier}`; } catch { validateString(specifier, 'specifier'); }
    if (conversions.to_string(rt, specifier)) |converted| {
        specifier = converted;
    } else |_| {
        _ = take_exception(rt);
        try validate_string(rt, state, specifier, "specifier");
    }
    assert(value_module.is_string(specifier));
    var base = argument(call, 1);
    if (base == undefined_value) {
        base = node_shared.text_value(rt, "data:");
    }
    // parentURL is base when it is URL-like, and otherwise the file URL of an absolute path
    // or the URL base parses as. A URL object stands for its href from here on, which is
    // what each use of it in node stringifies it to.
    var parent_value = base;
    var parent_text: ?[]u8 = null;
    defer if (parent_text) |text| allocator.free(text);
    if (!try is_url(rt, base)) {
        try validate_string(rt, state, base, "base");
        const base_text = utf8_of(rt, base);
        defer allocator.free(base_text);
        if (is_absolute(rt, base_text)) {
            parent_text = try path_to_file_url(rt, state, base_text);
        } else {
            parent_text = try new_url(rt, base_text, null);
        }
        parent_value = text_value(rt, parent_text.?);
    }
    const specifier_text = utf8_of(rt, specifier);
    defer allocator.free(specifier_text);
    const can_parse = can_parse_url(rt, specifier_text);
    if (specifier_text.len > 0 and specifier_text[0] != '.' and specifier_text[0] != '/' and !can_parse) {
        // A bare specifier.
        const found = try get_package_json_url(rt, state, specifier, specifier_text, parent_value);
        allocator.free(found.url);
        allocator.free(found.subpath);
        defer allocator.free(found.path);
        return text_value(rt, found.path);
    }
    // defaultResolve(specifier, { parentURL: `${parentURL}` }).url
    const parent_string = try conversions.to_string(rt, parent_value);
    const parent_href = utf8_of(rt, parent_string);
    defer allocator.free(parent_href);
    const resolved_target = default_resolve(rt, state, specifier_text, parent_href, &esm_resolve.import_conditions) catch |failure| {
        const thrown = rt.pending_exception;
        if (!value_module.is_object(thrown)) {
            return failure;
        }
        const code = try node_shared.property(rt, thrown, "code");
        if (!value_module.is_string(code) or !string.equals_latin1(rt, code, "ERR_UNSUPPORTED_DIR_IMPORT")) {
            return failure;
        }
        _ = take_exception(rt);
        const url = try node_shared.property(rt, thrown, "url");
        const target = try file_url_value_to_path(rt, state, url);
        defer allocator.free(target);
        return nearest_parent_package_json_path(rt, state, target);
    };
    defer allocator.free(resolved_target);
    const target = try file_url_to_path(rt, state, resolved_target);
    defer allocator.free(target);
    return nearest_parent_package_json_path(rt, state, target);
}

//
// URL.canParse(input) with no base, as internalBinding('url').canParse does.
//
pub fn can_parse_url(rt: *Runtime, input: []const u8) bool {
    var url = parse_url(rt, input, null) orelse return false;
    url.deinit(allocator_of(rt));
    return true;
}

//
// pkg?.path for getNearestParentPackageJSON(checkPath): the nearest package.json's path,
// or, when there is none, the path checked, which is the path node's deserializePackageJSON
// gives a config that does not exist.
//
pub fn nearest_parent_package_json_path(rt: *Runtime, state: Value, check_path: []const u8) Thrown!Value {
    const found = try get_nearest_parent_package_json(rt, state, check_path);
    if (found == null_value) {
        return text_value(rt, check_path);
    }
    assert(value_module.is_string(found));
    return found;
}

//
// The package.json URL and path of a package, as getPackageJSONURL returns them, each owned
// by the caller.
//
pub const PackageJSONLocation = struct {
    url: []u8,
    path: []u8,
    subpath: []u8,
};

//
// parsePackageName(specifier, base): the package name and subpath of a bare specifier, and
// whether the package is scoped, or ERR_INVALID_MODULE_SPECIFIER for a name that starts with
// a dot, holds a percent sign or a backslash, or is a scope with no name.
//
pub const PackageName = struct {
    name: []const u8,
    subpath: []u8,
    is_scoped: bool,
};

pub fn parse_package_name(
    rt: *Runtime,
    state: Value,
    specifier: Value,
    specifier_text: []const u8,
    base: Value,
) Thrown!PackageName {
    var separator_index = std.mem.indexOfScalar(u8, specifier_text, '/');
    var valid_package_name = true;
    var is_scoped = false;
    if (specifier_text.len > 0 and specifier_text[0] == '@') {
        is_scoped = true;
        if (separator_index == null or specifier_text.len == 0) {
            valid_package_name = false;
        } else {
            const start = separator_index.? + 1;
            separator_index = if (std.mem.indexOfScalarPos(u8, specifier_text, start, '/')) |found| found else null;
        }
    }
    const package_name = if (separator_index) |index| specifier_text[0..index] else specifier_text;
    // invalidPackageNameRegEx = /^\.|%|\\/
    if ((package_name.len > 0 and package_name[0] == '.') or
        std.mem.indexOfScalar(u8, package_name, '%') != null or
        std.mem.indexOfScalar(u8, package_name, '\\') != null)
    {
        valid_package_name = false;
    }
    if (!valid_package_name) {
        const allocator = allocator_of(rt);
        const base_path = try file_url_value_to_path(rt, state, base);
        defer allocator.free(base_path);
        return throw_coded(rt, state, "ERR_INVALID_MODULE_SPECIFIER", &.{
            specifier,
            node_shared.text_value(rt, "is not a valid package name"),
            text_value(rt, base_path),
        });
    }
    const allocator = allocator_of(rt);
    var subpath: ArrayList(u8) = .empty;
    subpath.append(allocator, '.') catch out_of_memory(rt);
    if (separator_index) |index| {
        subpath.appendSlice(allocator, specifier_text[index..]) catch out_of_memory(rt);
    }
    return .{
        .name = package_name,
        .subpath = subpath.toOwnedSlice(allocator) catch out_of_memory(rt),
        .is_scoped = is_scoped,
    };
}

//
// getPackageJSONURL(specifier, base): finds the package.json of the package a bare
// specifier names. The package that holds base answers for its own name when its
// package.json has "exports"; otherwise each node_modules directory from base's directory
// up to the root is tried, and the first whose package directory exists matches. No
// package is ERR_MODULE_NOT_FOUND. node's getResolutionRoot is undefined without a virtual
// file system, which jsn has none of, so the walk goes to the root.
//
pub fn get_package_json_url(
    rt: *Runtime,
    state: Value,
    specifier: Value,
    specifier_text: []const u8,
    base: Value,
) Thrown!PackageJSONLocation {
    const allocator = allocator_of(rt);
    const name = try parse_package_name(rt, state, specifier, specifier_text, base);
    errdefer allocator.free(name.subpath);
    const base_string = try conversions.to_string(rt, base);
    const base_text = utf8_of(rt, base_string);
    defer allocator.free(base_text);
    // ResolveSelf
    const scope = try get_package_scope_config(rt, state, base_text);
    defer scope.deinit(allocator);
    if (scope.exists) {
        if (scope.exports != null and scope.name != null and std.mem.eql(u8, scope.name.?, name.name)) {
            const path = allocator.dupe(u8, scope.path) catch out_of_memory(rt);
            return .{ .url = try path_to_file_url(rt, state, path), .path = path, .subpath = name.subpath };
        }
    }
    const first = std.mem.concat(allocator, u8, &.{ "./node_modules/", name.name, "/package.json" }) catch out_of_memory(rt);
    defer allocator.free(first);
    var url = try new_url(rt, first, base_text);
    errdefer allocator.free(url);
    var path = try file_url_to_path(rt, state, url);
    errdefer allocator.free(path);
    var last_length: usize = 0;
    while (true) {
        // StringPrototypeSlice(packageJSONPath, 0, packageJSONPath.length - 13)
        const end = if (path.len >= 13) path.len - 13 else (if (2 * path.len >= 13) 2 * path.len - 13 else 0);
        const stat = internal_module_stat(rt, path[0..end]);
        if (stat != 1) {
            last_length = path.len;
            const step = std.mem.concat(allocator, u8, &.{
                if (name.is_scoped) "../" else "",
                "../../../node_modules/",
                name.name,
                "/package.json",
            }) catch out_of_memory(rt);
            defer allocator.free(step);
            const next_url = try new_url(rt, step, url);
            allocator.free(url);
            url = next_url;
            const next_path = try file_url_to_path(rt, state, url);
            allocator.free(path);
            path = next_path;
            if (path.len != last_length) {
                continue;
            }
            break;
        }
        // Package match.
        return .{ .url = url, .path = path, .subpath = name.subpath };
    }
    const base_path = try file_url_value_to_path(rt, state, base);
    defer allocator.free(base_path);
    return throw_coded(rt, state, "ERR_MODULE_NOT_FOUND", &.{
        text_value(rt, name.name),
        text_value(rt, base_path),
        null_value,
    });
}

//
// internalModuleStat(path) from node's src/node_file.cc: 0 for a file, 1 for a directory
// and a negative error code when the path cannot be read, following symbolic links.
//
pub fn internal_module_stat(rt: *Runtime, path: []const u8) i32 {
    if (compiled_stat(rt, path)) |status| {
        return status;
    }
    var status: platform_module.FileStat = undefined;
    const result = platform_module.file_stat_path(&rt.platform, path, true, &status);
    if (result != 0) {
        return -@as(i32, @intCast(@abs(result)));
    }
    if (status.mode & 0o170000 == 0o040000) {
        return 1;
    }
    return 0;
}

//
// What internalModuleStat gives for `path` from the modules compiled into the program: 0 for the
// path of one, 1 for a folder one is in, or null when no module's path starts with it.
//
pub fn compiled_stat(rt: *Runtime, path: []const u8) ?i32 {
    const program = rt.program orelse return null;
    for (program_info.modules_of(program)) |*module| {
        const module_path = program_info.path_of(module);
        if (path.len == 0 or module_path.len < path.len or !is_same_path(rt, module_path[0..path.len], path)) {
            continue;
        }
        if (module_path.len == path.len) {
            return 0;
        }
        if (module_path[path.len] == '/' or path[path.len - 1] == '/') {
            return 1;
        }
    }
    return null;
}

//
// Returns whether `module_path`, a path as the compiler writes it, with a `/` between folders on
// every system, is the native path `path`.
//
pub fn is_same_path(rt: *Runtime, module_path: []const u8, path: []const u8) bool {
    if (!is_windows(rt)) {
        return std.mem.eql(u8, module_path, path);
    }
    for (module_path, path) |left, right| {
        if (left != (if (right == '\\') '/' else right)) {
            return false;
        }
    }
    return true;
}

//
// Returns the index of the module compiled from the file at the native path `path`, or
// missing_module.
//
pub fn compiled_index(rt: *Runtime, path: []const u8) u64 {
    if (!is_windows(rt)) {
        return module_records.__index_of_exact_path(rt, path);
    }
    const allocator = allocator_of(rt);
    const slashed = allocator.dupe(u8, path) catch out_of_memory(rt);
    defer allocator.free(slashed);
    std.mem.replaceScalar(u8, slashed, '\\', '/');
    return module_records.__index_of_exact_path(rt, slashed);
}

//
// Appends to `out` the text of the package.json at `path` when it is compiled into the program as
// a JSON module, from the module's value, and returns whether it is.
//
pub fn compiled_package_json(rt: *Runtime, path: []const u8, out: *ArrayList(u8)) Thrown!bool {
    if (rt.program == null) {
        return false;
    }
    const index = compiled_index(rt, path);
    if (index == module_records.missing_module or module_records.is_failed(module_records.info_of(rt, index))) {
        return false;
    }
    if (module_records.record_of(rt, index).status != .evaluated) {
        _ = module_records.evaluate(rt, index);
    }
    const value = try node_shared.property(rt, module_records.namespace_of(rt, index), "default");
    const text = try node_shared.call_primordial(rt, json.stringify, undefined_value, &.{value});
    if (!value_module.is_string(text)) {
        return false;
    }
    const allocator = allocator_of(rt);
    const bytes = utf8_of(rt, text);
    defer allocator.free(bytes);
    out.appendSlice(allocator, bytes) catch out_of_memory(rt);
    return true;
}

//
// A package.json as node's PackageConfig::Serialize and the JavaScript deserialisation give
// it to the resolver: whether it exists, the path of the file, and the fields the resolver
// reads. The texts are owned.
//
pub const PackageScope = struct {
    exists: bool,
    path: []u8,
    name: ?[]u8,
    main: ?[]u8,

    //
    // The text of "exports" and of "imports", as esm_resolve.map_value reads it.
    //
    exports: ?[]u8,
    imports: ?[]u8,

    pub fn deinit(self: *const PackageScope, allocator: Allocator) void {
        allocator.free(self.path);
        if (self.exports) |text| allocator.free(text);
        if (self.imports) |text| allocator.free(text);
        if (self.name) |text| allocator.free(text);
        if (self.main) |text| allocator.free(text);
    }
};

//
// Reads the PackageScope of a serialised config, the array [name, main, type, imports,
// exports, filePath, isPrivate] node's C++ returns, as deserializePackageJSON reads it:
// the path is the file path the config carries, and a field that is undefined is absent.
//
pub fn scope_of_serialized(rt: *Runtime, serialized: Value) Thrown!PackageScope {
    const name = try node_shared.array_at(rt, serialized, 0);
    const main = try node_shared.array_at(rt, serialized, 1);
    const imports = try node_shared.array_at(rt, serialized, 3);
    const exports = try node_shared.array_at(rt, serialized, 4);
    const file_path = try node_shared.array_at(rt, serialized, 5);
    return .{
        .exists = true,
        .path = utf8_of(rt, file_path),
        .name = if (value_module.is_string(name)) utf8_of(rt, name) else null,
        .main = if (value_module.is_string(main)) utf8_of(rt, main) else null,
        // exports is defined as a lazy getter whenever it is not null, and reads back as
        // undefined when the config holds none, so `exports != null` is whether it holds
        // one.
        .exports = if (value_module.is_string(exports)) utf8_of(rt, exports) else null,
        .imports = if (value_module.is_string(imports)) utf8_of(rt, imports) else null,
    };
}

//
// getPackageScopeConfig(resolved) from package_json_reader.js with node's C++
// GetPackageScopeConfig: from the URL `resolved`, tries ./package.json and then each
// ../package.json up to the root, stopping at a node_modules/package.json, and gives the
// first package.json found, or a config that does not exist, whose path is the last
// package.json tried.
//
pub fn get_package_scope_config(rt: *Runtime, state: Value, resolved: []const u8) Thrown!PackageScope {
    const allocator = allocator_of(rt);
    var base = parse_url(rt, resolved, null) orelse return throw_invalid_url(rt, resolved, null);
    defer base.deinit(allocator);
    const base_href = href_of(rt, &base);
    defer allocator.free(base_href);
    var package_json_url = parse_url(rt, "./package.json", base_href) orelse {
        return throw_invalid_url(rt, "./package.json", resolved);
    };
    defer package_json_url.deinit(allocator);
    const node_modules_package_path = "/node_modules/package.json";
    while (true) {
        const pathname = pathname_of(rt, &package_json_url);
        defer allocator.free(pathname);
        if (std.mem.endsWith(u8, pathname, node_modules_package_path)) {
            break;
        }
        const file_path = native_file_url_to_path(rt, &package_json_url) orelse {
            // node's FileURLToPath throws and ThrowInvalidURL then throws over it, so the
            // ERR_INVALID_URL for the resolved URL is what reaches the program.
            return throw_invalid_url(rt, resolved, null);
        };
        defer allocator.free(file_path);
        // node's C++ reads the package.json at the path with the long path prefix on
        // Windows, so a config it finds carries that path.
        const namespaced = to_namespaced_path(rt, file_path);
        defer allocator.free(namespaced);
        const context: ErrorContext = .{ .specifier = resolved, .base = null };
        const config = try get_package_json(rt, state, namespaced, &context);
        if (config != null_value) {
            return scope_of_serialized(rt, config);
        }
        const last_href = href_of(rt, &package_json_url);
        defer allocator.free(last_href);
        const last_pathname = pathname_of(rt, &package_json_url);
        defer allocator.free(last_pathname);
        const next = parse_url(rt, "../package.json", last_href) orelse {
            return throw_invalid_url(rt, "../package.json", last_href);
        };
        package_json_url.deinit(allocator);
        package_json_url = next;
        // Terminates at root where ../package.json equals ../../package.json.
        const next_pathname = pathname_of(rt, &package_json_url);
        defer allocator.free(next_pathname);
        if (std.mem.eql(u8, next_pathname, last_pathname)) {
            break;
        }
    }
    const path = native_file_url_to_path(rt, &package_json_url) orelse unreachable;
    return .{ .exists = false, .path = path, .name = null, .main = null, .exports = null, .imports = null };
}

//
// node's C++ url::FileURLToPath for a URL it already holds: the path of a file URL, owned
// by the caller, or null where node's throws (a URL that is not a file URL, a host on Linux
// and macOS, an encoded separator or, on Windows, a path that is not absolute).
//
pub fn native_file_url_to_path(rt: *Runtime, url: *const parser.Url) ?[]u8 {
    if (!std.mem.eql(u8, url.scheme, "file")) {
        return null;
    }
    const path = node_url.path_of_file_url(rt, url, is_windows(rt), .native, null) catch {
        _ = take_exception(rt);
        return null;
    };
    return path;
}

//
// What node's C++ ErrorContext holds for a package.json parse error: the specifier being
// imported and the URL it is imported from, when there is one.
//
pub const ErrorContext = struct {
    specifier: []const u8,
    base: ?[]const u8,
};

//
// GetPackageJSON(path) from node's src/node_modules.cc: the serialised config of the
// package.json at `path`, or null when there is none there. Each path is read once: the
// config, or null for a file that does not exist, is kept in the native cache. A file that
// exists but cannot be read throws ERR_INVALID_PACKAGE_CONFIG, as does one that does not
// parse. `context` is null for the nearest-parent search, which reports no importer.
//
pub fn get_package_json(rt: *Runtime, state: Value, path: []const u8, context: ?*const ErrorContext) Thrown!Value {
    const allocator = allocator_of(rt);
    const cache = try node_shared.state_get(rt, state, "packageConfigs");
    const key = text_value(rt, path);
    const has = try node_shared.call_map(rt, cache, "has", &.{key});
    if (has == value_module.true_value) {
        return node_shared.call_map(rt, cache, "get", &.{key});
    }
    var contents: ArrayList(u8) = .empty;
    defer contents.deinit(allocator);
    const read_error = if (try compiled_package_json(rt, path, &contents)) 0 else read_file(rt, path, &contents);
    if (read_error != 0) {
        const name = error_name(rt, read_error);
        if (!std.mem.eql(u8, name, "ENOENT") and !std.mem.eql(u8, name, "ENOTDIR") and !std.mem.eql(u8, name, "EISDIR")) {
            const message = std.mem.concat(allocator, u8, &.{
                "Cannot read package config ",
                path,
                ": ",
                error_description(rt, read_error),
                ".",
            }) catch out_of_memory(rt);
            defer allocator.free(message);
            return throw_invalid_package_config(rt, message);
        }
        _ = try node_shared.call_map(rt, cache, "set", &.{ key, null_value });
        return null_value;
    }
    const config = try parse_package_json(rt, state, path, contents.items, context);
    _ = try node_shared.call_map(rt, cache, "set", &.{ key, config });
    return config;
}

//
// Reads the whole file at `path` into `out`. Returns 0, or the platform's error code.
//
pub fn read_file(rt: *Runtime, path: []const u8, out: *ArrayList(u8)) i32 {
    const allocator = allocator_of(rt);
    var fd: i64 = 0;
    const opened = platform_module.file_open(&rt.platform, path, platform_module.file_open_read, 0, &fd);
    if (opened != 0) {
        return opened;
    }
    defer _ = platform_module.file_close(&rt.platform, fd);
    var buffer: [16384]u8 = undefined;
    while (true) {
        var count: u32 = 0;
        const result = platform_module.file_read(&rt.platform, fd, &buffer, -1, &count);
        if (result != 0) {
            return result;
        }
        if (count == 0) {
            return 0;
        }
        out.appendSlice(allocator, buffer[0..count]) catch out_of_memory(rt);
    }
}

//
// Returns the libuv name of the platform error `code`, such as ENOENT.
//
pub fn error_name(rt: *Runtime, code: i32) []const u8 {
    const positive: i32 = @intCast(@abs(code));
    if (rt.platform.os == .windows) {
        var errno_value: i32 = 0;
        return node_fs.windows_error_name(positive, &errno_value);
    }
    const entry = node_fs.error_name_of(rt, positive) orelse return "UNKNOWN";
    return entry.name;
}

//
// Returns the message libuv's uv_strerror gives the platform error `code`.
//
pub fn error_description(rt: *Runtime, code: i32) []const u8 {
    const name = error_name(rt, code);
    for (&node_fs.error_names) |*entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            return entry.description;
        }
    }
    return "unknown error";
}

//
// ParsePackageJSON from node's src/node_modules.cc: reads the top-level object of a
// package.json's text and gives the serialised config [name, main, type, imports, exports,
// filePath, isPrivate]. name must be a string; main is kept when it is a string; exports
// and imports are kept as their JSON text when they are an object or an array, and as the
// string itself when a string; type is kept when it is "commonjs" or "module" and is
// "none" otherwise; private is kept when it is a boolean. Keys are compared as written,
// escapes and all, as simdjson's raw key comparison does. Text that is not JSON, or whose
// top level is not an object, throws ERR_INVALID_PACKAGE_CONFIG, with the importer when
// `context` names one with a base.
//
pub fn parse_package_json(
    rt: *Runtime,
    state: Value,
    path: []const u8,
    raw_text: []const u8,
    context: ?*const ErrorContext,
) Thrown!Value {
    const allocator = allocator_of(rt);
    var text = raw_text;
    // simdjson skips a byte order mark.
    if (std.mem.startsWith(u8, text, "\xEF\xBB\xBF")) {
        text = text[3..];
    }
    var fields: PackageFields = .{};
    defer fields.deinit(allocator);
    if (!scan_package_json(allocator, text, &fields)) {
        return throw_parse_error(rt, state, path, context);
    }
    const undefined_or = struct {
        fn of(runtime: *Runtime, field: ?[]const u8) Value {
            if (field) |held| {
                return text_value(runtime, held);
            }
            return undefined_value;
        }
    }.of;
    return array.create_array_from(rt, &.{
        undefined_or(rt, fields.name),
        undefined_or(rt, fields.main),
        node_shared.text_value(rt, fields.type),
        undefined_or(rt, fields.imports),
        undefined_or(rt, fields.exports),
        text_value(rt, path),
        if (fields.is_private) |held| value_module.from_boolean(held) else undefined_value,
    });
}

//
// Throws the ERR_INVALID_PACKAGE_CONFIG node's ParsePackageJSON throws: "Invalid package
// config <path>." or, with an importer, "Invalid package config <path> while importing
// "<specifier>" from <importer's path>.".
//
pub fn throw_parse_error(rt: *Runtime, state: Value, path: []const u8, context: ?*const ErrorContext) Thrown {
    const allocator = allocator_of(rt);
    if (context) |held| {
        if (held.base) |base| {
            const base_path = try file_url_to_path(rt, state, base);
            defer allocator.free(base_path);
            const message = std.mem.concat(allocator, u8, &.{
                "Invalid package config ",
                path,
                " while importing \"",
                held.specifier,
                "\" from ",
                base_path,
                ".",
            }) catch out_of_memory(rt);
            defer allocator.free(message);
            return throw_invalid_package_config(rt, message);
        }
    }
    const message = std.mem.concat(allocator, u8, &.{ "Invalid package config ", path, "." }) catch out_of_memory(rt);
    defer allocator.free(message);
    return throw_invalid_package_config(rt, message);
}

//
// The fields ParsePackageJSON keeps, each owned.
//
pub const PackageFields = struct {
    name: ?[]u8 = null,
    main: ?[]u8 = null,
    type: []const u8 = "none",
    imports: ?[]u8 = null,
    exports: ?[]u8 = null,
    is_private: ?bool = null,

    pub fn deinit(self: *PackageFields, allocator: Allocator) void {
        if (self.name) |held| allocator.free(held);
        if (self.main) |held| allocator.free(held);
        if (self.imports) |held| allocator.free(held);
        if (self.exports) |held| allocator.free(held);
        self.* = .{};
    }
};

//
// Replaces the owned text in `slot` with a copy of `text`.
//
pub fn keep_text(allocator: Allocator, slot: *?[]u8, text: []const u8) void {
    const copy = allocator.dupe(u8, text) catch @panic("out of memory");
    if (slot.*) |held| allocator.free(held);
    slot.* = copy;
}

//
// Walks the JSON text of a package.json with std.json's scanner, filling `fields` as
// ParsePackageJSON does, and returns false where ParsePackageJSON throws: text that is not
// JSON, a top level that is not an object, a name or type that is not a string.
//
pub fn scan_package_json(allocator: Allocator, text: []const u8, fields: *PackageFields) bool {
    var scanner = std.json.Scanner.initCompleteInput(allocator, text);
    defer scanner.deinit();
    const first = scanner.next() catch return false;
    if (first != .object_begin) {
        return false;
    }
    while (true) {
        const key_start = scanner.cursor;
        const key_token = scanner.nextAlloc(allocator, .alloc_always) catch return false;
        switch (key_token) {
            .object_end => break,
            .allocated_string => |held| allocator.free(held),
            else => return false,
        }
        const key = raw_key_of(text, key_start, scanner.cursor);
        const value_type = scanner.peekNextTokenType() catch return false;
        const value_start = scanner.cursor;
        if (std.mem.eql(u8, key, "name")) {
            if (value_type != .string) {
                return false;
            }
            if (!read_string(allocator, &scanner, &fields.name)) return false;
        } else if (std.mem.eql(u8, key, "main")) {
            if (value_type == .string) {
                if (!read_string(allocator, &scanner, &fields.main)) return false;
            } else {
                scanner.skipValue() catch return false;
            }
        } else if (std.mem.eql(u8, key, "exports") or std.mem.eql(u8, key, "imports")) {
            const slot = if (key[0] == 'e') &fields.exports else &fields.imports;
            switch (value_type) {
                .object_begin, .array_begin => {
                    scanner.skipValue() catch return false;
                    keep_text(allocator, slot, raw_value_of(text, value_start, scanner.cursor));
                },
                .string => {
                    if (!read_string(allocator, &scanner, slot)) return false;
                },
                else => scanner.skipValue() catch return false,
            }
        } else if (std.mem.eql(u8, key, "type")) {
            if (value_type != .string) {
                return false;
            }
            var kind: ?[]u8 = null;
            defer if (kind) |held| allocator.free(held);
            if (!read_string(allocator, &scanner, &kind)) return false;
            // Only "commonjs" and "module" change the type, which stays "none" otherwise.
            if (std.mem.eql(u8, kind.?, "commonjs")) {
                fields.type = "commonjs";
            } else if (std.mem.eql(u8, kind.?, "module")) {
                fields.type = "module";
            }
        } else if (std.mem.eql(u8, key, "private")) {
            if (value_type == .true) {
                fields.is_private = true;
            } else if (value_type == .false) {
                fields.is_private = false;
            }
            scanner.skipValue() catch return false;
        } else {
            scanner.skipValue() catch return false;
        }
    }
    const end = scanner.next() catch return false;
    return end == .end_of_document;
}

//
// Reads the string value the scanner is at into `slot`, unescaped. Returns false for text
// that is not JSON.
//
pub fn read_string(allocator: Allocator, scanner: *std.json.Scanner, slot: *?[]u8) bool {
    const token = scanner.nextAlloc(allocator, .alloc_always) catch return false;
    switch (token) {
        .allocated_string => |held| {
            if (slot.*) |old| allocator.free(old);
            slot.* = held;
            return true;
        },
        else => return false,
    }
}

//
// Returns a key's text as written, between its quotes, from where the scanner stood before
// the key (`start`, at a comma, white space or the key's quote) to just after its closing
// quote (`end`).
//
pub fn raw_key_of(text: []const u8, start: usize, end: usize) []const u8 {
    assert(end <= text.len);
    const quote = std.mem.indexOfScalarPos(u8, text, start, '"') orelse return "";
    if (quote + 1 > end - 1) {
        return "";
    }
    return text[quote + 1 .. end - 1];
}

//
// Returns a value's JSON text, from its first character after `start`, which may be at the
// colon or white space before it, to `end`, just after it.
//
pub fn raw_value_of(text: []const u8, start: usize, end: usize) []const u8 {
    var first = start;
    while (first < end and (text[first] == ':' or text[first] == ' ' or text[first] == '\t' or text[first] == '\n' or text[first] == '\r')) {
        first += 1;
    }
    return text[first..end];
}

//
// getNearestParentPackageJSON(checkPath) from package_json_reader.js, with node's C++
// GetNearestParentPackageJSON: the path of the nearest package.json above `check_path`, or
// null when there is none. The answer is kept for the directory the native search starts
// from, so every path in one directory shares one search, as node's cache does with the
// permission model off, which jsn has no permission model to turn on.
//
pub fn get_nearest_parent_package_json(rt: *Runtime, state: Value, check_path: []const u8) Thrown!Value {
    const allocator = allocator_of(rt);
    const cache = try node_shared.state_get(rt, state, "directoryToParentPackageJSONPathCache");
    const key_text = traversal_start_directory(rt, check_path);
    defer allocator.free(key_text);
    const key = text_value(rt, key_text);
    var found_path = try node_shared.call_map(rt, cache, "get", &.{key});
    if (found_path == undefined_value) {
        // node's C++ GetNearestParentPackageJSON gives the path the long path prefix on
        // Windows and puts back the trailing separator path.resolve takes off.
        const slash_check = check_path.len > 0 and check_path[check_path.len - 1] == native_separator(rt);
        const namespaced = to_namespaced_path(rt, check_path);
        defer allocator.free(namespaced);
        const separator = [_]u8{native_separator(rt)};
        const tail: []const u8 = if (slash_check) &separator else "";
        const traversed = std.mem.concat(allocator, u8, &.{ namespaced, tail }) catch out_of_memory(rt);
        defer allocator.free(traversed);
        const result = try traverse_parent(rt, state, traversed);
        if (result == null_value) {
            found_path = null_value;
        } else {
            // deserializePackageJSON(checkPath, result).path: the config's own file path.
            found_path = try node_shared.array_at(rt, result, 5);
        }
        _ = try node_shared.call_map(rt, cache, "set", &.{ key, found_path });
    }
    return found_path;
}

//
// getTraversalStartDirectory(checkPath): the path without its trailing separator when it
// has one, and its dirname otherwise. Owned by the caller.
//
pub fn traversal_start_directory(rt: *Runtime, check_path: []const u8) []u8 {
    const allocator = allocator_of(rt);
    if (check_path.len > 0 and is_separator(rt, check_path[check_path.len - 1])) {
        return allocator.dupe(u8, check_path[0 .. check_path.len - 1]) catch out_of_memory(rt);
    }
    return allocator.dupe(u8, dirname(rt, check_path) orelse check_path) catch out_of_memory(rt);
}

//
// Returns std::filesystem::path::parent_path of a path with no trailing separator, or of a
// path whose last segment is empty: the path without its last segment and the separators
// before it, the root itself for the root, and the path less its trailing separator when
// it ends in one.
//
pub fn parent_path(rt: *Runtime, path: []const u8) []const u8 {
    const root_length = root_length_of(rt, path);
    if (path.len <= root_length) {
        return path;
    }
    var end = path.len;
    if (is_separator(rt, path[end - 1])) {
        // The filename is empty, so the parent is the path less its trailing separators.
        while (end > root_length and is_separator(rt, path[end - 1])) {
            end -= 1;
        }
        return path[0..end];
    }
    while (end > root_length and !is_separator(rt, path[end - 1])) {
        end -= 1;
    }
    while (end > root_length and is_separator(rt, path[end - 1])) {
        end -= 1;
    }
    return path[0..end];
}

//
// Returns the path separator of the running system: '\\' on Windows and '/' elsewhere, as
// std::filesystem::path::preferred_separator.
//
pub fn native_separator(rt: *Runtime) u8 {
    return if (is_windows(rt)) '\\' else '/';
}

//
// node's C++ ToNamespacedPath (src/path.cc), owned by the caller: on Windows, the resolved
// path with the long path prefix, "\\?\" before a drive's path and "\\?\UNC\" in place of
// the "\\" of a UNC path, and the path as it is when it is empty, resolves to two bytes or
// fewer, or has neither form; on Linux and macOS, the path as it is.
//
pub fn to_namespaced_path(rt: *Runtime, path: []const u8) []u8 {
    return namespaced_path_for(rt, path, is_windows(rt));
}

//
// to_namespaced_path for Windows when `windows` is set and for Linux and macOS otherwise,
// whatever system the program runs on.
//
pub fn namespaced_path_for(rt: *Runtime, path: []const u8, windows: bool) []u8 {
    const allocator = allocator_of(rt);
    if (!windows or path.len == 0) {
        return allocator.dupe(u8, path) catch out_of_memory(rt);
    }
    const normalized = node_url.resolve_file_path(rt, path, true);
    defer allocator.free(normalized);
    // path.win32.resolve's form: backslashes, and no trailing separator past the root.
    std.mem.replaceScalar(u8, normalized, '/', '\\');
    var length = normalized.len;
    const is_root = length == 1 or (length == 3 and normalized[1] == ':');
    if (!is_root and normalized[length - 1] == '\\') {
        length -= 1;
    }
    const resolved = normalized[0..length];
    if (resolved.len <= 2) {
        return allocator.dupe(u8, path) catch out_of_memory(rt);
    }
    if (resolved[0] == '\\') {
        if (resolved[1] == '\\' and resolved[2] != '?' and resolved[2] != '.') {
            return std.mem.concat(allocator, u8, &.{ "\\\\?\\UNC\\", resolved[2..] }) catch out_of_memory(rt);
        }
    } else if (std.ascii.isAlphabetic(resolved[0]) and resolved[1] == ':' and resolved[2] == '\\') {
        return std.mem.concat(allocator, u8, &.{ "\\\\?\\", resolved }) catch out_of_memory(rt);
    }
    return allocator.dupe(u8, path) catch out_of_memory(rt);
}

//
// Returns how many bytes of `path` are its root: "/" on Linux and macOS, and on Windows a
// drive with its separator, such as "C:\", the same after the long path prefix, such as
// "\\?\C:\", or a lone separator. A relative path has none.
//
pub fn root_length_of(rt: *Runtime, path: []const u8) usize {
    if (is_windows(rt) and path.len >= 6 and std.mem.startsWith(u8, path, "\\\\?\\") and path[5] == ':') {
        if (path.len >= 7 and is_separator(rt, path[6])) {
            return 7;
        }
        return 6;
    }
    if (is_windows(rt) and path.len >= 2 and path[1] == ':') {
        if (path.len >= 3 and is_separator(rt, path[2])) {
            return 3;
        }
        return 2;
    }
    if (path.len >= 1 and is_separator(rt, path[0])) {
        return 1;
    }
    return 0;
}

//
// Returns the last segment of a path, as std::filesystem::path::filename gives it.
//
pub fn filename_of(rt: *Runtime, path: []const u8) []const u8 {
    var start = path.len;
    while (start > 0 and !is_separator(rt, path[start - 1])) {
        start -= 1;
    }
    return path[start..];
}

//
// TraverseParent from node's src/node_modules.cc: from the directory of `check_path` (the
// path itself when it ends in a separator, as NormalizePath keeps it), tries each
// directory's package.json up to, but not including, the root, stopping with none at a
// directory named node_modules. Gives the first config found, or null.
//
pub fn traverse_parent(rt: *Runtime, state: Value, check_path: []const u8) Thrown!Value {
    const allocator = allocator_of(rt);
    var current: []const u8 = check_path;
    while (true) {
        current = parent_path(rt, current);
        // We don't need to try "/".
        if (std.mem.eql(u8, parent_path(rt, current), current)) {
            break;
        }
        if (std.mem.eql(u8, filename_of(rt, current), "node_modules")) {
            return null_value;
        }
        const separator: []const u8 = if (is_windows(rt)) "\\" else "/";
        const package_json_path = std.mem.concat(allocator, u8, &.{ current, separator, "package.json" }) catch out_of_memory(rt);
        defer allocator.free(package_json_path);
        const config = try get_package_json(rt, state, package_json_path, null);
        if (config != null_value) {
            return config;
        }
    }
    return null_value;
}

//
// shouldBeTreatedAsRelativeOrAbsolutePath(specifier): not the empty string, and starting
// with '/' or relative as isRelativeSpecifier has it: '.', './...', '..' or '../...'.
//
pub fn should_be_treated_as_relative_or_absolute_path(specifier: []const u8) bool {
    if (specifier.len == 0) {
        return false;
    }
    if (specifier[0] == '/') {
        return true;
    }
    return is_relative_specifier(specifier);
}

pub fn is_relative_specifier(specifier: []const u8) bool {
    if (specifier.len > 0 and specifier[0] == '.') {
        if (specifier.len == 1 or specifier[1] == '/') {
            return true;
        }
        if (specifier[1] == '.') {
            if (specifier.len == 2 or specifier[2] == '/') {
                return true;
            }
        }
    }
    return false;
}

//
// defaultResolve(specifier, { parentURL, conditions }) from resolve.js, for a string parent URL:
// a data: URL resolves to itself and a node: specifier to the specifier; any
// other goes through moduleResolve. Returns the resolved URL's href, owned by the caller.
// --preserve-symlinks is never set, so symbolic links are followed.
//
pub fn default_resolve(
    rt: *Runtime,
    state: Value,
    specifier: []const u8,
    parent_url: []const u8,
    conditions: []const []const u8,
) Thrown![]u8 {
    const allocator = allocator_of(rt);
    var parsed: ?parser.Url = null;
    defer if (parsed) |*held| held.deinit(allocator);
    if (should_be_treated_as_relative_or_absolute_path(specifier)) {
        // URLParse(specifier, URLParse(parentURL))
        if (parent_url.len > 0) {
            if (parse_url(rt, parent_url, null)) |parent_parsed| {
                var held_parent = parent_parsed;
                defer held_parent.deinit(allocator);
                const parent_href = href_of(rt, &held_parent);
                defer allocator.free(parent_href);
                parsed = parse_url(rt, specifier, parent_href);
            } else {
                parsed = parse_url(rt, specifier, null);
            }
        } else {
            parsed = parse_url(rt, specifier, null);
        }
    } else {
        parsed = parse_url(rt, specifier, null);
    }
    if (parsed) |*held| {
        if (std.mem.eql(u8, held.scheme, "data")) {
            return href_of(rt, held);
        }
        if (std.mem.eql(u8, held.scheme, "node")) {
            return allocator.dupe(u8, specifier) catch out_of_memory(rt);
        }
    }
    return module_resolve(rt, state, specifier, parent_url, conditions) catch |failure| {
        const thrown = rt.pending_exception;
        if (value_module.is_object(thrown)) {
            const code = node_shared.property(rt, thrown, "code") catch return failure;
            rt.pending_exception = thrown;
            if (value_module.is_string(code) and
                (string.equals_latin1(rt, code, "ERR_MODULE_NOT_FOUND") or
                    string.equals_latin1(rt, code, "ERR_UNSUPPORTED_DIR_IMPORT")))
            {
                var arena: std.heap.ArenaAllocator = .init(allocator);
                defer arena.deinit();
                const resolver: esm_resolve.Resolver = .{
                    .rt = rt,
                    .state = state,
                    .arena = arena.allocator(),
                    .conditions = &esm_resolve.require_conditions,
                };
                var hinted = specifier;
                if (std.mem.startsWith(u8, specifier, "file://")) {
                    _ = take_exception(rt);
                    hinted = cjs_resolve.keep(&resolver, try file_url_to_path(rt, state, specifier));
                    rt.pending_exception = thrown;
                }
                try cjs_resolve.decorate_with_commonjs_hint(&resolver, hinted, parent_url);
            }
        }
        return failure;
    };
}

//
// moduleResolve(specifier, base, conditions, preserveSymlinks) from resolve.js, for a
// string base: a relative or absolute specifier resolves against the base, a URL is taken
// as it is, and anything else goes to packageResolve; a file: result is finalised.
// Returns the href, owned by the caller.
//
pub fn module_resolve(
    rt: *Runtime,
    state: Value,
    specifier: []const u8,
    base: []const u8,
    conditions: []const []const u8,
) Thrown![]u8 {
    const allocator = allocator_of(rt);
    const colon = std.mem.indexOfScalar(u8, base, ':');
    const protocol = if (colon) |index| base[0 .. index + 1] else "";
    const is_data = std.mem.eql(u8, protocol, "data:");
    var resolved: []u8 = undefined;
    if (should_be_treated_as_relative_or_absolute_path(specifier)) {
        resolved = new_url(rt, specifier, base) catch {
            const cause = take_exception(rt);
            return throw_unsupported_resolve_request(rt, state, specifier, base, cause);
        };
    } else if (std.mem.eql(u8, protocol, "file:") and specifier.len > 0 and specifier[0] == '#') {
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        const found = try esm_resolve.package_imports_resolve(&.{
            .rt = rt,
            .state = state,
            .arena = arena.allocator(),
            .conditions = conditions,
        }, specifier, base);
        resolved = allocator.dupe(u8, found) catch out_of_memory(rt);
    } else {
        if (parse_url(rt, specifier, null)) |url| {
            var held = url;
            defer held.deinit(allocator);
            resolved = href_of(rt, &held);
        } else {
            if (is_data and !can_be_required_without_scheme(specifier)) {
                const cause = make_invalid_url(rt, specifier, null);
                return throw_unsupported_resolve_request(rt, state, specifier, base, cause);
            }
            resolved = try package_resolve(rt, state, specifier, base, conditions);
        }
    }
    if (!std.mem.startsWith(u8, resolved, "file:")) {
        return resolved;
    }
    defer allocator.free(resolved);
    return finalize_resolution(rt, state, resolved, base);
}

//
// Throws ERR_UNSUPPORTED_RESOLVE_REQUEST(specifier, base) with `cause` set on it as an own
// property, as setOwnProperty sets it.
//
pub fn throw_unsupported_resolve_request(
    rt: *Runtime,
    state: Value,
    specifier: []const u8,
    base: []const u8,
    cause: Value,
) Thrown {
    const codes = try node_shared.state_get(rt, state, "codes");
    const constructor = try node_shared.property(rt, codes, "ERR_UNSUPPORTED_RESOLVE_REQUEST");
    const made = try node_shared.make_node_error(rt, constructor, &.{ text_value(rt, specifier), text_value(rt, base) });
    node_shared.define_data(rt, made, "cause", cause, attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// BuiltinModule.canBeRequiredWithoutScheme(specifier): whether `specifier` names a built-in
// module that can be required without the node: scheme.
//
pub fn can_be_required_without_scheme(specifier: []const u8) bool {
    for (node_commonjs.builtin_module_names) |name| {
        if (std.mem.eql(u8, name, specifier)) {
            return true;
        }
    }
    return false;
}

//
// finalizeResolution(resolved, base, preserveSymlinks) from resolve.js: refuses an encoded
// separator in the path, gives ERR_UNSUPPORTED_DIR_IMPORT for a directory and
// ERR_MODULE_NOT_FOUND for a path that is not a file, and returns the href of the file URL
// of the file's real path, with the resolved URL's query and fragment. Owned by the caller.
//
pub fn finalize_resolution(rt: *Runtime, state: Value, resolved: []const u8, base: []const u8) Thrown![]u8 {
    const allocator = allocator_of(rt);
    var resolved_url = parse_url(rt, resolved, null) orelse unreachable;
    defer resolved_url.deinit(allocator);
    const pathname = pathname_of(rt, &resolved_url);
    defer allocator.free(pathname);
    // encodedSepRegEx = /%2F|%5C/i
    if (has_encoded_separator(pathname)) {
        const base_path = try base_path_or_base(rt, state, base);
        return throw_coded(rt, state, "ERR_INVALID_MODULE_SPECIFIER", &.{
            text_value(rt, pathname),
            node_shared.text_value(rt, "must not include encoded \"/\" or \"\\\" characters"),
            base_path,
        });
    }
    const path = file_url_to_path(rt, state, resolved) catch |failure| {
        const thrown = take_exception(rt);
        if (value_module.is_object(thrown)) {
            node_shared.define_data(rt, thrown, "input", text_value(rt, resolved), attribute.default_data);
            node_shared.define_data(rt, thrown, "module", text_value(rt, base), attribute.default_data);
        }
        rt.pending_exception = thrown;
        return failure;
    };
    defer allocator.free(path);
    // node passes path.slice(-1), the last character, for a path ending in '/': kept.
    const stat_path = if (std.mem.endsWith(u8, path, "/")) path[path.len - 1 ..] else path;
    const stats = internal_module_stat(rt, stat_path);
    if (stats == 1) {
        const base_path = try base_path_or_base(rt, state, base);
        return throw_coded(rt, state, "ERR_UNSUPPORTED_DIR_IMPORT", &.{
            text_value(rt, path),
            base_path,
            text_value(rt, resolved),
        });
    } else if (stats != 0) {
        // node also tells a watching parent process about the path here, when
        // WATCH_REPORT_DEPENDENCIES is set and the process has an IPC channel, which a jsn
        // executable never has.
        const base_path = try base_path_or_base(rt, state, base);
        return throw_coded(rt, state, "ERR_MODULE_NOT_FOUND", &.{
            text_value(rt, if (path.len > 0) path else pathname),
            base_path,
            text_value(rt, resolved),
        });
    }
    const real = try real_path(rt, path);
    defer allocator.free(real);
    const separator: []const u8 = if (is_windows(rt)) "\\" else "/";
    const with_slash = std.mem.concat(allocator, u8, &.{ real, if (std.mem.endsWith(u8, path, separator)) "/" else "" }) catch out_of_memory(rt);
    defer allocator.free(with_slash);
    const href = try path_to_file_url(rt, state, with_slash);
    defer allocator.free(href);
    var url = parse_url(rt, href, null) orelse unreachable;
    defer url.deinit(allocator);
    // resolved.search = search; resolved.hash = hash: the setters drop an empty query or
    // fragment and keep a non-empty one.
    if (url.query) |held| allocator.free(held);
    url.query = null;
    if (resolved_url.query) |query| {
        if (query.len > 0) url.query = allocator.dupe(u8, query) catch out_of_memory(rt);
    }
    if (url.fragment) |held| allocator.free(held);
    url.fragment = null;
    if (resolved_url.fragment) |fragment| {
        if (fragment.len > 0) url.fragment = allocator.dupe(u8, fragment) catch out_of_memory(rt);
    }
    return href_of(rt, &url);
}

//
// Returns whether `pathname` holds %2F or %5C in either case, as encodedSepRegEx tests.
//
pub fn has_encoded_separator(pathname: []const u8) bool {
    var index: usize = 0;
    while (index + 3 <= pathname.len) : (index += 1) {
        const piece = pathname[index .. index + 3];
        if (std.ascii.eqlIgnoreCase(piece, "%2F") or std.ascii.eqlIgnoreCase(piece, "%5C")) {
            return true;
        }
    }
    return false;
}

//
// `let basePath; try { basePath = fileURLToPath(base); } catch { basePath = base; }`
//
pub fn base_path_or_base(rt: *Runtime, state: Value, base: []const u8) Thrown!Value {
    const allocator = allocator_of(rt);
    const path = file_url_to_path(rt, state, base) catch {
        _ = take_exception(rt);
        return text_value(rt, base);
    };
    defer allocator.free(path);
    return text_value(rt, path);
}

//
// The real path of `path`, every symbolic link followed, owned by the caller, or the
// system error node's realpathSync throws, made as node:fs makes it.
//
pub fn real_path(rt: *Runtime, path: []const u8) Thrown![]u8 {
    const allocator = allocator_of(rt);
    // The path of a compiled module is its file's real path.
    if (compiled_stat(rt, path) == 0) {
        return allocator.dupe(u8, path) catch out_of_memory(rt);
    }
    var buffer = allocator.alloc(u8, 4096) catch out_of_memory(rt);
    defer allocator.free(buffer);
    var length: u32 = 0;
    var result = platform_module.file_realpath(&rt.platform, path, buffer, &length);
    if (result != 0 and length > buffer.len) {
        allocator.free(buffer);
        buffer = allocator.alloc(u8, length) catch out_of_memory(rt);
        result = platform_module.file_realpath(&rt.platform, path, buffer, &length);
    }
    if (result != 0) {
        const name = error_name(rt, result);
        const message = std.mem.concat(allocator, u8, &.{ name, ": ", error_description(rt, result), ", realpath '", path, "'" }) catch out_of_memory(rt);
        defer allocator.free(message);
        const made = errors.create_error(rt, .@"error", message);
        node_shared.define_data(rt, made, "code", node_shared.text_value(rt, name), attribute.default_data);
        return runtime_state.throw_value(rt, made);
    }
    return allocator.dupe(u8, buffer[0..length]) catch out_of_memory(rt);
}

//
// packageResolve(specifier, base, conditions) from resolve.js: a built-in module's node: URL,
// or else finds the package's package.json, then resolves its "exports" when it has them, its main
// entry for the package itself, or the subpath against the package. No package map is ever enabled
// in jsn. Returns the href, owned by the caller.
//
pub fn package_resolve(
    rt: *Runtime,
    state: Value,
    specifier: []const u8,
    base: []const u8,
    conditions: []const []const u8,
) Thrown![]u8 {
    const allocator = allocator_of(rt);
    if (can_be_required_without_scheme(specifier)) {
        return std.mem.concat(allocator, u8, &.{ "node:", specifier }) catch out_of_memory(rt);
    }
    const location = try get_package_json_url(rt, state, text_value(rt, specifier), specifier, text_value(rt, base));
    defer allocator.free(location.url);
    defer allocator.free(location.path);
    defer allocator.free(location.subpath);
    // packageJsonReader.read(packageJSONPath, { specifier, base, isESM: true })
    const context: ErrorContext = .{ .specifier = specifier, .base = base };
    const config = try get_package_json(rt, state, location.path, &context);
    var scope: ?PackageScope = null;
    defer if (scope) |*held| held.deinit(allocator);
    if (config != null_value) {
        scope = try scope_of_serialized(rt, config);
    }
    if (scope) |*held| {
        if (held.exports) |text| {
            var arena: std.heap.ArenaAllocator = .init(allocator);
            defer arena.deinit();
            const found = try esm_resolve.package_exports_resolve(&.{
                .rt = rt,
                .state = state,
                .arena = arena.allocator(),
                .conditions = conditions,
            }, location.url, location.subpath, try esm_resolve.map_value(rt, text), base);
            return allocator.dupe(u8, found) catch out_of_memory(rt);
        }
    }
    if (std.mem.eql(u8, location.subpath, ".")) {
        const main: ?[]const u8 = if (scope) |*held| held.main else null;
        return legacy_main_resolve(rt, state, location.url, main, base);
    }
    return new_url(rt, location.subpath, location.url);
}

//
// The extensions node's C++ LegacyMainResolve tries, in order: indexes 0 to 6 after the
// main field, 7 to 9 after ./index.
//
pub const legacy_main_extensions = [_][]const u8{
    "",          ".js",         ".json",       ".node",
    "/index.js", "/index.json", "/index.node", ".js",
    ".json",     ".node",
};

//
// The same extensions as node's JavaScript legacyMainResolveExtensions writes them, which it
// joins to the main field, or to nothing for indexes 7 to 9, to make the resolved path.
//
pub const legacy_main_resolve_extensions = [_][]const u8{
    "",             ".js",          ".json",       ".node",
    "/index.js",    "/index.json",  "/index.node", "./index.js",
    "./index.json", "./index.node",
};

//
// legacyMainResolve(packageJSONUrl, packageConfig, base) from resolve.js, with node's C++
// LegacyMainResolve: tries the main field with each extension, then ./index with .js,
// .json and .node, and returns the href of the file URL of the first file found, owned by
// the caller, or ERR_MODULE_NOT_FOUND for the first path tried. node's JavaScript then
// emits DEP0151 when an ES module was found this way; jsn leaves the warning out, as it
// leaves out what node deprecates.
//
pub fn legacy_main_resolve(
    rt: *Runtime,
    state: Value,
    package_json_url: []const u8,
    main: ?[]const u8,
    base: []const u8,
) Thrown![]u8 {
    const allocator = allocator_of(rt);
    const directory_url = try new_url(rt, ".", package_json_url);
    defer allocator.free(directory_url);
    const package_path = try file_url_to_path(rt, state, directory_url);
    defer allocator.free(package_path);
    var package_initial_file: ?[]u8 = null;
    defer if (package_initial_file) |held| allocator.free(held);
    if (main) |main_field| {
        const initial = try resolve_path(rt, &.{ package_path, main_field });
        package_initial_file = initial;
        for (legacy_main_extensions[0..7], 0..) |extension, index| {
            const file_path = std.mem.concat(allocator, u8, &.{ initial, extension }) catch out_of_memory(rt);
            defer allocator.free(file_path);
            if (internal_module_stat(rt, file_path) == 0) {
                return main_resolved(rt, state, package_path, main, index);
            }
        }
    }
    const index_path = try resolve_path(rt, &.{ package_path, "./index" });
    defer allocator.free(index_path);
    for (legacy_main_extensions[7..10], 7..) |extension, index| {
        const file_path = std.mem.concat(allocator, u8, &.{ index_path, extension }) catch out_of_memory(rt);
        defer allocator.free(file_path);
        if (internal_module_stat(rt, file_path) == 0) {
            return main_resolved(rt, state, package_path, main, index);
        }
    }
    if (package_initial_file == null) {
        package_initial_file = std.mem.concat(allocator, u8, &.{ index_path, ".js" }) catch out_of_memory(rt);
    }
    // THROW_ERR_MODULE_NOT_FOUND from C++: a plain Error with the code, naming the first
    // path tried and the base's file path.
    var base_url = parse_url(rt, base, null) orelse {
        const made = errors.create_error(rt, .type_error, "Invalid URL");
        node_shared.define_data(rt, made, "code", node_shared.text_value(rt, "ERR_INVALID_URL"), attribute.default_data);
        return runtime_state.throw_value(rt, made);
    };
    defer base_url.deinit(allocator);
    const module_base = native_file_url_to_path(rt, &base_url) orelse return throw_invalid_url(rt, base, null);
    defer allocator.free(module_base);
    const message = std.mem.concat(allocator, u8, &.{
        "Cannot find package '",
        package_initial_file.?,
        "' imported from ",
        module_base,
    }) catch out_of_memory(rt);
    defer allocator.free(message);
    const made = errors.create_error(rt, .@"error", message);
    node_shared.define_data(rt, made, "code", node_shared.text_value(rt, "ERR_MODULE_NOT_FOUND"), attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// The href of the file legacyMainResolve found at extension `index`: the main field, or
// './' with no main field, for indexes up to 6, and nothing for the rest, joined to the
// extension and resolved against the package directory. Owned by the caller.
//
pub fn main_resolved(rt: *Runtime, state: Value, package_path: []const u8, main: ?[]const u8, index: usize) Thrown![]u8 {
    const allocator = allocator_of(rt);
    var maybe_main: []const u8 = "";
    if (index <= 6) {
        maybe_main = if (main) |held| (if (held.len > 0) held else "./") else "./";
    }
    const joined = std.mem.concat(allocator, u8, &.{ maybe_main, legacy_main_resolve_extensions[index] }) catch out_of_memory(rt);
    defer allocator.free(joined);
    const resolved = try resolve_path(rt, &.{ package_path, joined });
    defer allocator.free(resolved);
    return path_to_file_url(rt, state, resolved);
}

//
// path.resolve(...parts) for the running system, owned by the caller.
//
pub fn resolve_path(rt: *Runtime, parts: []const []const u8) Thrown![]u8 {
    var values: [4]Value = undefined;
    for (parts, 0..) |part, index| {
        values[index] = text_value(rt, part);
    }
    const arguments = values[0..parts.len];
    const resolved = if (is_windows(rt))
        try node_path.resolve_win32(rt, arguments)
    else
        try node_path.resolve_posix(rt, arguments);
    return utf8_of(rt, resolved);
}

//
// The folder `path` is in on the running system, or null for a root and a name alone.
//
pub fn dirname(rt: *Runtime, path: []const u8) ?[]const u8 {
    return if (is_windows(rt)) std.fs.path.dirnameWindows(path) else std.fs.path.dirnamePosix(path);
}

//
// The last part of `path` on the running system.
//
pub fn basename(rt: *Runtime, path: []const u8) []const u8 {
    return if (is_windows(rt)) std.fs.path.basenameWindows(path) else std.fs.path.basenamePosix(path);
}

test {
    _ = @import("node-package-json.test.zig");
}
