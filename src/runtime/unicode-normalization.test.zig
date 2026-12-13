//
// Tests of unicode-normalization.zig: the generated tables are sorted and consistent.
//

const std = @import("std");
const tables = @import("unicode-normalization.zig");

const testing = std.testing;

fn expect_entries_sorted(entries: []const u64, data_length: usize) !void {
    var previous: u64 = 0;
    for (entries) |entry| {
        try testing.expect(entry >> 32 > previous >> 32 or previous == 0);
        const offset = (entry >> 8) & 0xFFFFFF;
        const length = entry & 0xFF;
        try testing.expect(length > 0);
        try testing.expect(offset + length <= data_length);
        previous = entry;
    }
}

test "decomposition entries are sorted by code point and point into their data" {
    try expect_entries_sorted(&tables.canonical_entries, tables.canonical_data.len);
    try expect_entries_sorted(&tables.compatibility_entries, tables.compatibility_data.len);
}

test "class ranges are sorted, disjoint and nonzero" {
    var previous_last: u21 = 0;
    for (tables.class_ranges, 0..) |range, index| {
        try testing.expect(range.first <= range.last);
        try testing.expect(range.rank > 0);
        if (index > 0) {
            try testing.expect(range.first > previous_last);
        }
        previous_last = range.last;
    }
}

test "composition keys are sorted and pair with a value" {
    try testing.expectEqual(tables.composition_keys.len, tables.composition_values.len);
    for (tables.composition_keys[1..], 1..) |key, index| {
        try testing.expect(key > tables.composition_keys[index - 1]);
    }
}
