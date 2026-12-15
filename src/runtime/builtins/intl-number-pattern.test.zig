const std = @import("std");
const decimal = @import("intl-decimal.zig");
const pattern = @import("intl-number-pattern.zig");

const Settings = pattern.Settings;

fn expect_format(settings: Settings, number: f64, expected: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const value = try decimal.from_number(arena, number);
    const formatted = try pattern.format(arena, &settings, &value);
    const parts = try pattern.parts_of(arena, &formatted);
    try std.testing.expectEqualStrings(expected, try pattern.text_of(arena, parts.items));
}

fn expect_range(settings: Settings, start: f64, end: f64, expected: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const first = try pattern.format(arena, &settings, &try decimal.from_number(arena, start));
    const second = try pattern.format(arena, &settings, &try decimal.from_number(arena, end));
    // Numbers are equal before rounding when they compare equal as doubles.
    const parts = try pattern.range_parts(arena, &first, &second, start == end);
    try std.testing.expectEqualStrings(expected, try pattern.text_of(arena, parts.items));
}

fn unit(name: []const u8) Settings {
    const found = pattern.parse_unit(name).?;
    return .{ .style = .unit, .unit = found[0], .per_unit = found[1] };
}

test "decimals group by three and round to three fraction digits" {
    try expect_format(.{}, 1234567.891234, "1,234,567.891");
    try expect_format(.{}, -0.0, "-0");
    try expect_format(.{ .grouping = .min2 }, 1234, "1234");
    try expect_format(.{ .grouping = .min2 }, 12345, "12,345");
    try expect_format(.{}, std.math.nan(f64), "NaN");
    try expect_format(.{}, -std.math.inf(f64), "-\u{221E}");
}

test "currencies, percents and units" {
    try expect_format(.{ .style = .currency, .digits = .{ .minimum_fraction = 2, .maximum_fraction = 2 } }, 1234.5, "$1,234.50");
    try expect_format(.{ .style = .currency, .currency = "CHF".*, .digits = .{ .minimum_fraction = 2, .maximum_fraction = 2 } }, -1, "-CHF\u{00A0}1.00");
    try expect_format(.{ .style = .currency, .currency_sign = .accounting, .digits = .{ .minimum_fraction = 2, .maximum_fraction = 2 } }, -1, "($1.00)");
    try expect_format(.{ .style = .currency, .currency_display = .name, .digits = .{ .minimum_fraction = 0, .maximum_fraction = 0 } }, 1, "1 US dollar");
    try expect_format(.{ .style = .percent, .digits = .{ .maximum_fraction = 0 } }, 0.256, "26%");
    var meters = unit("meter");
    meters.unit_display = .long;
    try expect_format(meters, 1, "1 meter");
    try expect_format(meters, 2, "2 meters");
    try expect_format(unit("kilometer-per-hour"), 50, "50 km/h");
}

test "compact, scientific and engineering notation" {
    const compact: Settings = .{ .notation = .compact, .grouping = .min2, .digits = .{ .maximum_fraction = 0, .maximum_significant = 2, .rounding_type = .more_precision } };
    try expect_format(compact, 1234, "1.2K");
    try expect_format(compact, 999999, "1M");
    try expect_format(compact, 1.5e16, "15,000T");
    try expect_format(.{ .notation = .scientific }, 0.0001234, "1.234E-4");
    try expect_format(.{ .notation = .engineering }, 12345, "12.345E3");
}

test "ranges share what both sides write the same" {
    try expect_range(.{}, 1, 2, "1\u{2013}2");
    try expect_range(.{}, -1, 2, "-1 \u{2013} 2");
    try expect_range(.{ .style = .currency, .digits = .{ .minimum_fraction = 2, .maximum_fraction = 2 } }, 1, 2, "$1.00 \u{2013} $2.00");
    try expect_range(.{ .style = .currency, .currency = "CHF".*, .digits = .{ .minimum_fraction = 2, .maximum_fraction = 2 } }, 2, 3, "CHF\u{00A0}2.00\u{2013}3.00");
    try expect_range(.{}, 1, 1.0001, "~1");
    try expect_range(.{ .notation = .scientific }, 1000, 2000, "1E3 \u{2013} 2E3");
}

test "plural categories" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]struct { f64, pattern.PluralCategory }{ .{ 1, .one }, .{ 2, .two }, .{ 3, .few }, .{ 11, .other }, .{ 22, .two }, .{ 113, .other }, .{ 1.5, .other } }) |case| {
        const formatted = try pattern.format(arena, &Settings{}, &try decimal.from_number(arena, case[0]));
        try std.testing.expectEqual(case[1], pattern.ordinal_category(&formatted));
    }
}
