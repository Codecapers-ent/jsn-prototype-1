//
// Turns one IR function into x86_64 machine code with the System V calling convention, which the
// runtime image uses on every operating system, Windows included. Each IR instruction becomes a
// fixed run of instructions over the frame slots, so generation is one linear pass with a second
// pass over the jumps to fill in their displacements.
//
// The frame: `push rbp; mov rbp, rsp` keeps the chain of frame pointers walkable, then the
// function reserves frame_size bytes, a multiple of 16, so the stack stays 16-byte aligned at
// every call. Slot i sits at rbp - frame_size + 8 * i, so consecutive slots have rising addresses
// and can be passed as an array. A frame of a page or more is reserved a page at a time, touching
// each page in order, because Windows commits its stack one guard page at a time and a runaway
// recursion must fault on the guard page on every system. The code never checks the stack depth.
//

const std = @import("std");
const encoder = @import("x86-64-encoder.zig");
const ir = @import("ir.zig");
const machine_code = @import("machine-code.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const MachineFunction = machine_code.MachineFunction;
const Register = encoder.Register;
const Relocation = machine_code.Relocation;
const Target = machine_code.Target;

//
// The registers System V passes the first six integer arguments in, in order. A compiled function
// receives its six parameters in them and passes a runtime function its arguments in them.
//
pub const argument_registers = [ir.runtime_argument_max]Register{
    .rdi,
    .rsi,
    .rdx,
    .rcx,
    .r8,
    .r9,
};

//
// The size of the pages the prologue touches one at a time: 4 KiB, the smallest page of every
// target and the size of the guard page Windows keeps below a stack.
//
pub const page_size: u32 = 4096;

//
// The most bytes one IR instruction's code takes: call_runtime with six 7-byte loads, the 5-byte
// call, a 7-byte store and the 13-byte exception check is 67. append_function reserves this much
// before each instruction, so the instruction's code is written with no allocation.
//
pub const instruction_size_max: u32 = 80;

//
// The most bytes the prologue takes: push, mov, the 29-byte probe loop with its 12-byte remainder,
// and six 7-byte stores.
//
pub const prologue_size_max: u32 = 96;

//
// The label offset of a label whose place append_function has not reached yet.
//
pub const unplaced_label: u32 = std.math.maxInt(u32);

//
// A jump whose 32-bit displacement waits for its label's place: a `jmp`, `je` or `jne` rel32.
//
pub const Jump = struct {
    //
    // The offset in the code buffer of the 4-byte displacement field, which ends the instruction.
    //
    field_offset: u32,

    //
    // The label the jump goes to.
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
    // The jumps of the function being appended.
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
    assert(buffers.label_offsets.items.len <= buffers.label_offsets.capacity);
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
    assert(code.len > 0);
    return .{
        .id = function.id,
        .code = code,
        .relocations = relocations,
    };
}

//
// Appends the machine code of `function` to buffers.code, and its relocations to
// buffers.relocations with offsets from the start of buffers.code, so a worker can put many
// functions in one buffer. The function starts at the length buffers.code had before the call.
//
pub fn append_function(
    gpa: Allocator,
    buffers: *CodeBuffers,
    function: *const ir.Function,
) Allocator.Error!void {
    assert(ir.is_valid_function(function));
    assert(function.instructions.len > 0);

    buffers.label_offsets.clearRetainingCapacity();
    // One more label than the function has: the place of the exception value constant.
    try buffers.label_offsets.appendNTimes(gpa, unplaced_label, function.label_count + 1);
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
        try buffers.relocations.ensureUnusedCapacity(gpa, 1);
        try buffers.jumps.ensureUnusedCapacity(gpa, 2);
        const start = buffers.code.items.len;
        __append_function_instruction(buffers, size, instruction);
        assert(buffers.code.items.len - start <= instruction_size_max);
    }
    try buffers.code.ensureUnusedCapacity(gpa, 16);
    __append_exception_constant(buffers);
    __append_function_patch_jumps(buffers);
}

//
// Returns the size of the frame of a function with `slot_count` slots: 8 bytes a slot, rounded up
// to 16 so the stack pointer stays 16-byte aligned at every call.
//
pub fn frame_size(slot_count: u32) u32 {
    assert(slot_count >= ir.parameter_slot_count);
    assert(slot_count <= std.math.maxInt(i32) / 8 - 1);

    const size = std.mem.alignForward(u32, slot_count * 8, 16);
    assert(size % 16 == 0);
    return size;
}

//
// Returns the displacement from rbp of `slot` in a frame of `size` bytes.
//
pub fn slot_displacement(size: u32, slot: ir.Slot) i32 {
    assert(@as(u64, slot) * 8 < size);

    const displacement = @as(i32, @intCast(slot * 8)) - @as(i32, @intCast(size));
    assert(displacement < 0);
    return displacement;
}

//
// Appends the prologue: saves the caller's frame pointer, makes rbp the frame pointer, reserves
// `size` bytes (a page at a time with a probe of each page when `size` is a page or more) and
// stores the six argument registers in the parameter slots.
//
pub fn __append_function_prologue(code: *std.ArrayList(u8), size: u32) void {
    assert(size % 16 == 0);
    assert(code.unusedCapacitySlice().len >= prologue_size_max);

    const start = code.items.len;
    code.appendSliceAssumeCapacity(&encoder.push_rbp);
    code.appendSliceAssumeCapacity(&encoder.encode_mov_register64_register64(.rbp, .rsp));
    if (size < page_size) {
        __append_sub_rsp(code, size);
    } else {
        //
        // mov eax, pages; loop: sub rsp, 4096; or qword [rsp], 0; dec rax; jne loop. The jne goes
        // back over the 17 bytes of the loop.
        //
        code.appendSliceAssumeCapacity(
            &encoder.encode_mov_register32_immediate32(.rax, @divFloor(size, page_size)),
        );
        code.appendSliceAssumeCapacity(&encoder.encode_sub_rsp_immediate32(page_size));
        code.appendSliceAssumeCapacity(&encoder.probe_rsp);
        code.appendSliceAssumeCapacity(&encoder.dec_rax);
        code.appendSliceAssumeCapacity(&encoder.encode_jne_relative8(-17));
        const remainder = size % page_size;
        if (remainder > 0) {
            __append_sub_rsp(code, remainder);
            code.appendSliceAssumeCapacity(&encoder.probe_rsp);
        }
    }
    for (argument_registers, 0..) |register, slot| {
        __append_store(code, .rbp, slot_displacement(size, @intCast(slot)), register);
    }
    assert(code.items.len - start <= prologue_size_max);
}

//
// Appends `sub rsp, size`, in the 4-byte form when the size fits a signed byte.
//
pub fn __append_sub_rsp(code: *std.ArrayList(u8), size: u32) void {
    assert(size > 0);
    assert(size % 16 == 0);

    if (size <= std.math.maxInt(i8)) {
        code.appendSliceAssumeCapacity(&encoder.encode_sub_rsp_immediate8(@intCast(size)));
    } else {
        code.appendSliceAssumeCapacity(&encoder.encode_sub_rsp_immediate32(@intCast(size)));
    }
}

//
// Appends `mov register, [base + displacement]`, in the disp8 form when the displacement fits a
// signed byte.
//
pub fn __append_load(
    code: *std.ArrayList(u8),
    register: Register,
    base: Register,
    displacement: i32,
) void {
    assert(base != .rsp);
    assert(code.unusedCapacitySlice().len >= 7);

    if (std.math.cast(i8, displacement)) |short_displacement| {
        code.appendSliceAssumeCapacity(
            &encoder.encode_load64_displacement8(register, base, short_displacement),
        );
    } else {
        code.appendSliceAssumeCapacity(
            &encoder.encode_load64_displacement32(register, base, displacement),
        );
    }
}

//
// Appends `mov [base + displacement], register`, in the disp8 form when the displacement fits a
// signed byte.
//
pub fn __append_store(
    code: *std.ArrayList(u8),
    base: Register,
    displacement: i32,
    register: Register,
) void {
    assert(base != .rsp);
    assert(code.unusedCapacitySlice().len >= 7);

    if (std.math.cast(i8, displacement)) |short_displacement| {
        code.appendSliceAssumeCapacity(
            &encoder.encode_store64_displacement8(base, short_displacement, register),
        );
    } else {
        code.appendSliceAssumeCapacity(
            &encoder.encode_store64_displacement32(base, displacement, register),
        );
    }
}

//
// Appends the code that puts `value` in `register` (numbered below 8): `mov r32, imm32` when the
// value fits 32 unsigned bits, because it zeroes the upper half in half the bytes, else
// `mov r64, imm64`.
//
pub fn __append_move_constant(code: *std.ArrayList(u8), register: Register, value: u64) void {
    assert(@intFromEnum(register) < 8);
    assert(code.unusedCapacitySlice().len >= 10);

    if (std.math.cast(u32, value)) |short_value| {
        code.appendSliceAssumeCapacity(
            &encoder.encode_mov_register32_immediate32(register, short_value),
        );
    } else {
        code.appendSliceAssumeCapacity(&encoder.encode_mov_register64_immediate64(register, value));
    }
}

//
// Appends `bytes`, an instruction that ends in a rel32 displacement to `label`, and records the
// jump so __append_function_patch_jumps fills in the displacement.
//
pub fn __append_jump(buffers: *CodeBuffers, bytes: []const u8, label: ir.Label) void {
    assert(bytes.len >= 5);
    assert(label < buffers.label_offsets.items.len);

    buffers.code.appendSliceAssumeCapacity(bytes);
    buffers.jumps.appendAssumeCapacity(.{
        .field_offset = @intCast(buffers.code.items.len - 4),
        .label = label,
    });
}

//
// Appends the epilogue: `leave` gives back the frame and restores the caller's frame pointer, then
// `ret` returns rax.
//
pub fn __append_epilogue(code: *std.ArrayList(u8)) void {
    assert(code.unusedCapacitySlice().len >= 2);
    assert(code.items.len > 0);

    code.appendSliceAssumeCapacity(&encoder.leave);
    code.appendSliceAssumeCapacity(&encoder.ret);
}

//
// Appends the code of one IR instruction in a frame of `size` bytes. Values pass through rax;
// rcx and rdx hold a second operand.
//
pub fn __append_function_instruction(
    buffers: *CodeBuffers,
    size: u32,
    instruction: *const ir.Instruction,
) void {
    assert(size % 16 == 0);
    assert(buffers.code.unusedCapacitySlice().len >= instruction_size_max);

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
            __append_jump(buffers, &encoder.encode_jmp_relative32(0), label);
        },
        .load_constant => |fields| {
            __append_move_constant(code, .rax, fields.value);
            __append_store(code, .rbp, slot_displacement(size, fields.destination), .rax);
        },
        .move => |fields| {
            __append_load(code, .rax, .rbp, slot_displacement(size, fields.source));
            __append_store(code, .rbp, slot_displacement(size, fields.destination), .rax);
        },
        .load_field => |fields| {
            __append_load(code, .rax, .rbp, slot_displacement(size, fields.base));
            const displacement = __append_field_displacement(code, fields.offset);
            __append_load(code, .rax, .rax, displacement);
            __append_store(code, .rbp, slot_displacement(size, fields.destination), .rax);
        },
        .store_field => |fields| {
            __append_load(code, .rax, .rbp, slot_displacement(size, fields.base));
            __append_load(code, .rcx, .rbp, slot_displacement(size, fields.source));
            const displacement = __append_field_displacement(code, fields.offset);
            __append_store(code, .rax, displacement, .rcx);
        },
        .address_of_slot => |fields| {
            const displacement = slot_displacement(size, fields.slot);
            if (std.math.cast(i8, displacement)) |short_displacement| {
                code.appendSliceAssumeCapacity(
                    &encoder.encode_lea_displacement8(.rax, .rbp, short_displacement),
                );
            } else {
                code.appendSliceAssumeCapacity(
                    &encoder.encode_lea_displacement32(.rax, .rbp, displacement),
                );
            }
            __append_store(code, .rbp, slot_displacement(size, fields.destination), .rax);
        },
        .load_function_address => |fields| {
            __append_address(buffers, .{ .function = fields.function });
            __append_store(code, .rbp, slot_displacement(size, fields.destination), .rax);
        },
        .load_data_address => |fields| {
            __append_address(buffers, .{ .data = fields.data });
            __append_store(code, .rbp, slot_displacement(size, fields.destination), .rax);
        },
        .load_global_address => |fields| {
            __append_address(buffers, .{ .global = fields.global });
            __append_store(code, .rbp, slot_displacement(size, fields.destination), .rax);
        },
        .call_runtime => |*fields| {
            __append_call_runtime(buffers, size, fields);
        },
        .branch_if_equal => |*fields| {
            __append_branch(buffers, size, fields, &encoder.encode_je_relative32(0));
        },
        .branch_if_not_equal => |*fields| {
            __append_branch(buffers, size, fields, &encoder.encode_jne_relative32(0));
        },
        .return_value => |slot| {
            __append_load(code, .rax, .rbp, slot_displacement(size, slot));
            __append_epilogue(code);
        },
    }
}

//
// Returns the displacement that reaches the field at `offset` from the pointer in rax. An offset
// past the 32-bit displacement is added to rax first, with rdx holding it, and the displacement is
// then 0.
//
pub fn __append_field_displacement(code: *std.ArrayList(u8), offset: u32) i32 {
    assert(offset % 8 == 0);
    assert(code.unusedCapacitySlice().len >= 13);

    if (std.math.cast(i32, offset)) |displacement| {
        return displacement;
    }
    code.appendSliceAssumeCapacity(&encoder.encode_mov_register64_immediate64(.rdx, offset));
    code.appendSliceAssumeCapacity(&encoder.encode_add_register64_register64(.rax, .rdx));
    return 0;
}

//
// Appends `lea rax, [rip + disp32]` with a relocation that makes it the address of `target`.
//
pub fn __append_address(buffers: *CodeBuffers, target: Target) void {
    assert(buffers.relocations.unusedCapacitySlice().len >= 1);
    assert(target != .runtime_symbol);

    const instruction = encoder.encode_lea_register64_rip_relative32(.rax, 0);
    buffers.relocations.appendAssumeCapacity(.{
        .offset = @intCast(buffers.code.items.len + 3),
        .kind = .x86_64_pc_relative_32,
        .target = target,
    });
    buffers.code.appendSliceAssumeCapacity(&instruction);
}

//
// Appends a runtime call: loads each argument slot into its argument register, calls the runtime
// symbol through a relocated `call rel32`, stores rax in the destination, and when the call has an
// exception label compares rax with the exception value and jumps there when they are equal.
//
pub fn __append_call_runtime(buffers: *CodeBuffers, size: u32, call: *const ir.CallRuntime) void {
    assert(call.arguments.len <= ir.runtime_argument_max);
    assert(call.function.len > 0);

    const code = &buffers.code;
    for (call.arguments, 0..) |slot, index| {
        __append_load(code, argument_registers[index], .rbp, slot_displacement(size, slot));
    }
    buffers.relocations.appendAssumeCapacity(.{
        .offset = @intCast(code.items.len + 1),
        .kind = .x86_64_pc_relative_32,
        .target = .{ .runtime_symbol = call.function },
    });
    code.appendSliceAssumeCapacity(&encoder.encode_call_relative32(0));
    if (call.destination) |destination| {
        __append_store(code, .rbp, slot_displacement(size, destination), .rax);
    }
    if (call.on_exception) |label| {
        // cmp rax, [rip + disp32] with the exception value constant after the function: 7 bytes
        // in place of a 10-byte movabs and a 3-byte cmp. The displacement ends the instruction
        // like a jump's, so the constant's place is the function's last label.
        const constant_label: ir.Label = @intCast(buffers.label_offsets.items.len - 1);
        __append_jump(buffers, "\x48\x3b\x05\x00\x00\x00\x00", constant_label);
        __append_jump(buffers, &encoder.encode_je_relative32(0), label);
    }
}

//
// When a call of the function just appended compares with the exception value, appends that
// value, 8-byte aligned after int3 padding, and places the function's last label on it.
//
pub fn __append_exception_constant(buffers: *CodeBuffers) void {
    assert(buffers.label_offsets.items.len > 0);
    assert(buffers.code.unusedCapacitySlice().len >= 16);

    const constant_label: ir.Label = @intCast(buffers.label_offsets.items.len - 1);
    for (buffers.jumps.items) |jump| {
        if (jump.label == constant_label) {
            break;
        }
    } else {
        return;
    }
    const code = &buffers.code;
    code.appendNTimesAssumeCapacity(0xcc, (8 - code.items.len % 8) % 8);
    buffers.label_offsets.items[constant_label] = @intCast(code.items.len);
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, ir.values.exception_value, .little);
    code.appendSliceAssumeCapacity(&bytes);
}

//
// Appends a compare of `branch`'s slot with its constant followed by `jump_bytes`, a `je` or `jne`
// rel32 to its label. A constant that sign-extends from 32 bits is compared as an immediate, any
// other through rcx.
//
pub fn __append_branch(
    buffers: *CodeBuffers,
    size: u32,
    branch: *const ir.Branch,
    jump_bytes: []const u8,
) void {
    assert(jump_bytes.len == 6);
    assert(branch.target < buffers.label_offsets.items.len);

    const code = &buffers.code;
    __append_load(code, .rax, .rbp, slot_displacement(size, branch.slot));
    if (std.math.cast(i32, @as(i64, @bitCast(branch.value)))) |immediate| {
        code.appendSliceAssumeCapacity(&encoder.encode_cmp_rax_immediate32(immediate));
    } else {
        code.appendSliceAssumeCapacity(
            &encoder.encode_mov_register64_immediate64(.rcx, branch.value),
        );
        code.appendSliceAssumeCapacity(&encoder.encode_cmp_register64_register64(.rax, .rcx));
    }
    __append_jump(buffers, jump_bytes, branch.target);
}

//
// Writes the displacement of every jump of the function just appended, now that every label has
// its place.
//
pub fn __append_function_patch_jumps(buffers: *CodeBuffers) void {
    assert(buffers.jumps.items.len <= buffers.code.items.len);

    for (buffers.jumps.items) |jump| {
        const label_offset = buffers.label_offsets.items[jump.label];
        assert(label_offset != unplaced_label);
        const displacement = @as(i64, label_offset) - (@as(i64, jump.field_offset) + 4);
        const field = buffers.code.items[jump.field_offset..][0..4];
        std.mem.writeInt(i32, field, @intCast(displacement), .little);
    }
}

test {
    _ = @import("x86-64-backend.test.zig");
}
