//
// Measures how many terminal columns UTF-8 text takes, its escape sequences left out, for
// Bun.markdown.ansi: visibleUTF8WidthExcludeANSI and utf8IndexAtWidthExcludeANSI of Bun's
// src/jsc/bindings/stringWidth.cpp. Each code point counts on its own, not by clusters.
//

const std = @import("std");
const bun_ansi = @import("bun-ansi.zig");
const bun_ansi_width = @import("bun-ansi-width.zig");

//
// The bytes of the sequence a byte starts, 1 for a byte that starts none (wtf8SequenceLength).
//
pub fn sequence_length(first: u8) usize {
    return switch (first) {
        0xc0...0xdf => 2,
        0xe0...0xef => 3,
        0xf0...0xf7 => 4,
        else => 1,
    };
}

//
// A code point and the bytes it takes.
//
pub const Decoded = struct { code_point: u21, length: usize };

//
// The code point at `index`, U+FFFD for bytes that are no valid sequence
// (decodeWTF8RuneMultibyte).
//
pub fn decode(bytes: []const u8, index: usize) Decoded {
    const first = bytes[index];
    if (first < 0x80) {
        return .{ .code_point = first, .length = 1 };
    }
    const length = sequence_length(first);
    const taken = @min(length, bytes.len - index);
    var decoded: Decoded = .{ .code_point = 0xfffd, .length = taken };
    if (length == 1 or taken < length) {
        return decoded;
    }
    const sequence = bytes[index..][0..length];
    decoded.code_point = std.unicode.wtf8Decode(sequence) catch 0xfffd;
    return decoded;
}

//
// The code point at `index` as a unit of an escape sequence, one past U+FFFF as U+FFFF, which no
// sequence gives a meaning.
//
pub fn unit_of(decoded: Decoded) u16 {
    return @intCast(@min(decoded.code_point, 0xffff));
}

//
// The index after the escape sequences at `start`, which one introduces (consumeANSI).
//
pub fn skip_sequences(bytes: []const u8, start: usize) usize {
    var index = start;
    var state: bun_ansi.ConsumeState = .start;
    while (index < bytes.len) {
        const decoded = decode(bytes, index);
        state = bun_ansi.consume_step(state, unit_of(decoded)) orelse return index;
        index += decoded.length;
    }
    return index;
}

//
// The columns of a code point: none for a control character.
//
pub fn column_width(code_point: u21) usize {
    return bun_ansi_width.code_point_width(code_point, false);
}

//
// The columns of `bytes`.
//
pub fn visible_width(bytes: []const u8) usize {
    var width: usize = 0;
    var index: usize = 0;
    while (index < bytes.len) {
        const decoded = decode(bytes, index);
        if (bun_ansi.is_escape_character(unit_of(decoded))) {
            index = skip_sequences(bytes, index);
            continue;
        }
        width += column_width(decoded.code_point);
        index += decoded.length;
    }
    return width;
}

//
// The index after the most of `bytes` that `max` columns hold, the escape sequences at its end
// included.
//
pub fn visible_index_at(bytes: []const u8, max: usize) usize {
    var width: usize = 0;
    var index: usize = 0;
    while (index < bytes.len) {
        const decoded = decode(bytes, index);
        if (bun_ansi.is_escape_character(unit_of(decoded))) {
            index = skip_sequences(bytes, index);
            continue;
        }
        width += column_width(decoded.code_point);
        if (width > max) {
            return index;
        }
        index += decoded.length;
    }
    return bytes.len;
}
