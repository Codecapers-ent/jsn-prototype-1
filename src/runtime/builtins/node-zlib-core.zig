//
// The compression algorithms node:zlib and the CompressionStream globals
// run, over byte slices alone: CRC-32, CRC-32C and Adler-32 checksums,
// deflate compression through the standard library, an inflate decoder
// written here so a preset dictionary works, the gzip and zlib wrappers
// around deflate, and zstd frames. Brotli is in node-brotli-core.zig and
// the ZIP archive format in node-zip-core.zig. This file imports only the
// standard library, so its tests run without the runtime. docs/zlib.md
// explains the module built on it.
//

const std = @import("std");

const assert = std.debug.assert;

//
// The error a decompression gives for data that is not a well-formed
// stream, or that ends before the stream does.
//
pub const Error = error{
    InvalidData,
    TrailingJunk,
    OutputTooLarge,
    DictionaryMismatch,
};

//
// Returns the CRC-32 (IEEE) checksum of `data` continued from `initial`,
// as zlib.crc32 gives it.
//
pub fn crc32(data: []const u8, initial: u32) u32 {
    var hasher = std.hash.Crc32.init();
    hasher.crc = ~initial;
    hasher.update(data);
    const made = hasher.final();
    assert(data.len > 0 or made == initial);
    return made;
}

//
// Returns the CRC-32C (Castagnoli) checksum of `data` continued from
// `initial`, as zlib.crc32c gives it.
//
pub fn crc32c(data: []const u8, initial: u32) u32 {
    var hasher = std.hash.crc.Crc32Iscsi.init();
    hasher.crc = ~initial;
    hasher.update(data);
    const made = hasher.final();
    assert(data.len > 0 or made == initial);
    return made;
}

//
// Returns the Adler-32 checksum of `data` continued from `initial`, the
// checksum the zlib wrapper carries.
//
pub fn adler32(data: []const u8, initial: u32) u32 {
    const modulus: u32 = 65521;
    var low: u32 = initial & 0xffff;
    var high: u32 = (initial >> 16) & 0xffff;
    assert(low < modulus or data.len == 0);
    var rest = data;
    while (rest.len > 0) {
        const take = @min(rest.len, 5552);
        for (rest[0..take]) |byte| {
            low += byte;
            high += low;
        }
        low %= modulus;
        high %= modulus;
        rest = rest[take..];
    }
    const made = (high << 16) | low;
    assert(made <= 0xfffe_fffe or data.len == 0);
    return made;
}

//
// The wrapper a deflate stream carries: none for raw deflate, the zlib
// header and Adler-32 footer, or the gzip header and CRC-32 footer.
//
pub const Wrapper = enum {
    raw,
    zlib,
    gzip,
};

//
// The options a deflate compression takes: the level from 0 (stored) to
// 9, the window size in bits from 8 to 15, the strategy, and a preset
// dictionary. A dictionary makes the output stored blocks under a zlib
// header naming the dictionary, since the standard library compressor
// cannot match against one; the data still decompresses with the
// dictionary, at stored size.
//
pub const DeflateOptions = struct {
    level: i32 = -1,
    window_bits: u32 = 15,
    strategy: u32 = 0,
    dictionary: []const u8 = &.{},
};

//
// Compresses `data` as a deflate stream in `wrapper`, at the level
// `options` names, and returns the bytes in a slice the caller frees.
//
pub fn deflate(
    allocator: std.mem.Allocator,
    data: []const u8,
    wrapper: Wrapper,
    options: DeflateOptions,
) (Error || std.mem.Allocator.Error)![]u8 {
    assert(options.level >= -1 and options.level <= 9);
    assert(options.window_bits >= 8 and options.window_bits <= 15);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try write_deflate_header(allocator, &out, wrapper, options);
    if (options.level == 0 or options.dictionary.len > 0) {
        try write_stored_blocks(allocator, &out, data);
    } else {
        try write_compressed_blocks(allocator, &out, data, options);
    }
    try write_deflate_footer(allocator, &out, wrapper, data);
    const made = try out.toOwnedSlice(allocator);
    assert(made.len >= wrapper_size(wrapper));
    return made;
}

//
// Returns the byte count the header and footer of `wrapper` take at
// least.
//
pub fn wrapper_size(wrapper: Wrapper) usize {
    assert(@intFromEnum(wrapper) <= 2);
    if (wrapper == .gzip) {
        return 18;
    }
    if (wrapper == .zlib) {
        return 6;
    }
    return 0;
}

//
// Writes the header of `wrapper` to `out`: the gzip identification with
// no name, comment or extra field, or the zlib compression info and
// flags with the dictionary identifier when a dictionary is given.
//
pub fn write_deflate_header(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    wrapper: Wrapper,
    options: DeflateOptions,
) std.mem.Allocator.Error!void {
    assert(options.window_bits >= 8 and options.window_bits <= 15);
    if (wrapper == .gzip) {
        const header = [_]u8{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3 };
        try out.appendSlice(allocator, &header);
        assert(out.items.len >= header.len);
        return;
    }
    if (wrapper == .raw) {
        return;
    }
    const info: u32 = options.window_bits - 8;
    const first: u8 = @intCast((info << 4) | 8);
    var flags: u32 = 0x9c;
    if (options.level == 0 or options.level == 1) {
        flags = 0x01;
    }
    if (options.level == 9) {
        flags = 0xda;
    }
    if (options.dictionary.len > 0) {
        flags |= 0x20;
    }
    flags &= 0xe0;
    const check: u32 = (31 - (((@as(u32, first) << 8) | flags) % 31)) % 31;
    flags |= check;
    try out.append(allocator, first);
    try out.append(allocator, @intCast(flags));
    if (options.dictionary.len > 0) {
        const identifier = adler32(options.dictionary, 1);
        var bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &bytes, identifier, .big);
        try out.appendSlice(allocator, &bytes);
    }
    assert(out.items.len >= 2);
}

//
// Writes the footer of `wrapper` to `out`: the Adler-32 of `data` for
// zlib, or its CRC-32 and length for gzip.
//
pub fn write_deflate_footer(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    wrapper: Wrapper,
    data: []const u8,
) std.mem.Allocator.Error!void {
    assert(out.items.len > 0 or wrapper == .raw);
    if (wrapper == .zlib) {
        var bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &bytes, adler32(data, 1), .big);
        try out.appendSlice(allocator, &bytes);
        return;
    }
    if (wrapper == .gzip) {
        var bytes: [8]u8 = undefined;
        std.mem.writeInt(u32, bytes[0..4], crc32(data, 0), .little);
        const length: u32 = @truncate(data.len);
        std.mem.writeInt(u32, bytes[4..8], length, .little);
        try out.appendSlice(allocator, &bytes);
        return;
    }
    assert(wrapper == .raw);
}

//
// Writes `data` to `out` as stored deflate blocks of at most 65535
// bytes, the last one marked final.
//
pub fn write_stored_blocks(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    data: []const u8,
) std.mem.Allocator.Error!void {
    assert(data.len <= 0x7fff_ffff);
    var rest = data;
    while (true) {
        const take = @min(rest.len, 65535);
        const is_final = take == rest.len;
        var header: u8 = 0;
        if (is_final) {
            header = 1;
        }
        try out.append(allocator, header);
        var lengths: [4]u8 = undefined;
        const length: u16 = @intCast(take);
        std.mem.writeInt(u16, lengths[0..2], length, .little);
        std.mem.writeInt(u16, lengths[2..4], ~length, .little);
        try out.appendSlice(allocator, &lengths);
        try out.appendSlice(allocator, rest[0..take]);
        rest = rest[take..];
        if (is_final) {
            break;
        }
    }
    assert(out.items.len >= 5);
}

//
// Writes `data` to `out` as compressed deflate blocks through the
// standard library compressor at the level `options` names. The window
// is the full 32 KiB whatever windowBits asked for, which every decoder
// that accepts the stream accepts; the strategy narrows the match
// search for the filtered, Huffman-only and run-length strategies.
//
pub fn write_compressed_blocks(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    data: []const u8,
    options: DeflateOptions,
) (Error || std.mem.Allocator.Error)!void {
    assert(options.level != 0);
    assert(options.dictionary.len == 0);
    const buffer = try allocator.alloc(u8, std.compress.flate.max_window_len);
    defer allocator.free(buffer);
    @memset(buffer, 0);
    var sink = std.Io.Writer.Allocating.fromArrayList(allocator, out);
    defer out.* = sink.toArrayList();
    sink.ensureUnusedCapacity(64) catch return error.OutOfMemory;
    var level_options = level_options_of(options.level);
    if (options.strategy == 2 or options.strategy == 3) {
        level_options.chain = 1;
        level_options.lazy = 0;
        level_options.good = 3;
        level_options.nice = 3;
    }
    var compressor = std.compress.flate.Compress.init(
        &sink.writer,
        buffer,
        .raw,
        level_options,
    ) catch return error.InvalidData;
    compressor.writer.writeAll(data) catch return error.InvalidData;
    compressor.finish() catch return error.InvalidData;
    sink.writer.flush() catch return error.InvalidData;
    assert(out.items.len > 0 or sink.writer.end > 0);
}

//
// Returns the standard library compressor options for a zlib level from
// -1 (the default, 6) to 9.
//
pub fn level_options_of(level: i32) std.compress.flate.Compress.Options {
    assert(level >= -1 and level <= 9);
    const Compress = std.compress.flate.Compress;
    if (level <= 1) {
        return Compress.Options.level_1;
    }
    if (level == 2) {
        return Compress.Options.level_2;
    }
    if (level == 3) {
        return Compress.Options.level_3;
    }
    if (level == 4) {
        return Compress.Options.level_4;
    }
    if (level == 5) {
        return Compress.Options.level_5;
    }
    if (level == 6 or level == -1) {
        return Compress.Options.level_6;
    }
    if (level == 7) {
        return Compress.Options.level_7;
    }
    if (level == 8) {
        return Compress.Options.level_8;
    }
    assert(level == 9);
    return Compress.Options.level_9;
}

//
// A bit reader over a deflate stream, least significant bit first, as
// RFC 1951 packs its fields. Huffman codes are packed most significant
// bit first within that order, which read_huffman_code handles by
// building the code one bit at a time.
//
pub const BitReader = struct {
    bytes: []const u8,
    position: usize = 0,
    bit_buffer: u32 = 0,
    bit_count: u32 = 0,

    //
    // Reads `count` bits as an unsigned value, or gives InvalidData when
    // the stream ends first.
    //
    pub fn read_bits(reader: *BitReader, count: u32) Error!u32 {
        assert(count <= 16);
        while (reader.bit_count < count) {
            if (reader.position >= reader.bytes.len) {
                return error.InvalidData;
            }
            const byte: u32 = reader.bytes[reader.position];
            reader.position += 1;
            reader.bit_buffer |= byte << @intCast(reader.bit_count);
            reader.bit_count += 8;
        }
        const mask: u32 = (@as(u32, 1) << @intCast(count)) - 1;
        const made = reader.bit_buffer & mask;
        reader.bit_buffer >>= @intCast(count);
        reader.bit_count -= count;
        assert(made <= mask);
        return made;
    }

    //
    // Drops bits to the next byte boundary, as a stored block needs.
    //
    pub fn align_to_byte(reader: *BitReader) void {
        assert(reader.bit_count < 32);
        const drop = reader.bit_count % 8;
        reader.bit_buffer >>= @intCast(drop);
        reader.bit_count -= drop;
        assert(reader.bit_count % 8 == 0);
    }

    //
    // Returns the byte position the reader has consumed to, counting a
    // partly read byte as consumed.
    //
    pub fn consumed(reader: *const BitReader) usize {
        assert(reader.position <= reader.bytes.len);
        const held_bytes = reader.bit_count / 8;
        assert(held_bytes <= reader.position);
        return reader.position - held_bytes;
    }
};

//
// A canonical Huffman decoder over code lengths: counts per length and
// the symbols sorted by code, decoded one bit at a time.
//
pub const Huffman = struct {
    counts: [16]u16 = [_]u16{0} ** 16,
    symbols: [288]u16 = [_]u16{0} ** 288,
    symbol_count: usize = 0,

    //
    // Builds a decoder from the code length of each symbol, refusing an
    // over-subscribed set and an incomplete set with more than one code,
    // as inflate does. One code of length one and no codes at all are
    // allowed, for the distance alphabet of a block with one distance.
    //
    pub fn build(lengths: []const u8) Error!Huffman {
        assert(lengths.len <= 288);
        var made = Huffman{};
        for (lengths) |length| {
            assert(length <= 15);
            made.counts[length] += 1;
        }
        if (made.counts[0] == lengths.len) {
            return made;
        }
        var left: i32 = 1;
        var length: usize = 1;
        while (length <= 15) : (length += 1) {
            left <<= 1;
            left -= made.counts[length];
            if (left < 0) {
                return error.InvalidData;
            }
        }
        if (left > 0) {
            const total = lengths.len - made.counts[0];
            if (total != 1) {
                return error.InvalidData;
            }
        }
        var offsets = [_]u16{0} ** 16;
        length = 1;
        while (length < 15) : (length += 1) {
            offsets[length + 1] = offsets[length] + made.counts[length];
        }
        for (lengths, 0..) |code_length, symbol| {
            if (code_length != 0) {
                made.symbols[offsets[code_length]] = @intCast(symbol);
                offsets[code_length] += 1;
                made.symbol_count += 1;
            }
        }
        assert(made.symbol_count == lengths.len - made.counts[0]);
        return made;
    }

    //
    // Decodes one symbol from `reader`.
    //
    pub fn decode(huffman: *const Huffman, reader: *BitReader) Error!u16 {
        assert(huffman.symbol_count > 0);
        var code: i32 = 0;
        var first: i32 = 0;
        var index: i32 = 0;
        var length: usize = 1;
        while (length <= 15) : (length += 1) {
            code |= @intCast(try reader.read_bits(1));
            const count: i32 = huffman.counts[length];
            if (code - first < count) {
                const at: usize = @intCast(index + (code - first));
                assert(at < huffman.symbol_count);
                return huffman.symbols[at];
            }
            index += count;
            first = (first + count) << 1;
            code <<= 1;
        }
        return error.InvalidData;
    }
};

//
// The base lengths and extra bits of the length codes 257 to 285.
//
pub const length_bases = [_]u16{
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
};

//
// The extra bit counts of the length codes 257 to 285.
//
pub const length_extra = [_]u32{
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
};

//
// The base distances and extra bits of the distance codes 0 to 29.
//
pub const distance_bases = [_]u16{
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
    8193, 12289, 16385, 24577,
};

//
// The extra bit counts of the distance codes 0 to 29.
//
pub const distance_extra = [_]u32{
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
};

//
// The order the code length code lengths arrive in a dynamic block
// header.
//
pub const code_length_order = [_]usize{
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
};

//
// What an inflate of one stream gives: the bytes, in a list the caller
// frees, and the count of input bytes the stream consumed, so a caller
// can read a following gzip member or refuse trailing bytes.
//
pub const Inflated = struct {
    bytes: std.ArrayList(u8),
    consumed: usize,
};

//
// Inflates the raw deflate stream at the start of `input`, with
// `dictionary` as the history before the first output byte, and refuses
// output over `max_output` when it is given.
//
pub fn inflate_raw(
    allocator: std.mem.Allocator,
    input: []const u8,
    dictionary: []const u8,
    max_output: ?usize,
) (Error || std.mem.Allocator.Error)!Inflated {
    assert(input.len <= 0x7fff_ffff);
    var reader = BitReader{ .bytes = input };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    if (dictionary.len > 0) {
        const take = @min(dictionary.len, 32768);
        try out.appendSlice(allocator, dictionary[dictionary.len - take ..]);
    }
    const history = out.items.len;
    while (true) {
        const is_final = try reader.read_bits(1);
        const block_type = try reader.read_bits(2);
        if (block_type == 0) {
            try inflate_stored_block(allocator, &reader, &out, max_output, history);
        } else if (block_type == 1) {
            const tables = try fixed_tables();
            try inflate_compressed_block(
                allocator,
                &reader,
                &out,
                &tables.literal,
                &tables.distance,
                max_output,
                history,
            );
        } else if (block_type == 2) {
            const tables = try dynamic_tables(&reader);
            try inflate_compressed_block(
                allocator,
                &reader,
                &out,
                &tables.literal,
                &tables.distance,
                max_output,
                history,
            );
        } else {
            return error.InvalidData;
        }
        if (is_final == 1) {
            break;
        }
    }
    reader.align_to_byte();
    const consumed = reader.consumed();
    assert(consumed <= input.len);
    if (history > 0) {
        const kept = out.items.len - history;
        std.mem.copyForwards(u8, out.items[0..kept], out.items[history..]);
        out.items.len = kept;
    }
    return .{ .bytes = out, .consumed = consumed };
}

//
// The literal and distance decoders of one compressed block.
//
pub const Tables = struct {
    literal: Huffman,
    distance: Huffman,
};

//
// Returns the fixed Huffman tables of RFC 1951.
//
pub fn fixed_tables() Error!Tables {
    var literal_lengths = [_]u8{0} ** 288;
    for (0..144) |index| {
        literal_lengths[index] = 8;
    }
    for (144..256) |index| {
        literal_lengths[index] = 9;
    }
    for (256..280) |index| {
        literal_lengths[index] = 7;
    }
    for (280..288) |index| {
        literal_lengths[index] = 8;
    }
    const distance_lengths = [_]u8{5} ** 32;
    const made = Tables{
        .literal = try Huffman.build(&literal_lengths),
        .distance = try Huffman.build(&distance_lengths),
    };
    assert(made.literal.symbol_count == 288);
    assert(made.distance.symbol_count == 32);
    return made;
}

//
// Reads a dynamic block header from `reader` and returns its tables.
//
pub fn dynamic_tables(reader: *BitReader) Error!Tables {
    assert(reader.position <= reader.bytes.len);
    const literal_count = (try reader.read_bits(5)) + 257;
    const distance_count = (try reader.read_bits(5)) + 1;
    const code_count = (try reader.read_bits(4)) + 4;
    assert(literal_count <= 288);
    assert(distance_count <= 32);
    var code_lengths = [_]u8{0} ** 19;
    for (0..code_count) |index| {
        code_lengths[code_length_order[index]] = @intCast(try reader.read_bits(3));
    }
    const code_table = try Huffman.build(&code_lengths);
    if (code_table.symbol_count == 0) {
        return error.InvalidData;
    }
    var lengths = [_]u8{0} ** (288 + 32);
    const total = literal_count + distance_count;
    var index: usize = 0;
    while (index < total) {
        const symbol = try code_table.decode(reader);
        if (symbol < 16) {
            lengths[index] = @intCast(symbol);
            index += 1;
        } else if (symbol == 16) {
            if (index == 0) {
                return error.InvalidData;
            }
            const repeat = (try reader.read_bits(2)) + 3;
            if (index + repeat > total) {
                return error.InvalidData;
            }
            const held = lengths[index - 1];
            for (0..repeat) |_| {
                lengths[index] = held;
                index += 1;
            }
        } else if (symbol == 17) {
            const repeat = (try reader.read_bits(3)) + 3;
            if (index + repeat > total) {
                return error.InvalidData;
            }
            index += repeat;
        } else {
            assert(symbol == 18);
            const repeat = (try reader.read_bits(7)) + 11;
            if (index + repeat > total) {
                return error.InvalidData;
            }
            index += repeat;
        }
    }
    if (lengths[256] == 0) {
        return error.InvalidData;
    }
    const made = Tables{
        .literal = try Huffman.build(lengths[0..literal_count]),
        .distance = try Huffman.build(lengths[literal_count..total]),
    };
    assert(made.literal.symbol_count > 0);
    return made;
}

//
// Inflates one stored block: aligns to a byte, checks the length pair,
// and copies the bytes.
//
pub fn inflate_stored_block(
    allocator: std.mem.Allocator,
    reader: *BitReader,
    out: *std.ArrayList(u8),
    max_output: ?usize,
    history: usize,
) (Error || std.mem.Allocator.Error)!void {
    assert(history <= out.items.len);
    reader.align_to_byte();
    const start = reader.consumed();
    if (start + 4 > reader.bytes.len) {
        return error.InvalidData;
    }
    const length = std.mem.readInt(u16, reader.bytes[start..][0..2], .little);
    const inverse = std.mem.readInt(u16, reader.bytes[start + 2 ..][0..2], .little);
    if (length != ~inverse) {
        return error.InvalidData;
    }
    if (start + 4 + length > reader.bytes.len) {
        return error.InvalidData;
    }
    try check_output_limit(out.items.len - history + length, max_output);
    try out.appendSlice(allocator, reader.bytes[start + 4 .. start + 4 + length]);
    reader.position = start + 4 + length;
    reader.bit_buffer = 0;
    reader.bit_count = 0;
    assert(reader.consumed() == start + 4 + length);
}

//
// Inflates one compressed block with the given tables until the end of
// block symbol, copying matches from the output history, which begins
// with the dictionary bytes when one was given.
//
pub fn inflate_compressed_block(
    allocator: std.mem.Allocator,
    reader: *BitReader,
    out: *std.ArrayList(u8),
    literal: *const Huffman,
    distance: *const Huffman,
    max_output: ?usize,
    history: usize,
) (Error || std.mem.Allocator.Error)!void {
    assert(history <= out.items.len);
    assert(literal.symbol_count > 0);
    while (true) {
        const symbol = try literal.decode(reader);
        if (symbol < 256) {
            try check_output_limit(out.items.len - history + 1, max_output);
            try out.append(allocator, @intCast(symbol));
        } else if (symbol == 256) {
            return;
        } else {
            if (symbol > 285) {
                return error.InvalidData;
            }
            const length_index = symbol - 257;
            var length: usize = length_bases[length_index];
            if (length_extra[length_index] > 0) {
                length += try reader.read_bits(length_extra[length_index]);
            }
            if (distance.symbol_count == 0) {
                return error.InvalidData;
            }
            const distance_symbol = try distance.decode(reader);
            if (distance_symbol > 29) {
                return error.InvalidData;
            }
            var back: usize = distance_bases[distance_symbol];
            if (distance_extra[distance_symbol] > 0) {
                back += try reader.read_bits(distance_extra[distance_symbol]);
            }
            if (back > out.items.len) {
                return error.InvalidData;
            }
            try check_output_limit(out.items.len - history + length, max_output);
            var copied: usize = 0;
            while (copied < length) : (copied += 1) {
                const byte = out.items[out.items.len - back];
                try out.append(allocator, byte);
            }
        }
    }
}

//
// Refuses an output size over `max_output` when one is given, as the
// maxOutputLength option needs.
//
pub fn check_output_limit(size: usize, max_output: ?usize) Error!void {
    assert(size <= 0x7fff_ffff_ffff);
    if (max_output) |limit| {
        if (size > limit) {
            return error.OutputTooLarge;
        }
    }
}

//
// Inflates a stream in `wrapper`, checking its header and footer, with
// `dictionary` for a zlib stream that names one. A gzip input may hold
// several members, whose outputs join, as gunzip gives. Trailing bytes
// after a zlib or raw stream are refused; after gzip members they are
// refused too unless they are zero padding.
//
pub fn inflate(
    allocator: std.mem.Allocator,
    input: []const u8,
    wrapper: Wrapper,
    dictionary: []const u8,
    max_output: ?usize,
) (Error || std.mem.Allocator.Error)![]u8 {
    return inflate_trailing(allocator, input, wrapper, dictionary, max_output, false);
}

//
// Inflates as inflate does, refusing trailing bytes after the stream
// with TrailingJunk when `reject_garbage` is set, as node's
// rejectGarbageAfterEnd does. Without it trailing bytes after a zlib
// or raw stream are ignored, and after gzip members they are refused
// as invalid data unless they are zero padding.
//
pub fn inflate_trailing(
    allocator: std.mem.Allocator,
    input: []const u8,
    wrapper: Wrapper,
    dictionary: []const u8,
    max_output: ?usize,
    reject_garbage: bool,
) (Error || std.mem.Allocator.Error)![]u8 {
    assert(input.len <= 0x7fff_ffff);
    if (wrapper == .raw) {
        var made = try inflate_raw(allocator, input, dictionary, max_output);
        errdefer made.bytes.deinit(allocator);
        if (made.consumed != input.len and reject_garbage) {
            return error.TrailingJunk;
        }
        return made.bytes.toOwnedSlice(allocator);
    }
    if (wrapper == .zlib) {
        return inflate_zlib(allocator, input, dictionary, max_output, reject_garbage);
    }
    assert(wrapper == .gzip);
    return inflate_gzip(allocator, input, max_output, reject_garbage);
}

//
// Inflates a zlib-wrapped stream: the two header bytes, the dictionary
// identifier when the header names one, and the Adler-32 footer.
//
pub fn inflate_zlib(
    allocator: std.mem.Allocator,
    input: []const u8,
    dictionary: []const u8,
    max_output: ?usize,
    reject_garbage: bool,
) (Error || std.mem.Allocator.Error)![]u8 {
    assert(input.len <= 0x7fff_ffff);
    if (input.len < 2) {
        return error.InvalidData;
    }
    const first: u32 = input[0];
    const second: u32 = input[1];
    if ((first & 0x0f) != 8) {
        return error.InvalidData;
    }
    if ((first >> 4) > 7) {
        return error.InvalidData;
    }
    if (((first << 8) | second) % 31 != 0) {
        return error.InvalidData;
    }
    var start: usize = 2;
    if ((second & 0x20) != 0) {
        if (input.len < 6) {
            return error.InvalidData;
        }
        const wanted = std.mem.readInt(u32, input[2..6], .big);
        if (dictionary.len == 0) {
            return error.DictionaryMismatch;
        }
        if (adler32(dictionary, 1) != wanted) {
            return error.DictionaryMismatch;
        }
        start = 6;
    }
    var made = try inflate_raw(allocator, input[start..], dictionary, max_output);
    errdefer made.bytes.deinit(allocator);
    const footer = start + made.consumed;
    if (footer + 4 > input.len) {
        return error.InvalidData;
    }
    if (footer + 4 != input.len and reject_garbage) {
        return error.TrailingJunk;
    }
    const wanted = std.mem.readInt(u32, input[footer..][0..4], .big);
    if (adler32(made.bytes.items, 1) != wanted) {
        return error.InvalidData;
    }
    assert(made.bytes.items.len <= max_output orelse made.bytes.items.len);
    return made.bytes.toOwnedSlice(allocator);
}

//
// Inflates a gzip input of one or more members, checking each header,
// CRC-32 and length footer.
//
pub fn inflate_gzip(
    allocator: std.mem.Allocator,
    input: []const u8,
    max_output: ?usize,
    reject_garbage: bool,
) (Error || std.mem.Allocator.Error)![]u8 {
    assert(input.len <= 0x7fff_ffff);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var rest = input;
    var members: usize = 0;
    while (rest.len > 0) {
        if (rest.len < 18) {
            if (members > 0 and all_zero(rest)) {
                break;
            }
            if (members > 0 and reject_garbage) {
                return error.TrailingJunk;
            }
            return error.InvalidData;
        }
        const header = gzip_header_length(rest) catch |failure| {
            if (members > 0 and reject_garbage) {
                return error.TrailingJunk;
            }
            return failure;
        };
        var remaining: ?usize = null;
        if (max_output) |limit| {
            if (out.items.len > limit) {
                return error.OutputTooLarge;
            }
            remaining = limit - out.items.len;
        }
        var made = try inflate_raw(allocator, rest[header..], &.{}, remaining);
        defer made.bytes.deinit(allocator);
        const footer = header + made.consumed;
        if (footer + 8 > rest.len) {
            return error.InvalidData;
        }
        const wanted_crc = std.mem.readInt(u32, rest[footer..][0..4], .little);
        const wanted_length = std.mem.readInt(u32, rest[footer + 4 ..][0..4], .little);
        if (crc32(made.bytes.items, 0) != wanted_crc) {
            return error.InvalidData;
        }
        const length: u32 = @truncate(made.bytes.items.len);
        if (length != wanted_length) {
            return error.InvalidData;
        }
        try out.appendSlice(allocator, made.bytes.items);
        rest = rest[footer + 8 ..];
        members += 1;
    }
    if (members == 0) {
        return error.InvalidData;
    }
    assert(out.items.len <= max_output orelse out.items.len);
    return out.toOwnedSlice(allocator);
}

//
// Returns whether every byte of `bytes` is zero, the padding some gzip
// writers leave after the last member.
//
pub fn all_zero(bytes: []const u8) bool {
    assert(bytes.len <= 0x7fff_ffff);
    for (bytes) |byte| {
        if (byte != 0) {
            return false;
        }
    }
    return true;
}

//
// Returns the header length of the gzip member at the start of `input`,
// skipping the extra field, name and comment its flags name, and
// checking the header CRC when present.
//
pub fn gzip_header_length(input: []const u8) Error!usize {
    assert(input.len >= 10);
    if (input[0] != 0x1f or input[1] != 0x8b or input[2] != 8) {
        return error.InvalidData;
    }
    const flags = input[3];
    if ((flags & 0xe0) != 0) {
        return error.InvalidData;
    }
    var position: usize = 10;
    if ((flags & 0x04) != 0) {
        if (position + 2 > input.len) {
            return error.InvalidData;
        }
        const extra = std.mem.readInt(u16, input[position..][0..2], .little);
        position += 2 + extra;
        if (position > input.len) {
            return error.InvalidData;
        }
    }
    if ((flags & 0x08) != 0) {
        position = try skip_zero_terminated(input, position);
    }
    if ((flags & 0x10) != 0) {
        position = try skip_zero_terminated(input, position);
    }
    if ((flags & 0x02) != 0) {
        if (position + 2 > input.len) {
            return error.InvalidData;
        }
        const wanted = std.mem.readInt(u16, input[position..][0..2], .little);
        const held: u16 = @truncate(crc32(input[0..position], 0));
        if (held != wanted) {
            return error.InvalidData;
        }
        position += 2;
    }
    assert(position >= 10);
    return position;
}

//
// Returns the position after the zero byte ending the field at
// `position` in `input`.
//
pub fn skip_zero_terminated(input: []const u8, position: usize) Error!usize {
    assert(position <= input.len);
    var at = position;
    while (at < input.len) : (at += 1) {
        if (input[at] == 0) {
            return at + 1;
        }
    }
    return error.InvalidData;
}

//
// Inflates `input` as unzip does: a gzip input by its identification
// bytes, and anything else as a zlib stream.
//
pub fn unzip(
    allocator: std.mem.Allocator,
    input: []const u8,
    dictionary: []const u8,
    max_output: ?usize,
) (Error || std.mem.Allocator.Error)![]u8 {
    return unzip_trailing(allocator, input, dictionary, max_output, false);
}

//
// Inflates as unzip does, refusing trailing bytes when
// `reject_garbage` is set.
//
pub fn unzip_trailing(
    allocator: std.mem.Allocator,
    input: []const u8,
    dictionary: []const u8,
    max_output: ?usize,
    reject_garbage: bool,
) (Error || std.mem.Allocator.Error)![]u8 {
    assert(input.len <= 0x7fff_ffff);
    if (input.len >= 2 and input[0] == 0x1f and input[1] == 0x8b) {
        return inflate_gzip(allocator, input, max_output, reject_garbage);
    }
    return inflate_zlib(allocator, input, dictionary, max_output, reject_garbage);
}

//
// Compresses `data` as a zstd frame of raw blocks, with the content
// size in the header and no checksum. The frame decompresses with any
// zstd decoder; it does not shrink the data, which docs/zlib.md
// records, since the standard library has a zstd decoder and no
// encoder.
//
pub fn zstd_compress(
    allocator: std.mem.Allocator,
    data: []const u8,
) std.mem.Allocator.Error![]u8 {
    assert(data.len <= 0x7fff_ffff);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    const magic = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd };
    try out.appendSlice(allocator, &magic);
    if (data.len < 256) {
        try out.append(allocator, 0x20);
        try out.append(allocator, @intCast(data.len));
    } else if (data.len < 65792) {
        try out.append(allocator, 0x60);
        const held: u16 = @intCast(data.len - 256);
        var bytes: [2]u8 = undefined;
        std.mem.writeInt(u16, &bytes, held, .little);
        try out.appendSlice(allocator, &bytes);
    } else {
        try out.append(allocator, 0xa0);
        var bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &bytes, @intCast(data.len), .little);
        try out.appendSlice(allocator, &bytes);
    }
    var rest = data;
    while (true) {
        const take = @min(rest.len, 131072);
        const is_last = take == rest.len;
        var header: u32 = @intCast(take << 3);
        if (is_last) {
            header |= 1;
        }
        var bytes: [3]u8 = undefined;
        bytes[0] = @truncate(header);
        bytes[1] = @truncate(header >> 8);
        bytes[2] = @truncate(header >> 16);
        try out.appendSlice(allocator, &bytes);
        try out.appendSlice(allocator, rest[0..take]);
        rest = rest[take..];
        if (is_last) {
            break;
        }
    }
    const made = try out.toOwnedSlice(allocator);
    assert(made.len > data.len);
    return made;
}

//
// Decompresses a zstd frame through the standard library decoder,
// refusing output over `max_output` when it is given. Skippable frames
// before or after the data frame are skipped, as zstd gives.
//
pub fn zstd_decompress(
    allocator: std.mem.Allocator,
    input: []const u8,
    max_output: ?usize,
) (Error || std.mem.Allocator.Error)![]u8 {
    assert(input.len <= 0x7fff_ffff);
    const window_size = std.compress.zstd.default_window_len +
        std.compress.zstd.block_size_max;
    const window = try allocator.alloc(u8, window_size);
    defer allocator.free(window);
    var source = std.Io.Reader.fixed(input);
    var decoder = std.compress.zstd.Decompress.init(&source, window, .{});
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var chunk: [65536]u8 = undefined;
    while (true) {
        const read = decoder.reader.readSliceShort(&chunk) catch {
            return error.InvalidData;
        };
        if (read == 0) {
            break;
        }
        try check_output_limit(out.items.len + read, max_output);
        try out.appendSlice(allocator, chunk[0..read]);
    }
    if (decoder.err) |_| {
        return error.InvalidData;
    }
    assert(out.items.len <= max_output orelse out.items.len);
    return out.toOwnedSlice(allocator);
}

test {
    _ = @import("node-zlib-core.test.zig");
}
