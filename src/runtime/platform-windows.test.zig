//
// Tests platform-windows.zig.
//

const std = @import("std");
const platform_windows = @import("platform-windows.zig");
const platform = @import("platform.zig");

const testing = std.testing;

//
// Checks each of node's six priority constants maps to a priority class that reads back as
// the same constant, and the values between them map to the class of the constant above
// them, with 19 alone in the idle class.
//
test "priority classes round-trip node's constants" {
    const constants = [_]i32{ -20, -14, -7, 0, 10, 19 };
    for (constants) |priority| {
        const priority_class = platform_windows.priority_class_of(priority);
        try testing.expectEqual(priority, platform_windows.priority_value_of_class(priority_class));
    }
    try testing.expectEqual(
        platform_windows.realtime_priority_class,
        platform_windows.priority_class_of(-15),
    );
    try testing.expectEqual(
        platform_windows.high_priority_class,
        platform_windows.priority_class_of(-8),
    );
    try testing.expectEqual(
        platform_windows.normal_priority_class,
        platform_windows.priority_class_of(9),
    );
    try testing.expectEqual(
        platform_windows.below_normal_priority_class,
        platform_windows.priority_class_of(18),
    );
    try testing.expectEqual(@as(i32, 0), platform_windows.priority_value_of_class(0x20));
}

//
// Checks wide_to_wtf8 and wtf8_to_wide convert between UTF-16 and WTF-8, surrogate pairs and
// lone surrogates included, and refuse text that does not fit.
//
test "wide and WTF-8 conversion round-trips" {
    var buffer: [64]u8 = undefined;
    const wide = [_]u16{ 'C', ':', '\\', 'U', 's', 'e', 'r', 's' };
    try testing.expectEqualStrings("C:\\Users", platform_windows.wide_to_wtf8(&wide, &buffer).?);
    const pair = [_]u16{ 0xD83D, 0xDE00 };
    try testing.expectEqualStrings(
        "\xf0\x9f\x98\x80",
        platform_windows.wide_to_wtf8(&pair, &buffer).?,
    );
    const lone = [_]u16{0xD800};
    try testing.expectEqualStrings("\xed\xa0\x80", platform_windows.wide_to_wtf8(&lone, &buffer).?);
    var small: [2]u8 = undefined;
    try testing.expect(platform_windows.wide_to_wtf8(&wide, &small) == null);
    var wide_buffer: [16]u16 = undefined;
    const length = platform_windows.wtf8_to_wide("PATH", &wide_buffer).?;
    try testing.expectEqualSlices(u16, &.{ 'P', 'A', 'T', 'H' }, wide_buffer[0..length]);
    const pair_length = platform_windows.wtf8_to_wide("\xf0\x9f\x98\x80", &wide_buffer).?;
    try testing.expectEqualSlices(u16, &pair, wide_buffer[0..pair_length]);
    try testing.expect(platform_windows.wtf8_to_wide("\xff", &wide_buffer) == null);
}

//
// Checks store_wide_string cuts a long name short at a character boundary and zeroes the
// rest of the destination.
//
test "store_wide_string cuts short and zeroes the rest" {
    var destination: [4]u8 = .{ 'x', 'x', 'x', 'x' };
    const wide = [_]u16{ 'E', 't', 'h', 'e', 'r', 'n', 'e', 't' };
    try testing.expectEqual(@as(u32, 4), platform_windows.store_wide_string(&destination, &wide));
    try testing.expectEqualSlices(u8, "Ethe", &destination);
    try testing.expectEqual(
        @as(u32, 2),
        platform_windows.store_wide_string(&destination, wide[0..2]),
    );
    try testing.expectEqualSlices(u8, "Et\x00\x00", &destination);
}

//
// Converts ASCII text to UTF-16 units in `wide` and returns them, for the command line
// tests.
//
fn wide_of(text: []const u8, wide: []u16) []const u16 {
    for (text, 0..) |character, index| {
        wide[index] = character;
    }
    return wide[0..text.len];
}

//
// Checks the command line parser follows the CommandLineToArgvW rules: spaces and tabs
// separate, quotes group and are removed, two quotes inside a quoted part are one
// literal quote, backslashes are literal except before a quote, where 2n of them are n
// literal backslashes and the quote groups, and 2n+1 are n and a literal quote. The
// first argument in quotes ends at its closing quote with no backslash handling.
//
test "command line arguments parse by the CommandLineToArgvW rules" {
    var wide: [256]u16 = undefined;
    var buffer: [256]u8 = undefined;

    const simple = wide_of("prog one two", &wide);
    try testing.expectEqual(@as(u32, 3), platform_windows.command_line_argument_count(simple));
    try testing.expectEqualStrings(
        "one",
        platform_windows.command_line_argument_at(simple, 1, &buffer).?,
    );
    try testing.expect(platform_windows.command_line_argument_at(simple, 3, &buffer) == null);

    const quoted = wide_of("\"C:\\Program Files\\prog.exe\" \"a b\" c", &wide);
    try testing.expectEqual(@as(u32, 3), platform_windows.command_line_argument_count(quoted));
    try testing.expectEqualStrings(
        "C:\\Program Files\\prog.exe",
        platform_windows.command_line_argument_at(quoted, 0, &buffer).?,
    );
    try testing.expectEqualStrings(
        "a b",
        platform_windows.command_line_argument_at(quoted, 1, &buffer).?,
    );

    const backslashes = wide_of("prog a\\\\b \"c\\\\\" d\\\"e f\\\\\\\\\"g h\"", &wide);
    try testing.expectEqual(
        @as(u32, 5),
        platform_windows.command_line_argument_count(backslashes),
    );
    try testing.expectEqualStrings(
        "a\\\\b",
        platform_windows.command_line_argument_at(backslashes, 1, &buffer).?,
    );
    try testing.expectEqualStrings(
        "c\\",
        platform_windows.command_line_argument_at(backslashes, 2, &buffer).?,
    );
    try testing.expectEqualStrings(
        "d\"e",
        platform_windows.command_line_argument_at(backslashes, 3, &buffer).?,
    );
    try testing.expectEqualStrings(
        "f\\\\g h",
        platform_windows.command_line_argument_at(backslashes, 4, &buffer).?,
    );

    const doubled = wide_of("prog \"a\"\"b\" \"\" x", &wide);
    try testing.expectEqual(@as(u32, 4), platform_windows.command_line_argument_count(doubled));
    try testing.expectEqualStrings(
        "a\"b",
        platform_windows.command_line_argument_at(doubled, 1, &buffer).?,
    );
    try testing.expectEqualStrings(
        "",
        platform_windows.command_line_argument_at(doubled, 2, &buffer).?,
    );

    const tabs = wide_of("prog\tone  \ttwo ", &wide);
    try testing.expectEqual(@as(u32, 3), platform_windows.command_line_argument_count(tabs));
    try testing.expectEqualStrings(
        "two",
        platform_windows.command_line_argument_at(tabs, 2, &buffer).?,
    );

    const empty = wide_of("", &wide);
    try testing.expectEqual(@as(u32, 0), platform_windows.command_line_argument_count(empty));
    try testing.expect(platform_windows.command_line_argument_at(empty, 0, &buffer) == null);

    var small: [2]u8 = undefined;
    try testing.expect(platform_windows.command_line_argument_at(simple, 1, &small) == null);
}

//
// Checks a command line argument with a surrogate pair comes out as the character's
// WTF-8, and a lone surrogate as its own WTF-8 sequence.
//
test "command line arguments convert UTF-16 to WTF-8" {
    var buffer: [64]u8 = undefined;
    const pair = [_]u16{ 'p', ' ', 0xD83D, 0xDE00 };
    try testing.expectEqualStrings(
        "\xf0\x9f\x98\x80",
        platform_windows.command_line_argument_at(&pair, 1, &buffer).?,
    );
    const lone = [_]u16{ 'p', ' ', 0xD800, 'x' };
    try testing.expectEqualStrings(
        "\xed\xa0\x80x",
        platform_windows.command_line_argument_at(&lone, 1, &buffer).?,
    );
}

//
// Checks the kept file mode mask returns the previous value and keeps only the low nine
// bits, and puts the mask back as it found it.
//
test "file_mode_mask keeps the previous mask" {
    const previous = platform_windows.file_mode_mask(0o7777);
    try testing.expectEqual(@as(u32, 0o777), platform_windows.file_mode_mask(previous));
}


//
// Checks the CreateFileW parameters the open flags translate into: the access bits for
// reading, writing and appending, the disposition for creating, truncating and
// exclusive opens, the write-through and reparse flags, the read-only attribute of a
// created file whose mode has no owner write bit, and a refusal for no access, an
// unknown bit and exclusive without create.
//
test "__file_open_parameters translates the file_open bits" {
    var access: u32 = 0;
    var disposition: u32 = 0;
    var flag_bits: u32 = 0;
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.__file_open_parameters(
            platform.file_open_read,
            0o666,
            &access,
            &disposition,
            &flag_bits,
        ),
    );
    try testing.expectEqual(platform_windows.access_generic_read, access);
    try testing.expectEqual(platform_windows.open_existing, disposition);
    try testing.expect(flag_bits & platform_windows.flag_backup_semantics != 0);

    const appending = platform.file_open_write | platform.file_open_append |
        platform.file_open_create;
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.__file_open_parameters(
            appending,
            0o444,
            &access,
            &disposition,
            &flag_bits,
        ),
    );
    try testing.expect(access & platform_windows.access_append_data != 0);
    try testing.expect(access & platform_windows.access_generic_write == 0);
    try testing.expectEqual(platform_windows.open_always, disposition);
    try testing.expect(flag_bits & platform_windows.attribute_readonly != 0);

    const exclusive = platform.file_open_write | platform.file_open_create |
        platform.file_open_exclusive | platform.file_open_sync |
        platform.file_open_nofollow;
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.__file_open_parameters(
            exclusive,
            0o666,
            &access,
            &disposition,
            &flag_bits,
        ),
    );
    try testing.expectEqual(platform_windows.create_new, disposition);
    try testing.expect(flag_bits & platform_windows.flag_write_through != 0);
    try testing.expect(flag_bits & platform_windows.flag_open_reparse_point != 0);

    const truncating = platform.file_open_write | platform.file_open_truncate;
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.__file_open_parameters(
            truncating,
            0o666,
            &access,
            &disposition,
            &flag_bits,
        ),
    );
    try testing.expectEqual(platform_windows.truncate_existing, disposition);

    try testing.expectEqual(
        @as(i32, 87),
        platform_windows.__file_open_parameters(0, 0o666, &access, &disposition, &flag_bits),
    );
    try testing.expectEqual(
        @as(i32, 87),
        platform_windows.__file_open_parameters(
            1024,
            0o666,
            &access,
            &disposition,
            &flag_bits,
        ),
    );
    try testing.expectEqual(
        @as(i32, 87),
        platform_windows.__file_open_parameters(
            platform.file_open_write | platform.file_open_exclusive,
            0o666,
            &access,
            &disposition,
            &flag_bits,
        ),
    );
}

//
// Checks the mode built from Windows attributes for a file, a read-only file, a
// directory, a symbolic link, a junction and a pipe, and the directory entry type bits
// for the same kinds.
//
test "modes are built from Windows attributes" {
    const file = platform_windows.__file_mode_from_attributes(
        platform_windows.attribute_normal,
        0,
        platform_windows.file_type_disk,
    );
    try testing.expectEqual(@as(u32, 0o100777), file);
    const readonly = platform_windows.__file_mode_from_attributes(
        platform_windows.attribute_readonly,
        0,
        platform_windows.file_type_disk,
    );
    try testing.expectEqual(@as(u32, 0o100555), readonly);
    const directory = platform_windows.__file_mode_from_attributes(
        platform_windows.attribute_directory,
        0,
        platform_windows.file_type_disk,
    );
    try testing.expectEqual(@as(u32, 0o040777), directory);
    const link = platform_windows.__file_mode_from_attributes(
        platform_windows.attribute_reparse_point,
        platform_windows.reparse_tag_symlink,
        platform_windows.file_type_disk,
    );
    try testing.expectEqual(@as(u32, 0o120777), link);
    const junction = platform_windows.__file_mode_from_attributes(
        platform_windows.attribute_directory | platform_windows.attribute_reparse_point,
        platform_windows.reparse_tag_mount_point,
        platform_windows.file_type_disk,
    );
    try testing.expectEqual(@as(u32, 0o040777), junction);
    const pipe = platform_windows.__file_mode_from_attributes(
        0,
        0,
        platform_windows.file_type_pipe,
    );
    try testing.expectEqual(@as(u32, 0o010777), pipe);

    try testing.expectEqual(
        @as(u32, 0o120000),
        platform_windows.__directory_entry_type_mode(
            platform_windows.attribute_reparse_point,
            platform_windows.reparse_tag_symlink,
        ),
    );
    try testing.expectEqual(
        @as(u32, 0o040000),
        platform_windows.__directory_entry_type_mode(
            platform_windows.attribute_directory,
            0,
        ),
    );
    try testing.expectEqual(
        @as(u32, 0o100000),
        platform_windows.__directory_entry_type_mode(
            platform_windows.attribute_normal,
            0,
        ),
    );
}

//
// Checks the FILETIME conversions at the epoch, before it and at a time with
// nanoseconds past the 100-nanosecond unit, the directory descriptor encoding, the
// search pattern, the volume root of drive and UNC paths, the substitute name prefix
// and the block count division.
//
test "times, directory descriptors, patterns and volume roots" {
    try testing.expectEqual(
        @as(i64, 0),
        platform_windows.__file_time_nanoseconds(
            platform_windows.filetime_epoch_offset,
        ),
    );
    try testing.expectEqual(
        platform_windows.filetime_epoch_offset,
        platform_windows.__nanoseconds_file_time(0),
    );
    const wanted: i64 = 1_700_000_000_123_456_789;
    const file_time = platform_windows.__nanoseconds_file_time(wanted);
    try testing.expectEqual(
        @as(i64, 1_700_000_000_123_456_700),
        platform_windows.__file_time_nanoseconds(file_time),
    );
    // The earliest time an i64 of nanoseconds holds is in 1678, after 1601, so its
    // FILETIME count is still positive.
    try testing.expectEqual(
        @as(u64, 24211015631452241),
        platform_windows.__nanoseconds_file_time(std.math.minInt(i64)),
    );

    const descriptor = platform_windows.__directory_descriptor(3);
    try testing.expect(descriptor > 0);
    try testing.expect(platform_windows.__directory_slot_of(descriptor) == null);
    try testing.expect(platform_windows.__directory_slot_of(42) == null);
    const slot = platform_windows.__directory_slot_reserve().?;
    const reserved = platform_windows.__directory_descriptor(slot.index);
    try testing.expect(platform_windows.__directory_slot_of(reserved) == slot);
    var imports = std.mem.zeroes([platform.windows_imports.len]u64);
    platform_windows.__directory_slot_release(&imports, slot);
    try testing.expect(platform_windows.__directory_slot_of(reserved) == null);

    var pattern_buffer: [64]u8 = undefined;
    try testing.expectEqualStrings(
        "C:\\directory\\*",
        platform_windows.__directory_pattern("C:\\directory", &pattern_buffer),
    );
    try testing.expectEqualStrings(
        "C:\\*",
        platform_windows.__directory_pattern("C:\\", &pattern_buffer),
    );
    try testing.expectEqualStrings(
        "C:*",
        platform_windows.__directory_pattern("C:", &pattern_buffer),
    );
    var root_buffer: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "C:\\",
        platform_windows.__file_volume_root("C:\\directory\\file.txt", &root_buffer),
    );
    try testing.expectEqualStrings(
        "\\\\server\\share\\",
        platform_windows.__file_volume_root("\\\\server\\share\\file.txt", &root_buffer),
    );
    try testing.expectEqualStrings(
        "relative\\file.txt",
        platform_windows.__file_volume_root("relative\\file.txt", &root_buffer),
    );

    const substitute = [_]u16{ '\\', '?', '?', '\\', 'C', ':', '\\', 'f' };
    try testing.expectEqualSlices(
        u16,
        &.{ 'C', ':', '\\', 'f' },
        platform_windows.__reparse_substitute_name(&substitute),
    );
    try testing.expectEqual(@as(i64, 3), platform_windows.__file_block_count(12288, 4096));
    try testing.expectEqual(@as(i64, 2), platform_windows.__file_block_count(12287, 4096));
}

//
// The error code the fake Windows functions below report, and the values they were
// called with, so the test can check the calls the file functions make through the
// imports table.
//
var fake_error_code: u32 = 0;
var fake_create_access: u32 = 0;
var fake_closed_handle: u64 = 0;

//
// A fake CreateFileW that records its access bits and returns handle 4242.
//
fn fake_create_file(
    path: [*:0]const u16,
    access: u32,
    share: u32,
    security: ?*anyopaque,
    disposition: u32,
    flags: u32,
    template: u64,
) callconv(platform_windows.windows_call) u64 {
    _ = path;
    _ = share;
    _ = security;
    _ = disposition;
    _ = flags;
    _ = template;
    fake_create_access = access;
    return 4242;
}

//
// A fake CloseHandle that records its handle and succeeds.
//
fn fake_close_handle(handle: u64) callconv(platform_windows.windows_call) i32 {
    fake_closed_handle = handle;
    return 1;
}

//
// A fake GetLastError that returns the test's error code.
//
fn fake_get_last_error() callconv(platform_windows.windows_call) u32 {
    return fake_error_code;
}

//
// A fake GetFileInformationByHandle that fills a regular file of size 678 on volume 7
// with file index 99.
//
fn fake_file_information(
    handle: u64,
    information: *platform_windows.FileInformation,
) callconv(platform_windows.windows_call) i32 {
    _ = handle;
    information.* = std.mem.zeroes(platform_windows.FileInformation);
    information.attributes = platform_windows.attribute_normal;
    information.creation_time = platform_windows.filetime_epoch_offset;
    information.access_time = platform_windows.filetime_epoch_offset;
    information.write_time = platform_windows.filetime_epoch_offset;
    information.volume_serial_number = 7;
    information.size_low = 678;
    information.link_count = 1;
    information.index_low = 99;
    return 1;
}

//
// A fake GetFileType that reports a disk file.
//
fn fake_file_type(handle: u64) callconv(platform_windows.windows_call) u32 {
    _ = handle;
    return platform_windows.file_type_disk;
}

//
// Checks the file functions call through the imports table: opening a file for reading
// returns its handle, stating it converts the information the table's functions fill,
// closing it closes the handle, and a directory descriptor that names no open
// directory is an invalid handle to read entries from.
//
test "file functions call through the imports table" {
    var imports = std.mem.zeroes([platform.windows_imports.len]u64);
    imports[platform.windows_index.CreateFileW] = @intFromPtr(&fake_create_file);
    imports[platform.windows_index.CloseHandle] = @intFromPtr(&fake_close_handle);
    imports[platform.windows_index.GetLastError] = @intFromPtr(&fake_get_last_error);
    imports[platform.windows_index.GetFileInformationByHandle] =
        @intFromPtr(&fake_file_information);
    imports[platform.windows_index.GetFileType] = @intFromPtr(&fake_file_type);
    var fd: i64 = -1;
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.file_open(
            &imports,
            "file.txt",
            platform.file_open_read,
            0o666,
            &fd,
        ),
    );
    try testing.expectEqual(@as(i64, 4242), fd);
    try testing.expectEqual(
        platform_windows.access_generic_read,
        fake_create_access,
    );
    var status: platform.FileStat = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.file_stat_fd(&imports, fd, &status),
    );
    try testing.expectEqual(@as(u64, 7), status.dev);
    try testing.expectEqual(@as(u64, 99), status.ino);
    try testing.expectEqual(@as(u32, 0o100777), status.mode);
    try testing.expectEqual(@as(i64, 678), status.size);
    try testing.expectEqual(@as(i64, 4096), status.blksize);
    try testing.expectEqual(@as(i32, 0), platform_windows.file_close(&imports, fd));
    try testing.expectEqual(@as(u64, 4242), fake_closed_handle);

    var name_buffer: [64]u8 = undefined;
    var entry: platform.DirectoryEntry = undefined;
    var done = false;
    try testing.expectEqual(
        @as(i32, 6),
        platform_windows.file_read_directory(
            &imports,
            fd,
            &name_buffer,
            &entry,
            &done,
        ),
    );
    try testing.expectEqual(@as(i32, 50), platform_windows.file_chown(
        &imports,
        "file.txt",
        1000,
        1000,
        true,
    ));
}
