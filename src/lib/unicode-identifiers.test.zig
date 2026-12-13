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

//
// Checks the two properties against each other over every code point: each ID_Start code point is
// also ID_Continue, as Unicode defines them, so a name that starts with a character can go on with
// it too.
//
test "is_id_continue holds for every code point is_id_start holds for" {
    var code_point: u21 = 0;
    while (true) : (code_point += 1) {
        if (unicode_identifiers.is_id_start(code_point)) {
            try testing.expect(unicode_identifiers.is_id_continue(code_point));
        }
        if (code_point == 0x10FFFF) {
            break;
        }
    }
}

//
// Checks both properties refuse every ASCII code point, letters and digits included, because the
// tables cover only code points outside ASCII and the tokenizer decides ASCII names itself.
//
test "is_id_start and is_id_continue refuse every ASCII code point" {
    var code_point: u21 = 0;
    while (code_point < 0x80) : (code_point += 1) {
        try testing.expect(!unicode_identifiers.is_id_start(code_point));
        try testing.expect(!unicode_identifiers.is_id_continue(code_point));
    }
}
