//
// Tests os-imports.zig: the grouping of the Windows imports by library.
//

const std = @import("std");
const os_imports = @import("os-imports.zig");

const testing = std.testing;

test "group_libraries splits the imports into runs of one library" {
    const libraries = comptime os_imports.group_libraries(&.{
        .{
            .library = "a.dll",
            .name = "f",
        },
        .{
            .library = "a.dll",
            .name = "g",
        },
        .{
            .library = "b.dll",
            .name = "h",
        },
        .{
            .library = "a.dll",
            .name = "i",
        },
    });
    try testing.expectEqual(@as(usize, 3), libraries.len);
    try testing.expectEqualStrings("a.dll", libraries[0].name);
    try testing.expectEqual(@as(u32, 2), libraries[0].count);
    try testing.expectEqual(@as(u32, 2), libraries[1].first);
    try testing.expectEqual(@as(u32, 3), libraries[2].first);
    try testing.expectEqualStrings("kernel32.dll", os_imports.windows_libraries[0].name);
    try testing.expectEqualStrings("bcryptprimitives.dll", os_imports.windows_libraries[1].name);
}

//
// Checks the imports the process operations need are in the tables, in the runs of their
// libraries: the macOS process functions sit before the file functions the table ends
// with, and the Windows kernel32 functions added for the command line and environment
// sit in the second kernel32 run. The file functions added after the iphlpapi.dll entry
// form a third kernel32 run, so the libraries are seven runs.
//
test "process imports are in the tables" {
    try testing.expectEqual(@as(usize, 7), os_imports.windows_libraries.len);
    const macos = os_imports.macos_imports;
    try testing.expectEqualStrings("statfs$INODE64", macos[78].name);
    try testing.expectEqualStrings("statfs", macos[macos.len - 1].name);
    try testing.expectEqualStrings("stat", macos[79].name);
    try testing.expectEqualStrings("sigaction", macos[47].name);
    try testing.expectEqualStrings("_NSGetEnviron", macos[45].name);
    const windows = os_imports.windows_imports;
    try testing.expectEqualStrings("GetCommandLineW", windows[27].name);
    try testing.expectEqualStrings("kernel32.dll", windows[27].library);
    try testing.expectEqualStrings("GetExitCodeProcess", windows[39].name);
    try testing.expectEqualStrings("GetUserNameW", windows[40].name);
    try testing.expectEqualStrings("NtQueryInformationProcess", windows[44].name);
    try testing.expectEqualStrings("ntdll.dll", windows[44].library);
    try testing.expectEqualStrings("GetAdaptersAddresses", windows[45].name);
    try testing.expectEqualStrings("CreateFileW", windows[46].name);
    try testing.expectEqualStrings("kernel32.dll", windows[46].library);
    try testing.expectEqualStrings(
        "SetFileInformationByHandle",
        windows[windows.len - 1].name,
    );
}
