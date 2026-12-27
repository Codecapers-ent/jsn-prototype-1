//
// Built-in area: node-buffer. What the native modules share for bytes: reading the bytes of
// an ArrayBuffer view or ArrayBuffer (bytes_argument), node's encodings by node's numbers
// (Encoding, from node-string-bytes.zig), and transcoding bytes as node's
// internalBinding('icu') transcode does. node_buffer.cc's binding is ported in
// node-buffer-binding.zig and string_bytes.cc in node-string-bytes.zig.
// docs/node-modules.md explains the buffer modules.
//
// transcode is still written to give what node's Transcode in src/node_i18n.cc gives over
// ICU, not ported from it, as docs/faithful-port-audit.md lists.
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
const node_string_bytes = @import("node-string-bytes.zig");

const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// node's `enum encoding`, by node's own numbers.
//
pub const Encoding = node_string_bytes.Encoding;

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

test {
    _ = @import("node-buffer.test.zig");
}
