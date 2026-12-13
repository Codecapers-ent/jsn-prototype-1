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

test "encode_stub calls the runtime from Linux on x86_64 with no imports" {
    const stub = startup_stub.encode_stub(.x86_64_linux);
    try testing.expectEqualSlices(u8, &.{
        0x31, 0xED, // xor ebp, ebp
        0x48, 0x83, 0xE4, 0xF0, // and rsp, -16
        0xBF, 0x00, 0x00, 0x00, 0x00, // mov edi, 0
        0x31, 0xF6, // xor esi, esi
        0x48, 0x8D, 0x15, 0x00, 0x00, 0x00, 0x00, // lea rdx, [rip]
        0x48, 0x8D, 0x0D, 0x00, 0x00, 0x00, 0x00, // lea rcx, [rip]
        0xE8, 0x00, 0x00, 0x00, 0x00, // call
        0x0F, 0x0B, // ud2
    }, code_of(&stub));
    try testing.expectEqual(@as(u32, 3), stub.fixup_count);
    try testing.expectEqual(@as(u32, 16), stub.fixups[0].offset);
    try testing.expectEqual(startup_stub.StubTarget.runtime_base, stub.fixups[0].target);
    try testing.expectEqual(@as(u32, 23), stub.fixups[1].offset);
    try testing.expectEqual(startup_stub.StubTarget.program_info, stub.fixups[1].target);
    try testing.expectEqual(@as(u32, 28), stub.fixups[2].offset);
    try testing.expectEqual(startup_stub.StubTarget.runtime_start, stub.fixups[2].target);
}

test "encode_stub passes the __got on macOS and copies the import tables on Windows" {
    const macos = startup_stub.encode_stub(.x86_64_macos);
    try testing.expectEqualSlices(u8, &.{ 0xBF, 0x01, 0x00, 0x00, 0x00 }, code_of(&macos)[4..9]);
    try testing.expectEqual(startup_stub.StubTarget.imports_table, macos.fixups[0].target);
    try testing.expectEqual(@as(u32, 4), macos.fixup_count);

    const windows = startup_stub.encode_stub(.x86_64_windows);
    const code = code_of(&windows);
    try testing.expectEqualSlices(u8, &.{ 0x48, 0x8D, 0x3D }, code[4..7]);
    try testing.expectEqualSlices(u8, &.{ 0xB9, 0x0E, 0x00, 0x00, 0x00 }, code[18..23]);
    try testing.expectEqualSlices(u8, &.{ 0xF3, 0x48, 0xA5 }, code[23..26]);
    try testing.expectEqual(@as(u32, 7), windows.fixup_count);
    try testing.expectEqual(startup_stub.StubTarget.imports_table, windows.fixups[0].target);
    try testing.expectEqual(
        startup_stub.StubTarget{ .import_library = 1 },
        windows.fixups[2].target,
    );
    try testing.expectEqualSlices(u8, &.{ 0xBF, 0x02, 0x00, 0x00, 0x00 }, code[41..46]);
}

test "encode_stub calls the runtime with adrp and add on aarch64" {
    const linux = startup_stub.encode_stub(.aarch64_linux);
    try testing.expectEqual(@as(u32, 10 * 4), linux.length);
    try testing.expectEqualSlices(u8, &.{ 0x1D, 0x00, 0x80, 0xD2 }, code_of(&linux)[0..4]);
    try testing.expectEqualSlices(u8, &.{ 0x00, 0x00, 0x20, 0xD4 }, code_of(&linux)[36..40]);
    try testing.expectEqual(@as(u32, 5), linux.fixup_count);
    try testing.expectEqual(@as(u32, 16), linux.fixups[0].offset);
    try testing.expectEqual(@as(u32, 32), linux.fixups[4].offset);

    const macos = startup_stub.encode_stub(.aarch64_macos);
    try testing.expectEqual(@as(u32, 9 * 4), macos.length);
    try testing.expectEqualSlices(u8, &.{ 0x20, 0x00, 0x80, 0xD2 }, code_of(&macos)[0..4]);
    try testing.expectEqual(@as(u32, 7), macos.fixup_count);
    try testing.expectEqual(startup_stub.StubTarget.imports_table, macos.fixups[0].target);
}
