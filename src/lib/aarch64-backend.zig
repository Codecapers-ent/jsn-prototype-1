//
// Turns one IR function into aarch64 machine code with the procedure call standard (AAPCS64) of
// Linux and macOS. Each IR instruction becomes a fixed run of instructions over the frame slots,
// so generation is one linear pass with a second pass over the branches to fill in their
// displacements. The code never touches x18, which macOS reserves.
//
// The frame: `stp x29, x30, [sp, #-16]!; mov x29, sp` saves the return address and keeps the
// chain of frame pointers walkable, then the function reserves frame_size bytes, a multiple of 16,
// as the procedure call standard requires of the stack pointer. Slot i sits at sp + 8 * i, so
// consecutive slots have rising addresses and can be passed as an array. A frame of a page or more
// is reserved a page at a time, touching each page in order, so a runaway recursion faults on the
// guard page below the stack. The code never checks the stack depth.
//
// Every branch to a label is an unconditional `b`, which reaches 128 MiB either way; a conditional
// branch is the opposite condition over that `b`, so any function body fits.
//

const std = @import("std");
const encoder = @import("aarch64-encoder.zig");
const ir = @import("ir.zig");
const machine_code = @import("machine-code.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const MachineFunction = machine_code.MachineFunction;
const Register = encoder.Register;
const Relocation = machine_code.Relocation;
const Target = machine_code.Target;

//
// The registers AAPCS64 passes the first six integer arguments in, in order. A compiled function
// receives its six parameters in them and passes a runtime function its arguments in them.
//
pub const argument_registers = [ir.runtime_argument_max]Register{
    .x0,
    .x1,
    .x2,
    .x3,
    .x4,
    .x5,
};

//
// The size of the pages the prologue touches one at a time: 4 KiB, the smallest page of every
// target. macOS uses 16 KiB pages, so it touches each of those more than once.
//
pub const page_size: u32 = 4096;

//
// The largest offset the unsigned-offset form of a 64-bit ldr or str reaches: 4095 words.
//
pub const unsigned_offset_max: u32 = 32760;

//
// The most bytes one IR instruction's code takes: call_runtime with six slot loads of up to six
// instructions each (a slot past unsigned_offset_max needs four moves, an add and the load), the
// call, a six-instruction store and the five-instruction exception check is 48 instructions.
// append_function reserves this much before each instruction, so the instruction's code is
// written with no allocation.
//
pub const instruction_size_max: u32 = 48 * 4;

//
// The most bytes the prologue takes: stp, mov, four moves of the page count, the four-instruction
// probe loop, the remainder and its probe, and six stores.
//
pub const prologue_size_max: u32 = 18 * 4;

//
// The label offset of a label whose place append_function has not reached yet.
//
pub const unplaced_label: u32 = std.math.maxInt(u32);

//
// A `b` whose displacement waits for its label's place.
//
pub const Jump = struct {
    //
    // The offset of the `b` instruction in the code buffer.
    //
    instruction_offset: u32,

    //
    // The label the branch goes to.
    //
    label: ir.Label,
};

//
// The buffers append_function writes to. A worker keeps one and passes it to append_function for
// function after function, so the buffers grow once and generation allocates only while they grow.
// Free them with free_code_buffers.
//
pub const CodeBuffers = struct {
    //
    // The machine code of every function appended so far, one after another.
    //
    code: std.ArrayList(u8) = .empty,

    //
    // The places in `code` the linker patches, with offsets from the start of `code`.
    //
    relocations: std.ArrayList(Relocation) = .empty,

    //
    // The offset in `code` of each label of the function being appended, or unplaced_label.
    //
    label_offsets: std.ArrayList(u32) = .empty,

    //
    // The branches of the function being appended.
    //
    jumps: std.ArrayList(Jump) = .empty,

    //
    // The source positions of every function appended so far, with offsets from the start of
    // `code`, in order.
    //
    positions: std.ArrayList(machine_code.CodePosition) = .empty,
};

//
// Frees the four lists of `buffers`.
//
pub fn free_code_buffers(gpa: Allocator, buffers: *CodeBuffers) void {
    assert(buffers.code.items.len % 4 == 0);
    assert(buffers.code.items.len <= buffers.code.capacity);

    buffers.code.deinit(gpa);
    buffers.relocations.deinit(gpa);
    buffers.label_offsets.deinit(gpa);
    buffers.jumps.deinit(gpa);
    buffers.positions.deinit(gpa);
    buffers.* = undefined;
}

//
// Generates the machine code of `function` on its own. The caller owns the result and frees it
// with machine_code.free_machine_function. The relocation offsets count from the start of the
// function's code.
//
pub fn generate_function(
    gpa: Allocator,
    function: *const ir.Function,
) Allocator.Error!MachineFunction {
    assert(function.instructions.len > 0);

    var buffers: CodeBuffers = .{};
    defer free_code_buffers(gpa, &buffers);

    try append_function(gpa, &buffers, function);

    const code = try buffers.code.toOwnedSlice(gpa);
    errdefer gpa.free(code);

    const relocations = try buffers.relocations.toOwnedSlice(gpa);
    assert(code.len % 4 == 0);
    return .{
        .id = function.id,
        .code = code,
        .relocations = relocations,
    };
}

//
// Appends the machine code of `function` to buffers.code, and its relocations to
// buffers.relocations with offsets from the start of buffers.code, so a worker can put many
// functions in one buffer. The function starts at the length buffers.code had before the call,
// which is a multiple of 4.
//
pub fn append_function(
    gpa: Allocator,
    buffers: *CodeBuffers,
    function: *const ir.Function,
) Allocator.Error!void {
    assert(ir.is_valid_function(function));
    assert(buffers.code.items.len % 4 == 0);

    buffers.label_offsets.clearRetainingCapacity();
    try buffers.label_offsets.appendNTimes(gpa, unplaced_label, function.label_count);
    buffers.jumps.clearRetainingCapacity();

    const size = frame_size(function.slot_count);
    try buffers.code.ensureUnusedCapacity(gpa, prologue_size_max);
    __append_function_prologue(&buffers.code, size);
    for (function.instructions) |*instruction| {
        if (instruction.* == .source_position) {
            const position = instruction.source_position;
            try buffers.positions.append(gpa, .{
                .offset = @intCast(buffers.code.items.len),
                .line = position.line,
                .column = position.column,
            });
            continue;
        }
        try buffers.code.ensureUnusedCapacity(gpa, instruction_size_max);
        try buffers.relocations.ensureUnusedCapacity(gpa, 2);
        try buffers.jumps.ensureUnusedCapacity(gpa, 1);
        const start = buffers.code.items.len;
        __append_function_instruction(buffers, instruction);
        assert(buffers.code.items.len - start <= instruction_size_max);
    }
    __append_function_patch_jumps(buffers);
}

//
// Returns the size of the frame of a function with `slot_count` slots: 8 bytes a slot, rounded up
// to 16 so the stack pointer stays 16-byte aligned.
//
pub fn frame_size(slot_count: u32) u32 {
    assert(slot_count >= ir.parameter_slot_count);
    assert(slot_count <= std.math.maxInt(i32) / 8 - 1);

    const size = std.mem.alignForward(u32, slot_count * 8, 16);
    assert(size % 16 == 0);
    return size;
}

//
// Appends `instruction`, one 32-bit word.
//
pub fn __append_word(code: *std.ArrayList(u8), instruction: [4]u8) void {
    assert(code.items.len % 4 == 0);
    assert(code.unusedCapacitySlice().len >= 4);

    code.appendSliceAssumeCapacity(&instruction);
}

//
// Appends the prologue: saves the frame pointer and the return address, makes x29 the frame
// pointer, reserves `size` bytes (a page at a time with a probe of each page when `size` is a page
// or more) and stores the six argument registers in the parameter slots.
//
pub fn __append_function_prologue(code: *std.ArrayList(u8), size: u32) void {
    assert(size % 16 == 0);
    assert(code.unusedCapacitySlice().len >= prologue_size_max);

    const start = code.items.len;
    __append_word(code, encoder.push_frame);
    __append_word(code, encoder.encode_add_immediate(.x29, .sp, 0));
    if (size < page_size) {
        __append_word(code, encoder.encode_sub_immediate(.sp, .sp, @intCast(size)));
    } else {
        //
        // x16 = pages; loop: sub sp, sp, #1, lsl #12; str xzr, [sp]; subs x16, x16, #1;
        // b.ne loop. The b.ne goes back over the three instructions before it.
        //
        __append_move_constant(code, .x16, @divFloor(size, page_size));
        __append_word(code, encoder.encode_sub_immediate_shifted12(.sp, .sp, 1));
        __append_word(code, encoder.probe_sp);
        __append_word(code, encoder.encode_subs_immediate(.x16, .x16, 1));
        __append_word(code, encoder.encode_branch_not_equal(-12));
        const remainder = size % page_size;
        if (remainder > 0) {
            __append_word(code, encoder.encode_sub_immediate(.sp, .sp, @intCast(remainder)));
            __append_word(code, encoder.probe_sp);
        }
    }
    for (argument_registers, 0..) |register, slot| {
        __append_store_slot(code, @intCast(slot), register);
    }
    assert(code.items.len - start <= prologue_size_max);
}

//
// Appends the code that puts `value` in `register`: `movz` with the lowest 16 bits that are not
// zero (or with 0 for the value 0), then `movk` for each higher 16 bits that are not zero.
//
pub fn __append_move_constant(code: *std.ArrayList(u8), register: Register, value: u64) void {
    assert(register != .sp);
    assert(code.unusedCapacitySlice().len >= 16);

    if (value == 0) {
        __append_word(code, encoder.encode_movz(register, 0, 0));
        return;
    }
    var is_first = true;
    for (0..4) |index| {
        const shift: u6 = @intCast(index * 16);
        const chunk: u16 = @truncate(value >> shift);
        if (chunk != 0) {
            if (is_first) {
                __append_word(code, encoder.encode_movz(register, chunk, shift));
                is_first = false;
            } else {
                __append_word(code, encoder.encode_movk(register, chunk, shift));
            }
        }
    }
    assert(!is_first);
}

//
// Appends the code that puts sp + `offset` in `register`: one add when the offset fits 12 bits,
// else the offset as a constant and an add of the stack pointer.
//
pub fn __append_stack_address(code: *std.ArrayList(u8), register: Register, offset: u32) void {
    assert(register != .sp);
    assert(offset % 8 == 0);

    if (std.math.cast(u12, offset)) |short_offset| {
        __append_word(code, encoder.encode_add_immediate(register, .sp, short_offset));
    } else {
        __append_move_constant(code, register, offset);
        __append_word(code, encoder.encode_add_stack_pointer_register(register, register));
    }
}

//
// Appends `ldr register, [sp, #8 * slot]`. A slot past unsigned_offset_max is reached through x17.
//
pub fn __append_load_slot(code: *std.ArrayList(u8), register: Register, slot: ir.Slot) void {
    assert(register != .sp);
    assert(register != .x17);

    const offset = slot * 8;
    if (offset <= unsigned_offset_max) {
        __append_word(code, encoder.encode_ldr64_unsigned_offset(register, .sp, @intCast(offset)));
    } else {
        __append_stack_address(code, .x17, offset);
        __append_word(code, encoder.encode_ldr64_unsigned_offset(register, .x17, 0));
    }
}

//
// Appends `str register, [sp, #8 * slot]`. A slot past unsigned_offset_max is reached through x17.
//
pub fn __append_store_slot(code: *std.ArrayList(u8), slot: ir.Slot, register: Register) void {
    assert(register != .sp);
    assert(register != .x17);

    const offset = slot * 8;
    if (offset <= unsigned_offset_max) {
        __append_word(code, encoder.encode_str64_unsigned_offset(register, .sp, @intCast(offset)));
    } else {
        __append_stack_address(code, .x17, offset);
        __append_word(code, encoder.encode_str64_unsigned_offset(register, .x17, 0));
    }
}

//
// Appends `b` to `label` with a displacement of 0 and records it so
// __append_function_patch_jumps fills in the displacement.
//
pub fn __append_jump(buffers: *CodeBuffers, label: ir.Label) void {
    assert(label < buffers.label_offsets.items.len);
    assert(buffers.jumps.unusedCapacitySlice().len >= 1);

    buffers.jumps.appendAssumeCapacity(.{
        .instruction_offset = @intCast(buffers.code.items.len),
        .label = label,
    });
    __append_word(&buffers.code, encoder.encode_branch(0));
}

//
// Appends the epilogue: gives back the frame, restores the frame pointer and the return address,
// and returns x0.
//
pub fn __append_epilogue(code: *std.ArrayList(u8)) void {
    assert(code.unusedCapacitySlice().len >= 12);
    assert(code.items.len > 0);

    __append_word(code, encoder.encode_add_immediate(.sp, .x29, 0));
    __append_word(code, encoder.pop_frame);
    __append_word(code, encoder.ret);
}

//
// Appends the code of one IR instruction. Values pass through x9; x10 and x16 hold a second
// operand.
//
pub fn __append_function_instruction(
    buffers: *CodeBuffers,
    instruction: *const ir.Instruction,
) void {
    assert(buffers.code.unusedCapacitySlice().len >= instruction_size_max);
    assert(buffers.code.items.len % 4 == 0);

    const code = &buffers.code;
    switch (instruction.*) {
        .source_position => {
            // append_function notes it and emits no code.
        },
        .label => |label| {
            assert(buffers.label_offsets.items[label] == unplaced_label);
            buffers.label_offsets.items[label] = @intCast(code.items.len);
        },
        .jump => |label| {
            __append_jump(buffers, label);
        },
        .load_constant => |fields| {
            __append_move_constant(code, .x9, fields.value);
            __append_store_slot(code, fields.destination, .x9);
        },
        .move => |fields| {
            __append_load_slot(code, .x9, fields.source);
            __append_store_slot(code, fields.destination, .x9);
        },
        .load_field => |fields| {
            __append_load_slot(code, .x9, fields.base);
            const offset = __append_field_offset(code, fields.offset);
            __append_word(code, encoder.encode_ldr64_unsigned_offset(.x9, .x9, offset));
            __append_store_slot(code, fields.destination, .x9);
        },
        .store_field => |fields| {
            __append_load_slot(code, .x9, fields.base);
            __append_load_slot(code, .x10, fields.source);
            const offset = __append_field_offset(code, fields.offset);
            __append_word(code, encoder.encode_str64_unsigned_offset(.x10, .x9, offset));
        },
        .address_of_slot => |fields| {
            __append_stack_address(code, .x9, fields.slot * 8);
            __append_store_slot(code, fields.destination, .x9);
        },
        .load_function_address => |fields| {
            __append_address(buffers, .{ .function = fields.function });
            __append_store_slot(code, fields.destination, .x9);
        },
        .load_data_address => |fields| {
            __append_address(buffers, .{ .data = fields.data });
            __append_store_slot(code, fields.destination, .x9);
        },
        .load_global_address => |fields| {
            __append_address(buffers, .{ .global = fields.global });
            __append_store_slot(code, fields.destination, .x9);
        },
        .call_runtime => |*fields| {
            __append_call_runtime(buffers, fields);
        },
        .branch_if_equal => |*fields| {
            __append_branch(buffers, fields, encoder.encode_branch_not_equal(8));
        },
        .branch_if_not_equal => |*fields| {
            __append_branch(buffers, fields, encoder.encode_branch_equal(8));
        },
        .return_value => |slot| {
            __append_load_slot(code, .x0, slot);
            __append_epilogue(code);
        },
    }
}

//
// Returns the offset that reaches the field at `offset` from the pointer in x9. An offset past
// unsigned_offset_max is added to x9 first, with x16 holding it, and the offset is then 0.
//
pub fn __append_field_offset(code: *std.ArrayList(u8), offset: u32) u15 {
    assert(offset % 8 == 0);
    assert(code.unusedCapacitySlice().len >= 20);

    if (offset <= unsigned_offset_max) {
        return @intCast(offset);
    }
    __append_move_constant(code, .x16, offset);
    __append_word(code, encoder.encode_add_register(.x9, .x9, .x16));
    return 0;
}

//
// Appends `adrp x9, target; add x9, x9, :lo12:target` with the two relocations that make x9 the
// address of `target`.
//
pub fn __append_address(buffers: *CodeBuffers, target: Target) void {
    assert(buffers.relocations.unusedCapacitySlice().len >= 2);
    assert(target != .runtime_symbol);

    const offset: u32 = @intCast(buffers.code.items.len);
    buffers.relocations.appendAssumeCapacity(.{
        .offset = offset,
        .kind = .aarch64_page_21,
        .target = target,
    });
    buffers.relocations.appendAssumeCapacity(.{
        .offset = offset + 4,
        .kind = .aarch64_page_offset_12,
        .target = target,
    });
    __append_word(&buffers.code, encoder.encode_adrp(.x9, 0));
    __append_word(&buffers.code, encoder.encode_add_immediate(.x9, .x9, 0));
}

//
// Appends a runtime call: loads each argument slot into its argument register, calls the runtime
// symbol through a relocated `bl`, stores x0 in the destination, and when the call has an
// exception label compares x0 with the exception value and branches there when they are equal.
//
pub fn __append_call_runtime(buffers: *CodeBuffers, call: *const ir.CallRuntime) void {
    assert(call.arguments.len <= ir.runtime_argument_max);
    assert(call.function.len > 0);

    const code = &buffers.code;
    for (call.arguments, 0..) |slot, index| {
        __append_load_slot(code, argument_registers[index], slot);
    }
    buffers.relocations.appendAssumeCapacity(.{
        .offset = @intCast(code.items.len),
        .kind = .aarch64_branch_26,
        .target = .{ .runtime_symbol = call.function },
    });
    __append_word(code, encoder.encode_branch_link(0));
    if (call.destination) |destination| {
        __append_store_slot(code, destination, .x0);
    }
    if (call.on_exception) |label| {
        __append_move_constant(code, .x9, ir.values.exception_value);
        __append_word(code, encoder.encode_cmp_register(.x0, .x9));
        __append_word(code, encoder.encode_branch_not_equal(8));
        __append_jump(buffers, label);
    }
}

//
// Appends a compare of `branch`'s slot with its constant, then `skip`, a conditional branch over
// the next instruction taken when the branch is not, then a `b` to its label. A constant below
// 4096 is compared as an immediate, any other through x10.
//
pub fn __append_branch(buffers: *CodeBuffers, branch: *const ir.Branch, skip: [4]u8) void {
    assert(branch.target < buffers.label_offsets.items.len);
    assert(std.mem.readInt(u32, &skip, .little) & 0xff000010 == 0x54000000);

    const code = &buffers.code;
    __append_load_slot(code, .x9, branch.slot);
    if (std.math.cast(u12, branch.value)) |immediate| {
        __append_word(code, encoder.encode_cmp_immediate(.x9, immediate));
    } else {
        __append_move_constant(code, .x10, branch.value);
        __append_word(code, encoder.encode_cmp_register(.x9, .x10));
    }
    __append_word(code, skip);
    __append_jump(buffers, branch.target);
}

//
// Writes the displacement of every branch of the function just appended, now that every label has
// its place.
//
pub fn __append_function_patch_jumps(buffers: *CodeBuffers) void {
    assert(buffers.jumps.items.len * 4 <= buffers.code.items.len);

    for (buffers.jumps.items) |jump| {
        const label_offset = buffers.label_offsets.items[jump.label];
        assert(label_offset != unplaced_label);
        const displacement = @as(i64, label_offset) - @as(i64, jump.instruction_offset);
        const instruction = buffers.code.items[jump.instruction_offset..][0..4];
        instruction.* = encoder.encode_branch(@intCast(displacement));
    }
}

test {
    _ = @import("aarch64-backend.test.zig");
}
