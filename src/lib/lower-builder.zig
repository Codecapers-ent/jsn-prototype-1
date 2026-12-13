//
// Builds the instruction list of one IR function while lowering walks its source: hands out
// slots and labels, appends instructions, and keeps the argument slots of every runtime call in
// one list, so a call needs no allocation of its own. Slots are handed out like a stack, so the
// slots of a finished expression or scope are reused by the next one and the frame stays as small
// as the deepest nesting needs.
//

const std = @import("std");
const ir = @import("ir.zig");
const lower_module = @import("lower-module.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const LoweredFunction = lower_module.LoweredFunction;

//
// The function being built.
//
pub const FunctionBuilder = struct {
    //
    // The instructions so far. A call_runtime's `arguments` is only valid once finish_builder has
    // pointed it into the finished argument list.
    //
    instructions: std.ArrayList(ir.Instruction),

    //
    // The argument slots of every call_runtime, in instruction order.
    //
    argument_slots: std.ArrayList(ir.Slot),

    //
    // The first slot not in use.
    //
    slot_top: u32,

    //
    // How many slots the function needs: the highest slot_top so far.
    //
    slot_count: u32,

    //
    // How many labels have been handed out.
    //
    label_count: u32,
};

//
// Sets up `builder` for a new function, with the parameter slots in use.
//
pub fn init_builder(builder: *FunctionBuilder) void {
    builder.* = .{
        .instructions = .empty,
        .argument_slots = .empty,
        .slot_top = ir.parameter_slot_count,
        .slot_count = ir.parameter_slot_count,
        .label_count = 0,
    };
    assert(builder.slot_top == ir.parameter_slot_count);
}

//
// Frees what `builder` holds, for a function given up on an error.
//
pub fn deinit_builder(gpa: Allocator, builder: *FunctionBuilder) void {
    assert(builder.slot_top <= builder.slot_count);

    builder.instructions.deinit(gpa);
    builder.argument_slots.deinit(gpa);
    builder.* = undefined;
}

//
// Hands out `count` consecutive slots and returns the first, so a list of arguments can be
// passed as an array.
//
pub fn allocate_slots(builder: *FunctionBuilder, count: u32) ir.Slot {
    assert(count > 0);

    const first = builder.slot_top;
    builder.slot_top += count;
    if (builder.slot_top > builder.slot_count) {
        builder.slot_count = builder.slot_top;
    }
    assert(builder.slot_top <= builder.slot_count);
    return first;
}

//
// Hands out one slot.
//
pub fn allocate_slot(builder: *FunctionBuilder) ir.Slot {
    return allocate_slots(builder, 1);
}

//
// Gives back every slot from `top` up, which the caller took with allocate_slots after reading
// slot_top, so they can be handed out again.
//
pub fn release_slots(builder: *FunctionBuilder, top: u32) void {
    assert(top >= ir.parameter_slot_count);
    assert(top <= builder.slot_top);

    builder.slot_top = top;
}

//
// Hands out a new label.
//
pub fn new_label(builder: *FunctionBuilder) ir.Label {
    const label = builder.label_count;
    builder.label_count += 1;
    assert(builder.label_count > label);
    return label;
}

//
// Appends `instruction`.
//
pub fn emit(
    gpa: Allocator,
    builder: *FunctionBuilder,
    instruction: ir.Instruction,
) Allocator.Error!void {
    assert(builder.slot_count >= ir.parameter_slot_count);

    try builder.instructions.append(gpa, instruction);
}

//
// Places `label` at the current end of the instructions.
//
pub fn place_label(
    gpa: Allocator,
    builder: *FunctionBuilder,
    label: ir.Label,
) Allocator.Error!void {
    assert(label < builder.label_count);

    try emit(gpa, builder, .{ .label = label });
}

//
// Appends a jump to `label`.
//
pub fn emit_jump(gpa: Allocator, builder: *FunctionBuilder, label: ir.Label) Allocator.Error!void {
    assert(label < builder.label_count);

    try emit(gpa, builder, .{ .jump = label });
}

//
// Appends a load of the 64-bit `value` into `destination`.
//
pub fn emit_constant(
    gpa: Allocator,
    builder: *FunctionBuilder,
    destination: ir.Slot,
    value: u64,
) Allocator.Error!void {
    assert(destination < builder.slot_count);

    try emit(gpa, builder, .{
        .load_constant = .{
            .destination = destination,
            .value = value,
        },
    });
}

//
// Appends a copy of `source` into `destination`, or nothing when they are the same slot.
//
pub fn emit_move(
    gpa: Allocator,
    builder: *FunctionBuilder,
    destination: ir.Slot,
    source: ir.Slot,
) Allocator.Error!void {
    assert(destination < builder.slot_count);
    assert(source < builder.slot_count);

    if (destination == source) {
        return;
    }
    try emit(gpa, builder, .{
        .move = .{
            .destination = destination,
            .source = source,
        },
    });
}

//
// Appends a load of the word at `offset` from the pointer in `base` into `destination`.
//
pub fn emit_load_field(
    gpa: Allocator,
    builder: *FunctionBuilder,
    destination: ir.Slot,
    base: ir.Slot,
    offset: u32,
) Allocator.Error!void {
    assert(offset % 8 == 0);

    try emit(gpa, builder, .{
        .load_field = .{
            .destination = destination,
            .base = base,
            .offset = offset,
        },
    });
}

//
// Appends a store of `source` at `offset` from the pointer in `base`.
//
pub fn emit_store_field(
    gpa: Allocator,
    builder: *FunctionBuilder,
    base: ir.Slot,
    offset: u32,
    source: ir.Slot,
) Allocator.Error!void {
    assert(offset % 8 == 0);

    try emit(gpa, builder, .{
        .store_field = .{
            .base = base,
            .offset = offset,
            .source = source,
        },
    });
}

//
// Appends a branch to `target` taken when `slot` holds `value`.
//
pub fn emit_branch_if_equal(
    gpa: Allocator,
    builder: *FunctionBuilder,
    slot: ir.Slot,
    value: u64,
    target: ir.Label,
) Allocator.Error!void {
    assert(target < builder.label_count);

    try emit(gpa, builder, .{
        .branch_if_equal = .{
            .slot = slot,
            .value = value,
            .target = target,
        },
    });
}

//
// Appends a branch to `target` taken when `slot` does not hold `value`.
//
pub fn emit_branch_if_not_equal(
    gpa: Allocator,
    builder: *FunctionBuilder,
    slot: ir.Slot,
    value: u64,
    target: ir.Label,
) Allocator.Error!void {
    assert(target < builder.label_count);

    try emit(gpa, builder, .{
        .branch_if_not_equal = .{
            .slot = slot,
            .value = value,
            .target = target,
        },
    });
}

//
// Appends a call of the runtime function `function` with the runtime state first and then
// `arguments`, writing the result to `destination` and going to `on_exception` when it is the
// exception value. Pass null for a function that never throws.
//
pub fn emit_call(
    gpa: Allocator,
    builder: *FunctionBuilder,
    destination: ?ir.Slot,
    function: []const u8,
    arguments: []const ir.Slot,
    on_exception: ?ir.Label,
) Allocator.Error!void {
    assert(arguments.len < ir.runtime_argument_max);
    assert(function.len > 4);

    const start = builder.argument_slots.items.len;
    try builder.argument_slots.ensureUnusedCapacity(gpa, arguments.len + 1);
    builder.argument_slots.appendAssumeCapacity(ir.parameter_slots.runtime);
    builder.argument_slots.appendSliceAssumeCapacity(arguments);
    try emit(gpa, builder, .{
        .call_runtime = .{
            .destination = destination,
            .function = function,
            .arguments = builder.argument_slots.items[start..],
            .on_exception = on_exception,
        },
    });
}

//
// Appends a return of `source`.
//
pub fn emit_return(
    gpa: Allocator,
    builder: *FunctionBuilder,
    source: ir.Slot,
) Allocator.Error!void {
    assert(source < builder.slot_count);

    try emit(gpa, builder, .{ .return_value = source });
}

//
// Turns `builder` into the finished function with module-local id `id`, owned by the caller:
// points every call's arguments into the final argument list. The builder is left empty.
//
pub fn finish_builder(
    gpa: Allocator,
    builder: *FunctionBuilder,
    id: ir.FunctionId,
) Allocator.Error!LoweredFunction {
    assert(builder.slot_top <= builder.slot_count);

    const argument_slots = try builder.argument_slots.toOwnedSlice(gpa);
    errdefer gpa.free(argument_slots);
    const instructions = try builder.instructions.toOwnedSlice(gpa);
    var cursor: usize = 0;
    for (instructions) |*instruction| {
        switch (instruction.*) {
            .call_runtime => |*call| {
                const count = call.arguments.len;
                call.arguments = argument_slots[cursor..][0..count];
                cursor += count;
            },
            else => {},
        }
    }
    assert(cursor == argument_slots.len);
    const lowered: LoweredFunction = .{
        .function = .{
            .id = id,
            .slot_count = builder.slot_count,
            .label_count = builder.label_count,
            .instructions = instructions,
        },
        .argument_slots = argument_slots,
    };
    if (std.debug.runtime_safety) {
        assert(ir.is_valid_function(&lowered.function));
    }
    builder.* = undefined;
    return lowered;
}

test {
    _ = @import("lower-builder.test.zig");
}
