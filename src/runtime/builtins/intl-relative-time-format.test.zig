//
// Tests for intl-relative-time-format.zig through the shared test runtime.
//

const std = @import("std");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const call = test_runtime.call;
const text = test_runtime.text;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;

test "format writes the past, the future and numeric auto's words" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const always = test_runtime.construct(rt, "Intl.RelativeTimeFormat", &.{text(rt, "en")}).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.RelativeTimeFormat.prototype.format", always, &.{ number(3), text(rt, "days") }), "in 3 days");
    try test_runtime.expect_text(rt, call(rt, "Intl.RelativeTimeFormat.prototype.format", always, &.{ number(-1), text(rt, "day") }), "1 day ago");
    try test_runtime.expect_text(rt, call(rt, "Intl.RelativeTimeFormat.prototype.format", always, &.{ number(1234.5), text(rt, "hours") }), "in 1,234.5 hours");
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, "numeric"), text(rt, "auto"));
    try object.set_property(rt, options, object.key_from_bytes(rt, "style"), text(rt, "short"));
    const auto = test_runtime.construct(rt, "Intl.RelativeTimeFormat", &.{ undefined_value, options }).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.RelativeTimeFormat.prototype.format", auto, &.{ number(-1), text(rt, "day") }), "yesterday");
    try test_runtime.expect_text(rt, call(rt, "Intl.RelativeTimeFormat.prototype.format", auto, &.{ number(1), text(rt, "month") }), "next mo.");
    try test_runtime.expect_text(rt, call(rt, "Intl.RelativeTimeFormat.prototype.format", auto, &.{ number(0), text(rt, "seconds") }), "now");
}

test "bad values, units and receivers throw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, call(rt, "Intl.RelativeTimeFormat", undefined_value, &.{}), "TypeError");
    const made = test_runtime.construct(rt, "Intl.RelativeTimeFormat", &.{}).value;
    try test_runtime.expect_thrown(rt, call(rt, "Intl.RelativeTimeFormat.prototype.format", made, &.{ number(1), text(rt, "fortnight") }), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.RelativeTimeFormat.prototype.format", made, &.{ number(std.math.inf(f64)), text(rt, "day") }), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.RelativeTimeFormat.prototype.format", undefined_value, &.{ number(1), text(rt, "day") }), "TypeError");
}
