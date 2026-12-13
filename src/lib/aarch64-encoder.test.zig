//
// Tests the aarch64 encoder. Like the tests of Zig's own encoder, each test compares the bytes
// against the encoding an assembler gives for the same instruction, written beside it. The
// assembler is LLVM's, through `zig cc -target aarch64-linux-none`, with every displacement
// written as a number so the bytes hold no relocation.
//

const std = @import("std");
const encoder = @import("aarch64-encoder.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;

//
// Checks the shared move wide encoder with each opcode it is given and the lowest and highest
// shift, so a mistake in the hw or imm16 field fails here as well as in the instruction tests.
//
test "__encode_move_wide places hw, imm16 and Rd under the opcode" {
    // movz x0, #0
    try expectEqualSlices(
        u8,
        "\x00\x00\x80\xd2",
        &encoder.__encode_move_wide(0xd2800000, .x0, 0, 0),
    );
    // movk x29, #0x8000, lsl #48
    try expectEqualSlices(
        u8,
        "\x1d\x00\xf0\xf2",
        &encoder.__encode_move_wide(0xf2800000, .x29, 0x8000, 48),
    );
    // movn x3, #0xffff, lsl #16
    try expectEqualSlices(
        u8,
        "\xe3\xff\xbf\x92",
        &encoder.__encode_move_wide(0x92800000, .x3, 0xffff, 16),
    );
}

//
// Checks `movz` with every shift, the zero and the largest immediate and several registers.
//
test "encode_movz encodes every shift" {
    // movz x0, #0
    try expectEqualSlices(u8, "\x00\x00\x80\xd2", &encoder.encode_movz(.x0, 0, 0));
    // movz x1, #0xffff, lsl #16
    try expectEqualSlices(u8, "\xe1\xff\xbf\xd2", &encoder.encode_movz(.x1, 0xffff, 16));
    // movz x8, #0x1234, lsl #32
    try expectEqualSlices(u8, "\x88\x46\xc2\xd2", &encoder.encode_movz(.x8, 0x1234, 32));
    // movz x30, #0xabcd, lsl #48
    try expectEqualSlices(u8, "\xbe\x79\xf5\xd2", &encoder.encode_movz(.x30, 0xabcd, 48));
}

//
// Checks `movk` with every shift and several registers.
//
test "encode_movk encodes every shift" {
    // movk x2, #0x5678
    try expectEqualSlices(u8, "\x02\xcf\x8a\xf2", &encoder.encode_movk(.x2, 0x5678, 0));
    // movk x9, #0xffff, lsl #16
    try expectEqualSlices(u8, "\xe9\xff\xbf\xf2", &encoder.encode_movk(.x9, 0xffff, 16));
    // movk x16, #1, lsl #32
    try expectEqualSlices(u8, "\x30\x00\xc0\xf2", &encoder.encode_movk(.x16, 1, 32));
    // movk x29, #0x8000, lsl #48
    try expectEqualSlices(u8, "\x1d\x00\xf0\xf2", &encoder.encode_movk(.x29, 0x8000, 48));
}

//
// Checks `movn` with every shift and several registers, including `movn x0, #0`, which sets x0
// to -1.
//
test "encode_movn encodes every shift" {
    // movn x0, #0
    try expectEqualSlices(u8, "\x00\x00\x80\x92", &encoder.encode_movn(.x0, 0, 0));
    // movn x3, #0xffff, lsl #16
    try expectEqualSlices(u8, "\xe3\xff\xbf\x92", &encoder.encode_movn(.x3, 0xffff, 16));
    // movn x10, #2, lsl #32
    try expectEqualSlices(u8, "\x4a\x00\xc0\x92", &encoder.encode_movn(.x10, 2, 32));
    // movn x19, #0x7fff, lsl #48
    try expectEqualSlices(u8, "\xf3\xff\xef\x92", &encoder.encode_movn(.x19, 0x7fff, 48));
}

//
// Checks `adrp` with a zero, a positive, a negative, the largest and the smallest page
// displacement, so both immlo and immhi carry bits in some case. The assembler operand is the
// displacement in bytes, 4096 per page.
//
test "encode_adrp splits the page displacement into immlo and immhi" {
    // adrp x0, #0
    try expectEqualSlices(u8, "\x00\x00\x00\x90", &encoder.encode_adrp(.x0, 0));
    // adrp x1, #4096
    try expectEqualSlices(u8, "\x01\x00\x00\xb0", &encoder.encode_adrp(.x1, 1));
    // adrp x16, #-4096
    try expectEqualSlices(u8, "\xf0\xff\xff\xf0", &encoder.encode_adrp(.x16, -1));
    // adrp x30, #0xfffff000
    try expectEqualSlices(u8, "\xfe\xff\x7f\xf0", &encoder.encode_adrp(.x30, 0xfffff));
    // adrp x2, #-0x100000000
    try expectEqualSlices(u8, "\x02\x00\x80\x90", &encoder.encode_adrp(.x2, -0x100000));
    // adrp x3, #0x12345000
    try expectEqualSlices(u8, "\x23\x1a\x09\xb0", &encoder.encode_adrp(.x3, 0x12345));
    // adrp x4, #-0x3000
    try expectEqualSlices(u8, "\xe4\xff\xff\xb0", &encoder.encode_adrp(.x4, -3));
}

//
// Checks the shared add/subtract (immediate) encoder with each opcode it is given, with the stack
// pointer in each register field.
//
test "__encode_add_subtract_immediate places imm12, Rn and Rd under the opcode" {
    // add x29, sp, #4095
    try expectEqualSlices(
        u8,
        "\xfd\xff\x3f\x91",
        &encoder.__encode_add_subtract_immediate(0x91000000, .x29, .sp, 4095),
    );
    // sub sp, x1, #1
    try expectEqualSlices(
        u8,
        "\x3f\x04\x00\xd1",
        &encoder.__encode_add_subtract_immediate(0xd1000000, .sp, .x1, 1),
    );
}

//
// Checks `add` (immediate) with the zero and the largest immediate and with the stack pointer as
// the destination, the source and both.
//
test "encode_add_immediate encodes registers, sp and the immediate" {
    // add x0, x1, #0
    try expectEqualSlices(u8, "\x20\x00\x00\x91", &encoder.encode_add_immediate(.x0, .x1, 0));
    // add sp, sp, #16
    try expectEqualSlices(u8, "\xff\x43\x00\x91", &encoder.encode_add_immediate(.sp, .sp, 16));
    // add x29, sp, #4095
    try expectEqualSlices(u8, "\xfd\xff\x3f\x91", &encoder.encode_add_immediate(.x29, .sp, 4095));
    // add x8, x9, #0x123
    try expectEqualSlices(u8, "\x28\x8d\x04\x91", &encoder.encode_add_immediate(.x8, .x9, 0x123));
}

//
// Checks `sub` (immediate) with the zero and the largest immediate and with the stack pointer as
// the destination, the source and both.
//
test "encode_sub_immediate encodes registers, sp and the immediate" {
    // sub sp, sp, #32
    try expectEqualSlices(u8, "\xff\x83\x00\xd1", &encoder.encode_sub_immediate(.sp, .sp, 32));
    // sub x0, x30, #4095
    try expectEqualSlices(u8, "\xc0\xff\x3f\xd1", &encoder.encode_sub_immediate(.x0, .x30, 4095));
    // sub x19, sp, #0
    try expectEqualSlices(u8, "\xf3\x03\x00\xd1", &encoder.encode_sub_immediate(.x19, .sp, 0));
    // sub sp, x1, #1
    try expectEqualSlices(u8, "\x3f\x04\x00\xd1", &encoder.encode_sub_immediate(.sp, .x1, 1));
}

//
// Checks the 64-bit `ldr` with the zero and the largest offset, a stack pointer base and a
// register base, so the offset is scaled by 8 into imm12.
//
test "encode_ldr64_unsigned_offset scales the offset by 8" {
    // ldr x0, [sp]
    try expectEqualSlices(
        u8,
        "\xe0\x03\x40\xf9",
        &encoder.encode_ldr64_unsigned_offset(.x0, .sp, 0),
    );
    // ldr x1, [x2, #8]
    try expectEqualSlices(
        u8,
        "\x41\x04\x40\xf9",
        &encoder.encode_ldr64_unsigned_offset(.x1, .x2, 8),
    );
    // ldr x30, [sp, #32760]
    try expectEqualSlices(
        u8,
        "\xfe\xff\x7f\xf9",
        &encoder.encode_ldr64_unsigned_offset(.x30, .sp, 32760),
    );
    // ldr x16, [x29, #0x1238]
    try expectEqualSlices(
        u8,
        "\xb0\x1f\x49\xf9",
        &encoder.encode_ldr64_unsigned_offset(.x16, .x29, 0x1238),
    );
}

//
// Checks the 32-bit `ldr` with the zero and the largest offset, a stack pointer base and a
// register base, so the offset is scaled by 4 into imm12.
//
test "encode_ldr32_unsigned_offset scales the offset by 4" {
    // ldr w0, [sp]
    try expectEqualSlices(
        u8,
        "\xe0\x03\x40\xb9",
        &encoder.encode_ldr32_unsigned_offset(.x0, .sp, 0),
    );
    // ldr w3, [x4, #4]
    try expectEqualSlices(
        u8,
        "\x83\x04\x40\xb9",
        &encoder.encode_ldr32_unsigned_offset(.x3, .x4, 4),
    );
    // ldr w30, [sp, #16380]
    try expectEqualSlices(
        u8,
        "\xfe\xff\x7f\xb9",
        &encoder.encode_ldr32_unsigned_offset(.x30, .sp, 16380),
    );
    // ldr w9, [x19, #0x124]
    try expectEqualSlices(
        u8,
        "\x69\x26\x41\xb9",
        &encoder.encode_ldr32_unsigned_offset(.x9, .x19, 0x124),
    );
}

//
// Checks `mov` (register) puts the source in Rm and the destination in Rd, with the zero register
// in Rn.
//
test "encode_mov_register encodes the source and the destination" {
    // mov x0, x1
    try expectEqualSlices(u8, "\xe0\x03\x01\xaa", &encoder.encode_mov_register(.x0, .x1));
    // mov x29, x30
    try expectEqualSlices(u8, "\xfd\x03\x1e\xaa", &encoder.encode_mov_register(.x29, .x30));
    // mov x19, x0
    try expectEqualSlices(u8, "\xf3\x03\x00\xaa", &encoder.encode_mov_register(.x19, .x0));
    // mov x1, x16
    try expectEqualSlices(u8, "\xe1\x03\x10\xaa", &encoder.encode_mov_register(.x1, .x16));
}

//
// Checks `cmp` (register) puts the left register in Rn and the right one in Rm, with the zero
// register in Rd.
//
test "encode_cmp_register encodes the left and the right register" {
    // cmp x0, x1
    try expectEqualSlices(u8, "\x1f\x00\x01\xeb", &encoder.encode_cmp_register(.x0, .x1));
    // cmp x30, x29
    try expectEqualSlices(u8, "\xdf\x03\x1d\xeb", &encoder.encode_cmp_register(.x30, .x29));
    // cmp x19, x0
    try expectEqualSlices(u8, "\x7f\x02\x00\xeb", &encoder.encode_cmp_register(.x19, .x0));
}

//
// Checks the shared unconditional branch encoder with each opcode it is given, forwards and
// backwards.
//
test "__encode_branch_immediate26 places imm26 under the opcode" {
    // b #8
    try expectEqualSlices(
        u8,
        "\x02\x00\x00\x14",
        &encoder.__encode_branch_immediate26(0x14000000, 8),
    );
    // bl #-0x40
    try expectEqualSlices(
        u8,
        "\xf0\xff\xff\x97",
        &encoder.__encode_branch_immediate26(0x94000000, -0x40),
    );
}

//
// Checks `b` with a zero, a forward, a backward, the largest and the smallest displacement.
//
test "encode_branch encodes the displacement in instructions" {
    // b #0
    try expectEqualSlices(u8, "\x00\x00\x00\x14", &encoder.encode_branch(0));
    // b #8
    try expectEqualSlices(u8, "\x02\x00\x00\x14", &encoder.encode_branch(8));
    // b #-4
    try expectEqualSlices(u8, "\xff\xff\xff\x17", &encoder.encode_branch(-4));
    // b #0x7fffffc
    try expectEqualSlices(u8, "\xff\xff\xff\x15", &encoder.encode_branch(0x7fffffc));
    // b #-0x8000000
    try expectEqualSlices(u8, "\x00\x00\x00\x16", &encoder.encode_branch(-0x8000000));
}

//
// Checks `bl` with a zero, a forward, a backward, the largest and the smallest displacement.
//
test "encode_branch_link encodes the displacement in instructions" {
    // bl #0
    try expectEqualSlices(u8, "\x00\x00\x00\x94", &encoder.encode_branch_link(0));
    // bl #0x100
    try expectEqualSlices(u8, "\x40\x00\x00\x94", &encoder.encode_branch_link(0x100));
    // bl #-0x40
    try expectEqualSlices(u8, "\xf0\xff\xff\x97", &encoder.encode_branch_link(-0x40));
    // bl #0x7fffffc
    try expectEqualSlices(u8, "\xff\xff\xff\x95", &encoder.encode_branch_link(0x7fffffc));
    // bl #-0x8000000
    try expectEqualSlices(u8, "\x00\x00\x00\x96", &encoder.encode_branch_link(-0x8000000));
}

//
// Checks the 19-bit displacement field lands in bits 5 to 23 for a zero, a backward, the largest
// and the smallest displacement. The expected words are the `b.eq` encodings below without their
// 0x54 opcode byte.
//
test "__encode_branch_immediate19 places imm19 in bits 5 to 23" {
    try expectEqual(@as(u32, 0x00000000), encoder.__encode_branch_immediate19(0));
    try expectEqual(@as(u32, 0x00ffffc0), encoder.__encode_branch_immediate19(-8));
    try expectEqual(@as(u32, 0x007fffe0), encoder.__encode_branch_immediate19(0xffffc));
    try expectEqual(@as(u32, 0x00800000), encoder.__encode_branch_immediate19(-0x100000));
}

//
// Checks `b.eq` with a zero, a forward, a backward, the largest and the smallest displacement.
//
test "encode_branch_equal encodes the displacement and the EQ condition" {
    // b.eq #0
    try expectEqualSlices(u8, "\x00\x00\x00\x54", &encoder.encode_branch_equal(0));
    // b.eq #12
    try expectEqualSlices(u8, "\x60\x00\x00\x54", &encoder.encode_branch_equal(12));
    // b.eq #-8
    try expectEqualSlices(u8, "\xc0\xff\xff\x54", &encoder.encode_branch_equal(-8));
    // b.eq #0xffffc
    try expectEqualSlices(u8, "\xe0\xff\x7f\x54", &encoder.encode_branch_equal(0xffffc));
    // b.eq #-0x100000
    try expectEqualSlices(u8, "\x00\x00\x80\x54", &encoder.encode_branch_equal(-0x100000));
}

//
// Checks `cbnz` (32-bit) with a zero, a forward, a backward, the largest and the smallest
// displacement and several registers.
//
test "encode_compare_branch_nonzero32 encodes the register and the displacement" {
    // cbnz w0, #0
    try expectEqualSlices(
        u8,
        "\x00\x00\x00\x35",
        &encoder.encode_compare_branch_nonzero32(.x0, 0),
    );
    // cbnz w1, #0x20
    try expectEqualSlices(
        u8,
        "\x01\x01\x00\x35",
        &encoder.encode_compare_branch_nonzero32(.x1, 0x20),
    );
    // cbnz w19, #-12
    try expectEqualSlices(
        u8,
        "\xb3\xff\xff\x35",
        &encoder.encode_compare_branch_nonzero32(.x19, -12),
    );
    // cbnz w30, #0xffffc
    try expectEqualSlices(
        u8,
        "\xfe\xff\x7f\x35",
        &encoder.encode_compare_branch_nonzero32(.x30, 0xffffc),
    );
    // cbnz w9, #-0x100000
    try expectEqualSlices(
        u8,
        "\x09\x00\x80\x35",
        &encoder.encode_compare_branch_nonzero32(.x9, -0x100000),
    );
}

//
// Checks `blr` puts the register in Rn for several registers.
//
test "encode_branch_link_register encodes the register" {
    // blr x16
    try expectEqualSlices(u8, "\x00\x02\x3f\xd6", &encoder.encode_branch_link_register(.x16));
    // blr x0
    try expectEqualSlices(u8, "\x00\x00\x3f\xd6", &encoder.encode_branch_link_register(.x0));
    // blr x30
    try expectEqualSlices(u8, "\xc0\x03\x3f\xd6", &encoder.encode_branch_link_register(.x30));
}

//
// Checks the `ret` bytes.
//
test "ret is c0 03 5f d6" {
    // ret
    try expectEqualSlices(u8, "\xc0\x03\x5f\xd6", &encoder.ret);
}

//
// Checks the `svc #0` bytes.
//
test "svc_zero is 01 00 00 d4" {
    // svc #0
    try expectEqualSlices(u8, "\x01\x00\x00\xd4", &encoder.svc_zero);
}

//
// Checks the bytes of the frame push.
//
test "push_frame is fd 7b bf a9" {
    // stp x29, x30, [sp, #-16]!
    try expectEqualSlices(u8, "\xfd\x7b\xbf\xa9", &encoder.push_frame);
}

//
// Checks the bytes of the frame pop.
//
test "pop_frame is fd 7b c1 a8" {
    // ldp x29, x30, [sp], #16
    try expectEqualSlices(u8, "\xfd\x7b\xc1\xa8", &encoder.pop_frame);
}

//
// Checks `sub ..., lsl #12` with one page, the largest immediate and a numbered register.
//
test "encode_sub_immediate_shifted12 encodes the shifted immediate" {
    // sub sp, sp, #1, lsl #12
    try expectEqualSlices(
        u8,
        "\xff\x07\x40\xd1",
        &encoder.encode_sub_immediate_shifted12(.sp, .sp, 1),
    );
    // sub sp, sp, #4095, lsl #12
    try expectEqualSlices(
        u8,
        "\xff\xff\x7f\xd1",
        &encoder.encode_sub_immediate_shifted12(.sp, .sp, 4095),
    );
    // sub x16, x16, #2, lsl #12
    try expectEqualSlices(
        u8,
        "\x10\x0a\x40\xd1",
        &encoder.encode_sub_immediate_shifted12(.x16, .x16, 2),
    );
}

//
// Checks `subs Xd, Xn, #immediate` with the loop counter's decrement and the largest immediate.
//
test "encode_subs_immediate encodes each operand" {
    // subs x16, x16, #1
    try expectEqualSlices(u8, "\x10\x06\x00\xf1", &encoder.encode_subs_immediate(.x16, .x16, 1));
    // subs x0, x9, #4095
    try expectEqualSlices(u8, "\x20\xfd\x3f\xf1", &encoder.encode_subs_immediate(.x0, .x9, 4095));
}

//
// Checks `cmp Xn, #immediate` with zero, the largest immediate and another register.
//
test "encode_cmp_immediate encodes the register and the immediate" {
    // cmp x9, #0
    try expectEqualSlices(u8, "\x3f\x01\x00\xf1", &encoder.encode_cmp_immediate(.x9, 0));
    // cmp x9, #4095
    try expectEqualSlices(u8, "\x3f\xfd\x3f\xf1", &encoder.encode_cmp_immediate(.x9, 4095));
    // cmp x0, #17
    try expectEqualSlices(u8, "\x1f\x44\x00\xf1", &encoder.encode_cmp_immediate(.x0, 17));
}

//
// Checks `b.ne` with a forward, a backward and the largest displacement.
//
test "encode_branch_not_equal encodes the displacement" {
    // b.ne #8
    try expectEqualSlices(u8, "\x41\x00\x00\x54", &encoder.encode_branch_not_equal(8));
    // b.ne #-12
    try expectEqualSlices(u8, "\xa1\xff\xff\x54", &encoder.encode_branch_not_equal(-12));
    // b.ne #1048572
    try expectEqualSlices(u8, "\xe1\xff\x7f\x54", &encoder.encode_branch_not_equal(1048572));
}

//
// Checks `str Xt, [Xn|SP, #offset]` with the stack pointer, the largest offset and numbered bases.
//
test "encode_str64_unsigned_offset encodes each operand" {
    // str x0, [sp]
    try expectEqualSlices(
        u8,
        "\xe0\x03\x00\xf9",
        &encoder.encode_str64_unsigned_offset(.x0, .sp, 0),
    );
    // str x5, [sp, #40]
    try expectEqualSlices(
        u8,
        "\xe5\x17\x00\xf9",
        &encoder.encode_str64_unsigned_offset(.x5, .sp, 40),
    );
    // str x9, [x17, #32760]
    try expectEqualSlices(
        u8,
        "\x29\xfe\x3f\xf9",
        &encoder.encode_str64_unsigned_offset(.x9, .x17, 32760),
    );
    // str x30, [x9, #8]
    try expectEqualSlices(
        u8,
        "\x3e\x05\x00\xf9",
        &encoder.encode_str64_unsigned_offset(.x30, .x9, 8),
    );
}

//
// Checks the `str xzr, [sp]` bytes.
//
test "probe_sp is str xzr, [sp]" {
    // str xzr, [sp]
    try expectEqualSlices(u8, "\xff\x03\x00\xf9", &encoder.probe_sp);
}

//
// Checks `add Xd, Xn, Xm` with scratch registers and the return address register.
//
test "encode_add_register encodes the three registers" {
    // add x9, x9, x10
    try expectEqualSlices(u8, "\x29\x01\x0a\x8b", &encoder.encode_add_register(.x9, .x9, .x10));
    // add x17, x1, x30
    try expectEqualSlices(u8, "\x31\x00\x1e\x8b", &encoder.encode_add_register(.x17, .x1, .x30));
}

//
// Checks `add Xd, sp, Xm` with several registers. The assembler prints it without the uxtx it
// encodes, because UXTX is the default extension when an operand is the stack pointer.
//
test "encode_add_stack_pointer_register encodes the two registers" {
    // add x17, sp, x17
    try expectEqualSlices(
        u8,
        "\xf1\x63\x31\x8b",
        &encoder.encode_add_stack_pointer_register(.x17, .x17),
    );
    // add x9, sp, x10
    try expectEqualSlices(
        u8,
        "\xe9\x63\x2a\x8b",
        &encoder.encode_add_stack_pointer_register(.x9, .x10),
    );
    // add x0, sp, x30, uxtx
    try expectEqualSlices(
        u8,
        "\xe0\x63\x3e\x8b",
        &encoder.encode_add_stack_pointer_register(.x0, .x30),
    );
}
