//
// Tests node-native.zig: the helpers the built-in Node.js modules share.
//

const std = @import("std");
const define = @import("define.zig");
const node_native = @import("node-native.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// Calls a native with no arguments.
//
fn call_native(rt: *Runtime, native: anytype) test_runtime.Outcome {
    const native_call: define.NativeCall = .{
        .callee = value_module.undefined_value,
        .this = value_module.undefined_value,
        .arguments = &.{},
        .new_target = value_module.undefined_value,
    };
    return test_runtime.outcome_of(rt, native(rt, &native_call));
}

//
// Checks cwd gives the test's own current directory.
//
test "cwd gives the current directory" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    var expected_buffer: [4096]u8 = undefined;
    const expected_length = try std.process.currentPath(std.testing.io, &expected_buffer);
    const expected = expected_buffer[0..expected_length];
    try test_runtime.expect_unicode_text(rt, call_native(rt, node_native.cwd), expected);
}

//
// Checks tag_of_object names the class of objects.
//
test "tag_of_object names an object's kind" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const cases = [_]struct { value: Value, tag: []const u8 }{
        .{ .value = object.create_object(rt, value_module.null_value), .tag = "ordinary" },
        .{ .value = test_runtime.construct(rt, "Map", &.{}).value, .tag = "map" },
        .{ .value = test_runtime.construct(rt, "ArrayBuffer", &.{}).value, .tag = "array_buffer" },
        .{
            .value = test_runtime.construct(rt, "SharedArrayBuffer", &.{}).value,
            .tag = "shared_array_buffer",
        },
        .{ .value = test_runtime.lookup(rt, "Map"), .tag = "function" },
    };
    for (cases) |case| {
        try testing.expectEqualStrings(case.tag, node_native.tag_of_object(case.value));
    }
}

//
// Checks each kind of function gets its kind name.
//
test "tag_of_function_kind" {
    try testing.expectEqualStrings("function", node_native.tag_of_function_kind(.normal));
    try testing.expectEqualStrings("function", node_native.tag_of_function_kind(.arrow));
    try testing.expectEqualStrings(
        "generator_function",
        node_native.tag_of_function_kind(.generator),
    );
    try testing.expectEqualStrings(
        "generator_function",
        node_native.tag_of_function_kind(.generator_method),
    );
    try testing.expectEqualStrings(
        "async_generator_function",
        node_native.tag_of_function_kind(.async_generator),
    );
    try testing.expectEqualStrings(
        "async_generator_function",
        node_native.tag_of_function_kind(.async_generator_method),
    );
    try testing.expectEqualStrings(
        "async_function",
        node_native.tag_of_function_kind(.async_function),
    );
    try testing.expectEqualStrings(
        "async_function",
        node_native.tag_of_function_kind(.async_arrow),
    );
    try testing.expectEqualStrings(
        "async_function",
        node_native.tag_of_function_kind(.async_method),
    );
}

//
// Checks each operating system's name is the one node's process.platform gives.
//
test "platform_name" {
    try testing.expectEqualStrings("linux", node_native.platform_name(.linux));
    try testing.expectEqualStrings("darwin", node_native.platform_name(.macos));
    try testing.expectEqualStrings("win32", node_native.platform_name(.windows));
}
