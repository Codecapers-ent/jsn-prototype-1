//
// A port of nbytes (deps/nbytes/include/nbytes.h and src/nbytes.cpp, nbytes 0.1.5, the
// version node v26.15.0 bundles): its string search, byte swapping, legacy base64 and hex
// decoders, hex encoder and ForceAscii. node:buffer's indexOf, lastIndexOf and includes
// search with SearchString, its swap16, swap32 and swap64 swap with SwapBytes16,
// SwapBytes32 and SwapBytes64, from node_buffer.cc, and StringBytes in string_bytes.cc
// decodes and encodes with the rest. SearchString picks a strategy by the needle's length, as nbytes'
// StringSearch does: one character is found with memchr, a short needle with a linear
// search, and a longer one with a linear search that moves to Boyer-Moore-Horspool and
// then to Boyer-Moore once it has done too much work. A backward search runs the same
// code over reversed views of the haystack and the needle. Each function keeps nbytes'
// order of steps, so the index found and the work done are the same. docs/node-modules.md
// explains where node:buffer uses it.
//

const std = @import("std");

const assert = std.debug.assert;

//
// nbytes' stringsearch::Vector: a view of `length` characters from `start`, read front to
// back when `is_forward`, else back to front, so that `at(0)` is the last character.
//
pub fn Vector(comptime Char: type) type {
    return struct {
        //
        // The first character of the memory range, which is `at(0)` only when forward.
        //
        start: [*]const Char,

        //
        // How many characters the view holds.
        //
        length: usize,

        //
        // Whether the view reads the range front to back.
        //
        is_forward: bool,

        const Self = @This();

        //
        // The constructor, which CHECKs that the view is not empty.
        //
        pub fn init(data: [*]const Char, length: usize, is_forward: bool) Self {
            assert(length > 0);
            return .{ .start = data, .length = length, .is_forward = is_forward };
        }

        //
        // operator[]: the character at `index`, counted from the end when backward.
        //
        pub fn at(self: Self, index: usize) Char {
            assert(index < self.length);
            return self.start[if (self.is_forward) index else self.length - index - 1];
        }
    };
}

//
// StringSearchBase's kBMMaxShift: the most characters at the end of the needle the
// Boyer-Moore tables are built for.
//
pub const bm_max_shift: usize = 250;

//
// kLatin1AlphabetSize and kUC16AlphabetSize: the bad-character table's size, the
// characters of a two-byte needle taken modulo it.
//
pub const alphabet_size: usize = 256;

//
// kBMMinPatternLength: needles shorter than this search linearly.
//
pub const bm_min_pattern_length: usize = 8;

//
// StringSearch's SearchStrategy.
//
pub const SearchStrategy = enum {
    //
    // Boyer-Moore-Horspool, which InitialSearch moves to.
    //
    boyer_moore_horspool,

    //
    // Boyer-Moore, which Boyer-Moore-Horspool moves to.
    //
    boyer_moore,

    //
    // A linear search that moves to Boyer-Moore-Horspool, for needles of 8 or more.
    //
    initial,

    //
    // A linear search, for needles of 2 to 7.
    //
    linear,

    //
    // memchr, for a needle of one character.
    //
    single_char,
};

//
// nbytes' StringSearch<Char>: the needle, the strategy and the Boyer-Moore tables of
// StringSearchBase, as ints as nbytes keeps them.
//
pub fn StringSearch(comptime Char: type) type {
    return struct {
        //
        // The needle.
        //
        pattern: Vector(Char),

        //
        // The strategy Search uses now; a search can change it as it goes.
        //
        strategy: SearchStrategy,

        //
        // Max(0, pattern length - kBMMaxShift), where the tables start.
        //
        start: usize,

        //
        // bad_char_shift_table_: for each character class, the last index in the needle
        // (the last character left out) where it occurs.
        //
        bad_char_shift_table: [alphabet_size]i32 = undefined,

        //
        // good_suffix_shift_table_: Boyer-Moore's good-suffix shifts.
        //
        good_suffix_shift_table: [bm_max_shift + 1]i32 = undefined,

        //
        // suffix_table_: the table PopulateBoyerMooreTable builds the shifts with.
        //
        suffix_table: [bm_max_shift + 1]i32 = undefined,

        const Self = @This();
        const V = Vector(Char);

        //
        // The constructor: picks single_char, linear or initial by the needle's length.
        //
        pub fn init(pattern: V) Self {
            var self: Self = .{ .pattern = pattern, .strategy = .initial, .start = 0 };
            if (pattern.length >= bm_max_shift) {
                self.start = pattern.length - bm_max_shift;
            }
            const pattern_length = self.pattern.length;
            assert(pattern_length > 0);
            if (pattern_length < bm_min_pattern_length) {
                if (pattern_length == 1) {
                    self.strategy = .single_char;
                    return self;
                }
                self.strategy = .linear;
                return self;
            }
            self.strategy = .initial;
            return self;
        }

        //
        // Search: the index of the first match from `index`, or the subject's length.
        //
        pub fn search(self: *Self, subject: V, index: usize) usize {
            return switch (self.strategy) {
                .boyer_moore_horspool => self.boyer_moore_horspool_search(subject, index),
                .boyer_moore => self.boyer_moore_search(subject, index),
                .initial => self.initial_search(subject, index),
                .linear => self.linear_search(subject, index),
                .single_char => self.single_char_search(subject, index),
            };
        }

        //
        // CharOccurrence: the bad-character entry of a character, a two-byte one taken
        // modulo the alphabet's size.
        //
        pub fn char_occurrence(bad_char_occurrence: *const [alphabet_size]i32, char_code: Char) i32 {
            if (@sizeOf(Char) == 1) {
                return bad_char_occurrence[char_code];
            }
            const equiv_class = char_code % alphabet_size;
            return bad_char_occurrence[equiv_class];
        }

        //
        // SingleCharSearch.
        //
        pub fn single_char_search(self: *Self, subject: V, index: usize) usize {
            assert(self.pattern.length == 1);
            return find_first_character(Char, self.pattern, subject, index);
        }

        //
        // LinearSearch: for each place the first character is found, compares the rest.
        //
        pub fn linear_search(self: *Self, subject: V, index: usize) usize {
            assert(self.pattern.length > 1);
            const n = subject.length - self.pattern.length;
            var i = index;
            while (i <= n) : (i += 1) {
                i = find_first_character(Char, self.pattern, subject, i);
                if (i == subject.length) return subject.length;
                assert(i <= n);
                var matches = true;
                var j: usize = 1;
                while (j < self.pattern.length) : (j += 1) {
                    if (self.pattern.at(j) != subject.at(i + j)) {
                        matches = false;
                        break;
                    }
                }
                if (matches) {
                    return i;
                }
            }
            return subject.length;
        }

        //
        // good_suffix_get of BoyerMooreSearch.
        //
        pub fn good_suffix_get(self: *const Self, idx: usize) i32 {
            if (idx < self.start or idx - self.start > bm_max_shift) return 0;
            return self.good_suffix_shift_table[idx - self.start];
        }

        //
        // BoyerMooreSearch.
        //
        pub fn boyer_moore_search(self: *Self, subject: V, start_index: usize) usize {
            const subject_length = subject.length;
            const pattern_length = self.pattern.length;
            const start = self.start;
            const bad_char_occurrence = &self.bad_char_shift_table;
            const last_char = self.pattern.at(pattern_length - 1);
            var index = start_index;
            while (index <= subject_length - pattern_length) {
                var j = pattern_length - 1;
                var c: Char = undefined;
                while (true) {
                    c = subject.at(index + j);
                    if (last_char == c) break;
                    const shift = to_int(j) -% char_occurrence(bad_char_occurrence, c);
                    index = add_shift(index, shift);
                    if (index > subject_length - pattern_length) {
                        return subject.length;
                    }
                }
                while (true) {
                    c = subject.at(index + j);
                    if (self.pattern.at(j) != c) break;
                    if (j == 0) {
                        return index;
                    }
                    j -= 1;
                }
                if (j < start) {
                    index = add_shift(index, to_int(pattern_length - 1) -% char_occurrence(bad_char_occurrence, last_char));
                } else {
                    const gs_shift = self.good_suffix_get(j + 1);
                    const bc_occ = char_occurrence(bad_char_occurrence, c);
                    var shift = to_int(j) -% bc_occ;
                    if (gs_shift > shift) {
                        shift = gs_shift;
                    }
                    index = add_shift(index, shift);
                }
            }
            return subject.length;
        }

        //
        // shift_get of PopulateBoyerMooreTable.
        //
        pub fn shift_get(self: *Self, idx: usize) *i32 {
            if (idx < self.start) @panic("abort");
            return &self.good_suffix_shift_table[idx - self.start];
        }

        //
        // suffix_get of PopulateBoyerMooreTable.
        //
        pub fn suffix_get(self: *Self, idx: usize) *i32 {
            if (idx < self.start) @panic("abort");
            return &self.suffix_table[idx - self.start];
        }

        //
        // PopulateBoyerMooreTable: the good-suffix shifts.
        //
        pub fn populate_boyer_moore_table(self: *Self) void {
            const pattern_length = self.pattern.length;
            const start = self.start;
            const length = pattern_length - start;
            var i = start;
            while (i < pattern_length) : (i += 1) {
                self.shift_get(i).* = to_int(length);
            }
            self.shift_get(pattern_length).* = 1;
            self.suffix_get(pattern_length).* = to_int(pattern_length + 1);
            if (pattern_length <= start) {
                return;
            }
            const last_char = self.pattern.at(pattern_length - 1);
            var suffix = pattern_length + 1;
            {
                var k = pattern_length;
                while (k > start) {
                    const c = self.pattern.at(k - 1);
                    while (suffix <= pattern_length and c != self.pattern.at(suffix - 1)) {
                        if (as_size(self.shift_get(suffix).*) == length) {
                            self.shift_get(suffix).* = to_int(suffix - k);
                        }
                        suffix = as_size(self.suffix_get(suffix).*);
                    }
                    k -= 1;
                    suffix -= 1;
                    self.suffix_get(k).* = to_int(suffix);
                    if (suffix == pattern_length) {
                        while (k > start and self.pattern.at(k - 1) != last_char) {
                            if (as_size(self.shift_get(pattern_length).*) == length) {
                                self.shift_get(pattern_length).* = to_int(pattern_length - k);
                            }
                            k -= 1;
                            self.suffix_get(k).* = to_int(pattern_length);
                        }
                        if (k > start) {
                            k -= 1;
                            suffix -= 1;
                            self.suffix_get(k).* = to_int(suffix);
                        }
                    }
                }
            }
            if (suffix < pattern_length) {
                var m = start;
                while (m <= pattern_length) : (m += 1) {
                    if (as_size(self.shift_get(m).*) == length) {
                        self.shift_get(m).* = to_int(suffix - start);
                    }
                    if (m == suffix) {
                        suffix = as_size(self.suffix_get(suffix).*);
                    }
                }
            }
        }

        //
        // BoyerMooreHorspoolSearch: moves to Boyer-Moore once its badness is above zero.
        //
        pub fn boyer_moore_horspool_search(self: *Self, subject: V, start_index: usize) usize {
            const subject_length = subject.length;
            const pattern_length = self.pattern.length;
            const char_occurrences = &self.bad_char_shift_table;
            var badness: i64 = -@as(i64, @intCast(pattern_length));
            const last_char = self.pattern.at(pattern_length - 1);
            const last_char_shift = to_int(pattern_length - 1) -% char_occurrence(char_occurrences, last_char);
            var index = start_index;
            while (index <= subject_length - pattern_length) {
                var j = pattern_length - 1;
                while (true) {
                    const subject_char = subject.at(index + j);
                    if (last_char == subject_char) break;
                    const bc_occ = char_occurrence(char_occurrences, subject_char);
                    const shift = to_int(j) -% bc_occ;
                    index = add_shift(index, shift);
                    badness += 1 - @as(i64, shift);
                    if (index > subject_length - pattern_length) {
                        return subject_length;
                    }
                }
                j -%= 1;
                while (self.pattern.at(j) == subject.at(index + j)) {
                    if (j == 0) {
                        return index;
                    }
                    j -= 1;
                }
                index = add_shift(index, last_char_shift);
                badness += @as(i64, @intCast(pattern_length - j)) - @as(i64, last_char_shift);
                if (badness > 0) {
                    self.populate_boyer_moore_table();
                    self.strategy = .boyer_moore;
                    return self.boyer_moore_search(subject, index);
                }
            }
            return subject.length;
        }

        //
        // PopulateBoyerMooreHorspoolTable: the bad-character table, run forwards so the
        // last occurrence of a class is the one kept, the last character left out.
        //
        pub fn populate_boyer_moore_horspool_table(self: *Self) void {
            const pattern_length = self.pattern.length;
            const bad_char_occurrence = &self.bad_char_shift_table;
            const start = self.start;
            const table_size = alphabet_size;
            if (start == 0) {
                @memset(bad_char_occurrence[0..table_size], -1);
            } else {
                for (bad_char_occurrence[0..table_size]) |*entry| {
                    entry.* = to_int(start - 1);
                }
            }
            var i = start;
            while (i < pattern_length - 1) : (i += 1) {
                const c = self.pattern.at(i);
                const bucket: usize = if (@sizeOf(Char) == 1) c else c % alphabet_size;
                bad_char_occurrence[bucket] = to_int(i);
            }
        }

        //
        // InitialSearch: a linear search that moves to Boyer-Moore-Horspool once it has
        // done more work than the needle's length warrants.
        //
        pub fn initial_search(self: *Self, subject: V, index: usize) usize {
            const pattern_length = self.pattern.length;
            var badness: i64 = -10 - @as(i64, @intCast(pattern_length << 2));
            var i = index;
            const n = subject.length - pattern_length;
            while (i <= n) : (i += 1) {
                badness += 1;
                if (badness <= 0) {
                    i = find_first_character(Char, self.pattern, subject, i);
                    if (i == subject.length) return subject.length;
                    assert(i <= n);
                    var j: usize = 1;
                    while (true) {
                        if (self.pattern.at(j) != subject.at(i + j)) {
                            break;
                        }
                        j += 1;
                        if (j >= pattern_length) break;
                    }
                    if (j == pattern_length) {
                        return i;
                    }
                    badness += @intCast(j);
                } else {
                    self.populate_boyer_moore_horspool_table();
                    self.strategy = .boyer_moore_horspool;
                    return self.boyer_moore_horspool_search(subject, i);
                }
            }
            return subject.length;
        }
    };
}

//
// A size_t as the C++ int it is stored or computed as.
//
pub fn to_int(value: usize) i32 {
    return @truncate(@as(i64, @bitCast(@as(u64, value))));
}

//
// An int read back as the size_t nbytes compares it with, sign-extended as C++ converts it.
//
pub fn as_size(value: i32) usize {
    return @bitCast(@as(i64, value));
}

//
// `index += shift` for a size_t index and an int shift, which C++ converts to size_t.
//
pub fn add_shift(index: usize, shift: i32) usize {
    return index +% as_size(shift);
}

//
// GetHighestValueByte: the larger byte of a character, the one memchr looks for.
//
pub fn highest_value_byte(comptime Char: type, character: Char) u8 {
    if (Char == u8) return character;
    return @max(@as(u8, @truncate(character & 0xFF)), @as(u8, @truncate(character >> 8)));
}

//
// memchr(3): the address of the first `needle` in the `length` bytes from `haystack`, or
// null.
//
pub fn memchr(haystack: [*]const u8, needle: u8, length: usize) ?[*]const u8 {
    const found = std.mem.indexOfScalar(u8, haystack[0..length], needle) orelse return null;
    return haystack + found;
}

//
// MemrchrFill: the address of the last `needle` in the `length` bytes from `haystack`, or
// null, as memrchr(3) gives it.
//
pub fn memrchr_fill(haystack: [*]const u8, needle: u8, length: usize) ?[*]const u8 {
    const found = std.mem.lastIndexOfScalar(u8, haystack[0..length], needle) orelse return null;
    return haystack + found;
}

//
// FindFirstCharacter: the index of the first place in `subject` from `index` where the
// needle's first character is, or the subject's length. For one-byte characters it is one
// memchr; for two-byte ones it looks for the higher byte, aligns the hit down to a
// character as nbytes does with AlignDown, and checks the whole character.
//
pub fn find_first_character(comptime Char: type, pattern: Vector(Char), subject: Vector(Char), index: usize) usize {
    if (Char == u8) {
        const pattern_first_char = pattern.at(0);
        const subj_len = subject.length;
        const max_n = subject.length - pattern.length + 1;
        const pos = if (subject.is_forward)
            memchr(subject.start + index, pattern_first_char, max_n - index)
        else
            memrchr_fill(subject.start + pattern.length - 1, pattern_first_char, max_n - index);
        const char_pos = pos orelse return subj_len;
        const raw_pos = @intFromPtr(char_pos) - @intFromPtr(subject.start);
        return if (subject.is_forward) raw_pos else subj_len - raw_pos - 1;
    }
    const pattern_first_char = pattern.at(0);
    const max_n = subject.length - pattern.length + 1;
    const search_byte = highest_value_byte(Char, pattern_first_char);
    var pos = index;
    while (true) {
        const bytes_to_search = (max_n - pos) * @sizeOf(Char);
        const void_pos = if (subject.is_forward) blk: {
            assert(pos <= max_n);
            break :blk memchr(@ptrCast(subject.start + pos), search_byte, bytes_to_search);
        } else blk: {
            assert(pos <= subject.length);
            break :blk memrchr_fill(@ptrCast(subject.start + pattern.length - 1), search_byte, bytes_to_search);
        };
        const found = void_pos orelse return subject.length;
        // AlignDown, then char_pos - subject.start(): a pointer difference in characters,
        // which C++ divides toward zero.
        const aligned = @intFromPtr(found) & ~@as(usize, @sizeOf(Char) - 1);
        const difference = @as(isize, @bitCast(aligned)) - @as(isize, @bitCast(@intFromPtr(subject.start)));
        const raw_pos: usize = @bitCast(@divTrunc(difference, @sizeOf(Char)));
        pos = if (subject.is_forward) raw_pos else subject.length - raw_pos - 1;
        if (subject.at(pos) == pattern_first_char) {
            return pos;
        }
        pos += 1;
        if (pos >= max_n) break;
    }
    return subject.length;
}

//
// nbytes::SearchString: the index of the first `needle` in `haystack` from
// `start_index`, or of the last at or before it when not `is_forward`, or the haystack's
// length when there is none. A backward search runs forward over reversed views.
//
pub fn search_string(
    comptime Char: type,
    haystack: [*]const Char,
    haystack_length: usize,
    needle: [*]const Char,
    needle_length: usize,
    start_index: usize,
    is_forward: bool,
) usize {
    if (haystack_length < needle_length) return haystack_length;
    const v_needle = Vector(Char).init(needle, needle_length, is_forward);
    const v_haystack = Vector(Char).init(haystack, haystack_length, is_forward);
    const diff = haystack_length - needle_length;
    var relative_start_index: usize = undefined;
    if (is_forward) {
        relative_start_index = start_index;
    } else if (diff < start_index) {
        relative_start_index = 0;
    } else {
        relative_start_index = diff - start_index;
    }
    var search = StringSearch(Char).init(v_needle);
    const pos = search.search(v_haystack, relative_start_index);
    if (pos == haystack_length) {
        return pos;
    }
    return if (is_forward) pos else haystack_length - needle_length - pos;
}

//
// SwapBytes16: reverses each pair of bytes, or gives false when the length is odd.
//
pub fn swap_bytes16(data: []u8) bool {
    return swap_bytes(u16, data);
}

//
// SwapBytes32: reverses each group of four bytes, or gives false for a length that is not
// a multiple of four.
//
pub fn swap_bytes32(data: []u8) bool {
    return swap_bytes(u32, data);
}

//
// SwapBytes64: reverses each group of eight bytes, or gives false for a length that is not
// a multiple of eight.
//
pub fn swap_bytes64(data: []u8) bool {
    return swap_bytes(u64, data);
}

//
// The loop SwapBytes16, 32 and 64 share: memcpy each group into a temporary, swap it with
// BSWAP_2, 4 or 8 and memcpy it back.
//
pub fn swap_bytes(comptime T: type, data: []u8) bool {
    if (data.len % @sizeOf(T) != 0) return false;
    var i: usize = 0;
    while (i < data.len) : (i += @sizeOf(T)) {
        var temp: T = std.mem.readInt(T, data[i..][0..@sizeOf(T)], .little);
        temp = @byteSwap(temp);
        std.mem.writeInt(T, data[i..][0..@sizeOf(T)], temp, .little);
    }
    return true;
}

// ---------------------------------------------------------------------------------------
// Base64 (legacy), Hex and ForceAscii
// ---------------------------------------------------------------------------------------

//
// unbase64_table: each byte's value in either base64 alphabet, -2 for white space and -1
// for anything else.
//
pub const unbase64_table = [256]i8{
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -2, -1, -1, -2, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -2, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, 62, -1, 62, -1, 63, 52, 53, 54, 55, 56, 57, 58, 59, 60,
    61, -1, -1, -1, -1, -1, -1, -1, 0,  1,  2,  3,  4,  5,  6,  7,  8,  9,  10,
    11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, -1, -1, -1, -1,
    63, -1, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42,
    43, 44, 45, 46, 47, 48, 49, 50, 51, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1,
};

//
// unhex_table: each byte's value as a hex digit, or -1.
//
pub const unhex_table = [256]i8{
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, 0,  1,  2,  3,  4,  5,  6,  7,  8,
    9,  -1, -1, -1, -1, -1, -1, -1, 10, 11, 12, 13, 14, 15, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, 10, 11, 12, 13, 14, 15, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    -1, -1, -1, -1, -1, -1, -1, -1, -1,
};

//
// Unbase64: a unit's base64 value, -1 for a unit above 0xFF.
//
pub fn unbase64(comptime Char: type, c: Char) i8 {
    if (@sizeOf(Char) > 1) {
        if (c > 0xFF) return -1;
    }
    return unbase64_table[@as(u8, @truncate(c))];
}

//
// Base64DecodeGroupSlow: decodes one group of four, skipping what is not base64, and gives
// false once decoding should stop, at an '=', the input's end or the output's.
//
pub fn base64_decode_group_slow(comptime Char: type, dst: []u8, src: []const Char, i: *usize, k: *usize) bool {
    var hi: u8 = 0;
    var lo: u8 = 0;
    inline for (0..4) |step| {
        while (true) {
            const c = src[i.*];
            lo = @bitCast(unbase64(Char, c));
            i.* += 1;
            if (lo < 64) break;
            if (c == '=' or i.* >= src.len) return false;
        }
        switch (step) {
            0 => {},
            1 => {
                dst[k.*] = ((hi & 0x3F) << 2) | ((lo & 0x30) >> 4);
                k.* += 1;
            },
            2 => {
                dst[k.*] = ((hi & 0x0F) << 4) | ((lo & 0x3C) >> 2);
                k.* += 1;
            },
            else => {
                dst[k.*] = ((hi & 0x03) << 6) | ((lo & 0x3F) >> 0);
                k.* += 1;
            },
        }
        if (i.* >= src.len) return false;
        if (k.* >= dst.len) return false;
        hi = lo;
    }
    return true;
}

//
// Base64DecodedSizeFast: the decoded size of `size` characters, ignoring padding.
//
pub fn base64_decoded_size_fast(size: usize) usize {
    return if (size > 1) (size / 4) * 3 + (size % 4 + 1) / 2 else 0;
}

//
// Base64DecodedSize: the decoded size, with up to two '=' left off.
//
pub fn base64_decoded_size(comptime Char: type, src: []const Char) usize {
    var size = src.len;
    if (size < 2) return 0;
    if (src[size - 1] == '=') {
        size -= 1;
        if (src[size - 1] == '=') size -= 1;
    }
    return base64_decoded_size_fast(size);
}

//
// Base64DecodeFast: decodes groups of four directly while all four are base64, through
// Base64DecodeGroupSlow otherwise, and returns how many bytes it wrote.
//
pub fn base64_decode_fast(comptime Char: type, dst: []u8, src: []const Char, decoded_size: usize) usize {
    const dstlen = dst.len;
    const srclen = src.len;
    const available = if (dstlen < decoded_size) dstlen else decoded_size;
    const max_k = available / 3 * 3;
    var max_i = srclen / 4 * 4;
    var i: usize = 0;
    var k: usize = 0;
    while (i < max_i and k < max_k) {
        const txt = [4]u8{
            @bitCast(unbase64(Char, src[i + 0])),
            @bitCast(unbase64(Char, src[i + 1])),
            @bitCast(unbase64(Char, src[i + 2])),
            @bitCast(unbase64(Char, src[i + 3])),
        };
        const v = std.mem.readInt(u32, &txt, .big);
        if ((v & 0x80808080) != 0) {
            if (!base64_decode_group_slow(Char, dst, src, &i, &k)) return k;
            max_i = i + (srclen - i) / 4 * 4;
        } else {
            dst[k + 0] = @truncate(((v >> 22) & 0xFC) | ((v >> 20) & 0x03));
            dst[k + 1] = @truncate(((v >> 12) & 0xF0) | ((v >> 10) & 0x0F));
            dst[k + 2] = @truncate(((v >> 2) & 0xC0) | ((v >> 0) & 0x3F));
            i += 4;
            k += 3;
        }
    }
    if (i < srclen and k < dstlen) {
        _ = base64_decode_group_slow(Char, dst, src, &i, &k);
    }
    return k;
}

//
// Base64Decode: decodes base64 in either alphabet, as forgiving as node's legacy decoder,
// and returns how many bytes it wrote.
//
pub fn base64_decode(comptime Char: type, dst: []u8, src: []const Char) usize {
    const decoded_size = base64_decoded_size(Char, src);
    return base64_decode_fast(Char, dst, src, decoded_size);
}

//
// Unhex: a unit's value as a hex digit, -1 for a unit above 0xFF.
//
pub fn unhex(comptime Char: type, c: Char) i8 {
    if (@sizeOf(Char) > 1) {
        if (c > 0xFF) return -1;
    }
    return unhex_table[@as(u8, @truncate(c))];
}

//
// HexDecode: decodes pairs of hex digits until a unit is no digit, and returns how many
// bytes it wrote.
//
pub fn hex_decode(comptime Char: type, buf: []u8, src: []const Char) usize {
    var i: usize = 0;
    while (i < buf.len and i * 2 + 1 < src.len) : (i += 1) {
        const a: u32 = @bitCast(@as(i32, unhex(Char, src[i * 2 + 0])));
        const b: u32 = @bitCast(@as(i32, unhex(Char, src[i * 2 + 1])));
        if (~a == 0 or ~b == 0) return i;
        buf[i] = @truncate((a << 4) | b);
    }
    return i;
}

//
// nibble: a hex digit in lower case.
//
pub fn nibble(x: u8) u8 {
    const add: u8 = if (x >= 10) 'a' - 10 else '0';
    return x + add;
}

//
// HexEncode: two lower-case hex digits for each byte; returns how many it wrote.
//
pub fn hex_encode(src: []const u8, dst: []u8) usize {
    assert(dst.len >= src.len * 2);
    const dlen = src.len * 2;
    var i: usize = 0;
    var k: usize = 0;
    while (k < dlen) : ({
        i += 1;
        k += 2;
    }) {
        const val = src[i];
        dst[k + 0] = nibble(val >> 4);
        dst[k + 1] = nibble(val & 15);
    }
    return dlen;
}

//
// ForceAsciiSlow: clears the top bit of each byte.
//
pub fn force_ascii_slow(src: []const u8, dst: []u8) void {
    for (src, 0..) |byte, i| {
        dst[i] = byte & 0x7f;
    }
}

//
// ForceAscii: clears the top bit of each byte, a word at a time where both sides can be
// aligned together.
//
pub fn force_ascii(given_src: []const u8, given_dst: []u8) void {
    var src = given_src;
    var dst = given_dst;
    var len = src.len;
    if (len < 16) {
        force_ascii_slow(src, dst[0..len]);
        return;
    }
    const bytes_per_word = @sizeOf(usize);
    const align_mask = bytes_per_word - 1;
    const src_unalign = @intFromPtr(src.ptr) & align_mask;
    const dst_unalign = @intFromPtr(dst.ptr) & align_mask;
    if (src_unalign > 0) {
        if (src_unalign == dst_unalign) {
            const unalign = bytes_per_word - src_unalign;
            force_ascii_slow(src[0..unalign], dst[0..unalign]);
            src = src[unalign..];
            dst = dst[unalign..];
            len -= unalign;
        } else {
            force_ascii_slow(src, dst[0..len]);
            return;
        }
    }
    const mask: usize = ~@as(usize, 0x8080808080808080);
    const n = len / bytes_per_word;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const word = std.mem.readInt(usize, src[i * bytes_per_word ..][0..bytes_per_word], .little);
        std.mem.writeInt(usize, dst[i * bytes_per_word ..][0..bytes_per_word], word & mask, .little);
    }
    const remainder = len & align_mask;
    if (remainder > 0) {
        const offset = len - remainder;
        force_ascii_slow(src[offset..len], dst[offset..len]);
    }
}

test {
    _ = @import("nbytes.test.zig");
}
