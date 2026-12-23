//
// Allocates the runtime's own memory: the tables and queues that are not JavaScript values, such
// as the string intern table, the job queue and the module records. Small blocks come from
// 64 KiB pages cut into blocks of one power-of-two size each; a freed block goes on the free list
// of its size. Large blocks are mapped and unmapped one at a time. The runtime has no caller that
// could pass it an allocator, because compiled code calls it directly, so the Runtime owns this
// allocator's state and hands out std.mem.Allocator interfaces made from it.
//
// In the unit tests, a runtime's SystemMemory hands every block to Zig's debug allocator instead,
// as check_with_debug_allocator says, so a block a test leaves fails the test with the place it
// was allocated.
//

const std = @import("std");
const platform_module = @import("platform.zig");

const assert = std.debug.assert;
const Alignment = std.mem.Alignment;
const Allocator = std.mem.Allocator;
const Platform = platform_module.Platform;

//
// The size of a page of small blocks, and of every mapping: the platform's granularity.
//
pub const page_length: u64 = platform_module.mapping_granularity;

//
// The power of two of the smallest block, 16 bytes, which holds a free-list link and keeps
// 16-byte alignment.
//
pub const smallest_size_shift: u6 = 4;

//
// How many block sizes there are: 16 bytes to 32 KiB. Larger blocks are mapped by themselves.
//
pub const size_class_count: u32 = 12;

comptime {
    assert(@as(u64, 1) << (smallest_size_shift + size_class_count - 1) == page_length / 2);
}

//
// The allocator's state.
//
pub const SystemMemory = struct {
    //
    // The platform to map pages from.
    //
    platform: *const Platform,

    //
    // For each size, the address of the first free block, or 0. Each free block holds the address
    // of the next.
    //
    free_lists: [size_class_count]u64,

    //
    // For each size, the next never-used block of the newest page of that size, or 0.
    //
    next_addresses: [size_class_count]u64,

    //
    // For each size, the end of the newest page of that size.
    //
    page_ends: [size_class_count]u64,

    //
    // The address of the newest page of small blocks, or 0. The last 16 bytes of each page hold
    // the address of the page mapped before it, so deinit_system_memory can unmap them all.
    //
    newest_page: u64,

    //
    // How many blocks are allocated and not freed, so tests can check every block was freed.
    //
    live_block_count: u64,

    //
    // The bytes of the blocks allocated and not freed, each counted at its block size or its
    // large mapping's length, which v8.getHeapStatistics reports as malloced_memory.
    //
    live_bytes: u64,

    //
    // The most live_bytes has been, which v8.getHeapStatistics reports as
    // peak_malloced_memory.
    //
    peak_bytes: u64,

    //
    // The allocator that gets every block in place of the pages, or null to use the pages. Only
    // the unit tests set it, to std.testing.allocator, so its leak check covers the runtime's
    // memory; the blocks are still zeroed and counted as the pages' are.
    //
    debug_allocator: ?Allocator,
};

//
// The bytes at the end of each page that hold the link to the page before it, 16 so the blocks
// before it keep their alignment.
//
pub const page_link_length: u64 = 16;

//
// Makes `memory` empty, mapping its pages from `platform`.
//
pub fn init_system_memory(memory: *SystemMemory, platform: *const Platform) void {
    memory.* = .{
        .platform = platform,
        .free_lists = @splat(0),
        .next_addresses = @splat(0),
        .page_ends = @splat(0),
        .newest_page = 0,
        .live_block_count = 0,
        .live_bytes = 0,
        .peak_bytes = 0,
        .debug_allocator = null,
    };
    assert(memory.live_block_count == 0);
}

//
// Makes `memory`, which must hold no blocks yet, hand every block to `debug_allocator`, the
// unit tests' std.testing.allocator, so a block the runtime never frees fails the test that
// leaked it with the place it was allocated, as the rest of the unit tests' memory does.
//
pub fn check_with_debug_allocator(memory: *SystemMemory, debug_allocator: Allocator) void {
    assert(memory.live_block_count == 0);
    assert(memory.newest_page == 0);
    memory.debug_allocator = debug_allocator;
}

//
// Unmaps every page of small blocks. Returns how many blocks were still allocated, which is 0
// when every block was freed; a large block still allocated stays mapped.
//
pub fn deinit_system_memory(memory: *SystemMemory) u64 {
    var page = memory.newest_page;
    while (page != 0) {
        const link: *const u64 = @ptrFromInt(page + page_length - page_link_length);
        const previous = link.*;
        platform_module.unmap_pages(memory.platform, @ptrFromInt(page), page_length);
        page = previous;
    }
    memory.newest_page = 0;
    return memory.live_block_count;
}

//
// Returns the std.mem.Allocator interface of `memory`.
//
pub fn allocator_of(memory: *SystemMemory) Allocator {
    assert(memory.live_block_count < std.math.maxInt(u64));
    return .{
        .ptr = memory,
        .vtable = &.{
            .alloc = __allocator_of_alloc,
            .resize = __allocator_of_resize,
            .remap = __allocator_of_remap,
            .free = __allocator_of_free,
        },
    };
}

//
// Returns the size class of a block of `length` bytes at `alignment`, or null when it is large.
//
pub fn size_class_of(length: u64, alignment: Alignment) ?u32 {
    const needed = @max(length, alignment.toByteUnits(), @as(u64, 1) << smallest_size_shift);
    if (needed > page_length / 2) {
        return null;
    }
    const shift: u32 = std.math.log2_int_ceil(u64, needed);
    assert(shift >= smallest_size_shift);
    return shift - smallest_size_shift;
}

//
// Returns the byte length of a size class's blocks.
//
pub fn block_length_of(size_class: u32) u64 {
    assert(size_class < size_class_count);
    return @as(u64, 1) << @intCast(size_class + smallest_size_shift);
}

//
// Returns the length a large block is mapped with.
//
pub fn large_mapping_length_of(length: u64) u64 {
    assert(length > page_length / 2);
    return std.mem.alignForward(u64, length, page_length);
}

//
// Allocates a block for the Allocator interface.
//
pub fn __allocator_of_alloc(context: *anyopaque, length: usize, alignment: Alignment, return_address: usize) ?[*]u8 {
    const memory: *SystemMemory = @ptrCast(@alignCast(context));
    if (memory.debug_allocator) |debug_allocator| {
        const block = debug_allocator.rawAlloc(length, alignment, return_address) orelse return null;
        // Zeroed as the pages' blocks are, which the runtime relies on.
        @memset(block[0..length], 0);
        memory.live_block_count += 1;
        __count_live_bytes(memory, @max(length, 1));
        return block;
    }
    const size_class = size_class_of(length, alignment) orelse {
        const mapped = platform_module.map_pages(memory.platform, large_mapping_length_of(length)) orelse {
            return null;
        };
        memory.live_block_count += 1;
        __count_live_bytes(memory, large_mapping_length_of(length));
        return mapped;
    };
    const free_address = memory.free_lists[size_class];
    if (free_address != 0) {
        const link: *const u64 = @ptrFromInt(free_address);
        memory.free_lists[size_class] = link.*;
        memory.live_block_count += 1;
        __count_live_bytes(memory, block_length_of(size_class));
        const block: [*]u8 = @ptrFromInt(free_address);
        @memset(block[0..block_length_of(size_class)], 0);
        return block;
    }
    if (memory.next_addresses[size_class] + block_length_of(size_class) > memory.page_ends[size_class]) {
        const page = platform_module.map_pages(memory.platform, page_length) orelse {
            return null;
        };
        const link: *u64 = @ptrFromInt(@intFromPtr(page) + page_length - page_link_length);
        link.* = memory.newest_page;
        memory.newest_page = @intFromPtr(page);
        memory.next_addresses[size_class] = @intFromPtr(page);
        memory.page_ends[size_class] = @intFromPtr(page) + page_length - page_link_length;
    }
    const address = memory.next_addresses[size_class];
    memory.next_addresses[size_class] = address + block_length_of(size_class);
    memory.live_block_count += 1;
    __count_live_bytes(memory, block_length_of(size_class));
    assert(address % alignment.toByteUnits() == 0);
    return @ptrFromInt(address);
}

//
// Adds `length` bytes to the live bytes of `memory` and raises the peak when they pass it.
//
pub fn __count_live_bytes(memory: *SystemMemory, length: u64) void {
    assert(length > 0);
    memory.live_bytes += length;
    memory.peak_bytes = @max(memory.peak_bytes, memory.live_bytes);
}

//
// Resizes a block in place for the Allocator interface: a small block can grow or shrink within
// its size, a large block within its mapping.
//
pub fn __allocator_of_resize(
    context: *anyopaque,
    memory_bytes: []u8,
    alignment: Alignment,
    new_length: usize,
    return_address: usize,
) bool {
    const memory: *SystemMemory = @ptrCast(@alignCast(context));
    if (memory.debug_allocator) |debug_allocator| {
        if (!debug_allocator.rawResize(memory_bytes, alignment, new_length, return_address)) {
            return false;
        }
        __recount_debug_block(memory, memory_bytes.ptr, memory_bytes.len, new_length);
        return true;
    }
    const old_class = size_class_of(memory_bytes.len, alignment);
    const new_class = size_class_of(new_length, alignment);
    if (old_class) |old| {
        if (new_class) |new| {
            return old == new;
        }
        return false;
    }
    if (new_class != null) {
        return false;
    }
    return large_mapping_length_of(memory_bytes.len) == large_mapping_length_of(new_length);
}

//
// Counts a block of the debug allocator that went from `old_length` to `new_length` bytes at
// `block`, zeroing the bytes it grew by, as a block of the pages holds zeros past what was
// written.
//
pub fn __recount_debug_block(memory: *SystemMemory, block: [*]u8, old_length: usize, new_length: usize) void {
    assert(memory.live_bytes >= @max(old_length, 1));
    memory.live_bytes -= @max(old_length, 1);
    __count_live_bytes(memory, @max(new_length, 1));
    if (new_length > old_length) {
        @memset(block[old_length..new_length], 0);
    }
}

//
// Remaps a block for the Allocator interface: only in place.
//
pub fn __allocator_of_remap(
    context: *anyopaque,
    memory_bytes: []u8,
    alignment: Alignment,
    new_length: usize,
    return_address: usize,
) ?[*]u8 {
    const memory: *SystemMemory = @ptrCast(@alignCast(context));
    if (memory.debug_allocator) |debug_allocator| {
        const moved = debug_allocator.rawRemap(memory_bytes, alignment, new_length, return_address) orelse return null;
        __recount_debug_block(memory, moved, memory_bytes.len, new_length);
        return moved;
    }
    if (__allocator_of_resize(context, memory_bytes, alignment, new_length, return_address)) {
        return memory_bytes.ptr;
    }
    return null;
}

//
// Frees a block for the Allocator interface.
//
pub fn __allocator_of_free(context: *anyopaque, memory_bytes: []u8, alignment: Alignment, return_address: usize) void {
    const memory: *SystemMemory = @ptrCast(@alignCast(context));
    assert(memory.live_block_count > 0);
    memory.live_block_count -= 1;
    if (memory.debug_allocator) |debug_allocator| {
        assert(memory.live_bytes >= @max(memory_bytes.len, 1));
        memory.live_bytes -= @max(memory_bytes.len, 1);
        debug_allocator.rawFree(memory_bytes, alignment, return_address);
        return;
    }
    const size_class = size_class_of(memory_bytes.len, alignment) orelse {
        const mapping_length = large_mapping_length_of(memory_bytes.len);
        assert(memory.live_bytes >= mapping_length);
        memory.live_bytes -= mapping_length;
        platform_module.unmap_pages(memory.platform, memory_bytes.ptr, large_mapping_length_of(memory_bytes.len));
        return;
    };
    assert(memory.live_bytes >= block_length_of(size_class));
    memory.live_bytes -= block_length_of(size_class);
    const link: *u64 = @ptrCast(@alignCast(memory_bytes.ptr));
    link.* = memory.free_lists[size_class];
    memory.free_lists[size_class] = @intFromPtr(memory_bytes.ptr);
}

test {
    _ = @import("system-memory.test.zig");
}
