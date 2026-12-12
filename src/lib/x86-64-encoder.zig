//
// Encodes the x86_64 instructions the code generator uses into machine code bytes. Each function
// encodes one instruction form, with the opcodes and operand layout that Zig's own x86_64 backend
// lists for it in src/codegen/x86_64/encodings.zon.
//

const std = @import("std");

const assert = std.debug.assert;

//
// The general purpose registers the code generator uses, by their number in the instruction
// encoding. The Linux system call convention puts the call number in rax and the arguments in
// rdi, rsi and rdx.
//
pub const Register = enum(u3) {
    rax = 0,
    rdx = 2,
    rsi = 6,
    rdi = 7,
};

//
// The `syscall` instruction, which makes the Linux system call whose number is in rax.
//
pub const syscall = [2]u8{
    0x0f,
    0x05,
};

//
// Encodes `mov r32, imm32` (the "oi" form: opcode 0xb8 plus the register number, then the
// immediate). Writing a 32-bit register zeroes the upper half of the 64-bit register, so this sets
// the whole register from an unsigned 32-bit value in fewer bytes than the 64-bit form.
//
pub fn encode_mov_register32_immediate32(register: Register, immediate: u32) [5]u8 {
    var bytes: [5]u8 = undefined;
    bytes[0] = 0xb8 + @as(u8, @intFromEnum(register));
    std.mem.writeInt(u32, bytes[1..5], immediate, .little);
    assert(bytes[0] >= 0xb8);
    assert(bytes[0] <= 0xbf);
    return bytes;
}

//
// Encodes `mov r64, imm64` (the "oi" form with the REX.W prefix 0x48), so the code generator can
// load a full 64-bit address.
//
pub fn encode_mov_register64_immediate64(register: Register, immediate: u64) [10]u8 {
    var bytes: [10]u8 = undefined;
    bytes[0] = 0x48;
    bytes[1] = 0xb8 + @as(u8, @intFromEnum(register));
    std.mem.writeInt(u64, bytes[2..10], immediate, .little);
    assert(bytes[1] >= 0xb8);
    assert(bytes[1] <= 0xbf);
    return bytes;
}

//
// Encodes `cmp rax, imm32` (the "zi" form: REX.W, opcode 0x3d, then the immediate, which the
// processor sign-extends to 64 bits), so the code generator can check the result of a system
// call.
//
pub fn encode_cmp_rax_immediate32(immediate: i32) [6]u8 {
    var bytes: [6]u8 = undefined;
    bytes[0] = 0x48;
    bytes[1] = 0x3d;
    std.mem.writeInt(i32, bytes[2..6], immediate, .little);
    assert(bytes[0] == 0x48);
    assert(bytes[1] == 0x3d);
    return bytes;
}

//
// Encodes `jne rel32` (the "d" form: 0x0f 0x85, then the displacement). The processor adds the
// displacement to the address of the next instruction, so `displacement` counts from the end of
// these 6 bytes.
//
pub fn encode_jne_relative32(displacement: i32) [6]u8 {
    var bytes: [6]u8 = undefined;
    bytes[0] = 0x0f;
    bytes[1] = 0x85;
    std.mem.writeInt(i32, bytes[2..6], displacement, .little);
    assert(bytes[0] == 0x0f);
    assert(bytes[1] == 0x85);
    return bytes;
}

//
// The `ret` instruction (the "zo" form: opcode 0xc3), which pops the return address a `call`
// pushed and jumps to it, so a function's code returns to the statement after its call.
//
pub const ret = [1]u8{
    0xc3,
};

//
// Encodes `call rel32` (the "d" form: 0xe8, then the displacement). The processor pushes the
// address of the next instruction and adds the displacement to it, so `displacement` counts from
// the end of these 5 bytes.
//
pub fn encode_call_relative32(displacement: i32) [5]u8 {
    var bytes: [5]u8 = undefined;
    bytes[0] = 0xe8;
    std.mem.writeInt(i32, bytes[1..5], displacement, .little);
    assert(bytes[0] == 0xe8);
    assert(std.mem.readInt(i32, bytes[1..5], .little) == displacement);
    return bytes;
}

test {
    _ = @import("x86-64-encoder.test.zig");
}
