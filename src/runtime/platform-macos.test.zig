//
// Tests platform-macos.zig.
//

const std = @import("std");
const platform_macos = @import("platform-macos.zig");
const platform = @import("platform.zig");

const testing = std.testing;

//
// Checks copy_c_string and store_c_string copy a zero-terminated string without its zero
// byte, and refuse or cut short one that does not fit.
//
test "C string copying drops the zero byte" {
    var buffer: [16]u8 = undefined;
    try testing.expectEqualStrings(
        "arm64",
        platform_macos.copy_c_string("arm64", &buffer).?,
    );
    try testing.expect(platform_macos.copy_c_string(null, &buffer) == null);
    var small: [3]u8 = undefined;
    try testing.expect(platform_macos.copy_c_string("arm64", &small) == null);
    var destination: [4]u8 = .{ 'x', 'x', 'x', 'x' };
    try testing.expectEqual(@as(u32, 4), platform_macos.store_c_string(&destination, "en0x"));
    try testing.expectEqualSlices(u8, "en0x", &destination);
    try testing.expectEqual(@as(u32, 0), platform_macos.store_c_string(&destination, null));
    try testing.expectEqualSlices(u8, "\x00\x00\x00\x00", &destination);
}

//
// Checks __c_string_in copies text with a zero byte after it and refuses text that does
// not fit with the zero byte or holds a zero byte, and __non_negative clamps a negative
// count to zero.
//
test "C string input and non-negative counts" {
    var buffer: [8]u8 = undefined;
    const text = platform_macos.__c_string_in("arm64", &buffer).?;
    try testing.expectEqualStrings("arm64", std.mem.span(text));
    try testing.expect(platform_macos.__c_string_in("01234567", &buffer) == null);
    try testing.expect(platform_macos.__c_string_in("a\x00b", &buffer) == null);
    try testing.expectEqual(@as(u64, 0), platform_macos.__non_negative(-1));
    try testing.expectEqual(@as(u64, 7), platform_macos.__non_negative(7));
}


//
// Checks the open flag translation: reading, writing and both together, every other
// bit in its macOS value with O_CLOEXEC always set, and a refusal for no access, an
// unknown bit and exclusive without create.
//
test "__file_open_flags translates the file_open bits" {
    const reading = platform_macos.__file_open_flags(platform.file_open_read).?;
    try testing.expectEqual(platform_macos.open_close_on_exec, reading);
    const writing = platform_macos.__file_open_flags(platform.file_open_write).?;
    try testing.expectEqual(
        platform_macos.open_close_on_exec | platform_macos.open_write_only,
        writing,
    );
    const every = platform_macos.__file_open_flags(platform.file_open_flags_all).?;
    const wanted = platform_macos.open_close_on_exec | platform_macos.open_read_write |
        platform_macos.open_append | platform_macos.open_create |
        platform_macos.open_truncate | platform_macos.open_exclusive |
        platform_macos.open_sync | platform_macos.open_data_sync |
        platform_macos.open_directory | platform_macos.open_nofollow;
    try testing.expectEqual(wanted, every);
    try testing.expect(platform_macos.__file_open_flags(0) == null);
    try testing.expect(platform_macos.__file_open_flags(1024) == null);
    try testing.expect(
        platform_macos.__file_open_flags(
            platform.file_open_write | platform.file_open_exclusive,
        ) == null,
    );
}

//
// Checks a struct stat converts into a FileStat with its birth time, the owner id
// conversion at -1 and past the uid range, and the path checks that refuse an empty
// path, a zero byte and a path past the buffer length with their errno values.
//
test "stat conversion, owner ids and path checks" {
    var raw = std.mem.zeroes(platform_macos.FileStatus);
    raw.dev = 16777220;
    raw.mode = 0o100640;
    raw.nlink = 2;
    raw.ino = 12345;
    raw.uid = 501;
    raw.gid = 20;
    raw.birthtime.seconds = 30;
    raw.birthtime.nanoseconds = 40;
    raw.mtime.seconds = 70;
    raw.mtime.nanoseconds = 80;
    raw.size = 678;
    raw.blocks = 16;
    raw.blksize = 4096;
    var status: platform.FileStat = undefined;
    platform_macos.__file_stat_from_status(&raw, &status);
    try testing.expectEqual(@as(u64, 16777220), status.dev);
    try testing.expectEqual(@as(u32, 0o100640), status.mode);
    try testing.expectEqual(@as(i64, 30_000_000_040), status.birthtime_ns);
    try testing.expect(status.has_birthtime);
    try testing.expectEqual(@as(i64, 70_000_000_080), status.mtime_ns);

    try testing.expectEqual(
        @as(?u32, std.math.maxInt(u32)),
        platform_macos.__file_owner_id(-1),
    );
    try testing.expectEqual(@as(?u32, 501), platform_macos.__file_owner_id(501));
    try testing.expect(platform_macos.__file_owner_id(-2) == null);
    try testing.expect(platform_macos.__file_owner_id(1 << 32) == null);

    var buffer: [platform.file_path_buffer_length]u8 = undefined;
    var path_error: i32 = 0;
    const text = platform_macos.__file_path("file.txt", &buffer, &path_error).?;
    try testing.expectEqualStrings("file.txt", std.mem.span(text));
    try testing.expectEqual(@as(i32, 0), path_error);
    try testing.expect(platform_macos.__file_path("", &buffer, &path_error) == null);
    try testing.expectEqual(@as(i32, 2), path_error);
    try testing.expect(platform_macos.__file_path("a\x00b", &buffer, &path_error) == null);
    try testing.expectEqual(@as(i32, 2), path_error);
    var long_path: [9000]u8 = undefined;
    @memset(&long_path, 'a');
    try testing.expect(platform_macos.__file_path(&long_path, &buffer, &path_error) == null);
    try testing.expectEqual(@as(i32, 63), path_error);
}

//
// The errno the fake libSystem functions below report, and the values they were called
// with, so the test can check the calls the file functions make through the imports
// table.
//
var fake_errno: i32 = 0;
var fake_open_flags: i32 = 0;
var fake_closed_descriptor: i32 = -1;

//
// A fake open that records its flags and returns descriptor 42.
//
fn fake_open(path: [*:0]const u8, flags: i32, ...) callconv(.c) i32 {
    _ = path;
    fake_open_flags = flags;
    return 42;
}

//
// A fake close that records its descriptor and succeeds.
//
fn fake_close(descriptor: i32) callconv(.c) i32 {
    fake_closed_descriptor = descriptor;
    return 0;
}

//
// A fake __error that returns the address of the test's errno.
//
fn fake_error() callconv(.c) *i32 {
    return &fake_errno;
}

//
// A fake stat that fills a regular file status of size 678.
//
fn fake_stat(path: [*:0]const u8, raw: *platform_macos.FileStatus) callconv(.c) i32 {
    _ = path;
    raw.* = std.mem.zeroes(platform_macos.FileStatus);
    raw.mode = 0o100644;
    raw.ino = 99;
    raw.size = 678;
    raw.blksize = 4096;
    return 0;
}

//
// Checks the file functions call through the imports table: opening a directory
// reserves its reading state and closing it gives the state back, and stating a path
// converts the status the table's stat filled.
//
test "file functions call through the imports table" {
    var imports = std.mem.zeroes([platform.macos_imports.len]u64);
    imports[platform.macos_index.open] = @intFromPtr(&fake_open);
    imports[platform.macos_index.close] = @intFromPtr(&fake_close);
    imports[platform.macos_index.__error] = @intFromPtr(&fake_error);
    imports[platform_macos.stat_index] = @intFromPtr(&fake_stat);
    var fd: i64 = -1;
    const flags = platform.file_open_read | platform.file_open_directory;
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.file_open(&imports, "directory", flags, 0o666, &fd),
    );
    try testing.expectEqual(@as(i64, 42), fd);
    try testing.expect(fake_open_flags & platform_macos.open_directory != 0);
    try testing.expect(fake_open_flags & platform_macos.open_close_on_exec != 0);
    try testing.expectEqual(@as(i32, 0), platform_macos.file_close(&imports, fd));
    try testing.expectEqual(@as(i32, 42), fake_closed_descriptor);

    var status: platform.FileStat = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform_macos.file_stat_path(&imports, "file.txt", true, &status),
    );
    try testing.expectEqual(@as(i64, 678), status.size);
    try testing.expectEqual(@as(u64, 99), status.ino);
    try testing.expectEqual(@as(i32, 9), platform_macos.file_close(&imports, -1));
}

//
// Checks the six file functions whose name differs by processor read the unsuffixed
// entries on aarch64 and the $INODE64 entries on x86_64, and that the two entries name
// the same function apart from the suffix.
//
test "the stat and directory indexes follow the processor" {
    const builtin = @import("builtin");
    const index = platform.macos_index;
    const pairs = [_][2]u32{
        .{ platform_macos.stat_index, index.stat_inode64 },
        .{ platform_macos.lstat_index, index.lstat_inode64 },
        .{ platform_macos.fstat_index, index.fstat_inode64 },
        .{ platform_macos.fdopendir_index, index.fdopendir_inode64 },
        .{ platform_macos.readdir_index, index.readdir_inode64 },
        .{ platform_macos.statfs_index, index.statfs_inode64 },
    };
    const unsuffixed = [_]u32{
        index.stat_aarch64,
        index.lstat_aarch64,
        index.fstat_aarch64,
        index.fdopendir_aarch64,
        index.readdir_aarch64,
        index.statfs_aarch64,
    };
    for (pairs, unsuffixed) |pair, other| {
        if (builtin.cpu.arch == .aarch64) {
            try testing.expectEqual(other, pair[0]);
        } else {
            try testing.expectEqual(pair[1], pair[0]);
        }
        const long = platform.macos_imports[pair[1]].name;
        const short = platform.macos_imports[other].name;
        try testing.expect(std.mem.endsWith(u8, long, "$INODE64"));
        try testing.expectEqualStrings(long[0 .. long.len - "$INODE64".len], short);
    }
}
