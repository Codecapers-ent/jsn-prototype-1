//
// Tests for hdr-histogram.zig, against the values node v26.15.0 gives for the same records.
//

const std = @import("std");
const hdr = @import("hdr-histogram.zig");

const testing = std.testing;

//
// A histogram made with an allocator, as hdr_init makes one.
//
const Owned = struct {
    header: hdr.Header,
    counts: []i64,

    pub fn view(owned: *Owned) hdr.View {
        return .{ .header = &owned.header, .counts = owned.counts };
    }
};

fn make(lowest: i64, highest: i64, figures: i32) !Owned {
    const header = hdr.calculate_bucket_config(lowest, highest, figures) orelse return error.TestBadConfig;
    const counts = try testing.allocator.alloc(i64, @intCast(header.counts_len));
    @memset(counts, 0);
    return .{ .header = header, .counts = counts };
}

const max_safe_integer: i64 = 9007199254740991;

test "the bucket layout follows the range and significant figures" {
    const owned = try make(1, max_safe_integer, 3);
    defer testing.allocator.free(owned.counts);
    try testing.expectEqual(@as(i32, 2048), owned.header.sub_bucket_count);
    try testing.expectEqual(@as(i32, 0), owned.header.unit_magnitude);
    try testing.expectEqual(@as(i32, 43), owned.header.bucket_count);
    try testing.expectEqual(@as(i32, 45056), owned.header.counts_len);
    try testing.expect(hdr.calculate_bucket_config(0, 100, 3) == null);
    try testing.expect(hdr.calculate_bucket_config(1, 100, 6) == null);
    try testing.expect(hdr.calculate_bucket_config(60, 100, 3) == null);
    try testing.expect(hdr.calculate_bucket_config(1 << 61, hdr.int64_max, 5) == null);
    try testing.expectEqual(@as(i32, 2), hdr.buckets_needed_to_cover_value(hdr.int64_max, 1 << 22, 40));
}

test "recorded values give node's minimum, maximum, mean, deviation and percentiles" {
    var owned = try make(1, max_safe_integer, 3);
    defer testing.allocator.free(owned.counts);
    const h = owned.view();
    try testing.expectEqual(hdr.int64_max, hdr.min(h));
    try testing.expectEqual(@as(i64, 0), hdr.max(h));
    try testing.expect(std.math.isNan(hdr.mean(h)));
    for ([_]i64{ 1, 2, 3, 1000, 2047, 2048, 2049, 123456, 1000000000000 }) |value| {
        try testing.expect(hdr.record_value(h, value));
    }
    try testing.expect(!hdr.record_value(h, -1));
    try testing.expect(!hdr.record_value(h, max_safe_integer + 1));
    try testing.expectEqual(@as(i64, 9), h.header.total_count);
    try testing.expectEqual(@as(i64, 1), hdr.min(h));
    try testing.expectEqual(@as(i64, 1000190509055), hdr.max(h));
    try testing.expectEqual(@as(f64, 111102467137.66667), hdr.mean(h));
    try testing.expectEqual(@as(f64, 314245185490.53955), hdr.stddev(h));
    try testing.expectEqual(@as(i64, 2047), hdr.value_at_percentile(h, 50));
    try testing.expectEqual(@as(i64, 1000190509055), hdr.value_at_percentile(h, 99.9));
    try testing.expectEqual(@as(i64, 1), hdr.value_at_percentile(h, 0));
    try testing.expectEqual(@as(i64, 2), hdr.count_at_value(h, 2049));
    try testing.expectEqual(@as(i64, 0), hdr.count_at_value(h, -5));

    const expected = [_]struct { f64, i64 }{
        .{ 0, 1 },
        .{ 50, 2047 },
        .{ 75, 2048 },
        .{ 87.5, 123456 },
        .{ 93.75, 999653638144 },
        .{ 100, 999653638144 },
    };
    var iter = hdr.Iter.init_percentiles(h, 1);
    var step: usize = 0;
    while (iter.next()) : (step += 1) {
        try testing.expectEqual(expected[step][0], iter.percentile);
        try testing.expectEqual(expected[step][1], iter.value);
    }
    try testing.expectEqual(expected.len, step);

    hdr.reset(h);
    try testing.expectEqual(@as(i64, 0), h.header.total_count);
    try testing.expectEqual(@as(i64, 0), hdr.value_at_percentile(h, 50));
}

test "a zero, corrected values, adding and recounting" {
    var owned = try make(1, 100, 3);
    defer testing.allocator.free(owned.counts);
    const h = owned.view();
    try testing.expect(hdr.record_value(h, 0));
    try testing.expectEqual(@as(i64, 0), hdr.min(h));
    try testing.expect(hdr.record_corrected_value(h, 10, 3));
    try testing.expectEqual(@as(i64, 4), h.header.total_count);
    try testing.expect(hdr.record_corrected_value(h, 2, 3));
    try testing.expect(!hdr.record_corrected_value(h, 101, 3));
    try testing.expect(!hdr.record_values(h, 1, -1));

    var other_owned = try make(1, 1000, 3);
    defer testing.allocator.free(other_owned.counts);
    const other = other_owned.view();
    try testing.expect(hdr.record_value(other, 50));
    try testing.expect(hdr.record_value(other, 500));
    try testing.expectEqual(@as(i64, 1), hdr.add(h, other));
    try testing.expectEqual(@as(i64, 6), h.header.total_count);
    try testing.expectEqual(@as(i64, 50), hdr.max(h));

    h.counts[@intCast(hdr.counts_index_for(h.header, 50))] = 0;
    hdr.reset_internal_counters(h);
    try testing.expectEqual(@as(i64, 5), h.header.total_count);
    try testing.expectEqual(@as(i64, 10), hdr.max(h));
    try testing.expectEqual(@as(i64, 2), h.header.min_value);
    hdr.reset(h);
    hdr.reset_internal_counters(h);
    try testing.expectEqual(hdr.int64_max, h.header.min_value);
}

test "the iterators walk every bucket and the recorded ones" {
    var owned = try make(1, 1000, 2);
    defer testing.allocator.free(owned.counts);
    const h = owned.view();
    try testing.expect(hdr.record_value(h, 3));
    try testing.expect(hdr.record_value(h, 300));
    var recorded = hdr.Iter.init_recorded(h);
    try testing.expect(recorded.next());
    try testing.expectEqual(@as(i64, 3), recorded.value);
    try testing.expect(recorded.next());
    try testing.expectEqual(@as(i64, 300), recorded.value);
    try testing.expectEqual(@as(i64, 301), recorded.highest_equivalent_value);
    try testing.expectEqual(@as(i64, 301), recorded.median_equivalent_value);
    try testing.expect(!recorded.next());
    var all = hdr.Iter.init(h);
    var steps: usize = 0;
    while (all.next()) {
        steps += 1;
    }
    try testing.expectEqual(@as(usize, @intCast(h.header.counts_len)), steps);
    try testing.expectEqual(@as(i64, 302), hdr.size_of_equivalent_value_range(h.header, 300) + 300);
    try testing.expectEqual(@as(i64, 0), hdr.to_int64(std.math.nan(f64)));
    try testing.expectEqual(hdr.int64_max, hdr.to_int64(1e30));
    try testing.expectEqual(std.math.minInt(i64), hdr.to_int64(-1e30));
}
