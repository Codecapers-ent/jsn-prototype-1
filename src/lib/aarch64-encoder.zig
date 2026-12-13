//
// Encodes the aarch64 instructions the code generator uses into machine code bytes. Each function
// encodes one instruction form, with the field layout that Zig's own aarch64 backend gives for it
// in src/codegen/aarch64/encoding.zig. Every instruction is one 32-bit word, written
// little-endian.
//

const std = @import("std");

const assert = std.debug.assert;

//
// The general purpose registers the code generator uses, by their number in the instruction
// encoding. The Linux system call convention puts the call number in x8 and the arguments in x0
// to x5, and the procedure call standard keeps the frame pointer in x29 and the return address in
// x30. The backend of compiled JavaScript functions passes runtime arguments in x0 to x5 and uses
// x9, x10, x16 and x17 as scratch registers, which no call keeps. Register number 31 is the stack
// pointer in the fields of add and sub (immediate) and in the base of a load, and the zero
// register everywhere else, so the functions whose field reads 31 as the zero register assert
// their register is a numbered one.
//
pub const Register = enum(u5) {
    x0 = 0,
    x1 = 1,
    x2 = 2,
    x3 = 3,
    x4 = 4,
    x5 = 5,
    x8 = 8,
    x9 = 9,
    x10 = 10,
    x16 = 16,
    x17 = 17,
    x19 = 19,
    x29 = 29,
    x30 = 30,
    sp = 31,
};

//
// Encodes the move wide (immediate) group with the 64-bit size bit set: `opcode` is the top bits
// of MOVN, MOVZ or MOVK, then hw (the shift divided by 16), imm16 and Rd. encode_movz,
// encode_movk and encode_movn share it, because the three differ only in the opc field.
//
pub fn __encode_move_wide(opcode: u32, register: Register, immediate: u16, shift: u6) [4]u8 {
    assert(register != .sp);
    assert(@rem(shift, 16) == 0);
    const hw: u32 = @divExact(shift, 16);
    const instruction = opcode |
        (hw << 21) |
        (@as(u32, immediate) << 5) |
        @intFromEnum(register);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0x1f == @intFromEnum(register));
    return bytes;
}

//
// Encodes `movz Xd, #immediate, lsl #shift` (C6.2.227 MOVZ), which sets the register to the
// 16-bit immediate shifted left by 0, 16, 32 or 48 bits and zeroes the other bits. The code
// generator loads a constant with MOVZ for its lowest 16 bits and MOVK for the rest.
//
pub fn encode_movz(register: Register, immediate: u16, shift: u6) [4]u8 {
    const bytes = __encode_move_wide(0xd2800000, register, immediate, shift);
    assert(bytes[3] == 0xd2);
    assert(bytes[2] & 0x80 == 0x80);
    return bytes;
}

//
// Encodes `movk Xd, #immediate, lsl #shift` (C6.2.225 MOVK), which replaces 16 bits of the
// register at the shift and keeps the other bits, so a run of MOVK after a MOVZ builds a 64-bit
// value 16 bits at a time.
//
pub fn encode_movk(register: Register, immediate: u16, shift: u6) [4]u8 {
    const bytes = __encode_move_wide(0xf2800000, register, immediate, shift);
    assert(bytes[3] == 0xf2);
    assert(bytes[2] & 0x80 == 0x80);
    return bytes;
}

//
// Encodes `movn Xd, #immediate, lsl #shift` (C6.2.226 MOVN), which sets the register to the
// inverse of the shifted immediate, so the code generator loads a negative constant such as -1 in
// one instruction.
//
pub fn encode_movn(register: Register, immediate: u16, shift: u6) [4]u8 {
    const bytes = __encode_move_wide(0x92800000, register, immediate, shift);
    assert(bytes[3] == 0x92);
    assert(bytes[2] & 0x80 == 0x80);
    return bytes;
}

//
// Encodes `adrp Xd, label` (C6.2.11 ADRP), which sets the register to the address of the 4 KiB
// page `page_displacement` pages away from the page that holds this instruction. The code
// generator follows it with an add of the low 12 bits to reach data anywhere within 4 GiB of the
// code. The displacement goes in two fields: its low 2 bits in immlo and the rest in immhi.
//
pub fn encode_adrp(register: Register, page_displacement: i21) [4]u8 {
    assert(register != .sp);
    const displacement_bits: u21 = @bitCast(page_displacement);
    const immlo: u32 = displacement_bits & 0b11;
    const immhi: u32 = displacement_bits >> 2;
    const instruction = 0x90000000 | (immlo << 29) | (immhi << 5) | @intFromEnum(register);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0x9f000000 == 0x90000000);
    assert(instruction & 0x1f == @intFromEnum(register));
    return bytes;
}

//
// Encodes the 64-bit add/subtract (immediate) group with no shift: `opcode` is the top bits of
// ADD or SUB, then imm12, Rn and Rd. Both register fields read 31 as the stack pointer, so either
// may be .sp. encode_add_immediate and encode_sub_immediate share it, because the two differ only
// in the op bit.
//
pub fn __encode_add_subtract_immediate(
    opcode: u32,
    destination: Register,
    source: Register,
    immediate: u12,
) [4]u8 {
    assert(opcode & 0x003fffff == 0);
    const instruction = opcode |
        (@as(u32, immediate) << 10) |
        (@as(u32, @intFromEnum(source)) << 5) |
        @intFromEnum(destination);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert((instruction >> 10) & 0xfff == immediate);
    return bytes;
}

//
// Encodes `add Xd|SP, Xn|SP, #immediate` (C6.2.4 ADD (immediate)), which the code generator uses
// to release stack space, to point a register into the stack frame and to add a page offset after
// encode_adrp.
//
pub fn encode_add_immediate(destination: Register, source: Register, immediate: u12) [4]u8 {
    const bytes = __encode_add_subtract_immediate(0x91000000, destination, source, immediate);
    assert(bytes[3] == 0x91);
    assert(bytes[2] & 0xc0 == 0x00);
    return bytes;
}

//
// Encodes `sub Xd|SP, Xn|SP, #immediate` (C6.2.357 SUB (immediate)), which the code generator uses
// to reserve stack space.
//
pub fn encode_sub_immediate(destination: Register, source: Register, immediate: u12) [4]u8 {
    const bytes = __encode_add_subtract_immediate(0xd1000000, destination, source, immediate);
    assert(bytes[3] == 0xd1);
    assert(bytes[2] & 0xc0 == 0x00);
    return bytes;
}

//
// Encodes `ldr Xt, [Xn|SP, #offset]` (C6.2.166 LDR (immediate), unsigned offset form), which loads
// 8 bytes from the base register plus `offset`. The instruction scales its imm12 field by 8, so
// `offset` is a multiple of 8 up to 32760. The base reads 31 as the stack pointer, and the
// destination reads 31 as the zero register, so only the base may be .sp.
//
pub fn encode_ldr64_unsigned_offset(destination: Register, base: Register, offset: u15) [4]u8 {
    assert(destination != .sp);
    assert(@rem(offset, 8) == 0);
    const scaled_offset: u32 = @divExact(offset, 8);
    assert(scaled_offset <= 0xfff);
    const instruction = 0xf9400000 |
        (scaled_offset << 10) |
        (@as(u32, @intFromEnum(base)) << 5) |
        @intFromEnum(destination);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0xffc00000 == 0xf9400000);
    return bytes;
}

//
// Encodes `ldr Wt, [Xn|SP, #offset]` (C6.2.166 LDR (immediate), unsigned offset form, 32-bit),
// which loads 4 bytes from the base register plus `offset` and zeroes the upper half of the
// 64-bit register. The instruction scales its imm12 field by 4, so `offset` is a multiple of 4 up
// to 16380. Only the base may be .sp, as in encode_ldr64_unsigned_offset.
//
pub fn encode_ldr32_unsigned_offset(destination: Register, base: Register, offset: u14) [4]u8 {
    assert(destination != .sp);
    assert(@rem(offset, 4) == 0);
    const scaled_offset: u32 = @divExact(offset, 4);
    assert(scaled_offset <= 0xfff);
    const instruction = 0xb9400000 |
        (scaled_offset << 10) |
        (@as(u32, @intFromEnum(base)) << 5) |
        @intFromEnum(destination);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0xffc00000 == 0xb9400000);
    return bytes;
}

//
// Encodes `mov Xd, Xm`, which assemblers write as `orr Xd, xzr, Xm` (C6.2.241 ORR (shifted
// register)), so the code generator can copy one register into another. Both fields read 31 as
// the zero register, so neither register may be .sp.
//
pub fn encode_mov_register(destination: Register, source: Register) [4]u8 {
    assert(destination != .sp);
    assert(source != .sp);
    const instruction = 0xaa0003e0 |
        (@as(u32, @intFromEnum(source)) << 16) |
        @intFromEnum(destination);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert((instruction >> 5) & 0x1f == 31);
    return bytes;
}

//
// Encodes `cmp Xn, Xm`, which assemblers write as `subs xzr, Xn, Xm` (C6.2.364 SUBS (shifted
// register)). It sets the condition flags from `left` minus `right` and keeps neither result, so
// a following encode_branch_equal branches when the two registers hold the same value. Both
// fields read 31 as the zero register, so neither register may be .sp.
//
pub fn encode_cmp_register(left: Register, right: Register) [4]u8 {
    assert(left != .sp);
    assert(right != .sp);
    const instruction = 0xeb00001f |
        (@as(u32, @intFromEnum(right)) << 16) |
        (@as(u32, @intFromEnum(left)) << 5);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0x1f == 31);
    return bytes;
}

//
// Encodes the unconditional branch (immediate) group: `opcode` is the top 6 bits of B or BL, then
// imm26, the displacement in instructions. `displacement` counts bytes from the address of the
// branch itself and is a multiple of 4. encode_branch and encode_branch_link share it, because the
// two differ only in the op bit.
//
pub fn __encode_branch_immediate26(opcode: u32, displacement: i28) [4]u8 {
    assert(opcode & 0x03ffffff == 0);
    assert(@rem(displacement, 4) == 0);
    const imm26: u26 = @bitCast(@as(i26, @intCast(@divExact(displacement, 4))));
    const instruction = opcode | imm26;
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0xfc000000 == opcode);
    return bytes;
}

//
// Encodes `b label` (C6.2.25 B), which jumps `displacement` bytes from this instruction, within
// 128 MiB either way. The code generator uses it to jump over code.
//
pub fn encode_branch(displacement: i28) [4]u8 {
    const bytes = __encode_branch_immediate26(0x14000000, displacement);
    assert(bytes[3] & 0xfc == 0x14);
    assert(@rem(displacement, 4) == 0);
    return bytes;
}

//
// Encodes `bl label` (C6.2.34 BL), which puts the address of the next instruction in x30 and jumps
// `displacement` bytes from this instruction, so the code generator can call a function whose
// address it knows when it writes the call.
//
pub fn encode_branch_link(displacement: i28) [4]u8 {
    const bytes = __encode_branch_immediate26(0x94000000, displacement);
    assert(bytes[3] & 0xfc == 0x94);
    assert(@rem(displacement, 4) == 0);
    return bytes;
}

//
// Encodes the 19-bit displacement that conditional branches and compare-and-branch place in bits
// 5 to 23: `displacement` counts bytes from the address of the branch itself, within 1 MiB either
// way, and is a multiple of 4. encode_branch_equal and encode_compare_branch_nonzero32 use it.
//
pub fn __encode_branch_immediate19(displacement: i21) u32 {
    assert(@rem(displacement, 4) == 0);
    const imm19: u19 = @bitCast(@as(i19, @intCast(@divExact(displacement, 4))));
    const field = @as(u32, imm19) << 5;
    assert(field & 0xff00001f == 0);
    return field;
}

//
// Encodes `b.eq label` (C6.2.26 B.cond with the condition EQ, 0b0000), which jumps
// `displacement` bytes from this instruction when the zero flag is set, so after
// encode_cmp_register it jumps when the two registers hold the same value.
//
pub fn encode_branch_equal(displacement: i21) [4]u8 {
    const instruction = 0x54000000 | __encode_branch_immediate19(displacement);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0xff000010 == 0x54000000);
    assert(instruction & 0xf == 0);
    return bytes;
}

//
// Encodes `cbnz Wt, label` (C6.2.46 CBNZ, 32-bit), which jumps `displacement` bytes from this
// instruction when the low 32 bits of the register are nonzero, so the code generator can test a
// 32-bit value without a separate compare. Rt reads 31 as the zero register, so the register may
// not be .sp.
//
pub fn encode_compare_branch_nonzero32(register: Register, displacement: i21) [4]u8 {
    assert(register != .sp);
    const instruction = 0x35000000 |
        __encode_branch_immediate19(displacement) |
        @intFromEnum(register);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0xff000000 == 0x35000000);
    return bytes;
}

//
// Encodes `blr Xn` (C6.2.35 BLR), which puts the address of the next instruction in x30 and jumps
// to the address in the register, so the code generator can call a function through a pointer.
// Rn reads 31 as the zero register, so the register may not be .sp.
//
pub fn encode_branch_link_register(register: Register) [4]u8 {
    assert(register != .sp);
    const instruction = 0xd63f0000 | (@as(u32, @intFromEnum(register)) << 5);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0xfffffc1f == 0xd63f0000);
    return bytes;
}

//
// The `ret` instruction (C6.2.254 RET with Rn x30), which jumps to the return address that BL or
// BLR put in x30, so a function's code returns to the instruction after its call.
//
pub const ret = [4]u8{
    0xc0,
    0x03,
    0x5f,
    0xd6,
};

//
// The `svc #0` instruction (C6.2.365 SVC), which makes the Linux system call whose number is in
// x8. Linux reads the call number from x8 and ignores the immediate, and 0 is the value its own C
// library writes.
//
pub const svc_zero = [4]u8{
    0x01,
    0x00,
    0x00,
    0xd4,
};

//
// The `stp x29, x30, [sp, #-16]!` instruction (C6.2.321 STP, pre-index form), which moves the
// stack pointer down 16 bytes and saves the frame pointer and the return address there. A
// function that calls another starts with it, because the call overwrites x30. The procedure call
// standard keeps the stack pointer 16-byte aligned, so the pair takes exactly one aligned slot.
//
pub const push_frame = [4]u8{
    0xfd,
    0x7b,
    0xbf,
    0xa9,
};

//
// The `ldp x29, x30, [sp], #16` instruction (C6.2.164 LDP, post-index form), which restores the
// frame pointer and the return address that push_frame saved and moves the stack pointer back up
// 16 bytes, so a function ends with it right before ret.
//
pub const pop_frame = [4]u8{
    0xfd,
    0x7b,
    0xc1,
    0xa8,
};

//
// Encodes `sub Xd|SP, Xn|SP, #immediate, lsl #12` (C6.2.357 SUB (immediate) with the sh bit set),
// which subtracts the immediate times 4096, so a compiled function with a large frame can move
// the stack pointer down one page at a time.
//
pub fn encode_sub_immediate_shifted12(
    destination: Register,
    source: Register,
    immediate: u12,
) [4]u8 {
    const bytes = __encode_add_subtract_immediate(0xd1400000, destination, source, immediate);
    assert(bytes[3] == 0xd1);
    assert(bytes[2] & 0xc0 == 0x40);
    return bytes;
}

//
// Encodes `subs Xd, Xn|SP, #immediate` (C6.2.362 SUBS (immediate)), which subtracts and sets the
// condition flags, so the stack probe loop of a large frame can count down its pages and branch
// while any are left. The destination reads 31 as the zero register, so it may not be .sp.
//
pub fn encode_subs_immediate(destination: Register, source: Register, immediate: u12) [4]u8 {
    assert(destination != .sp);
    const bytes = __encode_add_subtract_immediate(0xf1000000, destination, source, immediate);
    assert(bytes[3] == 0xf1);
    assert(bytes[2] & 0xc0 == 0x00);
    return bytes;
}

//
// Encodes `cmp Xn, #immediate`, which assemblers write as `subs xzr, Xn, #immediate` (C6.2.362
// SUBS (immediate)), so compiled code can compare a slot with a constant below 4096 without
// loading the constant into a register.
//
pub fn encode_cmp_immediate(register: Register, immediate: u12) [4]u8 {
    assert(register != .sp);
    const instruction = 0xf100001f |
        (@as(u32, immediate) << 10) |
        (@as(u32, @intFromEnum(register)) << 5);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0x1f == 31);
    assert((instruction >> 10) & 0xfff == immediate);
    return bytes;
}

//
// Encodes `b.ne label` (C6.2.26 B.cond with the condition NE, 0b0001), which jumps `displacement`
// bytes from this instruction when the zero flag is clear, so compiled code can skip the long
// branch that follows a compare and close the stack probe loop.
//
pub fn encode_branch_not_equal(displacement: i21) [4]u8 {
    const instruction = 0x54000001 | __encode_branch_immediate19(displacement);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0xff000010 == 0x54000000);
    assert(instruction & 0xf == 1);
    return bytes;
}

//
// Encodes `str Xt, [Xn|SP, #offset]` (C6.2.322 STR (immediate), unsigned offset form), which
// stores 8 bytes at the base register plus `offset`. Like encode_ldr64_unsigned_offset, `offset`
// is a multiple of 8 up to 32760 and only the base may be .sp.
//
pub fn encode_str64_unsigned_offset(source: Register, base: Register, offset: u15) [4]u8 {
    assert(source != .sp);
    assert(@rem(offset, 8) == 0);
    const scaled_offset: u32 = @divExact(offset, 8);
    assert(scaled_offset <= 0xfff);
    const instruction = 0xf9000000 |
        (scaled_offset << 10) |
        (@as(u32, @intFromEnum(base)) << 5) |
        @intFromEnum(source);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0xffc00000 == 0xf9000000);
    return bytes;
}

//
// The `str xzr, [sp]` instruction (C6.2.322 STR (immediate) with Rt the zero register), which
// writes zero to the word at the stack pointer, so a compiled function with a large frame touches
// each new page of its stack in order and a guard page below the stack faults.
//
pub const probe_sp = [4]u8{
    0xff,
    0x03,
    0x00,
    0xf9,
};

//
// Encodes `add Xd, Xn, Xm` (C6.2.5 ADD (shifted register) with no shift), so compiled code can
// add an offset past the reach of an immediate to a pointer. Every field reads 31 as the zero
// register, so no register may be .sp.
//
pub fn encode_add_register(destination: Register, left: Register, right: Register) [4]u8 {
    assert(destination != .sp);
    assert(left != .sp);
    assert(right != .sp);
    const instruction = 0x8b000000 |
        (@as(u32, @intFromEnum(right)) << 16) |
        (@as(u32, @intFromEnum(left)) << 5) |
        @intFromEnum(destination);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert(instruction & 0xff200000 == 0x8b000000);
    return bytes;
}

//
// Encodes `add Xd, sp, Xm` (C6.2.3 ADD (extended register) with the UXTX extension and no shift),
// which adds a register to the stack pointer, so compiled code can reach a frame slot past the
// reach of an immediate. The destination is a numbered register, so it reads as Xd.
//
pub fn encode_add_stack_pointer_register(destination: Register, offset: Register) [4]u8 {
    assert(destination != .sp);
    assert(offset != .sp);
    const instruction = 0x8b2063e0 |
        (@as(u32, @intFromEnum(offset)) << 16) |
        @intFromEnum(destination);
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, instruction, .little);
    assert((instruction >> 5) & 0x1f == 31);
    assert(instruction & 0xffe0fc00 == 0x8b206000);
    return bytes;
}

test {
    _ = @import("aarch64-encoder.test.zig");
}
