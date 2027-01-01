//
// Unicode case mapping for String.prototype.toUpperCase/toLowerCase (22.1.3.28, 22.1.3.30) and
// Canonicalize (22.2.2.7.3) for the regexp engine. The tables are generated into
// unicode-case-tables.zig by scripts/gen-unicode-case.mjs.
//

const tables = @import("unicode-case-tables.zig");

pub const MapRange = tables.MapRange;
pub const Special = tables.Special;
pub const PropertyRange = tables.PropertyRange;

//
// A full case mapping: one to three code points.
//
pub const Mapping = struct {
    points: [3]u21,
    length: u8,

    pub fn slice(self: *const Mapping) []const u21 {
        return self.points[0..self.length];
    }
};

//
// Maps a code point through a range table, or returns it unchanged.
//
pub fn map_range(ranges: []const MapRange, code_point: u21) u21 {
    var low: usize = 0;
    var high: usize = ranges.len;
    while (low < high) {
        const middle = (low + high) / 2;
        if (ranges[middle].first <= code_point) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    if (low == 0) {
        return code_point;
    }
    const range = ranges[low - 1];
    const offset = code_point - range.first;
    if (offset % range.stride != 0 or offset / range.stride >= range.count) {
        return code_point;
    }
    return @intCast(@as(i32, code_point) + range.delta);
}

//
// The multi-code-point mapping of a code point, if the list has one.
//
pub fn find_special(list: []const Special, code_point: u21) ?Special {
    var low: usize = 0;
    var high: usize = list.len;
    while (low < high) {
        const middle = (low + high) / 2;
        if (list[middle].code_point == code_point) {
            return list[middle];
        }
        if (list[middle].code_point < code_point) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return null;
}

//
// Whether a code point is in a sorted list of property ranges.
//
pub fn in_ranges(ranges: []const PropertyRange, code_point: u21) bool {
    var low: usize = 0;
    var high: usize = ranges.len;
    while (low < high) {
        const middle = (low + high) / 2;
        if (code_point < ranges[middle].first) {
            high = middle;
        } else if (code_point > ranges[middle].last) {
            low = middle + 1;
        } else {
            return true;
        }
    }
    return false;
}

fn full(special: []const Special, ranges: []const MapRange, code_point: u21) Mapping {
    if (find_special(special, code_point)) |found| {
        return .{ .points = found.points, .length = found.length };
    }
    return .{ .points = .{ map_range(ranges, code_point), 0, 0 }, .length = 1 };
}

// The full upper case of a code point (UnicodeData plus unconditional SpecialCasing).
pub fn to_upper(code_point: u21) Mapping {
    return full(&tables.upper_special, &tables.upper_ranges, code_point);
}

// The full lower case of a code point, without the Final_Sigma context.
pub fn to_lower(code_point: u21) Mapping {
    return full(&tables.lower_special, &tables.lower_ranges, code_point);
}

// The simple (single code point) upper case; code points with only a full mapping are kept.
pub fn simple_upper(code_point: u21) u21 {
    return map_range(&tables.upper_ranges, code_point);
}

// The simple (single code point) lower case.
pub fn simple_lower(code_point: u21) u21 {
    return map_range(&tables.lower_ranges, code_point);
}

// Simple case folding: one representative of each /iu equivalence class.
pub fn simple_fold(code_point: u21) u21 {
    return map_range(&tables.fold_ranges, code_point);
}

pub fn is_cased(code_point: u21) bool {
    return in_ranges(&tables.cased_ranges, code_point);
}

pub fn is_case_ignorable(code_point: u21) bool {
    return in_ranges(&tables.case_ignorable_ranges, code_point);
}

//
// Canonicalize (22.2.2.7.3): simple case folding when unicode sets are in use, else the
// toUpperCase rule that keeps characters whose upper case is not one code unit or would
// move outside ASCII.
//
pub fn canonicalize(code_point: u21, unicode: bool) u21 {
    if (unicode) {
        return simple_fold(code_point);
    }
    const mapped = to_upper(code_point);
    if (mapped.length != 1 or mapped.points[0] > 0xFFFF) {
        return code_point;
    }
    if (code_point >= 128 and mapped.points[0] < 128) {
        return code_point;
    }
    return mapped.points[0];
}

//
// The code points whose Canonicalize is `folded`, other than itself: the inverse of the mapping
// tables, which a class under the i flag looks for. At most eight code points share one.
//
pub const Variants = struct {
    points: [8]u21 = undefined,
    count: usize = 0,

    pub fn slice(variants: *const Variants) []const u21 {
        return variants.points[0..variants.count];
    }
};

pub fn variants_of(folded: u21, unicode: bool) Variants {
    const ranges: []const MapRange = if (unicode) &tables.fold_ranges else &tables.upper_ranges;
    var variants: Variants = .{};
    for (ranges) |range| {
        const code_point = @as(i32, folded) - range.delta;
        const offset = code_point - range.first;
        if (offset < 0 or @rem(offset, range.stride) != 0 or @divExact(offset, range.stride) >= range.count) {
            continue;
        }
        // The tables map some code points that Canonicalize leaves alone.
        if (code_point != folded and canonicalize(@intCast(code_point), unicode) == folded) {
            variants.points[variants.count] = @intCast(code_point);
            variants.count += 1;
        }
    }
    return variants;
}

fn is_high(unit: u16) bool {
    return unit >= 0xD800 and unit <= 0xDBFF;
}

fn is_low(unit: u16) bool {
    return unit >= 0xDC00 and unit <= 0xDFFF;
}

fn pair(high: u16, low: u16) u21 {
    return 0x10000 + ((@as(u21, high) - 0xD800) << 10) + (@as(u21, low) - 0xDC00);
}

//
// The Final_Sigma condition (Unicode table 3-17) for the unit at position: a cased letter
// before it, past case-ignorable characters, and none after it.
//
pub fn is_final_sigma(units: []const u16, position: usize) bool {
    var index = position;
    var cased_before = false;
    while (index > 0) {
        var code_point: u21 = units[index - 1];
        index -= 1;
        if (is_low(units[index]) and index > 0 and is_high(units[index - 1])) {
            code_point = pair(units[index - 1], units[index]);
            index -= 1;
        }
        if (!is_case_ignorable(code_point)) {
            cased_before = is_cased(code_point);
            break;
        }
    }
    if (!cased_before) {
        return false;
    }
    index = position + 1;
    while (index < units.len) {
        var code_point: u21 = units[index];
        index += 1;
        if (is_high(units[index - 1]) and index < units.len and is_low(units[index])) {
            code_point = pair(units[index - 1], units[index]);
            index += 1;
        }
        if (!is_case_ignorable(code_point)) {
            return !is_cased(code_point);
        }
    }
    return true;
}

test {
    _ = @import("unicode-case.test.zig");
}
