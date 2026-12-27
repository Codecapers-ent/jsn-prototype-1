//
// Tests native-resource.zig: a resource holds its memory until it is released early, collected
// or the runtime is destroyed, and calls the held type's release_native first.
//

const std = @import("std");
const gc = @import("gc.zig");
const native_resource = @import("native-resource.zig");
const runtime_state = @import("runtime-state.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;

//
// How many times a Counted was released, across the tests in this file.
//
var released_count: u32 = 0;

//
// A held value that owns a block of its own, which its release_native frees.
//
const Counted = struct {
    //
    // The block it owns, from the runtime's allocator.
    //
    block: []u8,

    //
    // Frees the block and counts the release.
    //
    pub fn release_native(self: *Counted, rt: *Runtime) void {
        runtime_state.system_allocator(rt).free(self.block);
        released_count += 1;
    }
};

//
// Makes a Counted with a 32-byte block.
//
fn counted(rt: *Runtime) Counted {
    const block = runtime_state.system_allocator(rt).alloc(u8, 32) catch unreachable;
    return .{ .block = block };
}

test "create, get and release give the held value back once" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    released_count = 0;
    const resource = native_resource.create(rt, Counted, counted(rt));
    try testing.expect(native_resource.is_native_resource(resource));
    try testing.expect(!native_resource.is_native_resource(value_module.undefined_value));
    try testing.expect(native_resource.get(Counted, value_module.undefined_value) == null);
    const held = native_resource.get(Counted, resource).?;
    try testing.expectEqual(@as(usize, 32), held.block.len);
    native_resource.release(rt, resource);
    try testing.expectEqual(@as(u32, 1), released_count);
    try testing.expect(native_resource.get(Counted, resource) == null);
    // A second release, and a release of another value, do nothing.
    native_resource.release(rt, resource);
    native_resource.release(rt, value_module.null_value);
    try testing.expectEqual(@as(u32, 1), released_count);
}

test "a plain type is freed without a release_native" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const resource = native_resource.create(rt, u64, 42);
    try testing.expectEqual(@as(u64, 42), native_resource.get(u64, resource).?.*);
    native_resource.release(rt, resource);
    try testing.expect(native_resource.get(u64, resource) == null);
}

test "the collector releases a resource nothing reaches" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    released_count = 0;
    // Made in a function of its own, so no word of this frame holds the resource.
    make_and_drop(rt);
    var tries: u32 = 0;
    while (released_count == 0 and tries < 8) : (tries += 1) {
        scrub_stack();
        gc.collect_garbage(rt);
    }
    try testing.expectEqual(@as(u32, 1), released_count);
}

//
// Overwrites a stretch of stack below the caller with zeros, so no dead frame keeps a
// pointer to the dropped resource for the conservative stack scan to find, as
// gc.test.zig's scrub_stack does.
//
noinline fn scrub_stack() void {
    var buffer: [16384]u8 = undefined;
    @memset(@as([*]volatile u8, &buffer)[0..buffer.len], 0);
}

//
// Makes a resource and drops it, clearing the stack words it used.
//
noinline fn make_and_drop(rt: *Runtime) void {
    var resource = native_resource.create(rt, Counted, counted(rt));
    std.mem.doNotOptimizeAway(&resource);
    resource = value_module.undefined_value;
}

test "destroying the runtime releases every resource still live" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    const rt = harness.rt;
    released_count = 0;
    const kept = native_resource.create(rt, Counted, counted(rt));
    std.mem.doNotOptimizeAway(&kept);
    harness.deinit();
    try testing.expectEqual(@as(u32, 1), released_count);
}
