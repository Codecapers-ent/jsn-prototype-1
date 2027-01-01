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
// Checks the imports the process operations and the DNS exchange need are in the
// tables, in the runs of their libraries: the macOS process functions sit before the
// file functions, the socket functions dns_exchange needs end the macOS table, and the
// Windows kernel32 functions added for the command line and environment sit in the
// second kernel32 run. The file functions added after the iphlpapi.dll entry form a
// third kernel32 run, the ws2_32.dll socket functions a run after it and the
// child process kernel32 functions a fourth kernel32 run after that, then the
// ws2_32.dll socket functions node:net needs, the Windows table ends with
// if_nametoindex, which Windows exports from iphlpapi.dll, then a fifth kernel32 run with
// CreateNamedPipeW and GetStartupInfoW for the two-way IPC pipe, so the libraries are
// twelve runs, and the macOS table ends with the group and user database functions
// process.setgroups and process.initgroups need, after if_nametoindex.
//
test "process, dns, child process and net imports are in the tables" {
    try testing.expectEqual(@as(usize, 13), os_imports.windows_libraries.len);
    const macos = os_imports.macos_imports;
    try testing.expectEqualStrings("statfs$INODE64", macos[78].name);
    try testing.expectEqualStrings("statfs", macos[84].name);
    try testing.expectEqualStrings("ioctl", macos[85].name);
    try testing.expectEqualStrings("tcgetattr", macos[86].name);
    try testing.expectEqualStrings("tcsetattr", macos[87].name);
    try testing.expectEqualStrings("socket", macos[88].name);
    try testing.expectEqualStrings("sendto", macos[89].name);
    try testing.expectEqualStrings("recvfrom", macos[90].name);
    try testing.expectEqualStrings("poll", macos[91].name);
    try testing.expectEqualStrings("fork", macos[92].name);
    try testing.expectEqualStrings("execve", macos[93].name);
    try testing.expectEqualStrings("sigprocmask", macos[101].name);
    try testing.expectEqualStrings("bind", macos[102].name);
    try testing.expectEqualStrings("getaddrinfo", macos[113].name);
    try testing.expectEqualStrings("if_nametoindex", macos[115].name);
    try testing.expectEqualStrings("getgroups", macos[116].name);
    try testing.expectEqualStrings("getgrnam", macos[120].name);
    try testing.expectEqualStrings("host_statistics", macos[26].name);
    try testing.expectEqualStrings("getrlimit", macos[121].name);
    try testing.expectEqualStrings("select", macos[macos.len - 1].name);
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
        windows[67].name,
    );
    try testing.expectEqualStrings(
        "GetConsoleScreenBufferInfo",
        windows[68].name,
    );
    try testing.expectEqualStrings("SetConsoleMode", windows[69].name);
    try testing.expectEqualStrings("WSAStartup", windows[70].name);
    try testing.expectEqualStrings("ws2_32.dll", windows[70].library);
    try testing.expectEqualStrings("socket", windows[71].name);
    try testing.expectEqualStrings("sendto", windows[72].name);
    try testing.expectEqualStrings("recvfrom", windows[73].name);
    try testing.expectEqualStrings("closesocket", windows[74].name);
    try testing.expectEqualStrings("select", windows[75].name);
    try testing.expectEqualStrings("WSAGetLastError", windows[76].name);
    try testing.expectEqualStrings("ws2_32.dll", windows[76].library);
    try testing.expectEqualStrings("CreateProcessW", windows[77].name);
    try testing.expectEqualStrings("CreatePipe", windows[78].name);
    try testing.expectEqualStrings("SetNamedPipeHandleState", windows[82].name);
    try testing.expectEqualStrings("CreateThread", windows[83].name);
    try testing.expectEqualStrings("CancelSynchronousIo", windows[84].name);
    try testing.expectEqualStrings("WSASocketW", windows[85].name);
    try testing.expectEqualStrings("ws2_32.dll", windows[85].library);
    try testing.expectEqualStrings("GetAddrInfoW", windows[100].name);
    try testing.expectEqualStrings("if_nametoindex", windows[103].name);
    try testing.expectEqualStrings("iphlpapi.dll", windows[103].library);
    try testing.expectEqualStrings("CreateNamedPipeW", windows[104].name);
    try testing.expectEqualStrings("GetStartupInfoW", windows[105].name);
    try testing.expectEqualStrings("kernel32.dll", windows[105].library);
    try testing.expectEqualStrings("advapi32.dll", os_imports.windows_libraries[12].name);
    try testing.expectEqualStrings("RegCloseKey", windows[windows.len - 1].name);
    try testing.expectEqualStrings("kernel32.dll", os_imports.windows_libraries[11].name);
    try testing.expectEqualStrings("iphlpapi.dll", os_imports.windows_libraries[10].name);
    try testing.expectEqualStrings("ws2_32.dll", os_imports.windows_libraries[9].name);
    try testing.expectEqual(@as(u32, 85), os_imports.windows_libraries[9].first);
    try testing.expectEqual(@as(u32, 18), os_imports.windows_libraries[9].count);
    try testing.expectEqualStrings("ws2_32.dll", os_imports.windows_libraries[7].name);
    try testing.expectEqualStrings("kernel32.dll", os_imports.windows_libraries[8].name);
    try testing.expectEqual(@as(u32, 70), os_imports.windows_libraries[7].first);
    try testing.expectEqual(@as(u32, 7), os_imports.windows_libraries[7].count);
}
