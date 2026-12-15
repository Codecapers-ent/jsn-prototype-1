//
// Tests for intl.zig: locale fallback and resolution, and the Intl object's own functions
// through the shared test runtime.
//

const std = @import("std");
const array = @import("../array.zig");
const intl = @import("intl.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const call = test_runtime.call;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

fn list_of(tags: []const []const u8) !intl.LocaleList {
    var list: intl.LocaleList = .{};
    for (tags) |tag| {
        try list.items.append(testing.allocator, try testing.allocator.dupe(u8, tag));
    }
    return list;
}

test "locales fall back to English or to the default" {
    try testing.expectEqualStrings("en-US", intl.best_available_locale("en-US-posix").?);
    try testing.expectEqualStrings("en", intl.best_available_locale("en-GB").?);
    try testing.expectEqualStrings("en", intl.best_available_locale("en-a-bc").?);
    try testing.expectEqual(@as(?[]const u8, null), intl.best_available_locale("de-DE"));
}

test "resolving keeps supported keywords unless an option overrides them" {
    const keys = [_]intl.KeySpec{
        .{ .key = "co", .supported = &.{"default"} },
        .{ .key = "kn", .supported = &.{ "false", "true" } },
    };
    var list = try list_of(&.{ "de", "en-GB-u-kn-co-phonebk" });
    defer list.deinit(testing.allocator);
    const plain = intl.resolve_locale(&list, &keys);
    try testing.expectEqualStrings("en-u-kn", plain.locale());
    try testing.expectEqualStrings("true", plain.values[1]);
    var overridden_keys = keys;
    overridden_keys[1].option = "false";
    const overridden = intl.resolve_locale(&list, &overridden_keys);
    try testing.expectEqualStrings("en", overridden.locale());
    try testing.expectEqualStrings("false", overridden.values[1]);
    var empty: intl.LocaleList = .{};
    try testing.expectEqualStrings("en-US", intl.resolve_locale(&empty, &keys).locale());
}

test "getCanonicalLocales canonicalizes, removes duplicates and rejects bad tags" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const list = array.create_array(rt, 0);
    array.append(rt, list, text(rt, "EN-us"));
    array.append(rt, list, text(rt, "iw"));
    array.append(rt, list, text(rt, "en-US"));
    const result = try test_runtime.call_value(rt, "Intl.getCanonicalLocales", undefined_value, &.{list});
    const elements = array.dense_elements_of(result);
    try testing.expectEqual(@as(usize, 2), elements.len);
    try test_runtime.expect_text(rt, .{ .value = elements[0] }, "en-US");
    try test_runtime.expect_text(rt, .{ .value = elements[1] }, "he");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.getCanonicalLocales", undefined_value, &.{text(rt, "x")}), "RangeError");
    const from_number = try test_runtime.call_value(rt, "Intl.getCanonicalLocales", undefined_value, &.{test_runtime.number(1)});
    try testing.expectEqual(@as(usize, 0), array.dense_elements_of(from_number).len);
    const holding_number = array.create_array(rt, 1);
    array.append(rt, holding_number, test_runtime.number(1));
    try test_runtime.expect_thrown(rt, call(rt, "Intl.getCanonicalLocales", undefined_value, &.{holding_number}), "TypeError");
}

test "supportedValuesOf lists the values jsn supports" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const calendars = try test_runtime.call_value(rt, "Intl.supportedValuesOf", undefined_value, &.{text(rt, "calendar")});
    try test_runtime.expect_text(rt, .{ .value = array.dense_elements_of(calendars)[0] }, "gregory");
    const currencies = try test_runtime.call_value(rt, "Intl.supportedValuesOf", undefined_value, &.{text(rt, "currency")});
    try testing.expect(array.dense_elements_of(currencies).len > 100);
    const units = try test_runtime.call_value(rt, "Intl.supportedValuesOf", undefined_value, &.{text(rt, "unit")});
    try testing.expectEqual(intl.sanctioned_units.len, array.dense_elements_of(units).len);
    try test_runtime.expect_thrown(rt, call(rt, "Intl.supportedValuesOf", undefined_value, &.{text(rt, "color")}), "RangeError");
}
