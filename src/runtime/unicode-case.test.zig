//
// Tests of unicode-case.zig: full and simple case mappings, folding, Canonicalize and the
// Final_Sigma context.
//

const std = @import("std");
const unicode_case = @import("unicode-case.zig");
const tables = @import("unicode-case-tables.zig");

const testing = std.testing;

fn expect_mapping(expected: []const u21, mapping: unicode_case.Mapping) !void {
    try testing.expectEqualSlices(u21, expected, mapping.slice());
}

test "the generated tables are sorted" {
    for ([_][]const unicode_case.MapRange{ &tables.upper_ranges, &tables.lower_ranges, &tables.fold_ranges }) |ranges| {
        var previous_end: u32 = 0;
        for (ranges) |range| {
            try testing.expect(range.first >= previous_end);
            try testing.expect(range.count > 0 and (range.stride == 1 or range.stride == 2));
            previous_end = @as(u32, range.first) + (range.count - 1) * @as(u32, range.stride) + 1;
        }
    }
    for ([_][]const unicode_case.Special{ &tables.upper_special, &tables.lower_special }) |list| {
        for (list[1..], 0..) |entry, index| {
            try testing.expect(entry.code_point > list[index].code_point);
        }
    }
    for ([_][]const unicode_case.PropertyRange{ &tables.cased_ranges, &tables.case_ignorable_ranges }) |ranges| {
        for (ranges[1..], 0..) |range, index| {
            try testing.expect(range.first > ranges[index].last + 1 and range.first <= range.last);
        }
    }
}

test "to_upper applies simple and unconditional special mappings" {
    try expect_mapping(&.{'A'}, unicode_case.to_upper('a'));
    try expect_mapping(&.{'1'}, unicode_case.to_upper('1'));
    try expect_mapping(&.{ 'S', 'S' }, unicode_case.to_upper(0xDF));
    try expect_mapping(&.{ 0x2BC, 'N' }, unicode_case.to_upper(0x149));
    try expect_mapping(&.{ 'F', 'F', 'I' }, unicode_case.to_upper(0xFB03));
    try expect_mapping(&.{ 0x399, 0x308, 0x301 }, unicode_case.to_upper(0x390));
    try expect_mapping(&.{0x178}, unicode_case.to_upper(0xFF));
    try expect_mapping(&.{0x10400}, unicode_case.to_upper(0x10428));
    try expect_mapping(&.{0x1E921}, unicode_case.to_upper(0x1E943));
    try expect_mapping(&.{0x10FFFF}, unicode_case.to_upper(0x10FFFF));
}

test "to_lower maps capitals and keeps the dotted capital I as two code points" {
    try expect_mapping(&.{'z'}, unicode_case.to_lower('Z'));
    try expect_mapping(&.{ 'i', 0x307 }, unicode_case.to_lower(0x130));
    try expect_mapping(&.{0x3C3}, unicode_case.to_lower(0x3A3));
    try expect_mapping(&.{0x10428}, unicode_case.to_lower(0x10400));
    try expect_mapping(&.{0x2D00}, unicode_case.to_lower(0x10A0));
    try expect_mapping(&.{0}, unicode_case.to_lower(0));
}

test "simple mappings and folding" {
    try testing.expectEqual(@as(u21, 'K'), unicode_case.simple_upper('k'));
    try testing.expectEqual(@as(u21, 0xDF), unicode_case.simple_upper(0xDF));
    try testing.expectEqual(@as(u21, 'k'), unicode_case.simple_lower(0x212A));
    try testing.expectEqual(@as(u21, 'k'), unicode_case.simple_fold(0x212A));
    try testing.expectEqual(@as(u21, 'k'), unicode_case.simple_fold('K'));
    try testing.expectEqual(@as(u21, 's'), unicode_case.simple_fold(0x17F));
    try testing.expectEqual(@as(u21, 0xDF), unicode_case.simple_fold(0x1E9E));
    try testing.expectEqual(unicode_case.simple_fold(0x3C2), unicode_case.simple_fold(0x3A3));
    try testing.expectEqual(unicode_case.simple_fold(0x345), unicode_case.simple_fold(0x1FBE));
    try testing.expectEqual(unicode_case.simple_fold(0x1FD3), unicode_case.simple_fold(0x390));
    try testing.expectEqual(unicode_case.simple_fold(0x13F8), unicode_case.simple_fold(0x13F0));
    try testing.expectEqual(unicode_case.simple_fold(0xAB70), unicode_case.simple_fold(0x13A0));
    try testing.expectEqual(@as(u21, '!'), unicode_case.simple_fold('!'));
    try testing.expectEqual(@as(u21, 0x101), unicode_case.simple_fold(0x100));
    try testing.expectEqual(@as(u21, 0x101), unicode_case.simple_fold(0x101));
}

test "Canonicalize follows simple folding with unicode and toUpperCase without" {
    try testing.expectEqual(@as(u21, 'a'), unicode_case.canonicalize('A', true));
    try testing.expectEqual(@as(u21, 's'), unicode_case.canonicalize(0x17F, true));
    try testing.expectEqual(@as(u21, 'A'), unicode_case.canonicalize('a', false));
    try testing.expectEqual(@as(u21, 0xDF), unicode_case.canonicalize(0xDF, false));
    try testing.expectEqual(@as(u21, 0x17F), unicode_case.canonicalize(0x17F, false));
    try testing.expectEqual(@as(u21, 0x131), unicode_case.canonicalize(0x131, false));
    try testing.expectEqual(@as(u21, 0x212A), unicode_case.canonicalize(0x212A, false));
    try testing.expectEqual(@as(u21, 0x178), unicode_case.canonicalize(0xFF, false));
    try testing.expectEqual(@as(u21, 0x3A3), unicode_case.canonicalize(0x3C2, false));
    try testing.expectEqual(@as(u21, 0x10428), unicode_case.canonicalize(0x10428, false));
    try testing.expectEqual(@as(u21, 0xD800), unicode_case.canonicalize(0xD800, false));
}

test "property lookups" {
    try testing.expect(unicode_case.is_cased('a'));
    try testing.expect(unicode_case.is_cased(0x10400));
    try testing.expect(!unicode_case.is_cased('1'));
    try testing.expect(!unicode_case.is_cased(0x10FFFF));
    try testing.expect(unicode_case.is_case_ignorable('.'));
    try testing.expect(unicode_case.is_case_ignorable(0x301));
    try testing.expect(!unicode_case.is_case_ignorable('a'));
    try testing.expect(!unicode_case.is_case_ignorable(0));
}

test "map_range and find_special edge cases" {
    try testing.expectEqual(@as(u21, 0), unicode_case.map_range(&tables.upper_ranges, 0));
    try testing.expectEqual(@as(u21, 0x100), unicode_case.map_range(&tables.upper_ranges, 0x100));
    try testing.expect(unicode_case.find_special(&tables.upper_special, 'a') == null);
    try testing.expect(unicode_case.find_special(&tables.upper_special, 0x10FFFF) == null);
    try testing.expect(unicode_case.find_special(&tables.upper_special, 0xDF) != null);
    try testing.expect(unicode_case.find_special(&tables.lower_special, 0x130) != null);
}

fn final(units: []const u16, position: usize) bool {
    return unicode_case.is_final_sigma(units, position);
}

test "Final_Sigma context" {
    try testing.expect(final(&.{ 'A', 0x3A3 }, 1));
    try testing.expect(!final(&.{0x3A3}, 0));
    try testing.expect(!final(&.{ 'A', 0x3A3, 'B' }, 1));
    try testing.expect(final(&.{ 'A', 0x3A3, ' ', 'B' }, 1));
    try testing.expect(final(&.{ 'A', '.', 0x3A3 }, 2));
    try testing.expect(final(&.{ 'A', 0x301, 0x3A3, '.' }, 2));
    try testing.expect(!final(&.{ 'A', 0x3A3, '.', 'b' }, 1));
    try testing.expect(!final(&.{ '1', 0x3A3 }, 1));
    try testing.expect(!final(&.{ '.', 0x3A3 }, 1));
    // Surrogate pairs: Deseret letters are cased.
    try testing.expect(final(&.{ 0xD801, 0xDC00, 0x3A3 }, 2));
    try testing.expect(!final(&.{ 'A', 0x3A3, 0xD801, 0xDC28 }, 1));
    // Lone surrogates are neither cased nor case-ignorable.
    try testing.expect(!final(&.{ 0xDC00, 0x3A3 }, 1));
    try testing.expect(!final(&.{ 'x', 0xDC00, 0x3A3 }, 2));
    try testing.expect(final(&.{ 'A', 0x3A3, 0xD800 }, 1));
    try testing.expect(final(&.{ 'A', 0x3A3, 0xD800, 'b' }, 1));
}

test "variants_of gives back every code point Canonicalize maps to another" {
    for ([_]bool{ false, true }) |unicode| {
        for (0..0x20000) |index| {
            const code_point: u21 = @intCast(index);
            const folded = unicode_case.canonicalize(code_point, unicode);
            if (folded == code_point) continue;
            const variants = unicode_case.variants_of(folded, unicode);
            try testing.expect(std.mem.indexOfScalar(u21, variants.slice(), code_point) != null);
        }
    }
    const kelvin = unicode_case.variants_of('k', true);
    try testing.expectEqual(@as(usize, 2), kelvin.slice().len);
    try testing.expectEqual(@as(usize, 1), unicode_case.variants_of('K', false).slice().len);
    try testing.expectEqual(@as(usize, 0), unicode_case.variants_of('1', false).slice().len);
}
