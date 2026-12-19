//
// Tests the file and directory functions of platform-windows.zig through a stand-in imports
// table holding a few named files, so each wrapper's handling of Windows answers runs without
// Windows.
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
// One file the stand-ins know: its path, its handle, its attributes, its size and, for a
// symbolic link, its target.
//
const Entry = struct {
    path: []const u8,
    handle: u64,
    attributes: u32,
    size: u32,
    target: []const u8,
};

const entries = [_]Entry{
    .{ .path = "C:\\f.txt", .handle = 101, .attributes = windows.attribute_normal, .size = 5, .target = "" },
    .{ .path = "C:\\dir", .handle = 102, .attributes = windows.attribute_directory, .size = 0, .target = "" },
    .{ .path = "C:\\link", .handle = 103, .attributes = windows.attribute_reparse_point, .size = 0, .target = "C:\\f.txt" },
    .{ .path = "C:\\ro.txt", .handle = 104, .attributes = windows.attribute_readonly, .size = 1, .target = "" },
    .{ .path = "C:\\rodir", .handle = 105, .attributes = windows.attribute_readonly | windows.attribute_directory, .size = 0, .target = "" },
    .{ .path = "C:\\junction", .handle = 106, .attributes = windows.attribute_reparse_point | windows.attribute_directory, .size = 0, .target = "\\??\\C:\\dir" },
    .{ .path = "C:\\unc", .handle = 107, .attributes = windows.attribute_reparse_point, .size = 0, .target = "\\??\\UNC\\server\\share" },
};

//
// The error the stand-ins report through GetLastError after they fail.
//
var last_error: u32 = 0;

fn get_last_error(_: *const fakes.Arguments) u64 {
    return last_error;
}

fn entry_of_path(argument: u64) ?*const Entry {
    var buffer: [256]u8 = undefined;
    const path = fakes.wide_text(argument, &buffer);
    for (&entries) |*entry| {
        if (std.ascii.eqlIgnoreCase(entry.path, path)) {
            return entry;
        }
    }
    return null;
}

fn entry_of_handle(handle: u64) ?*const Entry {
    for (&entries) |*entry| {
        if (entry.handle == handle) {
            return entry;
        }
    }
    return null;
}

//
// Opens a known path, or fails with ERROR_FILE_NOT_FOUND.
//
fn create_file(arguments: *const fakes.Arguments) u64 {
    const entry = entry_of_path(arguments[0]) orelse {
        last_error = 2;
        return windows.invalid_handle;
    };
    return entry.handle;
}

fn get_file_attributes(arguments: *const fakes.Arguments) u64 {
    const entry = entry_of_path(arguments[0]) orelse {
        last_error = 2;
        return std.math.maxInt(u32);
    };
    return entry.attributes;
}

//
// Fills the BY_HANDLE_FILE_INFORMATION of a known handle, or fails when information_fails.
//
var information_fails = false;

fn get_file_information(arguments: *const fakes.Arguments) u64 {
    if (information_fails) {
        last_error = 6;
        return 0;
    }
    const entry = entry_of_handle(arguments[0]) orelse {
        last_error = 6;
        return 0;
    };
    const information = fakes.pointer(windows.FileInformation, arguments[1]);
    information.attributes = entry.attributes;
    information.creation_time = 116_444_736_000_000_000 + 10;
    information.access_time = 116_444_736_000_000_000 + 20;
    information.write_time = 116_444_736_000_000_000 + 30;
    information.volume_serial_number = 7;
    information.size_low = entry.size;
    information.link_count = 1;
    information.index_low = @intCast(entry.handle);
    return 1;
}

fn get_file_information_ex(arguments: *const fakes.Arguments) u64 {
    const entry = entry_of_handle(arguments[0]) orelse return 0;
    const tag = fakes.pointer(windows.AttributeTagInformation, arguments[2]);
    tag.attributes = entry.attributes;
    tag.reparse_tag = windows.reparse_tag_symlink;
    if (entry.attributes & windows.attribute_directory != 0) {
        tag.reparse_tag = windows.reparse_tag_mount_point;
    }
    return 1;
}

//
// Answers FSCTL_GET_REPARSE_POINT for a link with its target as the print name, or as the
// substitute name for a junction or a UNC link, and fails for anything else.
//
var reparse_returned: ?u32 = null;

fn device_io_control(arguments: *const fakes.Arguments) u64 {
    const entry = entry_of_handle(arguments[0]) orelse {
        last_error = 6;
        return 0;
    };
    if (entry.target.len == 0) {
        last_error = @intCast(windows.error_not_a_reparse_point);
        return 0;
    }
    const data = fakes.many(u8, arguments[4]);
    var tag = windows.reparse_tag_symlink;
    var buffer_offset: usize = 20;
    if (entry.attributes & windows.attribute_directory != 0) {
        tag = windows.reparse_tag_mount_point;
        buffer_offset = 16;
    }
    std.mem.writeInt(u32, data[0..4], tag, .little);
    const name_bytes: u16 = @intCast(entry.target.len * 2);
    const substitute = std.mem.startsWith(u8, entry.target, "\\??\\");
    if (substitute) {
        std.mem.writeInt(u16, data[8..10], 0, .little);
        std.mem.writeInt(u16, data[10..12], name_bytes, .little);
        std.mem.writeInt(u16, data[12..14], 0, .little);
        std.mem.writeInt(u16, data[14..16], 0, .little);
    } else {
        std.mem.writeInt(u16, data[8..10], 0, .little);
        std.mem.writeInt(u16, data[10..12], 0, .little);
        std.mem.writeInt(u16, data[12..14], 0, .little);
        std.mem.writeInt(u16, data[14..16], name_bytes, .little);
    }
    _ = fakes.store_wide(@intFromPtr(data + buffer_offset), entry.target);
    fakes.pointer(u32, arguments[6]).* = reparse_returned orelse @intCast(buffer_offset + name_bytes);
    return 1;
}

//
// Answers GetFinalPathNameByHandleW with final_path, or fails when it is empty.
//
var final_path: []const u8 = "\\\\?\\C:\\real\\f.txt";

fn get_final_path(arguments: *const fakes.Arguments) u64 {
    if (final_path.len == 0) {
        last_error = 6;
        return 0;
    }
    return fakes.store_wide(arguments[1], final_path);
}

//
// Returns the table with the file stand-ins set.
//
fn files_table() [platform.windows_imports.len]u64 {
    const imports = system.windows_table();
    fakes.handlers[index.GetLastError] = get_last_error;
    fakes.handlers[index.CreateFileW] = create_file;
    fakes.handlers[index.GetFileAttributesW] = get_file_attributes;
    fakes.handlers[index.GetFileInformationByHandle] = get_file_information;
    fakes.handlers[index.GetFileInformationByHandleEx] = get_file_information_ex;
    fakes.handlers[index.DeviceIoControl] = device_io_control;
    fakes.handlers[index.GetFinalPathNameByHandleW] = get_final_path;
    fakes.results[index.GetFileType] = windows.file_type_disk;
    fakes.results[index.CloseHandle] = 1;
    information_fails = false;
    reparse_returned = null;
    final_path = "\\\\?\\C:\\real\\f.txt";
    return imports;
}

test "status, links, real paths and the reparse names" {
    var imports = files_table();
    var status: platform.FileStat = undefined;
    try testing.expectEqual(@as(i32, 0), windows.file_stat_path(&imports, "C:\\f.txt", true, &status));
    try testing.expectEqual(@as(u32, 0o100777), status.mode);
    try testing.expectEqual(@as(i64, 5), status.size);
    try testing.expectEqual(@as(i64, 1), status.blocks);
    try testing.expectEqual(@as(i64, 3000), status.mtime_ns);
    try testing.expectEqual(@as(i32, 0), windows.file_stat_path(&imports, "C:\\link", false, &status));
    try testing.expectEqual(@as(u32, 0o120777), status.mode);
    try testing.expectEqual(@as(i64, 8), status.size);
    try testing.expectEqual(@as(i32, 0), windows.file_stat_path(&imports, "C:\\ro.txt", true, &status));
    try testing.expectEqual(@as(u32, 0o100555), status.mode);
    status = std.mem.zeroes(platform.FileStat);
    try testing.expectEqual(@as(i32, 2), windows.file_stat_path(&imports, "C:\\nope", true, &status));
    try testing.expectEqual(@as(i32, 2), windows.file_stat_path(&imports, "", true, &status));
    try testing.expectEqual(@as(i32, 2), windows.file_stat_path(&imports, "a\x00", true, &status));
    try testing.expectEqual(@as(i32, 87), windows.file_stat_path(&imports, "\xff", true, &status));
    const long_path = "a" ** (platform.file_path_buffer_length + 1);
    try testing.expectEqual(@as(i32, 206), windows.file_stat_path(&imports, long_path, true, &status));
    information_fails = true;
    status = std.mem.zeroes(platform.FileStat);
    try testing.expectEqual(@as(i32, 6), windows.file_stat_path(&imports, "C:\\f.txt", true, &status));
    information_fails = false;
    try testing.expectEqual(@as(i32, 6), windows.file_stat_fd(&imports, -3, &status));
    try testing.expectEqual(@as(i32, 0), windows.file_stat_fd(&imports, 101, &status));

    var buffer: [64]u8 = undefined;
    var length: u32 = 0;
    try testing.expectEqual(@as(i32, 0), windows.file_readlink(&imports, "C:\\link", &buffer, &length));
    try testing.expectEqualStrings("C:\\f.txt", buffer[0..length]);
    try testing.expectEqual(@as(i32, 0), windows.file_readlink(&imports, "C:\\junction", &buffer, &length));
    try testing.expectEqualStrings("C:\\dir", buffer[0..length]);
    try testing.expectEqual(@as(i32, 0), windows.file_readlink(&imports, "C:\\unc", &buffer, &length));
    try testing.expectEqualStrings("\\\\server\\share", buffer[0..length]);
    length = 0;
    try testing.expectEqual(@as(i32, 87), windows.file_readlink(&imports, "C:\\f.txt", &buffer, &length));
    length = 0;
    try testing.expectEqual(@as(i32, 2), windows.file_readlink(&imports, "C:\\nope", &buffer, &length));
    var small: [2]u8 = undefined;
    length = 0;
    try testing.expectEqual(@as(i32, 206), windows.file_readlink(&imports, "C:\\link", &small, &length));
    reparse_returned = 8;
    length = 0;
    try testing.expectEqual(@as(i32, 87), windows.file_readlink(&imports, "C:\\link", &buffer, &length));
    reparse_returned = 21;
    length = 0;
    try testing.expectEqual(@as(i32, 87), windows.file_readlink(&imports, "C:\\link", &buffer, &length));
    reparse_returned = null;
    var dos_name = [_]u16{ '\\', '\\', '?', '\\', 'C', ':' };
    try testing.expectEqual(@as(usize, 2), windows.__reparse_substitute_name(&dos_name).len);
    var plain_name = [_]u16{ 'C', ':' };
    try testing.expectEqual(@as(usize, 2), windows.__reparse_substitute_name(&plain_name).len);

    try testing.expectEqual(@as(i32, 0), windows.file_realpath(&imports, "C:\\f.txt", &buffer, &length));
    try testing.expectEqualStrings("C:\\real\\f.txt", buffer[0..length]);
    final_path = "\\\\?\\UNC\\server\\share\\x";
    try testing.expectEqual(@as(i32, 0), windows.file_realpath(&imports, "C:\\f.txt", &buffer, &length));
    try testing.expectEqualStrings("\\\\server\\share\\x", buffer[0..length]);
    final_path = "";
    try testing.expectEqual(@as(i32, 6), windows.file_realpath(&imports, "C:\\f.txt", &buffer, &length));
    try testing.expectEqual(@as(i32, 2), windows.file_realpath(&imports, "C:\\nope", &buffer, &length));
}

test "opening, reading, writing and closing" {
    var imports = files_table();
    var fd: i64 = 0;
    try testing.expectEqual(@as(i32, 87), windows.file_open(&imports, "C:\\f.txt", 0, 0o666, &fd));
    try testing.expectEqual(@as(i32, 87), windows.file_open(&imports, "C:\\f.txt", 1 << 20, 0o666, &fd));
    try testing.expectEqual(@as(i32, 87), windows.file_open(&imports, "C:\\f.txt", platform.file_open_write | platform.file_open_exclusive, 0o666, &fd));
    const open_flags = [_]u32{
        platform.file_open_read,
        platform.file_open_write | platform.file_open_append,
        platform.file_open_write | platform.file_open_create | platform.file_open_exclusive,
        platform.file_open_write | platform.file_open_create | platform.file_open_truncate,
        platform.file_open_write | platform.file_open_create | platform.file_open_sync,
        platform.file_open_write | platform.file_open_truncate | platform.file_open_datasync,
    };
    for (open_flags) |flags| {
        try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\f.txt", flags, 0o444, &fd));
        try testing.expectEqual(@as(i64, 101), fd);
    }
    try testing.expectEqual(@as(i32, 5), windows.file_open(&imports, "C:\\link", platform.file_open_read | platform.file_open_nofollow, 0, &fd));
    try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\f.txt", platform.file_open_read | platform.file_open_nofollow, 0, &fd));
    try testing.expectEqual(@as(i32, 2), windows.file_open(&imports, "C:\\nope", platform.file_open_read, 0, &fd));
    try testing.expectEqual(@as(i32, 2), windows.file_open(&imports, "", platform.file_open_read, 0, &fd));
    try testing.expectEqual(@as(i32, 267), windows.file_open(&imports, "C:\\f.txt", platform.file_open_read | platform.file_open_write | platform.file_open_directory, 0, &fd));
    try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\dir", platform.file_open_write | platform.file_open_directory, 0, &fd));
    information_fails = true;
    try testing.expectEqual(@as(i32, 6), windows.file_open(&imports, "C:\\dir", platform.file_open_write | platform.file_open_directory, 0, &fd));
    information_fails = false;

    fakes.handlers[index.ReadFile] = struct {
        fn read(arguments: *const fakes.Arguments) u64 {
            if (arguments[4] != 0) {
                const overlapped = fakes.pointer(windows.Overlapped, arguments[4]);
                if (overlapped.offset == 99) {
                    last_error = 38;
                    return 0;
                }
                if (overlapped.offset == 98) {
                    last_error = 5;
                    return 0;
                }
            }
            @memcpy(fakes.many(u8, arguments[1])[0..2], "hi");
            fakes.pointer(u32, arguments[3]).* = 2;
            return 1;
        }
    }.read;
    var buffer: [8]u8 = undefined;
    var count: u32 = 0;
    try testing.expectEqual(@as(i32, 0), windows.file_read(&imports, 101, &buffer, -1, &count));
    try testing.expectEqual(@as(u32, 2), count);
    try testing.expectEqual(@as(i32, 0), windows.file_read(&imports, 101, &buffer, 4, &count));
    try testing.expectEqual(@as(i32, 0), windows.file_read(&imports, 101, &buffer, 99, &count));
    try testing.expectEqual(@as(u32, 0), count);
    try testing.expectEqual(@as(i32, 5), windows.file_read(&imports, 101, &buffer, 98, &count));
    try testing.expectEqual(@as(i32, 87), windows.file_read(&imports, 101, &buffer, -2, &count));
    try testing.expectEqual(@as(i32, 6), windows.file_read(&imports, 0, &buffer, -1, &count));

    fakes.handlers[index.WriteFile] = struct {
        fn write(arguments: *const fakes.Arguments) u64 {
            if (arguments[0] == 104) {
                last_error = 5;
                return 0;
            }
            fakes.pointer(u32, arguments[3]).* = @intCast(arguments[2]);
            return 1;
        }
    }.write;
    try testing.expectEqual(@as(i32, 0), windows.file_write(&imports, 101, "abc", -1, &count));
    try testing.expectEqual(@as(u32, 3), count);
    try testing.expectEqual(@as(i32, 0), windows.file_write(&imports, 101, "abcd", 1 << 33, &count));
    try testing.expectEqual(@as(u32, 4), count);
    try testing.expectEqual(@as(i32, 5), windows.file_write(&imports, 104, "a", -1, &count));
    try testing.expectEqual(@as(i32, 87), windows.file_write(&imports, 101, "a", -5, &count));
    try testing.expectEqual(@as(i32, 6), windows.file_write(&imports, -1, "a", -1, &count));
    try testing.expectEqual(@as(i32, 0), windows.file_close(&imports, 101));
    try testing.expectEqual(@as(i32, 6), windows.file_close(&imports, 0));
    fakes.results[index.CloseHandle] = 0;
    last_error = 0;
    try testing.expectEqual(@as(i32, 87), windows.file_close(&imports, 101));
}

//
// The directory listing the find stand-ins give: the dot entries, a file, a directory and a
// symbolic link, then ERROR_NO_MORE_FILES, or find_error when it is set.
//
const listing = [_]struct { name: []const u8, attributes: u32, tag: u32 }{
    .{ .name = ".", .attributes = windows.attribute_directory, .tag = 0 },
    .{ .name = "..", .attributes = windows.attribute_directory, .tag = 0 },
    .{ .name = "a.txt", .attributes = windows.attribute_normal, .tag = 0 },
    .{ .name = "sub", .attributes = windows.attribute_directory, .tag = 0 },
    .{ .name = "ln", .attributes = windows.attribute_reparse_point, .tag = windows.reparse_tag_symlink },
};
var listing_position: usize = 0;
var find_first_error: u32 = 0;
var find_next_error: u32 = 18;

fn fill_find_data(argument: u64) void {
    const found = fakes.pointer(windows.FindData, argument);
    const item = listing[listing_position];
    found.attributes = item.attributes;
    found.reserved_zero = item.tag;
    _ = fakes.store_wide(@intFromPtr(&found.name), item.name);
    listing_position += 1;
}

fn find_first_file(arguments: *const fakes.Arguments) u64 {
    if (find_first_error != 0) {
        last_error = find_first_error;
        return windows.invalid_handle;
    }
    listing_position = 0;
    fill_find_data(arguments[1]);
    return 555;
}

fn find_next_file(arguments: *const fakes.Arguments) u64 {
    if (listing_position >= listing.len) {
        last_error = find_next_error;
        return 0;
    }
    fill_find_data(arguments[1]);
    return 1;
}

fn read_all(imports: [*]const u64, fd: i64, names: *std.ArrayList(u8)) !i32 {
    while (true) {
        var name_buffer: [64]u8 = undefined;
        var entry: platform.DirectoryEntry = undefined;
        var done = false;
        const result = windows.file_read_directory(imports, fd, &name_buffer, &entry, &done);
        if (result != 0) {
            return result;
        }
        if (done) {
            return 0;
        }
        try names.appendSlice(testing.allocator, name_buffer[0..entry.name_length]);
        try names.append(testing.allocator, switch (entry.type_mode) {
            0o040000 => '/',
            0o120000 => '@',
            else => ' ',
        });
    }
}

test "directories open as descriptors and list their entries" {
    var imports = files_table();
    fakes.handlers[index.FindFirstFileW] = find_first_file;
    fakes.handlers[index.FindNextFileW] = find_next_file;
    fakes.results[index.FindClose] = 1;
    find_first_error = 0;
    find_next_error = 18;
    final_path = "\\\\?\\C:\\dir";
    var fd: i64 = 0;
    try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    try testing.expect(fd & windows.directory_descriptor_tag != 0);
    var names: std.ArrayList(u8) = .empty;
    defer names.deinit(testing.allocator);
    try testing.expectEqual(@as(i32, 0), try read_all(&imports, fd, &names));
    try testing.expectEqualStrings("a.txt sub/ln@", names.items);
    var name_buffer: [64]u8 = undefined;
    var entry: platform.DirectoryEntry = undefined;
    var done = false;
    try testing.expectEqual(@as(i32, 0), windows.file_read_directory(&imports, fd, &name_buffer, &entry, &done));
    try testing.expect(done);
    var status: platform.FileStat = undefined;
    try testing.expectEqual(@as(i32, 0), windows.file_stat_fd(&imports, fd, &status));
    try testing.expectEqual(@as(u32, 0o040777), status.mode);
    var count: u32 = 0;
    try testing.expectEqual(@as(i32, 5), windows.file_read(&imports, fd, &name_buffer, -1, &count));
    try testing.expectEqual(@as(i32, 5), windows.file_write(&imports, fd, "x", -1, &count));
    try testing.expectEqual(@as(i32, 5), windows.file_ftruncate(&imports, fd, 0));
    try testing.expectEqual(@as(i32, 0), windows.file_fsync(&imports, fd, false));
    try testing.expectEqual(@as(i32, 0), windows.file_close(&imports, fd));
    try testing.expectEqual(@as(i32, 6), windows.file_read_directory(&imports, fd, &name_buffer, &entry, &done));

    try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    var small: [2]u8 = undefined;
    listing_position = 0;
    try testing.expectEqual(@as(i32, 206), windows.file_read_directory(&imports, fd, &small, &entry, &done));
    try testing.expectEqual(@as(i32, 0), windows.file_close(&imports, fd));

    find_first_error = 2;
    final_path = "\\\\?\\C:\\dir\\";
    try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    names.clearRetainingCapacity();
    try testing.expectEqual(@as(i32, 0), try read_all(&imports, fd, &names));
    try testing.expectEqualStrings("", names.items);
    try testing.expectEqual(@as(i32, 0), windows.file_close(&imports, fd));
    find_first_error = 5;
    try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    try testing.expectEqual(@as(i32, 5), try read_all(&imports, fd, &names));
    try testing.expectEqual(@as(i32, 0), windows.file_close(&imports, fd));
    find_first_error = 0;
    find_next_error = 21;
    try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    try testing.expectEqual(@as(i32, 21), try read_all(&imports, fd, &names));
    try testing.expectEqual(@as(i32, 0), windows.file_close(&imports, fd));

    try testing.expectEqual(@as(i32, 267), windows.file_open(&imports, "C:\\f.txt", platform.file_open_read | platform.file_open_directory, 0, &fd));
    try testing.expectEqual(@as(i32, 5), windows.file_open(&imports, "C:\\link", platform.file_open_read | platform.file_open_directory | platform.file_open_nofollow, 0, &fd));
    try testing.expectEqual(@as(i32, 2), windows.file_open(&imports, "C:\\nope", platform.file_open_read | platform.file_open_directory, 0, &fd));
    information_fails = true;
    try testing.expectEqual(@as(i32, 6), windows.file_open(&imports, "C:\\dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    information_fails = false;
    final_path = "";
    try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    try testing.expectEqual(@as(i32, 0), windows.file_close(&imports, fd));
    var descriptors: [windows.directory_slot_count]i64 = undefined;
    for (&descriptors) |*descriptor| {
        try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\dir", platform.file_open_read | platform.file_open_directory, 0, descriptor));
    }
    try testing.expectEqual(@as(i32, 4), windows.file_open(&imports, "C:\\dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    for (descriptors) |descriptor| {
        try testing.expectEqual(@as(i32, 0), windows.file_close(&imports, descriptor));
    }
    try testing.expect(windows.__directory_slot_of(windows.directory_descriptor_tag | 99) == null);
}

//
// Counts the calls of a stand-in that refuses with ERROR_ACCESS_DENIED the first time and
// succeeds after, as Windows refuses to delete or replace a read-only file.
//
var denied_calls: u32 = 0;
var always_denied = false;

fn denied_once(_: *const fakes.Arguments) u64 {
    denied_calls += 1;
    if (denied_calls == 1 or always_denied) {
        last_error = 5;
        return 0;
    }
    return 1;
}

test "creating, removing, renaming and linking" {
    var imports = files_table();
    fakes.results[index.CreateDirectoryW] = 1;
    fakes.results[index.RemoveDirectoryW] = 1;
    try testing.expectEqual(@as(i32, 0), windows.file_mkdir(&imports, "C:\\new", 0o777));
    try testing.expectEqual(@as(i32, 2), windows.file_mkdir(&imports, "", 0o777));
    try testing.expectEqual(@as(i32, 0), windows.file_rmdir(&imports, "C:\\new"));
    try testing.expectEqual(@as(i32, 2), windows.file_rmdir(&imports, ""));
    fakes.results[index.SetFileAttributesW] = 1;
    fakes.handlers[index.DeleteFileW] = denied_once;
    denied_calls = 0;
    always_denied = false;
    try testing.expectEqual(@as(i32, 0), windows.file_unlink(&imports, "C:\\ro.txt"));
    try testing.expectEqual(@as(u32, 2), denied_calls);
    denied_calls = 0;
    always_denied = true;
    try testing.expectEqual(@as(i32, 5), windows.file_unlink(&imports, "C:\\ro.txt"));
    denied_calls = 0;
    try testing.expectEqual(@as(i32, 5), windows.file_unlink(&imports, "C:\\f.txt"));
    denied_calls = 0;
    try testing.expectEqual(@as(i32, 5), windows.file_unlink(&imports, "C:\\rodir"));
    denied_calls = 0;
    try testing.expectEqual(@as(i32, 5), windows.file_unlink(&imports, "C:\\gone"));
    fakes.handlers[index.DeleteFileW] = null;
    fakes.results[index.DeleteFileW] = 1;
    try testing.expectEqual(@as(i32, 0), windows.file_unlink(&imports, "C:\\f.txt"));
    try testing.expectEqual(@as(i32, 2), windows.file_unlink(&imports, ""));

    fakes.handlers[index.MoveFileExW] = denied_once;
    always_denied = false;
    denied_calls = 0;
    try testing.expectEqual(@as(i32, 0), windows.file_rename(&imports, "C:\\f.txt", "C:\\ro.txt"));
    always_denied = true;
    denied_calls = 0;
    try testing.expectEqual(@as(i32, 5), windows.file_rename(&imports, "C:\\f.txt", "C:\\ro.txt"));
    denied_calls = 0;
    try testing.expectEqual(@as(i32, 5), windows.file_rename(&imports, "C:\\f.txt", "C:\\f.txt"));
    denied_calls = 0;
    try testing.expectEqual(@as(i32, 5), windows.file_rename(&imports, "C:\\f.txt", "C:\\rodir"));
    denied_calls = 0;
    try testing.expectEqual(@as(i32, 5), windows.file_rename(&imports, "C:\\f.txt", "C:\\gone"));
    fakes.results[index.SetFileAttributesW] = 0;
    denied_calls = 0;
    try testing.expectEqual(@as(i32, 5), windows.file_rename(&imports, "C:\\f.txt", "C:\\ro.txt"));
    try testing.expectEqual(@as(i32, 2), windows.file_rename(&imports, "", "C:\\x"));
    try testing.expectEqual(@as(i32, 2), windows.file_rename(&imports, "C:\\x", ""));

    fakes.results[index.CreateHardLinkW] = 1;
    try testing.expectEqual(@as(i32, 0), windows.file_link(&imports, "C:\\f.txt", "C:\\g.txt"));
    try testing.expectEqual(@as(i32, 2), windows.file_link(&imports, "", "C:\\g.txt"));
    try testing.expectEqual(@as(i32, 2), windows.file_link(&imports, "C:\\f.txt", ""));
    fakes.results[index.CreateSymbolicLinkW] = 1;
    try testing.expectEqual(@as(i32, 0), windows.file_symlink(&imports, "C:\\f.txt", "C:\\s", false));
    fakes.results[index.CreateSymbolicLinkW] = 0;
    last_error = 87;
    try testing.expectEqual(@as(i32, 87), windows.file_symlink(&imports, "C:\\dir", "C:\\s", true));
    last_error = 1314;
    try testing.expectEqual(@as(i32, 1314), windows.file_symlink(&imports, "C:\\dir", "C:\\s", true));
    try testing.expectEqual(@as(i32, 2), windows.file_symlink(&imports, "", "C:\\s", true));
    try testing.expectEqual(@as(i32, 2), windows.file_symlink(&imports, "C:\\f.txt", "", true));
}

//
// The write time the SetFileTime stand-in was given.
//
var written_time: u64 = 0;

test "modes, owners, lengths, times, syncing and free space" {
    var imports = files_table();
    fakes.results[index.SetFileAttributesW] = 1;
    try testing.expectEqual(@as(i32, 0), windows.file_access(&imports, "C:\\f.txt", 7));
    try testing.expectEqual(@as(i32, 5), windows.file_access(&imports, "C:\\ro.txt", 2));
    try testing.expectEqual(@as(i32, 0), windows.file_access(&imports, "C:\\rodir", 2));
    try testing.expectEqual(@as(i32, 87), windows.file_access(&imports, "C:\\f.txt", 8));
    try testing.expectEqual(@as(i32, 2), windows.file_access(&imports, "C:\\nope", 0));
    try testing.expectEqual(@as(i32, 0), windows.file_chmod(&imports, "C:\\f.txt", 0o444, true));
    try testing.expectEqual(@as(i32, 0), windows.file_chmod(&imports, "C:\\ro.txt", 0o666, false));
    try testing.expectEqual(@as(i32, 50), windows.file_chmod(&imports, "C:\\link", 0o666, false));
    try testing.expectEqual(@as(i32, 2), windows.file_chmod(&imports, "C:\\nope", 0o666, false));
    try testing.expectEqual(@as(i32, 2), windows.file_chmod(&imports, "C:\\nope", 0o666, true));
    final_path = "\\\\?\\C:\\f.txt";
    try testing.expectEqual(@as(i32, 0), windows.file_fchmod(&imports, 101, 0o644));
    try testing.expectEqual(@as(i32, 6), windows.file_fchmod(&imports, 0, 0o644));
    final_path = "";
    try testing.expectEqual(@as(i32, 6), windows.file_fchmod(&imports, 101, 0o644));
    final_path = "\\\\?\\C:\\dir";
    var fd: i64 = 0;
    fakes.handlers[index.FindFirstFileW] = find_first_file;
    try testing.expectEqual(@as(i32, 0), windows.file_open(&imports, "C:\\dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    try testing.expectEqual(@as(i32, 0), windows.file_fchmod(&imports, fd, 0o755));
    fakes.results[index.SetFileTime] = 1;
    try testing.expectEqual(@as(i32, 0), windows.file_futimes(&imports, fd, 0, 0));
    try testing.expectEqual(@as(i32, 0), windows.file_close(&imports, fd));
    try testing.expectEqual(@as(i32, 50), windows.file_chown(&imports, "C:\\f.txt", 1, 1, true));
    try testing.expectEqual(@as(i32, 50), windows.file_fchown(&imports, 101, 1, 1));

    fakes.results[index.SetFileInformationByHandle] = 1;
    try testing.expectEqual(@as(i32, 0), windows.file_truncate_path(&imports, "C:\\f.txt", 3));
    try testing.expectEqual(@as(i32, 87), windows.file_truncate_path(&imports, "C:\\f.txt", -1));
    try testing.expectEqual(@as(i32, 2), windows.file_truncate_path(&imports, "C:\\nope", 3));
    try testing.expectEqual(@as(i32, 0), windows.file_ftruncate(&imports, 101, 3));
    try testing.expectEqual(@as(i32, 87), windows.file_ftruncate(&imports, 101, -1));
    try testing.expectEqual(@as(i32, 6), windows.file_ftruncate(&imports, 0, 1));

    fakes.handlers[index.SetFileTime] = struct {
        fn set(arguments: *const fakes.Arguments) u64 {
            written_time = fakes.pointer(u64, arguments[3]).*;
            return 1;
        }
    }.set;
    try testing.expectEqual(@as(i32, 0), windows.file_utimes(&imports, "C:\\f.txt", 1_000_000_000, -5_000_000_000_000_000_000, true));
    try testing.expectEqual(@as(u64, 66_444_736_000_000_000), written_time);
    try testing.expectEqual(@as(i32, 2), windows.file_utimes(&imports, "C:\\nope", 0, 0, false));
    try testing.expectEqual(@as(i32, 0), windows.file_futimes(&imports, 101, 0, 0));
    try testing.expectEqual(@as(i32, 6), windows.file_futimes(&imports, 0, 0, 0));
    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), windows.__file_time_nanoseconds(std.math.maxInt(u64)));
    fakes.results[index.FlushFileBuffers] = 1;
    try testing.expectEqual(@as(i32, 0), windows.file_fsync(&imports, 101, true));
    try testing.expectEqual(@as(i32, 6), windows.file_fsync(&imports, 0, true));

    fakes.handlers[index.GetDiskFreeSpaceExW] = struct {
        fn space(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(u64, arguments[1]).* = 8192 * 10;
            fakes.pointer(u64, arguments[2]).* = 8192 * 100;
            fakes.pointer(u64, arguments[3]).* = 8192 * 20;
            return 1;
        }
    }.space;
    fakes.handlers[index.GetDiskFreeSpaceW] = struct {
        fn space(arguments: *const fakes.Arguments) u64 {
            fakes.pointer(u32, arguments[1]).* = 16;
            fakes.pointer(u32, arguments[2]).* = 512;
            return 1;
        }
    }.space;
    var stat_fs: platform.StatFs = undefined;
    try testing.expectEqual(@as(i32, 0), windows.file_statfs(&imports, "C:\\dir", &stat_fs));
    try testing.expectEqual(@as(i64, 8192), stat_fs.bsize);
    try testing.expectEqual(@as(i64, 100), stat_fs.blocks);
    try testing.expectEqual(@as(i64, 20), stat_fs.bfree);
    try testing.expectEqual(@as(i64, 10), stat_fs.bavail);
    try testing.expectEqual(@as(i32, 0), windows.file_statfs(&imports, "\\\\server\\share\\x", &stat_fs));
    try testing.expectEqual(@as(i32, 0), windows.file_statfs(&imports, "\\\\server", &stat_fs));
    try testing.expectEqual(@as(i32, 0), windows.file_statfs(&imports, "relative", &stat_fs));
    fakes.handlers[index.GetDiskFreeSpaceW] = null;
    try testing.expectEqual(@as(i32, 0), windows.file_statfs(&imports, "C:\\dir", &stat_fs));
    try testing.expectEqual(@as(i64, 4096), stat_fs.bsize);
    fakes.handlers[index.GetDiskFreeSpaceExW] = null;
    last_error = 3;
    try testing.expectEqual(@as(i32, 3), windows.file_statfs(&imports, "C:\\dir", &stat_fs));
    try testing.expectEqual(@as(i32, 2), windows.file_statfs(&imports, "", &stat_fs));
    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), windows.__file_block_count(std.math.maxInt(u64), 1));
}
