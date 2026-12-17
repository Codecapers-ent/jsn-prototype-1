//
// Tests node-zip-core.zig: round trips through write_archive, parse and
// extract for stored, deflated, directory, symbolic link, commented and
// UTF-8 named entries; archives other writers produced, embedded below as
// hexadecimal (Node.js v26.15.0 createZipArchiveSync, Python zipfile with a
// data descriptor and with forced ZIP64, and Info-ZIP zip with an extended
// timestamp); the ZIP64 layout through the lowered threshold test form;
// prepended bytes; corrupt and unsupported archives; DOS time conversion at
// its edges; and allocation failure at every allocation point.
//
const std = @import("std");
const core = @import("node-zip-core.zig");

const testing = std.testing;

//
// Decodes a hexadecimal string into out and returns the filled slice, so a
// test writes an archive another writer produced in the form it was
// captured in.
//
fn bytes_from_hex(out: []u8, hex: []const u8) []u8 {
    assert(out.len * 2 >= hex.len);
    assert(@mod(hex.len, 2) == 0);
    const decoded = std.fmt.hexToBytes(out, hex) catch unreachable;
    return decoded;
}

const assert = std.debug.assert;

//
// Extracts entry from archive and checks the content equals expected, then
// frees the content, so a test states the content an entry must hold in one
// line.
//
fn expect_entry_content(archive: []const u8, entry: *const core.Entry, expected: []const u8) !void {
    assert(entry.size == expected.len);
    assert(archive.len > 0);
    const content = try core.extract(testing.allocator, archive, entry, 1_000_000);
    defer testing.allocator.free(content);
    try testing.expectEqualSlices(u8, expected, content);
}

//
// Writes entries with write_archive and parses the archive back, returning
// both for a test to check and free, so round trip tests share the setup.
// The entries borrow names and comments from the archive, which the caller
// frees after the entries.
//
fn write_and_parse(
    entries: []const core.WriteEntry,
) !struct { archive: []u8, parsed: []core.Entry } {
    assert(entries.len > 0);
    assert(entries[0].name.len > 0);
    const archive = try core.write_archive(testing.allocator, entries, .{});
    errdefer testing.allocator.free(archive);
    const parsed = try core.parse(testing.allocator, archive);
    return .{
        .archive = archive,
        .parsed = parsed,
    };
}

//
// An archive Node.js v26.15.0 createZipArchiveSync wrote from
// ZipEntry.createSync entries: a deflated file, a directory, a stored file
// with a comment, a UTF-8 named file and a symbolic link.
//
const node_archive_hex =
    "504b030414000008080083182250be6c40d00d00000068010000090000006865" ++
    "6c6c6f2e747874cb48cdc9c957c81825694c0200504b0304140000080000d2a5" ++
    "915d000000000000000000000000040000006469722f504b0304140000080000" ++
    "d2a5915dc241243503000000030000000a00000073746f7265642e7478746162" ++
    "63504b0304140000080000d2a5915d5f7fceca090000000900000011000000c3" ++
    "bc6ec3af636f64652de29c932e74787475746638206e616d65504b0304140000" ++
    "080000d2a5915dbbce60120900000009000000080000006c696e6b2e74787468" ++
    "656c6c6f2e747874504b0102140314000008080083182250be6c40d00d000000" ++
    "68010000090000000000000000000000a4810000000068656c6c6f2e74787450" ++
    "4b01021403140000080000d2a5915d0000000000000000000000000400000000" ++
    "00000000001000ed41340000006469722f504b01021403140000080000d2a591" ++
    "5dc241243503000000030000000a0000000800000000000000a4815600000073" ++
    "746f7265642e7478746869207468657265504b01021403140000080000d2a591" ++
    "5d5f7fceca0900000009000000110000000000000000000000a48181000000c3" ++
    "bc6ec3af636f64652de29c932e747874504b01021403140000080000d2a5915d" ++
    "bbce60120900000009000000080000000000000000000000ffa1b90000006c69" ++
    "6e6b2e747874504b050600000000050005001e010000e80000000000";

//
// An archive Python zipfile wrote to a stream it could not seek in, so the
// entry carries a data descriptor after its content and zero sizes in its
// local header.
//
const python_descriptor_archive_hex =
    "504b03041400080000000539a6520000000000000000000000000c0000007374" ++
    "7265616d65642e74787473747265616d656420646174612073747265616d6564" ++
    "20646174612073747265616d656420646174612073747265616d656420646174" ++
    "612073747265616d656420646174612073747265616d65642064617461207374" ++
    "7265616d656420646174612073747265616d656420646174612073747265616d" ++
    "656420646174612073747265616d6564206461746120504b0708d11085768c00" ++
    "00008c000000504b010214031400080000000539a652d11085768c0000008c00" ++
    "00000c000000000000000000000080010000000073747265616d65642e747874" ++
    "504b050600000000010001003a000000c60000000000";

//
// An archive Python zipfile wrote with ZIP64 forced for one small entry, so
// the local header sizes are sentinel values with the true sizes in a ZIP64
// extra field.
//
const python_zip64_archive_hex =
    "504b03042d0000000000a3204354ec6eca28ffffffffffffffff0c001400666f" ++
    "7263656436342e74787401001000140000000000000014000000000000007a69" ++
    "70363420666f7263656420636f6e74656e74504b01022d032d0000000000a320" ++
    "4354ec6eca2814000000140000000c0000000000000000000000800100000000" ++
    "666f7263656436342e747874504b050600000000010001003a00000052000000" ++
    "0000";

//
// An archive Info-ZIP zip wrote, carrying an extended timestamp extra field
// with an odd second the DOS fields cannot hold.
//
const infozip_archive_hex =
    "504b03040a0000000000c428644e06faf6e2150000001500000008001c00696e" ++
    "666f2e74787455540900033fb27c5c774a246b75780b00010400000000040000" ++
    "0000696e666f7a697020636f6e74656e7420686572650a504b01021e030a0000" ++
    "000000c428644e06faf6e21500000015000000080018000000000001000000b0" ++
    "8100000000696e666f2e74787455540500033fb27c5c75780b00010400000000" ++
    "0400000000504b050600000000010001004e000000570000000000";

test "dos date time conversion round trips and clamps at its edges" {
    const start = core.dos_date_time_from_unix(315_532_800);
    try testing.expectEqual(@as(u16, 0x0021), start.date);
    try testing.expectEqual(@as(u16, 0), start.time);
    try testing.expectEqual(
        @as(i64, 315_532_800),
        core.unix_from_dos_date_time(start.date, start.time),
    );

    const known = core.dos_date_time_from_unix(1_577_934_246);
    try testing.expectEqual(
        @as(i64, 1_577_934_246),
        core.unix_from_dos_date_time(known.date, known.time),
    );

    const odd_second = core.dos_date_time_from_unix(1_577_934_247);
    try testing.expectEqual(
        @as(i64, 1_577_934_246),
        core.unix_from_dos_date_time(odd_second.date, odd_second.time),
    );

    const before = core.dos_date_time_from_unix(0);
    try testing.expectEqual(
        @as(i64, 315_532_800),
        core.unix_from_dos_date_time(before.date, before.time),
    );

    const after = core.dos_date_time_from_unix(9_999_999_999);
    try testing.expectEqual(
        @as(i64, 4_354_819_198),
        core.unix_from_dos_date_time(after.date, after.time),
    );

    try testing.expectEqual(@as(i64, 315_532_800), core.unix_from_dos_date_time(0, 0));
}

test "write parse extract round trip for stored and deflated entries" {
    const repeated = "hello hello hello " ** 40;
    const entries = [_]core.WriteEntry{
        .{
            .name = "stored.txt",
            .data = "stored content",
            .method = 0,
            .modified_unix = 1_577_934_246,
            .mode = 0o640,
            .comment = "a comment",
        },
        .{
            .name = "dir/deflated.txt",
            .data = repeated,
            .method = 8,
            .modified_unix = 1_620_284_890,
        },
        .{
            .name = "empty.txt",
            .data = "",
            .method = 8,
        },
    };
    const result = try write_and_parse(&entries);
    defer testing.allocator.free(result.archive);
    defer testing.allocator.free(result.parsed);

    try testing.expectEqual(@as(usize, 3), result.parsed.len);
    const stored = &result.parsed[0];
    try testing.expectEqualSlices(u8, "stored.txt", stored.name);
    try testing.expectEqualSlices(u8, "a comment", stored.comment);
    try testing.expectEqual(@as(u16, 0), stored.method);
    try testing.expectEqual(@as(u16, 0x0800), stored.flags);
    try testing.expectEqual(@as(u64, 14), stored.size);
    try testing.expectEqual(@as(u64, 14), stored.compressed_size);
    try testing.expectEqual(@as(i64, 1_577_934_246), stored.modified_unix);
    try testing.expectEqual(@as(u32, 0o100_640), stored.mode);
    try testing.expectEqual(false, stored.is_directory);
    try testing.expectEqual(false, stored.is_symlink);
    try expect_entry_content(result.archive, stored, "stored content");
    try testing.expectEqualSlices(u8, "stored content", core.raw_data(result.archive, stored));

    const deflated = &result.parsed[1];
    try testing.expectEqual(@as(u16, 8), deflated.method);
    try testing.expectEqual(@as(u64, repeated.len), deflated.size);
    try testing.expect(deflated.compressed_size < deflated.size);
    try testing.expectEqual(@as(u32, 0o100_644), deflated.mode);
    try expect_entry_content(result.archive, deflated, repeated);

    const empty = &result.parsed[2];
    try testing.expectEqual(@as(u64, 0), empty.size);
    try expect_entry_content(result.archive, empty, "");
}

test "directory symlink unicode name and archive comment round trip" {
    const entries = [_]core.WriteEntry{
        .{
            .name = "folder/",
            .method = 0,
        },
        .{
            .name = "folder/link.txt",
            .method = 0,
            .symlink_target = "../target.txt",
        },
        .{
            .name = "ünïcode-✓.txt",
            .data = "utf8 name content",
            .method = 8,
            .mode = 0o100_755,
        },
    };
    const archive = try core.write_archive(testing.allocator, &entries, .{
        .comment = "archive comment ✓",
    });
    defer testing.allocator.free(archive);
    const parsed = try core.parse(testing.allocator, archive);
    defer testing.allocator.free(parsed);

    try testing.expectEqualSlices(u8, "archive comment ✓", try core.archive_comment(archive));
    try testing.expectEqual(true, parsed[0].is_directory);
    try testing.expectEqual(@as(u32, 0o040_755), parsed[0].mode);
    try expect_entry_content(archive, &parsed[0], "");
    try testing.expectEqual(true, parsed[1].is_symlink);
    try testing.expectEqual(false, parsed[1].is_directory);
    try testing.expectEqual(@as(u32, 0o120_777), parsed[1].mode);
    try expect_entry_content(archive, &parsed[1], "../target.txt");
    try testing.expectEqualSlices(u8, "ünïcode-✓.txt", parsed[2].name);
    try testing.expectEqual(@as(u32, 0o100_755), parsed[2].mode);
    try expect_entry_content(archive, &parsed[2], "utf8 name content");
}

test "empty archive writes and parses" {
    const archive = try core.write_archive(testing.allocator, &.{}, .{});
    defer testing.allocator.free(archive);
    try testing.expectEqual(@as(usize, 22), archive.len);
    const parsed = try core.parse(testing.allocator, archive);
    defer testing.allocator.free(parsed);
    try testing.expectEqual(@as(usize, 0), parsed.len);
    try testing.expectEqualSlices(u8, "", try core.archive_comment(archive));
}

test "large deflated entry round trips across the deflate window" {
    const size = 200_000;
    const data = try testing.allocator.alloc(u8, size);
    defer testing.allocator.free(data);
    for (data, 0..) |*byte, index| {
        byte.* = @intCast(@mod(index * 31 + @divFloor(index, 977), 251));
    }
    const entries = [_]core.WriteEntry{
        .{
            .name = "large.bin",
            .data = data,
            .method = 8,
        },
    };
    const result = try write_and_parse(&entries);
    defer testing.allocator.free(result.archive);
    defer testing.allocator.free(result.parsed);
    try testing.expectEqual(@as(u64, size), result.parsed[0].size);
    try expect_entry_content(result.archive, &result.parsed[0], data);
}

test "write refuses entries it cannot write as given" {
    const empty_name = [_]core.WriteEntry{
        .{
            .name = "",
            .data = "x",
        },
    };
    try testing.expectError(
        error.InvalidEntry,
        core.write_archive(testing.allocator, &empty_name, .{}),
    );
    const bad_method = [_]core.WriteEntry{
        .{
            .name = "x.txt",
            .data = "x",
            .method = 12,
        },
    };
    try testing.expectError(
        error.UnsupportedMethod,
        core.write_archive(testing.allocator, &bad_method, .{}),
    );
    const directory_with_data = [_]core.WriteEntry{
        .{
            .name = "dir/",
            .data = "x",
        },
    };
    try testing.expectError(
        error.InvalidEntry,
        core.write_archive(testing.allocator, &directory_with_data, .{}),
    );
    const symlink_with_data = [_]core.WriteEntry{
        .{
            .name = "link",
            .data = "x",
            .symlink_target = "target",
        },
    };
    try testing.expectError(
        error.InvalidEntry,
        core.write_archive(testing.allocator, &symlink_with_data, .{}),
    );
}

test "parse and extract the archive Node.js wrote" {
    var buffer: [1024]u8 = undefined;
    const archive = bytes_from_hex(&buffer, node_archive_hex);
    const parsed = try core.parse(testing.allocator, archive);
    defer testing.allocator.free(parsed);

    try testing.expectEqual(@as(usize, 5), parsed.len);
    try testing.expectEqualSlices(u8, "hello.txt", parsed[0].name);
    try testing.expectEqual(@as(u16, 8), parsed[0].method);
    try testing.expectEqual(@as(u32, 3_493_883_070), parsed[0].crc32);
    try testing.expectEqual(@as(u64, 360), parsed[0].size);
    try testing.expectEqual(@as(u64, 13), parsed[0].compressed_size);
    try testing.expectEqual(@as(i64, 1_577_934_246), parsed[0].modified_unix);
    try testing.expectEqual(@as(u32, 0o100_644), parsed[0].mode);
    const hello = "hello hello hello " ** 20;
    try expect_entry_content(archive, &parsed[0], hello);

    try testing.expectEqualSlices(u8, "dir/", parsed[1].name);
    try testing.expectEqual(true, parsed[1].is_directory);
    try testing.expectEqual(@as(u32, 0o040_755), parsed[1].mode);

    try testing.expectEqualSlices(u8, "stored.txt", parsed[2].name);
    try testing.expectEqualSlices(u8, "hi there", parsed[2].comment);
    try expect_entry_content(archive, &parsed[2], "abc");

    try testing.expectEqualSlices(u8, "ünïcode-✓.txt", parsed[3].name);
    try expect_entry_content(archive, &parsed[3], "utf8 name");

    try testing.expectEqualSlices(u8, "link.txt", parsed[4].name);
    try testing.expectEqual(true, parsed[4].is_symlink);
    try testing.expectEqual(@as(u32, 0o120_777), parsed[4].mode);
    try expect_entry_content(archive, &parsed[4], "hello.txt");
}

test "parse and extract the Python data descriptor archive" {
    var buffer: [512]u8 = undefined;
    const archive = bytes_from_hex(&buffer, python_descriptor_archive_hex);
    const parsed = try core.parse(testing.allocator, archive);
    defer testing.allocator.free(parsed);

    try testing.expectEqual(@as(usize, 1), parsed.len);
    try testing.expectEqualSlices(u8, "streamed.txt", parsed[0].name);
    try testing.expectEqual(@as(u16, 0x0008), parsed[0].flags);
    try testing.expectEqual(@as(u64, 140), parsed[0].size);
    try testing.expectEqual(@as(i64, 1_620_284_890), parsed[0].modified_unix);
    try testing.expectEqual(@as(u32, 0o000_600), parsed[0].mode);
    try expect_entry_content(archive, &parsed[0], "streamed data " ** 10);
}

test "parse and extract the Python forced ZIP64 archive" {
    var buffer: [512]u8 = undefined;
    const archive = bytes_from_hex(&buffer, python_zip64_archive_hex);
    const parsed = try core.parse(testing.allocator, archive);
    defer testing.allocator.free(parsed);

    try testing.expectEqual(@as(usize, 1), parsed.len);
    try testing.expectEqualSlices(u8, "forced64.txt", parsed[0].name);
    try testing.expectEqual(@as(u16, 45), parsed[0].version_needed);
    try testing.expectEqual(@as(u64, 20), parsed[0].size);
    try testing.expectEqual(@as(i64, 1_643_861_106), parsed[0].modified_unix);
    try expect_entry_content(archive, &parsed[0], "zip64 forced content");
}

test "extended timestamp extra field wins over the DOS fields" {
    var buffer: [512]u8 = undefined;
    const archive = bytes_from_hex(&buffer, infozip_archive_hex);
    const parsed = try core.parse(testing.allocator, archive);
    defer testing.allocator.free(parsed);

    try testing.expectEqual(@as(usize, 1), parsed.len);
    try testing.expectEqualSlices(u8, "info.txt", parsed[0].name);
    try testing.expectEqual(@as(i64, 1_551_675_967), parsed[0].modified_unix);
    try testing.expectEqual(@as(u32, 0o100_660), parsed[0].mode);
    try expect_entry_content(archive, &parsed[0], "infozip content here\n");
}

test "ZIP64 layout round trips at a lowered threshold" {
    const entries = [_]core.WriteEntry{
        .{
            .name = "one.txt",
            .data = "first entry content, longer than the threshold",
            .method = 8,
        },
        .{
            .name = "two.txt",
            .data = "second",
            .method = 0,
        },
        .{
            .name = "three.txt",
            .data = "third entry content",
            .method = 0,
        },
    };
    const archive = try core.__write_archive_with_zip64_threshold(
        testing.allocator,
        &entries,
        .{},
        8,
    );
    defer testing.allocator.free(archive);
    const parsed = try core.parse(testing.allocator, archive);
    defer testing.allocator.free(parsed);

    try testing.expectEqual(@as(usize, 3), parsed.len);
    try testing.expectEqual(@as(u16, 45), parsed[0].version_needed);
    try expect_entry_content(archive, &parsed[0], entries[0].data);
    try expect_entry_content(archive, &parsed[1], entries[1].data);
    try expect_entry_content(archive, &parsed[2], entries[2].data);
}

test "prepended bytes shift every offset" {
    const entries = [_]core.WriteEntry{
        .{
            .name = "inside.txt",
            .data = "content after a stub",
            .method = 8,
        },
    };
    const result = try write_and_parse(&entries);
    defer testing.allocator.free(result.archive);
    defer testing.allocator.free(result.parsed);

    const stub = "self extracting stub bytes";
    const shifted = try testing.allocator.alloc(u8, stub.len + result.archive.len);
    defer testing.allocator.free(shifted);
    @memcpy(shifted[0..stub.len], stub);
    @memcpy(shifted[stub.len..], result.archive);
    const parsed = try core.parse(testing.allocator, shifted);
    defer testing.allocator.free(parsed);
    try testing.expectEqual(@as(u64, stub.len), parsed[0].local_offset);
    try expect_entry_content(shifted, &parsed[0], "content after a stub");
}

//
// Writes a one-entry stored archive a corruption test then patches, and
// returns it for the caller to free. Stored content keeps the patched byte
// positions easy to state: local header, name, content, central directory,
// end record.
//
fn one_entry_archive() ![]u8 {
    const entries = [_]core.WriteEntry{
        .{
            .name = "file.txt",
            .data = "file content",
            .method = 0,
        },
    };
    assert(entries[0].data.len == 12);
    assert(entries[0].name.len == 8);
    return core.write_archive(testing.allocator, &entries, .{});
}

test "corrupt archives and entries report the failure they carry" {
    const archive = try one_entry_archive();
    defer testing.allocator.free(archive);
    const central_offset = std.mem.indexOf(u8, archive, "PK\x01\x02").?;
    const end_offset = std.mem.indexOf(u8, archive, "PK\x05\x06").?;

    try testing.expectError(error.InvalidArchive, core.parse(testing.allocator, ""));
    try testing.expectError(
        error.InvalidArchive,
        core.parse(testing.allocator, "not a zip archive at all"),
    );
    try testing.expectError(
        error.InvalidArchive,
        core.parse(testing.allocator, archive[0 .. archive.len - 10]),
    );

    const trailing = try testing.allocator.alloc(u8, archive.len + 1);
    defer testing.allocator.free(trailing);
    @memcpy(trailing[0..archive.len], archive);
    trailing[archive.len] = 'x';
    try testing.expectError(error.InvalidArchive, core.parse(testing.allocator, trailing));

    const bad_central = try testing.allocator.dupe(u8, archive);
    defer testing.allocator.free(bad_central);
    bad_central[central_offset + 3] = 0x09;
    try testing.expectError(error.InvalidArchive, core.parse(testing.allocator, bad_central));

    const bad_local_name = try testing.allocator.dupe(u8, archive);
    defer testing.allocator.free(bad_local_name);
    bad_local_name[30] = 'F';
    try testing.expectError(error.InvalidArchive, core.parse(testing.allocator, bad_local_name));

    const multi_disk = try testing.allocator.dupe(u8, archive);
    defer testing.allocator.free(multi_disk);
    multi_disk[end_offset + 4] = 1;
    try testing.expectError(error.UnsupportedArchive, core.parse(testing.allocator, multi_disk));
}

test "extract refuses encrypted unsupported oversized and corrupt entries" {
    const archive = try one_entry_archive();
    defer testing.allocator.free(archive);
    const central_offset = std.mem.indexOf(u8, archive, "PK\x01\x02").?;

    const parsed = try core.parse(testing.allocator, archive);
    defer testing.allocator.free(parsed);
    try testing.expectError(
        error.OutputTooLarge,
        core.extract(testing.allocator, archive, &parsed[0], 4),
    );

    const bad_crc = try testing.allocator.dupe(u8, archive);
    defer testing.allocator.free(bad_crc);
    bad_crc[38] = 'F';
    const bad_crc_parsed = try core.parse(testing.allocator, bad_crc);
    defer testing.allocator.free(bad_crc_parsed);
    try testing.expectError(
        error.CrcMismatch,
        core.extract(testing.allocator, bad_crc, &bad_crc_parsed[0], 100),
    );

    const bad_size = try testing.allocator.dupe(u8, archive);
    defer testing.allocator.free(bad_size);
    bad_size[central_offset + 24] = 4;
    const bad_size_parsed = try core.parse(testing.allocator, bad_size);
    defer testing.allocator.free(bad_size_parsed);
    try testing.expectError(
        error.SizeMismatch,
        core.extract(testing.allocator, bad_size, &bad_size_parsed[0], 100),
    );

    const bzip2_method = try testing.allocator.dupe(u8, archive);
    defer testing.allocator.free(bzip2_method);
    bzip2_method[8] = 12;
    bzip2_method[central_offset + 10] = 12;
    const bzip2_parsed = try core.parse(testing.allocator, bzip2_method);
    defer testing.allocator.free(bzip2_parsed);
    try testing.expectEqual(@as(u16, 12), bzip2_parsed[0].method);
    try testing.expectError(
        error.UnsupportedMethod,
        core.extract(testing.allocator, bzip2_method, &bzip2_parsed[0], 100),
    );

    const encrypted = try testing.allocator.dupe(u8, archive);
    defer testing.allocator.free(encrypted);
    encrypted[6] |= 0x01;
    encrypted[central_offset + 8] |= 0x01;
    const encrypted_parsed = try core.parse(testing.allocator, encrypted);
    defer testing.allocator.free(encrypted_parsed);
    try testing.expectError(
        error.EncryptedEntry,
        core.extract(testing.allocator, encrypted, &encrypted_parsed[0], 100),
    );
}

test "raw data of a range outside the archive is empty" {
    const archive = try one_entry_archive();
    defer testing.allocator.free(archive);
    const parsed = try core.parse(testing.allocator, archive);
    defer testing.allocator.free(parsed);
    var moved = parsed[0];
    moved.data_offset = archive.len + 100;
    try testing.expectEqualSlices(u8, "", core.raw_data(archive, &moved));
    try testing.expectEqualSlices(u8, "file content", core.raw_data(archive, &parsed[0]));
}

//
// Parses archive with allocator and frees the entries, for the allocation
// failure test, which runs it with each allocation failing in turn.
//
fn parse_and_free(allocator: std.mem.Allocator, archive: []const u8) !void {
    assert(archive.len > 22);
    assert(archive[0] == 'P');
    const parsed = try core.parse(allocator, archive);
    defer allocator.free(parsed);
    assert(parsed.len > 0);
}

//
// Writes a two-entry archive with allocator and frees it, for the allocation
// failure test, which runs it with each allocation failing in turn. One
// entry deflates, so the deflate window and output allocations are covered.
//
fn write_and_free(allocator: std.mem.Allocator) !void {
    const entries = [_]core.WriteEntry{
        .{
            .name = "deflated.txt",
            .data = "deflated content " ** 20,
            .method = 8,
        },
        .{
            .name = "stored.txt",
            .data = "stored content",
            .method = 0,
        },
    };
    assert(entries.len == 2);
    assert(entries[0].method == 8);
    const archive = try core.write_archive(allocator, &entries, .{});
    defer allocator.free(archive);
    assert(archive.len > 22);
}

//
// Extracts entry from archive with allocator and frees the content, for the
// allocation failure test, which runs it with each allocation failing in
// turn.
//
fn extract_and_free(
    allocator: std.mem.Allocator,
    archive: []const u8,
    entry: *const core.Entry,
) !void {
    assert(archive.len > 22);
    assert(entry.method == 8);
    const content = try core.extract(allocator, archive, entry, 1_000_000);
    defer allocator.free(content);
    assert(content.len == entry.size);
}

test "allocation failure at every allocation point" {
    const entries = [_]core.WriteEntry{
        .{
            .name = "deflated.txt",
            .data = "deflated content " ** 20,
            .method = 8,
        },
    };
    const archive = try core.write_archive(testing.allocator, &entries, .{});
    defer testing.allocator.free(archive);
    const parsed = try core.parse(testing.allocator, archive);
    defer testing.allocator.free(parsed);

    try testing.checkAllAllocationFailures(testing.allocator, parse_and_free, .{archive});
    try testing.checkAllAllocationFailures(testing.allocator, write_and_free, .{});
    try testing.checkAllAllocationFailures(
        testing.allocator,
        extract_and_free,
        .{ archive, &parsed[0] },
    );
}
