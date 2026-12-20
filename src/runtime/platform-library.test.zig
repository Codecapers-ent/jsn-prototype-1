//
// Tests platform-library.zig through stand-in imports tables: opening, finding symbols in and
// closing a library, the error texts uv_dlerror gives on each system, and the thread id.
//

const std = @import("std");
const fakes = @import("platform-fakes.test.zig");
const library = @import("platform-library.zig");
const platform = @import("platform.zig");
const platform_windows = @import("platform-windows.zig");

const testing = std.testing;
const Platform = platform.Platform;
const macos_index = platform.macos_index;
const windows_index = platform.windows_index;
const linux_index = platform.linux_index;

fn host(os: platform.Os, imports: [*]const u64) Platform {
    var made: Platform = undefined;
    platform.init_platform(&made, os, imports);
    return made;
}

var error_text: ?[*:0]const u8 = null;

fn dlerror_handler(_: *const fakes.Arguments) u64 {
    const text = error_text;
    error_text = null;
    return if (text) |pointer| @intFromPtr(pointer) else 0;
}

fn failing_dlopen(_: *const fakes.Arguments) u64 {
    error_text = "libnope.so: cannot open shared object file: No such file or directory";
    return 0;
}

fn failing_dlsym(_: *const fakes.Arguments) u64 {
    error_text = "undefined symbol: nope";
    return 0;
}

test "a static Linux executable cannot load libraries" {
    const none: [1]u64 = .{0};
    const without = host(.linux, &none);
    try testing.expect(!library.library_supported(&without));
    const placeholder = host(.linux, @ptrFromInt(@alignOf(u64)));
    try testing.expect(!library.library_supported(&placeholder));
    var message: library.Message = .{};
    try testing.expectEqual(@as(?u64, null), library.open_library(&without, "libc.so.6", library.rtld_lazy, &message));
    try testing.expectEqualStrings("dynamic loading is not available in this executable", message.text());
    try testing.expect(library.current_thread_id(&without) != 0);
}

fn check_unix(os: platform.Os, comptime index: type, table: [*]const u64) !void {
    const made = host(os, table);
    try testing.expect(library.library_supported(&made));
    var message: library.Message = .{};
    fakes.results[index.dlopen] = 0x5000;
    const handle = library.open_library(&made, "libc.so.6", library.rtld_lazy, &message);
    try testing.expectEqual(@as(?u64, 0x5000), handle);
    try testing.expectEqualStrings("libc.so.6", std.mem.span(@as([*:0]const u8, @ptrFromInt(fakes.latest[index.dlopen][0]))));
    try testing.expectEqual(@as(u64, 1), fakes.latest[index.dlopen][1]);
    _ = library.open_library(&made, null, library.rtld_lazy, &message);
    try testing.expectEqual(@as(u64, 0), fakes.latest[index.dlopen][0]);
    fakes.handlers[index.dlopen] = failing_dlopen;
    try testing.expectEqual(@as(?u64, null), library.open_library(&made, "libnope.so", library.rtld_lazy, &message));
    try testing.expectEqualStrings("libnope.so: cannot open shared object file: No such file or directory", message.text());
    fakes.handlers[index.dlopen] = null;
    fakes.results[index.dlopen] = 0;
    error_text = null;
    try testing.expectEqual(@as(?u64, null), library.open_library(&made, "x", library.rtld_lazy, &message));
    try testing.expectEqualStrings("no error", message.text());

    fakes.results[index.dlopen] = 0x5000;
    fakes.results[index.dlsym] = 0x6000;
    try testing.expectEqual(@as(?u64, 0x6000), library.library_symbol(&made, 0x5000, "strlen", &message));
    try testing.expectEqual(@as(u64, 0x5000), fakes.latest[index.dlsym][0]);
    fakes.results[index.dlsym] = 0;
    try testing.expectEqual(@as(?u64, 0), library.library_symbol(&made, 0x5000, "null_symbol", &message));
    fakes.handlers[index.dlsym] = failing_dlsym;
    try testing.expectEqual(@as(?u64, null), library.library_symbol(&made, 0x5000, "nope", &message));
    try testing.expectEqualStrings("undefined symbol: nope", message.text());
    library.close_library(&made, 0x5000);
    try testing.expectEqual(@as(u32, 1), fakes.calls[index.dlclose]);
    try testing.expectEqual(@as(u64, 0x5000), fakes.latest[index.dlclose][0]);
}

test "Linux and macOS open, search and close libraries with dlopen, dlsym and dlclose" {
    fakes.reset();
    defer fakes.reset();
    var linux_table = fakes.table(platform.linux_imports.len, .c);
    fakes.handlers[linux_index.dlerror] = dlerror_handler;
    try check_unix(.linux, linux_index, &linux_table);

    fakes.reset();
    var macos_table = fakes.table(platform.macos_imports.len, .c);
    fakes.handlers[macos_index.dlerror] = dlerror_handler;
    try check_unix(.macos, macos_index, &macos_table);
}

fn macos_thread(arguments: *const fakes.Arguments) u64 {
    fakes.pointer(u64, arguments[1]).* = 77;
    return 0;
}

test "the thread id comes from pthread_threadid_np and GetCurrentThreadId" {
    fakes.reset();
    defer fakes.reset();
    var macos_table = fakes.table(platform.macos_imports.len, .c);
    fakes.handlers[macos_index.pthread_threadid_np] = macos_thread;
    const macos = host(.macos, &macos_table);
    try testing.expectEqual(@as(u64, 77), library.current_thread_id(&macos));
    var windows_table = fakes.table(platform.windows_imports.len, platform_windows.windows_call);
    fakes.results[windows_index.GetCurrentThreadId] = 88;
    const windows = host(.windows, &windows_table);
    try testing.expectEqual(@as(u64, 88), library.current_thread_id(&windows));
}

var format_calls: u32 = 0;
var format_texts: [2]?[*:0]const u8 = .{ null, null };

fn format_message(arguments: *const fakes.Arguments) u64 {
    const index = format_calls;
    format_calls += 1;
    const text = format_texts[@min(index, 1)] orelse return 0;
    fakes.pointer(?[*:0]const u8, arguments[4]).* = text;
    return std.mem.span(text).len;
}

test "Windows loads with LoadLibraryExW and words its errors as libuv does" {
    fakes.reset();
    defer fakes.reset();
    var table = fakes.table(platform.windows_imports.len, platform_windows.windows_call);
    const windows = host(.windows, &table);
    try testing.expect(library.library_supported(&windows));
    var message: library.Message = .{};
    fakes.results[windows_index.LoadLibraryExW] = 0x7000;
    try testing.expectEqual(@as(?u64, 0x7000), library.open_library(&windows, "kernel32.dll", library.rtld_lazy, &message));
    try testing.expectEqual(@as(u64, 8), fakes.latest[windows_index.LoadLibraryExW][2]);
    var name: [32]u8 = undefined;
    try testing.expectEqualStrings("kernel32.dll", fakes.wide_text(fakes.latest[windows_index.LoadLibraryExW][0], &name));

    fakes.results[windows_index.LoadLibraryExW] = 0;
    fakes.results[windows_index.GetLastError] = 126;
    fakes.handlers[windows_index.FormatMessageA] = format_message;
    format_calls = 0;
    format_texts = .{ "The specified module could not be found.\r\n", null };
    try testing.expectEqual(@as(?u64, null), library.open_library(&windows, "nope.dll", library.rtld_lazy, &message));
    try testing.expectEqualStrings("The specified module could not be found.\r\n", message.text());
    try testing.expectEqual(@as(u64, 0x0409), fakes.latest[windows_index.FormatMessageA][3]);

    fakes.results[windows_index.GetLastError] = 193;
    format_calls = 0;
    format_texts = .{ "%1 is not a valid Win32 application.\r\n", "bad.dll is not a valid Win32 application.\r\n" };
    _ = library.open_library(&windows, "bad.dll", library.rtld_lazy, &message);
    try testing.expectEqualStrings("bad.dll is not a valid Win32 application.\r\n", message.text());
    try testing.expectEqual(@as(u32, 2), format_calls);

    format_calls = 0;
    format_texts = .{ null, null };
    fakes.results[windows_index.GetLastError] = 15100;
    library.windows_error(&windows, "x", 15100, &message);
    try testing.expectEqualStrings("error: 15100", message.text());
    try testing.expectEqual(@as(u32, 2), format_calls);
    try testing.expectEqual(@as(?u64, null), library.open_library(&windows, null, library.rtld_lazy, &message));
    try testing.expectEqual(@as(?u64, null), library.open_library(&windows, "a\x00b", library.rtld_lazy, &message));

    fakes.results[windows_index.GetProcAddress] = 0x7100;
    try testing.expectEqual(@as(?u64, 0x7100), library.library_symbol(&windows, 0x7000, "GetTickCount", &message));
    fakes.results[windows_index.GetProcAddress] = 0;
    fakes.results[windows_index.GetLastError] = 0;
    try testing.expectEqual(@as(?u64, 0), library.library_symbol(&windows, 0x7000, "zero", &message));
    fakes.results[windows_index.GetLastError] = 127;
    format_calls = 0;
    format_texts = .{ "The specified procedure could not be found.\r\n", null };
    try testing.expectEqual(@as(?u64, null), library.library_symbol(&windows, 0x7000, "nope", &message));
    try testing.expectEqualStrings("The specified procedure could not be found.\r\n", message.text());
    library.close_library(&windows, 0x7000);
    try testing.expectEqual(@as(u64, 0x7000), fakes.latest[windows_index.FreeLibrary][0]);
}
