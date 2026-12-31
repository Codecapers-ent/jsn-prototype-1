//
// The part of node v26.15.0's lib/internal/modules/esm/resolve.js that resolves a package's
// "exports" and "imports" maps, translated function by function: packageExportsResolve,
// packageImportsResolve, resolvePackageTarget, resolvePackageTargetString,
// isConditionalExportsMainSugar, patternKeyCompare and the errors they throw. The rest of
// resolve.js and package_json_reader.js is in node-package-json.zig, and the CommonJS loader's
// resolution, which uses this too, is in node-cjs-resolve.zig. docs/module-formats.md explains
// what a program resolves while it runs.
//
// The maps are the values JSON.parse gives for the text package.json holds, and URLs are their
// hrefs, as node's URL objects are used here only for their href and pathname. A call's text is
// kept in the Resolver's arena until the resolution ends.
//
// The departure from node: emitTrailingSlashPatternDeprecation (DEP0155) and
// emitInvalidSegmentDeprecation (DEP0166) warn of nothing, since jsn leaves out what node
// deprecates. What they warn of still resolves as node resolves it.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const json = @import("json.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const package_json = @import("node-package-json.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const Allocator = std.mem.Allocator;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The conditions of an import: node's defaultConditions without node-addons, since jsn loads no
// native addon. The compiler resolves with the same ones (import_conditions in
// module-resolver.zig).
//
pub const import_conditions = [_][]const u8{ "node", "import", "module-sync" };

//
// The conditions of a require: node's cjsConditionsArray without node-addons.
//
pub const require_conditions = [_][]const u8{ "require", "node", "module-sync" };

//
// What one resolution needs.
//
pub const Resolver = struct {
    rt: *Runtime,

    //
    // The state make_resolver_state in node-package-json.zig makes: node's error classes and the
    // caches of package.json files.
    //
    state: Value,

    //
    // Where the resolution's text lives.
    //
    arena: Allocator,

    //
    // The conditions a conditional target is taken for, besides "default".
    //
    conditions: []const []const u8,
};

//
// What resolvePackageTarget returns: undefined, null or a URL's href.
//
pub const Target = union(enum) {
    undefined_target,
    null_target,
    url: []const u8,
};

//
// Returns the JavaScript string of `text`.
//
pub fn text_value(resolver: *const Resolver, text: []const u8) Value {
    return package_json.text_value(resolver.rt, text);
}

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
// The href of `new URL(input, base)`.
//
pub fn new_url(resolver: *const Resolver, input: []const u8, base: ?[]const u8) Thrown![]const u8 {
    return keep(resolver, try package_json.new_url(resolver.rt, input, base));
}

//
// fileURLToPath(url).
//
pub fn file_url_to_path(resolver: *const Resolver, url: []const u8) Thrown![]const u8 {
    return keep(resolver, try package_json.file_url_to_path(resolver.rt, resolver.state, url));
}

//
// `base && fileURLToPath(base)`.
//
pub fn base_path_value(resolver: *const Resolver, base: ?[]const u8) Thrown!Value {
    const url = base orelse return null_value;
    return text_value(resolver, try file_url_to_path(resolver, url));
}

//
// fileURLToPath(new URL('.', packageJSONUrl)).
//
pub fn package_directory_value(resolver: *const Resolver, package_json_url: []const u8) Thrown!Value {
    const directory = try new_url(resolver, ".", package_json_url);
    return text_value(resolver, try file_url_to_path(resolver, directory));
}

//
// The pathname of the URL whose href is `href`.
//
pub fn pathname_of(resolver: *const Resolver, href: []const u8) []const u8 {
    var url = package_json.parse_url(resolver.rt, href, null) orelse unreachable;
    defer url.deinit(package_json.allocator_of(resolver.rt));
    return keep(resolver, package_json.pathname_of(resolver.rt, &url));
}

//
// The value of the "exports" or "imports" field whose text the config of a package.json keeps:
// JSONParse(text) for an object or an array, and the text itself for a string.
//
pub fn map_value(rt: *Runtime, text: []const u8) Thrown!Value {
    const held = package_json.text_value(rt, text);
    if (text.len > 0 and (text[0] == '[' or text[0] == '{')) {
        return node_shared.call_primordial(rt, json.parse, undefined_value, &.{held});
    }
    return held;
}

//
// importNotDefined(specifier, packageJSONUrl, base), thrown.
//
pub fn throw_import_not_defined(
    resolver: *const Resolver,
    specifier: []const u8,
    package_json_url: ?[]const u8,
    base: []const u8,
) Thrown {
    const directory = if (package_json_url) |url| try package_directory_value(resolver, url) else undefined_value;
    return package_json.throw_coded(resolver.rt, resolver.state, "ERR_PACKAGE_IMPORT_NOT_DEFINED", &.{
        text_value(resolver, specifier),
        directory,
        try base_path_value(resolver, base),
    });
}

//
// exportsNotFound(subpath, packageJSONUrl, base), thrown.
//
pub fn throw_exports_not_found(
    resolver: *const Resolver,
    subpath: []const u8,
    package_json_url: []const u8,
    base: ?[]const u8,
) Thrown {
    return package_json.throw_coded(resolver.rt, resolver.state, "ERR_PACKAGE_PATH_NOT_EXPORTED", &.{
        try package_directory_value(resolver, package_json_url),
        text_value(resolver, subpath),
        try base_path_value(resolver, base),
    });
}

//
// throwInvalidSubpath(request, match, packageJSONUrl, internal, base).
//
pub fn throw_invalid_subpath(
    resolver: *const Resolver,
    request: []const u8,
    match: []const u8,
    package_json_url: []const u8,
    internal: bool,
    base: ?[]const u8,
) Thrown {
    const reason = concat(resolver, &.{
        "request is not a valid match in pattern \"",
        match,
        "\" for the \"",
        if (internal) "imports" else "exports",
        "\" resolution of ",
        try file_url_to_path(resolver, package_json_url),
    });
    return package_json.throw_coded(resolver.rt, resolver.state, "ERR_INVALID_MODULE_SPECIFIER", &.{
        text_value(resolver, request),
        text_value(resolver, reason),
        try base_path_value(resolver, base),
    });
}

//
// invalidPackageTarget(subpath, target, packageJSONUrl, internal, base), thrown.
//
pub fn throw_invalid_package_target(
    resolver: *const Resolver,
    subpath: []const u8,
    target: Value,
    package_json_url: []const u8,
    internal: bool,
    base: ?[]const u8,
) Thrown {
    const rt = resolver.rt;
    const shown = if (value_module.is_object(target))
        try node_shared.call_primordial(rt, json.stringify, undefined_value, &.{ target, null_value, text_value(resolver, "") })
    else
        try conversions.to_string(rt, target);
    return package_json.throw_coded(rt, resolver.state, "ERR_INVALID_PACKAGE_TARGET", &.{
        try package_directory_value(resolver, package_json_url),
        text_value(resolver, subpath),
        shown,
        value_module.from_boolean(internal),
        try base_path_value(resolver, base),
    });
}

//
// Throws ERR_INVALID_PACKAGE_CONFIG(fileURLToPath(packageJSONUrl), base, reason).
//
pub fn throw_invalid_config(
    resolver: *const Resolver,
    package_json_url: []const u8,
    base: ?[]const u8,
    reason: []const u8,
) Thrown {
    return package_json.throw_coded(resolver.rt, resolver.state, "ERR_INVALID_PACKAGE_CONFIG", &.{
        text_value(resolver, try file_url_to_path(resolver, package_json_url)),
        if (base) |url| text_value(resolver, url) else null_value,
        text_value(resolver, reason),
    });
}

//
// Which of node's two regular expressions for a segment that must not be in a target match a
// path: both split it at `/` and `\`.
//
pub const Segments = struct {
    //
    // Whether a segment is empty, `.`, `..` or `node_modules`, however its letters are
    // percent-encoded: invalidSegmentRegEx matches.
    //
    is_invalid: bool,

    //
    // Whether a segment is one of those names: deprecatedInvalidSegmentRegEx matches.
    //
    is_named: bool,
};

//
// Returns what invalidSegmentRegEx and deprecatedInvalidSegmentRegEx find in `path`.
//
pub fn check_segments(path: []const u8) Segments {
    var found: Segments = .{
        .is_invalid = false,
        .is_named = false,
    };
    var segments = std.mem.splitAny(u8, path, "/\\");
    while (segments.next()) |segment| {
        if (segment.len == 0) {
            found.is_invalid = true;
        } else if (is_reserved_segment(segment)) {
            found.is_invalid = true;
            found.is_named = true;
        }
    }
    return found;
}

//
// Returns whether `segment` is `.`, `..` or `node_modules` in any case, with any of its
// characters percent-encoded.
//
pub fn is_reserved_segment(segment: []const u8) bool {
    var decoded: [12]u8 = undefined;
    var length: usize = 0;
    var position: usize = 0;
    while (position < segment.len) {
        if (length == decoded.len) {
            return false;
        }
        var byte = segment[position];
        position += 1;
        if (byte == '%') {
            if (position + 2 > segment.len) {
                return false;
            }
            byte = std.fmt.parseInt(u8, segment[position..][0..2], 16) catch return false;
            position += 2;
        }
        decoded[length] = byte;
        length += 1;
    }
    const name = decoded[0..length];
    return std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or
        std.ascii.eqlIgnoreCase(name, "node_modules");
}

//
// Returns `pattern` with every `*` replaced by `subpath`: RegExpPrototypeSymbolReplace(
// patternRegEx, pattern, () => subpath).
//
pub fn replace_stars(resolver: *const Resolver, pattern: []const u8, subpath: []const u8) []const u8 {
    return std.mem.replaceOwned(u8, resolver.arena, pattern, "*", subpath) catch package_json.out_of_memory(resolver.rt);
}

//
// Returns `match` with its first `*` replaced by `subpath`: StringPrototypeReplace(match, '*',
// () => subpath).
//
pub fn replace_first_star(resolver: *const Resolver, match: []const u8, subpath: []const u8) []const u8 {
    const star = std.mem.indexOfScalar(u8, match, '*') orelse return match;
    return concat(resolver, &.{ match[0..star], subpath, match[star + 1 ..] });
}

//
// How a target is being resolved: the arguments resolvePackageTarget passes on unchanged.
//
pub const Request = struct {
    subpath: []const u8,
    match: []const u8,
    package_json_url: []const u8,
    base: ?[]const u8,
    pattern: bool,
    internal: bool,
};

//
// resolvePackageTargetString(target, subpath, match, packageJSONUrl, base, pattern, internal,
// isPathMap, conditions). isPathMap decides only whether a deprecation is warned of.
//
pub fn resolve_package_target_string(resolver: *const Resolver, target: []const u8, request: Request) Thrown![]const u8 {
    const rt = resolver.rt;
    const target_value = text_value(resolver, target);
    const url = request.package_json_url;
    const subpath = request.subpath;
    if (subpath.len > 0 and !request.pattern and (target.len == 0 or target[target.len - 1] != '/')) {
        return throw_invalid_package_target(resolver, request.match, target_value, url, request.internal, request.base);
    }
    if (!std.mem.startsWith(u8, target, "./")) {
        if (request.internal and (target.len == 0 or target[0] != '/') and !std.mem.startsWith(u8, target, "../") and
            !package_json.can_parse_url(rt, target))
        {
            const export_target = if (request.pattern)
                replace_stars(resolver, target, subpath)
            else
                concat(resolver, &.{ target, subpath });
            return package_resolve(resolver, export_target, url);
        }
        return throw_invalid_package_target(resolver, request.match, target_value, url, request.internal, request.base);
    }
    if (check_segments(target[2..]).is_named) {
        return throw_invalid_package_target(resolver, request.match, target_value, url, request.internal, request.base);
    }
    const resolved = try new_url(resolver, target, url);
    const package_path = pathname_of(resolver, try new_url(resolver, ".", url));
    if (!std.mem.startsWith(u8, pathname_of(resolver, resolved), package_path)) {
        return throw_invalid_package_target(resolver, request.match, target_value, url, request.internal, request.base);
    }
    if (subpath.len == 0) {
        return resolved;
    }
    if (check_segments(subpath).is_named) {
        const named = if (request.pattern)
            replace_first_star(resolver, request.match, subpath)
        else
            concat(resolver, &.{ request.match, subpath });
        return throw_invalid_subpath(resolver, named, request.match, url, request.internal, request.base);
    }
    if (request.pattern) {
        return new_url(resolver, replace_stars(resolver, resolved, subpath), null);
    }
    return new_url(resolver, subpath, resolved);
}

//
// packageResolve(specifier, base, conditions), whose result the arena keeps.
//
pub fn package_resolve(resolver: *const Resolver, specifier: []const u8, base: []const u8) Thrown![]const u8 {
    return keep(resolver, try package_json.package_resolve(resolver.rt, resolver.state, specifier, base, resolver.conditions));
}

//
// Returns the names of the own properties of `map`, as ObjectGetOwnPropertyNames gives them.
//
pub fn own_names(resolver: *const Resolver, map: Value) Thrown![]const []const u8 {
    const rt = resolver.rt;
    const keys = try object.own_property_keys(rt, map);
    const names = resolver.arena.alloc([]const u8, keys.count) catch package_json.out_of_memory(rt);
    for (names, 0..) |*name, index| {
        const text = try conversions.to_string(rt, object.key_to_value(rt, object.keys_of(keys)[index]));
        name.* = keep(resolver, package_json.utf8_of(rt, text));
    }
    return names;
}

//
// Returns property `name` of `map`, one of its own.
//
pub fn property_of(resolver: *const Resolver, map: Value, name: []const u8) Thrown!Value {
    const rt = resolver.rt;
    return object.get(rt, map, object.key_from_string(rt, text_value(resolver, name)), map);
}

//
// isArrayIndex(key).
//
pub fn is_array_index(key: []const u8) bool {
    if (key.len == 0 or (key[0] == '0' and key.len > 1)) {
        return false;
    }
    for (key) |byte| {
        if (!std.ascii.isDigit(byte)) {
            return false;
        }
    }
    const number = std.fmt.parseInt(u64, key, 10) catch return false;
    return number < 0xFFFF_FFFF;
}

//
// Returns whether the pending exception is an error with the code `code`.
//
pub fn pending_has_code(rt: *Runtime, code: []const u8) bool {
    const thrown = rt.pending_exception;
    if (!value_module.is_object(thrown)) {
        return false;
    }
    const held = object.get(rt, thrown, object.key_from_bytes(rt, "code"), thrown) catch {
        _ = package_json.take_exception(rt);
        rt.pending_exception = thrown;
        return false;
    };
    return value_module.is_string(held) and string.equals_latin1(rt, held, code);
}

//
// resolvePackageTarget(packageJSONUrl, target, subpath, packageSubpath, base, pattern, internal,
// isPathMap, conditions).
//
pub fn resolve_package_target(resolver: *const Resolver, target: Value, request: Request) Thrown!Target {
    const rt = resolver.rt;
    if (value_module.is_string(target)) {
        const text = keep(resolver, package_json.utf8_of(rt, target));
        return .{ .url = try resolve_package_target_string(resolver, text, request) };
    }
    if (!value_module.is_object(target)) {
        if (target == null_value) {
            return .null_target;
        }
        return throw_invalid_package_target(
            resolver,
            request.match,
            target,
            request.package_json_url,
            request.internal,
            request.base,
        );
    }
    if (object_layout.class_of(target) == .array) {
        const length = array.length_of(target);
        // lastException: none yet, null, or what the last item threw.
        var last_exception: ?Value = null;
        var last_is_null = length == 0;
        for (0..length) |index| {
            const item = try object.get(rt, target, object.index_key(@intCast(index)), target);
            const result = resolve_package_target(resolver, item, request) catch |failure| {
                if (!pending_has_code(rt, "ERR_INVALID_PACKAGE_TARGET")) {
                    return failure;
                }
                last_exception = package_json.take_exception(rt);
                last_is_null = false;
                continue;
            };
            switch (result) {
                .undefined_target => continue,
                .null_target => {
                    last_exception = null;
                    last_is_null = true;
                },
                .url => return result,
            }
        }
        if (last_exception) |thrown| {
            return runtime_state.throw_value(rt, thrown);
        }
        return if (last_is_null) .null_target else .undefined_target;
    }
    const names = try own_names(resolver, target);
    for (names) |name| {
        if (is_array_index(name)) {
            return throw_invalid_config(
                resolver,
                request.package_json_url,
                request.base,
                "\"exports\" cannot contain numeric property keys.",
            );
        }
    }
    for (names) |name| {
        if (std.mem.eql(u8, name, "default") or has_condition(resolver, name)) {
            const result = try resolve_package_target(resolver, try property_of(resolver, target, name), request);
            if (result == .undefined_target) {
                continue;
            }
            return result;
        }
    }
    return .undefined_target;
}

//
// conditions.has(name).
//
pub fn has_condition(resolver: *const Resolver, name: []const u8) bool {
    for (resolver.conditions) |condition| {
        if (std.mem.eql(u8, condition, name)) {
            return true;
        }
    }
    return false;
}

//
// isConditionalExportsMainSugar(exports, packageJSONUrl, base).
//
pub fn is_conditional_exports_main_sugar(
    resolver: *const Resolver,
    exports: Value,
    package_json_url: []const u8,
    base: ?[]const u8,
) Thrown!bool {
    if (value_module.is_string(exports)) {
        return true;
    }
    if (!value_module.is_object(exports)) {
        return false;
    }
    if (object_layout.class_of(exports) == .array) {
        return true;
    }
    var is_conditional = false;
    for (try own_names(resolver, exports), 0..) |name, index| {
        const is_condition = name.len == 0 or name[0] != '.';
        if (index == 0) {
            is_conditional = is_condition;
        } else if (is_conditional != is_condition) {
            return throw_invalid_config(
                resolver,
                package_json_url,
                base,
                "\"exports\" cannot contain some keys starting with '.' and some not." ++
                    " The exports object must either be an object of package subpath keys" ++
                    " or an object of main entry condition name keys only.",
            );
        }
    }
    return is_conditional;
}

//
// The key of a map with a `*` that matches a name best, and what its `*` stands for.
//
pub const BestMatch = struct {
    key: []const u8,
    subpath: []const u8,
};

//
// The loop packageExportsResolve and packageImportsResolve find the best pattern of `names` for
// `name` with, or null when none matches.
//
pub fn best_match(names: []const []const u8, name: []const u8) ?BestMatch {
    var best: BestMatch = .{
        .key = "",
        .subpath = "",
    };
    for (names) |key| {
        const star = std.mem.indexOfScalar(u8, key, '*') orelse continue;
        if (!std.mem.startsWith(u8, name, key[0..star])) {
            continue;
        }
        const trailer = key[star + 1 ..];
        if (name.len >= key.len and std.mem.endsWith(u8, name, trailer) and
            pattern_key_compare(best.key, key) == 1 and std.mem.lastIndexOfScalar(u8, key, '*').? == star)
        {
            best = .{
                .key = key,
                .subpath = name[star .. name.len - trailer.len],
            };
        }
    }
    return if (best.key.len > 0) best else null;
}

//
// patternKeyCompare(a, b).
//
pub fn pattern_key_compare(a: []const u8, b: []const u8) i32 {
    const a_star = std.mem.indexOfScalar(u8, a, '*');
    const b_star = std.mem.indexOfScalar(u8, b, '*');
    const a_length = if (a_star) |star| star + 1 else a.len;
    const b_length = if (b_star) |star| star + 1 else b.len;
    if (a_length > b_length) {
        return -1;
    }
    if (b_length > a_length) {
        return 1;
    }
    if (a_star == null) {
        return 1;
    }
    if (b_star == null) {
        return -1;
    }
    if (a.len > b.len) {
        return -1;
    }
    if (b.len > a.len) {
        return 1;
    }
    return 0;
}

//
// packageExportsResolve(packageJSONUrl, packageSubpath, packageConfig, base, conditions), where
// `exports` is packageConfig.exports. Returns the href, which the arena keeps.
//
pub fn package_exports_resolve(
    resolver: *const Resolver,
    package_json_url: []const u8,
    package_subpath: []const u8,
    exports: Value,
    base: ?[]const u8,
) Thrown![]const u8 {
    const is_sugar = try is_conditional_exports_main_sugar(resolver, exports, package_json_url, base);
    // exports = { '.': exports }
    const names: []const []const u8 = if (is_sugar) &.{"."} else try own_names(resolver, exports);
    if (std.mem.indexOfScalar(u8, package_subpath, '*') == null and !std.mem.endsWith(u8, package_subpath, "/")) {
        for (names) |name| {
            if (std.mem.eql(u8, name, package_subpath)) {
                const target = if (is_sugar) exports else try property_of(resolver, exports, name);
                return switch (try resolve_package_target(resolver, target, .{
                    .subpath = "",
                    .match = package_subpath,
                    .package_json_url = package_json_url,
                    .base = base,
                    .pattern = false,
                    .internal = false,
                })) {
                    .url => |url| url,
                    else => throw_exports_not_found(resolver, package_subpath, package_json_url, base),
                };
            }
        }
    }
    const best = best_match(names, package_subpath) orelse
        return throw_exports_not_found(resolver, package_subpath, package_json_url, base);
    return switch (try resolve_package_target(resolver, try property_of(resolver, exports, best.key), .{
        .subpath = best.subpath,
        .match = best.key,
        .package_json_url = package_json_url,
        .base = base,
        .pattern = true,
        .internal = false,
    })) {
        .url => |url| url,
        else => throw_exports_not_found(resolver, package_subpath, package_json_url, base),
    };
}

//
// packageImportsResolve(name, base, conditions). Returns the href, which the arena keeps.
//
pub fn package_imports_resolve(resolver: *const Resolver, name: []const u8, base: []const u8) Thrown![]const u8 {
    const rt = resolver.rt;
    if (std.mem.eql(u8, name, "#") or std.mem.endsWith(u8, name, "/")) {
        return package_json.throw_coded(rt, resolver.state, "ERR_INVALID_MODULE_SPECIFIER", &.{
            text_value(resolver, name),
            text_value(resolver, "is not a valid internal imports specifier name"),
            try base_path_value(resolver, base),
        });
    }
    var package_json_url: ?[]const u8 = null;
    const scope = try package_json.get_package_scope_config(rt, resolver.state, base);
    defer scope.deinit(package_json.allocator_of(rt));
    if (scope.exists) {
        const url = keep(resolver, try package_json.path_to_file_url(rt, resolver.state, scope.path));
        package_json_url = url;
        if (scope.imports) |text| {
            const result = try imports_target(resolver, name, try map_value(rt, text), url, base);
            if (result == .url) {
                return result.url;
            }
        }
    }
    return throw_import_not_defined(resolver, name, package_json_url, base);
}

//
// The part of packageImportsResolve that looks `name` up in `imports`, the package's "imports".
//
pub fn imports_target(
    resolver: *const Resolver,
    name: []const u8,
    imports: Value,
    package_json_url: []const u8,
    base: []const u8,
) Thrown!Target {
    if (!value_module.is_object(imports)) {
        return .undefined_target;
    }
    const names = try own_names(resolver, imports);
    var request: Request = .{
        .subpath = "",
        .match = name,
        .package_json_url = package_json_url,
        .base = base,
        .pattern = false,
        .internal = true,
    };
    if (std.mem.indexOfScalar(u8, name, '*') == null) {
        for (names) |key| {
            if (std.mem.eql(u8, key, name)) {
                return resolve_package_target(resolver, try property_of(resolver, imports, key), request);
            }
        }
    }
    const best = best_match(names, name) orelse return .undefined_target;
    request.subpath = best.subpath;
    request.match = best.key;
    request.pattern = true;
    return resolve_package_target(resolver, try property_of(resolver, imports, best.key), request);
}

test {
    _ = @import("node-esm-resolve.test.zig");
}
