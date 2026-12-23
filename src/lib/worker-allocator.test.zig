//
// Tests the worker allocator: that it hands out small blocks from slabs of one size, reuses freed
// blocks, takes a new slab when one is used up, sends large blocks to the backing allocator, gives
// every slab back when deinitialized, reports a leak and frees everything when the backing
// allocator runs out.
//

const std = @import("std");
const worker_allocator_module = @import("worker-allocator.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Alignment = std.mem.Alignment;
const Allocator = std.mem.Allocator;
const WorkerAllocator = worker_allocator_module.WorkerAllocator;
const alloc_block = worker_allocator_module.__allocator_of_alloc;
const resize_block = worker_allocator_module.__allocator_of_resize;
const remap_block = worker_allocator_module.__allocator_of_remap;
const free_block = worker_allocator_module.__allocator_of_free;

//
// The alignment of a byte slice.
//
const byte_alignment: Alignment = .@"1";

//
// The length of a block one byte too large to be small.
//
const large_length = worker_allocator_module.slab_length / 2 + 1;

//
// Checks init_worker_allocator starts with no slabs, no free blocks and nothing allocated.
//
test "init_worker_allocator makes an empty allocator" {
    var worker_allocator: WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, std.testing.allocator);
    defer _ = worker_allocator_module.deinit_worker_allocator(&worker_allocator);

    try expectEqual(0, worker_allocator.slab_addresses.items.len);
    try expectEqual(0, worker_allocator.live_block_count);
    for (worker_allocator.free_lists) |free_address| {
        try expectEqual(0, free_address);
    }
    for (worker_allocator.next_addresses) |next_address| {
        try expectEqual(0, next_address);
    }
}

//
// Checks deinit_worker_allocator gives every slab back, returning .ok when every block was freed
// and .leak when one was not.
//
test "deinit_worker_allocator gives the slabs back and reports a leak" {
    var worker_allocator: WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, std.testing.allocator);
    const gpa = worker_allocator_module.allocator_of(&worker_allocator);
    const block = try gpa.alloc(u8, 10);
    gpa.free(block);
    try expectEqual(.ok, worker_allocator_module.deinit_worker_allocator(&worker_allocator));

    var leaking_allocator: WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&leaking_allocator, std.testing.allocator);
    const leaking_gpa = worker_allocator_module.allocator_of(&leaking_allocator);
    _ = try leaking_gpa.alloc(u8, 10);
    try expectEqual(.leak, worker_allocator_module.deinit_worker_allocator(&leaking_allocator));
}

//
// Checks allocator_of gives an Allocator that allocates, grows and frees through the worker
// allocator.
//
test "allocator_of allocates from the worker allocator" {
    var worker_allocator: WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, std.testing.allocator);
    const gpa = worker_allocator_module.allocator_of(&worker_allocator);
    try expectEqual(@as(*anyopaque, @ptrCast(&worker_allocator)), gpa.ptr);

    var list: std.ArrayList(u32) = .empty;
    for (0..100_000) |index| {
        try list.append(gpa, @intCast(index));
    }
    try expectEqual(99_999, list.items[99_999]);
    try expectEqual(1, worker_allocator.live_block_count);
    list.deinit(gpa);
    try expectEqual(.ok, worker_allocator_module.deinit_worker_allocator(&worker_allocator));
}

//
// Checks size_class_of rounds a length up to a power of two, no less than the alignment and the
// smallest block.
//
test "size_class_of finds the size of a block" {
    const count = worker_allocator_module.size_class_count;
    try expectEqual(0, worker_allocator_module.size_class_of(1, byte_alignment));
    try expectEqual(0, worker_allocator_module.size_class_of(@sizeOf(usize), byte_alignment));
    try expectEqual(1, worker_allocator_module.size_class_of(@sizeOf(usize) + 1, byte_alignment));
    try expectEqual(count - 1, worker_allocator_module.size_class_of(
        worker_allocator_module.slab_length / 2,
        byte_alignment,
    ));
    try expectEqual(count, worker_allocator_module.size_class_of(large_length, byte_alignment));
    const page_alignment: Alignment = .fromByteUnits(4096);
    const page_class = 12 - worker_allocator_module.smallest_size_shift;
    try expectEqual(page_class, worker_allocator_module.size_class_of(1, page_alignment));
}

//
// Checks block_length_of gives the length of each size, from the smallest to half a slab.
//
test "block_length_of gives the length of a size" {
    const count = worker_allocator_module.size_class_count;
    try expectEqual(@sizeOf(usize), worker_allocator_module.block_length_of(0));
    try expectEqual(@sizeOf(usize) * 2, worker_allocator_module.block_length_of(1));
    const half_slab = worker_allocator_module.slab_length / 2;
    try expectEqual(half_slab, worker_allocator_module.block_length_of(count - 1));
}

//
// Checks __allocator_of_alloc takes a block from a new slab, then the next block of the slab, then
// a freed block, then a new slab once the slab is used up, and sends a large block to the backing
// allocator.
//
test "__allocator_of_alloc hands out blocks" {
    var worker_allocator: WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, std.testing.allocator);
    const context: *anyopaque = &worker_allocator;
    const half_slab = worker_allocator_module.slab_length / 2;

    const first = alloc_block(context, half_slab, byte_alignment, 0).?;
    try expectEqual(0, @intFromPtr(first) % worker_allocator_module.slab_length);
    const second = alloc_block(context, half_slab, byte_alignment, 0).?;
    try expectEqual(@intFromPtr(first) + half_slab, @intFromPtr(second));
    try expectEqual(1, worker_allocator.slab_addresses.items.len);

    free_block(context, first[0..half_slab], byte_alignment, 0);
    const reused = alloc_block(context, half_slab, byte_alignment, 0).?;
    try expectEqual(first, reused);
    const third = alloc_block(context, half_slab, byte_alignment, 0).?;
    try expectEqual(2, worker_allocator.slab_addresses.items.len);

    const large = alloc_block(context, large_length, byte_alignment, 0).?;
    try expectEqual(2, worker_allocator.slab_addresses.items.len);
    try expectEqual(4, worker_allocator.live_block_count);

    free_block(context, large[0..large_length], byte_alignment, 0);
    free_block(context, third[0..half_slab], byte_alignment, 0);
    free_block(context, second[0..half_slab], byte_alignment, 0);
    free_block(context, reused[0..half_slab], byte_alignment, 0);
    try expectEqual(.ok, worker_allocator_module.deinit_worker_allocator(&worker_allocator));
}

//
// Allocates a small block and a large block from a worker allocator backed by the allocator
// checkAllAllocationFailures gives.
//
fn alloc_example(backing_allocator: Allocator) !void {
    var worker_allocator: WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, backing_allocator);
    defer _ = worker_allocator_module.deinit_worker_allocator(&worker_allocator);
    const gpa = worker_allocator_module.allocator_of(&worker_allocator);

    //
    // Freeing the large block caches it, and a cache that cannot grow frees the block instead of
    // failing, so the cache has its room before the allocations under test.
    //
    try worker_allocator.large_cache.ensureTotalCapacity(backing_allocator, 1);
    const small = try gpa.alloc(u8, 10);
    defer gpa.free(small);
    const large = try gpa.alloc(u8, large_length);
    defer gpa.free(large);
}

//
// Checks __allocator_of_alloc returns null and leaks nothing when the backing allocator runs out,
// for the list of slabs, a slab or a large block.
//
test "__allocator_of_alloc frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, alloc_example, .{});
}

//
// Checks __allocator_of_resize keeps a small block in place within its size only, refuses to move
// between small and large, and asks the backing allocator for a large block.
//
test "__allocator_of_resize resizes in place" {
    var worker_allocator: WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, std.testing.allocator);
    const gpa = worker_allocator_module.allocator_of(&worker_allocator);
    const context: *anyopaque = &worker_allocator;

    const small = try gpa.alloc(u8, 10);
    try expect(resize_block(context, small, byte_alignment, 16, 0));
    try expect(!resize_block(context, small, byte_alignment, 17, 0));
    try expect(!resize_block(
        context,
        small,
        byte_alignment,
        large_length,
        0,
    ));
    gpa.free(small);

    const large = try gpa.alloc(u8, large_length * 2);
    try expect(!resize_block(context, large, byte_alignment, 10, 0));
    const shrunk = resize_block(
        context,
        large,
        byte_alignment,
        large_length,
        0,
    );
    if (shrunk) {
        const kept: []u8 = large[0..large_length];
        gpa.free(kept);
    } else {
        gpa.free(large);
    }
    try expectEqual(.ok, worker_allocator_module.deinit_worker_allocator(&worker_allocator));
}

//
// Checks __allocator_of_remap keeps a small block in place within its size, refuses to move
// between small and large, and asks the backing allocator for a large block.
//
test "__allocator_of_remap remaps a block" {
    var worker_allocator: WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, std.testing.allocator);
    const gpa = worker_allocator_module.allocator_of(&worker_allocator);
    const context: *anyopaque = &worker_allocator;

    const small = try gpa.alloc(u8, 10);
    const same = remap_block(context, small, byte_alignment, 12, 0);
    try expectEqual(small.ptr, same.?);
    try expectEqual(null, remap_block(
        context,
        small,
        byte_alignment,
        17,
        0,
    ));
    try expectEqual(null, remap_block(
        context,
        small,
        byte_alignment,
        large_length,
        0,
    ));
    gpa.free(small);

    const large = try gpa.alloc(u8, large_length * 2);
    try expectEqual(null, remap_block(
        context,
        large,
        byte_alignment,
        10,
        0,
    ));
    const remapped = remap_block(
        context,
        large,
        byte_alignment,
        large_length,
        0,
    );
    if (remapped) |pointer| {
        const kept: []u8 = pointer[0..large_length];
        gpa.free(kept);
    } else {
        gpa.free(large);
    }
    try expectEqual(.ok, worker_allocator_module.deinit_worker_allocator(&worker_allocator));
}

//
// Checks __allocator_of_free puts a small block on the free list of its size and gives a large
// block back to the backing allocator.
//
test "__allocator_of_free frees a block" {
    var worker_allocator: WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, std.testing.allocator);
    const gpa = worker_allocator_module.allocator_of(&worker_allocator);
    const context: *anyopaque = &worker_allocator;

    const small = try gpa.alloc(u8, 10);
    const large = try gpa.alloc(u8, large_length);
    try expectEqual(2, worker_allocator.live_block_count);
    free_block(context, small, byte_alignment, 0);
    const size_class = worker_allocator_module.size_class_of(10, byte_alignment);
    try expectEqual(@intFromPtr(small.ptr), worker_allocator.free_lists[size_class]);
    free_block(context, large, byte_alignment, 0);
    try expectEqual(0, worker_allocator.live_block_count);
    try expectEqual(.ok, worker_allocator_module.deinit_worker_allocator(&worker_allocator));
}

//
// Checks trim_worker_allocator gives every cached large block back and keeps the allocator usable.
//
test "trim_worker_allocator gives the cached large blocks back" {
    var worker_allocator: WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, std.testing.allocator);
    const gpa = worker_allocator_module.allocator_of(&worker_allocator);

    const small = try gpa.alloc(u8, 10);
    const large = try gpa.alloc(u8, large_length);
    gpa.free(large);
    try expectEqual(1, worker_allocator.large_cache.items.len);
    try expectEqual(large_length, worker_allocator.large_cache_length);
    worker_allocator_module.trim_worker_allocator(&worker_allocator);
    try expectEqual(0, worker_allocator.large_cache.items.len);
    try expectEqual(0, worker_allocator.large_cache_length);
    try expectEqual(1, worker_allocator.live_block_count);
    const again = try gpa.alloc(u8, large_length);
    gpa.free(again);
    gpa.free(small);
    try expectEqual(.ok, worker_allocator_module.deinit_worker_allocator(&worker_allocator));
}

//
// Checks that with check_with_debug_allocator every block goes straight to the backing
// allocator, counted, with no slab made, so the backing allocator's leak check sees each block.
//
test "check_with_debug_allocator hands every block to the backing allocator" {
    var worker_allocator: worker_allocator_module.WorkerAllocator = undefined;
    worker_allocator_module.init_worker_allocator(&worker_allocator, std.testing.allocator);
    worker_allocator_module.check_with_debug_allocator(&worker_allocator);
    const gpa = worker_allocator_module.allocator_of(&worker_allocator);

    var small = try gpa.alloc(u8, 16);
    var large = try gpa.alloc(u8, worker_allocator_module.slab_length);
    try expectEqual(2, worker_allocator.live_block_count);
    try expectEqual(0, worker_allocator.slab_addresses.items.len);
    small[0] = 1;
    if (gpa.resize(small, 8)) {
        small.len = 8;
    }
    if (gpa.remap(large, worker_allocator_module.slab_length * 2)) |moved| {
        large = moved;
    }
    gpa.free(small);
    gpa.free(large);
    try expectEqual(0, worker_allocator.live_block_count);
    try expectEqual(.ok, worker_allocator_module.deinit_worker_allocator(&worker_allocator));
}
