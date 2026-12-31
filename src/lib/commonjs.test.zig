//
// Tests commonjs.zig.
//

const std = @import("std");
const commonjs = @import("commonjs.zig");
const fixture = @import("lower-fixture.test.zig");
const node_modules = @import("node-modules.zig");
const syntax_tree = @import("syntax-tree.zig");

const Allocator = std.mem.Allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

//
// Parses the CommonJS module `source` the way the compiler checks one and fills `analysis` from
// its tree. The caller frees `analysis` with free_analysis.
//
fn analyse(gpa: Allocator, source: []const u8, analysis: *commonjs.Analysis) !void {
    const checked = try commonjs.check_source(gpa, source);
    defer gpa.free(checked);
    var parsed: fixture.ParsedModule = undefined;
    try fixture.parse_source(gpa, checked, &parsed);
    defer fixture.deinit_parsed(gpa, &parsed);
    analysis.* = .empty;
    errdefer commonjs.free_analysis(gpa, analysis);
    try commonjs.analyse_tree(gpa, &parsed.tree, analysis);
}

//
// Checks that `names` are the strings in `list`, in order.
//
fn expect_strings(names: []const []const u8, list: []const []u8) !void {
    try expectEqual(names.len, list.len);
    for (names, list) |name, item| {
        try expectEqualStrings(name, item);
    }
}

//
// Checks check_source wraps the module in Node.js's function and turns a `#!` line into a
// comment, and that __copy_body leaves any other start as it is.
//
test "check_source wraps the module and keeps a hashbang a comment" {
    const gpa = std.testing.allocator;
    const plain = try commonjs.check_source(gpa, "exports.a = 1;");
    defer gpa.free(plain);
    try expectEqualStrings(commonjs.check_prefix ++ "exports.a = 1;" ++ commonjs.check_suffix, plain);

    const hashbang = try commonjs.check_source(gpa, "#!/usr/bin/env node\nx");
    defer gpa.free(hashbang);
    try expectEqualStrings(commonjs.check_prefix ++ "///usr/bin/env node\nx" ++ commonjs.check_suffix, hashbang);

    var destination: [3]u8 = undefined;
    commonjs.__copy_body(&destination, "#x!");
    try expectEqualStrings("#x!", &destination);
    try std.testing.checkAllAllocationFailures(gpa, __check_source_fails, .{});
}

fn __check_source_fails(gpa: Allocator) !void {
    const result = try commonjs.check_source(gpa, "x");
    gpa.free(result);
}

//
// Checks module_column takes check_prefix off a column on the first line only.
//
test "module_column gives the column in the module itself" {
    try expectEqual(1, commonjs.module_column(1, commonjs.check_prefix.len + 1));
    try expectEqual(5, commonjs.module_column(1, 5));
    try expectEqual(70, commonjs.module_column(2, 70));
}

//
// Checks has_module_syntax finds import and export declarations and import.meta, but not
// new.target or a module with neither.
//
test "has_module_syntax finds what only an ES module has" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, bool }{
        .{ "import x from \"y\";", true },
        .{ "export const a = 1;", true },
        .{ "export default 1;", true },
        .{ "export * from \"y\";", true },
        .{ "console.log(import.meta.url);", true },
        .{ "function f() { return new.target; }", false },
        .{ "const a = require(\"y\");", false },
    };
    for (cases) |case| {
        var parsed: fixture.ParsedModule = undefined;
        try fixture.parse_source(gpa, case[0], &parsed);
        defer fixture.deinit_parsed(gpa, &parsed);
        try expectEqual(case[1], commonjs.has_module_syntax(&parsed.tree));
    }
}

//
// Checks add_export keeps each name once and leaves out those every wrapped module exports.
//
test "add_export leaves out default and module.exports" {
    const gpa = std.testing.allocator;
    var analysis: commonjs.Analysis = .empty;
    defer commonjs.free_analysis(gpa, &analysis);
    for ([_][]const u8{ "a", "default", "b", "module.exports", "a" }) |name| {
        try commonjs.add_export(gpa, &analysis, name);
    }
    try expect_strings(&.{ "a", "b" }, analysis.export_names.items);
}

//
// Checks analyse_tree records each `require("...")` with a string literal once, and the place of
// the first import.meta.
//
test "analyse_tree finds requires and import.meta" {
    const gpa = std.testing.allocator;
    var analysis: commonjs.Analysis = undefined;
    try analyse(gpa,
        \\const a = require("./a.js");
        \\const b = require("./b.js"), again = require("./a.js");
        \\require();
        \\other("./c.js");
        \\console.log(import.meta);
    , &analysis);
    defer commonjs.free_analysis(gpa, &analysis);
    try expect_strings(&.{ "./a.js", "./b.js" }, analysis.require_specifiers.items);
    try expectEqual(5, analysis.import_meta_location.?.line);
    const checked = try commonjs.check_source(gpa, "exports.a = require(\"x\"); module.exports = { b };");
    defer gpa.free(checked);
    var parsed: fixture.ParsedModule = undefined;
    try fixture.parse_source(gpa, checked, &parsed);
    defer fixture.deinit_parsed(gpa, &parsed);
    try std.testing.checkAllAllocationFailures(gpa, __analyse_fails, .{&parsed.tree});
}

fn __analyse_fails(gpa: Allocator, tree: *const syntax_tree.Tree) !void {
    var analysis: commonjs.Analysis = .empty;
    defer commonjs.free_analysis(gpa, &analysis);
    try commonjs.analyse_tree(gpa, tree, &analysis);
}

//
// Checks required_specifiers finds the string literal of each require call once, in an ES
// module that makes its require with createRequire.
//
test "required_specifiers finds the requires of an ES module" {
    const gpa = std.testing.allocator;
    var parsed: fixture.ParsedModule = undefined;
    try fixture.parse_source(gpa,
        \\import { createRequire } from "node:module";
        \\const require = createRequire(import.meta.url);
        \\require("./a.cjs"); require("./b.json"); require("./a.cjs"); require();
    , &parsed);
    defer fixture.deinit_parsed(gpa, &parsed);
    var specifiers: std.ArrayList([]u8) = .empty;
    defer {
        for (specifiers.items) |specifier| {
            gpa.free(specifier);
        }
        specifiers.deinit(gpa);
    }
    try commonjs.required_specifiers(gpa, &parsed.tree, &specifiers);
    try expect_strings(&.{ "./a.cjs", "./b.json" }, specifiers.items);
}

//
// Checks a `require(name)` or `getBuiltinModule(name)` with a name worked out as the program
// runs brings in every built-in module that is not internal, once each, after what a literal
// names, in an ES module's createRequire and in a CommonJS module, as node can load any of them.
//
test "a require or getBuiltinModule of a computed name brings in every built-in module" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "require(\"./a.cjs\"); require(name); require(\"node:fs\");\n",
        "require(\"./a.cjs\"); process.getBuiltinModule(\"node:\" + name);\n",
    };
    var builtin_count: usize = 0;
    for (node_modules.modules) |node_module| {
        if (!node_module.is_internal) builtin_count += 1;
    }
    for (sources) |source| {
        var parsed: fixture.ParsedModule = undefined;
        try fixture.parse_source(gpa, source, &parsed);
        defer fixture.deinit_parsed(gpa, &parsed);
        var specifiers: std.ArrayList([]u8) = .empty;
        defer {
            for (specifiers.items) |specifier| gpa.free(specifier);
            specifiers.deinit(gpa);
        }
        try commonjs.required_specifiers(gpa, &parsed.tree, &specifiers);
        try expectEqual(1 + builtin_count, specifiers.items.len);
        try expectEqualStrings("./a.cjs", specifiers.items[0]);
        var analysis: commonjs.Analysis = .empty;
        defer commonjs.free_analysis(gpa, &analysis);
        try commonjs.analyse_tree(gpa, &parsed.tree, &analysis);
        try expectEqual(1 + builtin_count, analysis.require_specifiers.items.len);
        var has_fs = false;
        var has_internal = false;
        for (analysis.require_specifiers.items) |specifier| {
            if (std.mem.eql(u8, specifier, "node:fs")) has_fs = true;
            if (std.mem.startsWith(u8, specifier, "node:internal/")) has_internal = true;
        }
        try expect(has_fs);
        try expect(!has_internal);
    }
}

//
// Checks wrapper_source writes the ES module for a CommonJS module: the loader with a case for
// each require, the module's text in Node.js's function with its hashbang a comment, and an
// export for each name found.
//
test "wrapper_source writes the ES module for a CommonJS module" {
    const gpa = std.testing.allocator;
    var analysis: commonjs.Analysis = .empty;
    defer commonjs.free_analysis(gpa, &analysis);
    try commonjs.__add_unique(gpa, &analysis.require_specifiers, "./a.js");
    try commonjs.add_export(gpa, &analysis, "x");
    try commonjs.add_export(gpa, &analysis, "default");
    try commonjs.add_export(gpa, &analysis, "module.exports");
    try commonjs.add_export(gpa, &analysis, "x");

    const wrapped = try commonjs.wrapper_source(gpa, "#!node\nexports.x = require(\"./a.js\");", &analysis);
    defer gpa.free(wrapped);
    try expectEqualStrings(
        "import __jsn_loader from \"node:internal/commonjs\"; const __jsn_module = " ++
            "__jsn_loader(import.meta, (__jsn_specifier) => { switch (__jsn_specifier) { " ++
            "case \"./a.js\": return import.require(\"./a.js\"); } return -2; }, " ++
            commonjs.factory_prefix ++ "//node\nexports.x = require(\"./a.js\");" ++
            "\n});\n" ++
            "const __jsn_exports = __jsn_loader.finish(__jsn_module);\n" ++
            "export { __jsn_exports as default, __jsn_exports as \"module.exports\" };\n" ++
            "const __jsn_export_0 = __jsn_loader.named(__jsn_exports, \"x\"); " ++
            "export { __jsn_export_0 as \"x\" };\n",
        wrapped,
    );

    var empty: commonjs.Analysis = .empty;
    const plain = try commonjs.wrapper_source(gpa, "1", &empty);
    defer gpa.free(plain);
    try expect(std.mem.indexOf(u8, plain, "=> { return -2; }, function") != null);
    try std.testing.checkAllAllocationFailures(gpa, __wrapper_fails, .{&analysis});
}

fn __wrapper_fails(gpa: Allocator, analysis: *const commonjs.Analysis) !void {
    const wrapped = try commonjs.wrapper_source(gpa, "1", analysis);
    gpa.free(wrapped);
}

//
// Checks wrapper_head and wrapper_tail are what wrapper_source writes before and after the
// module's text, and esm_require_head what esm_require_source writes before it, so a module the
// compiler streams from its file compiles as the same source.
//
test "wrapper_head, wrapper_tail and esm_require_head frame a module's text" {
    const gpa = std.testing.allocator;
    var analysis: commonjs.Analysis = .empty;
    defer commonjs.free_analysis(gpa, &analysis);
    try commonjs.__add_unique(gpa, &analysis.require_specifiers, "./a.js");
    try commonjs.add_export(gpa, &analysis, "x");

    const whole = try commonjs.wrapper_source(gpa, "body", &analysis);
    defer gpa.free(whole);
    const head = try commonjs.wrapper_head(gpa, &analysis);
    defer gpa.free(head);
    const tail = try commonjs.wrapper_tail(gpa, &analysis);
    defer gpa.free(tail);
    try expect(std.mem.startsWith(u8, whole, head));
    try expect(std.mem.endsWith(u8, whole, tail));
    try expectEqualStrings("body", whole[head.len .. whole.len - tail.len]);

    var a = "./a.cjs".*;
    const specifiers = [_][]u8{&a};
    const esm_whole = try commonjs.esm_require_source(gpa, "body", &specifiers, &specifiers);
    defer gpa.free(esm_whole);
    const esm_head = try commonjs.esm_require_head(gpa, &specifiers, &specifiers);
    defer gpa.free(esm_head);
    try expectEqualStrings(esm_whole[0 .. esm_whole.len - "body".len], esm_head);

    try std.testing.checkAllAllocationFailures(gpa, __frame_fails, .{ &analysis, @as([]const []u8, &specifiers) });
}

fn __frame_fails(gpa: Allocator, analysis: *const commonjs.Analysis, specifiers: []const []u8) !void {
    const head = try commonjs.wrapper_head(gpa, analysis);
    defer gpa.free(head);
    const tail = try commonjs.wrapper_tail(gpa, analysis);
    defer gpa.free(tail);
    const esm_head = try commonjs.esm_require_head(gpa, specifiers, specifiers);
    gpa.free(esm_head);
}

//
// Checks esm_require_source puts the require table of an ES module before its text, on the same
// line, with its hashbang a comment, and writes no switch when the module requires nothing.
//
test "esm_require_source registers the requires of an ES module" {
    const gpa = std.testing.allocator;
    var a = "./a.cjs".*;
    const specifiers = [_][]u8{&a};
    const source = try commonjs.esm_require_source(gpa, "#!node\nrequire(\"./a.cjs\");", &specifiers, &.{});
    defer gpa.free(source);
    try expectEqualStrings(
        "import { registerRequires as __jsn_register_requires, registerWorkers as " ++
            "__jsn_register_workers } from \"node:internal/commonjs\"; " ++
            "__jsn_register_requires(import.meta, (__jsn_specifier) => { switch (__jsn_specifier) { " ++
            "case \"./a.cjs\": return import.require(\"./a.cjs\"); } return -2; }); " ++
            "//node\nrequire(\"./a.cjs\");",
        source,
    );

    const empty = try commonjs.esm_require_source(gpa, "1", &.{}, &.{});
    defer gpa.free(empty);
    try expect(std.mem.endsWith(u8, empty, "(__jsn_specifier) => { return -2; }); 1"));
    try std.testing.checkAllAllocationFailures(gpa, __esm_require_fails, .{@as([]const []u8, &specifiers)});
}

fn __esm_require_fails(gpa: Allocator, specifiers: []const []u8) !void {
    const source = try commonjs.esm_require_source(gpa, "1", specifiers, specifiers);
    gpa.free(source);
}

//
// Checks is_loader_import finds the loader's specifier where wrapper_source and
// esm_require_source put it, and nowhere else.
//
test "is_loader_import finds the loader's specifier in the source the compiler writes" {
    const gpa = std.testing.allocator;
    var empty: commonjs.Analysis = .empty;
    const wrapped = try commonjs.wrapper_source(gpa, "1", &empty);
    defer gpa.free(wrapped);
    const esm = try commonjs.esm_require_source(gpa, "1", &.{}, &.{});
    defer gpa.free(esm);
    for ([_][]const u8{ wrapped, esm }) |source| {
        const column = std.mem.indexOf(u8, source, "\"node:internal/commonjs\"").? + 1;
        try expect(commonjs.is_loader_import(.{ .line = 1, .column = column }));
        try expect(!commonjs.is_loader_import(.{ .line = 2, .column = column }));
    }
    try expect(!commonjs.is_loader_import(.{ .line = 1, .column = 1 }));
    try expect(!commonjs.is_loader_import(.{ .line = 1, .column = 200 }));
}

//
// Checks write_string_literal escapes quotes, backslashes, line ends, control characters and
// U+2028 and U+2029, and keeps other text as it is.
//
test "write_string_literal escapes what a string literal cannot hold" {
    var buffer: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try commonjs.write_string_literal(&writer, "a\"\\\n\r\x01\x7f\u{2028}\u{2029}\u{2027}é");
    try expectEqualStrings("\"a\\\"\\\\\\n\\r\\x01\\x7f\\u2028\\u2029\u{2027}é\"", writer.buffered());
}

//
// Checks esm_require_source writes the worker table after the require table, each specifier
// with the module index a require of it names.
//
test "esm_require_source registers the workers of an ES module" {
    const gpa = std.testing.allocator;
    var w = "./w.js".*;
    var v = "./v.js".*;
    const workers = [_][]u8{ &w, &v };
    const source = try commonjs.esm_require_source(gpa, "1", &.{}, &workers);
    defer gpa.free(source);
    try expect(std.mem.endsWith(
        u8,
        source,
        "__jsn_register_workers(import.meta, [\"./w.js\", import.require(\"./w.js\"), " ++
            "\"./v.js\", import.require(\"./v.js\")]); 1",
    ));
}

//
// Checks wrapper_source registers a CommonJS module's workers through the loader before it
// makes the module.
//
test "wrapper_source registers the workers of a CommonJS module" {
    const gpa = std.testing.allocator;
    var analysis: commonjs.Analysis = .empty;
    defer commonjs.free_analysis(gpa, &analysis);
    try commonjs.__add_unique(gpa, &analysis.worker_specifiers, "./w.js");
    const source = try commonjs.wrapper_source(gpa, "1", &analysis);
    defer gpa.free(source);
    try expect(std.mem.indexOf(
        u8,
        source,
        "; __jsn_loader.registerWorkers(import.meta, [\"./w.js\", import.require(\"./w.js\")]); " ++
            "const __jsn_module",
    ) != null);
}

//
// Checks worker_specifiers finds the filename of each `new Worker(...)` the compiler can read:
// a path literal, a `new URL` of a literal against import.meta.url, with `./` before a bare
// name, and a member such as `threads.Worker`, each once, and skips the rest.
//
test "worker_specifiers finds the workers a module starts" {
    const gpa = std.testing.allocator;
    const source =
        \\import * as threads from "node:worker_threads";
        \\new Worker("./a.js");
        \\new Worker("./a.js");
        \\new threads.Worker(new URL("b.js", import.meta.url));
        \\new Worker(new URL("../c.js", import.meta.url));
        \\new Worker(new URL("https://x/d.js", import.meta.url));
        \\new Worker("e.js");
        \\new Worker(name);
        \\new Worker(new URL("./f.js", base));
        \\new Other("./g.js");
        \\new Worker;
    ;
    var parsed: fixture.ParsedModule = undefined;
    try fixture.parse_source(gpa, source, &parsed);
    defer fixture.deinit_parsed(gpa, &parsed);
    var specifiers: std.ArrayList([]u8) = .empty;
    defer {
        for (specifiers.items) |specifier| {
            gpa.free(specifier);
        }
        specifiers.deinit(gpa);
    }
    try commonjs.worker_specifiers(gpa, &parsed.tree, &specifiers);
    try expect_strings(&.{ "./a.js", "./b.js", "../c.js" }, specifiers.items);
}

//
// Checks resolves_names finds each use that needs node's resolver when the program runs, and none in
// what the compiler can read.
//
test "resolves_names finds what may name a module as the program runs" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, bool, bool }{
        // The source, whether it is CommonJS, and whether it resolves names.
        .{ "require('./a')", true, false },
        .{ "exports.a = module.exports; module.id; require.main === module.main; require.cache", true, false },
        .{ "typeof require === 'function' && typeof module === 'object'", true, false },
        .{ "require(name)", true, true },
        .{ "require('./a', require)", true, true },
        .{ "require.resolve('./a')", true, true },
        .{ "const r = require; r('a')", true, true },
        .{ "module.require('a')", true, true },
        .{ "f(module)", true, true },
        .{ "require('module').createRequire('/a')", true, true },
        .{ "require('module')['createRequire']('/a')", true, true },
        .{ "import('./a')", true, false },
        .{ "import(`./a`)", true, true },
        .{ "import('./a').then(a => a.b)", false, false },
        .{ "import(name)", false, true },
        .{ "import.meta.url + import.meta.dirname + import.meta.filename + import.meta.main", false, false },
        .{ "import.meta.resolve('a')", false, true },
        .{ "f(import.meta)", false, true },
        .{ "import.meta[name]", false, true },
        .{ "require(name); module.require", false, false },
        .{ "import { findPackageJSON as find } from 'node:module'", false, true },
        .{ "new.target", true, false },
    };
    for (cases) |case| {
        const source = if (case[1]) try commonjs.check_source(gpa, case[0]) else try gpa.dupe(u8, case[0]);
        defer gpa.free(source);
        var parsed: fixture.ParsedModule = undefined;
        try fixture.parse_source(gpa, source, &parsed);
        defer fixture.deinit_parsed(gpa, &parsed);
        expectEqual(case[2], commonjs.resolves_names(&parsed.tree, case[1])) catch |err| {
            std.debug.print("in {s}\n", .{case[0]});
            return err;
        };
    }
}
