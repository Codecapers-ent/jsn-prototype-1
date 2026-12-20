//
// Tests startup-stub.zig: the instructions and fixups of the stub on every target.
//

const std = @import("std");
const startup_stub = @import("startup-stub.zig");

const testing = std.testing;
const Stub = startup_stub.Stub;

//
// Returns the stub's code.
//
fn code_of(stub: *const Stub) []const u8 {
    return stub.code[0..stub.length];
}

test "encode_stub calls the runtime from Linux on x86_64 with the initial stack" {
    const stub = startup_stub.encode_stub(.x86_64_linux);
    try testing.expectEqualSlices(u8, &.{
        0x49, 0x89, 0xE0, // mov r8, rsp
        0x31, 0xED, // xor ebp, ebp
        0x48, 0x83, 0xE4, 0xF0, // and rsp, -16
        0xBF, 0x00, 0x00, 0x00, 0x00, // mov edi, 0
        0x31, 0xF6, // xor esi, esi
        0x48, 0x8D, 0x15, 0x00, 0x00, 0x00, 0x00, // lea rdx, [rip]
        0x48, 0x8D, 0x0D, 0x00, 0x00, 0x00, 0x00, // lea rcx, [rip]
        0x45, 0x31, 0xC9, // xor r9d, r9d
        0xE8, 0x00, 0x00, 0x00, 0x00, // call
        0x0F, 0x0B, // ud2
    }, code_of(&stub));
    try testing.expectEqual(@as(u32, 3), stub.fixup_count);
    try testing.expectEqual(@as(u32, 19), stub.fixups[0].offset);
    try testing.expectEqual(startup_stub.StubTarget.runtime_base, stub.fixups[0].target);
    try testing.expectEqual(@as(u32, 26), stub.fixups[1].offset);
    try testing.expectEqual(startup_stub.StubTarget.program_info, stub.fixups[1].target);
    try testing.expectEqual(@as(u32, 34), stub.fixups[2].offset);
    try testing.expectEqual(startup_stub.StubTarget.runtime_start, stub.fixups[2].target);
}

test "encode_stub passes the __got on macOS and copies the import tables on Windows" {
    const macos = startup_stub.encode_stub(.x86_64_macos);
    // and rsp, -16, then dyld's argument and environment tables move from rsi and rdx to
    // the fifth and sixth argument registers before rdi, rsi and rdx are overwritten.
    try testing.expectEqualSlices(u8, &.{ 0x48, 0x83, 0xE4, 0xF0 }, code_of(&macos)[0..4]);
    try testing.expectEqualSlices(u8, &.{ 0x49, 0x89, 0xF0 }, code_of(&macos)[4..7]);
    try testing.expectEqualSlices(u8, &.{ 0x49, 0x89, 0xD1 }, code_of(&macos)[7..10]);
    try testing.expectEqualSlices(u8, &.{ 0xBF, 0x01, 0x00, 0x00, 0x00 }, code_of(&macos)[10..15]);
    try testing.expectEqual(@as(u32, 43), macos.length);
    try testing.expectEqual(startup_stub.StubTarget.imports_table, macos.fixups[0].target);
    try testing.expectEqual(@as(u32, 4), macos.fixup_count);

    const windows = startup_stub.encode_stub(.x86_64_windows);
    const code = code_of(&windows);
    try testing.expectEqualSlices(u8, &.{ 0x48, 0x8D, 0x3D }, code[4..7]);
    try testing.expectEqualSlices(u8, &.{ 0xB9, 0x0E, 0x00, 0x00, 0x00 }, code[18..23]);
    try testing.expectEqualSlices(u8, &.{ 0xF3, 0x48, 0xA5 }, code[23..26]);
    try testing.expectEqual(@as(u32, 17), windows.fixup_count);
    try testing.expectEqual(startup_stub.StubTarget.imports_table, windows.fixups[0].target);
    try testing.expectEqual(
        startup_stub.StubTarget{ .import_library = 1 },
        windows.fixups[2].target,
    );
    try testing.expectEqualSlices(u8, &.{ 0xBF, 0x02, 0x00, 0x00, 0x00 }, code[191..196]);
    // Zero as the fifth and sixth arguments, after the four lea and mov instructions.
    try testing.expectEqualSlices(u8, &.{ 0x45, 0x31, 0xC0 }, code[217..220]);
    try testing.expectEqualSlices(u8, &.{ 0x45, 0x31, 0xC9 }, code[220..223]);
    try testing.expectEqual(@as(u32, 230), windows.length);
}

test "encode_stub calls the runtime with adrp and add on aarch64" {
    const linux = startup_stub.encode_stub(.aarch64_linux);
    try testing.expectEqual(@as(u32, 12 * 4), linux.length);
    try testing.expectEqualSlices(u8, &.{ 0x1D, 0x00, 0x80, 0xD2 }, code_of(&linux)[0..4]);
    // add x4, sp, #0 keeps the initial stack address as the fifth argument; movz x5, #0
    // passes zero as the sixth.
    try testing.expectEqualSlices(u8, &.{ 0xE4, 0x03, 0x00, 0x91 }, code_of(&linux)[8..12]);
    try testing.expectEqualSlices(u8, &.{ 0x05, 0x00, 0x80, 0xD2 }, code_of(&linux)[12..16]);
    try testing.expectEqualSlices(u8, &.{ 0x00, 0x00, 0x20, 0xD4 }, code_of(&linux)[44..48]);
    try testing.expectEqual(@as(u32, 5), linux.fixup_count);
    try testing.expectEqual(@as(u32, 24), linux.fixups[0].offset);
    try testing.expectEqual(@as(u32, 40), linux.fixups[4].offset);

    const macos = startup_stub.encode_stub(.aarch64_macos);
    try testing.expectEqual(@as(u32, 11 * 4), macos.length);
    // mov x4, x1 and mov x5, x2 move dyld's argument and environment tables to the fifth
    // and sixth argument registers before x0 is overwritten with the system number.
    try testing.expectEqualSlices(u8, &.{ 0xE4, 0x03, 0x01, 0xAA }, code_of(&macos)[0..4]);
    try testing.expectEqualSlices(u8, &.{ 0xE5, 0x03, 0x02, 0xAA }, code_of(&macos)[4..8]);
    try testing.expectEqualSlices(u8, &.{ 0x20, 0x00, 0x80, 0xD2 }, code_of(&macos)[8..12]);
    try testing.expectEqual(@as(u32, 7), macos.fixup_count);
    try testing.expectEqual(startup_stub.StubTarget.imports_table, macos.fixups[0].target);
}

//
// Checks that the x86_64 encoder writes the macOS stub with no `xor ebp, ebp` and no copy of the
// import tables, by calling it directly on an empty stub and reading its first instructions.
//
test "__encode_stub_x86_64 starts the macOS stub with the stack alignment" {
    var stub: Stub = .{};
    startup_stub.__encode_stub_x86_64(&stub, .macos, 1, false);
    try testing.expectEqualSlices(u8, &.{ 0x48, 0x83, 0xE4, 0xF0 }, code_of(&stub)[0..4]);
    try testing.expectEqualSlices(u8, &.{ 0x0F, 0x0B }, code_of(&stub)[stub.length - 2 ..]);
    try testing.expectEqual(@as(u32, 4), stub.fixup_count);
}

//
// Checks that the aarch64 encoder writes the Linux stub's zero frame pointer and link register
// and passes no import table, by calling it directly and reading the first instructions.
//
test "__encode_stub_aarch64 clears the frame registers on Linux" {
    var stub: Stub = .{};
    startup_stub.__encode_stub_aarch64(&stub, .linux, 0, false);
    try testing.expectEqualSlices(u8, &.{ 0x1D, 0x00, 0x80, 0xD2 }, code_of(&stub)[0..4]);
    try testing.expectEqualSlices(u8, &.{ 0x1E, 0x00, 0x80, 0xD2 }, code_of(&stub)[4..8]);
    try testing.expectEqualSlices(u8, &.{ 0xE4, 0x03, 0x00, 0x91 }, code_of(&stub)[8..12]);
    try testing.expectEqualSlices(u8, &.{ 0x01, 0x00, 0x80, 0xD2 }, code_of(&stub)[20..24]);
    try testing.expectEqual(@as(u32, 5), stub.fixup_count);
}

//
// Checks that `lea` appends a RIP-relative load with a fixup on its 32-bit displacement, three
// bytes into the instruction.
//
test "__encode_stub_lea appends a lea with its fixup" {
    var stub: Stub = .{};
    startup_stub.__encode_stub_append(&stub, &.{0x90});
    startup_stub.__encode_stub_lea(&stub, .rdx, .runtime_base);
    try testing.expectEqualSlices(
        u8,
        &.{ 0x90, 0x48, 0x8D, 0x15, 0x00, 0x00, 0x00, 0x00 },
        code_of(&stub),
    );
    try testing.expectEqual(@as(u32, 1), stub.fixup_count);
    try testing.expectEqual(@as(u32, 4), stub.fixups[0].offset);
    try testing.expectEqual(.x86_64_pc_relative_32, stub.fixups[0].kind);
    try testing.expectEqual(startup_stub.StubTarget.runtime_base, stub.fixups[0].target);
}

//
// Checks that an address appends `adrp` and `add` with a page fixup on the first and a page
// offset fixup on the second, both for the same target.
//
test "__encode_stub_address appends adrp and add with two fixups" {
    var stub: Stub = .{};
    startup_stub.__encode_stub_address(&stub, .x1, .program_info);
    try testing.expectEqualSlices(
        u8,
        &.{ 0x01, 0x00, 0x00, 0x90, 0x21, 0x00, 0x00, 0x91 },
        code_of(&stub),
    );
    try testing.expectEqual(@as(u32, 2), stub.fixup_count);
    try testing.expectEqual(@as(u32, 0), stub.fixups[0].offset);
    try testing.expectEqual(.aarch64_page_21, stub.fixups[0].kind);
    try testing.expectEqual(@as(u32, 4), stub.fixups[1].offset);
    try testing.expectEqual(.aarch64_page_offset_12, stub.fixups[1].kind);
    try testing.expectEqual(startup_stub.StubTarget.program_info, stub.fixups[1].target);
}

//
// Checks that appending copies the bytes after those already there and grows the length.
//
test "__encode_stub_append copies bytes to the end of the code" {
    var stub: Stub = .{};
    startup_stub.__encode_stub_append(&stub, &.{ 0x01, 0x02 });
    startup_stub.__encode_stub_append(&stub, &.{0x03});
    try testing.expectEqual(@as(u32, 3), stub.length);
    try testing.expectEqualSlices(u8, &.{ 0x01, 0x02, 0x03 }, code_of(&stub));
}

//
// Checks that a fixup is stored in order with its offset, kind and target.
//
test "__encode_stub_fixup records fixups in order" {
    var stub: Stub = .{};
    startup_stub.__encode_stub_fixup(&stub, 5, .aarch64_branch_26, .runtime_start);
    startup_stub.__encode_stub_fixup(&stub, 9, .x86_64_pc_relative_32, .{ .import_library = 2 });
    try testing.expectEqual(@as(u32, 2), stub.fixup_count);
    try testing.expectEqual(@as(u32, 5), stub.fixups[0].offset);
    try testing.expectEqual(.aarch64_branch_26, stub.fixups[0].kind);
    try testing.expectEqual(startup_stub.StubTarget.runtime_start, stub.fixups[0].target);
    try testing.expectEqual(
        startup_stub.StubTarget{ .import_library = 2 },
        stub.fixups[1].target,
    );
}
