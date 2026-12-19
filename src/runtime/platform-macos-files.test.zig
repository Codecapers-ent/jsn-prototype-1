//
// Tests the file and directory functions of platform-macos.zig through a stand-in imports
// table, so each wrapper's handling of the C library's answers runs without macOS.
//

const std = @import("std");
const platform = @import("platform.zig");
const platform_macos = @import("platform-macos.zig");
const fakes = @import("platform-fakes.test.zig");
const system = @import("platform-macos-system.test.zig");

const testing = std.testing;
const index = platform.macos_index;
const macos = platform_macos;
const minus_one = system.minus_one;

//
// Fails a stand-in with an errno, returning -1.
//
fn fail_with(code: i32) u64 {
    system.errno_value = code;
    return minus_one;
}

//
// Opens any path but "missing", which is ENOENT, and "slow", which is EINTR twice first.
//
var interrupted_opens: u32 = 0;

fn open(arguments: *const fakes.Arguments) u64 {
    const path = std.mem.span(@as([*:0]const u8, @ptrFromInt(arguments[0])));
    if (std.mem.eql(u8, path, "missing")) {
        return fail_with(2);
    }
    if (std.mem.eql(u8, path, "slow") and interrupted_opens > 0) {
        interrupted_opens -= 1;
        return fail_with(4);
    }
    return 40;
}

//
// Fills a stat record with a size of 12 and the given times.
//
fn stat(arguments: *const fakes.Arguments) u64 {
    const path = std.mem.span(@as([*:0]const u8, @ptrFromInt(arguments[0])));
    if (std.mem.eql(u8, path, "missing")) {
        return fail_with(2);
    }
    const raw = fakes.pointer(macos.FileStatus, arguments[1]);
    raw.size = 12;
    raw.mode = 0o100644;
    raw.mtime = .{ .seconds = 3, .nanoseconds = 4 };
    return 0;
}

fn fstat(arguments: *const fakes.Arguments) u64 {
    if (arguments[0] & 0xFFFF_FFFF == 66) {
        return fail_with(9);
    }
    const raw = fakes.pointer(macos.FileStatus, arguments[1]);
    raw.size = 7;
    raw.mode = 0o100600;
    return 0;
}

//
// Answers read and pread with two bytes, or fails, or is interrupted the set number of times.
//
var interrupted_transfers: u32 = 0;
var transfer_fails = false;

fn transfer(arguments: *const fakes.Arguments) u64 {
    if (interrupted_transfers > 0) {
        interrupted_transfers -= 1;
        return fail_with(4);
    }
    if (transfer_fails) {
        return fail_with(5);
    }
    _ = arguments;
    return 2;
}

fn files_table() [platform.macos_imports.len]u64 {
    const imports = system.macos_table();
    fakes.handlers[index.open] = open;
    fakes.handlers[macos.stat_index] = stat;
    fakes.handlers[macos.lstat_index] = stat;
    fakes.handlers[macos.fstat_index] = fstat;
    fakes.handlers[index.read] = transfer;
    fakes.handlers[index.pread] = transfer;
    fakes.handlers[index.write] = transfer;
    fakes.handlers[index.pwrite] = transfer;
    interrupted_opens = 0;
    interrupted_transfers = 0;
    transfer_fails = false;
    return imports;
}

test "opening, reading, writing, status and closing" {
    var imports = files_table();
    var fd: i64 = 0;
    try testing.expectEqual(@as(i32, 22), macos.file_open(&imports, "a", 0, 0, &fd));
    try testing.expectEqual(@as(i32, 2), macos.file_open(&imports, "", platform.file_open_read, 0, &fd));
    try testing.expectEqual(@as(i32, 2), macos.file_open(&imports, "missing", platform.file_open_read, 0, &fd));
    interrupted_opens = 2;
    try testing.expectEqual(@as(i32, 0), macos.file_open(&imports, "slow", platform.file_open_read, 0, &fd));
    try testing.expectEqual(@as(i64, 40), fd);
    interrupted_opens = 5000;
    try testing.expectEqual(@as(i32, 4), macos.file_open(&imports, "slow", platform.file_open_read, 0, &fd));
    const flag_sets = [_]u32{
        platform.file_open_read | platform.file_open_write | platform.file_open_append | platform.file_open_create | platform.file_open_exclusive,
        platform.file_open_write | platform.file_open_truncate | platform.file_open_sync | platform.file_open_datasync | platform.file_open_nofollow,
    };
    for (flag_sets) |flags| {
        try testing.expectEqual(@as(i32, 0), macos.file_open(&imports, "a", flags, 0o644, &fd));
    }
    fakes.results[index.close] = 0;
    try testing.expectEqual(@as(i32, 0), macos.file_close(&imports, 40));
    try testing.expectEqual(@as(i32, 9), macos.file_close(&imports, -1));
    fakes.results[index.close] = minus_one;
    system.errno_value = 9;
    try testing.expectEqual(@as(i32, 9), macos.file_close(&imports, 40));
    fakes.results[index.close] = 0;

    var buffer: [8]u8 = undefined;
    var count: u32 = 0;
    try testing.expectEqual(@as(i32, 0), macos.file_read(&imports, 40, &buffer, -1, &count));
    try testing.expectEqual(@as(u32, 2), count);
    interrupted_transfers = 1;
    try testing.expectEqual(@as(i32, 0), macos.file_read(&imports, 40, &buffer, 10, &count));
    try testing.expectEqual(@as(i32, 22), macos.file_read(&imports, 40, &buffer, -2, &count));
    try testing.expectEqual(@as(i32, 9), macos.file_read(&imports, 1 << 40, &buffer, -1, &count));
    transfer_fails = true;
    try testing.expectEqual(@as(i32, 5), macos.file_read(&imports, 40, &buffer, -1, &count));
    try testing.expectEqual(@as(i32, 5), macos.file_write(&imports, 40, "ab", -1, &count));
    transfer_fails = false;
    interrupted_transfers = 5000;
    try testing.expectEqual(@as(i32, 4), macos.file_read(&imports, 40, &buffer, -1, &count));
    interrupted_transfers = 5000;
    try testing.expectEqual(@as(i32, 4), macos.file_write(&imports, 40, "ab", -1, &count));
    interrupted_transfers = 1;
    try testing.expectEqual(@as(i32, 0), macos.file_write(&imports, 40, "ab", 3, &count));
    try testing.expectEqual(@as(i32, 0), macos.file_write(&imports, 40, "ab", -1, &count));
    try testing.expectEqual(@as(i32, 22), macos.file_write(&imports, 40, "ab", -9, &count));
    try testing.expectEqual(@as(i32, 9), macos.file_write(&imports, -1, "ab", -1, &count));

    var status: platform.FileStat = undefined;
    try testing.expectEqual(@as(i32, 0), macos.file_stat_path(&imports, "a", false, &status));
    try testing.expectEqual(@as(i64, 3_000_000_004), status.mtime_ns);
    status = std.mem.zeroes(platform.FileStat);
    try testing.expectEqual(@as(i32, 2), macos.file_stat_path(&imports, "missing", true, &status));
    try testing.expectEqual(@as(i32, 2), macos.file_stat_path(&imports, "", true, &status));
    try testing.expectEqual(@as(i32, 0), macos.file_stat_fd(&imports, 40, &status));
    try testing.expectEqual(@as(i64, 7), status.size);
    status = std.mem.zeroes(platform.FileStat);
    try testing.expectEqual(@as(i32, 9), macos.file_stat_fd(&imports, 66, &status));
    try testing.expectEqual(@as(i32, 9), macos.file_stat_fd(&imports, -1, &status));
}

test "path operations call through and report errno" {
    var imports = files_table();
    const path_calls = [_]u32{
        index.access, index.mkdir, index.rmdir, index.unlink, index.rename, index.link,
        index.symlink, index.chmod, index.fchmodat, index.chown, index.lchown, index.truncate,
        index.utimensat,
    };
    for (path_calls) |call| {
        fakes.results[call] = 0;
    }
    try testing.expectEqual(@as(i32, 0), macos.file_access(&imports, "a", 4));
    try testing.expectEqual(@as(i32, 22), macos.file_access(&imports, "a", 8));
    try testing.expectEqual(@as(i32, 2), macos.file_access(&imports, "", 4));
    try testing.expectEqual(@as(i32, 0), macos.file_mkdir(&imports, "d", 0o755));
    try testing.expectEqual(@as(i32, 2), macos.file_mkdir(&imports, "", 0o755));
    try testing.expectEqual(@as(i32, 0), macos.file_rmdir(&imports, "d"));
    try testing.expectEqual(@as(i32, 2), macos.file_rmdir(&imports, ""));
    try testing.expectEqual(@as(i32, 0), macos.file_unlink(&imports, "f"));
    try testing.expectEqual(@as(i32, 2), macos.file_unlink(&imports, ""));
    try testing.expectEqual(@as(i32, 0), macos.file_rename(&imports, "a", "b"));
    try testing.expectEqual(@as(i32, 2), macos.file_rename(&imports, "", "b"));
    try testing.expectEqual(@as(i32, 2), macos.file_rename(&imports, "a", ""));
    try testing.expectEqual(@as(i32, 0), macos.file_link(&imports, "a", "b"));
    try testing.expectEqual(@as(i32, 2), macos.file_link(&imports, "", "b"));
    try testing.expectEqual(@as(i32, 2), macos.file_link(&imports, "a", ""));
    try testing.expectEqual(@as(i32, 0), macos.file_symlink(&imports, "a", "b", false));
    try testing.expectEqual(@as(i32, 2), macos.file_symlink(&imports, "", "b", false));
    try testing.expectEqual(@as(i32, 2), macos.file_symlink(&imports, "a", "", false));
    try testing.expectEqual(@as(i32, 0), macos.file_chmod(&imports, "a", 0o644, true));
    try testing.expectEqual(@as(i32, 0), macos.file_chmod(&imports, "a", 0o644, false));
    try testing.expectEqual(@as(i32, 2), macos.file_chmod(&imports, "", 0o644, false));
    try testing.expectEqual(@as(i32, 0), macos.file_fchmod(&imports, 40, 0o600));
    try testing.expectEqual(@as(i32, 9), macos.file_fchmod(&imports, -1, 0o600));
    try testing.expectEqual(@as(i32, 0), macos.file_chown(&imports, "a", -1, 20, true));
    try testing.expectEqual(@as(i32, 0), macos.file_chown(&imports, "a", 501, -1, false));
    try testing.expectEqual(@as(i32, 22), macos.file_chown(&imports, "a", -2, 1, false));
    try testing.expectEqual(@as(i32, 22), macos.file_chown(&imports, "a", 1, 1 << 40, false));
    try testing.expectEqual(@as(i32, 2), macos.file_chown(&imports, "", 1, 1, false));
    try testing.expectEqual(@as(i32, 0), macos.file_fchown(&imports, 40, 1, 1));
    try testing.expectEqual(@as(i32, 9), macos.file_fchown(&imports, -1, 1, 1));
    try testing.expectEqual(@as(i32, 22), macos.file_fchown(&imports, 40, -5, 1));
    try testing.expectEqual(@as(i32, 22), macos.file_fchown(&imports, 40, 1, -5));
    try testing.expectEqual(@as(i32, 0), macos.file_truncate_path(&imports, "a", 3));
    try testing.expectEqual(@as(i32, 22), macos.file_truncate_path(&imports, "a", -3));
    try testing.expectEqual(@as(i32, 2), macos.file_truncate_path(&imports, "", 3));
    try testing.expectEqual(@as(i32, 0), macos.file_ftruncate(&imports, 40, 3));
    try testing.expectEqual(@as(i32, 22), macos.file_ftruncate(&imports, 40, -3));
    try testing.expectEqual(@as(i32, 9), macos.file_ftruncate(&imports, -1, 3));
    try testing.expectEqual(@as(i32, 0), macos.file_utimes(&imports, "a", 1_500_000_000, -1, true));
    try testing.expectEqual(@as(i32, 0), macos.file_utimes(&imports, "a", 0, 0, false));
    try testing.expectEqual(@as(i32, 2), macos.file_utimes(&imports, "", 0, 0, false));
    try testing.expectEqual(@as(i32, 0), macos.file_futimes(&imports, 40, 0, 0));
    try testing.expectEqual(@as(i32, 9), macos.file_futimes(&imports, -1, 0, 0));
    try testing.expectEqual(@as(i32, 0), macos.file_fsync(&imports, 40, false));
    try testing.expectEqual(@as(i32, 0), macos.file_fsync(&imports, 40, true));
    try testing.expectEqual(@as(i32, 9), macos.file_fsync(&imports, -1, true));
    fakes.results[index.unlink] = minus_one;
    system.errno_value = 1;
    try testing.expectEqual(@as(i32, 1), macos.file_unlink(&imports, "f"));

    fakes.handlers[index.readlink] = struct {
        fn readlink(arguments: *const fakes.Arguments) u64 {
            const path = std.mem.span(@as([*:0]const u8, @ptrFromInt(arguments[0])));
            if (std.mem.eql(u8, path, "plain")) {
                return fail_with(22);
            }
            if (std.mem.eql(u8, path, "huge")) {
                return arguments[2];
            }
            @memcpy(fakes.many(u8, arguments[1])[0..6], "target");
            return 6;
        }
    }.readlink;
    var buffer: [16]u8 = undefined;
    var length: u32 = 0;
    try testing.expectEqual(@as(i32, 0), macos.file_readlink(&imports, "link", &buffer, &length));
    try testing.expectEqualStrings("target", buffer[0..length]);
    length = 0;
    try testing.expectEqual(@as(i32, 22), macos.file_readlink(&imports, "plain", &buffer, &length));
    try testing.expectEqual(@as(i32, 63), macos.file_readlink(&imports, "huge", &buffer, &length));
    try testing.expectEqual(@as(i32, 2), macos.file_readlink(&imports, "", &buffer, &length));
    var small: [2]u8 = undefined;
    try testing.expectEqual(@as(i32, 34), macos.file_readlink(&imports, "link", &small, &length));
    length = 0;

    fakes.handlers[index.realpath] = struct {
        fn realpath(arguments: *const fakes.Arguments) u64 {
            const path = std.mem.span(@as([*:0]const u8, @ptrFromInt(arguments[0])));
            if (std.mem.eql(u8, path, "missing")) {
                _ = fail_with(2);
                return 0;
            }
            @memcpy(fakes.many(u8, arguments[1])[0..5], "/real");
            return arguments[1];
        }
    }.realpath;
    try testing.expectEqual(@as(i32, 0), macos.file_realpath(&imports, "x", &buffer, &length));
    try testing.expectEqualStrings("/real", buffer[0..length]);
    length = 0;
    try testing.expectEqual(@as(i32, 2), macos.file_realpath(&imports, "missing", &buffer, &length));
    try testing.expectEqual(@as(i32, 2), macos.file_realpath(&imports, "", &buffer, &length));

    fakes.handlers[macos.statfs_index] = struct {
        fn statfs(arguments: *const fakes.Arguments) u64 {
            const path = std.mem.span(@as([*:0]const u8, @ptrFromInt(arguments[0])));
            if (std.mem.eql(u8, path, "missing")) {
                return fail_with(2);
            }
            const raw = fakes.pointer(macos.FileSystemStatus, arguments[1]);
            raw.block_size = 4096;
            raw.blocks = std.math.maxInt(u64);
            raw.blocks_free = 5;
            raw.type = 26;
            return 0;
        }
    }.statfs;
    var stat_fs: platform.StatFs = undefined;
    try testing.expectEqual(@as(i32, 0), macos.file_statfs(&imports, "/", &stat_fs));
    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), stat_fs.blocks);
    try testing.expectEqual(@as(i64, 5), stat_fs.bfree);
    try testing.expectEqual(@as(i32, 2), macos.file_statfs(&imports, "missing", &stat_fs));
    try testing.expectEqual(@as(i32, 2), macos.file_statfs(&imports, "", &stat_fs));
}

//
// The directory listing readdir gives: the dot entries, a file and a directory, then the end
// or, when readdir_error is set, a failure.
//
const listing = [_]struct { name: []const u8, entry_type: u8 }{
    .{ .name = ".", .entry_type = 4 },
    .{ .name = "..", .entry_type = 4 },
    .{ .name = "a.txt", .entry_type = 8 },
    .{ .name = "sub", .entry_type = 4 },
};
var listing_position: usize = 0;
var readdir_error: i32 = 0;
var record: macos.DirectoryRecord = undefined;
var directory_handle: u8 = 0;

fn fdopendir(arguments: *const fakes.Arguments) u64 {
    if (arguments[0] & 0xFFFF_FFFF == 66) {
        _ = fail_with(9);
        return 0;
    }
    listing_position = 0;
    return @intFromPtr(&directory_handle);
}

fn readdir(_: *const fakes.Arguments) u64 {
    if (listing_position >= listing.len) {
        system.errno_value = readdir_error;
        return 0;
    }
    const item = listing[listing_position];
    listing_position += 1;
    record = std.mem.zeroes(macos.DirectoryRecord);
    @memcpy(record.name[0..item.name.len], item.name);
    record.name_length = @intCast(item.name.len);
    record.entry_type = item.entry_type;
    return @intFromPtr(&record);
}

test "directories read through fdopendir and readdir" {
    var imports = files_table();
    fakes.handlers[macos.fdopendir_index] = fdopendir;
    fakes.handlers[macos.readdir_index] = readdir;
    fakes.results[index.closedir] = 0;
    readdir_error = 0;
    var fd: i64 = 0;
    try testing.expectEqual(@as(i32, 0), macos.file_open(&imports, "dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    var names: [64]u8 = undefined;
    var used: usize = 0;
    while (true) {
        var name_buffer: [32]u8 = undefined;
        var entry: platform.DirectoryEntry = undefined;
        var done = false;
        try testing.expectEqual(@as(i32, 0), macos.file_read_directory(&imports, fd, &name_buffer, &entry, &done));
        if (done) {
            break;
        }
        @memcpy(names[used .. used + entry.name_length], name_buffer[0..entry.name_length]);
        used += entry.name_length;
        names[used] = if (entry.type_mode == 0o040000) '/' else ' ';
        used += 1;
    }
    try testing.expectEqualStrings("a.txt sub/", names[0..used]);
    try testing.expectEqual(@as(i32, 0), macos.file_close(&imports, fd));
    try testing.expectEqual(@as(u32, 1), fakes.calls[index.closedir]);

    try testing.expectEqual(@as(i32, 0), macos.file_open(&imports, "dir", platform.file_open_read | platform.file_open_directory, 0, &fd));
    var small: [2]u8 = undefined;
    var entry: platform.DirectoryEntry = undefined;
    var done = false;
    try testing.expectEqual(@as(i32, 34), macos.file_read_directory(&imports, fd, &small, &entry, &done));
    var name_buffer: [32]u8 = undefined;
    try testing.expectEqual(@as(i32, 0), macos.file_read_directory(&imports, fd, &name_buffer, &entry, &done));
    try testing.expectEqualStrings("a.txt", name_buffer[0..entry.name_length]);
    readdir_error = 5;
    try testing.expectEqual(@as(i32, 0), macos.file_read_directory(&imports, fd, &name_buffer, &entry, &done));
    try testing.expectEqual(@as(i32, 5), macos.file_read_directory(&imports, fd, &name_buffer, &entry, &done));
    try testing.expectEqual(@as(i32, 0), macos.file_close(&imports, fd));
    readdir_error = 0;
    try testing.expectEqual(@as(i32, 9), macos.file_read_directory(&imports, 66, &name_buffer, &entry, &done));
    macos.__directory_slot_clear(66);
    try testing.expectEqual(@as(i32, 9), macos.file_read_directory(&imports, -1, &name_buffer, &entry, &done));
}
