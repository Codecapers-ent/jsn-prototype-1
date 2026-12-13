//
// Tests that code_place_is_valid accepts a place with exactly the imports of its operating system.
//

const std = @import("std");
const code_place = @import("code-place.zig");

const expectEqual = std.testing.expectEqual;

//
// Checks each operating system accepts its own imports and refuses a place with one too many or
// one too few.
//
test "code_place_is_valid checks the imports of each operating system" {
    const linux_place: code_place.CodePlace = .{
        .operating_system = .linux,
        .base_address = 0x400000,
        .exit_address = 0,
        .write_address = 0,
        .get_std_handle_address = 0,
    };
    try expectEqual(true, code_place.code_place_is_valid(&linux_place));

    var linux_with_import = linux_place;
    linux_with_import.write_address = 0x1000;
    try expectEqual(false, code_place.code_place_is_valid(&linux_with_import));

    const macos_place: code_place.CodePlace = .{
        .operating_system = .macos,
        .base_address = 0x100000000,
        .exit_address = 0x100004000,
        .write_address = 0x100004008,
        .get_std_handle_address = 0,
    };
    try expectEqual(true, code_place.code_place_is_valid(&macos_place));

    var macos_with_handle = macos_place;
    macos_with_handle.get_std_handle_address = 0x100004010;
    try expectEqual(false, code_place.code_place_is_valid(&macos_with_handle));

    var macos_without_exit = macos_place;
    macos_without_exit.exit_address = 0;
    try expectEqual(false, code_place.code_place_is_valid(&macos_without_exit));

    const windows_place: code_place.CodePlace = .{
        .operating_system = .windows,
        .base_address = 0x140000e00,
        .exit_address = 0x140002060,
        .write_address = 0x140002070,
        .get_std_handle_address = 0x140002068,
    };
    try expectEqual(true, code_place.code_place_is_valid(&windows_place));

    var windows_without_handle = windows_place;
    windows_without_handle.get_std_handle_address = 0;
    try expectEqual(false, code_place.code_place_is_valid(&windows_without_handle));
}
