//
// Tests the aarch64 code writer: that each piece of code it appends has the size code_sizes gives
// and the bytes an assembler gives for the same instructions, written beside them. The assembler
// is LLVM's, through `zig cc -target aarch64-linux-none`, with every branch and adrp operand
// written as a number, the distance in bytes from that instruction, so the bytes hold no
// relocation. Each test appends its code at a chosen file offset, so every distance is a known
// number.
//

const std = @import("std");
const aarch64_code = @import("aarch64-code.zig");
const code_place = @import("code-place.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const CodePlace = code_place.CodePlace;

//
// A Linux place at the address where the ELF file loads, with no imports.
//
const linux_place: CodePlace = .{
    .operating_system = .linux,
    .base_address = 0x400000,
    .exit_address = 0,
    .write_address = 0,
    .get_std_handle_address = 0,
};

//
// A macOS place at the address where __TEXT starts, with exit and write in a __got eight pages
// after it.
//
const macos_place: CodePlace = .{
    .operating_system = .macos,
    .base_address = 0x100000000,
    .exit_address = 0x100008010,
    .write_address = 0x100008018,
    .get_std_handle_address = 0,
};

//
// The size of the buffer each test appends into, larger than the largest offset a test uses.
//
const buffer_size = 0x8000;

//
// Returns a list over `buffer` that has reached file offset `offset`, filled with zeros up to it,
// so the next append is at base_address plus `offset` as in a real file.
//
fn bytes_at_offset(buffer: []u8, offset: u32) std.ArrayList(u8) {
    var bytes: std.ArrayList(u8) = .initBuffer(buffer);
    bytes.appendNTimesAssumeCapacity(0, offset);
    return bytes;
}

//
// Checks the size of every piece on Linux and macOS against the instruction counts the
// sequences have, and that the function start and return are the same everywhere.
//
test "code_sizes gives the size of every piece on Linux and macOS" {
    try expectEqual(code_place.CodeSizes{
        .exit = 12,
        .entry = 4,
        .write = 40,
        .call = 4,
        .function_start = 4,
        .function_return = 8,
    }, aarch64_code.code_sizes(.linux));
    try expectEqual(code_place.CodeSizes{
        .exit = 16,
        .entry = 4,
        .write = 52,
        .call = 4,
        .function_start = 4,
        .function_return = 8,
    }, aarch64_code.code_sizes(.macos));
}

//
// Checks the function start saves x29 and x30 and the function return restores them and returns.
//
test "function_start and function_return push and pop the frame" {
    // stp x29, x30, [sp, #-16]!
    try expectEqualSlices(u8, "\xfd\x7b\xbf\xa9", aarch64_code.function_start);
    try expectEqualSlices(
        u8,
        // ldp x29, x30, [sp], #16
        "\xfd\x7b\xc1\xa8" ++
            // ret
            "\xc0\x03\x5f\xd6",
        aarch64_code.function_return,
    );
}

//
// Checks the Linux exit with the failure code and the largest exit code, appended one after the
// other, so the second starts where the first ended.
//
test "append_exit on Linux makes the exit_group system call" {
    const gpa = std.testing.allocator;
    const buffer = try gpa.alloc(u8, buffer_size);
    defer gpa.free(buffer);

    var bytes = bytes_at_offset(buffer, 0x78);
    aarch64_code.append_exit(&bytes, &linux_place, 1);
    aarch64_code.append_exit(&bytes, &linux_place, 255);
    try expectEqual(0x78 + 2 * aarch64_code.code_sizes(.linux).exit, bytes.items.len);
    try expectEqualSlices(
        u8,
        // movz x0, #1
        "\x20\x00\x80\xd2" ++
            // movz x8, #94
            "\xc8\x0b\x80\xd2" ++
            // svc #0
            "\x01\x00\x00\xd4" ++
            // movz x0, #255
            "\xe0\x1f\x80\xd2" ++
            // movz x8, #94
            "\xc8\x0b\x80\xd2" ++
            // svc #0
            "\x01\x00\x00\xd4",
        bytes.items[0x78..],
    );
}

//
// Checks the macOS exit calls exit through its __got entry. The code starts in the last word of a
// page, so its adrp is in the next page and the page displacement counts from the adrp, not from
// the start of the code.
//
test "append_exit on macOS calls exit through the __got" {
    const gpa = std.testing.allocator;
    const buffer = try gpa.alloc(u8, buffer_size);
    defer gpa.free(buffer);

    var bytes = bytes_at_offset(buffer, 0x3ffc);
    aarch64_code.append_exit(&bytes, &macos_place, 1);
    try expectEqual(0x3ffc + aarch64_code.code_sizes(.macos).exit, bytes.items.len);
    try expectEqualSlices(
        u8,
        // movz x0, #1
        "\x20\x00\x80\xd2" ++
            // adrp x16, #0x4000
            "\x30\x00\x00\x90" ++
            // ldr x16, [x16, #0x10]
            "\x10\x0a\x40\xf9" ++
            // blr x16
            "\x00\x02\x3f\xd6",
        bytes.items[0x3ffc..],
    );
}

//
// Checks the Linux and macOS entry code is one forward `bl` to the entry function.
//
test "append_entry on Linux and macOS calls the entry function" {
    const gpa = std.testing.allocator;
    const buffer = try gpa.alloc(u8, buffer_size);
    defer gpa.free(buffer);

    var linux_bytes = bytes_at_offset(buffer, 0x84);
    aarch64_code.append_entry(&linux_bytes, &linux_place, 0x401000);
    try expectEqual(0x84 + aarch64_code.code_sizes(.linux).entry, linux_bytes.items.len);
    // bl #0xf7c
    try expectEqualSlices(u8, "\xdf\x03\x00\x94", linux_bytes.items[0x84..]);

    var macos_bytes = bytes_at_offset(buffer, 0x400c);
    aarch64_code.append_entry(&macos_bytes, &macos_place, 0x100004100);
    try expectEqual(0x400c + aarch64_code.code_sizes(.macos).entry, macos_bytes.items.len);
    // bl #0xf4
    try expectEqualSlices(u8, "\x3d\x00\x00\x94", macos_bytes.items[0x400c..]);
}

//
// Checks a call backwards to an earlier function and a call forwards to a later one, on Linux and
// macOS, since a call is the same one instruction on both.
//
test "append_call branches backwards and forwards" {
    const gpa = std.testing.allocator;
    const buffer = try gpa.alloc(u8, buffer_size);
    defer gpa.free(buffer);

    const places = [2]*const CodePlace{
        &linux_place,
        &macos_place,
    };
    for (places) |place| {
        var bytes = bytes_at_offset(buffer, 0x2000);
        aarch64_code.append_call(&bytes, place, place.base_address + 0x100);
        aarch64_code.append_call(&bytes, place, place.base_address + 0x2100);
        try expectEqual(
            0x2000 + 2 * aarch64_code.code_sizes(place.operating_system).call,
            bytes.items.len,
        );
        try expectEqualSlices(
            u8,
            // bl #-0x1f00
            "\x40\xf8\xff\x97" ++
                // bl #0xfc
                "\x3f\x00\x00\x94",
            bytes.items[0x2000..],
        );
    }
}

//
// Checks two Linux write blocks one after the other. The first reaches a string four pages ahead
// with a count that needs both halves and jumps back to the failure code. The second reaches a
// string in the page before, with a count whose high half is zero, and jumps forwards, so both
// directions of adrp and b are covered.
//
test "append_write on Linux makes the write system call and checks the count" {
    const gpa = std.testing.allocator;
    const buffer = try gpa.alloc(u8, buffer_size);
    defer gpa.free(buffer);

    var bytes = bytes_at_offset(buffer, 0x1234);
    aarch64_code.append_write(&bytes, &linux_place, .{
        .string_address = 0x405678,
        .byte_count = 0x12345,
        .failure_address = 0x400078,
    });
    aarch64_code.append_write(&bytes, &linux_place, .{
        .string_address = 0x400ffc,
        .byte_count = 3,
        .failure_address = 0x500000,
    });
    try expectEqual(0x1234 + 2 * aarch64_code.code_sizes(.linux).write, bytes.items.len);
    try expectEqualSlices(
        u8,
        // movz x0, #1
        "\x20\x00\x80\xd2" ++
            // adrp x1, #0x4000
            "\x21\x00\x00\x90" ++
            // add x1, x1, #0x678
            "\x21\xe0\x19\x91" ++
            // movz x2, #0x2345
            "\xa2\x68\x84\xd2" ++
            // movk x2, #0x1, lsl #16
            "\x22\x00\xa0\xf2" ++
            // movz x8, #64
            "\x08\x08\x80\xd2" ++
            // svc #0
            "\x01\x00\x00\xd4" ++
            // cmp x0, x2
            "\x1f\x00\x02\xeb" ++
            // b.eq #8
            "\x40\x00\x00\x54" ++
            // b #-0x11e0
            "\x88\xfb\xff\x17" ++
            // movz x0, #1
            "\x20\x00\x80\xd2" ++
            // adrp x1, #-0x1000
            "\xe1\xff\xff\xf0" ++
            // add x1, x1, #0xffc
            "\x21\xf0\x3f\x91" ++
            // movz x2, #3
            "\x62\x00\x80\xd2" ++
            // movk x2, #0, lsl #16
            "\x02\x00\xa0\xf2" ++
            // movz x8, #64
            "\x08\x08\x80\xd2" ++
            // svc #0
            "\x01\x00\x00\xd4" ++
            // cmp x0, x2
            "\x1f\x00\x02\xeb" ++
            // b.eq #8
            "\x40\x00\x00\x54" ++
            // b #0xfed80
            "\x60\xfb\x03\x14",
        bytes.items[0x1234..],
    );
}

//
// Checks the macOS write block calls write through its __got entry and compares the result with
// the count loaded again into x9. The block starts in one page and its second adrp is in the next,
// so each adrp's page displacement counts from its own address.
//
test "append_write on macOS calls write through the __got and checks the count" {
    const gpa = std.testing.allocator;
    const buffer = try gpa.alloc(u8, buffer_size);
    defer gpa.free(buffer);

    var bytes = bytes_at_offset(buffer, 0x5ff0);
    aarch64_code.append_write(&bytes, &macos_place, .{
        .string_address = 0x100007abc,
        .byte_count = 0x10002,
        .failure_address = 0x100000400,
    });
    try expectEqual(0x5ff0 + aarch64_code.code_sizes(.macos).write, bytes.items.len);
    try expectEqualSlices(
        u8,
        // movz x0, #1
        "\x20\x00\x80\xd2" ++
            // adrp x1, #0x2000
            "\x01\x00\x00\xd0" ++
            // add x1, x1, #0xabc
            "\x21\xf0\x2a\x91" ++
            // movz x2, #2
            "\x42\x00\x80\xd2" ++
            // movk x2, #1, lsl #16
            "\x22\x00\xa0\xf2" ++
            // adrp x16, #0x2000
            "\x10\x00\x00\xd0" ++
            // ldr x16, [x16, #0x18]
            "\x10\x0e\x40\xf9" ++
            // blr x16
            "\x00\x02\x3f\xd6" ++
            // movz x9, #2
            "\x49\x00\x80\xd2" ++
            // movk x9, #1, lsl #16
            "\x29\x00\xa0\xf2" ++
            // cmp x0, x9
            "\x1f\x00\x09\xeb" ++
            // b.eq #8
            "\x40\x00\x00\x54" ++
            // b #-0x5c20
            "\xf8\xe8\xff\x17",
        bytes.items[0x5ff0..],
    );
}

//
// Checks the address of the next instruction is the base address plus the file offset reached.
//
test "__append_address adds the file offset to the base address" {
    const gpa = std.testing.allocator;
    const buffer = try gpa.alloc(u8, buffer_size);
    defer gpa.free(buffer);

    const empty_bytes = bytes_at_offset(buffer, 0);
    try expectEqual(0x400000, aarch64_code.__append_address(&empty_bytes, &linux_place));
    const bytes = bytes_at_offset(buffer, 0x1234);
    try expectEqual(0x100001234, aarch64_code.__append_address(&bytes, &macos_place));
}

//
// Checks branch displacements to the instruction itself, backwards and forwards, and up to the
// ends of the 128 MiB reach of `b`, from a list whose base is far from zero.
//
test "__append_branch_displacement counts bytes from the next instruction" {
    const gpa = std.testing.allocator;
    const buffer = try gpa.alloc(u8, buffer_size);
    defer gpa.free(buffer);

    const bytes = bytes_at_offset(buffer, 0x4000);
    const address = macos_place.base_address + 0x4000;
    try expectEqual(0, aarch64_code.__append_branch_displacement(&bytes, &macos_place, address));
    try expectEqual(
        -0x4000,
        aarch64_code.__append_branch_displacement(&bytes, &macos_place, address - 0x4000),
    );
    try expectEqual(
        0x7fffffc,
        aarch64_code.__append_branch_displacement(&bytes, &macos_place, address + 0x7fffffc),
    );
    try expectEqual(
        -0x8000000,
        aarch64_code.__append_branch_displacement(&bytes, &macos_place, address - 0x8000000),
    );
}

//
// Checks page displacements count whole pages between the page of the next instruction and the
// page of the target, so a target one byte away across a page boundary is one page away and a
// target 4095 bytes away in the same page is zero pages away.
//
test "__append_page_displacement counts pages from the page of the next instruction" {
    const gpa = std.testing.allocator;
    const buffer = try gpa.alloc(u8, buffer_size);
    defer gpa.free(buffer);

    const last_word_bytes = bytes_at_offset(buffer, 0xffc);
    try expectEqual(
        1,
        aarch64_code.__append_page_displacement(&last_word_bytes, &linux_place, 0x401000),
    );
    try expectEqual(
        0,
        aarch64_code.__append_page_displacement(&last_word_bytes, &linux_place, 0x400000),
    );
    try expectEqual(
        -0x3ff,
        aarch64_code.__append_page_displacement(&last_word_bytes, &linux_place, 0x1000),
    );
    try expectEqual(
        0xfffff,
        aarch64_code.__append_page_displacement(&last_word_bytes, &linux_place, 0x1003ff000),
    );
}
