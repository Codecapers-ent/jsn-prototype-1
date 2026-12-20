//
// Lists the library functions an executable imports for the runtime on macOS and on Windows, in
// the order of the imports table the startup code passes to jsn_runtime_start. The runtime
// reads each function's address at its index, so these lists follow src/runtime/platform.zig's
// macos_imports and windows_imports entry for entry, which main.test.zig checks.
//

const std = @import("std");

const assert = std.debug.assert;

//
// A library function: the library that defines it and its symbol name.
//
pub const ImportedFunction = struct {
    //
    // libSystem's install name on macOS, the DLL name on Windows.
    //
    library: []const u8,

    //
    // The symbol name the loader binds, without the leading underscore of a Mach-O symbol.
    //
    name: []const u8,
};

//
// A run of imports from one library, which a Windows executable lists in one import directory
// entry with its own import address table.
//
pub const ImportLibrary = struct {
    //
    // The library's file name.
    //
    name: []const u8,

    //
    // The index of its first function in the imports table.
    //
    first: u32,

    //
    // How many functions follow from it.
    //
    count: u32,
};

//
// The functions a Linux executable imports from the C library when its program loads native
// libraries with node:ffi, in the order of the table the dynamic loader fills and the startup
// stub passes: src/runtime/platform.zig's linux_imports lists the same names for the runtime.
// A Linux executable whose program does not load native libraries imports nothing.
//
pub const linux_imports = [_][]const u8{ "dlopen", "dlsym", "dlclose", "dlerror" };

//
// The libraries such an executable needs: the C library, and libdl, which holds dlopen on
// versions of glibc before 2.34 and is an empty compatibility library on later ones.
//
pub const linux_libraries = [_][]const u8{ "libc.so.6", "libdl.so.2" };

//
// The install name of libSystem.
//
pub const libsystem_path = "/usr/lib/libSystem.B.dylib";

//
// The macOS imports table, in table order.
//
pub const macos_imports = [_]ImportedFunction{
    .{
        .library = libsystem_path,
        .name = "write",
    },
    .{
        .library = libsystem_path,
        .name = "mmap",
    },
    .{
        .library = libsystem_path,
        .name = "munmap",
    },
    .{
        .library = libsystem_path,
        .name = "mprotect",
    },
    .{
        .library = libsystem_path,
        .name = "exit",
    },
    .{
        .library = libsystem_path,
        .name = "clock_gettime",
    },
    .{
        .library = libsystem_path,
        .name = "nanosleep",
    },
    .{
        .library = libsystem_path,
        .name = "getentropy",
    },
    .{
        .library = libsystem_path,
        .name = "localtime_r",
    },
    .{
        .library = libsystem_path,
        .name = "getcwd",
    },
    .{
        .library = libsystem_path,
        .name = "getpid",
    },    .{
        .library = libsystem_path,
        .name = "getenv",
    },
    .{
        .library = libsystem_path,
        .name = "gethostname",
    },
    .{
        .library = libsystem_path,
        .name = "uname",
    },
    .{
        .library = libsystem_path,
        .name = "sysctlbyname",
    },
    .{
        .library = libsystem_path,
        .name = "getloadavg",
    },
    .{
        .library = libsystem_path,
        .name = "getuid",
    },
    .{
        .library = libsystem_path,
        .name = "getgid",
    },
    .{
        .library = libsystem_path,
        .name = "getpwuid",
    },
    .{
        .library = libsystem_path,
        .name = "getpriority",
    },
    .{
        .library = libsystem_path,
        .name = "setpriority",
    },
    .{
        .library = libsystem_path,
        .name = "__error",
    },
    .{
        .library = libsystem_path,
        .name = "getifaddrs",
    },
    .{
        .library = libsystem_path,
        .name = "freeifaddrs",
    },
    .{
        .library = libsystem_path,
        .name = "mach_host_self",
    },
    .{
        .library = libsystem_path,
        .name = "mach_task_self",
    },
    .{
        .library = libsystem_path,
        .name = "host_statistics64",
    },
    .{
        .library = libsystem_path,
        .name = "host_processor_info",
    },
    .{
        .library = libsystem_path,
        .name = "vm_deallocate",
    },
    .{
        .library = libsystem_path,
        .name = "read",
    },
    .{
        .library = libsystem_path,
        .name = "getppid",
    },
    .{
        .library = libsystem_path,
        .name = "geteuid",
    },
    .{
        .library = libsystem_path,
        .name = "getegid",
    },
    .{
        .library = libsystem_path,
        .name = "setuid",
    },
    .{
        .library = libsystem_path,
        .name = "seteuid",
    },
    .{
        .library = libsystem_path,
        .name = "setgid",
    },
    .{
        .library = libsystem_path,
        .name = "setegid",
    },
    .{
        .library = libsystem_path,
        .name = "chdir",
    },
    .{
        .library = libsystem_path,
        .name = "umask",
    },
    .{
        .library = libsystem_path,
        .name = "kill",
    },
    .{
        .library = libsystem_path,
        .name = "getrusage",
    },
    .{
        .library = libsystem_path,
        .name = "isatty",
    },
    .{
        .library = libsystem_path,
        .name = "setenv",
    },
    .{
        .library = libsystem_path,
        .name = "unsetenv",
    },
    .{
        .library = libsystem_path,
        .name = "_NSGetExecutablePath",
    },
    .{
        .library = libsystem_path,
        .name = "_NSGetEnviron",
    },
    .{
        .library = libsystem_path,
        .name = "realpath",
    },
    .{
        .library = libsystem_path,
        .name = "sigaction",
    },
    .{
        .library = libsystem_path,
        .name = "open",
    },
    .{
        .library = libsystem_path,
        .name = "close",
    },
    .{
        .library = libsystem_path,
        .name = "pread",
    },
    .{
        .library = libsystem_path,
        .name = "pwrite",
    },
    .{
        .library = libsystem_path,
        .name = "stat$INODE64",
    },
    .{
        .library = libsystem_path,
        .name = "lstat$INODE64",
    },
    .{
        .library = libsystem_path,
        .name = "fstat$INODE64",
    },
    .{
        .library = libsystem_path,
        .name = "access",
    },
    .{
        .library = libsystem_path,
        .name = "mkdir",
    },
    .{
        .library = libsystem_path,
        .name = "rmdir",
    },
    .{
        .library = libsystem_path,
        .name = "unlink",
    },
    .{
        .library = libsystem_path,
        .name = "rename",
    },
    .{
        .library = libsystem_path,
        .name = "link",
    },
    .{
        .library = libsystem_path,
        .name = "symlink",
    },
    .{
        .library = libsystem_path,
        .name = "readlink",
    },
    .{
        .library = libsystem_path,
        .name = "chmod",
    },
    .{
        .library = libsystem_path,
        .name = "fchmod",
    },
    .{
        .library = libsystem_path,
        .name = "fchmodat",
    },
    .{
        .library = libsystem_path,
        .name = "chown",
    },
    .{
        .library = libsystem_path,
        .name = "fchown",
    },
    .{
        .library = libsystem_path,
        .name = "lchown",
    },
    .{
        .library = libsystem_path,
        .name = "truncate",
    },
    .{
        .library = libsystem_path,
        .name = "ftruncate",
    },
    .{
        .library = libsystem_path,
        .name = "utimensat",
    },
    .{
        .library = libsystem_path,
        .name = "futimens",
    },
    .{
        .library = libsystem_path,
        .name = "fsync",
    },
    .{
        .library = libsystem_path,
        .name = "fdatasync",
    },
    .{
        .library = libsystem_path,
        .name = "fdopendir$INODE64",
    },
    .{
        .library = libsystem_path,
        .name = "readdir$INODE64",
    },
    .{
        .library = libsystem_path,
        .name = "closedir",
    },
    .{
        .library = libsystem_path,
        .name = "statfs$INODE64",
    },    .{
        .library = libsystem_path,
        .name = "stat",
    },
    .{
        .library = libsystem_path,
        .name = "lstat",
    },
    .{
        .library = libsystem_path,
        .name = "fstat",
    },
    .{
        .library = libsystem_path,
        .name = "fdopendir",
    },
    .{
        .library = libsystem_path,
        .name = "readdir",
    },
    .{
        .library = libsystem_path,
        .name = "statfs",
    },
    .{
        .library = libsystem_path,
        .name = "ioctl",
    },
    .{
        .library = libsystem_path,
        .name = "tcgetattr",
    },
    .{
        .library = libsystem_path,
        .name = "tcsetattr",
    },
    .{
        .library = libsystem_path,
        .name = "socket",
    },
    .{
        .library = libsystem_path,
        .name = "sendto",
    },
    .{
        .library = libsystem_path,
        .name = "recvfrom",
    },
    .{
        .library = libsystem_path,
        .name = "poll",
    },
    .{
        .library = libsystem_path,
        .name = "fork",
    },
    .{
        .library = libsystem_path,
        .name = "execve",
    },
    .{
        .library = libsystem_path,
        .name = "pipe",
    },
    .{
        .library = libsystem_path,
        .name = "dup2",
    },
    .{
        .library = libsystem_path,
        .name = "fcntl",
    },
    .{
        .library = libsystem_path,
        .name = "setsid",
    },
    .{
        .library = libsystem_path,
        .name = "waitpid",
    },
    .{
        .library = libsystem_path,
        .name = "_exit",
    },
    .{
        .library = libsystem_path,
        .name = "socketpair",
    },
    .{
        .library = libsystem_path,
        .name = "sigprocmask",
    },
    .{
        .library = libsystem_path,
        .name = "bind",
    },
    .{
        .library = libsystem_path,
        .name = "listen",
    },
    .{
        .library = libsystem_path,
        .name = "accept",
    },
    .{
        .library = libsystem_path,
        .name = "connect",
    },
    .{
        .library = libsystem_path,
        .name = "setsockopt",
    },
    .{
        .library = libsystem_path,
        .name = "getsockopt",
    },
    .{
        .library = libsystem_path,
        .name = "shutdown",
    },
    .{
        .library = libsystem_path,
        .name = "recv",
    },
    .{
        .library = libsystem_path,
        .name = "send",
    },
    .{
        .library = libsystem_path,
        .name = "getsockname",
    },
    .{
        .library = libsystem_path,
        .name = "getpeername",
    },
    .{
        .library = libsystem_path,
        .name = "getaddrinfo",
    },
    .{
        .library = libsystem_path,
        .name = "freeaddrinfo",
    },
    .{
        .library = libsystem_path,
        .name = "if_nametoindex",
    },
    .{
        .library = libsystem_path,
        .name = "getgroups",
    },
    .{
        .library = libsystem_path,
        .name = "setgroups",
    },
    .{
        .library = libsystem_path,
        .name = "initgroups",
    },
    .{
        .library = libsystem_path,
        .name = "getpwnam",
    },
    .{
        .library = libsystem_path,
        .name = "getgrnam",
    },
    .{
        .library = libsystem_path,
        .name = "dlopen",
    },
    .{
        .library = libsystem_path,
        .name = "dlsym",
    },
    .{
        .library = libsystem_path,
        .name = "dlclose",
    },
    .{
        .library = libsystem_path,
        .name = "dlerror",
    },
    .{
        .library = libsystem_path,
        .name = "pthread_threadid_np",
    },
};

//
// The Windows imports table, in table order.
//
pub const windows_imports = [_]ImportedFunction{
    .{
        .library = "kernel32.dll",
        .name = "GetStdHandle",
    },
    .{
        .library = "kernel32.dll",
        .name = "WriteFile",
    },
    .{
        .library = "kernel32.dll",
        .name = "VirtualAlloc",
    },
    .{
        .library = "kernel32.dll",
        .name = "VirtualFree",
    },
    .{
        .library = "kernel32.dll",
        .name = "VirtualProtect",
    },
    .{
        .library = "kernel32.dll",
        .name = "ExitProcess",
    },
    .{
        .library = "kernel32.dll",
        .name = "QueryPerformanceCounter",
    },
    .{
        .library = "kernel32.dll",
        .name = "QueryPerformanceFrequency",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetSystemTimePreciseAsFileTime",
    },
    .{
        .library = "kernel32.dll",
        .name = "Sleep",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetTimeZoneInformation",
    },
    .{
        .library = "kernel32.dll",
        .name = "SystemTimeToTzSpecificLocalTime",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetCurrentDirectoryW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetCurrentProcessId",
    },
    .{
        .library = "bcryptprimitives.dll",
        .name = "ProcessPrng",
    },    .{
        .library = "kernel32.dll",
        .name = "GetEnvironmentVariableW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetComputerNameExW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GlobalMemoryStatusEx",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetTickCount64",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetSystemInfo",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetActiveProcessorCount",
    },
    .{
        .library = "kernel32.dll",
        .name = "OpenProcess",
    },
    .{
        .library = "kernel32.dll",
        .name = "CloseHandle",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetCurrentProcess",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetPriorityClass",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetPriorityClass",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetLastError",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetCommandLineW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetEnvironmentStringsW",
    },
    .{
        .library = "kernel32.dll",
        .name = "FreeEnvironmentStringsW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetModuleFileNameW",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetEnvironmentVariableW",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetCurrentDirectoryW",
    },
    .{
        .library = "kernel32.dll",
        .name = "TerminateProcess",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetProcessTimes",
    },
    .{
        .library = "kernel32.dll",
        .name = "K32GetProcessMemoryInfo",
    },
    .{
        .library = "kernel32.dll",
        .name = "ReadFile",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetConsoleMode",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetConsoleCtrlHandler",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetExitCodeProcess",
    },
    .{
        .library = "advapi32.dll",
        .name = "GetUserNameW",
    },
    .{
        .library = "advapi32.dll",
        .name = "RegGetValueW",
    },
    .{
        .library = "ntdll.dll",
        .name = "RtlGetVersion",
    },
    .{
        .library = "ntdll.dll",
        .name = "NtQuerySystemInformation",
    },
    .{
        .library = "ntdll.dll",
        .name = "NtQueryInformationProcess",
    },
    .{
        .library = "iphlpapi.dll",
        .name = "GetAdaptersAddresses",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateFileW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetFileInformationByHandle",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetFileInformationByHandleEx",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetFileAttributesW",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateDirectoryW",
    },
    .{
        .library = "kernel32.dll",
        .name = "RemoveDirectoryW",
    },
    .{
        .library = "kernel32.dll",
        .name = "DeleteFileW",
    },
    .{
        .library = "kernel32.dll",
        .name = "MoveFileExW",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateHardLinkW",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateSymbolicLinkW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetFinalPathNameByHandleW",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetFileAttributesW",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetFileTime",
    },
    .{
        .library = "kernel32.dll",
        .name = "FlushFileBuffers",
    },
    .{
        .library = "kernel32.dll",
        .name = "FindFirstFileW",
    },
    .{
        .library = "kernel32.dll",
        .name = "FindNextFileW",
    },
    .{
        .library = "kernel32.dll",
        .name = "FindClose",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetDiskFreeSpaceExW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetDiskFreeSpaceW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetFileType",
    },
    .{
        .library = "kernel32.dll",
        .name = "DeviceIoControl",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetFileInformationByHandle",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetConsoleScreenBufferInfo",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetConsoleMode",
    },
    .{
        .library = "ws2_32.dll",
        .name = "WSAStartup",
    },
    .{
        .library = "ws2_32.dll",
        .name = "socket",
    },
    .{
        .library = "ws2_32.dll",
        .name = "sendto",
    },
    .{
        .library = "ws2_32.dll",
        .name = "recvfrom",
    },
    .{
        .library = "ws2_32.dll",
        .name = "closesocket",
    },
    .{
        .library = "ws2_32.dll",
        .name = "select",
    },
    .{
        .library = "ws2_32.dll",
        .name = "WSAGetLastError",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateProcessW",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreatePipe",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetHandleInformation",
    },
    .{
        .library = "kernel32.dll",
        .name = "WaitForSingleObject",
    },
    .{
        .library = "kernel32.dll",
        .name = "DuplicateHandle",
    },
    .{
        .library = "kernel32.dll",
        .name = "SetNamedPipeHandleState",
    },
    .{
        .library = "ws2_32.dll",
        .name = "WSASocketW",
    },
    .{
        .library = "ws2_32.dll",
        .name = "bind",
    },
    .{
        .library = "ws2_32.dll",
        .name = "listen",
    },
    .{
        .library = "ws2_32.dll",
        .name = "accept",
    },
    .{
        .library = "ws2_32.dll",
        .name = "connect",
    },
    .{
        .library = "ws2_32.dll",
        .name = "setsockopt",
    },
    .{
        .library = "ws2_32.dll",
        .name = "getsockopt",
    },
    .{
        .library = "ws2_32.dll",
        .name = "shutdown",
    },
    .{
        .library = "ws2_32.dll",
        .name = "recv",
    },
    .{
        .library = "ws2_32.dll",
        .name = "send",
    },
    .{
        .library = "ws2_32.dll",
        .name = "getsockname",
    },
    .{
        .library = "ws2_32.dll",
        .name = "getpeername",
    },
    .{
        .library = "ws2_32.dll",
        .name = "WSAPoll",
    },
    .{
        .library = "ws2_32.dll",
        .name = "ioctlsocket",
    },
    .{
        .library = "ws2_32.dll",
        .name = "WSAIoctl",
    },
    .{
        .library = "ws2_32.dll",
        .name = "GetAddrInfoW",
    },
    .{
        .library = "ws2_32.dll",
        .name = "FreeAddrInfoW",
    },
    .{
        .library = "ws2_32.dll",
        .name = "GetNameInfoW",
    },
    .{
        .library = "iphlpapi.dll",
        .name = "if_nametoindex",
    },
    .{
        .library = "kernel32.dll",
        .name = "CreateNamedPipeW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetStartupInfoW",
    },
    .{
        .library = "kernel32.dll",
        .name = "LoadLibraryExW",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetProcAddress",
    },
    .{
        .library = "kernel32.dll",
        .name = "FreeLibrary",
    },
    .{
        .library = "kernel32.dll",
        .name = "GetCurrentThreadId",
    },
    .{
        .library = "kernel32.dll",
        .name = "FormatMessageA",
    },
    .{
        .library = "kernel32.dll",
        .name = "LocalFree",
    },
};

//
// The Windows imports grouped by library, in table order.
//
pub const windows_libraries = group_libraries(&windows_imports);

//
// Returns the runs of `imports` that share a library, in order. A library that comes back after
// another one starts a new run.
//
pub fn group_libraries(comptime imports: []const ImportedFunction) []const ImportLibrary {
    comptime {
        assert(imports.len > 0);
        var libraries: []const ImportLibrary = &.{};
        var first: u32 = 0;
        for (imports, 0..) |function, index| {
            const is_last = index + 1 == imports.len;
            if (is_last or !std.mem.eql(u8, imports[index + 1].library, function.library)) {
                libraries = libraries ++ [_]ImportLibrary{.{
                    .name = function.library,
                    .first = first,
                    .count = index + 1 - first,
                }};
                first = index + 1;
            }
        }
        const result = libraries[0..libraries.len].*;
        return &result;
    }
}

comptime {
    assert(windows_libraries.len == 12);
    assert(windows_libraries[11].first + windows_libraries[11].count == windows_imports.len);
}

test {
    _ = @import("os-imports.test.zig");
}
