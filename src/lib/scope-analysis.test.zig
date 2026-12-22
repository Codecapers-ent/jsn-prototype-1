//
// Tests scope-analysis.zig. Most tests analyse a short module and compare a summary of every
// scope and binding the analysis made (kind, parent, function, environment size, whether each
// binding is captured, its environment slot and its program cell) with the one ECMA-262's scoping
// rules give. The functions that work on one scope or name at a time are called directly on an
// Analyser set up the way analyse_module sets it up.
//

const std = @import("std");
const scope_analysis = @import("scope-analysis.zig");
const syntax_tree = @import("syntax-tree.zig");
const fixture_module = @import("lower-fixture.test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Allocator = std.mem.Allocator;
const Analysis = scope_analysis.Analysis;
const Analyser = scope_analysis.Analyser;
const NodeIndex = syntax_tree.NodeIndex;
const no_index = scope_analysis.no_index;

//
// A module parsed and analysed.
//
const Analysed = struct {
    parsed: fixture_module.ParsedModule,
    analysis: Analysis,
};

//
// Parses and analyses `source` into `analysed`, which the caller frees with deinit_analysed.
//
fn init_analysed(gpa: Allocator, source: []const u8, analysed: *Analysed) !void {
    try fixture_module.parse_source(gpa, source, &analysed.parsed);
    errdefer fixture_module.deinit_parsed(gpa, &analysed.parsed);
    const items = analysed.parsed.items.items;
    try scope_analysis.analyse_module(gpa, &analysed.parsed.tree, items, &analysed.analysis);
}

//
// As init_analysed, with `body` parsed as non-strict code, the body of a function as the compiler
// wraps a CommonJS module.
//
fn init_analysed_non_strict(gpa: Allocator, body: []const u8, analysed: *Analysed) !void {
    try fixture_module.parse_source_non_strict(gpa, body, &analysed.parsed);
    errdefer fixture_module.deinit_parsed(gpa, &analysed.parsed);
    const items = analysed.parsed.items.items;
    try scope_analysis.analyse_module(gpa, &analysed.parsed.tree, items, &analysed.analysis);
}

//
// Frees what init_analysed made.
//
fn deinit_analysed(gpa: Allocator, analysed: *Analysed) void {
    scope_analysis.deinit_analysis(gpa, &analysed.analysis);
    fixture_module.deinit_parsed(gpa, &analysed.parsed);
}

//
// Returns a summary of `analysis`, owned by the caller: a line per scope (index, kind, parent,
// function, environment size, `arrow` and `closure` when set) and a line per binding (index,
// name, kind, scope, `captured` with its environment slot, its cell).
//
fn summary(gpa: Allocator, analysis: *const Analysis) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (analysis.scopes.items, 0..) |scope, index| {
        try out.print(gpa, "s{d} {s}", .{ index, @tagName(scope.kind) });
        if (scope.parent != no_index) {
            try out.print(gpa, " parent {d}", .{scope.parent});
        }
        try out.print(gpa, " function {d}", .{scope.function});
        if (scope.environment_size > 0) {
            try out.print(gpa, " environment {d}", .{scope.environment_size});
        }
        if (scope.is_arrow) {
            try out.appendSlice(gpa, " arrow");
        }
        if (scope.needs_closure_environment) {
            try out.appendSlice(gpa, " closure");
        }
        try out.append(gpa, '\n');
    }
    for (analysis.bindings.items, 0..) |binding, index| {
        var name = binding.name;
        if (name.len == 0) {
            name = "_";
        }
        const kind = @tagName(binding.kind);
        try out.print(gpa, "b{d} {s} {s} s{d}", .{ index, name, kind, binding.scope });
        if (binding.is_captured) {
            try out.print(gpa, " captured {d}", .{binding.environment_index});
        }
        if (binding.global != no_index) {
            try out.print(gpa, " cell {d}", .{binding.global});
        }
        try out.append(gpa, '\n');
    }
    return out.toOwnedSlice(gpa);
}

//
// Analyses `source` and checks that its summary is `expected`.
//
fn expect_summary(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var analysed: Analysed = undefined;
    try init_analysed(gpa, source, &analysed);
    defer deinit_analysed(gpa, &analysed);
    const text = try summary(gpa, &analysed.analysis);
    defer gpa.free(text);
    try expectEqualStrings(expected, text);
}

//
// Analyses `body` as non-strict code, as init_analysed_non_strict does, and checks that its
// summary is `expected`.
//
fn expect_summary_non_strict(body: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var analysed: Analysed = undefined;
    try init_analysed_non_strict(gpa, body, &analysed);
    defer deinit_analysed(gpa, &analysed);
    const text = try summary(gpa, &analysed.analysis);
    defer gpa.free(text);
    try expectEqualStrings(expected, text);
}

//
// Returns the index of the first binding named `name`.
//
fn binding_named(analysis: *const Analysis, name: []const u8) u32 {
    for (analysis.bindings.items, 0..) |binding, index| {
        if (std.mem.eql(u8, binding.name, name)) {
            return @intCast(index);
        }
    }
    unreachable;
}

//
// An analysis and an Analyser over a parsed module, set up as analyse_module sets them up with
// the module scope open, so a test can call one function of scope-analysis.zig directly.
//
const AnalyserFixture = struct {
    parsed: fixture_module.ParsedModule,
    analysis: Analysis,
    analyser: Analyser,
};

//
// Sets up `fixture` for `source`; the caller frees it with deinit_analyser_fixture.
//
fn init_analyser_fixture(gpa: Allocator, source: []const u8, fixture: *AnalyserFixture) !void {
    try fixture_module.parse_source(gpa, source, &fixture.parsed);
    errdefer fixture_module.deinit_parsed(gpa, &fixture.parsed);
    fixture.analysis = .{
        .scopes = .empty,
        .bindings = .empty,
        .node_map = &.{},
        .with_map = &.{},
        .import_count = 0,
        .global_count = 0,
        .namespace_global = 0,
        .has_top_level_await = false,
    };
    fixture.analysis.node_map = try gpa.alloc(u32, fixture.parsed.tree.nodes.items.len);
    @memset(fixture.analysis.node_map, no_index);
    fixture.analysis.with_map = try gpa.alloc(u32, fixture.parsed.tree.nodes.items.len);
    @memset(fixture.analysis.with_map, no_index);
    fixture.analyser = .{
        .analysis = &fixture.analysis,
        .tree = &fixture.parsed.tree,
        .names = .empty,
        .private_names = .empty,
        .scope = no_index,
    };
    _ = try scope_analysis.open_scope(gpa, &fixture.analyser, .module, no_index);
}

//
// Frees what init_analyser_fixture made.
//
fn deinit_analyser_fixture(gpa: Allocator, fixture: *AnalyserFixture) void {
    fixture.analyser.names.deinit(gpa);
    fixture.analyser.private_names.deinit(gpa);
    scope_analysis.deinit_analysis(gpa, &fixture.analysis);
    fixture_module.deinit_parsed(gpa, &fixture.parsed);
}

//
// Returns the Identifier the first declarator of the declaration that is item `index` declares.
//
fn declared_identifier(fixture: *const AnalyserFixture, index: usize) NodeIndex {
    const tree = &fixture.parsed.tree;
    const node = syntax_tree.node_at(tree, fixture.parsed.items.items[index]);
    const list = node.data.variable_declaration.declarations;
    const declarators = syntax_tree.node_list_items(tree, list);
    return syntax_tree.node_at(tree, declarators[0]).data.variable_declarator.id;
}

test "analyse_module gives imports placeholder cells, then the namespace, then the top level" {
    try expect_summary(
        \\import a, { b as c } from "m";
        \\import * as ns from "n";
        \\let x = 1; var y; function f() {} class K {}
        \\
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1
        \\s2 class parent 0 function 0
        \\s3 class_initializer parent 2 function 3
        \\s4 class_initializer parent 2 function 4
        \\b0 a import_binding s0 cell 0
        \\b1 c import_binding s0 cell 1
        \\b2 ns import_binding s0 cell 2
        \\b3 x let_binding s0 cell 7
        \\b4 f function_declaration s0 cell 6
        \\b5 K class_binding s0 cell 5
        \\b6 y var_binding s0 cell 4
        \\b7 K class_name s2
        \\
    );
}

test "analyse_module frees what it made when an allocation fails" {
    const gpa = std.testing.allocator;
    var parsed: fixture_module.ParsedModule = undefined;
    try fixture_module.parse_source(gpa,
        \\import a from "m";
        \\export default class { #p = 1; static { let q; } [a] = 2; m() { return () => this.#p; } }
        \\function f(x = 1, ...r) { var x; switch (x) { case 1: let y; } for (let i of r) {} }
        \\
    , &parsed);
    defer fixture_module.deinit_parsed(gpa, &parsed);
    try std.testing.checkAllAllocationFailures(gpa, __analyse_once, .{&parsed});
}

//
// Analyses `parsed` once and frees the analysis, for the allocation failure test.
//
fn __analyse_once(gpa: Allocator, parsed: *fixture_module.ParsedModule) !void {
    var analysis: Analysis = undefined;
    try scope_analysis.analyse_module(gpa, &parsed.tree, parsed.items.items, &analysis);
    scope_analysis.deinit_analysis(gpa, &analysis);
}

test "deinit_analysis frees an empty analysis" {
    const gpa = std.testing.allocator;
    var analysed: Analysed = undefined;
    try init_analysed(gpa, " ", &analysed);
    defer fixture_module.deinit_parsed(gpa, &analysed.parsed);
    try expectEqual(@as(usize, 1), analysed.analysis.scopes.items.len);
    scope_analysis.deinit_analysis(gpa, &analysed.analysis);
}

test "__analyse_module_declare numbers the cells of imports, namespace and declarations" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "import d from \"m\";\nlet x;\nvar v;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    try scope_analysis.__analyse_module_declare(gpa, &fixture.analyser, fixture.parsed.items.items);
    const analysis = &fixture.analysis;
    try expectEqual(@as(u32, 1), analysis.import_count);
    try expectEqual(@as(u32, 1), analysis.namespace_global);
    try expectEqual(@as(u32, 4), analysis.global_count);
    try expectEqual(@as(u32, 0), analysis.bindings.items[binding_named(analysis, "d")].global);
    try expectEqual(@as(u32, 3), analysis.bindings.items[binding_named(analysis, "x")].global);
    try expectEqual(@as(u32, 2), analysis.bindings.items[binding_named(analysis, "v")].global);
}

test "__import_specifier_local returns the local name of every kind of import specifier" {
    const gpa = std.testing.allocator;
    var analysed: Analysed = undefined;
    const source = "import d, { e as f } from \"m\";\nimport * as n from \"m\";\n";
    try init_analysed(gpa, source, &analysed);
    defer deinit_analysed(gpa, &analysed);
    const tree = &analysed.parsed.tree;
    const items = analysed.parsed.items.items;
    const first = syntax_tree.node_at(tree, items[0]).data.import_declaration.specifiers;
    const second = syntax_tree.node_at(tree, items[1]).data.import_declaration.specifiers;
    const specifiers = syntax_tree.node_list_items(tree, first);
    const names = [_][]const u8{ "d", "f" };
    for (specifiers, names) |specifier, name| {
        const local = scope_analysis.__import_specifier_local(tree, specifier);
        const identifier = syntax_tree.node_at(tree, local).data.identifier;
        const text = syntax_tree.string_bytes(tree, identifier);
        try expectEqualStrings(name, text);
    }
    const namespace = syntax_tree.node_list_items(tree, second)[0];
    const local = scope_analysis.__import_specifier_local(tree, namespace);
    const text = syntax_tree.string_bytes(tree, syntax_tree.node_at(tree, local).data.identifier);
    try expectEqualStrings("n", text);
}

test "open_scope sets the function of each kind of scope and close_scope restores hidden names" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "let a; let b;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const analyser = &fixture.analyser;
    const outer = try scope_analysis.add_binding(gpa, analyser, "a", .let_binding, 0);
    const function = try scope_analysis.open_scope(gpa, analyser, .function, 0);
    const block = try scope_analysis.open_scope(gpa, analyser, .block, 0);
    try expectEqual(function, fixture.analysis.scopes.items[block].function);
    try expectEqual(function, fixture.analysis.scopes.items[block].parent);
    const inner = try scope_analysis.add_binding(gpa, analyser, "a", .let_binding, 0);
    _ = try scope_analysis.add_binding(gpa, analyser, "b", .let_binding, 0);
    _ = try scope_analysis.add_binding(gpa, analyser, "", .this_value, 0);
    try expectEqual(inner, scope_analysis.lookup_name(analyser, "a"));
    scope_analysis.close_scope(analyser);
    try expectEqual(function, analyser.scope);
    try expectEqual(outer, scope_analysis.lookup_name(analyser, "a"));
    try expectEqual(no_index, scope_analysis.lookup_name(analyser, "b"));
    const static_block = try scope_analysis.open_scope(gpa, analyser, .static_block, 0);
    try expectEqual(static_block, fixture.analysis.scopes.items[static_block].function);
    scope_analysis.close_scope(analyser);
    scope_analysis.close_scope(analyser);
}

test "__close_scope_restore restores private names in their own table" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "1;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const analyser = &fixture.analyser;
    const outer = try scope_analysis.add_binding(gpa, analyser, "p", .private_name, 0);
    _ = try scope_analysis.open_scope(gpa, analyser, .class, 0);
    const inner = try scope_analysis.add_binding(gpa, analyser, "p", .private_name, 0);
    try expectEqual(inner, analyser.private_names.get("p").?);
    try expectEqual(no_index, scope_analysis.lookup_name(analyser, "p"));
    scope_analysis.__close_scope_restore(analyser, &fixture.analysis.bindings.items[inner]);
    try expectEqual(outer, analyser.private_names.get("p").?);
    scope_analysis.__close_scope_restore(analyser, &fixture.analysis.bindings.items[outer]);
    try expectEqual(@as(?u32, null), analyser.private_names.get("p"));
}

test "add_binding links the scope's bindings newest first and hides the outer name" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "1;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const analyser = &fixture.analyser;
    const first = try scope_analysis.add_binding(gpa, analyser, "x", .var_binding, 7);
    const second = try scope_analysis.add_binding(gpa, analyser, "x", .let_binding, 8);
    const record = fixture.analysis.bindings.items[second];
    try expectEqual(first, record.shadowed);
    try expectEqual(first, record.next_in_scope);
    try expectEqual(second, fixture.analysis.scopes.items[0].first_binding);
    try expectEqual(@as(NodeIndex, 8), record.declaration_node);
    try expectEqual(no_index, record.global);
}

test "declare_name shares a var-like binding of the same scope and a function replaces a var" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "var x; var x; let y;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const analyser = &fixture.analyser;
    const first = declared_identifier(&fixture, 0);
    const second = declared_identifier(&fixture, 1);
    const third = declared_identifier(&fixture, 2);
    const x = try scope_analysis.declare_name(gpa, analyser, first, .var_binding);
    const again = try scope_analysis.declare_name(gpa, analyser, second, .function_declaration);
    try expectEqual(x, again);
    const kind = fixture.analysis.bindings.items[x].kind;
    try expectEqual(scope_analysis.BindingKind.function_declaration, kind);
    try expectEqual(x, fixture.analysis.node_map[declared_identifier(&fixture, 1)]);
    const y = try scope_analysis.declare_name(gpa, analyser, third, .let_binding);
    _ = try scope_analysis.open_scope(gpa, analyser, .block, 0);
    const inner = try scope_analysis.declare_name(gpa, analyser, first, .var_binding);
    try expect(inner != x);
    const shadow = try scope_analysis.declare_name(gpa, analyser, third, .var_binding);
    try expect(shadow != y);
    scope_analysis.close_scope(analyser);
}

test "__declare_name_is_var_like accepts var, function, parameter and arguments bindings" {
    try expect(scope_analysis.__declare_name_is_var_like(.var_binding));
    try expect(scope_analysis.__declare_name_is_var_like(.function_declaration));
    try expect(scope_analysis.__declare_name_is_var_like(.parameter));
    try expect(scope_analysis.__declare_name_is_var_like(.arguments_object));
    try expect(!scope_analysis.__declare_name_is_var_like(.let_binding));
    try expect(!scope_analysis.__declare_name_is_var_like(.function_name));
}

test "declare_lexical declares let, const, class and function declarations and the exported ones" {
    try expect_summary(
        \\let a = 1, [b] = [2]; const c = 3; var v;
        \\export let d; export function e() {} export { a as z };
        \\export default function () {}
        \\
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1
        \\s2 function parent 0 function 2
        \\b0 a let_binding s0 cell 7
        \\b1 b let_binding s0 cell 6
        \\b2 c const_binding s0 cell 5
        \\b3 d let_binding s0 cell 4
        \\b4 e function_declaration s0 cell 3
        \\b5 _ function_declaration s0 cell 2
        \\b6 v var_binding s0 cell 1
        \\
    );
}

test "declare_lexical declares `using` and `await using` names as constants" {
    try expect_summary(
        \\using a = null; await using b = null;
        \\
    ,
        \\s0 module function 0
        \\b0 a const_binding s0 cell 2
        \\b1 b const_binding s0 cell 1
        \\
    );
}

test "__declare_lexical_default declares a named declaration by name and anything else hidden" {
    try expect_summary(
        \\export default class C {}
        \\
    ,
        \\s0 module function 0
        \\s1 class parent 0 function 0
        \\s2 class_initializer parent 1 function 2
        \\s3 class_initializer parent 1 function 3
        \\b0 C class_binding s0 cell 1
        \\b1 C class_name s1
        \\
    );
    try expect_summary(
        \\export default function f() {}
        \\
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1
        \\b0 f function_declaration s0 cell 1
        \\
    );
    try expect_summary(
        \\export default class {}
        \\
    ,
        \\s0 module function 0
        \\s1 class parent 0 function 0
        \\s2 class_initializer parent 1 function 2
        \\s3 class_initializer parent 1 function 3
        \\b0 _ default_export s0 cell 1
        \\
    );
    try expect_summary(
        \\export default 1 + 2;
        \\
    ,
        \\s0 module function 0
        \\b0 _ default_export s0 cell 1
        \\
    );
}

test "__declare_lexical_one leaves var declarations and anonymous declarations alone" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "var x; f(); let y;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const items = fixture.parsed.items.items;
    try scope_analysis.__declare_lexical_one(gpa, &fixture.analyser, items[0]);
    try scope_analysis.__declare_lexical_one(gpa, &fixture.analyser, items[1]);
    try expectEqual(@as(usize, 0), fixture.analysis.bindings.items.len);
    try scope_analysis.__declare_lexical_one(gpa, &fixture.analyser, items[2]);
    try expectEqual(items[2], fixture.analysis.bindings.items[0].initialized_after);
}

test "__declare_lexical_set_after marks the bindings added since a point" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "1;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const analyser = &fixture.analyser;
    _ = try scope_analysis.add_binding(gpa, analyser, "a", .let_binding, 0);
    _ = try scope_analysis.add_binding(gpa, analyser, "b", .let_binding, 0);
    scope_analysis.__declare_lexical_set_after(analyser, 1, 5);
    try expectEqual(no_index, fixture.analysis.bindings.items[0].initialized_after);
    try expectEqual(@as(NodeIndex, 5), fixture.analysis.bindings.items[1].initialized_after);
}

test "declare_pattern declares every name of nested patterns, defaults and rests" {
    try expect_summary(
        \\let { a, b: [c, , d = 1, ...e], ...f } = {};
        \\
    ,
        \\s0 module function 0
        \\b0 a let_binding s0 cell 5
        \\b1 c let_binding s0 cell 4
        \\b2 d let_binding s0 cell 3
        \\b3 e let_binding s0 cell 2
        \\b4 f let_binding s0 cell 1
        \\
    );
}

test "declare_var_names finds var declarations in every statement but functions and classes" {
    try expect_summary(
        \\{ var a; } if (1) { var b; } else var c;
        \\for (var d;;) { var e; } for (var f in {}) var g; for (var h of []) var i;
        \\while (0) var j; do var k; while (0); l: var l;
        \\try { var m; } catch { var n; } finally { var o; }
        \\try { var p; } catch (q) {}
        \\switch (0) { case 0: var r; }
        \\export var s;
        \\function w() { var hidden; } if (0) ;
        \\
    ,
        \\s0 module function 0
        \\s1 catch_clause parent 0 function 0
        \\s2 function parent 0 function 2
        \\b0 w function_declaration s0 cell 19
        \\b1 a var_binding s0 cell 18
        \\b2 b var_binding s0 cell 17
        \\b3 c var_binding s0 cell 16
        \\b4 d var_binding s0 cell 15
        \\b5 e var_binding s0 cell 14
        \\b6 f var_binding s0 cell 13
        \\b7 g var_binding s0 cell 12
        \\b8 h var_binding s0 cell 11
        \\b9 i var_binding s0 cell 10
        \\b10 j var_binding s0 cell 9
        \\b11 k var_binding s0 cell 8
        \\b12 l var_binding s0 cell 7
        \\b13 m var_binding s0 cell 6
        \\b14 n var_binding s0 cell 5
        \\b15 o var_binding s0 cell 4
        \\b16 p var_binding s0 cell 3
        \\b17 r var_binding s0 cell 2
        \\b18 s var_binding s0 cell 1
        \\b19 q catch_parameter s1
        \\b20 hidden var_binding s2
        \\
    );
}

test "lookup_name returns the binding a name refers to or no_index" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "1;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const binding = try scope_analysis.add_binding(gpa, &fixture.analyser, "n", .let_binding, 0);
    try expectEqual(binding, scope_analysis.lookup_name(&fixture.analyser, "n"));
    try expectEqual(no_index, scope_analysis.lookup_name(&fixture.analyser, "m"));
}

test "use_binding captures a binding of an outer function and marks each function between" {
    try expect_summary(
        \\let cell = 1;
        \\function outer() { let x = 1; let own = 2; own; cell;
        \\  function middle() { return function inner() { return x; }; } }
        \\
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1 environment 1
        \\s2 function parent 1 function 2 closure
        \\s3 function parent 2 function 3 closure
        \\b0 cell let_binding s0 cell 2
        \\b1 outer function_declaration s0 cell 1
        \\b2 x let_binding s1 captured 0
        \\b3 own let_binding s1
        \\b4 middle function_declaration s1
        \\b5 inner function_name s3
        \\
    );
}

test "this_function_scope skips arrow functions" {
    try expect_summary(
        \\function f() { return () => () => this; }
        \\() => this;
        \\
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1 environment 1
        \\s2 function parent 1 function 2 arrow closure
        \\s3 function parent 2 function 3 arrow closure
        \\s4 function parent 0 function 4 arrow
        \\b0 f function_declaration s0 cell 1
        \\b1 _ this_value s1 captured 0
        \\
    );
}

test "function_value_binding adds a hidden binding once per kind" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "1;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const analyser = &fixture.analyser;
    const function = try scope_analysis.open_scope(gpa, analyser, .function, 0);
    _ = try scope_analysis.add_binding(gpa, analyser, "p", .parameter, 0);
    _ = try scope_analysis.open_scope(gpa, analyser, .block, 0);
    const this = try scope_analysis.function_value_binding(gpa, analyser, function, .this_value);
    const again = try scope_analysis.function_value_binding(gpa, analyser, function, .this_value);
    const target = try scope_analysis.function_value_binding(gpa, analyser, function, .new_target);
    try expectEqual(this, again);
    try expect(target != this);
    try expectEqual(function, fixture.analysis.bindings.items[this].scope);
    try expectEqual(@as(u32, 2), analyser.scope);
    scope_analysis.close_scope(analyser);
    scope_analysis.close_scope(analyser);
}

test "use_function_value keeps this, new.target, super and the function for arrows only" {
    try expect_summary(
        \\class A extends Object { constructor() { const f = () => super(); f(); }
        \\  m() { return () => super.m + new.target; } n() { return this; } }
        \\() => this;
        \\
    ,
        \\s0 module function 0
        \\s1 class parent 0 function 0
        \\s2 class_initializer parent 1 function 2
        \\s3 class_initializer parent 1 function 3
        \\s4 function parent 1 function 4 environment 3
        \\s5 function parent 4 function 5 arrow closure
        \\s6 function parent 1 function 6 environment 3
        \\s7 function parent 6 function 7 arrow closure
        \\s8 function parent 1 function 8
        \\s9 function parent 0 function 9 arrow
        \\b0 A class_binding s0 cell 1
        \\b1 A class_name s1
        \\b2 f const_binding s4
        \\b3 _ this_value s4 captured 0
        \\b4 _ new_target s4 captured 1
        \\b5 _ active_function s4 captured 2
        \\b6 _ this_value s6 captured 0
        \\b7 _ home_object s6 captured 1
        \\b8 _ new_target s6 captured 2
        \\
    );
}

test "resolve_reference resolves names, arguments of a function and leaves globals" {
    try expect_summary(
        \\let a; a; missing;
        \\function f() { return () => arguments; }
        \\function g() { arguments; () => arguments; }
        \\arguments;
        \\
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1 environment 1
        \\s2 function parent 1 function 2 arrow closure
        \\s3 function parent 0 function 3 environment 1
        \\s4 function parent 3 function 4 arrow closure
        \\b0 a let_binding s0 cell 3
        \\b1 f function_declaration s0 cell 2
        \\b2 g function_declaration s0 cell 1
        \\b3 _ arguments_object s1 captured 0
        \\b4 _ arguments_object s3 captured 0
        \\
    );
}

test "resolve_reference gives each function its own arguments object, past an outer binding" {
    try expect_summary_non_strict(
        \\function t() { var arguments; return function () { return arguments; }; }
        \\var arguments; function u() { return arguments; }
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1
        \\s2 function parent 1 function 2
        \\s3 function parent 2 function 3
        \\s4 function parent 1 function 4
        \\b0 arguments arguments_object s1
        \\b1 t function_declaration s1
        \\b2 u function_declaration s1
        \\b3 arguments arguments_object s2
        \\b4 _ arguments_object s3
        \\b5 _ arguments_object s4
        \\
    );
}

test "declare_name makes `var arguments` the function's arguments object" {
    try expect_summary_non_strict(
        \\function f() { return arguments; var arguments = 1; }
        \\function g(arguments) { var arguments; }
        \\function h() { var arguments; function arguments() {} }
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1
        \\s2 function parent 1 function 2
        \\s3 function parent 1 function 3
        \\s4 function parent 1 function 4
        \\s5 function parent 4 function 5
        \\b0 f function_declaration s1
        \\b1 g function_declaration s1
        \\b2 h function_declaration s1
        \\b3 arguments arguments_object s2
        \\b4 arguments parameter s3
        \\b5 arguments function_declaration s4
        \\
    );
}

test "a with statement opens a scope whose object binding a closure in it captures" {
    try expect_summary_non_strict(
        \\var o; with (o) { let a; (function () { return a + b; }); }
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1
        \\s2 with parent 1 function 1 environment 1
        \\s3 block parent 2 function 1 environment 1
        \\s4 function parent 3 function 4 closure
        \\b0 o var_binding s1
        \\b1 _ with_object s2 captured 0
        \\b2 a let_binding s3 captured 0
        \\
    );
}

test "resolve_reference notes the innermost with scope a name crosses, and none for an inner name" {
    const gpa = std.testing.allocator;
    var analysed: Analysed = undefined;
    try init_analysed_non_strict(gpa, "var o, p; with (o) with (p) { let a; a; b; var c = 1; }", &analysed);
    defer deinit_analysed(gpa, &analysed);
    const analysis = &analysed.analysis;
    const tree = &analysed.parsed.tree;
    var crossing: std.ArrayList(u8) = .empty;
    defer crossing.deinit(gpa);
    for (tree.nodes.items, 0..) |node, index| {
        if (node.data != .identifier or analysis.with_map[index] == no_index) {
            continue;
        }
        const inner = analysis.with_map[index];
        const outer = scope_analysis.next_with(analysis, inner, no_index);
        try crossing.print(gpa, "{s} s{d} s{d}\n", .{
            syntax_tree.string_bytes(tree, node.data.identifier),
            inner,
            outer,
        });
    }
    // `p` stands in the outer `with` statement's body, so it crosses that one only; `b` and
    // `c` cross both, innermost first; `a` is declared inside both.
    try std.testing.expectEqualStrings("p s2 s4294967295\nb s3 s2\nc s3 s2\n", crossing.items);
}

test "resolve_private_name resolves a declared name and leaves an unknown one" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    const source = "class C { #p; m() { this.#p; } }\n(class { #q; });\n";
    try init_analyser_fixture(gpa, source, &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    try scope_analysis.analyse_node(gpa, &fixture.analyser, fixture.parsed.items.items[0]);
    var resolved: u32 = 0;
    var unknown: NodeIndex = 0;
    for (fixture.parsed.tree.nodes.items, 0..) |node, index| {
        if (node.data == .private_identifier and fixture.analysis.node_map[index] != no_index) {
            resolved += 1;
        }
        if (node.data == .private_identifier and fixture.analysis.node_map[index] == no_index) {
            unknown = @intCast(index);
        }
    }
    try expectEqual(@as(u32, 2), resolved);
    scope_analysis.resolve_private_name(&fixture.analyser, unknown);
    try expectEqual(no_index, fixture.analysis.node_map[unknown]);
    try expect(fixture.analysis.bindings.items[binding_named(&fixture.analysis, "p")].is_captured);
}

test "analyse_node walks every kind of expression" {
    try expect_summary(
        \\let a, b, o = {};
        \\function f() {
        \\  return [a, , ...b], (a, b), { a, b: a, [a]: b, ...o }, `x${a}y${b}`, a`t${b}`,
        \\    o.p, o[a], o?.p, new a(b), import.meta, import(a, b), import(a), a++, -b,
        \\    a + b, a && b, a ? b : o, a = b, [a = 1, { b } = o] = o, 1n, "s", null, true,
        \\    /r/, () => new.target, () => arguments;
        \\}
        \\function* g() { yield; yield a; }
        \\async function h() { await a; for await (const x of b) {} }
        \\
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1 environment 2
        \\s2 function parent 1 function 2 arrow closure
        \\s3 function parent 1 function 3 arrow closure
        \\s4 function parent 0 function 4
        \\s5 function parent 0 function 5
        \\s6 for_head parent 5 function 5
        \\b0 a let_binding s0 cell 6
        \\b1 b let_binding s0 cell 5
        \\b2 o let_binding s0 cell 4
        \\b3 f function_declaration s0 cell 3
        \\b4 g function_declaration s0 cell 2
        \\b5 h function_declaration s0 cell 1
        \\b6 _ new_target s1 captured 0
        \\b7 _ arguments_object s1 captured 1
        \\b8 x const_binding s6
        \\
    );
}

test "analyse_node walks every kind of statement" {
    try expect_summary(
        \\let a;
        \\l: for (;;) { break l; }
        \\while (a) continue; do ; while (a); debugger; if (a) a; else a; if (a) a;
        \\try { throw a; } catch (e) { e; } finally { a; } try {} catch {}
        \\switch (a) { case 1: a; default: }
        \\function f() { return; }
        \\import "m"; import x from "m"; export * from "m"; export { a }; export { x as y };
        \\export { z } from "m"; export { "s" as t } from "m"; export default a;
        \\
    ,
        \\s0 module function 0
        \\s1 catch_clause parent 0 function 0
        \\s2 function parent 0 function 2
        \\b0 x import_binding s0 cell 0
        \\b1 a let_binding s0 cell 4
        \\b2 f function_declaration s0 cell 3
        \\b3 _ default_export s0 cell 2
        \\b4 e catch_parameter s1
        \\
    );
}

test "__analyse_node_export_local resolves an identifier and leaves a string" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "export { \"s\" as t } from \"m\";\nlet q; q;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const tree = &fixture.parsed.tree;
    const items = fixture.parsed.items.items;
    const specifiers = syntax_tree.node_at(tree, items[0]).data.export_named_declaration.specifiers;
    const local = syntax_tree.node_at(tree, syntax_tree.node_list_items(tree, specifiers)[0]);
    const name = local.data.export_specifier.local;
    try scope_analysis.__analyse_node_export_local(gpa, &fixture.analyser, name);
    try expectEqual(no_index, fixture.analysis.node_map[local.data.export_specifier.local]);
    try scope_analysis.declare_lexical(gpa, &fixture.analyser, items, true);
    const statement = syntax_tree.node_at(tree, items[2]).data.expression_statement;
    try scope_analysis.__analyse_node_export_local(gpa, &fixture.analyser, statement);
    try expectEqual(@as(u32, 0), fixture.analysis.node_map[statement]);
}

test "__analyse_node_note_await marks only an await of the module's own body" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "1;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    _ = try scope_analysis.open_scope(gpa, &fixture.analyser, .function, 0);
    scope_analysis.__analyse_node_note_await(&fixture.analyser);
    try expect(!fixture.analysis.has_top_level_await);
    scope_analysis.close_scope(&fixture.analyser);
    _ = try scope_analysis.open_scope(gpa, &fixture.analyser, .block, 0);
    scope_analysis.__analyse_node_note_await(&fixture.analyser);
    try expect(fixture.analysis.has_top_level_await);
    scope_analysis.close_scope(&fixture.analyser);
}

test "analyse_module marks a module with await or for await at its top level" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "await 1;\n",                         "for await (const x of []) {}\n", "1;\n",
        "await using a = null;\n",            "using b = null;\n",
        "async function f() { await using c = null; }\n",
    };
    const expected = [_]bool{ true, true, false, true, false, false };
    for (sources, expected) |source, is_async| {
        var analysed: Analysed = undefined;
        try init_analysed(gpa, source, &analysed);
        defer deinit_analysed(gpa, &analysed);
        try expectEqual(is_async, analysed.analysis.has_top_level_await);
    }
}

test "analyse_list walks every node of a list" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "let a; [a, a];\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const tree = &fixture.parsed.tree;
    const items = fixture.parsed.items.items;
    try scope_analysis.declare_lexical(gpa, &fixture.analyser, items, true);
    const array = syntax_tree.node_at(tree, items[1]).data.expression_statement;
    const list = syntax_tree.node_at(tree, array).data.array_expression;
    try scope_analysis.analyse_list(gpa, &fixture.analyser, list);
    for (syntax_tree.node_list_items(tree, list)) |element| {
        try expectEqual(@as(u32, 0), fixture.analysis.node_map[element]);
    }
}

test "analyse_block opens a scope only for a block with lexical declarations" {
    try expect_summary(
        \\{ var a; a; } { let b; { class C {} } { function f() {} } }
        \\
    ,
        \\s0 module function 0
        \\s1 block parent 0 function 0
        \\s2 block parent 1 function 0
        \\s3 class parent 2 function 0
        \\s4 class_initializer parent 3 function 4
        \\s5 class_initializer parent 3 function 5
        \\s6 block parent 1 function 0
        \\s7 function parent 6 function 7
        \\b0 a var_binding s0 cell 1
        \\b1 b let_binding s1
        \\b2 C class_binding s2
        \\b3 C class_name s3
        \\b4 f function_declaration s6
        \\
    );
}

test "has_lexical_declaration finds let, const, class and function declarations" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "var a; a;\n",
        "let a;\n",
        "const a = 1;\n",
        "class A {}\n",
        "function f() {}\n",
    };
    const expected = [_]bool{ false, true, true, true, true };
    for (sources, expected) |source, has| {
        var parsed: fixture_module.ParsedModule = undefined;
        try fixture_module.parse_source(gpa, source, &parsed);
        defer fixture_module.deinit_parsed(gpa, &parsed);
        const items = parsed.items.items;
        try expectEqual(has, scope_analysis.has_lexical_declaration(&parsed.tree, items));
    }
}

test "analyse_switch opens one scope for the cases when a case declares lexically" {
    try expect_summary(
        \\let a;
        \\switch (a) { case 1: var v; }
        \\switch (a) { case 1: let a = 2; case 2: a; default: const c = 3; }
        \\
    ,
        \\s0 module function 0
        \\s1 switch_block parent 0 function 0
        \\b0 a let_binding s0 cell 2
        \\b1 v var_binding s0 cell 1
        \\b2 a let_binding s1
        \\b3 c const_binding s1
        \\
    );
}

test "analyse_catch opens a scope for a parameter, walking its defaults" {
    try expect_summary(
        \\try {} catch ({ a = 1, [b]: c }) { a; c; }
        \\try {} catch { let d; }
        \\
    ,
        \\s0 module function 0
        \\s1 catch_clause parent 0 function 0
        \\s2 block parent 0 function 0
        \\b0 a catch_parameter s1
        \\b1 c catch_parameter s1
        \\b2 d let_binding s2
        \\
    );
}

test "analyse_pattern_expressions maps names and walks defaults and computed keys" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "let k; let { [k]: v = k } = {};\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const items = fixture.parsed.items.items;
    try scope_analysis.declare_lexical(gpa, &fixture.analyser, items, true);
    const pattern = declared_identifier(&fixture, 1);
    try scope_analysis.analyse_pattern_expressions(gpa, &fixture.analyser, pattern);
    var mapped: u32 = 0;
    for (fixture.parsed.tree.nodes.items, 0..) |node, index| {
        if (node.data == .identifier and fixture.analysis.node_map[index] != no_index) {
            mapped += 1;
        }
    }
    try expectEqual(@as(u32, 4), mapped);
}

test "analyse_for opens a head scope for let and const and walks every part" {
    try expect_summary(
        \\for (let i = 0, j; i < 1; i++) { () => i; }
        \\for (var v = 0; v; v--) ;
        \\for (v = 0;;) break;
        \\for (;;) break;
        \\
    ,
        \\s0 module function 0
        \\s1 for_head parent 0 function 0 environment 1
        \\s2 function parent 1 function 2 arrow closure
        \\b0 v var_binding s0 cell 1
        \\b1 i let_binding s1 captured 0
        \\b2 j let_binding s1
        \\
    );
}

test "analyse_for_each opens a head scope whose names are in their TDZ in the expression" {
    try expect_summary(
        \\for (const k in {}) { () => k; }
        \\for (let [x, y] of []) ;
        \\for (var v of []) ;
        \\for (v in {}) ;
        \\
    ,
        \\s0 module function 0
        \\s1 for_head parent 0 function 0 environment 1
        \\s2 function parent 1 function 2 arrow closure
        \\s3 for_head parent 0 function 0
        \\b0 v var_binding s0 cell 1
        \\b1 k const_binding s1 captured 0
        \\b2 x let_binding s3
        \\b3 y let_binding s3
        \\
    );
}

test "is_simple_parameter_list accepts lists of plain names only" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "(function (a, b) {});\n",
        "(function (a = 1) {});\n",
        "(function ([a]) {});\n",
        "(function (...a) {});\n",
    };
    const expected = [_]bool{ true, false, false, false };
    for (sources, expected) |source, is_simple| {
        var parsed: fixture_module.ParsedModule = undefined;
        try fixture_module.parse_source(gpa, source, &parsed);
        defer fixture_module.deinit_parsed(gpa, &parsed);
        const params = __function_params(&parsed);
        try expectEqual(is_simple, scope_analysis.is_simple_parameter_list(&parsed.tree, params));
    }
}

//
// Returns the parameter list of the function expression that is the first statement of `parsed`.
//
fn __function_params(parsed: *const fixture_module.ParsedModule) syntax_tree.NodeList {
    const tree = &parsed.tree;
    const statement = syntax_tree.node_at(tree, parsed.items.items[0]).data.expression_statement;
    return syntax_tree.node_at(tree, statement).data.function_expression.params;
}

test "has_parameter_expressions finds defaults and computed keys in any pattern" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{
        "(function (a, [b, ...c], { d, ...e }, ...[f]) {});\n",
        "(function (a = 1) {});\n",
        "(function ([[a = 1]]) {});\n",
        "(function ({ [a]: b }) {});\n",
        "(function ({ a: { b = 1 } }) {});\n",
        "(function ({ ...a }, b = 1) {});\n",
        "(function (...[a = 1]) {});\n",
    };
    const expected = [_]bool{ false, true, true, true, true, true, true };
    for (sources, expected) |source, has| {
        var parsed: fixture_module.ParsedModule = undefined;
        try fixture_module.parse_source(gpa, source, &parsed);
        defer fixture_module.deinit_parsed(gpa, &parsed);
        const params = __function_params(&parsed);
        try expectEqual(has, scope_analysis.has_parameter_expressions(&parsed.tree, params));
    }
}

test "__has_parameter_expressions_pattern finds a default or computed key in one pattern" {
    const gpa = std.testing.allocator;
    var parsed: fixture_module.ParsedModule = undefined;
    try fixture_module.parse_source(gpa, "(function (a, { b }, [c = 1]) {});\n", &parsed);
    defer fixture_module.deinit_parsed(gpa, &parsed);
    const params = syntax_tree.node_list_items(&parsed.tree, __function_params(&parsed));
    try expect(!scope_analysis.__has_parameter_expressions_pattern(&parsed.tree, params[0]));
    try expect(!scope_analysis.__has_parameter_expressions_pattern(&parsed.tree, params[1]));
    try expect(scope_analysis.__has_parameter_expressions_pattern(&parsed.tree, params[2]));
}

test "analyse_function declares names, parameters and a body scope for parameter expressions" {
    try expect_summary(
        \\function f(a, b) { var a; let c; return a + b + c; }
        \\(function g(d = 1, [e]) { var x = d; function h() {} return g; });
        \\(function () {});
        \\
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1
        \\s2 function parent 0 function 2
        \\s3 function_body parent 2 function 2
        \\s4 function parent 3 function 4
        \\s5 function parent 0 function 5
        \\b0 f function_declaration s0 cell 1
        \\b1 a parameter s1
        \\b2 b parameter s1
        \\b3 c let_binding s1
        \\b4 g function_name s2
        \\b5 d parameter s2
        \\b6 e parameter s2
        \\b7 x var_binding s3
        \\b8 h function_declaration s3
        \\
    );
}

test "analyse_function resolves the name of a declaration declared in a block scope" {
    try expect_summary(
        \\{ function f() {} }
        \\
    ,
        \\s0 module function 0
        \\s1 block parent 0 function 0
        \\s2 function parent 1 function 2
        \\b0 f function_declaration s1
        \\
    );
}

//
// Calls analyse_function_body directly on the function scope of a declaration with a default
// parameter and of one with plain parameters, and checks the bindings each parameter gets, that
// only parameter expressions open a body scope mapped from the body block, and that the function
// scope is current again afterwards.
//
test "analyse_function_body opens a body scope only when its parameters have expressions" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(
        gpa,
        \\function f(a = 1, b) { var c; let d; a; }
        \\function g(e) { var h; }
        \\
    ,
        &fixture,
    );
    defer deinit_analyser_fixture(gpa, &fixture);
    const tree = &fixture.parsed.tree;
    const analyser = &fixture.analyser;
    const analysis = &fixture.analysis;
    const f_node = fixture.parsed.items.items[0];
    const f = syntax_tree.node_at(tree, f_node).data.function_declaration;
    const f_params = syntax_tree.node_list_items(tree, f.params);
    const f_scope = try scope_analysis.open_scope(gpa, analyser, .function, f_node);
    try scope_analysis.analyse_function_body(gpa, analyser, f.params, f.body);
    try expectEqual(f_scope, analyser.scope);
    try expectEqual(@as(usize, 3), analysis.scopes.items.len);
    try expectEqual(scope_analysis.ScopeKind.function_body, analysis.scopes.items[2].kind);
    try expectEqual(f_node, analysis.scopes.items[2].node);
    try expectEqual(@as(u32, 2), analysis.node_map[f.body]);
    const a = analysis.bindings.items[binding_named(analysis, "a")];
    const b = analysis.bindings.items[binding_named(analysis, "b")];
    try expectEqual(f_params[0], a.declaration_node);
    try expectEqual(f_params[0], a.initialized_after);
    try expectEqual(f_params[1], b.declaration_node);
    try expectEqual(f_params[1], b.initialized_after);
    try expectEqual(f_scope, a.scope);
    try expectEqual(@as(u32, 2), analysis.bindings.items[binding_named(analysis, "c")].scope);
    try expectEqual(@as(u32, 2), analysis.bindings.items[binding_named(analysis, "d")].scope);
    scope_analysis.close_scope(analyser);
    const g_node = fixture.parsed.items.items[1];
    const g = syntax_tree.node_at(tree, g_node).data.function_declaration;
    const g_scope = try scope_analysis.open_scope(gpa, analyser, .function, g_node);
    try scope_analysis.analyse_function_body(gpa, analyser, g.params, g.body);
    try expectEqual(g_scope, analyser.scope);
    try expectEqual(@as(usize, 4), analysis.scopes.items.len);
    try expectEqual(no_index, analysis.node_map[g.body]);
    const e = analysis.bindings.items[binding_named(analysis, "e")];
    try expectEqual(no_index, e.initialized_after);
    try expectEqual(g_scope, e.scope);
    try expectEqual(g_scope, analysis.bindings.items[binding_named(analysis, "h")].scope);
    scope_analysis.close_scope(analyser);
}

test "analyse_arrow declares parameters of expression and block bodies" {
    try expect_summary(
        \\(a, b) => a + b;
        \\([c] = []) => c;
        \\(d) => { let e = d; return e; };
        \\
    ,
        \\s0 module function 0
        \\s1 function parent 0 function 1 arrow
        \\s2 function parent 0 function 2 arrow
        \\s3 function parent 0 function 3 arrow
        \\b0 a parameter s1
        \\b1 b parameter s1
        \\b2 c parameter s2
        \\b3 d parameter s3
        \\b4 e let_binding s3
        \\
    );
}

test "analyse_class declares names, private names and hidden values of its elements" {
    try expect_summary(
        \\let k = "k";
        \\class A extends Object {
        \\  #p = 1; [k] = 2; static s = this; static #q;
        \\  get #r() { return 1; } set #r(v) {} #m() {} static #n() {}
        \\  static { let t = this.#q; } constructor() { super(); this.#p; } x;
        \\}
        \\(class B { m() { return B; } });
        \\(class {});
        \\
    ,
        \\s0 module function 0
        \\s1 class parent 0 function 0 environment 8
        \\s2 class_initializer parent 1 function 2 closure
        \\s3 class_initializer parent 1 function 3 closure
        \\s4 function parent 1 function 4
        \\s5 function parent 1 function 5
        \\s6 function parent 1 function 6
        \\s7 function parent 1 function 7
        \\s8 function parent 1 function 8 closure
        \\s9 static_block parent 3 function 9 closure
        \\s10 class parent 0 function 0 environment 1
        \\s11 class_initializer parent 10 function 11
        \\s12 class_initializer parent 10 function 12
        \\s13 function parent 10 function 13 closure
        \\s14 class parent 0 function 0
        \\s15 class_initializer parent 14 function 15
        \\s16 class_initializer parent 14 function 16
        \\b0 k let_binding s0 cell 2
        \\b1 A class_binding s0 cell 1
        \\b2 A class_name s1
        \\b3 p private_name s1 captured 0
        \\b4 _ class_hidden s1 captured 1
        \\b5 q private_name s1 captured 2
        \\b6 r private_name s1 captured 3
        \\b7 _ class_hidden s1 captured 4
        \\b8 _ class_hidden s1 captured 5
        \\b9 m private_name s1 captured 6
        \\b10 _ class_hidden s1 captured 7
        \\b11 n private_name s1
        \\b12 v parameter s5
        \\b13 t let_binding s9
        \\b14 B class_name s10 captured 0
        \\
    );
}

test "analyse_class resolves the name of a class declared in a block scope" {
    try expect_summary(
        \\{ class C {} }
        \\
    ,
        \\s0 module function 0
        \\s1 block parent 0 function 0
        \\s2 class parent 1 function 0
        \\s3 class_initializer parent 2 function 3
        \\s4 class_initializer parent 2 function 4
        \\b0 C class_binding s1
        \\b1 C class_name s2
        \\
    );
}

test "__analyse_class_declare_elements adds private names once and hidden values" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    const source = "class C { get #a() {} set #a(v) {} #m() {} [1] = 2; static {} }\n";
    try init_analyser_fixture(gpa, source, &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const tree = &fixture.parsed.tree;
    const class = syntax_tree.node_at(tree, fixture.parsed.items.items[0]).data.class_declaration;
    _ = try scope_analysis.open_scope(gpa, &fixture.analyser, .class, 0);
    const elements = syntax_tree.node_list_items(tree, class.body);
    try scope_analysis.__analyse_class_declare_elements(gpa, &fixture.analyser, elements);
    const text = try summary(gpa, &fixture.analysis);
    defer gpa.free(text);
    try expectEqualStrings(
        \\s0 module function 0
        \\s1 class parent 0 function 0
        \\b0 a private_name s1
        \\b1 _ class_hidden s1
        \\b2 _ class_hidden s1
        \\b3 m private_name s1
        \\b4 _ class_hidden s1
        \\b5 _ class_hidden s1
        \\
    , text);
    scope_analysis.close_scope(&fixture.analyser);
}

test "__analyse_class_element_keys walks computed keys and methods and skips static blocks" {
    try expect_summary(
        \\let k;
        \\class C { [k]() {} [k] = 1; static {} #p; m() { this.#p; } }
        \\
    ,
        \\s0 module function 0
        \\s1 class parent 0 function 0 environment 2
        \\s2 class_initializer parent 1 function 2 closure
        \\s3 class_initializer parent 1 function 3
        \\s4 function parent 1 function 4
        \\s5 function parent 1 function 5 closure
        \\s6 static_block parent 3 function 6
        \\b0 k let_binding s0 cell 2
        \\b1 C class_binding s0 cell 1
        \\b2 C class_name s1
        \\b3 _ class_hidden s1 captured 0
        \\b4 p private_name s1 captured 1
        \\
    );
}

test "__analyse_class_key walks a computed key and resolves a private name" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "let k; class C { [k] = 1; #p; q; }\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const tree = &fixture.parsed.tree;
    const items = fixture.parsed.items.items;
    try scope_analysis.declare_lexical(gpa, &fixture.analyser, items, true);
    const class = syntax_tree.node_at(tree, items[1]).data.class_declaration;
    const elements = syntax_tree.node_list_items(tree, class.body);
    _ = try scope_analysis.open_scope(gpa, &fixture.analyser, .class, 0);
    try scope_analysis.__analyse_class_declare_elements(gpa, &fixture.analyser, elements);
    const keys = [_]NodeIndex{
        syntax_tree.node_at(tree, elements[0]).data.property_definition.key,
        syntax_tree.node_at(tree, elements[1]).data.property_definition.key,
        syntax_tree.node_at(tree, elements[2]).data.property_definition.key,
    };
    try scope_analysis.__analyse_class_key(gpa, &fixture.analyser, keys[0], true);
    try scope_analysis.__analyse_class_key(gpa, &fixture.analyser, keys[1], false);
    try scope_analysis.__analyse_class_key(gpa, &fixture.analyser, keys[2], false);
    try expect(fixture.analysis.node_map[keys[0]] != no_index);
    try expect(fixture.analysis.node_map[keys[1]] != no_index);
    try expectEqual(no_index, fixture.analysis.node_map[keys[2]]);
    scope_analysis.close_scope(&fixture.analyser);
}

test "__analyse_class_initializer walks fields and static blocks of the asked staticness" {
    try expect_summary(
        \\let v;
        \\class C { a = v; static b = v; #c() {} static #d() {} m() {} static { var w; let x; v; } }
        \\
    ,
        \\s0 module function 0
        \\s1 class parent 0 function 0 environment 2
        \\s2 class_initializer parent 1 function 2 closure
        \\s3 class_initializer parent 1 function 3
        \\s4 function parent 1 function 4
        \\s5 function parent 1 function 5
        \\s6 function parent 1 function 6
        \\s7 static_block parent 3 function 7
        \\b0 v let_binding s0 cell 2
        \\b1 C class_binding s0 cell 1
        \\b2 C class_name s1
        \\b3 c private_name s1 captured 0
        \\b4 _ class_hidden s1 captured 1
        \\b5 d private_name s1
        \\b6 w var_binding s7
        \\b7 x let_binding s7
        \\
    );
}

test "__analyse_class_initializer_use_private uses a resolved private key only" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "class C { #p; q; }\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const tree = &fixture.parsed.tree;
    const class = syntax_tree.node_at(tree, fixture.parsed.items.items[0]).data.class_declaration;
    const elements = syntax_tree.node_list_items(tree, class.body);
    const private_key = syntax_tree.node_at(tree, elements[0]).data.property_definition.key;
    const plain_key = syntax_tree.node_at(tree, elements[1]).data.property_definition.key;
    _ = try scope_analysis.open_scope(gpa, &fixture.analyser, .class, 0);
    try scope_analysis.__analyse_class_declare_elements(gpa, &fixture.analyser, elements);
    _ = try scope_analysis.open_scope(gpa, &fixture.analyser, .class_initializer, 0);
    scope_analysis.__analyse_class_initializer_use_private(&fixture.analyser, private_key);
    try expect(!fixture.analysis.bindings.items[0].is_captured);
    scope_analysis.resolve_private_name(&fixture.analyser, private_key);
    scope_analysis.__analyse_class_initializer_use_private(&fixture.analyser, private_key);
    scope_analysis.__analyse_class_initializer_use_private(&fixture.analyser, plain_key);
    try expect(fixture.analysis.bindings.items[0].is_captured);
    scope_analysis.close_scope(&fixture.analyser);
    scope_analysis.close_scope(&fixture.analyser);
}

test "assign_environment_slots numbers the captured bindings of each scope in order" {
    const gpa = std.testing.allocator;
    var fixture: AnalyserFixture = undefined;
    try init_analyser_fixture(gpa, "1;\n", &fixture);
    defer deinit_analyser_fixture(gpa, &fixture);
    const analyser = &fixture.analyser;
    _ = try scope_analysis.open_scope(gpa, analyser, .function, 0);
    const a = try scope_analysis.add_binding(gpa, analyser, "a", .let_binding, 0);
    const b = try scope_analysis.add_binding(gpa, analyser, "b", .let_binding, 0);
    const c = try scope_analysis.add_binding(gpa, analyser, "c", .let_binding, 0);
    fixture.analysis.bindings.items[a].is_captured = true;
    fixture.analysis.bindings.items[c].is_captured = true;
    scope_analysis.assign_environment_slots(&fixture.analysis);
    try expectEqual(@as(u32, 0), fixture.analysis.bindings.items[a].environment_index);
    try expectEqual(no_index, fixture.analysis.bindings.items[b].environment_index);
    try expectEqual(@as(u32, 1), fixture.analysis.bindings.items[c].environment_index);
    try expectEqual(@as(u32, 2), fixture.analysis.scopes.items[1].environment_size);
    scope_analysis.close_scope(analyser);
}

test "analyse_node resolves the private name of `#x in o`" {
    try expect_summary(
        \\class C { #x; static m(o) { return #x in o; } }
        \\
    ,
        \\s0 module function 0
        \\s1 class parent 0 function 0 environment 1
        \\s2 class_initializer parent 1 function 2 closure
        \\s3 class_initializer parent 1 function 3
        \\s4 function parent 1 function 4 closure
        \\b0 C class_binding s0 cell 1
        \\b1 C class_name s1
        \\b2 x private_name s1 captured 0
        \\b3 o parameter s4
        \\
    );
}
