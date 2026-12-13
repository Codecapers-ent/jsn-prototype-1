//
// Tests the x86_64 encoder. Like the tests of Zig's own encoder, each test compares the bytes
// against the encoding an assembler gives for the same instruction, written beside it.
//

const std = @import("std");
const encoder = @import("x86-64-encoder.zig");

const expectEqualSlices = std.testing.expectEqualSlices;

//
// Checks `mov r32, imm32` for each register the code generator uses.
//
test "encode_mov_register32_immediate32 encodes each register" {
    // mov eax, 1
    try expectEqualSlices(
        u8,
        "\xb8\x01\x00\x00\x00",
        &encoder.encode_mov_register32_immediate32(.rax, 1),
    );
    // mov edx, 0x12345678
    try expectEqualSlices(
        u8,
        "\xba\x78\x56\x34\x12",
        &encoder.encode_mov_register32_immediate32(.rdx, 0x12345678),
    );
    // mov esi, 0xffffffff
    try expectEqualSlices(
        u8,
        "\xbe\xff\xff\xff\xff",
        &encoder.encode_mov_register32_immediate32(.rsi, 0xffffffff),
    );
    // mov edi, 0
    try expectEqualSlices(
        u8,
        "\xbf\x00\x00\x00\x00",
        &encoder.encode_mov_register32_immediate32(.rdi, 0),
    );
}

//
// Checks `mov r64, imm64` puts REX.W first and the immediate little-endian.
//
test "encode_mov_register64_immediate64 encodes a 64-bit immediate" {
    // movabs rsi, 0x1122334455667788
    try expectEqualSlices(
        u8,
        "\x48\xbe\x88\x77\x66\x55\x44\x33\x22\x11",
        &encoder.encode_mov_register64_immediate64(.rsi, 0x1122334455667788),
    );
    // movabs rax, 0x400078
    try expectEqualSlices(
        u8,
        "\x48\xb8\x78\x00\x40\x00\x00\x00\x00\x00",
        &encoder.encode_mov_register64_immediate64(.rax, 0x400078),
    );
}

//
// Checks `cmp rax, imm32` with a positive and a negative immediate.
//
test "encode_cmp_rax_immediate32 encodes the immediate" {
    // cmp rax, 14
    try expectEqualSlices(u8, "\x48\x3d\x0e\x00\x00\x00", &encoder.encode_cmp_rax_immediate32(14));
    // cmp rax, -1
    try expectEqualSlices(u8, "\x48\x3d\xff\xff\xff\xff", &encoder.encode_cmp_rax_immediate32(-1));
}

//
// Checks `jne rel32` with a backward and a forward displacement.
//
test "encode_jne_relative32 encodes the displacement" {
    // jne -0x30
    try expectEqualSlices(u8, "\x0f\x85\xd0\xff\xff\xff", &encoder.encode_jne_relative32(-0x30));
    // jne +0x100
    try expectEqualSlices(u8, "\x0f\x85\x00\x01\x00\x00", &encoder.encode_jne_relative32(0x100));
}

//
// Checks the `syscall` bytes.
//
test "syscall is 0f 05" {
    try expectEqualSlices(u8, "\x0f\x05", &encoder.syscall);
}

//
// Checks encode_call_relative32 writes e8 and the displacement, little-endian, for a call
// forwards and a call backwards. The bytes are what an assembler gives for `call` to a label that
// far from the end of the call.
//
test "encode_call_relative32 encodes the displacement" {
    try expectEqualSlices(
        u8,
        "\xe8\x10\x00\x00\x00",
        &encoder.encode_call_relative32(16),
    );
    try expectEqualSlices(
        u8,
        "\xe8\xfb\xff\xff\xff",
        &encoder.encode_call_relative32(-5),
    );
}

//
// Checks ret is c3.
//
test "ret is c3" {
    try expectEqualSlices(u8, "\xc3", &encoder.ret);
}

//
// Checks __encode_rex_w sets the R bit for a reg register numbered 8 or above and the B bit for
// an rm register numbered 8 or above, from the prefixes an assembler gives for `mov rbx, rsp`,
// `mov r12, rax` and `mov rcx, r12`.
//
test "__encode_rex_w sets bit 3 of each register number" {
    try std.testing.expectEqual(0x48, encoder.__encode_rex_w(.rsp, .rbx));
    try std.testing.expectEqual(0x49, encoder.__encode_rex_w(.rax, .r12));
    try std.testing.expectEqual(0x4c, encoder.__encode_rex_w(.r12, .rcx));
    try std.testing.expectEqual(0x4d, encoder.__encode_rex_w(.r9, .r8));
}

//
// Checks the three rsp forms of the 0x83 group with the immediates the code uses and one more
// each.
//
test "encode_and_rsp_immediate8, encode_sub_rsp_immediate8 and encode_add_rsp_immediate8" {
    // and rsp, -16
    try expectEqualSlices(u8, "\x48\x83\xe4\xf0", &encoder.encode_and_rsp_immediate8(-16));
    // and rsp, -32
    try expectEqualSlices(u8, "\x48\x83\xe4\xe0", &encoder.encode_and_rsp_immediate8(-32));
    // sub rsp, 32
    try expectEqualSlices(u8, "\x48\x83\xec\x20", &encoder.encode_sub_rsp_immediate8(32));
    // sub rsp, 48
    try expectEqualSlices(u8, "\x48\x83\xec\x30", &encoder.encode_sub_rsp_immediate8(48));
    // add rsp, 40
    try expectEqualSlices(u8, "\x48\x83\xc4\x28", &encoder.encode_add_rsp_immediate8(40));
    // add rsp, 8
    try expectEqualSlices(u8, "\x48\x83\xc4\x08", &encoder.encode_add_rsp_immediate8(8));
}

//
// Checks __encode_rsp_immediate8 puts the extension in the reg field and rsp in the rm field,
// with `cmp rsp, -1` (0x83 /7), which none of the wrappers make.
//
test "__encode_rsp_immediate8 encodes the extension" {
    // cmp rsp, -1
    try expectEqualSlices(u8, "\x48\x83\xfc\xff", &encoder.__encode_rsp_immediate8(7, -1));
}

//
// Checks `mov r64, r64` with no extended register, with one as the destination and with one as
// the source.
//
test "encode_mov_register64_register64 encodes both registers" {
    // mov rbx, rsp
    try expectEqualSlices(
        u8,
        "\x48\x89\xe3",
        &encoder.encode_mov_register64_register64(.rbx, .rsp),
    );
    // mov rsp, rbx
    try expectEqualSlices(
        u8,
        "\x48\x89\xdc",
        &encoder.encode_mov_register64_register64(.rsp, .rbx),
    );
    // mov r12, rax
    try expectEqualSlices(
        u8,
        "\x49\x89\xc4",
        &encoder.encode_mov_register64_register64(.r12, .rax),
    );
    // mov rcx, r12
    try expectEqualSlices(
        u8,
        "\x4c\x89\xe1",
        &encoder.encode_mov_register64_register64(.rcx, .r12),
    );
}

//
// Checks `mov r32, imm32` for r8d and r9d.
//
test "encode_mov_extended_register32_immediate32 encodes each register" {
    // mov r8d, 300
    try expectEqualSlices(
        u8,
        "\x41\xb8\x2c\x01\x00\x00",
        &encoder.encode_mov_extended_register32_immediate32(.r8, 300),
    );
    // mov r9d, 0xffffffff
    try expectEqualSlices(
        u8,
        "\x41\xb9\xff\xff\xff\xff",
        &encoder.encode_mov_extended_register32_immediate32(.r9, 0xffffffff),
    );
}

//
// Checks `lea r64, [rip + disp32]` with a forward and a backward displacement, and with an
// extended register.
//
test "encode_lea_register64_rip_relative32 encodes the register and the displacement" {
    // lea rsi, [rip + 0x100]
    try expectEqualSlices(
        u8,
        "\x48\x8d\x35\x00\x01\x00\x00",
        &encoder.encode_lea_register64_rip_relative32(.rsi, 0x100),
    );
    // lea rdx, [rip - 0x30]
    try expectEqualSlices(
        u8,
        "\x48\x8d\x15\xd0\xff\xff\xff",
        &encoder.encode_lea_register64_rip_relative32(.rdx, -0x30),
    );
    // lea r12, [rip + 0x12345678]
    try expectEqualSlices(
        u8,
        "\x4c\x8d\x25\x78\x56\x34\x12",
        &encoder.encode_lea_register64_rip_relative32(.r12, 0x12345678),
    );
}

//
// Checks `lea r64, [rsp + disp8]` with an extended register and a positive displacement, and with
// rax and a negative one.
//
test "encode_lea_register64_rsp_relative8 encodes the register and the displacement" {
    // lea r9, [rsp + 40]
    try expectEqualSlices(
        u8,
        "\x4c\x8d\x4c\x24\x28",
        &encoder.encode_lea_register64_rsp_relative8(.r9, 40),
    );
    // lea rax, [rsp - 8]
    try expectEqualSlices(
        u8,
        "\x48\x8d\x44\x24\xf8",
        &encoder.encode_lea_register64_rsp_relative8(.rax, -8),
    );
}

//
// Checks `mov qword [rsp + disp8], 0` with a positive and a negative displacement.
//
test "encode_mov_qword_rsp_relative8_zero encodes the displacement" {
    // mov qword ptr [rsp + 32], 0
    try expectEqualSlices(
        u8,
        "\x48\xc7\x44\x24\x20\x00\x00\x00\x00",
        &encoder.encode_mov_qword_rsp_relative8_zero(32),
    );
    // mov qword ptr [rsp - 8], 0
    try expectEqualSlices(
        u8,
        "\x48\xc7\x44\x24\xf8\x00\x00\x00\x00",
        &encoder.encode_mov_qword_rsp_relative8_zero(-8),
    );
}

//
// Checks `mov r32, dword [rsp + disp8]` with two registers and a positive and a negative
// displacement.
//
test "encode_mov_register32_rsp_relative8 encodes the register and the displacement" {
    // mov ecx, dword ptr [rsp + 40]
    try expectEqualSlices(
        u8,
        "\x8b\x4c\x24\x28",
        &encoder.encode_mov_register32_rsp_relative8(.rcx, 40),
    );
    // mov eax, dword ptr [rsp - 8]
    try expectEqualSlices(
        u8,
        "\x8b\x44\x24\xf8",
        &encoder.encode_mov_register32_rsp_relative8(.rax, -8),
    );
}

//
// Checks the `test eax, eax` bytes.
//
test "test_eax_eax is 85 c0" {
    try expectEqualSlices(u8, "\x85\xc0", &encoder.test_eax_eax);
}

//
// Checks `cmp r32, imm32` with a positive and a negative immediate. Both are outside -128 to 127,
// so the assembler picks the same 0x81 form.
//
test "encode_cmp_register32_immediate32 encodes the register and the immediate" {
    // cmp ecx, 300
    try expectEqualSlices(
        u8,
        "\x81\xf9\x2c\x01\x00\x00",
        &encoder.encode_cmp_register32_immediate32(.rcx, 300),
    );
    // cmp edx, -300
    try expectEqualSlices(
        u8,
        "\x81\xfa\xd4\xfe\xff\xff",
        &encoder.encode_cmp_register32_immediate32(.rdx, -300),
    );
}

//
// Checks `call qword [rip + disp32]` with a forward and a backward displacement.
//
test "encode_call_rip_relative32 encodes the displacement" {
    // call qword ptr [rip + 0x2000]
    try expectEqualSlices(
        u8,
        "\xff\x15\x00\x20\x00\x00",
        &encoder.encode_call_rip_relative32(0x2000),
    );
    // call qword ptr [rip - 0x10]
    try expectEqualSlices(
        u8,
        "\xff\x15\xf0\xff\xff\xff",
        &encoder.encode_call_rip_relative32(-0x10),
    );
}

//
// Checks `je rel32` with a backward and a forward displacement: the bytes an assembler gives for
// `je` to a label that far from the end of the je.
//
test "encode_je_relative32 encodes the displacement" {
    // je -0x189
    try expectEqualSlices(u8, "\x0f\x84\x77\xfe\xff\xff", &encoder.encode_je_relative32(-0x189));
    // je +0x171
    try expectEqualSlices(u8, "\x0f\x84\x71\x01\x00\x00", &encoder.encode_je_relative32(0x171));
}

//
// Checks the `push rbp`, `leave`, `or qword [rsp], 0` and `dec rax` bytes.
//
test "push_rbp, leave, probe_rsp and dec_rax are the assembler's bytes" {
    // push rbp
    try expectEqualSlices(u8, "\x55", &encoder.push_rbp);
    // leave
    try expectEqualSlices(u8, "\xc9", &encoder.leave);
    // or qword ptr [rsp], 0
    try expectEqualSlices(u8, "\x48\x83\x0c\x24\x00", &encoder.probe_rsp);
    // dec rax
    try expectEqualSlices(u8, "\x48\xff\xc8", &encoder.dec_rax);
}

//
// Checks `sub rsp, imm32` with a page and a larger frame.
//
test "encode_sub_rsp_immediate32 encodes the immediate" {
    // sub rsp, 0x1000
    try expectEqualSlices(
        u8,
        "\x48\x81\xec\x00\x10\x00\x00",
        &encoder.encode_sub_rsp_immediate32(0x1000),
    );
    // sub rsp, 0x12340
    try expectEqualSlices(
        u8,
        "\x48\x81\xec\x40\x23\x01\x00",
        &encoder.encode_sub_rsp_immediate32(0x12340),
    );
}

//
// Checks `jne rel8` with the backward displacement of the stack probe loop and a forward one.
//
test "encode_jne_relative8 encodes the displacement" {
    // jne -17
    try expectEqualSlices(u8, "\x75\xef", &encoder.encode_jne_relative8(-17));
    // jne +0x7f
    try expectEqualSlices(u8, "\x75\x7f", &encoder.encode_jne_relative8(0x7f));
}

//
// Checks `jmp rel32` with a forward and a backward displacement.
//
test "encode_jmp_relative32 encodes the displacement" {
    // jmp +0x12345678
    try expectEqualSlices(u8, "\xe9\x78\x56\x34\x12", &encoder.encode_jmp_relative32(0x12345678));
    // jmp -5
    try expectEqualSlices(u8, "\xe9\xfb\xff\xff\xff", &encoder.encode_jmp_relative32(-5));
}

//
// Checks the shared disp8 memory operand encoder with a low and an extended register.
//
test "__encode_memory_displacement8 places the registers and the displacement" {
    // mov rax, qword ptr [rbp - 8]
    try expectEqualSlices(
        u8,
        "\x48\x8b\x45\xf8",
        &encoder.__encode_memory_displacement8(0x8b, .rax, .rbp, -8),
    );
    // lea rdx, [r11 + 100]
    try expectEqualSlices(
        u8,
        "\x49\x8d\x53\x64",
        &encoder.__encode_memory_displacement8(0x8d, .rdx, .r11, 100),
    );
}

//
// Checks the shared disp32 memory operand encoder with a low and an extended register.
//
test "__encode_memory_displacement32 places the registers and the displacement" {
    // mov rdi, qword ptr [rbp - 0x1000]
    try expectEqualSlices(
        u8,
        "\x48\x8b\xbd\x00\xf0\xff\xff",
        &encoder.__encode_memory_displacement32(0x8b, .rdi, .rbp, -0x1000),
    );
    // mov qword ptr [r11 + 256], r9
    try expectEqualSlices(
        u8,
        "\x4d\x89\x8b\x00\x01\x00\x00",
        &encoder.__encode_memory_displacement32(0x89, .r9, .r11, 256),
    );
}

//
// Checks `mov r64, [base + disp8]` with the lowest displacement, an extended register and a zero
// displacement, which the assembler writes in this form when asked with {disp8}.
//
test "encode_load64_displacement8 encodes each operand" {
    // mov r9, qword ptr [rbp - 128]
    try expectEqualSlices(
        u8,
        "\x4c\x8b\x4d\x80",
        &encoder.encode_load64_displacement8(.r9, .rbp, -128),
    );
    // {disp8} mov rax, qword ptr [rax]
    try expectEqualSlices(
        u8,
        "\x48\x8b\x40\x00",
        &encoder.encode_load64_displacement8(.rax, .rax, 0),
    );
}

//
// Checks `mov r64, [base + disp32]` with a negative and the largest displacement.
//
test "encode_load64_displacement32 encodes each operand" {
    // mov rdi, qword ptr [rbp - 4096]
    try expectEqualSlices(
        u8,
        "\x48\x8b\xbd\x00\xf0\xff\xff",
        &encoder.encode_load64_displacement32(.rdi, .rbp, -4096),
    );
    // mov r11, qword ptr [r11 + 2147483647]
    try expectEqualSlices(
        u8,
        "\x4d\x8b\x9b\xff\xff\xff\x7f",
        &encoder.encode_load64_displacement32(.r11, .r11, 0x7fffffff),
    );
}

//
// Checks `mov [base + disp8], r64` with the frame pointer and a pointer in rax.
//
test "encode_store64_displacement8 encodes each operand" {
    // mov qword ptr [rbp - 16], rax
    try expectEqualSlices(
        u8,
        "\x48\x89\x45\xf0",
        &encoder.encode_store64_displacement8(.rbp, -16, .rax),
    );
    // mov qword ptr [rax + 8], rcx
    try expectEqualSlices(
        u8,
        "\x48\x89\x48\x08",
        &encoder.encode_store64_displacement8(.rax, 8, .rcx),
    );
}

//
// Checks `mov [base + disp32], r64` with an extended source and an extended base.
//
test "encode_store64_displacement32 encodes each operand" {
    // mov qword ptr [rbp - 8192], r8
    try expectEqualSlices(
        u8,
        "\x4c\x89\x85\x00\xe0\xff\xff",
        &encoder.encode_store64_displacement32(.rbp, -8192, .r8),
    );
    // mov qword ptr [r11 + 256], r9
    try expectEqualSlices(
        u8,
        "\x4d\x89\x8b\x00\x01\x00\x00",
        &encoder.encode_store64_displacement32(.r11, 256, .r9),
    );
}

//
// Checks `lea r64, [base + disp8]` with the frame pointer and an extended base.
//
test "encode_lea_displacement8 encodes each operand" {
    // lea rax, [rbp - 8]
    try expectEqualSlices(
        u8,
        "\x48\x8d\x45\xf8",
        &encoder.encode_lea_displacement8(.rax, .rbp, -8),
    );
    // lea rdx, [r11 + 100]
    try expectEqualSlices(
        u8,
        "\x49\x8d\x53\x64",
        &encoder.encode_lea_displacement8(.rdx, .r11, 100),
    );
}

//
// Checks `lea r64, [base + disp32]` with an extended destination.
//
test "encode_lea_displacement32 encodes each operand" {
    // lea r11, [rbp - 65536]
    try expectEqualSlices(
        u8,
        "\x4c\x8d\x9d\x00\x00\xff\xff",
        &encoder.encode_lea_displacement32(.r11, .rbp, -65536),
    );
}

//
// Checks the shared register-register encoder with the cmp and add opcodes.
//
test "__encode_register64_register64 places both registers" {
    // cmp rax, rcx
    try expectEqualSlices(
        u8,
        "\x48\x39\xc8",
        &encoder.__encode_register64_register64(0x39, .rax, .rcx),
    );
    // add r11, rdx
    try expectEqualSlices(
        u8,
        "\x49\x01\xd3",
        &encoder.__encode_register64_register64(0x01, .r11, .rdx),
    );
}

//
// Checks `cmp r64, r64` with low and extended registers.
//
test "encode_cmp_register64_register64 encodes both registers" {
    // cmp rax, rcx
    try expectEqualSlices(
        u8,
        "\x48\x39\xc8",
        &encoder.encode_cmp_register64_register64(.rax, .rcx),
    );
    // cmp r11, r9
    try expectEqualSlices(u8, "\x4d\x39\xcb", &encoder.encode_cmp_register64_register64(.r11, .r9));
}

//
// Checks `add r64, r64` with low and extended registers.
//
test "encode_add_register64_register64 encodes both registers" {
    // add rax, rcx
    try expectEqualSlices(
        u8,
        "\x48\x01\xc8",
        &encoder.encode_add_register64_register64(.rax, .rcx),
    );
    // add r11, rdx
    try expectEqualSlices(
        u8,
        "\x49\x01\xd3",
        &encoder.encode_add_register64_register64(.r11, .rdx),
    );
}

//
// Checks the memory and register-register forms with r12 as the register and r8 or r9 as the
// base, so REX.R and REX.B are each set on their own and together, against llvm-mc's bytes.
//
test "the memory and register-register forms set REX.R and REX.B" {
    // mov qword ptr [r9 + 8], r12
    try expectEqualSlices(
        u8,
        "\x4d\x89\x61\x08",
        &encoder.encode_store64_displacement8(.r9, 8, .r12),
    );
    // mov qword ptr [r8 - 128], rbx
    try expectEqualSlices(
        u8,
        "\x49\x89\x58\x80",
        &encoder.encode_store64_displacement8(.r8, -128, .rbx),
    );
    // lea r12, [r8 + 0x10000]
    try expectEqualSlices(
        u8,
        "\x4d\x8d\xa0\x00\x00\x01\x00",
        &encoder.encode_lea_displacement32(.r12, .r8, 0x10000),
    );
    // cmp r12, rsp
    try expectEqualSlices(
        u8,
        "\x49\x39\xe4",
        &encoder.encode_cmp_register64_register64(.r12, .rsp),
    );
    // add rsp, r12
    try expectEqualSlices(
        u8,
        "\x4c\x01\xe4",
        &encoder.encode_add_register64_register64(.rsp, .r12),
    );
}
