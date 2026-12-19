//
// Tests the child process functions of platform-windows.zig through a stand-in imports
// table: resolving the file on PATH, building the command line and the environment block,
// setting up the standard streams, CreateProcessW and waiting.
//

const std = @import("std");
const platform = @import("platform.zig");
const platform_windows = @import("platform-windows.zig");
const fakes = @import("platform-fakes.test.zig");
const system = @import("platform-windows-system.test.zig");

const testing = std.testing;
const index = platform.windows_index;
const windows = platform_windows;

//
// The error GetLastError reports after a stand-in fails.
//
var last_error: u32 = 0;

fn get_last_error(_: *const fakes.Arguments) u64 {
    return last_error;
}

//
// The files GetFileAttributesW finds: a program and a batch file on the first PATH element,
// and a directory named like a program.
//
fn get_file_attributes(arguments: *const fakes.Arguments) u64 {
    var buffer: [256]u8 = undefined;
    const path = fakes.wide_text(arguments[0], &buffer);
    if (std.ascii.eqlIgnoreCase(path, "C:\\bin\\tool.exe") or
        std.ascii.eqlIgnoreCase(path, "C:\\bin\\run.cmd") or
        std.ascii.eqlIgnoreCase(path, ".\\local.com") or
        std.ascii.eqlIgnoreCase(path, "C:\\bin\\plain.txt"))
    {
        return windows.attribute_normal;
    }
    if (std.ascii.eqlIgnoreCase(path, "C:\\bin\\folder.exe")) {
        return windows.attribute_directory;
    }
    last_error = 2;
    return 0xffff_ffff;
}

//
// The command line, application name, environment block and flags CreateProcessW was
// given, kept as text, and whether it fails.
//
var created_command: [512]u8 = undefined;
var created_command_length: usize = 0;
var created_application: [256]u8 = undefined;
var created_application_length: usize = 0;
var created_environment: [512]u8 = undefined;
var created_environment_length: usize = 0;
var created_flags: u64 = 0;
var create_fails = false;

fn create_process(arguments: *const fakes.Arguments) u64 {
    if (create_fails) {
        last_error = 2;
        return 0;
    }
    created_command_length = fakes.wide_text(arguments[1], &created_command).len;
    created_application_length = 0;
    if (arguments[0] != 0) {
        created_application_length = fakes.wide_text(arguments[0], &created_application).len;
    }
    created_flags = arguments[5];
    created_environment_length = 0;
    if (arguments[6] != 0) {
        const block = fakes.many(u16, arguments[6]);
        var position: usize = 0;
        while (block[position] != 0 and position < created_environment.len) {
            while (block[position] != 0) : (position += 1) {
                created_environment[position] = @intCast(block[position]);
            }
            created_environment[position] = ';';
            position += 1;
        }
        created_environment_length = position;
    }
    const information = fakes.pointer(windows.ProcessInformation, arguments[9]);
    information.process = 900;
    information.thread = 901;
    information.process_id = 4242;
    return 1;
}

//
// Gives pipe ends 10 and 11, 12 and 13, and so on, or fails when pipe_fails is set.
//
var next_pipe: u64 = 10;
var pipe_fails = false;

fn create_pipe(arguments: *const fakes.Arguments) u64 {
    if (pipe_fails) {
        last_error = 8;
        return 0;
    }
    fakes.pointer(u64, arguments[0]).* = next_pipe;
    fakes.pointer(u64, arguments[1]).* = next_pipe + 1;
    next_pipe += 2;
    return 1;
}

fn duplicate_handle(arguments: *const fakes.Arguments) u64 {
    if (arguments[1] == 66) {
        last_error = 6;
        return 0;
    }
    fakes.pointer(u64, arguments[3]).* = arguments[1] + 1000;
    return 1;
}

fn child_table() [platform.windows_imports.len]u64 {
    const imports = system.windows_table();
    fakes.handlers[index.GetLastError] = get_last_error;
    fakes.handlers[index.GetFileAttributesW] = get_file_attributes;
    fakes.handlers[index.CreateProcessW] = create_process;
    fakes.handlers[index.CreatePipe] = create_pipe;
    fakes.handlers[index.DuplicateHandle] = duplicate_handle;
    fakes.results[index.SetHandleInformation] = 1;
    fakes.results[index.CloseHandle] = 1;
    fakes.results[index.CreateFileW] = 77;
    fakes.results[index.GetFileType] = windows.file_type_pipe;
    create_fails = false;
    pipe_fails = false;
    next_pipe = 10;
    return imports;
}

test "the file resolves along PATH with the executable extensions" {
    var imports = child_table();
    var buffer: [platform.file_path_buffer_length]u8 = undefined;
    var candidate: []u8 = undefined;
    var is_batch = false;
    const path = "C:\\bin;;\"C:\\other\"";
    try testing.expectEqual(@as(i32, 0), windows.__child_resolve_file(&imports, "tool", path, &buffer, &candidate, &is_batch));
    try testing.expectEqualStrings("C:\\bin\\tool.exe", candidate);
    try testing.expect(!is_batch);
    try testing.expectEqual(@as(i32, 0), windows.__child_resolve_file(&imports, "run", path, &buffer, &candidate, &is_batch));
    try testing.expectEqualStrings("C:\\bin\\run.cmd", candidate);
    try testing.expect(is_batch);
    try testing.expectEqual(@as(i32, 0), windows.__child_resolve_file(&imports, "plain.txt", path, &buffer, &candidate, &is_batch));
    try testing.expectEqual(@as(i32, 0), windows.__child_resolve_file(&imports, "local", null, &buffer, &candidate, &is_batch));
    try testing.expectEqualStrings(".\\local.com", candidate);
    try testing.expectEqual(@as(i32, 2), windows.__child_resolve_file(&imports, "folder", path, &buffer, &candidate, &is_batch));
    try testing.expectEqual(@as(i32, 2), windows.__child_resolve_file(&imports, "nothing.exe", "C:\\bin;", &buffer, &candidate, &is_batch));
    try testing.expectEqual(@as(i32, 0), windows.__child_resolve_file(&imports, "D:\\x\\y.bat", path, &buffer, &candidate, &is_batch));
    try testing.expect(is_batch);
    var small: [2]u8 = undefined;
    try testing.expect(!windows.__child_candidate_exists(&imports, "a\x00"));
    try testing.expect(windows.__child_candidate_text("C:\\bin\\", "a", ".exe", &small) == null);
    try testing.expectEqualStrings("C:/bin/a", windows.__child_candidate_text("C:/bin/", "a", "", &buffer).?);
    try testing.expect(!windows.__child_is_batch_file("a"));
    try testing.expect(windows.__child_extension_at(9) == null);
}

test "spawning builds the command line, environment and streams" {
    var imports = child_table();
    const stdio = [_]platform.ChildStdio{
        .{ .kind = .pipe },
        .{ .kind = .pipe },
        .{ .kind = .inherit },
        .{ .kind = .ignore },
        .{ .kind = .descriptor, .descriptor = 50 },
    };
    const environment = [_][]const u8{ "PATH=C:\\bin", "b=2", "A=1", "=C:=C:\\" };
    var request: platform.ChildRequest = .{
        .file = "tool",
        .arguments = &.{ "tool", "a b", "c\"d", "e\\\\" },
        .environment = &environment,
        .cwd = "C:\\work",
        .stdio = &stdio,
        .detached = true,
        .windows_hide = true,
    };
    var spawned: platform.ChildSpawned = undefined;
    fakes.handlers[index.GetEnvironmentVariableW] = struct {
        fn variable(arguments: *const fakes.Arguments) u64 {
            var name_buffer: [32]u8 = undefined;
            if (std.mem.eql(u8, fakes.wide_text(arguments[0], &name_buffer), "SystemRoot")) {
                return fakes.store_wide(arguments[1], "C:\\Windows");
            }
            last_error = 203;
            return 0;
        }
    }.variable;
    try testing.expectEqual(@as(i32, 0), windows.child_spawn(&imports, 1, 2, 3, &request, &spawned));
    try testing.expectEqual(@as(i64, 4242), spawned.pid);
    try testing.expectEqual(@as(i64, 11), spawned.descriptors[0]);
    try testing.expectEqual(@as(i64, 12), spawned.descriptors[1]);
    try testing.expectEqual(@as(i64, -1), spawned.descriptors[2]);
    try testing.expectEqualStrings("tool \"a b\" \"c\\\"d\" e\\\\", created_command[0..created_command_length]);
    try testing.expectEqualStrings("C:\\bin\\tool.exe", created_application[0..created_application_length]);
    try testing.expectEqualStrings("=C:=C:\\;A=1;b=2;PATH=C:\\bin;SystemRoot=C:\\Windows;", created_environment[0..created_environment_length]);
    try testing.expect(created_flags & 0x8 != 0);

    var exit: platform.ChildExit = .{ .exited = false, .code = 0, .signal = 0 };
    fakes.results[index.WaitForSingleObject] = windows.wait_object_zero;
    fakes.handlers[index.GetExitCodeProcess] = struct {
        fn code(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(u32, arguments[1]).* = 3;
            return 1;
        }
    }.code;
    try testing.expectEqual(@as(i32, 0), windows.child_wait(&imports, 4242, false, &exit));
    try testing.expectEqual(@as(i32, 3), exit.code);
    try testing.expect(windows.__child_handle_peek(4242) == null);

    const batch = platform.ChildRequest{
        .file = "run",
        .arguments = &.{ "run", "x y" },
        .environment = &.{ "PATH=C:\\bin", "COMSPEC=C:\\Windows\\cmd.exe", "SystemRoot=C:\\Windows" },
        .cwd = null,
        .stdio = &.{},
    };
    try testing.expectEqual(@as(i32, 0), windows.child_spawn(&imports, 1, 2, 3, &batch, &spawned));
    try testing.expectEqualStrings("C:\\Windows\\cmd.exe /d /s /c \"C:\\bin\\run.cmd \"x y\"\"", created_command[0..created_command_length]);
    try testing.expectEqualStrings("C:\\Windows\\cmd.exe", created_application[0..created_application_length]);
    fakes.results[index.WaitForSingleObject] = windows.wait_timeout;
    try testing.expectEqual(@as(i32, 1), windows.child_wait(&imports, 4242, false, &exit));
    fakes.results[index.WaitForSingleObject] = windows.wait_failed;
    last_error = 5;
    try testing.expectEqual(@as(i32, 5), windows.child_wait(&imports, 4242, true, &exit));
    fakes.results[index.WaitForSingleObject] = 0x80;
    try testing.expectEqual(@as(i32, 87), windows.child_wait(&imports, 4242, true, &exit));
    fakes.results[index.WaitForSingleObject] = windows.wait_object_zero;
    fakes.handlers[index.GetExitCodeProcess] = null;
    last_error = 6;
    try testing.expectEqual(@as(i32, 6), windows.child_wait(&imports, 4242, true, &exit));

    const verbatim = platform.ChildRequest{
        .file = "C:\\bin\\tool.exe",
        .arguments = &.{ "tool", "/c \"raw\"" },
        .environment = null,
        .cwd = null,
        .stdio = &.{},
        .windows_verbatim_arguments = true,
    };
    try testing.expectEqual(@as(i32, 0), windows.child_spawn(&imports, 1, 2, 3, &verbatim, &spawned));
    try testing.expectEqualStrings("tool /c \"raw\"", created_command[0..created_command_length]);
    _ = windows.__child_handle_take(4242);
}

test "spawning reports the failures of each step" {
    var imports = child_table();
    var spawned: platform.ChildSpawned = undefined;
    const invalid = platform.ChildRequest{ .file = "", .arguments = &.{}, .environment = null, .cwd = null, .stdio = &.{} };
    try testing.expectEqual(@as(i32, 87), windows.child_spawn(&imports, 1, 2, 3, &invalid, &spawned));
    const missing = platform.ChildRequest{ .file = "missing", .arguments = &.{}, .environment = &.{"PATH=C:\\bin"}, .cwd = null, .stdio = &.{} };
    try testing.expectEqual(@as(i32, 2), windows.child_spawn(&imports, 1, 2, 3, &missing, &spawned));

    const pipe_stdio = [_]platform.ChildStdio{.{ .kind = .pipe }};
    const piped = platform.ChildRequest{ .file = "C:\\bin\\tool.exe", .arguments = &.{}, .environment = null, .cwd = null, .stdio = &pipe_stdio };
    pipe_fails = true;
    last_error = 8;
    try testing.expectEqual(@as(i32, 8), windows.child_spawn(&imports, 1, 2, 3, &piped, &spawned));
    pipe_fails = false;
    fakes.results[index.SetHandleInformation] = 0;
    last_error = 5;
    try testing.expectEqual(@as(i32, 5), windows.child_spawn(&imports, 1, 2, 3, &piped, &spawned));
    fakes.results[index.SetHandleInformation] = 1;

    const inherit_extra = [_]platform.ChildStdio{ .{ .kind = .inherit }, .{ .kind = .inherit }, .{ .kind = .inherit }, .{ .kind = .inherit } };
    const inherited = platform.ChildRequest{ .file = "C:\\bin\\tool.exe", .arguments = &.{}, .environment = null, .cwd = null, .stdio = &inherit_extra };
    try testing.expectEqual(@as(i32, 50), windows.child_spawn(&imports, 1, 2, 3, &inherited, &spawned));
    try testing.expectEqual(@as(i32, 6), windows.child_spawn(&imports, 0, 2, 3, &inherited, &spawned));

    const ignore_stdio = [_]platform.ChildStdio{.{ .kind = .ignore }};
    const ignored = platform.ChildRequest{ .file = "C:\\bin\\tool.exe", .arguments = &.{}, .environment = null, .cwd = null, .stdio = &ignore_stdio };
    fakes.results[index.CreateFileW] = windows.invalid_handle;
    last_error = 5;
    try testing.expectEqual(@as(i32, 5), windows.child_spawn(&imports, 1, 2, 3, &ignored, &spawned));
    fakes.results[index.CreateFileW] = 77;

    const bad_descriptor = [_]platform.ChildStdio{.{ .kind = .descriptor, .descriptor = 66 }};
    const duplicated = platform.ChildRequest{ .file = "C:\\bin\\tool.exe", .arguments = &.{}, .environment = null, .cwd = null, .stdio = &bad_descriptor };
    try testing.expectEqual(@as(i32, 6), windows.child_spawn(&imports, 1, 2, 3, &duplicated, &spawned));
    const no_descriptor = [_]platform.ChildStdio{.{ .kind = .descriptor, .descriptor = -1 }};
    const undescribed = platform.ChildRequest{ .file = "C:\\bin\\tool.exe", .arguments = &.{}, .environment = null, .cwd = null, .stdio = &no_descriptor };
    try testing.expectEqual(@as(i32, 87), windows.child_spawn(&imports, 1, 2, 3, &undescribed, &spawned));

    const bad_cwd = platform.ChildRequest{ .file = "C:\\bin\\tool.exe", .arguments = &.{}, .environment = null, .cwd = "\xff", .stdio = &.{} };
    try testing.expectEqual(@as(i32, 87), windows.child_spawn(&imports, 1, 2, 3, &bad_cwd, &spawned));
    const plain = platform.ChildRequest{ .file = "C:\\bin\\tool.exe", .arguments = &.{}, .environment = null, .cwd = null, .stdio = &.{} };
    create_fails = true;
    try testing.expectEqual(@as(i32, 2), windows.child_spawn(&imports, 1, 2, 3, &plain, &spawned));
    create_fails = false;

    var exit: platform.ChildExit = .{ .exited = false, .code = 0, .signal = 0 };
    fakes.results[index.OpenProcess] = 0;
    last_error = 87;
    try testing.expectEqual(@as(i32, 87), windows.child_wait(&imports, 31, true, &exit));
    fakes.results[index.OpenProcess] = 70;
    fakes.results[index.WaitForSingleObject] = windows.wait_timeout;
    try testing.expectEqual(@as(i32, 1), windows.child_wait(&imports, 31, false, &exit));
    fakes.results[index.WaitForSingleObject] = windows.wait_failed;
    last_error = 5;
    try testing.expectEqual(@as(i32, 5), windows.child_wait(&imports, 31, false, &exit));

    fakes.results[index.SetNamedPipeHandleState] = 0;
    last_error = 6;
    try testing.expectEqual(@as(i32, 6), windows.child_set_nonblocking(&imports, 10, true));
    try testing.expectEqual(@as(i32, 6), windows.child_set_nonblocking(&imports, 0, true));
    try testing.expectEqual(@as(i32, 6), windows.child_set_nonblocking(&imports, windows.directory_descriptor_tag | 1, true));
}

test "the handle slots keep and give back child process handles" {
    for (0..windows.child_handle_slots.len) |slot| {
        try testing.expect(windows.__child_handle_remember(@intCast(slot + 1), slot + 100));
    }
    try testing.expect(!windows.__child_handle_remember(9999, 1));
    try testing.expectEqual(@as(?u64, 100), windows.__child_handle_peek(1));
    for (0..windows.child_handle_slots.len) |slot| {
        try testing.expectEqual(@as(?u64, slot + 100), windows.__child_handle_take(@intCast(slot + 1)));
    }
    try testing.expect(windows.__child_handle_take(1) == null);
}
