//
// Tests native-module.zig: building the lowered module of a native built-in module from its
// description, with its export cells, namespace cell, dependency requests and the two
// functions the runtime calls.
//

const std = @import("std");
const ir = @import("ir.zig");
const lower_module = @import("lower-module.zig");
const native_module = @import("native-module.zig");
const node_modules = @import("node-modules.zig");

const testing = std.testing;

//
// Returns whether `function` calls the runtime function `name`.
//
fn calls(function: ir.Function, name: []const u8) bool {
    for (function.instructions) |instruction| {
        switch (instruction) {
            .call_runtime => |call| {
                if (std.mem.eql(u8, call.function, name)) {
                    return true;
                }
            },
            else => {},
        }
    }
    return false;
}

test "lower_native_module builds exports, requests and functions" {
    //
    // A native module with two exports and one dependency lowers to a module with a namespace
    // cell and one cell per export, a local export bound to each export cell, one static
    // request, an instantiate function that makes the namespace and a body function that calls
    // the runtime to fill the export cells.
    //
    const gpa = testing.allocator;
    var lowered: lower_module.LoweredModule = undefined;
    try native_module.lower_native_module(gpa, .{
        .exports = &.{ "default", "answer" },
        .dependencies = &.{"node:path"},
    }, &lowered);
    defer lower_module.free_lowered_module(gpa, &lowered);

    try testing.expectEqual(@as(u32, 3), lowered.global_count);
    try testing.expectEqual(@as(u32, 0), lowered.namespace_global);
    try testing.expectEqual(@as(usize, 0), lowered.import_bindings.len);
    try testing.expectEqual(@as(usize, 2), lowered.local_exports.len);
    try testing.expectEqualStrings("default", lowered.local_exports[0].export_name);
    try testing.expectEqual(@as(u32, 1), lowered.local_exports[0].global);
    try testing.expectEqualStrings("answer", lowered.local_exports[1].export_name);
    try testing.expectEqual(@as(u32, 2), lowered.local_exports[1].global);
    try testing.expectEqual(@as(usize, 1), lowered.requested_modules.len);
    try testing.expectEqualStrings("node:path", lowered.requested_modules[0].specifier);
    try testing.expect(lowered.requested_modules[0].is_static);
    try testing.expect(!lowered.has_top_level_await);
    try testing.expectEqual(@as(u64, 0), lowered.global_modules);
    try testing.expectEqual(@as(usize, 2), lowered.functions.len);
    try testing.expect(calls(lowered.functions[0].function, "jsn_module_namespace"));
    try testing.expect(calls(lowered.functions[1].function, "jsn_native_module_evaluate"));
    try testing.expectEqual(@as(usize, 3), lowered.data_blobs.len);
    try testing.expectEqual(@as(usize, 3), lowered.data_patches.len);
    for (lowered.data_patches) |patch| {
        try testing.expect(patch.module == .own);
    }
    try testing.expectEqual(lowered.instantiate_info, lowered.data_blobs[1].id);
    try testing.expectEqual(lowered.body_info, lowered.data_blobs[2].id);
}

test "lower_native_module builds a module with no exports or dependencies" {
    //
    // A native module that only defines a global, such as node:internal/globals/buffer without
    // its dependency, still has its namespace cell and both functions, and no export cells.
    //
    const gpa = testing.allocator;
    var lowered: lower_module.LoweredModule = undefined;
    try native_module.lower_native_module(gpa, .{
        .exports = &.{},
        .dependencies = &.{},
    }, &lowered);
    defer lower_module.free_lowered_module(gpa, &lowered);

    try testing.expectEqual(@as(u32, 1), lowered.global_count);
    try testing.expectEqual(@as(usize, 0), lowered.local_exports.len);
    try testing.expectEqual(@as(usize, 0), lowered.requested_modules.len);
    try testing.expect(calls(lowered.functions[1].function, "jsn_native_module_evaluate"));
}

test "every native module in the table lowers" {
    //
    // Each native description in node-modules.zig builds a lowered module whose export cells
    // and requests match the description, so a table entry the builder cannot take fails here
    // rather than in a compile.
    //
    const gpa = testing.allocator;
    var native_count: usize = 0;
    for (node_modules.modules) |node_module| {
        const native = node_module.native;
        native_count += 1;
        var lowered: lower_module.LoweredModule = undefined;
        try native_module.lower_native_module(gpa, native, &lowered);
        defer lower_module.free_lowered_module(gpa, &lowered);
        try testing.expectEqual(native.exports.len, lowered.local_exports.len);
        try testing.expectEqual(native.dependencies.len, lowered.requested_modules.len);
        try testing.expectEqual(@as(u32, @intCast(native.exports.len + 1)), lowered.global_count);
    }
    try testing.expectEqual(node_modules.modules.len, native_count);
}

test "lower_native_module frees what it made when an allocation fails" {
    //
    // Every allocation the builder makes is freed on the error path, which the testing
    // allocator checks by failing each allocation in turn.
    //
    const description: node_modules.NativeModule = .{
        .exports = &.{ "default", "answer" },
        .dependencies = &.{"node:path"},
    };
    const Check = struct {
        //
        // Lowers the description with `gpa` and frees the result, for
        // checkAllAllocationFailures.
        //
        fn run(gpa: std.mem.Allocator) !void {
            var lowered: lower_module.LoweredModule = undefined;
            try native_module.lower_native_module(gpa, description, &lowered);
            lower_module.free_lowered_module(gpa, &lowered);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Check.run, .{});
}
