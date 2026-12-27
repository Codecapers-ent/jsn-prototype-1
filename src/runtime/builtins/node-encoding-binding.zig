//
// Implements the parts of node's internalBinding('encoding_binding') that
// node:internal/encoding calls, from src/encoding_binding.cc: encodeInto with its
// findBestFit, encodeUtf8String and decodeUTF8. The V8 functions node calls
// (String::WriteUtf8V2 and Utf8LengthV2) are the ports in v8-unicode.zig, the simdutf
// functions the ports in simdutf.zig, and StringBytes the port in node-string-bytes.zig.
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
const data_view = @import("data-view.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_i18n = @import("node-i18n.zig");
const node_string_bytes = @import("node-string-bytes.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const simdutf = @import("simdutf.zig");
const string = @import("../string.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const typed_array_object = @import("../typed-array-object.zig");
const v8_unicode = @import("v8-unicode.zig");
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
            chunk_utf8_len = simdutf.utf8_length_from_utf16(data[pos .. pos + chunk_size]);
        } else {
            chunk_utf8_len = simdutf.utf8_length_from_latin1(data[pos .. pos + chunk_size]);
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
// String::WriteUtf8V2 with kReplaceInvalidUtf8 and processed_characters_return: writes
// whole characters of `units` into `target` while they fit, a lone surrogate as U+FFFD,
// and returns how many units it read and bytes it wrote.
//
pub fn write_utf8_v2(units: string.Units, target: []u8) EncodeIntoResult {
    const result = if (units.latin1) |narrow|
        v8_unicode.encode(u8, narrow, target, target.len, false, true)
    else
        v8_unicode.encode(u16, units.utf16.?, target, target.len, false, true);
    return .{ .read = result.characters_processed, .written = result.bytes_written };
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
        const ascii = simdutf.ascii_validate_with_errors(data[0..length_that_fits]).count;
        written = ascii;
        read = ascii;
        @memcpy(write_result[0..read], data[0..read]);
        data = data[read..];
        length_that_fits -= read;
        dest_length -= read;
        if (length_that_fits != 0 and dest_length != 0) {
            const rest = find_best_fit(u8, data[0..length_that_fits], dest_length, char_is_signed(rt));
            if (rest != 0) {
                assert(simdutf.utf8_length_from_latin1(data[0..rest]) <= dest_length);
                written += simdutf.latin1_to_utf8_convert(data[0..rest], write_result[written..]);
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
    if (simdutf.utf16_validate_with_errors(data[0..length_that_fits]).error_code == .success) {
        read = find_best_fit(u16, data[0..length_that_fits], dest_length, false);
        if (read != 0) {
            written = simdutf.utf16_to_utf8_convert(data[0..read], write_result);
        }
        return .{ .read = read, .written = written };
    }
    const gpa = runtime_state.system_allocator(rt);
    const conversion_buffer = gpa.alloc(u16, length_that_fits) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(conversion_buffer);
    simdutf.to_well_formed_utf16(data[0..length_that_fits], conversion_buffer);
    read = find_best_fit(u16, conversion_buffer, dest_length, false);
    if (read != 0) {
        written = simdutf.utf16_to_utf8_convert(conversion_buffer[0..read], write_result);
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
        const utf8_bytes = v8_unicode.utf8_length(units);
        const made = try make_array.make(rt, utf8_bytes);
        const result = write_utf8_v2(units, node_encoding_util.view_bytes(made));
        assert(result.written == utf8_bytes);
        return made;
    }
    if (units.latin1) |data| {
        const is_ascii = simdutf.ascii_validate_with_errors(data).error_code == .success;
        const utf8_bytes = if (is_ascii) length else simdutf.utf8_length_from_latin1(data);
        const made = try make_array.make(rt, utf8_bytes);
        const out = node_encoding_util.view_bytes(made);
        if (is_ascii) {
            @memcpy(out[0..length], data);
        } else {
            assert(simdutf.latin1_to_utf8_convert(data, out) == utf8_bytes);
        }
        return made;
    }
    const data = units.utf16.?;
    if (simdutf.utf16_validate_with_errors(data).error_code != .success) {
        const gpa = runtime_state.system_allocator(rt);
        const utf16_buffer = gpa.alloc(u16, length) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        defer gpa.free(utf16_buffer);
        simdutf.to_well_formed_utf16(data, utf16_buffer);
        const utf8_bytes = simdutf.utf8_length_from_utf16(utf16_buffer);
        const made = try make_array.make(rt, utf8_bytes);
        assert(simdutf.utf16_to_utf8_convert(utf16_buffer, node_encoding_util.view_bytes(made)) == utf8_bytes);
        return made;
    }
    const utf8_bytes = simdutf.utf8_length_from_utf16(data);
    const made = try make_array.make(rt, utf8_bytes);
    assert(simdutf.utf16_to_utf8_convert(data, node_encoding_util.view_bytes(made)) == utf8_bytes);
    return made;
}

//
// decodeUTF8(list, ignoreBOM, fatal): BindingData::DecodeUTF8. Decodes the UTF-8 bytes of
// an ArrayBuffer, a SharedArrayBuffer or a view, copying a SharedArrayBuffer's bytes out
// first, leaving out a starting BOM unless `ignore_bom`. A fatal decode gives ASCII as
// Latin-1, throws ERR_ENCODING_INVALID_ENCODED_DATA for bytes that are not valid UTF-8
// and decodes the rest with StringBytes::EncodeValidUtf8; a loose one decodes with
// StringBytes::Encode, which makes U+FFFD of each maximal bad subpart. Anything else
// throws node's C++ ERR_INVALID_ARG_TYPE.
//
pub fn decode_utf8(rt: *Runtime, list: Value, ignore_bom: bool, has_fatal: bool) Thrown!Value {
    const contents = node_encoding_util.buffer_bytes(list) orelse {
        return node_i18n.throw_coded(
            rt,
            .type_error,
            "ERR_INVALID_ARG_TYPE",
            "The \"list\" argument must be an instance of SharedArrayBuffer, ArrayBuffer or ArrayBufferView.",
        );
    };
    const gpa = runtime_state.system_allocator(rt);
    var data: []const u8 = contents;
    var data_copy: ?[]u8 = null;
    defer if (data_copy) |copy| gpa.free(copy);
    if (is_shared(list) and contents.len != 0) {
        const copy = gpa.alloc(u8, contents.len) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        @memcpy(copy, contents);
        data_copy = copy;
        data = copy;
    }
    if (!ignore_bom and data.len >= 3) {
        if (std.mem.eql(u8, data[0..3], "\xef\xbb\xbf")) {
            data = data[3..];
        }
    }
    if (has_fatal) {
        if (simdutf.ascii_validate_with_errors(data).error_code == .success) {
            return node_string_bytes.encode(rt, data, .latin1);
        }
        const result = simdutf.utf8_validate_with_errors(data);
        if (result.error_code != .success) {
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
    if (has_fatal) {
        return node_string_bytes.encode_valid_utf8(rt, data);
    }
    return node_string_bytes.encode(rt, data, .utf8);
}

//
// Whether `list` is a SharedArrayBuffer or a view on one, as DecodeUTF8 asks.
//
pub fn is_shared(list: Value) bool {
    if (!value_module.is_object(list)) return false;
    return switch (object_layout.class_of(list)) {
        .array_buffer => typed_array_buffer.is_shared(typed_array_buffer.buffer_of(list)),
        .typed_array => typed_array_buffer.is_shared(typed_array_object.viewed_buffer(typed_array_object.typed_array_of(list))),
        .data_view => typed_array_buffer.is_shared(data_view.viewed_buffer(data_view.data_view_of(list))),
        else => false,
    };
}

test {
    _ = @import("node-encoding-binding.test.zig");
}
