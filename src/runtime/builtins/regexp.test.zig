//
// Tests of regexp.zig.
//

const std = @import("std");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

test "RegExp constructor, getters, exec, test, toString and the symbol methods" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const n = test_runtime.number;
    const call = test_runtime.call;
    const undef = value_module.undefined_value;
    const P = "RegExp.prototype.";
    const S = "String.prototype.";
    const global = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "(?<d>\\d)(x)?"), t(rt, "dgimsy") });
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, P ++ "flags", global), "dgimsy");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, P ++ "source", global), "(?<d>\\d)(x)?");
    inline for (.{ "hasIndices", "global", "ignoreCase", "multiline", "dotAll", "sticky" }) |name| {
        try test_runtime.expect_value(test_runtime.call_getter(rt, P ++ name, global), value_module.true_value);
    }
    try test_runtime.expect_value(test_runtime.call_getter(rt, P ++ "unicode", global), value_module.false_value);
    try test_runtime.expect_value(test_runtime.call_getter(rt, P ++ "global", test_runtime.lookup(rt, "RegExp.prototype")), undef);
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, P ++ "source", test_runtime.lookup(rt, "RegExp.prototype")), "(?:)");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, P ++ "global", n(1)), "TypeError");
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", global, &.{}), "/(?<d>\\d)(x)?/dgimsy");
    try test_runtime.expect_thrown(rt, call(rt, "RegExp", undef, &.{t(rt, "(")}), "SyntaxError");
    try test_runtime.expect_thrown(rt, call(rt, "RegExp", undef, &.{ t(rt, "a"), t(rt, "gg") }), "SyntaxError");
    const loose = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "(?<d>\\d)(x)?"), t(rt, "dg") });
    const result = try test_runtime.call_value(rt, P ++ "exec", loose, &.{t(rt, "a1b2")});
    try std.testing.expect(value_module.is_object(result));
    try test_runtime.expect_value(call(rt, P ++ "test", loose, &.{t(rt, "a1b2")}), value_module.true_value);
    try test_runtime.expect_value(call(rt, P ++ "test", loose, &.{t(rt, "a1b2")}), value_module.false_value);
    try test_runtime.expect_value(call(rt, P ++ "exec", loose, &.{t(rt, "zz")}), value_module.null_value);
    try test_runtime.expect_text(rt, call(rt, S ++ "replace", t(rt, "a1b2"), &.{ loose, t(rt, "<$<d>$1$2$0>") }), "a<11$0>b<22$0>");
    try test_runtime.expect_text(rt, call(rt, S ++ "replace", t(rt, "a1b2"), &.{ loose, test_runtime.lookup(rt, "String") }), "a1b2");
    try test_runtime.expect_number(call(rt, S ++ "search", t(rt, "ab2"), &.{loose}), 2);
    const all = try test_runtime.call_value(rt, S ++ "match", t(rt, "a1b2"), &.{loose});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", all, &.{t(rt, "|")}), "1|2");
    const split_on = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "(,)")});
    const parts = try test_runtime.call_value(rt, S ++ "split", t(rt, "a,b"), &.{split_on});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", parts, &.{t(rt, "|")}), "a|,|b");
    const limited = try test_runtime.call_value(rt, S ++ "split", t(rt, "a,b"), &.{ split_on, n(1) });
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", limited, &.{t(rt, "|")}), "a");
    const sticky = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "b"), t(rt, "y") });
    try test_runtime.expect_value(call(rt, P ++ "test", sticky, &.{t(rt, "ab")}), value_module.false_value);
    const iterator = try test_runtime.call_value(rt, S ++ "matchAll", t(rt, "a1b2"), &.{loose});
    try std.testing.expect(value_module.is_object(iterator));
    try test_runtime.expect_text(rt, call(rt, "RegExp.escape", undef, &.{t(rt, "a.b*c")}), "\\x61\\.b\\*c");
    try test_runtime.expect_thrown(rt, call(rt, "RegExp.escape", undef, &.{n(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "exec", n(1), &.{t(rt, "a")}), "TypeError");
}
