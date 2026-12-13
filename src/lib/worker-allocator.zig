//
// An allocator for one thread. Each worker that loads files makes its own, so no two threads share
// an allocator and none waits on another to allocate. Small blocks come from slabs of slab_length
// bytes, each slab cut into blocks of one size, a power of two. A freed small block goes on the
// free list of its size, for the next block of that size. Slabs are kept until the allocator is
// deinitialized, which gives them all back at once, so a thread that allocates and frees in turn
// does not ask the system for memory each time. Blocks larger than half a slab go straight to the
// backing allocator.
//

const std = @import("std");

const assert = std.debug.assert;
const Alignment = std.mem.Alignment;
const Allocator = std.mem.Allocator;

//
// The length of each slab, and its alignment, so the end of a slab is found by the address alone.
//
pub const slab_length: usize = @max(std.heap.page_size_max, 4 * 1024 * 1024);

//
// The power of two of the smallest block, which must hold the free list's link to the next block.
//
pub const smallest_size_shift: u32 = std.math.log2(@sizeOf(usize));

//
// How many sizes of small block there are, from 1 << smallest_size_shift to half a slab.
//
pub const size_class_count: u32 = std.math.log2(slab_length) - smallest_size_shift;

//
// The length the allocator asks the backing allocator for to make one slab: two slabs' worth,
// aligned only to the page, so a slab aligned to slab_length always fits inside it. The allocator
// does not ask the backing allocator for slab_length alignment itself, because Zig's page
// allocator cannot align past the 64 KiB allocation granularity of Windows and fails instead.
// The pages of the reservation the slab does not use are never touched, so they take no memory.
//
pub const slab_reservation_length: usize = 2 * slab_length;

//
// The alignment the allocator asks the backing allocator for a slab's reservation: the smallest
// page, which every platform's page allocator gives.
//
pub const slab_reservation_alignment: Alignment = .fromByteUnits(std.heap.page_size_min);

comptime {
    assert(std.math.isPowerOfTwo(slab_length));
    assert(slab_reservation_length >= slab_length + slab_length - std.heap.page_size_min);
    assert(size_class_count >= 1);
    assert(@as(usize, 1) << (smallest_size_shift + size_class_count - 1) < slab_length);
}

//
// The state of one thread's allocator. Make it with init_worker_allocator, allocate through
// allocator_of and give everything back with deinit_worker_allocator.
//
pub const WorkerAllocator = struct {
    //
    // Where the slabs and the large blocks come from. It is the only allocator stored, because
    // this allocator wraps it.
    //
    backing_allocator: Allocator,

    //
    // For each size, the address of the next block never handed out in the newest slab of that
    // size, or a multiple of slab_length when that slab is used up.
    //
    next_addresses: [size_class_count]usize,

    //
    // For each size, the address of the first freed block, or 0. Each freed block holds the
    // address of the next.
    //
    free_lists: [size_class_count]usize,

    //
    // The address of every slab's reservation, to give back in deinit_worker_allocator.
    //
    slab_addresses: std.ArrayList(usize),

    //
    // How many blocks are allocated and not yet freed, to report a leak.
    //
    live_block_count: u64,
};

//
// Makes `worker_allocator` empty, taking its memory from `backing_allocator`.
//
pub fn init_worker_allocator(
    worker_allocator: *WorkerAllocator,
    backing_allocator: Allocator,
) void {
    worker_allocator.* = .{
        .backing_allocator = backing_allocator,
        .next_addresses = @splat(0),
        .free_lists = @splat(0),
        .slab_addresses = .empty,
        .live_block_count = 0,
    };
    assert(worker_allocator.live_block_count == 0);
}

//
// Gives every slab back to the backing allocator. Returns .leak when a block was not freed, and
// .ok otherwise. A large block not freed stays with the backing allocator.
//
pub fn deinit_worker_allocator(worker_allocator: *WorkerAllocator) std.heap.Check {
    const backing_allocator = worker_allocator.backing_allocator;
    for (worker_allocator.slab_addresses.items) |reservation_address| {
        const reservation: [*]u8 = @ptrFromInt(reservation_address);
        backing_allocator.rawFree(
            reservation[0..slab_reservation_length],
            slab_reservation_alignment,
            @returnAddress(),
        );
    }
    worker_allocator.slab_addresses.deinit(backing_allocator);
    if (worker_allocator.live_block_count != 0) {
        return .leak;
    }
    return .ok;
}

//
// Returns the Allocator that allocates from `worker_allocator`, for the one thread that owns it.
//
pub fn allocator_of(worker_allocator: *WorkerAllocator) Allocator {
    return .{
        .ptr = worker_allocator,
        .vtable = &allocator_of_vtable,
    };
}

//
// The functions behind allocator_of.
//
pub const allocator_of_vtable: Allocator.VTable = .{
    .alloc = __allocator_of_alloc,
    .resize = __allocator_of_resize,
    .remap = __allocator_of_remap,
    .free = __allocator_of_free,
};

//
// Returns the size class of a block of `length` bytes aligned to `alignment`. A class of
// size_class_count or more means a large block.
//
pub fn size_class_of(length: usize, alignment: Alignment) u32 {
    assert(length > 0);

    const length_shift: u32 = @bitSizeOf(usize) - @clz(length - 1);
    const shift = @max(length_shift, @intFromEnum(alignment), smallest_size_shift);
    return @intCast(shift - smallest_size_shift);
}

//
// Returns the length of each block of size class `size_class`.
//
pub fn block_length_of(size_class: u32) usize {
    assert(size_class < size_class_count);

    return @as(usize, 1) << @intCast(size_class + smallest_size_shift);
}

//
// Allocates a block of `length` bytes aligned to `alignment`: from the free list of its size, then
// from the newest slab of its size, then from a new slab, or from the backing allocator when it
// is large. Returns null when the backing allocator has no more memory.
//
pub fn __allocator_of_alloc(
    context: *anyopaque,
    length: usize,
    alignment: Alignment,
    return_address: usize,
) ?[*]u8 {
    const worker_allocator: *WorkerAllocator = @ptrCast(@alignCast(context));
    const backing_allocator = worker_allocator.backing_allocator;
    const size_class = size_class_of(length, alignment);
    if (size_class >= size_class_count) {
        const block = backing_allocator.rawAlloc(length, alignment, return_address) orelse {
            return null;
        };
        worker_allocator.live_block_count += 1;
        return block;
    }

    const free_address = worker_allocator.free_lists[size_class];
    if (free_address != 0) {
        const free_block: *usize = @ptrFromInt(free_address);
        worker_allocator.free_lists[size_class] = free_block.*;
        worker_allocator.live_block_count += 1;
        return @ptrFromInt(free_address);
    }

    const block_length = block_length_of(size_class);
    const next_address = worker_allocator.next_addresses[size_class];
    if (next_address % slab_length != 0) {
        worker_allocator.next_addresses[size_class] = next_address + block_length;
        worker_allocator.live_block_count += 1;
        return @ptrFromInt(next_address);
    }

    worker_allocator.slab_addresses.ensureUnusedCapacity(backing_allocator, 1) catch {
        return null;
    };
    const reservation = backing_allocator.rawAlloc(
        slab_reservation_length,
        slab_reservation_alignment,
        return_address,
    ) orelse {
        return null;
    };
    const slab_address = std.mem.alignForward(usize, @intFromPtr(reservation), slab_length);
    const slab: [*]u8 = @ptrFromInt(slab_address);
    assert(slab_address % slab_length == 0);
    assert(slab_address + slab_length <= @intFromPtr(reservation) + slab_reservation_length);
    worker_allocator.slab_addresses.appendAssumeCapacity(@intFromPtr(reservation));
    worker_allocator.next_addresses[size_class] = @intFromPtr(slab) + block_length;
    worker_allocator.live_block_count += 1;
    return slab;
}

//
// Grows or shrinks `memory` in place to `new_length`. A small block keeps its place only within
// its size, and a large block asks the backing allocator.
//
pub fn __allocator_of_resize(
    context: *anyopaque,
    memory: []u8,
    alignment: Alignment,
    new_length: usize,
    return_address: usize,
) bool {
    const worker_allocator: *WorkerAllocator = @ptrCast(@alignCast(context));
    const size_class = size_class_of(memory.len, alignment);
    const new_size_class = size_class_of(new_length, alignment);
    if (size_class >= size_class_count) {
        if (new_size_class < size_class_count) {
            return false;
        }
        const backing_allocator = worker_allocator.backing_allocator;
        return backing_allocator.rawResize(memory, alignment, new_length, return_address);
    }
    return new_size_class == size_class;
}

//
// Grows or shrinks `memory` to `new_length`, moving it only when it is large and the backing
// allocator can move it. Returns the new address, or null when the caller must allocate a new
// block and copy.
//
pub fn __allocator_of_remap(
    context: *anyopaque,
    memory: []u8,
    alignment: Alignment,
    new_length: usize,
    return_address: usize,
) ?[*]u8 {
    const worker_allocator: *WorkerAllocator = @ptrCast(@alignCast(context));
    const size_class = size_class_of(memory.len, alignment);
    const new_size_class = size_class_of(new_length, alignment);
    if (size_class >= size_class_count) {
        if (new_size_class < size_class_count) {
            return null;
        }
        const backing_allocator = worker_allocator.backing_allocator;
        return backing_allocator.rawRemap(memory, alignment, new_length, return_address);
    }
    if (new_size_class == size_class) {
        return memory.ptr;
    }
    return null;
}

//
// Frees `memory`: a small block goes on the free list of its size, and a large block back to the
// backing allocator.
//
pub fn __allocator_of_free(
    context: *anyopaque,
    memory: []u8,
    alignment: Alignment,
    return_address: usize,
) void {
    const worker_allocator: *WorkerAllocator = @ptrCast(@alignCast(context));
    assert(worker_allocator.live_block_count > 0);

    worker_allocator.live_block_count -= 1;
    const size_class = size_class_of(memory.len, alignment);
    if (size_class >= size_class_count) {
        const backing_allocator = worker_allocator.backing_allocator;
        backing_allocator.rawFree(memory, alignment, return_address);
        return;
    }
    const free_block: *usize = @ptrCast(@alignCast(memory.ptr));
    free_block.* = worker_allocator.free_lists[size_class];
    worker_allocator.free_lists[size_class] = @intFromPtr(free_block);
}

test {
    _ = @import("worker-allocator.test.zig");
}
