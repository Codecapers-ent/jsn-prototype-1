//
// A port of simdutf's scalar code, from the copy V8 bundles in node v26.15.0
// (deps/v8/third_party/simdutf, simdutf 7.7.0), for the functions node's C++ calls:
// StringBytes in src/string_bytes.cc, the encoding binding in src/encoding_binding.cc and
// the buffer binding in src/node_buffer.cc. simdutf picks a SIMD kernel at run time, and
// every kernel gives the results of its scalar code, which its fallback kernel runs, so a
// port of that code gives node's results. Each function is translated from the src/scalar
// header named in its comment, keeping its loops and its order of checks, with the
// fallback kernel's entry point, which calls it, named beside it where the kernel adds a
// step. Only little-endian UTF-16 is ported, since every processor jsn targets is little
// endian. docs/node-modules.md explains where node:buffer and TextEncoder use it.
//

const std = @import("std");

const assert = std.debug.assert;

//
// simdutf::error_code.
//
pub const ErrorCode = enum(u8) {
    success = 0,
    header_bits,
    too_short,
    too_long,
    overlong,
    too_large,
    surrogate,
    invalid_base64_character,
    base64_input_remainder,
    base64_extra_bits,
    output_buffer_too_small,
    other,
};

//
// simdutf::result: an error code and, on success, how many units were read or written,
// or, on an error, where it is.
//
pub const Result = struct {
    //
    // What went wrong, or success.
    //
    error_code: ErrorCode,

    //
    // The count on success, or the position of the error.
    //
    count: usize,
};

//
// simdutf::full_result: an error code with how much input was read and how much output
// was written, and whether a base64 error is one of padding.
//
pub const FullResult = struct {
    //
    // What went wrong, or success.
    //
    error_code: ErrorCode,

    //
    // How many input units were read.
    //
    input_count: usize,

    //
    // How many output units were written.
    //
    output_count: usize,

    //
    // Whether a base64 error comes from its padding.
    //
    padding_error: bool = false,

    //
    // full_result's conversion to result: the output count on success, else the input
    // count where the error is.
    //
    pub fn to_result(self: FullResult) Result {
        if (self.error_code == .success) {
            return .{ .error_code = self.error_code, .count = self.output_count };
        }
        return .{ .error_code = self.error_code, .count = self.input_count };
    }
};

//
// memcpy of eight bytes into a uint64_t, as simdutf's loops read a block.
//
fn load64(data: []const u8, pos: usize) u64 {
    return std.mem.readInt(u64, data[pos..][0..8], .little);
}

// ---------------------------------------------------------------------------------------
// src/scalar/ascii.h
// ---------------------------------------------------------------------------------------

//
// scalar::ascii::validate_with_errors, which validate_ascii_with_errors runs: the position
// of the first byte from 0x80 on, as TOO_LARGE, or success with the length.
//
pub fn ascii_validate_with_errors(data: []const u8) Result {
    const len = data.len;
    var pos: usize = 0;
    while (pos + 16 <= len) : (pos += 16) {
        const v1 = load64(data, pos);
        const v2 = load64(data, pos + 8);
        const v = v1 | v2;
        if ((v & 0x8080808080808080) != 0) {
            while (pos < len) : (pos += 1) {
                if (data[pos] >= 0b10000000) {
                    return .{ .error_code = .too_large, .count = pos };
                }
            }
        }
    }
    while (pos < len) : (pos += 1) {
        if (data[pos] >= 0b10000000) {
            return .{ .error_code = .too_large, .count = pos };
        }
    }
    return .{ .error_code = .success, .count = pos };
}

// ---------------------------------------------------------------------------------------
// src/scalar/utf8.h
// ---------------------------------------------------------------------------------------

//
// scalar::utf8::validate, which validate_utf8 runs: whether the bytes are UTF-8.
//
pub fn utf8_validate(data: []const u8) bool {
    const len = data.len;
    var pos: u64 = 0;
    var code_point: u32 = 0;
    while (pos < len) {
        var next_pos = pos + 16;
        if (next_pos <= len) {
            const v = load64(data, pos) | load64(data, pos + 8);
            if ((v & 0x8080808080808080) == 0) {
                pos = next_pos;
                continue;
            }
        }
        var byte = data[pos];
        while (byte < 0b10000000) {
            pos += 1;
            if (pos == len) {
                return true;
            }
            byte = data[pos];
        }
        if ((byte & 0b11100000) == 0b11000000) {
            next_pos = pos + 2;
            if (next_pos > len) {
                return false;
            }
            if ((data[pos + 1] & 0b11000000) != 0b10000000) {
                return false;
            }
            code_point = @as(u32, byte & 0b00011111) << 6 | (data[pos + 1] & 0b00111111);
            if ((code_point < 0x80) or (0x7ff < code_point)) {
                return false;
            }
        } else if ((byte & 0b11110000) == 0b11100000) {
            next_pos = pos + 3;
            if (next_pos > len) {
                return false;
            }
            if ((data[pos + 1] & 0b11000000) != 0b10000000) {
                return false;
            }
            if ((data[pos + 2] & 0b11000000) != 0b10000000) {
                return false;
            }
            code_point = @as(u32, byte & 0b00001111) << 12 |
                @as(u32, data[pos + 1] & 0b00111111) << 6 |
                (data[pos + 2] & 0b00111111);
            if ((code_point < 0x800) or (0xffff < code_point) or
                (0xd7ff < code_point and code_point < 0xe000))
            {
                return false;
            }
        } else if ((byte & 0b11111000) == 0b11110000) {
            next_pos = pos + 4;
            if (next_pos > len) {
                return false;
            }
            if ((data[pos + 1] & 0b11000000) != 0b10000000) {
                return false;
            }
            if ((data[pos + 2] & 0b11000000) != 0b10000000) {
                return false;
            }
            if ((data[pos + 3] & 0b11000000) != 0b10000000) {
                return false;
            }
            code_point = @as(u32, byte & 0b00000111) << 18 | @as(u32, data[pos + 1] & 0b00111111) << 12 |
                @as(u32, data[pos + 2] & 0b00111111) << 6 | (data[pos + 3] & 0b00111111);
            if (code_point <= 0xffff or 0x10ffff < code_point) {
                return false;
            }
        } else {
            return false;
        }
        pos = next_pos;
    }
    return true;
}

//
// scalar::utf8::validate_with_errors: success with the length, or the error and where it
// starts.
//
pub fn utf8_validate_with_errors(data: []const u8) Result {
    const len = data.len;
    var pos: usize = 0;
    var code_point: u32 = 0;
    while (pos < len) {
        var next_pos = pos + 16;
        if (next_pos <= len) {
            const v = load64(data, pos) | load64(data, pos + 8);
            if ((v & 0x8080808080808080) == 0) {
                pos = next_pos;
                continue;
            }
        }
        var byte = data[pos];
        while (byte < 0b10000000) {
            pos += 1;
            if (pos == len) {
                return .{ .error_code = .success, .count = len };
            }
            byte = data[pos];
        }
        if ((byte & 0b11100000) == 0b11000000) {
            next_pos = pos + 2;
            if (next_pos > len) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 1] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            code_point = @as(u32, byte & 0b00011111) << 6 | (data[pos + 1] & 0b00111111);
            if ((code_point < 0x80) or (0x7ff < code_point)) {
                return .{ .error_code = .overlong, .count = pos };
            }
        } else if ((byte & 0b11110000) == 0b11100000) {
            next_pos = pos + 3;
            if (next_pos > len) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 1] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 2] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            code_point = @as(u32, byte & 0b00001111) << 12 |
                @as(u32, data[pos + 1] & 0b00111111) << 6 |
                (data[pos + 2] & 0b00111111);
            if ((code_point < 0x800) or (0xffff < code_point)) {
                return .{ .error_code = .overlong, .count = pos };
            }
            if (0xd7ff < code_point and code_point < 0xe000) {
                return .{ .error_code = .surrogate, .count = pos };
            }
        } else if ((byte & 0b11111000) == 0b11110000) {
            next_pos = pos + 4;
            if (next_pos > len) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 1] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 2] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 3] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            code_point = @as(u32, byte & 0b00000111) << 18 | @as(u32, data[pos + 1] & 0b00111111) << 12 |
                @as(u32, data[pos + 2] & 0b00111111) << 6 | (data[pos + 3] & 0b00111111);
            if (code_point <= 0xffff) {
                return .{ .error_code = .overlong, .count = pos };
            }
            if (0x10ffff < code_point) {
                return .{ .error_code = .too_large, .count = pos };
            }
        } else {
            if ((byte & 0b11000000) == 0b10000000) {
                return .{ .error_code = .too_long, .count = pos };
            }
            return .{ .error_code = .header_bits, .count = pos };
        }
        pos = next_pos;
    }
    return .{ .error_code = .success, .count = len };
}

//
// scalar::utf8::utf16_length_from_utf8: one unit for each byte that starts a character
// and one more for each four-byte lead.
//
pub fn utf16_length_from_utf8(data: []const u8) usize {
    var counter: usize = 0;
    for (data) |byte| {
        const signed: i8 = @bitCast(byte);
        if (signed > -65) {
            counter += 1;
        }
        if (byte >= 240) {
            counter += 1;
        }
    }
    return counter;
}

// ---------------------------------------------------------------------------------------
// src/scalar/utf16.h, for little-endian units on a little-endian processor, where
// match_system is true and no unit is swapped.
// ---------------------------------------------------------------------------------------

//
// scalar::utf16::validate, which validate_utf16 runs: whether every surrogate is paired.
//
pub fn utf16_validate(data: []const u16) bool {
    const len = data.len;
    var pos: u64 = 0;
    while (pos < len) {
        const word = data[pos];
        if ((word & 0xF800) == 0xD800) {
            if (pos + 1 >= len) {
                return false;
            }
            const diff: u16 = word -% 0xD800;
            if (diff > 0x3FF) {
                return false;
            }
            const next_word = data[pos + 1];
            const diff2: u16 = next_word -% 0xDC00;
            if (diff2 > 0x3FF) {
                return false;
            }
            pos += 2;
        } else {
            pos += 1;
        }
    }
    return true;
}

//
// scalar::utf16::validate_with_errors: success with the length, or SURROGATE where an
// unpaired surrogate is.
//
pub fn utf16_validate_with_errors(data: []const u16) Result {
    const len = data.len;
    var pos: usize = 0;
    while (pos < len) {
        const word = data[pos];
        if ((word & 0xF800) == 0xD800) {
            if (pos + 1 >= len) {
                return .{ .error_code = .surrogate, .count = pos };
            }
            const diff: u16 = word -% 0xD800;
            if (diff > 0x3FF) {
                return .{ .error_code = .surrogate, .count = pos };
            }
            const next_word = data[pos + 1];
            const diff2: u16 = next_word -% 0xDC00;
            if (diff2 > 0x3FF) {
                return .{ .error_code = .surrogate, .count = pos };
            }
            pos += 2;
        } else {
            pos += 1;
        }
    }
    return .{ .error_code = .success, .count = pos };
}

//
// scalar::utf16::utf8_length_from_utf16: 1, 2 or 3 bytes a unit, a surrogate counted as 2.
//
pub fn utf8_length_from_utf16(data: []const u16) usize {
    var counter: usize = 0;
    for (data) |word| {
        counter += 1;
        counter += @intFromBool(word > 0x7F);
        counter += @intFromBool((word > 0x7FF and word <= 0xD7FF) or (word >= 0xE000));
    }
    return counter;
}

//
// scalar::utf16::is_high_surrogate.
//
pub fn is_high_surrogate(c: u16) bool {
    return 0xd800 <= c and c <= 0xdbff;
}

//
// scalar::utf16::is_low_surrogate.
//
pub fn is_low_surrogate(c: u16) bool {
    return 0xdc00 <= c and c <= 0xdfff;
}

//
// scalar::utf16::utf8_length_from_utf16_with_replacement: the UTF-8 length with each
// unpaired surrogate counted as U+FFFD's three bytes, and SURROGATE when any surrogate,
// paired or not, was seen.
//
pub fn utf8_length_from_utf16_with_replacement(p: []const u16) Result {
    const len = p.len;
    var any_surrogates = false;
    var counter: usize = 0;
    var i: usize = 0;
    while (i < len) : (i += 1) {
        if (is_high_surrogate(p[i])) {
            any_surrogates = true;
            if (i + 1 < len and is_low_surrogate(p[i + 1])) {
                counter += 4;
                i += 1;
            } else {
                counter += 3;
            }
            continue;
        } else if (is_low_surrogate(p[i])) {
            any_surrogates = true;
            counter += 3;
            continue;
        }
        const word = p[i];
        counter += 1;
        counter += @intFromBool(word > 0x7F);
        counter += @intFromBool(word > 0x7FF);
    }
    return .{ .error_code = if (any_surrogates) .surrogate else .success, .count = counter };
}

//
// scalar::utf16::to_well_formed_utf16: copies the units with each unpaired surrogate
// replaced by U+FFFD. `output` may be `input`.
//
pub fn to_well_formed_utf16(input: []const u16, output: []u16) void {
    const len = input.len;
    assert(output.len >= len);
    const replacement: u16 = 0xfffd;
    var high_surrogate_prev = false;
    var i: usize = 0;
    while (i < len) : (i += 1) {
        const c = input[i];
        const high_surrogate = is_high_surrogate(c);
        const low_surrogate = is_low_surrogate(c);
        if (high_surrogate_prev and !low_surrogate) {
            output[i - 1] = replacement;
        }
        if (!high_surrogate_prev and low_surrogate) {
            output[i] = replacement;
        } else {
            output[i] = input[i];
        }
        high_surrogate_prev = high_surrogate;
    }
    if (high_surrogate_prev) {
        output[i - 1] = replacement;
    }
}

// ---------------------------------------------------------------------------------------
// src/scalar/latin1.h
// ---------------------------------------------------------------------------------------

//
// scalar::latin1::utf8_length_from_latin1: one byte each, and one more for each from 0x80.
//
pub fn utf8_length_from_latin1(c: []const u8) usize {
    var answer: usize = 0;
    for (c) |byte| {
        if ((byte >> 7) != 0) {
            answer += 1;
        }
    }
    return answer + c.len;
}

// ---------------------------------------------------------------------------------------
// src/scalar/latin1_to_utf8/latin1_to_utf8.h
// ---------------------------------------------------------------------------------------

//
// scalar::latin1_to_utf8::convert, which convert_latin1_to_utf8 runs: writes Latin-1
// bytes as UTF-8 and returns how many bytes it wrote.
//
pub fn latin1_to_utf8_convert(data: []const u8, utf8_output: []u8) usize {
    const len = data.len;
    var pos: usize = 0;
    var utf8_pos: usize = 0;
    while (pos < len) {
        if (pos + 16 <= len) {
            const v = load64(data, pos) | load64(data, pos + 8);
            if ((v & 0x8080808080808080) == 0) {
                const final_pos = pos + 16;
                while (pos < final_pos) {
                    utf8_output[utf8_pos] = data[pos];
                    utf8_pos += 1;
                    pos += 1;
                }
                continue;
            }
        }
        const byte = data[pos];
        if ((byte & 0x80) == 0) {
            utf8_output[utf8_pos] = byte;
            utf8_pos += 1;
            pos += 1;
        } else {
            utf8_output[utf8_pos] = (byte >> 6) | 0b11000000;
            utf8_output[utf8_pos + 1] = (byte & 0b111111) | 0b10000000;
            utf8_pos += 2;
            pos += 1;
        }
    }
    return utf8_pos;
}

//
// scalar::latin1_to_utf8::convert_safe: as convert, writing at most `utf8_output.len`
// bytes and stopping before a character that does not fit.
//
pub fn latin1_to_utf8_convert_safe(data: []const u8, utf8_output: []u8) usize {
    const len = data.len;
    const utf8_len = utf8_output.len;
    var pos: usize = 0;
    var skip_pos: usize = 0;
    var utf8_pos: usize = 0;
    while (pos < len and utf8_pos < utf8_len) {
        if (pos >= skip_pos and pos + 16 <= len and utf8_pos + 16 <= utf8_len) {
            const v = load64(data, pos) | load64(data, pos + 8);
            if ((v & 0x8080808080808080) == 0) {
                @memcpy(utf8_output[utf8_pos..][0..16], data[pos..][0..16]);
                utf8_pos += 16;
                pos += 16;
            } else {
                skip_pos = pos + 16;
            }
        } else {
            const byte = data[pos];
            if ((byte & 0x80) == 0) {
                utf8_output[utf8_pos] = byte;
                utf8_pos += 1;
                pos += 1;
            } else if (utf8_pos + 2 <= utf8_len) {
                utf8_output[utf8_pos] = (byte >> 6) | 0b11000000;
                utf8_output[utf8_pos + 1] = (byte & 0b111111) | 0b10000000;
                utf8_pos += 2;
                pos += 1;
            } else {
                break;
            }
        }
    }
    return utf8_pos;
}

//
// simdutf::convert_latin1_to_utf8_safe: converts in chunks that are sure to fit, through
// convert_latin1_to_utf8, while more than 16 bytes can be read that way, then the rest
// with scalar::latin1_to_utf8::convert_safe, and returns how many bytes it wrote.
//
pub fn convert_latin1_to_utf8_safe(given: []const u8, output: []u8) usize {
    var buf = given;
    var utf8_output = output;
    var written: usize = 0;
    while (true) {
        const read_len = @min(buf.len, utf8_output.len >> 1);
        if (read_len <= 16) {
            break;
        }
        const write_len = latin1_to_utf8_convert(buf[0..read_len], utf8_output);
        utf8_output = utf8_output[write_len..];
        written += write_len;
        buf = buf[read_len..];
    }
    written += latin1_to_utf8_convert_safe(buf, utf8_output);
    return written;
}

// ---------------------------------------------------------------------------------------
// src/scalar/utf8_to_latin1/utf8_to_latin1.h
// ---------------------------------------------------------------------------------------

//
// scalar::utf8_to_latin1::convert_with_errors, which convert_utf8_to_latin1_with_errors
// runs: writes UTF-8 as Latin-1, or gives the error where a character above U+FF or
// malformed UTF-8 is.
//
pub fn utf8_to_latin1_convert_with_errors(data: []const u8, latin_output: []u8) Result {
    const len = data.len;
    var pos: usize = 0;
    var out: usize = 0;
    while (pos < len) {
        if (pos + 16 <= len) {
            const v = load64(data, pos) | load64(data, pos + 8);
            if ((v & 0x8080808080808080) == 0) {
                const final_pos = pos + 16;
                while (pos < final_pos) {
                    latin_output[out] = data[pos];
                    out += 1;
                    pos += 1;
                }
                continue;
            }
        }
        const leading_byte = data[pos];
        if (leading_byte < 0b10000000) {
            latin_output[out] = leading_byte;
            out += 1;
            pos += 1;
        } else if ((leading_byte & 0b11100000) == 0b11000000) {
            if (pos + 1 >= len) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 1] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            const code_point = @as(u32, leading_byte & 0b00011111) << 6 | (data[pos + 1] & 0b00111111);
            if (code_point < 0x80) {
                return .{ .error_code = .overlong, .count = pos };
            }
            if (0xFF < code_point) {
                return .{ .error_code = .too_large, .count = pos };
            }
            latin_output[out] = @truncate(code_point);
            out += 1;
            pos += 2;
        } else if ((leading_byte & 0b11110000) == 0b11100000) {
            return .{ .error_code = .too_large, .count = pos };
        } else if ((leading_byte & 0b11111000) == 0b11110000) {
            return .{ .error_code = .too_large, .count = pos };
        } else {
            if ((leading_byte & 0b11000000) == 0b10000000) {
                return .{ .error_code = .too_long, .count = pos };
            }
            return .{ .error_code = .header_bits, .count = pos };
        }
    }
    return .{ .error_code = .success, .count = out };
}

// ---------------------------------------------------------------------------------------
// src/scalar/utf8_to_utf16/valid_utf8_to_utf16.h and utf8_to_utf16.h
// ---------------------------------------------------------------------------------------

//
// scalar::utf8_to_utf16::convert_valid, which convert_valid_utf8_to_utf16 runs: writes
// UTF-8 already known to be valid as UTF-16 and returns how many units it wrote, or 0 at
// a continuation byte where a character should start.
//
pub fn utf8_to_utf16_convert_valid(data: []const u8, utf16_output: []u16) usize {
    const len = data.len;
    var pos: usize = 0;
    var out: usize = 0;
    while (pos < len) {
        if (pos + 8 <= len) {
            const v = load64(data, pos);
            if ((v & 0x8080808080808080) == 0) {
                const final_pos = pos + 8;
                while (pos < final_pos) {
                    utf16_output[out] = data[pos];
                    out += 1;
                    pos += 1;
                }
                continue;
            }
        }
        const leading_byte = data[pos];
        if (leading_byte < 0b10000000) {
            utf16_output[out] = leading_byte;
            out += 1;
            pos += 1;
        } else if ((leading_byte & 0b11100000) == 0b11000000) {
            if (pos + 1 >= len) {
                break;
            }
            const code_point: u16 = @truncate((@as(u32, leading_byte & 0b00011111) << 6) | (data[pos + 1] & 0b00111111));
            utf16_output[out] = code_point;
            out += 1;
            pos += 2;
        } else if ((leading_byte & 0b11110000) == 0b11100000) {
            if (pos + 2 >= len) {
                break;
            }
            const code_point: u16 = @truncate((@as(u32, leading_byte & 0b00001111) << 12) |
                (@as(u32, data[pos + 1] & 0b00111111) << 6) | (data[pos + 2] & 0b00111111));
            utf16_output[out] = code_point;
            out += 1;
            pos += 3;
        } else if ((leading_byte & 0b11111000) == 0b11110000) {
            if (pos + 3 >= len) {
                break;
            }
            var code_point: u32 = (@as(u32, leading_byte & 0b00000111) << 18) |
                (@as(u32, data[pos + 1] & 0b00111111) << 12) |
                (@as(u32, data[pos + 2] & 0b00111111) << 6) | (data[pos + 3] & 0b00111111);
            code_point -%= 0x10000;
            const high_surrogate: u16 = @truncate(0xD800 +% (code_point >> 10));
            const low_surrogate: u16 = @truncate(0xDC00 +% (code_point & 0x3FF));
            utf16_output[out] = high_surrogate;
            utf16_output[out + 1] = low_surrogate;
            out += 2;
            pos += 4;
        } else {
            return 0;
        }
    }
    return out;
}

//
// scalar::utf8_to_utf16::convert_with_errors, which convert_utf8_to_utf16_with_errors runs:
// writes UTF-8 as UTF-16 and gives how many units it wrote, or the error and where it
// starts.
//
pub fn utf8_to_utf16_convert_with_errors(data: []const u8, utf16_output: []u16) Result {
    const len = data.len;
    var pos: usize = 0;
    var out: usize = 0;
    while (pos < len) {
        if (pos + 16 <= len) {
            const v = load64(data, pos) | load64(data, pos + 8);
            if ((v & 0x8080808080808080) == 0) {
                const final_pos = pos + 16;
                while (pos < final_pos) {
                    utf16_output[out] = data[pos];
                    out += 1;
                    pos += 1;
                }
                continue;
            }
        }
        const leading_byte = data[pos];
        if (leading_byte < 0b10000000) {
            utf16_output[out] = leading_byte;
            out += 1;
            pos += 1;
        } else if ((leading_byte & 0b11100000) == 0b11000000) {
            if (pos + 1 >= len) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 1] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            const code_point = @as(u32, leading_byte & 0b00011111) << 6 | (data[pos + 1] & 0b00111111);
            if (code_point < 0x80 or 0x7ff < code_point) {
                return .{ .error_code = .overlong, .count = pos };
            }
            utf16_output[out] = @truncate(code_point);
            out += 1;
            pos += 2;
        } else if ((leading_byte & 0b11110000) == 0b11100000) {
            if (pos + 2 >= len) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 1] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 2] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            const code_point = @as(u32, leading_byte & 0b00001111) << 12 |
                @as(u32, data[pos + 1] & 0b00111111) << 6 | (data[pos + 2] & 0b00111111);
            if ((code_point < 0x800) or (0xffff < code_point)) {
                return .{ .error_code = .overlong, .count = pos };
            }
            if (0xd7ff < code_point and code_point < 0xe000) {
                return .{ .error_code = .surrogate, .count = pos };
            }
            utf16_output[out] = @truncate(code_point);
            out += 1;
            pos += 3;
        } else if ((leading_byte & 0b11111000) == 0b11110000) {
            if (pos + 3 >= len) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 1] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 2] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            if ((data[pos + 3] & 0b11000000) != 0b10000000) {
                return .{ .error_code = .too_short, .count = pos };
            }
            var code_point = @as(u32, leading_byte & 0b00000111) << 18 |
                @as(u32, data[pos + 1] & 0b00111111) << 12 |
                @as(u32, data[pos + 2] & 0b00111111) << 6 | (data[pos + 3] & 0b00111111);
            if (code_point <= 0xffff) {
                return .{ .error_code = .overlong, .count = pos };
            }
            if (0x10ffff < code_point) {
                return .{ .error_code = .too_large, .count = pos };
            }
            code_point -= 0x10000;
            const high_surrogate: u16 = @truncate(0xD800 + (code_point >> 10));
            const low_surrogate: u16 = @truncate(0xDC00 + (code_point & 0x3FF));
            utf16_output[out] = high_surrogate;
            utf16_output[out + 1] = low_surrogate;
            out += 2;
            pos += 4;
        } else {
            if ((leading_byte & 0b11000000) == 0b10000000) {
                return .{ .error_code = .too_long, .count = pos };
            }
            return .{ .error_code = .header_bits, .count = pos };
        }
    }
    return .{ .error_code = .success, .count = out };
}

// ---------------------------------------------------------------------------------------
// src/scalar/utf16_to_utf8/utf16_to_utf8.h
// ---------------------------------------------------------------------------------------

//
// scalar::utf16_to_utf8::convert, which convert_utf16_to_utf8 runs: writes UTF-16 as
// UTF-8 and returns how many bytes it wrote, or 0 at an unpaired surrogate.
//
pub fn utf16_to_utf8_convert(data: []const u16, utf8_output: []u8) usize {
    const len = data.len;
    var pos: usize = 0;
    var out: usize = 0;
    while (pos < len) {
        if (pos + 4 <= len) {
            const v = @as(u64, data[pos]) | @as(u64, data[pos + 1]) << 16 |
                @as(u64, data[pos + 2]) << 32 | @as(u64, data[pos + 3]) << 48;
            if ((v & 0xFF80FF80FF80FF80) == 0) {
                const final_pos = pos + 4;
                while (pos < final_pos) {
                    utf8_output[out] = @truncate(data[pos]);
                    out += 1;
                    pos += 1;
                }
                continue;
            }
        }
        const word = data[pos];
        if ((word & 0xFF80) == 0) {
            utf8_output[out] = @truncate(word);
            out += 1;
            pos += 1;
        } else if ((word & 0xF800) == 0) {
            utf8_output[out] = @truncate((word >> 6) | 0b11000000);
            utf8_output[out + 1] = @truncate((word & 0b111111) | 0b10000000);
            out += 2;
            pos += 1;
        } else if ((word & 0xF800) != 0xD800) {
            utf8_output[out] = @truncate((word >> 12) | 0b11100000);
            utf8_output[out + 1] = @truncate(((word >> 6) & 0b111111) | 0b10000000);
            utf8_output[out + 2] = @truncate((word & 0b111111) | 0b10000000);
            out += 3;
            pos += 1;
        } else {
            if (pos + 1 >= len) {
                return 0;
            }
            const diff: u16 = word -% 0xD800;
            if (diff > 0x3FF) {
                return 0;
            }
            const next_word = data[pos + 1];
            const diff2: u16 = next_word -% 0xDC00;
            if (diff2 > 0x3FF) {
                return 0;
            }
            const value: u32 = (@as(u32, diff) << 10) + diff2 + 0x10000;
            utf8_output[out] = @truncate((value >> 18) | 0b11110000);
            utf8_output[out + 1] = @truncate(((value >> 12) & 0b111111) | 0b10000000);
            utf8_output[out + 2] = @truncate(((value >> 6) & 0b111111) | 0b10000000);
            utf8_output[out + 3] = @truncate((value & 0b111111) | 0b10000000);
            out += 4;
            pos += 2;
        }
    }
    return out;
}

// ---------------------------------------------------------------------------------------
// src/scalar/base64.h, and the base64 entry points of src/simdutf.cpp
// ---------------------------------------------------------------------------------------

//
// simdutf::base64_options, as the bits simdutf gives them.
//
pub const base64_default: u64 = 0;
pub const base64_url: u64 = 1;
pub const base64_reverse_padding: u64 = 2;
pub const base64_default_no_padding: u64 = base64_default | base64_reverse_padding;
pub const base64_url_with_padding: u64 = base64_url | base64_reverse_padding;
pub const base64_default_accept_garbage: u64 = 4;
pub const base64_url_accept_garbage: u64 = 5;
pub const base64_default_or_url: u64 = 8;
pub const base64_default_or_url_accept_garbage: u64 = 12;

//
// simdutf::last_chunk_handling_options.
//
pub const LastChunk = enum(u64) {
    loose = 0,
    strict = 1,
    stop_before_partial = 2,
    only_full_chunks = 3,
};

//
// is_partial: whether a partial last chunk is left undecoded.
//
pub fn is_partial(options: LastChunk) bool {
    return options == .stop_before_partial or options == .only_full_chunks;
}

const tables = @import("simdutf-base64-tables.zig");

//
// The to_base64 table the options pick, as each base64 function picks it.
//
fn to_base64_of(options: u64) *const [256]u8 {
    if ((options & base64_default_or_url) != 0) return &tables.to_base64_default_or_url_value;
    if ((options & base64_url) != 0) return &tables.to_base64_url_value;
    return &tables.to_base64_value;
}

//
// Whether the options accept garbage, as each base64 function computes ignore_garbage.
//
fn ignores_garbage(options: u64) bool {
    return options == base64_url_accept_garbage or options == base64_default_accept_garbage or
        options == base64_default_or_url_accept_garbage;
}

//
// scalar::base64::is_eight_byte: whether a character is one byte, so it can index the
// tables.
//
pub fn is_eight_byte(comptime Char: type, c: Char) bool {
    if (@sizeOf(Char) == 1) {
        return true;
    }
    return @as(u8, @truncate(c)) == c;
}

//
// scalar::base64::is_ignorable, which base64_ignorable runs: white space, or anything
// that is no base64 when the options accept garbage.
//
pub fn is_ignorable(comptime Char: type, c: Char, options: u64) bool {
    const to_base64 = to_base64_of(options);
    const ignore_garbage = ignores_garbage(options);
    const code = to_base64[@as(u8, @truncate(c))];
    if (is_eight_byte(Char, c) and code <= 63) {
        return false;
    }
    if (is_eight_byte(Char, c) and code == 64) {
        return true;
    }
    return ignore_garbage;
}

//
// scalar::base64::reduced_input.
//
pub const ReducedInput = struct {
    //
    // How many '=' end the input, 0, 1 or 2.
    //
    equalsigns: usize,

    //
    // Where the first '=' is, if any.
    //
    equallocation: usize,

    //
    // The input's length before its padding.
    //
    srclen: usize,

    //
    // The input's length with its padding and trailing white space.
    //
    full_input_length: usize,
};

//
// scalar::base64::find_end: drops trailing white space and up to two '=' with white space
// between them, or, accepting garbage, cuts the input at its first '='.
//
pub fn find_end(comptime Char: type, src: []const Char, options: u64) ReducedInput {
    const to_base64 = to_base64_of(options);
    const ignore_garbage = ignores_garbage(options);
    var srclen = src.len;
    var equalsigns: usize = 0;
    var full_input_length = srclen;
    while (!ignore_garbage and srclen > 0 and is_eight_byte(Char, src[srclen - 1]) and
        to_base64[@as(u8, @truncate(src[srclen - 1]))] == 64)
    {
        srclen -= 1;
    }
    var equallocation = srclen;
    if (ignore_garbage) {
        if (std.mem.indexOfScalar(Char, src[0..srclen], '=')) |found| {
            equallocation = found;
            equalsigns = 1;
            srclen = equallocation;
            full_input_length = equallocation + 1;
        }
        return .{ .equalsigns = equalsigns, .equallocation = equallocation, .srclen = srclen, .full_input_length = full_input_length };
    }
    if (!ignore_garbage and srclen > 0 and src[srclen - 1] == '=') {
        equallocation = srclen - 1;
        srclen -= 1;
        equalsigns = 1;
        while (srclen > 0 and is_eight_byte(Char, src[srclen - 1]) and
            to_base64[@as(u8, @truncate(src[srclen - 1]))] == 64)
        {
            srclen -= 1;
        }
        if (srclen > 0 and src[srclen - 1] == '=') {
            equallocation = srclen - 1;
            srclen -= 1;
            equalsigns = 2;
        }
    }
    return .{ .equalsigns = equalsigns, .equallocation = equallocation, .srclen = srclen, .full_input_length = full_input_length };
}

//
// scalar::base64::base64_tail_decode_impl: decodes base64 with its padding removed, four
// characters at a time through the d0 to d3 tables while they are all base64, then one
// group at a time with white space skipped, handling a last partial group as the
// last-chunk option says. With `check_capacity` it stops with OUTPUT_BUFFER_TOO_SMALL
// before writing past `dst`.
//
pub fn base64_tail_decode_impl(
    comptime check_capacity: bool,
    comptime Char: type,
    dst: []u8,
    src_all: []const Char,
    padding_characters: usize,
    options: u64,
    last_chunk_options: LastChunk,
) FullResult {
    const to_base64 = to_base64_of(options);
    const default_or_url = (options & base64_default_or_url) != 0;
    const url = (options & base64_url) != 0;
    const d0 = if (default_or_url) &tables.base64_default_or_url_d0 else if (url) &tables.base64_url_d0 else &tables.base64_default_d0;
    const d1 = if (default_or_url) &tables.base64_default_or_url_d1 else if (url) &tables.base64_url_d1 else &tables.base64_default_d1;
    const d2 = if (default_or_url) &tables.base64_default_or_url_d2 else if (url) &tables.base64_url_d2 else &tables.base64_default_d2;
    const d3 = if (default_or_url) &tables.base64_default_or_url_d3 else if (url) &tables.base64_url_d3 else &tables.base64_default_d3;
    const ignore_garbage = ignores_garbage(options);
    const srcend = src_all.len;
    var src: usize = 0;
    var out: usize = 0;
    var buffer: [4]u8 = undefined;
    while (true) {
        while (src + 4 <= srcend and is_eight_byte(Char, src_all[src]) and
            is_eight_byte(Char, src_all[src + 1]) and is_eight_byte(Char, src_all[src + 2]) and
            is_eight_byte(Char, src_all[src + 3]))
        {
            const x = d0[@as(u8, @truncate(src_all[src]))] | d1[@as(u8, @truncate(src_all[src + 1]))] |
                d2[@as(u8, @truncate(src_all[src + 2]))] | d3[@as(u8, @truncate(src_all[src + 3]))];
            if (x >= 0x01FFFFFF) break;
            if (check_capacity and dst.len - out < 3) {
                return .{ .error_code = .output_buffer_too_small, .input_count = src, .output_count = out };
            }
            // std::memcpy(dst, &x, 3) of a little-endian uint32_t.
            dst[out] = @truncate(x);
            dst[out + 1] = @truncate(x >> 8);
            dst[out + 2] = @truncate(x >> 16);
            out += 3;
            src += 4;
        }
        const srccur = src;
        var idx: usize = 0;
        // simdutf reads four characters at once here when built with clang and garbage is
        // accepted, which ends with the same characters kept as the loop below.
        if (ignore_garbage and src + 4 <= srcend) {
            const c0 = src_all[src];
            const c1 = src_all[src + 1];
            const c2 = src_all[src + 2];
            const c3 = src_all[src + 3];
            const code0 = to_base64[@as(u8, @truncate(c0))];
            const code1 = to_base64[@as(u8, @truncate(c1))];
            const code2 = to_base64[@as(u8, @truncate(c2))];
            const code3 = to_base64[@as(u8, @truncate(c3))];
            buffer[idx] = code0;
            idx += @intFromBool(is_eight_byte(Char, c0) and code0 <= 63);
            buffer[idx] = code1;
            idx += @intFromBool(is_eight_byte(Char, c1) and code1 <= 63);
            buffer[idx] = code2;
            idx += @intFromBool(is_eight_byte(Char, c2) and code2 <= 63);
            buffer[idx] = code3;
            idx += @intFromBool(is_eight_byte(Char, c3) and code3 <= 63);
            src += 4;
        }
        while (idx < 4 and src < srcend) {
            const c = src_all[src];
            const code = to_base64[@as(u8, @truncate(c))];
            buffer[idx] = code;
            if (is_eight_byte(Char, c) and code <= 63) {
                idx += 1;
            } else if (!ignore_garbage and (code > 64 or !is_eight_byte(Char, c))) {
                return .{ .error_code = .invalid_base64_character, .input_count = src, .output_count = out };
            }
            src += 1;
        }
        if (idx != 4) {
            assert(idx < 4);
            if (!ignore_garbage and (idx + padding_characters > 4)) {
                return .{ .error_code = .invalid_base64_character, .input_count = src, .output_count = out, .padding_error = true };
            }
            if (!ignore_garbage and last_chunk_options == .loose and (idx >= 2) and
                padding_characters > 0 and ((idx + padding_characters) & 3) != 0)
            {
                return .{ .error_code = .invalid_base64_character, .input_count = src, .output_count = out, .padding_error = true };
            } else if (!ignore_garbage and last_chunk_options == .strict and (idx >= 2) and
                ((idx + padding_characters) & 3) != 0)
            {
                return .{ .error_code = .base64_input_remainder, .input_count = src, .output_count = out, .padding_error = true };
            } else if ((last_chunk_options == .stop_before_partial and
                (padding_characters + idx < 4) and (idx != 0) and
                (idx >= 2 or padding_characters == 0)) or
                (last_chunk_options == .only_full_chunks and (idx >= 2 or padding_characters == 0)))
            {
                src = srccur;
                return .{ .error_code = .success, .input_count = src, .output_count = out };
            } else {
                if (idx == 2) {
                    var triple: u32 = (@as(u32, buffer[0]) << 3 * 6) + (@as(u32, buffer[1]) << 2 * 6);
                    if (!ignore_garbage and (last_chunk_options == .strict) and (triple & 0xffff) != 0) {
                        return .{ .error_code = .base64_extra_bits, .input_count = src, .output_count = out };
                    }
                    if (check_capacity and dst.len - out < 1) {
                        return .{ .error_code = .output_buffer_too_small, .input_count = srccur, .output_count = out };
                    }
                    triple = @byteSwap(triple);
                    triple >>= 8;
                    dst[out] = @truncate(triple);
                    out += 1;
                } else if (idx == 3) {
                    var triple: u32 = (@as(u32, buffer[0]) << 3 * 6) + (@as(u32, buffer[1]) << 2 * 6) +
                        (@as(u32, buffer[2]) << 1 * 6);
                    if (!ignore_garbage and (last_chunk_options == .strict) and (triple & 0xff) != 0) {
                        return .{ .error_code = .base64_extra_bits, .input_count = src, .output_count = out };
                    }
                    if (check_capacity and dst.len - out < 2) {
                        return .{ .error_code = .output_buffer_too_small, .input_count = srccur, .output_count = out };
                    }
                    triple = @byteSwap(triple);
                    triple >>= 8;
                    dst[out] = @truncate(triple);
                    dst[out + 1] = @truncate(triple >> 8);
                    out += 2;
                } else if (!ignore_garbage and idx == 1 and
                    (!is_partial(last_chunk_options) or (is_partial(last_chunk_options) and padding_characters > 0)))
                {
                    return .{ .error_code = .base64_input_remainder, .input_count = src, .output_count = out };
                } else if (!ignore_garbage and idx == 0 and padding_characters > 0) {
                    return .{ .error_code = .invalid_base64_character, .input_count = src, .output_count = out, .padding_error = true };
                }
                return .{ .error_code = .success, .input_count = src, .output_count = out };
            }
        }
        if (check_capacity and dst.len - out < 3) {
            return .{ .error_code = .output_buffer_too_small, .input_count = srccur, .output_count = out };
        }
        var triple: u32 = (@as(u32, buffer[0]) << 3 * 6) + (@as(u32, buffer[1]) << 2 * 6) +
            (@as(u32, buffer[2]) << 1 * 6) + (@as(u32, buffer[3]) << 0 * 6);
        triple = @byteSwap(triple);
        triple >>= 8;
        dst[out] = @truncate(triple);
        dst[out + 1] = @truncate(triple >> 8);
        dst[out + 2] = @truncate(triple >> 16);
        out += 3;
    }
}

//
// scalar::base64::patch_tail_result: adds what came before, points a padding error at the
// first '=', and on success counts the whole input as read unless a partial chunk was
// left.
//
pub fn patch_tail_result(given: FullResult, previous_input: usize, previous_output: usize, equallocation: usize, full_input_length: usize, last_chunk_options: LastChunk) FullResult {
    var r = given;
    r.input_count += previous_input;
    r.output_count += previous_output;
    if (r.padding_error) {
        r.input_count = equallocation;
    }
    if (r.error_code == .success) {
        if (!is_partial(last_chunk_options)) {
            r.input_count = full_input_length;
        } else if (r.output_count % 3 != 0) {
            r.input_count = full_input_length;
        }
    }
    return r;
}

//
// The end of base64_to_binary_details_impl and its _safe twin: with a partial last chunk
// left, moves the count read over white space to the end, or back to just after the last
// character that is not white space.
//
fn settle_partial_input(comptime Char: type, input: []const Char, r: *FullResult, full_input_length: usize, options: u64, last_chunk_options: LastChunk) void {
    if (is_partial(last_chunk_options) and r.error_code == .success and r.input_count < full_input_length) {
        while (r.input_count < full_input_length and is_ignorable(Char, input[r.input_count], options)) {
            r.input_count += 1;
        }
        if (r.input_count < full_input_length) {
            while (r.input_count > 0 and is_ignorable(Char, input[r.input_count - 1], options)) {
                r.input_count -= 1;
            }
        }
    }
}

//
// scalar::base64::base64_to_binary_details_impl, which the fallback kernel's
// base64_to_binary_details runs: decodes into an output known to be large enough.
//
pub fn base64_to_binary_details_impl(comptime Char: type, input: []const Char, output: []u8, options: u64, last_chunk_options: LastChunk) FullResult {
    const ignore_garbage = ignores_garbage(options);
    const ri = find_end(Char, input, options);
    const equallocation = ri.equallocation;
    const equalsigns = ri.equalsigns;
    const length = ri.srclen;
    const full_input_length = ri.full_input_length;
    if (length == 0) {
        if (!ignore_garbage and equalsigns > 0) {
            return .{ .error_code = .invalid_base64_character, .input_count = equallocation, .output_count = 0 };
        }
        return .{ .error_code = .success, .input_count = full_input_length, .output_count = 0 };
    }
    var r = base64_tail_decode_impl(false, Char, output, input[0..length], equalsigns, options, last_chunk_options);
    r = patch_tail_result(r, 0, 0, equallocation, full_input_length, last_chunk_options);
    if (!is_partial(last_chunk_options) and r.error_code == .success and equalsigns > 0 and !ignore_garbage) {
        if ((r.output_count % 3 == 0) or ((r.output_count % 3) + 1 + equalsigns != 4)) {
            return .{ .error_code = .invalid_base64_character, .input_count = equallocation, .output_count = r.output_count };
        }
    }
    settle_partial_input(Char, input, &r, full_input_length, options, last_chunk_options);
    return r;
}

//
// scalar::base64::base64_to_binary_details_safe_impl: as base64_to_binary_details_impl,
// never writing past `output`.
//
pub fn base64_to_binary_details_safe_impl(comptime Char: type, input: []const Char, output: []u8, options: u64, last_chunk_options: LastChunk) FullResult {
    const ignore_garbage = ignores_garbage(options);
    const ri = find_end(Char, input, options);
    const equallocation = ri.equallocation;
    const equalsigns = ri.equalsigns;
    const length = ri.srclen;
    const full_input_length = ri.full_input_length;
    if (length == 0) {
        if (!ignore_garbage and equalsigns > 0) {
            return .{ .error_code = .invalid_base64_character, .input_count = equallocation, .output_count = 0 };
        }
        return .{ .error_code = .success, .input_count = full_input_length, .output_count = 0 };
    }
    var r = base64_tail_decode_impl(true, Char, output, input[0..length], equalsigns, options, last_chunk_options);
    r = patch_tail_result(r, 0, 0, equallocation, full_input_length, last_chunk_options);
    if (!is_partial(last_chunk_options) and r.error_code == .success and equalsigns > 0 and !ignore_garbage) {
        if ((r.output_count % 3 == 0) or ((r.output_count % 3) + 1 + equalsigns != 4)) {
            return .{ .error_code = .invalid_base64_character, .input_count = equallocation, .output_count = r.output_count };
        }
    }
    settle_partial_input(Char, input, &r, full_input_length, options, last_chunk_options);
    return r;
}

//
// scalar::base64::base64_length_from_binary, which base64_length_from_binary runs: the
// length of the base64 of `length` bytes, padded to a multiple of four unless the options
// leave padding out.
//
pub fn base64_length_from_binary(length: usize, options: u64) usize {
    const use_padding = ((options & base64_url) == 0) != ((options & base64_reverse_padding) == base64_reverse_padding);
    if (!use_padding) {
        return length / 3 * 4 + (if ((length % 3) != 0) (length % 3) + 1 else 0);
    }
    return (length + 2) / 3 * 4;
}

//
// simdutf's slow_base64_to_binary_safe_impl: decodes once more from the start, up to the
// bad character, for decode_up_to_bad_char.
//
pub fn slow_base64_to_binary_safe_impl(comptime Char: type, input: []const Char, output: []u8, outlen: *usize, options: u64, last_chunk_options: LastChunk) Result {
    const ignore_garbage = (options & base64_default_accept_garbage) != 0;
    const ri = find_end(Char, input, options);
    const equallocation = ri.equallocation;
    const equalsigns = ri.equalsigns;
    const length = ri.srclen;
    const full_input_length = ri.full_input_length;
    if (length == 0) {
        outlen.* = 0;
        if (!ignore_garbage and equalsigns > 0) {
            return .{ .error_code = .invalid_base64_character, .count = equallocation };
        }
        return .{ .error_code = .success, .count = 0 };
    }
    var r = base64_tail_decode_impl(true, Char, output[0..outlen.*], input[0..length], equalsigns, options, last_chunk_options);
    r = patch_tail_result(r, 0, 0, equallocation, full_input_length, last_chunk_options);
    outlen.* = r.output_count;
    if (!is_partial(last_chunk_options) and r.error_code == .success and equalsigns > 0) {
        if ((outlen.* % 3 == 0) or ((outlen.* % 3) + 1 + equalsigns != 4)) {
            r.error_code = .invalid_base64_character;
        }
    }
    return .{ .error_code = r.error_code, .count = r.input_count };
}

//
// simdutf::base64_to_binary_safe (base64_to_binary_safe_impl): decodes into `output`,
// whose length `outlen` holds on entry and which it sets to how many bytes it wrote, first
// with the kernel's decoder on as much input as is sure to fit, then with the safe scalar
// decoder on the rest. The result's count is how many characters were read.
//
pub fn base64_to_binary_safe(comptime Char: type, input: []const Char, output: []u8, outlen: *usize, options: u64, last_chunk_options: LastChunk, decode_up_to_bad_char: bool) Result {
    const length = input.len;
    var remaining_input_length = length;
    var remaining_output_length = outlen.*;
    var input_position: usize = 0;
    var output_position: usize = 0;
    const safe_input = @min(remaining_input_length, base64_length_from_binary(remaining_output_length / 3 * 3, options));
    const done_with_partial = (safe_input == remaining_input_length);
    var r = base64_to_binary_details_impl(Char, input[input_position..][0..safe_input], output[output_position..], options, if (done_with_partial) last_chunk_options else .only_full_chunks);
    assert(r.input_count <= safe_input);
    assert(r.output_count <= remaining_output_length);
    input_position += r.input_count;
    output_position += r.output_count;
    remaining_input_length -= r.input_count;
    remaining_output_length -= r.output_count;
    if (r.error_code != .success) {
        if (decode_up_to_bad_char and r.error_code == .invalid_base64_character) {
            return slow_base64_to_binary_safe_impl(Char, input, output, outlen, options, last_chunk_options);
        }
        outlen.* = output_position;
        return .{ .error_code = r.error_code, .count = input_position };
    }
    if (done_with_partial) {
        outlen.* = output_position;
        return .{ .error_code = .success, .count = input_position };
    }
    r = base64_to_binary_details_safe_impl(Char, input[input_position..][0..remaining_input_length], output[output_position..][0..remaining_output_length], options, last_chunk_options);
    input_position += r.input_count;
    output_position += r.output_count;
    remaining_input_length -= r.input_count;
    remaining_output_length -= r.output_count;
    if (r.error_code != .success) {
        if (decode_up_to_bad_char and r.error_code == .invalid_base64_character) {
            return slow_base64_to_binary_safe_impl(Char, input, output, outlen, options, last_chunk_options);
        }
        outlen.* = output_position;
        return .{ .error_code = r.error_code, .count = input_position };
    }
    if (input_position < length) {
        while (input_position > 0 and is_ignorable(Char, input[input_position - 1], options)) {
            input_position -= 1;
        }
    }
    outlen.* = output_position;
    return .{ .error_code = .success, .count = input_position };
}

//
// scalar::base64::tail_encode_base64, which binary_to_base64 runs: writes the base64 of
// `src`, padded unless the options leave padding out, and returns how many characters it
// wrote.
//
pub fn binary_to_base64(src: []const u8, dst: []u8, options: u64) usize {
    const use_padding = ((options & base64_url) == 0) != ((options & base64_reverse_padding) == base64_reverse_padding);
    const url = (options & base64_url) != 0;
    const e0 = if (url) &tables.base64_url_e0 else &tables.base64_default_e0;
    const e1 = if (url) &tables.base64_url_e1 else &tables.base64_default_e1;
    const e2 = if (url) &tables.base64_url_e2 else &tables.base64_default_e2;
    const srclen = src.len;
    var out: usize = 0;
    var i: usize = 0;
    while (i + 2 < srclen) : (i += 3) {
        const t1 = src[i];
        const t2 = src[i + 1];
        const t3 = src[i + 2];
        dst[out] = e0[t1];
        dst[out + 1] = e1[((t1 & 0x03) << 4) | ((t2 >> 4) & 0x0F)];
        dst[out + 2] = e1[((t2 & 0x0F) << 2) | ((t3 >> 6) & 0x03)];
        dst[out + 3] = e2[t3];
        out += 4;
    }
    switch (srclen - i) {
        0 => {},
        1 => {
            const t1 = src[i];
            dst[out] = e0[t1];
            dst[out + 1] = e1[(t1 & 0x03) << 4];
            out += 2;
            if (use_padding) {
                dst[out] = '=';
                dst[out + 1] = '=';
                out += 2;
            }
        },
        else => {
            const t1 = src[i];
            const t2 = src[i + 1];
            dst[out] = e0[t1];
            dst[out + 1] = e1[((t1 & 0x03) << 4) | ((t2 >> 4) & 0x0F)];
            dst[out + 2] = e2[(t2 & 0x0F) << 2];
            out += 3;
            if (use_padding) {
                dst[out] = '=';
                out += 1;
            }
        },
    }
    return out;
}

//
// scalar::base64::maximal_binary_length_from_base64: the most bytes `input` decodes to,
// following the WHATWG forgiving-base64 decode: up to two '=' at the end are left off.
//
pub fn maximal_binary_length_from_base64(comptime Char: type, input: []const Char) usize {
    const length = input.len;
    var padding: usize = 0;
    if (length > 0) {
        if (input[length - 1] == '=') {
            padding += 1;
            if (length > 1 and input[length - 2] == '=') {
                padding += 1;
            }
        }
    }
    const actual_length = length - padding;
    if (actual_length % 4 <= 1) {
        return actual_length / 4 * 3;
    }
    return actual_length / 4 * 3 + (actual_length % 4) - 1;
}

//
// simdutf::base64_to_binary, which the fallback kernel runs as
// base64_to_binary_details_impl: decodes into an output known to be large enough, and
// gives the result's count as full_result's conversion to result gives it.
//
pub fn base64_to_binary(comptime Char: type, input: []const Char, output: []u8, options: u64, last_chunk_options: LastChunk) Result {
    return base64_to_binary_details_impl(Char, input, output, options, last_chunk_options).to_result();
}

//
// scalar::utf16_to_latin1::convert for little-endian UTF-16, which
// convert_utf16_to_latin1 runs: writes each unit's low byte and gives how many it wrote,
// or 0 when a unit is above 0xFF.
//
pub fn utf16_to_latin1_convert(data: []const u16, latin_output: []u8) usize {
    if (data.len == 0) return 0;
    var too_large: u16 = 0;
    for (data, 0..) |word, pos| {
        too_large |= word;
        latin_output[pos] = @truncate(word & 0xFF);
    }
    if ((too_large & 0xFF00) != 0) return 0;
    return data.len;
}

test {
    _ = @import("simdutf.test.zig");
}
