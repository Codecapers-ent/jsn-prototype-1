//
// Tests of node-internal-webidl.zig, node's lib/internal/webidl.js converters.
//

const std = @import("std");
const node_shared = @import("node-shared.zig");
const promise = @import("../promise.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");
const webidl = @import("node-internal-webidl.zig");

const testing = std.testing;

//
// Reads the string property `name` of `target` as latin1 bytes compared to `expected`.
//
fn expect_text(rt: anytype, target: value_module.Value, name: []const u8, expected: []const u8) !void {
    const value = try node_shared.property(rt, target, name);
    try testing.expect(string.equals_latin1(rt, value, expected));
}

test "makeException puts the prefix and context before the message and codes the error" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const plain = try webidl.make_exception(rt, "is bad.", .{});
    try expect_text(rt, plain, "message", "Value is bad.");
    try expect_text(rt, plain, "code", "ERR_INVALID_ARG_TYPE");
    const full = try webidl.make_exception(rt, "is bad.", .{ .prefix = "Failed", .context = "Argument 1", .code = "ERR_X" });
    try expect_text(rt, full, "message", "Failed: Argument 1 is bad.");
    try expect_text(rt, full, "code", "ERR_X");
    const bare = try webidl.make_exception(rt, "is bad.", .{ .prefix = "", .context = "", .code = "" });
    try expect_text(rt, bare, "message", "is bad.");
    try expect_text(rt, bare, "code", "ERR_INVALID_ARG_TYPE");
}

test "DOMString converts a value with String and throws a coded TypeError for a Symbol" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const converted = try webidl.dom_string(rt, value_module.from_number(12), .{});
    try testing.expect(string.equals_latin1(rt, converted, "12"));
    const made = symbol.create_symbol(rt, node_shared.text_value(rt, "s"));
    try testing.expectError(error.Thrown, webidl.dom_string(rt, made, .{}));
    const thrown = promise.take_exception(rt);
    try expect_text(rt, thrown, "message", "Value is a Symbol and cannot be converted to a string.");
    try expect_text(rt, thrown, "code", "ERR_INVALID_ARG_TYPE");
}
