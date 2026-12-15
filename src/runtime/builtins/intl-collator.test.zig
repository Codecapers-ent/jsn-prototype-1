//
// Tests for intl-collator.zig: the comparison itself on UTF-16 units, and the constructor and
// methods through the shared test runtime.
//

const std = @import("std");
const collator = @import("intl-collator.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Settings = collator.Settings;
const call = test_runtime.call;
const number = test_runtime.number;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

fn order_of(settings: Settings, left: []const u8, right: []const u8) !std.math.Order {
    const left_units = try std.unicode.utf8ToUtf16LeAlloc(testing.allocator, left);
    defer testing.allocator.free(left_units);
    const right_units = try std.unicode.utf8ToUtf16LeAlloc(testing.allocator, right);
    defer testing.allocator.free(right_units);
    return collator.compare_units(testing.allocator, settings, left_units, right_units);
}

fn expect_order(settings: Settings, left: []const u8, right: []const u8, expected: std.math.Order) !void {
    try testing.expectEqual(expected, try order_of(settings, left, right));
    try testing.expectEqual(expected.invert(), try order_of(settings, right, left));
}

test "letters sort by base letter, then accents, then case" {
    const settings: Settings = .{};
    try expect_order(settings, "a", "b", .lt);
    try expect_order(settings, "a", "A", .lt);
    try expect_order(settings, "A", "b", .lt);
    try expect_order(settings, "e", "é", .lt);
    try expect_order(settings, "é", "f", .lt);
    try expect_order(settings, "résumé", "resume", .gt);
    try expect_order(settings, "e\u{301}", "é", .eq);
    try expect_order(settings, "abc", "ab", .gt);
    try expect_order(settings, "", "a", .lt);
    try expect_order(settings, "z", "ä", .gt);
}

test "sensitivity decides which differences count" {
    try expect_order(.{ .sensitivity = .base }, "a", "Á", .eq);
    try expect_order(.{ .sensitivity = .accent }, "a", "A", .eq);
    try expect_order(.{ .sensitivity = .accent }, "a", "á", .lt);
    try expect_order(.{ .sensitivity = .case }, "a", "á", .eq);
    try expect_order(.{ .sensitivity = .case }, "a", "A", .lt);
    try expect_order(.{ .sensitivity = .variant }, "a", "á", .lt);
}

test "numeric compares runs of digits by value and caseFirst puts a case first" {
    try expect_order(.{}, "a10", "a9", .lt);
    try expect_order(.{ .numeric = true }, "a10", "a9", .gt);
    try expect_order(.{ .numeric = true }, "a010", "a10", .eq);
    try expect_order(.{ .numeric = true }, "2", "10", .lt);
    try expect_order(.{ .case_first = .upper }, "A", "a", .lt);
    try expect_order(.{ .case_first = .lower }, "a", "A", .lt);
}

test "punctuation can be ignored and other scripts sort after Latin" {
    try expect_order(.{}, "a-b", "ab", .lt);
    try expect_order(.{ .ignore_punctuation = true }, "a-b", "ab", .eq);
    try expect_order(.{}, "z", "ж", .lt);
    try expect_order(.{}, "ж", "中", .lt);
    try expect_order(.{}, "1", "a", .lt);
}

test "the constructor resolves English options and the compare getter is bound" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = call(rt, "Intl.Collator", undefined_value, &.{ text(rt, "en-u-kn"), undefined_value }).value;
    const options = try test_runtime.call_value(rt, "Intl.Collator.prototype.resolvedOptions", made, &.{});
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, options, object.key_from_bytes(rt, "locale")) }, "en-u-kn");
    try test_runtime.expect_value(.{ .value = try object.get_property(rt, options, object.key_from_bytes(rt, "numeric")) }, value_module.true_value);
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, options, object.key_from_bytes(rt, "sensitivity")) }, "variant");
    const compare = test_runtime.call_getter(rt, "Intl.Collator.prototype.compare", made).value;
    try test_runtime.expect_value(test_runtime.call_getter(rt, "Intl.Collator.prototype.compare", made), compare);
    try test_runtime.expect_number(test_runtime.outcome_of(rt, function.call(rt, compare, undefined_value, &.{ text(rt, "a10"), text(rt, "a9") })), 1);
}

test "bad options and receivers throw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.Collator", &.{ undefined_value, value_module.null_value }), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.Collator", &.{text(rt, "en-")}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.Collator", &.{value_module.null_value}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.Collator.prototype.resolvedOptions", number(1), &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Intl.Collator.prototype.compare", undefined_value), "TypeError");
}

test "localeCompare uses the default collation" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_number(call(rt, "String.prototype.localeCompare", text(rt, "a"), &.{text(rt, "B")}), -1);
    try test_runtime.expect_number(call(rt, "String.prototype.localeCompare", text(rt, "a"), &.{text(rt, "A")}), -1);
    try test_runtime.expect_number(call(rt, "String.prototype.localeCompare", string.string_from_wtf8(rt, "é"), &.{string.string_from_wtf8(rt, "e\u{301}")}), 0);
}
