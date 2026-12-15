//
// Tests for intl-list-format.zig: the English separators, and the constructor and methods
// through the shared test runtime.
//

const std = @import("std");
const array = @import("../array.zig");
const list_format = @import("intl-list-format.zig");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const call = test_runtime.call;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

test "two items take the pair separator and longer lists the middle and end ones" {
    const long_and = list_format.patterns[0][0];
    try testing.expectEqualStrings(" and ", list_format.separator_before(long_and, 1, 2));
    try testing.expectEqualStrings(", ", list_format.separator_before(long_and, 1, 3));
    try testing.expectEqualStrings(", and ", list_format.separator_before(long_and, 2, 3));
}

fn strings(rt: *@import("../runtime-state.zig").Runtime, items: []const []const u8) value_module.Value {
    const list = array.create_array(rt, items.len);
    for (items) |item| {
        array.append(rt, list, text(rt, item));
    }
    return list;
}

fn options_of(rt: *@import("../runtime-state.zig").Runtime, kind: []const u8, style: []const u8) !value_module.Value {
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, "type"), text(rt, kind));
    try object.set_property(rt, options, object.key_from_bytes(rt, "style"), text(rt, style));
    return options;
}

test "format joins the strings with the chosen type and style" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const items = strings(rt, &.{ "a", "b", "c" });
    const conjunction = test_runtime.construct(rt, "Intl.ListFormat", &.{text(rt, "en")}).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.ListFormat.prototype.format", conjunction, &.{items}), "a, b, and c");
    const disjunction = test_runtime.construct(rt, "Intl.ListFormat", &.{ text(rt, "en"), try options_of(rt, "disjunction", "short") }).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.ListFormat.prototype.format", disjunction, &.{items}), "a, b, or c");
    const unit = test_runtime.construct(rt, "Intl.ListFormat", &.{ undefined_value, try options_of(rt, "unit", "narrow") }).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.ListFormat.prototype.format", unit, &.{items}), "a b c");
    try test_runtime.expect_text(rt, call(rt, "Intl.ListFormat.prototype.format", conjunction, &.{undefined_value}), "");
    const parts = try test_runtime.call_value(rt, "Intl.ListFormat.prototype.formatToParts", conjunction, &.{strings(rt, &.{ "x", "y" })});
    try testing.expectEqual(@as(usize, 3), array.dense_elements_of(parts).len);
    const middle = array.dense_elements_of(parts)[1];
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, middle, object.key_from_bytes(rt, "type")) }, "literal");
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, middle, object.key_from_bytes(rt, "value")) }, " and ");
}

test "non-strings, bad options and calls without new throw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = test_runtime.construct(rt, "Intl.ListFormat", &.{}).value;
    const mixed = array.create_array(rt, 1);
    array.append(rt, mixed, test_runtime.number(1));
    try test_runtime.expect_thrown(rt, call(rt, "Intl.ListFormat.prototype.format", made, &.{mixed}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.ListFormat.prototype.format", made, &.{test_runtime.number(5)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.ListFormat", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.ListFormat", &.{ undefined_value, try options_of(rt, "both", "long") }), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.ListFormat.prototype.resolvedOptions", undefined_value, &.{}), "TypeError");
}
