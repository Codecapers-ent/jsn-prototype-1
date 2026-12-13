//
// Tests lower-builder.zig. Each test builds a small function with the builder, calling the
// function under test, and checks the slots and labels it hands out or the instructions it
// appends, and that finish_builder gives each runtime call its own arguments.
//

const std = @import("std");
const ir = @import("ir.zig");
const lower_builder = @import("lower-builder.zig");
const lower_module = @import("lower-module.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const Allocator = std.mem.Allocator;
const FunctionBuilder = lower_builder.FunctionBuilder;

test "init_builder starts with the parameter slots in use and no labels" {
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    defer lower_builder.deinit_builder(std.testing.allocator, &builder);
    try expectEqual(ir.parameter_slot_count, builder.slot_top);
    try expectEqual(ir.parameter_slot_count, builder.slot_count);
    try expectEqual(@as(u32, 0), builder.label_count);
    try expectEqual(@as(usize, 0), builder.instructions.items.len);
}

test "deinit_builder frees the instructions of a function given up" {
    const gpa = std.testing.allocator;
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    try lower_builder.emit_call(gpa, &builder, null, "jsn_throw", &.{2}, null);
    lower_builder.deinit_builder(gpa, &builder);
}

test "allocate_slots hands out consecutive slots and keeps the highest count" {
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    defer lower_builder.deinit_builder(std.testing.allocator, &builder);
    const first = lower_builder.allocate_slots(&builder, 3);
    try expectEqual(@as(ir.Slot, 6), first);
    try expectEqual(@as(u32, 9), builder.slot_top);
    lower_builder.release_slots(&builder, first);
    const again = lower_builder.allocate_slots(&builder, 1);
    try expectEqual(first, again);
    try expectEqual(@as(u32, 9), builder.slot_count);
}

test "allocate_slot hands out one slot" {
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    defer lower_builder.deinit_builder(std.testing.allocator, &builder);
    try expectEqual(@as(ir.Slot, 6), lower_builder.allocate_slot(&builder));
    try expectEqual(@as(ir.Slot, 7), lower_builder.allocate_slot(&builder));
    try expectEqual(@as(u32, 8), builder.slot_count);
}

test "release_slots gives back the slots from a mark so they are handed out again" {
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    defer lower_builder.deinit_builder(std.testing.allocator, &builder);
    const mark = builder.slot_top;
    _ = lower_builder.allocate_slots(&builder, 4);
    lower_builder.release_slots(&builder, mark);
    try expectEqual(mark, builder.slot_top);
    try expectEqual(@as(u32, 10), builder.slot_count);
}

test "new_label numbers labels from 0" {
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    defer lower_builder.deinit_builder(std.testing.allocator, &builder);
    try expectEqual(@as(ir.Label, 0), lower_builder.new_label(&builder));
    try expectEqual(@as(ir.Label, 1), lower_builder.new_label(&builder));
    try expectEqual(@as(u32, 2), builder.label_count);
}

test "emit appends an instruction" {
    const gpa = std.testing.allocator;
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    defer lower_builder.deinit_builder(gpa, &builder);
    try lower_builder.emit(gpa, &builder, .{ .return_value = 2 });
    try expectEqual(@as(usize, 1), builder.instructions.items.len);
    try expectEqual(@as(ir.Slot, 2), builder.instructions.items[0].return_value);
}

test "place_label, emit_jump and both emit_branch functions append control flow" {
    const gpa = std.testing.allocator;
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    defer lower_builder.deinit_builder(gpa, &builder);
    const label = lower_builder.new_label(&builder);
    try lower_builder.place_label(gpa, &builder, label);
    try lower_builder.emit_jump(gpa, &builder, label);
    try lower_builder.emit_branch_if_equal(gpa, &builder, 3, ir.values.true_value, label);
    try lower_builder.emit_branch_if_not_equal(gpa, &builder, 4, ir.values.null_value, label);
    const items = builder.instructions.items;
    try expectEqual(label, items[0].label);
    try expectEqual(label, items[1].jump);
    try expectEqual(@as(ir.Slot, 3), items[2].branch_if_equal.slot);
    try expectEqual(ir.values.true_value, items[2].branch_if_equal.value);
    try expectEqual(@as(ir.Slot, 4), items[3].branch_if_not_equal.slot);
    try expectEqual(ir.values.null_value, items[3].branch_if_not_equal.value);
}

test "emit_constant and emit_move append loads, and a move to the same slot appends nothing" {
    const gpa = std.testing.allocator;
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    defer lower_builder.deinit_builder(gpa, &builder);
    const slot = lower_builder.allocate_slot(&builder);
    try lower_builder.emit_constant(gpa, &builder, slot, 42);
    try lower_builder.emit_move(gpa, &builder, 2, slot);
    try lower_builder.emit_move(gpa, &builder, slot, slot);
    const items = builder.instructions.items;
    try expectEqual(@as(usize, 2), items.len);
    try expectEqual(@as(u64, 42), items[0].load_constant.value);
    try expectEqual(@as(ir.Slot, 2), items[1].move.destination);
    try expectEqual(slot, items[1].move.source);
}

test "emit_load_field and emit_store_field append environment accesses" {
    const gpa = std.testing.allocator;
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    defer lower_builder.deinit_builder(gpa, &builder);
    try lower_builder.emit_load_field(gpa, &builder, 2, 3, 16);
    try lower_builder.emit_store_field(gpa, &builder, 3, 24, 2);
    const items = builder.instructions.items;
    try expectEqual(@as(u32, 16), items[0].load_field.offset);
    try expectEqual(@as(ir.Slot, 3), items[0].load_field.base);
    try expectEqual(@as(u32, 24), items[1].store_field.offset);
    try expectEqual(@as(ir.Slot, 2), items[1].store_field.source);
}

test "emit_call passes the runtime state first and emit_return returns a slot" {
    const gpa = std.testing.allocator;
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    defer lower_builder.deinit_builder(gpa, &builder);
    const label = lower_builder.new_label(&builder);
    try lower_builder.emit_call(gpa, &builder, 2, "jsn_add", &.{ 3, 4 }, label);
    try lower_builder.emit_return(gpa, &builder, 2);
    const call = builder.instructions.items[0].call_runtime;
    try expectEqual(@as(?ir.Slot, 2), call.destination);
    try expectEqual(@as(?ir.Label, label), call.on_exception);
    try expect(std.mem.eql(u8, "jsn_add", call.function));
    try expectEqualSlices(ir.Slot, &.{ 0, 3, 4 }, builder.argument_slots.items);
    try expectEqual(@as(ir.Slot, 2), builder.instructions.items[1].return_value);
}

test "finish_builder points each call at its own arguments and counts slots and labels" {
    const gpa = std.testing.allocator;
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    const slot = lower_builder.allocate_slot(&builder);
    const label = lower_builder.new_label(&builder);
    try lower_builder.emit_call(gpa, &builder, slot, "jsn_to_number", &.{2}, label);
    try lower_builder.emit_call(gpa, &builder, null, "jsn_object_create", &.{}, null);
    try lower_builder.emit_call(gpa, &builder, slot, "jsn_add", &.{ slot, 2 }, label);
    try lower_builder.place_label(gpa, &builder, label);
    try lower_builder.emit_return(gpa, &builder, slot);
    var lowered = try lower_builder.finish_builder(gpa, &builder, 7);
    defer gpa.free(lowered.function.instructions);
    defer gpa.free(lowered.argument_slots);
    try expectEqual(@as(ir.FunctionId, 7), lowered.function.id);
    try expectEqual(@as(u32, 7), lowered.function.slot_count);
    try expectEqual(@as(u32, 1), lowered.function.label_count);
    const instructions = lowered.function.instructions;
    try expectEqualSlices(ir.Slot, &.{ 0, 2 }, instructions[0].call_runtime.arguments);
    try expectEqualSlices(ir.Slot, &.{0}, instructions[1].call_runtime.arguments);
    try expectEqualSlices(ir.Slot, &.{ 0, slot, 2 }, instructions[2].call_runtime.arguments);
    try expect(ir.is_valid_function(&lowered.function));
}

test "finish_builder frees what it took when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, __finish_one, .{});
}

//
// Builds and finishes a function of one call, for the allocation failure test.
//
fn __finish_one(gpa: Allocator) !void {
    var builder: FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    errdefer lower_builder.deinit_builder(gpa, &builder);
    try lower_builder.emit_call(gpa, &builder, null, "jsn_object_create", &.{}, null);
    try lower_builder.emit_return(gpa, &builder, 2);
    const lowered: lower_module.LoweredFunction =
        try lower_builder.finish_builder(gpa, &builder, 0);
    gpa.free(lowered.function.instructions);
    gpa.free(lowered.argument_slots);
}
