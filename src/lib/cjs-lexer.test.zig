//
// Tests for cjs-lexer.zig. The expected names are what node v26.15.0's
// internalBinding('cjs_lexer').parse gives for the same sources.
//

const std = @import("std");
const cjs_lexer = @import("cjs-lexer.zig");

const gpa = std.testing.allocator;

//
// Checks that a scan of `source` finds `names`, separated by spaces, and `reexports`, written the
// same way.
//
fn expect_exports(source: []const u8, names: []const u8, reexports: []const u8) !void {
    var exports = try cjs_lexer.parse(gpa, source);
    defer cjs_lexer.free_exports(gpa, &exports);
    for ([_][]const []u8{ exports.names.items, exports.reexports.items }, [_][]const u8{ names, reexports }) |found, expected| {
        const joined = try std.mem.join(gpa, " ", found);
        defer gpa.free(joined);
        std.testing.expectEqualStrings(expected, joined) catch |err| {
            std.debug.print("in {s}\n", .{source});
            return err;
        };
    }
}

//
// A source given to the lexer through a reader, over again each time it is opened.
//
const Source = struct {
    text: []const u8,
    reader: std.Io.Reader = undefined,
    open_count: usize = 0,

    fn opener(self: *Source) cjs_lexer.Opener {
        return .{ .context = self, .open = open, .close = close };
    }

    fn open(context: *anyopaque) std.mem.Allocator.Error!?*std.Io.Reader {
        const self: *Source = @ptrCast(@alignCast(context));
        self.open_count += 1;
        self.reader = .fixed(self.text);
        return &self.reader;
    }

    fn close(_: *anyopaque, _: *std.Io.Reader) void {}
};

//
// Checks that a scan of `parts` with a million spaces between them finds
// `names`, holding no more than a part of the source and opening it `open_count` times.
//
fn expect_streamed(parts: []const []const u8, names: []const u8, open_count: usize) !void {
    const gap = try gpa.alloc(u8, 1_000_000);
    defer gpa.free(gap);
    @memset(gap, ' ');
    const text = try std.mem.join(gpa, gap, parts);
    defer gpa.free(text);
    var source: Source = .{ .text = text };
    // Room for the part that grows into its full size, and for the names.
    const memory = try gpa.alloc(u8, 3 * cjs_lexer.text_size_limit);
    defer gpa.free(memory);
    var bounded: std.heap.FixedBufferAllocator = .init(memory);
    var exports = (try cjs_lexer.parse_stream(bounded.allocator(), source.opener(), &.{})).?;
    defer cjs_lexer.free_exports(bounded.allocator(), &exports);
    const joined = try std.mem.join(gpa, " ", exports.names.items);
    defer gpa.free(joined);
    try std.testing.expectEqualStrings(names, joined);
    try std.testing.expectEqual(open_count, source.open_count);
}

test "parse_stream holds only a part of the source" {
    try expect_streamed(&.{ "exports.a = 1;", "exports.b = 2;", "" }, "a b", 1);
    // The token before a `/` or a bracket counts however far back it is.
    try expect_streamed(&.{ "exports.a = 1; x = y", "/ 2; '/'; exports.b = 1" }, "a b", 1);
    try expect_streamed(&.{ "exports.a = 1; () => { return", "/'/ }; exports.b = 1" }, "a b", 1);
    try expect_streamed(&.{ "exports.a = 1; while", "(x) /'/; exports.b = 1" }, "a b", 1);
    try expect_streamed(&.{ "exports.a = 1; a.b instanceof", "", "/'/; exports.b = 1" }, "a b", 1);
    // A form that ends far from where it starts and is not one the scan looks for is read again.
    try expect_streamed(&.{ "exports", "[ x ] = 1; exports.b = 1" }, "b", 2);
}

test "parse_stream reads what the blanks cover as spaces" {
    const text = "exports.a = 1; exports.b = 2; exports.c = 3;";
    var source: Source = .{ .text = text };
    var exports = (try cjs_lexer.parse_stream(gpa, source.opener(), &.{
        .{ .start = 0, .end = 14 },
        .{ .start = 30, .end = 1000 },
    })).?;
    defer cjs_lexer.free_exports(gpa, &exports);
    try std.testing.expectEqual(1, exports.names.items.len);
    try std.testing.expectEqualStrings("b", exports.names.items[0]);
}

test "parse_stream gives null for a source that cannot be read" {
    const Failing = struct {
        fn open(_: *anyopaque) std.mem.Allocator.Error!?*std.Io.Reader {
            return null;
        }

        fn open_ending(context: *anyopaque) std.mem.Allocator.Error!?*std.Io.Reader {
            const reader: *std.Io.Reader = @ptrCast(@alignCast(context));
            reader.* = .failing;
            return reader;
        }

        fn close(_: *anyopaque, _: *std.Io.Reader) void {}
    };
    var reader: std.Io.Reader = .failing;
    for ([_]*const fn (*anyopaque) std.mem.Allocator.Error!?*std.Io.Reader{ Failing.open, Failing.open_ending }) |open| {
        const found = try cjs_lexer.parse_stream(gpa, .{ .context = &reader, .open = open, .close = Failing.close }, &.{});
        try std.testing.expectEqual(null, found);
    }
}

test "parse finds assignments to exports" {
    try expect_exports("exports.a = 1; module.exports.b = 2; exports . c /* */ = 3; exports['d e'] = 4", "a b c d e", "");
    try expect_exports("exports.a = exports.b = exports.a = 1; exports.c == 1; myexports.d = 1; x.exports.e = 1", "a b c", "");
    try expect_exports("exports['x\\u{61}\\x62\\n'] = 1; exports[\"\\ud83d\\ude00\"] = 2; exports[\"\\ud83d\"] = 3", "xab\n \u{1F600}", "");
    try expect_exports("#!/usr/bin/env node\nexports.a = 1", "a", "");
    try expect_exports("#!", "", "");
    try expect_exports("", "", "");
}

test "parse finds the names of an object literal" {
    try expect_exports(
        "module.exports = { a, b: c, 'd': e, ...require('./spread'), f: require('./f'), get g() { return 1 }, h }",
        "a b d f",
        "./spread ./f",
    );
    try expect_exports("module.exports = { a, b: function () {}, c }", "a b", "");
    try expect_exports("module.exports = { a, 1: 2, c }", "a", "");
    try expect_exports("module.exports = { a, ...rest, b }", "a b", "");
}

test "parse finds modules exported again" {
    try expect_exports("module.exports = require('./x'); module.exports = require('./y')", "", "./y");
    try expect_exports("__exportStar(require('./c'), exports); __export(require(\"d\")); tslib_1.__exportStar(require('./e'), exports)", "", "./c d ./e");
    // The loops Babel and TypeScript write.
    try expect_exports(
        \\var _a = require("./a.js");
        \\Object.keys(_a).forEach(function (key) {
        \\  if (key === "default" || key === "__esModule") return;
        \\  if (key in exports && exports[key] === _a[key]) return;
        \\  Object.defineProperty(exports, key, { enumerable: true, get: function () { return _a[key]; } });
        \\});
        \\const b = require('./b');
        \\Object.keys(b).forEach(function (k) { if (k !== 'default' && !exports.hasOwnProperty(k)) exports[k] = b[k] });
        \\var _i = _interopRequireWildcard(require("./i"));
        \\Object.keys(_i).forEach(function (key) {
        \\  if (key === "default" || key === "__esModule") return;
        \\  if (Object.prototype.hasOwnProperty.call(_exportNames, key)) return;
        \\  exports[key] = _i[key];
        \\});
        \\let u = require("./u"); Object.keys(u).forEach(function (k) { other[k] = u[k] });
    , "", "./a.js ./b ./i");
}

test "parse finds Object.defineProperty on exports" {
    try expect_exports(
        \\Object.defineProperty(exports, "__esModule", { value: true });
        \\Object.defineProperty(exports, "a", { enumerable: true, get: function () { return b.a; } });
        \\Object.defineProperty(exports, "c", { enumerable: true, get: function get() { return c; }, });
        \\Object.defineProperty(module.exports, "d", { get() { return b['d'] } });
        \\Object.defineProperty(exports, "e", { get: () => b.e });
        \\Object.defineProperty(exports, "f", { enumerable: false, value: 1 });
        \\Object.defineProperty(other, "g", { value: 1 });
    , "__esModule a c d", "");
}

test "parse passes over strings, comments, regular expressions and templates" {
    try expect_exports("// exports.a = 1\n/* exports.b = 1 */ 'exports.c = 1'; exports.d = `${ { a: '}' } } exports.e = 1`", "d", "");
    try expect_exports("x = a / exports.b; exports.c = /[/]\"exports.d = 1/; if (x) /exports.e = 1/.test(y); exports.f = 1", "c f", "");
    try expect_exports("class A {} /exports.a = 1/; exports.b = 1; x++ / 2; exports.c = 1", "b c", "");
}

test "parse finds nothing in a source with an error or module syntax" {
    for ([_][]const u8{
        "exports.a = 1; {",
        "exports.a = 1; )",
        "exports.a = 1; }",
        "exports.a = '",
        "exports.a = `",
        "exports.a = `${",
        "exports.a = /[",
        "exports.a = 1; import.meta",
        "exports.a = 1; import x from 'y'",
        "exports.a = 1; export const b = 1",
        "exports.a = '\n'",
    }) |source| {
        try expect_exports(source, "", "");
    }
    try expect_exports("exports.a = 1; import('x'); import.metaData; exportsThing", "a", "");
}

//
// Scans a source with every form, for a check of each allocation failing.
//
fn parse_once(allocator: std.mem.Allocator) !void {
    var exports = try cjs_lexer.parse(allocator, "exports['a\\x62'] = `${1}`; module.exports = { c, ...require('./d') }; (function () { }())");
    cjs_lexer.free_exports(allocator, &exports);
    var source: Source = .{ .text = "exports['a\\x62'] = `${1}`; module.exports = { c, ...require('./d') }" };
    var streamed = (try cjs_lexer.parse_stream(allocator, source.opener(), &.{})).?;
    cjs_lexer.free_exports(allocator, &streamed);
}

test "parse frees everything when memory runs out" {
    try std.testing.checkAllAllocationFailures(gpa, parse_once, .{});
}
