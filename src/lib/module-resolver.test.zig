//
// Tests module-resolver.zig.
//

const std = @import("std");
const resolver = @import("module-resolver.zig");

const Allocator = std.mem.Allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

//
// A file of the project the tests resolve in: its path and its text.
//
const File = struct { []const u8, []const u8 };

//
// The project the tests resolve in, with paths relative to its folder.
//
const project_files = [_]File{
    .{ "package.json",
    \\{ "name": "app", "type": "module",
    \\  "exports": { "./self": "./lib/self.js" },
    \\  "imports": { "#int": "./lib/int.js", "#dep": "dep", "#star/*": "./lib/*.js",
    \\    "#bad": "../outside.js", "#cond": { "import": "./lib/a.js", "require": "./lib/int.js" } } }
    },
    .{ "lib/self.js", "" },
    .{ "lib/int.js", "" },
    .{ "lib/a.js", "" },
    .{ "lib/data.json", "{}" },
    .{ "lib/dir/index.js", "" },
    .{ "lib/pkgdir/package.json", "{ \"main\": \"./main\" }" },
    .{ "lib/pkgdir/main.js", "" },
    .{ "cjs/package.json", "{ \"type\": \"commonjs\" }" },
    .{ "cjs/x.js", "" },
    .{ "plainpkg/package.json", "{ \"type\": 3 }" },
    .{ "badjson/package.json", "{ not json" },
    .{ "node_modules/dep/package.json",
    \\{ "exports": { ".": { "import": "./esm.mjs", "require": "./cjs.cjs" },
    \\  "./sub/*": "./subs/*.js", "./sub/special": "./special.js", "./sub/*.txt": "./text/*.txt",
    \\  "./blocked": null, "./arr": ["./missing.js", "./arr.js"], "./nothing": { "browser": "./b.js" },
    \\  "./outside": "../x.js", "./every": [{ "browser": "./b.js" }, null] } }
    },
    .{ "node_modules/dep/esm.mjs", "" },
    .{ "node_modules/dep/cjs.cjs", "" },
    .{ "node_modules/dep/subs/one.js", "" },
    .{ "node_modules/dep/special.js", "" },
    .{ "node_modules/dep/arr.js", "" },
    .{ "node_modules/old/package.json", "{ \"main\": \"lib/main\" }" },
    .{ "node_modules/old/lib/main.js", "" },
    .{ "node_modules/old/extra.js", "" },
    .{ "node_modules/nomain/package.json", "{}" },
    .{ "node_modules/nomain/index.js", "" },
    .{ "node_modules/badmain/package.json", "{ \"main\": \"gone\" }" },
    .{ "node_modules/badmain/index.js", "" },
    .{ "node_modules/@scope/pkg/package.json", "{ \"exports\": \"./index.js\" }" },
    .{ "node_modules/@scope/pkg/index.js", "" },
    .{ "node_modules/plain/index.js", "" },
    .{ "node_modules/sugar/package.json", "{ \"exports\": { \"import\": \"./i.js\", \"default\": \"./d.js\" } }" },
    .{ "node_modules/arrayjson/package.json", "[]" },
    .{ "node_modules/arrayjson/index.js", "" },
    .{ "lib/node_modules/inner/index.js", "" },
};

//
// Finds the file at `path` in project_files, or null.
//
fn find_file(path: []const u8) ?[]const u8 {
    for (project_files) |file| {
        if (std.mem.eql(u8, file[0], path)) {
            return file[1];
        }
    }
    return null;
}

fn read_file(context: *const anyopaque, gpa: Allocator, path: []const u8) Allocator.Error!?[]u8 {
    _ = context;
    const text = find_file(path) orelse return null;
    return try gpa.dupe(u8, text);
}

fn is_file(context: *const anyopaque, gpa: Allocator, path: []const u8) Allocator.Error!bool {
    _ = context;
    _ = gpa;
    return find_file(path) != null;
}

const file_system: resolver.FileSystem = .{
    .context = &project_files,
    .read_file = read_file,
    .is_file = is_file,
};

//
// Resolves `specifier` from `importer`, checks the path, and frees it.
//
fn expect_resolved(
    gpa: Allocator,
    importer: []const u8,
    specifier: []const u8,
    kind: resolver.RequestKind,
    expected: []const u8,
) !void {
    const path = try resolver.resolve(gpa, file_system, importer, specifier, kind, .{});
    defer gpa.free(path);
    expectEqualStrings(expected, path) catch |err| {
        std.debug.print("resolving {s} from {s}\n", .{ specifier, importer });
        return err;
    };
}

//
// Checks resolve finds built-in modules, relative files the way import and require each look
// for them, and the path a missing file would have.
//
test "resolve finds built-in modules and relative files" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, []const u8, resolver.RequestKind, []const u8 }{
        .{ "main.js", "node:path", .import, "node:path" },
        .{ "main.js", "path", .require, "node:path" },
        .{ "main.js", "./lib/a.js", .import, "lib/a.js" },
        .{ "main.js", "./lib/a", .import, "lib/a" },
        .{ "main.js", "./lib/a", .require, "lib/a.js" },
        .{ "main.js", "./lib/data", .require, "lib/data.json" },
        .{ "main.js", "./lib/dir", .require, "lib/dir/index.js" },
        .{ "main.js", "./lib/pkgdir", .require, "lib/pkgdir/main.js" },
        .{ "main.js", "./lib/nothing", .require, "lib/nothing" },
        .{ "lib/a.js", "..", .require, "." },
        .{ "lib/a.js", "./node:x", .import, "lib/node:x" },
        .{ "main.js", "./node:x", .require, "./node:x" },
        .{ "node:path", "./a.js", .import, "data:unresolvable,./a.js" },
    };
    for (cases) |case| {
        try expect_resolved(gpa, case[0], case[1], case[2], case[3]);
    }
}

//
// Checks resolve finds packages: through "exports" with each kind's conditions, subpaths and
// patterns, blocked and missing subpaths, through "main" and index files, scoped packages, a
// package naming itself, and nested node_modules folders, with the path a missing package
// would have.
//
test "resolve finds packages" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, []const u8, resolver.RequestKind, []const u8 }{
        .{ "main.js", "dep", .import, "node_modules/dep/esm.mjs" },
        .{ "main.js", "dep", .require, "node_modules/dep/cjs.cjs" },
        .{ "main.js", "dep/sub/one", .import, "node_modules/dep/subs/one.js" },
        .{ "main.js", "dep/sub/special", .import, "node_modules/dep/special.js" },
        .{ "main.js", "dep/sub/a.txt", .import, "node_modules/dep/text/a.txt" },
        .{ "main.js", "dep/blocked", .import, "node_modules/dep/blocked" },
        .{ "main.js", "dep/arr", .import, "node_modules/dep/missing.js" },
        .{ "main.js", "dep/nothing", .import, "node_modules/dep/nothing" },
        .{ "main.js", "dep/outside", .import, "node_modules/dep/outside" },
        .{ "main.js", "dep/every", .import, "node_modules/dep/every" },
        .{ "main.js", "dep/esm.mjs", .import, "node_modules/dep/esm.mjs" },
        .{ "main.js", "old", .import, "node_modules/old/lib/main.js" },
        .{ "main.js", "old", .require, "node_modules/old/lib/main.js" },
        .{ "main.js", "old/extra", .require, "node_modules/old/extra.js" },
        .{ "main.js", "old/extra.js", .import, "node_modules/old/extra.js" },
        .{ "main.js", "old/extra", .import, "node_modules/old/extra" },
        .{ "main.js", "nomain", .import, "node_modules/nomain/index.js" },
        // A "main" that names no file finds nothing, not the index file node falls back to
        // (DEP0128).
        .{ "main.js", "badmain", .require, "node_modules/badmain" },
        .{ "main.js", "arrayjson", .import, "node_modules/arrayjson/index.js" },
        .{ "main.js", "@scope/pkg", .import, "node_modules/@scope/pkg/index.js" },
        .{ "main.js", "@scope/pkg/other", .import, "node_modules/@scope/pkg/other" },
        .{ "main.js", "plain", .require, "node_modules/plain/index.js" },
        .{ "main.js", "plain", .import, "node_modules/plain/index.js" },
        .{ "main.js", "sugar", .import, "node_modules/sugar/i.js" },
        .{ "main.js", "sugar", .require, "node_modules/sugar/d.js" },
        .{ "lib/a.js", "app/self", .import, "lib/self.js" },
        .{ "lib/a.js", "app/missing", .import, "lib/node_modules/app/missing" },
        .{ "lib/a.js", "inner", .import, "lib/node_modules/inner/index.js" },
        .{ "lib/a.js", "dep", .import, "node_modules/dep/esm.mjs" },
        .{ "main.js", "missing", .import, "node_modules/missing" },
        .{ "main.js", "@scope", .import, "node_modules/@scope" },
        .{ "main.js", "_x", .import, "node_modules/_x" },
        .{ "main.js", "a%b", .import, "node_modules/a%b" },
        .{ "node:path", "dep", .import, "node_modules/dep/esm.mjs" },
    };
    for (cases) |case| {
        try expect_resolved(gpa, case[0], case[1], case[2], case[3]);
    }
}

//
// Checks resolve maps `#` specifiers through the package's "imports": to a file, a package, a
// pattern and by condition, and leaves an unknown one, or one from a built-in module, missing.
//
test "resolve maps specifiers through imports" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, []const u8, resolver.RequestKind, []const u8 }{
        .{ "main.js", "#int", .import, "lib/int.js" },
        .{ "lib/dir/index.js", "#dep", .import, "node_modules/dep/esm.mjs" },
        .{ "main.js", "#dep", .require, "node_modules/dep/cjs.cjs" },
        .{ "main.js", "#star/a", .import, "lib/a.js" },
        .{ "main.js", "#cond", .import, "lib/a.js" },
        .{ "main.js", "#cond", .require, "lib/int.js" },
        .{ "main.js", "#bad", .import, "node_modules/#bad" },
        .{ "main.js", "#none", .import, "node_modules/#none" },
        .{ "cjs/x.js", "#int", .import, "cjs/node_modules/#int" },
        .{ "node:path", "#int", .import, "node_modules/#int" },
    };
    for (cases) |case| {
        try expect_resolved(gpa, case[0], case[1], case[2], case[3]);
    }
}

//
// Checks resolve gives the internal built-in modules only when allowed, and looks above the
// folder the paths are relative to only as far as parent_depth allows.
//
test "resolve keeps internal modules and parent folders to what is allowed" {
    const gpa = std.testing.allocator;
    const internal = try resolver.resolve(gpa, file_system, "main.js", "node:internal/commonjs", .import, .{
        .allows_internal = true,
    });
    defer gpa.free(internal);
    try expectEqualStrings("node:internal/commonjs", internal);
    const hidden = try resolver.resolve(gpa, file_system, "main.js", "node:internal/commonjs", .import, .{});
    defer gpa.free(hidden);
    try expectEqualStrings("data:unresolvable,node:internal/commonjs", hidden);

    const above = try resolver.resolve(gpa, file_system, "main.js", "far", .import, .{ .parent_depth = 2 });
    defer gpa.free(above);
    try expectEqualStrings("node_modules/far", above);
}

//
// Checks resolve frees what it made when an allocation fails, for each way it finds a file.
//
test "resolve frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, __resolve_fails, .{});
}

fn __resolve_fails(gpa: Allocator) !void {
    const cases = [_]struct { []const u8, []const u8, resolver.RequestKind }{
        .{ "main.js", "path", .import },
        .{ "main.js", "./lib/pkgdir", .require },
        .{ "main.js", "./lib/dir", .require },
        .{ "main.js", "./node:x", .require },
        .{ "main.js", "dep/sub/one", .import },
        .{ "main.js", "dep/arr", .require },
        .{ "main.js", "old", .import },
        .{ "main.js", "nomain", .require },
        .{ "lib/a.js", "app/self", .import },
        .{ "main.js", "#dep", .import },
        .{ "main.js", "missing", .require },
        .{ "", "x", .import },
    };
    for (cases) |case| {
        if (case[0].len == 0) {
            continue;
        }
        const path = try resolver.resolve(gpa, file_system, case[0], case[1], case[2], .{ .parent_depth = 1 });
        gpa.free(path);
    }
    _ = try resolver.package_type(gpa, file_system, "cjs/x.js", .{});
}

//
// Checks format_of_extension gives the format of .mjs, .mts, .cjs, .cts and .json files and leaves others
// to package.json.
//
test "format_of_extension reads a file's extension" {
    try expectEqual(.module, resolver.format_of_extension("a.mjs").?);
    try expectEqual(.commonjs, resolver.format_of_extension("a.cjs").?);
    try expectEqual(.json, resolver.format_of_extension("a.json").?);
    try expectEqual(.module, resolver.format_of_extension("a.mts").?);
    try expectEqual(.commonjs, resolver.format_of_extension("a.cts").?);
    try expectEqual(null, resolver.format_of_extension("a.js"));
    try expectEqual(null, resolver.format_of_extension("a.ts"));
    try expectEqual(null, resolver.format_of_extension("a.tsx"));
}

//
// Checks is_typescript_path gives true for each TypeScript extension and false for JavaScript,
// JSON and a name that only contains `ts` or ends in another letter.
//
test "is_typescript_path reads a TypeScript file's extension" {
    try expect(resolver.is_typescript_path("a.ts"));
    try expect(resolver.is_typescript_path("src/a.mts"));
    try expect(resolver.is_typescript_path("/b/a.cts"));
    try expect(resolver.is_typescript_path("a.tsx"));
    try expect(resolver.is_typescript_path("a.d.ts"));
    try expect(!resolver.is_typescript_path("a.js"));
    try expect(!resolver.is_typescript_path("a.mjs"));
    try expect(!resolver.is_typescript_path("a.json"));
    try expect(!resolver.is_typescript_path("ts/a.js"));
    try expect(!resolver.is_typescript_path("a.tsv"));
    try expect(!resolver.is_typescript_path("a.ts.js"));
}

//
// Checks package_type reads the nearest package.json's "type", and gives null when it has none,
// is not valid JSON or no package.json is found.
//
test "package_type reads the nearest package.json" {
    const gpa = std.testing.allocator;
    try expectEqual(.module, (try resolver.package_type(gpa, file_system, "lib/a.js", .{})).?);
    try expectEqual(.commonjs, (try resolver.package_type(gpa, file_system, "cjs/x.js", .{})).?);
    try expectEqual(null, try resolver.package_type(gpa, file_system, "plainpkg/x.js", .{}));
    try expectEqual(null, try resolver.package_type(gpa, file_system, "badjson/x.js", .{}));
    try expectEqual(null, try resolver.package_type(gpa, file_system, "node_modules/plain/index.js", .{}));
    try expectEqual(null, try resolver.package_type(gpa, file_system, "node_modules/arrayjson/index.js", .{}));
}

//
// Checks parent_directory goes up through absolute and relative folders, and above the folder
// the paths are relative to only as far as parent_depth allows.
//
test "parent_directory goes up as far as allowed" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, u32, ?[]const u8 }{
        .{ "/a/b", 0, "/a" },
        .{ "/", 0, null },
        .{ "a/b", 0, "a" },
        .{ "a", 0, "" },
        .{ "", 0, null },
        .{ "", 2, ".." },
        .{ "..", 2, "../.." },
        .{ "../..", 2, null },
    };
    for (cases) |case| {
        const parent = try resolver.parent_directory(gpa, case[0], .{ .parent_depth = case[1] });
        defer if (parent) |path| gpa.free(path);
        if (case[2]) |expected| {
            try expectEqualStrings(expected, parent.?);
        } else {
            try expectEqual(null, parent);
        }
    }
    try expectEqual(null, resolver.__ups_of("../a"));
}

//
// Checks join, is_path_specifier, protect_path and split_package_specifier.
//
test "join, is_path_specifier, protect_path and split_package_specifier" {
    const gpa = std.testing.allocator;
    const joined = try resolver.join(gpa, "a/b", "../c");
    defer gpa.free(joined);
    try expectEqualStrings("a/c", joined);
    const here = try resolver.join(gpa, "", ".");
    defer gpa.free(here);
    try expectEqualStrings("", here);

    try expect(resolver.is_path_specifier("./a"));
    try expect(resolver.is_path_specifier("../a"));
    try expect(resolver.is_path_specifier("/a"));
    try expect(resolver.is_path_specifier("."));
    try expect(resolver.is_path_specifier(".."));
    try expect(!resolver.is_path_specifier("a"));
    try expect(!resolver.is_path_specifier(".a"));

    const protected = try resolver.protect_path(gpa, try gpa.dupe(u8, "node:a"));
    defer gpa.free(protected);
    try expectEqualStrings("./node:a", protected);
    const empty = try resolver.protect_path(gpa, try gpa.dupe(u8, ""));
    defer gpa.free(empty);
    try expectEqualStrings(".", empty);

    const scoped = resolver.split_package_specifier("@s/p/x/y").?;
    try expectEqualStrings("@s/p", scoped.name);
    try expectEqualStrings("/x/y", scoped.subpath_rest);
    const plain = resolver.split_package_specifier("p").?;
    try expectEqualStrings("p", plain.name);
    try expectEqualStrings("", plain.subpath_rest);
    try expectEqual(null, resolver.split_package_specifier(""));
    try expectEqual(null, resolver.split_package_specifier("@s"));
    try expectEqual(null, resolver.split_package_specifier("a\\b"));
}

//
// Checks the conditions of each kind of request, __is_condition and __pattern_key_less.
//
test "conditions_of, __is_condition and __pattern_key_less" {
    try expect(resolver.__is_condition(resolver.conditions_of(.import), "import"));
    try expect(!resolver.__is_condition(resolver.conditions_of(.import), "require"));
    try expect(resolver.__is_condition(resolver.conditions_of(.require), "require"));
    try expect(resolver.__pattern_key_less("./a/b/*", "./a/*"));
    try expect(!resolver.__pattern_key_less("./a/*", "./a/b/*"));
    try expect(resolver.__pattern_key_less("./a/*.js", "./a/*"));
    try expect(resolver.__pattern_key_less("./a/b", "./a/*"));
}

//
// Checks __string_field gives a string field only.
//
test "__string_field gives a string field only" {
    const gpa = std.testing.allocator;
    var parsed = try std.json.parseFromSlice(std.json.Value, gpa, "{ \"a\": \"x\", \"b\": 1 }", .{});
    defer parsed.deinit();
    try expectEqualStrings("x", resolver.__string_field(parsed.value, "a").?);
    try expectEqual(null, resolver.__string_field(parsed.value, "b"));
    try expectEqual(null, resolver.__string_field(parsed.value, "c"));
    try expectEqual(null, resolver.__string_field(.null, "a"));
}

//
// Checks the root, the folder and the resolution of Windows paths: on a drive, on a share, from the
// root of the drive and relative, and that such paths are ordinary names elsewhere.
//
test "Windows paths keep their drive or share" {
    const gpa = std.testing.allocator;
    for ([_]struct { []const u8, usize, usize }{
        .{ "C:/a/b", 3, 0 },
        .{ "C:", 0, 0 },
        .{ "//server/share/a", 15, 1 },
        .{ "//server/share", 14, 1 },
        .{ "/a", 1, 1 },
        .{ "a/b", 0, 0 },
    }) |case| {
        try std.testing.expectEqual(case[1], resolver.root_length(true, case[0]));
        try std.testing.expectEqual(case[2], resolver.root_length(false, case[0]));
    }
    try std.testing.expectEqualStrings("C:/a", resolver.dirname(true, "C:/a/b").?);
    try std.testing.expectEqualStrings("C:/", resolver.dirname(true, "C:/a").?);
    try std.testing.expectEqual(null, resolver.dirname(true, "C:/"));
    try std.testing.expectEqualStrings("//server/share/", resolver.dirname(true, "//server/share/a").?);
    for ([_][3][]const u8{
        .{ "C:/a/b", "../c.js", "C:/a/c.js" },
        .{ "C:/a", "../../../c.js", "C:/c.js" },
        .{ "C:/a/b", "/c.js", "C:/c.js" },
        .{ "C:/a/b", "D:/x/./y", "D:/x/y" },
        .{ "//server/share/a", "../../b", "//server/share/b" },
        .{ "//server/share", "b", "//server/share/b" },
        .{ "a/b", "../c", "a/c" },
        .{ "", "C:/a/../b", "C:/b" },
    }) |case| {
        const resolved = try resolver.resolve_path(gpa, true, case[0], case[1]);
        defer gpa.free(resolved);
        try std.testing.expectEqualStrings(case[2], resolved);
    }
    const slashed = try resolver.slash_path(gpa, true, "src\\main.js");
    defer gpa.free(slashed);
    try std.testing.expectEqualStrings("src/main.js", slashed);
}

test "relative_path gives an absolute path from the folder of a program with relative paths" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { bool, []const u8, []const u8, ?[]const u8 }{
        .{ false, "/app", "/app/lib/a.js", "lib/a.js" },
        .{ false, "/app", "/other/a.js", "../other/a.js" },
        .{ false, "/app", "lib/a.js", null },
        .{ true, "D:/app", "D:/app/lib/a.js", "lib/a.js" },
        .{ true, "D:/app", "/app/lib/a.js", "lib/a.js" },
        .{ true, "D:/app", "C:/app/lib/a.js", null },
        .{ true, "//server/share/app", "/app/a.js", "a.js" },
        .{ true, "D:/app", "lib/a.js", null },
    };
    for (cases) |case| {
        const relative = try resolver.relative_path(gpa, case[0], case[1], case[2]);
        defer if (relative) |path| gpa.free(path);
        if (case[3]) |expected| {
            try std.testing.expectEqualStrings(expected, relative.?);
        } else {
            try std.testing.expectEqual(null, relative);
        }
    }
}
