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
