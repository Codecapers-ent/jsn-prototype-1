//
// Tests for regexp-exports.zig.
//

const std = @import("std");
const regexp_exports = @import("regexp-exports.zig");

const testing = std.testing;

test "split_literal separates the pattern from the flags at the last slash" {
    const plain = regexp_exports.split_literal("/a+b/gi");
    try testing.expectEqualStrings("a+b", plain.pattern);
    try testing.expectEqualStrings("gi", plain.flags);
    const slashed = regexp_exports.split_literal("/a\\/b[/]/");
    try testing.expectEqualStrings("a\\/b[/]", slashed.pattern);
    try testing.expectEqualStrings("", slashed.flags);
}

const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

test "__regexp_create makes a RegExp with the literal's source and flags" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const regexp = try regexp_exports.__regexp_create(rt, "/a\\/b+/gi");
    try testing.expect(value_module.is_object(regexp));
    const source = test_runtime.call_getter(rt, "RegExp.prototype.source", regexp);
    try test_runtime.expect_text(rt, source, "a\\/b+");
    const flags = test_runtime.call_getter(rt, "RegExp.prototype.flags", regexp);
    try test_runtime.expect_text(rt, flags, "gi");
    const result = regexp_exports.jsn_regexp_create(rt, @intFromPtr("/x/y".ptr), 4);
    try testing.expect(value_module.is_object(result));
    const sticky = test_runtime.call_getter(rt, "RegExp.prototype.sticky", result);
    try test_runtime.expect_value(sticky, value_module.true_value);
}

test "__regexp_create throws a SyntaxError for a bad pattern or flag" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const bad_flags = test_runtime.outcome_of(rt, regexp_exports.__regexp_create(rt, "/a/gg"));
    try test_runtime.expect_thrown(rt, bad_flags, "SyntaxError");
    const bad_pattern = regexp_exports.jsn_regexp_create(rt, @intFromPtr("/(/".ptr), 3);
    try testing.expectEqual(value_module.exception_value, bad_pattern);
    _ = @import("promise.zig").take_exception(rt);
}
