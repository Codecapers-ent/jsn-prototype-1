//
// Loads native libraries through the operating system's own loader, for node:ffi, as libuv's
// uv_dlopen, uv_dlsym, uv_dlclose and uv_dlerror do for node: dlopen, dlsym, dlclose and
// dlerror on Linux and macOS, LoadLibraryExW, GetProcAddress and FreeLibrary on Windows. The
// loader maps the library's code; the runtime never makes memory executable itself.
//
// On macOS and Windows the functions are among the executable's imports. A Linux executable
// is static and has no loader, unless its program uses node:ffi: then the linker makes it a
// dynamically linked executable that imports dlopen, dlsym, dlclose and dlerror from the C
// library, and the startup stub passes the table the system's dynamic loader filled, as
// platform.linux_imports lists. docs/ffi.md explains this.
//

const std = @import("std");
const platform = @import("platform.zig");
const platform_linux = @import("platform-linux.zig");
const platform_macos = @import("platform-macos.zig");
const platform_windows = @import("platform-windows.zig");

const assert = std.debug.assert;
const Platform = platform.Platform;
const windows_call = platform_windows.windows_call;

//
// A loader's error text, as uv_dlerror gives it, which node puts after "dlopen failed: " or
// "dlsym failed: ".
//
pub const Message = struct {
    bytes: [1024]u8 = undefined,
    length: u32 = 0,

    pub fn text(message: *const Message) []const u8 {
        return message.bytes[0..message.length];
    }

    pub fn set(message: *Message, source: []const u8) void {
        const length = @min(source.len, message.bytes.len);
        @memcpy(message.bytes[0..length], source[0..length]);
        message.length = @intCast(length);
    }
};

//
// The text uv_dlerror gives when the loader reported no error.
//
pub const no_error = "no error";

//
// dlopen's RTLD_LAZY, which libuv passes, and RTLD_NOW and RTLD_GLOBAL, the same on Linux and
// macOS.
//
pub const rtld_lazy: i32 = 1;

const DlopenFunction = *const fn (?[*:0]const u8, i32) callconv(.c) ?*anyopaque;
const DlsymFunction = *const fn (?*anyopaque, [*:0]const u8) callconv(.c) ?*anyopaque;
const DlcloseFunction = *const fn (?*anyopaque) callconv(.c) i32;
const DlerrorFunction = *const fn () callconv(.c) ?[*:0]const u8;
const ThreadIdFunction = *const fn (?*anyopaque, *u64) callconv(.c) i32;
const LoadLibraryExFunction = *const fn ([*:0]const u16, ?*anyopaque, u32) callconv(windows_call) ?*anyopaque;
const GetProcAddressFunction = *const fn (?*anyopaque, [*:0]const u8) callconv(windows_call) ?*anyopaque;
const FreeLibraryFunction = *const fn (?*anyopaque) callconv(windows_call) i32;
const GetCurrentThreadIdFunction = *const fn () callconv(windows_call) u32;
const GetLastErrorFunction = *const fn () callconv(windows_call) u32;
const FormatMessageFunction = *const fn (u32, ?*const anyopaque, u32, u32, *?[*:0]u8, u32, ?*const anyopaque) callconv(windows_call) u32;
const LocalFreeFunction = *const fn (?*anyopaque) callconv(windows_call) ?*anyopaque;

//
// LoadLibraryExW's LOAD_WITH_ALTERED_SEARCH_PATH, which libuv passes, and the FormatMessageA
// flags and language libuv's uv__dlerror uses.
//
const load_with_altered_search_path: u32 = 0x8;
const format_allocate_buffer: u32 = 0x100;
const format_ignore_inserts: u32 = 0x200;
const format_from_string: u32 = 0x400;
const format_from_system: u32 = 0x1000;
const format_argument_array: u32 = 0x2000;
const language_english_us: u32 = 0x0409;
const error_bad_exe_format: u32 = 193;
const error_mui_file_not_found: u32 = 15100;
const error_resource_type_not_found: u32 = 1813;

//
// Returns the dynamic loader's functions a Linux executable imported, or null when it is
// static: the startup stub passes no table then, which the runtime holds as the address of a
// zero entry or the placeholder address 8.
//
pub fn linux_imports(host: *const Platform) ?[*]const u64 {
    assert(host.os == .linux);
    const address = @intFromPtr(host.imports);
    if (address <= @alignOf(u64)) {
        return null;
    }
    if (host.imports[platform.linux_index.dlopen] == 0) {
        return null;
    }
    return host.imports;
}

//
// Returns whether the program can load native libraries: always on macOS and Windows, and on
// Linux when the executable is dynamically linked.
//
pub fn library_supported(host: *const Platform) bool {
    return switch (host.os) {
        .linux => linux_imports(host) != null,
        .macos, .windows => true,
    };
}

fn unix_function(comptime Function: type, host: *const Platform, index: u32) Function {
    const imports = if (host.os == .linux) linux_imports(host).? else host.imports;
    const address = imports[index];
    assert(address != 0);
    return @ptrFromInt(address);
}

fn unix_index(host: *const Platform, comptime name: []const u8) u32 {
    if (host.os == .linux) {
        return @field(platform.linux_index, name);
    }
    return @field(platform.macos_index, name);
}

//
// Records dlerror's text in `message`, as libuv's uv__dlerror does, and returns whether there
// was one.
//
fn unix_error(host: *const Platform, message: *Message) bool {
    const dlerror = unix_function(DlerrorFunction, host, unix_index(host, "dlerror"));
    if (dlerror()) |text| {
        message.set(std.mem.span(text));
        return true;
    }
    message.set(no_error);
    return false;
}

//
// Opens the library at `path`, a zero-terminated UTF-8 path, or the program itself when it is
// null, with dlopen's `flags`, as uv_dlopen does with RTLD_LAZY. Returns the handle, or null
// with the loader's error text in `message`.
//
pub fn open_library(host: *const Platform, path: ?[*:0]const u8, flags: i32, message: *Message) ?u64 {
    message.set(no_error);
    switch (host.os) {
        .linux, .macos => {
            if (!library_supported(host)) {
                message.set("dynamic loading is not available in this executable");
                return null;
            }
            const dlerror = unix_function(DlerrorFunction, host, unix_index(host, "dlerror"));
            _ = dlerror();
            const dlopen = unix_function(DlopenFunction, host, unix_index(host, "dlopen"));
            if (dlopen(path, flags)) |handle| {
                return @intFromPtr(handle);
            }
            _ = unix_error(host, message);
            return null;
        },
        .windows => {
            const name = path orelse {
                windows_error(host, "", 126, message);
                return null;
            };
            var wide_buffer: [32768]u16 = undefined;
            const text = std.mem.span(name);
            const converted = platform_windows.__wide_text(host.imports, text, &wide_buffer) orelse {
                windows_error(host, text, 87, message);
                return null;
            };
            defer platform_windows.__wide_text_release(host.imports, converted);
            const load = platform_windows.imported(LoadLibraryExFunction, host.imports, platform.windows_index.LoadLibraryExW);
            if (load(converted.text, null, load_with_altered_search_path)) |handle| {
                return @intFromPtr(handle);
            }
            const last_error = platform_windows.imported(GetLastErrorFunction, host.imports, platform.windows_index.GetLastError);
            windows_error(host, text, last_error(), message);
            return null;
        },
    }
}

//
// Finds `name` in the library `handle`, as uv_dlsym does. Returns the address, which can be
// 0 with no error, as dlsym gives for a symbol whose value is null, or null with the loader's
// error text in `message`.
//
pub fn library_symbol(host: *const Platform, handle: u64, name: [*:0]const u8, message: *Message) ?u64 {
    message.set(no_error);
    switch (host.os) {
        .linux, .macos => {
            const dlerror = unix_function(DlerrorFunction, host, unix_index(host, "dlerror"));
            _ = dlerror();
            const dlsym = unix_function(DlsymFunction, host, unix_index(host, "dlsym"));
            const address = dlsym(@ptrFromInt(handle), name);
            if (unix_error(host, message)) {
                return null;
            }
            return @intFromPtr(address);
        },
        .windows => {
            const lookup = platform_windows.imported(GetProcAddressFunction, host.imports, platform.windows_index.GetProcAddress);
            if (lookup(@ptrFromInt(handle), name)) |address| {
                return @intFromPtr(address);
            }
            const last_error = platform_windows.imported(GetLastErrorFunction, host.imports, platform.windows_index.GetLastError);
            const code = last_error();
            if (code == 0) {
                return 0;
            }
            windows_error(host, "", code, message);
            return null;
        },
    }
}

//
// Closes the library `handle`, as uv_dlclose does.
//
pub fn close_library(host: *const Platform, handle: u64) void {
    assert(handle != 0);
    switch (host.os) {
        .linux, .macos => {
            const dlclose = unix_function(DlcloseFunction, host, unix_index(host, "dlclose"));
            _ = dlclose(@ptrFromInt(handle));
        },
        .windows => {
            const free = platform_windows.imported(FreeLibraryFunction, host.imports, platform.windows_index.FreeLibrary);
            _ = free(@ptrFromInt(handle));
        },
    }
}

//
// Returns the calling thread's id: gettid on Linux, pthread_threadid_np on macOS and
// GetCurrentThreadId on Windows, for node:ffi's check that a callback runs on the thread that
// made it.
//
pub fn current_thread_id(host: *const Platform) u64 {
    switch (host.os) {
        .linux => {
            return platform_linux.thread_id();
        },
        .macos => {
            const function = platform_macos.imported(ThreadIdFunction, host.imports, platform.macos_index.pthread_threadid_np);
            var id: u64 = 0;
            _ = function(null, &id);
            return id;
        },
        .windows => {
            const function = platform_windows.imported(GetCurrentThreadIdFunction, host.imports, platform.windows_index.GetCurrentThreadId);
            return function();
        },
    }
}

//
// Writes the text of Windows error `code` for the library `filename` in `message`, as libuv's
// uv__dlerror does: the system's English message, with the file name put in for
// ERROR_BAD_EXE_FORMAT's %1, or "error: <code>" when Windows has no message for it.
//
pub fn windows_error(host: *const Platform, filename: []const u8, code: u32, message: *Message) void {
    const format = platform_windows.imported(FormatMessageFunction, host.imports, platform.windows_index.FormatMessageA);
    const local_free = platform_windows.imported(LocalFreeFunction, host.imports, platform.windows_index.LocalFree);
    const last_error = platform_windows.imported(GetLastErrorFunction, host.imports, platform.windows_index.GetLastError);
    var text: ?[*:0]u8 = null;
    const flags = format_allocate_buffer | format_from_system | format_ignore_inserts;
    var result = format(flags, null, code, language_english_us, &text, 0, null);
    if (result == 0) {
        const reason = last_error();
        if (reason == error_mui_file_not_found or reason == error_resource_type_not_found) {
            result = format(flags, null, code, 0, &text, 0, null);
        }
    }
    if (result != 0 and code == error_bad_exe_format and std.mem.indexOf(u8, std.mem.span(text.?), "%1") != null) {
        var name_buffer: [1024]u8 = undefined;
        const length = @min(filename.len, name_buffer.len - 1);
        @memcpy(name_buffer[0..length], filename[0..length]);
        name_buffer[length] = 0;
        const argument: u64 = @intFromPtr(&name_buffer);
        const source = text;
        text = null;
        result = format(format_allocate_buffer | format_argument_array | format_from_string, source, 0, 0, &text, 0, &argument);
        _ = local_free(source);
    }
    if (result != 0) {
        message.set(std.mem.span(text.?));
        _ = local_free(text);
        return;
    }
    var buffer: [32]u8 = undefined;
    const fallback = std.fmt.bufPrint(&buffer, "error: {d}", .{code}) catch unreachable;
    message.set(fallback);
}

test {
    _ = @import("platform-library.test.zig");
}
