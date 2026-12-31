//
// Tests lower-expressions.zig: object literals with accessors, computed keys, templates,
// optional chains, ??, typeof of a global, void and delete, each lowered as a whole program.
//

const std = @import("std");
const fixture_module = @import("lower-fixture.test.zig");
const lower_expressions = @import("lower-expressions.zig");

const expect_calls_in_order = fixture_module.expect_calls_in_order;
const expect_no_call = fixture_module.expect_no_call;
const check_allocation_failures = fixture_module.check_allocation_failures;

test "an object literal defines accessors, a computed template key and a method with super" {
    try expect_calls_in_order(
        "const o = { get v() { return 1; }, set v(x) {}, [`k${1}`]: o?.v ?? 2," ++
            " m() { return super.m; } };\n",
        &.{
            "jsn_object_create",        "jsn_define_accessor",   "jsn_define_accessor",
            "jsn_to_string",            "jsn_add",               "jsn_to_property_key",
            "jsn_throw_uninitialized",  "jsn_get_property",      "jsn_define_data_property",
            "jsn_define_data_property", "jsn_function_home_object", "jsn_get_super_property",
        },
    );
}

test "typeof of an unbound name reads the global without throwing, and delete removes a property" {
    const source = "let s = typeof x === 'undefined' ? void 0 : delete o.p;\n";
    try expect_calls_in_order(
        source,
        &.{ "jsn_typeof_global", "jsn_strict_equal", "jsn_get_global", "jsn_delete_property" },
    );
}

test "console.log of something other than one constant string makes an ordinary call" {
    try expect_calls_in_order("console.log(\"a\", \"b\");\n", &.{ "jsn_get_global", "jsn_call" });
    try expect_no_call("console.log(\"a\", \"b\");\n", "jsn_console_log_string");
    try expect_no_call("let console = 1;\nconsole.log(\"a\");\n", "jsn_console_log_string");
}

test "literals: bigint, booleans, null, a regular expression and the constant globals" {
    const source = "let b = 10n; let t = true; let f = false; let n = null; let r = /a+b/gi;\n" ++
        "let u = undefined, nan = NaN, inf = Infinity;\nconsole.log(b, t, f, n, r, u, nan, inf);\n";
    try expect_calls_in_order(source, &.{"jsn_regexp_create"});
    try check_allocation_failures(source);
}

test "numeric literals in hex, octal, binary, with separators and past 64 bits" {
    const source = "console.log(0x1F, 0o17, 0b1_01, 1_000.5, 0xFFFFFFFFFFFFFFFFFFFF, 0b0, " ++
        "0x1FFFFFFFFFFFFFFFF1, 0O7, 0XaB, 0B1);\n";
    try check_allocation_failures(source);
}

test "a tagged template passes a template object, with an undefined cooked string" {
    const source = "function tag(s, ...v) { return s; " ++
        "}\nconsole.log(tag`a${1}b${2}\\unicode`);\n" ++
        "const o = { t: tag };\no.t`x`;\n";
    try expect_calls_in_order(source, &.{ "jsn_template_object", "jsn_template_object" });
    try check_allocation_failures(source);
}

test "class expressions, comma expressions and anonymous function names" {
    const source = "let C = class {}; let D = (0, class {}); let g = () => 1; let N = class " ++
        "Named {};\n" ++
        "let s = (1, 2, 3);\nconsole.log(C, D, g, N, s);\n";
    try check_allocation_failures(source);
}

test "import.meta, new.target and dynamic import with and without options" {
    const source = "console.log(import.meta);\nfunction F() { return new.target; }\n" ++
        "let s = \"./x.js\";\nimport(\"./y.js\");\nimport(\"./z.js\", { with: {} " ++
        "});\nimport(s);\nF();\n";
    try expect_calls_in_order(source, &.{ "jsn_import_meta", "jsn_dynamic_import" });
    try check_allocation_failures(source);
}

//
// Checks written_import_type reads a type written as a string among plain entries, and gives null
// for options that only running the program tells.
//
test "written_import_type reads a type the program writes out" {
    const gpa = std.testing.allocator;
    const Case = struct { options: []const u8, expected: ?[]const u8 };
    const cases = [_]Case{
        .{ .options = "{ with: { type: 'json' } }", .expected = "json" },
        .{ .options = "{ 'with': { mode: 1, 2: 3, 'type': 'a', type: 'b' } }", .expected = "b" },
        .{ .options = "{ with: {} }", .expected = null },
        .{ .options = "{}", .expected = null },
        .{ .options = "options", .expected = null },
        .{ .options = "{ with: { type: kind } }", .expected = null },
        .{ .options = "{ with: { type: 'json', ...rest } }", .expected = null },
        .{ .options = "{ with: { ['type']: 'json' } }", .expected = null },
        .{ .options = "{ with: { get type() { return 'json' } } }", .expected = null },
        .{ .options = "{ with: { type() {} } }", .expected = null },
    };
    for (cases) |case| {
        const source = try std.fmt.allocPrint(gpa, "import('./x.js', {s});\n", .{case.options});
        defer gpa.free(source);
        var fixture: fixture_module.FunctionFixture = undefined;
        try fixture_module.init_function_fixture(gpa, source, &fixture);
        defer fixture_module.deinit_function_fixture(gpa, &fixture);
        const options = for (fixture.parsed.tree.nodes.items) |node| {
            if (node.data == .import_expression) {
                break node.data.import_expression.options.?;
            }
        } else unreachable;
        const written = lower_expressions.written_import_type(&fixture.function, options);
        try std.testing.expectEqualStrings(case.expected orelse "none", written orelse "none");
    }
}

test "import.source() calls the source phase import functions" {
    const source = "let s = \"./x.js\";\nimport.source(\"./y.js\");\nimport.source(s);\n";
    try expect_calls_in_order(source, &.{
        "jsn_dynamic_import_source",
        "jsn_dynamic_import_source_specifier",
    });
    try check_allocation_failures(source);
}

test "unary operators on a local and typeof of a local" {
    const source = "let x = 1;\nconsole.log(!x, -x, +x, ~x, typeof x, void x);\n";
    try expect_calls_in_order(source, &.{
        "jsn_logical_not", "jsn_negate", "jsn_to_number", "jsn_bitwise_not", "jsn_typeof",
    });
    try check_allocation_failures(source);
}

test "array holes, object literals with __proto__, string keys, spreads and computed keys" {
    const source = "let k = \"c\"; let o = { a: 1 };\n" ++
        "let p = { __proto__: null, \"b\": 2, [k]: 3, 'm'() {}, 4: 5, ...o, get [k]() { return " ++
        "1; } };\n" ++
        "let q = { \"__proto__\": o };\nlet a = [1, , 2, ...[3]];\nconsole.log(p, q, a);\n";
    try expect_calls_in_order(source, &.{"jsn_object_set_prototype"});
    try check_allocation_failures(source);
}

test "conditions with !, && and || jump without building booleans" {
    const source = "let a = 1, b = 2;\nif (!a) console.log(1);\nif (a && b) console.log(2);\n" ++
        "if (a || b) console.log(3);\nwhile (!(a || !b) && a) a--;\nconsole.log(a ? b : 0);\n";
    try check_allocation_failures(source);
}

test "private in, optional calls, spread construction and closures over outer bindings" {
    const source = "class C { #x; static has(o) { return #x in o; } }\nlet f = null;\nf?.();\n" ++
        "f?.a.b();\nlet args = [1];\nnew Array(...args);\n" ++
        "function outer() { let v = 1; return function inner() { return () => v; }; }\n" ++
        "console.log(C.has({}), outer()()());\n";
    try expect_calls_in_order(source, &.{"jsn_private_in"});
    try expect_calls_in_order(source, &.{"jsn_construct_spread"});
    try check_allocation_failures(source);
}

test "console.log only takes the string fast path for console.log with one string" {
    const source = "function foo(s) {}\nconst other = { log: foo }; const a = { b: other };\n" ++
        "foo(\"s\"); console[\"log\"](\"s\"); a.b.log(\"s\"); other.log(\"s\"); " ++
        "console.log?.(\"s\");\n" ++
        "console.log(1); console.log(\"a\", \"b\"); undeclaredObject.log(\"s\");\n";
    try expect_no_call(source, "jsn_console_log_string");
    try check_allocation_failures(source);
}

test "a top-level arrow reads this as undefined, templates join text, and yield has no argument" {
    const source = "const t = () => this;\nlet x = 1;\nconsole.log(`a${x}b${x}`, t());\n" ++
        "function* g() { yield; yield x; }\nconsole.log(g());\n";
    try check_allocation_failures(source);
}

fn expect_literal(text: []const u8, expected: f64) !void {
    const bits = try lower_expressions.numeric_literal_bits(std.testing.allocator, text);
    try std.testing.expectEqual(expected, @as(f64, @bitCast(bits)));
}

test "numeric_literal_bits rounds every radix to the nearest f64, ties to even" {
    try expect_literal("0", 0);
    try expect_literal("1_000.5", 1000.5);
    try expect_literal("1e400", std.math.inf(f64));
    try expect_literal("0x1F", 31);
    try expect_literal("0O17", 15);
    try expect_literal("0b1_01", 5);
    try expect_literal("0x0", 0);
    try expect_literal("0x20000000000001", 9007199254740992.0);
    try expect_literal("0x20000000000003", 9007199254740996.0);
    try expect_literal("0xFFFFFFFFFFFFFFFFFF", 0x1p72);
    try expect_literal("0x800000000000040000", 0x1p71);
    try expect_literal("0x800000000000040001", 0x1p71 + 0x1p19);
}

test "__numeric_literal_bits_radix skips separators and leading zeros" {
    const radix = lower_expressions.__numeric_literal_bits_radix;
    try std.testing.expectEqual(@as(f64, 255), radix("00_ff", 4));
    try std.testing.expectEqual(@as(f64, 8), radix("0_10", 3));
}

test "a top-level await records its location through jsn_module_await, a nested one does not" {
    try expect_calls_in_order(
        "const x = 1;\n  if (x) { await new Promise(() => {}); }\n",
        &.{ "jsn_module_await" },
    );
    try expect_no_call("const f = async () => { await 1; };\n", "jsn_module_await");
    try check_allocation_failures("await 1;\n");
}

//
// Calls append_await_location on `source` at `line` and `column` and checks the text it makes.
//
fn expect_await_location(source: []const u8, line: u64, column: u64, expected: []const u8) !void {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(std.testing.allocator);
    try lower_expressions.append_await_location(
        std.testing.allocator,
        &text,
        source,
        .{ .line = line, .column = column },
    );
    try std.testing.expectEqualStrings(expected, text.items);
}

test "append_await_location gives the line number, the source line and a caret in UTF-16 units" {
    //
    // The caret counts UTF-16 code units as node does: one for a two-byte character and two for a
    // four-byte one. A carriage return before the line feed is not part of the line, and a line
    // the source does not reach prints empty.
    //
    try expect_await_location("await p\n", 1, 1, ":1\nawait p\n^");
    try expect_await_location("a\r\n  x = await p\r\nb", 2, 7, ":2\n  x = await p\n      ^");
    try expect_await_location("é; 😀 = await p", 1, 12, ":1\né; 😀 = await p\n        ^");
    try expect_await_location("", 3, 2, ":3\n\n^");
    try expect_await_location("one\n", 2, 1, ":2\n\n^");
    try std.testing.checkAllAllocationFailures(std.testing.allocator, __append_await_location_fails, .{});
}

//
// Calls append_await_location once with the allocator under test, for checkAllAllocationFailures.
//
fn __append_await_location_fails(gpa: std.mem.Allocator) !void {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try lower_expressions.append_await_location(gpa, &text, "await p", .{ .line = 1, .column = 1 });
}

//
// Lowers `parsed`, which allows the internal syntax, once and checks its module requests: an
// import, then one require for each specifier, shared by both of its `import.require` calls.
//
fn __lower_require_index(gpa: std.mem.Allocator, parsed: *fixture_module.ParsedModule) !void {
    var lowered: fixture_module.LoweredModule = undefined;
    try fixture_module.lower_module.lower_module(gpa, &parsed.tree, parsed.items.items, parsed.source, &lowered);
    defer fixture_module.lower_module.free_lowered_module(gpa, &lowered);
    const requests = lowered.requested_modules;
    try std.testing.expectEqual(3, requests.len);
    try std.testing.expectEqualStrings("./a.js", requests[0].specifier);
    try std.testing.expect(requests[0].is_static and !requests[0].is_require);
    try std.testing.expectEqualStrings("./a.js", requests[1].specifier);
    try std.testing.expect(!requests[1].is_static and requests[1].is_require);
    try std.testing.expectEqualStrings("./b.js", requests[2].specifier);
    try std.testing.expect(requests[2].is_require);
}

test "import.require makes a require request and calls jsn_module_index_number" {
    const gpa = std.testing.allocator;
    const source = "import a from \"./a.js\";\nconst f = (s) => s === 1 ? import.require(\"./a.js\") : " ++
        "import.require(\"./b.js\");\nconsole.log(a, f(1), import.require(\"./a.js\"));\n";
    var parsed: fixture_module.ParsedModule = undefined;
    try fixture_module.parse_source_with(gpa, source, true, &parsed);
    defer fixture_module.deinit_parsed(gpa, &parsed);
    try std.testing.checkAllAllocationFailures(gpa, __lower_require_index, .{&parsed});

    var lowered: fixture_module.LoweredModule = undefined;
    try fixture_module.lower_module.lower_module(gpa, &parsed.tree, parsed.items.items, parsed.source, &lowered);
    defer fixture_module.lower_module.free_lowered_module(gpa, &lowered);
    const calls = try fixture_module.runtime_calls(gpa, &lowered);
    defer gpa.free(calls);
    try std.testing.expect(std.mem.indexOf(u8, calls, "\njsn_module_index_number\n") != null);
}

test "a call of a parenthesized optional chain keeps the member's object as this" {
    const source = "const a = { b() { return this; } };\n(a?.b)();\n(a?.b)?.();\n(a?.[\"b\"])();\n" ++
        "(a?.b.call)(a);\nconst g = () => 1;\n(a?.b ?? g)();\n";
    try expect_calls_in_order(source, &.{ "jsn_get_property", "jsn_call", "jsn_get_property", "jsn_call" });
    try check_allocation_failures(source);
}
