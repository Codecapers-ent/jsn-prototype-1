//
// Tests for intl-duration-format.zig through the shared test runtime.
//

const std = @import("std");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const call = test_runtime.call;
const text = test_runtime.text;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;

fn options_with(rt: anytype, pairs: []const [2][]const u8) value_module.Value {
    const options = object.create_plain_object(rt);
    for (pairs) |pair| {
        object.set_property(rt, options, object.key_from_bytes(rt, pair[0]), text(rt, pair[1])) catch unreachable;
    }
    return options;
}

fn duration_of(rt: anytype, pairs: []const struct { []const u8, f64 }) value_module.Value {
    const duration = object.create_plain_object(rt);
    for (pairs) |pair| {
        object.set_property(rt, duration, object.key_from_bytes(rt, pair[0]), number(pair[1])) catch unreachable;
    }
    return duration;
}

test "format writes each style as node 26 does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const duration = duration_of(rt, &.{ .{ "hours", 1 }, .{ "minutes", 2 }, .{ "seconds", 3 } });
    const short = test_runtime.construct(rt, "Intl.DurationFormat", &.{text(rt, "en")}).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.DurationFormat.prototype.format", short, &.{duration}), "1 hr, 2 min, 3 sec");
    const long = test_runtime.construct(rt, "Intl.DurationFormat", &.{ text(rt, "en"), options_with(rt, &.{.{ "style", "long" }}) }).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.DurationFormat.prototype.format", long, &.{duration}), "1 hour, 2 minutes, 3 seconds");
    const narrow = test_runtime.construct(rt, "Intl.DurationFormat", &.{ text(rt, "en"), options_with(rt, &.{.{ "style", "narrow" }}) }).value;
    try test_runtime.expect_text(rt, call(rt, "Intl.DurationFormat.prototype.format", narrow, &.{duration}), "1h 2m 3s");
    const digital = test_runtime.construct(rt, "Intl.DurationFormat", &.{ text(rt, "en"), options_with(rt, &.{.{ "style", "digital" }}) }).value;
    const with_milliseconds = duration_of(rt, &.{ .{ "days", 2 }, .{ "minutes", -0.0 }, .{ "seconds", 1 }, .{ "milliseconds", 500 } });
    try test_runtime.expect_text(rt, call(rt, "Intl.DurationFormat.prototype.format", digital, &.{with_milliseconds}), "2 days, 0:00:01.5");
    try test_runtime.expect_text(rt, call(rt, "Intl.DurationFormat.prototype.format", short, &.{text(rt, "-PT1.5H")}), "-1 hr, 30 min");
}

test "options and durations that are not valid throw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DurationFormat", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.DurationFormat", &.{ text(rt, "en"), options_with(rt, &.{ .{ "hours", "numeric" }, .{ "minutes", "long" } }) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.DurationFormat", &.{ text(rt, "en"), options_with(rt, &.{.{ "fractionalDigits", "10" }}) }), "RangeError");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.DurationFormat", &.{ text(rt, "en"), value_module.null_value }), "TypeError");
    const made = test_runtime.construct(rt, "Intl.DurationFormat", &.{}).value;
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DurationFormat.prototype.format", made, &.{number(5)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DurationFormat.prototype.format", made, &.{object.create_plain_object(rt)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DurationFormat.prototype.format", made, &.{duration_of(rt, &.{.{ "hours", 1.5 }})}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DurationFormat.prototype.format", made, &.{duration_of(rt, &.{ .{ "hours", 1 }, .{ "minutes", -1 } })}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DurationFormat.prototype.format", made, &.{text(rt, "P1D1Y")}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.DurationFormat.prototype.format", undefined_value, &.{text(rt, "PT1H")}), "TypeError");
    _ = std;
}
