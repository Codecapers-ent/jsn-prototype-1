//
// Tests for intl-date-time-format.zig through the shared test runtime.
//

const std = @import("std");
const function = @import("../function.zig");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const call = test_runtime.call;
const text = test_runtime.text;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;

// 2020-01-05T13:04:05.678Z, a Sunday.
const time: f64 = 1578229445678;

fn options_of(rt: anytype, pairs: []const [2][]const u8) value_module.Value {
    const options = object.create_plain_object(rt);
    for (pairs) |pair| {
        object.set_property(rt, options, object.key_from_bytes(rt, pair[0]), text(rt, pair[1])) catch unreachable;
    }
    return options;
}

fn format_with(rt: anytype, made: value_module.Value, at: f64) test_runtime.Outcome {
    const getter = test_runtime.call_getter(rt, "Intl.DateTimeFormat.prototype.format", made);
    return test_runtime.outcome_of(rt, function.call(rt, getter.value, undefined_value, &.{number(at)}));
}

test "format writes components, styles and time zones" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const plain = test_runtime.construct(rt, "Intl.DateTimeFormat", &.{text(rt, "en")}).value;
    try test_runtime.expect_text(rt, format_with(rt, plain, time), "1/5/2020");
    const styled = test_runtime.construct(rt, "Intl.DateTimeFormat", &.{ text(rt, "en"), options_of(rt, &.{ .{ "dateStyle", "full" }, .{ "timeStyle", "long" }, .{ "timeZone", "America/New_York" } }) }).value;
    try test_runtime.expect_text(rt, format_with(rt, styled, time), "Sunday, January 5, 2020 at 8:04:05 AM EST");
    const parts = test_runtime.construct(rt, "Intl.DateTimeFormat", &.{ text(rt, "en"), options_of(rt, &.{ .{ "hour", "numeric" }, .{ "minute", "2-digit" }, .{ "timeZone", "UTC" } }) }).value;
    try test_runtime.expect_unicode_text(rt, call(rt, "Intl.DateTimeFormat.prototype.formatRange", parts, &.{ number(time), number(time + 36 * 60000) }), "1:04\u{2009}–\u{2009}1:40 PM");
}

test "bad options, values and receivers throw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.DateTimeFormat", &.{ text(rt, "en"), options_of(rt, &.{.{ "timeZone", "Foo/Bar" }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.DateTimeFormat", &.{ text(rt, "en"), options_of(rt, &.{ .{ "dateStyle", "short" }, .{ "year", "numeric" } }) }), "TypeError");
    const made = test_runtime.construct(rt, "Intl.DateTimeFormat", &.{}).value;
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DateTimeFormat.prototype.formatToParts", made, &.{number(std.math.nan(f64))}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DateTimeFormat.prototype.formatRange", made, &.{ undefined_value, number(1) }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DateTimeFormat.prototype.resolvedOptions", undefined_value, &.{}), "TypeError");
}

test "strip_fields leaves out fields with their joining text" {
    const date_time_format = @import("intl-date-time-format.zig");
    var kept: [32]u8 = undefined;
    try std.testing.expectEqualStrings("h:mm:ss a", date_time_format.strip_fields("h:mm:ss a z", "z", &kept));
    try std.testing.expectEqualStrings("h:mm:ss a", date_time_format.strip_fields("G, h:mm:ss a", "Gz", &kept));
    try std.testing.expectEqualStrings("M/d/y 'at' h", date_time_format.strip_fields("M/d/y 'at' h", "z", &kept));
    try std.testing.expectEqualStrings("", date_time_format.strip_fields("zzzz", "z", &kept));
}

test "the iso8601 calendar resolves and formats with its own patterns" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const date_time_format = @import("intl-date-time-format.zig");
    const made = test_runtime.construct(rt, "Intl.DateTimeFormat", &.{ text(rt, "en"), options_of(rt, &.{ .{ "calendar", "iso8601" }, .{ "timeZone", "UTC" } }) }).value;
    try std.testing.expectEqual(@import("intl-date-pattern.zig").CalendarSystem.iso8601, date_time_format.system_of(rt, made));
    try test_runtime.expect_text(rt, format_with(rt, made, time), "2020-01-05");
    const styled = test_runtime.construct(rt, "Intl.DateTimeFormat", &.{ text(rt, "en"), options_of(rt, &.{ .{ "calendar", "iso8601" }, .{ "dateStyle", "long" }, .{ "timeStyle", "short" }, .{ "timeZone", "UTC" } }) }).value;
    try test_runtime.expect_text(rt, format_with(rt, styled, time), "2020 January 5 at 01:04 PM");
    const default_format = test_runtime.construct(rt, "Intl.DateTimeFormat", &.{text(rt, "en")}).value;
    try std.testing.expectEqual(@import("intl-date-pattern.zig").CalendarSystem.gregory, date_time_format.system_of(rt, default_format));
}
