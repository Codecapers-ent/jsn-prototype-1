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
// rdi, rsi and rdx. The System V calling convention of macOS passes the first arguments in rdi,
// rsi and rdx, and the Microsoft x64 convention passes them in rcx, rdx, r8 and r9. Both keep rbx
// and r12 across a call, so the code keeps the stack pointer rsp in rbx and the Windows handle of
// standard output in r12. A register numbered 8 or above needs bit 3 of its number in a REX
// prefix, so the functions that take one put it there or assert it is below 8.
//
pub const Register = enum(u4) {
    rax = 0,
    rcx = 1,
    rdx = 2,
    rbx = 3,
    rsp = 4,
    rsi = 6,
    rdi = 7,
    r8 = 8,
    r9 = 9,
    r12 = 12,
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

//
// The REX prefix with the W bit, which makes an instruction work on 64 bits, and the R and B
// bits, which hold bit 3 of the register numbers in the reg and rm fields of the ModRM byte. Every
// 64-bit form below starts with it, so a register numbered 8 or above sets its bit and the rest
// encode as 0x48.
//
pub fn __encode_rex_w(reg_register: Register, rm_register: Register) u8 {
    const reg_number: u8 = @intFromEnum(reg_register);
    const rm_number: u8 = @intFromEnum(rm_register);
    const rex = 0x48 | ((reg_number >> 3) << 2) | (rm_number >> 3);
    assert(rex >= 0x48);
    assert(rex <= 0x4d);
    return rex;
}

//
// Encodes `op rsp, imm8` for one operation of the 0x83 group (the "mi" form with an imm8s
// operand: REX.W, 0x83, a ModRM byte with `extension` in its reg field and rsp in its rm field,
// then the immediate, which the processor sign-extends to 64 bits). encode_and_rsp_immediate8,
// encode_sub_rsp_immediate8 and encode_add_rsp_immediate8 share it, because the three differ only
// in the extension.
//
pub fn __encode_rsp_immediate8(extension: u3, immediate: i8) [4]u8 {
    var bytes: [4]u8 = undefined;
    bytes[0] = 0x48;
    bytes[1] = 0x83;
    bytes[2] = 0xc0 | (@as(u8, extension) << 3) | @intFromEnum(Register.rsp);
    bytes[3] = @bitCast(immediate);
    assert(bytes[2] & 0x07 == 4);
    assert(bytes[2] >> 6 == 3);
    return bytes;
}

//
// Encodes `and rsp, imm8` (0x83 /4), so the code can round the stack pointer down to the 16-byte
// alignment both calling conventions want at a library call.
//
pub fn encode_and_rsp_immediate8(immediate: i8) [4]u8 {
    assert(immediate < 0);
    const bytes = __encode_rsp_immediate8(4, immediate);
    assert(bytes[2] == 0xe4);
    return bytes;
}

//
// Encodes `sub rsp, imm8` (0x83 /5), so the Windows code can reserve the shadow space and the
// stack arguments the Microsoft x64 convention wants below the return address.
//
pub fn encode_sub_rsp_immediate8(immediate: i8) [4]u8 {
    assert(immediate > 0);
    const bytes = __encode_rsp_immediate8(5, immediate);
    assert(bytes[2] == 0xec);
    return bytes;
}

//
// Encodes `add rsp, imm8` (0x83 /0), so the Windows entry code can give back the stack it
// reserved for its GetStdHandle call.
//
pub fn encode_add_rsp_immediate8(immediate: i8) [4]u8 {
    assert(immediate > 0);
    const bytes = __encode_rsp_immediate8(0, immediate);
    assert(bytes[2] == 0xc4);
    return bytes;
}

//
// Encodes `mov r64, r64` (the "mr" form: REX.W, 0x89, then a ModRM byte with `source` in its reg
// field and `destination` in its rm field), so the code can keep the stack pointer and a returned
// handle in registers a library call preserves. This is the form assemblers pick for it.
//
pub fn encode_mov_register64_register64(destination: Register, source: Register) [3]u8 {
    var bytes: [3]u8 = undefined;
    bytes[0] = __encode_rex_w(source, destination);
    bytes[1] = 0x89;
    bytes[2] = 0xc0 |
        ((@as(u8, @intFromEnum(source)) & 0x07) << 3) |
        (@as(u8, @intFromEnum(destination)) & 0x07);
    assert(bytes[1] == 0x89);
    assert(bytes[2] >> 6 == 3);
    return bytes;
}

//
// Encodes `mov r32, imm32` for a register numbered 8 or above (the "oi" form behind a REX prefix
// with only the B bit, 0x41). Like encode_mov_register32_immediate32 it zeroes the upper half of
// the register, so the Windows code can set the 32-bit third argument of WriteFile in r8d.
//
pub fn encode_mov_extended_register32_immediate32(register: Register, immediate: u32) [6]u8 {
    assert(@intFromEnum(register) >= 8);

    var bytes: [6]u8 = undefined;
    bytes[0] = 0x41;
    bytes[1] = 0xb8 + (@as(u8, @intFromEnum(register)) & 0x07);
    std.mem.writeInt(u32, bytes[2..6], immediate, .little);
    assert(bytes[1] >= 0xb8);
    assert(bytes[1] <= 0xbf);
    return bytes;
}

//
// Encodes `lea r64, [rip + disp32]` (the "rm" form: REX.W, 0x8d, then a ModRM byte with mod 00
// and rm 101, which means an address relative to the next instruction, then the displacement).
// The macOS and Windows executables are position independent, so the code loads each string's
// address relative to its own. `displacement` counts from the end of these 7 bytes.
//
pub fn encode_lea_register64_rip_relative32(register: Register, displacement: i32) [7]u8 {
    var bytes: [7]u8 = undefined;
    bytes[0] = __encode_rex_w(register, .rax);
    bytes[1] = 0x8d;
    bytes[2] = ((@as(u8, @intFromEnum(register)) & 0x07) << 3) | 0x05;
    std.mem.writeInt(i32, bytes[3..7], displacement, .little);
    assert(bytes[2] & 0xc7 == 0x05);
    assert(std.mem.readInt(i32, bytes[3..7], .little) == displacement);
    return bytes;
}

//
// Encodes `lea r64, [rsp + disp8]` (the "rm" form: REX.W, 0x8d, a ModRM byte with mod 01 and rm
// 100, the SIB byte 0x24 that names rsp as the base with no index, then the displacement), so the
// Windows code can pass WriteFile the address of a stack slot.
//
pub fn encode_lea_register64_rsp_relative8(register: Register, displacement: i8) [5]u8 {
    var bytes: [5]u8 = undefined;
    bytes[0] = __encode_rex_w(register, .rsp);
    bytes[1] = 0x8d;
    bytes[2] = 0x44 | ((@as(u8, @intFromEnum(register)) & 0x07) << 3);
    bytes[3] = 0x24;
    bytes[4] = @bitCast(displacement);
    assert(bytes[2] & 0xc7 == 0x44);
    assert(bytes[1] == 0x8d);
    return bytes;
}

//
// Encodes `mov qword [rsp + disp8], 0` (the "mi" form: REX.W, 0xc7 /0, a ModRM byte with mod 01
// and rm 100, the SIB byte 0x24, the displacement, then the immediate 0, which the processor
// sign-extends to 64 bits), so the Windows code can pass a null fifth argument on the stack.
//
pub fn encode_mov_qword_rsp_relative8_zero(displacement: i8) [9]u8 {
    var bytes: [9]u8 = undefined;
    bytes[0] = 0x48;
    bytes[1] = 0xc7;
    bytes[2] = 0x44;
    bytes[3] = 0x24;
    bytes[4] = @bitCast(displacement);
    std.mem.writeInt(u32, bytes[5..9], 0, .little);
    assert(bytes[1] == 0xc7);
    assert(std.mem.readInt(u32, bytes[5..9], .little) == 0);
    return bytes;
}

//
// Encodes `mov r32, dword [rsp + disp8]` (the "rm" form: 0x8b, a ModRM byte with mod 01 and rm
// 100, the SIB byte 0x24, then the displacement), so the Windows code can read the count WriteFile
// wrote to a stack slot. With no REX prefix it takes a register numbered below 8.
//
pub fn encode_mov_register32_rsp_relative8(register: Register, displacement: i8) [4]u8 {
    assert(@intFromEnum(register) < 8);

    var bytes: [4]u8 = undefined;
    bytes[0] = 0x8b;
    bytes[1] = 0x44 | (@as(u8, @intFromEnum(register)) << 3);
    bytes[2] = 0x24;
    bytes[3] = @bitCast(displacement);
    assert(bytes[1] & 0xc7 == 0x44);
    return bytes;
}

//
// The `test eax, eax` instruction (the "mr" form: 0x85 with eax in both fields of the ModRM
// byte), which sets the zero flag when eax is 0, so the Windows code can check the result of
// WriteFile, which returns 0 when it fails.
//
pub const test_eax_eax = [2]u8{
    0x85,
    0xc0,
};

//
// Encodes `cmp r32, imm32` (the "mi" form: 0x81 /7, a ModRM byte with the register in its rm
// field, then the immediate), so the Windows code can compare the count WriteFile wrote with the
// length of the string. Assemblers pick a shorter form for an immediate between -128 and 127, but
// this form keeps every write block the same size. With no REX prefix it takes a register numbered
// below 8.
//
pub fn encode_cmp_register32_immediate32(register: Register, immediate: i32) [6]u8 {
    assert(@intFromEnum(register) < 8);

    var bytes: [6]u8 = undefined;
    bytes[0] = 0x81;
    bytes[1] = 0xf8 | @as(u8, @intFromEnum(register));
    std.mem.writeInt(i32, bytes[2..6], immediate, .little);
    assert(bytes[1] >= 0xf8);
    return bytes;
}

//
// Encodes `call qword [rip + disp32]` (the "m" form: 0xff /2, a ModRM byte with mod 00 and rm 101,
// then the displacement), which calls the address held in memory at that place, so the code can
// call a library function through its __got or import address table entry. `displacement` counts
// from the end of these 6 bytes.
//
pub fn encode_call_rip_relative32(displacement: i32) [6]u8 {
    var bytes: [6]u8 = undefined;
    bytes[0] = 0xff;
    bytes[1] = 0x15;
    std.mem.writeInt(i32, bytes[2..6], displacement, .little);
    assert(bytes[0] == 0xff);
    assert(std.mem.readInt(i32, bytes[2..6], .little) == displacement);
    return bytes;
}

//
// Encodes `je rel32` (the "d" form: 0x0f 0x84, then the displacement), so the Windows code can jump
// to the failure code when WriteFile returns 0. `displacement` counts from the end of these 6
// bytes.
//
pub fn encode_je_relative32(displacement: i32) [6]u8 {
    var bytes: [6]u8 = undefined;
    bytes[0] = 0x0f;
    bytes[1] = 0x84;
    std.mem.writeInt(i32, bytes[2..6], displacement, .little);
    assert(bytes[0] == 0x0f);
    assert(bytes[1] == 0x84);
    return bytes;
}

test {
    _ = @import("x86-64-encoder.test.zig");
}
