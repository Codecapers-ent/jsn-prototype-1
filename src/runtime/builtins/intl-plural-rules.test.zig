//
// Tests for intl-plural-rules.zig through the shared test runtime.
//

const std = @import("std");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const call = test_runtime.call;
const text = test_runtime.text;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;

test "select gives the English cardinal and ordinal categories" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const cardinal = test_runtime.construct(rt, "Intl.PluralRules", &.{text(rt, "en")}).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.PluralRules.prototype.select", cardinal, &.{number(1)}), "one");
    try test_runtime.expect_text(rt, call(rt, "Intl.PluralRules.prototype.select", cardinal, &.{number(1.5)}), "other");
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, "type"), text(rt, "ordinal"));
    const ordinal = test_runtime.construct(rt, "Intl.PluralRules", &.{ undefined_value, options }).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.PluralRules.prototype.select", ordinal, &.{number(22)}), "two");
    try test_runtime.expect_text(rt, call(rt, "Intl.PluralRules.prototype.select", ordinal, &.{number(13)}), "other");
    try test_runtime.expect_text(rt, call(rt, "Intl.PluralRules.prototype.selectRange", ordinal, &.{ number(1), number(2) }), "other");
}

test "calls without new and bad ranges throw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, call(rt, "Intl.PluralRules", undefined_value, &.{}), "TypeError");
    const made = test_runtime.construct(rt, "Intl.PluralRules", &.{}).value;
    try test_runtime.expect_thrown(rt, call(rt, "Intl.PluralRules.prototype.selectRange", made, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.PluralRules.prototype.selectRange", made, &.{ number(1), number(std.math.nan(f64)) }), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.PluralRules.prototype.select", undefined_value, &.{number(1)}), "TypeError");
}

test "resolve_plural_locale picks German, Indonesian, English or the default" {
    const plural_rules = @import("intl-plural-rules.zig");
    const german = plural_rules.resolve_plural_locale(&.{ "ban", "de-ID" });
    try std.testing.expectEqualStrings("de", german.locale);
    try std.testing.expectEqual(plural_rules.Rules.german, german.rules);
    const indonesian = plural_rules.resolve_plural_locale(&.{"id-u-co-pinyin"});
    try std.testing.expectEqualStrings("id", indonesian.locale);
    try std.testing.expectEqual(plural_rules.Rules.indonesian, indonesian.rules);
    const english = plural_rules.resolve_plural_locale(&.{"en-GB"});
    try std.testing.expectEqualStrings("en", english.locale);
    const fallback = plural_rules.resolve_plural_locale(&.{"ban"});
    try std.testing.expectEqualStrings("en-US", fallback.locale);
    try std.testing.expectEqual(plural_rules.Rules.english, fallback.rules);
    try std.testing.expectEqualStrings("en-US", plural_rules.resolve_plural_locale(&.{}).locale);
}

test "categories_of lists each language's categories" {
    const plural_rules = @import("intl-plural-rules.zig");
    try std.testing.expectEqual(@as(usize, 4), plural_rules.categories_of(.english, .ordinal).len);
    try std.testing.expectEqual(@as(usize, 2), plural_rules.categories_of(.german, .cardinal).len);
    try std.testing.expectEqual(@as(usize, 1), plural_rules.categories_of(.german, .ordinal).len);
    try std.testing.expectEqual(@as(usize, 1), plural_rules.categories_of(.indonesian, .cardinal).len);
    try std.testing.expectEqual(@as(usize, 1), plural_rules.categories_of(.indonesian, .ordinal).len);
}

test "select and supportedLocalesOf use the German and Indonesian rules" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const german = test_runtime.construct(rt, "Intl.PluralRules", &.{text(rt, "de-ID")}).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.PluralRules.prototype.select", german, &.{number(1)}), "one");
    try test_runtime.expect_text(rt, call(rt, "Intl.PluralRules.prototype.select", german, &.{number(2)}), "other");
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, "type"), text(rt, "ordinal"));
    const german_ordinal = test_runtime.construct(rt, "Intl.PluralRules", &.{ text(rt, "de"), options }).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.PluralRules.prototype.select", german_ordinal, &.{number(1)}), "other");
    const indonesian = test_runtime.construct(rt, "Intl.PluralRules", &.{text(rt, "id")}).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.PluralRules.prototype.select", indonesian, &.{number(1)}), "other");
    const supported = call(rt, "Intl.PluralRules.supportedLocalesOf", undefined_value, &.{text(rt, "id-u-co-pinyin")});
    try std.testing.expect(supported == .value);
}

test "best_available_locale_in falls back subtag by subtag" {
    const intl = @import("intl.zig");
    const list = [_][]const u8{ "de", "en" };
    try std.testing.expectEqualStrings("de", intl.best_available_locale_in(&list, "de-ID").?);
    try std.testing.expect(intl.best_available_locale_in(&list, "ban") == null);
}
