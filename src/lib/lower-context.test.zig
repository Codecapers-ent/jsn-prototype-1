//
// Tests lower-context.zig. Each test sets up a module for lowering with the fixture of
// lower-fixture.test.zig, calls one function of lower-context.zig, and checks the tables it fills
// in, the blobs and cells it adds or the instructions it appends, printed as text. Bindings of
// nested functions are reached from a function lowering set up at that function's scope with its
// scope opened, so the slots and environments are the ones lowering really gives them.
//

const std = @import("std");
const ir = @import("ir.zig");
const lower_builder = @import("lower-builder.zig");
const lower_context = @import("lower-context.zig");
const lower_statements = @import("lower-statements.zig");
const scope_analysis = @import("scope-analysis.zig");
const syntax_tree = @import("syntax-tree.zig");
const fixture_module = @import("lower-fixture.test.zig");
const lower_module = @import("lower-module.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectEqualSlices = std.testing.expectEqualSlices;
const Allocator = std.mem.Allocator;
const FunctionFixture = fixture_module.FunctionFixture;
const FunctionLowering = lower_context.FunctionLowering;
const no_index = scope_analysis.no_index;
const values = ir.values;

//
// A module with a function `outer` holding `a`, a function `middle` in it holding `b`, and an
// arrow function in `middle` that reads both, so `a` and `b` live in environments two and one
// links out from the arrow function. Scopes: 0 module, 1 outer, 2 middle, 3 the arrow function.
//
const nested_source =
    \\function outer() { let a = 1; function middle() { let b = 2; return () => a + b; } }
    \\
;

//
// Returns the index of the first binding named `name`.
//
fn binding_named(fixture: *const FunctionFixture, name: []const u8) u32 {
    for (fixture.analysis.bindings.items, 0..) |binding, index| {
        if (std.mem.eql(u8, binding.name, name)) {
            return @intCast(index);
        }
    }
    unreachable;
}

//
// Sets up `function` to lower the function whose scope is `scope` in the fixture's module, with
// that scope opened and its closure environment in a slot when it reads one, as a compiled
// function's prologue does.
//
fn open_function(
    gpa: Allocator,
    fixture: *FunctionFixture,
    function: *FunctionLowering,
    scope: u32,
) !void {
    lower_context.init_function_lowering(function, &fixture.module, scope, .normal);
    if (fixture.analysis.scopes.items[scope].needs_closure_environment) {
        function.closure_environment = lower_context.new_slot(function);
    }
    _ = try lower_statements.open_scope(gpa, function, scope);
}

//
// Finishes `function` as a new function of the fixture's module and returns its text without the
// exception exit, owned by the caller.
//
fn finish_function_text(
    gpa: Allocator,
    fixture: *FunctionFixture,
    function: *FunctionLowering,
) ![]u8 {
    const id = try lower_context.reserve_function(gpa, &fixture.module);
    try lower_context.finish_function(gpa, function, id);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const lowered = &fixture.module.functions.items[id].function;
    try expect(ir.is_valid_function(lowered));
    for (lowered.instructions) |instruction| {
        if (instruction == .label and instruction.label == 0) {
            break;
        }
        try fixture_module.print_instruction(gpa, &out, instruction);
    }
    return out.toOwnedSlice(gpa);
}

test "init_module_lowering sizes the tables by the analysis and deinit_module_lowering frees them" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "import a from \"m\";\nlet b = a;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const module = &fixture.module;
    try expectEqual(fixture.analysis.bindings.items.len, module.binding_slots.len);
    try expectEqual(fixture.analysis.scopes.items.len, module.environment_slots.len);
    try expectEqual(fixture.analysis.scopes.items.len, module.is_derived_constructor.len);
    try expectEqual(fixture.analysis.global_count, module.global_count);
    try expectEqual(no_index, module.binding_slots[0]);
    try expectEqual(no_index, module.module_index_data);
}

test "init_module_lowering frees what it took when an allocation fails" {
    const gpa = std.testing.allocator;
    var parsed: fixture_module.ParsedModule = undefined;
    try fixture_module.parse_source(gpa, "let a = 1;\n", &parsed);
    defer fixture_module.deinit_parsed(gpa, &parsed);
    var analysis: scope_analysis.Analysis = undefined;
    try scope_analysis.analyse_module(gpa, &parsed.tree, parsed.items.items, &analysis);
    defer scope_analysis.deinit_analysis(gpa, &analysis);
    try std.testing.checkAllAllocationFailures(gpa, __init_module_once, .{
        &parsed.tree,
        &analysis,
    });
}

//
// Sets up and frees one module lowering, for the allocation failure test.
//
fn __init_module_once(
    gpa: Allocator,
    tree: *const syntax_tree.Tree,
    analysis: *const scope_analysis.Analysis,
) !void {
    var module: lower_context.ModuleLowering = undefined;
    try lower_context.init_module_lowering(gpa, &module, tree, analysis);
    lower_context.deinit_module_lowering(gpa, &module);
}

test "deinit_module_lowering frees functions, blobs and requests still in the module" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    _ = try lower_context.byte_blob(gpa, &fixture.module, "text");
    _ = try lower_context.add_module_request(gpa, &fixture.module, "m", .{
        .line = 1,
        .column = 1,
    }, true);
    const text = try fixture_module.finish_text(gpa, &fixture);
    gpa.free(text);
    try expectEqual(@as(usize, 1), fixture.module.functions.items.len);
}

test "add_module_request adds each specifier once and marks it static when a static import does" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const module = &fixture.module;
    const first = try lower_context.add_module_request(gpa, module, "./a.js", .{
        .line = 2,
        .column = 3,
    }, false);
    const second = try lower_context.add_module_request(gpa, module, "./b.js", .{
        .line = 4,
        .column = 1,
    }, true);
    const again = try lower_context.add_module_request(gpa, module, "./a.js", .{
        .line = 9,
        .column = 9,
    }, true);
    try expectEqual(@as(u32, 0), first);
    try expectEqual(@as(u32, 1), second);
    try expectEqual(first, again);
    try expect(module.requests.items[0].is_static);
    try expectEqual(@as(u64, 2), module.requests.items[0].location.line);
    try expectEqualStrings("./b.js", module.requests.items[1].specifier);
    try expectEqual(no_index, module.request_index_data.items[1]);
}

//
// Checks a specifier under other attributes is a request of its own, that the same attributes give
// the same request, and that add_module_request finds only the one without attributes.
//
test "add_attributed_request keeps one request for each set of attributes" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const module = &fixture.module;
    const place: @TypeOf(module.requests.items[0].location) = .{
        .line = 1,
        .column = 1,
    };
    const json = [_]syntax_tree.RequestAttribute{.{
        .key = "type",
        .value = "json",
    }};
    const css = [_]syntax_tree.RequestAttribute{.{
        .key = "type",
        .value = "css",
    }};
    const plain = try lower_context.add_module_request(gpa, module, "./a.ts", place, false);
    const typed = try lower_context.add_attributed_request(gpa, module, "./a.ts", &json, place, false);
    const other = try lower_context.add_attributed_request(gpa, module, "./a.ts", &css, place, false);
    const again = try lower_context.add_attributed_request(gpa, module, "./a.ts", &json, place, true);
    try expectEqual(@as(u32, 0), plain);
    try expectEqual(@as(u32, 1), typed);
    try expectEqual(@as(u32, 2), other);
    try expectEqual(typed, again);
    try expectEqual(plain, try lower_context.add_module_request(gpa, module, "./a.ts", place, false));
    try expect(module.requests.items[1].is_static);
    try expect(!module.requests.items[2].is_static);
    try expectEqualStrings("json", syntax_tree.type_attribute(module.requests.items[1].attributes).?);
}

test "add_module_request frees its copy when an allocation fails" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    try std.testing.checkAllAllocationFailures(gpa, __add_request_once, .{&fixture});
}

//
// Adds a request to a fresh module lowering of the fixture's tree and frees it, for the
// allocation failure test.
//
fn __add_request_once(gpa: Allocator, fixture: *FunctionFixture) !void {
    var module: lower_context.ModuleLowering = undefined;
    try lower_context.init_module_lowering(gpa, &module, &fixture.parsed.tree, &fixture.analysis);
    defer lower_context.deinit_module_lowering(gpa, &module);
    _ = try lower_context.add_module_request(gpa, &module, "./a.js", .{
        .line = 1,
        .column = 1,
    }, true);
    _ = try lower_context.add_attributed_request(gpa, &module, "./a.js", &.{
        .{
            .key = "mode",
            .value = "fast",
        },
        .{
            .key = "type",
            .value = "json",
        },
    }, .{
        .line = 1,
        .column = 1,
    }, true);
}

test "init_function_lowering reserves the exception exit and the return slot" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    try expectEqual(@as(ir.Label, 0), function.throw_label);
    try expectEqual(function.throw_label, function.handler);
    try expectEqual(@as(ir.Slot, ir.parameter_slot_count), function.return_slot);
    try expectEqual(@as(u32, 0), function.function_scope);
    try expectEqual(function.function_scope, function.scope);
    try expectEqual(no_index, function.closure_environment);
    try expectEqual(no_index, function.optional_label);
}

test "deinit_function_lowering frees the control entries left on the stack" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const index = try lower_statements.push_control(gpa, &fixture.function, .finally);
    try fixture.function.control.items[index].exits.append(gpa, .{
        .kind = .return_statement,
        .target = no_index,
    });
    try fixture.function.label_names.append(gpa, "outer");
}

test "tree_of, node_of, string_of, scope_at and binding_at read the module being lowered" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "let name = 1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    try expect(lower_context.tree_of(function) == &fixture.parsed.tree);
    const node = lower_context.node_of(function, fixture_module.top_item(&fixture, 0));
    const declaration = node.data.variable_declaration;
    const declarator = syntax_tree.node_list_items(&fixture.parsed.tree, declaration.declarations);
    const id = lower_context.node_of(function, declarator[0]).data.variable_declarator.id;
    const text = lower_context.node_of(function, id).data.identifier;
    try expectEqualStrings("name", lower_context.string_of(function, text));
    try expectEqual(scope_analysis.ScopeKind.module, lower_context.scope_at(function, 0).kind);
    const binding = fixture.analysis.node_map[id];
    try expectEqualStrings("name", lower_context.binding_at(function, binding).name);
}

test "new_label, new_slot, new_slots, slot_mark and release_slots hand out labels and slots" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    try expectEqual(@as(ir.Label, 1), lower_context.new_label(function));
    const mark = lower_context.slot_mark(function);
    try expectEqual(@as(ir.Slot, 7), mark);
    try expectEqual(@as(ir.Slot, 7), lower_context.new_slot(function));
    try expectEqual(@as(ir.Slot, 8), lower_context.new_slots(function, 3));
    try expectEqual(@as(u32, 11), lower_context.slot_mark(function));
    lower_context.release_slots(function, mark);
    try expectEqual(mark, lower_context.slot_mark(function));
}

test "call, call_infallible, constant, move, place, jump and the branches append instructions" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const label = lower_context.new_label(function);
    const slot = lower_context.new_slot(function);
    try lower_context.constant(gpa, function, slot, 5);
    try lower_context.move(gpa, function, ir.parameter_slots.this, slot);
    try lower_context.call(gpa, function, slot, "jsn_to_number", &.{slot});
    try lower_context.call_infallible(gpa, function, null, "jsn_typeof", &.{slot});
    try lower_context.branch_if_equal(gpa, function, slot, values.true_value, label);
    try lower_context.branch_if_not_equal(gpa, function, slot, values.null_value, label);
    try lower_context.jump(gpa, function, label);
    try lower_context.place(gpa, function, label);
    try fixture_module.expect_text(&fixture,
        \\  s7 = 0x5
        \\  s2 = s7
        \\  s7 = jsn_to_number(s0, s7) except L0
        \\  jsn_typeof(s0, s7)
        \\  if s7 == 0xfffa000000000003 goto L1
        \\  if s7 != 0xfffa000000000001 goto L1
        \\  jump L1
        \\L1:
        \\
    );
}

test "add_data_blob adds a blob that owns its bytes and numbers blobs in order" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const bytes = try gpa.dupe(u8, "abc");
    const id = try lower_context.add_data_blob(gpa, &fixture.module, bytes, 1);
    try expectEqual(@as(ir.DataId, 0), id);
    const blob = fixture.module.data_blobs.items[id];
    try expectEqualStrings("abc", blob.bytes);
    try expectEqual(@as(u32, 1), blob.alignment);
    try expectEqual(@as(usize, 0), blob.function_references.len);
}

test "byte_blob stores each text once" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const first = try lower_context.byte_blob(gpa, &fixture.module, "name");
    const second = try lower_context.byte_blob(gpa, &fixture.module, "other");
    const again = try lower_context.byte_blob(gpa, &fixture.module, "name");
    try expectEqual(first, again);
    try expect(first != second);
    try expectEqual(@as(usize, 2), fixture.module.data_blobs.items.len);
}

test "byte_blob, string_constant_of and the index blobs free what they took when allocations fail" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "import \"m\";\n1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    try std.testing.checkAllAllocationFailures(gpa, __add_blobs_once, .{&fixture});
}

//
// Adds a byte blob, a string constant, both kinds of index blob and a FunctionInfo record to a
// fresh module lowering of the fixture's tree and frees it, for the allocation failure test.
//
fn __add_blobs_once(gpa: Allocator, fixture: *FunctionFixture) !void {
    var module: lower_context.ModuleLowering = undefined;
    try lower_context.init_module_lowering(gpa, &module, &fixture.parsed.tree, &fixture.analysis);
    defer lower_context.deinit_module_lowering(gpa, &module);
    _ = try lower_context.byte_blob(gpa, &module, "bytes");
    _ = try lower_context.string_constant_of(gpa, &module, "string");
    _ = try lower_context.module_index_blob(gpa, &module);
    _ = try lower_context.add_module_request(gpa, &module, "m", .{
        .line = 1,
        .column = 1,
    }, true);
    _ = try lower_context.request_index_blob(gpa, &module, 0);
    _ = try lower_context.function_info_blob(gpa, &module, 0, .normal, 0, 1, "f");
}

test "function_info_blob frees its record when an allocation fails" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    try std.testing.checkAllAllocationFailures(gpa, __add_function_info_once, .{&fixture});
}

//
// Adds one FunctionInfo record to a fresh module lowering of the fixture's tree and frees it, for
// the allocation failure test.
//
fn __add_function_info_once(gpa: Allocator, fixture: *FunctionFixture) !void {
    var module: lower_context.ModuleLowering = undefined;
    try lower_context.init_module_lowering(gpa, &module, &fixture.parsed.tree, &fixture.analysis);
    defer lower_context.deinit_module_lowering(gpa, &module);
    _ = try lower_context.function_info_blob(gpa, &module, 0, .normal, 0, 0, "");
}

test "new_global numbers cells after the module's bindings" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "let a = 1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const before = fixture.analysis.global_count;
    try expectEqual(before, lower_context.new_global(&fixture.module));
    try expectEqual(before + 1, lower_context.new_global(&fixture.module));
    try expectEqual(before + 2, fixture.module.global_count);
}

test "string_constant_of gives each string one cell and one blob" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const first = try lower_context.string_constant_of(gpa, &fixture.module, "hello");
    const again = try lower_context.string_constant_of(gpa, &fixture.module, "hello");
    const other = try lower_context.string_constant_of(gpa, &fixture.module, "world");
    try expectEqual(first.global, again.global);
    try expectEqual(first.data, again.data);
    try expect(first.global != other.global);
    try expectEqualStrings("hello", fixture.module.data_blobs.items[first.data].bytes);
}

//
// Checks a string constant outlives the text it was made from, since lower_top_level_await frees
// the text it builds before finish_lowered_module copies the names. The test overwrites the text
// after the call and reads the name the module kept.
//
test "string_constant_of keeps a name of its own once the caller's text is gone" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    var text = "hello".*;
    _ = try lower_context.string_constant_of(gpa, &fixture.module, &text);
    @memset(&text, 'x');
    try expectEqual(1, fixture.module.string_names.count());
    try expectEqualStrings("hello", fixture.module.string_names.keys()[0]);
}

test "load_constant_arguments, load_string, load_data_address and load_global_address work" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const slot = lower_context.new_slot(function);
    try lower_context.load_string(gpa, function, slot, "hi");
    const constant = try lower_context.string_constant_of(gpa, &fixture.module, "hi");
    const first = try lower_context.load_constant_arguments(
        gpa,
        function,
        constant.global,
        constant.data,
    );
    try expectEqual(@as(ir.Slot, 8), first);
    try lower_context.load_data_address(gpa, function, slot, constant.data);
    try lower_context.load_global_address(gpa, function, slot, constant.global);
    try fixture_module.expect_text(&fixture,
        \\  s8 = global 1
        \\  s9 = data 0
        \\  s10 = 0x2
        \\  s7 = jsn_string_constant(s0, s8, s9, s10)
        \\  s8 = global 1
        \\  s9 = data 0
        \\  s10 = 0x2
        \\  s7 = data 0
        \\  s7 = global 1
        \\
    );
}

test "load_bytes_arguments and throw_with_message pass a text as its address and length" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const first = try lower_context.load_bytes_arguments(gpa, function, "abc");
    try expectEqual(@as(ir.Slot, 7), first);
    try lower_context.throw_with_message(gpa, function, "jsn_throw_type_error", "abc");
    try expectEqual(@as(u32, 9), lower_context.slot_mark(function));
    try fixture_module.expect_text(&fixture,
        \\  s7 = data 0
        \\  s8 = 0x3
        \\  s9 = data 0
        \\  s10 = 0x3
        \\  jsn_throw_type_error(s0, s9, s10) except L0
        \\
    );
}

test "module_index_blob and request_index_blob add one blob each with the patch the linker fills" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const module = &fixture.module;
    const own = try lower_context.module_index_blob(gpa, module);
    try expectEqual(own, try lower_context.module_index_blob(gpa, module));
    _ = try lower_context.add_module_request(gpa, module, "a", .{
        .line = 1,
        .column = 1,
    }, false);
    const request = try lower_context.request_index_blob(gpa, module, 0);
    try expectEqual(request, try lower_context.request_index_blob(gpa, module, 0));
    try expectEqual(@as(usize, 2), module.data_patches.items.len);
    try expectEqual(own, module.data_patches.items[0].data);
    try expect(module.data_patches.items[0].module == .own);
    try expectEqual(@as(u32, 0), module.data_patches.items[1].module.request);
    try expectEqual(@as(usize, 8), module.data_blobs.items[request].bytes.len);
    try expectEqual(@as(u32, 8), module.data_blobs.items[request].alignment);
}

test "load_blob_word loads the word a blob holds" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const data = try lower_context.module_index_blob(gpa, &fixture.module);
    const slot = lower_context.new_slot(&fixture.function);
    try lower_context.load_blob_word(gpa, &fixture.function, slot, data);
    try fixture_module.expect_text(&fixture,
        \\  s7 = data 0
        \\  s7 = [s7+0]
        \\
    );
}

test "function_info_blob lays out the record of runtime-abi.md" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const module = &fixture.module;
    // The record holds the flags it is given: strict mode code passes is_strict, and a
    // non-strict function leaves it out.
    const flags = lower_context.function_flags.is_strict | lower_context.function_flags.has_simple_parameters;
    const data = try lower_context.function_info_blob(gpa, module, 3, .generator, flags, 2, "gen");
    const blob = module.data_blobs.items[data];
    try expectEqual(@as(usize, 56), blob.bytes.len);
    try expectEqual(@as(u32, 8), blob.alignment);
    try expectEqual(@as(u32, 5), std.mem.readInt(u32, blob.bytes[8..12], .little));
    try expectEqual(@as(u32, 3), std.mem.readInt(u32, blob.bytes[12..16], .little));
    try expectEqual(@as(u32, 2), std.mem.readInt(u32, blob.bytes[16..20], .little));
    try expectEqual(@as(u32, 3), std.mem.readInt(u32, blob.bytes[20..24], .little));
    try expectEqualSlices(u8, &(.{0} ** 16), blob.bytes[32..48]);
    try expectEqualStrings("gen", blob.bytes[48..51]);
    try expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0 }, blob.bytes[51..56]);
    try expectEqual(@as(u32, 0), blob.function_references[0].offset);
    try expectEqual(@as(ir.FunctionId, 3), blob.function_references[0].function);
    const patch = module.data_patches.items[module.data_patches.items.len - 1];
    try expectEqual(data, patch.data);
    try expectEqual(@as(u32, 24), patch.offset);
}

test "function_info_blob leaves the strict flag off for non-strict code" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const module = &fixture.module;
    const flags = lower_context.function_flags.has_simple_parameters;
    const data = try lower_context.function_info_blob(gpa, module, 3, .normal, flags, 0, "f");
    const blob = module.data_blobs.items[data];
    try expectEqual(@as(u32, 2), std.mem.readInt(u32, blob.bytes[12..16], .little));
}

test "reserve_function and finish_function store the finished function under its id" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const first = try lower_context.reserve_function(gpa, &fixture.module);
    try expectEqual(@as(ir.FunctionId, 0), first);
    try expectEqual(@as(usize, 0), fixture.module.functions.items[0].function.instructions.len);
    const text = try fixture_module.finish_text(gpa, &fixture);
    defer gpa.free(text);
    try expectEqualStrings(
        \\L0:
        \\  s7 = 0xfffa000000000005
        \\  return s7
        \\
    , text);
    try expectEqual(@as(ir.FunctionId, 1), fixture.module.functions.items[1].function.id);
}

test "innermost_environment_scope finds the nearest scope with an environment in the function" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, nested_source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    var outer: FunctionLowering = undefined;
    lower_context.init_function_lowering(&outer, &fixture.module, 1, .normal);
    defer lower_context.deinit_function_lowering(gpa, &outer);
    defer lower_builder.deinit_builder(gpa, &outer.builder);
    try expectEqual(@as(u32, 1), lower_context.innermost_environment_scope(&outer, 1));
    var arrow: FunctionLowering = undefined;
    lower_context.init_function_lowering(&arrow, &fixture.module, 3, .arrow);
    defer lower_context.deinit_function_lowering(gpa, &arrow);
    defer lower_builder.deinit_builder(gpa, &arrow.builder);
    try expectEqual(no_index, lower_context.innermost_environment_scope(&arrow, 3));
    try expectEqual(no_index, lower_context.innermost_environment_scope(&fixture.function, 0));
}

test "innermost_environment_scope walks out of scopes with no environment" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa,
        \\function outer() { let a = 1; { let b; } return () => a; }
        \\
    , &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    try expectEqual(scope_analysis.ScopeKind.block, fixture.analysis.scopes.items[2].kind);
    var outer: FunctionLowering = undefined;
    lower_context.init_function_lowering(&outer, &fixture.module, 1, .normal);
    defer lower_context.deinit_function_lowering(gpa, &outer);
    defer lower_builder.deinit_builder(gpa, &outer.builder);
    try expectEqual(@as(u32, 1), lower_context.innermost_environment_scope(&outer, 2));
}

test "current_environment gives the scope's environment, the closure environment or 0" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, nested_source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    var outer: FunctionLowering = undefined;
    try open_function(gpa, &fixture, &outer, 1);
    defer lower_context.deinit_function_lowering(gpa, &outer);
    const environment = try lower_context.current_environment(gpa, &outer, 1);
    try expectEqual(fixture.module.environment_slots[1], environment);
    const outer_text = try finish_function_text(gpa, &fixture, &outer);
    defer gpa.free(outer_text);
    var arrow: FunctionLowering = undefined;
    try open_function(gpa, &fixture, &arrow, 3);
    defer lower_context.deinit_function_lowering(gpa, &arrow);
    const arrow_environment = try lower_context.current_environment(gpa, &arrow, 3);
    try expectEqual(arrow.closure_environment, arrow_environment);
    const arrow_text = try finish_function_text(gpa, &fixture, &arrow);
    defer gpa.free(arrow_text);
    const slot = try lower_context.current_environment(gpa, &fixture.function, 0);
    try expectEqual(@as(ir.Slot, 7), slot);
    try fixture_module.expect_text(&fixture,
        \\  s7 = 0x0
        \\
    );
}

test "environment_hops counts the environments between a function and an outer scope" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, nested_source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    var arrow: FunctionLowering = undefined;
    lower_context.init_function_lowering(&arrow, &fixture.module, 3, .arrow);
    defer lower_context.deinit_function_lowering(gpa, &arrow);
    defer lower_builder.deinit_builder(gpa, &arrow.builder);
    try expectEqual(@as(u32, 0), lower_context.environment_hops(&arrow, 2));
    try expectEqual(@as(u32, 1), lower_context.environment_hops(&arrow, 1));
}

test "binding_place reaches a cell, a frame slot, the callee or an environment slot" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, nested_source, &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const outer_binding = binding_named(&fixture, "outer");
    const place = try lower_context.binding_place(gpa, &fixture.function, outer_binding);
    try expectEqual(fixture.analysis.bindings.items[outer_binding].global, place.global);
    var outer: FunctionLowering = undefined;
    try open_function(gpa, &fixture, &outer, 1);
    defer lower_context.deinit_function_lowering(gpa, &outer);
    const middle = binding_named(&fixture, "middle");
    const frame = try lower_context.binding_place(gpa, &outer, middle);
    try expectEqual(fixture.module.binding_slots[middle], frame.frame);
    const a = binding_named(&fixture, "a");
    const own = try lower_context.binding_place(gpa, &outer, a);
    try expectEqual(fixture.module.environment_slots[1], own.environment.base);
    try expectEqual(@as(u32, 16), own.environment.offset);
    const outer_text = try finish_function_text(gpa, &fixture, &outer);
    defer gpa.free(outer_text);
    var arrow: FunctionLowering = undefined;
    try open_function(gpa, &fixture, &arrow, 3);
    defer lower_context.deinit_function_lowering(gpa, &arrow);
    const b = binding_named(&fixture, "b");
    const near = try lower_context.binding_place(gpa, &arrow, b);
    try expectEqual(arrow.closure_environment, near.environment.base);
    const far = try lower_context.binding_place(gpa, &arrow, a);
    try expectEqual(@as(u32, 16), far.environment.offset);
    const arrow_text = try finish_function_text(gpa, &fixture, &arrow);
    defer gpa.free(arrow_text);
    try expectEqualStrings(
        \\  s8 = [s7+8]
        \\
    , arrow_text);
}

test "binding_place gives the callee slot for a function expression's own name" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "(function f() { return f; });\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    var inner: FunctionLowering = undefined;
    try open_function(gpa, &fixture, &inner, 1);
    defer lower_context.deinit_function_lowering(gpa, &inner);
    const place = try lower_context.binding_place(gpa, &inner, binding_named(&fixture, "f"));
    try expectEqual(ir.parameter_slots.callee, place.frame);
    const text = try finish_function_text(gpa, &fixture, &inner);
    gpa.free(text);
}

test "load_place and store_place read and write a frame slot, a cell and an environment slot" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const slot = lower_context.new_slot(function);
    try lower_context.load_place(gpa, function, slot, .{ .frame = 2 });
    try lower_context.load_place(gpa, function, slot, .{ .global = 4 });
    try lower_context.load_place(gpa, function, slot, .{
        .environment = .{
            .base = 3,
            .offset = 24,
        },
    });
    try lower_context.store_place(gpa, function, .{ .frame = 2 }, slot);
    try lower_context.store_place(gpa, function, .{ .global = 4 }, slot);
    try lower_context.store_place(gpa, function, .{
        .environment = .{
            .base = 3,
            .offset = 24,
        },
    }, slot);
    try fixture_module.expect_text(&fixture,
        \\  s7 = s2
        \\  s7 = global 4
        \\  s7 = [s7+0]
        \\  s7 = [s3+24]
        \\  s2 = s7
        \\  s8 = global 4
        \\  [s8+0] = s7
        \\  [s3+24] = s7
        \\
    );
}

test "needs_initialization_check checks TDZ kinds unless the read follows the declaration" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa,
        \\x; let x = 1; x; var v; v;
        \\import i from "m";
        \\switch (1) { case 1: let s; s; }
        \\function f(p, q = p) { p; q; x; }
        \\function g(r) { r; }
        \\class K {}
        \\
    , &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const x = binding_named(&fixture, "x");
    const before = fixture_module.expression(&fixture, 0);
    const after = fixture_module.expression(&fixture, 2);
    try expect(lower_context.needs_initialization_check(function, x, before));
    try expect(!lower_context.needs_initialization_check(function, x, after));
    try expect(lower_context.needs_initialization_check(function, x, no_index));
    const v = binding_named(&fixture, "v");
    try expect(!lower_context.needs_initialization_check(function, v, no_index));
    const i = binding_named(&fixture, "i");
    try expect(lower_context.needs_initialization_check(function, i, after));
    const s = binding_named(&fixture, "s");
    try expect(lower_context.needs_initialization_check(function, s, after));
    var inner_name: u32 = no_index;
    for (fixture.analysis.bindings.items, 0..) |binding, index| {
        if (binding.kind == .class_name) {
            inner_name = @intCast(index);
        }
    }
    try expect(lower_context.needs_initialization_check(function, inner_name, after));
    const last_node: u32 = @intCast(fixture.parsed.tree.nodes.items.len - 1);
    var inner: FunctionLowering = undefined;
    const f_scope = fixture.analysis.node_map[fixture_module.top_item(&fixture, 7)];
    lower_context.init_function_lowering(&inner, &fixture.module, f_scope, .normal);
    defer lower_context.deinit_function_lowering(gpa, &inner);
    defer lower_builder.deinit_builder(gpa, &inner.builder);
    const p = binding_named(&fixture, "p");
    try expect(lower_context.needs_initialization_check(&inner, p, no_index));
    try expect(!lower_context.needs_initialization_check(&inner, p, last_node));
    try expect(lower_context.needs_initialization_check(&inner, x, last_node));
    const r = binding_named(&fixture, "r");
    try expect(!lower_context.needs_initialization_check(&inner, r, no_index));
}

test "check_initialized throws a ReferenceError naming the binding, or default for the hidden one" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "let x = 1;\nexport default 2;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const slot = lower_context.new_slot(function);
    try lower_context.check_initialized(gpa, function, slot, binding_named(&fixture, "x"));
    try lower_context.check_initialized(gpa, function, slot, binding_named(&fixture, ""));
    try fixture_module.expect_text(&fixture,
        \\  if s7 != 0xfffa000000000004 goto L1
        \\  s8 = data 0
        \\  s9 = 0x1
        \\  jsn_throw_uninitialized(s0, s8, s9) except L0
        \\L1:
        \\  if s7 != 0xfffa000000000004 goto L2
        \\  s8 = data 1
        \\  s9 = 0x7
        \\  jsn_throw_uninitialized(s0, s8, s9) except L0
        \\L2:
        \\
    );
    try expectEqualStrings("default", fixture.module.data_blobs.items[1].bytes);
}

test "read_binding loads a binding and checks it only where its TDZ can still hold" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "x; let x = 1; x;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const slot = lower_context.new_slot(function);
    const x = binding_named(&fixture, "x");
    try lower_context.read_binding(gpa, function, slot, x, fixture_module.expression(&fixture, 2));
    try lower_context.read_binding(gpa, function, slot, x, fixture_module.expression(&fixture, 0));
    try fixture_module.expect_text(&fixture,
        \\  s7 = global 1
        \\  s7 = [s7+0]
        \\  s7 = global 1
        \\  s7 = [s7+0]
        \\  if s7 != 0xfffa000000000004 goto L1
        \\  s8 = data 0
        \\  s9 = 0x1
        \\  jsn_throw_uninitialized(s0, s8, s9) except L0
        \\L1:
        \\
    );
}

test "initialize_binding stores without a check" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "const c = 1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    try lower_context.initialize_binding(gpa, function, binding_named(&fixture, "c"), 2);
    try expectEqual(@as(u32, 7), lower_context.slot_mark(function));
    try fixture_module.expect_text(&fixture,
        \\  s7 = global 1
        \\  [s7+0] = s2
        \\
    );
}

test "assign_binding checks the TDZ, refuses a constant and stores into anything else" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "x; let x = 1; const c = 2; x;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    const function = &fixture.function;
    const x = binding_named(&fixture, "x");
    const c = binding_named(&fixture, "c");
    try lower_context.assign_binding(gpa, function, x, 2, fixture_module.expression(&fixture, 0));
    try lower_context.assign_binding(gpa, function, c, 2, fixture_module.expression(&fixture, 3));
    try lower_context.assign_binding(gpa, function, x, 2, fixture_module.expression(&fixture, 3));
    try fixture_module.expect_text(&fixture,
        \\  s7 = global 2
        \\  s7 = [s7+0]
        \\  if s7 != 0xfffa000000000004 goto L1
        \\  s8 = data 0
        \\  s9 = 0x1
        \\  jsn_throw_uninitialized(s0, s8, s9) except L0
        \\L1:
        \\  s8 = global 2
        \\  [s8+0] = s2
        \\  s7 = data 1
        \\  s8 = 0x1
        \\  jsn_throw_const_assignment(s0, s7, s8) except L0
        \\  s7 = global 2
        \\  [s7+0] = s2
        \\
    );
}

test "set_function_source points a FunctionInfo record at its source text" {
    const gpa = std.testing.allocator;
    var fixture: FunctionFixture = undefined;
    try fixture_module.init_function_fixture(gpa, "1;\n", &fixture);
    defer fixture_module.deinit_function_fixture(gpa, &fixture);
    var module: lower_context.ModuleLowering = undefined;
    try lower_context.init_module_lowering(gpa, &module, &fixture.parsed.tree, &fixture.analysis);
    defer lower_context.deinit_module_lowering(gpa, &module);
    const offsets = lower_context.function_info_offsets;

    // Without an embedded source, nothing changes.
    const plain = try lower_context.function_info_blob(gpa, &module, 0, .normal, 0, 0, "f");
    try lower_context.set_function_source(gpa, &module, plain, 3, 9);
    const plain_bytes = module.data_blobs.items[plain].bytes;
    try std.testing.expectEqual(0, std.mem.readInt(u32, plain_bytes[offsets.source_start..][0..4], .little));
    try std.testing.expectEqual(0, module.data_blobs.items[plain].data_references.len);

    module.source_data = try lower_context.byte_blob(gpa, &module, "x = function f() {};");
    // A function with no source text keeps zeros.
    try lower_context.set_function_source(gpa, &module, plain, 0, 0);
    try std.testing.expectEqual(0, module.data_blobs.items[plain].data_references.len);

    const info = try lower_context.function_info_blob(gpa, &module, 0, .normal, 0, 0, "f");
    try lower_context.set_function_source(gpa, &module, info, 4, 19);
    const blob = module.data_blobs.items[info];
    try std.testing.expectEqual(4, std.mem.readInt(u32, blob.bytes[offsets.source_start..][0..4], .little));
    try std.testing.expectEqual(15, std.mem.readInt(u32, blob.bytes[offsets.source_length..][0..4], .little));
    try std.testing.expectEqual(0, std.mem.readInt(u64, blob.bytes[offsets.source_address..][0..8], .little));
    try std.testing.expectEqual(1, blob.data_references.len);
    try std.testing.expectEqual(offsets.source_address, blob.data_references[0].offset);
    try std.testing.expectEqual(module.source_data.?, blob.data_references[0].data);
}

test "a key that is a number or a string constant as long as the bindings it reads hold one names no method the program does not" {
    const cases = [_]struct { source: []const u8, uses_computed_keys: bool }{
        .{ .source = "const a = [1];\nfor (let i = 0; i < 1; i++) a[i];\n", .uses_computed_keys = false },
        .{ .source = "const a = [1];\nlet i = 0;\ni = i + 1;\na[i];\n", .uses_computed_keys = false },
        .{ .source = "const a = [1];\nlet i = 0;\ni += 2;\ni -= 1;\na[i - 1];\na[-i];\n", .uses_computed_keys = false },
        .{ .source = "var j;\nconst a = [1];\na[j];\n", .uses_computed_keys = false },
        .{ .source = "let i = 0, j = 0;\ni = j + 1;\nj = i + 1;\n[1][i];\n", .uses_computed_keys = false },
        .{ .source = "let i = 0;\n({ [i]: globalThis.b } = {});\ni in {};\n", .uses_computed_keys = false },
        .{ .source = "let i = 0;\n[1][i ? 1 : (2, 3)];\n[1][i++];\n[1][~i];\n", .uses_computed_keys = false },
        .{ .source = "const a = [1];\nlet i = 0;\ni = 'x';\na[i];\n", .uses_computed_keys = false },
        .{ .source = "const a = [1];\nlet i = 0;\ni += 'x';\na[i];\n", .uses_computed_keys = true },
        .{ .source = "const a = [1];\nfor (const k in a) a[k];\n", .uses_computed_keys = true },
        .{ .source = "let s = 'x';\nlet i = 0;\nlet j = 0;\ni = s + 1;\nj = i;\n[1][j];\n", .uses_computed_keys = true },
        .{ .source = "function f(p) {\n  return [1][p];\n}\nf(0);\n", .uses_computed_keys = true },
        .{ .source = "let i = 0;\n[i] = ['x'];\n[1][i];\n", .uses_computed_keys = true },
        .{ .source = "const a = [1];\na[String(0)];\n", .uses_computed_keys = true },
        .{ .source = "let i = 0;\nfunction g() {\n  i = 'x';\n}\ng();\n[1][i];\n", .uses_computed_keys = false },
        .{ .source = "let i = 0;\ni ??= 'x';\n[1][i];\n", .uses_computed_keys = true },
        .{ .source = "[1][undefined];\n", .uses_computed_keys = true },
        .{ .source = "const k = 'log';\nconsole[k]('x');\nlet j = k;\nconsole[j]('y');\n", .uses_computed_keys = false },
        .{ .source = "let k = 'a';\nk = 1;\n({})[k ? 'b' : k];\n", .uses_computed_keys = false },
        .{ .source = "let k = 'a';\nk = k + 'b';\n({})[k];\n", .uses_computed_keys = true },
        .{ .source = "let i = 'a';\n[1][i + 1];\n", .uses_computed_keys = true },
        .{ .source = "let i = 'a';\nlet j = 0;\nj = i;\n[1][j + 1];\n", .uses_computed_keys = true },
        .{ .source = "let i = 0;\ni += 'x';\n[1][i];\n", .uses_computed_keys = true },
    };
    for (cases) |case| {
        var lowered: lower_module.LoweredModule = undefined;
        try fixture_module.lower_source(std.testing.allocator, case.source, &lowered);
        defer lower_module.free_lowered_module(std.testing.allocator, &lowered);
        expectEqual(case.uses_computed_keys, lowered.uses_computed_keys) catch |err| {
            std.debug.print("source:\n{s}\n", .{case.source});
            return err;
        };
    }
}

test "a key that is one of a fixed list of strings names only the strings" {
    const cases = [_]struct { source: []const u8, uses_computed_keys: bool }{
        .{ .source = "let f = 0;\nconsole[f ? 'log' : 'warn']('x');\n", .uses_computed_keys = false },
        .{ .source = "let f = 0;\nconsole[f || 'log']('x');\n", .uses_computed_keys = false },
        .{ .source = "let f = 'warn';\nconsole[f ?? 'log']('x');\nconsole[f && 'log']('y');\n", .uses_computed_keys = false },
        .{ .source = "let f = 0;\nconsole[`log`]('x');\nconsole[f ? `log` : 'warn']('y');\n", .uses_computed_keys = false },
        .{ .source = "function g(p) {\n  return console[p || 'log'];\n}\ng();\n", .uses_computed_keys = true },
        .{ .source = "let f = 0;\nconsole[f && String(f)];\n", .uses_computed_keys = true },
        .{ .source = "let name = 'log';\nif (Math.random() > 2) name = 'warn';\nconsole[name]('x');\n", .uses_computed_keys = false },
        .{ .source = "for (const name of ['log', 'warn']) console[name]('x');\n", .uses_computed_keys = false },
        .{ .source = "let name;\nfor (name of ['log', 1]) console[name];\n", .uses_computed_keys = false },
        .{ .source = "for (const name of ['log', String(1)]) console[name];\n", .uses_computed_keys = true },
        .{ .source = "for (const name of ['log', , 'warn']) console[name];\n", .uses_computed_keys = true },
        .{ .source = "const more = ['x'];\nfor (const name of ['log', ...more]) console[name];\n", .uses_computed_keys = true },
        .{ .source = "const list = ['log'];\nfor (const name of list) console[name];\n", .uses_computed_keys = true },
        .{ .source = "for (const [name] of [['log']]) console[name];\n", .uses_computed_keys = true },
    };
    for (cases) |case| {
        var lowered: lower_module.LoweredModule = undefined;
        try fixture_module.lower_source(std.testing.allocator, case.source, &lowered);
        defer lower_module.free_lowered_module(std.testing.allocator, &lowered);
        expectEqual(case.uses_computed_keys, lowered.uses_computed_keys) catch |err| {
            std.debug.print("source:\n{s}\n", .{case.source});
            return err;
        };
        try expectEqual(0, lowered.key_prefixes.len);
    }
}

test "a key taken from the iteration of an array literal is marked as one" {
    const cases = [_]struct { source: []const u8, from_iteration: bool }{
        .{ .source = "for (const name of ['log', 'warn']) console[name]('x');\n", .from_iteration = true },
        .{ .source = "let other;\nfor (const name of ['log']) {\n  other = name;\n}\nconsole[other];\n", .from_iteration = true },
        .{ .source = "for (const name of ['log', 'warn']) console.log(name);\n", .from_iteration = false },
        .{ .source = "const k = 'log';\nconsole[k];\n", .from_iteration = false },
    };
    for (cases) |case| {
        var lowered: lower_module.LoweredModule = undefined;
        try fixture_module.lower_source(std.testing.allocator, case.source, &lowered);
        defer lower_module.free_lowered_module(std.testing.allocator, &lowered);
        try expectEqual(false, lowered.uses_computed_keys);
        expectEqual(case.from_iteration, lowered.keys_from_array_iteration) catch |err| {
            std.debug.print("source:\n{s}\n", .{case.source});
            return err;
        };
    }
}

test "a key with a fixed start names the members that start with it" {
    const cases = [_]struct { source: []const u8, uses_computed_keys: bool, prefixes: []const []const u8 }{
        .{ .source = "function f(part) {\n  return Math['si' + part];\n}\nf('n');\n", .uses_computed_keys = false, .prefixes = &.{"si"} },
        .{ .source = "function f(part) {\n  return Math[`co${part}`];\n}\nf('s');\n", .uses_computed_keys = false, .prefixes = &.{"co"} },
        .{ .source = "function f(a, b) {\n  return Math['a' + a + b];\n}\nf();\n", .uses_computed_keys = false, .prefixes = &.{"a"} },
        .{ .source = "function f(a) {\n  return Math[`as` + a];\n}\nf();\n", .uses_computed_keys = false, .prefixes = &.{"as"} },
        .{ .source = "function f(p, q) {\n  return Math[q ? 'ab' + p : 'cd' + p];\n}\nf();\n", .uses_computed_keys = false, .prefixes = &.{ "ab", "cd" } },
        .{ .source = "function f(part) {\n  const name = 'get' + part;\n  return Date.prototype[name];\n}\nf('Day');\n", .uses_computed_keys = false, .prefixes = &.{"get"} },
        .{ .source = "function f(part) {\n  const name = 'get' + part;\n  return name;\n}\nf('Day');\n", .uses_computed_keys = false, .prefixes = &.{} },
        .{ .source = "function f(part) {\n  return Math[part + 'n'];\n}\nf('si');\n", .uses_computed_keys = true, .prefixes = &.{} },
        .{ .source = "function f(part) {\n  return Math['' + part];\n}\nf('sin');\n", .uses_computed_keys = true, .prefixes = &.{} },
        .{ .source = "function f(part) {\n  return Math[`${part}n`];\n}\nf('si');\n", .uses_computed_keys = true, .prefixes = &.{} },
        .{ .source = "function f(part) {\n  let i = 'si' + part;\n  return [1][i + 1];\n}\nf('n');\n", .uses_computed_keys = true, .prefixes = &.{} },
    };
    for (cases) |case| {
        var lowered: lower_module.LoweredModule = undefined;
        try fixture_module.lower_source(std.testing.allocator, case.source, &lowered);
        defer lower_module.free_lowered_module(std.testing.allocator, &lowered);
        expectEqual(case.uses_computed_keys, lowered.uses_computed_keys) catch |err| {
            std.debug.print("source:\n{s}\n", .{case.source});
            return err;
        };
        if (case.uses_computed_keys) continue;
        expectEqual(case.prefixes.len, lowered.key_prefixes.len) catch |err| {
            std.debug.print("source:\n{s}\n", .{case.source});
            return err;
        };
        for (case.prefixes, lowered.key_prefixes) |want, got| try std.testing.expectEqualStrings(want, got);
    }
}

test "a key on an object of the program's own reaches only its prototype chain" {
    const cases = [_]struct { source: []const u8, uses_computed_keys: bool, object: bool = false, array: bool = false }{
        .{ .source = "const table = { a: 1 };\nfunction f(k) {\n  return k in table;\n}\nf('a');\n", .uses_computed_keys = false, .object = true },
        .{ .source = "const list = [1];\nfunction f(k) {\n  return k in list;\n}\nf('a');\n", .uses_computed_keys = false, .object = true, .array = true },
        .{ .source = "const table = { __proto__: null, a: 1 };\nfunction f(k) {\n  return table[k];\n}\nf('a');\nf(0) in table;\n", .uses_computed_keys = false },
        .{ .source = "const table = { __proto__: null, a: 1 };\nfunction f(k) {\n  return k in table && table[k];\n}\nf('a');\ntable.b = 2;\n", .uses_computed_keys = false },
        .{ .source = "const table = { a: 1 };\nfunction f(k) {\n  return table[k];\n}\nf('a');\n", .uses_computed_keys = true },
        .{ .source = "const table = { __proto__: null };\nfunction f(k) {\n  return table[k];\n}\ntable.f();\n", .uses_computed_keys = true },
        .{ .source = "const table = { __proto__: null };\nfunction f(k) {\n  table[k] = 1;\n  return table[k];\n}\nf('a');\n", .uses_computed_keys = true },
        .{ .source = "const table = { __proto__: null };\nconst k = '__proto__';\ntable[k] = Math;\nfunction f(p) {\n  return table[p];\n}\nf('a');\n", .uses_computed_keys = true },
        .{ .source = "const table = { __proto__: null };\ntable.__proto__ = Math;\nfunction f(p) {\n  return table[p];\n}\nf('a');\n", .uses_computed_keys = true },
        .{ .source = "const table = { __proto__: null };\nObject.setPrototypeOf(table, Math);\nfunction f(p) {\n  return table[p];\n}\nf('a');\n", .uses_computed_keys = true },
        .{ .source = "const table = { __proto__: Math };\nfunction f(p) {\n  return p in table;\n}\nf('a');\n", .uses_computed_keys = true },
        .{ .source = "const table = { get a() { return 1; } };\nfunction f(p) {\n  return p in table;\n}\nf('a');\n", .uses_computed_keys = true },
        .{ .source = "export const table = { __proto__: null };\nexport function f(p) {\n  return table[p];\n}\n", .uses_computed_keys = true },
        .{ .source = "const table = { __proto__: null };\nexport { table };\nexport function f(p) {\n  return table[p];\n}\n", .uses_computed_keys = true },
        .{ .source = "const table = Object.create(null);\nfunction f(p) {\n  return table[p];\n}\nf('a');\n", .uses_computed_keys = true },
        .{ .source = "let table = { __proto__: null };\nfunction f(p) {\n  return table[p];\n}\nf('a');\n", .uses_computed_keys = true },
        .{ .source = "const table = { __proto__: null };\nfunction f(p) {\n  return table[p]();\n}\nf('a');\n", .uses_computed_keys = true },
        .{ .source = "const table = { __proto__: null };\nconst copy = table;\nfunction f(p) {\n  return table[p];\n}\nf('a');\n", .uses_computed_keys = true },
    };
    for (cases) |case| {
        var lowered: lower_module.LoweredModule = undefined;
        try fixture_module.lower_source(std.testing.allocator, case.source, &lowered);
        defer lower_module.free_lowered_module(std.testing.allocator, &lowered);
        expectEqual(case.uses_computed_keys, lowered.uses_computed_keys) catch |err| {
            std.debug.print("source:\n{s}\n", .{case.source});
            return err;
        };
        if (case.uses_computed_keys) continue;
        try expectEqual(case.object, lowered.prototype_members.object);
        try expectEqual(case.array, lowered.prototype_members.array);
    }
}

test "narrowing keys by fixed starts, iterations and objects of the program's own frees what it took when an allocation fails" {
    try fixture_module.check_allocation_failures(
        "const t = { __proto__: null };\nfunction f(p) {\n  const n = 'get' + p;\n  for (const k of ['a', 'b']) t[k];\n  return p in t && t[n] && Math[`x${p}`];\n}\nf();\n",
    );
}

test "working out whether keys are numbers frees what it took when an allocation fails" {
    try fixture_module.check_allocation_failures(
        "let i = 0, j = 0;\ni = j + 1;\nj += i;\ni++;\n[1][i];\n[1][j];\n",
    );
}
