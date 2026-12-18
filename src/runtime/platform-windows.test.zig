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

//
// Checks apply_terminal_mode clears line, echo and processed input, with
// virtual terminal input set in mode 3 alone, and the size and mode
// workings refuse a handle that is no console while mode zero with no
// saved mode does no work.
//
test "terminal mode changes a console mode and refuses no console" {
    //
    // Every mode bit set gives the cleared input bits, and mode 3 adds
    // virtual terminal input.
    //
    try testing.expectEqual(
        @as(u32, 0xfffffff8),
        platform_windows.apply_terminal_mode(0xffffffff, 2),
    );
    try testing.expectEqual(
        @as(u32, 0xfffffff8),
        platform_windows.apply_terminal_mode(0xffffffff, 3),
    );
    try testing.expectEqual(
        @as(u32, 0x0200),
        platform_windows.apply_terminal_mode(0, 3),
    );
    try testing.expectEqual(
        @as(u32, 0),
        platform_windows.apply_terminal_mode(0, 2),
    );
    var imports = std.mem.zeroes([platform.windows_imports.len]u64);
    var columns: u32 = 0;
    var rows: u32 = 0;
    try testing.expectEqual(
        @as(i32, -25),
        platform_windows.terminal_size(&imports, 0, &columns, &rows),
    );
    var saved: [72]u8 = std.mem.zeroes([72]u8);
    var saved_valid = false;
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.terminal_set_mode(&imports, 0, 0, &saved, &saved_valid),
    );
    try testing.expectEqual(
        @as(i32, -25),
        platform_windows.terminal_set_mode(&imports, 0, 3, &saved, &saved_valid),
    );
}

//
// The values the fake Winsock functions below were called with and the counts and flags
// that steer them, so the test can check the calls dns_exchange makes through the
// imports table.
//
var fake_wsa_version: u16 = 0;
var fake_wsa_startup_error: i32 = 0;
var fake_wsa_family: i32 = 0;
var fake_wsa_sent_address: [28]u8 = std.mem.zeroes([28]u8);
var fake_wsa_sent_length: i32 = 0;
var fake_wsa_select_seconds: i32 = 0;
var fake_wsa_select_microseconds: i32 = 0;
var fake_wsa_select_ready: bool = true;
var fake_wsa_receive_count: u32 = 0;
var fake_wsa_socket_fails: bool = false;
var fake_wsa_error_code: i32 = 0;
var fake_wsa_closed_socket: u64 = 0;
var fake_wsa_clock_ticks: i64 = 0;

//
// A fake QueryPerformanceCounter that fills the test's tick count and moves it on by
// 100 milliseconds a call at the fake frequency of a billion ticks a second, so a wait
// in dns_exchange runs down without real time passing.
//
fn fake_wsa_counter(ticks: *i64) callconv(platform_windows.windows_call) i32 {
    ticks.* = fake_wsa_clock_ticks;
    fake_wsa_clock_ticks += 100 * std.time.ns_per_ms;
    return 1;
}

//
// A fake QueryPerformanceFrequency that reports a billion ticks a second.
//
fn fake_wsa_frequency(ticks: *i64) callconv(platform_windows.windows_call) i32 {
    ticks.* = std.time.ns_per_s;
    return 1;
}

//
// A fake WSAStartup that records the version asked for and returns the test's error
// code, zero for success.
//
fn fake_wsa_startup(
    version: u16,
    data: *platform_windows.WsaData,
) callconv(platform_windows.windows_call) i32 {
    _ = data;
    fake_wsa_version = version;
    return fake_wsa_startup_error;
}

//
// A fake socket that records the family and returns socket 4243, or INVALID_SOCKET
// when the test sets the failure flag.
//
fn fake_wsa_socket(
    family: i32,
    socket_type: i32,
    protocol: i32,
) callconv(platform_windows.windows_call) u64 {
    _ = socket_type;
    _ = protocol;
    fake_wsa_family = family;
    if (fake_wsa_socket_fails) {
        return platform_windows.invalid_socket;
    }
    return 4243;
}

//
// A fake sendto that records the destination socket address and its length and reports
// the whole query sent.
//
fn fake_wsa_sendto(
    socket_value: u64,
    bytes: [*]const u8,
    length: i32,
    flags: i32,
    address: [*]const u8,
    address_length: i32,
) callconv(platform_windows.windows_call) i32 {
    _ = socket_value;
    _ = bytes;
    _ = flags;
    const count: u32 = @intCast(address_length);
    @memcpy(fake_wsa_sent_address[0..count], address[0..count]);
    fake_wsa_sent_length = address_length;
    return length;
}

//
// A fake select that records its timeout and reports the socket ready to read, or
// reports no socket ready when the test clears the ready flag.
//
fn fake_wsa_select(
    count: i32,
    read_set: *platform_windows.FdSet,
    write_set: ?*platform_windows.FdSet,
    except_set: ?*platform_windows.FdSet,
    timeout: *const platform_windows.Timeval,
) callconv(platform_windows.windows_call) i32 {
    _ = count;
    _ = write_set;
    _ = except_set;
    fake_wsa_select_seconds = timeout.seconds;
    fake_wsa_select_microseconds = timeout.microseconds;
    if (!fake_wsa_select_ready) {
        return 0;
    }
    if (read_set.count != 1 or read_set.sockets[0] != 4243) {
        return -1;
    }
    return 1;
}

//
// A fake recvfrom that first fails with WSAECONNRESET, then returns a datagram from
// another port and then the response from the address the query was sent to, so the
// test can check dns_exchange waits past the first two.
//
fn fake_wsa_recvfrom(
    socket_value: u64,
    bytes: [*]u8,
    length: i32,
    flags: i32,
    address: [*]u8,
    address_length: *i32,
) callconv(platform_windows.windows_call) i32 {
    _ = socket_value;
    _ = length;
    _ = flags;
    fake_wsa_receive_count += 1;
    if (fake_wsa_receive_count == 1) {
        fake_wsa_error_code = platform_windows.error_wsa_connection_reset;
        return -1;
    }
    @memcpy(
        address[0..@intCast(fake_wsa_sent_length)],
        fake_wsa_sent_address[0..@intCast(fake_wsa_sent_length)],
    );
    address_length.* = fake_wsa_sent_length;
    if (fake_wsa_receive_count == 2) {
        address[3] += 1;
        @memcpy(bytes[0..5], "stray");
        return 5;
    }
    @memcpy(bytes[0..6], "answer");
    return 6;
}

//
// A fake closesocket that records its socket and succeeds.
//
fn fake_wsa_closesocket(socket_value: u64) callconv(platform_windows.windows_call) i32 {
    fake_wsa_closed_socket = socket_value;
    return 0;
}

//
// A fake WSAGetLastError that returns the test's Winsock error code.
//
fn fake_wsa_get_last_error() callconv(platform_windows.windows_call) i32 {
    return fake_wsa_error_code;
}

//
// Checks dns_exchange calls through the imports table: WSAStartup is called for
// Winsock 2.2, an IPv6 server is reached with family 23, a connection reset report and a
// datagram from another port are waited past, the response is returned and the socket
// is closed. A select that reports no socket ready is the timeout return, -1. A socket
// that fails returns the negative of the errno its Winsock error maps to, and a
// WSAStartup failure with no mapping returns the negative of its own code, as
// __dns_error_number maps the codes it knows and leaves the rest.
//
test "dns_exchange calls through the imports table" {
    var imports = std.mem.zeroes([platform.windows_imports.len]u64);
    imports[platform.windows_index.QueryPerformanceCounter] =
        @intFromPtr(&fake_wsa_counter);
    imports[platform.windows_index.QueryPerformanceFrequency] =
        @intFromPtr(&fake_wsa_frequency);
    imports[platform.windows_index.WSAStartup] = @intFromPtr(&fake_wsa_startup);
    imports[platform.windows_index.socket] = @intFromPtr(&fake_wsa_socket);
    imports[platform.windows_index.sendto] = @intFromPtr(&fake_wsa_sendto);
    imports[platform.windows_index.recvfrom] = @intFromPtr(&fake_wsa_recvfrom);
    imports[platform.windows_index.closesocket] = @intFromPtr(&fake_wsa_closesocket);
    imports[platform.windows_index.select] = @intFromPtr(&fake_wsa_select);
    imports[platform.windows_index.WSAGetLastError] =
        @intFromPtr(&fake_wsa_get_last_error);

    fake_wsa_clock_ticks = 0;
    fake_wsa_startup_error = 0;
    fake_wsa_select_ready = true;
    fake_wsa_receive_count = 0;
    fake_wsa_socket_fails = false;
    const ipv6 = platform.parse_dns_server_address("::1").?;
    var response: [64]u8 = undefined;
    const count = platform_windows.dns_exchange(
        &imports,
        &ipv6,
        53,
        "query",
        &response,
        5000,
    );
    try testing.expectEqual(@as(i64, 6), count);
    try testing.expectEqualStrings("answer", response[0..6]);
    try testing.expectEqual(@as(u16, 0x0202), fake_wsa_version);
    try testing.expectEqual(@as(i32, 23), fake_wsa_family);
    try testing.expectEqual(@as(i32, 28), fake_wsa_sent_length);
    try testing.expectEqualSlices(u8, &.{ 23, 0, 0, 53 }, fake_wsa_sent_address[0..4]);
    try testing.expectEqual(@as(u32, 3), fake_wsa_receive_count);
    try testing.expectEqual(@as(u64, 4243), fake_wsa_closed_socket);
    try testing.expect(fake_wsa_select_seconds >= 0);
    try testing.expect(fake_wsa_select_seconds <= 5);

    fake_wsa_select_ready = false;
    fake_wsa_receive_count = 0;
    const ipv4 = platform.parse_dns_server_address("192.0.2.53").?;
    try testing.expectEqual(
        @as(i64, -1),
        platform_windows.dns_exchange(&imports, &ipv4, 53, "query", &response, 250),
    );
    try testing.expectEqual(@as(i32, 2), fake_wsa_family);
    try testing.expectEqual(@as(i32, 16), fake_wsa_sent_length);
    try testing.expectEqualSlices(u8, &.{ 2, 0, 0, 53 }, fake_wsa_sent_address[0..4]);
    try testing.expectEqual(@as(u32, 0), fake_wsa_receive_count);

    fake_wsa_socket_fails = true;
    fake_wsa_error_code = 10013;
    try testing.expectEqual(
        @as(i64, -13),
        platform_windows.dns_exchange(&imports, &ipv4, 53, "query", &response, 250),
    );
    fake_wsa_socket_fails = false;
    fake_wsa_startup_error = 10093;
    try testing.expectEqual(
        @as(i64, -10093),
        platform_windows.dns_exchange(&imports, &ipv4, 53, "query", &response, 250),
    );
    fake_wsa_startup_error = 0;

    try testing.expectEqual(@as(i64, -111), platform_windows.__dns_error_number(10061));
    try testing.expectEqual(@as(i64, -90), platform_windows.__dns_error_number(10040));
    try testing.expectEqual(@as(i64, -11), platform_windows.__dns_error_number(10035));
    try testing.expectEqual(@as(i64, -9999), platform_windows.__dns_error_number(9999));
}

//
// Checks the command line quoting a child process is started with: an argument with no
// special character is written as it is, an empty argument and one with a space or a
// tab are quoted, a quote inside is escaped and backslashes before a quote or the
// closing quote are doubled, which is the quoting the C runtime reader undoes.
//
test "child argument quoting" {
    var buffer: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "echo",
        platform_windows.__child_quote_argument("echo", &buffer).?,
    );
    try testing.expectEqualStrings(
        "\"\"",
        platform_windows.__child_quote_argument("", &buffer).?,
    );
    try testing.expectEqualStrings(
        "\"a b\"",
        platform_windows.__child_quote_argument("a b", &buffer).?,
    );
    try testing.expectEqualStrings(
        "\"a\tb\"",
        platform_windows.__child_quote_argument("a\tb", &buffer).?,
    );
    try testing.expectEqualStrings(
        "\"a\\\"b\"",
        platform_windows.__child_quote_argument("a\"b", &buffer).?,
    );
    try testing.expectEqualStrings(
        "\"a b\\\\\"",
        platform_windows.__child_quote_argument("a b\\", &buffer).?,
    );
    try testing.expectEqualStrings(
        "C:\\bin\\echo.exe",
        platform_windows.__child_quote_argument("C:\\bin\\echo.exe", &buffer).?,
    );
    try testing.expectEqualStrings(
        "\"a\\\\\\\"b\"",
        platform_windows.__child_quote_argument("a\\\"b", &buffer).?,
    );
    var small: [3]u8 = undefined;
    try testing.expect(platform_windows.__child_quote_argument("a b", &small) == null);
}

//
// Checks the file lookup helpers: which names have an extension, which are batch files,
// the extensions tried in order, the candidate path built from a directory, the working
// directory and a quoted PATH element, and the environment name and value reading the
// PATH and COMSPEC lookup and the environment block sorting use.
//
test "child file lookup helpers" {
    try testing.expect(platform_windows.__child_has_extension("echo.exe"));
    try testing.expect(platform_windows.__child_has_extension("C:\\bin\\echo.exe"));
    try testing.expect(!platform_windows.__child_has_extension("echo"));
    try testing.expect(!platform_windows.__child_has_extension("C:\\bin.d\\echo"));
    try testing.expect(!platform_windows.__child_has_extension(".echo"));
    try testing.expect(platform_windows.__child_is_batch_file("npm.cmd"));
    try testing.expect(platform_windows.__child_is_batch_file("RUN.BAT"));
    try testing.expect(!platform_windows.__child_is_batch_file("echo.exe"));
    try testing.expectEqualStrings(".com", platform_windows.__child_extension_at(0).?);
    try testing.expectEqualStrings(".exe", platform_windows.__child_extension_at(1).?);
    try testing.expectEqualStrings(".bat", platform_windows.__child_extension_at(2).?);
    try testing.expectEqualStrings(".cmd", platform_windows.__child_extension_at(3).?);
    try testing.expect(platform_windows.__child_extension_at(4) == null);

    var buffer: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "C:\\bin\\echo.exe",
        platform_windows.__child_candidate_text("C:\\bin", "echo", ".exe", &buffer).?,
    );
    try testing.expectEqualStrings(
        "C:\\bin\\echo.exe",
        platform_windows.__child_candidate_text("C:\\bin\\", "echo", ".exe", &buffer).?,
    );
    try testing.expectEqualStrings(
        ".\\echo.exe",
        platform_windows.__child_candidate_text("", "echo", ".exe", &buffer).?,
    );
    try testing.expectEqualStrings(
        "C:\\bin\\echo.exe",
        platform_windows.__child_candidate_text("\"C:\\bin\"", "echo", ".exe", &buffer).?,
    );

    const entries = [_][]const u8{ "Path=C:\\bin", "COMSPEC=C:\\cmd.exe", "A=1" };
    try testing.expectEqualStrings(
        "C:\\bin",
        platform_windows.__child_environment_value(&entries, "PATH").?,
    );
    try testing.expectEqualStrings(
        "C:\\cmd.exe",
        platform_windows.__child_environment_value(&entries, "comspec").?,
    );
    try testing.expect(platform_windows.__child_environment_value(&entries, "HOME") == null);
    try testing.expectEqualStrings(
        "Path",
        platform_windows.__child_environment_name("Path=C:\\bin"),
    );
    try testing.expectEqualStrings(
        "=C:",
        platform_windows.__child_environment_name("=C:=C:\\work"),
    );
    const sort: platform_windows.ChildEnvironmentSort = .{
        .entries = &.{ "B=2", "a=1" },
        .extra = null,
    };
    try testing.expect(platform_windows.__child_environment_less_than(sort, 1, 0));
    try testing.expect(!platform_windows.__child_environment_less_than(sort, 0, 1));
    try testing.expectEqual(
        @as(usize, 104),
        @sizeOf(platform_windows.StartupInfo),
    );
    try testing.expectEqual(
        @as(usize, 80),
        @offsetOf(platform_windows.StartupInfo, "standard_input"),
    );
}

//
// A fake OpenProcess that returns a handle and records the access it was asked for.
//
var fake_open_process_access: u32 = 0;

fn fake_open_process(
    access: u32,
    inherit: i32,
    pid: u32,
) callconv(platform_windows.windows_call) u64 {
    _ = inherit;
    _ = pid;
    fake_open_process_access = access;
    return 777;
}

//
// A fake WaitForSingleObject that reports the process ended and records the timeout.
//
var fake_wait_timeout: u32 = 0;

fn fake_wait_for_single_object(
    handle: u64,
    timeout: u32,
) callconv(platform_windows.windows_call) u32 {
    _ = handle;
    fake_wait_timeout = timeout;
    return platform_windows.wait_object_zero;
}

//
// A fake GetExitCodeProcess that reports exit code 7.
//
fn fake_get_exit_code_process(
    handle: u64,
    exit_code: *u32,
) callconv(platform_windows.windows_call) i32 {
    _ = handle;
    exit_code.* = 7;
    return 1;
}

//
// A fake SetNamedPipeHandleState that records the mode it was given.
//
var fake_pipe_mode: u32 = 99;

fn fake_set_named_pipe_handle_state(
    handle: u64,
    mode: ?*u32,
    maximum: ?*u32,
    timeout: ?*u32,
) callconv(platform_windows.windows_call) i32 {
    _ = handle;
    _ = maximum;
    _ = timeout;
    fake_pipe_mode = mode.?.*;
    return 1;
}

//
// Checks the child process functions call through the imports table: waiting opens the
// process by id with the access the wait needs, waits with no timeout for a blocking
// wait and reports the exit code, setting a pipe nonblocking passes the nowait mode,
// and the imports the child functions need are at the indexes the table gives them.
//
test "child process functions call through the imports table" {
    var imports = std.mem.zeroes([platform.windows_imports.len]u64);
    imports[platform.windows_index.OpenProcess] = @intFromPtr(&fake_open_process);
    imports[platform.windows_index.WaitForSingleObject] =
        @intFromPtr(&fake_wait_for_single_object);
    imports[platform.windows_index.GetExitCodeProcess] =
        @intFromPtr(&fake_get_exit_code_process);
    imports[platform.windows_index.CloseHandle] = @intFromPtr(&fake_close_handle);
    imports[platform.windows_index.GetLastError] = @intFromPtr(&fake_get_last_error);
    imports[platform.windows_index.SetNamedPipeHandleState] =
        @intFromPtr(&fake_set_named_pipe_handle_state);
    var exit: platform.ChildExit = .{
        .exited = false,
        .code = 0,
        .signal = 0,
    };
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.child_wait(&imports, 4242, true, &exit),
    );
    try testing.expect(exit.exited);
    try testing.expectEqual(@as(i32, 7), exit.code);
    try testing.expectEqual(@as(u32, 0), exit.signal);
    try testing.expectEqual(@as(u32, 0xffff_ffff), fake_wait_timeout);
    try testing.expect(
        fake_open_process_access & platform_windows.process_synchronize != 0,
    );
    try testing.expectEqual(
        @as(i32, 87),
        platform_windows.child_wait(&imports, -1, true, &exit),
    );
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.child_set_nonblocking(&imports, 4242, true),
    );
    try testing.expectEqual(platform_windows.pipe_nowait, fake_pipe_mode);
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.child_set_nonblocking(&imports, 4242, false),
    );
    try testing.expectEqual(platform_windows.pipe_wait, fake_pipe_mode);
    try testing.expectEqualStrings(
        "CreateProcessW",
        platform.windows_imports[platform.windows_index.CreateProcessW].name,
    );
    try testing.expectEqualStrings(
        "SetNamedPipeHandleState",
        platform.windows_imports[platform.windows_index.SetNamedPipeHandleState].name,
    );
}


//
// Checks the socket address conversion: IPv4, IPv6 with the family Windows numbers 23, a
// Unix domain path, a refusal for an abstract path and a path past 107 bytes, and an
// address of a family the interface does not report.
//
test "__socket_address and __socket_endpoint_from round-trip" {
    var buffer: [platform_windows.socket_address_length]u8 = undefined;
    var length: u32 = 0;
    var endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 4;
    endpoint.port = 8080;
    @memcpy(endpoint.bytes[0..4], &[_]u8{ 192, 0, 2, 1 });
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.__socket_address(&endpoint, &buffer, &length),
    );
    try testing.expectEqual(@as(u32, 16), length);
    try testing.expectEqual(@as(u8, 2), buffer[0]);
    var read_back: platform.SocketEndpoint = undefined;
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.__socket_endpoint_from(&buffer, length, &read_back),
    );
    try testing.expectEqual(@as(u32, 8080), read_back.port);
    try testing.expectEqualSlices(u8, &.{ 192, 0, 2, 1 }, read_back.bytes[0..4]);

    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.family = 6;
    endpoint.port = 443;
    endpoint.flowlabel = 0xabcde;
    endpoint.scope_id = 7;
    endpoint.bytes[0] = 0xfe;
    endpoint.bytes[1] = 0x80;
    endpoint.bytes[15] = 1;
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.__socket_address(&endpoint, &buffer, &length),
    );
    try testing.expectEqual(@as(u32, 28), length);
    try testing.expectEqual(@as(u8, 23), buffer[0]);
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.__socket_endpoint_from(&buffer, length, &read_back),
    );
    try testing.expectEqual(@as(u32, 6), read_back.family);
    try testing.expectEqual(@as(u32, 0xabcde), read_back.flowlabel);
    try testing.expectEqual(@as(u32, 7), read_back.scope_id);

    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    @memcpy(endpoint.path[0..13], "C:\\tmp\\a.sock");
    endpoint.path_length = 13;
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.__socket_address(&endpoint, &buffer, &length),
    );
    try testing.expectEqual(@as(u32, 16), length);
    try testing.expectEqual(
        @as(i32, 0),
        platform_windows.__socket_endpoint_from(&buffer, length, &read_back),
    );
    try testing.expectEqualStrings(
        "C:\\tmp\\a.sock",
        read_back.path[0..read_back.path_length],
    );

    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    endpoint.path[1] = 'a';
    endpoint.path_length = 2;
    try testing.expectEqual(
        platform_windows.socket_error_invalid_argument,
        platform_windows.__socket_address(&endpoint, &buffer, &length),
    );
    endpoint = std.mem.zeroes(platform.SocketEndpoint);
    @memset(&endpoint.path, 'a');
    endpoint.path_length = 108;
    try testing.expectEqual(
        platform_windows.socket_error_name_too_long,
        platform_windows.__socket_address(&endpoint, &buffer, &length),
    );
    @memset(&buffer, 0);
    buffer[0] = 99;
    try testing.expectEqual(
        platform_windows.socket_error_family_not_supported,
        platform_windows.__socket_endpoint_from(&buffer, 16, &read_back),
    );
}

//
// Checks the Windows socket error mapping: the codes a caller compares against map to
// the Linux errno of the same meaning, a code with no such errno is EIO, and the
// kernel32 codes the socket functions read map the same way.
//
test "Windows socket errors map to Linux errno values" {
    try testing.expectEqual(@as(i32, 11), platform_windows.__socket_errno_from_wsa(10035));
    try testing.expectEqual(@as(i32, 115), platform_windows.__socket_errno_from_wsa(10036));
    try testing.expectEqual(@as(i32, 111), platform_windows.__socket_errno_from_wsa(10061));
    try testing.expectEqual(@as(i32, 104), platform_windows.__socket_errno_from_wsa(10054));
    try testing.expectEqual(@as(i32, 98), platform_windows.__socket_errno_from_wsa(10048));
    try testing.expectEqual(@as(i32, 107), platform_windows.__socket_errno_from_wsa(10057));
    try testing.expectEqual(@as(i32, 88), platform_windows.__socket_errno_from_wsa(10038));
    try testing.expectEqual(@as(i32, 97), platform_windows.__socket_errno_from_wsa(10047));
    try testing.expectEqual(@as(i32, 5), platform_windows.__socket_errno_from_wsa(10999));
    try testing.expectEqual(@as(i32, 9), platform_windows.__socket_errno_from_windows(6));
    try testing.expectEqual(@as(i32, 13), platform_windows.__socket_errno_from_windows(5));
    try testing.expectEqual(@as(i32, 22), platform_windows.__socket_errno_from_windows(87));
    try testing.expectEqual(@as(i32, 5), platform_windows.__socket_errno_from_windows(999));
}

//
// Checks the Windows poll translation, whose event bits differ from the POSIX ones:
// wanted bits become the POLLIN and POLLOUT bits of Windows, and revents become the
// ready bits, with a hangup both readable and in error.
//
test "Windows socket poll events and readiness translate" {
    try testing.expectEqual(@as(i16, 0), platform_windows.__socket_poll_events(0));
    try testing.expectEqual(
        @as(i16, 0x0300),
        platform_windows.__socket_poll_events(platform.socket_poll_read),
    );
    try testing.expectEqual(
        @as(i16, 0x0310),
        platform_windows.__socket_poll_events(
            platform.socket_poll_read | platform.socket_poll_write,
        ),
    );
    try testing.expectEqual(@as(u32, 0), platform_windows.__socket_poll_ready(0));
    try testing.expectEqual(
        platform.socket_poll_read,
        platform_windows.__socket_poll_ready(0x0100),
    );
    try testing.expectEqual(
        platform.socket_poll_write,
        platform_windows.__socket_poll_ready(0x0010),
    );
    try testing.expectEqual(
        platform.socket_poll_read | platform.socket_poll_error,
        platform_windows.__socket_poll_ready(0x0002),
    );
    try testing.expectEqual(
        platform.socket_poll_error,
        platform_windows.__socket_poll_ready(0x0004),
    );
}

//
// Checks __socket_resolve_error translates the Windows socket error codes of
// GetAddrInfoW into the negative EAI codes socket_resolve returns on every operating
// system.
//
test "__socket_resolve_error translates GetAddrInfoW codes" {
    try testing.expectEqual(@as(i32, -2), platform_windows.__socket_resolve_error(11001));
    try testing.expectEqual(@as(i32, -3), platform_windows.__socket_resolve_error(11002));
    try testing.expectEqual(@as(i32, -4), platform_windows.__socket_resolve_error(11003));
    try testing.expectEqual(@as(i32, -5), platform_windows.__socket_resolve_error(11004));
    try testing.expectEqual(@as(i32, -6), platform_windows.__socket_resolve_error(10047));
    try testing.expectEqual(@as(i32, -11), platform_windows.__socket_resolve_error(10093));
}
