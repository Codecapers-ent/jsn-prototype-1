//
// International domain names: ada::idna of deps/ada/ada.cpp in node v26.15.0, translated function
// by function. to_ascii and to_unicode are what node's URL, url.domainToASCII and
// url.domainToUnicode use. The tables are ada's, in node-idna-tables.zig. Its normalization to
// form C is the one String.prototype.normalize has, which gives the same text by the standard.
// docs/url.md explains domains.
//

const std = @import("std");
const string_methods = @import("string-methods.zig");
const tables = @import("node-idna-tables.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const assert = std.debug.assert;

//
// The longest domain either function takes, in bytes.
//
const max_domain_input_bytes: usize = 16384;

//
// The layout of the mapping tables and the results they hold besides an index.
//
const idna_block_bits = 6;
const idna_block_size = 64;
const idna_block_mask = 63;
const idna_valid: u16 = 0xffff;
const idna_disallowed: u16 = 0xfffe;
const idna_ignored: u16 = 0;
const idna_bool_flag: u16 = 0x8000;
const idna_low_range_end: u21 = 0x33480;
const idna_high_ignored_start: u21 = 0xe0100;
const idna_high_ignored_end: u21 = 0xe01f0;

//
// idna_lookup(cp): idna_valid, idna_disallowed, or the index of the mapping, which is empty for an
// ignored code point.
//
fn idna_lookup(point: u21) u16 {
    if (point < idna_low_range_end) {
        const block = tables.idna_stage1[point >> idna_block_bits];
        if (block & idna_bool_flag != 0) {
            const bit = @as(u32, block & ~idna_bool_flag) * idna_block_size + (point & idna_block_mask);
            const is_valid = tables.idna_bool_blocks[bit >> 6] >> @intCast(bit & 63) & 1 != 0;
            return if (is_valid) idna_valid else idna_disallowed;
        }
        return tables.idna_stage2[block + (point & idna_block_mask)];
    }
    if (point >= idna_high_ignored_start and point < idna_high_ignored_end) {
        return idna_ignored;
    }
    return idna_disallowed;
}

//
// map(input, out): each code point mapped, or null when one is not allowed.
//
fn map(allocator: Allocator, input: []const u21) Allocator.Error!?ArrayList(u21) {
    var out: ArrayList(u21) = .empty;
    errdefer out.deinit(allocator);
    for (input) |point| {
        const status = idna_lookup(point);
        if (status == idna_disallowed) {
            out.deinit(allocator);
            return null;
        }
        if (status == idna_valid) {
            try out.append(allocator, point);
            continue;
        }
        const mapping = std.mem.sliceTo(tables.idna_utf8_mappings[status..], 0);
        var points = std.unicode.Utf8View.initUnchecked(mapping).iterator();
        while (points.nextCodepoint()) |mapped| {
            try out.append(allocator, mapped);
        }
    }
    return out;
}

//
// normalize(input): the text in Unicode Normalization Form C.
//
fn normalize(allocator: Allocator, input: *ArrayList(u21)) Allocator.Error!void {
    if (is_ascii(input.items)) {
        return;
    }
    var units: ArrayList(u16) = .empty;
    defer units.deinit(allocator);
    for (input.items) |point| {
        if (point < 0x10000) {
            try units.append(allocator, @intCast(point));
        } else {
            const offset = point - 0x10000;
            try units.append(allocator, @intCast(0xD800 + (offset >> 10)));
            try units.append(allocator, @intCast(0xDC00 + (offset & 0x3FF)));
        }
    }
    const normalized = try string_methods.normalize_units(allocator, units.items, false, true);
    defer allocator.free(normalized);
    input.clearRetainingCapacity();
    // No surrogate is a valid code point of a mapped name, so the pairs are whole.
    var points = std.unicode.Utf16LeIterator.init(normalized);
    while (points.nextCodepoint() catch unreachable) |point| {
        try input.append(allocator, point);
    }
}

fn is_ascii(points: []const u21) bool {
    for (points) |point| {
        if (point >= 0x80) {
            return false;
        }
    }
    return true;
}

//
// The parameters of punycode, RFC 3492.
//
const base: i32 = 36;
const tmin: i32 = 1;
const tmax: i32 = 26;
const skew: i32 = 38;
const damp: i32 = 700;
const initial_bias: i32 = 72;
const initial_n: u32 = 128;
const max_int: i32 = 0x7fffffff;

fn char_to_digit_value(value: u8) i32 {
    return switch (value) {
        'a'...'z' => value - 'a',
        '0'...'9' => @as(i32, value - '0') + 26,
        else => -1,
    };
}

fn digit_to_char(digit: i32) u8 {
    return @intCast(if (digit < 26) digit + 97 else digit + 22);
}

fn adapt(given: i32, n: i32, first_time: bool) i32 {
    var d = if (first_time) @divTrunc(given, damp) else @divTrunc(given, 2);
    d += @divTrunc(d, n);
    var k: i32 = 0;
    while (d > ((base - tmin) * tmax) / 2) {
        d = @divTrunc(d, base - tmin);
        k += base;
    }
    return k + @divTrunc((base - tmin + 1) * d, d + skew);
}

fn threshold(k: i32, bias: i32) i32 {
    return if (k <= bias) tmin else if (k >= bias + tmax) tmax else k - bias;
}

//
// punycode_to_utf32(input, out): the text a label stands for, without its xn--, or null when it is
// not punycode.
//
fn punycode_to_utf32(allocator: Allocator, input: []const u8) Allocator.Error!?ArrayList(u21) {
    var out: ArrayList(u21) = .empty;
    errdefer out.deinit(allocator);
    if (!try read_punycode(allocator, input, &out)) {
        out.deinit(allocator);
        return null;
    }
    return out;
}

fn read_punycode(allocator: Allocator, given: []const u8, out: *ArrayList(u21)) Allocator.Error!bool {
    var input = given;
    var n: u32 = initial_n;
    var i: i32 = 0;
    var bias: i32 = initial_bias;
    if (std.mem.lastIndexOfScalar(u8, input, '-')) |end_of_ascii| {
        for (input[0..end_of_ascii]) |byte| {
            if (byte >= 0x80) {
                return false;
            }
            try out.append(allocator, byte);
        }
        input = input[end_of_ascii + 1 ..];
    }
    while (input.len > 0) {
        const old_i = i;
        var w: i32 = 1;
        var k: i32 = base;
        while (true) : (k += base) {
            if (input.len == 0) {
                return false;
            }
            const digit = char_to_digit_value(input[0]);
            input = input[1..];
            if (digit < 0) {
                return false;
            }
            if (digit > @divTrunc(max_int - i, w)) {
                return false;
            }
            i += digit * w;
            const t = threshold(k, bias);
            if (digit < t) {
                break;
            }
            if (w > @divTrunc(max_int, base - t)) {
                return false;
            }
            w *= base - t;
        }
        const count: i32 = @intCast(out.items.len + 1);
        bias = adapt(i - old_i, count, old_i == 0);
        if (@divTrunc(i, count) > max_int - @as(i32, @intCast(n))) {
            return false;
        }
        n += @intCast(@divTrunc(i, count));
        i = @rem(i, count);
        // ada keeps a number past Unicode here, and its mapping then refuses it.
        if (n < 0x80 or n > 0x10ffff) {
            return false;
        }
        try out.insert(allocator, @intCast(i), @intCast(n));
        i += 1;
    }
    // A label whose text is another xn-- label is refused.
    return !std.mem.startsWith(u21, out.items, &.{ 'x', 'n', '-', '-' });
}

//
// utf32_to_punycode(input, out): appends the punycode of a label, or gives false.
//
fn utf32_to_punycode(allocator: Allocator, input: []const u21, out: *ArrayList(u8)) Allocator.Error!bool {
    var n: u32 = initial_n;
    var d: i32 = 0;
    var bias: i32 = initial_bias;
    var h: i32 = 0;
    for (input) |point| {
        if (point < 0x80) {
            h += 1;
            try out.append(allocator, @intCast(point));
        }
        if (point > 0x10ffff or (point >= 0xd800 and point < 0xe000)) {
            return false;
        }
    }
    const b = h;
    if (b > 0) {
        try out.append(allocator, '-');
    }
    while (h < input.len) {
        var m: u32 = 0x10ffff;
        for (input) |point| {
            if (point >= n and point < m) {
                m = point;
            }
        }
        if (@as(i32, @intCast(m - n)) > @divTrunc(max_int - d, h + 1)) {
            return false;
        }
        d += @as(i32, @intCast(m - n)) * (h + 1);
        n = m;
        for (input) |point| {
            if (point < n) {
                if (d == max_int) {
                    return false;
                }
                d += 1;
            }
            if (point == n) {
                var q = d;
                var k: i32 = base;
                while (true) : (k += base) {
                    const t = threshold(k, bias);
                    if (q < t) {
                        break;
                    }
                    try out.append(allocator, digit_to_char(t + @rem(q - t, base - t)));
                    q = @divTrunc(q - t, base - t);
                }
                try out.append(allocator, digit_to_char(q));
                bias = adapt(d, h + 1, h == b);
                d = 0;
                h += 1;
            }
        }
        d += 1;
        n += 1;
    }
    return true;
}

//
// The bidirectional classes, numbered as the tables have them.
//
const Direction = enum(u8) { NONE, BN, CS, ES, ON, EN, L, R, NSM, AL, AN, ET, WS, RLO, LRO, PDF, RLE, RLI, FSI, PDI, LRI, B, S, LRE };

fn find_direction(point: u21) Direction {
    const at = std.sort.lowerBound(u21, &tables.dir_final, point, struct {
        fn compare(wanted: u21, final: u21) std.math.Order {
            return std.math.order(wanted, final);
        }
    }.compare);
    if (at == tables.dir_final.len or point < tables.dir_start[at]) {
        return .NONE;
    }
    return @enumFromInt(tables.dir_value[at]);
}

fn is_combining_mark(point: u21) bool {
    var index: usize = 0;
    while (index < tables.combining_flat.len) : (index += 2) {
        if (point <= tables.combining_flat[index + 1]) {
            return point >= tables.combining_flat[index];
        }
    }
    return false;
}

//
// The marks that let a joiner follow them, and the letters by how they join.
//
const virama = [_]u21{
    0x094d,  0x09cd,  0x0a4d,  0x0acd,  0x0b4d,  0x0bcd,  0x0c4d,  0x0ccd,  0x0d3b,  0x0d3c,  0x0d4d,  0x0dca,
    0x0e3a,  0x0eba,  0x0f84,  0x1039,  0x103a,  0x1714,  0x1734,  0x17d2,  0x1a60,  0x1b44,  0x1baa,  0x1bab,
    0x1bf2,  0x1bf3,  0x2d7f,  0xa806,  0xa82c,  0xa8c4,  0xa953,  0xa9c0,  0xaaf6,  0xabed,  0x10a3f, 0x11046,
    0x1107f, 0x110b9, 0x11133, 0x11134, 0x111c0, 0x11235, 0x112ea, 0x1134d, 0x11442, 0x114c2, 0x115bf, 0x1163f,
    0x116b6, 0x1172b, 0x11839, 0x1193d, 0x1193e, 0x119e0, 0x11a34, 0x11a47, 0x11a99, 0x11c3f, 0x11d44, 0x11d45,
    0x11d97,
};
const joining_r = [_]u21{
    0x622, 0x623, 0x624, 0x625, 0x627, 0x629, 0x62f, 0x630, 0x631, 0x632, 0x648, 0x671,
    0x672, 0x673, 0x675, 0x676, 0x677, 0x688, 0x689, 0x68a, 0x68b, 0x68c, 0x68d, 0x68e,
    0x68f, 0x690, 0x691, 0x692, 0x693, 0x694, 0x695, 0x696, 0x697, 0x698, 0x699, 0x6c0,
    0x6c3, 0x6c4, 0x6c5, 0x6c6, 0x6c7, 0x6c8, 0x6c9, 0x6ca, 0x6cb, 0x6cd, 0x6cf, 0x6d2,
    0x6d3, 0x6d5, 0x6ee, 0x6ef, 0x710, 0x715, 0x716, 0x717, 0x718, 0x719, 0x71e, 0x728,
    0x72a, 0x72c, 0x72f, 0x74d, 0x759, 0x75a, 0x75b, 0x854, 0x8aa, 0x8ab, 0x8ac,
};
const joining_l = [_]u21{0xa872};
const joining_d = [_]u21{
    0x620,  0x626,  0x628,  0x62a,  0x62b,  0x62c,  0x62d,  0x62e,  0x633,  0x634,  0x635,  0x636,
    0x637,  0x638,  0x639,  0x63a,  0x63b,  0x63c,  0x63d,  0x63e,  0x63f,  0x641,  0x642,  0x643,
    0x644,  0x645,  0x646,  0x647,  0x649,  0x64a,  0x66e,  0x66f,  0x678,  0x679,  0x67a,  0x67b,
    0x67c,  0x67d,  0x67e,  0x67f,  0x680,  0x681,  0x682,  0x683,  0x684,  0x685,  0x686,  0x687,
    0x69a,  0x69b,  0x69c,  0x69d,  0x69e,  0x69f,  0x6a0,  0x6a1,  0x6a2,  0x6a3,  0x6a4,  0x6a5,
    0x6a6,  0x6a7,  0x6a8,  0x6a9,  0x6aa,  0x6ab,  0x6ac,  0x6ad,  0x6ae,  0x6af,  0x6b0,  0x6b1,
    0x6b2,  0x6b3,  0x6b4,  0x6b5,  0x6b6,  0x6b7,  0x6b8,  0x6b9,  0x6ba,  0x6bb,  0x6bc,  0x6bd,
    0x6be,  0x6bf,  0x6c1,  0x6c2,  0x6cc,  0x6ce,  0x6d0,  0x6d1,  0x6fa,  0x6fb,  0x6fc,  0x6ff,
    0x712,  0x713,  0x714,  0x71a,  0x71b,  0x71c,  0x71d,  0x71f,  0x720,  0x721,  0x722,  0x723,
    0x724,  0x725,  0x726,  0x727,  0x729,  0x72b,  0x72d,  0x72e,  0x74e,  0x74f,  0x750,  0x751,
    0x752,  0x753,  0x754,  0x755,  0x756,  0x757,  0x758,  0x75c,  0x75d,  0x75e,  0x75f,  0x760,
    0x761,  0x762,  0x763,  0x764,  0x765,  0x766,  0x850,  0x851,  0x852,  0x853,  0x855,  0x8a0,
    0x8a2,  0x8a3,  0x8a4,  0x8a5,  0x8a6,  0x8a7,  0x8a8,  0x8a9,  0x1807, 0x1820, 0x1821, 0x1822,
    0x1823, 0x1824, 0x1825, 0x1826, 0x1827, 0x1828, 0x1829, 0x182a, 0x182b, 0x182c, 0x182d, 0x182e,
    0x182f, 0x1830, 0x1831, 0x1832, 0x1833, 0x1834, 0x1835, 0x1836, 0x1837, 0x1838, 0x1839, 0x183a,
    0x183b, 0x183c, 0x183d, 0x183e, 0x183f, 0x1840, 0x1841, 0x1842, 0x1843, 0x1844, 0x1845, 0x1846,
    0x1847, 0x1848, 0x1849, 0x184a, 0x184b, 0x184c, 0x184d, 0x184e, 0x184f, 0x1850, 0x1851, 0x1852,
    0x1853, 0x1854, 0x1855, 0x1856, 0x1857, 0x1858, 0x1859, 0x185a, 0x185b, 0x185c, 0x185d, 0x185e,
    0x185f, 0x1860, 0x1861, 0x1862, 0x1863, 0x1864, 0x1865, 0x1866, 0x1867, 0x1868, 0x1869, 0x186a,
    0x186b, 0x186c, 0x186d, 0x186e, 0x186f, 0x1870, 0x1871, 0x1872, 0x1873, 0x1874, 0x1875, 0x1876,
    0x1877, 0x1887, 0x1888, 0x1889, 0x188a, 0x188b, 0x188c, 0x188d, 0x188e, 0x188f, 0x1890, 0x1891,
    0x1892, 0x1893, 0x1894, 0x1895, 0x1896, 0x1897, 0x1898, 0x1899, 0x189a, 0x189b, 0x189c, 0x189d,
    0x189e, 0x189f, 0x18a0, 0x18a1, 0x18a2, 0x18a3, 0x18a4, 0x18a5, 0x18a6, 0x18a7, 0x18a8, 0x18aa,
    0xa840, 0xa841, 0xa842, 0xa843, 0xa844, 0xa845, 0xa846, 0xa847, 0xa848, 0xa849, 0xa84a, 0xa84b,
    0xa84c, 0xa84d, 0xa84e, 0xa84f, 0xa850, 0xa851, 0xa852, 0xa853, 0xa854, 0xa855, 0xa856, 0xa857,
    0xa858, 0xa859, 0xa85a, 0xa85b, 0xa85c, 0xa85d, 0xa85e, 0xa85f, 0xa860, 0xa861, 0xa862, 0xa863,
    0xa864, 0xa865, 0xa866, 0xa867, 0xa868, 0xa869, 0xa86a, 0xa86b, 0xa86c, 0xa86d, 0xa86e, 0xa86f,
    0xa870, 0xa871,
};

fn holds(points: []const u21, point: u21) bool {
    return std.mem.indexOfScalar(u21, points, point) != null;
}

//
// is_label_valid(label): UTS #46's validity criteria that the mapping and the normalization don't
// settle: no combining mark first, the rules for joiners and the rule for bidirectional names.
//
fn is_label_valid(label: []const u21) bool {
    if (label.len == 0) {
        return true;
    }
    if (is_combining_mark(label[0])) {
        return false;
    }
    for (label, 0..) |point, index| {
        if (point == 0x200c) {
            if (index > 0 and holds(&virama, label[index - 1])) {
                return true;
            }
            if (index == 0 or index + 1 >= label.len) {
                return false;
            }
            var before = false;
            for (label[0..index]) |other| {
                before = before or holds(&joining_l, other) or holds(&joining_d, other);
            }
            var after = false;
            for (label[index + 1 ..]) |other| {
                after = after or holds(&joining_r, other) or holds(&joining_d, other);
            }
            return before and after;
        }
        if (point == 0x200d) {
            return index > 0 and holds(&virama, label[index - 1]);
        }
    }
    // find_last_not_of_nsm
    var end = label.len;
    while (end > 0 and find_direction(label[end - 1]) == .NSM) {
        end -= 1;
    }
    if (end == 0) {
        return false;
    }
    // is_rtl_label
    for (label) |point| {
        switch (find_direction(point)) {
            .R, .AL, .AN => break,
            else => {},
        }
    } else return true;
    const last = find_direction(label[end - 1]);
    switch (find_direction(label[0])) {
        .L => {
            for (label[0..end]) |point| {
                switch (find_direction(point)) {
                    .L, .EN, .ES, .CS, .ET, .ON, .BN, .NSM => {},
                    else => return false,
                }
            }
            return last == .L or last == .EN;
        },
        .R, .AL => {
            var has_an = false;
            var has_en = false;
            for (label[0..end]) |point| {
                switch (find_direction(point)) {
                    .EN => has_en = true,
                    .AN => has_an = true,
                    .R, .AL, .ES, .CS, .ET, .ON, .BN, .NSM => {},
                    else => return false,
                }
                if (has_an and has_en) {
                    return false;
                }
            }
            return last == .R or last == .AL or last == .AN or last == .EN;
        },
        else => return false,
    }
}

//
// What a decoded xn-- label must be: more than ASCII, unchanged by the mapping and by the
// normalization, and a valid label.
//
fn is_decoded_label_valid(allocator: Allocator, decoded: []const u21) Allocator.Error!bool {
    if (is_ascii(decoded)) {
        return false;
    }
    var mapped = try map(allocator, decoded) orelse return false;
    defer mapped.deinit(allocator);
    if (!std.mem.eql(u21, mapped.items, decoded)) {
        return false;
    }
    try normalize(allocator, &mapped);
    return std.mem.eql(u21, mapped.items, decoded) and is_label_valid(decoded);
}

//
// to_ascii(input): the ASCII form of a domain, owned by the caller, or null when it has none. A
// domain in ASCII is only put in lower case, as the URL standard has it.
//
pub fn to_ascii(allocator: Allocator, domain: []const u8) Allocator.Error!?[]u8 {
    if (domain.len > max_domain_input_bytes) {
        return null;
    }
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    if (!try append_ascii(allocator, domain, &out)) {
        out.deinit(allocator);
        return null;
    }
    return try out.toOwnedSlice(allocator);
}

fn append_ascii(allocator: Allocator, domain: []const u8, out: *ArrayList(u8)) Allocator.Error!bool {
    var working: ArrayList(u21) = .empty;
    defer working.deinit(allocator);
    const view = std.unicode.Utf8View.init(domain) catch return false;
    var points = view.iterator();
    while (points.nextCodepoint()) |point| {
        try working.append(allocator, point);
    }
    if (is_ascii(working.items)) {
        for (domain) |byte| {
            try out.append(allocator, std.ascii.toLower(byte));
        }
        return true;
    }
    var mapped = try map(allocator, working.items) orelse return false;
    defer mapped.deinit(allocator);
    try normalize(allocator, &mapped);
    var labels = std.mem.splitScalar(u21, mapped.items, '.');
    var first = true;
    while (labels.next()) |label| {
        if (!first) {
            try out.append(allocator, '.');
        }
        first = false;
        const is_ace = std.mem.startsWith(u21, label, &.{ 'x', 'n', '-', '-' });
        if (!is_ascii(label)) {
            if (is_ace or !is_label_valid(label)) {
                return false;
            }
            try out.appendSlice(allocator, "xn--");
            if (!try utf32_to_punycode(allocator, label, out)) {
                return false;
            }
            continue;
        }
        const start = out.items.len;
        for (label) |point| {
            try out.append(allocator, @intCast(point));
        }
        if (is_ace) {
            var decoded = try punycode_to_utf32(allocator, out.items[start + 4 ..]) orelse return false;
            defer decoded.deinit(allocator);
            if (!try is_decoded_label_valid(allocator, decoded.items)) {
                return false;
            }
        }
    }
    return true;
}

//
// to_unicode(input): the domain with each xn-- label that is a valid one decoded, owned by the
// caller. It never fails: any other label stands as it is.
//
pub fn to_unicode(allocator: Allocator, domain: []const u8) Allocator.Error![]u8 {
    if (domain.len > max_domain_input_bytes) {
        return allocator.dupe(u8, domain);
    }
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var labels = std.mem.splitScalar(u8, domain, '.');
    var first = true;
    while (labels.next()) |label| {
        if (!first) {
            try out.append(allocator, '.');
        }
        first = false;
        if (!try append_decoded(allocator, label, &out)) {
            try out.appendSlice(allocator, label);
        }
    }
    return out.toOwnedSlice(allocator);
}

//
// Appends an xn-- label decoded, giving false when it is not one or stands as it is.
//
fn append_decoded(allocator: Allocator, label: []const u8, out: *ArrayList(u8)) Allocator.Error!bool {
    if (!std.mem.startsWith(u8, label, "xn--")) {
        return false;
    }
    var decoded = try punycode_to_utf32(allocator, label[4..]) orelse return false;
    defer decoded.deinit(allocator);
    if (!try is_decoded_label_valid(allocator, decoded.items)) {
        return false;
    }
    for (decoded.items) |point| {
        var buffer: [4]u8 = undefined;
        // A valid label holds no surrogate.
        const length = std.unicode.utf8Encode(point, &buffer) catch unreachable;
        try out.appendSlice(allocator, buffer[0..length]);
    }
    return true;
}

test {
    _ = @import("node-idna.test.zig");
}
