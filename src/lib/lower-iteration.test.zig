//
// Tests lower-iteration.zig. Each test sets up a module for lowering with the fixture of
// lower-fixture.test.zig, lowers one for-in or for-of statement of the module, and compares the
// instructions appended, printed as text, with ECMA-262's ForIn/OfHeadEvaluation and
// ForIn/OfBodyEvaluation: the expression in the head's scope, a fresh scope per iteration, and the
// iterator closed on break and on a throw.
//

const std = @import("std");
const lower_context = @import("lower-context.zig");
const lower_iteration = @import("lower-iteration.zig");
const lower_patterns = @import("lower-patterns.zig");
const lower_statements = @import("lower-statements.zig");
const syntax_tree = @import("syntax-tree.zig");
const fixture_module = @import("lower-fixture.test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const FunctionFixture = fixture_module.FunctionFixture;

//
// Lowers the for-in or for-of statement that is the last top-level item of `source` and checks
// the text.
//
fn expect_loop_text(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const items = fixture.parsed.items.items;
    const node = items[items.len - 1];
    const data = syntax_tree.node_at(&fixture.parsed.tree, node).data;
    if (data == .for_in_statement) {
        try lower_iteration.lower_for_in(gpa, &fixture.function, node, data.for_in_statement);
    } else {
        try lower_iteration.lower_for_of(gpa, &fixture.function, node, data.for_of_statement);
    }
    try fixture_module.expect_text(&fixture, expected);
}

test "lower_for_in steps the keys of an object into a var target" {
    try expect_loop_text("var k; for (k in {}) ;\n",
        \\  s10 = jsn_object_create(s0)
        \\  s7 = s10
        \\  s8 = jsn_for_in_create(s0, s7) except L0
        \\L2:
        \\  s9 = jsn_for_in_step(s0, s8) except L0
        \\  if s9 == 0xfffa000000000004 goto L3
        \\  s10 = global 1
        \\  [s10+0] = s9
        \\  jump L2
        \\L3:
        \\
    );
}

test "lower_for_of closes the iterator on break and on a throw" {
    try expect_loop_text("let a; for (const x of a) { if (x) break; continue; }\n",
        \\  s8 = 0xfffa000000000004
        \\  s7 = s8
        \\  s8 = global 1
        \\  s8 = [s8+0]
        \\  s9 = jsn_get_iterator(s0, s8) except L0
        \\L2:
        \\  s10 = jsn_iterator_step(s0, s9) except L1
        \\  if s10 == 0xfffa000000000004 goto L3
        \\  s7 = s10
        \\  s11 = s7
        \\  s11 = jsn_to_boolean(s0, s11)
        \\  if s11 == 0xfffa000000000002 goto L5
        \\  jump L4
        \\L5:
        \\  jump L2
        \\  jump L2
        \\L4:
        \\  jsn_iterator_close(s0, s9) except L0
        \\  jump L3
        \\L1:
        \\  s11 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s9, s11) except L0
        \\  jsn_rethrow(s0, s11) except L0
        \\L3:
        \\
    );
}

test "lower_for_of awaits each step of a for await loop" {
    try expect_loop_text("for await (let x of []) ;\n",
        \\  s8 = 0xfffa000000000004
        \\  s7 = s8
        \\  s11 = jsn_array_create(s0)
        \\  s8 = s11
        \\  s9 = jsn_get_async_iterator(s0, s8) except L0
        \\L2:
        \\  s10 = jsn_iterator_step(s0, s9) except L1
        \\  if s10 == 0xfffa000000000004 goto L3
        \\  s7 = s10
        \\  jump L2
        \\L4:
        \\  jsn_iterator_close(s0, s9) except L0
        \\  jump L3
        \\L1:
        \\  s11 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s9, s11) except L0
        \\  jsn_rethrow(s0, s11) except L0
        \\L3:
        \\
    );
}

test "for_each_target gives a declaration's pattern and the mode its kind binds with" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    const source = "let o; for (let a in {}) ; for (var b in {}) ; for (o.p in {}) ;\n";
    try fixture_module.init_function_fixture(gpa, source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const tree = &fixture.parsed.tree;
    const modes = [_]lower_patterns.PatternMode{ .initialize, .assign, .assign };
    for (modes, 1..) |mode, index| {
        const left = syntax_tree.node_at(tree, fixture_module.top_item(&fixture, index));
        const fields = left.data.for_in_statement;
        const target = lower_iteration.for_each_target(&fixture.function, fields.left);
        try expectEqual(mode, target.mode);
        try expect(target.pattern != fields.left or index == 3);
    }
}

test "lower_for_each makes an environment for each iteration whose binding a closure keeps" {
    try expect_loop_text("for (const x of []) { () => x; }\n",
        \\  s8 = 0x0
        \\  s9 = 0x1
        \\  s7 = jsn_environment_create(s0, s8, s9)
        \\  s8 = 0xfffa000000000004
        \\  [s7+16] = s8
        \\  s11 = jsn_array_create(s0)
        \\  s8 = s11
        \\  s9 = jsn_get_iterator(s0, s8) except L0
        \\L2:
        \\  s10 = jsn_iterator_step(s0, s9) except L1
        \\  if s10 == 0xfffa000000000004 goto L3
        \\  s11 = 0x0
        \\  s12 = 0x1
        \\  s7 = jsn_environment_create(s0, s11, s12)
        \\  s11 = 0xfffa000000000004
        \\  [s7+16] = s11
        \\  [s7+16] = s10
        \\  s12 = data 1
        \\  s13 = 0xfffa000000000000
        \\  s11 = jsn_function_create(s0, s12, s7, s13)
        \\  jump L2
        \\L4:
        \\  jsn_iterator_close(s0, s9) except L0
        \\  jump L3
        \\L1:
        \\  s11 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s9, s11) except L0
        \\  jsn_rethrow(s0, s11) except L0
        \\L3:
        \\
    );
}

test "lower_for_each initializes the scope before a pattern target" {
    try expect_loop_text("for (const [a, b] of []) ;\n",
        \\  s9 = 0xfffa000000000004
        \\  s7 = s9
        \\  s8 = s9
        \\  s12 = jsn_array_create(s0)
        \\  s9 = s12
        \\  s10 = jsn_get_iterator(s0, s9) except L0
        \\L2:
        \\  s11 = jsn_iterator_step(s0, s10) except L1
        \\  if s11 == 0xfffa000000000004 goto L3
        \\  s12 = 0xfffa000000000004
        \\  s7 = s12
        \\  s8 = s12
        \\  s12 = jsn_get_iterator(s0, s11) except L1
        \\  s13 = jsn_iterator_step(s0, s12) except L5
        \\  if s13 != 0xfffa000000000004 goto L6
        \\  s13 = 0xfffa000000000000
        \\L6:
        \\  s8 = s13
        \\  s13 = jsn_iterator_step(s0, s12) except L5
        \\  if s13 != 0xfffa000000000004 goto L7
        \\  s13 = 0xfffa000000000000
        \\L7:
        \\  s7 = s13
        \\  jsn_iterator_close(s0, s12) except L1
        \\  jump L8
        \\L5:
        \\  s14 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s12, s14) except L1
        \\  jsn_rethrow(s0, s14) except L1
        \\L8:
        \\  jump L2
        \\L4:
        \\  jsn_iterator_close(s0, s10) except L0
        \\  jump L3
        \\L1:
        \\  s12 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s10, s12) except L0
        \\  jsn_rethrow(s0, s12) except L0
        \\L3:
        \\
    );
}

test "__lower_for_each_iteration_scope does nothing for a plain name kept in a slot" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "for (let x of []) ;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const node = fixture_module.top_item(&fixture, 0);
    const scope = fixture.analysis.node_map[node];
    const fields = syntax_tree.node_at(&fixture.parsed.tree, node).data.for_of_statement;
    const target = lower_iteration.for_each_target(&fixture.function, fields.left);
    const function = &fixture.function;
    const scope_mark = try lower_statements.open_scope(gpa, function, scope);
    try lower_iteration.__lower_for_each_iteration_scope(gpa, function, scope, target.pattern);
    lower_statements.close_scope(function, scope, scope_mark);
    try fixture_module.expect_text(&fixture,
        \\  s8 = 0xfffa000000000004
        \\  s7 = s8
        \\
    );
}

test "bind_target runs a call standing as the left side and throws V8's ReferenceError" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    // `for (f() of a)` is TypeScript's to read; the tree's left side is moved to the call here.
    try fixture_module.init_function_fixture(gpa, "function f() {} let k; f(); for (k of []) ;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const tree = &fixture.parsed.tree;
    const call = fixture_module.expression(&fixture, 2);
    const loop = fixture_module.top_item(&fixture, 3);
    tree.nodes.items[loop].data.for_of_statement.left = call;
    const fields = tree.nodes.items[loop].data.for_of_statement;
    try lower_iteration.lower_for_of(gpa, &fixture.function, loop, fields);
    const text = try fixture_module.finish_text(gpa, &fixture);
    defer gpa.free(text);
    try expect(std.mem.indexOf(u8, text, "jsn_call") != null);
    try expect(std.mem.indexOf(u8, text, "jsn_throw_reference_error") != null);
}
