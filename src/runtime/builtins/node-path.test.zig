//
// Tests node-path.zig: the win32 and posix half objects with their functions in
// node's order and with node's names and lengths, every function over ordinary and
// odd inputs such as empty strings, repeated separators, .. above the root, UNC
// paths, drive letters and reserved device names, the ERR_INVALID_ARG_TYPE errors
// with their messages, matchesGlob patterns, and the reads of sibling functions from
// a half object at call time, against a full runtime.
//

const std = @import("std");
const builtin = @import("builtin");
const node_path = @import("node-path.zig");
const array = @import("../array.zig");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns a string value for WTF-8 text, so a test can write a character past
// Latin-1 in the text itself.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_wtf8(rt, bytes);
}

//
// Returns a number value.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Checks that `value` is a string with the WTF-8 text `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals(rt, value, text(rt, expected)));
}

//
// Checks that `value` is a string with the code units `expected`.
//
fn expect_units(rt: *Runtime, value: Value, expected: []const u16) !void {
    try testing.expect(value_module.is_string(value));
    const wanted = string.string_from_utf16(rt, expected);
    try testing.expect(string.equals(rt, value, wanted));
}

//
// Makes the win32 and posix halves the way evaluate_path does.
//
fn make_objects(rt: *Runtime) !node_path.PathObjects {
    return node_path.create_path_objects(rt);
}

//
// Calls function `name` of `half` with `arguments`, failing the test when the call
// throws.
//
fn call_named(
    rt: *Runtime,
    half: Value,
    name: []const u8,
    arguments: []const Value,
) !Value {
    const target = try property(rt, half, name);
    return function.call(rt, target, half, arguments);
}

//
// Checks that calling function `name` of `half` with the string arguments `given`
// gives the text `expected`.
//
fn expect_call_text(
    rt: *Runtime,
    half: Value,
    name: []const u8,
    given: []const []const u8,
    expected: []const u8,
) !void {
    var arguments: [8]Value = undefined;
    try testing.expect(given.len <= arguments.len);
    for (given, 0..) |item, position| {
        arguments[position] = text(rt, item);
    }
    const result = try call_named(rt, half, name, arguments[0..given.len]);
    try expect_text(rt, result, expected);
}

//
// Checks that calling function `name` of `half` with the string arguments `given`
// gives the boolean `expected`.
//
fn expect_call_boolean(
    rt: *Runtime,
    half: Value,
    name: []const u8,
    given: []const []const u8,
    expected: bool,
) !void {
    var arguments: [8]Value = undefined;
    try testing.expect(given.len <= arguments.len);
    for (given, 0..) |item, position| {
        arguments[position] = text(rt, item);
    }
    const result = try call_named(rt, half, name, arguments[0..given.len]);
    try testing.expectEqual(value_module.from_boolean(expected), result);
}

//
// Checks that the own enumerable string keys of `target`, in Object.keys order, are
// `expected`.
//
fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{target});
    const length = try property(rt, keys, "length");
    try testing.expectEqual(
        @as(f64, @floatFromInt(expected.len)),
        try conversions.to_number(rt, length),
    );
    for (expected, 0..) |name, index| {
        const key = try object.get_property(rt, keys, object.index_key(@intCast(index)));
        try expect_text(rt, key, name);
    }
}

//
// Checks that property `name` of `target` is the text `expected`.
//
fn expect_entry(rt: *Runtime, target: Value, name: []const u8, expected: []const u8) !void {
    try expect_text(rt, try property(rt, target, name), expected);
}

//
// Makes a plain object holding the named values, enumerable as an object literal
// makes them.
//
fn make_object(
    rt: *Runtime,
    pairs: []const struct {
        name: []const u8,
        value: Value,
    },
) Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        const attributes = property_table.attribute.default_data;
        node_shared.define_data(rt, made, pair.name, pair.value, attributes);
    }
    return made;
}

//
// Checks that calling function `name` of `half` with `arguments` throws a TypeError
// with code ERR_INVALID_ARG_TYPE and the message `expected`, and that its stack starts
// with the error name and message as a TypeError made in JavaScript starts.
//
fn expect_invalid_argument(
    rt: *Runtime,
    half: Value,
    name: []const u8,
    arguments: []const Value,
    expected: []const u8,
) !void {
    const target = try property(rt, half, name);
    const outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, target, half, arguments),
    );
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const thrown = outcome.thrown;
    try expect_entry(rt, thrown, "code", "ERR_INVALID_ARG_TYPE");
    try expect_entry(rt, thrown, "message", expected);
    const stack = try property(rt, thrown, "stack");
    const header = try std.fmt.allocPrint(
        testing.allocator,
        "TypeError: {s}",
        .{expected},
    );
    defer testing.allocator.free(header);
    try testing.expect(value_module.is_string(stack));
    const stack_units = try node_path.units_of_value(rt, stack);
    defer runtime_state.system_allocator(rt).free(stack_units);
    const header_units = try node_path.units_of_value(rt, text(rt, header));
    defer runtime_state.system_allocator(rt).free(header_units);
    try testing.expect(stack_units.len >= header_units.len);
    try testing.expect(node_path.units_equal(
        stack_units[0..header_units.len],
        header_units,
    ));
}

test "the halves hold their functions in node's order with node's names" {
    //
    // Each half is a plain object whose own keys are resolve, normalize, isAbsolute,
    // join, relative, toNamespacedPath, dirname, basename, extname, format, parse,
    // matchesGlob, sep, delimiter, win32 and posix in that order, each writable,
    // enumerable and configurable, with no _makeLong. The functions carry their names
    // and lengths, are not constructible and have no prototype, as methods of an
    // object literal are. Each half points at both halves, sep and delimiter are the
    // half's own, and the default half is the one for the platform.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const names = [_][]const u8{
        "resolve",        "normalize", "isAbsolute", "join",
        "relative",       "toNamespacedPath", "dirname", "basename",
        "extname",        "format",    "parse",      "matchesGlob",
        "sep",            "delimiter", "win32",      "posix",
    };
    const lengths = [_]f64{ 0, 1, 1, 0, 2, 1, 1, 2, 1, 1, 1, 2 };
    const halves = [_]Value{ objects.win32, objects.posix };
    for (halves) |half| {
        const prototype = try object.get_prototype_of(rt, half);
        const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
        try testing.expectEqual(object_prototype, prototype);
        try expect_keys(rt, half, &names);
        try testing.expectEqual(
            undefined_value,
            try property(rt, half, "_makeLong"),
        );
        for (names, 0..) |name, position| {
            var descriptor: object.PropertyDescriptor = .{};
            const key = define.key_of(rt, name);
            const found = try object.get_own_property(rt, half, key, &descriptor);
            try testing.expect(found);
            const field = object.descriptor_field;
            const wanted = field.writable | field.enumerable | field.configurable;
            try testing.expectEqual(wanted, descriptor.fields & wanted);
            if (position < lengths.len) {
                const target = descriptor.value;
                try testing.expect(object.is_callable(target));
                try testing.expect(!object.is_constructor(target));
                try expect_text(rt, try property(rt, target, "name"), name);
                const held_length = try property(rt, target, "length");
                try testing.expectEqual(
                    lengths[position],
                    try conversions.to_number(rt, held_length),
                );
                try testing.expectEqual(
                    undefined_value,
                    try property(rt, target, "prototype"),
                );
            }
        }
        try testing.expectEqual(objects.win32, try property(rt, half, "win32"));
        try testing.expectEqual(objects.posix, try property(rt, half, "posix"));
    }
    try expect_entry(rt, objects.win32, "sep", "\\");
    try expect_entry(rt, objects.win32, "delimiter", ";");
    try expect_entry(rt, objects.posix, "sep", "/");
    try expect_entry(rt, objects.posix, "delimiter", ":");
    const platform_half = node_path.default_half(rt, objects);
    if (node_path.is_windows_platform(rt)) {
        try testing.expectEqual(objects.win32, platform_half);
    } else {
        try testing.expectEqual(objects.posix, platform_half);
    }
    const normalize = try property(rt, objects.posix, "normalize");
    const normalized = try function.call(
        rt,
        normalize,
        number(42),
        &.{text(rt, "a//b")},
    );
    try expect_text(rt, normalized, "a/b");
    const outcome = test_runtime.outcome_of(
        rt,
        function.construct(rt, normalize, &.{text(rt, "a")}, normalize),
    );
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
}

test "posix normalize, isAbsolute, dirname and extname give node's results" {
    //
    // Normalizing resolves . and .. segments, keeps a trailing slash and a leading
    // slash, and gives a dot for an empty relative result. dirname keeps a root and
    // gives two slashes for a name under a double slash. extname gives the last dot
    // of the last part, with a hidden file and two dots having none.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const posix = objects.posix;
    const normalize_cases = [_][2][]const u8{
        .{ "", "." },
        .{ ".", "." },
        .{ "./", "./" },
        .{ "/", "/" },
        .{ "//", "/" },
        .{ "/a//b/../c/", "/a/c/" },
        .{ "a/b/../../c", "c" },
        .{ "a/../..", ".." },
        .{ "../a/./b", "../a/b" },
        .{ "../../a", "../../a" },
        .{ "/..", "/" },
        .{ "/../..", "/" },
        .{ "a/b/", "a/b/" },
        .{ "a//b///c", "a/b/c" },
        .{ ".hidden/file", ".hidden/file" },
        .{ "a/.hidden/../b", "a/b" },
        .{ "..a/../b", "b" },
        .{ "a/..b/../c", "a/c" },
        .{ "foo/bar//baz/asdf/quux/..", "foo/bar/baz/asdf" },
        .{ "a/b/c/../../..", "." },
        .{ "a/b/c/../../../", "./" },
    };
    for (normalize_cases) |case| {
        try expect_call_text(rt, posix, "normalize", &.{case[0]}, case[1]);
    }
    const absolute_cases = [_]struct {
        input: []const u8,
        expected: bool,
    }{
        .{
            .input = "/x",
            .expected = true,
        },
        .{
            .input = "//x",
            .expected = true,
        },
        .{
            .input = "x/y",
            .expected = false,
        },
        .{
            .input = "",
            .expected = false,
        },
        .{
            .input = ".",
            .expected = false,
        },
        .{
            .input = "\\x",
            .expected = false,
        },
    };
    for (absolute_cases) |case| {
        try expect_call_boolean(rt, posix, "isAbsolute", &.{case.input}, case.expected);
    }
    const dirname_cases = [_][2][]const u8{
        .{ "/x/y/z", "/x/y" },
        .{ "/x", "/" },
        .{ "/", "/" },
        .{ "//", "/" },
        .{ "//x", "//" },
        .{ "//x/y", "//x" },
        .{ "x", "." },
        .{ "", "." },
        .{ "a/b/", "a" },
        .{ "/a/b//", "/a" },
        .{ "a//b", "a/" },
        .{ ".hidden/file", ".hidden" },
    };
    for (dirname_cases) |case| {
        try expect_call_text(rt, posix, "dirname", &.{case[0]}, case[1]);
    }
    const extname_cases = [_][2][]const u8{
        .{ "file.tar.gz", ".gz" },
        .{ ".bashrc", "" },
        .{ "a.", "." },
        .{ "a..", "." },
        .{ "/a.b/c", "" },
        .{ "..", "" },
        .{ ".", "" },
        .{ "x/.y.z", ".z" },
        .{ "", "" },
        .{ "file", "" },
        .{ "/x/y.js/", ".js" },
        .{ "..file", ".file" },
        .{ "...", "." },
    };
    for (extname_cases) |case| {
        try expect_call_text(rt, posix, "extname", &.{case[0]}, case[1]);
    }
}

test "win32 normalize, isAbsolute, dirname and extname give node's results" {
    //
    // Normalizing keeps drives, UNC shares and device roots, turns forward slashes
    // to backslashes in the tail, and prefixes a dot and backslash where the result
    // could be read as a device path, reserved names included. dirname keeps a UNC
    // root whole, and extname skips a drive prefix.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const win32 = objects.win32;
    const normalize_cases = [_][2][]const u8{
        .{ "", "." },
        .{ ".", "." },
        .{ "/", "\\" },
        .{ "\\", "\\" },
        .{ "C:\\x\\..\\y\\", "C:\\y\\" },
        .{ "C:", "C:." },
        .{ "C:\\", "C:\\" },
        .{ "c:/a//b", "c:\\a\\b" },
        .{ "\\\\server\\share", "\\\\server\\share\\" },
        .{ "\\\\server\\share\\a\\..", "\\\\server\\share\\" },
        .{ "\\\\server\\share\\a\\b", "\\\\server\\share\\a\\b" },
        .{ "a\\b\\..\\..\\..", ".." },
        .{ "CON:x", ".\\CON:x" },
        .{ "CON", "CON" },
        .{ "CONx", ".\\CONx" },
        .{ "con:foo", ".\\con:foo" },
        .{ "\\\\?\\COM1:", "\\\\?\\COM1:\\" },
        .{ "\\\\.\\PHYSICALDRIVE0", "\\\\.\\PHYSICALDRIVE0" },
        .{ "a:b", "a:b" },
        .{ "a:/b", "a:\\b" },
        .{ "../a:b", "..\\a:b" },
        .{ "C:relative\\..\\x", "C:x" },
        .{ "\\a\\b\\..\\c", "\\a\\c" },
        .{ "//server/share/x", "\\\\server\\share\\x" },
        .{ "a/b/c", "a\\b\\c" },
        .{ "COM¹:x", ".\\COM¹:x" },
        .{ "lpt9:foo", ".\\lpt9:foo" },
        .{ "x:y/z", "x:y\\z" },
    };
    for (normalize_cases) |case| {
        try expect_call_text(rt, win32, "normalize", &.{case[0]}, case[1]);
    }
    const absolute_cases = [_]struct {
        input: []const u8,
        expected: bool,
    }{
        .{
            .input = "C:\\x",
            .expected = true,
        },
        .{
            .input = "C:/x",
            .expected = true,
        },
        .{
            .input = "C:x",
            .expected = false,
        },
        .{
            .input = "\\x",
            .expected = true,
        },
        .{
            .input = "//a",
            .expected = true,
        },
        .{
            .input = "",
            .expected = false,
        },
        .{
            .input = "x",
            .expected = false,
        },
    };
    for (absolute_cases) |case| {
        try expect_call_boolean(rt, win32, "isAbsolute", &.{case.input}, case.expected);
    }
    const dirname_cases = [_][2][]const u8{
        .{ "C:\\x\\y.js", "C:\\x" },
        .{ "C:", "C:" },
        .{ "C:\\", "C:\\" },
        .{ "C:x\\y", "C:x" },
        .{ "\\\\s\\sh\\a", "\\\\s\\sh\\" },
        .{ "\\\\server\\share", "\\\\server\\share" },
        .{ "a/b\\c", "a/b" },
        .{ "x", "." },
        .{ "", "." },
        .{ "\\x", "\\" },
        .{ "/", "/" },
    };
    for (dirname_cases) |case| {
        try expect_call_text(rt, win32, "dirname", &.{case[0]}, case[1]);
    }
    const extname_cases = [_][2][]const u8{
        .{ "C:\\x\\y.js", ".js" },
        .{ "C:file.txt", ".txt" },
        .{ "C:.hidden", "" },
        .{ "a\\b.c\\d", "" },
        .{ "file.tar.gz", ".gz" },
        .{ "..", "" },
        .{ "", "" },
    };
    for (extname_cases) |case| {
        try expect_call_text(rt, win32, "extname", &.{case[0]}, case[1]);
    }
}

test "basename gives the last part, with a suffix cut off when it matches" {
    //
    // The last part ignores trailing separators, a matching suffix is cut, a suffix
    // that is the whole path gives the empty string, and a drive prefix on win32 is
    // not part of the name.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const posix_cases = [_][3][]const u8{
        .{ "/x/y/file.tar.gz", "", "file.tar.gz" },
        .{ "/x/y/file.tar.gz", ".gz", "file.tar" },
        .{ "/x/y/", "", "y" },
        .{ "file.js", "file.js", "" },
        .{ "a.b", ".b", "a" },
        .{ "a.b", ".c", "a.b" },
        .{ "/", "", "" },
        .{ "", "", "" },
        .{ "a/b/c.txt", ".txt", "c" },
        .{ "a/b/c.txt/", ".txt", "c" },
        .{ "a/b/c.txt", "c.txt", "c.txt" },
        .{ ".hidden", "", ".hidden" },
    };
    for (posix_cases) |case| {
        if (case[1].len == 0) {
            try expect_call_text(rt, objects.posix, "basename", &.{case[0]}, case[2]);
        } else {
            try expect_call_text(
                rt,
                objects.posix,
                "basename",
                &.{ case[0], case[1] },
                case[2],
            );
        }
    }
    const win32_cases = [_][3][]const u8{
        .{ "C:\\x\\y.js", ".js", "y" },
        .{ "C:\\x\\y.js", "", "y.js" },
        .{ "C:file.txt", "", "file.txt" },
        .{ "C:", "", "" },
        .{ "\\\\server\\share\\file", "", "file" },
        .{ "a/b\\c.txt", ".txt", "c" },
        .{ "C:\\", "", "" },
    };
    for (win32_cases) |case| {
        if (case[1].len == 0) {
            try expect_call_text(rt, objects.win32, "basename", &.{case[0]}, case[2]);
        } else {
            try expect_call_text(
                rt,
                objects.win32,
                "basename",
                &.{ case[0], case[1] },
                case[2],
            );
        }
    }
    const with_undefined = try call_named(
        rt,
        objects.posix,
        "basename",
        &.{ text(rt, "a/b.txt"), undefined_value },
    );
    try expect_text(rt, with_undefined, "b.txt");
    const extra = try call_named(
        rt,
        objects.posix,
        "basename",
        &.{ text(rt, "a/b.txt"), text(rt, ".txt"), number(1) },
    );
    try expect_text(rt, extra, "b");
}

test "join joins and normalizes, keeping a clear UNC start on win32" {
    //
    // Joining skips empty arguments, gives a dot when none hold anything, and
    // normalizes the joined path. On win32 a first argument starting with exactly
    // two separators and a name starts a UNC path, other leading separators collapse
    // to one, and a reserved device part skips normalization.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const posix = objects.posix;
    try expect_call_text(rt, posix, "join", &.{ "/a/b", "../c", "./d.txt" }, "/a/c/d.txt");
    try expect_call_text(rt, posix, "join", &.{ "a", "", "b" }, "a/b");
    try expect_call_text(rt, posix, "join", &.{}, ".");
    try expect_call_text(rt, posix, "join", &.{ "", "" }, ".");
    try expect_call_text(rt, posix, "join", &.{ "/", "..", ".." }, "/");
    try expect_call_text(rt, posix, "join", &.{ "a/", "/b/", "c//" }, "a/b/c/");
    try expect_call_text(rt, posix, "join", &.{"a"}, "a");
    const win32 = objects.win32;
    try expect_call_text(rt, win32, "join", &.{ "C:\\a", "..", "b", "c.txt" }, "C:\\b\\c.txt");
    try expect_call_text(
        rt,
        win32,
        "join",
        &.{ "//server", "share", "x" },
        "\\\\server\\share\\x",
    );
    try expect_call_text(rt, win32, "join", &.{ "a", "/b" }, "a\\b");
    try expect_call_text(rt, win32, "join", &.{ "", "" }, ".");
    try expect_call_text(rt, win32, "join", &.{ "\\\\", "a" }, "\\a");
    try expect_call_text(rt, win32, "join", &.{ "///a", "b" }, "\\a\\b");
    try expect_call_text(rt, win32, "join", &.{ "/a", "b" }, "\\a\\b");
    try expect_call_text(rt, win32, "join", &.{ "CON:", "foo" }, "CON:\\foo");
    try expect_call_text(rt, win32, "join", &.{ "a", "CON:foo/bar" }, "a\\CON:foo\\bar");
    try expect_call_text(rt, win32, "join", &.{}, ".");
}

test "resolve resolves from the last argument, with the current directory last" {
    //
    // Resolving stops at an absolute argument, so arguments before it are not even
    // validated, and what the arguments leave relative is resolved against the
    // current directory. On win32 a drive or UNC root completes the path, and a
    // path on another drive is passed over.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const posix = objects.posix;
    try expect_call_text(rt, posix, "resolve", &.{ "/root", "a", "../b" }, "/root/b");
    try expect_call_text(rt, posix, "resolve", &.{ "/a", "/b", "c" }, "/b/c");
    try expect_call_text(rt, posix, "resolve", &.{ "/a/b", "../../c" }, "/c");
    try expect_call_text(rt, posix, "resolve", &.{ "", "/x" }, "/x");
    const skipped = try call_named(
        rt,
        posix,
        "resolve",
        &.{ number(123), text(rt, "/foo") },
    );
    try expect_text(rt, skipped, "/foo");
    const cwd = try node_path.current_directory_value(rt);
    const resolved_empty = try call_named(rt, posix, "resolve", &.{});
    const resolved_dot = try call_named(rt, posix, "resolve", &.{text(rt, ".")});
    const resolved_blank = try call_named(rt, posix, "resolve", &.{text(rt, "")});
    if (node_path.is_windows_platform(rt)) {
        const expected = try node_path.posix_current_directory(rt);
        try testing.expect(string.equals(rt, expected, resolved_empty));
    } else {
        try testing.expect(string.equals(rt, cwd, resolved_empty));
        try testing.expect(string.equals(rt, cwd, resolved_dot));
        try testing.expect(string.equals(rt, cwd, resolved_blank));
        const cwd_units = try node_path.units_of_value(rt, cwd);
        defer runtime_state.system_allocator(rt).free(cwd_units);
        var built: node_path.UnitList = .empty;
        defer built.deinit(runtime_state.system_allocator(rt));
        try node_path.append_units(rt, &built, cwd_units);
        if (cwd_units.len > 1) {
            try node_path.append_unit(rt, &built, '/');
        }
        try node_path.append_ascii(rt, &built, "a/b");
        const expected = try node_path.value_of_list(rt, &built);
        const resolved_relative = try call_named(
            rt,
            posix,
            "resolve",
            &.{ text(rt, "a"), text(rt, "b") },
        );
        try testing.expect(string.equals(rt, expected, resolved_relative));
    }
    const win32 = objects.win32;
    try expect_call_text(
        rt,
        win32,
        "resolve",
        &.{ "C:\\a", "b", "..\\c" },
        "C:\\a\\c",
    );
    try expect_call_text(
        rt,
        win32,
        "resolve",
        &.{ "C:\\a", "D:\\b", "c" },
        "D:\\b\\c",
    );
    try expect_call_text(
        rt,
        win32,
        "resolve",
        &.{ "\\\\server\\share\\a", "..\\b" },
        "\\\\server\\share\\b",
    );
    try expect_call_text(rt, win32, "resolve", &.{"C:\\"}, "C:\\");
    try expect_call_text(
        rt,
        win32,
        "resolve",
        &.{ "\\\\s\\sh\\a", "C:\\b" },
        "C:\\b",
    );
    const skipped_win32 = try call_named(
        rt,
        win32,
        "resolve",
        &.{ number(123), text(rt, "C:\\foo") },
    );
    try expect_text(rt, skipped_win32, "C:\\foo");
    const win32_cwd = try call_named(rt, win32, "resolve", &.{});
    const cwd_units = try node_path.units_of_value(rt, cwd);
    defer runtime_state.system_allocator(rt).free(cwd_units);
    var expected_units: node_path.UnitList = .empty;
    defer expected_units.deinit(runtime_state.system_allocator(rt));
    for (cwd_units) |unit| {
        var written = unit;
        if (!node_path.is_windows_platform(rt) and unit == '/') {
            written = '\\';
        }
        try node_path.append_unit(rt, &expected_units, written);
    }
    const expected_win32 = try node_path.value_of_list(rt, &expected_units);
    try testing.expect(string.equals(rt, expected_win32, win32_cwd));
}

test "relative gives the path from one resolved path to the other" {
    //
    // The relative path climbs with .. segments to the common part and down the
    // rest, gives the empty string for equal paths, the destination itself across
    // drives on win32, and compares win32 paths without regard to case, including
    // where lower-casing changes a length.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const posix = objects.posix;
    try expect_call_text(rt, posix, "relative", &.{ "/a/b/c", "/a/d" }, "../../d");
    try expect_call_text(rt, posix, "relative", &.{ "/a", "/a/b/c" }, "b/c");
    try expect_call_text(rt, posix, "relative", &.{ "/a", "/a" }, "");
    try expect_call_text(rt, posix, "relative", &.{ "/a/b", "/" }, "../..");
    try expect_call_text(rt, posix, "relative", &.{ "/", "/x" }, "x");
    try expect_call_text(rt, posix, "relative", &.{ "/ab", "/a" }, "../a");
    try expect_call_text(rt, posix, "relative", &.{ "/a/b", "/a/b" }, "");
    try expect_call_text(rt, posix, "relative", &.{ "/foo/bar", "/foo/bar/baz" }, "baz");
    const win32 = objects.win32;
    try expect_call_text(
        rt,
        win32,
        "relative",
        &.{ "C:\\a\\b\\c", "C:\\a\\d" },
        "..\\..\\d",
    );
    try expect_call_text(rt, win32, "relative", &.{ "C:\\a", "D:\\b" }, "D:\\b");
    try expect_call_text(
        rt,
        win32,
        "relative",
        &.{ "C:\\A\\b", "c:\\a\\B\\x" },
        "x",
    );
    try expect_call_text(rt, win32, "relative", &.{ "C:\\a", "C:\\a" }, "");
    try expect_call_text(rt, win32, "relative", &.{ "C:\\", "C:\\foo" }, "foo");
    try expect_call_text(rt, win32, "relative", &.{ "C:\\foo\\bar", "C:\\" }, "..\\..");
    try expect_call_text(
        rt,
        win32,
        "relative",
        &.{ "\\\\server\\share\\a", "\\\\server\\share\\b" },
        "..\\b",
    );
    try expect_call_text(
        rt,
        win32,
        "relative",
        &.{ "C:\\İ\\a", "C:\\i̇\\b" },
        "..\\b",
    );
    try expect_call_text(
        rt,
        win32,
        "relative",
        &.{ "C:\\İ", "C:\\İ\\x" },
        "x",
    );
}

test "toNamespacedPath gives the long form on win32 and the path on posix" {
    //
    // A drive path and a UNC path gain the long prefix, a path already in long form
    // stays, and a value that is not a non-empty string comes back as it is on both
    // halves.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    try expect_call_text(
        rt,
        objects.win32,
        "toNamespacedPath",
        &.{"C:\\a\\b"},
        "\\\\?\\C:\\a\\b",
    );
    try expect_call_text(
        rt,
        objects.win32,
        "toNamespacedPath",
        &.{"\\\\server\\share\\x"},
        "\\\\?\\UNC\\server\\share\\x",
    );
    try expect_call_text(
        rt,
        objects.win32,
        "toNamespacedPath",
        &.{"\\\\?\\C:\\a"},
        "\\\\?\\C:\\a",
    );
    try expect_call_text(rt, objects.win32, "toNamespacedPath", &.{""}, "");
    try expect_call_text(rt, objects.posix, "toNamespacedPath", &.{"/a/b"}, "/a/b");
    const given_number = number(123);
    const from_posix = try call_named(
        rt,
        objects.posix,
        "toNamespacedPath",
        &.{given_number},
    );
    try testing.expectEqual(given_number, from_posix);
    const from_win32 = try call_named(
        rt,
        objects.win32,
        "toNamespacedPath",
        &.{given_number},
    );
    try testing.expectEqual(given_number, from_win32);
    const from_missing = try call_named(rt, objects.win32, "toNamespacedPath", &.{});
    try testing.expectEqual(undefined_value, from_missing);
}

test "parse splits a path into root, dir, base, ext and name in that order" {
    //
    // The object parse returns holds root, dir, base, ext and name in that order,
    // writable, enumerable and configurable, for absolute, relative, root-only and
    // empty paths on both halves, UNC shares and drives included.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const keys = [_][]const u8{ "root", "dir", "base", "ext", "name" };
    const posix_cases = [_][6][]const u8{
        .{ "/home/u/file.txt", "/", "/home/u", "file.txt", ".txt", "file" },
        .{ "relative/.hidden", "", "relative", ".hidden", "", ".hidden" },
        .{ "/", "/", "/", "", "", "" },
        .{ "", "", "", "", "", "" },
        .{ "file.txt", "", "", "file.txt", ".txt", "file" },
        .{ "/a/b/", "/", "/a", "b", "", "b" },
        .{ "..", "", "", "..", "", ".." },
        .{ "a/b.tar.gz", "", "a", "b.tar.gz", ".gz", "b.tar" },
    };
    for (posix_cases) |case| {
        const parsed = try call_named(rt, objects.posix, "parse", &.{text(rt, case[0])});
        try expect_keys(rt, parsed, &keys);
        for (keys, 0..) |key, position| {
            try expect_entry(rt, parsed, key, case[position + 1]);
        }
    }
    const win32_cases = [_][6][]const u8{
        .{ "C:\\dir\\file.ext", "C:\\", "C:\\dir", "file.ext", ".ext", "file" },
        .{
            "\\\\server\\share\\dir\\f",
            "\\\\server\\share\\",
            "\\\\server\\share\\dir",
            "f",
            "",
            "f",
        },
        .{ "C:", "C:", "C:", "", "", "" },
        .{ "C:\\", "C:\\", "C:\\", "", "", "" },
        .{ "C:file.txt", "C:", "C:", "file.txt", ".txt", "file" },
        .{ "\\", "\\", "\\", "", "", "" },
        .{ "", "", "", "", "", "" },
        .{ "a\\b.txt", "", "a", "b.txt", ".txt", "b" },
    };
    for (win32_cases) |case| {
        const parsed = try call_named(rt, objects.win32, "parse", &.{text(rt, case[0])});
        try expect_keys(rt, parsed, &keys);
        for (keys, 0..) |key, position| {
            try expect_entry(rt, parsed, key, case[position + 1]);
        }
    }
    const parsed = try call_named(rt, objects.posix, "parse", &.{text(rt, "/a/b.txt")});
    for (keys) |key| {
        var descriptor: object.PropertyDescriptor = .{};
        const found = try object.get_own_property(
            rt,
            parsed,
            define.key_of(rt, key),
            &descriptor,
        );
        try testing.expect(found);
        const field = object.descriptor_field;
        const wanted = field.writable | field.enumerable | field.configurable;
        try testing.expectEqual(wanted, descriptor.fields & wanted);
    }
}

test "format builds a path from a path object, reading its properties" {
    //
    // The directory is dir or root, the base is base or name and ext with a dot
    // added to an ext that has none, and the separator goes between them unless the
    // directory is the root. Values that are not strings convert as a template
    // converts them, and a base with no directory comes back as it is.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const posix = objects.posix;
    var given = make_object(rt, &.{
        .{
            .name = "dir",
            .value = text(rt, "/tmp"),
        },
        .{
            .name = "base",
            .value = text(rt, "f.txt"),
        },
    });
    var result = try call_named(rt, posix, "format", &.{given});
    try expect_text(rt, result, "/tmp/f.txt");
    given = make_object(rt, &.{
        .{
            .name = "root",
            .value = text(rt, "/"),
        },
        .{
            .name = "name",
            .value = text(rt, "n"),
        },
        .{
            .name = "ext",
            .value = text(rt, "e"),
        },
    });
    result = try call_named(rt, posix, "format", &.{given});
    try expect_text(rt, result, "/n.e");
    given = make_object(rt, &.{
        .{
            .name = "root",
            .value = text(rt, "/x/"),
        },
        .{
            .name = "dir",
            .value = text(rt, "/x/"),
        },
        .{
            .name = "base",
            .value = text(rt, "y"),
        },
    });
    result = try call_named(rt, posix, "format", &.{given});
    try expect_text(rt, result, "/x/y");
    given = make_object(rt, &.{
        .{
            .name = "name",
            .value = text(rt, "a"),
        },
        .{
            .name = "ext",
            .value = text(rt, ".b"),
        },
    });
    result = try call_named(rt, posix, "format", &.{given});
    try expect_text(rt, result, "a.b");
    given = make_object(rt, &.{});
    result = try call_named(rt, posix, "format", &.{given});
    try expect_text(rt, result, "");
    given = make_object(rt, &.{
        .{
            .name = "dir",
            .value = number(5),
        },
        .{
            .name = "base",
            .value = number(6),
        },
    });
    result = try call_named(rt, posix, "format", &.{given});
    try expect_text(rt, result, "5/6");
    given = make_object(rt, &.{
        .{
            .name = "base",
            .value = number(6),
        },
    });
    result = try call_named(rt, posix, "format", &.{given});
    try testing.expectEqual(number(6), result);
    given = make_object(rt, &.{
        .{
            .name = "name",
            .value = text(rt, "a"),
        },
        .{
            .name = "ext",
            .value = number(5),
        },
    });
    result = try call_named(rt, posix, "format", &.{given});
    try expect_text(rt, result, "a.5");
    const array_given = array.create_array(rt, 0);
    result = try call_named(rt, posix, "format", &.{array_given});
    try expect_text(rt, result, "");
    given = make_object(rt, &.{
        .{
            .name = "dir",
            .value = text(rt, "C:\\tmp"),
        },
        .{
            .name = "base",
            .value = text(rt, "f.txt"),
        },
    });
    result = try call_named(rt, objects.win32, "format", &.{given});
    try expect_text(rt, result, "C:\\tmp\\f.txt");
    given = make_object(rt, &.{
        .{
            .name = "root",
            .value = text(rt, "C:\\"),
        },
        .{
            .name = "name",
            .value = text(rt, "n"),
        },
        .{
            .name = "ext",
            .value = text(rt, "e"),
        },
    });
    result = try call_named(rt, objects.win32, "format", &.{given});
    try expect_text(rt, result, "C:\\n.e");
}

test "matchesGlob matches stars, sets and alternatives within segments" {
    //
    // A star and a question mark stay within one segment, two stars span segments,
    // a bracketed set matches one character of it with an exclamation mark negating
    // it, and a braced list matches any of its parts. On win32 either separator in
    // the pattern matches either in the path.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const posix = objects.posix;
    const posix_cases = [_]struct {
        path: []const u8,
        pattern: []const u8,
        expected: bool,
    }{
        .{
            .path = "/x/y.js",
            .pattern = "/x/*.js",
            .expected = true,
        },
        .{
            .path = "/x/y/z.js",
            .pattern = "/x/*.js",
            .expected = false,
        },
        .{
            .path = "a/b/c.ts",
            .pattern = "a/**/*.ts",
            .expected = true,
        },
        .{
            .path = "a/c.ts",
            .pattern = "a/**/*.ts",
            .expected = true,
        },
        .{
            .path = "a.md",
            .pattern = "*.{md,txt}",
            .expected = true,
        },
        .{
            .path = "a.txt",
            .pattern = "*.{md,txt}",
            .expected = true,
        },
        .{
            .path = "a.js",
            .pattern = "*.{md,txt}",
            .expected = false,
        },
        .{
            .path = "b",
            .pattern = "[abc]",
            .expected = true,
        },
        .{
            .path = "d",
            .pattern = "[!abc]",
            .expected = true,
        },
        .{
            .path = "a",
            .pattern = "[!abc]",
            .expected = false,
        },
        .{
            .path = "ab",
            .pattern = "a?",
            .expected = true,
        },
        .{
            .path = "a/b",
            .pattern = "a?b",
            .expected = false,
        },
        .{
            .path = "a/b/c",
            .pattern = "**",
            .expected = true,
        },
        .{
            .path = "a.b",
            .pattern = "a.b",
            .expected = true,
        },
        .{
            .path = "axb",
            .pattern = "a.b",
            .expected = false,
        },
        .{
            .path = "a[b",
            .pattern = "a[b",
            .expected = true,
        },
        .{
            .path = "a{b",
            .pattern = "a{b",
            .expected = true,
        },
        .{
            .path = "",
            .pattern = "",
            .expected = true,
        },
        .{
            .path = "a",
            .pattern = "",
            .expected = false,
        },
        .{
            .path = "src/x/y.js",
            .pattern = "src/**/y.js",
            .expected = true,
        },
        .{
            .path = "src/y.js",
            .pattern = "src/**/y.js",
            .expected = true,
        },
    };
    for (posix_cases) |case| {
        try expect_call_boolean(
            rt,
            posix,
            "matchesGlob",
            &.{ case.path, case.pattern },
            case.expected,
        );
    }
    const win32 = objects.win32;
    try expect_call_boolean(
        rt,
        win32,
        "matchesGlob",
        &.{ "C:\\x\\y.js", "C:/x/*.js" },
        true,
    );
    try expect_call_boolean(rt, win32, "matchesGlob", &.{ "a\\b", "a/b" }, true);
    try expect_call_boolean(rt, win32, "matchesGlob", &.{ "a/b", "a\\b" }, true);
    try expect_call_boolean(rt, win32, "matchesGlob", &.{ "a\\b\\c", "a\\*" }, false);
    try expect_call_boolean(rt, win32, "matchesGlob", &.{ "a\\b\\c", "a\\**" }, true);
    const target = try property(rt, posix, "matchesGlob");
    const outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, target, posix, &.{ text(rt, "abc"), text(rt, "[z-a]") }),
    );
    try test_runtime.expect_thrown(rt, outcome, "SyntaxError");
    const brace_outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, target, posix, &.{ text(rt, "x"), text(rt, "{[z-a],x}") }),
    );
    try test_runtime.expect_thrown(rt, brace_outcome, "SyntaxError");
}

test "invalid arguments throw ERR_INVALID_ARG_TYPE with node's message" {
    //
    // The message names the argument and describes the value received: its type and
    // text for a primitive, its constructor for an object, its name for a function,
    // and [object Object] for an object with no constructor name. The suffix of
    // basename is validated before its path, and resolve names its arguments
    // paths[index].
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const posix = objects.posix;
    try expect_invalid_argument(
        rt,
        posix,
        "normalize",
        &.{number(123)},
        "The \"path\" argument must be of type string. Received type number (123)",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "normalize",
        &.{value_module.null_value},
        "The \"path\" argument must be of type string. Received null",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "normalize",
        &.{},
        "The \"path\" argument must be of type string. Received undefined",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "parse",
        &.{value_module.true_value},
        "The \"path\" argument must be of type string. Received type boolean (true)",
    );
    const big = bigint.from_integer(rt, 10);
    try expect_invalid_argument(
        rt,
        posix,
        "dirname",
        &.{big},
        "The \"path\" argument must be of type string. Received type bigint (10n)",
    );
    const made_symbol = symbol.create_symbol(rt, text(rt, "x"));
    try expect_invalid_argument(
        rt,
        posix,
        "extname",
        &.{made_symbol},
        "The \"path\" argument must be of type string. Received type symbol (Symbol(x))",
    );
    const ordinary = object.create_plain_object(rt);
    try expect_invalid_argument(
        rt,
        posix,
        "normalize",
        &.{ordinary},
        "The \"path\" argument must be of type string. " ++
            "Received an instance of Object",
    );
    const array_given = array.create_array(rt, 0);
    try expect_invalid_argument(
        rt,
        posix,
        "normalize",
        &.{array_given},
        "The \"path\" argument must be of type string. " ++
            "Received an instance of Array",
    );
    const null_prototype = object.create_object(rt, value_module.null_value);
    try expect_invalid_argument(
        rt,
        posix,
        "normalize",
        &.{null_prototype},
        "The \"path\" argument must be of type string. Received [object Object]",
    );
    const named_function = try property(rt, posix, "normalize");
    try expect_invalid_argument(
        rt,
        posix,
        "dirname",
        &.{named_function},
        "The \"path\" argument must be of type string. Received function normalize",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "format",
        &.{text(rt, "x")},
        "The \"pathObject\" argument must be of type object. " ++
            "Received type string ('x')",
    );
    const long_text = text(rt, "abcdefghijklmnopqrstuvwxyz0123456789");
    try expect_invalid_argument(
        rt,
        posix,
        "format",
        &.{long_text},
        "The \"pathObject\" argument must be of type object. " ++
            "Received type string ('abcdefghijklmnopqrstuvwxy...')",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "format",
        &.{named_function},
        "The \"pathObject\" argument must be of type object. " ++
            "Received function normalize",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "basename",
        &.{ number(1), number(2) },
        "The \"suffix\" argument must be of type string. Received type number (2)",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "join",
        &.{ text(rt, "a"), number(1) },
        "The \"path\" argument must be of type string. Received type number (1)",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "relative",
        &.{ number(1), text(rt, "b") },
        "The \"from\" argument must be of type string. Received type number (1)",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "relative",
        &.{ text(rt, "a"), number(2) },
        "The \"to\" argument must be of type string. Received type number (2)",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "matchesGlob",
        &.{ text(rt, "a"), number(2) },
        "The \"pattern\" argument must be of type string. Received type number (2)",
    );
    try expect_invalid_argument(
        rt,
        posix,
        "resolve",
        &.{ text(rt, "a"), number(2) },
        "The \"paths[1]\" argument must be of type string. Received type number (2)",
    );
    try expect_invalid_argument(
        rt,
        objects.win32,
        "resolve",
        &.{number(2)},
        "The \"paths[0]\" argument must be of type string. Received type number (2)",
    );
}

//
// A normalize standing in for a half's own, recording its this and returning a fixed
// text, so a test sees join read it from the half at call time.
//
fn replaced_normalize_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "this", call.this);
    node_shared.state_set(rt, state, "argument", define.argument(call, 0));
    return text(rt, "replaced");
}

//
// A resolve standing in for a half's own, returning a fixed path, so a test sees
// relative and toNamespacedPath read it from the half at call time.
//
fn replaced_resolve_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "this", call.this);
    const given = define.argument(call, 0);
    if (value_module.is_string(given) and string.equals_latin1(rt, given, "from")) {
        return text(rt, "/base/from");
    }
    return text(rt, "/base/to");
}

test "join, relative and toNamespacedPath read sibling functions at call time" {
    //
    // Replacing a half's normalize changes its join, which calls the replacement
    // with the half as this and the joined path, and replacing its resolve changes
    // its relative and toNamespacedPath, as the JavaScript read those properties.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const recorded = node_shared.make_state(rt);
    const replacement = node_shared.make_plain_function(
        rt,
        replaced_normalize_body,
        "normalize",
        1,
        recorded,
    );
    try object.set_property(
        rt,
        objects.posix,
        define.key_of(rt, "normalize"),
        replacement,
    );
    const joined = try call_named(
        rt,
        objects.posix,
        "join",
        &.{ text(rt, "a"), text(rt, "b") },
    );
    try expect_text(rt, joined, "replaced");
    try testing.expectEqual(
        objects.posix,
        try node_shared.state_get(rt, recorded, "this"),
    );
    try expect_text(rt, try node_shared.state_get(rt, recorded, "argument"), "a/b");
    const resolve_replacement = node_shared.make_plain_function(
        rt,
        replaced_resolve_body,
        "resolve",
        0,
        recorded,
    );
    try object.set_property(
        rt,
        objects.posix,
        define.key_of(rt, "resolve"),
        resolve_replacement,
    );
    const relative = try call_named(
        rt,
        objects.posix,
        "relative",
        &.{ text(rt, "from"), text(rt, "to") },
    );
    try expect_text(rt, relative, "../to");
    try testing.expectEqual(
        objects.posix,
        try node_shared.state_get(rt, recorded, "this"),
    );
    try object.set_property(
        rt,
        objects.win32,
        define.key_of(rt, "resolve"),
        resolve_replacement,
    );
    const namespaced = try call_named(
        rt,
        objects.win32,
        "toNamespacedPath",
        &.{text(rt, "from")},
    );
    try expect_text(rt, namespaced, "/base/from");
}

test "win32.resolve starts from a drive's own current directory" {
    // Windows keeps the directory in a variable such as `=Q:`, which a Linux program can be
    // started with too.
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    var table = [_:null]?[*:0]const u8{"=Q:=Q:\\place\\in"};
    rt.platform.environment = @intFromPtr(&table);
    try expect_call_text(rt, objects.win32, "resolve", &.{"Q:file"}, "Q:\\place\\in\\file");
    try expect_call_text(rt, objects.win32, "resolve", &.{ "Q:\\root", "Q:.." }, "Q:\\");
    // A directory on another drive is no directory of this one.
    table[0] = "=Q:=C:\\place";
    try expect_call_text(rt, objects.win32, "resolve", &.{"Q:file"}, "Q:\\file");
}

test "the helpers give node's values over code units" {
    //
    // normalize_string resolves segments with either separator, the reserved name
    // check upper-cases the part before a colon, the glob source anchors are added
    // by glob_to_regexp, and a lone surrogate in a path stays its unit through
    // normalize, basename and extname.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const objects = try make_objects(rt);
    const gpa = runtime_state.system_allocator(rt);
    const path_units = try node_path.units_of_value(rt, text(rt, "a/b/../c"));
    defer gpa.free(path_units);
    const normalized = try node_path.normalize_string(rt, path_units, true, '/', false);
    defer gpa.free(normalized);
    try testing.expect(node_path.units_equal_ascii(normalized, "a/c"));
    try testing.expect(node_path.is_path_separator('\\'));
    try testing.expect(node_path.is_path_separator('/'));
    try testing.expect(!node_path.is_posix_path_separator('\\'));
    try testing.expect(node_path.is_windows_device_root('q'));
    try testing.expect(!node_path.is_windows_device_root('1'));
    const reserved_units = try node_path.units_of_value(rt, text(rt, "con:foo"));
    defer gpa.free(reserved_units);
    try testing.expect(try node_path.is_windows_reserved_name(rt, reserved_units, 3));
    const ordinary_units = try node_path.units_of_value(rt, text(rt, "conf:foo"));
    defer gpa.free(ordinary_units);
    try testing.expect(!try node_path.is_windows_reserved_name(rt, ordinary_units, 4));
    const pattern_units = try node_path.units_of_value(rt, text(rt, "*.js"));
    defer gpa.free(pattern_units);
    const source = try node_path.glob_regexp_source(rt, pattern_units, false);
    defer gpa.free(source);
    try testing.expect(node_path.units_equal_ascii(source, "[^/]*\\.js"));
    const unc_units = try node_path.units_of_value(rt, text(rt, "\\\\server\\share\\x"));
    defer gpa.free(unc_units);
    const unc = node_path.scan_unc_root(unc_units);
    try testing.expect(unc.matched);
    try testing.expectEqual(@as(usize, 8), unc.server_end);
    try testing.expectEqual(@as(usize, 9), unc.share_start);
    try testing.expectEqual(@as(usize, 14), unc.share_end);
    const described = try node_path.describe_value(rt, number(1.5));
    try expect_text(rt, described, "type number (1.5)");
    const lone = string.string_from_utf16(rt, &.{ 'a', '/', 0xD800, '.', 'j', 's' });
    const lone_normalized = try call_named(rt, objects.posix, "normalize", &.{lone});
    try expect_units(rt, lone_normalized, &.{ 'a', '/', 0xD800, '.', 'j', 's' });
    const lone_base = try call_named(rt, objects.posix, "basename", &.{lone});
    try expect_units(rt, lone_base, &.{ 0xD800, '.', 'j', 's' });
    const lone_ext = try call_named(rt, objects.posix, "extname", &.{lone});
    try expect_text(rt, lone_ext, ".js");
    const upper = try node_path.upper_units(rt, &.{ 'c', 'o', 'm', 0xB9 });
    defer gpa.free(upper);
    try testing.expect(node_path.is_reserved_name_units(upper));
    const lower = try node_path.lower_units(rt, &.{'İ'});
    defer gpa.free(lower);
    try testing.expectEqual(@as(usize, 2), lower.len);
}
