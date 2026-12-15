//
// Tests of regexp-legacy.zig.
//

const std = @import("std");
const define = @import("define.zig");
const object = @import("../object.zig");
const function = @import("../function.zig");
const regexp_legacy = @import("regexp-legacy.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

//
// Calls the setter of RegExp.<name> with one value.
//
fn call_setter(rt: anytype, name: []const u8, value: value_module.Value) !void {
    const constructor = test_runtime.lookup(rt, "RegExp");
    var descriptor: object.PropertyDescriptor = .{};
    try std.testing.expect(try object.get_own_property(rt, constructor, object.key_from_bytes(rt, name), &descriptor));
    _ = try function.call(rt, descriptor.setter, constructor, &.{value});
}

test "the legacy accessors read the last match and keep it when a match fails" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const undef = value_module.undefined_value;
    const constructor = test_runtime.lookup(rt, "RegExp");
    inline for (regexp_legacy.accessors) |entry| {
        try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp." ++ entry.name, constructor), "");
    }
    const pattern = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "(b)(c)?")});
    _ = try test_runtime.call_value(rt, "RegExp.prototype.exec", pattern, &.{t(rt, "abd")});
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.input", constructor), "abd");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.lastMatch", constructor), "b");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.lastParen", constructor), "");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.leftContext", constructor), "a");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.rightContext", constructor), "d");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.$1", constructor), "b");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.$2", constructor), "");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.$9", constructor), "");
    const missing = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "zz")});
    try test_runtime.expect_value(test_runtime.call(rt, "RegExp.prototype.exec", missing, &.{t(rt, "q")}), value_module.null_value);
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.lastMatch", constructor), "b");
    try call_setter(rt, "input", test_runtime.number(5));
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.input", constructor), "5");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.leftContext", constructor), "a");
    try call_setter(rt, "lastMatch", t(rt, "ignored"));
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.lastMatch", constructor), "b");
    const groups = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "(a)(b)")});
    _ = try test_runtime.call_value(rt, "RegExp.prototype.exec", groups, &.{t(rt, "xab")});
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.lastParen", constructor), "b");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.$2", constructor), "b");
}

test "split records every match, an empty one included" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const undef = value_module.undefined_value;
    const constructor = test_runtime.lookup(rt, "RegExp");
    const empty_pattern = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "x*")});
    _ = try test_runtime.call_value(rt, "String.prototype.split", t(rt, "abc"), &.{empty_pattern});
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.leftContext", constructor), "ab");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.rightContext", constructor), "c");
    _ = try test_runtime.call_value(rt, "String.prototype.split", t(rt, ""), &.{empty_pattern});
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.input", constructor), "");
    const comma = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, ",")});
    _ = try test_runtime.call_value(rt, "String.prototype.split", t(rt, "a,b,c"), &.{ comma, test_runtime.number(2) });
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, "RegExp.leftContext", constructor), "a,b");
    try test_runtime.expect_value(test_runtime.outcome_of(rt, regexp_legacy.set_nothing(rt, &.{
        .callee = undef,
        .this = undef,
        .arguments = &.{},
        .new_target = undef,
    })), undef);
    _ = define;
}
