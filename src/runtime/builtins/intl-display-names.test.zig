//
// Tests for intl-display-names.zig: the names of() gives, straight from name_of and through the
// shared test runtime.
//

const std = @import("std");
const display_names = @import("intl-display-names.zig");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const call = test_runtime.call;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

fn expect_name(settings: display_names.Settings, code: []const u8, expected: ?[]const u8) !void {
    const gpa = std.testing.allocator;
    const name = try display_names.name_of(gpa, &settings, code);
    defer if (name) |owned| gpa.free(owned);
    if (expected) |want| {
        try std.testing.expectEqualStrings(want, name orelse return error.TestExpectedName);
    } else {
        try std.testing.expect(name == null);
    }
}

test "languages, dialects and their parts" {
    try expect_name(.{}, "en-US", "American English");
    try expect_name(.{ .language_display = .standard }, "en-US", "English (United States)");
    try expect_name(.{ .style = .short }, "en-GB", "UK English");
    try expect_name(.{}, "zh-Hant-TW", "Chinese (Traditional, Taiwan)");
    try expect_name(.{}, "zh-Hans", "Simplified Chinese");
    try expect_name(.{}, "EN-us-Posix", "American English (Computer)");
    try expect_name(.{}, "sl-rozaj-biske", "Slovenian (BISKE_ROZAJ)");
    try expect_name(.{}, "xx-AN", "xx (Curaçao)");
    try expect_name(.{}, "en-CC", "English (Cocos [Keeling] Islands)");
    try expect_name(.{}, "und-US", "root (United States)");
    try expect_name(.{}, "iw", "Hebrew");
    try expect_name(.{ .fallback = .none }, "xx-US", null);
    try expect_name(.{ .fallback = .none }, "en-Xxxx", null);
    try std.testing.expectError(error.InvalidCode, display_names.name_of(std.testing.allocator, &.{}, "en-u-ca-buddhist"));
    try std.testing.expectError(error.InvalidCode, display_names.name_of(std.testing.allocator, &.{}, "i-klingon"));
    try std.testing.expectError(error.InvalidCode, display_names.name_of(std.testing.allocator, &.{}, "root"));
}

test "regions, scripts, currencies, calendars and date fields" {
    try expect_name(.{ .kind = .region }, "US", "United States");
    try expect_name(.{ .kind = .region, .style = .short }, "GB", "UK");
    try expect_name(.{ .kind = .region }, "us", "us");
    try expect_name(.{ .kind = .region, .fallback = .none }, "AA", null);
    try expect_name(.{ .kind = .script }, "Hans", "Simplified");
    try expect_name(.{ .kind = .script, .fallback = .none }, "latn", null);
    try expect_name(.{ .kind = .currency }, "usd", "US Dollar");
    try expect_name(.{ .kind = .currency }, "abc", "abc");
    try expect_name(.{ .kind = .calendar }, "gregory", "Gregorian Calendar");
    try expect_name(.{ .kind = .calendar }, "islamicc", "islamicc");
    try expect_name(.{ .kind = .date_time_field, .style = .short }, "weekday", "day of wk.");
    try std.testing.expectError(error.InvalidCode, display_names.name_of(std.testing.allocator, &.{ .kind = .region }, "USA"));
    try std.testing.expectError(error.InvalidCode, display_names.name_of(std.testing.allocator, &.{ .kind = .calendar }, "abc-de"));
    try std.testing.expectError(error.InvalidCode, display_names.name_of(std.testing.allocator, &.{ .kind = .date_time_field }, "Era"));
}

test "the constructor needs a type and of() checks its receiver" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DisplayNames", undefined_value, &.{text(rt, "en")}), "TypeError");
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, "type"), text(rt, "region"));
    const made = test_runtime.construct(rt, "Intl.DisplayNames", &.{ text(rt, "en"), options }).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.DisplayNames.prototype.of", made, &.{text(rt, "FR")}), "France");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DisplayNames.prototype.of", made, &.{text(rt, "F")}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DisplayNames.prototype.of", undefined_value, &.{text(rt, "FR")}), "TypeError");
}
