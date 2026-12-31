//
// Tests the parts of node-cjs-resolve.zig that work on text alone: the package name a request
// starts with, the requests that name a folder, and the folders and paths of each system. The program
// examples/module-formats/computed-packages checks the hint node's errors take from it.
//

const std = @import("std");
const cjs_resolve = @import("node-cjs-resolve.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

test "package_name_length finds the package a request names" {
    const cases = [_]struct { []const u8, ?usize }{
        .{ "pkg", 3 },
        .{ "pkg/lib/a.js", 3 },
        .{ "@scope/pkg", 10 },
        .{ "@scope/pkg/lib", 10 },
        .{ "@scope", 6 },
        .{ "pkg/", 3 },
        .{ "", null },
        .{ "./pkg", null },
        .{ ".pkg", null },
        .{ "@scope/", null },
        .{ "@scope/.pkg", null },
        .{ "p%kg", null },
        .{ "p\\kg", null },
        .{ "pkg/a\nb", null },
    };
    for (cases) |case| {
        try testing.expectEqual(case[1], cjs_resolve.package_name_length(case[0]));
    }
}

test "has_trailing_slash takes a request that names a folder" {
    for ([_][]const u8{ "./lib/", ".", "..", "./lib/.", "./lib/.." }) |request| {
        try testing.expect(cjs_resolve.has_trailing_slash(request));
    }
    for ([_][]const u8{ "./lib", "./lib/a.", "./..a", "" }) |request| {
        try testing.expect(!cjs_resolve.has_trailing_slash(request));
    }
}

test "the lookup folders and the resolved paths of each system" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const resolver: cjs_resolve.Resolver = .{
        .rt = rt,
        .state = value_module.undefined_value,
        .arena = arena.allocator(),
        .conditions = &.{},
    };
    const os = rt.platform.os;
    defer rt.platform.os = os;
    rt.platform.os = .linux;
    const posix = cjs_resolve.node_module_paths(&resolver, "/app/node_modules/dep/lib");
    try testing.expectEqualDeep(@as([]const []const u8, &.{
        "/app/node_modules/dep/lib/node_modules",
        "/app/node_modules/dep/node_modules",
        "/app/node_modules",
        "/node_modules",
    }), posix);
    try testing.expectEqualStrings("/app/lib/a", try cjs_resolve.resolve_path(&resolver, &.{ "/app/src", "../lib/./a/" }));
    const posix_parent: cjs_resolve.Parent = .{ .filename = "/app/src/main.js", .paths = &.{"/app/node_modules"} };
    try testing.expectEqualStrings("/app/src", cjs_resolve.resolve_lookup_paths(&resolver, "./a", &posix_parent)[0]);
    try testing.expectEqualStrings("/app/node_modules", cjs_resolve.resolve_lookup_paths(&resolver, "a", &posix_parent)[0]);
    rt.platform.os = .windows;
    const windows = cjs_resolve.node_module_paths(&resolver, "C:\\app\\node_modules\\dep");
    try testing.expectEqualDeep(@as([]const []const u8, &.{
        "C:\\app\\node_modules\\dep\\node_modules",
        "C:\\app\\node_modules",
        "C:\\node_modules",
    }), windows);
    try testing.expectEqualStrings("C:\\app\\lib\\a", try cjs_resolve.resolve_path(&resolver, &.{ "C:\\app\\src", "../lib/./a/" }));
    const windows_parent: cjs_resolve.Parent = .{ .filename = "C:\\app\\src\\main.js", .paths = &.{} };
    try testing.expectEqualStrings("C:\\app\\src", cjs_resolve.resolve_lookup_paths(&resolver, "./a", &windows_parent)[0]);
}
