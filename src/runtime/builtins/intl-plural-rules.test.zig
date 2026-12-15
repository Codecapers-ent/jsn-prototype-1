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
