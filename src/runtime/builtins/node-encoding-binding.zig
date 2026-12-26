//
// Implements the parts of node's internalBinding('encoding_binding') that
// node:internal/encoding calls, from src/encoding_binding.cc: encodeInto with its
// findBestFit, encodeUtf8String and decodeUTF8. V8's String::WriteUtf8V2 with
// kReplaceInvalidUtf8, which node calls for a string of at most 32 units, and the simdutf
// functions node calls for longer ones are ported here as they behave: each writes UTF-8
// with a lone surrogate as U+FFFD, simdutf after to_well_formed_utf16 has replaced it.
//
// One departure: node's encodeInto leaves its two results in the shared Float64Array
// encodeIntoResults, which TextEncoder reads straight after; here encode_into returns the
// two numbers, which nothing else could see in between.
//
// node-encoding.zig calls these functions. docs/encoding.md explains how TextEncoder and
// TextDecoder are built.
//

const std = @import("std");
const builtin = @import("builtin");
const errors = @import("../errors.zig");
const node_buffer = @import("node-buffer.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_i18n = @import("node-i18n.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// The length up to which node writes a string with V8's own UTF-8 writer,
// kSmallStringThreshold.
//
pub const small_string_threshold: usize = 32;

//
// How many units encodeInto read and how many bytes it wrote.
//
pub const EncodeIntoResult = struct {
    read: usize,
    written: usize,
};

//
// Returns whether `lead` and `trail` are a surrogate pair, as isSurrogatePair checks.
//
pub fn is_surrogate_pair(lead: u16, trail: u16) bool {
    return (lead & 0xfc00) == 0xd800 and (trail & 0xfc00) == 0xdc00;
}

//
// simpleUtfEncodingLength: the bytes findBestFit counts for one unit near the end of the
// buffer, 1 below 0x80, 2 below 0x400 and 3 otherwise, as node counts them. A unit from
// 0x400 to 0x7ff takes two bytes in UTF-8, so near the end node may stop one character
// sooner than the buffer allows, and jsn stops where node does.
//
pub fn simple_utf_encoding_length(c: u16) usize {
    if (c < 0x80) {
        return 1;
    }
    if (c < 0x400) {
        return 2;
    }
    return 3;
}

//
// simdutf's utf8_length_from_latin1: the UTF-8 length of Latin-1 bytes, two for each byte
// from 0x80 on.
//
pub fn utf8_length_from_latin1(data: []const u8) usize {
    var count: usize = data.len;
    for (data) |byte| {
        if (byte >= 0x80) {
            count += 1;
        }
    }
    return count;
}

//
// simdutf's utf8_length_from_utf16 for well-formed units: 1, 2 or 3 bytes for each unit,
// and 2 for each surrogate, so 4 for a pair.
//
pub fn utf8_length_from_utf16(data: []const u16) usize {
    var count: usize = 0;
    for (data) |word| {
        count += 1;
        if (word > 0x7f) {
            count += 1;
        }
        if ((word > 0x7ff and word <= 0xd7ff) or word >= 0xe000) {
            count += 1;
        }
    }
    return count;
}

//
// findBestFit: how many of the units or Latin-1 bytes of `data` fit whole as UTF-8 in
// `buffer_size` bytes, found by node's adaptive chunks: a chunk as long as the remaining
// space divided by the expansion seen so far, at most 257, measured with simdutf, then
// one unit at a time with simpleUtfEncodingLength near the end, then a surrogate pair kept
// whole.
//
pub fn find_best_fit(comptime Char: type, data: []const Char, buffer_size: usize, signed_char: bool) usize {
    const length = data.len;
    var pos: usize = 0;
    var utf8_accumulated: usize = 0;
    const chunk: usize = 257;
    const utf16 = @sizeOf(Char) == 2;
    const max_factor: usize = if (utf16) 3 else 2;
    var expansion: f64 = 1.15;
    while (pos < length and utf8_accumulated < buffer_size) {
        const remaining_input = length - pos;
        const space_remaining = buffer_size - utf8_accumulated;
        assert(expansion >= 1.15);
        const guaranteed_to_fit = space_remaining / max_factor;
        if (guaranteed_to_fit >= remaining_input) {
            return length;
        }
        const likely_to_fit = @min(float_to_size(@as(f64, @floatFromInt(space_remaining)) / expansion), chunk);
        const fit_estimate = @max(@as(usize, 1), @max(guaranteed_to_fit, likely_to_fit));
        var chunk_size = @min(remaining_input, fit_estimate);
        if (chunk_size == 1) {
            break;
        }
        assert(chunk_size > 1);
        var chunk_utf8_len: usize = undefined;
        if (utf16) {
            const new_pos = pos + chunk_size;
            if (new_pos < length and is_surrogate_pair(data[new_pos - 1], data[new_pos])) {
                chunk_size -= 1;
            }
            chunk_utf8_len = utf8_length_from_utf16(data[pos .. pos + chunk_size]);
        } else {
            chunk_utf8_len = utf8_length_from_latin1(data[pos .. pos + chunk_size]);
        }
        const ratio = (@as(f64, @floatFromInt(chunk_utf8_len)) * 1.1) / @as(f64, @floatFromInt(chunk_size));
        if (utf8_accumulated + chunk_utf8_len > buffer_size) {
            assert(chunk_size > guaranteed_to_fit);
            expansion = @max(expansion * 1.1, ratio);
        } else {
            expansion = @max(1.15, ratio);
            pos += chunk_size;
            utf8_accumulated += chunk_utf8_len;
        }
    }
    while (pos < length and utf8_accumulated < buffer_size) {
        const extra = simple_utf_encoding_length(unit_of_char(Char, data[pos], signed_char));
        if (utf8_accumulated + extra > buffer_size) {
            break;
        }
        pos += 1;
        utf8_accumulated += extra;
    }
    if (utf16 and pos != 0 and pos != length and is_surrogate_pair(data[pos - 1], data[pos])) {
        if (utf8_accumulated < buffer_size) {
            pos += 1;
        } else {
            pos -= 1;
        }
    }
    return pos;
}

//
// The uint16_t simpleUtfEncodingLength takes for one element of findBestFit's data: a unit
// as it is, and a Latin-1 byte as C++ converts a `char` to uint16_t, sign-extended where
// `char` is signed. node reads a Latin-1 string as `const char*`, so where `char` is signed,
// as on x86_64, on macOS and on Windows, a byte from 0x80 on counts three bytes near the
// end of the buffer and node may stop before it, while on aarch64 Linux, where `char` is
// unsigned, it counts two.
//
pub fn unit_of_char(comptime Char: type, element: Char, signed_char: bool) u16 {
    if (Char == u16) {
        return element;
    }
    if (signed_char) {
        const signed: i8 = @bitCast(element);
        return @bitCast(@as(i16, signed));
    }
    return element;
}

//
// Returns whether `char` is signed where the program runs, as the C++ compiler node is
// built with makes it: unsigned on aarch64 Linux and signed everywhere else jsn runs.
//
pub fn char_is_signed(rt: *Runtime) bool {
    return !(builtin.cpu.arch == .aarch64 and rt.platform.os == .linux);
}

//
// Converts a non-negative double to a size, truncating, as C++ converts `spaceRemaining /
// expansion` to size_t.
//
pub fn float_to_size(number: f64) usize {
    assert(number >= 0);
    return @intFromFloat(@trunc(number));
}

//
// Returns the code point at `index` of `units` and how many units it takes, a lone
// surrogate as U+FFFD, as V8's UTF-8 writer reads it with kReplaceInvalidUtf8.
//
pub fn code_point_at(units: string.Units, index: usize) struct { point: u21, length: usize } {
    const unit = string.unit_at(units, index);
    if (unit >= 0xd800 and unit <= 0xdbff and index + 1 < string.units_length(units)) {
        const next = string.unit_at(units, index + 1);
        if (next >= 0xdc00 and next <= 0xdfff) {
            const point = 0x10000 + ((@as(u21, unit) - 0xd800) << 10) + (@as(u21, next) - 0xdc00);
            return .{ .point = point, .length = 2 };
        }
    }
    if (unit >= 0xd800 and unit <= 0xdfff) {
        return .{ .point = 0xfffd, .length = 1 };
    }
    return .{ .point = unit, .length = 1 };
}

//
// Returns how many bytes code point `point` takes in UTF-8.
//
pub fn utf8_length(point: u21) usize {
    if (point < 0x80) {
        return 1;
    }
    if (point < 0x800) {
        return 2;
    }
    if (point < 0x10000) {
        return 3;
    }
    return 4;
}

//
// V8's String::WriteUtf8V2 with kReplaceInvalidUtf8: writes whole characters of `units`
// into `target` while they fit, a lone surrogate as U+FFFD, and returns how many units it
// read and bytes it wrote.
//
pub fn write_utf8_v2(units: string.Units, target: []u8) EncodeIntoResult {
    const count = string.units_length(units);
    var read: usize = 0;
    var written: usize = 0;
    while (read < count) {
        const at = code_point_at(units, read);
        const size = utf8_length(at.point);
        if (written + size > target.len) {
            break;
        }
        _ = std.unicode.utf8Encode(at.point, target[written..][0..size]) catch unreachable;
        written += size;
        read += at.length;
    }
    return .{ .read = read, .written = written };
}

//
// simdutf's convert_latin1_to_utf8: writes Latin-1 bytes as UTF-8 and returns how many
// bytes it wrote.
//
pub fn convert_latin1_to_utf8(data: []const u8, target: []u8) usize {
    var written: usize = 0;
    for (data) |byte| {
        if (byte < 0x80) {
            target[written] = byte;
            written += 1;
        } else {
            target[written] = 0xc0 | (byte >> 6);
            target[written + 1] = 0x80 | (byte & 0x3f);
            written += 2;
        }
    }
    return written;
}

//
// simdutf's convert_utf16_to_utf8 for well-formed units: writes them as UTF-8 and returns
// how many bytes it wrote.
//
pub fn convert_utf16_to_utf8(data: []const u16, target: []u8) usize {
    var written: usize = 0;
    var index: usize = 0;
    while (index < data.len) {
        var point: u21 = data[index];
        index += 1;
        if (point >= 0xd800 and point <= 0xdbff) {
            assert(index < data.len);
            point = 0x10000 + ((point - 0xd800) << 10) + (@as(u21, data[index]) - 0xdc00);
            index += 1;
        }
        const size = utf8_length(point);
        _ = std.unicode.utf8Encode(point, target[written..][0..size]) catch unreachable;
        written += size;
    }
    return written;
}

//
// simdutf's validate_utf16_with_errors: whether the units hold no lone surrogate.
//
pub fn is_well_formed_utf16(data: []const u16) bool {
    var index: usize = 0;
    while (index < data.len) : (index += 1) {
        const unit = data[index];
        if (unit >= 0xd800 and unit <= 0xdbff) {
            if (index + 1 < data.len and data[index + 1] >= 0xdc00 and data[index + 1] <= 0xdfff) {
                index += 1;
                continue;
            }
            return false;
        }
        if (unit >= 0xdc00 and unit <= 0xdfff) {
            return false;
        }
    }
    return true;
}

//
// simdutf's to_well_formed_utf16: copies `data` into `target` with each lone surrogate
// replaced by U+FFFD.
//
pub fn to_well_formed_utf16(data: []const u16, target: []u16) void {
    assert(target.len >= data.len);
    var index: usize = 0;
    while (index < data.len) : (index += 1) {
        const unit = data[index];
        if (unit >= 0xd800 and unit <= 0xdbff and index + 1 < data.len and
            data[index + 1] >= 0xdc00 and data[index + 1] <= 0xdfff)
        {
            target[index] = unit;
            target[index + 1] = data[index + 1];
            index += 1;
            continue;
        }
        target[index] = if (unit >= 0xd800 and unit <= 0xdfff) 0xfffd else unit;
    }
}

//
// simdutf's validate_ascii_with_errors: how many bytes at the start of `data` are ASCII.
//
pub fn ascii_prefix(data: []const u8) usize {
    for (data, 0..) |byte, at| {
        if (byte >= 0x80) {
            return at;
        }
    }
    return data.len;
}

//
// encodeInto(source, dest): BindingData::EncodeInto. Writes the UTF-8 of the string
// `source` into the Uint8Array `dest` as far as it fits whole, and returns how many units
// it read and bytes it wrote: none for a detached buffer, V8's writer for a string of at
// most 32 units, and otherwise the ASCII prefix copied and findBestFit for the rest of a
// Latin-1 string, or findBestFit on units made well-formed for a two-byte one.
//
pub fn encode_into(rt: *Runtime, source: Value, dest: Value) Thrown!EncodeIntoResult {
    assert(value_module.is_string(source));
    const view = typed_array_object.typed_array_of(dest);
    const buffer = typed_array_object.viewed_buffer(view);
    if (typed_array_buffer.is_detached(buffer)) {
        return .{ .read = 0, .written = 0 };
    }
    const write_result = node_encoding_util.view_bytes(dest);
    const units = string.units_of(rt, source);
    const source_length = string.units_length(units);
    if (source_length <= small_string_threshold) {
        return write_utf8_v2(units, write_result);
    }
    var dest_length = write_result.len;
    var length_that_fits = @min(source_length, dest_length);
    var read: usize = 0;
    var written: usize = 0;
    if (units.latin1) |data_all| {
        var data = data_all;
        const ascii = ascii_prefix(data[0..length_that_fits]);
        written = ascii;
        read = ascii;
        @memcpy(write_result[0..read], data[0..read]);
        data = data[read..];
        length_that_fits -= read;
        dest_length -= read;
        if (length_that_fits != 0 and dest_length != 0) {
            const rest = find_best_fit(u8, data[0..length_that_fits], dest_length, char_is_signed(rt));
            if (rest != 0) {
                assert(utf8_length_from_latin1(data[0..rest]) <= dest_length);
                written += convert_latin1_to_utf8(data[0..rest], write_result[written..]);
                read += rest;
            }
        }
        return .{ .read = read, .written = written };
    }
    const data = units.utf16.?;
    if (length_that_fits > 0 and length_that_fits < source_length and
        is_surrogate_pair(data[length_that_fits - 1], data[length_that_fits]))
    {
        length_that_fits -= 1;
    }
    if (is_well_formed_utf16(data[0..length_that_fits])) {
        read = find_best_fit(u16, data[0..length_that_fits], dest_length, false);
        if (read != 0) {
            written = convert_utf16_to_utf8(data[0..read], write_result);
        }
        return .{ .read = read, .written = written };
    }
    const gpa = runtime_state.system_allocator(rt);
    const conversion_buffer = gpa.alloc(u16, length_that_fits) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(conversion_buffer);
    to_well_formed_utf16(data[0..length_that_fits], conversion_buffer);
    read = find_best_fit(u16, conversion_buffer, dest_length, false);
    if (read != 0) {
        written = convert_utf16_to_utf8(conversion_buffer[0..read], write_result);
    }
    return .{ .read = read, .written = written };
}

//
// encodeUtf8String(source): BindingData::EncodeUtf8String. The UTF-8 of the string
// `source` in a new Uint8Array of exactly its length, made by `make_array` given the
// length: V8's writer for a string of at most 32 units, and otherwise simdutf's
// conversion, after to_well_formed_utf16 for a two-byte string with a lone surrogate.
//
pub fn encode_utf8_string(rt: *Runtime, source: Value, make_array: anytype) Thrown!Value {
    assert(value_module.is_string(source));
    const units = string.units_of(rt, source);
    const length = string.units_length(units);
    if (length <= small_string_threshold) {
        const utf8_bytes = node_buffer.utf8_byte_length(units);
        const made = try make_array.make(rt, utf8_bytes);
        const result = write_utf8_v2(units, node_encoding_util.view_bytes(made));
        assert(result.written == utf8_bytes);
        return made;
    }
    if (units.latin1) |data| {
        const is_ascii = ascii_prefix(data) == data.len;
        const utf8_bytes = if (is_ascii) length else utf8_length_from_latin1(data);
        const made = try make_array.make(rt, utf8_bytes);
        const out = node_encoding_util.view_bytes(made);
        if (is_ascii) {
            @memcpy(out[0..length], data);
        } else {
            assert(convert_latin1_to_utf8(data, out) == utf8_bytes);
        }
        return made;
    }
    const data = units.utf16.?;
    if (!is_well_formed_utf16(data)) {
        const gpa = runtime_state.system_allocator(rt);
        const utf16_buffer = gpa.alloc(u16, length) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        defer gpa.free(utf16_buffer);
        to_well_formed_utf16(data, utf16_buffer);
        const utf8_bytes = utf8_length_from_utf16(utf16_buffer);
        const made = try make_array.make(rt, utf8_bytes);
        assert(convert_utf16_to_utf8(utf16_buffer, node_encoding_util.view_bytes(made)) == utf8_bytes);
        return made;
    }
    const utf8_bytes = utf8_length_from_utf16(data);
    const made = try make_array.make(rt, utf8_bytes);
    assert(convert_utf16_to_utf8(data, node_encoding_util.view_bytes(made)) == utf8_bytes);
    return made;
}

//
// decodeUTF8(list, ignoreBOM, fatal): BindingData::DecodeUTF8. Decodes the UTF-8 bytes of
// an ArrayBuffer, a SharedArrayBuffer or a view, leaving out a starting BOM unless
// `ignore_bom`; a fatal decode reads ASCII as Latin-1 and throws
// ERR_ENCODING_INVALID_ENCODED_DATA for bytes that are not valid UTF-8, and a loose one
// makes U+FFFD of each ill-formed sequence. Anything else throws node's C++
// ERR_INVALID_ARG_TYPE. node copies the bytes of a SharedArrayBuffer first, so another
// thread cannot change them while it reads; jsn runs no other thread that could.
//
pub fn decode_utf8(rt: *Runtime, list: Value, ignore_bom: bool, has_fatal: bool) Thrown!Value {
    var data = node_encoding_util.buffer_bytes(list) orelse {
        return node_i18n.throw_coded(
            rt,
            .type_error,
            "ERR_INVALID_ARG_TYPE",
            "The \"list\" argument must be an instance of SharedArrayBuffer, ArrayBuffer or ArrayBufferView.",
        );
    };
    if (!ignore_bom and data.len >= 3) {
        if (std.mem.eql(u8, data[0..3], "\xef\xbb\xbf")) {
            data = data[3..];
        }
    }
    if (has_fatal) {
        if (ascii_prefix(data) == data.len) {
            return string.string_from_latin1(rt, data);
        }
        if (!std.unicode.utf8ValidateSlice(data)) {
            return node_i18n.throw_coded(
                rt,
                .type_error,
                "ERR_ENCODING_INVALID_ENCODED_DATA",
                "The encoded data was not valid for encoding utf-8",
            );
        }
    }
    if (data.len == 0) {
        return string.string_from_latin1(rt, "");
    }
    const gpa = runtime_state.system_allocator(rt);
    var units: std.ArrayList(u16) = .empty;
    defer units.deinit(gpa);
    node_buffer.decode_utf8(gpa, &units, data) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return string.string_from_utf16(rt, units.items);
}

test {
    _ = @import("node-encoding-binding.test.zig");
}
