//
// Tests node-package-json.zig: module.findPackageJSON against a folder tree it makes
// under .zig-cache, for relative, absolute, bare, scoped, self-named and directory
// specifiers, the errors node throws for bad arguments, missing modules and packages,
// URLs that are not file URLs and package.json files that do not parse, and the helpers
// that read package.json text and walk paths.
//

const std = @import("std");
const builtin = @import("builtin");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_package_json = @import("node-package-json.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return function.call(rt, try get(rt, target, name), target, arguments);
}

// Checks that `result` threw an error whose code is `code`, and returns the error.
fn expect_code(rt: *Runtime, result: runtime_state.Thrown!Value, code: []const u8) !Value {
    const outcome = test_runtime.outcome_of(rt, result);
    if (outcome != .thrown) {
        std.debug.print("expected {s}, got a value\n", .{code});
        return error.TestUnexpectedResult;
    }
    const found = try get(rt, outcome.thrown, "code");
    if (!string.equals_latin1(rt, found, code)) {
        const message = try get(rt, outcome.thrown, "message");
        const message_text = node_package_json.utf8_of(rt, message);
        defer testing.allocator.free(message_text);
        std.debug.print("expected {s}: {s}\n", .{ code, message_text });
        return error.TestUnexpectedResult;
    }
    return outcome.thrown;
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    const actual = node_package_json.utf8_of(rt, value);
    defer node_package_json.allocator_of(rt).free(actual);
    try testing.expectEqualStrings(expected, actual);
}

// The folder tree the tests read, under an absolute folder `root`.
const Tree = struct {
    root: []const u8,
    buffer: [1024]u8 = undefined,

    fn path(self: *Tree, suffix: []const u8) []const u8 {
        return std.fmt.bufPrint(&self.buffer, "{s}/{s}", .{ self.root, suffix }) catch unreachable;
    }
};

fn make_folder(rt: *Runtime, fs: Value, path: []const u8) !void {
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, define.key_of(rt, "recursive"), value_module.true_value);
    _ = try call_method(rt, fs, "mkdirSync", &.{ text(rt, path), options });
}

fn write_file(rt: *Runtime, fs: Value, path: []const u8, contents: []const u8) !void {
    _ = try call_method(rt, fs, "writeFileSync", &.{ text(rt, path), text(rt, contents) });
}

// Makes the tree under `root`: a package with exports, a nested package in a nested
// node_modules, a scoped package, a folder, a package.json that does not parse and a
// node_modules folder with no package.json.
fn make_tree(rt: *Runtime, fs: Value, root: []const u8) !void {
    var tree: Tree = .{ .root = root };
    try make_folder(rt, fs, tree.path("proj/sub/node_modules/dep/lib"));
    try make_folder(rt, fs, tree.path("proj/node_modules/@sc/pkg"));
    try make_folder(rt, fs, tree.path("proj/node_modules/loose"));
    try make_folder(rt, fs, tree.path("proj/dir"));
    try make_folder(rt, fs, tree.path("proj/bad"));
    try write_file(rt, fs, tree.path("proj/package.json"), "{\"name\":\"proj\",\"exports\":\"./index.js\"}");
    try write_file(rt, fs, tree.path("proj/index.js"), "");
    try write_file(rt, fs, tree.path("proj/sub/a.js"), "");
    try write_file(rt, fs, tree.path("proj/sub/node_modules/dep/package.json"), "{\"name\":\"dep\"}");
    try write_file(rt, fs, tree.path("proj/sub/node_modules/dep/lib/x.js"), "");
    try write_file(rt, fs, tree.path("proj/node_modules/@sc/pkg/package.json"), "\xEF\xBB\xBF{\"name\":\"@sc/pkg\"}");
    try write_file(rt, fs, tree.path("proj/node_modules/loose/x.js"), "");
    try write_file(rt, fs, tree.path("proj/bad/package.json"), "{\"name\":");
    try write_file(rt, fs, tree.path("proj/bad/b.js"), "");
}

test "findPackageJSON finds the package.json that governs each kind of specifier" {
    // The expected paths, messages and URLs are written in Linux and macOS form; the
    // find-package-json smoke example checks Windows against node itself.
    if (builtin.os.tag == .windows) {
        return error.SkipZigTest;
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var relative_buffer: [256]u8 = undefined;
    const relative = try std.fmt.bufPrint(&relative_buffer, ".zig-cache/tmp/{s}", .{temporary.sub_path});
    const real = try call_method(rt, fs, "realpathSync", &.{text(rt, relative)});
    const root = node_package_json.utf8_of(rt, real);
    defer node_package_json.allocator_of(rt).free(root);
    try make_tree(rt, fs, root);
    var tree: Tree = .{ .root = root };
    var base_buffer: [1024]u8 = undefined;
    const base = try std.fmt.bufPrint(&base_buffer, "file://{s}/proj/t.mjs", .{root});
    var sub_buffer: [1024]u8 = undefined;
    const sub_base = try std.fmt.bufPrint(&sub_buffer, "file://{s}/proj/sub/a.js", .{root});
    var expected_buffer: [1024]u8 = undefined;
    const find = modules.export_of("node:module", "findPackageJSON");
    const module_class = modules.export_of("node:module", "default");
    try testing.expectEqual(find, try get(rt, module_class, "findPackageJSON"));

    const project = try std.fmt.bufPrint(&expected_buffer, "{s}/proj/package.json", .{root});
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "./index.js"), text(rt, base) }), project);
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "./sub/a.js"), text(rt, base) }), project);
    // A directory import gives the directory's own nearest package.json.
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "./dir"), text(rt, base) }), project);
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "./dir/"), text(rt, base) }), project);
    // An absolute path as the base, and a file URL specifier with the default base.
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "./sub/a.js"), text(rt, tree.path("proj/t.mjs")) }), project);
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{text(rt, sub_base)}), project);
    // A URL object as the base.
    const url_class = modules.export_of("node:url", "URL");
    const base_url = try function.construct(rt, url_class, &.{text(rt, base)}, url_class);
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "./index.js"), base_url }), project);
    // The package itself, by its own name, since its package.json has exports.
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "proj"), text(rt, base) }), project);
    // Bare and scoped packages in node_modules, nearest first.
    const dependency = try std.fmt.bufPrint(&expected_buffer, "{s}/proj/sub/node_modules/dep/package.json", .{root});
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "dep"), text(rt, sub_base) }), dependency);
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "dep/lib/x.js"), text(rt, sub_base) }), dependency);
    const scoped = try std.fmt.bufPrint(&expected_buffer, "{s}/proj/node_modules/@sc/pkg/package.json", .{root});
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "@sc/pkg"), text(rt, base) }), scoped);
    // The search stops at node_modules, and with no package.json the file's own path is given.
    const loose = try std.fmt.bufPrint(&expected_buffer, "{s}/proj/node_modules/loose/x.js", .{root});
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "./node_modules/loose/x.js"), text(rt, base) }), loose);
    // A '#' specifier is bare, and the URL takes it as a fragment.
    const fragment = try std.fmt.bufPrint(&expected_buffer, "{s}/proj/node_modules/", .{root});
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, "#imp"), text(rt, base) }), fragment);
}

test "findPackageJSON throws node's errors" {
    // The expected paths, messages and URLs are written in Linux and macOS form; the
    // find-package-json smoke example checks Windows against node itself.
    if (builtin.os.tag == .windows) {
        return error.SkipZigTest;
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var relative_buffer: [256]u8 = undefined;
    const relative = try std.fmt.bufPrint(&relative_buffer, ".zig-cache/tmp/{s}", .{temporary.sub_path});
    const real = try call_method(rt, fs, "realpathSync", &.{text(rt, relative)});
    const root = node_package_json.utf8_of(rt, real);
    defer node_package_json.allocator_of(rt).free(root);
    try make_tree(rt, fs, root);
    var base_buffer: [1024]u8 = undefined;
    const base = try std.fmt.bufPrint(&base_buffer, "file://{s}/proj/t.mjs", .{root});
    var expected_buffer: [1024]u8 = undefined;
    const find = modules.export_of("node:module", "findPackageJSON");

    _ = try expect_code(rt, function.call(rt, find, undefined_value, &.{}), "ERR_MISSING_ARGS");
    const missing = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "./missing.js"), text(rt, base) }), "ERR_MODULE_NOT_FOUND");
    const missing_message = try std.fmt.bufPrint(&expected_buffer, "Cannot find module '{s}/proj/missing.js' imported from {s}/proj/t.mjs", .{ root, root });
    try expect_text(rt, try get(rt, missing, "message"), missing_message);
    const missing_url = try std.fmt.bufPrint(&expected_buffer, "file://{s}/proj/missing.js", .{root});
    try expect_text(rt, try get(rt, missing, "url"), missing_url);
    const nope = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "nope"), text(rt, base) }), "ERR_MODULE_NOT_FOUND");
    const nope_message = try std.fmt.bufPrint(&expected_buffer, "Cannot find package 'nope' imported from {s}/proj/t.mjs", .{root});
    try expect_text(rt, try get(rt, nope, "message"), nope_message);
    try testing.expectEqual(undefined_value, try get(rt, nope, "url"));
    // The empty specifier is resolved as a package with no name, whose main lookup fails.
    const empty = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, ""), text(rt, base) }), "ERR_MODULE_NOT_FOUND");
    const empty_message = try std.fmt.bufPrint(&expected_buffer, "Cannot find package '{s}/proj/node_modules/index.js' imported from {s}/proj/t.mjs", .{ root, root });
    try expect_text(rt, try get(rt, empty, "message"), empty_message);
    // The default base, data:, cannot be a base.
    const scope = try expect_code(rt, function.call(rt, find, undefined_value, &.{text(rt, "foo")}), "ERR_INVALID_URL");
    try expect_text(rt, try get(rt, scope, "input"), "./package.json");
    try expect_text(rt, try get(rt, scope, "base"), "data:");
    const relative_request = try expect_code(rt, function.call(rt, find, undefined_value, &.{text(rt, "./x")}), "ERR_UNSUPPORTED_RESOLVE_REQUEST");
    try expect_text(rt, try get(rt, relative_request, "message"), "Failed to resolve module specifier \"./x\" from \"data:\": Invalid relative URL or base scheme is not hierarchical.");
    const cause = try get(rt, relative_request, "cause");
    try expect_text(rt, try get(rt, cause, "code"), "ERR_INVALID_URL");
    const empty_data = try expect_code(rt, function.call(rt, find, undefined_value, &.{text(rt, "")}), "ERR_UNSUPPORTED_RESOLVE_REQUEST");
    try expect_text(rt, try get(rt, try get(rt, empty_data, "cause"), "input"), "");
    _ = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "node:fs"), text(rt, base) }), "ERR_INVALID_URL_SCHEME");
    _ = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "data:text/javascript,1"), text(rt, base) }), "ERR_INVALID_URL_SCHEME");
    _ = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "https://example.com/a.js"), text(rt, base) }), "ERR_INVALID_URL_SCHEME");
    const invalid_name = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, ".hidden"), text(rt, base) }), "ERR_INVALID_MODULE_SPECIFIER");
    const invalid_message = try std.fmt.bufPrint(&expected_buffer, "Invalid module \".hidden\" is not a valid package name imported from {s}/proj/t.mjs", .{root});
    try expect_text(rt, try get(rt, invalid_name, "message"), invalid_message);
    _ = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "%foo"), text(rt, base) }), "ERR_INVALID_MODULE_SPECIFIER");
    _ = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "@scope"), text(rt, base) }), "ERR_INVALID_MODULE_SPECIFIER");
    _ = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "./a.js"), value_module.from_number(5) }), "ERR_INVALID_ARG_TYPE");
    const symbol = try function.call(rt, test_runtime.lookup(rt, "Symbol"), undefined_value, &.{text(rt, "s")});
    _ = try expect_code(rt, function.call(rt, find, undefined_value, &.{ symbol, text(rt, base) }), "ERR_INVALID_ARG_TYPE");
    const bad_base = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "./a.js"), text(rt, "relative") }), "ERR_INVALID_URL");
    try expect_text(rt, try get(rt, bad_base, "input"), "relative");
    // A number specifier is converted to its string, a bare name.
    const number_name = try expect_code(rt, function.call(rt, find, undefined_value, &.{ value_module.from_number(123), text(rt, base) }), "ERR_MODULE_NOT_FOUND");
    const number_message = try std.fmt.bufPrint(&expected_buffer, "Cannot find package '123' imported from {s}/proj/t.mjs", .{root});
    try expect_text(rt, try get(rt, number_name, "message"), number_message);
    // A package.json that does not parse.
    const bad = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "./bad/b.js"), text(rt, base) }), "ERR_INVALID_PACKAGE_CONFIG");
    const bad_message = try std.fmt.bufPrint(&expected_buffer, "Invalid package config {s}/proj/bad/package.json.", .{root});
    try expect_text(rt, try get(rt, bad, "message"), bad_message);
    // The same file is read again, since only configs that parse are kept.
    _ = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "./bad/b.js"), text(rt, base) }), "ERR_INVALID_PACKAGE_CONFIG");
    // An encoded separator in the resolved path.
    _ = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, "./a%2Fb.js"), text(rt, base) }), "ERR_INVALID_MODULE_SPECIFIER");
}

test "scan_package_json keeps the fields node's ParsePackageJSON keeps" {
    const allocator = testing.allocator;
    var fields: node_package_json.PackageFields = .{};
    defer fields.deinit(allocator);
    try testing.expect(node_package_json.scan_package_json(allocator,
        \\{ "name": "a\u0062c", "main": 5, "main": "lib/x.js", "type": "module",
        \\  "exports": { ".": "./i.js" }, "imports": "#x", "private": true, "other": [1, {"a": 2}] }
    , &fields));
    try testing.expectEqualStrings("abc", fields.name.?);
    try testing.expectEqualStrings("lib/x.js", fields.main.?);
    try testing.expectEqualStrings("module", fields.type);
    try testing.expectEqualStrings("{ \".\": \"./i.js\" }", fields.exports.?);
    try testing.expectEqualStrings("#x", fields.imports.?);
    try testing.expectEqual(true, fields.is_private.?);
    fields.deinit(allocator);
    // A type other than commonjs or module leaves "none"; a private that is not a boolean
    // is left out; a key written with an escape is not the key it spells.
    try testing.expect(node_package_json.scan_package_json(allocator, "{\"type\":\"other\",\"private\":1,\"na\\u006de\":5,\"exports\":[\"./a.js\"],\"imports\":null}", &fields));
    try testing.expectEqualStrings("none", fields.type);
    try testing.expectEqual(@as(?bool, null), fields.is_private);
    try testing.expectEqual(@as(?[]u8, null), fields.name);
    try testing.expectEqualStrings("[\"./a.js\"]", fields.exports.?);
    try testing.expectEqual(@as(?[]u8, null), fields.imports);
    fields.deinit(allocator);
    try testing.expect(!node_package_json.scan_package_json(allocator, "{\"name\":5}", &fields));
    fields.deinit(allocator);
    try testing.expect(!node_package_json.scan_package_json(allocator, "{\"type\":true}", &fields));
    fields.deinit(allocator);
    try testing.expect(!node_package_json.scan_package_json(allocator, "[1]", &fields));
    fields.deinit(allocator);
    try testing.expect(!node_package_json.scan_package_json(allocator, "{\"a\":", &fields));
    fields.deinit(allocator);
    try testing.expect(!node_package_json.scan_package_json(allocator, "{} x", &fields));
}

test "the path helpers walk paths as std::filesystem does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqualStrings("/a/b", node_package_json.parent_path(rt, "/a/b/c.js"));
    try testing.expectEqualStrings("/a/b", node_package_json.parent_path(rt, "/a/b/"));
    try testing.expectEqualStrings("/", node_package_json.parent_path(rt, "/a"));
    try testing.expectEqualStrings("/", node_package_json.parent_path(rt, "/"));
    try testing.expectEqualStrings("node_modules", node_package_json.filename_of(rt, "/x/node_modules"));
    try testing.expect(node_package_json.should_be_treated_as_relative_or_absolute_path(".."));
    try testing.expect(node_package_json.should_be_treated_as_relative_or_absolute_path("../a"));
    try testing.expect(!node_package_json.should_be_treated_as_relative_or_absolute_path(".a"));
    try testing.expect(!node_package_json.should_be_treated_as_relative_or_absolute_path(""));
    try testing.expect(node_package_json.has_encoded_separator("/a%5cb"));
    try testing.expect(!node_package_json.has_encoded_separator("/a%20b"));
    try testing.expectEqualStrings("a", node_package_json.raw_key_of(" , \"a\"", 0, 6));
    try testing.expectEqualStrings("[1]", node_package_json.raw_value_of(": [1]", 0, 5));
    const os = rt.platform.os;
    defer rt.platform.os = os;
    rt.platform.os = .linux;
    const resolved = try node_package_json.resolve_path(rt, &.{ "/a/b", "../c", "d" });
    defer node_package_json.allocator_of(rt).free(resolved);
    try testing.expectEqualStrings("/a/c/d", resolved);
    rt.platform.os = .windows;
    const on_drive = try node_package_json.resolve_path(rt, &.{ "D:\\a\\b", "../c", "d" });
    defer node_package_json.allocator_of(rt).free(on_drive);
    try testing.expectEqualStrings("D:\\a\\c\\d", on_drive);
}

test "to_namespaced_path gives the long path prefix on Windows, as node's ToNamespacedPath does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const allocator = node_package_json.allocator_of(rt);
    const posix = node_package_json.namespaced_path_for(rt, "/a/b", false);
    defer allocator.free(posix);
    try testing.expectEqualStrings("/a/b", posix);
    const host_path = node_package_json.to_namespaced_path(rt, "");
    defer allocator.free(host_path);
    try testing.expectEqualStrings("", host_path);
    const cases = [_][2][]const u8{
        .{ "", "" },
        .{ "C:\\a\\b", "\\\\?\\C:\\a\\b" },
        .{ "C:\\a\\..\\b\\", "\\\\?\\C:\\b" },
        .{ "\\\\server\\share\\x", "\\\\?\\UNC\\server\\share\\x" },
        .{ "\\\\?\\C:\\a", "\\\\?\\C:\\a" },
        .{ "\\", "\\" },
        .{ "C:\\", "\\\\?\\C:\\" },
        .{ "\\a", "\\a" },
    };
    for (cases) |case| {
        const namespaced = node_package_json.namespaced_path_for(rt, case[0], true);
        defer allocator.free(namespaced);
        try testing.expectEqualStrings(case[1], namespaced);
    }
    //
    // Only the helpers that allocate nothing run with the system set to another one, since
    // the runtime's allocator would then make that system's calls to map its memory.
    //
    const saved = rt.platform.os;
    defer rt.platform.os = saved;
    rt.platform.os = .linux;
    try testing.expectEqual(@as(u8, '/'), node_package_json.native_separator(rt));
    rt.platform.os = .windows;
    try testing.expectEqual(@as(u8, '\\'), node_package_json.native_separator(rt));
    try testing.expectEqual(@as(usize, 7), node_package_json.root_length_of(rt, "\\\\?\\C:\\a"));
    try testing.expectEqual(@as(usize, 6), node_package_json.root_length_of(rt, "\\\\?\\C:"));
    try testing.expectEqual(@as(usize, 3), node_package_json.root_length_of(rt, "C:\\a"));
    try testing.expectEqualStrings("\\\\?\\C:\\", node_package_json.parent_path(rt, "\\\\?\\C:\\a"));
    try testing.expectEqualStrings("\\\\?\\C:\\", node_package_json.parent_path(rt, "\\\\?\\C:\\"));
}

test "an empty specifier finds a nameless package's main entry as node's legacyMainResolve does" {
    // The expected paths, messages and URLs are written in Linux and macOS form; the
    // find-package-json smoke example checks Windows against node itself.
    if (builtin.os.tag == .windows) {
        return error.SkipZigTest;
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var relative_buffer: [256]u8 = undefined;
    const relative = try std.fmt.bufPrint(&relative_buffer, ".zig-cache/tmp/{s}", .{temporary.sub_path});
    const real = try call_method(rt, fs, "realpathSync", &.{text(rt, relative)});
    const root = node_package_json.utf8_of(rt, real);
    defer node_package_json.allocator_of(rt).free(root);
    var tree: Tree = .{ .root = root };
    try make_folder(rt, fs, tree.path("mainindex/node_modules"));
    try make_folder(rt, fs, tree.path("mainfield/node_modules/lib"));
    try make_folder(rt, fs, tree.path("badmain/node_modules"));
    try make_folder(rt, fs, tree.path("exp/node_modules"));
    try write_file(rt, fs, tree.path("mainindex/node_modules/index.js"), "");
    try write_file(rt, fs, tree.path("mainfield/node_modules/lib/index.js"), "");
    try write_file(rt, fs, tree.path("mainfield/node_modules/package.json"), "{\"main\":\"lib\"}");
    try write_file(rt, fs, tree.path("badmain/node_modules/package.json"), "{");
    try write_file(rt, fs, tree.path("exp/node_modules/package.json"), "{\"exports\":\"./a.js\"}");
    const find = modules.export_of("node:module", "findPackageJSON");
    var base_buffer: [1024]u8 = undefined;
    var expected_buffer: [1024]u8 = undefined;
    // The index file found by the fallback, under node_modules, has no package.json above
    // it, so its own path is given.
    var base = try std.fmt.bufPrint(&base_buffer, "file://{s}/mainindex/t.mjs", .{root});
    var expected = try std.fmt.bufPrint(&expected_buffer, "{s}/mainindex/node_modules/index.js", .{root});
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, ""), text(rt, base) }), expected);
    // A main field naming a folder resolves to its index.js.
    base = try std.fmt.bufPrint(&base_buffer, "file://{s}/mainfield/t.mjs", .{root});
    expected = try std.fmt.bufPrint(&expected_buffer, "{s}/mainfield/node_modules/lib/index.js", .{root});
    try expect_text(rt, try function.call(rt, find, undefined_value, &.{ text(rt, ""), text(rt, base) }), expected);
    // A package.json that does not parse names the importer.
    base = try std.fmt.bufPrint(&base_buffer, "file://{s}/badmain/t.mjs", .{root});
    const bad = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, ""), text(rt, base) }), "ERR_INVALID_PACKAGE_CONFIG");
    expected = try std.fmt.bufPrint(&expected_buffer, "Invalid package config {s}/badmain/node_modules//package.json while importing \"\" from {s}/badmain/t.mjs.", .{ root, root });
    try expect_text(rt, try get(rt, bad, "message"), expected);
    // An "exports" field names a file, which must be there.
    base = try std.fmt.bufPrint(&base_buffer, "file://{s}/exp/t.mjs", .{root});
    const missing = try expect_code(rt, function.call(rt, find, undefined_value, &.{ text(rt, ""), text(rt, base) }), "ERR_MODULE_NOT_FOUND");
    expected = try std.fmt.bufPrint(&expected_buffer, "Cannot find module '{s}/exp/node_modules//a.js' imported from {s}/exp/t.mjs", .{ root, root });
    try expect_text(rt, try get(rt, missing, "message"), expected);
}
