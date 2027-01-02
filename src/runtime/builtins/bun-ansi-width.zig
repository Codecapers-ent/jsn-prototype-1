//
// Measures how many terminal columns text takes, for Bun.stringWidth, Bun.sliceAnsi and
// Bun.wrapAnsi. A port of stringWidth.cpp from Bun's src/jsc/bindings: a cluster of code points
// that a terminal draws as one (a flag, a keycap, an emoji with a skin tone or joined with ZWJ)
// has one width, and escape sequences have none. Bun's SIMD kernels are plain loops here.
//

const std = @import("std");
const bun_ansi = @import("bun-ansi.zig");
const tables = @import("bun-ansi-tables.zig");
const unicode_properties = @import("../unicode-properties.zig");

//
// The bits of a packed classification that hold the grapheme break class.
//
pub const class_mask: u8 = 0x1f;

//
// The place of the width class in a packed classification.
//
pub const width_shift: u3 = 5;

//
// The bits of the width class once shifted down.
//
pub const width_mask: u8 = 0x3;

//
// The width class of a code point whose East Asian Width is Ambiguous.
//
pub const width_ambiguous: u8 = 3;

//
// The bit of a packed classification that says the code point is an emoji.
//
pub const emoji_bit: u8 = 0x80;

//
// The widest a cluster's summed width grows.
//
pub const cluster_width_max: u16 = 1023;

//
// Returns a code point's packed classification: its break class, width class and emoji bit.
//
pub fn classify(code_point: u21) u8 {
    const index = @as(usize, tables.stage_1[code_point >> 8]) + (code_point & 0xff);
    return tables.stage_3[tables.stage_2[index]];
}

//
// Returns the columns a packed classification gives, an Ambiguous one 2 or 1.
//
pub fn width_of_class(packed_class: u8, ambiguous_as_wide: bool) u8 {
    const width = (packed_class >> width_shift) & width_mask;
    if (width == width_ambiguous) {
        if (ambiguous_as_wide) {
            return 2;
        }
        return 1;
    }
    return width;
}

//
// Returns the columns of one code point on its own: 0, 1 or 2.
//
pub fn code_point_width(code_point: u21, ambiguous_as_wide: bool) u8 {
    return width_of_class(classify(code_point), ambiguous_as_wide);
}

//
// Grapheme break property of a code point, in the order of the table's ordinals. Control
// characters, CR and LF are Other, since callers handle them first.
//
pub const BreakClass = enum(u8) {
    other,
    prepend,
    regional_indicator,
    spacing_mark,
    l,
    v,
    t,
    lv,
    lvt,
    zwj,
    zwnj,
    extended_pictographic,
    emoji_modifier_base,
    emoji_modifier,
    indic_conjunct_break_extend,
    indic_conjunct_break_linker,
    indic_conjunct_break_consonant,
};

//
// What grapheme_break carries from one pair of code points to the next.
//
pub const BreakState = enum {
    default,
    regional_indicator,
    extended_pictographic,
    indic_conjunct_break_consonant,
    indic_conjunct_break_linker,
};

//
// Returns the break class of a packed classification.
//
pub fn break_class_of(packed_class: u8) BreakClass {
    return @enumFromInt(packed_class & class_mask);
}

//
// True for a class that extends an Indic conjunct.
//
pub fn is_indic_extend(class: BreakClass) bool {
    return class == .indic_conjunct_break_extend or class == .zwj;
}

//
// True for a class whose Grapheme_Cluster_Break is Extend.
//
pub fn is_extend(class: BreakClass) bool {
    return class == .zwnj or class == .indic_conjunct_break_extend or
        class == .indic_conjunct_break_linker;
}

//
// True for a class whose code points are Extended_Pictographic.
//
pub fn is_pictographic(class: BreakClass) bool {
    return class == .extended_pictographic or class == .emoji_modifier_base;
}

//
// True for a class that an emoji sequence can hold.
//
pub fn expected_in_emoji(class: BreakClass) bool {
    return is_extend(class) or class == .zwj or is_pictographic(class) or class == .emoji_modifier;
}

//
// True for a class that an Indic conjunct can hold.
//
pub fn expected_in_indic(class: BreakClass) bool {
    return class == .indic_conjunct_break_consonant or class == .indic_conjunct_break_linker or
        is_indic_extend(class);
}

//
// True when a grapheme cluster ends between two code points of these classes (UAX #29 with
// GB9c). Called for each pair in order, with the state carried between the calls.
//
pub fn break_between(first: BreakClass, second: BreakClass, state: *BreakState) bool {
    switch (state.*) {
        .regional_indicator => {
            if (first != .regional_indicator or second != .regional_indicator) {
                state.* = .default;
            }
        },
        .extended_pictographic => {
            if (!expected_in_emoji(first) or !expected_in_emoji(second)) {
                state.* = .default;
            }
        },
        .indic_conjunct_break_consonant, .indic_conjunct_break_linker => {
            if (!expected_in_indic(first) or !expected_in_indic(second)) {
                state.* = .default;
            }
        },
        .default => {},
    }

    // GB6, GB7 and GB8: Hangul syllables.
    if (first == .l and (second == .l or second == .v or second == .lv or second == .lvt)) {
        return false;
    }
    if ((first == .lv or first == .v) and (second == .v or second == .t)) {
        return false;
    }
    if ((first == .lvt or first == .t) and second == .t) {
        return false;
    }

    // GB9a and GB9b: spacing marks and prepended characters.
    if (second == .spacing_mark or first == .prepend) {
        return false;
    }

    // GB9c: Indic conjuncts.
    if (first == .indic_conjunct_break_consonant) {
        if (is_indic_extend(second)) {
            state.* = .indic_conjunct_break_consonant;
            return false;
        }
        if (second == .indic_conjunct_break_linker) {
            state.* = .indic_conjunct_break_linker;
            return false;
        }
    } else if (state.* == .indic_conjunct_break_consonant) {
        if (second == .indic_conjunct_break_linker) {
            state.* = .indic_conjunct_break_linker;
            return false;
        }
        if (is_indic_extend(second)) {
            return false;
        }
        state.* = .default;
    } else if (state.* == .indic_conjunct_break_linker) {
        if (second == .indic_conjunct_break_linker or is_indic_extend(second)) {
            return false;
        }
        if (second == .indic_conjunct_break_consonant) {
            state.* = .default;
            return false;
        }
        state.* = .default;
    }

    // GB11: emoji ZWJ sequences and emoji modifier sequences.
    if (is_pictographic(first)) {
        if (is_extend(second) or second == .zwj) {
            state.* = .extended_pictographic;
            return false;
        }
        if (first == .emoji_modifier_base and second == .emoji_modifier) {
            state.* = .extended_pictographic;
            return false;
        }
    } else if (state.* == .extended_pictographic) {
        if ((is_extend(first) or first == .emoji_modifier) and
            (is_extend(second) or second == .zwj))
        {
            return false;
        }
        if (first == .zwj and is_pictographic(second)) {
            state.* = .default;
            return false;
        }
        state.* = .default;
    }

    // GB12 and GB13: pairs of regional indicators.
    if (first == .regional_indicator and second == .regional_indicator) {
        if (state.* == .default) {
            state.* = .regional_indicator;
            return false;
        }
        state.* = .default;
        return true;
    }

    // GB9 and GB999.
    return !(is_extend(second) or second == .zwj);
}

//
// True when a grapheme cluster ends between two code points that follow each other.
//
pub fn grapheme_break(first: u21, second: u21, state: *BreakState) bool {
    return break_between(break_class_of(classify(first)), break_class_of(classify(second)), state);
}

//
// Gathers the code points of one grapheme cluster and decides the columns the cluster takes.
//
pub const ClusterWidth = struct {
    //
    // The cluster's first code point.
    //
    first: u21 = 0,

    //
    // The summed widths of the cluster's code points, at most cluster_width_max.
    //
    summed_width: u16 = 0,

    //
    // The width of the first code point.
    //
    base_width: u8 = 0,

    //
    // How many code points the cluster has, at most 255.
    //
    count: u8 = 0,

    //
    // Whether the first code point is an emoji.
    //
    emoji_base: bool = false,

    //
    // Whether the cluster has U+20E3, the combining keycap.
    //
    keycap: bool = false,

    //
    // Whether the cluster has a regional indicator.
    //
    regional_indicator: bool = false,

    //
    // Whether the cluster has a skin tone modifier.
    //
    skin_tone: bool = false,

    //
    // Whether the cluster has a zero width joiner.
    //
    zwj: bool = false,

    //
    // Whether the cluster has the text variation selector.
    //
    text_selector: bool = false,

    //
    // Whether the cluster has the emoji variation selector.
    //
    emoji_selector: bool = false,

    //
    // Starts a cluster with its first code point.
    //
    pub fn reset(self: *ClusterWidth, code_point: u21, ambiguous_as_wide: bool) void {
        const packed_class = classify(code_point);
        const first_width = width_of_class(packed_class, ambiguous_as_wide);
        self.* = .{
            .first = code_point,
            .summed_width = first_width,
            .base_width = first_width,
            .count = 1,
            .emoji_base = packed_class & emoji_bit != 0,
            .keycap = code_point == 0x20e3,
            .regional_indicator = is_regional_indicator(code_point),
            .skin_tone = is_skin_tone(code_point),
            .zwj = code_point == 0x200d,
        };
    }

    //
    // Adds a code point that continues the cluster.
    //
    pub fn add(self: *ClusterWidth, code_point: u21, ambiguous_as_wide: bool) void {
        self.count +|= 1;
        self.keycap = self.keycap or code_point == 0x20e3;
        self.regional_indicator = self.regional_indicator or is_regional_indicator(code_point);
        self.skin_tone = self.skin_tone or is_skin_tone(code_point);
        self.zwj = self.zwj or code_point == 0x200d;
        self.text_selector = self.text_selector or code_point == 0xfe0e;
        self.emoji_selector = self.emoji_selector or code_point == 0xfe0f;
        const grown = self.summed_width + code_point_width(code_point, ambiguous_as_wide);
        self.summed_width = @min(grown, cluster_width_max);
    }

    //
    // Returns the columns the cluster takes.
    //
    pub fn width(self: *const ClusterWidth) usize {
        if (self.count == 0) {
            return 0;
        }
        if (self.regional_indicator and self.count >= 2) {
            return 2;
        }
        if (self.keycap) {
            return 2;
        }
        if (self.regional_indicator) {
            return 1;
        }
        if (self.emoji_base and (self.skin_tone or self.zwj)) {
            return 2;
        }
        if (self.text_selector or self.emoji_selector) {
            const widens = self.emoji_base or self.first == 0xa9 or self.first == 0xae;
            if (self.base_width == 2 or (self.emoji_selector and widens)) {
                return 2;
            }
            return self.base_width;
        }
        return self.summed_width;
    }
};

//
// True for a regional indicator symbol, two of which make a flag.
//
pub fn is_regional_indicator(code_point: u21) bool {
    return code_point >= 0x1f1e6 and code_point <= 0x1f1ff;
}

//
// True for a skin tone modifier.
//
pub fn is_skin_tone(code_point: u21) bool {
    return code_point >= 0x1f3fb and code_point <= 0x1f3ff;
}

//
// Returns the columns of Latin-1 text, its escape sequences left out when `exclude_ansi` is set.
//
pub fn latin1_width(input: []const u8, exclude_ansi: bool, ambiguous_as_wide: bool) usize {
    var width: usize = 0;
    var index: usize = 0;
    while (index < input.len) {
        if (exclude_ansi and bun_ansi.is_escape_character(input[index])) {
            index = bun_ansi.consume_ansi(u8, input, index);
            continue;
        }
        width += code_point_width(input[index], ambiguous_as_wide);
        index += 1;
    }
    return width;
}

//
// A code point read from UTF-16 text and how many units it takes.
//
pub const Decoded = struct {
    //
    // The code point, a lone surrogate as itself.
    //
    code_point: u21,

    //
    // One unit, or two for a surrogate pair.
    //
    length: u2,
};

//
// Reads the code point at `index`, as ICU's U16_NEXT reads it.
//
pub fn decode_utf16(units: []const u16, index: usize) Decoded {
    const unit = units[index];
    if (std.unicode.utf16IsHighSurrogate(unit) and index + 1 < units.len) {
        const next = units[index + 1];
        if (std.unicode.utf16IsLowSurrogate(next)) {
            const high: u21 = unit - 0xd800;
            const low: u21 = next - 0xdc00;
            return .{ .code_point = 0x10000 + (high << 10) + low, .length = 2 };
        }
    }
    return .{ .code_point = unit, .length = 1 };
}

//
// True for a unit that is always a grapheme cluster of its own with a fixed width: printable
// ASCII, most Latin, Greek and Cyrillic letters, kana, CJK ideographs, Hangul syllables and
// fullwidth forms. Holds only where Ambiguous code points are narrow.
//
pub fn is_bulk_unit(unit: u16) bool {
    return switch (unit) {
        0xa9, 0xad, 0xae => false,
        0x20...0x7e, 0xa0...0xa8, 0xaa...0xac, 0xaf...0x2ff => true,
        0x370...0x482, 0x48a...0x52f => true,
        0x3041...0x3096, 0x309b...0x30ff, 0x3400...0x4dbf, 0x4e00...0x9fff => true,
        0xac00...0xd7a3, 0xff01...0xff60 => true,
        else => false,
    };
}

//
// Sums the widths of the clusters of UTF-16 text. Its state lasts across the escape sequences
// between runs of text, so a combining mark after a sequence joins the cluster before it.
//
pub const WidthAccumulator = struct {
    //
    // The columns of the clusters that have ended.
    //
    total: usize = 0,

    //
    // The cluster in progress.
    //
    cluster: ClusterWidth = .{},

    //
    // The break class of the last visible code point.
    //
    previous_class: BreakClass = .other,

    //
    // What the break rules carry between pairs.
    //
    break_state: BreakState = .default,

    //
    // Whether a visible code point has been added.
    //
    has_previous: bool = false,

    //
    // Whether an Ambiguous code point takes two columns.
    //
    ambiguous_as_wide: bool,

    //
    // Adds a code point that needs the break rules.
    //
    pub fn add_code_point(self: *WidthAccumulator, code_point: u21) void {
        const class = break_class_of(classify(code_point));
        if (!self.has_previous) {
            self.cluster.reset(code_point, self.ambiguous_as_wide);
        } else if (break_between(self.previous_class, class, &self.break_state)) {
            self.total += self.cluster.width();
            self.cluster.reset(code_point, self.ambiguous_as_wide);
        } else {
            self.cluster.add(code_point, self.ambiguous_as_wide);
        }
        self.has_previous = true;
        self.previous_class = class;
    }

    //
    // Adds a unit that always starts a cluster, ending the one in progress.
    //
    pub fn add_cluster_start(self: *WidthAccumulator, unit: u16) void {
        self.total += self.cluster.width();
        self.cluster.reset(unit, self.ambiguous_as_wide);
        self.has_previous = true;
        self.previous_class = break_class_of(classify(unit));
        self.break_state = .default;
    }

    //
    // Adds the code point at `index` and returns the index after it. ASCII and the units of
    // is_bulk_unit start a cluster whatever came before, and a lone surrogate counts for nothing
    // and leaves the cluster in progress open.
    //
    pub fn add_at(self: *WidthAccumulator, input: []const u16, index: usize) usize {
        const unit = input[index];
        if (unit <= 0x7f or (!self.ambiguous_as_wide and is_bulk_unit(unit))) {
            self.add_cluster_start(unit);
            return index + 1;
        }
        const decoded = decode_utf16(input, index);
        if (!std.unicode.isSurrogateCodepoint(decoded.code_point)) {
            self.add_code_point(decoded.code_point);
        }
        return index + decoded.length;
    }

    //
    // Returns the columns of everything added.
    //
    pub fn finish(self: *const WidthAccumulator) usize {
        return self.total + self.cluster.width();
    }
};

//
// Returns the columns of UTF-16 text, its escape sequences left out when `exclude_ansi` is set.
//
pub fn utf16_width(input: []const u16, exclude_ansi: bool, ambiguous_as_wide: bool) usize {
    var accumulator: WidthAccumulator = .{ .ambiguous_as_wide = ambiguous_as_wide };
    var index: usize = 0;
    while (index < input.len) {
        if (exclude_ansi and bun_ansi.is_escape_character(input[index])) {
            index = bun_ansi.consume_ansi(u16, input, index);
            continue;
        }
        index = accumulator.add_at(input, index);
    }
    return accumulator.finish();
}

//
// True when a list of ranges in order, `low` and `high` included, holds a code point.
//
pub fn in_ranges(ranges: anytype, code_point: u21) bool {
    var low: usize = 0;
    var high: usize = ranges.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const range = ranges[middle];
        if (code_point < range.low) {
            high = middle;
        } else if (code_point > range.high) {
            low = middle + 1;
        } else {
            return true;
        }
    }
    return false;
}

//
// Returns the ranges of a Unicode binary property or general category by its name.
//
pub fn property_ranges(
    comptime entries: []const unicode_properties.Entry,
    comptime name: []const u8,
) []const unicode_properties.Range {
    const table = comptime blk: {
        @setEvalBranchQuota(20_000);
        for (entries) |entry| {
            if (std.mem.eql(u8, entry.name, name)) {
                break :blk entry.table;
            }
        }
        unreachable;
    };
    return unicode_properties.tables[table];
}

//
// Returns the columns node's own measure gives one code point (GetColumnWidth in node's
// src/node_i18n.cc): East Asian Width first, then emoji presentation, then the categories that
// take no column, with the soft hyphen taking one. A code point with emoji presentation is never
// of Narrow or Halfwidth East Asian Width, which that measure does not ask it of.
//
pub fn per_code_point_width(code_point: u21, ambiguous_as_wide: bool) u8 {
    if (in_ranges(&tables.wide_ranges, code_point)) {
        return 2;
    }
    if (ambiguous_as_wide and in_ranges(&tables.ambiguous_ranges, code_point)) {
        return 2;
    }
    const binary = &unicode_properties.binary_properties;
    if (in_ranges(property_ranges(binary, "Emoji_Presentation"), code_point)) {
        return 2;
    }
    if (code_point == 0xad) {
        return 1;
    }
    const categories = &unicode_properties.general_categories;
    if (in_ranges(property_ranges(categories, "Cc"), code_point) or
        in_ranges(property_ranges(categories, "Cf"), code_point) or
        in_ranges(property_ranges(categories, "Me"), code_point) or
        in_ranges(property_ranges(categories, "Mn"), code_point) or
        in_ranges(property_ranges(binary, "Emoji_Modifier"), code_point))
    {
        return 0;
    }
    return 1;
}

//
// Returns the columns of text with every code point measured on its own by per_code_point_width.
//
pub fn per_code_point_text_width(
    comptime Unit: type,
    input: []const Unit,
    exclude_ansi: bool,
    ambiguous_as_wide: bool,
) usize {
    var width: usize = 0;
    var index: usize = 0;
    while (index < input.len) {
        if (exclude_ansi and bun_ansi.is_escape_character(input[index])) {
            index = bun_ansi.consume_ansi(Unit, input, index);
            continue;
        }
        var decoded: Decoded = .{ .code_point = input[index], .length = 1 };
        if (Unit == u16) {
            decoded = decode_utf16(input, index);
        }
        width += per_code_point_width(decoded.code_point, ambiguous_as_wide);
        index += decoded.length;
    }
    return width;
}

test {
    _ = @import("bun-ansi-width.test.zig");
}
