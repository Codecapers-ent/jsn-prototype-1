//
// An HdrHistogram: counts of recorded integers in buckets whose width grows with the value, so
// that each count is kept to a set number of significant figures. This is the part of
// HdrHistogram_c (node v26.15.0's deps/histogram/src/hdr_histogram.c) node's histograms use,
// translated to Zig: the bucket layout, recording, adding, the minimum, maximum, mean,
// standard deviation and value at a percentile, and the iterators over every bucket, over the
// recorded buckets and over the percentiles. node-histogram.zig keeps a histogram's header
// and counts in an ArrayBuffer and works on them through a View.
//
// The atomic and AVX2 versions of the C code, its normalizing index offset (always 0 for a
// histogram node makes) and its printing are left out.
//

const std = @import("std");

const assert = std.debug.assert;

//
// The largest signed 64-bit integer, C's INT64_MAX.
//
pub const int64_max: i64 = std.math.maxInt(i64);

//
// The fields of struct hdr_histogram, without the counts, which follow it in memory.
//
pub const Header = extern struct {
    lowest_discernible_value: i64,
    highest_trackable_value: i64,
    unit_magnitude: i32,
    significant_figures: i32,
    sub_bucket_half_count_magnitude: i32,
    sub_bucket_half_count: i32,
    sub_bucket_mask: i64,
    sub_bucket_count: i32,
    bucket_count: i32,
    min_value: i64,
    max_value: i64,
    counts_len: i32,
    padding: i32 = 0,
    total_count: i64,
};

//
// A histogram: its header and its counts.
//
pub const View = struct {
    header: *Header,
    counts: []i64,
};

//
// The bucket layout of a histogram, hdr_calculate_bucket_config's result, or null for options
// it rejects.
//
pub fn calculate_bucket_config(lowest: i64, highest: i64, significant_figures: i32) ?Header {
    if (lowest < 1 or significant_figures < 1 or 5 < significant_figures or lowest > @divTrunc(highest, 2)) {
        return null;
    }
    const largest_single_unit: i64 = 2 * power(10, significant_figures);
    const sub_bucket_count_magnitude: i32 = @intFromFloat(@ceil(@log(@as(f64, @floatFromInt(largest_single_unit))) / @log(2.0)));
    const sub_bucket_half_count_magnitude: i32 = @max(sub_bucket_count_magnitude, 1) - 1;
    const unit_magnitude: i32 = @intFromFloat(@log(@as(f64, @floatFromInt(lowest))) / @log(2.0));
    const sub_bucket_count: i32 = @as(i32, 1) << @intCast(sub_bucket_half_count_magnitude + 1);
    if (unit_magnitude + sub_bucket_half_count_magnitude > 61) {
        return null;
    }
    const sub_bucket_mask: i64 = @as(i64, sub_bucket_count - 1) << @intCast(unit_magnitude);
    const bucket_count = buckets_needed_to_cover_value(highest, sub_bucket_count, unit_magnitude);
    return .{
        .lowest_discernible_value = lowest,
        .highest_trackable_value = highest,
        .unit_magnitude = unit_magnitude,
        .significant_figures = significant_figures,
        .sub_bucket_half_count_magnitude = sub_bucket_half_count_magnitude,
        .sub_bucket_half_count = @divExact(sub_bucket_count, 2),
        .sub_bucket_mask = sub_bucket_mask,
        .sub_bucket_count = sub_bucket_count,
        .bucket_count = bucket_count,
        .min_value = int64_max,
        .max_value = 0,
        .counts_len = (bucket_count + 1) * @divExact(sub_bucket_count, 2),
        .total_count = 0,
    };
}

//
// Returns base to the power exp, as the C code's power does.
//
pub fn power(base: i64, exp: i64) i64 {
    var result: i64 = 1;
    var left = exp;
    while (left > 0) : (left -= 1) {
        result *= base;
    }
    return result;
}

//
// The number of buckets that reach `value`.
//
pub fn buckets_needed_to_cover_value(value: i64, sub_bucket_count: i32, unit_magnitude: i32) i32 {
    var smallest_untrackable: i64 = @as(i64, sub_bucket_count) << @intCast(unit_magnitude);
    var needed: i32 = 1;
    while (smallest_untrackable <= value) {
        if (smallest_untrackable > @divTrunc(int64_max, 2)) {
            return needed + 1;
        }
        smallest_untrackable <<= 1;
        needed += 1;
    }
    return needed;
}

//
// Empties a histogram, hdr_reset.
//
pub fn reset(h: View) void {
    h.header.total_count = 0;
    h.header.min_value = int64_max;
    h.header.max_value = 0;
    @memset(h.counts, 0);
}

pub fn get_bucket_index(header: *const Header, value: i64) i32 {
    const bits: u64 = @bitCast(value | header.sub_bucket_mask);
    const pow2ceiling: i32 = 64 - @as(i32, @clz(bits));
    return pow2ceiling - header.unit_magnitude - (header.sub_bucket_half_count_magnitude + 1);
}

pub fn get_sub_bucket_index(value: i64, bucket_index: i32, unit_magnitude: i32) i32 {
    return @truncate(value >> @intCast(bucket_index + unit_magnitude));
}

pub fn counts_index(header: *const Header, bucket_index: i32, sub_bucket_index: i32) i32 {
    const bucket_base_index = (bucket_index + 1) << @intCast(header.sub_bucket_half_count_magnitude);
    return bucket_base_index + (sub_bucket_index - header.sub_bucket_half_count);
}

pub fn value_from_index(bucket_index: i32, sub_bucket_index: i32, unit_magnitude: i32) i64 {
    return @as(i64, sub_bucket_index) << @intCast(bucket_index + unit_magnitude);
}

//
// The index in the counts of the bucket `value` falls in.
//
pub fn counts_index_for(header: *const Header, value: i64) i32 {
    const bucket_index = get_bucket_index(header, value);
    const sub_bucket_index = get_sub_bucket_index(value, bucket_index, header.unit_magnitude);
    return counts_index(header, bucket_index, sub_bucket_index);
}

//
// The lowest value of the bucket at `index`, hdr_value_at_index.
//
pub fn value_at_index(header: *const Header, index: i32) i64 {
    var bucket_index = (index >> @intCast(header.sub_bucket_half_count_magnitude)) - 1;
    var sub_bucket_index = (index & (header.sub_bucket_half_count - 1)) + header.sub_bucket_half_count;
    if (bucket_index < 0) {
        sub_bucket_index -= header.sub_bucket_half_count;
        bucket_index = 0;
    }
    return value_from_index(bucket_index, sub_bucket_index, header.unit_magnitude);
}

//
// The width of the bucket `value` falls in, hdr_size_of_equivalent_value_range.
//
pub fn size_of_equivalent_value_range(header: *const Header, value: i64) i64 {
    const bucket_index = get_bucket_index(header, value);
    const sub_bucket_index = get_sub_bucket_index(value, bucket_index, header.unit_magnitude);
    return size_given_indices(header, bucket_index, sub_bucket_index);
}

pub fn size_given_indices(header: *const Header, bucket_index: i32, sub_bucket_index: i32) i64 {
    const adjusted = if (sub_bucket_index >= header.sub_bucket_count) bucket_index + 1 else bucket_index;
    return @as(i64, 1) << @intCast(header.unit_magnitude + adjusted);
}

pub fn lowest_equivalent_value(header: *const Header, value: i64) i64 {
    const bucket_index = get_bucket_index(header, value);
    const sub_bucket_index = get_sub_bucket_index(value, bucket_index, header.unit_magnitude);
    return value_from_index(bucket_index, sub_bucket_index, header.unit_magnitude);
}

//
// The highest value of the bucket `value` falls in, saturating at INT64_MAX.
//
pub fn highest_equivalent_value(header: *const Header, value: i64) i64 {
    const low = lowest_equivalent_value(header, value);
    const size = size_of_equivalent_value_range(header, value);
    if (low > int64_max - size) {
        return int64_max;
    }
    return low + size - 1;
}

//
// The middle of the bucket `value` falls in, hdr_median_equivalent_value.
//
pub fn median_equivalent_value(header: *const Header, value: i64) i64 {
    return lowest_equivalent_value(header, value) + (size_of_equivalent_value_range(header, value) >> 1);
}

//
// Recalculates the total count, minimum and maximum from the counts, as
// hdr_reset_internal_counters does after the counts change directly.
//
pub fn reset_internal_counters(h: View) void {
    var min_non_zero_index: i32 = -1;
    var max_index: i32 = -1;
    var observed_total: i64 = 0;
    for (h.counts, 0..) |count, position| {
        if (count > 0) {
            const index: i32 = @intCast(position);
            observed_total = if (count > int64_max - observed_total) int64_max else observed_total + count;
            max_index = index;
            if (min_non_zero_index == -1 and index != 0) {
                min_non_zero_index = index;
            }
        }
    }
    h.header.max_value = if (max_index == -1) 0 else highest_equivalent_value(h.header, value_at_index(h.header, max_index));
    h.header.min_value = if (min_non_zero_index == -1) int64_max else value_at_index(h.header, min_non_zero_index);
    h.header.total_count = observed_total;
}

//
// Adds `count` to the bucket of `value`, hdr_record_values; false when the value is out of
// the histogram's range or the count is negative.
//
pub fn record_values(h: View, value: i64, count: i64) bool {
    if (count < 0 or value < 0 or h.header.highest_trackable_value < value) {
        return false;
    }
    const index = counts_index_for(h.header, value);
    if (index < 0 or index >= h.header.counts_len) {
        return false;
    }
    h.counts[@intCast(index)] += count;
    h.header.total_count += count;
    if (value > h.header.max_value) {
        h.header.max_value = value;
    }
    if (value != 0 and value < h.header.min_value) {
        h.header.min_value = value;
    }
    return true;
}

pub fn record_value(h: View, value: i64) bool {
    return record_values(h, value, 1);
}

//
// Records `value` and, for a value past `expected_interval`, the values a stalled recorder
// would have missed at each interval below it, hdr_record_corrected_value.
//
pub fn record_corrected_value(h: View, value: i64, expected_interval: i64) bool {
    if (!record_values(h, value, 1)) {
        return false;
    }
    if (expected_interval <= 0 or value <= expected_interval) {
        return true;
    }
    var missing = value - expected_interval;
    while (missing >= expected_interval) : (missing -= expected_interval) {
        if (!record_values(h, missing, 1)) {
            return false;
        }
    }
    return true;
}

//
// Adds the recorded values of `from` to `h`, returning how many fell outside `h`'s range,
// hdr_add.
//
pub fn add(h: View, from: View) i64 {
    var dropped: i64 = 0;
    var iter = Iter.init_recorded(from);
    while (iter.next()) {
        if (!record_values(h, iter.value, iter.count)) {
            dropped += iter.count;
        }
    }
    return dropped;
}

pub fn max(h: View) i64 {
    if (h.header.max_value == 0) {
        return 0;
    }
    return highest_equivalent_value(h.header, h.header.max_value);
}

pub fn min(h: View) i64 {
    if (count_at_index(h, 0) > 0) {
        return 0;
    }
    if (h.header.min_value == int64_max) {
        return int64_max;
    }
    return lowest_equivalent_value(h.header, h.header.min_value);
}

pub fn count_at_index(h: View, index: i32) i64 {
    if (index < 0 or index >= h.header.counts_len) {
        return 0;
    }
    return h.counts[@intCast(index)];
}

//
// The count in the bucket of `value`, hdr_count_at_value.
//
pub fn count_at_value(h: View, value: i64) i64 {
    if (value < 0) {
        return 0;
    }
    return count_at_index(h, counts_index_for(h.header, value));
}

//
// The value at a percentile from 0 to 100, hdr_value_at_percentile: the highest value of the
// bucket the percentile's count reaches, or the lowest for percentile 0.
//
pub fn value_at_percentile(h: View, percentile: f64) i64 {
    const requested = if (percentile < 100.0) percentile else 100.0;
    const total: f64 = @floatFromInt(h.header.total_count);
    var count_at_percentile: i64 = to_int64((requested / 100) * total + 0.5);
    count_at_percentile = @max(count_at_percentile, 1);
    var found: i64 = 0;
    var running: i64 = 0;
    for (h.counts, 0..) |count, position| {
        running += count;
        if (running >= count_at_percentile) {
            found = value_at_index(h.header, @intCast(position));
            break;
        }
    }
    if (percentile == 0.0) {
        return lowest_equivalent_value(h.header, found);
    }
    return highest_equivalent_value(h.header, found);
}

//
// The mean of the recorded values, each taken as the middle of its bucket; NaN when there
// are none.
//
pub fn mean(h: View) f64 {
    var total: f64 = 0;
    var count: i64 = 0;
    var iter = Iter.init(h);
    while (count < h.header.total_count and iter.next()) {
        if (iter.count != 0) {
            count += iter.count;
            total += @as(f64, @floatFromInt(iter.count)) * @as(f64, @floatFromInt(median_equivalent_value(h.header, iter.value)));
        }
    }
    return total / @as(f64, @floatFromInt(h.header.total_count));
}

//
// The standard deviation of the recorded values, each taken as the middle of its bucket.
//
pub fn stddev(h: View) f64 {
    const average = mean(h);
    var total: f64 = 0;
    var iter = Iter.init(h);
    while (iter.next()) {
        if (iter.count != 0) {
            const deviation = @as(f64, @floatFromInt(median_equivalent_value(h.header, iter.value))) - average;
            total += deviation * deviation * @as(f64, @floatFromInt(iter.count));
        }
    }
    return @sqrt(total / @as(f64, @floatFromInt(h.header.total_count)));
}

//
// Converts a double to a signed 64-bit integer as C's cast does for a value in range,
// saturating for one out of range and giving 0 for NaN, where C's cast is undefined.
//
pub fn to_int64(value: f64) i64 {
    if (std.math.isNan(value)) {
        return 0;
    }
    if (value >= 9223372036854775807.0) {
        return int64_max;
    }
    if (value <= -9223372036854775808.0) {
        return std.math.minInt(i64);
    }
    return @intFromFloat(value);
}

//
// An iterator over a histogram's buckets, struct hdr_iter, in one of three kinds: every
// bucket up to the last recorded value, the recorded buckets, or the percentiles.
//
pub const Iter = struct {
    h: View,
    kind: enum { all, recorded, percentiles },
    counts_index: i32 = -1,
    total_count: i64,
    count: i64 = 0,
    cumulative_count: i64 = 0,
    value: i64 = 0,
    highest_equivalent_value: i64 = 0,
    lowest_equivalent_value: i64 = 0,
    median_equivalent_value: i64 = 0,
    value_iterated_from: i64 = 0,
    value_iterated_to: i64 = 0,
    seen_last_value: bool = false,
    ticks_per_half_distance: i32 = 0,
    percentile_to_iterate_to: f64 = 0,
    percentile: f64 = 0,

    //
    // An iterator over every bucket, hdr_iter_init.
    //
    pub fn init(h: View) Iter {
        return .{ .h = h, .kind = .all, .total_count = h.header.total_count };
    }

    //
    // An iterator over the buckets with a count, hdr_iter_recorded_init.
    //
    pub fn init_recorded(h: View) Iter {
        return .{ .h = h, .kind = .recorded, .total_count = h.header.total_count };
    }

    //
    // An iterator over the percentiles, halving the distance to 100 every
    // `ticks_per_half_distance` steps, hdr_iter_percentile_init.
    //
    pub fn init_percentiles(h: View, ticks_per_half_distance: i32) Iter {
        return .{
            .h = h,
            .kind = .percentiles,
            .total_count = h.header.total_count,
            .ticks_per_half_distance = ticks_per_half_distance,
        };
    }

    //
    // Moves to the next step of the iterator's kind; false when there is none.
    //
    pub fn next(iter: *Iter) bool {
        return switch (iter.kind) {
            .all => iter.all_values_next(),
            .recorded => iter.recorded_next(),
            .percentiles => iter.percentile_next(),
        };
    }

    pub fn has_next(iter: *const Iter) bool {
        return iter.cumulative_count < iter.total_count;
    }

    //
    // Moves to the next bucket and reads its count and values, move_next.
    //
    pub fn move_next(iter: *Iter) bool {
        iter.counts_index += 1;
        if (iter.counts_index >= iter.h.header.counts_len) {
            return false;
        }
        const header = iter.h.header;
        iter.count = iter.h.counts[@intCast(iter.counts_index)];
        iter.cumulative_count += iter.count;
        const value = value_at_index(header, iter.counts_index);
        const bucket_index = get_bucket_index(header, value);
        const sub_bucket_index = get_sub_bucket_index(value, bucket_index, header.unit_magnitude);
        const low = value_from_index(bucket_index, sub_bucket_index, header.unit_magnitude);
        const size = size_given_indices(header, bucket_index, sub_bucket_index);
        iter.lowest_equivalent_value = low;
        iter.value = value;
        iter.highest_equivalent_value = if (low > int64_max - size) int64_max else low + size - 1;
        iter.median_equivalent_value = low + (size >> 1);
        return true;
    }

    pub fn basic_next(iter: *Iter) bool {
        if (!iter.has_next() or iter.counts_index >= iter.h.header.counts_len) {
            return false;
        }
        _ = iter.move_next();
        return true;
    }

    pub fn update_iterated_values(iter: *Iter, new_value: i64) void {
        iter.value_iterated_from = iter.value_iterated_to;
        iter.value_iterated_to = new_value;
    }

    pub fn all_values_next(iter: *Iter) bool {
        const result = iter.move_next();
        if (result) {
            iter.update_iterated_values(iter.value);
        }
        return result;
    }

    pub fn recorded_next(iter: *Iter) bool {
        while (iter.basic_next()) {
            if (iter.count != 0) {
                iter.update_iterated_values(iter.value);
                return true;
            }
        }
        return false;
    }

    //
    // Moves to the next percentile step, percentile_iter_next; the last step is 100.
    //
    pub fn percentile_next(iter: *Iter) bool {
        if (!iter.has_next()) {
            if (iter.seen_last_value) {
                return false;
            }
            iter.seen_last_value = true;
            iter.percentile = 100.0;
            return true;
        }
        if (iter.counts_index == -1 and !iter.basic_next()) {
            return false;
        }
        while (true) {
            const current = (100.0 * @as(f64, @floatFromInt(iter.cumulative_count))) / @as(f64, @floatFromInt(iter.h.header.total_count));
            if (iter.count != 0 and iter.percentile_to_iterate_to <= current) {
                iter.update_iterated_values(highest_equivalent_value(iter.h.header, iter.value));
                iter.percentile = iter.percentile_to_iterate_to;
                const temp: i64 = to_int64(@log(100 / (100.0 - iter.percentile_to_iterate_to)) / @log(2.0)) +| 1;
                const half_distance: i64 = to_int64(std.math.pow(f64, 2, @floatFromInt(temp)));
                const reporting_ticks = @as(i64, iter.ticks_per_half_distance) *| half_distance;
                iter.percentile_to_iterate_to += 100.0 / @as(f64, @floatFromInt(reporting_ticks));
                return true;
            }
            if (!iter.basic_next()) {
                break;
            }
        }
        return true;
    }
};

test {
    _ = @import("hdr-histogram.test.zig");
}
