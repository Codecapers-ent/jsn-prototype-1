//
// Tests node-errors-messages.zig: the helpers of lib/internal/errors.js the message functions
// call, checked against what node v26 gives for the same values.
//

const std = @import("std");
const messages = @import("node-errors-messages.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// Fails unless the string value holds `expected`.
//
fn expect_text(rt: *Runtime, expected: []const u8, value: Value) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

test "determineSpecificType names a value as node v26 does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_text(rt, "null", try messages.determine_specific_type(rt, value_module.null_value));
    try expect_text(rt, "undefined", try messages.determine_specific_type(rt, value_module.undefined_value));
    try expect_text(rt, "type number (-0)", try messages.determine_specific_type(rt, value_module.from_number(-0.0)));
    try expect_text(rt, "type number (NaN)", try messages.determine_specific_type(rt, value_module.from_number(std.math.nan(f64))));
    try expect_text(rt, "type number (Infinity)", try messages.determine_specific_type(rt, value_module.from_number(std.math.inf(f64))));
    try expect_text(rt, "type number (-Infinity)", try messages.determine_specific_type(rt, value_module.from_number(-std.math.inf(f64))));
    try expect_text(rt, "type number (42)", try messages.determine_specific_type(rt, value_module.from_number(42)));
    try expect_text(rt, "type boolean (true)", try messages.determine_specific_type(rt, value_module.true_value));
    try expect_text(rt, "type string ('abc')", try messages.determine_specific_type(rt, node_shared.text_value(rt, "abc")));
    try expect_text(rt, "type string (\"it's\")", try messages.determine_specific_type(rt, node_shared.text_value(rt, "it's")));
    try expect_text(rt, "type string ('abcdefghijklmnopqrstuvwxy...')", try messages.determine_specific_type(rt, node_shared.text_value(rt, "abcdefghijklmnopqrstuvwxyz0123")));
    try expect_text(rt, "an instance of Object", try messages.determine_specific_type(rt, object.create_plain_object(rt)));
    try expect_text(rt, "[Object: null prototype] {}", try messages.determine_specific_type(rt, object.create_object(rt, value_module.null_value)));
}

test "formatList joins as node's formatList does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const t = node_shared.text_value;
    const kind = t(rt, "or");
    try expect_text(rt, "", try messages.format_list(rt, try messages.array_of(rt, &.{}), kind));
    try expect_text(rt, "a", try messages.format_list(rt, try messages.array_of(rt, &.{t(rt, "a")}), kind));
    try expect_text(rt, "a or b", try messages.format_list(rt, try messages.array_of(rt, &.{ t(rt, "a"), t(rt, "b") }), kind));
    try expect_text(rt, "a, b, or c", try messages.format_list(rt, try messages.array_of(rt, &.{ t(rt, "a"), t(rt, "b"), t(rt, "c") }), kind));
    try expect_text(rt, "a, b, c, or d", try messages.format_list(rt, try messages.array_of(rt, &.{ t(rt, "a"), t(rt, "b"), t(rt, "c"), t(rt, "d") }), kind));
}

test "addNumericalSeparator groups digits by three" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const t = node_shared.text_value;
    try expect_text(rt, "1_234_567", try messages.add_numerical_separator(rt, t(rt, "1234567")));
    try expect_text(rt, "-1_234", try messages.add_numerical_separator(rt, t(rt, "-1234")));
    try expect_text(rt, "123", try messages.add_numerical_separator(rt, t(rt, "123")));
    try expect_text(rt, "-123", try messages.add_numerical_separator(rt, t(rt, "-123")));
}
