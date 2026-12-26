//
// Built-in area: node-buffer. The byte functions the native buffer modules call directly, in
// place of node's internalBinding('buffer'): turning bytes into a string and a string into
// bytes in each of node's encodings, comparing and searching bytes, checking whether bytes
// are ASCII or UTF-8, and transcoding bytes as node's internalBinding('icu') does. Each takes
// the bytes as any ArrayBuffer view or ArrayBuffer, and leaves checking its other arguments to
// its caller, so it only clamps them to keep inside the bytes.
// docs/node-modules.md explains the buffer modules.
//
// The decoders and encoders give what node's StringBytes does: UTF-8 that a decoder replaces
// with U+FFFD by the WHATWG Encoding Standard's rules, as V8 does; a lone surrogate written as
// UTF-8 becomes U+FFFD; Latin-1 and ASCII writes keep the low byte of each unit; ASCII reads
// clear each byte's top bit; and base64 reads either alphabet, skip any other character and stop
// at `=`, as node's base64 decoder does.
//

const std = @import("std");
const define = @import("define.zig");
const data_view = @import("data-view.zig");
const errors = @import("../errors.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_object = @import("../typed-array-object.zig");
const buffer_module = @import("../typed-array-buffer.zig");
const value_module = @import("../value.zig");
const base64 = @import("uint8-base64.zig");

const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// node's encodings, by the numbers the buffer binding numbers them with.
//
pub const Encoding = enum(u8) {
    utf8 = 0,
    ucs2 = 1,
    latin1 = 2,
    ascii = 3,
    base64 = 4,
    base64url = 5,
    hex = 6,
};

//
// The bytes an ArrayBuffer view or ArrayBuffer holds: empty when it is detached or out of
// bounds, else a TypeError.
//
pub fn bytes_argument(rt: *Runtime, value: Value) Thrown![]u8 {
    if (value_module.is_object(value)) {
        switch (object_layout.class_of(value)) {
            .typed_array => {
                const typed_array = typed_array_object.typed_array_of(value);
                if (typed_array_object.is_out_of_bounds(typed_array)) {
                    return &.{};
                }
                const all = buffer_module.bytes_of(typed_array_object.viewed_buffer(typed_array));
                const offset: usize = @intCast(typed_array_object.byte_offset_of(typed_array));
                const length: usize = @intCast(typed_array_object.byte_length_of(typed_array));
                return all[offset..][0..length];
            },
            .data_view => {
                const view: *data_view.DataViewObject = @ptrCast(@alignCast(object_layout.object_of(value)));
                if (data_view.is_out_of_bounds(view)) {
                    return &.{};
                }
                const all = buffer_module.bytes_of(data_view.viewed_buffer(view));
                const offset: usize = @intCast(view.byte_offset);
                const length: usize = @intCast(data_view.view_byte_length(view));
                return all[offset..][0..length];
            },
            .array_buffer => return buffer_module.bytes_of(buffer_module.buffer_of(value)),
            else => {},
        }
    }
    return errors.throw_type_error(rt, "argument must be an ArrayBuffer, a TypedArray or a DataView");
}

//
// A number argument as an index from 0 to `limit`: NaN and anything that is not a number are 0.
//
pub fn index_argument(value: Value, limit: usize) usize {
    if (!value_module.is_number(value)) {
        return 0;
    }
    const number = value_module.to_number_unchecked(value);
    if (!(number > 0)) {
        return 0;
    }
    if (number >= @as(f64, @floatFromInt(limit))) {
        return limit;
    }
    return @intFromFloat(number);
}

//
// An encoding argument: one of the Encoding numbers, else UTF-8.
//
pub fn encoding_argument(value: Value) Encoding {
    const index = index_argument(value, 6);
    return @enumFromInt(index);
}

//
// bufferSlice(view, encoding, start, end): the string of the bytes from start to end in an
// encoding, as node's utf8Slice, latin1Slice and the other slices give it.
//
pub fn buffer_slice(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const bytes = try bytes_argument(rt, define.argument(call, 0));
    const encoding = encoding_argument(define.argument(call, 1));
    // ParseArrayIndex gives an end that is undefined the buffer's length, as StringSlice
    // asks, so `buf.latin1Slice()` reads the whole buffer.
    const end_argument = define.argument(call, 3);
    const end = if (end_argument == value_module.undefined_value) bytes.len else index_argument(end_argument, bytes.len);
    const start = @min(index_argument(define.argument(call, 2), bytes.len), end);
    return decode(rt, bytes[start..end], encoding);
}

//
// Makes the string of `bytes` in an encoding; throws node's Error when it would be longer than a
// string can be.
//
pub fn decode(rt: *Runtime, bytes: []const u8, encoding: Encoding) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    switch (encoding) {
        .latin1 => {
            if (bytes.len > string.length_max) return throw_too_long(rt);
            return string.string_from_latin1(rt, bytes);
        },
        .ascii => {
            if (bytes.len > string.length_max) return throw_too_long(rt);
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(gpa);
            text.ensureTotalCapacityPrecise(gpa, bytes.len) catch return throw_out_of_memory(rt);
            for (bytes) |byte| {
                text.appendAssumeCapacity(byte & 0x7F);
            }
            return string.string_from_latin1(rt, text.items);
        },
        .ucs2 => {
            const count = bytes.len / 2;
            if (count > string.length_max) return throw_too_long(rt);
            var units: std.ArrayList(u16) = .empty;
            defer units.deinit(gpa);
            units.ensureTotalCapacityPrecise(gpa, count) catch return throw_out_of_memory(rt);
            var index: usize = 0;
            while (index < count) : (index += 1) {
                units.appendAssumeCapacity(@as(u16, bytes[index * 2]) | (@as(u16, bytes[index * 2 + 1]) << 8));
            }
            return string.string_from_utf16(rt, units.items);
        },
        .utf8 => {
            var units: std.ArrayList(u16) = .empty;
            defer units.deinit(gpa);
            decode_utf8(gpa, &units, bytes) catch return throw_out_of_memory(rt);
            if (units.items.len > string.length_max) return throw_too_long(rt);
            return string.string_from_utf16(rt, units.items);
        },
        .hex, .base64, .base64url => {
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(gpa);
            const made = switch (encoding) {
                .hex => base64.encode_hex(gpa, &text, bytes),
                .base64 => base64.encode_base64(gpa, &text, bytes, .base64, false),
                else => base64.encode_base64(gpa, &text, bytes, .base64url, true),
            };
            made catch return throw_out_of_memory(rt);
            if (text.items.len > string.length_max) return throw_too_long(rt);
            return string.string_from_latin1(rt, text.items);
        },
    }
}

//
// Throws node's ERR_STRING_TOO_LONG message, for bytes that would make too long a string.
//
fn throw_too_long(rt: *Runtime) Thrown {
    return errors.throw_error(rt, .@"error", "Cannot create a string longer than 0x1fffffe8 characters");
}

//
// Throws a RangeError for memory the program could not get.
//
fn throw_out_of_memory(rt: *Runtime) Thrown {
    return errors.throw_range_error(rt, "Array buffer allocation failed");
}

//
// Appends the UTF-16 units of UTF-8 `bytes` to `units`, each byte that starts no valid sequence
// and each sequence cut short becoming U+FFFD, by the WHATWG Encoding Standard's UTF-8 decoder.
//
pub fn decode_utf8(gpa: Allocator, units: *std.ArrayList(u16), bytes: []const u8) Allocator.Error!void {
    try units.ensureTotalCapacity(gpa, bytes.len);
    var code_point: u21 = 0;
    var needed: u8 = 0;
    var seen: u8 = 0;
    var lower: u8 = 0x80;
    var upper: u8 = 0xBF;
    var index: usize = 0;
    while (index < bytes.len) {
        const byte = bytes[index];
        if (needed == 0) {
            index += 1;
            switch (byte) {
                0x00...0x7F => units.appendAssumeCapacity(byte),
                0xC2...0xDF => {
                    needed = 1;
                    code_point = byte & 0x1F;
                },
                0xE0...0xEF => {
                    if (byte == 0xE0) lower = 0xA0;
                    if (byte == 0xED) upper = 0x9F;
                    needed = 2;
                    code_point = byte & 0x0F;
                },
                0xF0...0xF4 => {
                    if (byte == 0xF0) lower = 0x90;
                    if (byte == 0xF4) upper = 0x8F;
                    needed = 3;
                    code_point = byte & 0x07;
                },
                else => units.appendAssumeCapacity(0xFFFD),
            }
            continue;
        }
        if (byte < lower or byte > upper) {
            // The byte is not part of the sequence: the sequence becomes U+FFFD and the byte is
            // read again on its own.
            needed = 0;
            seen = 0;
            lower = 0x80;
            upper = 0xBF;
            units.appendAssumeCapacity(0xFFFD);
            continue;
        }
        index += 1;
        lower = 0x80;
        upper = 0xBF;
        code_point = (code_point << 6) | (byte & 0x3F);
        seen += 1;
        if (seen == needed) {
            try append_code_point(gpa, units, code_point);
            needed = 0;
            seen = 0;
        }
    }
    if (needed != 0) {
        units.appendAssumeCapacity(0xFFFD);
    }
}

//
// Appends a code point as one UTF-16 unit, or two for one above U+FFFF.
//
fn append_code_point(gpa: Allocator, units: *std.ArrayList(u16), code_point: u21) Allocator.Error!void {
    if (code_point < 0x10000) {
        try units.append(gpa, @intCast(code_point));
        return;
    }
    const offset = code_point - 0x10000;
    try units.append(gpa, @intCast(0xD800 + (offset >> 10)));
    try units.append(gpa, @intCast(0xDC00 + (offset & 0x3FF)));
}

//
// What node's transcode in src/node_i18n.cc gives for `source` read in `from` and written in
// `to`: the bytes appended to `out`, or the ICU error code when there are none. Node takes
// one of four routes. Latin-1 or ASCII to UTF-16 widens each byte, as simdutf's Latin-1
// converter does, so ASCII's high bytes are kept. UTF-8 to UTF-16 and UTF-16 to UTF-8 go
// through simdutf, which fails with U_INVALID_CHAR_FOUND (10) on input that is not valid,
// a lone surrogate included, and on a single byte of UTF-16. Every other pair goes through
// ICU's converters with "?" as the substitute: a byte or sequence that is not valid in the
// source becomes U+FFFD, by the maximal-subpart rule the WHATWG UTF-8 decoder shares, a
// lone surrogate or trailing odd byte of UTF-16 becomes U+FFFD when the target is UTF-16,
// and a character the target cannot hold becomes "?". UTF-16 to ASCII or Latin-1 reads
// whole units only, as ucnv_fromUChars does. An encoding outside those four gives
// U_ILLEGAL_ARGUMENT_ERROR (1).
//
pub fn transcode(
    gpa: Allocator,
    source: []const u8,
    from: ?Encoding,
    to: ?Encoding,
    out: *std.ArrayList(u8),
) Allocator.Error!?i32 {
    const illegal_argument: i32 = 1;
    const invalid_char: i32 = 10;
    const source_encoding = transcode_encoding(from) orelse return illegal_argument;
    const target_encoding = transcode_encoding(to) orelse return illegal_argument;
    var units: std.ArrayList(u16) = .empty;
    defer units.deinit(gpa);
    if (target_encoding == .ucs2 and source_encoding != .ucs2) {
        if (source_encoding == .utf8) {
            if (!std.unicode.utf8ValidateSlice(source)) {
                return invalid_char;
            }
            try decode_utf8(gpa, &units, source);
        } else {
            try units.ensureTotalCapacity(gpa, source.len);
            for (source) |byte| {
                units.appendAssumeCapacity(byte);
            }
        }
        try append_units_le(gpa, out, units.items);
        return null;
    }
    if (source_encoding == .ucs2) {
        try units.ensureTotalCapacity(gpa, source.len / 2 + 1);
        var index: usize = 0;
        while (index + 1 < source.len) : (index += 2) {
            units.appendAssumeCapacity(std.mem.readInt(u16, source[index..][0..2], .little));
        }
        if (target_encoding == .utf8) {
            if (units.items.len == 0 or !units_are_well_formed(units.items)) {
                return invalid_char;
            }
        } else if (target_encoding == .ucs2 and source.len % 2 == 1) {
            units.appendAssumeCapacity(0xFFFD);
        }
    } else if (source_encoding == .utf8) {
        try decode_utf8(gpa, &units, source);
    } else {
        try units.ensureTotalCapacity(gpa, source.len);
        for (source) |byte| {
            const unit: u16 = if (source_encoding == .ascii and byte >= 0x80) 0xFFFD else byte;
            units.appendAssumeCapacity(unit);
        }
    }
    var index: usize = 0;
    while (index < units.items.len) {
        const unit = units.items[index];
        var code_point: u21 = unit;
        index += 1;
        if (unit >= 0xD800 and unit <= 0xDBFF and index < units.items.len) {
            const next = units.items[index];
            if (next >= 0xDC00 and next <= 0xDFFF) {
                code_point = 0x10000 + ((@as(u21, unit) - 0xD800) << 10) + (next - 0xDC00);
                index += 1;
            }
        }
        if (code_point >= 0xD800 and code_point <= 0xDFFF) {
            code_point = 0xFFFD;
        }
        try append_transcoded(gpa, out, code_point, target_encoding);
    }
    return null;
}

//
// The encoding transcode works in for `encoding`, or null for one node's transcode does not
// take.
//
fn transcode_encoding(encoding: ?Encoding) ?Encoding {
    const given = encoding orelse return null;
    return switch (given) {
        .utf8, .ucs2, .latin1, .ascii => given,
        else => null,
    };
}

//
// Whether every surrogate in `units` is half of a pair.
//
fn units_are_well_formed(units: []const u16) bool {
    var index: usize = 0;
    while (index < units.len) : (index += 1) {
        const unit = units[index];
        if (unit >= 0xDC00 and unit <= 0xDFFF) {
            return false;
        }
        if (unit >= 0xD800 and unit <= 0xDBFF) {
            if (index + 1 >= units.len) {
                return false;
            }
            const next = units[index + 1];
            if (next < 0xDC00 or next > 0xDFFF) {
                return false;
            }
            index += 1;
        }
    }
    return true;
}

//
// Appends `units` to `out` as little-endian UTF-16.
//
fn append_units_le(gpa: Allocator, out: *std.ArrayList(u8), units: []const u16) Allocator.Error!void {
    try out.ensureUnusedCapacity(gpa, units.len * 2);
    for (units) |unit| {
        var pair: [2]u8 = undefined;
        std.mem.writeInt(u16, &pair, unit, .little);
        out.appendSliceAssumeCapacity(&pair);
    }
}

//
// Appends `code_point` to `out` in `encoding`, or "?" when the encoding cannot hold it.
//
fn append_transcoded(
    gpa: Allocator,
    out: *std.ArrayList(u8),
    code_point: u21,
    encoding: Encoding,
) Allocator.Error!void {
    switch (encoding) {
        .ascii, .latin1 => {
            const limit: u21 = if (encoding == .ascii) 0x80 else 0x100;
            const byte: u8 = if (code_point < limit) @intCast(code_point) else '?';
            try out.append(gpa, byte);
        },
        .utf8 => {
            var encoded: [4]u8 = undefined;
            const length = std.unicode.utf8Encode(code_point, &encoded) catch unreachable;
            try out.appendSlice(gpa, encoded[0..length]);
        },
        .ucs2 => {
            var pair: [2]u16 = undefined;
            var count: usize = 1;
            if (code_point < 0x10000) {
                pair[0] = @intCast(code_point);
            } else {
                const offset = code_point - 0x10000;
                pair[0] = @intCast(0xD800 + (offset >> 10));
                pair[1] = @intCast(0xDC00 + (offset & 0x3FF));
                count = 2;
            }
            try append_units_le(gpa, out, pair[0..count]);
        },
        else => unreachable,
    }
}

//
// bufferWrite(view, string, encoding, offset, length): writes a string into the bytes from
// offset, at most length of them, and returns how many it wrote, as node's utf8Write,
// latin1Write and the other writes do. A UTF-8 or UTF-16 character that does not fit whole is
// left out.
//
pub fn buffer_write(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = define.argument(call, 1);
    if (!value_module.is_string(text)) {
        return errors.throw_type_error(rt, "argument must be a string");
    }
    const units = string.units_of(rt, text);
    const bytes = try bytes_argument(rt, define.argument(call, 0));
    const encoding = encoding_argument(define.argument(call, 2));
    const offset = index_argument(define.argument(call, 3), bytes.len);
    const room = bytes.len - offset;
    const length = if (call.arguments.len > 4) index_argument(define.argument(call, 4), room) else room;
    const written = encode(units, encoding, bytes[offset..][0..length]);
    return value_module.from_number(@floatFromInt(written));
}

//
// Writes a string's units into `target` in an encoding and returns how many bytes it wrote.
//
pub fn encode(units: string.Units, encoding: Encoding, target: []u8) usize {
    const count = string.units_length(units);
    switch (encoding) {
        .latin1, .ascii => {
            const written = @min(count, target.len);
            for (0..written) |index| {
                target[index] = @truncate(string.unit_at(units, index));
            }
            return written;
        },
        .ucs2 => {
            const written = @min(count, target.len / 2);
            for (0..written) |index| {
                const unit = string.unit_at(units, index);
                target[index * 2] = @truncate(unit);
                target[index * 2 + 1] = @truncate(unit >> 8);
            }
            return written * 2;
        },
        .utf8 => return encode_utf8(units, target),
        .hex => return decode_hex(units, target),
        .base64, .base64url => return decode_base64(units, target),
    }
}

//
// Reads the code point at `index` of a string's units, a surrogate pair as one and a lone
// surrogate as U+FFFD, and how many units it took.
//
fn code_point_at(units: string.Units, index: usize) struct { code_point: u21, length: usize } {
    const unit = string.unit_at(units, index);
    if (unit >= 0xD800 and unit <= 0xDBFF and index + 1 < string.units_length(units)) {
        const next = string.unit_at(units, index + 1);
        if (next >= 0xDC00 and next <= 0xDFFF) {
            return .{ .code_point = 0x10000 + ((@as(u21, unit) - 0xD800) << 10) + (next - 0xDC00), .length = 2 };
        }
    }
    if (unit >= 0xD800 and unit <= 0xDFFF) {
        return .{ .code_point = 0xFFFD, .length = 1 };
    }
    return .{ .code_point = unit, .length = 1 };
}

//
// How many bytes a code point takes as UTF-8.
//
fn utf8_length(code_point: u21) usize {
    if (code_point < 0x80) return 1;
    if (code_point < 0x800) return 2;
    if (code_point < 0x10000) return 3;
    return 4;
}

//
// Writes a string's units into `target` as UTF-8, a lone surrogate as U+FFFD, stopping before a
// character that does not fit whole, and returns how many bytes it wrote.
//
pub fn encode_utf8(units: string.Units, target: []u8) usize {
    const count = string.units_length(units);
    var written: usize = 0;
    var index: usize = 0;
    while (index < count) {
        const read = code_point_at(units, index);
        const size = utf8_length(read.code_point);
        if (written + size > target.len) {
            break;
        }
        var bytes: [4]u8 = undefined;
        _ = std.unicode.utf8Encode(read.code_point, &bytes) catch unreachable;
        @memcpy(target[written..][0..size], bytes[0..size]);
        written += size;
        index += read.length;
    }
    return written;
}

//
// How many bytes a string's units take as UTF-8, a lone surrogate as U+FFFD's three.
//
pub fn utf8_byte_length(units: string.Units) u64 {
    const count = string.units_length(units);
    var total: u64 = 0;
    var index: usize = 0;
    while (index < count) {
        const read = code_point_at(units, index);
        total += utf8_length(read.code_point);
        index += read.length;
    }
    return total;
}

//
// The value of a hex digit, or null; like node, a unit above 0xFF is read by its low byte.
//
fn hex_value(unit: u16) ?u8 {
    const byte: u8 = @truncate(unit);
    return switch (byte) {
        '0'...'9' => byte - '0',
        'a'...'f' => byte - 'a' + 10,
        'A'...'F' => byte - 'A' + 10,
        else => null,
    };
}

//
// Writes the bytes of hex text into `target`, stopping at the first pair that is not two hex
// digits, and returns how many it wrote, as node's hex decoder does.
//
pub fn decode_hex(units: string.Units, target: []u8) usize {
    const count = string.units_length(units);
    var index: usize = 0;
    while (index < target.len and index * 2 + 1 < count) : (index += 1) {
        const high = hex_value(string.unit_at(units, index * 2)) orelse return index;
        const low = hex_value(string.unit_at(units, index * 2 + 1)) orelse return index;
        target[index] = (high << 4) | low;
    }
    return index;
}

//
// The value of a base64 digit of either alphabet, or null; like node, a unit above 0xFF is read
// by its low byte.
//
fn base64_value(unit: u16) ?u8 {
    const byte: u8 = @truncate(unit);
    return switch (byte) {
        'A'...'Z' => byte - 'A',
        'a'...'z' => byte - 'a' + 26,
        '0'...'9' => byte - '0' + 52,
        '+', '-' => 62,
        '/', '_' => 63,
        else => null,
    };
}

//
// Writes the bytes of base64 text of either alphabet into `target` and returns how many it wrote,
// as node's base64 decoder does: it skips a character that is no digit, stops at `=` or the end,
// and makes a byte of every eight bits it read, at most `target.len` bytes and at most the size
// the text's length gives.
//
pub fn decode_base64(units: string.Units, target: []u8) usize {
    const count = string.units_length(units);
    var digits = count;
    if (digits > 0 and string.unit_at(units, digits - 1) == '=') {
        digits -= 1;
        if (digits > 0 and string.unit_at(units, digits - 1) == '=') digits -= 1;
    }
    const decoded_size: usize = if (digits > 1) (digits / 4) * 3 + (digits % 4 + 1) / 2 else 0;
    const limit = @min(target.len, decoded_size);
    var written: usize = 0;
    var bits: u32 = 0;
    var bit_count: u5 = 0;
    var index: usize = 0;
    while (index < count and written < limit) : (index += 1) {
        const unit = string.unit_at(units, index);
        const value = base64_value(unit) orelse {
            if (@as(u8, @truncate(unit)) == '=') break;
            continue;
        };
        bits = (bits << 6) | value;
        bit_count += 6;
        if (bit_count >= 8) {
            bit_count -= 8;
            target[written] = @truncate(bits >> bit_count);
            written += 1;
            bits &= (@as(u32, 1) << bit_count) - 1;
        }
    }
    return written;
}

//
// byteLengthUtf8(string): how many bytes a string takes as UTF-8, as Buffer.byteLength gives it.
//
pub fn byte_length_utf8(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = define.argument(call, 0);
    if (!value_module.is_string(text)) {
        return errors.throw_type_error(rt, "argument must be a string");
    }
    return value_module.from_number(@floatFromInt(utf8_byte_length(string.units_of(rt, text))));
}

//
// stringLengthUtf8(view): how many UTF-16 units the bytes make as UTF-8, as Buffer.stringLength
// gives it.
//
pub fn string_length_utf8(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const bytes = try bytes_argument(rt, define.argument(call, 0));
    const gpa = runtime_state.system_allocator(rt);
    var units: std.ArrayList(u16) = .empty;
    defer units.deinit(gpa);
    decode_utf8(gpa, &units, bytes) catch return throw_out_of_memory(rt);
    return value_module.from_number(@floatFromInt(units.items.len));
}

//
// bufferCompare(a, b, aStart, aEnd, bStart, bEnd): -1, 0 or 1 as a's bytes from aStart to aEnd
// sort before, the same as or after b's from bStart to bEnd, as Buffer.compare gives it.
//
pub fn buffer_compare(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const first = try bytes_argument(rt, define.argument(call, 0));
    const second = try bytes_argument(rt, define.argument(call, 1));
    const first_end = if (call.arguments.len > 3) index_argument(define.argument(call, 3), first.len) else first.len;
    const first_start = @min(index_argument(define.argument(call, 2), first.len), first_end);
    const second_end = if (call.arguments.len > 5) index_argument(define.argument(call, 5), second.len) else second.len;
    const second_start = @min(index_argument(define.argument(call, 4), second.len), second_end);
    const order = std.mem.order(u8, first[first_start..first_end], second[second_start..second_end]);
    return value_module.from_number(switch (order) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    });
}

//
// node's IndexOfOffset: where a search of `length` bytes for `needle_length` bytes starts from
// an offset, which counts back from the end when negative, or -1 for no match.
//
pub fn search_start(length: i64, offset: i64, needle_length: i64, forward: bool) i64 {
    if (offset < 0) {
        if (offset + length >= 0) return length + offset;
        if (forward or needle_length == 0) return 0;
        return -1;
    }
    if (offset + needle_length <= length) return offset;
    if (needle_length == 0) return length;
    if (forward) return -1;
    return length - 1;
}

//
// A number argument as a whole number, as node's binding reads an offset; NaN is 0.
//
fn offset_argument(value: Value) i64 {
    if (!value_module.is_number(value)) {
        return 0;
    }
    const number = value_module.to_number_unchecked(value);
    if (std.math.isNan(number)) return 0;
    if (number >= 9.0e18) return std.math.maxInt(i64) / 2;
    if (number <= -9.0e18) return std.math.minInt(i64) / 2;
    return @intFromFloat(number);
}

//
// Returns where `needle` first is in `haystack` at or after `start`, or last is at or before
// it, stepping by `step` bytes, or null.
//
pub fn find(haystack: []const u8, needle: []const u8, start: usize, forward: bool, step: usize) ?usize {
    if (needle.len > haystack.len) return null;
    const last = haystack.len - needle.len;
    if (forward) {
        var position = start;
        while (position <= last) : (position += step) {
            if (std.mem.eql(u8, haystack[position..][0..needle.len], needle)) return position;
        }
        return null;
    }
    var position = @min(start, last);
    position -= position % step;
    while (true) {
        if (std.mem.eql(u8, haystack[position..][0..needle.len], needle)) return position;
        if (position < step) return null;
        position -= step;
    }
}

//
// bufferIndexOf(haystack, needle, byteOffset, ucs2, forward): where the needle's bytes first
// are from byteOffset on, or last are at or before it, or -1, as node's indexOfBuffer and
// indexOfString give it. With ucs2 the search goes by whole UTF-16 units.
//
pub fn buffer_index_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const haystack = try bytes_argument(rt, define.argument(call, 0));
    const needle = try bytes_argument(rt, define.argument(call, 1));
    const ucs2 = (define.argument(call, 3) == value_module.true_value);
    const forward = (define.argument(call, 4) == value_module.true_value);
    const length: i64 = @intCast(haystack.len);
    const needle_length: i64 = @intCast(needle.len);
    const start = search_start(length, offset_argument(define.argument(call, 2)), needle_length, forward);
    if (needle.len == 0) {
        return value_module.from_number(@floatFromInt(start));
    }
    if (haystack.len == 0 or start <= -1) {
        return value_module.from_number(-1);
    }
    if ((forward and needle_length + start > length) or needle_length > length) {
        return value_module.from_number(-1);
    }
    var found: ?usize = null;
    if (ucs2) {
        if (haystack.len < 2 or needle.len < 2) {
            return value_module.from_number(-1);
        }
        const unit_start: usize = @intCast(@divTrunc(start, 2));
        found = find(haystack[0 .. haystack.len - haystack.len % 2], needle[0 .. needle.len - needle.len % 2], unit_start * 2, forward, 2);
    } else {
        found = find(haystack, needle, @intCast(start), forward, 1);
    }
    if (found) |position| {
        return value_module.from_number(@floatFromInt(position));
    }
    return value_module.from_number(-1);
}

//
// bufferIndexOfByte(view, byte, byteOffset, forward): where a byte value, taken modulo 256,
// first is from byteOffset on, or last is at or before it, or -1, as node's indexOfNumber gives.
//
pub fn buffer_index_of_byte(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const haystack = try bytes_argument(rt, define.argument(call, 0));
    const byte: u8 = @truncate(@as(u64, @bitCast(offset_argument(define.argument(call, 1)))));
    const forward = (define.argument(call, 3) == value_module.true_value);
    const length: i64 = @intCast(haystack.len);
    const start = search_start(length, offset_argument(define.argument(call, 2)), 1, forward);
    if (start <= -1 or haystack.len == 0) {
        return value_module.from_number(-1);
    }
    if (find(haystack, &.{byte}, @intCast(start), forward, 1)) |position| {
        return value_module.from_number(@floatFromInt(position));
    }
    return value_module.from_number(-1);
}

//
// isUtf8(view): whether the bytes are valid UTF-8, with no surrogate and no overlong form.
//
pub fn is_utf8(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const bytes = try bytes_argument(rt, define.argument(call, 0));
    return value_module.from_boolean(std.unicode.utf8ValidateSlice(bytes));
}

//
// isAscii(view): whether every byte is below 0x80.
//
pub fn is_ascii(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const bytes = try bytes_argument(rt, define.argument(call, 0));
    for (bytes) |byte| {
        if (byte >= 0x80) return value_module.false_value;
    }
    return value_module.true_value;
}

//
// isLatin1(string): whether every unit of a string is at most 0xFF, so Latin-1 keeps it whole.
//
pub fn is_latin1(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = define.argument(call, 0);
    if (!value_module.is_string(text)) {
        return errors.throw_type_error(rt, "argument must be a string");
    }
    const units = string.units_of(rt, text);
    if (units.utf16) |wide| {
        for (wide) |unit| {
            if (unit > 0xFF) return value_module.false_value;
        }
    }
    return value_module.true_value;
}

test {
    _ = @import("node-buffer.test.zig");
}
