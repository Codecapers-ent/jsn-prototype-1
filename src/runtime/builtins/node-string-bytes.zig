//
// A port of node's StringBytes (src/string_bytes.cc, node v26.15.0) and of ParseEncoding
// (src/api/encoding.cc): turning a string into bytes in one of node's encodings (Write),
// how many bytes that takes (StorageSize and Size), and turning bytes into a string
// (Encode). node:buffer's slices, writes, fill and indexOf, and the stream writes of
// node:http2, run through these. Each function keeps node's branches in node's order,
// and the simdutf, nbytes and V8 functions it calls are the ports in simdutf.zig,
// nbytes.zig and v8-unicode.zig.
//
// A V8 string's flat content is a one-byte or a two-byte vector, and jsn's string.Units is
// that content. node's code picks external strings for long results to spare V8's
// garbage collector (ExternString, EXTERN_APEX) and stack buffers for short ones
// (MaybeStackBuffer); those choose only where the units live, so here every result is an
// ordinary jsn string made from the units. docs/node-modules.md explains where node:buffer
// uses this.
//

const std = @import("std");
const errors = @import("../errors.zig");
const nbytes = @import("nbytes.zig");
const node_i18n = @import("node-i18n.zig");
const runtime_state = @import("../runtime-state.zig");
const simdutf = @import("simdutf.zig");
const string = @import("../string.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const v8_unicode = @import("v8-unicode.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// node's `enum encoding` (src/node.h), by its own numbers: internalBinding('buffer') takes
// these numbers, and string_decoder's `encodings` array, which buffer.js's encodingsMap is
// made from, names them. LATIN1 is BINARY and UTF16LE is UCS2 in node's enum.
//
pub const Encoding = enum(u8) {
    ascii = 0,
    utf8 = 1,
    base64 = 2,
    ucs2 = 3,
    latin1 = 4,
    hex = 5,
    buffer = 6,
    base64url = 7,
};

//
// The names string_decoder's `encodings` array gives each Encoding number, which
// buffer.js's encodingsMap maps back to the number.
//
pub const encoding_names = [_][]const u8{ "ascii", "utf8", "base64", "utf16le", "latin1", "hex", "buffer", "base64url" };

//
// StringEqualNoCase (src/util-inl.h): whether two C strings are equal, ASCII letters
// compared without case. `a` is read as a C string, ending at its first NUL.
//
pub fn string_equal_no_case(a: []const u8, b: []const u8) bool {
    var index: usize = 0;
    while (true) {
        const left = char_at(a, index);
        const right = char_at(b, index);
        if (std.ascii.toLower(left) != std.ascii.toLower(right)) return false;
        if (left == 0) return true;
        index += 1;
    }
}

//
// The C string's character at `index`: its byte, or NUL at and after its end.
//
pub fn char_at(text: []const u8, index: usize) u8 {
    if (index >= text.len) return 0;
    return text[index];
}

//
// strncmp(text + start, literal, n) == 0, for a literal of n - 1 characters and its NUL.
//
pub fn c_equal_at(text: []const u8, start: usize, literal: []const u8) bool {
    var index: usize = 0;
    while (index <= literal.len) : (index += 1) {
        const expected: u8 = if (index < literal.len) literal[index] else 0;
        const got = char_at(text, start + index);
        if (got != expected) return false;
        if (got == 0) return true;
    }
    return true;
}

//
// ParseEncoding(const char*, default): the encoding a name names, a few exact spellings
// first, then the names without case, else `default_encoding`. `encoding` is the name's
// UTF-8 bytes, read as a C string.
//
pub fn parse_encoding_name(given: []const u8, default_encoding: Encoding) Encoding {
    const end = std.mem.indexOfScalar(u8, given, 0) orelse given.len;
    const encoding = given[0..end];
    switch (char_at(encoding, 0)) {
        'u', 'U' => {
            if (char_at(encoding, 1) == 't' and char_at(encoding, 2) == 'f') {
                const skip: usize = if (char_at(encoding, 3) == '-') 4 else 3;
                if (char_at(encoding, skip) == '8' and char_at(encoding, skip + 1) == 0) return .utf8;
                if (c_equal_at(encoding, skip, "16le")) return .ucs2;
            } else if (char_at(encoding, 1) == 'c' and char_at(encoding, 2) == 's') {
                const skip: usize = if (char_at(encoding, 3) == '-') 4 else 3;
                if (char_at(encoding, skip) == '2' and char_at(encoding, skip + 1) == 0) return .ucs2;
            }
            if (string_equal_no_case(encoding, "utf8")) return .utf8;
            if (string_equal_no_case(encoding, "utf-8")) return .utf8;
            if (string_equal_no_case(encoding, "ucs2")) return .ucs2;
            if (string_equal_no_case(encoding, "ucs-2")) return .ucs2;
            if (string_equal_no_case(encoding, "utf16le")) return .ucs2;
            if (string_equal_no_case(encoding, "utf-16le")) return .ucs2;
        },
        'l', 'L' => {
            if (char_at(encoding, 1) == 'a') {
                if (c_equal_at(encoding, 2, "tin1")) return .latin1;
            }
            if (string_equal_no_case(encoding, "latin1")) return .latin1;
        },
        'b', 'B' => {
            if (char_at(encoding, 1) == 'i') {
                if (c_equal_at(encoding, 2, "nary")) return .latin1;
            } else if (char_at(encoding, 1) == 'u') {
                if (c_equal_at(encoding, 2, "ffer")) return .buffer;
            } else if (char_at(encoding, 1) == 'a') {
                if (c_equal_at(encoding, 2, "se64")) return .base64;
                if (c_equal_at(encoding, 2, "se64url")) return .base64url;
            }
            if (string_equal_no_case(encoding, "binary")) return .latin1;
            if (string_equal_no_case(encoding, "buffer")) return .buffer;
            if (string_equal_no_case(encoding, "base64")) return .base64;
            if (string_equal_no_case(encoding, "base64url")) return .base64url;
        },
        'a', 'A' => {
            if (char_at(encoding, 1) == 's') {
                if (c_equal_at(encoding, 2, "cii")) return .ascii;
            }
            if (string_equal_no_case(encoding, "ascii")) return .ascii;
        },
        'h', 'H' => {
            if (char_at(encoding, 1) == 'e') {
                if (char_at(encoding, 2) == 'x' and char_at(encoding, 3) == 0) return .hex;
            }
            if (string_equal_no_case(encoding, "hex")) return .hex;
        },
        else => {},
    }
    return default_encoding;
}

//
// ParseEncoding(isolate, encoding_v, default): `default_encoding` for a value that is not a
// string, else the encoding its UTF-8 (node's Utf8Value) names.
//
pub fn parse_encoding(rt: *Runtime, encoding_v: Value, default_encoding: Encoding) Encoding {
    if (!value_module.is_string(encoding_v)) return default_encoding;
    const gpa = runtime_state.system_allocator(rt);
    const bytes = utf8_value(gpa, string.units_of(rt, encoding_v)) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(bytes);
    return parse_encoding_name(bytes, default_encoding);
}

//
// MakeUtf8String (src/util.cc), which node's Utf8Value runs: a one-byte string's UTF-8 by
// simdutf's Latin-1 conversion, a two-byte one's by simdutf's UTF-16 conversion, or by V8's
// writer, which replaces lone surrogates, when simdutf refuses it. The caller frees it.
//
pub fn utf8_value(gpa: Allocator, units: string.Units) Allocator.Error![]u8 {
    if (units.latin1) |narrow| {
        const expected_length = simdutf.utf8_length_from_latin1(narrow);
        const target = try gpa.alloc(u8, expected_length + 1);
        const actual_length = simdutf.latin1_to_utf8_convert(narrow, target);
        return shrink_to(gpa, target, actual_length);
    }
    const wide = units.utf16.?;
    const storage = wide.len * 3 + 1;
    const target = try gpa.alloc(u8, storage);
    var actual_length = simdutf.utf16_to_utf8_convert(wide, target);
    if (actual_length == 0) {
        actual_length = v8_unicode.write_utf8(units, target, storage, false, true);
    }
    return shrink_to(gpa, target, actual_length);
}

//
// TwoByteValue (src/util.cc): a string's units, two bytes each. The caller frees it.
//
pub fn two_byte_value(gpa: Allocator, units: string.Units) Allocator.Error![]u16 {
    const count = string.units_length(units);
    const target = try gpa.alloc(u16, count);
    for (target, 0..) |*unit, index| unit.* = string.unit_at(units, index);
    return target;
}

//
// Returns the first `length` items of `memory`, giving back the rest.
//
fn shrink_to(gpa: Allocator, memory: []u8, length: usize) Allocator.Error![]u8 {
    if (gpa.resize(memory, length)) return memory[0..length];
    const copy = try gpa.alloc(u8, length);
    @memcpy(copy, memory[0..length]);
    gpa.free(memory);
    return copy;
}

//
// keep_buflen_in_range: a length no greater than INT_MAX.
//
pub fn keep_buflen_in_range(len: usize) usize {
    const int_max: usize = std.math.maxInt(i32);
    if (len > int_max) return int_max;
    return len;
}

//
// StringBytes::WriteUCS2: as many whole units as fit, little-endian, whatever the buffer's
// alignment; the last unit goes in on its own when the buffer is not two-byte aligned, as
// node writes it.
//
pub fn write_ucs2(buf: []u8, buflen: usize, units: string.Units) usize {
    const max_chars = buflen / 2;
    const nchars = @min(max_chars, string.units_length(units));
    if (nchars == 0) return 0;
    if (@intFromPtr(buf.ptr) % 2 == 0) {
        for (0..nchars) |index| std.mem.writeInt(u16, buf[index * 2 ..][0..2], string.unit_at(units, index), .little);
    } else {
        for (0..nchars - 1) |index| std.mem.writeInt(u16, buf[index * 2 ..][0..2], string.unit_at(units, index), .little);
        const last = string.unit_at(units, nchars - 1);
        std.mem.writeInt(u16, buf[(nchars - 1) * 2 ..][0..2], last, .little);
    }
    return nchars * 2;
}

//
// StringBytes::Write: writes `units` into `buf` in `encoding`, at most buf.len bytes, and
// returns how many it wrote. Allocation for a two-byte string's well-formed copy failing
// is fatal, as node's MaybeStackBuffer makes it.
//
pub fn write(rt: *Runtime, buf: []u8, units: string.Units, encoding: Encoding) usize {
    var nbytes_written: usize = 0;
    const buflen = keep_buflen_in_range(buf.len);
    const length = string.units_length(units);
    switch (encoding) {
        .ascii, .latin1 => {
            nbytes_written = @min(buflen, length);
            if (units.latin1) |narrow| {
                @memcpy(buf[0..nbytes_written], narrow[0..nbytes_written]);
            } else {
                for (0..nbytes_written) |i| buf[i] = @truncate(units.utf16.?[i]);
            }
        },
        .buffer, .utf8 => {
            if (units.latin1) |narrow| {
                nbytes_written = simdutf.convert_latin1_to_utf8_safe(narrow, buf[0..buflen]);
            } else if (length <= 32) {
                nbytes_written = v8_unicode.write_utf8(units, buf, buflen, false, true);
            } else {
                const gpa = runtime_state.system_allocator(rt);
                var data = units.utf16.?;
                var well_formed: ?[]u16 = null;
                defer if (well_formed) |copy| gpa.free(copy);
                if (!simdutf.utf16_validate(data)) {
                    const copy = gpa.alloc(u16, length) catch {
                        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
                    };
                    well_formed = copy;
                    simdutf.to_well_formed_utf16(data, copy);
                    data = copy;
                }
                if (buflen >= 3 * length or buflen >= simdutf.utf8_length_from_utf16(data)) {
                    nbytes_written = simdutf.utf16_to_utf8_convert(data, buf);
                } else {
                    nbytes_written = v8_unicode.write_utf8(units, buf, buflen, false, true);
                }
            }
        },
        .ucs2 => {
            nbytes_written = write_ucs2(buf, buflen, units);
        },
        .base64url, .base64 => {
            const options = if (encoding == .base64url) simdutf.base64_url else simdutf.base64_default;
            var written_len = buflen;
            if (units.latin1) |narrow| {
                const result = simdutf.base64_to_binary_safe(u8, narrow, buf, &written_len, options, .loose, false);
                if (result.error_code == .success) {
                    nbytes_written = written_len;
                } else {
                    nbytes_written = nbytes.base64_decode(u8, buf[0..buflen], narrow);
                }
            } else {
                const wide = units.utf16.?;
                const result = simdutf.base64_to_binary_safe(u16, wide, buf, &written_len, options, .loose, false);
                if (result.error_code == .success) {
                    nbytes_written = written_len;
                } else {
                    nbytes_written = nbytes.base64_decode(u16, buf[0..buflen], wide);
                }
            }
        },
        .hex => {
            if (units.latin1) |narrow| {
                nbytes_written = nbytes.hex_decode(u8, buf[0..buflen], narrow);
            } else {
                nbytes_written = nbytes.hex_decode(u16, buf[0..buflen], units.utf16.?);
            }
        },
    }
    return nbytes_written;
}

//
// StringBytes::StorageSize for a string: at least the bytes Write takes, and quickly
// worked out; UTF-8 is counted at three bytes a unit.
//
pub fn storage_size(units: string.Units, encoding: Encoding) usize {
    const length = string.units_length(units);
    return switch (encoding) {
        .ascii, .latin1 => length,
        .buffer, .utf8 => 3 * length,
        .ucs2 => length * 2,
        .base64url => simdutf.base64_length_from_binary(length, simdutf.base64_url),
        .base64 => simdutf.base64_length_from_binary(length, simdutf.base64_default),
        .hex => length / 2,
    };
}

//
// StringBytes::Size for a string: the bytes it takes in `encoding`. For base64 node gives
// the length of the base64 of a string as long, which is what it searches with.
//
pub fn size(units: string.Units, encoding: Encoding) usize {
    const length = string.units_length(units);
    return switch (encoding) {
        .ascii, .latin1 => length,
        .buffer, .utf8 => if (units.latin1) |narrow|
            simdutf.utf8_length_from_latin1(narrow)
        else
            simdutf.utf8_length_from_utf16_with_replacement(units.utf16.?).count,
        .ucs2 => length * 2,
        .base64url => simdutf.base64_length_from_binary(length, simdutf.base64_url),
        .base64 => simdutf.base64_length_from_binary(length, simdutf.base64_default),
        .hex => length / 2,
    };
}

//
// node's ERR_STRING_TOO_LONG, for a result longer than a string can be.
//
pub fn throw_string_too_long(rt: *Runtime) Thrown {
    var message: [96]u8 = undefined;
    const text = std.fmt.bufPrint(&message, "Cannot create a string longer than 0x{x} characters", .{string.length_max}) catch unreachable;
    return node_i18n.throw_coded(rt, .@"error", "ERR_STRING_TOO_LONG", text);
}

//
// node's ERR_BUFFER_TOO_LARGE, for bytes longer than a buffer can be.
//
pub fn throw_buffer_too_large(rt: *Runtime) Thrown {
    var message: [96]u8 = undefined;
    const text = std.fmt.bufPrint(&message, "Cannot create a Buffer larger than 0x{x} bytes", .{typed_array_buffer.byte_length_max}) catch unreachable;
    return node_i18n.throw_coded(rt, .@"error", "ERR_BUFFER_TOO_LARGE", text);
}

//
// node's ERR_MEMORY_ALLOCATION_FAILED, which ExternString throws when it cannot copy.
//
pub fn throw_allocation_failed(rt: *Runtime) Thrown {
    return node_i18n.throw_coded(rt, .range_error, "ERR_MEMORY_ALLOCATION_FAILED", "Failed to allocate memory");
}

//
// String::NewFromOneByte: a string of one-byte units, or ERR_STRING_TOO_LONG.
//
pub fn new_one_byte(rt: *Runtime, units: []const u8) Thrown!Value {
    if (units.len > string.length_max) return throw_string_too_long(rt);
    return string.string_from_latin1(rt, units);
}

//
// String::NewFromTwoByte: a string of two-byte units, or ERR_STRING_TOO_LONG.
//
pub fn new_two_byte(rt: *Runtime, units: []const u16) Thrown!Value {
    if (units.len > string.length_max) return throw_string_too_long(rt);
    return string.string_from_utf16(rt, units);
}

//
// String::NewFromUtf8 with V8's lossy Utf8Decoder: each maximal bad subpart becomes
// U+FFFD. Too long a result gives ERR_STRING_TOO_LONG, as node throws when V8 refuses.
//
pub fn new_from_utf8(rt: *Runtime, data: []const u8) Thrown!Value {
    if (data.len > std.math.maxInt(i32)) return throw_string_too_long(rt);
    const decoder = v8_unicode.Utf8Decoder.init(data);
    if (decoder.utf16_length == 0) return string.string_from_latin1(rt, "");
    if (decoder.utf16_length > string.length_max) return throw_string_too_long(rt);
    const gpa = runtime_state.system_allocator(rt);
    if (decoder.is_one_byte()) {
        const out = gpa.alloc(u8, decoder.utf16_length) catch return throw_allocation_failed(rt);
        defer gpa.free(out);
        decoder.decode(u8, out, data);
        return string.string_from_latin1(rt, out);
    }
    const out = gpa.alloc(u16, decoder.utf16_length) catch return throw_allocation_failed(rt);
    defer gpa.free(out);
    decoder.decode(u16, out, data);
    return string.string_from_utf16(rt, out);
}

//
// StringBytes::Encode(buf, buflen, encoding): the string of `buf` in `encoding`. node's
// BUFFER case copies the bytes into a new Buffer; every jsn caller makes its buffer itself,
// so BUFFER is not taken here.
//
pub fn encode(rt: *Runtime, given: []const u8, encoding: Encoding) Thrown!Value {
    assert(encoding != .buffer);
    if (given.len > typed_array_buffer.byte_length_max) return throw_buffer_too_large(rt);
    if (given.len == 0) return string.string_from_latin1(rt, "");
    const gpa = runtime_state.system_allocator(rt);
    const buf = given[0..keep_buflen_in_range(given.len)];
    switch (encoding) {
        .buffer => unreachable,
        .ascii => {
            if (simdutf.ascii_validate_with_errors(buf).error_code != .success) {
                const dst = gpa.alloc(u8, buf.len) catch return throw_allocation_failed(rt);
                defer gpa.free(dst);
                nbytes.force_ascii(buf, dst);
                return new_one_byte(rt, dst);
            }
            return new_one_byte(rt, buf);
        },
        .utf8 => return encode_utf8(rt, buf),
        .latin1 => return new_one_byte(rt, buf),
        .base64, .base64url => {
            const options = if (encoding == .base64url) simdutf.base64_url else simdutf.base64_default;
            const dlen = simdutf.base64_length_from_binary(buf.len, options);
            const dst = gpa.alloc(u8, dlen) catch return throw_allocation_failed(rt);
            defer gpa.free(dst);
            const written = simdutf.binary_to_base64(buf, dst, options);
            assert(written == dlen);
            return new_one_byte(rt, dst);
        },
        .hex => {
            const dlen = buf.len * 2;
            const dst = gpa.alloc(u8, dlen) catch return throw_allocation_failed(rt);
            defer gpa.free(dst);
            const written = nbytes.hex_encode(buf, dst);
            assert(written == dlen);
            return new_one_byte(rt, dst);
        },
        .ucs2 => {
            const str_len = buf.len / 2;
            const dst = gpa.alloc(u16, str_len) catch return throw_allocation_failed(rt);
            defer gpa.free(dst);
            for (dst, 0..) |*unit, index| unit.* = std.mem.readInt(u16, buf[index * 2 ..][0..2], .little);
            return new_two_byte(rt, dst);
        },
    }
}

//
// The UTF8 case of StringBytes::Encode: ASCII as it is; up to 1 MiB that may fit Latin-1
// as one-byte units; up to 1 MiB of at least 32 bytes in one pass to UTF-16 when it is
// valid; valid UTF-8 above 1 MiB in three passes; and the rest by V8's lossy decoder.
//
pub fn encode_utf8(rt: *Runtime, buf: []const u8) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    const buflen = buf.len;
    if (simdutf.ascii_validate_with_errors(buf).error_code == .success) {
        return new_one_byte(rt, buf);
    }
    const latin1_max: usize = 1 << 20;
    if (buflen >= 256 and buflen <= latin1_max) {
        const chunk = 64;
        var maybe_latin1 = true;
        var i: usize = 0;
        while (i + chunk <= buflen) : (i += chunk) {
            var acc: u8 = 0;
            for (buf[i..][0..chunk]) |byte| acc |= @intFromBool(byte >= 0xC4);
            if (acc != 0) {
                maybe_latin1 = false;
                break;
            }
        }
        if (maybe_latin1) {
            while (i < buflen) : (i += 1) {
                if (buf[i] >= 0xC4) {
                    maybe_latin1 = false;
                    break;
                }
            }
        }
        if (maybe_latin1) {
            const latin1 = gpa.alloc(u8, buflen) catch return throw_allocation_failed(rt);
            defer gpa.free(latin1);
            const l1 = simdutf.utf8_to_latin1_convert_with_errors(buf, latin1);
            if (l1.error_code == .success) {
                return new_one_byte(rt, latin1[0..l1.count]);
            }
        }
    }
    if (buflen >= 32) {
        const single_pass_max: usize = 1 << 20;
        if (buflen <= single_pass_max) {
            const u16_units = gpa.alloc(u16, buflen) catch return throw_allocation_failed(rt);
            defer gpa.free(u16_units);
            const r = simdutf.utf8_to_utf16_convert_with_errors(buf, u16_units);
            if (r.error_code == .success) {
                if (r.count > string.length_max) return throw_string_too_long(rt);
                return string.string_from_utf16(rt, u16_units[0..r.count]);
            }
        } else if (simdutf.utf8_validate(buf)) {
            const u16size = simdutf.utf16_length_from_utf8(buf);
            if (u16size > string.length_max) return throw_string_too_long(rt);
            const dst = gpa.alloc(u16, u16size) catch return throw_allocation_failed(rt);
            defer gpa.free(dst);
            const written = simdutf.utf8_to_utf16_convert_valid(buf, dst);
            assert(written == u16size);
            return new_two_byte(rt, dst);
        }
    }
    return new_from_utf8(rt, buf);
}

//
// StringBytes::EncodeValidUtf8: the string of bytes known to be valid UTF-8.
//
pub fn encode_valid_utf8(rt: *Runtime, given: []const u8) Thrown!Value {
    if (given.len > typed_array_buffer.byte_length_max) return throw_buffer_too_large(rt);
    if (given.len == 0) return string.string_from_latin1(rt, "");
    const buf = given[0..keep_buflen_in_range(given.len)];
    if (simdutf.ascii_validate_with_errors(buf).error_code == .success) {
        return new_one_byte(rt, buf);
    }
    if (buf.len >= 32) {
        const u16size = simdutf.utf16_length_from_utf8(buf);
        if (u16size > string.length_max) return throw_string_too_long(rt);
        const gpa = runtime_state.system_allocator(rt);
        const dst = gpa.alloc(u16, u16size) catch return throw_allocation_failed(rt);
        defer gpa.free(dst);
        const written = simdutf.utf8_to_utf16_convert_valid(buf, dst);
        assert(written == u16size);
        return new_two_byte(rt, dst);
    }
    return new_from_utf8(rt, buf);
}

//
// StringBytes::Encode(const uint16_t*, buflen): the string of `buf`'s units.
//
pub fn encode_units(rt: *Runtime, buf: []const u16) Thrown!Value {
    if (buf.len == 0) return string.string_from_latin1(rt, "");
    if (buf.len > typed_array_buffer.byte_length_max) return throw_buffer_too_large(rt);
    return new_two_byte(rt, buf);
}

test {
    _ = @import("node-string-bytes.test.zig");
}
