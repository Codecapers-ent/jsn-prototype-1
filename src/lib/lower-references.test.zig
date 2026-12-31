//
// Tests lower-references.zig. Each test sets up a module for lowering with the fixture of
// lower-fixture.test.zig, calls one function of lower-references.zig on a node of the module,
// and compares the instructions it appends, printed as text, with the evaluation order ECMA-262
// gives: the reference first, then the value, then the write.
//

const std = @import("std");
const ir = @import("ir.zig");
const lower_context = @import("lower-context.zig");
const lower_references = @import("lower-references.zig");
const syntax_tree = @import("syntax-tree.zig");
const fixture_module = @import("lower-fixture.test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Allocator = std.mem.Allocator;
const FunctionFixture = fixture_module.FunctionFixture;
const FunctionLowering = lower_context.FunctionLowering;
const NodeIndex = syntax_tree.NodeIndex;
const Reference = lower_references.Reference;

//
// A class whose method `m` uses super properties and a private name, for the tests of member
// references a module's top level cannot hold.
//
const class_source =
    \\class C extends Object { #p = 1; m(k) {
    \\  super.x; super[k]; this.#p; o.y; o[k]; v; g; super.z = 1; delete super.w; } }
    \\let o = {}, v = 1;
    \\
;

//
// Returns the member expression or identifier that is the expression of statement `nth` of the
// method `m` of class_source.
//
fn method_expression(fixture: *const FunctionFixture, nth: usize) NodeIndex {
    const node = fixture_module.nth_node(fixture, .expression_statement, nth);
    return syntax_tree.node_at(&fixture.parsed.tree, node).data.expression_statement;
}

//
// Evaluates reference `nth` of class_source's method in the method's lowering, reads it into a
// new slot, writes that slot back, and checks the text.
//
fn expect_method_reference(nth: usize, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, class_source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    var method: FunctionLowering = undefined;
    const scope = fixture_module.nth_function_scope(&fixture, 2);
    try fixture_module.open_function(gpa, &fixture, &method, scope);
    const node = method_expression(&fixture, nth);
    const reference = try lower_references.evaluate_reference(gpa, &method, node);
    const value = lower_context.new_slot(&method);
    try lower_references.get_reference(gpa, &method, reference, value);
    try lower_references.put_reference(gpa, &method, reference, value);
    try fixture_module.expect_function_text(&fixture, &method, expected);
}

test "evaluate_reference gives a bound name as a binding and an unbound one as a global" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "let a; a; b;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const node_1 = fixture_module.expression(&fixture, 1);
    const bound = try lower_references.evaluate_reference(gpa, function, node_1);
    try expectEqual(@as(u32, 0), bound.binding.binding);
    const node_2 = fixture_module.expression(&fixture, 2);
    const global = try lower_references.evaluate_reference(gpa, function, node_2);
    try expectEqualStrings("b", global.global);
    try fixture_module.expect_text(&fixture, "");
}

test "evaluate_reference evaluates a member's object and key and leaves a computed key unconverted" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "let o, k; o[k]; o.p;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const node_1 = fixture_module.expression(&fixture, 1);
    const computed = try lower_references.evaluate_reference(gpa, function, node_1);
    try expectEqual(lower_references.MemberKind.ordinary, computed.member.kind);
    const node_2 = fixture_module.expression(&fixture, 2);
    const named = try lower_references.evaluate_reference(gpa, function, node_2);
    try expect(named.member.object != computed.member.object);
    try fixture_module.expect_text(&fixture,
        \\  s7 = global 2
        \\  s7 = [s7+0]
        \\  s8 = global 1
        \\  s8 = [s8+0]
        \\  s9 = global 2
        \\  s9 = [s9+0]
        \\  s11 = global 3
        \\  s12 = data 0
        \\  s13 = 0x1
        \\  s10 = jsn_string_constant(s0, s11, s12, s13)
        \\
    );
}

test "evaluate_reference, get_reference and put_reference handle a super property" {
    try expect_method_reference(0,
        \\  s9 = 0xfffa000000000000
        \\  s8 = s9
        \\  s9 = s2
        \\  s11 = global 4
        \\  s12 = data 0
        \\  s13 = 0x1
        \\  s10 = jsn_string_constant(s0, s11, s12, s13)
        \\  s12 = jsn_function_home_object(s0, s1)
        \\  s11 = jsn_get_super_property(s0, s12, s9, s10) except L0
        \\  s12 = jsn_function_home_object(s0, s1)
        \\  jsn_set_super_property(s0, s12, s9, s10, s11) except L0
        \\
    );
}

test "evaluate_reference leaves the computed key of a super property for the read and the write to convert" {
    try expect_method_reference(1,
        \\  s9 = 0xfffa000000000000
        \\  s8 = s9
        \\  s9 = s2
        \\  s10 = s8
        \\  s12 = jsn_function_home_object(s0, s1)
        \\  s11 = jsn_get_super_property(s0, s12, s9, s10) except L0
        \\  s12 = jsn_function_home_object(s0, s1)
        \\  jsn_set_super_property(s0, s12, s9, s10, s11) except L0
        \\
    );
}

test "get_reference and put_reference read and write a private name" {
    try expect_method_reference(2,
        \\  s9 = 0xfffa000000000000
        \\  s8 = s9
        \\  s9 = s2
        \\  s10 = [s7+16]
        \\  s11 = jsn_private_get(s0, s9, s10) except L0
        \\  jsn_private_set(s0, s9, s10, s11) except L0
        \\
    );
}

test "get_reference and put_reference read and write an ordinary property" {
    try expect_method_reference(3,
        \\  s9 = 0xfffa000000000000
        \\  s8 = s9
        \\  s9 = global 2
        \\  s9 = [s9+0]
        \\  if s9 != 0xfffa000000000004 goto L1
        \\  s11 = data 0
        \\  s12 = 0x1
        \\  jsn_throw_uninitialized(s0, s11, s12) except L0
        \\L1:
        \\  s11 = global 4
        \\  s12 = data 1
        \\  s13 = 0x1
        \\  s10 = jsn_string_constant(s0, s11, s12, s13)
        \\  s11 = jsn_get_property(s0, s9, s10) except L0
        \\  jsn_set_property(s0, s9, s10, s11) except L0
        \\
    );
}

test "get_reference and put_reference read and write a computed property" {
    try expect_method_reference(4,
        \\  s9 = 0xfffa000000000000
        \\  s8 = s9
        \\  s9 = global 2
        \\  s9 = [s9+0]
        \\  if s9 != 0xfffa000000000004 goto L1
        \\  s11 = data 0
        \\  s12 = 0x1
        \\  jsn_throw_uninitialized(s0, s11, s12) except L0
        \\L1:
        \\  s10 = s8
        \\  s11 = jsn_get_property(s0, s9, s10) except L0
        \\  jsn_set_property(s0, s9, s10, s11) except L0
        \\
    );
}

test "get_reference and put_reference read and write a binding" {
    try expect_method_reference(5,
        \\  s9 = 0xfffa000000000000
        \\  s8 = s9
        \\  s9 = global 1
        \\  s9 = [s9+0]
        \\  if s9 != 0xfffa000000000004 goto L1
        \\  s10 = data 0
        \\  s11 = 0x1
        \\  jsn_throw_uninitialized(s0, s10, s11) except L0
        \\L1:
        \\  s10 = global 1
        \\  s10 = [s10+0]
        \\  if s10 != 0xfffa000000000004 goto L2
        \\  s11 = data 0
        \\  s12 = 0x1
        \\  jsn_throw_uninitialized(s0, s11, s12) except L0
        \\L2:
        \\  s11 = global 1
        \\  [s11+0] = s9
        \\
    );
}

test "get_reference and put_reference read and write a global" {
    try expect_method_reference(6,
        \\  s9 = 0xfffa000000000000
        \\  s8 = s9
        \\  s11 = global 4
        \\  s12 = data 0
        \\  s13 = 0x1
        \\  s10 = jsn_string_constant(s0, s11, s12, s13)
        \\  s9 = jsn_get_global(s0, s10) except L0
        \\  s11 = global 4
        \\  s12 = data 0
        \\  s13 = 0x1
        \\  s10 = jsn_string_constant(s0, s11, s12, s13)
        \\  jsn_set_global(s0, s10, s9) except L0
        \\
    );
}

test "target_name names an identifier target and leaves a member unnamed" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "let a, o; a; o.p;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const node_1 = fixture_module.expression(&fixture, 1);
    const named = lower_references.target_name(&fixture.function, node_1);
    try expectEqualStrings("a", named.static);
    const node_2 = fixture_module.expression(&fixture, 2);
    const unnamed = lower_references.target_name(&fixture.function, node_2);
    try expect(unnamed == .none);
}

test "compound_operator_function names the runtime function of each compound operator" {
    const operators = [_]syntax_tree.AssignmentOperator{
        .@"+=",  .@"-=",  .@"*=",   .@"/=", .@"%=", .@"**=",
        .@"<<=", .@">>=", .@">>>=", .@"|=", .@"^=", .@"&=",
    };
    const names = [_][]const u8{
        "jsn_add",          "jsn_subtract",    "jsn_multiply",
        "jsn_divide",       "jsn_remainder",   "jsn_exponent",
        "jsn_shift_left",   "jsn_shift_right", "jsn_shift_right_unsigned",
        "jsn_bitwise_or",   "jsn_bitwise_xor", "jsn_bitwise_and",
    };
    for (operators, names) |operator, name| {
        try expectEqualStrings(name, lower_references.compound_operator_function(operator));
    }
}

//
// Lowers the assignment, update or delete that is the expression of the last statement of
// `source` with `lower` into a new slot and checks the text.
//
fn expect_expression_text(
    source: []const u8,
    comptime lower: fn (Allocator, *FunctionLowering, NodeIndex, ir.Slot) Allocator.Error!void,
    expected: []const u8,
) !void {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const items = fixture.parsed.items.items.len;
    const destination = lower_context.new_slot(&fixture.function);
    try lower(gpa, &fixture.function, fixture_module.expression(&fixture, items - 1), destination);
    try fixture_module.expect_text(&fixture, expected);
}

//
// Calls lower_assignment on the assignment expression `node`.
//
fn __lower_assignment_node(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    const fields = lower_context.node_of(function, node).data.assignment_expression;
    try lower_references.lower_assignment(gpa, function, fields, destination);
}

//
// Calls lower_update on the update expression `node`.
//
fn __lower_update_node(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    const fields = lower_context.node_of(function, node).data.update_expression;
    try lower_references.lower_update(gpa, function, fields, destination);
}

//
// Calls lower_delete on the argument of the `delete` expression `node`.
//
fn __lower_delete_node(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    const fields = lower_context.node_of(function, node).data.unary_expression;
    try lower_references.lower_delete(gpa, function, fields.argument, destination);
}

test "lower_assignment evaluates the target, then the value, then writes it" {
    try expect_expression_text("let o; o.p = 1;\n", __lower_assignment_node,
        \\  s9 = global 1
        \\  s9 = [s9+0]
        \\  s11 = global 2
        \\  s12 = data 0
        \\  s13 = 0x1
        \\  s10 = jsn_string_constant(s0, s11, s12, s13)
        \\  s8 = 0x3ff0000000000000
        \\  jsn_set_property(s0, s9, s10, s8) except L0
        \\  s7 = s8
        \\
    );
}

test "lower_assignment names an anonymous function after the name it is assigned to" {
    try expect_expression_text("let f; f = function () {};\n", __lower_assignment_node,
        \\  s9 = data 0
        \\  s10 = 0x0
        \\  s11 = 0xfffa000000000000
        \\  s8 = jsn_function_create(s0, s9, s10, s11)
        \\  s9 = global 1
        \\  [s9+0] = s8
        \\  s7 = s8
        \\
    );
}

test "lower_assignment destructures an object or array pattern" {
    try expect_expression_text("let a; [a] = [1];\n", __lower_assignment_node,
        \\  s9 = jsn_array_create(s0)
        \\  s10 = 0x3ff0000000000000
        \\  jsn_array_append(s0, s9, s10)
        \\  s8 = s9
        \\  s9 = jsn_get_iterator(s0, s8) except L0
        \\  s10 = jsn_iterator_step(s0, s9) except L1
        \\  if s10 != 0xfffa000000000004 goto L2
        \\  s10 = 0xfffa000000000000
        \\L2:
        \\  s11 = global 1
        \\  [s11+0] = s10
        \\  jsn_iterator_close(s0, s9) except L0
        \\  jump L3
        \\L1:
        \\  s11 = jsn_catch_completion(s0)
        \\  jsn_iterator_close_completion(s0, s9, s11) except L0
        \\  jsn_rethrow(s0, s11) except L0
        \\L3:
        \\  s7 = s8
        \\
    );
    try expect_expression_text("let a; ({ a } = {});\n", __lower_assignment_node,
        \\  s9 = jsn_object_create(s0)
        \\  s8 = s9
        \\  s9 = jsn_require_object_coercible(s0, s8) except L0
        \\  s13 = global 2
        \\  s14 = data 0
        \\  s15 = 0x1
        \\  s10 = jsn_string_constant(s0, s13, s14, s15)
        \\  s11 = jsn_get_property(s0, s9, s10) except L0
        \\  s13 = global 1
        \\  [s13+0] = s11
        \\  s7 = s8
        \\
    );
}

test "lower_assignment assigns with || only when the target is falsy" {
    try expect_expression_text("let a; a ||= 1;\n", __lower_assignment_node,
        \\  s8 = global 1
        \\  s8 = [s8+0]
        \\  s9 = jsn_to_boolean(s0, s8)
        \\  if s9 == 0xfffa000000000003 goto L1
        \\  s8 = 0x3ff0000000000000
        \\  s9 = global 1
        \\  [s9+0] = s8
        \\L1:
        \\  s7 = s8
        \\
    );
}

test "lower_assignment assigns with && only when the target is truthy" {
    try expect_expression_text("let a; a &&= 1;\n", __lower_assignment_node,
        \\  s8 = global 1
        \\  s8 = [s8+0]
        \\  s9 = jsn_to_boolean(s0, s8)
        \\  if s9 == 0xfffa000000000002 goto L1
        \\  s8 = 0x3ff0000000000000
        \\  s9 = global 1
        \\  [s9+0] = s8
        \\L1:
        \\  s7 = s8
        \\
    );
}

test "lower_assignment assigns with ?? only when the target is null or undefined" {
    try expect_expression_text("let o, k; o[k] ??= 1;\n", __lower_assignment_node,
        \\  s9 = global 2
        \\  s9 = [s9+0]
        \\  s10 = global 1
        \\  s10 = [s10+0]
        \\  s8 = jsn_get_property(s0, s9, s10) except L0
        \\  if s8 == 0xfffa000000000000 goto L2
        \\  if s8 == 0xfffa000000000001 goto L2
        \\  jump L1
        \\L2:
        \\  s8 = 0x3ff0000000000000
        \\  jsn_set_property(s0, s9, s10, s8) except L0
        \\L1:
        \\  s7 = s8
        \\
    );
}

test "lower_assignment reads, combines and writes a compound assignment" {
    try expect_expression_text("g -= 1;\n", __lower_assignment_node,
        \\  s11 = global 1
        \\  s12 = data 0
        \\  s13 = 0x1
        \\  s10 = jsn_string_constant(s0, s11, s12, s13)
        \\  s8 = jsn_get_global(s0, s10) except L0
        \\  s9 = 0x3ff0000000000000
        \\  s8 = jsn_subtract(s0, s8, s9) except L0
        \\  s11 = global 1
        \\  s12 = data 0
        \\  s13 = 0x1
        \\  s10 = jsn_string_constant(s0, s11, s12, s13)
        \\  jsn_set_global(s0, s10, s8) except L0
        \\  s7 = s8
        \\
    );
}

test "lower_update gives the new value before and the converted old value after" {
    try expect_expression_text("let a; ++a;\n", __lower_update_node,
        \\  s8 = global 1
        \\  s8 = [s8+0]
        \\  s8 = jsn_to_numeric(s0, s8) except L0
        \\  s9 = jsn_increment(s0, s8) except L0
        \\  s10 = global 1
        \\  [s10+0] = s9
        \\  s7 = s9
        \\
    );
    try expect_expression_text("let o; o.p--;\n", __lower_update_node,
        \\  s8 = global 1
        \\  s8 = [s8+0]
        \\  s10 = global 2
        \\  s11 = data 0
        \\  s12 = 0x1
        \\  s9 = jsn_string_constant(s0, s10, s11, s12)
        \\  s10 = jsn_get_property(s0, s8, s9) except L0
        \\  s10 = jsn_to_numeric(s0, s10) except L0
        \\  s11 = jsn_decrement(s0, s10) except L0
        \\  jsn_set_property(s0, s8, s9, s11) except L0
        \\  s7 = s10
        \\
    );
}

test "lower_delete deletes a member and gives TRUE for anything else" {
    try expect_expression_text("let o; delete o.p;\n", __lower_delete_node,
        \\  s8 = global 1
        \\  s8 = [s8+0]
        \\  s10 = global 2
        \\  s11 = data 0
        \\  s12 = 0x1
        \\  s9 = jsn_string_constant(s0, s10, s11, s12)
        \\  s7 = jsn_delete_property(s0, s8, s9) except L0
        \\
    );
    try expect_expression_text("delete 1;\n", __lower_delete_node,
        \\  s7 = 0x3ff0000000000000
        \\  s7 = 0xfffa000000000003
        \\
    );
}

test "lower_delete gives TRUE when a ?. chain short-circuits" {
    try expect_expression_text("let o; delete o?.p.q;\n", __lower_delete_node,
        \\  s10 = global 1
        \\  s10 = [s10+0]
        \\  if s10 == 0xfffa000000000000 goto L1
        \\  if s10 == 0xfffa000000000001 goto L1
        \\  s12 = global 2
        \\  s13 = data 0
        \\  s14 = 0x1
        \\  s11 = jsn_string_constant(s0, s12, s13, s14)
        \\  s8 = jsn_get_property(s0, s10, s11) except L0
        \\  s10 = global 3
        \\  s11 = data 1
        \\  s12 = 0x1
        \\  s9 = jsn_string_constant(s0, s10, s11, s12)
        \\  s7 = jsn_delete_property(s0, s8, s9) except L0
        \\  jump L2
        \\L1:
        \\  s7 = 0xfffa000000000003
        \\L2:
        \\
    );
}

test "lower_delete throws a ReferenceError for a super property" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, class_source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    var method: FunctionLowering = undefined;
    const scope = fixture_module.nth_function_scope(&fixture, 2);
    try fixture_module.open_function(gpa, &fixture, &method, scope);
    const node = method_expression(&fixture, 8);
    const argument = lower_context.node_of(&method, node).data.unary_expression.argument;
    const destination = lower_context.new_slot(&method);
    try lower_references.lower_delete(gpa, &method, argument, destination);
    try fixture_module.expect_function_text(&fixture, &method,
        \\  s9 = 0xfffa000000000000
        \\  s8 = s9
        \\  s10 = s2
        \\  s12 = global 4
        \\  s13 = data 0
        \\  s14 = 0x1
        \\  s11 = jsn_string_constant(s0, s12, s13, s14)
        \\  s12 = data 1
        \\  s13 = 0x21
        \\  jsn_throw_reference_error(s0, s12, s13) except L0
        \\
    );
}

test "lower_assignment writes a super property through the home object" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, class_source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    var method: FunctionLowering = undefined;
    const scope = fixture_module.nth_function_scope(&fixture, 2);
    try fixture_module.open_function(gpa, &fixture, &method, scope);
    const node = method_expression(&fixture, 7);
    const fields = lower_context.node_of(&method, node).data.assignment_expression;
    const destination = lower_context.new_slot(&method);
    try lower_references.lower_assignment(gpa, &method, fields, destination);
    try fixture_module.expect_function_text(&fixture, &method,
        \\  s9 = 0xfffa000000000000
        \\  s8 = s9
        \\  s11 = s2
        \\  s13 = global 4
        \\  s14 = data 0
        \\  s15 = 0x1
        \\  s12 = jsn_string_constant(s0, s13, s14, s15)
        \\  s10 = 0x3ff0000000000000
        \\  s13 = jsn_function_home_object(s0, s1)
        \\  jsn_set_super_property(s0, s13, s11, s12, s10) except L0
        \\  s9 = s10
        \\
    );
}

test "a compound assignment, an update and a logical assignment leave the key to the read and the write" {
    // V8 checks the base and converts the key at the read and again at the write, so node
    // calls a key's toString twice for `o[k] += 1`; no conversion comes before the read.
    try fixture_module.expect_calls_in_order(
        "let o = {}, k = 'p';\no[k] += 1;\no[k]++;\no[k] ??= 2;\n",
        &.{ "jsn_get_property", "jsn_set_property", "jsn_get_property", "jsn_set_property", "jsn_get_property", "jsn_set_property" },
    );
    try fixture_module.expect_no_call("let o = {}, k = 'p';\no[k] += 1;\no[k]++;\no[k] ??= 2;\n", "jsn_to_property_key");
}

//
// Lowers the assignment or delete that is the expression of the last statement of `source` as
// non-strict code, with `lower` into a new slot, and checks the text.
//
fn expect_non_strict_expression_text(
    source: []const u8,
    comptime lower: fn (Allocator, *FunctionLowering, NodeIndex, ir.Slot) Allocator.Error!void,
    expected: []const u8,
) !void {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    fixture.function.is_non_strict = true;
    const items = fixture.parsed.items.items.len;
    const destination = lower_context.new_slot(&fixture.function);
    try lower(gpa, &fixture.function, fixture_module.expression(&fixture, items - 1), destination);
    try fixture_module.expect_text(&fixture, expected);
}

test "non-strict code writes and deletes with the non-strict runtime functions" {
    try expect_non_strict_expression_text("let o; o.p = 1;\n", __lower_assignment_node,
        \\  s9 = global 1
        \\  s9 = [s9+0]
        \\  s11 = global 2
        \\  s12 = data 0
        \\  s13 = 0x1
        \\  s10 = jsn_string_constant(s0, s11, s12, s13)
        \\  s8 = 0x3ff0000000000000
        \\  jsn_set_property_non_strict(s0, s9, s10, s8) except L0
        \\  s7 = s8
        \\
    );
    try expect_non_strict_expression_text("undeclared = 1;\n", __lower_assignment_node,
        \\  s8 = 0x3ff0000000000000
        \\  s10 = global 1
        \\  s11 = data 0
        \\  s12 = 0xa
        \\  s9 = jsn_string_constant(s0, s10, s11, s12)
        \\  jsn_set_global_non_strict(s0, s9, s8) except L0
        \\  s7 = s8
        \\
    );
    try expect_non_strict_expression_text("let o; delete o.p;\n", __lower_delete_node,
        \\  s8 = global 1
        \\  s8 = [s8+0]
        \\  s10 = global 2
        \\  s11 = data 0
        \\  s12 = 0x1
        \\  s9 = jsn_string_constant(s0, s10, s11, s12)
        \\  s7 = jsn_delete_property_non_strict(s0, s8, s9) except L0
        \\
    );
}

//
// Lowers the assignment or update that is the expression of the last statement of `source`
// after `retarget` has moved a call of the tree into its target, as the TypeScript parser reads
// `f() = x` and `f()++`, and returns the text of the function, owned by the caller.
//
fn call_target_text(
    gpa: Allocator,
    source: []const u8,
    comptime retarget: fn (*syntax_tree.Tree, NodeIndex) void,
    comptime lower: fn (Allocator, *FunctionLowering, NodeIndex, ir.Slot) Allocator.Error!void,
) ![]u8 {
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const items = fixture.parsed.items.items.len;
    const node = fixture_module.expression(&fixture, items - 1);
    retarget(&fixture.parsed.tree, node);
    const destination = lower_context.new_slot(&fixture.function);
    try lower(gpa, &fixture.function, node, destination);
    return fixture_module.finish_text(gpa, &fixture);
}

//
// Swaps the sides of the assignment `node`, `x = f()`, so its target is the call.
//
fn swap_assignment(tree: *syntax_tree.Tree, node: NodeIndex) void {
    const fields = &tree.nodes.items[node].data.assignment_expression;
    const left = fields.left;
    fields.left = fields.right;
    fields.right = left;
}

//
// Makes the update `node`'s argument the call that the sequence `f(), x++` holds before it.
//
fn call_into_update(tree: *syntax_tree.Tree, node: NodeIndex) void {
    const sequence = tree.nodes.items[node].data.sequence_expression;
    const call = tree.extra.items[sequence.start];
    const update = tree.extra.items[sequence.start + 1];
    tree.nodes.items[update].data.update_expression.argument = call;
}

//
// Calls lower_update on the update that is the second expression of the sequence `node`.
//
fn __lower_sequence_update(
    gpa: Allocator,
    function: *FunctionLowering,
    node: NodeIndex,
    destination: ir.Slot,
) Allocator.Error!void {
    const sequence = lower_context.node_of(function, node).data.sequence_expression;
    const update = function.module.tree.extra.items[sequence.start + 1];
    const fields = lower_context.node_of(function, update).data.update_expression;
    try lower_references.lower_update(gpa, function, fields, destination);
}

test "lower_assignment runs a call target and throws V8's ReferenceError before the value" {
    const gpa = std.testing.allocator;
    const text = try call_target_text(gpa, "let x; function f() {} x = f();\n", swap_assignment, __lower_assignment_node);
    defer gpa.free(text);
    const call_at = std.mem.indexOf(u8, text, "jsn_call") orelse return error.TestExpectedCall;
    const throw_at = std.mem.indexOf(u8, text, "jsn_throw_reference_error") orelse return error.TestExpectedThrow;
    try expect(call_at < throw_at);
    try expect(std.mem.indexOf(u8, text, "] = ") == null);
}

test "lower_update runs a call target and throws V8's ReferenceError" {
    const gpa = std.testing.allocator;
    const text = try call_target_text(gpa, "let x; function f() {} f(), x++;\n", call_into_update, __lower_sequence_update);
    defer gpa.free(text);
    try expect(std.mem.indexOf(u8, text, "jsn_call") != null);
    try expect(std.mem.indexOf(u8, text, "jsn_throw_reference_error") != null);
    try expect(std.mem.indexOf(u8, text, "jsn_increment") == null);
}

test "a name in a with statement is looked up at each read and each write" {
    // V8 asks the objects again when it writes, after the right side has run.
    const source = "let o = {}, x = 1;\nwith (o) { x += 1; x = 2; }\n";
    try fixture_module.expect_non_strict_calls_in_order(
        source,
        &.{ "jsn_with_lookup", "jsn_with_get", "jsn_with_lookup", "jsn_with_set_non_strict", "jsn_with_lookup", "jsn_with_set_non_strict" },
    );
}
