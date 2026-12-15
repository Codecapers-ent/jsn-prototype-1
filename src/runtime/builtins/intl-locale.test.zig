//
// Tests for intl-locale.zig: the constructor and its options, the getters, maximize and
// minimize, and the get methods, through the shared test runtime.
//

const std = @import("std");
const array = @import("../array.zig");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = @import("../runtime-state.zig").Runtime;
const call = test_runtime.call;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

fn locale(rt: *Runtime, tag: []const u8, options: value_module.Value) value_module.Value {
    return test_runtime.construct(rt, "Intl.Locale", &.{ text(rt, tag), options }).value;
}

fn options_with(rt: *Runtime, name: []const u8, value: value_module.Value) !value_module.Value {
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, name), value);
    return options;
}

test "the constructor canonicalizes the tag and applies the options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const plain = locale(rt, "EN-latn-us", undefined_value);
    try test_runtime.expect_text(rt, call(rt, "Intl.Locale.prototype.toString", plain, &.{}), "en-Latn-US");
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, "region"), text(rt, "AT"));
    try object.set_property(rt, options, object.key_from_bytes(rt, "language"), text(rt, "FR"));
    try object.set_property(rt, options, object.key_from_bytes(rt, "hourCycle"), text(rt, "h23"));
    try object.set_property(rt, options, object.key_from_bytes(rt, "firstDayOfWeek"), text(rt, "0"));
    const changed = locale(rt, "de-DE-1996-u-ca-gregory", options);
    try test_runtime.expect_text(rt, call(rt, "Intl.Locale.prototype.toString", changed, &.{}), "fr-AT-1996-u-ca-gregory-fw-sun-hc-h23");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Intl.Locale.prototype.baseName", changed), "fr-AT-1996");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Intl.Locale.prototype.hourCycle", changed), "h23");
    try test_runtime.expect_value(test_runtime.call_getter(rt, "Intl.Locale.prototype.script", changed), undefined_value);
    const numeric = locale(rt, "en", try options_with(rt, "numeric", test_runtime.number(0)));
    try test_runtime.expect_text(rt, call(rt, "Intl.Locale.prototype.toString", numeric, &.{}), "en-u-kn-false");
    try test_runtime.expect_value(test_runtime.call_getter(rt, "Intl.Locale.prototype.numeric", numeric), value_module.false_value);
    const copied = test_runtime.construct(rt, "Intl.Locale", &.{changed}).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.Locale.prototype.toString", copied, &.{}), "fr-AT-1996-u-ca-gregory-fw-sun-hc-h23");
}

test "bad tags, bad options, bad receivers and calls without new throw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.Locale", &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.Locale", &.{text(rt, "")}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.Locale", &.{text(rt, "en-")}), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.Locale", &.{ text(rt, "en"), try options_with(rt, "script", text(rt, "La")) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.Locale", &.{ text(rt, "en"), try options_with(rt, "hourCycle", text(rt, "h1")) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.Locale", &.{ text(rt, "en"), try options_with(rt, "calendar", text(rt, "a")) }), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.Locale", undefined_value, &.{text(rt, "en")}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.Locale.prototype.maximize", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, "Intl.Locale.prototype.language", object.create_plain_object(rt)), "TypeError");
}

test "maximize and minimize keep variants and extensions" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const tag = locale(rt, "zh-TW-u-nu-hanidec", undefined_value);
    const maximal = try test_runtime.call_value(rt, "Intl.Locale.prototype.maximize", tag, &.{});
    try test_runtime.expect_text(rt, call(rt, "Intl.Locale.prototype.toString", maximal, &.{}), "zh-Hant-TW-u-nu-hanidec");
    const minimal = try test_runtime.call_value(rt, "Intl.Locale.prototype.minimize", maximal, &.{});
    try test_runtime.expect_text(rt, call(rt, "Intl.Locale.prototype.toString", minimal, &.{}), "zh-TW-u-nu-hanidec");
}

test "the get methods report the locale's data" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const us = locale(rt, "en-US", undefined_value);
    const zones = try test_runtime.call_value(rt, "Intl.Locale.prototype.getTimeZones", us, &.{});
    try testing.expect(array.dense_elements_of(zones).len > 10);
    const cycles = try test_runtime.call_value(rt, "Intl.Locale.prototype.getHourCycles", us, &.{});
    try test_runtime.expect_text(rt, .{ .value = array.dense_elements_of(cycles)[0] }, "h12");
    // und with a script and ZZ takes its likely language and region: hi-IN, so h12, not hi-ZZ's h23.
    const unknown = try test_runtime.call_value(rt, "Intl.Locale.prototype.getHourCycles", locale(rt, "und-Deva-ZZ", undefined_value), &.{});
    try test_runtime.expect_text(rt, .{ .value = array.dense_elements_of(unknown)[0] }, "h12");
    const world = try test_runtime.call_value(rt, "Intl.Locale.prototype.getHourCycles", locale(rt, "und-Deva-001", undefined_value), &.{});
    try test_runtime.expect_text(rt, .{ .value = array.dense_elements_of(world)[0] }, "h23");
    const week = try test_runtime.call_value(rt, "Intl.Locale.prototype.getWeekInfo", us, &.{});
    try test_runtime.expect_number(.{ .value = try object.get_property(rt, week, object.key_from_bytes(rt, "firstDay")) }, 7);
    const arabic = locale(rt, "ar", undefined_value);
    const info = try test_runtime.call_value(rt, "Intl.Locale.prototype.getTextInfo", arabic, &.{});
    try test_runtime.expect_text(rt, .{ .value = try object.get_property(rt, info, object.key_from_bytes(rt, "direction")) }, "rtl");
    const bare = locale(rt, "en-u-ca", undefined_value);
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "Intl.Locale.prototype.calendar", bare), "true");
    const calendars = try test_runtime.call_value(rt, "Intl.Locale.prototype.getCalendars", bare, &.{});
    try test_runtime.expect_text(rt, .{ .value = array.dense_elements_of(calendars)[0] }, "yes");
    try test_runtime.expect_value(call(rt, "Intl.Locale.prototype.getTimeZones", locale(rt, "en", undefined_value), &.{}), undefined_value);
    const collations = try test_runtime.call_value(rt, "Intl.Locale.prototype.getCollations", locale(rt, "de", undefined_value), &.{});
    try testing.expectEqual(@as(usize, 3), array.dense_elements_of(collations).len);
}
