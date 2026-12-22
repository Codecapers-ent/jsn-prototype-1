//
// Tests lower-patterns.zig. Each test sets up a module for lowering with the fixture of
// lower-fixture.test.zig, binds or assigns one pattern of the module from a slot, and compares
// the instructions appended, printed as text, with ECMA-262's destructuring order: the target's
// reference, then the value, then the default, then the write.
//

const std = @import("std");
const ir = @import("ir.zig");
const lower_context = @import("lower-context.zig");
const lower_patterns = @import("lower-patterns.zig");
const syntax_tree = @import("syntax-tree.zig");
const fixture_module = @import("lower-fixture.test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Allocator = std.mem.Allocator;
const FunctionFixture = fixture_module.FunctionFixture;
const FunctionLowering = lower_context.FunctionLowering;
const NodeIndex = syntax_tree.NodeIndex;
const PatternMode = lower_patterns.PatternMode;

//
// Returns the pattern of the first declarator of the declaration that is the last top-level item
// of the fixture's module.
//
fn declared_pattern(fixture: *const FunctionFixture) NodeIndex {
    const tree = &fixture.parsed.tree;
    const items = fixture.parsed.items.items;
    const node = syntax_tree.node_at(tree, items[items.len - 1]);
    const list = node.data.variable_declaration.declarations;
    const declarator = syntax_tree.node_list_items(tree, list)[0];
    return syntax_tree.node_at(tree, declarator).data.variable_declarator.id;
}

//
// Returns the left side of the assignment that is the expression of the last top-level item of
// the fixture's module.
//
fn assigned_pattern(fixture: *const FunctionFixture) NodeIndex {
    const items = fixture.parsed.items.items;
    const node = fixture_module.expression(fixture, items.len - 1);
    return syntax_tree.node_at(&fixture.parsed.tree, node).data.assignment_expression.left;
}

//
// Binds the pattern of the last declaration of `source` (mode initialize) or the left side of
// its last assignment (mode assign) from a new slot holding UNDEFINED, and checks the text.
//
fn expect_pattern_text(source: []const u8, mode: PatternMode, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const value = lower_context.new_slot(function);
    var pattern: NodeIndex = undefined;
    if (mode == .initialize) {
        pattern = declared_pattern(&fixture);
    } else {
        pattern = assigned_pattern(&fixture);
    }
    try lower_patterns.bind_pattern(gpa, function, pattern, value, mode);
    try fixture_module.expect_text(&fixture, expected);
}

test "bind_pattern initializes the bindings of an array pattern with holes and a rest" {
    try expect_pattern_text("let [a, , ...b] = [];\n", .initialize,
        \\  s8 = jsn_get_iterator(s0, s7) except L0
        \\  s9 = jsn_iterator_step(s0, s8) except L1
        \\  if s9 != 0xfffa000000000004 goto L2
        \\  s9 = 0xfffa000000000000
        \\L2:
        \\  s10 = global 2
        \\  [s10+0] = s9
        \\  jsn_iterator_step(s0, s8) except L1
        \\  s10 = jsn_array_create(s0)
        \\L3:
        \\  s9 = jsn_iterator_step(s0, s8) except L1
        \\  if s9 == 0xfffa000000000004 goto L4
        \\  jsn_array_append(s0, s10, s9)
        \\  jump L3
        \\L4:
        \\  s11 = global 1
        \\  [s11+0] = s10
        \\  jsn_iterator_close(s0, s8) except L0
        \\  jump L5
        \\L1:
        \\  s10 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s8, s10) except L0
        \\  jsn_rethrow(s0, s10) except L0
        \\L5:
        \\
    );
}

test "bind_pattern initializes the bindings of an object pattern with defaults" {
    try expect_pattern_text("let { a, b: c = 1 } = {};\n", .initialize,
        \\  s8 = jsn_require_object_coercible(s0, s7) except L0
        \\  s12 = global 3
        \\  s13 = data 0
        \\  s14 = 0x1
        \\  s9 = jsn_string_constant(s0, s12, s13, s14)
        \\  s10 = jsn_get_property(s0, s8, s9) except L0
        \\  s12 = global 2
        \\  [s12+0] = s10
        \\  s12 = global 4
        \\  s13 = data 1
        \\  s14 = 0x1
        \\  s9 = jsn_string_constant(s0, s12, s13, s14)
        \\  s10 = jsn_get_property(s0, s8, s9) except L0
        \\  if s10 != 0xfffa000000000000 goto L1
        \\  s10 = 0x3ff0000000000000
        \\L1:
        \\  s12 = global 1
        \\  [s12+0] = s10
        \\
    );
}

test "assign_pattern assigns to bindings and members" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "let a, o; [a, o.p] = [];\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const value = lower_context.new_slot(&fixture.function);
    try lower_patterns.assign_pattern(gpa, &fixture.function, assigned_pattern(&fixture), value);
    try fixture_module.expect_text(&fixture,
        \\  s8 = jsn_get_iterator(s0, s7) except L0
        \\  s9 = jsn_iterator_step(s0, s8) except L1
        \\  if s9 != 0xfffa000000000004 goto L2
        \\  s9 = 0xfffa000000000000
        \\L2:
        \\  s10 = global 2
        \\  [s10+0] = s9
        \\  s10 = global 1
        \\  s10 = [s10+0]
        \\  s12 = global 3
        \\  s13 = data 0
        \\  s14 = 0x1
        \\  s11 = jsn_string_constant(s0, s12, s13, s14)
        \\  s9 = jsn_iterator_step(s0, s8) except L1
        \\  if s9 != 0xfffa000000000004 goto L3
        \\  s9 = 0xfffa000000000000
        \\L3:
        \\  jsn_set_property(s0, s10, s11, s9) except L1
        \\  jsn_iterator_close(s0, s8) except L0
        \\  jump L4
        \\L1:
        \\  s10 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s8, s10) except L0
        \\  jsn_rethrow(s0, s10) except L0
        \\L4:
        \\
    );
}

test "prepare_target splits a default off and evaluates the reference of an assignment target" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "let a, o; [a = 1, o.p, [a]] = [];\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const tree = &fixture.parsed.tree;
    const pattern = syntax_tree.node_at(tree, assigned_pattern(&fixture)).data.array_pattern;
    const elements = syntax_tree.node_list_items(tree, pattern);
    const with_default = try lower_patterns.prepare_target(gpa, function, elements[0], .assign);
    try expect(with_default.default != null);
    try expectEqual(@as(u32, 0), with_default.reference.?.binding.binding);
    const member = try lower_patterns.prepare_target(gpa, function, elements[1], .assign);
    try expect(member.reference.? == .member);
    const nested = try lower_patterns.prepare_target(gpa, function, elements[2], .assign);
    try expectEqual(elements[2], nested.target);
    try expect(nested.reference == null);
    const initialize = try lower_patterns.prepare_target(gpa, function, elements[0], .initialize);
    try expect(initialize.reference == null);
    try fixture_module.expect_text(&fixture,
        \\  s7 = global 1
        \\  s7 = [s7+0]
        \\  s9 = global 3
        \\  s10 = data 0
        \\  s11 = 0x1
        \\  s8 = jsn_string_constant(s0, s9, s10, s11)
        \\
    );
}

test "finish_target gives a default to UNDEFINED, naming an anonymous function" {
    try expect_pattern_text("let { f = function () {} } = {};\n", .initialize,
        \\  s8 = jsn_require_object_coercible(s0, s7) except L0
        \\  s12 = global 2
        \\  s13 = data 0
        \\  s14 = 0x1
        \\  s9 = jsn_string_constant(s0, s12, s13, s14)
        \\  s10 = jsn_get_property(s0, s8, s9) except L0
        \\  if s10 != 0xfffa000000000000 goto L1
        \\  s12 = data 1
        \\  s13 = 0x0
        \\  s14 = 0xfffa000000000000
        \\  s10 = jsn_function_create(s0, s12, s13, s14)
        \\L1:
        \\  s12 = global 1
        \\  [s12+0] = s10
        \\
    );
}

test "has_rest_property finds a rest element last" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    const source = "let { a, ...b } = {}, { c } = {}, {} = {};\n";
    try fixture_module.init_function_fixture(gpa, source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const tree = &fixture.parsed.tree;
    const node = syntax_tree.node_at(tree, fixture.parsed.items.items[0]);
    const list = node.data.variable_declaration.declarations;
    const declarators = syntax_tree.node_list_items(tree, list);
    const expected = [_]bool{ true, false, false };
    for (declarators, expected) |declarator, has_rest| {
        const pattern = syntax_tree.node_at(tree, declarator).data.variable_declarator.id;
        const pattern_list = syntax_tree.node_at(tree, pattern).data.object_pattern;
        const items = syntax_tree.node_list_items(tree, pattern_list);
        try expectEqual(has_rest, lower_patterns.has_rest_property(&fixture.function, items));
    }
}

test "bind_object_pattern converts computed keys and collects keys for a rest" {
    try expect_pattern_text("let k; let { [k]: a, b, 1: c, ...r } = {};\n", .initialize,
        \\  s8 = jsn_require_object_coercible(s0, s7) except L0
        \\  s11 = jsn_array_create(s0)
        \\  s9 = global 5
        \\  s9 = [s9+0]
        \\  s9 = jsn_to_property_key(s0, s9) except L0
        \\  s10 = jsn_get_property(s0, s8, s9) except L0
        \\  s12 = global 4
        \\  [s12+0] = s10
        \\  jsn_array_append(s0, s11, s9)
        \\  s12 = global 6
        \\  s13 = data 0
        \\  s14 = 0x1
        \\  s9 = jsn_string_constant(s0, s12, s13, s14)
        \\  s10 = jsn_get_property(s0, s8, s9) except L0
        \\  s12 = global 3
        \\  [s12+0] = s10
        \\  jsn_array_append(s0, s11, s9)
        \\  s9 = 0x3ff0000000000000
        \\  s9 = jsn_to_property_key(s0, s9) except L0
        \\  s10 = jsn_get_property(s0, s8, s9) except L0
        \\  s12 = global 2
        \\  [s12+0] = s10
        \\  jsn_array_append(s0, s11, s9)
        \\  s10 = jsn_object_rest(s0, s8, s11) except L0
        \\  s12 = global 1
        \\  [s12+0] = s10
        \\
    );
}

test "bind_object_pattern assigns to a rest member" {
    try expect_pattern_text("let o; ({ ...o.r } = {});\n", .assign,
        \\  s8 = jsn_require_object_coercible(s0, s7) except L0
        \\  s11 = jsn_array_create(s0)
        \\  s12 = global 1
        \\  s12 = [s12+0]
        \\  s14 = global 2
        \\  s15 = data 0
        \\  s16 = 0x1
        \\  s13 = jsn_string_constant(s0, s14, s15, s16)
        \\  s10 = jsn_object_rest(s0, s8, s11) except L0
        \\  jsn_set_property(s0, s12, s13, s10) except L0
        \\
    );
}

test "bind_array_pattern assigns nested patterns and a rest member" {
    try expect_pattern_text("let a, o; [[a], ...o.r] = [];\n", .assign,
        \\  s8 = jsn_get_iterator(s0, s7) except L0
        \\  s9 = jsn_iterator_step(s0, s8) except L1
        \\  if s9 != 0xfffa000000000004 goto L2
        \\  s9 = 0xfffa000000000000
        \\L2:
        \\  s10 = jsn_get_iterator(s0, s9) except L1
        \\  s11 = jsn_iterator_step(s0, s10) except L3
        \\  if s11 != 0xfffa000000000004 goto L4
        \\  s11 = 0xfffa000000000000
        \\L4:
        \\  s12 = global 2
        \\  [s12+0] = s11
        \\  jsn_iterator_close(s0, s10) except L1
        \\  jump L5
        \\L3:
        \\  s12 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s10, s12) except L1
        \\  jsn_rethrow(s0, s12) except L1
        \\L5:
        \\  s10 = global 1
        \\  s10 = [s10+0]
        \\  s12 = global 3
        \\  s13 = data 0
        \\  s14 = 0x1
        \\  s11 = jsn_string_constant(s0, s12, s13, s14)
        \\  s12 = jsn_array_create(s0)
        \\L6:
        \\  s9 = jsn_iterator_step(s0, s8) except L1
        \\  if s9 == 0xfffa000000000004 goto L7
        \\  jsn_array_append(s0, s12, s9)
        \\  jump L6
        \\L7:
        \\  jsn_set_property(s0, s10, s11, s12) except L1
        \\  jsn_iterator_close(s0, s8) except L0
        \\  jump L8
        \\L1:
        \\  s10 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s8, s10) except L0
        \\  jsn_rethrow(s0, s10) except L0
        \\L8:
        \\
    );
}

test "emit_close_on_throw closes the iterator and throws the completion again" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const record = lower_context.new_slot(function);
    const label = lower_context.new_label(function);
    try lower_patterns.emit_close_on_throw(gpa, function, label, record);
    try fixture_module.expect_text(&fixture,
        \\L1:
        \\  s8 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s7, s8) except L0
        \\  jsn_rethrow(s0, s8) except L0
        \\
    );
}
