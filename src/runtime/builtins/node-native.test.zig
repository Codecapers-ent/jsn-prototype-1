//
// Tests node-native.zig: the object of native functions the built-in Node.js modules reach as
// import.meta.jsn.
//

const std = @import("std");
const builtin = @import("builtin");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_native = @import("node-native.zig");
const object = @import("../object.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

//
// Checks the object has a null prototype, a cwd function that gives the test's own current
// directory, and the platform the tests run on.
//
test "create_native_object gives cwd and platform" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const native = node_native.create_native_object(rt);
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, native));

    const cwd = try object.get_property(rt, native, define.key_of(rt, "cwd"));
    const outcome = test_runtime.outcome_of(rt, function.call(rt, cwd, value_module.undefined_value, &.{}));
    var expected_buffer: [4096]u8 = undefined;
    const expected_length = try std.process.currentPath(std.testing.io, &expected_buffer);
    const expected = expected_buffer[0..expected_length];
    try test_runtime.expect_unicode_text(rt, outcome, expected);

    const platform = try object.get_property(rt, native, define.key_of(rt, "platform"));
    const expected_platform = switch (builtin.os.tag) {
        .macos => "darwin",
        .windows => "win32",
        else => "linux",
    };
    try test_runtime.expect_text(rt, .{ .value = platform }, expected_platform);
}

//
// Checks each operating system's name is the one node's process.platform gives.
//
test "platform_name" {
    try testing.expectEqualStrings("linux", node_native.platform_name(.linux));
    try testing.expectEqualStrings("darwin", node_native.platform_name(.macos));
    try testing.expectEqualStrings("win32", node_native.platform_name(.windows));
}
