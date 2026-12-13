//
// Tests aarch64-backend.zig in two ways. The byte tests compare the code of each function and each
// IR instruction with the bytes LLVM's assembler (llvm-mc, triple aarch64-linux-gnu) gives for the
// same instructions, written beside them; a branch to a label not yet placed is written there as
// `b #0`. The execution tests, which run on aarch64 Linux (natively, or on an x86_64 machine under
// qemu-aarch64 with `zig test -target aarch64-linux --test-cmd qemu-aarch64 --test-cmd-bin`),
// place the generated code in executable memory with small Zig functions as the runtime
// functions, patch the relocations the way the linker does, and call the code.
//

const std = @import("std");
const builtin = @import("builtin");
const backend = @import("aarch64-backend.zig");
const ir = @import("ir.zig");
const machine_code = @import("machine-code.zig");

const Allocator = std.mem.Allocator;
const CodeBuffers = backend.CodeBuffers;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;

//
// Appends `instruction` to `buffers`, after reserving what __append_function_instruction expects
// and making `label_count` unplaced labels.
//
fn append_instruction_for_test(
    gpa: Allocator,
    buffers: *CodeBuffers,
    label_count: u32,
    instruction: ir.Instruction,
) !void {
    try buffers.label_offsets.appendNTimes(gpa, backend.unplaced_label, label_count);
    try buffers.code.ensureUnusedCapacity(gpa, backend.instruction_size_max);
    try buffers.relocations.ensureUnusedCapacity(gpa, 2);
    try buffers.jumps.ensureUnusedCapacity(gpa, 1);
    backend.__append_function_instruction(buffers, &instruction);
}

//
// Returns the code of `instruction` alone with two labels, checking it made no relocation and no
// branch.
//
fn instruction_code_for_test(
    gpa: Allocator,
    buffers: *CodeBuffers,
    instruction: ir.Instruction,
) ![]const u8 {
    try append_instruction_for_test(gpa, buffers, 2, instruction);
    try expectEqual(0, buffers.relocations.items.len);
    try expectEqual(0, buffers.jumps.items.len);
    return buffers.code.items;
}

//
// The function of the sum test: adds 10, 9, ... 1 with jsn_add and counts down with jsn_subtract,
// so it has a forward branch, a backward jump and two runtime calls.
//
const sum_instructions = [_]ir.Instruction{
    .{ .load_constant = .{ .destination = 6, .value = 0 } },
    .{ .load_constant = .{ .destination = 7, .value = 10 } },
    .{ .load_constant = .{ .destination = 8, .value = 1 } },
    .{ .label = 0 },
    .{ .branch_if_equal = .{ .slot = 7, .value = 0, .target = 1 } },
    .{ .call_runtime = .{
        .destination = 6,
        .function = "jsn_add",
        .arguments = &.{ 0, 6, 7 },
        .on_exception = null,
    } },
    .{ .call_runtime = .{
        .destination = 7,
        .function = "jsn_subtract",
        .arguments = &.{ 0, 7, 8 },
        .on_exception = null,
    } },
    .{ .jump = 0 },
    .{ .label = 1 },
    .{ .return_value = 6 },
};

//
// The sum function with id 3, 9 slots (an 80-byte frame) and 2 labels.
//
const sum_function = ir.Function{
    .id = 3,
    .slot_count = 9,
    .label_count = 2,
    .instructions = &sum_instructions,
};

//
// The assembler's bytes for sum_function:
//
//   stp x29, x30, [sp, #-16]!; mov x29, sp; sub sp, sp, #80
//   str x0, [sp]; str x1, [sp, #8]; ... str x5, [sp, #40]
//   movz x9, #0; str x9, [sp, #48]; movz x9, #10; str x9, [sp, #56]
//   movz x9, #1; str x9, [sp, #64]
// loop_start:
//   ldr x9, [sp, #56]; cmp x9, #0; b.ne 1f; b loop_end
// 1:
//   ldr x0, [sp]; ldr x1, [sp, #48]; ldr x2, [sp, #56]; bl jsn_add; str x0, [sp, #48]
//   ldr x0, [sp]; ldr x1, [sp, #56]; ldr x2, [sp, #64]; bl jsn_subtract; str x0, [sp, #56]
//   b loop_start
// loop_end:
//   ldr x0, [sp, #48]; mov sp, x29; ldp x29, x30, [sp], #16; ret
//
// The assembler puts the relocations of the two calls at 0x58 and 0x6c, loop_start at 0x3c and
// loop_end at 0x78.
//
const sum_code = "\xfd\x7b\xbf\xa9\xfd\x03\x00\x91\xff\x43\x01\xd1\xe0\x03\x00\xf9" ++
    "\xe1\x07\x00\xf9\xe2\x0b\x00\xf9\xe3\x0f\x00\xf9\xe4\x13\x00\xf9" ++
    "\xe5\x17\x00\xf9\x09\x00\x80\xd2\xe9\x1b\x00\xf9\x49\x01\x80\xd2" ++
    "\xe9\x1f\x00\xf9\x29\x00\x80\xd2\xe9\x23\x00\xf9\xe9\x1f\x40\xf9" ++
    "\x3f\x01\x00\xf1\x41\x00\x00\x54\x0c\x00\x00\x14\xe0\x03\x40\xf9" ++
    "\xe1\x1b\x40\xf9\xe2\x1f\x40\xf9\x00\x00\x00\x94\xe0\x1b\x00\xf9" ++
    "\xe0\x03\x40\xf9\xe1\x1f\x40\xf9\xe2\x23\x40\xf9\x00\x00\x00\x94" ++
    "\xe0\x1f\x00\xf9\xf2\xff\xff\x17\xe0\x1b\x40\xf9\xbf\x03\x00\x91" ++
    "\xfd\x7b\xc1\xa8\xc0\x03\x5f\xd6";

//
// Checks free_code_buffers frees lists that hold items, so the testing allocator finds no leak.
//
test "free_code_buffers frees every list" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    try buffers.code.appendSlice(gpa, "\xc0\x03\x5f\xd6");
    try buffers.relocations.append(gpa, .{
        .offset = 0,
        .kind = .aarch64_branch_26,
        .target = .{ .runtime_symbol = "jsn_add" },
    });
    try buffers.label_offsets.append(gpa, 0);
    try buffers.jumps.append(gpa, .{
        .instruction_offset = 0,
        .label = 0,
    });
    backend.free_code_buffers(gpa, &buffers);
}

//
// Checks generate_function gives the assembler's bytes for the sum function, its id and the two
// call relocations at the assembler's offsets.
//
test "generate_function gives the assembler's bytes and relocations" {
    const gpa = std.testing.allocator;
    var function = try backend.generate_function(gpa, &sum_function);
    defer machine_code.free_machine_function(gpa, &function);

    try expectEqual(3, function.id);
    try expectEqualSlices(u8, sum_code, function.code);
    try expectEqual(2, function.relocations.len);
    try expectEqual(0x58, function.relocations[0].offset);
    try expectEqual(.aarch64_branch_26, function.relocations[0].kind);
    try expectEqualStrings("jsn_add", function.relocations[0].target.runtime_symbol);
    try expectEqual(0x6c, function.relocations[1].offset);
    try expectEqualStrings("jsn_subtract", function.relocations[1].target.runtime_symbol);
}

//
// Calls generate_function with the allocator checkAllAllocationFailures gives, freeing the result.
//
fn generate_sum_function(gpa: Allocator) !void {
    var function = try backend.generate_function(gpa, &sum_function);
    machine_code.free_machine_function(gpa, &function);
}

//
// Checks generate_function leaks no memory when an allocation fails.
//
test "generate_function frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, generate_sum_function, .{});
}

//
// Checks generate_function makes the same bytes every time, so the output does not depend on
// anything but the IR.
//
test "generate_function is deterministic" {
    const gpa = std.testing.allocator;
    var first = try backend.generate_function(gpa, &sum_function);
    defer machine_code.free_machine_function(gpa, &first);
    var second = try backend.generate_function(gpa, &sum_function);
    defer machine_code.free_machine_function(gpa, &second);

    try expectEqualSlices(u8, first.code, second.code);
}

//
// Checks append_function puts a second function right after the first, with relocations counted
// from the start of the buffer and the labels of the second function its own.
//
test "append_function appends one function after another" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try backend.append_function(gpa, &buffers, &sum_function);
    try backend.append_function(gpa, &buffers, &sum_function);

    try expectEqualSlices(u8, sum_code ++ sum_code, buffers.code.items);
    try expectEqual(4, buffers.relocations.items.len);
    try expectEqual(0x58 + sum_code.len, buffers.relocations.items[2].offset);
    try expectEqual(0x6c + sum_code.len, buffers.relocations.items[3].offset);
    try expectEqualSlices(
        u32,
        &.{ 0x3c + sum_code.len, 0x78 + sum_code.len },
        buffers.label_offsets.items,
    );
}

//
// Calls append_function twice with the allocator checkAllAllocationFailures gives.
//
fn append_two_functions(gpa: Allocator) !void {
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try backend.append_function(gpa, &buffers, &sum_function);
    try backend.append_function(gpa, &buffers, &sum_function);
}

//
// Checks append_function leaks no memory when an allocation fails.
//
test "append_function frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, append_two_functions, .{});
}

//
// Checks frame_size rounds 8 bytes a slot up to 16.
//
test "frame_size rounds the slots up to 16 bytes" {
    try expectEqual(48, backend.frame_size(6));
    try expectEqual(64, backend.frame_size(7));
    try expectEqual(64, backend.frame_size(8));
    try expectEqual(40000, backend.frame_size(5000));
}

//
// Checks __append_word appends the 4 bytes of an instruction.
//
test "__append_word appends one instruction" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, 8);
    backend.__append_word(&code, .{ 0xc0, 0x03, 0x5f, 0xd6 });
    backend.__append_word(&code, .{ 0x1f, 0x20, 0x03, 0xd5 });
    try expectEqualSlices(u8, "\xc0\x03\x5f\xd6\x1f\x20\x03\xd5", code.items);
}

//
// The parameter stores at the end of every prologue: str x0, [sp]; str x1, [sp, #8]; ...
// str x5, [sp, #40].
//
const parameter_stores = "\xe0\x03\x00\xf9\xe1\x07\x00\xf9\xe2\x0b\x00\xf9\xe3\x0f\x00\xf9" ++
    "\xe4\x13\x00\xf9\xe5\x17\x00\xf9";

//
// Checks the prologue of frames below a page, which reserves each in one sub with no probe.
//
test "__append_function_prologue reserves a frame below a page without probes" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { size: u32, code: []const u8 }{
        // stp x29, x30, [sp, #-16]!; mov x29, sp; sub sp, sp, #64
        .{
            .size = 64,
            .code = "\xfd\x7b\xbf\xa9\xfd\x03\x00\x91\xff\x03\x01\xd1" ++ parameter_stores,
        },
        // stp x29, x30, [sp, #-16]!; mov x29, sp; sub sp, sp, #4080
        .{
            .size = 4080,
            .code = "\xfd\x7b\xbf\xa9\xfd\x03\x00\x91\xff\xc3\x3f\xd1" ++ parameter_stores,
        },
    };
    for (cases) |case| {
        var code: std.ArrayList(u8) = .empty;
        defer code.deinit(gpa);
        try code.ensureUnusedCapacity(gpa, backend.prologue_size_max);
        backend.__append_function_prologue(&code, case.size);
        try expectEqualSlices(u8, case.code, code.items);
    }
}

//
// Checks the prologue of frames of a page or more: a one-page frame with no remainder, two pages
// and 64 bytes, and 70000 pages and 4080 bytes, whose page count takes a movz and a movk.
//
test "__append_function_prologue probes every page of a large frame" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { size: u32, code: []const u8 }{
        // stp x29, x30, [sp, #-16]!; mov x29, sp; movz x16, #1
        // 1: sub sp, sp, #1, lsl #12; str xzr, [sp]; subs x16, x16, #1; b.ne 1b
        .{
            .size = 4096,
            .code = "\xfd\x7b\xbf\xa9\xfd\x03\x00\x91\x30\x00\x80\xd2\xff\x07\x40\xd1" ++
                "\xff\x03\x00\xf9\x10\x06\x00\xf1\xa1\xff\xff\x54" ++ parameter_stores,
        },
        // stp x29, x30, [sp, #-16]!; mov x29, sp; movz x16, #2
        // 1: sub sp, sp, #1, lsl #12; str xzr, [sp]; subs x16, x16, #1; b.ne 1b
        // sub sp, sp, #64; str xzr, [sp]
        .{
            .size = 8256,
            .code = "\xfd\x7b\xbf\xa9\xfd\x03\x00\x91\x50\x00\x80\xd2\xff\x07\x40\xd1" ++
                "\xff\x03\x00\xf9\x10\x06\x00\xf1\xa1\xff\xff\x54\xff\x03\x01\xd1" ++
                "\xff\x03\x00\xf9" ++ parameter_stores,
        },
        // stp x29, x30, [sp, #-16]!; mov x29, sp; movz x16, #0x1170; movk x16, #1, lsl #16
        // 1: sub sp, sp, #1, lsl #12; str xzr, [sp]; subs x16, x16, #1; b.ne 1b
        // sub sp, sp, #4080; str xzr, [sp]
        .{
            .size = 70000 * 4096 + 4080,
            .code = "\xfd\x7b\xbf\xa9\xfd\x03\x00\x91\x10\x2e\x82\xd2\x30\x00\xa0\xf2" ++
                "\xff\x07\x40\xd1\xff\x03\x00\xf9\x10\x06\x00\xf1\xa1\xff\xff\x54" ++
                "\xff\xc3\x3f\xd1\xff\x03\x00\xf9" ++ parameter_stores,
        },
    };
    for (cases) |case| {
        var code: std.ArrayList(u8) = .empty;
        defer code.deinit(gpa);
        try code.ensureUnusedCapacity(gpa, backend.prologue_size_max);
        backend.__append_function_prologue(&code, case.size);
        try expectEqualSlices(u8, case.code, code.items);
    }
}

//
// Checks __append_move_constant for zero, a 16-bit value, a value with only high bits, a value
// with every 16 bits set and the exception value.
//
test "__append_move_constant moves only the 16 bits that are not zero" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { value: u64, code: []const u8 }{
        // movz x9, #0
        .{ .value = 0, .code = "\x09\x00\x80\xd2" },
        // movz x9, #42
        .{ .value = 42, .code = "\x49\x05\x80\xd2" },
        // movz x9, #1, lsl #32
        .{ .value = 0x1_0000_0000, .code = "\x29\x00\xc0\xd2" },
        // movz x9, #0xdef0; movk x9, #0x9abc, lsl #16; movk x9, #0x5678, lsl #32;
        // movk x9, #0x1234, lsl #48
        .{
            .value = 0x1234_5678_9abc_def0,
            .code = "\x09\xde\x9b\xd2\x89\x57\xb3\xf2\x09\xcf\xca\xf2\x89\x46\xe2\xf2",
        },
        // movz x9, #5; movk x9, #0xfffa, lsl #48
        .{ .value = ir.values.exception_value, .code = "\xa9\x00\x80\xd2\x49\xff\xff\xf2" },
    };
    for (cases) |case| {
        var code: std.ArrayList(u8) = .empty;
        defer code.deinit(gpa);
        try code.ensureUnusedCapacity(gpa, 16);
        backend.__append_move_constant(&code, .x9, case.value);
        try expectEqualSlices(u8, case.code, code.items);
    }
}

//
// Checks __append_stack_address uses one add up to 4095 and an add of a register above.
//
test "__append_stack_address adds the offset to the stack pointer" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, 16);
    backend.__append_stack_address(&code, .x9, 48);
    backend.__append_stack_address(&code, .x17, 40000);
    // add x9, sp, #48; movz x17, #40000; add x17, sp, x17
    try expectEqualSlices(u8, "\xe9\xc3\x00\x91\x11\x88\x93\xd2\xf1\x63\x31\x8b", code.items);
}

//
// Checks __append_load_slot with a near slot and a slot past the reach of the immediate.
//
test "__append_load_slot reaches near and far slots" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, 32);
    backend.__append_load_slot(&code, .x9, 4095);
    backend.__append_load_slot(&code, .x9, 5000);
    // ldr x9, [sp, #32760]; movz x17, #40000; add x17, sp, x17; ldr x9, [x17]
    try expectEqualSlices(
        u8,
        "\xe9\xff\x7f\xf9\x11\x88\x93\xd2\xf1\x63\x31\x8b\x29\x02\x40\xf9",
        code.items,
    );
}

//
// Checks __append_store_slot with a near slot and a slot past the reach of the immediate.
//
test "__append_store_slot reaches near and far slots" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, 32);
    backend.__append_store_slot(&code, 7, .x9);
    backend.__append_store_slot(&code, 5001, .x9);
    // str x9, [sp, #56]; movz x17, #40008; add x17, sp, x17; str x9, [x17]
    try expectEqualSlices(
        u8,
        "\xe9\x1f\x00\xf9\x11\x89\x93\xd2\xf1\x63\x31\x8b\x29\x02\x00\xf9",
        code.items,
    );
}

//
// Checks __append_jump appends `b #0` and records it.
//
test "__append_jump records the branch" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.label_offsets.appendNTimes(gpa, backend.unplaced_label, 3);
    try buffers.code.appendSlice(gpa, "\x1f\x20\x03\xd5");
    try buffers.code.ensureUnusedCapacity(gpa, 4);
    try buffers.jumps.ensureUnusedCapacity(gpa, 1);
    backend.__append_jump(&buffers, 2);

    // nop; b #0
    try expectEqualSlices(u8, "\x1f\x20\x03\xd5\x00\x00\x00\x14", buffers.code.items);
    try expectEqual(1, buffers.jumps.items.len);
    try expectEqual(4, buffers.jumps.items[0].instruction_offset);
    try expectEqual(2, buffers.jumps.items[0].label);
}

//
// Checks the epilogue is `mov sp, x29; ldp x29, x30, [sp], #16; ret`.
//
test "__append_epilogue restores the frame and returns" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.appendSlice(gpa, "\x1f\x20\x03\xd5");
    try code.ensureUnusedCapacity(gpa, 12);
    backend.__append_epilogue(&code);
    try expectEqualSlices(
        u8,
        "\x1f\x20\x03\xd5\xbf\x03\x00\x91\xfd\x7b\xc1\xa8\xc0\x03\x5f\xd6",
        code.items,
    );
}

//
// Checks a label takes no bytes and records the place it marks.
//
test "__append_function_instruction places a label" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.code.appendSlice(gpa, "\x1f\x20\x03\xd5");
    try append_instruction_for_test(gpa, &buffers, 2, .{ .label = 1 });
    try expectEqual(4, buffers.code.items.len);
    try expectEqualSlices(u32, &.{ backend.unplaced_label, 4 }, buffers.label_offsets.items);
}

//
// Checks a jump is `b` with the branch recorded.
//
test "__append_function_instruction encodes jump" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try append_instruction_for_test(gpa, &buffers, 2, .{ .jump = 1 });
    try expectEqualSlices(u8, "\x00\x00\x00\x14", buffers.code.items);
    try expectEqual(0, buffers.jumps.items[0].instruction_offset);
    try expectEqual(1, buffers.jumps.items[0].label);
}

//
// Checks load_constant with a 16-bit value and the true value.
//
test "__append_function_instruction encodes load_constant" {
    const gpa = std.testing.allocator;
    var small: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &small);
    var large: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &large);

    // movz x9, #42; str x9, [sp, #48]
    try expectEqualSlices(
        u8,
        "\x49\x05\x80\xd2\xe9\x1b\x00\xf9",
        try instruction_code_for_test(gpa, &small, .{
            .load_constant = .{ .destination = 6, .value = 42 },
        }),
    );
    // movz x9, #3; movk x9, #0xfffa, lsl #48; str x9, [sp, #56]
    try expectEqualSlices(
        u8,
        "\x69\x00\x80\xd2\x49\xff\xff\xf2\xe9\x1f\x00\xf9",
        try instruction_code_for_test(gpa, &large, .{
            .load_constant = .{ .destination = 7, .value = ir.values.true_value },
        }),
    );
}

//
// Checks move between near slots and between far slots.
//
test "__append_function_instruction encodes move" {
    const gpa = std.testing.allocator;
    var near: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &near);
    var far: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &far);

    // ldr x9, [sp, #8]; str x9, [sp, #56]
    try expectEqualSlices(
        u8,
        "\xe9\x07\x40\xf9\xe9\x1f\x00\xf9",
        try instruction_code_for_test(gpa, &near, .{
            .move = .{ .destination = 7, .source = 1 },
        }),
    );
    // movz x17, #40000; add x17, sp, x17; ldr x9, [x17];
    // movz x17, #40008; add x17, sp, x17; str x9, [x17]
    try expectEqualSlices(
        u8,
        "\x11\x88\x93\xd2\xf1\x63\x31\x8b\x29\x02\x40\xf9\x11\x89\x93\xd2" ++
            "\xf1\x63\x31\x8b\x29\x02\x00\xf9",
        try instruction_code_for_test(gpa, &far, .{
            .move = .{ .destination = 5001, .source = 5000 },
        }),
    );
}

//
// Checks load_field at small, the largest immediate, and larger offsets.
//
test "__append_function_instruction encodes load_field" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { offset: u32, code: []const u8 }{
        // ldr x9, [sp, #32]; ldr x9, [x9, #16]; str x9, [sp, #48]
        .{
            .offset = 16,
            .code = "\xe9\x13\x40\xf9\x29\x09\x40\xf9\xe9\x1b\x00\xf9",
        },
        // ldr x9, [sp, #32]; ldr x9, [x9, #32760]; str x9, [sp, #48]
        .{
            .offset = 32760,
            .code = "\xe9\x13\x40\xf9\x29\xfd\x7f\xf9\xe9\x1b\x00\xf9",
        },
        // ldr x9, [sp, #32]; movz x16, #0x8000; add x9, x9, x16; ldr x9, [x9]; str x9, [sp, #48]
        .{
            .offset = 32768,
            .code = "\xe9\x13\x40\xf9\x10\x00\x90\xd2\x29\x01\x10\x8b\x29\x01\x40\xf9" ++
                "\xe9\x1b\x00\xf9",
        },
        // ldr x9, [sp, #32]; movz x16, #0x8000, lsl #16; add x9, x9, x16; ldr x9, [x9];
        // str x9, [sp, #48]
        .{
            .offset = 0x80000000,
            .code = "\xe9\x13\x40\xf9\x10\x00\xb0\xd2\x29\x01\x10\x8b\x29\x01\x40\xf9" ++
                "\xe9\x1b\x00\xf9",
        },
    };
    for (cases) |case| {
        var buffers: CodeBuffers = .{};
        defer backend.free_code_buffers(gpa, &buffers);
        try expectEqualSlices(
            u8,
            case.code,
            try instruction_code_for_test(gpa, &buffers, .{
                .load_field = .{ .destination = 6, .base = 4, .offset = case.offset },
            }),
        );
    }
}

//
// Checks store_field at a small and a large offset.
//
test "__append_function_instruction encodes store_field" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { offset: u32, code: []const u8 }{
        // ldr x9, [sp, #32]; ldr x10, [sp, #48]; str x10, [x9, #24]
        .{
            .offset = 24,
            .code = "\xe9\x13\x40\xf9\xea\x1b\x40\xf9\x2a\x0d\x00\xf9",
        },
        // ldr x9, [sp, #32]; ldr x10, [sp, #48]; movz x16, #0xfff8; movk x16, #0xffff, lsl #16;
        // add x9, x9, x16; str x10, [x9]
        .{
            .offset = 0xfffffff8,
            .code = "\xe9\x13\x40\xf9\xea\x1b\x40\xf9\x10\xff\x9f\xd2\xf0\xff\xbf\xf2" ++
                "\x29\x01\x10\x8b\x2a\x01\x00\xf9",
        },
    };
    for (cases) |case| {
        var buffers: CodeBuffers = .{};
        defer backend.free_code_buffers(gpa, &buffers);
        try expectEqualSlices(
            u8,
            case.code,
            try instruction_code_for_test(gpa, &buffers, .{
                .store_field = .{ .base = 4, .offset = case.offset, .source = 6 },
            }),
        );
    }
}

//
// Checks address_of_slot of a near slot and of a slot past the reach of the add immediate.
//
test "__append_function_instruction encodes address_of_slot" {
    const gpa = std.testing.allocator;
    var near: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &near);
    var far: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &far);

    // add x9, sp, #48; str x9, [sp, #56]
    try expectEqualSlices(
        u8,
        "\xe9\xc3\x00\x91\xe9\x1f\x00\xf9",
        try instruction_code_for_test(gpa, &near, .{
            .address_of_slot = .{ .destination = 7, .slot = 6 },
        }),
    );
    // movz x9, #4800; add x9, sp, x9; str x9, [sp, #56]
    try expectEqualSlices(
        u8,
        "\x09\x58\x82\xd2\xe9\x63\x29\x8b\xe9\x1f\x00\xf9",
        try instruction_code_for_test(gpa, &far, .{
            .address_of_slot = .{ .destination = 7, .slot = 600 },
        }),
    );
}

//
// Checks the three address loads are adrp and add with a relocation each, then a store.
//
test "__append_function_instruction encodes the address loads" {
    const gpa = std.testing.allocator;
    const instructions = [_]ir.Instruction{
        .{ .load_function_address = .{ .destination = 7, .function = 11 } },
        .{ .load_data_address = .{ .destination = 7, .data = 12 } },
        .{ .load_global_address = .{ .destination = 7, .global = 13 } },
    };
    const targets = [_]machine_code.Target{
        .{ .function = 11 },
        .{ .data = 12 },
        .{ .global = 13 },
    };
    for (instructions, targets) |instruction, target| {
        var buffers: CodeBuffers = .{};
        defer backend.free_code_buffers(gpa, &buffers);
        try buffers.code.appendSlice(gpa, "\x1f\x20\x03\xd5");
        try append_instruction_for_test(gpa, &buffers, 0, instruction);
        // nop; adrp x9, target; add x9, x9, :lo12:target; str x9, [sp, #56]
        try expectEqualSlices(
            u8,
            "\x1f\x20\x03\xd5\x09\x00\x00\x90\x29\x01\x00\x91\xe9\x1f\x00\xf9",
            buffers.code.items,
        );
        try expectEqual(2, buffers.relocations.items.len);
        try expectEqual(4, buffers.relocations.items[0].offset);
        try expectEqual(.aarch64_page_21, buffers.relocations.items[0].kind);
        try expectEqual(target, buffers.relocations.items[0].target);
        try expectEqual(8, buffers.relocations.items[1].offset);
        try expectEqual(.aarch64_page_offset_12, buffers.relocations.items[1].kind);
        try expectEqual(target, buffers.relocations.items[1].target);
    }
}

//
// Checks a call with three arguments and a destination, and its relocation.
//
test "__append_function_instruction encodes call_runtime with a destination" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try append_instruction_for_test(gpa, &buffers, 0, .{ .call_runtime = .{
        .destination = 6,
        .function = "jsn_add",
        .arguments = &.{ 0, 6, 7 },
        .on_exception = null,
    } });
    // ldr x0, [sp]; ldr x1, [sp, #48]; ldr x2, [sp, #56]; bl jsn_add; str x0, [sp, #48]
    try expectEqualSlices(
        u8,
        "\xe0\x03\x40\xf9\xe1\x1b\x40\xf9\xe2\x1f\x40\xf9\x00\x00\x00\x94" ++
            "\xe0\x1b\x00\xf9",
        buffers.code.items,
    );
    try expectEqual(1, buffers.relocations.items.len);
    try expectEqual(12, buffers.relocations.items[0].offset);
    try expectEqual(.aarch64_branch_26, buffers.relocations.items[0].kind);
    try expectEqualStrings("jsn_add", buffers.relocations.items[0].target.runtime_symbol);
    try expectEqual(0, buffers.jumps.items.len);
}

//
// Checks a call with six arguments, no destination and an exception label: the arguments go in x0
// to x5, and the result is compared with the exception value.
//
test "__append_function_instruction encodes call_runtime with an exception label" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try append_instruction_for_test(gpa, &buffers, 2, .{ .call_runtime = .{
        .destination = null,
        .function = "jsn_six",
        .arguments = &.{ 0, 1, 2, 3, 4, 5 },
        .on_exception = 1,
    } });
    // ldr x0, [sp]; ldr x1, [sp, #8]; ... ldr x5, [sp, #40]; bl jsn_six; movz x9, #5;
    // movk x9, #0xfffa, lsl #48; cmp x0, x9; b.ne #8; b #0
    try expectEqualSlices(
        u8,
        "\xe0\x03\x40\xf9\xe1\x07\x40\xf9\xe2\x0b\x40\xf9\xe3\x0f\x40\xf9" ++
            "\xe4\x13\x40\xf9\xe5\x17\x40\xf9\x00\x00\x00\x94\xa9\x00\x80\xd2" ++
            "\x49\xff\xff\xf2\x1f\x00\x09\xeb\x41\x00\x00\x54\x00\x00\x00\x14",
        buffers.code.items,
    );
    try expectEqual(24, buffers.relocations.items[0].offset);
    try expectEqual(1, buffers.jumps.items.len);
    try expectEqual(44, buffers.jumps.items[0].instruction_offset);
    try expectEqual(1, buffers.jumps.items[0].label);
}

//
// Checks a call with no arguments, no destination and no exception label is the call alone.
//
test "__append_function_instruction encodes call_runtime with no arguments" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try append_instruction_for_test(gpa, &buffers, 0, .{ .call_runtime = .{
        .destination = null,
        .function = "jsn_none",
        .arguments = &.{},
        .on_exception = null,
    } });
    // bl jsn_none
    try expectEqualSlices(u8, "\x00\x00\x00\x94", buffers.code.items);
    try expectEqual(0, buffers.relocations.items[0].offset);
}

//
// Checks branch_if_equal with a constant below 4096, which compares as an immediate, and
// branch_if_not_equal with 4096 and a 64-bit constant, which go through x10.
//
test "__append_function_instruction encodes the branches" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { instruction: ir.Instruction, code: []const u8 }{
        // ldr x9, [sp, #56]; cmp x9, #1000; b.ne #8; b #0
        .{
            .instruction = .{ .branch_if_equal = .{ .slot = 7, .value = 1000, .target = 1 } },
            .code = "\xe9\x1f\x40\xf9\x3f\xa1\x0f\xf1\x41\x00\x00\x54\x00\x00\x00\x14",
        },
        // ldr x9, [sp, #56]; movz x10, #4096; cmp x9, x10; b.eq #8; b #0
        .{
            .instruction = .{ .branch_if_not_equal = .{ .slot = 7, .value = 4096, .target = 1 } },
            .code = "\xe9\x1f\x40\xf9\x0a\x00\x82\xd2\x3f\x01\x0a\xeb\x40\x00\x00\x54" ++
                "\x00\x00\x00\x14",
        },
        // ldr x9, [sp, #56]; movz x10, #1; movk x10, #0xfffa, lsl #48; cmp x9, x10; b.eq #8;
        // b #0
        .{
            .instruction = .{ .branch_if_not_equal = .{
                .slot = 7,
                .value = ir.values.null_value,
                .target = 1,
            } },
            .code = "\xe9\x1f\x40\xf9\x2a\x00\x80\xd2\x4a\xff\xff\xf2\x3f\x01\x0a\xeb" ++
                "\x40\x00\x00\x54\x00\x00\x00\x14",
        },
    };
    for (cases) |case| {
        var buffers: CodeBuffers = .{};
        defer backend.free_code_buffers(gpa, &buffers);
        try append_instruction_for_test(gpa, &buffers, 2, case.instruction);
        try expectEqualSlices(u8, case.code, buffers.code.items);
        try expectEqual(1, buffers.jumps.items.len);
        try expectEqual(case.code.len - 4, buffers.jumps.items[0].instruction_offset);
        try expectEqual(1, buffers.jumps.items[0].label);
    }
}

//
// Checks return_value loads the slot into x0 and ends with the epilogue.
//
test "__append_function_instruction encodes return_value" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    // ldr x0, [sp, #56]; mov sp, x29; ldp x29, x30, [sp], #16; ret
    try expectEqualSlices(
        u8,
        "\xe0\x1f\x40\xf9\xbf\x03\x00\x91\xfd\x7b\xc1\xa8\xc0\x03\x5f\xd6",
        try instruction_code_for_test(gpa, &buffers, .{ .return_value = 7 }),
    );
}

//
// Checks __append_field_offset passes an offset up to 32760 through and adds a larger one to x9.
//
test "__append_field_offset adds only offsets past the immediate" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, 32);
    try expectEqual(32760, backend.__append_field_offset(&code, 32760));
    try expectEqual(0, code.items.len);
    try expectEqual(0, backend.__append_field_offset(&code, 32768));
    // movz x16, #0x8000; add x9, x9, x16
    try expectEqualSlices(u8, "\x10\x00\x90\xd2\x29\x01\x10\x8b", code.items);
}

//
// Checks __append_address appends adrp and add with their two relocations.
//
test "__append_address appends adrp, add and their relocations" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.code.ensureUnusedCapacity(gpa, 8);
    try buffers.relocations.ensureUnusedCapacity(gpa, 2);
    backend.__append_address(&buffers, .{ .data = 5 });
    // adrp x9, target; add x9, x9, :lo12:target
    try expectEqualSlices(u8, "\x09\x00\x00\x90\x29\x01\x00\x91", buffers.code.items);
    try expectEqual(0, buffers.relocations.items[0].offset);
    try expectEqual(4, buffers.relocations.items[1].offset);
    try expectEqual(machine_code.Target{ .data = 5 }, buffers.relocations.items[1].target);
}

//
// Checks __append_call_runtime on its own with one argument, a destination and an exception label.
//
test "__append_call_runtime loads the arguments and checks the result" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.label_offsets.appendNTimes(gpa, backend.unplaced_label, 1);
    try buffers.code.ensureUnusedCapacity(gpa, backend.instruction_size_max);
    try buffers.relocations.ensureUnusedCapacity(gpa, 1);
    try buffers.jumps.ensureUnusedCapacity(gpa, 1);
    const call = ir.CallRuntime{
        .destination = 7,
        .function = "jsn_one",
        .arguments = &.{0},
        .on_exception = 0,
    };
    backend.__append_call_runtime(&buffers, &call);
    // ldr x0, [sp]; bl jsn_one; str x0, [sp, #56]; movz x9, #5; movk x9, #0xfffa, lsl #48;
    // cmp x0, x9; b.ne #8; b #0
    try expectEqualSlices(
        u8,
        "\xe0\x03\x40\xf9\x00\x00\x00\x94\xe0\x1f\x00\xf9\xa9\x00\x80\xd2" ++
            "\x49\xff\xff\xf2\x1f\x00\x09\xeb\x41\x00\x00\x54\x00\x00\x00\x14",
        buffers.code.items,
    );
    try expectEqual(4, buffers.relocations.items[0].offset);
    try expectEqual(28, buffers.jumps.items[0].instruction_offset);
}

//
// Checks __append_branch on its own appends the skip branch it is given.
//
test "__append_branch appends the compare, the given skip and the branch" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.label_offsets.appendNTimes(gpa, backend.unplaced_label, 1);
    try buffers.code.ensureUnusedCapacity(gpa, backend.instruction_size_max);
    try buffers.jumps.ensureUnusedCapacity(gpa, 1);
    const branch = ir.Branch{
        .slot = 7,
        .value = 1000,
        .target = 0,
    };
    backend.__append_branch(&buffers, &branch, .{ 0x40, 0x00, 0x00, 0x54 });
    // ldr x9, [sp, #56]; cmp x9, #1000; b.eq #8; b #0
    try expectEqualSlices(
        u8,
        "\xe9\x1f\x40\xf9\x3f\xa1\x0f\xf1\x40\x00\x00\x54\x00\x00\x00\x14",
        buffers.code.items,
    );
}

//
// Checks __append_function_patch_jumps writes a forward and a backward displacement, each from the
// branch to its label.
//
test "__append_function_patch_jumps writes each displacement" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.code.appendNTimes(gpa, 0, 32);
    try buffers.label_offsets.appendSlice(gpa, &.{ 4, 28 });
    try buffers.jumps.appendSlice(gpa, &.{
        .{ .instruction_offset = 8, .label = 1 },
        .{ .instruction_offset = 20, .label = 0 },
    });
    backend.__append_function_patch_jumps(&buffers);
    // b #20 at 8; b #-16 at 20
    try expectEqualSlices(u8, "\x05\x00\x00\x14", buffers.code.items[8..12]);
    try expectEqualSlices(u8, "\xfc\xff\xff\x17", buffers.code.items[20..24]);
}

//
// The tests below run the generated code. A runtime function is a Zig function with the C calling
// convention, reached through a stub `ldr x16, #8; br x16; .quad address`, or a few instructions
// of its own.
//

//
// A runtime function of an execution test.
//
const RuntimeFunction = union(enum) {
    //
    // The address of a Zig function with the C calling convention.
    //
    callback: usize,

    //
    // Machine code placed in the executable memory.
    //
    code: []const u8,
};

//
// A runtime symbol of an execution test, by the name the IR calls it.
//
const RuntimeSymbol = struct {
    //
    // The symbol name a call_runtime names.
    //
    name: []const u8,

    //
    // What the call reaches.
    //
    function: RuntimeFunction,
};

//
// What an execution test runs: functions whose ids are their indexes, the runtime symbols they
// call, the data blobs by id and the number of global cells.
//
const TestProgram = struct {
    //
    // The functions, each with its index as its id.
    //
    functions: []const ir.Function,

    //
    // The runtime symbols the functions call, each given a 16-byte stub.
    //
    runtime_symbols: []const RuntimeSymbol,

    //
    // The bytes of each data blob, by id, at most 8.
    //
    data_blobs: []const []const u8 = &.{},

    //
    // How many 8-byte global cells the program has, all zero at the start.
    //
    global_count: u32 = 0,
};

//
// A program placed in executable memory: code, then one 16-byte stub per runtime symbol, then the
// data blobs, then the global cells.
//
const LoadedProgram = struct {
    //
    // The readable, writable and executable mapping that holds it all.
    //
    memory: []align(std.heap.page_size_min) u8,

    //
    // The offset in `memory` of each function, by id.
    //
    function_offsets: []u32,

    //
    // The offset in `memory` of the first runtime symbol's stub.
    //
    stubs_offset: u32,

    //
    // The offset in `memory` of the first global cell.
    //
    global_offset: u32,
};

//
// The signature of a compiled function, as the runtime calls it.
//
const CompiledFunction = *const fn (u64, u64, u64, u64, u64, u64) callconv(.c) u64;

//
// Whether this machine runs the generated code: aarch64 Linux, natively or under qemu-aarch64,
// where anonymous memory can be mapped readable, writable and executable. A constant, so other
// targets skip the execution tests without compiling them.
//
const can_execute = builtin.cpu.arch == .aarch64 and builtin.os.tag == .linux;

//
// Makes the instruction cache see the code written to `memory`: cleans each data cache line to
// the point of unification, invalidates each instruction cache line, then waits for both, as the
// Arm architecture requires before running code that was written as data.
//
fn flush_instruction_cache(memory: []const u8) void {
    if (builtin.cpu.arch != .aarch64) {
        return;
    }
    const cache_type = asm volatile ("mrs %[cache_type], ctr_el0"
        : [cache_type] "=r" (-> u64),
    );
    const data_line_size = @as(u64, 4) << @intCast((cache_type >> 16) & 15);
    const instruction_line_size = @as(u64, 4) << @intCast(cache_type & 15);
    const start = @intFromPtr(memory.ptr);
    const end = start + memory.len;
    var address = start & ~(data_line_size - 1);
    while (address < end) : (address += data_line_size) {
        asm volatile ("dc cvau, %[address]"
            :
            : [address] "r" (address),
            : .{ .memory = true });
    }
    asm volatile ("dsb ish" ::: .{ .memory = true });
    address = start & ~(instruction_line_size - 1);
    while (address < end) : (address += instruction_line_size) {
        asm volatile ("ic ivau, %[address]"
            :
            : [address] "r" (address),
            : .{ .memory = true });
    }
    asm volatile ("dsb ish" ::: .{ .memory = true });
    asm volatile ("isb" ::: .{ .memory = true });
}

//
// Generates every function of `program`, places it all in executable memory and patches every
// relocation, the way the linker does.
//
fn load_program(gpa: Allocator, program: *const TestProgram) !LoadedProgram {
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    const function_offsets = try gpa.alloc(u32, program.functions.len);
    errdefer gpa.free(function_offsets);
    for (program.functions, 0..) |*function, index| {
        try expectEqual(index, function.id);
        function_offsets[index] = @intCast(buffers.code.items.len);
        try backend.append_function(gpa, &buffers, function);
    }

    const stubs_offset = std.mem.alignForward(usize, buffers.code.items.len, 16);
    var data_offsets: [8]usize = undefined;
    var offset = stubs_offset + 16 * program.runtime_symbols.len;
    for (program.data_blobs, 0..) |blob, index| {
        data_offsets[index] = offset;
        offset = std.mem.alignForward(usize, offset + blob.len, 8);
    }
    const global_offset = offset;
    const size = std.mem.alignForward(
        usize,
        global_offset + 8 * program.global_count,
        std.heap.page_size_min,
    );
    const memory = try std.posix.mmap(
        null,
        size,
        .{ .READ = true, .WRITE = true, .EXEC = true },
        .{ .TYPE = .PRIVATE, .ANONYMOUS = true },
        -1,
        0,
    );
    @memset(memory, 0);
    @memcpy(memory[0..buffers.code.items.len], buffers.code.items);
    for (program.runtime_symbols, 0..) |symbol, index| {
        const stub = memory[stubs_offset + 16 * index ..][0..16];
        switch (symbol.function) {
            .callback => |address| {
                // ldr x16, #8; br x16; .quad address
                stub[0..8].* = "\x50\x00\x00\x58\x00\x02\x1f\xd6".*;
                std.mem.writeInt(u64, stub[8..16], address, .little);
            },
            .code => |bytes| @memcpy(stub[0..bytes.len], bytes),
        }
    }
    for (program.data_blobs, 0..) |blob, index| {
        @memcpy(memory[data_offsets[index]..][0..blob.len], blob);
    }

    const base = @intFromPtr(memory.ptr);
    for (buffers.relocations.items) |relocation| {
        const target_offset: usize = switch (relocation.target) {
            .function => |id| function_offsets[id],
            .data => |id| data_offsets[id],
            .global => |id| global_offset + 8 * @as(usize, id),
            .runtime_symbol => |name| stubs_offset + 16 * symbol_index(program, name),
        };
        patch_relocation(memory, base, relocation.offset, relocation.kind, base + target_offset);
    }
    flush_instruction_cache(memory);
    return .{
        .memory = memory,
        .function_offsets = function_offsets,
        .stubs_offset = @intCast(stubs_offset),
        .global_offset = @intCast(global_offset),
    };
}

//
// Writes `target_address` into the instruction at `offset` of `memory`, which is mapped at `base`,
// the way the linker applies a relocation of `kind`.
//
fn patch_relocation(
    memory: []u8,
    base: u64,
    offset: u32,
    kind: machine_code.RelocationKind,
    target_address: u64,
) void {
    const field = memory[offset..][0..4];
    var instruction = std.mem.readInt(u32, field, .little);
    const place = base + offset;
    switch (kind) {
        .aarch64_branch_26 => {
            const displacement = @as(i64, @bitCast(target_address -% place));
            const words: u26 = @bitCast(@as(i26, @intCast(@divExact(displacement, 4))));
            instruction |= words;
        },
        .aarch64_page_21 => {
            const page_difference = @as(i64, @bitCast((target_address & ~@as(u64, 0xfff)) -%
                (place & ~@as(u64, 0xfff))));
            const pages: u21 = @bitCast(@as(i21, @intCast(@divExact(page_difference, 4096))));
            instruction |= (@as(u32, pages & 3) << 29) | (@as(u32, pages >> 2) << 5);
        },
        .aarch64_page_offset_12 => {
            instruction |= @as(u32, @intCast(target_address & 0xfff)) << 10;
        },
        .x86_64_pc_relative_32 => unreachable,
    }
    std.mem.writeInt(u32, field, instruction, .little);
}

//
// Returns the index of the runtime symbol called `name` in `program`.
//
fn symbol_index(program: *const TestProgram, name: []const u8) usize {
    for (program.runtime_symbols, 0..) |symbol, index| {
        if (std.mem.eql(u8, symbol.name, name)) {
            return index;
        }
    }
    unreachable;
}

//
// Unmaps the memory of `loaded` and frees its offsets.
//
fn unload_program(gpa: Allocator, loaded: *LoadedProgram) void {
    std.posix.munmap(loaded.memory);
    gpa.free(loaded.function_offsets);
}

//
// Returns the address of function `id` in `loaded`.
//
fn function_address(loaded: *const LoadedProgram, id: ir.FunctionId) u64 {
    return @intFromPtr(loaded.memory.ptr) + loaded.function_offsets[id];
}

//
// Returns the address of runtime symbol `index` of the program `loaded` holds.
//
fn symbol_address(loaded: *const LoadedProgram, index: usize) u64 {
    return @intFromPtr(loaded.memory.ptr) + loaded.stubs_offset + 16 * index;
}

//
// Calls function `id` of `loaded` with the six parameters.
//
fn call_function(loaded: *const LoadedProgram, id: ir.FunctionId, parameters: [6]u64) u64 {
    const function: CompiledFunction = @ptrFromInt(function_address(loaded, id));
    return function(
        parameters[0],
        parameters[1],
        parameters[2],
        parameters[3],
        parameters[4],
        parameters[5],
    );
}

//
// The runtime state the callbacks see as their first argument: a log of values in call order.
//
const TestRuntime = struct {
    //
    // The values jsn_record received, in order.
    //
    values: [16]u64 = undefined,

    //
    // How many of `values` are set.
    //
    count: u32 = 0,
};

//
// jsn_add: returns the sum of its two value arguments.
//
fn runtime_add(runtime: u64, left: u64, right: u64) callconv(.c) u64 {
    _ = runtime;
    return left +% right;
}

//
// jsn_subtract: returns its first value argument minus its second.
//
fn runtime_subtract(runtime: u64, left: u64, right: u64) callconv(.c) u64 {
    _ = runtime;
    return left -% right;
}

//
// jsn_digits: returns its six arguments as the digits of a decimal number, first argument first,
// so a test sees whether each argument went in its own register.
//
fn runtime_digits(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64) callconv(.c) u64 {
    return ((((a * 10 + b) * 10 + c) * 10 + d) * 10 + e) * 10 + f;
}

//
// jsn_fail_if_odd: returns the exception value for an odd argument and twice the argument for an
// even one.
//
fn runtime_fail_if_odd(runtime: u64, value: u64) callconv(.c) u64 {
    _ = runtime;
    if (value % 2 == 1) {
        return ir.values.exception_value;
    }
    return value * 2;
}

//
// jsn_record: appends its argument to the log of the TestRuntime its first argument points at.
//
fn runtime_record(runtime: u64, value: u64) callconv(.c) u64 {
    const state: *TestRuntime = @ptrFromInt(runtime);
    state.values[state.count] = value;
    state.count += 1;
    return ir.values.undefined_value;
}

//
// jsn_sum_array: returns the sum of `count` words from `pointer`.
//
fn runtime_sum_array(runtime: u64, pointer: u64, count: u64) callconv(.c) u64 {
    _ = runtime;
    const values: [*]const u64 = @ptrFromInt(pointer);
    var sum: u64 = 0;
    for (values[0..count]) |value| {
        sum +%= value;
    }
    return sum;
}

//
// jsn_call_function: calls the compiled function at `address` with the runtime and 1 to 5, the
// way the runtime calls a compiled function.
//
fn runtime_call_function(runtime: u64, address: u64) callconv(.c) u64 {
    const function: CompiledFunction = @ptrFromInt(address);
    return function(runtime, 1, 2, 3, 4, 5);
}

//
// jsn_read_byte: returns the byte at `pointer` plus `index`.
//
fn runtime_read_byte(runtime: u64, pointer: u64, index: u64) callconv(.c) u64 {
    _ = runtime;
    const bytes: [*]const u8 = @ptrFromInt(pointer);
    return bytes[index];
}

//
// mov x0, sp; and x0, x0, #15; ret: returns the stack pointer modulo 16 at the call, which is 0
// when the caller keeps the stack 16-byte aligned.
//
const stack_alignment_code = "\xe0\x03\x00\x91\x00\x0c\x40\x92\xc0\x03\x5f\xd6";

//
// mov x0, x29; ret: returns the caller's frame pointer.
//
const frame_pointer_code = "\xe0\x03\x1d\xaa\xc0\x03\x5f\xd6";

//
// mov sp, x0; blr x1; brk #0: moves the stack pointer to its first argument and calls its second
// there, so a test can run generated code on a stack of its own.
//
const switch_stack_code = "\x1f\x00\x00\x91\x20\x00\x3f\xd6\x00\x00\x20\xd4";

//
// br x0: jumps to its first argument, so a generated function can call itself through the runtime
// call it makes.
//
const jump_to_argument_code = "\x00\x00\x1f\xd6";

//
// Checks a function returns a 64-bit constant and functions return each of the six parameters,
// so the prologue stores each argument register in its slot.
//
test "the generated code returns constants and parameters" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    var functions: [7]ir.Function = undefined;
    var returns: [6][1]ir.Instruction = undefined;
    for (0..6) |slot| {
        returns[slot] = .{.{ .return_value = @intCast(slot) }};
        functions[slot] = .{
            .id = @intCast(slot),
            .slot_count = 6,
            .label_count = 0,
            .instructions = &returns[slot],
        };
    }
    functions[6] = .{
        .id = 6,
        .slot_count = 7,
        .label_count = 0,
        .instructions = &.{
            .{ .load_constant = .{ .destination = 6, .value = 0x8123_4567_89ab_cdef } },
            .{ .return_value = 6 },
        },
    };
    const program = TestProgram{
        .functions = &functions,
        .runtime_symbols = &.{},
    };
    var loaded = try load_program(gpa, &program);
    defer unload_program(gpa, &loaded);

    const parameters = [6]u64{ 11, 22, 33, 44, 55, 0xffff_ffff_ffff_fff0 };
    for (0..6) |slot| {
        try expectEqual(parameters[slot], call_function(&loaded, @intCast(slot), parameters));
    }
    try expectEqual(0x8123_4567_89ab_cdef, call_function(&loaded, 6, parameters));
}

//
// Checks the sum loop runs its backward jump, forward branch and runtime calls to 55.
//
test "the generated code loops and calls the runtime" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    var functions = [_]ir.Function{sum_function};
    functions[0].id = 0;
    const program = TestProgram{
        .functions = &functions,
        .runtime_symbols = &.{
            .{ .name = "jsn_add", .function = .{ .callback = @intFromPtr(&runtime_add) } },
            .{
                .name = "jsn_subtract",
                .function = .{ .callback = @intFromPtr(&runtime_subtract) },
            },
        },
    };
    var loaded = try load_program(gpa, &program);
    defer unload_program(gpa, &loaded);

    try expectEqual(55, call_function(&loaded, 0, .{ 0, 0, 0, 0, 0, 0 }));
}

//
// Checks a runtime call passes six arguments in order and a call with no destination keeps the
// slots as they were.
//
test "the generated code passes six arguments in order" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    const functions = [_]ir.Function{.{
        .id = 0,
        .slot_count = 13,
        .label_count = 0,
        .instructions = &.{
            .{ .load_constant = .{ .destination = 6, .value = 1 } },
            .{ .load_constant = .{ .destination = 7, .value = 2 } },
            .{ .load_constant = .{ .destination = 8, .value = 3 } },
            .{ .load_constant = .{ .destination = 9, .value = 4 } },
            .{ .load_constant = .{ .destination = 10, .value = 5 } },
            .{ .load_constant = .{ .destination = 11, .value = 6 } },
            .{ .call_runtime = .{
                .destination = null,
                .function = "jsn_digits",
                .arguments = &.{ 6, 7, 8, 9, 10, 11 },
                .on_exception = null,
            } },
            .{ .call_runtime = .{
                .destination = 12,
                .function = "jsn_digits",
                .arguments = &.{ 11, 10, 9, 8, 7, 6 },
                .on_exception = null,
            } },
            .{ .return_value = 12 },
        },
    }};
    const program = TestProgram{
        .functions = &functions,
        .runtime_symbols = &.{
            .{ .name = "jsn_digits", .function = .{ .callback = @intFromPtr(&runtime_digits) } },
        },
    };
    var loaded = try load_program(gpa, &program);
    defer unload_program(gpa, &loaded);

    try expectEqual(654321, call_function(&loaded, 0, .{ 0, 0, 0, 0, 0, 0 }));
}

//
// Checks a call's exception label: an odd argument makes jsn_fail_if_odd return the exception
// value and the function returns 99 from its handler; an even one returns twice the argument.
// The runtime state records the order of the calls.
//
test "the generated code jumps to the exception label" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    const functions = [_]ir.Function{.{
        .id = 0,
        .slot_count = 8,
        .label_count = 1,
        .instructions = &.{
            .{ .call_runtime = .{
                .destination = null,
                .function = "jsn_record",
                .arguments = &.{ 0, 3 },
                .on_exception = 0,
            } },
            .{ .call_runtime = .{
                .destination = 6,
                .function = "jsn_fail_if_odd",
                .arguments = &.{ 0, 3 },
                .on_exception = 0,
            } },
            .{ .return_value = 6 },
            .{ .label = 0 },
            .{ .load_constant = .{ .destination = 7, .value = 99 } },
            .{ .call_runtime = .{
                .destination = null,
                .function = "jsn_record",
                .arguments = &.{ 0, 7 },
                .on_exception = null,
            } },
            .{ .return_value = 7 },
        },
    }};
    const program = TestProgram{
        .functions = &functions,
        .runtime_symbols = &.{
            .{ .name = "jsn_record", .function = .{ .callback = @intFromPtr(&runtime_record) } },
            .{
                .name = "jsn_fail_if_odd",
                .function = .{ .callback = @intFromPtr(&runtime_fail_if_odd) },
            },
        },
    };
    var loaded = try load_program(gpa, &program);
    defer unload_program(gpa, &loaded);

    var state: TestRuntime = .{};
    const runtime = @intFromPtr(&state);
    try expectEqual(16, call_function(&loaded, 0, .{ runtime, 0, 0, 8, 0, 0 }));
    try expectEqual(99, call_function(&loaded, 0, .{ runtime, 0, 0, 7, 0, 0 }));
    try expectEqualSlices(u64, &.{ 8, 7, 99 }, state.values[0..state.count]);
}

//
// Checks branch_if_equal and branch_if_not_equal with an immediate and 64-bit constants: the
// function returns 1 for null, 2 for 1000, 3 for 70000 and 4 for anything else.
//
test "the generated code branches on constants" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    const functions = [_]ir.Function{.{
        .id = 0,
        .slot_count = 7,
        .label_count = 4,
        .instructions = &.{
            .{ .branch_if_not_equal = .{ .slot = 3, .value = ir.values.null_value, .target = 0 } },
            .{ .load_constant = .{ .destination = 6, .value = 1 } },
            .{ .return_value = 6 },
            .{ .label = 0 },
            .{ .branch_if_equal = .{ .slot = 3, .value = 1000, .target = 1 } },
            .{ .branch_if_equal = .{ .slot = 3, .value = 70000, .target = 3 } },
            .{ .jump = 2 },
            .{ .label = 1 },
            .{ .load_constant = .{ .destination = 6, .value = 2 } },
            .{ .return_value = 6 },
            .{ .label = 3 },
            .{ .load_constant = .{ .destination = 6, .value = 3 } },
            .{ .return_value = 6 },
            .{ .label = 2 },
            .{ .load_constant = .{ .destination = 6, .value = 4 } },
            .{ .return_value = 6 },
        },
    }};
    const program = TestProgram{
        .functions = &functions,
        .runtime_symbols = &.{},
    };
    var loaded = try load_program(gpa, &program);
    defer unload_program(gpa, &loaded);

    try expectEqual(1, call_function(&loaded, 0, .{ 0, 0, 0, ir.values.null_value, 0, 0 }));
    try expectEqual(2, call_function(&loaded, 0, .{ 0, 0, 0, 1000, 0, 0 }));
    try expectEqual(3, call_function(&loaded, 0, .{ 0, 0, 0, 70000, 0, 0 }));
    try expectEqual(4, call_function(&loaded, 0, .{ 0, 0, 0, 1001, 0, 0 }));
    try expectEqual(4, call_function(&loaded, 0, .{ 0, 0, 0, ir.values.undefined_value, 0, 0 }));
}

//
// Checks load_field and store_field at small, large and 32-bit offsets: the function reads fields
// of the array passed as the arguments pointer and writes their sum into another field. The
// pointer for the 32-bit offset is moved 2 GiB down, so the offset brings it back.
//
test "the generated code loads and stores fields" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    const functions = [_]ir.Function{.{
        .id = 0,
        .slot_count = 10,
        .label_count = 0,
        .instructions = &.{
            .{ .load_field = .{ .destination = 6, .base = 4, .offset = 8 } },
            .{ .load_field = .{ .destination = 7, .base = 4, .offset = 32768 } },
            .{ .load_field = .{ .destination = 8, .base = 5, .offset = 0x8000_0010 } },
            .{ .call_runtime = .{
                .destination = 9,
                .function = "jsn_add",
                .arguments = &.{ 0, 6, 7 },
                .on_exception = null,
            } },
            .{ .call_runtime = .{
                .destination = 9,
                .function = "jsn_add",
                .arguments = &.{ 0, 9, 8 },
                .on_exception = null,
            } },
            .{ .store_field = .{ .base = 4, .offset = 0, .source = 9 } },
            .{ .store_field = .{ .base = 4, .offset = 2048, .source = 6 } },
            .{ .store_field = .{ .base = 5, .offset = 0x8000_0018, .source = 7 } },
            .{ .return_value = 9 },
        },
    }};
    const program = TestProgram{
        .functions = &functions,
        .runtime_symbols = &.{
            .{ .name = "jsn_add", .function = .{ .callback = @intFromPtr(&runtime_add) } },
        },
    };
    var loaded = try load_program(gpa, &program);
    defer unload_program(gpa, &loaded);

    const fields = try gpa.alloc(u64, 4097);
    defer gpa.free(fields);
    @memset(fields, 0);
    fields[1] = 100;
    fields[4096] = 20;
    fields[2] = 3;
    const pointer = @intFromPtr(fields.ptr);
    const shifted_pointer = pointer -% 0x8000_0000;
    try expectEqual(123, call_function(&loaded, 0, .{ 0, 0, 0, 0, pointer, shifted_pointer }));
    try expectEqual(123, fields[0]);
    try expectEqual(100, fields[256]);
    try expectEqual(20, fields[3]);
}

//
// Checks a 40000-byte frame: the probes reach every page, the last slot, past the reach of the
// load immediate, keeps its value across a call, consecutive slots form an array, and the stack
// is 16-byte aligned at calls from a large frame and from a frame whose slot count is odd.
//
test "the generated code runs a large frame" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    const functions = [_]ir.Function{
        .{
            .id = 0,
            .slot_count = 5000,
            .label_count = 0,
            .instructions = &.{
                .{ .load_constant = .{ .destination = 4999, .value = 7 } },
                .{ .load_constant = .{ .destination = 4990, .value = 1 } },
                .{ .load_constant = .{ .destination = 4991, .value = 2 } },
                .{ .load_constant = .{ .destination = 4992, .value = 3 } },
                .{ .load_constant = .{ .destination = 6, .value = 3 } },
                .{ .address_of_slot = .{ .destination = 7, .slot = 4990 } },
                .{ .call_runtime = .{
                    .destination = 8,
                    .function = "jsn_stack_alignment",
                    .arguments = &.{},
                    .on_exception = null,
                } },
                .{ .call_runtime = .{
                    .destination = 9,
                    .function = "jsn_sum_array",
                    .arguments = &.{ 0, 7, 6 },
                    .on_exception = null,
                } },
                .{ .call_runtime = .{
                    .destination = 9,
                    .function = "jsn_add",
                    .arguments = &.{ 0, 9, 4999 },
                    .on_exception = null,
                } },
                .{ .call_runtime = .{
                    .destination = 9,
                    .function = "jsn_add",
                    .arguments = &.{ 0, 9, 8 },
                    .on_exception = null,
                } },
                .{ .return_value = 9 },
            },
        },
        .{
            .id = 1,
            .slot_count = 7,
            .label_count = 0,
            .instructions = &.{
                .{ .call_runtime = .{
                    .destination = 6,
                    .function = "jsn_stack_alignment",
                    .arguments = &.{},
                    .on_exception = null,
                } },
                .{ .return_value = 6 },
            },
        },
    };
    const program = TestProgram{
        .functions = &functions,
        .runtime_symbols = &.{
            .{ .name = "jsn_add", .function = .{ .callback = @intFromPtr(&runtime_add) } },
            .{
                .name = "jsn_sum_array",
                .function = .{ .callback = @intFromPtr(&runtime_sum_array) },
            },
            .{ .name = "jsn_stack_alignment", .function = .{ .code = stack_alignment_code } },
        },
    };
    var loaded = try load_program(gpa, &program);
    defer unload_program(gpa, &loaded);

    try expectEqual(1 + 2 + 3 + 7, call_function(&loaded, 0, .{ 0, 0, 0, 0, 0, 0 }));
    try expectEqual(0, call_function(&loaded, 1, .{ 0, 0, 0, 0, 0, 0 }));
}

//
// Checks the three address loads: function 0 passes the address of function 1 to the runtime,
// which calls it with the compiled calling convention; function 2 reads a byte of a data blob;
// function 3 counts its calls in a global cell.
//
test "the generated code loads function, data and global addresses" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    const functions = [_]ir.Function{
        .{
            .id = 0,
            .slot_count = 8,
            .label_count = 0,
            .instructions = &.{
                .{ .load_function_address = .{ .destination = 6, .function = 1 } },
                .{ .call_runtime = .{
                    .destination = 7,
                    .function = "jsn_call_function",
                    .arguments = &.{ 0, 6 },
                    .on_exception = null,
                } },
                .{ .return_value = 7 },
            },
        },
        .{
            .id = 1,
            .slot_count = 6,
            .label_count = 0,
            .instructions = &.{
                .{ .return_value = 5 },
            },
        },
        .{
            .id = 2,
            .slot_count = 8,
            .label_count = 0,
            .instructions = &.{
                .{ .load_data_address = .{ .destination = 6, .data = 1 } },
                .{ .call_runtime = .{
                    .destination = 7,
                    .function = "jsn_read_byte",
                    .arguments = &.{ 0, 6, 3 },
                    .on_exception = null,
                } },
                .{ .return_value = 7 },
            },
        },
        .{
            .id = 3,
            .slot_count = 9,
            .label_count = 0,
            .instructions = &.{
                .{ .load_global_address = .{ .destination = 6, .global = 1 } },
                .{ .load_field = .{ .destination = 7, .base = 6, .offset = 0 } },
                .{ .load_constant = .{ .destination = 8, .value = 1 } },
                .{ .call_runtime = .{
                    .destination = 7,
                    .function = "jsn_add",
                    .arguments = &.{ 0, 7, 8 },
                    .on_exception = null,
                } },
                .{ .store_field = .{ .base = 6, .offset = 0, .source = 7 } },
                .{ .return_value = 7 },
            },
        },
    };
    const program = TestProgram{
        .functions = &functions,
        .runtime_symbols = &.{
            .{
                .name = "jsn_call_function",
                .function = .{ .callback = @intFromPtr(&runtime_call_function) },
            },
            .{
                .name = "jsn_read_byte",
                .function = .{ .callback = @intFromPtr(&runtime_read_byte) },
            },
            .{ .name = "jsn_add", .function = .{ .callback = @intFromPtr(&runtime_add) } },
        },
        .data_blobs = &.{ "first", "jsn backend" },
        .global_count = 2,
    };
    var loaded = try load_program(gpa, &program);
    defer unload_program(gpa, &loaded);

    try expectEqual(5, call_function(&loaded, 0, .{ 0, 0, 0, 0, 0, 0 }));
    try expectEqual('b', call_function(&loaded, 2, .{ 0, 0, 0, 4, 0, 0 }));
    try expectEqual(1, call_function(&loaded, 3, .{ 0, 0, 0, 0, 0, 0 }));
    try expectEqual(2, call_function(&loaded, 3, .{ 0, 0, 0, 0, 0, 0 }));
    const cells: *const [2]u64 = @ptrCast(@alignCast(loaded.memory[loaded.global_offset..][0..16]));
    try expectEqualSlices(u64, &.{ 0, 2 }, cells);
}

//
// Calls function 0 of `loaded` and checks the frame pointer it returns is 16-byte aligned and,
// in a debug build, which keeps frame pointers, holds this function's own frame pointer.
//
noinline fn expect_frame_pointer_chain(loaded: *const LoadedProgram) !void {
    const function: CompiledFunction = @ptrFromInt(function_address(loaded, 0));
    const frame_pointer = function(0, 0, 0, 0, 0, 0);
    try expectEqual(0, frame_pointer % 16);
    if (builtin.mode == .Debug) {
        const saved: *const u64 = @ptrFromInt(frame_pointer);
        try expectEqual(@frameAddress(), saved.*);
    }
}

//
// Checks x29 in a compiled function points at the caller's saved frame pointer, so the chain of
// frame pointers can be walked through compiled code.
//
test "the generated code keeps the frame pointer chain" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    const functions = [_]ir.Function{.{
        .id = 0,
        .slot_count = 7,
        .label_count = 0,
        .instructions = &.{
            .{ .call_runtime = .{
                .destination = 6,
                .function = "jsn_frame_pointer",
                .arguments = &.{},
                .on_exception = null,
            } },
            .{ .return_value = 6 },
        },
    }};
    const program = TestProgram{
        .functions = &functions,
        .runtime_symbols = &.{
            .{ .name = "jsn_frame_pointer", .function = .{ .code = frame_pointer_code } },
        },
    };
    var loaded = try load_program(gpa, &program);
    defer unload_program(gpa, &loaded);

    try expect_frame_pointer_chain(&loaded);
}

//
// Checks a runaway recursion of a function with a 24000-byte frame faults on the guard page below
// its stack. A child process runs the function on a stack of 16 pages with a guard page below it
// and a page below that which the parent can read. The prologue touches each page in order, so the
// child dies of SIGSEGV on the guard page and the page below it stays zero; a frame reserved in
// one step would write past the guard page into it.
//
test "the generated code faults on the guard page when it recurses without end" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    const linux = std.os.linux;
    const functions = [_]ir.Function{.{
        .id = 0,
        .slot_count = 3000,
        .label_count = 0,
        .instructions = &.{
            .{ .load_function_address = .{ .destination = 6, .function = 0 } },
            .{ .call_runtime = .{
                .destination = null,
                .function = "jsn_jump_to_argument",
                .arguments = &.{6},
                .on_exception = null,
            } },
            .{ .return_value = 6 },
        },
    }};
    const program = TestProgram{
        .functions = &functions,
        .runtime_symbols = &.{
            .{ .name = "jsn_switch_stack", .function = .{ .code = switch_stack_code } },
            .{ .name = "jsn_jump_to_argument", .function = .{ .code = jump_to_argument_code } },
        },
    };
    var loaded = try load_program(gpa, &program);
    defer unload_program(gpa, &loaded);

    const page_size = std.heap.pageSize();
    const region = try std.posix.mmap(
        null,
        18 * page_size,
        .{ .READ = true, .WRITE = true },
        .{ .TYPE = .SHARED, .ANONYMOUS = true },
        -1,
        0,
    );
    defer std.posix.munmap(region);
    try expectEqual(0, linux.mprotect(region[page_size..].ptr, page_size, .{}));

    const process = linux.fork();
    if (process == 0) {
        //
        // The test runner's own SIGSEGV handler would print a trace and exit, so the child puts
        // back the default action, and keeps the crash from writing a core file.
        //
        const default_action = linux.Sigaction{
            .handler = .{ .handler = linux.SIG.DFL },
            .mask = linux.sigemptyset(),
            .flags = 0,
        };
        _ = linux.sigaction(.SEGV, &default_action, null);
        _ = linux.prctl(@intFromEnum(linux.PR.SET_DUMPABLE), 0, 0, 0, 0);
        const switch_stack: *const fn (u64, u64) callconv(.c) noreturn =
            @ptrFromInt(symbol_address(&loaded, 0));
        switch_stack(@intFromPtr(region.ptr) + region.len, function_address(&loaded, 0));
    }
    var status: u32 = 0;
    _ = linux.waitpid(@intCast(process), &status, 0);
    try std.testing.expect(linux.W.IFSIGNALED(status));
    try expectEqual(linux.SIG.SEGV, linux.W.TERMSIG(status));
    for (region[0..page_size]) |byte| {
        try expectEqual(0, byte);
    }
}
