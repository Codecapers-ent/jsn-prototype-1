//
// Tests for intl-number-format.zig: the constructor, its options and the format methods through
// the shared test runtime.
//

const std = @import("std");
const array = @import("../array.zig");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const call = test_runtime.call;
const text = test_runtime.text;
const number = test_runtime.number;
const Runtime = @import("../runtime-state.zig").Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

fn options_of(rt: *Runtime, pairs: []const [2][]const u8) !Value {
    const options = object.create_plain_object(rt);
    for (pairs) |pair| {
        try object.set_property(rt, options, object.key_from_bytes(rt, pair[0]), text(rt, pair[1]));
    }
    return options;
}

fn format(rt: *Runtime, made: Value, value: Value) test_runtime.Outcome {
    const formatter = test_runtime.call_getter(rt, "Intl.NumberFormat.prototype.format", made);
    return test_runtime.outcome_of(rt, @import("../function.zig").call(rt, formatter.value, undefined_value, &.{value}));
}

test "format writes decimals, currencies and units" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const plain = test_runtime.construct(rt, "Intl.NumberFormat", &.{text(rt, "en")}).value;
    try test_runtime.expect_text(rt, format(rt, plain, number(1234.5678)), "1,234.568");
    try test_runtime.expect_text(rt, format(rt, plain, text(rt, " 12345678901234567890.5 ")), "12,345,678,901,234,567,890.5");
    const euros = test_runtime.construct(rt, "Intl.NumberFormat", &.{ undefined_value, try options_of(rt, &.{ .{ "style", "currency" }, .{ "currency", "eur" }, .{ "currencySign", "accounting" } }) }).value;
    try test_runtime.expect_unicode_text(rt, format(rt, euros, number(-3)), "(\u{20AC}3.00)");
    const speed = test_runtime.construct(rt, "Intl.NumberFormat", &.{ undefined_value, try options_of(rt, &.{ .{ "style", "unit" }, .{ "unit", "mile-per-hour" }, .{ "unitDisplay", "long" } }) }).value;
    try test_runtime.expect_text(rt, format(rt, speed, number(1)), "1 mile per hour");
    try test_runtime.expect_unicode_text(rt, call(rt, "Intl.NumberFormat.prototype.formatRange", speed, &.{ number(1), number(2) }), "1\u{2013}2 miles per hour");
    const parts = try test_runtime.call_value(rt, "Intl.NumberFormat.prototype.formatToParts", plain, &.{number(-1.5)});
    try testing.expectEqual(@as(usize, 4), array.dense_elements_of(parts).len);
    const ranges = try test_runtime.call_value(rt, "Intl.NumberFormat.prototype.formatRangeToParts", plain, &.{ number(1), number(1) });
    try testing.expectEqual(@as(usize, 2), array.dense_elements_of(ranges).len);
}

test "bad options, bad ranges and other receivers throw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.NumberFormat", &.{ undefined_value, try options_of(rt, &.{.{ "style", "currency" }}) }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.NumberFormat", &.{ undefined_value, try options_of(rt, &.{.{ "currency", "US" }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.NumberFormat", &.{ undefined_value, try options_of(rt, &.{.{ "unit", "furlong" }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.NumberFormat", &.{ undefined_value, try options_of(rt, &.{.{ "roundingIncrement", "3" }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.NumberFormat", &.{ undefined_value, try options_of(rt, &.{ .{ "minimumFractionDigits", "3" }, .{ "maximumFractionDigits", "1" } }) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.NumberFormat", &.{ undefined_value, try options_of(rt, &.{.{ "useGrouping", "sometimes" }}) }), "RangeError");
    const plain = call(rt, "Intl.NumberFormat", undefined_value, &.{}).value;
    try test_runtime.expect_thrown(rt, call(rt, "Intl.NumberFormat.prototype.formatRange", plain, &.{ number(1), undefined_value }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.NumberFormat.prototype.formatRange", plain, &.{ text(rt, "x"), number(1) }), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.NumberFormat.prototype.resolvedOptions", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Intl.NumberFormat.prototype.format", number(1)), "TypeError");
}
