//
// What import() and import.source() find while a program runs: the module a specifier names, as
// node's loader resolves it (resolve.js and get_format.js in lib/internal/modules/esm of node
// v26.15.0, translated in node-package-json.zig, node-esm-resolve.zig and here), or the error node
// gives. The compiler resolves a specifier written out in the program, so this runs for one worked
// out as the program runs, for one whose file was not there when the program was compiled, and to make
// the error of a module whose own static import names nothing. See docs/runtime-abi.md.
//
// The one departure from node: a file that is there but was not compiled into the program cannot be
// loaded, since jsn compiles no code while a program runs, so it gives an EvalError
// (throw_not_compiled in exports-elements.zig).
//
// The CommonJS loader (builtins/node-commonjs.zig) finds here, through the functions below, what a
// `require` or `require.resolve` of a name worked out as the program runs names, and import.meta.resolve
// is made here.
//

const std = @import("std");
const array = @import("array.zig");
const data_url = @import("data-url.zig");
const cjs_resolve = @import("builtins/node-cjs-resolve.zig");
const conversions = @import("conversions.zig");
const define = @import("builtins/define.zig");
const esm_resolve = @import("builtins/node-esm-resolve.zig");
const exports_elements = @import("exports-elements.zig");
const import_attributes = @import("import-attributes.zig");
const module_records = @import("module-records.zig");
const node_commonjs = @import("builtins/node-commonjs.zig");
const node_path = @import("builtins/node-path.zig");
const node_shared = @import("builtins/node-shared.zig");
const object = @import("object.zig");
const package_json = @import("builtins/node-package-json.zig");
const program_info = @import("program-info.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const Allocator = std.mem.Allocator;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// What a specifier names.
//
pub const Found = union(enum) {
    //
    // The index of a module compiled into the program.
    //
    module: u64,

    //
    // A module node would load that the program does not hold.
    //
    not_compiled: NotCompiled,
};

//
// A module node would load that the program does not hold. Its text is in the allocator the search for
// it was given.
//
pub const NotCompiled = struct {
    //
    // The path of its file, or its URL when it has no file.
    //
    path: []const u8,

    //
    // The query and the fragment of the URL of its file, or "".
    //
    url_suffix: []const u8 = "",
};

//
// A `require` or `require.resolve` of the CommonJS loader, of a request that names no built-in module.
//
pub const RequireRequest = struct {
    //
    // The request, a string.
    //
    request: Value,

    //
    // The `filename` and the `paths` of the module that makes the request.
    //
    filename: Value,
    paths: Value,

    //
    // The second argument of require.resolve, or undefined.
    //
    options: Value,
};

//
// The functions the module records and the CommonJS loader call here, through a slot that is null in a
// program that keeps none of this code (module_records.resolution).
//
pub const Functions = struct {
    throw_failed_resolution: *const @TypeOf(throw_failed_resolution),
    find_required: *const @TypeOf(find_required),
    throw_not_compiled: *const @TypeOf(exports_elements.throw_not_compiled),
    created_require_path: *const @TypeOf(created_require_path),
    make_import_meta_resolve: *const @TypeOf(make_import_meta_resolve),
};

//
// What module_records.resolution holds.
//
pub const kept_functions: Functions = .{
    .throw_failed_resolution = &throw_failed_resolution,
    .find_required = &find_required,
    .throw_not_compiled = &exports_elements.throw_not_compiled,
    .created_require_path = &created_require_path,
    .make_import_meta_resolve = &make_import_meta_resolve,
};

//
// Returns the state the resolution functions take, made the first time.
//
pub fn resolver_state(rt: *Runtime) Thrown!Value {
    const table = module_records.table_of(rt);
    if (table.resolver_state == value_module.undefined_value) {
        const codes = try import_attributes.internal_errors_export(rt, "codes");
        const state = try package_json.make_resolver_state(rt, codes);
        table.resolver_state = state;
    }
    return table.resolver_state;
}

//
// Returns the URL of the module at `path`, which a specifier in it is resolved against. In `gpa`.
//
pub fn url_of(rt: *Runtime, gpa: Allocator, path: []const u8) []const u8 {
    if (std.mem.startsWith(u8, path, "node:")) {
        return path;
    }
    var url: std.ArrayList(u8) = .empty;
    defer url.deinit(runtime_state.system_allocator(rt));
    module_records.append_file_url(rt, &url, path);
    return gpa.dupe(u8, url.items) catch package_json.out_of_memory(rt);
}

//
// Returns what `specifier` names in the module at `parent_url`, or throws the error node's loader
// gives for it: defaultResolve, then the checks of the format and of the scheme. Its text is in
// `gpa`, an arena.
//
pub fn find_import(rt: *Runtime, gpa: Allocator, parent_url: []const u8, specifier: []const u8) Thrown!Found {
    const state = try resolver_state(rt);
    const resolver: esm_resolve.Resolver = .{
        .rt = rt,
        .state = state,
        .arena = gpa,
        .conditions = &esm_resolve.import_conditions,
    };
    const resolved = try package_json.default_resolve(rt, state, specifier, parent_url, resolver.conditions);
    return find_url(&resolver, esm_resolve.keep(&resolver, resolved));
}

//
// Returns the module at the URL `href`, or throws node's error for one its loader does not load.
//
pub fn find_url(resolver: *const esm_resolve.Resolver, href: []const u8) Thrown!Found {
    const rt = resolver.rt;
    if (std.mem.startsWith(u8, href, "node:")) {
        return find_builtin(resolver, href);
    }
    if (data_url.is_data_url(href)) {
        const index = module_records.index_of_path(rt, href);
        if (index != module_records.missing_module) {
            return .{ .module = index };
        }
        const body = data_url.body_of(resolver.arena, href) catch package_json.out_of_memory(rt);
        if (body == null) {
            return package_json.throw_invalid_url(rt, href, null);
        }
        if (data_url.format_of(href) == .unknown) {
            // throwUnknownModuleFormat
            const mime = if (data_url.mime_of(href)) |text| package_json.text_value(rt, text) else value_module.null_value;
            return package_json.throw_coded(rt, resolver.state, "ERR_UNKNOWN_MODULE_FORMAT", &.{
                mime,
                package_json.text_value(rt, href),
            });
        }
        return .{ .not_compiled = .{ .path = href } };
    }
    if (!std.mem.startsWith(u8, href, "file:")) {
        return throw_unsupported_scheme(resolver, href);
    }
    const path = try esm_resolve.file_url_to_path(resolver, href);
    if (data_url.unknown_extension(path)) |extension| {
        return package_json.throw_coded(rt, resolver.state, "ERR_UNKNOWN_FILE_EXTENSION", &.{
            package_json.text_value(rt, extension),
            package_json.text_value(rt, path),
        });
    }
    const url_suffix = href[std.mem.indexOfAny(u8, href, "?#") orelse href.len ..];
    const index = module_records.index_of_url(rt, path, url_suffix);
    if (index != module_records.missing_module) {
        return .{ .module = index };
    }
    return .{ .not_compiled = .{ .path = path, .url_suffix = url_suffix } };
}

//
// Returns the built-in module `href`, a `node:` URL, or throws ERR_UNKNOWN_BUILTIN_MODULE when node
// has none of the name.
//
pub fn find_builtin(resolver: *const esm_resolve.Resolver, href: []const u8) Thrown!Found {
    const rt = resolver.rt;
    const index = module_records.index_of_path(rt, href);
    const name = href["node:".len..];
    const is_internal = std.mem.startsWith(u8, name, "internal/");
    if (index != module_records.missing_module and !is_internal) {
        return .{ .module = index };
    }
    for (node_commonjs.builtin_module_names ++ node_commonjs.scheme_only_module_names) |known| {
        if (std.mem.eql(u8, known, name) or std.mem.eql(u8, known, href)) {
            return .{ .not_compiled = .{ .path = href } };
        }
    }
    return package_json.throw_coded(rt, resolver.state, "ERR_UNKNOWN_BUILTIN_MODULE", &.{package_json.text_value(rt, href)});
}

//
// Throws ERR_UNSUPPORTED_ESM_URL_SCHEME for `href`, as throwIfUnsupportedURLScheme and getSource do,
// with an object that has the protocol the message reads in place of node's URL.
//
pub fn throw_unsupported_scheme(resolver: *const esm_resolve.Resolver, href: []const u8) Thrown {
    const rt = resolver.rt;
    const scheme = href[0 .. (std.mem.indexOfScalar(u8, href, ':') orelse unreachable) + 1];
    const url = object.create_object(rt, value_module.null_value);
    const protocol = package_json.text_value(rt, scheme);
    object.add_property(rt, url, define.key_of(rt, "protocol"), protocol, value_module.undefined_value, property_table.attribute.default_data);
    const schemes = array.create_array(rt, 0);
    array.append(rt, schemes, string.string_from_latin1(rt, "file"));
    array.append(rt, schemes, string.string_from_latin1(rt, "data"));
    if (!std.mem.eql(u8, scheme, "http:") and !std.mem.eql(u8, scheme, "https:")) {
        array.append(rt, schemes, string.string_from_latin1(rt, "node"));
    }
    return package_json.throw_coded(rt, resolver.state, "ERR_UNSUPPORTED_ESM_URL_SCHEME", &.{ url, schemes });
}

//
// Throws the error of the module that failed because the import `message` holds names nothing the
// loader can load: the path of the importing module, whose length comes first, and the specifier.
//
pub fn throw_failed_resolution(rt: *Runtime, message: []const u8) Thrown {
    const length = std.mem.readInt(u32, message[0..4], .little);
    const referrer_path = message[4..][0..length];
    const specifier = message[4 + length ..];
    var arena: std.heap.ArenaAllocator = .init(runtime_state.system_allocator(rt));
    defer arena.deinit();
    // A file that has come since the program was compiled is not in it.
    const parent_url = url_of(rt, arena.allocator(), referrer_path);
    const missing: NotCompiled = switch (try find_import(rt, arena.allocator(), parent_url, specifier)) {
        .module => .{ .path = specifier },
        .not_compiled => |missing| missing,
    };
    return exports_elements.throw_not_compiled(rt, missing);
}

//
// Returns what a request of the CommonJS loader names, as Module._resolveFilename finds it (loader.js
// in lib/internal/modules/cjs), or null where node throws its MODULE_NOT_FOUND error with the require
// stack. Its text is in `gpa`, an arena.
//
pub fn find_required(rt: *Runtime, gpa: Allocator, required: *const RequireRequest) Thrown!?Found {
    const resolver: esm_resolve.Resolver = .{
        .rt = rt,
        .state = try resolver_state(rt),
        .arena = gpa,
        .conditions = &esm_resolve.require_conditions,
    };
    const request = esm_resolve.keep(&resolver, package_json.utf8_of(rt, required.request));
    const option_paths = try option_paths_of(&resolver, request, required.options);
    const parent: cjs_resolve.Parent = .{
        .filename = if (value_module.is_string(required.filename))
            esm_resolve.keep(&resolver, package_json.utf8_of(rt, required.filename))
        else
            null,
        .paths = try texts_of(&resolver, required.paths),
    };
    const path = try cjs_resolve.resolve_filename(&resolver, request, &parent, option_paths) orelse return null;
    const index = package_json.compiled_index(rt, path);
    // `require` gives no `type` import attribute, query or fragment.
    if (index != module_records.missing_module and
        program_info.instance_of(module_records.info_of(rt, index)) == null)
    {
        return .{ .module = index };
    }
    return .{ .not_compiled = .{ .path = path } };
}

//
// Returns the folders that the `paths` option of require.resolve's `options` has `request` looked for
// in, or null without the option, as Module._resolveFilename reads it.
//
pub fn option_paths_of(resolver: *const esm_resolve.Resolver, request: []const u8, options: Value) Thrown!?[]const []const u8 {
    const rt = resolver.rt;
    if (!value_module.is_object(options) or object.is_callable(options)) {
        return null;
    }
    const given = try node_shared.property(rt, options, "paths");
    if (given == value_module.undefined_value) {
        return null;
    }
    if (!try object.is_array_or_throw(rt, given)) {
        return package_json.throw_coded(rt, resolver.state, "ERR_INVALID_ARG_VALUE", &.{
            package_json.text_value(rt, "options.paths"),
            given,
        });
    }
    if (cjs_resolve.is_relative(rt, request)) {
        return try texts_of(resolver, given);
    }
    var paths: std.ArrayList([]const u8) = .empty;
    const length = try length_of(rt, given);
    var position: usize = 0;
    while (position < length) : (position += 1) {
        const path = try object.get(rt, given, object.key_from_number(rt, @floatFromInt(position)), given);
        const folder = if (package_json.is_windows(rt))
            try node_path.resolve_win32(rt, &.{path})
        else
            try node_path.resolve_posix(rt, &.{path});
        const from = esm_resolve.keep(resolver, package_json.utf8_of(rt, folder));
        const parent: cjs_resolve.Parent = .{
            .filename = null,
            .paths = cjs_resolve.node_module_paths(resolver, from),
        };
        for (cjs_resolve.resolve_lookup_paths(resolver, request, &parent)) |lookup_path| {
            for (paths.items) |known| {
                if (std.mem.eql(u8, known, lookup_path)) {
                    break;
                }
            } else {
                paths.append(resolver.arena, lookup_path) catch package_json.out_of_memory(rt);
            }
        }
    }
    return paths.items;
}

//
// Returns the strings of the array `list`, or none for anything else. Module._findPath throws
// ERR_INVALID_ARG_TYPE for a path that is no string.
//
pub fn texts_of(resolver: *const esm_resolve.Resolver, list: Value) Thrown![]const []const u8 {
    const rt = resolver.rt;
    if (!object.is_array(list)) {
        return &.{};
    }
    const texts = resolver.arena.alloc([]const u8, try length_of(rt, list)) catch package_json.out_of_memory(rt);
    for (texts, 0..) |*text, position| {
        const value = try object.get(rt, list, object.key_from_number(rt, @floatFromInt(position)), list);
        if (!value_module.is_string(value)) {
            return package_json.throw_coded(rt, resolver.state, "ERR_INVALID_ARG_TYPE", &.{
                package_json.text_value(rt, "paths"),
                package_json.text_value(rt, "array of strings"),
                list,
            });
        }
        text.* = esm_resolve.keep(resolver, package_json.utf8_of(rt, value));
    }
    return texts;
}

//
// Returns the path of the file that createRequire(`filename`) makes a require for, as createRequire and
// createRequireFromPath read it (loader.js in lib/internal/modules/cjs): an absolute path or a file:
// URL, where a path that ends with a separator is a folder. Throws ERR_INVALID_ARG_VALUE for anything
// else.
//
pub fn created_require_path(rt: *Runtime, filename: Value) Thrown!Value {
    const state = try resolver_state(rt);
    var arena: std.heap.ArenaAllocator = .init(runtime_state.system_allocator(rt));
    defer arena.deinit();
    const resolver: esm_resolve.Resolver = .{
        .rt = rt,
        .state = state,
        .arena = arena.allocator(),
        .conditions = &.{},
    };
    const is_string = value_module.is_string(filename);
    var path: []const u8 = undefined;
    if (try package_json.is_url(rt, filename) or
        (is_string and !package_json.is_absolute(rt, cjs_resolve.keep_value(&resolver, filename))))
    {
        path = path_of_url(&resolver, filename) catch {
            _ = package_json.take_exception(rt);
            return throw_created_require_error(rt, state, filename);
        };
    } else if (!is_string) {
        return throw_created_require_error(rt, state, filename);
    } else {
        path = cjs_resolve.keep_value(&resolver, filename);
    }
    if (path.len == 0 or !package_json.is_separator(rt, path[path.len - 1])) {
        return package_json.text_value(rt, path);
    }
    const inside = package_json.text_value(rt, cjs_resolve.concat(&resolver, &.{ path, "/noop.js" }));
    return node_path.normalize_value(rt, inside, package_json.is_windows(rt));
}

//
// fileURLToPath(new URL(`url`)).
//
pub fn path_of_url(resolver: *const esm_resolve.Resolver, url: Value) Thrown![]const u8 {
    const text = cjs_resolve.keep_value(resolver, try conversions.to_string(resolver.rt, url));
    return esm_resolve.file_url_to_path(resolver, try esm_resolve.new_url(resolver, text, null));
}

//
// Throws createRequire's ERR_INVALID_ARG_VALUE for `filename`.
//
pub fn throw_created_require_error(rt: *Runtime, state: Value, filename: Value) Thrown {
    return package_json.throw_coded(rt, state, "ERR_INVALID_ARG_VALUE", &.{
        package_json.text_value(rt, "filename"),
        filename,
        package_json.text_value(rt, "must be a file URL object, file URL string, or absolute path string"),
    });
}

//
// Returns the length of `list`, an array or a proxy of one.
//
pub fn length_of(rt: *Runtime, list: Value) Thrown!usize {
    const length = try conversions.to_number(rt, try node_shared.property(rt, list, "length"));
    return if (length > 0) @intFromFloat(@min(length, std.math.maxInt(u32))) else 0;
}

//
// Makes the import.meta.resolve of the module at `parent_url`, as createImportMetaResolve does
// (loader.js in lib/internal/modules/esm).
//
pub fn make_import_meta_resolve(rt: *Runtime, parent_url: Value) Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "url", parent_url);
    return node_shared.make_plain_function(rt, import_meta_resolve, "resolve", 2, state);
}

//
// import.meta.resolve(specifier): the URL `specifier` names in the module at the URL that the
// function's state holds, whether the module is in the program or not. The second argument is
// read only under a flag of node's, which jsn has no command line for.
//
pub fn import_meta_resolve(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const specifier = try conversions.to_string(rt, define.argument(call, 0));
    var arena: std.heap.ArenaAllocator = .init(runtime_state.system_allocator(rt));
    defer arena.deinit();
    const resolver: esm_resolve.Resolver = .{
        .rt = rt,
        .state = try resolver_state(rt),
        .arena = arena.allocator(),
        .conditions = &esm_resolve.import_conditions,
    };
    const parent_url = esm_resolve.keep(&resolver, package_json.utf8_of(rt, try node_shared.state_get(rt, node_shared.state_of(call), "url")));
    const text = esm_resolve.keep(&resolver, package_json.utf8_of(rt, specifier));
    const resolved = package_json.default_resolve(rt, resolver.state, text, parent_url, resolver.conditions) catch |failure| {
        if (esm_resolve.pending_has_code(rt, "ERR_UNSUPPORTED_DIR_IMPORT") or
            esm_resolve.pending_has_code(rt, "ERR_MODULE_NOT_FOUND"))
        {
            const thrown = package_json.take_exception(rt);
            const url = try node_shared.property(rt, thrown, "url");
            if (value_module.is_string(url) and string.length_of(url) > 0) {
                return node_shared.finish_construct(made, url);
            }
            return runtime_state.throw_value(rt, thrown);
        }
        return failure;
    };
    return node_shared.finish_construct(made, package_json.text_value(rt, esm_resolve.keep(&resolver, resolved)));
}

test {
    _ = @import("module-resolution.test.zig");
}
