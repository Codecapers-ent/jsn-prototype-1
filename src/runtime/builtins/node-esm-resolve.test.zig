//
// Tests node-esm-resolve.zig: the segments a target may not hold, the order of the patterns in a
// package's maps, the match one gives, and what each kind of map resolves a name to or throws. The
// program examples/module-formats/computed-packages checks the resolution of whole packages against
// node.
//

const std = @import("std");
const esm_resolve = @import("node-esm-resolve.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const package_json = @import("node-package-json.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");

const testing = std.testing;

test "check_segments finds what node's two segment expressions match" {
    const cases = [_]struct { []const u8, bool, bool }{
        .{ "lib/index.js", false, false },
        .{ "lib//index.js", true, false },
        .{ "lib/../index.js", true, true },
        .{ "lib\\.\\index.js", true, true },
        .{ "lib/%2e%2E/index.js", true, true },
        .{ "a/Node_Modules/b", true, true },
        .{ "a/%6eode_modules/b", true, true },
        .{ "a/node_modules_kept/b", false, false },
        .{ "a/%2/b", false, false },
        .{ "a/...", false, false },
    };
    for (cases) |case| {
        const found = esm_resolve.check_segments(case[0]);
        try testing.expectEqual(case[1], found.is_invalid);
        try testing.expectEqual(case[2], found.is_named);
    }
}

test "is_array_index takes the keys an array would" {
    for ([_][]const u8{ "0", "7", "42", "4294967294" }) |key| {
        try testing.expect(esm_resolve.is_array_index(key));
    }
    for ([_][]const u8{ "", "01", "-1", "1.5", "a", "4294967295", "99999999999999999999999" }) |key| {
        try testing.expect(!esm_resolve.is_array_index(key));
    }
}

test "pattern_key_compare puts the more specific pattern first" {
    try testing.expectEqual(-1, esm_resolve.pattern_key_compare("./lib/inner/*", "./lib/*"));
    try testing.expectEqual(1, esm_resolve.pattern_key_compare("./lib/*", "./lib/inner/*"));
    try testing.expectEqual(-1, esm_resolve.pattern_key_compare("./lib/*.js", "./lib/*"));
    try testing.expectEqual(1, esm_resolve.pattern_key_compare("./lib/*", "./lib/*.js"));
    try testing.expectEqual(0, esm_resolve.pattern_key_compare("./lib/*.js", "./src/*.js"));
    try testing.expectEqual(1, esm_resolve.pattern_key_compare("./lib/", "./lib*/"));
}

test "best_match finds the most specific pattern and what its star stands for" {
    const names = [_][]const u8{ "./plain", "./*", "./lib/*", "./lib/*.js", "./two/*/*" };
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "./a", "./*", "a" },
        .{ "./lib/a", "./lib/*", "a" },
        .{ "./lib/a/b.js", "./lib/*.js", "a/b" },
        .{ "./two/a/b", "./*", "two/a/b" },
    };
    for (cases) |case| {
        const best = esm_resolve.best_match(&names, case[0]).?;
        try testing.expectEqualStrings(case[1], best.key);
        try testing.expectEqualStrings(case[2], best.subpath);
    }
    try testing.expectEqual(null, esm_resolve.best_match(&names, "#other"));
    try testing.expectEqual(null, esm_resolve.best_match(names[0..1], "./plain"));
}

//
// What a name resolves to in a package's map: a URL, "null" or "undefined" for no target, or the code
// of the error it throws.
//
const Case = struct {
    map: []const u8,
    name: []const u8,
    expected: []const u8,
};

//
// Returns the code of the pending exception, which it takes.
//
fn take_code(rt: *runtime_state.Runtime, buffer: []u8) ![]const u8 {
    const thrown = package_json.take_exception(rt);
    const code = try node_shared.property(rt, thrown, "code");
    const text = package_json.utf8_of(rt, code);
    defer package_json.allocator_of(rt).free(text);
    @memcpy(buffer[0..text.len], text);
    return buffer[0..text.len];
}

test "package maps resolve the names node's packageExportsResolve and packageImportsResolve do" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const os = rt.platform.os;
    defer rt.platform.os = os;
    rt.platform.os = .linux;
    const codes = modules.export_of("node:internal/errors", "codes");
    const resolver: esm_resolve.Resolver = .{
        .rt = rt,
        .state = try package_json.make_resolver_state(rt, codes),
        .arena = arena.allocator(),
        .conditions = &esm_resolve.import_conditions,
    };
    const url = "file:///app/dep/package.json";
    const base = "file:///app/main.mjs";
    var buffer: [64]u8 = undefined;
    const exports_cases = [_]Case{
        .{ .map = "./a.js", .name = ".", .expected = "file:///app/dep/a.js" },
        .{ .map = "./a.js", .name = "./b", .expected = "ERR_PACKAGE_PATH_NOT_EXPORTED" },
        .{ .map = "{\"require\":\"./r.js\",\"import\":\"./i.js\"}", .name = ".", .expected = "file:///app/dep/i.js" },
        .{ .map = "{\"require\":\"./r.js\"}", .name = ".", .expected = "ERR_PACKAGE_PATH_NOT_EXPORTED" },
        .{ .map = "{\"node\":{\"require\":\"./r.js\"},\"default\":\"./d.js\"}", .name = ".", .expected = "file:///app/dep/d.js" },
        .{ .map = "{\".\":\"./a.js\",\"import\":\"./b.js\"}", .name = ".", .expected = "ERR_INVALID_PACKAGE_CONFIG" },
        .{ .map = "{\".\":{\"0\":\"./a.js\"}}", .name = ".", .expected = "ERR_INVALID_PACKAGE_CONFIG" },
        .{ .map = "{\"./x\":null}", .name = "./x", .expected = "ERR_PACKAGE_PATH_NOT_EXPORTED" },
        .{ .map = "{\"./x\":7}", .name = "./x", .expected = "ERR_INVALID_PACKAGE_TARGET" },
        .{ .map = "[\"nope\",\"./a.js\"]", .name = ".", .expected = "file:///app/dep/a.js" },
        .{ .map = "[\"nope\",null]", .name = ".", .expected = "ERR_PACKAGE_PATH_NOT_EXPORTED" },
        .{ .map = "[\"nope\"]", .name = ".", .expected = "ERR_INVALID_PACKAGE_TARGET" },
        .{ .map = "[{\"require\":\"./r.js\"}]", .name = ".", .expected = "ERR_PACKAGE_PATH_NOT_EXPORTED" },
        .{ .map = "[]", .name = ".", .expected = "ERR_PACKAGE_PATH_NOT_EXPORTED" },
        .{ .map = "{\"./lib/*\":\"./src/*.js\"}", .name = "./lib/a/b", .expected = "file:///app/dep/src/a/b.js" },
        .{ .map = "{\"./lib/*\":\"./src/*.js\"}", .name = "./lib/../b", .expected = "ERR_INVALID_MODULE_SPECIFIER" },
        .{ .map = "{\"./lib/*\":null}", .name = "./lib/a", .expected = "ERR_PACKAGE_PATH_NOT_EXPORTED" },
        .{ .map = "{\"./x\":\"./node_modules/a.js\"}", .name = "./x", .expected = "ERR_INVALID_PACKAGE_TARGET" },
        .{ .map = "{\"./x\":\"../a.js\"}", .name = "./x", .expected = "ERR_INVALID_PACKAGE_TARGET" },
        .{ .map = "{\"./x\":{\"import\":[{\"a\":1}]}}", .name = "./x", .expected = "ERR_PACKAGE_PATH_NOT_EXPORTED" },
    };
    for (exports_cases) |case| {
        errdefer std.debug.print("{s} of {s}\n", .{ case.name, case.map });
        const map = try esm_resolve.map_value(rt, case.map);
        const found = esm_resolve.package_exports_resolve(&resolver, url, case.name, map, base) catch
            try take_code(rt, &buffer);
        try testing.expectEqualStrings(case.expected, found);
    }
    const imports_cases = [_]Case{
        .{ .map = "{\"#a\":\"./a.js\"}", .name = "#a", .expected = "file:///app/dep/a.js" },
        .{ .map = "{\"#a\":null}", .name = "#a", .expected = "null" },
        .{ .map = "{\"#a\":\"./a.js\"}", .name = "#b", .expected = "undefined" },
        .{ .map = "./a.js", .name = "#a", .expected = "undefined" },
        .{ .map = "{\"#in/*\":\"./src/*.js\"}", .name = "#in/a", .expected = "file:///app/dep/src/a.js" },
        .{ .map = "{\"#in/*\":\"./src/*.js\"}", .name = "#in/./a", .expected = "ERR_INVALID_MODULE_SPECIFIER" },
        .{ .map = "{\"#fs\":\"node:fs\"}", .name = "#fs", .expected = "ERR_INVALID_PACKAGE_TARGET" },
        .{ .map = "{\"#fs\":\"fs\"}", .name = "#fs", .expected = "node:fs" },
        .{ .map = "{\"#in/*\":\"*\"}", .name = "#in/fs", .expected = "node:fs" },
        .{ .map = "{\"#a\":\"/a.js\"}", .name = "#a", .expected = "ERR_INVALID_PACKAGE_TARGET" },
    };
    for (imports_cases) |case| {
        errdefer std.debug.print("{s} of {s}\n", .{ case.name, case.map });
        const map = try esm_resolve.map_value(rt, case.map);
        const found = if (esm_resolve.imports_target(&resolver, case.name, map, url, base)) |target| switch (target) {
            .url => |found| found,
            .null_target => "null",
            .undefined_target => "undefined",
        } else |_| try take_code(rt, &buffer);
        try testing.expectEqualStrings(case.expected, found);
    }
    try testing.expectError(error.Thrown, esm_resolve.package_imports_resolve(&resolver, "#", base));
    try testing.expectEqualStrings("ERR_INVALID_MODULE_SPECIFIER", try take_code(rt, &buffer));
    esm_resolve.throw_import_not_defined(&resolver, "#a", url, base) catch {};
    try testing.expect(esm_resolve.pending_has_code(rt, "ERR_PACKAGE_IMPORT_NOT_DEFINED"));
    _ = package_json.take_exception(rt);
    _ = runtime_state.throw_value(rt, string.string_from_latin1(rt, "text")) catch {};
    try testing.expect(!esm_resolve.pending_has_code(rt, "ERR_PACKAGE_IMPORT_NOT_DEFINED"));
    _ = package_json.take_exception(rt);
}
