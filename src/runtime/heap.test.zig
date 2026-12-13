//
// Tests heap.zig.
//

const std = @import("std");
const gc = @import("gc.zig");
const heap = @import("heap.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;

const imports_none: [1]u64 = .{0};

//
// Makes a runtime whose stack base is the caller's frame, so a collection scans the test's own
// stack. The caller passes its @frameAddress().
//
fn create_runtime_at(platform: *platform_module.Platform, frame: u64) *Runtime {
    platform_module.init_platform(platform, .linux, &imports_none);
    return realm.create_runtime(platform, frame);
}

test "size_class_of and cell_size_of agree on every class" {
    try testing.expectEqual(@as(?u32, 0), heap.size_class_of(1));
    try testing.expectEqual(@as(?u32, 0), heap.size_class_of(16));
    try testing.expectEqual(@as(?u32, 7), heap.size_class_of(128));
    try testing.expectEqual(@as(?u32, 8), heap.size_class_of(129));
    try testing.expectEqual(@as(?u32, null), heap.size_class_of(heap.largest_small_cell + 1));
    var size_class: u32 = 0;
    while (size_class < heap.size_class_count) : (size_class += 1) {
        const size = heap.cell_size_of(size_class);
        try testing.expectEqual(@as(?u32, size_class), heap.size_class_of(size));
    }
    try testing.expectEqual(heap.largest_small_cell, heap.cell_size_of(heap.size_class_count - 1));
}

test "__large_cell_position finds the sorted place" {
    const cells = [_]heap.LargeCell{
        .{ .address = 100, .length = 10 },
        .{ .address = 200, .length = 10 },
        .{ .address = 300, .length = 10 },
    };
    try testing.expectEqual(@as(usize, 0), heap.__large_cell_position(&cells, 50));
    try testing.expectEqual(@as(usize, 1), heap.__large_cell_position(&cells, 200));
    try testing.expectEqual(@as(usize, 2), heap.__large_cell_position(&cells, 250));
    try testing.expectEqual(@as(usize, 3), heap.__large_cell_position(&cells, 400));
    try testing.expectEqual(@as(usize, 0), heap.__large_cell_position(&.{}, 400));
}

test "large cells: allocate, find, size and free at deinit" {
    var platform: platform_module.Platform = undefined;
    const rt = create_runtime_at(&platform, @frameAddress());
    defer _ = realm.destroy_runtime(rt);
    const first = heap.allocate_cell(rt, heap.largest_small_cell + 8, .byte_array);
    const second = heap.allocate_cell(rt, 3 * heap.largest_small_cell, .byte_array);
    const header: *const heap.CellHeader = @ptrFromInt(first);
    try testing.expect(header.large);
    try testing.expectEqual(heap.CellKind.byte_array, header.kind);
    try testing.expectEqual(@as(?u64, first), heap.cell_containing(&rt.heap, first + 100));
    try testing.expectEqual(@as(?u64, second), heap.cell_containing(&rt.heap, second));
    try testing.expect(heap.size_of_cell(&rt.heap, first) >= heap.largest_small_cell + 8);
    try testing.expect(heap.size_of_cell(&rt.heap, second) >= 3 * heap.largest_small_cell);
    const length = heap.size_of_cell(&rt.heap, first);
    try testing.expect(heap.cell_containing(&rt.heap, first + length) != first);
    try testing.expectEqual(@as(?u64, null), heap.__cell_containing_large(&rt.heap, 8));
}

test "small cells: cell_containing finds the cell, skips headers, free cells and unused blocks" {
    var platform: platform_module.Platform = undefined;
    const rt = create_runtime_at(&platform, @frameAddress());
    defer _ = realm.destroy_runtime(rt);
    const cell = heap.allocate_cell(rt, 48, .byte_array);
    try testing.expectEqual(@as(u64, 48), heap.size_of_cell(&rt.heap, cell));
    try testing.expectEqual(@as(?u64, cell), heap.cell_containing(&rt.heap, cell + 40));
    const block = cell & ~(heap.block_length - 1);
    try testing.expectEqual(@as(?u64, null), heap.cell_containing(&rt.heap, block + 8));
    // The next cell of its class is still on the free list.
    const free_cell = rt.heap.free_lists[heap.size_class_of(48).?];
    try testing.expect(free_cell != 0);
    try testing.expectEqual(@as(?u64, null), heap.cell_containing(&rt.heap, free_cell));
    // Past the last cell of a block whose cells do not fill it.
    const odd = heap.allocate_cell(rt, heap.cell_size_of(20), .byte_array);
    const odd_block = odd & ~(heap.block_length - 1);
    try testing.expectEqual(@as(?u64, null), heap.cell_containing(&rt.heap, odd_block + heap.block_length - 1));
    // An unused block of a mapped chunk.
    if (rt.heap.unused_blocks != 0) {
        try testing.expectEqual(@as(?u64, null), heap.cell_containing(&rt.heap, rt.heap.unused_blocks + 128));
    }
    try testing.expectEqual(@as(?u64, null), heap.cell_containing(&rt.heap, 16));
}

test "a collection frees unreachable small and large cells and keeps reachable ones" {
    var platform: platform_module.Platform = undefined;
    const rt = create_runtime_at(&platform, @frameAddress());
    defer _ = realm.destroy_runtime(rt);
    const global = runtime_state.intrinsic(rt, .global_object);
    // Reachable: a large value array held by a property of the global object.
    const kept = value_array.allocate_value_array(rt, 4096);
    value_array.values_of(kept)[0] = value_module.from_number(42);
    const holder = object.create_plain_object(rt);
    object_layout.object_of(holder).elements = kept;
    object.add_property(rt, global, object.key_from_bytes(rt, "__heap_test_holder"), holder, value_module.undefined_value, 0);
    // Unreachable: many small cells that fill whole blocks, and a large cell.
    var count: u32 = 0;
    while (count < 20000) : (count += 1) {
        _ = heap.allocate_cell(rt, 2048, .byte_array);
    }
    _ = heap.allocate_cell(rt, 5 * heap.largest_small_cell, .byte_array);
    const before = rt.heap.collection_count;
    const large_before = rt.heap.large_cells.items.len;
    gc.collect_garbage(rt);
    try testing.expect(rt.heap.collection_count > before);
    try testing.expect(rt.heap.large_cells.items.len < large_before);
    try testing.expect(rt.heap.live_bytes > 0);
    try testing.expectEqual(@as(u64, 0), rt.heap.bytes_since_collection);
    try testing.expectEqual(value_module.from_number(42), value_array.values_of(kept)[0]);
    // The freed blocks are reused.
    _ = heap.allocate_cell(rt, 2048, .byte_array);
    gc.collect_garbage(rt);
}
