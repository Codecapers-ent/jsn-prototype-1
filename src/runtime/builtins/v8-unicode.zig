//
// A port of the parts of V8's Unicode code (deps/v8 in node v26.15.0) that node's buffer
// and string code reaches through V8's API: the UTF-8 decoder that String::NewFromUtf8
// runs (src/strings/unicode-decoder.cc, with the DFA of
// third_party/utf8-decoder/utf8-decoder.h), the UTF-8 encoder that String::WriteUtf8V2
// runs (unibrow::Utf8::Encode in src/strings/unicode-inl.h, called by i::String::WriteUtf8
// in src/objects/string.cc) and the length that String::Utf8LengthV2 gives
// (i::String::Utf8Length in src/objects/string-inl.h). Each function keeps V8's steps in
// V8's order, so the bytes and units it gives are V8's.
//
// A V8 string is flattened to one-byte or two-byte content before these run; jsn's
// string.Units is that content already, a Latin-1 slice or a UTF-16 slice. jsn keeps a
// string narrow whenever its units fit in a byte, where V8 may keep such a string two-byte;
// V8's one-byte and two-byte paths give the same results for such content, so nothing a
// program sees differs. docs/node-modules.md says where node:buffer uses this.
//

const std = @import("std");
const simdutf = @import("simdutf.zig");
const string = @import("../string.zig");

const assert = std.debug.assert;

//
// unibrow::Utf8::kBadChar: the replacement character.
//
pub const bad_char: u32 = 0xFFFD;

//
// unibrow::Utf8::kMaxOneByteChar: the largest code point UTF-8 writes in one byte.
//
pub const max_one_byte_char: u32 = 0x7f;

//
// unibrow::Utf8::kMaxTwoByteChar: the largest code point UTF-8 writes in two bytes.
//
pub const max_two_byte_char: u32 = 0x7ff;

//
// unibrow::Utf8::kMaxThreeByteChar: the largest code point UTF-8 writes in three bytes.
//
pub const max_three_byte_char: u32 = 0xffff;

//
// unibrow::Utf8::kSizeOfUnmatchedSurrogate: the bytes a surrogate takes alone.
//
pub const size_of_unmatched_surrogate: usize = 3;

//
// unibrow::Utf8::kBytesSavedByCombiningSurrogates: two surrogates take six bytes alone and
// four as a pair.
//
pub const bytes_saved_by_combining_surrogates: usize = 2;

//
// unibrow::Utf16::kNoPreviousCharacter: the `previous` of the first character.
//
pub const no_previous_character: i32 = -1;

//
// unibrow::Utf16::kMaxNonSurrogateCharCode: the largest code point one unit holds.
//
pub const max_non_surrogate_char_code: u32 = 0xffff;

//
// unibrow::Latin1::kMaxChar: the largest Latin-1 code point.
//
pub const latin1_max_char: u32 = 0xff;

//
// unibrow::Utf16::IsLeadSurrogate.
//
pub fn is_lead_surrogate(code: i32) bool {
    return (code & 0x1ffc00) == 0xd800;
}

//
// unibrow::Utf16::IsTrailSurrogate.
//
pub fn is_trail_surrogate(code: i32) bool {
    return (code & 0x1ffc00) == 0xdc00;
}

//
// unibrow::Utf16::IsSurrogatePair.
//
pub fn is_surrogate_pair(lead: i32, trail: i32) bool {
    return is_lead_surrogate(lead) and is_trail_surrogate(trail);
}

//
// unibrow::Utf16::CombineSurrogatePair.
//
pub fn combine_surrogate_pair(lead: u32, trail: u32) u32 {
    return 0x10000 + ((lead & 0x3ff) << 10) + (trail & 0x3ff);
}

//
// unibrow::Utf16::LeadSurrogate.
//
pub fn lead_surrogate(char_code: u32) u16 {
    return @intCast(0xd800 + (((char_code - 0x10000) >> 10) & 0x3ff));
}

//
// unibrow::Utf16::TrailSurrogate.
//
pub fn trail_surrogate(char_code: u32) u16 {
    return @intCast(0xdc00 + (char_code & 0x3ff));
}

// ---------------------------------------------------------------------------------------
// Decoding: Utf8DfaDecoder and Utf8Decoder
// ---------------------------------------------------------------------------------------

//
// Utf8DfaDecoder::State: a state of the DFA, each a row's offset in `states`.
//
pub const DfaState = enum(u8) {
    reject = 0,
    accept = 12,
    two_byte = 24,
    three_byte = 36,
    three_byte_low_mid = 48,
    four_byte = 60,
    four_byte_low = 72,
    three_byte_high = 84,
    four_byte_mid_high = 96,
};

//
// Utf8DfaDecoder's first table: the transition each byte is.
//
const dfa_transitions = [256]u8{
    0,  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 00-0F
    0,  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 10-1F
    0,  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 20-2F
    0,  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 30-3F
    0,  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 40-4F
    0,  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 50-5F
    0,  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 60-6F
    0,  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 70-7F
    1,  1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, // 80-8F
    2,  2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, // 90-9F
    3,  3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, // A0-AF
    3,  3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, // B0-BF
    9,  9, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, // C0-CF
    4,  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, // D0-DF
    10, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 6, 5, 5, // E0-EF
    11, 7, 7, 7, 8, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, // F0-FF
};

//
// Utf8DfaDecoder's second table: the state a state moves to on each transition.
//
const dfa_states = [108]u8{
    0,  0,  0,  0,  0,  0,  0,  0,  0,  0, 0,  0, // REJECT = 0
    12, 0,  0,  0,  24, 36, 48, 60, 72, 0, 84, 96, // ACCEPT = 12
    0,  12, 12, 12, 0,  0,  0,  0,  0,  0, 0,  0, // 2-byte = 24
    0,  24, 24, 24, 0,  0,  0,  0,  0,  0, 0,  0, // 3-byte = 36
    0,  24, 24, 0,  0,  0,  0,  0,  0,  0, 0,  0, // 3-byte low/mid = 48
    0,  36, 36, 36, 0,  0,  0,  0,  0,  0, 0,  0, // 4-byte = 60
    0,  36, 0,  0,  0,  0,  0,  0,  0,  0, 0,  0, // 4-byte low = 72
    0,  0,  0,  24, 0,  0,  0,  0,  0,  0, 0,  0, // 3-byte high = 84
    0,  0,  36, 36, 0,  0,  0,  0,  0,  0, 0,  0, // 4-byte mid/high = 96
};

//
// Utf8DfaDecoder::Decode: moves `state` on by one byte and shifts its bits into `buffer`.
//
pub fn dfa_decode(byte: u8, state: *DfaState, buffer: *u32) void {
    const kind = dfa_transitions[byte];
    state.* = @enumFromInt(dfa_states[@intFromEnum(state.*) + kind]);
    buffer.* = (buffer.* << 6) | (byte & (@as(u8, 0x7F) >> @intCast(kind >> 1)));
}

//
// NonAsciiStart (src/strings/unicode-decoder.h): how many bytes at the start are ASCII,
// checked a word at a time once the bytes are aligned.
//
pub fn non_ascii_start(chars: []const u8) usize {
    var index: usize = 0;
    const word = @sizeOf(usize);
    if (chars.len >= word) {
        while ((@intFromPtr(chars.ptr) + index) % word != 0) {
            if (chars[index] > max_one_byte_char) return index;
            index += 1;
        }
        const non_one_byte_mask: usize = std.math.maxInt(usize) / 0xFF * 0x80;
        while (index + word <= chars.len) {
            const value = std.mem.readInt(usize, chars[index..][0..word], .little);
            if ((value & non_one_byte_mask) != 0) return index;
            index += word;
        }
    }
    while (index < chars.len) {
        if (chars[index] > max_one_byte_char) return index;
        index += 1;
    }
    return index;
}

//
// Utf8DecoderBase::Encoding: what the decoded string holds. kInvalid is only for the
// strict decoders, which node's code does not reach.
//
pub const DecodedEncoding = enum { ascii, latin1, utf16 };

//
// Utf8Decoder (Utf8DecoderBase<Utf8Decoder>): the lossy decoder String::NewFromUtf8 runs,
// which replaces each maximal bad subpart with U+FFFD.
//
pub const Utf8Decoder = struct {
    //
    // encoding_: whether the result is ASCII, fits Latin-1 or needs UTF-16.
    //
    encoding: DecodedEncoding,

    //
    // non_ascii_start_: how many bytes at the start are ASCII.
    //
    non_ascii_start: usize,

    //
    // utf16_length_: how many UTF-16 units the result has.
    //
    utf16_length: usize,

    //
    // The constructor: counts the result's units and finds whether it fits Latin-1.
    //
    pub fn init(data: []const u8) Utf8Decoder {
        var decoder: Utf8Decoder = .{
            .encoding = .ascii,
            .non_ascii_start = non_ascii_start(data),
            .utf16_length = 0,
        };
        decoder.utf16_length = decoder.non_ascii_start;
        if (decoder.non_ascii_start == data.len) return decoder;
        var one_byte = true;
        var state: DfaState = .accept;
        var current: u32 = 0;
        var cursor = decoder.non_ascii_start;
        while (cursor < data.len) {
            if (data[cursor] <= max_one_byte_char and state == .accept) {
                assert(current == 0);
                decoder.utf16_length += 1;
                cursor += 1;
                continue;
            }
            const previous_state = state;
            dfa_decode(data[cursor], &state, &current);
            if (@intFromEnum(state) < @intFromEnum(DfaState.accept)) {
                assert(state == .reject);
                state = .accept;
                one_byte = false;
                decoder.utf16_length += 1;
                current = 0;
                if (previous_state != .accept) continue;
            } else if (state == .accept) {
                one_byte = one_byte and current <= latin1_max_char;
                decoder.utf16_length += 1;
                if (current > max_non_surrogate_char_code) decoder.utf16_length += 1;
                current = 0;
            }
            cursor += 1;
        }
        if (state == .accept) {
            decoder.encoding = if (one_byte) .latin1 else .utf16;
        } else {
            decoder.encoding = .utf16;
            decoder.utf16_length += 1;
        }
        return decoder;
    }

    //
    // is_one_byte: whether the result fits one-byte units.
    //
    pub fn is_one_byte(decoder: Utf8Decoder) bool {
        return decoder.encoding != .utf16;
    }

    //
    // Decode: writes the result's units into `out`, which holds utf16_length of them.
    //
    pub fn decode(decoder: Utf8Decoder, comptime Char: type, out: []Char, data: []const u8) void {
        var written: usize = 0;
        for (data[0..decoder.non_ascii_start]) |byte| {
            out[written] = byte;
            written += 1;
        }
        var state: DfaState = .accept;
        var current: u32 = 0;
        var cursor = decoder.non_ascii_start;
        while (cursor < data.len) {
            if (data[cursor] <= max_one_byte_char and state == .accept) {
                assert(current == 0);
                out[written] = data[cursor];
                written += 1;
                cursor += 1;
                continue;
            }
            const previous_state = state;
            dfa_decode(data[cursor], &state, &current);
            if (@intFromEnum(state) < @intFromEnum(DfaState.accept)) {
                state = .accept;
                out[written] = @truncate(bad_char);
                written += 1;
                current = 0;
                if (previous_state != .accept) continue;
            } else if (state == .accept) {
                if (@sizeOf(Char) == 1 or current <= max_non_surrogate_char_code) {
                    out[written] = @truncate(current);
                    written += 1;
                } else {
                    out[written] = lead_surrogate(current);
                    out[written + 1] = trail_surrogate(current);
                    written += 2;
                }
                current = 0;
            }
            cursor += 1;
        }
        if (state != .accept) {
            out[written] = @truncate(bad_char);
        }
    }
};

// ---------------------------------------------------------------------------------------
// Encoding: unibrow::Utf8::Encode and String::WriteUtf8
// ---------------------------------------------------------------------------------------

//
// Utf8::EncodeOneByte: writes a Latin-1 character and returns how many bytes it took.
//
pub fn encode_one_byte(str: []u8, c: u8) usize {
    const mask: u8 = ~@as(u8, 1 << 6);
    if (c <= max_one_byte_char) {
        str[0] = c;
        return 1;
    }
    str[0] = 0xC0 | (c >> 6);
    str[1] = 0x80 | (c & mask);
    return 2;
}

//
// Utf8::Encode(str, c, previous, replace_invalid): writes the unit `c` at `index` of
// `buffer`; a trail surrogate after its lead is written over the three bytes held for the
// lead, as one four-byte character. Returns how far the write index moves.
//
pub fn encode_unit(buffer: []u8, index: usize, given: u32, previous: i32, replace_invalid: bool) usize {
    var c = given;
    const mask: u32 = ~@as(u32, 1 << 6);
    const str = buffer[index..];
    if (c <= max_one_byte_char) {
        str[0] = @truncate(c);
        return 1;
    } else if (c <= max_two_byte_char) {
        str[0] = @truncate(0xC0 | (c >> 6));
        str[1] = @truncate(0x80 | (c & mask));
        return 2;
    } else if (c <= max_three_byte_char) {
        if (is_surrogate_pair(previous, @intCast(c))) {
            const unmatched = size_of_unmatched_surrogate;
            return encode_unit(buffer, index - unmatched, combine_surrogate_pair(@intCast(previous), c), no_previous_character, replace_invalid) - unmatched;
        } else if (replace_invalid and (is_lead_surrogate(@intCast(c)) or is_trail_surrogate(@intCast(c)))) {
            c = bad_char;
        }
        str[0] = @truncate(0xE0 | (c >> 12));
        str[1] = @truncate(0x80 | ((c >> 6) & mask));
        str[2] = @truncate(0x80 | (c & mask));
        return 3;
    }
    str[0] = @truncate(0xF0 | (c >> 18));
    str[1] = @truncate(0x80 | ((c >> 12) & mask));
    str[2] = @truncate(0x80 | ((c >> 6) & mask));
    str[3] = @truncate(0x80 | (c & mask));
    return 4;
}

//
// Utf8::LengthOneByte.
//
pub fn length_one_byte(c: u8) usize {
    return if (c <= max_one_byte_char) 1 else 2;
}

//
// Utf8::Length(c, previous): the bytes the unit `c` adds, one for a trail surrogate whose
// lead came just before it.
//
pub fn length(c: u32, previous: i32) usize {
    if (c <= max_one_byte_char) {
        return 1;
    } else if (c <= max_two_byte_char) {
        return 2;
    } else if (c <= max_three_byte_char) {
        if (is_surrogate_pair(previous, @intCast(c))) {
            return size_of_unmatched_surrogate - bytes_saved_by_combining_surrogates;
        }
        return 3;
    }
    return 4;
}

//
// The lanes of an int8 vector on the x86-64 and ARM64 targets jsn builds for: the SSE
// and NEON registers V8's Highway code uses hold sixteen.
//
pub const leading_ascii_lanes: usize = 16;

//
// Utf8::WriteLeadingAscii<uint8_t>: copies the ASCII start of a one-byte string two
// vectors at a time, and nothing when the string holds fewer than four vectors. The
// two-byte form copies nothing.
//
pub fn write_leading_ascii(src: []const u8, dest: []u8, len: usize) usize {
    const lanes = leading_ascii_lanes;
    if (len < 4 * lanes) return 0;
    var i: usize = 0;
    while (i <= len - 2 * lanes) : (i += 2 * lanes) {
        var combined: u8 = 0;
        for (src[i..][0 .. 2 * lanes]) |byte| combined |= byte;
        if ((combined & 0x80) != 0) break;
        @memcpy(dest[i..][0 .. 2 * lanes], src[i..][0 .. 2 * lanes]);
    }
    return i;
}

//
// Utf8::EncodingResult: the bytes written and the units read.
//
pub const EncodingResult = struct {
    //
    // bytes_written.
    //
    bytes_written: usize,

    //
    // characters_processed.
    //
    characters_processed: usize,
};

//
// Utf8::Encode(string, buffer, capacity, write_null, replace_invalid_utf8): writes as much
// of `units` as fits `capacity` bytes whole, never half a surrogate pair.
//
pub fn encode(comptime Char: type, units: []const Char, buffer: []u8, capacity: usize, write_null: bool, given_replace: bool) EncodingResult {
    const source_is_one_byte = @sizeOf(Char) == 1;
    var replace_invalid_utf8 = given_replace;
    if (source_is_one_byte) {
        replace_invalid_utf8 = false;
    }
    var write_index: usize = 0;
    const content_capacity = capacity - @intFromBool(write_null);
    assert(content_capacity <= capacity);
    var read_index: usize = 0;
    if (source_is_one_byte) {
        const writeable = @min(units.len, content_capacity);
        const ascii_length = write_leading_ascii(units, buffer, writeable);
        read_index = ascii_length;
        write_index = ascii_length;
    }
    var last: i32 = no_previous_character;
    while (read_index < units.len) : (read_index += 1) {
        const character = units[read_index];
        const required_capacity = if (source_is_one_byte) length_one_byte(character) else length(character, last);
        const remaining_capacity = content_capacity - write_index;
        if (remaining_capacity < required_capacity) {
            if (is_surrogate_pair(last, character)) {
                assert(write_index >= size_of_unmatched_surrogate);
                write_index -= size_of_unmatched_surrogate;
                assert(read_index != 0);
                read_index -= 1;
            }
            break;
        }
        if (source_is_one_byte) {
            write_index += encode_one_byte(buffer[write_index..], character);
        } else {
            if (read_index + 1 < units.len and is_surrogate_pair(character, units[read_index + 1])) {
                write_index += size_of_unmatched_surrogate;
            } else {
                write_index += encode_unit(buffer, write_index, character, last, replace_invalid_utf8);
            }
        }
        last = character;
    }
    assert(write_index <= capacity);
    if (write_null) {
        assert(write_index < capacity);
        buffer[write_index] = 0;
        write_index += 1;
    }
    return .{ .bytes_written = write_index, .characters_processed = read_index };
}

//
// i::String::WriteUtf8 for a string's flat content, with String::WriteFlags'
// kReplaceInvalidUtf8 as `replace_invalid`: returns the bytes written.
//
pub fn write_utf8(units: string.Units, buffer: []u8, capacity: usize, null_terminate: bool, replace_invalid: bool) usize {
    if (units.latin1) |narrow| {
        return encode(u8, narrow, buffer, capacity, null_terminate, replace_invalid).bytes_written;
    }
    return encode(u16, units.utf16.?, buffer, capacity, null_terminate, replace_invalid).bytes_written;
}

//
// i::String::Utf8Length: the bytes a string takes as UTF-8, a lone surrogate counting
// three.
//
pub fn utf8_length(units: string.Units) usize {
    if (units.latin1) |narrow| {
        return simdutf.utf8_length_from_latin1(narrow);
    }
    const wide = units.utf16.?;
    if (simdutf.utf16_validate(wide)) {
        return simdutf.utf8_length_from_utf16(wide);
    }
    var total: usize = 0;
    var last_character: i32 = no_previous_character;
    for (wide) |c| {
        total += length(c, last_character);
        last_character = c;
    }
    return total;
}

test {
    _ = @import("v8-unicode.test.zig");
}
