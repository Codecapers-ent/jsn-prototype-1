//
// Tests the x86_64 code writer: that each piece of code has the size code_sizes gives for its
// operating system, and the exact bytes an assembler gives for the same instructions, written
// beside them. Each test appends its code at file offset 0x100 of a place laid out like this, so
// the assembler works out every displacement from labels at the same offsets:
//
//   0x20   Windows import address table entries for ExitProcess, GetStdHandle and WriteFile.
//   0x40   The failure code, behind every write block.
//   0x80   A function behind the code.
//   0x100  The code under test.
//   0x300  A function and a string ahead of the code.
//   0x400  The macOS __got entries for exit and write.
//
// So the Windows imports are behind the code and the macOS imports ahead of it, which tests both
// directions of every displacement.
//

const std = @import("std");
const code = @import("x86-64-code.zig");
const code_place = @import("code-place.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const CodePlace = code_place.CodePlace;

//
// The file offset each test appends its code at.
//
const code_offset = 0x100;

//
// A Linux place at the address the ELF file loads at, with no imports.
//
const linux_place: CodePlace = .{
    .operating_system = .linux,
    .base_address = 0x400000,
    .exit_address = 0,
    .write_address = 0,
    .get_std_handle_address = 0,
};

//
// A macOS place at the address __TEXT loads at, with the __got entries ahead of the code.
//
const macos_place: CodePlace = .{
    .operating_system = .macos,
    .base_address = 0x100000000,
    .exit_address = 0x100000000 + 0x400,
    .write_address = 0x100000000 + 0x408,
    .get_std_handle_address = 0,
};

//
// A Windows place at the image base, with the import address table behind the code.
//
const windows_place: CodePlace = .{
    .operating_system = .windows,
    .base_address = 0x140000000,
    .exit_address = 0x140000000 + 0x20,
    .write_address = 0x140000000 + 0x30,
    .get_std_handle_address = 0x140000000 + 0x28,
};

//
// Returns an empty list over `buffer` filled up to code_offset, so the code a test appends lands
// at the offset its expected bytes were assembled at.
//
fn bytes_at_code_offset(buffer: *[0x200]u8) std.ArrayList(u8) {
    var bytes: std.ArrayList(u8) = .initBuffer(buffer);
    bytes.appendNTimesAssumeCapacity(0, code_offset);
    return bytes;
}

//
// Returns the write block every write test appends: 300 bytes from the string at 0x300, with the
// failure code at 0x40. The count is outside -128 to 127, so the assembler picks the same
// 32-bit immediate forms of `cmp` as the code writer.
//
fn write_sequence_example(place: *const CodePlace) code_place.WriteSequence {
    return .{
        .string_address = place.base_address + 0x300,
        .byte_count = 300,
        .failure_address = place.base_address + 0x40,
    };
}

//
// Checks code_sizes against the sizes of the sequences the assembler gives below, and that every
// operating system shares the function start, the return and the call.
//
test "code_sizes gives the size of each piece of code" {
    try expectEqual(code_place.CodeSizes{
        .exit = 12,
        .entry = 5,
        .write = 39,
        .call = 5,
        .function_start = 0,
        .function_return = 1,
    }, code.code_sizes(.linux));
    try expectEqual(code_place.CodeSizes{
        .exit = 15,
        .entry = 5,
        .write = 45,
        .call = 5,
        .function_start = 0,
        .function_return = 1,
    }, code.code_sizes(.macos));
    try expectEqual(code_place.CodeSizes{
        .exit = 19,
        .entry = 27,
        .write = 74,
        .call = 5,
        .function_start = 0,
        .function_return = 1,
    }, code.code_sizes(.windows));
}

//
// Checks a function block starts with no code and ends with `ret`.
//
test "function_start is empty and function_return is ret" {
    try expectEqualSlices(u8, "", code.function_start);
    // ret
    try expectEqualSlices(u8, "\xc3", code.function_return);
}

//
// Checks __relative_displacement counts from the end of the instruction, at the address the file
// offset maps to, for a target behind and a target ahead, and for the furthest targets an i32
// reaches.
//
test "__relative_displacement counts from the end of the instruction" {
    var buffer: [0x200]u8 = undefined;
    const bytes = bytes_at_code_offset(&buffer);

    //
    // A 6-byte instruction at 0x100 ends at 0x106.
    //
    try expectEqual(-0xc6, code.__relative_displacement(&bytes, &macos_place, 6, 0x100000040));
    try expectEqual(0x2fa, code.__relative_displacement(&bytes, &macos_place, 6, 0x100000400));
    try expectEqual(0x1f9, code.__relative_displacement(&bytes, &linux_place, 7, 0x400300));
    try expectEqual(
        std.math.maxInt(i32),
        code.__relative_displacement(&bytes, &linux_place, 5, 0x400105 + std.math.maxInt(i32)),
    );
    try expectEqual(
        std.math.minInt(i32),
        code.__relative_displacement(
            &bytes,
            &windows_place,
            5,
            0x140000105 - (1 << 31),
        ),
    );
}

//
// Checks the Linux exit code makes the exit_group system call with the exit code.
//
test "append_exit writes the Linux exit code" {
    var buffer: [0x200]u8 = undefined;
    var bytes = bytes_at_code_offset(&buffer);
    code.append_exit(&bytes, &linux_place, 1);

    const expected =
        // mov eax, 231 / mov edi, 1 / syscall
        "\xb8\xe7\x00\x00\x00" ++ "\xbf\x01\x00\x00\x00" ++ "\x0f\x05";
    try expectEqualSlices(u8, expected, bytes.items[code_offset..]);
    try expectEqual(code.code_sizes(.linux).exit, bytes.items.len - code_offset);
}

//
// Checks the macOS exit code aligns the stack and calls exit through its __got entry ahead of the
// code.
//
test "append_exit writes the macOS exit code" {
    var buffer: [0x200]u8 = undefined;
    var bytes = bytes_at_code_offset(&buffer);
    code.append_exit(&bytes, &macos_place, 0);

    const expected =
        // and rsp, -16 / mov edi, 0
        "\x48\x83\xe4\xf0" ++ "\xbf\x00\x00\x00\x00" ++
        // call qword ptr [rip + 0x2f1], the __got entry of exit at 0x400
        "\xff\x15\xf1\x02\x00\x00";
    try expectEqualSlices(u8, expected, bytes.items[code_offset..]);
    try expectEqual(code.code_sizes(.macos).exit, bytes.items.len - code_offset);
}

//
// Checks the Windows exit code aligns the stack, reserves the shadow space and calls ExitProcess
// through its import address table entry behind the code.
//
test "append_exit writes the Windows exit code" {
    var buffer: [0x200]u8 = undefined;
    var bytes = bytes_at_code_offset(&buffer);
    code.append_exit(&bytes, &windows_place, 1);

    const expected =
        // and rsp, -16 / sub rsp, 32 / mov ecx, 1
        "\x48\x83\xe4\xf0" ++ "\x48\x83\xec\x20" ++ "\xb9\x01\x00\x00\x00" ++
        // call qword ptr [rip - 0xf3], the ExitProcess entry at 0x20
        "\xff\x15\x0d\xff\xff\xff";
    try expectEqualSlices(u8, expected, bytes.items[code_offset..]);
    try expectEqual(code.code_sizes(.windows).exit, bytes.items.len - code_offset);
}

//
// Checks the Linux and macOS entry code is one call to the entry function.
//
test "append_entry writes a call on Linux and macOS" {
    for ([2]*const CodePlace{
        &linux_place,
        &macos_place,
    }) |place| {
        var buffer: [0x200]u8 = undefined;
        var bytes = bytes_at_code_offset(&buffer);
        code.append_entry(&bytes, place, place.base_address + 0x300);

        // call forward_function, at 0x300
        try expectEqualSlices(u8, "\xe8\xfb\x01\x00\x00", bytes.items[code_offset..]);
        try expectEqual(
            code.code_sizes(place.operating_system).entry,
            bytes.items.len - code_offset,
        );
    }
}

//
// Checks the Windows entry code gets the standard output handle into r12 before it calls the
// entry function.
//
test "append_entry writes the Windows entry code" {
    var buffer: [0x200]u8 = undefined;
    var bytes = bytes_at_code_offset(&buffer);
    code.append_entry(&bytes, &windows_place, windows_place.base_address + 0x300);

    const expected =
        // sub rsp, 40 / mov ecx, -11
        "\x48\x83\xec\x28" ++ "\xb9\xf5\xff\xff\xff" ++
        // call qword ptr [rip - 0xe7], the GetStdHandle entry at 0x28
        "\xff\x15\x19\xff\xff\xff" ++
        // mov r12, rax / add rsp, 40 / call forward_function, at 0x300
        "\x49\x89\xc4" ++ "\x48\x83\xc4\x28" ++ "\xe8\xe5\x01\x00\x00";
    try expectEqualSlices(u8, expected, bytes.items[code_offset..]);
    try expectEqual(code.code_sizes(.windows).entry, bytes.items.len - code_offset);
}

//
// Checks a call behind and a call ahead on every operating system, which write the same bytes
// because the call counts from its own address.
//
test "append_call writes the displacement to the function" {
    for ([3]*const CodePlace{
        &linux_place,
        &macos_place,
        &windows_place,
    }) |place| {
        var buffer: [0x200]u8 = undefined;
        var bytes = bytes_at_code_offset(&buffer);
        code.append_call(&bytes, place, place.base_address + 0x80);
        try expectEqual(
            code.code_sizes(place.operating_system).call,
            bytes.items.len - code_offset,
        );
        code.append_call(&bytes, place, place.base_address + 0x300);

        const expected =
            // call backward_function, at 0x80 / call forward_function, at 0x300
            "\xe8\x7b\xff\xff\xff" ++ "\xe8\xf6\x01\x00\x00";
        try expectEqualSlices(u8, expected, bytes.items[code_offset..]);
    }
}

//
// Checks the Linux write block makes the write system call and jumps back to the failure code
// unless it wrote every byte.
//
test "append_write writes the Linux write block" {
    var buffer: [0x200]u8 = undefined;
    var bytes = bytes_at_code_offset(&buffer);
    code.append_write(&bytes, &linux_place, write_sequence_example(&linux_place));

    const expected =
        // mov eax, 1 / mov edi, 1 / movabs rsi, 0x400300 / mov edx, 300 / syscall
        "\xb8\x01\x00\x00\x00" ++ "\xbf\x01\x00\x00\x00" ++
        "\x48\xbe\x00\x03\x40\x00\x00\x00\x00\x00" ++ "\xba\x2c\x01\x00\x00" ++ "\x0f\x05" ++
        // cmp rax, 300 / jne failure, at 0x40
        "\x48\x3d\x2c\x01\x00\x00" ++ "\x0f\x85\x19\xff\xff\xff";
    try expectEqualSlices(u8, expected, bytes.items[code_offset..]);
    try expectEqual(code.code_sizes(.linux).write, bytes.items.len - code_offset);
}

//
// Checks the macOS write block calls write through its __got entry with the stack aligned, puts
// the stack pointer back and jumps to the failure code unless it wrote every byte.
//
test "append_write writes the macOS write block" {
    var buffer: [0x200]u8 = undefined;
    var bytes = bytes_at_code_offset(&buffer);
    code.append_write(&bytes, &macos_place, write_sequence_example(&macos_place));

    const expected =
        // mov rbx, rsp / and rsp, -16 / mov edi, 1
        "\x48\x89\xe3" ++ "\x48\x83\xe4\xf0" ++ "\xbf\x01\x00\x00\x00" ++
        // lea rsi, [rip + 0x1ed], the string at 0x300 / mov edx, 300
        "\x48\x8d\x35\xed\x01\x00\x00" ++ "\xba\x2c\x01\x00\x00" ++
        // call qword ptr [rip + 0x2ea], the __got entry of write at 0x408 / mov rsp, rbx
        "\xff\x15\xea\x02\x00\x00" ++ "\x48\x89\xdc" ++
        // cmp rax, 300 / jne failure, at 0x40
        "\x48\x3d\x2c\x01\x00\x00" ++ "\x0f\x85\x13\xff\xff\xff";
    try expectEqualSlices(u8, expected, bytes.items[code_offset..]);
    try expectEqual(code.code_sizes(.macos).write, bytes.items.len - code_offset);
}

//
// Checks the Windows write block calls WriteFile through its import address table entry with the
// handle from r12, then jumps to the failure code when it returned 0 or wrote fewer bytes.
//
test "append_write writes the Windows write block" {
    var buffer: [0x200]u8 = undefined;
    var bytes = bytes_at_code_offset(&buffer);
    code.append_write(&bytes, &windows_place, write_sequence_example(&windows_place));

    const expected =
        // mov rbx, rsp / and rsp, -16 / sub rsp, 48 / mov rcx, r12
        "\x48\x89\xe3" ++ "\x48\x83\xe4\xf0" ++ "\x48\x83\xec\x30" ++ "\x4c\x89\xe1" ++
        // lea rdx, [rip + 0x1eb], the string at 0x300 / mov r8d, 300
        "\x48\x8d\x15\xeb\x01\x00\x00" ++ "\x41\xb8\x2c\x01\x00\x00" ++
        // lea r9, [rsp + 40] / mov qword ptr [rsp + 32], 0
        "\x4c\x8d\x4c\x24\x28" ++ "\x48\xc7\x44\x24\x20\x00\x00\x00\x00" ++
        // call qword ptr [rip - 0xff], the WriteFile entry at 0x30
        "\xff\x15\x01\xff\xff\xff" ++
        // mov ecx, dword ptr [rsp + 40] / mov rsp, rbx / test eax, eax
        "\x8b\x4c\x24\x28" ++ "\x48\x89\xdc" ++ "\x85\xc0" ++
        // je failure, at 0x40 / cmp ecx, 300 / jne failure, at 0x40
        "\x0f\x84\x02\xff\xff\xff" ++ "\x81\xf9\x2c\x01\x00\x00" ++ "\x0f\x85\xf6\xfe\xff\xff";
    try expectEqualSlices(u8, expected, bytes.items[code_offset..]);
    try expectEqual(code.code_sizes(.windows).write, bytes.items.len - code_offset);
}

//
// Checks each operating system's write helper, called directly, writes the bytes append_write
// writes for it.
//
test "__append_write_linux, __append_write_macos and __append_write_windows" {
    const helpers = [3]*const fn (
        *std.ArrayList(u8),
        *const CodePlace,
        code_place.WriteSequence,
    ) void{
        code.__append_write_linux,
        code.__append_write_macos,
        code.__append_write_windows,
    };
    const places = [3]*const CodePlace{
        &linux_place,
        &macos_place,
        &windows_place,
    };
    for (helpers, places) |helper, place| {
        var helper_buffer: [0x200]u8 = undefined;
        var helper_bytes = bytes_at_code_offset(&helper_buffer);
        helper(&helper_bytes, place, write_sequence_example(place));

        var write_buffer: [0x200]u8 = undefined;
        var write_bytes = bytes_at_code_offset(&write_buffer);
        code.append_write(&write_bytes, place, write_sequence_example(place));
        try expectEqualSlices(u8, write_bytes.items, helper_bytes.items);
    }
}

//
// Checks the Linux code is byte for byte the code the Linux-only code generator wrote before
// there were other targets, with the expectations of its tests: an exit with code 7, two calls
// from file offset 4 to the code address 0x400078 and 0x100 past it, and a write of 14 bytes
// from 0x400100 whose failure address is the base address. Existing Linux executables stay the
// same.
//
test "the Linux code matches the code generator's earlier code" {
    var exit_buffer: [12]u8 = undefined;
    var exit_bytes: std.ArrayList(u8) = .initBuffer(&exit_buffer);
    code.append_exit(&exit_bytes, &linux_place, 7);
    // mov eax, 231 / mov edi, 7 / syscall
    try expectEqualSlices(u8, "\xb8\xe7\x00\x00\x00\xbf\x07\x00\x00\x00\x0f\x05", exit_bytes.items);

    var call_buffer: [4 + 2 * 5]u8 = undefined;
    var call_bytes: std.ArrayList(u8) = .initBuffer(&call_buffer);
    call_bytes.appendSliceAssumeCapacity("\x00\x00\x00\x00");
    code.append_call(&call_bytes, &linux_place, 0x400078 + 0x100);
    code.append_call(&call_bytes, &linux_place, 0x400078);
    try expectEqualSlices(
        u8,
        "\xe8\x6f\x01\x00\x00" ++ "\xe8\x6a\x00\x00\x00",
        call_bytes.items[4..],
    );

    var write_buffer: [4 + 39]u8 = undefined;
    var write_bytes: std.ArrayList(u8) = .initBuffer(&write_buffer);
    write_bytes.appendSliceAssumeCapacity("\x00\x00\x00\x00");
    code.append_write(&write_bytes, &linux_place, .{
        .string_address = 0x400100,
        .byte_count = 14,
        .failure_address = 0x400000,
    });
    const expected =
        // mov eax, 1 / mov edi, 1 / movabs rsi, 0x400100 / mov edx, 14 / syscall
        "\xb8\x01\x00\x00\x00" ++ "\xbf\x01\x00\x00\x00" ++
        "\x48\xbe\x00\x01\x40\x00\x00\x00\x00\x00" ++ "\xba\x0e\x00\x00\x00" ++ "\x0f\x05" ++
        // cmp rax, 14 / jne -43: the jne ends 4 + 39 bytes after the base address
        "\x48\x3d\x0e\x00\x00\x00" ++ "\x0f\x85\xd5\xff\xff\xff";
    try expectEqualSlices(u8, expected, write_bytes.items[4..]);
}
