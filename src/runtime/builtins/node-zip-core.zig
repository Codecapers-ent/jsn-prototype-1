//
// Provides the pure ZIP archive core the node:zlib ZipEntry, ZipBuffer and
// ZipFile classes are built on: reading the central directory of an archive
// held in memory, extracting one entry, and writing a whole archive from
// entries held in memory. The format is the ZIP application note (APPNOTE):
// local file headers, a central directory, an end of central directory
// record, and the ZIP64 forms of those records when a size, an offset or the
// entry count does not fit the original fields. Stored (method 0) and
// deflated (method 8) entries are read and written, deflate through
// std.compress.flate and checksums through std.hash.Crc32. The file imports
// only the Zig standard library and no part of the jsn runtime, so it
// compiles into the freestanding runtime image: it uses no threads, no file
// system and no input or output, and it allocates only through an allocator
// a caller passes in. Encrypted entries and compression methods other than
// store and deflate are reported to the caller rather than decoded, and
// multi-disk archives are refused, because Node.js exposes none of them
// through its ZIP classes. docs/node-modules.md explains how built-in
// modules work.
//
const std = @import("std");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;

//
// Names every failure this file reports apart from running out of memory,
// which the allocator reports as error.OutOfMemory. The node:zlib layer maps
// each one to the error a JavaScript program sees, so the cases stay apart
// here instead of collapsing into one invalid-archive failure: a program can
// tell an encrypted entry or an unsupported method from a corrupt archive,
// and a checksum failure from a size failure.
//
pub const Error = error{
    //
    // The bytes are not a ZIP archive, or a record in them is truncated,
    // inconsistent with another record, or points outside the archive.
    //
    InvalidArchive,
    //
    // The archive is a ZIP archive this file refuses as a whole, such as a
    // multi-disk archive, which Node.js does not expose.
    //
    UnsupportedArchive,
    //
    // An entry uses a compression method other than store or deflate, on
    // reading, or a caller asked to write such a method.
    //
    UnsupportedMethod,
    //
    // An entry is encrypted, so its content cannot be extracted without a
    // password this file does not take.
    //
    EncryptedEntry,
    //
    // Extracted content does not match the CRC-32 the central directory
    // records for the entry.
    //
    CrcMismatch,
    //
    // Extracted content is longer or shorter than the size the central
    // directory records for the entry.
    //
    SizeMismatch,
    //
    // An entry's recorded size is larger than the largest output the caller
    // of extract accepts, so no output is allocated for it.
    //
    OutputTooLarge,
    //
    // An entry a caller asked to write cannot be written as given, such as
    // an empty name, a name or comment longer than 65535 bytes, or a
    // directory carrying content.
    //
    InvalidEntry,
};

//
// Holds one entry of an archive parse read, as the central directory records
// it and with the local header checked against it. The name and comment
// slices borrow from the archive bytes passed to parse, so they stay valid
// only while those bytes do, and the caller frees only the slice of entries
// parse returns, never the names or comments inside it.
//
pub const Entry = struct {
    //
    // The entry name as stored, with forward slashes separating directories
    // and a trailing slash on a directory. Borrowed from the archive bytes.
    //
    name: []const u8,
    //
    // The entry comment as stored, empty when the entry has none. Borrowed
    // from the archive bytes.
    //
    comment: []const u8,
    //
    // The compression method: 0 for store and 8 for deflate. Other values
    // parse, so a caller can list such an entry, but extract refuses them.
    //
    method: u16,
    //
    // The general purpose bit flags as stored. Bit 0 marks an encrypted
    // entry, bit 3 a data descriptor after the content, and bit 11 a UTF-8
    // name and comment.
    //
    flags: u16,
    //
    // The CRC-32 of the uncompressed content, as the central directory
    // records it. Extract checks the content against it.
    //
    crc32: u32,
    //
    // The uncompressed size in bytes, from the ZIP64 extra field when the
    // central directory field holds the ZIP64 sentinel value.
    //
    size: u64,
    //
    // The compressed size in bytes, from the ZIP64 extra field when the
    // central directory field holds the ZIP64 sentinel value. The raw
    // content occupies this many bytes from data_offset.
    //
    compressed_size: u64,
    //
    // The modification time in seconds since the Unix epoch, in UTC. The
    // extended timestamp extra field wins when an entry carries one,
    // because it holds whole seconds; otherwise the DOS date and time
    // fields convert, and they hold two-second steps.
    //
    modified_unix: i64,
    //
    // The Unix mode, file type bits and permission bits together, from the
    // external attributes of an entry made on a Unix host. Zero when the
    // entry was made on another host and records no Unix mode.
    //
    mode: u32,
    //
    // The external attributes exactly as stored, for a caller that needs
    // the host-specific bits mode does not carry.
    //
    external_attributes: u32,
    //
    // The version needed to extract the entry, in tenths: 20 for deflate
    // and 45 for ZIP64, as the central directory records it.
    //
    version_needed: u16,
    //
    // Whether the entry is a directory: its name ends with a slash, or its
    // Unix mode carries the directory file type.
    //
    is_directory: bool,
    //
    // Whether the entry is a symbolic link: its Unix mode carries the
    // symbolic link file type, and its content is the link target.
    //
    is_symlink: bool,
    //
    // The offset of the entry's local file header in the archive bytes,
    // adjusted for any bytes prepended to the archive.
    //
    local_offset: u64,
    //
    // The offset of the entry's raw compressed content in the archive
    // bytes, after its local header, name and extra fields.
    //
    data_offset: u64,
};

//
// Holds one entry write_archive writes. The name, data, comment and symlink
// target slices are borrowed for the call only; write_archive copies what it
// keeps into the archive it returns, which the caller owns and frees.
//
pub const WriteEntry = struct {
    //
    // The entry name to store, with forward slashes separating directories
    // and a trailing slash for a directory. Must not be empty or longer
    // than 65535 bytes. Names are stored as UTF-8 and flagged as such.
    //
    name: []const u8,
    //
    // The uncompressed content. A directory must carry no content, and a
    // symbolic link carries its target through symlink_target instead, so
    // data stays empty for both.
    //
    data: []const u8 = "",
    //
    // The compression method to write: 0 for store or 8 for deflate. The
    // method is written as given, even when deflating small content makes
    // it larger, so the caller chooses.
    //
    method: u16 = 8,
    //
    // The modification time in seconds since the Unix epoch, in UTC. It
    // converts to the DOS date and time fields, which clamp to the range
    // 1980 to 2107 and hold two-second steps.
    //
    modified_unix: i64 = 0,
    //
    // The Unix mode to record in the external attributes. Permission bits
    // alone (0o644) gain the file type the entry kind implies, a full mode
    // (0o100644) is recorded as given, and zero records the usual mode for
    // the kind: 0o100644 for a file, 0o040755 for a directory and 0o120777
    // for a symbolic link.
    //
    mode: u32 = 0,
    //
    // The entry comment to store, at most 65535 bytes, stored as UTF-8.
    //
    comment: []const u8 = "",
    //
    // The target path when the entry is a symbolic link, stored as the
    // entry content. Null for a file or a directory.
    //
    symlink_target: ?[]const u8 = null,
};

//
// Holds the choices write_archive takes for the archive as a whole, apart
// from its entries.
//
pub const WriteOptions = struct {
    //
    // The archive comment to store in the end of central directory record,
    // at most 65535 bytes, stored as UTF-8.
    //
    comment: []const u8 = "",
};

//
// Holds a DOS date and the DOS time that goes with it, the two 16-bit fields
// every local header and central directory entry carries. The date packs the
// year from 1980, the month and the day; the time packs the hour, the minute
// and the second in two-second steps.
//
pub const DosDateTime = struct {
    //
    // The packed DOS date field.
    //
    date: u16,
    //
    // The packed DOS time field.
    //
    time: u16,
};

//
// The local file header signature, "PK\x03\x04" read little-endian, which
// starts every entry's local record.
//
const local_header_signature: u32 = 0x0403_4b50;

//
// The central directory entry signature, "PK\x01\x02" read little-endian,
// which starts every entry in the central directory.
//
const central_header_signature: u32 = 0x0201_4b50;

//
// The end of central directory signature, "PK\x05\x06" read little-endian,
// which starts the record that ends an archive and points at its central
// directory.
//
const end_record_signature: u32 = 0x0605_4b50;

//
// The ZIP64 end of central directory signature, "PK\x06\x06" read
// little-endian, which starts the record holding the counts, sizes and
// offsets that outgrow the original end record.
//
const zip64_end_record_signature: u32 = 0x0606_4b50;

//
// The ZIP64 end of central directory locator signature, "PK\x06\x07" read
// little-endian, which starts the record before the end record that points
// at the ZIP64 end record.
//
const zip64_locator_signature: u32 = 0x0706_4b50;

//
// The size in bytes of a local file header before its name and extra fields,
// fixed by the application note.
//
const local_header_size: u64 = 30;

//
// The size in bytes of a central directory entry before its name, extra
// fields and comment, fixed by the application note.
//
const central_header_size: u64 = 46;

//
// The size in bytes of the end of central directory record before its
// comment, fixed by the application note.
//
const end_record_size: u64 = 22;

//
// The size in bytes of the ZIP64 end of central directory record this file
// writes and expects at minimum, fixed by the application note. A record
// from another writer may be longer, with extensible data after the fields
// this file reads.
//
const zip64_end_record_size: u64 = 56;

//
// The size in bytes of the ZIP64 locator record, fixed by the application
// note.
//
const zip64_locator_size: u64 = 20;

//
// The general purpose flag bit marking an encrypted entry. Extract refuses
// an entry with it set, and the strong encryption bit with it.
//
const flag_encrypted: u16 = 0x0001;

//
// The general purpose flag bit marking a data descriptor after the content,
// which means the local header sizes and checksum may be zero and the
// central directory carries the true values.
//
const flag_data_descriptor: u16 = 0x0008;

//
// The general purpose flag bit marking a strongly encrypted entry, refused
// with the ordinary encryption bit.
//
const flag_strong_encryption: u16 = 0x0040;

//
// The general purpose flag bit marking the name and comment as UTF-8, which
// write_archive sets on every entry as Node.js does.
//
const flag_utf8: u16 = 0x0800;

//
// The extra field identifier for ZIP64 extended information, which holds the
// sizes and offsets that outgrow their 32-bit fields.
//
const extra_zip64: u16 = 0x0001;

//
// The extra field identifier for the extended timestamp, which holds the
// modification time in whole Unix seconds where the DOS fields hold
// two-second steps.
//
const extra_extended_timestamp: u16 = 0x5455;

//
// The 32-bit field value meaning the true value is in a ZIP64 extra field or
// the ZIP64 end record, so a size or offset of exactly this value also needs
// ZIP64 to be told apart from the sentinel.
//
const zip64_sentinel32: u32 = 0xffff_ffff;

//
// The 16-bit field value meaning the true entry count is in the ZIP64 end
// record, so a count of exactly this value also needs ZIP64.
//
const zip64_sentinel16: u16 = 0xffff;

//
// Reads the little-endian 16-bit value at offset in bytes, for the record
// fields parse walks. The caller checks the record fits before reading its
// fields, which the assertions restate.
//
pub fn __read_u16(bytes: []const u8, offset: u64) u16 {
    assert(offset + 2 <= bytes.len);
    assert(offset <= std.math.maxInt(usize));
    const start: usize = @intCast(offset);
    return std.mem.readInt(u16, bytes[start..][0..2], .little);
}

//
// Reads the little-endian 32-bit value at offset in bytes, for the record
// fields parse walks. The caller checks the record fits before reading its
// fields, which the assertions restate.
//
pub fn __read_u32(bytes: []const u8, offset: u64) u32 {
    assert(offset + 4 <= bytes.len);
    assert(offset <= std.math.maxInt(usize));
    const start: usize = @intCast(offset);
    return std.mem.readInt(u32, bytes[start..][0..4], .little);
}

//
// Reads the little-endian 64-bit value at offset in bytes, for the ZIP64
// record and extra fields parse walks. The caller checks the record fits
// before reading its fields, which the assertions restate.
//
pub fn __read_u64(bytes: []const u8, offset: u64) u64 {
    assert(offset + 8 <= bytes.len);
    assert(offset <= std.math.maxInt(usize));
    const start: usize = @intCast(offset);
    return std.mem.readInt(u64, bytes[start..][0..8], .little);
}

//
// Appends value to list as two little-endian bytes, for the record fields
// write_archive lays out. The list grows through allocator and the caller
// owns it.
//
pub fn __append_u16(list: *std.ArrayList(u8), allocator: Allocator, value: u16) !void {
    assert(list.items.len <= std.math.maxInt(usize) - 2);
    assert(value <= std.math.maxInt(u16));
    var buffer: [2]u8 = undefined;
    std.mem.writeInt(u16, &buffer, value, .little);
    try list.appendSlice(allocator, &buffer);
}

//
// Appends value to list as four little-endian bytes, for the record fields
// write_archive lays out. The list grows through allocator and the caller
// owns it.
//
pub fn __append_u32(list: *std.ArrayList(u8), allocator: Allocator, value: u32) !void {
    assert(list.items.len <= std.math.maxInt(usize) - 4);
    assert(value <= std.math.maxInt(u32));
    var buffer: [4]u8 = undefined;
    std.mem.writeInt(u32, &buffer, value, .little);
    try list.appendSlice(allocator, &buffer);
}

//
// Appends value to list as eight little-endian bytes, for the ZIP64 record
// and extra fields write_archive lays out. The list grows through allocator
// and the caller owns it.
//
pub fn __append_u64(list: *std.ArrayList(u8), allocator: Allocator, value: u64) !void {
    assert(list.items.len <= std.math.maxInt(usize) - 8);
    assert(value <= std.math.maxInt(u64));
    var buffer: [8]u8 = undefined;
    std.mem.writeInt(u64, &buffer, value, .little);
    try list.appendSlice(allocator, &buffer);
}

//
// Converts a count of days since the Unix epoch into a year, month and day
// in the Gregorian calendar, for the DOS date conversion. The arithmetic is
// the civil calendar algorithm that counts from a March-based year, so the
// leap day falls at the end of the counted year and no month table is
// needed.
//
pub fn __civil_from_days(days: i64) struct { year: i64, month: i64, day: i64 } {
    assert(days > -4_000_000);
    assert(days < 4_000_000);
    const shifted = days + 719_468;
    var era: i64 = 0;
    if (shifted >= 0) {
        era = @divFloor(shifted, 146_097);
    } else {
        era = @divFloor(shifted - 146_096, 146_097);
    }
    const day_of_era = shifted - era * 146_097;
    const year_of_era = @divFloor(
        day_of_era - @divFloor(day_of_era, 1460) + @divFloor(day_of_era, 36_524) -
            @divFloor(day_of_era, 146_096),
        365,
    );
    const day_of_year = day_of_era -
        (365 * year_of_era + @divFloor(year_of_era, 4) - @divFloor(year_of_era, 100));
    const month_prime = @divFloor(5 * day_of_year + 2, 153);
    const day = day_of_year - @divFloor(153 * month_prime + 2, 5) + 1;
    var month: i64 = 0;
    if (month_prime < 10) {
        month = month_prime + 3;
    } else {
        month = month_prime - 9;
    }
    var year = year_of_era + era * 400;
    if (month <= 2) {
        year += 1;
    }
    assert(month >= 1);
    assert(month <= 12);
    assert(day >= 1);
    assert(day <= 31);
    return .{
        .year = year,
        .month = month,
        .day = day,
    };
}

//
// Converts a Gregorian year, month and day into a count of days since the
// Unix epoch, for the DOS date conversion. It is the inverse of
// __civil_from_days and uses the same March-based counted year.
//
pub fn __days_from_civil(year_in: i64, month: i64, day: i64) i64 {
    assert(month >= 1);
    assert(month <= 12);
    assert(day >= 1);
    assert(day <= 31);
    var year = year_in;
    if (month <= 2) {
        year -= 1;
    }
    var era: i64 = 0;
    if (year >= 0) {
        era = @divFloor(year, 400);
    } else {
        era = @divFloor(year - 399, 400);
    }
    const year_of_era = year - era * 400;
    var month_prime: i64 = 0;
    if (month > 2) {
        month_prime = month - 3;
    } else {
        month_prime = month + 9;
    }
    const day_of_year = @divFloor(153 * month_prime + 2, 5) + day - 1;
    const day_of_era = year_of_era * 365 + @divFloor(year_of_era, 4) -
        @divFloor(year_of_era, 100) + day_of_year;
    const days = era * 146_097 + day_of_era - 719_468;
    assert(days > -4_000_000);
    assert(days < 4_000_000);
    return days;
}

//
// Converts a modification time in seconds since the Unix epoch, in UTC, into
// the DOS date and time fields an entry carries. Times before 1980 clamp to
// the start of 1980 and times after 2107 clamp to the end of 2107, the range
// the DOS fields hold, and the second rounds down to the even second the
// time field stores. Node.js treats the DOS fields as UTC, and so does this
// conversion, rather than the local time the application note describes.
//
pub fn dos_date_time_from_unix(unix_seconds: i64) DosDateTime {
    assert(unix_seconds > -62_167_219_200);
    assert(unix_seconds < 253_402_300_800);
    const earliest: i64 = 315_532_800;
    const latest: i64 = 4_354_819_198;
    var clamped = unix_seconds;
    if (clamped < earliest) {
        clamped = earliest;
    }
    if (clamped > latest) {
        clamped = latest;
    }
    const days = @divFloor(clamped, 86_400);
    const seconds_of_day = clamped - days * 86_400;
    const civil = __civil_from_days(days);
    const hour = @divFloor(seconds_of_day, 3600);
    const minute = @divFloor(seconds_of_day - hour * 3600, 60);
    const second = seconds_of_day - hour * 3600 - minute * 60;
    assert(civil.year >= 1980);
    assert(civil.year <= 2107);
    assert(hour >= 0);
    assert(hour <= 23);
    const date_value = (civil.year - 1980) * 512 + civil.month * 32 + civil.day;
    const time_value = hour * 2048 + minute * 32 + @divFloor(second, 2);
    return .{
        .date = @intCast(date_value),
        .time = @intCast(time_value),
    };
}

//
// Converts DOS date and time fields from an entry into a modification time
// in seconds since the Unix epoch, in UTC, as dos_date_time_from_unix
// describes. Fields outside their calendar range, which some writers leave
// as zero, clamp into range: a zero date reads as the start of 1980, the
// earliest time the fields hold.
//
pub fn unix_from_dos_date_time(date: u16, time: u16) i64 {
    assert(date <= std.math.maxInt(u16));
    assert(time <= std.math.maxInt(u16));
    const year: i64 = 1980 + @as(i64, @intCast(@divFloor(date, 512)));
    var month: i64 = @intCast(@divFloor(@mod(date, 512), 32));
    var day: i64 = @intCast(@mod(date, 32));
    if (month < 1) {
        month = 1;
    }
    if (month > 12) {
        month = 12;
    }
    if (day < 1) {
        day = 1;
    }
    if (day > 31) {
        day = 31;
    }
    var hour: i64 = @intCast(@divFloor(time, 2048));
    var minute: i64 = @intCast(@divFloor(@mod(time, 2048), 32));
    var second: i64 = @as(i64, @intCast(@mod(time, 32))) * 2;
    if (hour > 23) {
        hour = 23;
    }
    if (minute > 59) {
        minute = 59;
    }
    if (second > 58) {
        second = 58;
    }
    assert(year >= 1980);
    assert(year <= 2107);
    const days = __days_from_civil(year, month, day);
    return days * 86_400 + hour * 3600 + minute * 60 + second;
}

//
// Holds what parse takes from one entry's extra fields: the ZIP64 values in
// the order they appear, which the caller assigns to whichever fields hold
// the sentinel value, and the extended timestamp modification time when the
// entry carries one. Extra fields of other kinds are skipped, as the
// application note allows a reader to do.
//
pub const ExtraFields = struct {
    //
    // The ZIP64 values in stored order: uncompressed size, compressed size,
    // local header offset and disk number, each present only when the field
    // it replaces holds the sentinel value. Values past
    // zip64_value_count are zero.
    //
    zip64_values: [4]u64,
    //
    // How many ZIP64 values the extra field holds, at most four.
    //
    zip64_value_count: u32,
    //
    // The modification time from the extended timestamp extra field, in
    // seconds since the Unix epoch, or null when the entry carries none.
    //
    modified_unix: ?i64,
};

//
// Reads the extra fields of one record, which are a run of identifier,
// length and value blocks, and returns the ZIP64 values and extended
// timestamp parse uses. A block that runs past the end of the extra fields
// makes the archive invalid, because the fields after it cannot be found.
//
pub fn __parse_extra_fields(extra: []const u8) Error!ExtraFields {
    assert(extra.len <= 65_535);
    assert(extra.len <= std.math.maxInt(usize));
    var result = ExtraFields{
        .zip64_values = .{ 0, 0, 0, 0 },
        .zip64_value_count = 0,
        .modified_unix = null,
    };
    var offset: u64 = 0;
    while (offset < extra.len) {
        if (offset + 4 > extra.len) {
            return error.InvalidArchive;
        }
        const identifier = __read_u16(extra, offset);
        const length: u64 = __read_u16(extra, offset + 2);
        const value_start = offset + 4;
        if (value_start + length > extra.len) {
            return error.InvalidArchive;
        }
        const value = extra[@intCast(value_start)..@intCast(value_start + length)];
        if (identifier == extra_zip64) {
            if (@mod(length, 8) != 0) {
                return error.InvalidArchive;
            }
            const count = @divExact(length, 8);
            if (count > 4) {
                return error.InvalidArchive;
            }
            result.zip64_value_count = @intCast(count);
            var index: u64 = 0;
            while (index < count) {
                result.zip64_values[@intCast(index)] = __read_u64(value, index * 8);
                index += 1;
            }
        } else {
            if (identifier == extra_extended_timestamp) {
                if (length >= 5) {
                    if (value[0] & 0x01 != 0) {
                        result.modified_unix = __read_u32(value, 1);
                    }
                }
            }
        }
        offset = value_start + length;
    }
    assert(offset == extra.len);
    assert(result.zip64_value_count <= 4);
    return result;
}

//
// Holds where the central directory of an archive sits and what the end
// records say about it, after the ZIP64 end record has replaced any sentinel
// values and any bytes prepended to the archive have been accounted for.
// Parse and archive_comment share it so both read the end of an archive the
// same way.
//
pub const EndRecord = struct {
    //
    // How many entries the central directory holds.
    //
    entry_count: u64,
    //
    // The offset of the central directory in the archive bytes, adjusted
    // for prepended bytes.
    //
    directory_offset: u64,
    //
    // The size of the central directory in bytes.
    //
    directory_size: u64,
    //
    // The archive comment, borrowed from the archive bytes, empty when the
    // archive has none.
    //
    comment: []const u8,
    //
    // How many bytes precede the archive proper, which every stored offset
    // is short by. Zero for an archive that starts at the first byte, and
    // the length of a self-extracting stub for one that carries a stub.
    //
    shift: u64,
};

//
// Finds the end of central directory record at the end of bytes, follows the
// ZIP64 locator and end record when they are present, and returns the entry
// count, central directory position, archive comment and prepended byte
// count. The end record is searched for from the end, because the archive
// comment after its fixed fields has no length a reader knows in advance,
// and a candidate counts only when its comment length reaches exactly the
// end of bytes, so a signature inside a comment or entry content does not
// end the search early. A multi-disk archive is refused here, where the
// disk fields are read.
//
pub fn __find_end_record(bytes: []const u8) Error!EndRecord {
    assert(bytes.len <= std.math.maxInt(usize));
    assert(end_record_size == 22);
    if (bytes.len < end_record_size) {
        return error.InvalidArchive;
    }
    const bytes_length: u64 = @intCast(bytes.len);
    var search_floor: u64 = 0;
    if (bytes_length > end_record_size + 65_535) {
        search_floor = bytes_length - end_record_size - 65_535;
    }
    var end_offset = bytes_length - end_record_size;
    var found = false;
    while (true) {
        if (__read_u32(bytes, end_offset) == end_record_signature) {
            const comment_length: u64 = __read_u16(bytes, end_offset + 20);
            if (end_offset + end_record_size + comment_length == bytes_length) {
                found = true;
                break;
            }
        }
        if (end_offset == search_floor) {
            break;
        }
        end_offset -= 1;
    }
    if (!found) {
        return error.InvalidArchive;
    }
    const disk_number: u64 = __read_u16(bytes, end_offset + 4);
    const directory_disk: u64 = __read_u16(bytes, end_offset + 6);
    var entries_on_disk: u64 = __read_u16(bytes, end_offset + 8);
    var entry_count: u64 = __read_u16(bytes, end_offset + 10);
    var directory_size: u64 = __read_u32(bytes, end_offset + 12);
    var directory_offset: u64 = __read_u32(bytes, end_offset + 16);
    const comment_length: u64 = __read_u16(bytes, end_offset + 20);
    const comment_start = end_offset + end_record_size;
    const comment = bytes[@intCast(comment_start)..@intCast(comment_start + comment_length)];
    var directory_end = end_offset;
    var needs_zip64 = false;
    if (entry_count == zip64_sentinel16) {
        needs_zip64 = true;
    }
    if (directory_size == zip64_sentinel32) {
        needs_zip64 = true;
    }
    if (directory_offset == zip64_sentinel32) {
        needs_zip64 = true;
    }
    var has_locator = false;
    if (end_offset >= zip64_locator_size) {
        if (__read_u32(bytes, end_offset - zip64_locator_size) == zip64_locator_signature) {
            has_locator = true;
        }
    }
    if (needs_zip64) {
        if (!has_locator) {
            return error.InvalidArchive;
        }
    }
    if (has_locator) {
        const locator_offset = end_offset - zip64_locator_size;
        const zip64_disk: u64 = __read_u32(bytes, locator_offset + 4);
        const zip64_offset_stored = __read_u64(bytes, locator_offset + 8);
        const total_disks: u64 = __read_u32(bytes, locator_offset + 16);
        if (zip64_disk != 0) {
            return error.UnsupportedArchive;
        }
        if (total_disks > 1) {
            return error.UnsupportedArchive;
        }
        var zip64_offset = zip64_offset_stored;
        var zip64_found = false;
        if (zip64_offset + zip64_end_record_size <= locator_offset) {
            if (__read_u32(bytes, zip64_offset) == zip64_end_record_signature) {
                zip64_found = true;
            }
        }
        if (!zip64_found) {
            if (locator_offset >= zip64_end_record_size) {
                const candidate = locator_offset - zip64_end_record_size;
                if (__read_u32(bytes, candidate) == zip64_end_record_signature) {
                    zip64_offset = candidate;
                    zip64_found = true;
                }
            }
        }
        if (!zip64_found) {
            return error.InvalidArchive;
        }
        const record_size = __read_u64(bytes, zip64_offset + 4) + 12;
        if (record_size < zip64_end_record_size) {
            return error.InvalidArchive;
        }
        if (zip64_offset + record_size != locator_offset) {
            return error.InvalidArchive;
        }
        const zip64_disk_number: u64 = __read_u32(bytes, zip64_offset + 16);
        const zip64_directory_disk: u64 = __read_u32(bytes, zip64_offset + 20);
        if (zip64_disk_number != 0) {
            return error.UnsupportedArchive;
        }
        if (zip64_directory_disk != 0) {
            return error.UnsupportedArchive;
        }
        entries_on_disk = __read_u64(bytes, zip64_offset + 24);
        entry_count = __read_u64(bytes, zip64_offset + 32);
        directory_size = __read_u64(bytes, zip64_offset + 40);
        directory_offset = __read_u64(bytes, zip64_offset + 48);
        directory_end = zip64_offset;
    }
    if (!has_locator) {
        if (disk_number != 0) {
            return error.UnsupportedArchive;
        }
        if (directory_disk != 0) {
            return error.UnsupportedArchive;
        }
    }
    if (entries_on_disk != entry_count) {
        return error.UnsupportedArchive;
    }
    if (directory_offset > directory_end) {
        return error.InvalidArchive;
    }
    if (directory_size > directory_end - directory_offset) {
        return error.InvalidArchive;
    }
    const shift = directory_end - directory_offset - directory_size;
    assert(directory_offset + shift + directory_size == directory_end);
    assert(directory_end <= bytes_length);
    return .{
        .entry_count = entry_count,
        .directory_offset = directory_offset + shift,
        .directory_size = directory_size,
        .comment = comment,
        .shift = shift,
    };
}

//
// Returns the archive comment of the archive in bytes, borrowed from bytes,
// so a caller reads it without parsing every entry. The end records are
// checked as parse checks them, so a multi-disk archive is refused here too.
//
pub fn archive_comment(bytes: []const u8) Error![]const u8 {
    assert(bytes.len <= std.math.maxInt(usize));
    assert(end_record_size == 22);
    const end_record = try __find_end_record(bytes);
    assert(end_record.comment.len <= 65_535);
    assert(end_record.directory_offset + end_record.directory_size <= bytes.len);
    return end_record.comment;
}

//
// Holds what parse takes from an entry's local file header: where the raw
// content starts, and the extended timestamp modification time when the
// local extra fields carry one the central directory does not.
//
pub const LocalHeader = struct {
    //
    // The offset of the raw compressed content in the archive bytes, after
    // the local header, name and extra fields.
    //
    data_offset: u64,
    //
    // The modification time from the local extended timestamp extra field,
    // or null when the local header carries none.
    //
    modified_unix: ?i64,
};

//
// Checks the local file header at local_offset in bytes against the name and
// method the central directory records, and returns where the raw content
// starts. The local name and method must match the central directory,
// because a reader that trusts one record for the name and the other for
// the content would hand back content under the wrong name. The local sizes
// and checksum are not checked: a data descriptor entry leaves them zero,
// and the central directory values are the ones extract verifies against.
//
pub fn __check_local_header(
    bytes: []const u8,
    local_offset: u64,
    name: []const u8,
    method: u16,
) Error!LocalHeader {
    assert(name.len <= 65_535);
    assert(local_header_size == 30);
    if (local_offset + local_header_size > bytes.len) {
        return error.InvalidArchive;
    }
    if (__read_u32(bytes, local_offset) != local_header_signature) {
        return error.InvalidArchive;
    }
    const local_method = __read_u16(bytes, local_offset + 8);
    if (local_method != method) {
        return error.InvalidArchive;
    }
    const name_length: u64 = __read_u16(bytes, local_offset + 26);
    const extra_length: u64 = __read_u16(bytes, local_offset + 28);
    const name_start = local_offset + local_header_size;
    const extra_start = name_start + name_length;
    const data_offset = extra_start + extra_length;
    if (data_offset > bytes.len) {
        return error.InvalidArchive;
    }
    const local_name = bytes[@intCast(name_start)..@intCast(extra_start)];
    if (!std.mem.eql(u8, local_name, name)) {
        return error.InvalidArchive;
    }
    const extra = bytes[@intCast(extra_start)..@intCast(data_offset)];
    const extra_fields = try __parse_extra_fields(extra);
    assert(data_offset >= local_offset + local_header_size);
    assert(data_offset <= bytes.len);
    return .{
        .data_offset = data_offset,
        .modified_unix = extra_fields.modified_unix,
    };
}

//
// Reads the central directory of the archive in bytes and returns its
// entries in central directory order, which the caller owns and frees with
// allocator. Entry names and comments borrow from bytes, so bytes must
// outlive the entries. Every local header is checked against its central
// directory entry and every content range is checked to lie before the
// central directory, so an entry extract later reads cannot point outside
// the archive or into another record. Entries of any compression method and
// encrypted entries parse, so a caller can list them; extract refuses the
// ones it cannot decode. Duplicate names parse as separate entries.
//
pub fn parse(allocator: Allocator, bytes: []const u8) (Error || Allocator.Error)![]Entry {
    assert(bytes.len <= std.math.maxInt(usize));
    assert(central_header_size == 46);
    const end_record = try __find_end_record(bytes);
    if (end_record.entry_count > end_record.directory_size / central_header_size) {
        if (end_record.entry_count != 0) {
            return error.InvalidArchive;
        }
    }
    const entry_count: usize = @intCast(end_record.entry_count);

    const entries = try allocator.alloc(Entry, entry_count);
    errdefer allocator.free(entries);

    const directory_end = end_record.directory_offset + end_record.directory_size;
    var cursor = end_record.directory_offset;
    var index: usize = 0;
    while (index < entry_count) {
        if (cursor + central_header_size > directory_end) {
            return error.InvalidArchive;
        }
        if (__read_u32(bytes, cursor) != central_header_signature) {
            return error.InvalidArchive;
        }
        const version_made_by = __read_u16(bytes, cursor + 4);
        const version_needed = __read_u16(bytes, cursor + 6);
        const flags = __read_u16(bytes, cursor + 8);
        const method = __read_u16(bytes, cursor + 10);
        const dos_time = __read_u16(bytes, cursor + 12);
        const dos_date = __read_u16(bytes, cursor + 14);
        const crc32 = __read_u32(bytes, cursor + 16);
        const compressed_field: u64 = __read_u32(bytes, cursor + 20);
        const size_field: u64 = __read_u32(bytes, cursor + 24);
        const name_length: u64 = __read_u16(bytes, cursor + 28);
        const extra_length: u64 = __read_u16(bytes, cursor + 30);
        const comment_length: u64 = __read_u16(bytes, cursor + 32);
        const disk_start_field = __read_u16(bytes, cursor + 34);
        const external_attributes = __read_u32(bytes, cursor + 38);
        const local_offset_field: u64 = __read_u32(bytes, cursor + 42);
        const name_start = cursor + central_header_size;
        const extra_start = name_start + name_length;
        const comment_start = extra_start + extra_length;
        const next_cursor = comment_start + comment_length;
        if (next_cursor > directory_end) {
            return error.InvalidArchive;
        }
        const name = bytes[@intCast(name_start)..@intCast(extra_start)];
        const extra = bytes[@intCast(extra_start)..@intCast(comment_start)];
        const comment = bytes[@intCast(comment_start)..@intCast(next_cursor)];
        const extra_fields = try __parse_extra_fields(extra);
        var size = size_field;
        var compressed_size = compressed_field;
        var local_offset_stored = local_offset_field;
        var zip64_index: u32 = 0;
        if (size_field == zip64_sentinel32) {
            if (zip64_index >= extra_fields.zip64_value_count) {
                return error.InvalidArchive;
            }
            size = extra_fields.zip64_values[zip64_index];
            zip64_index += 1;
        }
        if (compressed_field == zip64_sentinel32) {
            if (zip64_index >= extra_fields.zip64_value_count) {
                return error.InvalidArchive;
            }
            compressed_size = extra_fields.zip64_values[zip64_index];
            zip64_index += 1;
        }
        if (local_offset_field == zip64_sentinel32) {
            if (zip64_index >= extra_fields.zip64_value_count) {
                return error.InvalidArchive;
            }
            local_offset_stored = extra_fields.zip64_values[zip64_index];
            zip64_index += 1;
        }
        if (disk_start_field == zip64_sentinel16) {
            if (zip64_index >= extra_fields.zip64_value_count) {
                return error.InvalidArchive;
            }
            if (extra_fields.zip64_values[zip64_index] != 0) {
                return error.UnsupportedArchive;
            }
            zip64_index += 1;
        } else {
            if (disk_start_field != 0) {
                return error.UnsupportedArchive;
            }
        }
        const local_offset = local_offset_stored + end_record.shift;
        if (local_offset >= end_record.directory_offset) {
            if (entry_count != 0) {
                return error.InvalidArchive;
            }
        }
        const local_header = try __check_local_header(bytes, local_offset, name, method);
        const data_offset = local_header.data_offset;
        if (data_offset > end_record.directory_offset) {
            return error.InvalidArchive;
        }
        if (compressed_size > end_record.directory_offset - data_offset) {
            return error.InvalidArchive;
        }
        var mode: u32 = 0;
        if (@divFloor(version_made_by, 256) == 3) {
            mode = @divFloor(external_attributes, 65_536);
        }
        var is_directory = false;
        if (name.len > 0) {
            if (name[name.len - 1] == '/') {
                is_directory = true;
            }
        }
        if (mode & 0o170_000 == 0o040_000) {
            is_directory = true;
        }
        var is_symlink = false;
        if (mode & 0o170_000 == 0o120_000) {
            is_symlink = true;
        }
        var modified_unix = unix_from_dos_date_time(dos_date, dos_time);
        if (local_header.modified_unix) |local_modified| {
            modified_unix = local_modified;
        }
        if (extra_fields.modified_unix) |central_modified| {
            modified_unix = central_modified;
        }
        entries[index] = .{
            .name = name,
            .comment = comment,
            .method = method,
            .flags = flags,
            .crc32 = crc32,
            .size = size,
            .compressed_size = compressed_size,
            .modified_unix = modified_unix,
            .mode = mode,
            .external_attributes = external_attributes,
            .version_needed = version_needed,
            .is_directory = is_directory,
            .is_symlink = is_symlink,
            .local_offset = local_offset,
            .data_offset = data_offset,
        };
        cursor = next_cursor;
        index += 1;
    }
    if (cursor != directory_end) {
        return error.InvalidArchive;
    }
    assert(index == entry_count);
    assert(cursor == directory_end);
    return entries;
}

//
// Returns the raw compressed content of entry in bytes, borrowed from bytes,
// for a caller that hands the content on without decoding it or decodes it
// elsewhere. The entry must come from parse of the same bytes; a range
// outside bytes returns an empty slice rather than reading past the end.
//
pub fn raw_data(bytes: []const u8, entry: *const Entry) []const u8 {
    assert(entry.name.len <= 65_535);
    assert(entry.data_offset <= std.math.maxInt(u64));
    if (entry.data_offset > bytes.len) {
        return "";
    }
    if (entry.compressed_size > bytes.len - entry.data_offset) {
        return "";
    }
    const start: usize = @intCast(entry.data_offset);
    const end: usize = @intCast(entry.data_offset + entry.compressed_size);
    assert(end <= bytes.len);
    assert(end - start == entry.compressed_size);
    return bytes[start..end];
}

//
// Inflates the raw deflate stream in compressed into a new slice of exactly
// expected_size bytes, which the caller owns and frees with allocator. The
// size is known from the central directory, so the output is allocated once
// at that size and a stream that produces more or fewer bytes is a size
// mismatch, while a stream that is not deflate data is an invalid archive.
// Bytes after the end of the deflate stream inside compressed are not
// checked; the size and checksum checks in extract cover the content.
//
pub fn __inflate_data(
    allocator: Allocator,
    compressed: []const u8,
    expected_size: u64,
) (Error || Allocator.Error)![]u8 {
    assert(expected_size <= std.math.maxInt(usize));
    assert(flate.max_window_len == 65_536);

    const output = try allocator.alloc(u8, @intCast(expected_size));
    errdefer allocator.free(output);

    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);

    var input = std.Io.Reader.fixed(compressed);
    var decompress = flate.Decompress.init(&input, .raw, window);
    decompress.reader.readSliceAll(output) catch {
        if (decompress.err) |decompress_error| {
            if (decompress_error == error.EndOfStream) {
                return error.SizeMismatch;
            }
        }
        return error.InvalidArchive;
    };
    const extra_byte = decompress.reader.takeByte() catch |take_error| {
        if (take_error == error.EndOfStream) {
            assert(output.len == expected_size);
            assert(window.len == flate.max_window_len);
            return output;
        }
        return error.InvalidArchive;
    };
    _ = extra_byte;
    return error.SizeMismatch;
}

//
// Deflates data into a new slice holding a raw deflate stream, which the
// caller owns and frees with allocator. The stream has no zlib or gzip
// wrapper, because a ZIP entry carries the raw stream and records the
// checksum and sizes in its own fields. Compression uses the default
// deflate level, the level Node.js uses when a program chooses none.
//
pub fn __deflate_data(allocator: Allocator, data: []const u8) (Error || Allocator.Error)![]u8 {
    assert(data.len <= std.math.maxInt(usize));
    assert(flate.max_window_len == 65_536);

    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);

    var allocating = try std.Io.Writer.Allocating.initCapacity(allocator, 64);
    errdefer allocating.deinit();

    var compress = flate.Compress.init(
        &allocating.writer,
        window,
        .raw,
        flate.Compress.Options.default,
    ) catch {
        return error.OutOfMemory;
    };
    compress.writer.writeAll(data) catch {
        return error.OutOfMemory;
    };
    compress.finish() catch {
        return error.OutOfMemory;
    };
    const compressed = try allocating.toOwnedSlice();
    assert(compressed.len > 0);
    assert(window.len == flate.max_window_len);
    return compressed;
}

//
// Extracts the uncompressed content of entry from the archive in bytes into
// a new slice the caller owns and frees with allocator. The entry must come
// from parse of the same bytes. An entry whose recorded size is larger than
// max_output is refused before anything is allocated, so a caller bounds
// the memory an untrusted archive can make it allocate. Encrypted entries
// and methods other than store and deflate are refused, and the content is
// checked against the recorded size and CRC-32, so corrupt content is an
// error rather than bytes a program trusts.
//
pub fn extract(
    allocator: Allocator,
    bytes: []const u8,
    entry: *const Entry,
    max_output: u64,
) (Error || Allocator.Error)![]u8 {
    assert(entry.name.len <= 65_535);
    assert(max_output <= std.math.maxInt(u64));
    if (entry.flags & flag_encrypted != 0) {
        return error.EncryptedEntry;
    }
    if (entry.flags & flag_strong_encryption != 0) {
        return error.EncryptedEntry;
    }
    if (entry.method != 0) {
        if (entry.method != 8) {
            return error.UnsupportedMethod;
        }
    }
    if (entry.size > max_output) {
        return error.OutputTooLarge;
    }
    if (entry.data_offset > bytes.len) {
        return error.InvalidArchive;
    }
    if (entry.compressed_size > bytes.len - entry.data_offset) {
        return error.InvalidArchive;
    }
    const compressed = raw_data(bytes, entry);
    assert(compressed.len == entry.compressed_size);
    var output: []u8 = undefined;
    if (entry.method == 0) {
        if (entry.compressed_size != entry.size) {
            return error.SizeMismatch;
        }
        output = try allocator.dupe(u8, compressed);
    } else {
        output = try __inflate_data(allocator, compressed, entry.size);
    }
    errdefer allocator.free(output);
    assert(output.len == entry.size);
    var crc = std.hash.Crc32.init();
    crc.update(output);
    if (crc.final() != entry.crc32) {
        return error.CrcMismatch;
    }
    assert(output.len <= max_output);
    return output;
}

//
// Holds one entry write_archive has validated and compressed, ready to lay
// out as a local header and a central directory entry. The compressed slice
// is owned by the prepared entry and freed once the archive is written; the
// name, comment and content slices borrow from the caller's WriteEntry.
//
pub const PreparedEntry = struct {
    //
    // The entry name to store, borrowed from the caller's entry.
    //
    name: []const u8,
    //
    // The entry comment to store, borrowed from the caller's entry.
    //
    comment: []const u8,
    //
    // The compression method to store: 0 for store or 8 for deflate.
    //
    method: u16,
    //
    // The CRC-32 of the uncompressed content.
    //
    crc32: u32,
    //
    // The uncompressed size in bytes.
    //
    size: u64,
    //
    // The owned compressed content, freed after the archive is written.
    //
    compressed: []u8,
    //
    // The DOS date and time fields converted from the modification time.
    //
    dos_date_time: DosDateTime,
    //
    // The normalized Unix mode, file type and permission bits together, to
    // record in the external attributes.
    //
    mode: u32,
    //
    // Whether the entry is a directory, from its trailing slash.
    //
    is_directory: bool,
    //
    // The offset of the local header in the archive being written, filled
    // in as the local headers are laid out for the central directory.
    //
    local_offset: u64,
    //
    // The version needed to extract the entry, filled in with the local
    // offset because ZIP64 need depends on where the entry lands.
    //
    version_needed: u16,
};

//
// Returns the Unix mode to record for an entry a caller asked to write: a
// full mode as given, permission bits with the file type the entry kind
// implies, or the usual mode for the kind when the caller gave zero. The
// kind comes from the trailing slash and the symlink target, the same signs
// parse reads back.
//
pub fn __normalized_mode(entry: *const WriteEntry, is_directory: bool) u32 {
    assert(entry.name.len > 0);
    assert(entry.mode <= 0o177_777);
    if (entry.mode & 0o170_000 != 0) {
        return entry.mode;
    }
    var file_type: u32 = 0o100_000;
    var permissions: u32 = 0o644;
    if (is_directory) {
        file_type = 0o040_000;
        permissions = 0o755;
    }
    if (entry.symlink_target != null) {
        file_type = 0o120_000;
        permissions = 0o777;
    }
    if (entry.mode != 0) {
        permissions = entry.mode & 0o7777;
    }
    const mode = file_type | permissions;
    assert(mode & 0o170_000 != 0);
    assert(mode <= 0o177_777);
    return mode;
}

//
// Returns the 32-bit field value to store for a size or offset: the value
// itself below the ZIP64 threshold, and the sentinel at or above it, where
// the true value goes in a ZIP64 extra field or the ZIP64 end record. The
// threshold is the sentinel value itself in ordinary writing; the test form
// lowers it so ZIP64 layout is exercised without a four-gigabyte archive.
//
pub fn __field32(value: u64, threshold: u64) u32 {
    assert(threshold >= 1);
    assert(threshold <= zip64_sentinel32);
    if (value >= threshold) {
        return zip64_sentinel32;
    }
    assert(value < zip64_sentinel32);
    assert(value <= std.math.maxInt(u32));
    return @intCast(value);
}

//
// Writes the archive write_archive describes, with the size and offset at
// which ZIP64 fields take over given by threshold instead of the sentinel
// value, so tests write and read back the ZIP64 layout at small sizes. The
// entry count field takes over at the smaller of threshold and the 16-bit
// sentinel, as it does at full size. Everything else is write_archive.
//
pub fn __write_archive_with_zip64_threshold(
    allocator: Allocator,
    entries: []const WriteEntry,
    options: WriteOptions,
    threshold: u64,
) (Error || Allocator.Error)![]u8 {
    assert(threshold >= 1);
    assert(threshold <= zip64_sentinel32);
    if (options.comment.len > 65_535) {
        return error.InvalidEntry;
    }
    if (std.mem.indexOfScalar(u8, options.comment, 0) != null) {
        return error.InvalidEntry;
    }

    var prepared: std.ArrayList(PreparedEntry) = .empty;
    defer {
        for (prepared.items) |*prepared_entry| {
            allocator.free(prepared_entry.compressed);
        }
        prepared.deinit(allocator);
    }

    for (entries) |*entry| {
        if (entry.name.len == 0) {
            return error.InvalidEntry;
        }
        if (entry.name.len > 65_535) {
            return error.InvalidEntry;
        }
        if (entry.comment.len > 65_535) {
            return error.InvalidEntry;
        }
        if (std.mem.indexOfScalar(u8, entry.name, 0) != null) {
            return error.InvalidEntry;
        }
        if (std.mem.indexOfScalar(u8, entry.comment, 0) != null) {
            return error.InvalidEntry;
        }
        if (entry.method != 0) {
            if (entry.method != 8) {
                return error.UnsupportedMethod;
            }
        }
        if (entry.mode > 0o177_777) {
            return error.InvalidEntry;
        }
        var is_directory = false;
        if (entry.name[entry.name.len - 1] == '/') {
            is_directory = true;
        }
        var content = entry.data;
        if (entry.symlink_target) |target| {
            if (is_directory) {
                return error.InvalidEntry;
            }
            if (entry.data.len != 0) {
                return error.InvalidEntry;
            }
            if (target.len == 0) {
                return error.InvalidEntry;
            }
            content = target;
        }
        if (is_directory) {
            if (content.len != 0) {
                return error.InvalidEntry;
            }
        }
        var crc = std.hash.Crc32.init();
        crc.update(content);
        var compressed: []u8 = undefined;
        if (entry.method == 0) {
            compressed = try allocator.dupe(u8, content);
        } else {
            compressed = try __deflate_data(allocator, content);
        }
        errdefer allocator.free(compressed);
        try prepared.append(allocator, .{
            .name = entry.name,
            .comment = entry.comment,
            .method = entry.method,
            .crc32 = crc.final(),
            .size = @intCast(content.len),
            .compressed = compressed,
            .dos_date_time = dos_date_time_from_unix(entry.modified_unix),
            .mode = __normalized_mode(entry, is_directory),
            .is_directory = is_directory,
            .local_offset = 0,
            .version_needed = 20,
        });
    }

    var archive: std.ArrayList(u8) = .empty;
    errdefer archive.deinit(allocator);

    for (prepared.items) |*prepared_entry| {
        prepared_entry.local_offset = @intCast(archive.items.len);
        var needs_zip64 = false;
        if (prepared_entry.size >= threshold) {
            needs_zip64 = true;
        }
        if (prepared_entry.compressed.len >= threshold) {
            needs_zip64 = true;
        }
        if (prepared_entry.local_offset >= threshold) {
            needs_zip64 = true;
        }
        if (needs_zip64) {
            prepared_entry.version_needed = 45;
        }
        var extra_length: u16 = 0;
        if (prepared_entry.size >= threshold) {
            extra_length = 20;
        }
        if (prepared_entry.compressed.len >= threshold) {
            extra_length = 20;
        }
        try __append_u32(&archive, allocator, local_header_signature);
        try __append_u16(&archive, allocator, prepared_entry.version_needed);
        try __append_u16(&archive, allocator, flag_utf8);
        try __append_u16(&archive, allocator, prepared_entry.method);
        try __append_u16(&archive, allocator, prepared_entry.dos_date_time.time);
        try __append_u16(&archive, allocator, prepared_entry.dos_date_time.date);
        try __append_u32(&archive, allocator, prepared_entry.crc32);
        const compressed_field = __field32(prepared_entry.compressed.len, threshold);
        try __append_u32(&archive, allocator, compressed_field);
        try __append_u32(&archive, allocator, __field32(prepared_entry.size, threshold));
        try __append_u16(&archive, allocator, @intCast(prepared_entry.name.len));
        try __append_u16(&archive, allocator, extra_length);
        try archive.appendSlice(allocator, prepared_entry.name);
        if (extra_length != 0) {
            try __append_u16(&archive, allocator, extra_zip64);
            try __append_u16(&archive, allocator, 16);
            try __append_u64(&archive, allocator, prepared_entry.size);
            try __append_u64(&archive, allocator, prepared_entry.compressed.len);
        }
        try archive.appendSlice(allocator, prepared_entry.compressed);
    }

    const directory_offset: u64 = @intCast(archive.items.len);
    for (prepared.items) |*prepared_entry| {
        var zip64_value_count: u16 = 0;
        if (prepared_entry.size >= threshold) {
            zip64_value_count += 1;
        }
        if (prepared_entry.compressed.len >= threshold) {
            zip64_value_count += 1;
        }
        if (prepared_entry.local_offset >= threshold) {
            zip64_value_count += 1;
        }
        var extra_length: u16 = 0;
        if (zip64_value_count != 0) {
            extra_length = 4 + zip64_value_count * 8;
        }
        var external_attributes = prepared_entry.mode * 65_536;
        if (prepared_entry.is_directory) {
            external_attributes |= 0x10;
        }
        const version_made_by: u16 = 3 * 256 + prepared_entry.version_needed;
        try __append_u32(&archive, allocator, central_header_signature);
        try __append_u16(&archive, allocator, version_made_by);
        try __append_u16(&archive, allocator, prepared_entry.version_needed);
        try __append_u16(&archive, allocator, flag_utf8);
        try __append_u16(&archive, allocator, prepared_entry.method);
        try __append_u16(&archive, allocator, prepared_entry.dos_date_time.time);
        try __append_u16(&archive, allocator, prepared_entry.dos_date_time.date);
        try __append_u32(&archive, allocator, prepared_entry.crc32);
        const compressed_field = __field32(prepared_entry.compressed.len, threshold);
        try __append_u32(&archive, allocator, compressed_field);
        try __append_u32(&archive, allocator, __field32(prepared_entry.size, threshold));
        try __append_u16(&archive, allocator, @intCast(prepared_entry.name.len));
        try __append_u16(&archive, allocator, extra_length);
        try __append_u16(&archive, allocator, @intCast(prepared_entry.comment.len));
        try __append_u16(&archive, allocator, 0);
        try __append_u16(&archive, allocator, 0);
        try __append_u32(&archive, allocator, external_attributes);
        try __append_u32(&archive, allocator, __field32(prepared_entry.local_offset, threshold));
        try archive.appendSlice(allocator, prepared_entry.name);
        if (zip64_value_count != 0) {
            try __append_u16(&archive, allocator, extra_zip64);
            try __append_u16(&archive, allocator, zip64_value_count * 8);
            if (prepared_entry.size >= threshold) {
                try __append_u64(&archive, allocator, prepared_entry.size);
            }
            if (prepared_entry.compressed.len >= threshold) {
                try __append_u64(&archive, allocator, prepared_entry.compressed.len);
            }
            if (prepared_entry.local_offset >= threshold) {
                try __append_u64(&archive, allocator, prepared_entry.local_offset);
            }
        }
        try archive.appendSlice(allocator, prepared_entry.comment);
    }
    const directory_size: u64 = @as(u64, @intCast(archive.items.len)) - directory_offset;
    const entry_count: u64 = @intCast(prepared.items.len);
    var count_threshold = threshold;
    if (count_threshold > zip64_sentinel16) {
        count_threshold = zip64_sentinel16;
    }
    var needs_zip64_end = false;
    if (entry_count >= count_threshold) {
        needs_zip64_end = true;
    }
    if (directory_size >= threshold) {
        needs_zip64_end = true;
    }
    if (directory_offset >= threshold) {
        needs_zip64_end = true;
    }
    if (needs_zip64_end) {
        const zip64_offset: u64 = @intCast(archive.items.len);
        try __append_u32(&archive, allocator, zip64_end_record_signature);
        try __append_u64(&archive, allocator, zip64_end_record_size - 12);
        try __append_u16(&archive, allocator, 3 * 256 + 45);
        try __append_u16(&archive, allocator, 45);
        try __append_u32(&archive, allocator, 0);
        try __append_u32(&archive, allocator, 0);
        try __append_u64(&archive, allocator, entry_count);
        try __append_u64(&archive, allocator, entry_count);
        try __append_u64(&archive, allocator, directory_size);
        try __append_u64(&archive, allocator, directory_offset);
        try __append_u32(&archive, allocator, zip64_locator_signature);
        try __append_u32(&archive, allocator, 0);
        try __append_u64(&archive, allocator, zip64_offset);
        try __append_u32(&archive, allocator, 1);
    }
    var count_field: u16 = zip64_sentinel16;
    if (entry_count < count_threshold) {
        count_field = @intCast(entry_count);
    }
    try __append_u32(&archive, allocator, end_record_signature);
    try __append_u16(&archive, allocator, 0);
    try __append_u16(&archive, allocator, 0);
    try __append_u16(&archive, allocator, count_field);
    try __append_u16(&archive, allocator, count_field);
    try __append_u32(&archive, allocator, __field32(directory_size, threshold));
    try __append_u32(&archive, allocator, __field32(directory_offset, threshold));
    try __append_u16(&archive, allocator, @intCast(options.comment.len));
    try archive.appendSlice(allocator, options.comment);
    assert(archive.items.len >= end_record_size);
    assert(directory_offset + directory_size <= archive.items.len);
    return archive.toOwnedSlice(allocator);
}

//
// Writes entries as one ZIP archive in a new slice the caller owns and frees
// with allocator: a local header and content per entry, the central
// directory, and the end of central directory record with the archive
// comment from options. Names and comments are flagged UTF-8, the Unix mode
// goes in the external attributes of a Unix-made entry as Node.js writes
// it, modification times convert to the DOS fields, and no data descriptor
// is written because every size and checksum is known before its local
// header. ZIP64 extra fields and end records appear when a size, an offset
// or the entry count reaches the sentinel value of its field.
//
pub fn write_archive(
    allocator: Allocator,
    entries: []const WriteEntry,
    options: WriteOptions,
) (Error || Allocator.Error)![]u8 {
    assert(entries.len <= std.math.maxInt(usize));
    assert(options.comment.len <= std.math.maxInt(usize));
    const archive = try __write_archive_with_zip64_threshold(
        allocator,
        entries,
        options,
        zip64_sentinel32,
    );
    assert(archive.len >= end_record_size);
    assert(archive.len > options.comment.len);
    return archive;
}

test {
    _ = @import("node-zip-core.test.zig");
}
