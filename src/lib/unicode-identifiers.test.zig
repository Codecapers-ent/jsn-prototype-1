const std = @import("std");
const testing = std.testing;
const unicode_identifiers = @import("unicode-identifiers.zig");

test "in_ranges finds code points inside, at both ends and between ranges" {
    const ranges = [_]unicode_identifiers.Range{
        .{ .first = 0x100, .last = 0x105 },
        .{ .first = 0x200, .last = 0x200 },
        .{ .first = 0x300, .last = 0x310 },
    };
    try testing.expect(unicode_identifiers.in_ranges(&ranges, 0x100));
    try testing.expect(unicode_identifiers.in_ranges(&ranges, 0x105));
    try testing.expect(unicode_identifiers.in_ranges(&ranges, 0x200));
    try testing.expect(unicode_identifiers.in_ranges(&ranges, 0x30A));
    try testing.expect(!unicode_identifiers.in_ranges(&ranges, 0xFF));
    try testing.expect(!unicode_identifiers.in_ranges(&ranges, 0x106));
    try testing.expect(!unicode_identifiers.in_ranges(&ranges, 0x311));
    try testing.expect(!unicode_identifiers.in_ranges(ranges[0..0], 0x100));
}

test "is_id_start accepts letters and rejects marks, digits and pattern syntax" {
    try testing.expect(unicode_identifiers.is_id_start(0xE9));
    try testing.expect(unicode_identifiers.is_id_start(0x3B1));
    try testing.expect(unicode_identifiers.is_id_start(0x4E00));
    try testing.expect(unicode_identifiers.is_id_start(0x1D400));
    try testing.expect(unicode_identifiers.is_id_start(0x2118));
    try testing.expect(!unicode_identifiers.is_id_start(0x300));
    try testing.expect(!unicode_identifiers.is_id_start(0x660));
    try testing.expect(!unicode_identifiers.is_id_start(0x2E2F));
    try testing.expect(!unicode_identifiers.is_id_start(0x180E));
    try testing.expect(!unicode_identifiers.is_id_start(0xA0));
}

test "is_id_continue accepts marks and digits and rejects pattern syntax" {
    try testing.expect(unicode_identifiers.is_id_continue(0xE9));
    try testing.expect(unicode_identifiers.is_id_continue(0x300));
    try testing.expect(unicode_identifiers.is_id_continue(0x660));
    try testing.expect(unicode_identifiers.is_id_continue(0xB7));
    try testing.expect(!unicode_identifiers.is_id_continue(0x2E2F));
    try testing.expect(unicode_identifiers.is_id_continue(0x200C));
    try testing.expect(!unicode_identifiers.is_id_continue(0x10FFFF));
}
