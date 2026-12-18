//
// Tests for temporal-relative-to.zig: the relativeTo option of Temporal.Duration's compare,
// round and total, read from a PlainDate, a property bag, a date string and a zoned string,
// through the shared test runtime. The expected strings and numbers are node 26's.
//

const std = @import("std");
const duration_record = @import("duration-record.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const temporal_iso = @import("../temporal-iso.zig");
const temporal_relative_to = @import("temporal-relative-to.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = test_runtime.number;
const testing = std.testing;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

//
// Gives an options object whose relativeTo is `relative` and, when `name` is not empty, whose
// `name` property is the string `unit`.
//
fn options_of(rt: *Runtime, relative: Value, name: []const u8, unit: []const u8) Value {
    std.debug.assert(name.len == 0 or unit.len > 0);
    const options = object.create_plain_object(rt);
    object.set_property(rt, options, object.key_from_bytes(rt, "relativeTo"), relative) catch unreachable;
    if (name.len > 0) {
        object.set_property(rt, options, object.key_from_bytes(rt, name), text(rt, unit)) catch unreachable;
    }
    return options;
}

//
// Gives the Duration that Temporal.Duration.from makes of `bytes`.
//
fn duration_of(rt: *Runtime, bytes: []const u8) !Value {
    std.debug.assert(bytes.len > 0);
    return test_runtime.call_value(rt, "Temporal.Duration.from", undefined_value, &.{text(rt, bytes)});
}

//
// Checks that rounding `bytes` with largestUnit `largest` relative to `relative` gives
// `expected`.
//
fn expect_round(rt: *Runtime, bytes: []const u8, largest: []const u8, relative: Value, expected: []const u8) !void {
    std.debug.assert(expected.len > 0);
    const options = options_of(rt, relative, "largestUnit", largest);
    const rounded = try test_runtime.call_value(rt, "Temporal.Duration.prototype.round", try duration_of(rt, bytes), &.{options});
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Temporal.Duration.prototype.toString", rounded, &.{}), expected);
}

test "round gives a month the length of the month after relativeTo" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_round(rt, "P1M", "day", text(rt, "2024-02-01"), "P29D");
    const march = try test_runtime.call_value(rt, "Temporal.PlainDate.from", undefined_value, &.{text(rt, "2024-03-01")});
    try expect_round(rt, "P1M", "day", march, "P31D");
    const bag = object.create_plain_object(rt);
    try object.set_property(rt, bag, object.key_from_bytes(rt, "year"), number(2024));
    try object.set_property(rt, bag, object.key_from_bytes(rt, "month"), number(2));
    try object.set_property(rt, bag, object.key_from_bytes(rt, "day"), number(1));
    try expect_round(rt, "P1M", "day", bag, "P29D");
    try expect_round(rt, "P1Y2M", "month", text(rt, "2024-01-31"), "P14M");
}

test "round across a zoned relativeTo keeps a day of 23 hours" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_round(rt, "PT36H", "day", text(rt, "2024-03-09T12:00[America/New_York]"), "P1DT13H");
}

test "total and compare use the relativeTo's calendar and time zone" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const year_days = options_of(rt, text(rt, "2024-01-01"), "unit", "day");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.Duration.prototype.total", try duration_of(rt, "P1Y"), &.{year_days}), 366);
    const months = options_of(rt, text(rt, "2024-01-01"), "unit", "month");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.Duration.prototype.total", try duration_of(rt, "P45D"), &.{months}), 1.4827586206896552);
    const hours = options_of(rt, text(rt, "2024-03-10[America/New_York]"), "unit", "hour");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.Duration.prototype.total", try duration_of(rt, "P1D"), &.{hours}), 23);
    const february = options_of(rt, text(rt, "2024-02-01"), "", "");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.Duration.compare", undefined_value, &.{ text(rt, "P1M"), text(rt, "P30D"), february }), -1);
    const january = options_of(rt, text(rt, "2024-01-01"), "", "");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.Duration.compare", undefined_value, &.{ text(rt, "P1M"), text(rt, "P30D"), january }), 1);
    const zoned = options_of(rt, text(rt, "2024-03-10[America/New_York]"), "", "");
    try test_runtime.expect_number(test_runtime.call(rt, "Temporal.Duration.compare", undefined_value, &.{ text(rt, "P1D"), text(rt, "PT24H"), zoned }), -1);
}

test "a relativeTo of the wrong kind throws" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const month = try duration_of(rt, "P1M");
    const wrong_type = options_of(rt, number(5), "largestUnit", "day");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.prototype.round", month, &.{wrong_type}), "TypeError");
    const utc = options_of(rt, text(rt, "2024-01-01T00:00Z"), "largestUnit", "day");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.prototype.round", month, &.{utc}), "RangeError");
    const unknown_zone = options_of(rt, text(rt, "2024-01-01[Mars/Base]"), "largestUnit", "day");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.prototype.round", month, &.{unknown_zone}), "RangeError");
    const long_fraction = options_of(rt, text(rt, "2024-01-01T00:00:00.1234567890"), "largestUnit", "day");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.prototype.round", month, &.{long_fraction}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.call(rt, "Temporal.Duration.compare", undefined_value, &.{ text(rt, "P1Y"), text(rt, "P1Y"), number(7) }), "TypeError");
}

test "date_duration_days counts the days of the date part from a date" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const record: duration_record.Record = .{ .years = 1, .months = 1, .days = 1 };
    const start: temporal_iso.Date = .{ .year = 2024, .month = 1, .day = 1 };
    try testing.expectEqual(@as(i64, 366 + 31 + 1), try temporal_relative_to.date_duration_days(rt, &record, start));
    const empty: duration_record.Record = .{};
    try testing.expectEqual(@as(i64, 0), try temporal_relative_to.date_duration_days(rt, &empty, start));
    const nothing = try temporal_relative_to.read(rt, object.create_plain_object(rt));
    try testing.expect(nothing == .none);
}
