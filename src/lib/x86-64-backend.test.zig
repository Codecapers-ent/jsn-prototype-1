//
// Tests x86-64-backend.zig in two ways. The byte tests compare the code of each function and each
// IR instruction with the bytes LLVM's assembler (llvm-mc, Intel syntax) gives for the same
// instructions, written beside them; a rel32 field the assembler would shorten is written there
// as `.byte` and `.long`. The execution tests, which run on x86_64 Linux, place the generated code
// in executable memory with small Zig functions as the runtime functions, patch the relocations
// the way the linker does, and call the code.
//

const std = @import("std");
const builtin = @import("builtin");
const backend = @import("x86-64-backend.zig");
const ir = @import("ir.zig");
const machine_code = @import("machine-code.zig");

const Allocator = std.mem.Allocator;
const CodeBuffers = backend.CodeBuffers;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectEqualStrings = std.testing.expectEqualStrings;

//
// The frame of the byte tests: 8 slots, 64 bytes, so slot i is at rbp - 64 + 8 * i.
//
const small_frame_size: u32 = 64;

//
// Appends `instruction` to `buffers` in a frame of `size` bytes, after reserving what
// __append_function_instruction expects and making `label_count` unplaced labels.
//
fn append_instruction_for_test(
    gpa: Allocator,
    buffers: *CodeBuffers,
    size: u32,
    label_count: u32,
    instruction: ir.Instruction,
) !void {
    try buffers.label_offsets.appendNTimes(gpa, backend.unplaced_label, label_count);
    try buffers.code.ensureUnusedCapacity(gpa, backend.instruction_size_max);
    try buffers.relocations.ensureUnusedCapacity(gpa, 1);
    try buffers.jumps.ensureUnusedCapacity(gpa, 2);
    backend.__append_function_instruction(buffers, size, &instruction);
}

//
// Returns the code of `instruction` alone in a frame of `size` bytes with two labels, checking it
// made no relocation and no jump.
//
fn instruction_code_for_test(
    gpa: Allocator,
    buffers: *CodeBuffers,
    size: u32,
    instruction: ir.Instruction,
) ![]const u8 {
    try append_instruction_for_test(gpa, buffers, size, 2, instruction);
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
//   push rbp; mov rbp, rsp; sub rsp, 80
//   mov [rbp-80], rdi; mov [rbp-72], rsi; mov [rbp-64], rdx
//   mov [rbp-56], rcx; mov [rbp-48], r8; mov [rbp-40], r9
//   mov eax, 0; mov [rbp-32], rax; mov eax, 10; mov [rbp-24], rax; mov eax, 1; mov [rbp-16], rax
// loop_start:
//   mov rax, [rbp-24]; cmp rax, 0 (imm32 form); je loop_end (rel32)
//   mov rdi, [rbp-80]; mov rsi, [rbp-32]; mov rdx, [rbp-24]; call jsn_add; mov [rbp-32], rax
//   mov rdi, [rbp-80]; mov rsi, [rbp-24]; mov rdx, [rbp-16]; call jsn_subtract; mov [rbp-24], rax
//   jmp loop_start (rel32)
// loop_end:
//   mov rax, [rbp-32]; leave; ret
//
// The assembler puts the relocations of the two calls at 0x58 and 0x6d.
//
const sum_code = "\x55\x48\x89\xe5\x48\x83\xec\x50\x48\x89\x7d\xb0\x48\x89\x75\xb8" ++
    "\x48\x89\x55\xc0\x48\x89\x4d\xc8\x4c\x89\x45\xd0\x4c\x89\x4d\xd8" ++
    "\xb8\x00\x00\x00\x00\x48\x89\x45\xe0\xb8\x0a\x00\x00\x00\x48\x89" ++
    "\x45\xe8\xb8\x01\x00\x00\x00\x48\x89\x45\xf0\x48\x8b\x45\xe8\x48" ++
    "\x3d\x00\x00\x00\x00\x0f\x84\x2f\x00\x00\x00\x48\x8b\x7d\xb0\x48" ++
    "\x8b\x75\xe0\x48\x8b\x55\xe8\xe8\x00\x00\x00\x00\x48\x89\x45\xe0" ++
    "\x48\x8b\x7d\xb0\x48\x8b\x75\xe8\x48\x8b\x55\xf0\xe8\x00\x00\x00" ++
    "\x00\x48\x89\x45\xe8\xe9\xc1\xff\xff\xff\x48\x8b\x45\xe0\xc9\xc3";

//
// Checks free_code_buffers frees lists that hold items, so the testing allocator finds no leak.
//
test "free_code_buffers frees every list" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    try buffers.code.appendSlice(gpa, "\xc3");
    try buffers.relocations.append(gpa, .{
        .offset = 0,
        .kind = .x86_64_pc_relative_32,
        .target = .{ .global = 1 },
    });
    try buffers.label_offsets.append(gpa, 0);
    try buffers.jumps.append(gpa, .{
        .field_offset = 0,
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
    try expectEqual(.x86_64_pc_relative_32, function.relocations[0].kind);
    try expectEqualStrings("jsn_add", function.relocations[0].target.runtime_symbol);
    try expectEqual(0x6d, function.relocations[1].offset);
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
    try expectEqual(0x6d + sum_code.len, buffers.relocations.items[3].offset);
    try expectEqualSlices(
        u32,
        &.{ 0x3b + sum_code.len, 0x7a + sum_code.len, backend.unplaced_label },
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
// Checks slot_displacement puts slot 0 at the bottom of the frame and the last slot just below
// rbp.
//
test "slot_displacement counts up from the bottom of the frame" {
    try expectEqual(-64, backend.slot_displacement(64, 0));
    try expectEqual(-8, backend.slot_displacement(64, 7));
    try expectEqual(-4040, backend.slot_displacement(4096, 7));
}

//
// Checks the prologue of a frame below 128 bytes, which reserves it with the imm8 form of sub.
//
test "__append_function_prologue reserves a small frame" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, backend.prologue_size_max);
    backend.__append_function_prologue(&code, 64);
    // push rbp; mov rbp, rsp; sub rsp, 64; mov [rbp-64], rdi; ... mov [rbp-24], r9
    try expectEqualSlices(
        u8,
        "\x55\x48\x89\xe5\x48\x83\xec\x40\x48\x89\x7d\xc0\x48\x89\x75\xc8" ++
            "\x48\x89\x55\xd0\x48\x89\x4d\xd8\x4c\x89\x45\xe0\x4c\x89\x4d\xe8",
        code.items,
    );
}

//
// Checks the prologue of the largest frame below a page, which reserves it in one sub with no
// probe.
//
test "__append_function_prologue reserves a frame below a page without probes" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, backend.prologue_size_max);
    backend.__append_function_prologue(&code, 4080);
    // push rbp; mov rbp, rsp; sub rsp, 4080; mov [rbp-4080], rdi; ... mov [rbp-4040], r9
    try expectEqualSlices(
        u8,
        "\x55\x48\x89\xe5\x48\x81\xec\xf0\x0f\x00\x00\x48\x89\xbd\x10\xf0" ++
            "\xff\xff\x48\x89\xb5\x18\xf0\xff\xff\x48\x89\x95\x20\xf0\xff\xff" ++
            "\x48\x89\x8d\x28\xf0\xff\xff\x4c\x89\x85\x30\xf0\xff\xff\x4c\x89" ++
            "\x8d\x38\xf0\xff\xff",
        code.items,
    );
}

//
// Checks the prologue of a one-page frame, which probes the page in the loop and has no remainder.
//
test "__append_function_prologue probes a one-page frame" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, backend.prologue_size_max);
    backend.__append_function_prologue(&code, 4096);
    // push rbp; mov rbp, rsp; mov eax, 1
    // 1: sub rsp, 4096; or qword ptr [rsp], 0; dec rax; jne 1b
    // mov [rbp-4096], rdi; ... mov [rbp-4056], r9
    try expectEqualSlices(
        u8,
        "\x55\x48\x89\xe5\xb8\x01\x00\x00\x00\x48\x81\xec\x00\x10\x00\x00" ++
            "\x48\x83\x0c\x24\x00\x48\xff\xc8\x75\xef\x48\x89\xbd\x00\xf0\xff" ++
            "\xff\x48\x89\xb5\x08\xf0\xff\xff\x48\x89\x95\x10\xf0\xff\xff\x48" ++
            "\x89\x8d\x18\xf0\xff\xff\x4c\x89\x85\x20\xf0\xff\xff\x4c\x89\x8d" ++
            "\x28\xf0\xff\xff",
        code.items,
    );
}

//
// Checks the prologue of a frame of two pages and 64 bytes, which probes the remainder too, with
// the imm8 form of sub.
//
test "__append_function_prologue probes the pages and a small remainder" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, backend.prologue_size_max);
    backend.__append_function_prologue(&code, 8256);
    // push rbp; mov rbp, rsp; mov eax, 2
    // 1: sub rsp, 4096; or qword ptr [rsp], 0; dec rax; jne 1b
    // sub rsp, 64; or qword ptr [rsp], 0; mov [rbp-8256], rdi; ... mov [rbp-8216], r9
    try expectEqualSlices(
        u8,
        "\x55\x48\x89\xe5\xb8\x02\x00\x00\x00\x48\x81\xec\x00\x10\x00\x00" ++
            "\x48\x83\x0c\x24\x00\x48\xff\xc8\x75\xef\x48\x83\xec\x40\x48\x83" ++
            "\x0c\x24\x00\x48\x89\xbd\xc0\xdf\xff\xff\x48\x89\xb5\xc8\xdf\xff" ++
            "\xff\x48\x89\x95\xd0\xdf\xff\xff\x48\x89\x8d\xd8\xdf\xff\xff\x4c" ++
            "\x89\x85\xe0\xdf\xff\xff\x4c\x89\x8d\xe8\xdf\xff\xff",
        code.items,
    );
}

//
// Checks the prologue of a frame of a page and 160 bytes, the longest prologue: the remainder
// takes the imm32 form of sub.
//
test "__append_function_prologue probes the pages and a large remainder" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, backend.prologue_size_max);
    backend.__append_function_prologue(&code, 4256);
    // push rbp; mov rbp, rsp; mov eax, 1
    // 1: sub rsp, 4096; or qword ptr [rsp], 0; dec rax; jne 1b
    // sub rsp, 160; or qword ptr [rsp], 0; mov [rbp-4256], rdi; ... mov [rbp-4216], r9
    try expectEqualSlices(
        u8,
        "\x55\x48\x89\xe5\xb8\x01\x00\x00\x00\x48\x81\xec\x00\x10\x00\x00" ++
            "\x48\x83\x0c\x24\x00\x48\xff\xc8\x75\xef\x48\x81\xec\xa0\x00\x00" ++
            "\x00\x48\x83\x0c\x24\x00\x48\x89\xbd\x60\xef\xff\xff\x48\x89\xb5" ++
            "\x68\xef\xff\xff\x48\x89\x95\x70\xef\xff\xff\x48\x89\x8d\x78\xef" ++
            "\xff\xff\x4c\x89\x85\x80\xef\xff\xff\x4c\x89\x8d\x88\xef\xff\xff",
        code.items,
    );
}

//
// Checks __append_sub_rsp picks the imm8 form up to 112 and the imm32 form above.
//
test "__append_sub_rsp picks the short form when it fits" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, 16);
    backend.__append_sub_rsp(&code, 112);
    backend.__append_sub_rsp(&code, 128);
    // sub rsp, 112; sub rsp, 128
    try expectEqualSlices(u8, "\x48\x83\xec\x70\x48\x81\xec\x80\x00\x00\x00", code.items);
}

//
// Checks __append_load picks the disp8 form from -128 to 127 and the disp32 form outside.
//
test "__append_load picks the short form when it fits" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, 32);
    backend.__append_load(&code, .r9, .rbp, -128);
    backend.__append_load(&code, .rax, .rbp, -136);
    backend.__append_load(&code, .rax, .rax, 127);
    // mov r9, [rbp-128]; mov rax, [rbp-136]; mov rax, [rax+127]
    try expectEqualSlices(
        u8,
        "\x4c\x8b\x4d\x80\x48\x8b\x85\x78\xff\xff\xff\x48\x8b\x40\x7f",
        code.items,
    );
}

//
// Checks __append_store picks the disp8 form from -128 to 127 and the disp32 form outside.
//
test "__append_store picks the short form when it fits" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, 32);
    backend.__append_store(&code, .rbp, -16, .rax);
    backend.__append_store(&code, .rbp, -8192, .r8);
    // mov [rbp-16], rax; mov [rbp-8192], r8
    try expectEqualSlices(u8, "\x48\x89\x45\xf0\x4c\x89\x85\x00\xe0\xff\xff", code.items);
}

//
// Checks __append_move_constant uses `mov r32, imm32` up to 0xffffffff and `mov r64, imm64` above.
//
test "__append_move_constant picks the short form when it fits" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, 32);
    backend.__append_move_constant(&code, .rax, 0xffffffff);
    backend.__append_move_constant(&code, .rcx, 0x100000000);
    // mov eax, 0xffffffff; movabs rcx, 0x100000000
    try expectEqualSlices(
        u8,
        "\xb8\xff\xff\xff\xff\x48\xb9\x00\x00\x00\x00\x01\x00\x00\x00",
        code.items,
    );
}

//
// Checks __append_jump appends the instruction and records its last 4 bytes as the field to patch.
//
test "__append_jump records the displacement field" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.label_offsets.appendNTimes(gpa, backend.unplaced_label, 3);
    try buffers.code.appendSlice(gpa, "\x90\x90");
    try buffers.code.ensureUnusedCapacity(gpa, 6);
    try buffers.jumps.ensureUnusedCapacity(gpa, 1);
    backend.__append_jump(&buffers, "\x0f\x85\x00\x00\x00\x00", 2);

    try expectEqualSlices(u8, "\x90\x90\x0f\x85\x00\x00\x00\x00", buffers.code.items);
    try expectEqual(1, buffers.jumps.items.len);
    try expectEqual(4, buffers.jumps.items[0].field_offset);
    try expectEqual(2, buffers.jumps.items[0].label);
}

//
// Checks the epilogue is `leave; ret`.
//
test "__append_epilogue appends leave and ret" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.appendSlice(gpa, "\x90");
    try code.ensureUnusedCapacity(gpa, 2);
    backend.__append_epilogue(&code);
    try expectEqualSlices(u8, "\x90\xc9\xc3", code.items);
}

//
// Checks a label takes no bytes and records the place it marks.
//
test "__append_function_instruction places a label" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.code.appendSlice(gpa, "\x90\x90\x90");
    try append_instruction_for_test(gpa, &buffers, small_frame_size, 2, .{ .label = 1 });
    try expectEqual(3, buffers.code.items.len);
    try expectEqualSlices(u32, &.{ backend.unplaced_label, 3 }, buffers.label_offsets.items);
}

//
// Checks a jump is `jmp rel32` with its field recorded.
//
test "__append_function_instruction encodes jump" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try append_instruction_for_test(gpa, &buffers, small_frame_size, 2, .{ .jump = 1 });
    try expectEqualSlices(u8, "\xe9\x00\x00\x00\x00", buffers.code.items);
    try expectEqual(1, buffers.jumps.items[0].field_offset);
    try expectEqual(1, buffers.jumps.items[0].label);
}

//
// Checks load_constant with a 32-bit and a 64-bit value.
//
test "__append_function_instruction encodes load_constant" {
    const gpa = std.testing.allocator;
    var small: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &small);
    var large: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &large);

    // mov eax, 42; mov [rbp-16], rax
    try expectEqualSlices(
        u8,
        "\xb8\x2a\x00\x00\x00\x48\x89\x45\xf0",
        try instruction_code_for_test(gpa, &small, small_frame_size, .{
            .load_constant = .{ .destination = 6, .value = 42 },
        }),
    );
    // movabs rax, 0xfffa000000000003; mov [rbp-8], rax
    try expectEqualSlices(
        u8,
        "\x48\xb8\x03\x00\x00\x00\x00\x00\xfa\xff\x48\x89\x45\xf8",
        try instruction_code_for_test(gpa, &large, small_frame_size, .{
            .load_constant = .{ .destination = 7, .value = ir.values.true_value },
        }),
    );
}

//
// Checks move loads the source slot and stores the destination slot.
//
test "__append_function_instruction encodes move" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    // mov rax, [rbp-56]; mov [rbp-8], rax
    try expectEqualSlices(
        u8,
        "\x48\x8b\x45\xc8\x48\x89\x45\xf8",
        try instruction_code_for_test(gpa, &buffers, small_frame_size, .{
            .move = .{ .destination = 7, .source = 1 },
        }),
    );
}

//
// Checks load_field with each reach of its offset: disp8, zero, disp32 and past 32 bits.
//
test "__append_function_instruction encodes load_field" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { offset: u32, code: []const u8 }{
        // mov rax, [rbp-32]; mov rax, [rax+16]; mov [rbp-16], rax
        .{
            .offset = 16,
            .code = "\x48\x8b\x45\xe0\x48\x8b\x40\x10\x48\x89\x45\xf0",
        },
        // mov rax, [rbp-32]; {disp8} mov rax, [rax]; mov [rbp-16], rax
        .{
            .offset = 0,
            .code = "\x48\x8b\x45\xe0\x48\x8b\x40\x00\x48\x89\x45\xf0",
        },
        // mov rax, [rbp-32]; mov rax, [rax+4096]; mov [rbp-16], rax
        .{
            .offset = 4096,
            .code = "\x48\x8b\x45\xe0\x48\x8b\x80\x00\x10\x00\x00\x48\x89\x45\xf0",
        },
        // mov rax, [rbp-32]; movabs rdx, 0x80000000; add rax, rdx; {disp8} mov rax, [rax];
        // mov [rbp-16], rax
        .{
            .offset = 0x80000000,
            .code = "\x48\x8b\x45\xe0\x48\xba\x00\x00\x00\x80\x00\x00\x00\x00\x48\x01" ++
                "\xd0\x48\x8b\x40\x00\x48\x89\x45\xf0",
        },
    };
    for (cases) |case| {
        var buffers: CodeBuffers = .{};
        defer backend.free_code_buffers(gpa, &buffers);
        try expectEqualSlices(
            u8,
            case.code,
            try instruction_code_for_test(gpa, &buffers, small_frame_size, .{
                .load_field = .{ .destination = 6, .base = 4, .offset = case.offset },
            }),
        );
    }
}

//
// Checks store_field with each reach of its offset: disp8, disp32 and past 32 bits.
//
test "__append_function_instruction encodes store_field" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { offset: u32, code: []const u8 }{
        // mov rax, [rbp-32]; mov rcx, [rbp-16]; mov [rax+24], rcx
        .{
            .offset = 24,
            .code = "\x48\x8b\x45\xe0\x48\x8b\x4d\xf0\x48\x89\x48\x18",
        },
        // mov rax, [rbp-32]; mov rcx, [rbp-16]; mov [rax+1024], rcx
        .{
            .offset = 1024,
            .code = "\x48\x8b\x45\xe0\x48\x8b\x4d\xf0\x48\x89\x88\x00\x04\x00\x00",
        },
        // mov rax, [rbp-32]; mov rcx, [rbp-16]; movabs rdx, 0xfffffff8; add rax, rdx;
        // {disp8} mov [rax], rcx
        .{
            .offset = 0xfffffff8,
            .code = "\x48\x8b\x45\xe0\x48\x8b\x4d\xf0\x48\xba\xf8\xff\xff\xff\x00\x00" ++
                "\x00\x00\x48\x01\xd0\x48\x89\x48\x00",
        },
    };
    for (cases) |case| {
        var buffers: CodeBuffers = .{};
        defer backend.free_code_buffers(gpa, &buffers);
        try expectEqualSlices(
            u8,
            case.code,
            try instruction_code_for_test(gpa, &buffers, small_frame_size, .{
                .store_field = .{ .base = 4, .offset = case.offset, .source = 6 },
            }),
        );
    }
}

//
// Checks address_of_slot near rbp and in a page-sized frame, where it needs the disp32 form.
//
test "__append_function_instruction encodes address_of_slot" {
    const gpa = std.testing.allocator;
    var small: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &small);
    var large: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &large);

    // lea rax, [rbp-16]; mov [rbp-8], rax
    try expectEqualSlices(
        u8,
        "\x48\x8d\x45\xf0\x48\x89\x45\xf8",
        try instruction_code_for_test(gpa, &small, small_frame_size, .{
            .address_of_slot = .{ .destination = 7, .slot = 6 },
        }),
    );
    // lea rax, [rbp-4048]; mov [rbp-4040], rax
    try expectEqualSlices(
        u8,
        "\x48\x8d\x85\x30\xf0\xff\xff\x48\x89\x85\x38\xf0\xff\xff",
        try instruction_code_for_test(gpa, &large, 4096, .{
            .address_of_slot = .{ .destination = 7, .slot = 6 },
        }),
    );
}

//
// Checks the three address loads are `lea rax, [rip + 0]` with a relocation of their target at the
// displacement field, then a store.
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
        try buffers.code.appendSlice(gpa, "\x90");
        try append_instruction_for_test(gpa, &buffers, small_frame_size, 0, instruction);
        // nop; lea rax, [rip]; mov [rbp-8], rax
        try expectEqualSlices(
            u8,
            "\x90\x48\x8d\x05\x00\x00\x00\x00\x48\x89\x45\xf8",
            buffers.code.items,
        );
        try expectEqual(1, buffers.relocations.items.len);
        try expectEqual(4, buffers.relocations.items[0].offset);
        try expectEqual(.x86_64_pc_relative_32, buffers.relocations.items[0].kind);
        try expectEqual(target, buffers.relocations.items[0].target);
    }
}

//
// Checks a call with three arguments and a destination, and its relocation.
//
test "__append_function_instruction encodes call_runtime with a destination" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try append_instruction_for_test(gpa, &buffers, small_frame_size, 0, .{ .call_runtime = .{
        .destination = 6,
        .function = "jsn_add",
        .arguments = &.{ 0, 6, 7 },
        .on_exception = null,
    } });
    // mov rdi, [rbp-64]; mov rsi, [rbp-16]; mov rdx, [rbp-8]; call jsn_add; mov [rbp-16], rax
    try expectEqualSlices(
        u8,
        "\x48\x8b\x7d\xc0\x48\x8b\x75\xf0\x48\x8b\x55\xf8\xe8\x00\x00\x00" ++
            "\x00\x48\x89\x45\xf0",
        buffers.code.items,
    );
    try expectEqual(1, buffers.relocations.items.len);
    try expectEqual(13, buffers.relocations.items[0].offset);
    try expectEqualStrings("jsn_add", buffers.relocations.items[0].target.runtime_symbol);
    try expectEqual(0, buffers.jumps.items.len);
}

//
// Checks a call with six arguments, no destination and an exception label: the arguments go in
// rdi, rsi, rdx, rcx, r8 and r9, and the result is compared with the exception value.
//
test "__append_function_instruction encodes call_runtime with an exception label" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try append_instruction_for_test(gpa, &buffers, small_frame_size, 2, .{ .call_runtime = .{
        .destination = null,
        .function = "jsn_six",
        .arguments = &.{ 0, 1, 2, 3, 4, 5 },
        .on_exception = 1,
    } });
    // mov rdi, [rbp-64]; mov rsi, [rbp-56]; mov rdx, [rbp-48]; mov rcx, [rbp-40];
    // mov r8, [rbp-32]; mov r9, [rbp-24]; call jsn_six; cmp rax, [rip + (the last label, the
    // exception value constant)]; je (rel32)
    try expectEqualSlices(
        u8,
        "\x48\x8b\x7d\xc0\x48\x8b\x75\xc8\x48\x8b\x55\xd0\x48\x8b\x4d\xd8" ++
            "\x4c\x8b\x45\xe0\x4c\x8b\x4d\xe8\xe8\x00\x00\x00\x00\x48\x3b\x05" ++
            "\x00\x00\x00\x00\x0f\x84\x00\x00\x00\x00",
        buffers.code.items,
    );
    try expectEqual(25, buffers.relocations.items[0].offset);
    try expectEqual(2, buffers.jumps.items.len);
    try expectEqual(32, buffers.jumps.items[0].field_offset);
    try expectEqual(1, buffers.jumps.items[0].label);
    try expectEqual(38, buffers.jumps.items[1].field_offset);
    try expectEqual(1, buffers.jumps.items[1].label);
}

//
// Checks a call with no arguments, no destination and no exception label is the call alone.
//
test "__append_function_instruction encodes call_runtime with no arguments" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try append_instruction_for_test(gpa, &buffers, small_frame_size, 0, .{ .call_runtime = .{
        .destination = null,
        .function = "jsn_none",
        .arguments = &.{},
        .on_exception = null,
    } });
    // call jsn_none
    try expectEqualSlices(u8, "\xe8\x00\x00\x00\x00", buffers.code.items);
    try expectEqual(1, buffers.relocations.items[0].offset);
}

//
// Checks branch_if_equal and branch_if_not_equal with constants that sign-extend from 32 bits,
// which compare as an immediate, and one that does not, which goes through rcx.
//
test "__append_function_instruction encodes the branches" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { instruction: ir.Instruction, code: []const u8 }{
        // mov rax, [rbp-8]; cmp rax, 1000; je (rel32)
        .{
            .instruction = .{ .branch_if_equal = .{ .slot = 7, .value = 1000, .target = 1 } },
            .code = "\x48\x8b\x45\xf8\x48\x3d\xe8\x03\x00\x00\x0f\x84\x00\x00\x00\x00",
        },
        // mov rax, [rbp-8]; cmp rax, -1000; jne (rel32)
        .{
            .instruction = .{ .branch_if_not_equal = .{
                .slot = 7,
                .value = @bitCast(@as(i64, -1000)),
                .target = 1,
            } },
            .code = "\x48\x8b\x45\xf8\x48\x3d\x18\xfc\xff\xff\x0f\x85\x00\x00\x00\x00",
        },
        // mov rax, [rbp-8]; movabs rcx, 0xfffa000000000001; cmp rax, rcx; jne (rel32)
        .{
            .instruction = .{ .branch_if_not_equal = .{
                .slot = 7,
                .value = ir.values.null_value,
                .target = 1,
            } },
            .code = "\x48\x8b\x45\xf8\x48\xb9\x01\x00\x00\x00\x00\x00\xfa\xff\x48\x39" ++
                "\xc8\x0f\x85\x00\x00\x00\x00",
        },
    };
    for (cases) |case| {
        var buffers: CodeBuffers = .{};
        defer backend.free_code_buffers(gpa, &buffers);
        try append_instruction_for_test(gpa, &buffers, small_frame_size, 2, case.instruction);
        try expectEqualSlices(u8, case.code, buffers.code.items);
        try expectEqual(1, buffers.jumps.items.len);
        try expectEqual(case.code.len - 4, buffers.jumps.items[0].field_offset);
        try expectEqual(1, buffers.jumps.items[0].label);
    }
}

//
// Checks return_value loads the slot into rax and ends with the epilogue.
//
test "__append_function_instruction encodes return_value" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    // mov rax, [rbp-8]; leave; ret
    try expectEqualSlices(
        u8,
        "\x48\x8b\x45\xf8\xc9\xc3",
        try instruction_code_for_test(gpa, &buffers, small_frame_size, .{ .return_value = 7 }),
    );
}

//
// Checks __append_field_displacement passes a 31-bit offset through and adds a larger one to rax.
//
test "__append_field_displacement adds only offsets past 31 bits" {
    const gpa = std.testing.allocator;
    var code: std.ArrayList(u8) = .empty;
    defer code.deinit(gpa);

    try code.ensureUnusedCapacity(gpa, 16);
    try expectEqual(0x7ffffff8, backend.__append_field_displacement(&code, 0x7ffffff8));
    try expectEqual(0, code.items.len);
    try expectEqual(0, backend.__append_field_displacement(&code, 0x80000000));
    // movabs rdx, 0x80000000; add rax, rdx
    try expectEqualSlices(
        u8,
        "\x48\xba\x00\x00\x00\x80\x00\x00\x00\x00\x48\x01\xd0",
        code.items,
    );
}

//
// Checks __append_address appends the rip-relative lea and its relocation.
//
test "__append_address appends lea and its relocation" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.code.ensureUnusedCapacity(gpa, 7);
    try buffers.relocations.ensureUnusedCapacity(gpa, 1);
    backend.__append_address(&buffers, .{ .data = 5 });
    // lea rax, [rip]
    try expectEqualSlices(u8, "\x48\x8d\x05\x00\x00\x00\x00", buffers.code.items);
    try expectEqual(3, buffers.relocations.items[0].offset);
    try expectEqual(machine_code.Target{ .data = 5 }, buffers.relocations.items[0].target);
}

//
// Checks __append_call_runtime on its own with one argument and an exception label.
//
test "__append_call_runtime loads the arguments and checks the result" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.label_offsets.appendNTimes(gpa, backend.unplaced_label, 1);
    try buffers.code.ensureUnusedCapacity(gpa, backend.instruction_size_max);
    try buffers.relocations.ensureUnusedCapacity(gpa, 1);
    try buffers.jumps.ensureUnusedCapacity(gpa, 2);
    const call = ir.CallRuntime{
        .destination = 7,
        .function = "jsn_one",
        .arguments = &.{0},
        .on_exception = 0,
    };
    backend.__append_call_runtime(&buffers, small_frame_size, &call);
    // mov rdi, [rbp-64]; call jsn_one; mov [rbp-8], rax; cmp rax, [rip + (the constant)];
    // je (rel32)
    try expectEqualSlices(
        u8,
        "\x48\x8b\x7d\xc0\xe8\x00\x00\x00\x00\x48\x89\x45\xf8\x48\x3b\x05" ++
            "\x00\x00\x00\x00\x0f\x84\x00\x00\x00\x00",
        buffers.code.items,
    );
    try expectEqual(5, buffers.relocations.items[0].offset);
    try expectEqual(16, buffers.jumps.items[0].field_offset);
    try expectEqual(22, buffers.jumps.items[1].field_offset);
    // The constant goes after the code, 8-byte aligned, and both displacements are patched.
    try buffers.code.ensureUnusedCapacity(gpa, 16);
    backend.__append_exception_constant(&buffers);
    backend.__append_function_patch_jumps(&buffers);
    try expectEqual(32, buffers.label_offsets.items[0]);
    try expectEqualSlices(u8, "\xcc\xcc\xcc\xcc\xcc\xcc", buffers.code.items[26..32]);
    const constant = std.mem.readInt(u64, buffers.code.items[32..40], .little);
    try expectEqual(ir.values.exception_value, constant);
    try expectEqual(12, std.mem.readInt(i32, buffers.code.items[16..20], .little));
    try expectEqual(6, std.mem.readInt(i32, buffers.code.items[22..26], .little));
}

//
// Checks __append_branch on its own appends the jump bytes it is given.
//
test "__append_branch appends the compare and the given jump" {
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
    backend.__append_branch(&buffers, small_frame_size, &branch, "\x0f\x84\x00\x00\x00\x00");
    // mov rax, [rbp-8]; cmp rax, 1000; je (rel32)
    try expectEqualSlices(
        u8,
        "\x48\x8b\x45\xf8\x48\x3d\xe8\x03\x00\x00\x0f\x84\x00\x00\x00\x00",
        buffers.code.items,
    );
}

//
// Checks __append_function_patch_jumps writes a forward and a backward displacement, each from the
// end of its field to its label.
//
test "__append_function_patch_jumps writes each displacement" {
    const gpa = std.testing.allocator;
    var buffers: CodeBuffers = .{};
    defer backend.free_code_buffers(gpa, &buffers);

    try buffers.code.appendNTimes(gpa, 0, 32);
    try buffers.label_offsets.appendSlice(gpa, &.{ 2, 30 });
    try buffers.jumps.appendSlice(gpa, &.{
        .{ .field_offset = 10, .label = 1 },
        .{ .field_offset = 20, .label = 0 },
    });
    backend.__append_function_patch_jumps(&buffers);
    try expectEqual(16, std.mem.readInt(i32, buffers.code.items[10..14], .little));
    try expectEqual(-22, std.mem.readInt(i32, buffers.code.items[20..24], .little));
}

//
// The tests below run the generated code. A runtime function is a Zig function with the C calling
// convention, reached through a stub `movabs rax, address; jmp rax`, or a few bytes of machine
// code of its own.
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
// Whether this machine runs the generated code: x86_64 Linux, where anonymous memory can be mapped
// readable, writable and executable. A constant, so other targets skip the execution tests without
// compiling them.
//
const can_execute = builtin.cpu.arch == .x86_64 and builtin.os.tag == .linux;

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
    @memset(memory, 0xcc);
    @memcpy(memory[0..buffers.code.items.len], buffers.code.items);
    for (program.runtime_symbols, 0..) |symbol, index| {
        const stub = memory[stubs_offset + 16 * index ..][0..16];
        switch (symbol.function) {
            .callback => |address| {
                // movabs rax, address; jmp rax
                stub[0..2].* = "\x48\xb8".*;
                std.mem.writeInt(u64, stub[2..10], address, .little);
                stub[10..12].* = "\xff\xe0".*;
            },
            .code => |bytes| @memcpy(stub[0..bytes.len], bytes),
        }
    }
    for (program.data_blobs, 0..) |blob, index| {
        @memcpy(memory[data_offsets[index]..][0..blob.len], blob);
    }
    @memset(memory[global_offset..][0 .. 8 * program.global_count], 0);

    for (buffers.relocations.items) |relocation| {
        const target_offset: usize = switch (relocation.target) {
            .function => |id| function_offsets[id],
            .data => |id| data_offsets[id],
            .global => |id| global_offset + 8 * @as(usize, id),
            .runtime_symbol => |name| stubs_offset + 16 * symbol_index(program, name),
        };
        try expectEqual(.x86_64_pc_relative_32, relocation.kind);
        const displacement = @as(i64, @intCast(target_offset)) - (relocation.offset + 4);
        std.mem.writeInt(
            i32,
            memory[relocation.offset..][0..4],
            @intCast(displacement),
            .little,
        );
    }
    return .{
        .memory = memory,
        .function_offsets = function_offsets,
        .stubs_offset = @intCast(stubs_offset),
        .global_offset = @intCast(global_offset),
    };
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
// mov rax, rsp; and rax, 15; ret: returns the stack pointer modulo 16 at entry, which is 8 when
// the caller's stack was 16-byte aligned at the call.
//
const stack_alignment_code = "\x48\x89\xe0\x48\x83\xe0\x0f\xc3";

//
// mov rax, rbp; ret: returns the caller's frame pointer.
//
const frame_pointer_code = "\x48\x89\xe8\xc3";

//
// mov rsp, rdi; call rsi; ud2: moves the stack pointer to its first argument and calls its second
// there, so a test can run generated code on a stack of its own.
//
const switch_stack_code = "\x48\x89\xfc\xff\xd6\x0f\x0b";

//
// jmp rdi: jumps to its first argument, so a generated function can call itself through the
// runtime call it makes.
//
const jump_to_argument_code = "\xff\xe7";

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
// Checks branch_if_equal and branch_if_not_equal with an immediate and a 64-bit constant: the
// function returns 1 for null, 2 for 1000, 3 for anything else.
//
test "the generated code branches on constants" {
    if (!can_execute) {
        return error.SkipZigTest;
    }
    const gpa = std.testing.allocator;
    const functions = [_]ir.Function{.{
        .id = 0,
        .slot_count = 7,
        .label_count = 3,
        .instructions = &.{
            .{ .branch_if_not_equal = .{ .slot = 3, .value = ir.values.null_value, .target = 0 } },
            .{ .load_constant = .{ .destination = 6, .value = 1 } },
            .{ .return_value = 6 },
            .{ .label = 0 },
            .{ .branch_if_equal = .{ .slot = 3, .value = 1000, .target = 1 } },
            .{ .jump = 2 },
            .{ .label = 1 },
            .{ .load_constant = .{ .destination = 6, .value = 2 } },
            .{ .return_value = 6 },
            .{ .label = 2 },
            .{ .load_constant = .{ .destination = 6, .value = 3 } },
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
    try expectEqual(3, call_function(&loaded, 0, .{ 0, 0, 0, 1001, 0, 0 }));
    try expectEqual(3, call_function(&loaded, 0, .{ 0, 0, 0, ir.values.undefined_value, 0, 0 }));
}

//
// Checks load_field and store_field at a disp8, a disp32 and a 32-bit offset: the function reads
// fields of the array passed as the arguments pointer and writes their sum into another field.
// The pointer for the 32-bit offset is moved 2 GiB down, so the offset brings it back.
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
            .{ .load_field = .{ .destination = 7, .base = 4, .offset = 1024 } },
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

    var fields = [_]u64{0} ** 512;
    fields[1] = 100;
    fields[128] = 20;
    fields[2] = 3;
    const pointer = @intFromPtr(&fields);
    const shifted_pointer = pointer -% 0x8000_0000;
    try expectEqual(123, call_function(&loaded, 0, .{ 0, 0, 0, 0, pointer, shifted_pointer }));
    try expectEqual(123, fields[0]);
    try expectEqual(100, fields[256]);
    try expectEqual(20, fields[3]);
}

//
// Checks a 40000-byte frame: the probes reach every page, the last slot keeps its value across a
// call, consecutive slots form an array, and the stack is 16-byte aligned at calls from a large
// frame and from a frame whose slot count is odd.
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

    try expectEqual(1 + 2 + 3 + 7 + 8, call_function(&loaded, 0, .{ 0, 0, 0, 0, 0, 0 }));
    try expectEqual(8, call_function(&loaded, 1, .{ 0, 0, 0, 0, 0, 0 }));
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
// Checks rbp in a compiled function points at the caller's saved frame pointer, so the chain of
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
