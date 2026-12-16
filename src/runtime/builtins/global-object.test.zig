//
// Tests for global-object.zig.
//

const std = @import("std");
const define = @import("define.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");

const testing = std.testing;
const field = object.descriptor_field;

//
// Checks the global object holds itself as globalThis, which is not enumerable, and as node's
// global, which is.
//
test "install puts globalThis and global on the global object" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const global = runtime_state.intrinsic(rt, .global_object);
    for ([_][]const u8{ "globalThis", "global" }) |name| {
        var descriptor: object.PropertyDescriptor = .{};
        try testing.expect(try object.get_own_property(rt, global, define.key_of(rt, name), &descriptor));
        try testing.expectEqual(global, descriptor.value);
        try testing.expect(descriptor.fields & field.writable != 0);
        try testing.expect(descriptor.fields & field.configurable != 0);
        const is_enumerable = descriptor.fields & field.enumerable != 0;
        try testing.expectEqual(std.mem.eql(u8, name, "global"), is_enumerable);
    }
}
