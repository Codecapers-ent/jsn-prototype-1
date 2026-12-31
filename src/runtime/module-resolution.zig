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

const std = @import("std");
const array = @import("array.zig");
const data_url = @import("data-url.zig");
const define = @import("builtins/define.zig");
const esm_resolve = @import("builtins/node-esm-resolve.zig");
const exports_elements = @import("exports-elements.zig");
const import_attributes = @import("import-attributes.zig");
const module_records = @import("module-records.zig");
const node_commonjs = @import("builtins/node-commonjs.zig");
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
    // A module node would load that the program does not hold: the path of its file, or its URL. In
    // the allocator find_import was given.
    //
    not_compiled: []const u8,
};

//
// The function the module records call here, through a slot that is null in a program that
// keeps none of this code (module_records.resolution).
//
pub const Functions = struct {
    throw_failed_resolution: *const @TypeOf(throw_failed_resolution),
};

//
// What module_records.resolution holds.
//
pub const kept_functions: Functions = .{ .throw_failed_resolution = &throw_failed_resolution };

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
// Returns what `specifier` names in the module at `referrer_path`, or throws the error node's loader
// gives for it: defaultResolve, then the checks of the format and of the scheme. Its text is in
// `gpa`, an arena.
//
pub fn find_import(rt: *Runtime, gpa: Allocator, referrer_path: []const u8, specifier: []const u8) Thrown!Found {
    const state = try resolver_state(rt);
    const parent_url = url_of(rt, gpa, referrer_path);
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
        return .{ .not_compiled = href };
    }
    if (!std.mem.startsWith(u8, href, "file:")) {
        return throw_unsupported_scheme(resolver, href);
    }
    const path = try esm_resolve.file_url_to_path(resolver, href);
    if (unknown_extension(path)) |extension| {
        return package_json.throw_coded(rt, resolver.state, "ERR_UNKNOWN_FILE_EXTENSION", &.{
            package_json.text_value(rt, extension),
            package_json.text_value(rt, path),
        });
    }
    const index = module_records.index_of_path(rt, path);
    if (index != module_records.missing_module) {
        return .{ .module = index };
    }
    return .{ .not_compiled = path };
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
            return .{ .not_compiled = href };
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
// Returns the extension of the file at `path` when node's loader knows no format for it, which
// getFileProtocolModuleFormat throws ERR_UNKNOWN_FILE_EXTENSION for, or null. `.jsx` and `.tsx`, which
// jsn compiles and node does not load, count as known.
//
pub fn unknown_extension(path: []const u8) ?[]const u8 {
    const last = std.mem.lastIndexOfAny(u8, path, "/\\.") orelse return null;
    if (path[last] != '.' or last == 0 or path[last - 1] == '/' or path[last - 1] == '\\') {
        return null;
    }
    const extension = path[last..];
    for ([_][]const u8{ ".js", ".mjs", ".cjs", ".json", ".wasm", ".node", ".ts", ".mts", ".cts", ".jsx", ".tsx" }) |known| {
        if (std.mem.eql(u8, extension, known)) {
            return null;
        }
    }
    return extension;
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
    const name = switch (try find_import(rt, arena.allocator(), referrer_path, specifier)) {
        .module => specifier,
        .not_compiled => |path| path,
    };
    return exports_elements.throw_not_compiled(rt, name);
}

test {
    _ = @import("module-resolution.test.zig");
}
