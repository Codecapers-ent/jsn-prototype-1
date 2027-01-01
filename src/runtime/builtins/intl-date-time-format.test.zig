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

test "a Temporal type is written with the fields it has" {
    const date_time_format = @import("intl-date-time-format.zig");
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const moment: f64 = 1782909015000;
    const Case = struct { []const [2][]const u8, date_time_format.TemporalKind, ?[]const u8 };
    for ([_]Case{
        .{ &.{.{ "era", "short" }}, .plain_date, "AD" },
        .{ &.{.{ "era", "short" }}, .instant, "AD" },
        .{ &.{ .{ "era", "short" }, .{ "year", "numeric" } }, .plain_year_month, "2026 AD" },
        .{ &.{ .{ "hour", "numeric" }, .{ "timeZoneName", "short" } }, .plain_time, "12 PM" },
        .{ &.{ .{ "hour", "numeric" }, .{ "year", "numeric" } }, .plain_date, "2026" },
        .{ &.{.{ "hour", "numeric" }}, .plain_date, null },
        .{ &.{.{ "day", "numeric" }}, .plain_time, null },
        .{ &.{.{ "timeZoneName", "short" }}, .plain_month_day, "7/1" },
        .{ &.{.{ "timeStyle", "long" }}, .plain_date_time, "12:30:15 PM" },
        .{ &.{.{ "dateStyle", "long" }}, .plain_year_month, "July 2026" },
    }) |case| {
        const options, const kind, const expected = case;
        const made = test_runtime.construct(rt, "Intl.DateTimeFormat", &.{ text(rt, "en"), options_of(rt, options) }).value;
        const written = date_time_format.temporal_string(rt, made, moment, kind);
        if (expected) |wanted| {
            try test_runtime.expect_text(rt, .{ .value = try written }, wanted);
        } else {
            try std.testing.expectError(error.Thrown, written);
            rt.pending_exception = undefined_value;
        }
    }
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
