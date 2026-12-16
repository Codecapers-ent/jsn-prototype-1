//
// Gives the runtime its only access to the operating system: writing to standard output and
// standard error, mapping and protecting pages, the clocks, sleeping, random bytes, the local
// time zone and ending the process. Linux is reached by raw system calls in platform-linux.zig.
// macOS and Windows are reached through a table of library function addresses that the
// executable's startup code passes to jsn_runtime_start, because neither has a stable system call
// interface: the executable writers import exactly the functions named in macos_imports and
// windows_imports, in that order, and put their addresses in the table.
//
// The table on macOS lists libSystem functions, called with the C calling convention. The table on
// Windows lists kernel32.dll functions and ProcessPrng from bcryptprimitives.dll, called with the
// Microsoft x64 calling convention. Each entry is the 64-bit address the loader bound.
//

const std = @import("std");
const platform_linux = @import("platform-linux.zig");
const platform_macos = @import("platform-macos.zig");
const platform_windows = @import("platform-windows.zig");

const assert = std.debug.assert;

//
// The operating system the executable runs on, as the startup code passes it.
//
pub const Os = enum(u64) {
    linux = 0,
    macos = 1,
    windows = 2,
};

//
// The output streams console.log, console.error and the uncaught error report write to.
//
pub const Stream = enum(u32) {
    standard_output = 1,
    standard_error = 2,
};

//
// A library function the executable imports for the runtime: the library that defines it and
// its symbol name.
//
pub const ImportedFunction = struct {
    //
    // The library file: libSystem's install name on macOS, the DLL name on Windows.
    //
    library: []const u8,

    //
    // The symbol name the loader binds.
    //
    name: []const u8,
};

//
// The install name of libSystem, which every macOS program links.
//
pub const libsystem_path = "/usr/lib/libSystem.B.dylib";

//
// The indexes of the macOS imports table. The order is fixed: the executable writers emit the
// table in this order and the runtime reads each address at its index.
//
pub const macos_index = struct {
    pub const write: u32 = 0;
    pub const mmap: u32 = 1;
    pub const munmap: u32 = 2;
    pub const mprotect: u32 = 3;
    pub const exit: u32 = 4;
    pub const clock_gettime: u32 = 5;
    pub const nanosleep: u32 = 6;
    pub const getentropy: u32 = 7;
    pub const localtime_r: u32 = 8;
    pub const getcwd: u32 = 9;
    pub const getpid: u32 = 10;
};

//
// The functions of the macOS imports table, in table order.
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
    },
};

//
// The indexes of the Windows imports table. The order is fixed: the executable writers emit the
// import address table in this order and the runtime reads each address at its index.
//
pub const windows_index = struct {
    pub const GetStdHandle: u32 = 0;
    pub const WriteFile: u32 = 1;
    pub const VirtualAlloc: u32 = 2;
    pub const VirtualFree: u32 = 3;
    pub const VirtualProtect: u32 = 4;
    pub const ExitProcess: u32 = 5;
    pub const QueryPerformanceCounter: u32 = 6;
    pub const QueryPerformanceFrequency: u32 = 7;
    pub const GetSystemTimePreciseAsFileTime: u32 = 8;
    pub const Sleep: u32 = 9;
    pub const GetTimeZoneInformation: u32 = 10;
    pub const SystemTimeToTzSpecificLocalTime: u32 = 11;
    pub const GetCurrentDirectoryW: u32 = 12;
    pub const GetCurrentProcessId: u32 = 13;
    pub const ProcessPrng: u32 = 14;
};

//
// The functions of the Windows imports table, in table order. ProcessPrng is the random source
// Windows 10 and later document for user-mode programs.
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
    },
};

comptime {
    assert(macos_imports.len == macos_index.getpid + 1);
    assert(windows_imports.len == windows_index.ProcessPrng + 1);
}

//
// The size every mapping is rounded up to and aligned on: Windows reserves address space in 64 KiB
// granules, and 64 KiB is a multiple of every page size Linux and macOS use, so one size works on
// every platform.
//
pub const mapping_granularity: u64 = 64 * 1024;

//
// The operating system state the runtime keeps: which system it is and how to reach it.
//
pub const Platform = struct {
    //
    // The operating system.
    //
    os: Os,

    //
    // The imports table on macOS and Windows; unused on Linux.
    //
    imports: [*]const u64,

    //
    // Where standard output goes: file descriptor 1, or the Windows handle GetStdHandle returned.
    //
    standard_output: u64,

    //
    // Where standard error goes: file descriptor 2, or the Windows handle.
    //
    standard_error: u64,
};

//
// Fills `platform` for the operating system the startup code named, fetching the Windows
// standard handles once so every later write is one call.
//
pub fn init_platform(platform: *Platform, os: Os, imports: [*]const u64) void {
    platform.* = .{
        .os = os,
        .imports = imports,
        .standard_output = 1,
        .standard_error = 2,
    };
    if (os == .windows) {
        platform.standard_output = platform_windows.standard_handle(imports, .standard_output);
        platform.standard_error = platform_windows.standard_handle(imports, .standard_error);
    }
    assert(platform.os == os);
}

//
// Writes `bytes` to a stream with one call. Returns whether every byte was written, so a failed
// or short write is reported the same way.
//
pub fn write_bytes(platform: *const Platform, stream: Stream, bytes: []const u8) bool {
    assert(bytes.len < (1 << 32));
    var handle = platform.standard_output;
    if (stream == .standard_error) {
        handle = platform.standard_error;
    }
    switch (platform.os) {
        .linux => {
            return platform_linux.write(@intCast(handle), bytes);
        },
        .macos => {
            return platform_macos.write(platform.imports, @intCast(handle), bytes);
        },
        .windows => {
            return platform_windows.write(platform.imports, handle, bytes);
        },
    }
}

//
// Maps `length` bytes of zeroed, readable and writable memory, a multiple of
// mapping_granularity. Returns null when the system has no memory left.
//
pub fn map_pages(platform: *const Platform, length: u64) ?[*]u8 {
    assert(length > 0);
    assert(length % mapping_granularity == 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.map(length);
        },
        .macos => {
            return platform_macos.map(platform.imports, length);
        },
        .windows => {
            return platform_windows.map(platform.imports, length);
        },
    }
}

//
// Gives back a whole mapping that map_pages returned, with the same address and length.
//
pub fn unmap_pages(platform: *const Platform, memory: [*]u8, length: u64) void {
    assert(length % mapping_granularity == 0);
    assert(@intFromPtr(memory) % std.heap.page_size_min == 0);
    switch (platform.os) {
        .linux => {
            platform_linux.unmap(memory, length);
        },
        .macos => {
            platform_macos.unmap(platform.imports, memory, length);
        },
        .windows => {
            platform_windows.unmap(platform.imports, memory);
        },
    }
}

//
// Makes `length` bytes at `memory`, inside a mapping, inaccessible, so a coroutine stack that
// overflows into its guard faults instead of writing over other memory. Returns whether the
// system did it.
//
pub fn protect_pages_none(platform: *const Platform, memory: [*]u8, length: u64) bool {
    assert(length % mapping_granularity == 0);
    assert(@intFromPtr(memory) % std.heap.page_size_min == 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.protect_none(memory, length);
        },
        .macos => {
            return platform_macos.protect_none(platform.imports, memory, length);
        },
        .windows => {
            return platform_windows.protect_none(platform.imports, memory, length);
        },
    }
}

//
// Ends the process with an exit code.
//
pub fn exit_process(platform: *const Platform, code: u8) noreturn {
    switch (platform.os) {
        .linux => {
            platform_linux.exit(code);
        },
        .macos => {
            platform_macos.exit(platform.imports, code);
        },
        .windows => {
            platform_windows.exit(platform.imports, code);
        },
    }
}

//
// Returns nanoseconds of a clock that never goes backwards, for performance.now and timers.
//
pub fn monotonic_nanoseconds(platform: *const Platform) u64 {
    switch (platform.os) {
        .linux => {
            return platform_linux.clock_nanoseconds(platform_linux.clock_monotonic);
        },
        .macos => {
            return platform_macos.clock_nanoseconds(platform.imports, platform_macos.clock_monotonic);
        },
        .windows => {
            return platform_windows.monotonic_nanoseconds(platform.imports);
        },
    }
}

//
// Returns nanoseconds since 1970-01-01T00:00:00Z of the wall clock, for Date.now.
//
pub fn wall_clock_nanoseconds(platform: *const Platform) u64 {
    switch (platform.os) {
        .linux => {
            return platform_linux.clock_nanoseconds(platform_linux.clock_realtime);
        },
        .macos => {
            return platform_macos.clock_nanoseconds(platform.imports, platform_macos.clock_realtime);
        },
        .windows => {
            return platform_windows.wall_clock_nanoseconds(platform.imports);
        },
    }
}

//
// Sleeps for at least `nanoseconds`, so the event loop waits for its next timer without spinning.
//
pub fn sleep_nanoseconds(platform: *const Platform, nanoseconds: u64) void {
    switch (platform.os) {
        .linux => {
            platform_linux.sleep(nanoseconds);
        },
        .macos => {
            platform_macos.sleep(platform.imports, nanoseconds);
        },
        .windows => {
            platform_windows.sleep(platform.imports, nanoseconds);
        },
    }
}

//
// Fills `buffer` with random bytes from the system, to seed Math.random and make symbols' hash
// codes unpredictable.
//
pub fn fill_random(platform: *const Platform, buffer: []u8) void {
    assert(buffer.len <= 256);
    switch (platform.os) {
        .linux => {
            platform_linux.fill_random(buffer);
        },
        .macos => {
            platform_macos.fill_random(platform.imports, buffer);
        },
        .windows => {
            platform_windows.fill_random(platform.imports, buffer);
        },
    }
}

//
// Returns the offset of local time from UTC, in minutes east of Greenwich, at a moment given in
// milliseconds since the epoch, for Date's local time functions. Linux executables run in UTC.
//
pub fn local_offset_minutes(platform: *const Platform, epoch_milliseconds: i64) i32 {
    switch (platform.os) {
        .linux => {
            return 0;
        },
        .macos => {
            return platform_macos.local_offset_minutes(platform.imports, epoch_milliseconds);
        },
        .windows => {
            return platform_windows.local_offset_minutes(platform.imports, epoch_milliseconds);
        },
    }
}

//
// Writes the absolute path of the program's current directory into `buffer`, as WTF-8, and
// returns it, or returns null when it does not fit or cannot be read, for process.cwd and
// path.resolve.
//
pub fn current_directory(platform: *const Platform, buffer: []u8) ?[]u8 {
    assert(buffer.len > 0);
    switch (platform.os) {
        .linux => {
            return platform_linux.current_directory(buffer);
        },
        .macos => {
            return platform_macos.current_directory(platform.imports, buffer);
        },
        .windows => {
            return platform_windows.current_directory(platform.imports, buffer);
        },
    }
}

//
// Returns the id the operating system gave the program's process, for process.pid and the
// "(node:<pid>)" in front of node's warnings.
//
pub fn process_id(platform: *const Platform) u32 {
    switch (platform.os) {
        .linux => {
            return platform_linux.process_id();
        },
        .macos => {
            return platform_macos.process_id(platform.imports);
        },
        .windows => {
            return platform_windows.process_id(platform.imports);
        },
    }
}

test {
    _ = @import("platform.test.zig");
}
